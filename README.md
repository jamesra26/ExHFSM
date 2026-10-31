# ExHFSM

纯 Lua 层级状态机，客户端/服务端独立实例，支持 Hybrid、轮询/事件转移、FromAny、延迟退出、嵌套出口、自动/手动调度，以及只读 React 调试器。

## 启动

依赖 `ox_lib`；生产 NUI 已构建到 `web/dist`。仓库 `cfg/npc.cfg` 已加入 `ensure ExHFSM`。部署时确认实际加载的 cfg 使用此版本；资源名须保持 `ExHFSM`。

业务资源的 `fxmanifest.lua` 加入 `dependency 'ExHFSM'`，在同端调用：

```lua
local hfsm = exports.ExHFSM
local handle, err = hfsm:CreateMachine({
    id = 'Example', kind = 'machine', initial = 'Idle',
    states = {
        { id = 'Idle', kind = 'state' },
        { id = 'Working', kind = 'state', onEnter = function(ctx)
            print('working', ctx.data.jobId)
        end },
    },
    transitions = {
        { id = 'begin', kind = 'trigger', event = 'begin', from = 'Idle', to = 'Working' },
    },
}, { context = { jobId = 'example' } })
assert(handle, err)
assert(hfsm:Start(handle))
assert(hfsm:Trigger(handle, 'begin')) -- 下一个自动 Tick 才转移
-- 完成后由同一资源调用 hfsm:DestroyMachine(handle)。
```

13 个接口、返回类型及错误码见根 [api.md](../../../api.md) 的 ExHFSM 段；精确时序见 [DESIGN.md](DESIGN.md)。状态/转移 ID 只允许 1–64 个字母、数字、下划线或连字符；其它字符串长度按 UTF-8 字节限制。

## 退出与回调

每 Tick 最多一次结构转移。普通回调必须同步且短小，不能 Wait/yield；异步任务放在业务资源，使用 Trigger/SetContext 提交结果。`ctx.data` 是独立快照，不能通过修改它更新 context。

延迟退出使用 `needsExitTime=true`。叶状态省略 canExit 时须显式许可；machine/hybrid 必须定义 `$exit` 转移，只有父级已请求退出时出口才参与选择。Hybrid 自身门槛与内部出口同时满足才能退出。许可须携带任务开始时捕获的 `statePath`、`entryToken`、`exitRequestToken`，不能为旧任务查询新 token。

跨资源 Cfx 回调支持函数引用代理；检测异常和 Wait 时实例 faulted、清理一次、停止调度。owner VM 中已开始的异步续体无法撤销，其外部副作用也不能回滚。不要依赖该检测作为不可信业务代码的沙箱；忙循环不能抢占。owner 停止自动释放其所有实例；ExHFSM 重启需要业务重新创建。

## 调试

1. 将 `config/shared.lua` 的 `debug` 改为 true，重启资源。
2. 按服务器现有权限模型授权，例如 `add_ace group.admin exhfsm.debug allow`。
3. 游戏内 `/exhfsm` 打开，ESC 关闭。客户端本地实例也必须先取得服务端授权会话。

每玩家选择一个实例，最多 8 个订阅者，5Hz 更新。没有 Trigger/改 context 等写入按钮。默认 context 不可见；创建实例时通过 `debugContextKeys` 指定允许显示的顶层键。错误详情、事件 payload、退出 token 不传 UI。权限撤销、断线、关闭、实例销毁和资源停止会清理订阅。

状态图支持拖动、缩放、展开/折叠与转移悬停详情；定义顺序决定布局。复制的是脱敏快照。

## 开发与验证

```powershell
Set-Location -LiteralPath '…/resources/[ex]/[NPC]/ExHFSM/tests'
npm ci --cache .cache
npm test
npm run benchmark

Set-Location -LiteralPath '../web'
npm ci --cache .cache
npm run lint
npm run build
npm run dev -- --port 5198 --strictPort
# 另一个终端：npm exec -- vite preview --host 127.0.0.1 --port 5199 --strictPort
# 第三个终端：node ../tests/ui.mjs
```

`tests/run.mjs` 使用 Wasmoon Lua 5.4，无需安装系统 Lua。浏览器测试使用本机 Chrome，依次覆盖三档分辨率。mock 与真实消息共用 Zod schema，仅 Vite 开发模式启用；生产从 dist 加载，不依赖本机端口。

真实 Cfx 验证：先把 `tests/cfx/ExHFSMObserver`、`tests/cfx/ExHFSMProbe` 复制或映射到独立的 resource 目录，再依次 ensure 两者，之后停止 Probe，检查 C/S 日志。FiveM 不会自动扫描已存在 manifest 的 ExHFSM 目录内部的嵌套资源。测试会故意抛错与 Wait，日志中的 intentional probe error 是故障测试输入。不要在生产自动加载测试资源。隔离服务端脚本 `tests/isolated-server.ps1 -LicenseConfig <本机已有的server.cfg>` 自动建立测试目录映射，只绑定 127.0.0.1:32190，复用本机凭据完成 Cfx 认证，结束后清除临时配置中的凭据；不修改真实服务器 cfg。

`examples/ExHFSMExample` 为 opt-in 业务示例，使用模拟数据验证层级退出、旧异步许可、重启和强制转移。终态保留到资源停止，方便观察。验收记录与限制见 [VALIDATION.md](VALIDATION.md)。
