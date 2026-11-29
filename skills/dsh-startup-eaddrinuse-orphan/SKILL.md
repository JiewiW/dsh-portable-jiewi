---
name: dsh-startup-eaddrinuse-orphan
description: 排查 DSH 启动报 "2 required plugins did not activate" / listen EADDRINUSE 127.0.0.1:3080 / 多个 Plugins waiting for services 级联 pending，或双击 DSH.ps1 无反应、后台有无窗口 node 孤儿进程占用 3080 端口时使用。触发词：DSH 启动失败、EADDRINUSE、3080 端口被占用、重复启动、required plugins did not activate、Plugins waiting for services、插件 pending、webserver (required)、孤儿进程、detached 无窗口残留、父进程不存在、semantic-js-worker、401 健康探测、502 代理劫持、--noproxy、DSH.ps1、-PortConflict、-KeepOrphanChildren、端口预检、verify-port-precheck.ps1、WaitForExit InvalidOperationException、改代码测试结果不变。
---

# DSH 启动 EADDRINUSE 与孤儿进程排障手册

> TL;DR：`EADDRINUSE 3080` + `required plugins did not activate` + 一长串 `Plugins waiting for services` 是**同一个根因**——已有 dsh 实例占着端口，后面的 pending 全是级联，不逐个查插件。先 netstat 找占用 PID → CIM 查 CommandLine 认自己人（同时含 `dsh` 和 `bin.js`）→ 查其父 PID 是否存在：父不在 = 孤儿，工具侧「先子后父」终止；父在 = 活实例，复用或问用户，不许默认杀。健康探测返回 **401 是健康**，502 是代理劫持假象（必须 `--noproxy '*'`）。

## 症状速查表

| 症状 | 判定 | 动作 |
| --- | --- | --- |
| 启动报 `listen EADDRINUSE 127.0.0.1:3080` + `2 required plugins did not activate` | 旧实例占端口，单一根因 | 走 PC-R2 查占用者身份，不重装/不逐个查插件 |
| 一长串 `Plugins waiting for services`（webServer/webRuntime 缺失） | 级联连带现象，不是 N 个独立故障 | 只处理端口根因，插件会随 webserver 恢复 |
| 端口被占但桌面/任务栏看不到任何 DSH 窗口 | 启动窗口早关、node detached 成孤儿 | 查父 PID（PC-R3），父不在则工具侧终止 |
| 占用进程的父 PID `Get-Process` 查不到 | 孤儿残留，可安全清理 | 先子后父 Stop-Process（PC-R5） |
| 占用进程的父 PID 健在 | 有人正在用的活实例 | 不许默认杀；复用浏览器访问或问用户 y/N |
| 健康探测返回 401 | **服务健康**（鉴权正常拒绝） | 直接复用该实例，不要重启 |
| 健康探测返回 502 / 连到 9046 代理 | 代理劫持，不是 dsh 故障 | curl.exe 加 `--noproxy '*'` 重测 |
| 占用者 CommandLine 不含 dsh/bin.js | 是别的服务占了 3080 | 只报告不动手，交用户决策 |
| bash 里调 powershell 报 "Invoking PowerShell from Bash bypasses PowerShell security checks" | 环境安全策略拦截 | 全部进程/端口操作改用 pwsh 工具（PC-R8） |
| 改了 DSH.ps1 预检逻辑但 AST 单测结果纹丝不动 | 测的是手工复制的旧副本或 $wanted 漏列函数 | 按 PC-R9 先查抽取清单 |

## 规则

### PC-R1 EADDRINUSE + required plugins did not activate = 单一根因，不排查插件
做法：见到 `listen EADDRINUSE 127.0.0.1:3080`、`webserver (required)` 激活失败、随后多个 `Plugins waiting for services`（实测 17 个）时，立即立假设"已有 dsh 实例占着 3080"，直接进入 PC-R2。
条件：双击 `DSH.ps1` 或任何方式启动第二个 dsh web 实例。
后果：把级联 pending 当独立故障逐个排查，会浪费整轮工作且结论全错；webserver 绑定失败 → webServer/webRuntime 服务缺失 → 依赖它们的插件全部 pending，是一棵树不是一片故障。

### PC-R2 只认 LISTENING + CommandLine 双词认自己人，别人只报告不动手
做法：
```powershell
# 1) 找占用 PID（最后一列）；只认 LISTENING，不碰 TIME_WAIT 等行
netstat -ano | Select-String ':3080\s+.*LISTENING'
# 2) 查身份：CommandLine 必须同时含 dsh 和 bin.js（典型：node.exe ... @deepseek-ai/dsh/lib/bin.js web --port 3080）
$occupier = Get-CimInstance Win32_Process -Filter 'ProcessId=<占用PID>'
$occupier | Select-Object ProcessId,ParentProcessId,CreationDate,CommandLine | Format-List
```
本地地址需精确匹配 `127.0.0.1` / `0.0.0.0` / `::`。CommandLine 与 CreationDate 用于确认是不是早先启动的自己人；健康实例应直接复用，不无脑重启。
条件：任何端口占用排查。
后果：凭"占着 3080"就杀，可能误杀别的服务；凭 TIME_WAIT 行动手会杀错对象。

