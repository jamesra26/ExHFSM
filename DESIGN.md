# ExHFSM 设计

状态：V1 已实现，验收范围见 [VALIDATION.md](VALIDATION.md)。日期：2026-09-19。本文作为实现契约；原需求来源 PLAN.md 未随当前目录提供，实施范围按本文确定。资源只提供通用 HFSM，不接入其他业务模块。使用与启动说明见 [README.md](README.md)。

实现验证补充：真实服务端 Cfx 跨资源回调与故障检测已测试。适配器直接检查函数引用的同步结果与 `__cfx_async_retval` 标记，不注册会恢复内核的异步续体；普通 Lua 回调使用单次 resume。检测到 Wait 后实例立即 faulted，但无法取消 owner VM 中已经开始的异步续体，也不能回滚业务副作用。`msgpack.set_array('with_hole')` 仅在 ExHFSM VM 内设置，以保留查询失败的 `nil, errorCode` 双返回。客户端真实 Cfx/NUI 与游戏帧率仍须实机验收，不以浏览器或纯 Lua 测试代替。

## 1. 目标与资源边界

ExHFSM 是 FiveM 中可复用的层级有限状态机资源。客户端和服务端使用相同的纯 Lua 内核，各自维护独立实例；同名实例不会自动同步。本文仅定义状态机本身的数据模型、运行规则、接口与调试能力。

业务通过定义、context 和触发器输入事实，通过状态回调执行行为。内核保持通用，不内置 NPC、案件或玩家逻辑，也不为其他模块设计适配接口。

```mermaid
flowchart LR
    Definition[定义与校验] --> Runtime[实例管理]
    Runtime --> Core[纯 Lua HFSM 内核]
    Scheduler[自动或手动调度] --> Core
    Inputs[context 与触发器队列] --> Core
    Core --> Callbacks[生命周期回调]
    Core --> Snapshot[图、快照与轨迹]
    Snapshot --> Debug[只读调试 NUI]
```

V1 覆盖 PLAN.md 的全部 10 项能力。不扩展到行为树、并行状态区、协程状态、运行时图编辑、可视化写逻辑、持久化恢复或自动网络所有权迁移。HybridStateMachine 表示具有自身生命周期回调的状态机，并非同时运行多个子状态。

## 2. 需求映射

| PLAN 能力 | 设计落点 | 验收重点 |
|---|---|---|
| State | `kind='state'` 的叶状态 | 唯一标识、每次进入独立激活代次 |
| OnEnter / OnLogic / OnExit | 生命周期回调 | 嵌套顺序、每次进入与退出最多一次 |
| Transition + Guard | `kind='poll'` 转移、`guard` | 有序选择、严格布尔返回 |
| Trigger Transition | `kind='trigger'`、`Trigger` | FIFO、有界队列、每条事件最多消费一次 |
| StateMachine as State | `kind='machine'` 可作为父机子状态 | 任意合法嵌套、每层一个活动子状态 |
| TransitionFromAny | `from='*'` | 限定声明所在层、默认不重复进入当前状态 |
| needsExitTime | 退出请求、`canExit`、`StateCanExit` | 不提前记忆许可、不接受迟到许可 |
| Exit Transition | `to='$exit'` | 父机请求退出后才参与选择 |
| HybridStateMachine | `kind='hybrid'` | 外层回调与内部状态机同时工作 |
| Debug visualisation | 图、活动路径、pending、轨迹 | 授权、只读、按变化推送 |

