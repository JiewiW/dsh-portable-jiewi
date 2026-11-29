---
name: no-blind-wait-polling
description: 当需要等待任何耗时操作（下载、安装、构建、编译、测试、服务启动、进程结束、后台任务、大文件传输、脚本跑批）时使用。触发词：等待进程、等下载、等安装、等构建、等编译、等测试跑完、等启动、死等、傻等、干等、盲等、一直等、等到超时、长时间阻塞、job_output wait、timeout_ms、Start-Sleep、sleep 600、进程还在、进程没退出、hang 住、卡住没反应、无输出、日志不增长、静默挂起、假死、stalled、no progress。
---

# 禁止盲等：一切耗时等待必须轮询

> TL;DR：唯一合规姿势 = **每轮最多等 10 秒，看完增长型标量再决定下一轮**；"进程还在"不是进展证据；连续 2 轮零增长即判停滞、按精确 PID 中断、换办法。违反 = 浪费用户时间，性质等同红线。

## 成因（为什么）

长等待的失效模式不是慢，是**静默假死**：进程活着、CPU 可能为 0、日志一行不写、目标目录不创建、连接挂着不传。此时"进程还在"既可能是真干活、也可能是永不出结果的僵死——"开 600 秒等到点再看"的姿势在到期前完全没有观测手段，等待期即纯损失（W2/W4）。

## 规则 W1–W5（编号被 AGENTS.md 0.8 引用，不得改动）

**W1｜单次等待上限 10 秒。** 工具侧 `timeout_ms <= 10000`，命令侧 `Start-Sleep -Seconds <= 10`。超过即失去观测机会，等同盲等。本技能只规定单轮 ≤10 秒与连续 2 轮零增长即停，不规定总等待上限（由调用方按任务设定）。

**W2｜每轮等待结束必须观测增长型标量再决定下一轮。** 增长型标量：目标文件/目录是否出现、大小是否变大、日志是否追加、已下载字节是否增加、输出行数是否增加。有增长才允许下一轮；无增长进入 W3。不观测即无法区分"干活"与"僵死"，轮询退化成盲等。

**W3｜连续 2 轮（约 20 秒）零增长即判停滞、立即中断。** 用起进程前落盘的**精确 PID** 终止（禁止按 CommandLine 通配批量杀，会误伤用户进程），停止等待转入换法清单。继续等只是把损失从 20 秒放大到任意时长。术语：停滞＝僵死＝假死（工具输出 `STALLED`），全文同义。

**W4｜禁止把"进程还在"当继续等待的理由。** `Get-Process` 有返回、任务状态 running、连接没断都不是进展证据；存活判据只能是 W2 的增长型标量。

**W5｜禁止无观测的阻塞式等待调用。** 禁 `job_output(wait:true, timeout_ms:60000 及以上)`；禁 `Start-Sleep -Seconds 60/120/600` 后单次检查；禁 `sleep 600 && 检查`——这类调用返回前不产生任何中间信息，是盲等的典型载体。

## 换法清单（按优先级）

①换国内镜像源；②换下载工具/协议（curl / Invoke-WebRequest 带进度）；③复用本机已有缓存副本；④降级最小可用子集先推进主线；⑤向用户报告"卡在哪、试过什么、各自症状"请其决策。禁止静默继续等。

## 机械兜底：poll-wait.ps1（唯一合规等待工具）

单轮硬编码 10 秒（不接受参数放大）、每轮打印增长量、连续 2 轮零增长返回 STALLED、默认不杀（显式 `-KillOnStall` + 精确 PID 才定点终止）。需要等待时优先用它，不要自己拼 `Start-Sleep`：

```powershell
# 等文件出现
pwsh -NoProfile -File '<DSH_ROOT>\tools\poll-wait.ps1' -ExpectPath 'D:\path\artifact.bin' -ProbePath 'D:\path\artifact.bin' -MaxSeconds 120
# 等日志出现完成标志
pwsh -NoProfile -File '<DSH_ROOT>\tools\poll-wait.ps1' -LogPath '<DSH_ROOT>\logs\task.log' -ExpectPattern 'Done in|exit code: 0' -MaxSeconds 120
# 确需停滞即杀（必须显式给精确 PID）
pwsh -NoProfile -File '<DSH_ROOT>\tools\poll-wait.ps1' -ProbePath 'D:\path\out.bin' -ProcessId 1234 -KillOnStall -MaxSeconds 120
```

退出码语义：`0`=DONE 继续；`3`=STALLED，按 W3 中断换办法；`4`=TIMEOUT，期间有增长且确需更久可调高 `-MaxSeconds` 续等，零增长按 STALLED 处理；`2`=参数错误，补 `-ExpectPath`/`-ProbePath`/`-LogPath` 之一重跑，不当任务失败。

起进程前：`$proc = Start-Process ... -PassThru; $proc.Id | Out-File '<DSH_ROOT>\logs\<task>.pid' -Encoding utf8`（W3 定点终止用）。

## 症状 → 规则反查

| 病状 | 规则 |
| --- | --- |
| 600 秒超时一次等到点 | W1、W5 |
| 等待期间不产生任何中间信息 | W2、W5 |
| "进程还在，再等等" | W4、W3 |
| 日志不增长、目录不创建但进程活着 | W3 + 换法清单 |
| 等很久才发现毫无进展 | W2（缺观测） |
| 杀进程误伤其它进程 | 起进程前记录精确 PID |

## 自查清单

- [ ] 1. 本次所有等待单次时长 ≤10 秒？〔W1〕
- [ ] 2. 每轮等待后检查了至少一项增长型标量？〔W2〕
- [ ] 3. 设定了"连续 2 轮零增长即中断"判据？〔W3〕
- [ ] 4. 未用"进程还在/running"当继续等待的理由？〔W4〕
- [ ] 5. 未用无观测阻塞等待（wait≥60000 / 长 Start-Sleep / sleep N && 检查）？〔W5〕
- [ ] 6. 起进程前记录了精确 PID 并落盘？〔W3 前置〕
- [ ] 7. 判停滞即中断并转入换法清单，而非继续等？〔W3〕
- [ ] 8. 兜底核对：逐条比对 W1–W5，任一条未被覆盖即补查。〔W1–W5〕