### PC-R3 父 PID 是否存在是孤儿/活实例的唯一判据
做法：
```powershell
Get-Process -Id $occupier.ParentProcessId -ErrorAction SilentlyContinue
```
父 PID 查不到 = 启动它的 PowerShell 窗口已关闭、node detached 留存的**孤儿**（界面无窗口、用户无法手动关），可安全工具侧清理；父 PID 健在 = **活实例**，可能有未结束会话，禁止默认杀——先按 PC-R4 确认健康后复用，或询问用户（DSH.ps1 活实例分支为 Read-Host y/N）。
条件：确认占用者是 dsh 自己人之后。
后果：杀活实例会打断别人正在跑的会话；把孤儿当活实例则问题永远无法自愈。

### PC-R4 健康探测口径：401 = 健康，502 = 代理劫持
做法：
```powershell
curl.exe -s --noproxy '*' -o NUL -w '%{http_code}' http://127.0.0.1:3080/
```
`401` = 服务在跑且鉴权正常拒绝，**是健康**，浏览器带 token 访问即可；`000`/连接失败才是没起来；`502` 且走了 `127.0.0.1:9046` 类代理 = 请求被本地代理劫持，必须加 `--noproxy '*'` 重测（用 curl.exe 避免 curl 别名歧义）。
条件：判断"这个实例到底活着没"。
后果：把 401 当故障会误杀健康实例；不加 --noproxy 会把代理问题误诊成 dsh 问题。

### PC-R5 终止顺序：先子后父、温和终止、轮询确认，禁用 WaitForExit
做法：
```powershell
# 1) 查子进程（auto-memory 会拉起 semantic-js-worker.js，父退出可能被重拉）
Get-CimInstance Win32_Process -Filter 'ParentProcessId=<父PID>' | Select-Object ProcessId,Name,CommandLine
# 2) 先子后父；温和 Stop-Process 即可，先不要 -Force
Stop-Process -Id <子PID1>,<子PID2>
Stop-Process -Id <父PID>
# 3) 轮询确认（短轮询，单次不超过等待纪律上限）
foreach ($i in 1..15) {
  if (-not (Get-Process -Id <PID> -ErrorAction SilentlyContinue)) { break }
  Start-Sleep -Milliseconds 200
}
# 4) 仍在再 -Force
```
进程在查询后已自行退出 = 成功，计为终止完成。**禁用 `$proc.WaitForExit(3000)`**：进程若在 Get-Process 之后、Stop-Process 生效前退出，WaitForExit 抛 InvalidOperationException，被 catch 吞掉后计数分支永远执行不到（实测表现为"已终止 0 个进程"）。全程只用精确 PID，禁止按 CommandLine 通配批量杀（参见 cleanup-exit-code-forensics CE-R1）。
条件：清理孤儿进程树。
后果：先杀父会留下/重拉 worker；WaitForExit 竞态造成"报错被吞、返回空值"的假失败。

### PC-R6 杀后双项核验，不以"命令没报错"当成功
做法：终止后必须同时确认 ①端口释放 ②无残留 dsh node 进程：
```powershell
netstat -ano | Select-String ':3080\s+.*LISTENING'   # 期望无输出
Get-CimInstance Win32_Process -Filter "Name='node.exe'" |
  Where-Object { $_.CommandLine -match 'dsh.*bin\.js' } |
  Select-Object ProcessId,CommandLine                 # 期望无输出
```
node 关 socket 有延迟，端口释放最多等约 8 秒（短轮询，遵守等待纪律）。
条件：任何终止动作之后。
后果：不核验就重启，可能再次 EADDRINUSE 并误判清理无效。

### PC-R7 根治入口：DSH.ps1 第 3 节「端口预检（孤儿清理）」
事实与用法（路径以实测为准）：
- 脚本：`<HOME>\Desktop\DSH.ps1`；改造前备份：同目录 `DSH.ps1.bak-before-orphan-fix-20261006`。
- 预检插在落点检查之后、自检之前；核心判据就是 PC-R3 的父进程判定：孤儿自动清理，活实例询问 y/N。
- 四层安全阀：①端口匹配只认 LISTENING 且本地地址精确匹配；②CommandLine 同时含 `dsh` 与 `bin.js` 才认定自己人；③终止先子后父；④轮询 15×200ms 确认，未消失再 -Force。
- 参数：`-PortConflict OrphanOnly|KillAll|Ask|None`（默认 `OrphanOnly`）、`-KeepOrphanChildren`（保留孤儿的工作进程）。
- dsh 异常退出时脚本末尾会主动复查端口，打印占用 PID + CommandLine + 级联说明与 Stop-Process 命令行——启动失败先读这段诊断。
条件：需要根治反复撞端口，或修改/核对预检逻辑时。
后果：绕过预检直接强杀，等于放弃四层安全阀，有误杀活实例风险。

