# ExHFSM V1 验证记录

日期：2026-09-19。实现、服务端实测和离线验收已完成；下列客户端实机项目仍待执行，不能据此宣称全部游戏内验收通过。

## 已执行

| 范围 | 结果 |
|---|---|
| Lua 5.4 语法 | 全部生产、示例及测试 Lua 文件通过 `tests/syntax.mjs` |
| 纯 Lua 核心 | 27 组通过：顺序、优先级、事件 FIFO、一次转移预算、三层出口、Hybrid AND 门槛、许可锁存、取消/重入 token、故障补偿、配额、所有权、数据副本、调度时钟与重放 |
| 服务端调试协议模拟 | 3 组通过：默认禁用、ACE、8 会话上限、5 次/秒限流、旧会话/序号、授权撤销、图分块上限、脱敏、按变化推送、销毁清理 |
| 客户端 NUI 桥模拟 | 3 组通过：授权前不开放、会话超时、旧授权拒绝、本地数据脱敏、序号拒绝、焦点清理、非法分块拒绝 |
| 真实 FXServer 启动 | 本机 FXServer + 实际 ox_lib 3.30.6，在隔离目录、127.0.0.1:32190 启动 ExHFSM、Probe、Observer、Example 成功 |
| 真实服务端跨资源调用 | 嵌套函数引用、ctx.owner/GetInvokingResource、读写 owner 隔离、生命周期重入拒绝、重新 Start、销毁句柄、nil/error 双返回均通过 |
| 真实服务端故障/调度 | 回调抛错、Wait 检测、faulted 不恢复、自动调度推进、auto 拒绝外部 Tick、修改 interval、owner 停止释放均通过 |
| 独立示例 | 延迟退出、旧异步信号、重启、强制 poll 胜过 trigger 通过 |
| React/TypeScript/Vite | `npm run lint` 与 `npm run build` 通过；dist 已生成，相对资产路径 |
| 浏览器 1920×1080 / 2560×1440 / 3840×2160 | Chrome 自动检查布局边界、缩放、折叠、筛选、ESC 关闭通过；1080p 与 4K 截图人工视觉检查通过 |
| 生产 dist 浏览器验证 | 默认隐藏、真实 schema 消息显示、GetParentResourceName 定位 select/close 请求通过 |
| 变更检查 | 本次修改的 api.md/cfg/npc.cfg 无 whitespace 错误；全仓检查发现既有 STRUCTURE.md 末尾空行，未修改该文件 |

服务端日志位于本地 gitignored 的 `tests/artifacts/runtime/stdout.log`。测试主动制造的 `intentional probe error` 是预期输入；之后必须出现 PASS。隔离进程已正常退出，临时配置中的本机凭据已清除。没有启动或重启正式服务器。

## Cfx 适配结论

1. Cfx 传递的回调为 `__cfx_functionReference` 代理表，定义编译器通过适配层接受它。
2. 直接调用代理会等待异步返回；适配器改用原始函数引用调用，遇到 `__cfx_async_retval` 立即报告 callback_error，不注册恢复状态机的 continuation。
3. 实测 owner 中的 `Wait(25)` 之后仍会继续执行，但实例保持 faulted。**检测不是取消远端协程，也不是业务副作用回滚。**调用者必须遵守同步回调约定。
4. 默认 MessagePack without_hole 模式让 `nil, errorCode` 被编码为稀疏 map，调用端可能收到 nil/nil。ExHFSM VM 内启用 with_hole 后实测保留双返回，不修改其它资源的序列化配置。

实现依据本机 Cfx Lua scheduler，并核对 [Cfx scheduler 源码](https://github.com/citizenfx/fivem/blob/master/data/shared/citizen/scripting/lua/scheduler.lua) 与 [MessagePack 源码](https://github.com/citizenfx/fivem/blob/master/data/shared/citizen/scripting/lua/MessagePack.lua)。客户端使用同一适配器，但仍须在客户端实际运行 Probe 验证。

## 离线性能基线

环境：Windows、Node 25.6.1、Wasmoon 1.16.0 / Lua 5.4 WASM。每实例两个叶节点、一个空闲状态 OnLogic；50 步，每步模拟 100ms。按每 owner 128 的真实默认限额分布到多个模拟 owner，没有修改限额。debug 模式每两步为最多 8 个订阅者复制并编码快照。

本基线使用固定 fake clock 测确定工作量；**轮内 fake clock 不前进，所以这里测的是完整 sweep，不是生产 2ms 预算切分后的调度帧**。调用为本地 Lua，不含真实跨资源调用/网络/CEF。`>16.67ms` 是离线测量阈值计数，不是游戏丢帧数。WASM 的 os.clock 分辨率为毫秒；debug 开启数据略低属于单次测量噪声，不能解释为性能提升。

| debug | 请求/接受/拒绝 | 回调次数 | 总耗时 ms | 平均 sweep ms | 最大 sweep ms | >16.67ms 步数 | 内存增量 KiB |
|---|---|---:|---:|---:|---:|---:|---:|
| 关 | 100/100/0 | 5000 | 100 | 2.00 | 4 | 0 | 761.3 |
| 关 | 500/500/0 | 25000 | 607 | 12.14 | 17 | 1 | 6149.2 |
| 关 | 1000/1000/0 | 50000 | 1205 | 24.10 | 35 | 50 | 8323.8 |
| 开 | 100/100/0 | 5000 | 94 | 1.88 | 3 | 0 | 1422.6 |
| 开 | 500/500/0 | 25000 | 574 | 11.48 | 15 | 0 | 6751.3 |
| 开 | 1000/1000/0 | 50000 | 1176 | 23.52 | 31 | 49 | 9192.5 |

单一 owner 请求 1000 个实例：接受 128、拒绝 872，符合配额。内存增量为采样时 Lua GC 堆差值，包含尚未回收的临时对象。该基线不能承诺支持 1000 个真实游戏业务实例。生产调度器使用单调 wall clock、2ms 轮次预算与到期顺序，单回调不能抢占。

## 待游戏内验收

- 启动 ExHFSMProbe/ExHFSMObserver，核对客户端侧函数引用、Wait/抛错、owner 隔离与停止清理 PASS。
- 真实 FiveM NUI 的 ACE 授权、ESC 焦点释放、服务器权限撤销、断线/重连与资源重启。
- GTA 实际三档分辨率的滚动、点击、剪贴板与窗口缩放；浏览器结果不能替代 CEF/游戏输入验证。
- 真实 100/500/1000 实例工作负载、跨资源回调、网络订阅打开/关闭、resmon/profiler 和游戏丢帧；达到配额时如实记录拒绝。

重现命令见 README。没有引入数据库、游戏实体、玩家控制、其他 NPC 模块适配或公开网络写接口。