参考 UnityHFSM 对状态、层级与退出许可的概念说明，具体调度规则以本文为准，不承诺 API 或逐帧行为兼容。上游参考：[项目说明](https://github.com/Inspiaaa/UnityHFSM)、[退出时序](https://github.com/Inspiaaa/UnityHFSM/wiki/Feature-Overview)、[HybridStateMachine](https://github.com/Inspiaaa/UnityHFSM/wiki/Hybrid-State-Machines)。

## 3. 核心模型与定义格式

### 3.1 定义、实例和路径

- `MachineDefinition` 是根状态机描述树。创建时校验并编译，此后不能原地修改拓扑。
- 每个实例拥有独立 context、活动路径、逻辑时钟、事件队列、pending 链、错误记录与调试轨迹。回调函数引用保留在资源运行期，其余定义数据防御性复制。
- `handle` 是包含运行期代次的不可解析字符串，绑定端侧与创建资源。资源重启或销毁后永久失效，不能用显示名称重新构造。
- 根路径是 `/`；节点路径如 `/Patrol`、`/Engage/Pursue`。状态 ID 只允许 `[A-Za-z0-9_-]`，1–64 字符，同一父机内唯一，禁止 `/`、`*`、`$exit`。
- 转移只引用同一状态机内的直接子状态。跨层跳转应在共同父机声明转移，并由目标子机进入其初始状态。
- `states`、`transitions` 均使用连续数组，注册顺序取数组下标，不依赖 `pairs` 遍历顺序。

### 3.2 节点定义

| 字段 | 类型 / 默认 | 规则 |
|---|---|---|
| `id` | `string` | 必填；根 ID 仅作定义名称，不改变根路径 |
| `kind` | `'state'\|'machine'\|'hybrid'` | 必填；根必须是 machine 或 hybrid |
| `label` | `string?` | 仅显示，最多 128 字符 |
| `needsExitTime` | `boolean=false` | 控制作为父机活动状态时是否等待退出；根必须为 false |
| `onEnter` | `function(ctx)?` | 仅 state / hybrid；成功进入时调用 |
| `onLogic` | `function(ctx)?` | 仅 state / hybrid；每次逻辑步至多一次 |
| `onExit` | `function(ctx)?` | 仅 state / hybrid；退出、停止、故障清理时调用 |
| `onExitRequest` | `function(ctx)?` | 仅 state / hybrid；一次请求代次至多一次 |
| `canExit` | `function(ctx): boolean?` | 仅 state / hybrid；省略行为见第 5 节 |
| `initial` | `string` | machine / hybrid 必填，引用直接子状态 |
| `states` | `NodeDefinition[]` | machine / hybrid 必填，不能为空 |
| `transitions` | `TransitionDefinition[]={}` | machine / hybrid 独有 |

普通 machine 的生命周期由内核实现；需要自定义外层逻辑时显式使用 hybrid。再次进入子机总从 `initial` 开始；V1 不提供历史状态恢复。禁止循环引用和一个定义节点在同一树中被重复挂载。

### 3.3 转移定义

| 字段 | 类型 / 默认 | 规则 |
|---|---|---|
| `id` | `string` | 必填，同一状态机内唯一，字符限制同状态 ID |
| `kind` | `'poll'\|'trigger'` | 必填 |
| `from` | `string` | 直接子状态 ID，或 `'*'` 表示 FromAny |
| `to` | `string` | 直接子状态 ID，或 `'$exit'` 表示退出本机 |
| `event` | `string?` | trigger 必填，1–64 字符；poll 禁止设置 |
| `guard` | `function(ctx): boolean?` | 省略等同 true；不允许 yield 或产生业务副作用 |
| `priority` | `integer=0` | 范围 -1000–1000；数值越大越先检查 |
| `forceInstantly` | `boolean=false` | 跳过该转移退出子树的等待门槛；仍检查 guard |
| `reenter` | `boolean=false` | 自转移必须显式 true 才能重新退出、进入 |

Exit Transition 可与 poll、trigger、FromAny 组合，无需分别增加 exports。根机禁止 `to='$exit'`；根业务完成应进入业务定义的终态，再由 owner 调用 Stop / Destroy。无条件循环合法，但受每步转移预算限制。

### 3.4 回调上下文与数据边界

所有回调仅接收一个独立快照 `ctx`，不传带方法的实例对象，也不依赖 Lua metatable 跨资源保留。

```lua
ctx = {
    handle = 'opaque', side = 'server', owner = 'example_resource',
    statePath = '/Engage/Pursue', machinePath = '/Engage',
    entryToken = 'opaque',       -- 本次激活身份；同一节点重新进入必定变化
    exitRequestToken = nil,      -- 仅当前节点有退出请求时提供
    tick = 12, dtMs = 100, nowMs = 1200, elapsedMs = 300,
    data = {},                  -- 实例 context 副本
    event = nil,                -- trigger guard / 该转移生命周期中的 {name,payload,sequence}
    transition = nil,           -- 存在时 {machinePath,id,from,to,forceInstantly}
    reason = 'transition',      -- start/transition/stop/destroy/fault
}
```

guard 的 `statePath` / `entryToken` 指向所在机当前活动子状态；事件和转移信息随 pending 保存，便于后续退出回调辨认原因。Start / Stop 等管理回调的 `dtMs=0`。同一步内所有回调读取相同版本的 `data`；修改快照不写回实例。

Context / payload 只接受有限数值、布尔、字符串、无环的普通表；不接受函数、userdata、metatable 和实体对象。实体引用使用业务 ID、netId 及业务代次，坐标使用 `{x,y,z}`。函数仅允许出现在定义中声明的回调字段，且仅在同侧资源间传递，绝不发送到 NUI 或网络。导出与调用形式遵循 [Cfx Lua 文档](https://docs.fivem.net/docs/scripting-manual/runtimes/lua/#using-exports)。

业务持续数据使用 `SetContext(handle, data)` 整体替换，避免不明确的深层 merge / nil 删除语义。异步任务在业务资源中运行；通过事件或 context 提交结果，回调本身必须同步、快速返回。owner 的闭包可以保留业务私有数据，但不能作为调试快照或多实例隔离的隐含保证。

## 4. 生命周期与调度语义

### 4.1 生命周期顺序

- `CreateMachine` 只编译，不触发回调；`Start` 从根到叶调用 Enter，完成后成为 running。
- hybrid 的 Enter 先于子状态 Enter；Logic 先于子状态 Logic；Exit 晚于子状态 Exit。
- 普通兄弟转移：旧活动子树从叶到根 Exit → 更新活动路径 → 新子树从根到叶 Enter。未退出的祖先不重复 Enter / Exit。
- 自转移仅在 `reenter=true` 时执行同样流程，刷新 token 与计时；FromAny 默认跳过目标已活动的候选。
- `Stop` 是立即终止：无视 needsExitTime，按叶到根清理，清空 pending / 事件队列，保留定义和 context。需要平滑结束时，业务先转到终态。
- stopped 可重新 Start，逻辑时钟归零、token 全部更新；faulted 必须 Destroy 后重建。Destroy 同时释放定义、回调引用和实例索引。

### 4.2 一次 Tick

V1 明确采用有界推进：**一棵根实例在一次 Tick 内至多提交一次结构转移**。一次父层转移引起的整条 Exit / Enter 算一次；建立 pending 或逐层传递退出许可不消耗结构转移预算。

1. 检查 running、驱动模式及 busy 锁；推进单调逻辑时间，应用此前已接受的 context 与命令，冻结本步事件批次和数据版本。
2. 检查强制候选，再按根到叶顺序处理普通候选 / pending；选择规则见下文。能完成的转移先提交。
3. 沿提交后的活动路径，按根到叶执行 hybrid / 叶状态 Logic；新进入的状态可以获得本步一次 Logic。祖先回调报错时立即停止向下执行。
4. 检查当前 pending 的 `canExit` 与本步 StateCanExit 信号；若第 2 步尚未提交结构转移，可在此提交一次。此时新进入状态的 Logic 从下一步开始。
5. 结束批次，记录版本变化、轨迹与计数，释放 busy 锁；回调中新提交的普通命令留到下步。

不会在 Enter 中递归连续跳转，也不会重入 Tick。每次调用只推进一步，不因服务器卡顿补跑大量逻辑。

### 4.3 候选优先级与事件消费

按以下顺序形成确定的裁决：

1. `forceInstantly=true` 的已排队请求 / trigger / poll 候选优先于普通候选及 pending；仅检查活动路径上的候选，guard 仍需成立。
2. 同一强制等级内按作用域从根到叶检查；父层候选优先，避免子层行为挡住父层流程结束。
3. 同一作用域：已接受的直接 RequestStateChange 按 FIFO，其后 trigger 按事件 FIFO，最后 poll。同一事件或 poll 集合内按 priority 降序、FromAny 先于具体 from、定义数组顺序选择第一条 guard=true 的候选。
4. 某一作用域存在 pending 时不接受新的普通竞争转移；继续推进该活动子树，让它到达可退出位置。强制转移可以取消受影响的 pending 链，旧许可 token 随之失效。
5. 某个子机正被请求退出时，该机先检查 Exit Transition，再检查普通内部转移。出口未获准时允许内部状态继续前进；出口已选中、正在等待活动子状态许可时，锁定出口，不再选该层其他普通转移。

`priority` 只在上述同一候选集合内比较，不能越过层级、事件顺序或 force 等级。选定转移后不重新运行其 guard；改变事实不会撤回 pending，业务可用显式强制转移取消它。

Trigger 只入队，不同步改变状态。每步最多取队头 32 条；未取出的保留 FIFO。已取出的事件在当前活动路径上至多消费一次，选中并建立 pending 就算消费；没有匹配、guard 全 false 或因 pending 锁定无法处理的事件在本步结束丢弃并计数。不会向未活动分支广播，也不会因 guard 下一步变 true 而重放。回调新产生的事件最早下步参与。建议紧急事实同时保留在 context 中，由强制 poll 保证不会依赖单次事件。

### 4.4 自动驱动与手动驱动

默认 `driver='auto'`、`tickIntervalMs=100`。每端一个调度器，按到期时间管理根实例；空闲 Wait 500ms，有任务时 Wait 到下一到期点，最小 10ms。支持 owner 设置 10–60000ms 间隔，无实例级无限线程。调度器记录 overdue，单轮预算初值 2ms，未执行实例公平延后；单个同步回调无法被此预算抢占。

`driver='manual'` 仅由 owner 调用 Tick，适合确定性验证或业务集中调度。auto 实例拒绝外部 Tick，防止重复推进。`dtMs` 必须是 1–60000 的整数；auto 遇到超长停顿把单步 dt 截到 60000ms 并记录丢弃时长。时间使用逻辑毫秒，不能把游戏计时器原始值作为业务绝对时间；时钟适配层需处理 GetGameTimer 回绕。

## 5. 延迟退出与层级退出

### 5.1 叶状态

`needsExitTime=false` 直接退出。true 时创建唯一 request token，触发一次 OnExitRequest，然后检查 canExit。canExit=true 或 StateCanExit 的有效信号许可该次请求；否则继续执行旧状态 Logic，在每步 Logic 后重新检查。

canExit 省略时，叶状态只能显式发送 StateCanExit。没有 pending 时发送许可返回 `no_pending_exit`，不保存；重新进入同名状态、取消请求或资源重启后的旧 token 返回 `stale_token`。许可只对一个节点、一次激活、一次请求有效。

从 OnExitRequest / OnLogic 回调发送的许可可在本步安全边界使用，但不能在回调栈中立即 Exit。对外部异步结果，业务必须捕获原始 entryToken / exitRequestToken，不能查询新 token 给旧任务“续期”。

### 5.2 嵌套 machine

```mermaid
flowchart TD
    Request[父机选中从子机离开的转移] --> Needs{子机 needsExitTime?}
    Needs -->|否| Exit[叶到根退出活动子树]
    Needs -->|是| Gate{子机出口 guard 满足?}
    Gate -->|否| Logic[继续子机内部推进]
    Logic --> Gate
    Gate -->|是| Child{活动子状态可退出?}
    Child -->|否| Wait[向下请求并等待许可]
    Wait --> Child
    Child -->|是| Ready[向父机报告子机已准备]
    Ready --> Exit
```

子机 `needsExitTime=false` 时父层可以立即退出整个子树，忽略后代等待门槛，但仍执行清理回调。true 时，出口只在父机已有 pending 时有效；选中出口后还要递归等待活动子状态。仅发送子状态 StateCanExit 不能跳过所属子机的出口。

示例：父层 `Engage → Return` 已 pending；Engage 的 Pursue 尚无出口，则继续 Pursue → Secure；Secure 的出口满足，但 needsExitTime=true，须待 Secure 任务完成。准备信号从 Secure 逐级传到 Engage，最终一次提交父层 Return。

出口上 `forceInstantly=true` 仅跳过该出口以下的等待，不自动跳过父机或 hybrid 自身门槛。父层普通转移的 forceInstantly 则跳过其整个退出子树。内部 `$exit` 不产生新活动状态，也不单独调用 Exit 后留下空转子机；实际清理由最终父层提交执行。

### 5.3 HybridStateMachine

hybrid 同时拥有自身回调与内部状态图，用于复用一组子状态共同的准备、巡检和清理逻辑。`needsExitTime=true` 时须同时满足内部出口链与自身许可：

- 自身 canExit 省略时，自身门槛默认已满足；内部出口仍必需。
- 设置 canExit 时须返回 true，或由 hybrid 自身 token 对应的 StateCanExit 许可。
- OnExitRequest 只通知一次；子状态许可不能代替 hybrid 自身许可，反之亦然。

这套 AND 规则为 ExHFSM V1 的明确约定。定义阶段若 machine / hybrid 设置 needsExitTime=true 却没有出口，直接返回 `missing_exit_transition`；条件永不成立导致的运行时死等则展示 pending 时长，默认 10 秒告警，不自动强制退出。

## 6. 公共接口与错误策略

V1 提供以下 13 个 C/S exports，并已同步根 api.md。每端独立，不跨网络调用；子状态与转移由定义一次性提交，不额外发布可变 State / StateMachine 对象。

| Export | 拟定签名 | 成功结果 | 行为 |
|---|---|---|---|
| `CreateMachine` | `(definition: MachineDefinition, options?: MachineOptions)` | `handle: string` | 编译并创建 stopped 实例，不执行回调 |
| `DestroyMachine` | `(handle: string)` | `true` | 必要时立即清理运行中实例，再释放全部记录；旧 handle 失效 |
| `Start` | `(handle: string)` | `true` | stopped → running；重复 Start 返回 invalid_status |
| `Stop` | `(handle: string)` | `true` | 立即终止并保留定义/context；stopped 时幂等，faulted 时保持 faulted |
| `Tick` | `(handle: string, dtMs: integer)` | `true` | 仅手动驱动实例；完成一个逻辑步 |
| `Trigger` | `(handle: string, event: string, payload?: table)` | `true` | 仅 running；表示事件已入队，不保证转移 |
| `RequestStateChange` | `(handle: string, machinePath: string, targetId: string, options?: RequestOptions)` | `true` | 仅 running；目标必须是活动作用域直接子状态；入队后下步按退出协议推进 |
| `StateCanExit` | `(handle: string, statePath: string, entryToken: string, exitRequestToken: string)` | `true` | 仅 running；许可当前节点当前退出请求；在安全边界处理 |
| `SetContext` | `(handle: string, data: table)` | `true` | stopped 时直接替换；running 时入队；faulted 拒绝 |
| `SetTickInterval` | `(handle: string, intervalMs: integer)` | `true` | 仅 auto、非 faulted；更新到期时间，下一次到期从修改时刻计算 |
| `GetSnapshot` | `(handle: string)` | `MachineSnapshot` | owner 读取最近完成步骤的独立副本；含 context |
| `GetGraph` | `(handle: string)` | `MachineGraph` | owner 读取无函数引用的定义图副本 |
| `ListMachines` | `()` | `MachineSummary[]` | 只列当前端当前 owner 的实例，按创建顺序排列 |

创建和查询接口失败返回 `nil, errorCode`，其他接口失败返回 `false, errorCode`。若生命周期回调失败，触发它的 Start / Tick / Stop / Destroy 返回 callback_error；Destroy 即使回调失败仍完成释放。纯验证错误不改变实例。

- `MachineOptions = { label?: string, driver?: 'auto'|'manual', tickIntervalMs?: integer, context?: table, debugContextKeys?: string[] }`；默认 label 使用根 ID、driver=auto、tickIntervalMs=100、context={}、debugContextKeys={}。manual 模式禁止提供 tickIntervalMs。仅此处的 debugContextKeys 控制调试 UI 可见数据。
- `RequestOptions = { forceInstantly?: boolean, reenter?: boolean }`，均默认 false。直接请求不检查图上的 guard，但仍遵守状态范围、退出许可和预算；目标已活动且不 reenter 时幂等成功。该作用域已有 pending 时普通请求返回 pending_transition，force 可替代旧请求。执行前若因其他命令形成竞争，以执行时重检为准。
- `MachineSummary = { handle, label, owner, side, status }`，side 为 client/server，status 为 stopped/running/faulted。
- `MachineSnapshot` 在 Summary 基础上包含 `{ snapshotVersion, graphVersion, tick, nowMs, activePath: string[], context: table, pending: PendingSnapshot[], lastError?: ErrorSnapshot, trace: TraceEntry[] }`；activePath 按根到叶排列且不含根 `/`，未运行时为空。每个 pending 含 machinePath、from、to、transitionId、requestedAtMs、等待节点及其 entryToken/exitRequestToken。直接请求的 transitionId 为保留值 `$request`。
- `MachineGraph = { graphVersion, rootId, nodes: GraphNode[], transitions: GraphTransition[] }`；node 含 path、parentPath、id、label、kind、initial、needsExitTime；transition 含 machinePath 与第 3.3 节所有非函数字段，并用 hasGuard 布尔代替 guard。它不暴露回调引用或源码。
- `ErrorSnapshot = { code, phase, statePath, tick, message }`；`TraceEntry = { sequence, tick, nowMs, kind, statePath?, transitionId?, reason? }`，kind 包括 enter、exit、transition、pending、ready、trigger_dropped、command_dropped、fault。详细 guard 轨迹仅 debug 配置开启后采集。

快照是事实记录，不提供可写句柄代理。StateCanExit 的 token 可从当前回调或 owner 快照获取；token 校验不能替代 owner 校验。

### 6.1 所有权与重入

每个 export 在入口获取真实调用资源并绑定 owner；客户端 owner 只代表本机资源身份，不能授权服务端业务。禁止把 owner 字符串作为可由调用者覆盖的参数。读接口同样只允许 owner；调试服务使用 ExHFSM 内部授权通道读取。

busy 期间，Trigger、SetContext、RequestStateChange 入有界命令队列；StateCanExit 记录经过 token 验证的信号，其余写接口返回 `busy`。GetSnapshot 返回上次完成步骤的快照，GetGraph 返回不可变图。禁止跨实例回调递归执行 Start / Stop / Tick / Destroy，返回 `callback_reentry`，避免 A → B → A；跨实例事件可以排队。

已接受的普通命令最早下步生效；入队不代表未来 guard 成立或状态已转换。执行时重检目标作用域和激活 token，不再适用则丢弃并在 trace 中记录 `stale_command`。同一步多个 SetContext 按接收顺序覆盖，最后一个生效。

### 6.2 校验与回调故障

创建时一次性验证节点类型、ID、初态、转移引用、事件字段、回调类型、出口规则与结构上限，失败不留下半成品实例。定义接受函数引用时兼容 Cfx 的可调用代理表示，不能只用 `type(value)=='function'` 判断；需在适配层通过跨资源验证用例确认。

参数错误和业务失败使用 `nil/false, errorCode`，不主动抛 Lua 异常。错误码分为：invalid_argument、invalid_definition、missing_exit_transition、limit_exceeded、not_owner、invalid_handle、invalid_status、wrong_driver、busy、callback_reentry、pending_transition、queue_full、inactive_scope、no_pending_exit、stale_token、callback_error。

guard / canExit 返回非布尔、任意生命周期回调抛错或 yield 均视为 callback_error，实例进入 faulted，停止调度、取消队列和 token；记录 path、phase、错误摘要。以进入记录栈做尽力清理，已开始 Enter 的节点也纳入补偿 Exit，已开始 Exit 的节点不再次调用。清理失败继续清理其他节点，保留首个故障并记录附加错误；不能保证撤销回调已经产生的外部副作用。

回调适配器需要单次 resume 检测 yield 并废弃挂起协程，同时 busy 锁跨回调持有；这是实现前必须在真实 Cfx 跨资源函数引用上验证的技术项。若 Cfx 边界无法可靠识别 yield，不能宣称已具备隔离保证，须先调整回调适配方案。忙循环无法抢占，可信业务资源仍需遵守同步短回调约定。

### 6.3 生命周期清理

owner 停止时清除其全部实例、函数引用和调试订阅；此时不能依赖已停止资源的回调成功，内部清理须无条件完成。ExHFSM 停止时清空调度器与 UI 焦点；重启后不自动恢复实例或回调。

## 7. 配置、目录和依赖

实现结构如下：

```text
ExHFSM/
  PLAN.md / DESIGN.md
  fxmanifest.lua
  config/shared.lua            # 限额、调度、调试默认关闭
  config/server.lua            # ACE、订阅与服务端推送限制
  shared/core/                # 定义校验、状态树、转移、退出协议、时钟、trace
  shared/runtime.lua          # 实例注册、所有权、命令队列与公开 exports
  client/main.lua              # 客户端调度及停止处理
  client/debug.lua             # NUI 桥接、焦点、客户端快照
  server/main.lua              # 服务端调度及停止处理
  server/debug.lua             # ACE、会话、只读快照
  web/src/                    # React + TypeScript + Vite
  web/dist/                   # 生产 ui_page 与构建资产
  examples/                   # 独立 opt-in 演示资源，不随生产脚本通配加载
  tests/                      # 纯 Lua 确定性用例与跨资源验收资源
```

纯 core 不调用 FiveM globals；时间、函数调用与日志通过适配层注入，不对外导出全局类。按仓库规范复用 ox_lib 基础能力，manifest 明确加载顺序，生产 `ui_page 'web/dist/index.html'`，禁止本机端口。ExHFSM 运行时仅计划依赖 ox_lib，纯内核测试不需要它；其他资源的依赖与接入安排不属于本计划。

| 配置 | 初始建议值 | 行为 |
|---|---|---|
| 最大层级 / 节点 / 转移 | 16 / 256 / 1024（每实例） | 创建时拒绝超额 |
| 每 owner / 每端实例上限 | 128 / 1024 | 创建时拒绝，后续实测调优 |
| 事件队列 / 命令队列 | 各 128（每实例） | 满时拒绝新请求，不能静默覆盖 |
| 每 Tick 事件批次 | 32 | 防止事件洪泛占满调度器 |
| context / payload 大小 | 16KiB / 4KiB | 编码后测量；嵌套深度最多 8 |
| 实例 trace 环 | 256 条 | 覆盖最旧记录；默认关闭详细 guard 轨迹 |
| pending 告警 | 10000ms | 仅告警；不自动 force |
| debug 推送上限 | 5Hz / 选中实例 | 仅变化推送 |

无数据库和 SQL migration。性能只设测量计划，不预先承诺可支持的实例数量；主要成本预计来自跨资源回调、guard 与快照编码。

## 8. 调试可视化

V1 使用独立模态 NUI 调试器，打开后获得焦点，ESC 关闭并释放。它不属于常驻 HUD overlay。以 `/exhfsm` 入口列出有权限查看的本端 / 服务端实例：侧栏显示 owner、label、status；主体显示嵌套状态图、活动路径、待转移虚线与出口；详情显示 tick、逻辑时间、pending 时长、最近异常及环形轨迹。

图由 GetGraph 数据绘制，稳定布局按定义顺序；活动与 pending 高亮由 GetSnapshot 更新。缩放、平移、展开子机、筛选 owner、复制脱敏快照为只读操作。V1 不提供远程 Trigger、强制跳转、运行时执行代码、暂停或修改 context 按钮。

服务端使用 ACE `exhfsm.debug`；即使客户端伪造 UI 状态也必须逐请求校验 player source、ACE、参数类型、实例存在性与订阅上限。debug 默认关闭，服务端禁用时不创建网络订阅。客户端本地调试入口也使用服务端授权会话，但这不把客户端变为可信环境。

拟用内部通道：`ExHFSM:server:debugSubscribe`、`ExHFSM:server:debugUnsubscribe`、`ExHFSM:client:debugSnapshot`。这些不是公开跨资源 API，仅传序列化图与快照，不接受机器定义、函数、context 写入或业务触发器。会话使用随机 ID 与递增 sequence，拒绝旧会话消息；断线、权限撤销、实例销毁、关闭面板和资源停止时解除订阅。检查权限的间隔不超过 1 秒，推送前再次校验。

默认不传 context、完整事件 payload、玩家标识或回调源码；owner 可在创建时通过 `debugContextKeys` 显式允许显示顶层 context 键，仍受大小限制。最多 1 个选中实例 / 玩家、8 个同时订阅者 / 服务端，单玩家请求最多 5 次/秒；大图采用带总大小上限的分块协议，单块最多 16KiB、每次图总量最多 256KiB。graphVersion 变化才重传图，snapshotVersion 变化才更新状态；时间展示在前端推算，不为计时器每帧发包。

NUI 请求必须使用 `GetParentResourceName()`；浏览器开发 mock 共用真实消息类型与 schema。布局按视口弹性伸缩，验收 1920×1080、2560×1440、3840×2160 的图形定位、滚动与点击坐标。

## 9. 状态机调用示例

以下为手动驱动示例；仅用布尔事实演示层级、Hybrid、延迟退出与强制 FromAny，不调用其他模块。完整 opt-in 演示位于 examples/ExHFSMExample。

```lua
local hfsm = exports.ExHFSM
local definition = {
    id = 'Incident', kind = 'machine', initial = 'Patrol',
    states = {
        { id = 'Patrol', kind = 'state' },
        {
            id = 'Engage', kind = 'hybrid', initial = 'Pursue', needsExitTime = true,
            onEnter = function(ctx) print('engage', ctx.handle) end,
            onLogic = function(ctx) -- 该子树共用的业务巡检，不得 Wait
            end,
            onExit = function(ctx) print('leave engage', ctx.reason) end,
            states = {
                { id = 'Pursue', kind = 'state' },
                {
                    id = 'Secure', kind = 'state', needsExitTime = true,
                    canExit = function(ctx) return ctx.data.secured == true end,
                },
            },
            transitions = {
                { id = 'arrived', kind = 'poll', from = 'Pursue', to = 'Secure',
                  guard = function(ctx) return ctx.data.arrived == true end },
                { id = 'release', kind = 'poll', from = 'Secure', to = '$exit' },
            },
        },
        { id = 'Return', kind = 'state' },
        { id = 'Dead', kind = 'state' },
    },
    transitions = {
        { id = 'detect', kind = 'trigger', event = 'suspect_seen', from = 'Patrol', to = 'Engage' },
        { id = 'finish', kind = 'trigger', event = 'finish', from = 'Engage', to = 'Return' },
        { id = 'death', kind = 'poll', from = '*', to = 'Dead', forceInstantly = true,
          guard = function(ctx) return ctx.data.dead == true end },
    },
}

local handle, err = hfsm:CreateMachine(definition, {
    label = '状态机示例', driver = 'manual',
    context = { arrived = false, secured = false, dead = false },
})
assert(handle, err)
assert(hfsm:Start(handle))
assert(hfsm:Trigger(handle, 'suspect_seen'))
assert(hfsm:Tick(handle, 100)) -- /Engage/Pursue
assert(hfsm:Trigger(handle, 'finish'))
assert(hfsm:Tick(handle, 100)) -- 父机 pending；Pursue 尚无出口
assert(hfsm:SetContext(handle, { arrived = true, secured = false, dead = false }))
assert(hfsm:Tick(handle, 100)) -- /Engage/Secure；父机继续等待
assert(hfsm:SetContext(handle, { arrived = true, secured = true, dead = false }))
assert(hfsm:Tick(handle, 100)) -- /Return
local snapshot = assert(hfsm:GetSnapshot(handle))
assert(snapshot.activePath[1] == '/Return')
assert(hfsm:DestroyMachine(handle))
```

若业务任务用 OnExitRequest 异步收尾，捕获 `ctx.statePath`、`ctx.entryToken`、`ctx.exitRequestToken`，任务完成后调用 StateCanExit；收到 stale_token 就丢弃结果。state 自身逻辑完成不等于已有退出请求。

## 10. 实施顺序与验收

| 阶段 | 交付物 | 通过条件 |
|---|---|---|
| 0：Cfx 接口验证 | 两个最小测试资源 | 嵌套定义携带函数引用、调用 owner 身份、回调异常/yield 检测、资源停止后失效均有实测结果 |
| 1：纯 Lua 内核 | 编译器、状态、转移、层级、退出、Hybrid | fake clock 与顺序日志覆盖下表语义，不需要启动 GTA |
| 2：运行时集成 | 13 exports、双端实例、调度器、清理 | 客户端/服务端调用链、重启、owner 隔离、手动/自动驱动全部通过 |
| 3：调试器 | React/TS/Vite、只读协议、图与轨迹 | lint/build、开发 mock、真实 NUI、ACE 和三档分辨率验收 |
| 4：独立 HFSM 示例 | 仅使用模拟数据的 opt-in 演示 | 延迟退出、事件竞争、异步旧信号与重启的结果和计划一致 |

核心验收必须包含：

1. 初态 Enter、一次 Logic、兄弟与自转移的精确调用顺序；inactive 状态不收到回调。
2. 同 priority / 不同 priority、FromAny、父子冲突、force 与 trigger/poll 同时成立，结果与规则一致。
3. guard=false 不转移；缺省 guard=true；非布尔与抛错使实例 faulted，并隔离其他实例。
4. Trigger 不立即转移、FIFO、一次消费、未匹配丢弃、回调触发下步执行、队列满显式失败。
5. needsExitTime=false 立即退出；true 时旧状态继续 Logic，OnExitRequest 不重复；无 pending 信号无效。
6. 旧 entry / request token、重复许可、重新 Start 后迟到异步完成不会推进新状态。
7. 三层机出口逐层等待；缺少出口定义失败；出口 guard=false 时仍允许内部推进；没有父 pending 时出口无效。
8. Hybrid Enter/Logic/Exit 顺序、自身门槛与内部出口 AND 语义、force 的作用范围。
9. A→B→A 无条件循环每步仅一次提交；OnEnter 产生事件不会递归；并发调用和跨实例重入被阻止。
10. Stop / Destroy / fault 各阶段清理顺序与计数；Enter 部分失败补偿；owner 停止时不残留引用。
11. 相同输入与 dt 序列产生相同活动路径及 trace；忽略非确定性的 handle/token 文本与 wall-clock 指标。
12. 非 owner、不同端、伪造句柄、过量实例、非法定义、超大 payload 和旧 debug 会话均被拒绝。
13. 统计 100 / 500 / 1000 根实例的调度耗时、回调次数、内存和丢帧，比较 debug 关闭/打开；配置不足导致拒绝也记入结果，不跳过限额伪造容量。

实现已同步 api.md 与 cfg/npc.cfg，不实施其他业务模块接入。上述验收项的实际结果和未覆盖的实机项目统一记录于 VALIDATION.md；不把未执行的项目记为通过。