### PC-R8 工具环境边界：bash 不嵌套 powershell；回显被吞就落盘
做法：① bash 工具里调 powershell 会被安全策略拦截（报错串 `Invoking PowerShell from Bash bypasses PowerShell security checks`）——netstat/CIM/Stop-Process 一律在 pwsh 工具里执行，不要跨壳嵌套。②若所用 shell 工具回显为空或被吞，把输出 `Out-File` 到 `$env:TEMP\*.txt` 后用 read 读文件判结果（见 cleanup-exit-code-forensics CE-R3、powershell 技能；此现象随宿主工具而异，DSH 当前 pwsh 工具正常回显时无需落盘）。
条件：本手册的任何命令执行。
后果：跨壳嵌套直接被拦，拿不到任何结果。

### PC-R9 修改预检逻辑的测试纪律（AST 抽取式单测）
做法：改 DSH.ps1 第 3 节后，用 `<DSH_ROOT>\logs\verify-port-precheck.ps1`（AST 抽函数独立单测，不跑真 dsh web），以报告 `<DSH_ROOT>\logs\verify-port-precheck.txt` 的 11 项结果验收。两条实测陷阱：
1. **抽取清单必须列全被测函数名**：`$wanted` 漏列（实测漏了 `Stop-OccupierTree`、`Wait-PortReleased`）就会抽到手工复制的旧副本，表现为"源码改了、测试结果纹丝不动"——出现该症状第一反应是怀疑测试没用到新代码，而不是怀疑修复无效。
2. **禁用 WaitForExit 的理由同 PC-R5**；"已自行退出"必须计为终止成功。
3. 造测试进程不能用 `Start-Process` 或 `Invoke-CimMethod Win32_Process::Create`（均被安全策略拦截，后者报错 `WMI/CIM process creation is equivalent to Start-Process`）；只能 AST 抽函数 + 已存在进程，或让用户提供现成进程。
已知未覆盖（不要谎称测过）：活实例 Read-Host y/N 真人交互；`-PortConflict KillAll` / `None` 分支（会误杀真实例，不做自动化）。
条件：修改 DSH.ps1 端口预检函数。
后果：清单漏列使全部测试失去意义；强测 KillAll 会杀掉真实运行实例。

## 标准处置流程（速走）

1. 见到 PC-R1 报错组合 → 不查插件，直接 `netstat ... LISTENING` 找 PID（PC-R2）。
2. CIM 查 CommandLine/CreationDate/ParentProcessId：不是自己人 → 只报告；是自己人 → 第 3 步。
3. 查父 PID：父在 → PC-R4 健康探测，401 就复用/询问；父不在 → 第 4 步。
4. 查子进程，先子后父温和终止，轮询确认，残留再 -Force（PC-R5）。
5. 双项核验端口释放、无残留 node（PC-R6），再重新启动。
6. 反复发生 → 确认走 DSH.ps1 第 3 节预检（PC-R7）。

## 自查清单

- [ ] 是否把 EADDRINUSE + required plugins + waiting for services 当单一根因处理，未逐个排查插件？〔PC-R1〕
- [ ] 是否只凭 LISTENING 行定位端口、用 CommandLine 同时含 dsh+bin.js 认定自己人，占用者是别的服务时只报告不动手？〔PC-R2〕
- [ ] 是否查了占用进程的父 PID，并按"父不在=孤儿可清理、父在=活实例先复用/询问"分支处理？〔PC-R3〕
- [ ] 健康探测是否用 curl.exe 带 `--noproxy '*'`，并按 401=健康、502=代理劫持判读？〔PC-R4〕
- [ ] 终止是否先子后父（含 semantic-js-worker）、温和 Stop-Process、轮询 Get-Process 确认、未用 WaitForExit、未按命令名通配批量杀？〔PC-R5〕
- [ ] 杀后是否核验了端口无 LISTENING 且无残留 dsh node 进程？〔PC-R6〕
- [ ] 涉及 DSH.ps1 时，参数名、默认值、节次与备份路径是否与 PC-R7 记录一致、未臆造？〔PC-R7〕
- [ ] 全部进程操作是否在 pwsh 工具执行（未在 bash 嵌套 powershell），回显被吞时是否落盘后读文件？〔PC-R8〕
- [ ] 若改了预检逻辑，AST 抽取清单是否列全全部被测函数、以 verify-port-precheck.txt 报告验收、未触碰 KillAll/None 实测？〔PC-R9〕
- [ ] 兜底核对：逐条比对 PC-R1～PC-R9，任一规则未被检查点覆盖即补查。〔兜底：PC-R1～PC-R9 逐条比对〕
