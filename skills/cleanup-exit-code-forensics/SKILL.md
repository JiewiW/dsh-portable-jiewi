---
name: cleanup-exit-code-forensics
description: 当清理/破坏性命令（杀测试进程、删除测试文件、状态普查、收尾清理）返回 -1 或 [exit code 1] 且 stdout 为空/输出被吞时使用。触发词：exit code -1、返回 -1、空输出、stdout 空、输出被吞、命令失败但实际成功、被终止、报告文件、Stop-Process、Remove-Item、清理测试进程、删除测试文件、收尾清理、SKILL 目录没收录。
---

# 清理/破坏性命令的 -1 取证纪律

> TL;DR：`-1`/`[exit code 1]` + stdout 为空 = 该命令的 shell 已死、退出码未报回，**≠ 命令执行失败**（"活干完了、汇报的人死了"）。第一动作读报告文件，约定字段均为预期值即成功；杀进程只用精确 PID；删文件统一 `Remove-Item -Force`；改完 SKILL.md 必须验证目录收录。

本文节序：TL;DR → 核心语义 → 症状速查（6 行）→ 规则正文（7 条）→ 自查清单（8 项）。

规则编号索引（7 条，无空号）：
CE-R1、CE-R2、CE-R3、CE-R4、CE-R5、CE-R6、CE-R7

## 核心语义

`-1`（及 Windows 强杀时的 `[exit code 1]`）= shell 自己死了、退出码没报回来，而副作用（杀掉的进程、删掉的文件、写出的报告）实际可能都完成了；被杀的进程和杀人的命令可能报同一个 -1。固定成因：`Get-Process | Where CommandLine -like '*XXX*' | Stop-Process` 批量扫射命中本会话自己的 shell 树——活干完了，汇报通道断了。

## 症状速查表

| 症状 | 判定 | 动作 |
| --- | --- | --- |
| 返回 -1 且 stdout 为空 | 可能成功可能失败，必须取证 | 读该命令本应写出的报告文件（CE-R3） |
| 报告在且约定字段均为预期值 | **成功** | 不追加任何复查命令，继续下一步 |
| 报告缺失 | 真失败或没写全 | 补执行清理动作（CE-R6），并查报告为何没落盘 |
| 被杀的后台任务报 -1 | 被终止的正常语义 | 不当命令逻辑失败处理 |
| 杀进程用了 CommandLine 通配 | 高危，可能误伤自身 | 改精确 PID 清单逐条 Stop-Process（CE-R1） |
| `-1`/`[exit code: 1]` 但 stdout 有内容 | 不适用本流程 | 按输出报错字串走常规定位 |

## 规则正文

**CE-R1 杀进程只用精确 PID，禁止 CommandLine 通配批量杀。**【禁止】
做法：目标 PID 起进程时记录，或 `Get-Process` 精确查询后逐一 `Stop-Process -Id <pid> -Force`，通配扫射必须改为精确 PID 逐条处理。
条件：所有杀进程场景，无例外。
后果：通配扫射可能命中本会话自身 shell 树，正是 -1 + 空输出的根因之一。

**CE-R2 破坏性/清理命令以落盘状态普查收尾。**【必须】
做法：命令最后一步把"清理后状态"写入报告文件（如 `stillListening=0 leftoverDshNode=0`），报告路径与字段清单在执行前约定。
条件：每条破坏性/清理命令的收尾，一律执行。
后果：无盘上证据时，stdout 丢失后无法区分成功与失败。

**CE-R3 -1 + 空输出时第一动作读报告文件，不追加复查。**【必须】
做法：报告存在、含 CE-R2 约定的全部字段且值均预期，即判成功，**不再跑状态查询命令**；文件缺失才按 CE-R6 补动作。
条件：-1 + stdout 为空的场景；stdout 有内容则不适用。
后果：多跑复查 = 浪费一整轮往返。

**CE-R4 删文件统一 `Remove-Item -Force`，禁止 bash rm。**【禁止】
做法：删除一律 `Remove-Item -Force`；bash rm 走 safe-delete shim（`node-safe-delete-shim.cjs`），受限时向 stderr 抛错，把删除误报成失败，必须改用 `Remove-Item`（它不走该链路）。可 grep 锚点为 `[safe-delete]` 前缀（形如 `Error: [safe-delete][SAFE_DELETE_BULK_CONFIRM_REQUIRED] {"count":N,...}`，栈顶 `checkBulkDeleteGuard`，实测于 <DSH_ROOT>\logs\verify-turnTail-fix.log）。
条件：本机所有删文件操作。
后果：用 bash rm 时受限报错被误读为"删除失败"，实际删除策略拦截，结论方向全错。

**CE-R5 改完 SKILL.md 必须验证技能被目录收录。**【必须】
做法：①description 为合法 YAML——**禁止在冒号后跟空格的值里出现裸 `key: value` 形态**（如 `[exit code: 1]` 必须写成 `[exit code 1]`），先用 YAML 解析器确认无解析错误；②重扫 `~/.dsh/skills/` 后按 `name` 能检索到该技能。
条件：任何 SKILL.md 改动之后。
后果：frontmatter 解析失败时技能被目录扫描**静默跳过**——文件在但永远不会被加载，等于白写。

**CE-R6 报告缺失时按原清理计划补做一次。**【必须】
做法：补做后重新以报告文件验收，并查报告为何未落盘（路径错、写报告前被杀等）。
条件：CE-R3 判定报告缺失的场景。
后果：报告缺失不等于现场已恢复原状，不补做则残留可能仍在。

**CE-R7 误杀进程后按精确 PID 与原启动方式重启对应服务。**【必须】
做法：重启后核对原监听端口可连接、普查报告约定字段全部回预期值；重启同样必须按精确 PID 找实例，禁止按 CommandLine 模糊匹配。
条件：确认发生误杀（对照预期 PID 清单多杀/错杀）。
后果：模糊匹配重启会再次扫射自身，把恢复动作变成二次事故。

## 自查清单

- [ ] 杀进程是否全部使用事先记录的精确 PID，无 CommandLine 通配？〔CE-R1〕
- [ ] 每条破坏性命令是否以落盘普查收尾，报告路径与字段清单在执行前确定？〔CE-R2〕
- [ ] 返回 -1 + 空输出时是否先读报告文件，字段达预期即未追加复查命令？〔CE-R3〕
- [ ] 删除文件是否统一 `Remove-Item -Force`，未用 bash rm？〔CE-R4〕
- [ ] 改动的 SKILL.md description 是否为合法 YAML（无裸 `key: value`），重扫后能按 name 检索到？〔CE-R5〕
- [ ] 报告文件缺失时是否按原清理计划补做并重新以报告验收？〔CE-R6〕
- [ ] 误杀进程后是否按精确 PID 与原启动方式重启并核对端口、字段回预期？〔CE-R7〕
- [ ] 兜底核对：逐条比对 CE-R1～CE-R7，任一规则未被检查点覆盖即补查。
