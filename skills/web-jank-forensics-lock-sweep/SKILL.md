---
name: web-jank-forensics-lock-sweep
description: 排查本地 Web 服务（如 DSH 3080）全局间歇卡顿、并清扫陈旧锁残骸时使用：E0 三板斧端到端取证（curl 计时 → 浏览器 resource timing → netstat 并发池）后按严格判据清扫 *.lock 门文件。触发词：任务类=全局卡顿取证、端到端计时、并发池饥饿诊断、锁残骸清扫、只读排障、防复发挂计划任务；症状类=全功能间歇排队转圈几十秒、CPU/内存/事件循环/渲染探针全绿、固定 N 秒超时后报错、502、ESTABLISHED 连接堆满、探针 max 上万毫秒、重启才恢复；工件类=curl.exe --noproxy 输出、performance.getEntriesByType('resource')、netstat 计数、diag-eventloop-probe.cjs、diag-concurrency-probe.cjs、*.lock/*.lock.acquire、DSH-fix-stale-locks.ps1。不含：启动端口占用与孤儿进程（用 dsh-startup-eaddrinuse-orphan）；补丁静默不生效（用 plugin-patch-callsite-diagnosis）；证据归属与时间线核对（用 evidence-attribution-falsification）。
---

# Web 本地服务全局卡顿取证与锁残骸清扫（E0 三板斧）

> 来源注：适用项目 `dsh`（`<DSH_ROOT>`）；2026-10-10 由 dsh-auto-memory 导出技能 `mem-skill-web-e0-ad98872c7a57` 改名接管，附带的诊断脚本以 <DSH_ROOT>\tools\ 现存版本为准。项目不符时只作思路参考，不直接套用路径与判据；涉及删除动作先向用户复述确认。

## 何时适用

- 症状：本地 Web 服务（如 DSH 3080）所有功能间歇性排队/转圈几十秒，但 CPU/内存/事件循环/渲染探针全绿
- 全程只读取证：禁止对跑着服务的 node 宿主进程 Stop-Process

## 步骤

1. curl.exe -s --noproxy '*' -m 15 -w "HTTP %{http_code} time=%{time_total}s" 逐个打可疑接口，记录「固定超时秒数+响应体错误码」（如 config-lock-timeout/HTTP 500）
2. 浏览器控制台 performance.getEntriesByType('resource') 取 resource duration，与服务端 handler 实际耗时对比：服务端 ms 级、浏览器几十秒 = 请求在连接池排队
3. netstat 数浏览器到服务端口的 ESTABLISHED 连接，贴近 HTTP/1.1 同源 6 条上限即池饥饿；同时排查高频轮询者（2s 级）与长轮询/SSE（用 initiatorType==='eventsource' 计数定罪，不凭代码嫌疑）
4. node <DSH_ROOT>\tools\diag-eventloop-probe.cjs 60 排除服务端事件循环尖刺；node <DSH_ROOT>\tools\diag-concurrency-probe.cjs 50 用 8 并发轮把隐形 await 超时放大成肉眼可见的固定秒数
5. 若出现固定超时+明确错误码：Get-ChildItem 递归搜 *.lock / *.lock.acquire（排除 node_modules），Get-Content 读锁内容取 pid，Get-Process -Id 判属主死活
6. 按严格判据清扫（未列情形一律保留）：门文件 mtime>30s 删、≤30s 留；锁文件内容恰为 pid+host 两键、host=本机、pid 已死→删，任一不满足→留；其它锁体系文件（如 task-board ledger-v2.lock，102 字节无 {pid,host} 结构）禁删
7. 删残骸后不重启服务立即复测：原固定超时接口应降到 ms 级 200，并发探针每轮 max 应降到亚秒
8. 把清扫脚本挂启动自检防复发（本机 <DSH_ROOT>\DSH-fix-stale-locks.ps1 -Silent，已含上述判据且四场景假文件测试通过）

## 检查点

- [ ] 时间线三点对齐：残骸 mtime、服务重启时刻、故障发生时刻，不对齐不得下结论
- [ ] 怀疑对象漂移时（连接池未满则交互恢复）优先复查资源池，而非追某段代码

## 成功判据

- 修复前能复现「固定 N 秒超时+明确错误码」签名，修复后同接口 ms 级 200
- 并发探针每轮 max 从固定超时值（如 10355ms）降到亚秒（如 665–693ms）
- 原排队 UI 功能（文件树展开/切模型/插件列表）恢复 ≈1s

## 回滚

- 删除前记录锁文件原内容与 mtime；活锁被误删时持锁进程会重建锁文件，无需额外恢复
