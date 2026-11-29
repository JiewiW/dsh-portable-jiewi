---
name: dsh-migration-unpack
description: 当 DSH 一键迁移包（dsh-bundle-020，分卷 zip + junctions.json + unpack-back.ps1）在目标机/新账户解包失败、打包被中止、或解包后跑不起来时使用。覆盖解包第 4 步「N 个联接目标缺失/真缺失/依赖未收敛」硬中止、联接顺序依赖、打包端「存在 N 个悬空联接」门禁、源机悬空联接剔除导致目标机目录凭空消失、Cannot find module（bin.js / 插件 / 第三方包名如 accepts/body-parser）、dsh 命令报错、CLI 版本异常、dsh 不是内部命令、%~dp0\..\@deepseek-ai、$basedir/../@deepseek-ai、node_modules\.bin shim、pnpm shim 复制到全局 npm 失效、%APPDATA%\npm dsh.cmd、bak-shimfix、unpack-back.ps1 第 6 步、MIGRATION-BACK.md P10、复制即用、重打包重演、旧包重解、打包端门禁、换机器恢复、新机器恢复、自检 V3 V4 失败、dsh web 插件树报红、目录不见了、异用户名迁移的用户主目录写死（联接/shim/落位自检全绿但功能不对）。触发词：解包后 dsh 不能用、一键解包失败、一键恢复失败、根本没法一键、联接目标缺失、联接位置被实体占用、Cannot find module、dsh --version 退出码 1、Cannot find module bin.js、迁移包解包报错、打包卡住、干跑不过、分卷合并失败、会话没带过来、会话不见了、附件丢失、看板空了、全量迁移、完整迁移、不要脱敏、未检测到 node、一键部署 bat 跑不起来、deploy-oneclick、异用户名迁移、换用户名迁移、办公机迁移出意外、体检未安装、[跳过] session-kit、铭文没注入、补丁静默不生效、打补丁打到假副本、require.resolve、路径写死、C:\Users 绝对路径、$env:USERPROFILE、os.homedir、remap-cwd、simulate-bootstrap、打包端 grep 用户主目录。
---

# DSH 迁移包一键解包失败：分层排障

> 节序：TL;DR → 症状反查 → 规则正文 MI-R0–R29（A 联接层 / B 落位层 / C shim 层 / D 用户主目录层 / E 打包与部署）→ manifest 与实证速查 → 修复脚本 → 交付前自查清单。

> **TL;DR**：绝大多数「一键失败」不在 shim 层。排障顺序铁律：**先联接层（MI-R0/R11/R16）→ 再落位层（R9）→ 再 shim 层（R1–R8，仅旧包重解与高级模式）→ 三类自检全绿但功能不对时查用户主目录层（R26–R29：静默失败，V1–V6 全绿不能作为通过依据）**。见 shim 报错就改 shim 是本套包代价最高的误判。三大头号根因：
> ① **联接顺序依赖**（MI-R0）：单遍按文件顺序建联接，target 本身是待建联接时被误判「目标缺失」并硬中止；实测旧包 4362 条中 199 条必挂。「包不完整或路径映射错误」属误导性诊断——重解 100% 复现，正解是迭代到收敛（修复脚本 A）。
> ② **源机悬空联接被静默剔除**（MI-R11）：既不进 junctions.json 也不进包，目标机目录凭空消失，运行期 `Cannot find module '<包名>'`；自检 V1–V6 不覆盖。打包端必须清到悬空 0（MI-R16）。
> ③ **用户主目录写死**（MI-R26）：进包脚本写死 `C:\Users\<打包机用户>\`，异用户名目标机上体检报「[跳过] xxx 未安装」、补丁静默不生效——各层自检全绿，故障在脚本字面量层。
> ⚠️ **修复状态**：MI-R0/R11/R13/R15/R7-P3 描述的缺陷已于 2026-10-26 在 pack-back.ps1 / unpack-back.ps1 / fix-shims.ps1 修复，规则正文保留根因与判定方法。**2026-10-26 之前打的包、或包内快照旧副本（`bundle\dsh-drive\dsh\_migration-back\`、`bundle\dotdsh\.dsh\skills\`）仍会完整复现旧故障**——排障前先确认脚本版本（MI-R7）。

## 症状反查（报错/现象 → 规则）

| 症状（可 grep 原文） | 规则 | 处置 |
|---|---|---|
| 打包端 `存在 N 个悬空联接：其路径不会进包，目标机上将凭空消失`（干跑/正式打包第一步即中止） | MI-R16、MI-R11 | 按 MI-R16 三分类逐条修到悬空 0；`-AllowDangling` 是放行不是修复 |
| `robocopy 失败（退出码 16）`，其日志 `ERROR : Invalid Parameter #N : "<DSH_ROOT>\.cot-anchor-backup-*"` | MI-R19 | `/XD` 只吃精确路径；通配项改为运行时展开 |
| 干跑 `.dsh 联接 N 个` 而 N 明显偏小（如 4，实际应上百） | MI-R17 | `profiles\node_modules` 被当 profile 排掉，共享依赖层丢失且门禁失明 |
| `N 个联接的 target 落在打包排除目录内`（打包端） | MI-R7-P2 | 调排除清单或源机重指向；重解包必然复现 |
| `N 个联接目标缺失：包不完整或路径映射错误，中止。`〔旧文案，仅 2026-10-26 前脚本/包内陈旧副本〕 | MI-R0 | 判定为顺序依赖而非传输损坏；迭代重建，不要重解包 |
| `N 个联接目标真缺失（多为 target 落在打包排除目录内）`〔现文案〕 | MI-R0、MI-R7-P2 | 打包端缺陷，重解包必复现；回源机修后重新打包 |
| `N 个联接依赖未收敛（target 是待建联接但该联接始终未建成）`〔现文案〕 | MI-R0 | 联接成环或上游实体缺失，非顺序依赖；列 ORDER-UNRESOLVED 逐条查 |
| `联接位置被实体占用` / `OCCUPIED` | MI-R0、MI-R9 | 冲突路径改名备份后重跑；先摘联接再删目录 |
| 解包全绿，运行期 `Cannot find module 'accepts'` 等裸包名（body-parser / ajv-formats…） | MI-R11 | 源机悬空联接被剔除，目录未进包；回源机修复后重打包 |
| `Cannot find module '<DSH_ROOT>\<插件名>'`、插件树大面积报红 | MI-R9、MI-R12 | 查落点与 file: 插件 junction；落点非 `<DSH_ROOT>` 时先查参数化 |
| `Cannot find module 'X\@deepseek-ai\dsh\lib\bin.js'`，X 为 Temp、`%APPDATA%` 上级等非落点路径 | MI-R1、MI-R2 | shim 相对锚点错位；执行修复脚本 B |
| `Cannot find module '<落点>\node_modules\@deepseek-ai\dsh\lib\bin.js'` | MI-R5、MI-R9 | shim 已对、落位不完整；核对内核 junction 与实体，不要改 shim |
| `%~dp0\..\@deepseek-ai` / `$basedir/../@deepseek-ai` 相关找不到模块 | MI-R2 | 三 shim 字面替换（脚本 B） |
| 自检 V3「内核版本异常」或 V4「CLI 版本异常」，其余全绿 | MI-R13、MI-R1、MI-R8 | 先查版本硬编码误报（内核已升级而脚本比对旧串） |
| 旧分卷包重解、新机器解包后完全相同报错 | MI-R7 | 包内带坏版 shim 与旧脚本快照；修后重打包或修 unpack 脚本 |
| 分卷卷数/总字节/SHA256 与随包 manifest 不符 | MI-R9 | 传输层损坏，重拷对应卷，勿进入解包排障 |
| 双击 bat 静默退出、无任何输出 | MI-R15 | 三个 .bat 用 `where pwsh` 静默回退 powershell、不打印提示；用命令行等价入口复现 |
| 解包后本 SKILL.md 变回旧版、`<DSH_ROOT>\_migration-back\` 冒出旧脚本 | MI-R7 | 包内 `dotdsh\.dsh\skills\` 与 `dsh-drive\dsh\_migration-back\` 快照解包时回填覆盖；用新版脚本重打包断根或手动覆盖 |
| 解包全绿，但目标机会话列表空、附件打不开、看板空 | MI-R20 | 打的是旧包（`manifest.packMode` 非 `full-state-20261028`，按脱敏口径排除了用户态）；按 §manifest 与实证速查 改排除清单重打 |
| 自检红 `用户态缺失：…（manifest 声明该目录随包迁移）` 或 `应排除的目录仍存在：…` | MI-R20、MI-R21 | 断言方向由 `manifest.includedState` 驱动；前者=打包漏拷（查 `/XD` 误排），后者=该排的没排掉（锁/shm/edge-profile） |
| 看板面板 404、`~\.dsh\task-board\ledger-v2.lock` 存在 | MI-R21 | 删该 0.1KB 锁文件后重启；打包端 `/XF` + 解包端步 3b 双道拦截 |
| 启动报 `database disk image is malformed`、`*.sqlite-shm` 来自包内 | MI-R21 | 共享内存索引不能跨机搬运；删全部 `*.sqlite-shm`（解包端步 3b 自动），`-wal` 保留无妨 |
| `未检测到 Node.js` / `Node 主版本不符：v22.x，要求 v24.x` | MI-R22、MI-R25 | 包不带 Node（唯一外部硬前置）；装 v24.x（勾 Add to PATH）后新开终端；探测须全扫再按版本筛 |
| 双击 `③办公机-一键部署.bat` 失败后窗口停住 | MI-R22 | 设计行为（成功也停）；红字 `[FAIL] …` + 末尾 `NEXT: …` 即处置指引；脚本幂等，修完重跑，不必重拷分卷 |
| 打包报 `检测到 dsh 内核进程仍在运行（PID: …）` 但 3080 无监听 | MI-R23 | 先按误报处理：判据应为内核入口 bin.js 或端口，非 `CommandLine -match 'dsh'`；清无关进程，禁用 `-Force` |
| 自检报 `[跳过] xxx 未安装`（session-kit / auto-memory 等），插件实际在位 | MI-R26 | 体检脚本 `$ProfileRoot` 写死 `<HOME>\.dsh\profiles\web`；改 `Join-Path $env:USERPROFILE '.dsh\profiles\web'`（node 侧 `os.homedir()`） |
| 补丁「跑了没生效」：铭文没注入、`[铭文 · 每轮提醒` 缺失、行为仍旧常量 | MI-R26、MI-R27 | 补丁器目标路径写死旧用户名，写到不存在/错误文件且静默；核对 `$targetFile` 是否 `$env:USERPROFILE` 派生，再按三信号验证真副本 |
| 补丁脚本跑成功、marker 已写入，但运行时行为不变 | MI-R28 | `.pnpm` 扫描根写死 `<DSH_ROOT>`，漏了 profile 实体副本；用 `require.resolve` 实测加载份并纳入扫描根 |
| 批量替换用户主目录后 `_tmp/remap-cwd.cjs`、`_tmp/simulate-bootstrap.cjs` 失效 | MI-R29 | 旧机 cwd 字面量是功能本体（匹配历史会话头/探针对照）；豁免并加注释 |
| 非模块解析错误（EADDRINUSE、执行策略拦截等） | 转对应技能 | dsh-startup-eaddrinuse-orphan / powershell-scripting-standards |

## 规则正文

### A. 联接层（最先查）

**MI-R0 联接重建必须迭代到收敛；单遍重建必挂。**〔根因 2026-10-26 已修：unpack-back.ps1 第 4 步现为 do…while 迭代，报错分「真缺失/依赖未收敛」两类；旧脚本与旧包复现。〕机制：`junctions.json` 是扁平列表，联接的 target 本身可以是另一条待建联接（pnpm `.pnpm\<pkgA>\node_modules\@deepseek-ai\<dep>` → `.pnpm\<dep>@ver\…`），单遍按枚举顺序创建时 `Test-Path $target` 为假即计入缺失并 throw；枚举顺序不保证依赖者先于被依赖者，实测旧包 4362 条中 199 条首轮必挂。两处设计错误：①单遍而非迭代；②「target 是待建联接」与「target 真缺失」混为一类。修法：主循环 `do { 一轮 } while (本轮有进展)`，收敛后仍缺的才计入报错；判定顺序依赖=先建全部 link 绝对路径归一化索引，target 命中索引即非包损坏。**切勿**照报错文案「核对体积后重新解压」——重解 100% 复现（MI-R7 同构）。

**MI-R11 源机悬空联接被静默剔除 = 目标机目录凭空消失（打包端缺陷，非解包端故障）。**〔已修：pack-back.ps1 默认 `danglingJunctionCount>0` 即 throw，`-AllowDangling` 需显式传并在 manifest 留 `allowDangling`；unpack-back.ps1 第 1 步读取并红字预告将消失的目录。〕旧行为：`Exists=$false` 的联接仅 warn 后剔除、不进 junctions.json，robocopy `/XJ` 又不跟随联接复制实体 → 该路径在包内既非联接也非目录；实测 83 条（`~\.dsh\profiles\node_modules\{accepts,body-parser,…}` → 全局 npm 0.1.5 依赖池内已被清理的目录）。自检 V2 只抽 4 条联接，这批全绿，运行期 `Cannot find module` 才暴露。门禁：`danglingJunctionCount > 0` 时中止打包或逐条人工签收进 manifest；源机修复方向见 MI-R16；解包端验证=统计 `junctions.dryrun.json` 有而 `junctions.json` 未覆盖的 link，逐条 `Test-Path`。

**MI-R16 悬空联接只有三种成因，先分类再动手；删除只能用 `[System.IO.Directory]::Delete($path, $false)`。**〔2026-10-28 实测 97 条全部分类修完归零。〕①78 条：全局 npm 0.1.5 池被 pnpm 清包，且 `<DSH_ROOT>\node_modules\<pkg>` 有真副本 → 删死链后重建为 `New-Item -ItemType Junction` 指向 0.2.0 运行池，名字逐条比对防错接；②5 条：0.2.0 已无该内核子包（`dsh-agent-presets` 等；对应关系已变：→`dsh-agent-preset(-registry)`，`dsh-code-runtime*`/`dsh-settings-file`/`dsh-workflow-worker-thread` 已合并）→ 直接删；③14 条：插件源目录从 `<DSH_ROOT>` 消失（只出现在测试 profile）→ 删。约束：`Test-Path` 对断裂重解析点返回 `$false`、`Remove-Item` 常伴 ACCESS_DENIED、`cmd /c rmdir` 在受限宿主可能被安全策略禁；删前逐个断言「路径在 `~\.dsh\profiles\` 下 + lstat 是 link」，绝不能对实体目录执行；重建后立刻 `Test-Path` 验可达，脚本幂等（已不存在即跳过）。修完必须重扫到悬空 0 并按 MI-R11 口径重跑打包干跑，不得只看修复脚本的「成功 N 条」计数。

**MI-R17 动态排除 profile 时，`profiles\node_modules` 不是 profile，绝不能被排掉。**〔2026-10-28 踩坑引入过一次回归。〕它是所有 profile 共享的依赖层（实测 189 条联接）；被排掉则两处同时失效：①robocopy `/XJ` 连层丢弃，目标机共享依赖层凭空消失（MI-R11 换位复发）；②`Get-TreeJunctions` 因 SkipList 命中整层跳过，悬空门禁失明（实测枚举 519→4 条仍全绿）。判定信号：打包干跑 `.dsh 联接 N 个` 明显小于实际（应上百）。修法：`Where-Object { $_.Name -ne 'web' -and $_.Name -ne 'node_modules' }`。

**MI-R18 「target 不落排除目录」前缀表用到的变量，必须在建表之前定义。**〔2026-10-28 实锤，直接中止打包。〕`$excludePrefixes` 使用了第 4 步才定义的 `$webSrc` ⇒ `Join-Path` 首参为 `$null` ⇒ 报 `无法将自变量绑定到参数 'Path'，因为它是 null` 并中止；故障位置在门禁通过之后，易误判为「门禁没问题、脚本自身崩了」。通用做法：改脚本后 grep 一遍 `Join-Path`/`Split-Path` 的每个入参是否在被使用之前赋值。

**MI-R19 robocopy `/XD` 只接受精确路径，带通配符的绝对路径使整包 RC=16 中止。**〔2026-10-28 实锤，首次真跑打包才暴露。〕`.cot-anchor-backup-*`、`docs\_backup-*` 直接写进 `$DshExcludeDirs` ⇒ `ERROR : Invalid Parameter #23 : "<DSH_ROOT>\.cot-anchor-backup-*"`、退出码 16（严重错误，一个文件都没拷）；发生在门禁全部通过之后的第 3 步复制阶段，日志前段全是 `[OK]`，易误判为脚本没问题。修法：排除表只放精确目录名，通配项在构建 skip 列表时按 `-like` 匹配后展开为绝对路径（`Get-ChildItem -Directory -Force | Where-Object Name -like '.cot-anchor-backup-*' | Select -ExpandProperty FullName`）；`/XF` 的文件名通配（`*.bak-shimfix-*`）不受此限。

### B. 落位层

**MI-R9 排除其他环节必须用客观信号，参数一律取自当前包 manifest（禁止沿用历史硬编码值）。** ①联接完整性（最先）：按 MI-R0 迭代收敛后仍缺条数=0（或全部落在打包排除目录白名单内）；②传输层：卷数/总字节/合并后 SHA256 逐项对照**当前包** manifest（历史值仅为例证：020 首版 32 卷/651050074 字节，2026-10-23 重打包 71 卷/1480915155 字节——旧参数对不上不等于传输损坏）；③junction 抽样 `Get-Item -Force` 有 Target 且 `Test-Path` 为真（node-pty、dsh-cot-anchor、dsh-skill-quality-gate、profiles\node_modules\compression、内核 @deepseek-ai\dsh）；④npm 池 `%APPDATA%\npm\node_modules\@deepseek-ai` 存在；⑤内核实体 `Test-Path <落点>\node_modules\@deepseek-ai\dsh\lib\bin.js` 为 True。任一不符先修该层，不进 shim 替换。

**MI-R12 落点路径一律参数化，禁止在指导语与脚本里写死 `<DSH_ROOT>`。** 落点由 `unpack-back.ps1 -DshPath` 决定（默认 `<DSH_ROOT>`）。fix-shims 类脚本必须接受 `-DshPath` 参数或从 `bundle-manifest.json` 的 `sourceDshPath`/目标实际落点反查，不得在函数体写 `$DshPath='<DSH_ROOT>'`——否则高级模式必抛「内核入口不存在」；自检 V1/V3/V4 路径同理。**NODE_PATH 仅在默认落点下不动**：`-DshPath` 非默认时 shim 内 NODE_PATH 仍指向源机 `.pnpm\<hash>` 绝对路径，必须同步改写为新落点（对 dsh.ps1 与 sh 版正斜杠、反斜杠各替换一次，见修复脚本 B 前注），否则依赖解析落到不存在的路径。

**MI-R13 版本号禁止硬编码，一律取 manifest.dshVersion。**〔已修：V3/V4 与 fix-shims.ps1 均取 manifest；fix-shims 另有 `-ExpectVersion` 供打包端在 manifest 生成前传入实测内核版本，硬编码只剩带告警的兜底。〕内核一升级（manifest 的 `dshVersion` 已变），写死 `0.2.0-rc.2` 的比对必然误报「内核版本异常 / CLI 版本异常」而环境实际正常——最易被当成「又出 bug」的误导性线索。判定前先取 `($manifest.dshVersion)` 再 `[regex]::Escape()` 后比对。

### C. shim 层（仅旧包重解与高级模式需要）

**MI-R1 根因：相对锚点随 shim 所在目录解析，移动目录即失效。** pnpm 的 `.bin\dsh.cmd` 写 `%~dp0\..\@deepseek-ai\dsh\lib\bin.js`，前提是 shim 位于 `<prefix>\node_modules\.bin`；复制到 `%APPDATA%\npm` 后解析为不存在的 `%APPDATA%\@deepseek-ai\…`。NODE_PATH 本是绝对路径不受影响，只有入口行坏。误判为 Node/内核损坏而重装 = 浪费整包重解。

**MI-R2 三个 shim 全部字面替换为绝对入口；斜杠方向按原文件；处数只作典型值不作门槛。** `dsh.cmd` → `"<落点>\node_modules\@deepseek-ai\dsh\lib\bin.js"`（反斜杠）；`dsh.ps1` → `"<落点>/node_modules/@deepseek-ai/dsh/lib/bin.js"`（正斜杠；处数随 pnpm 模板版本：0.2.0-rc.2 实测 4 处、旧模板 2 处，一律全量 Replace）；无扩展名 `dsh`（sh）有 `$basedir_win`/`$basedir_abs` 两种前缀变体，全换后以通用旧锚点 `/../@deepseek-ai/dsh/lib/bin.js` 残留=0 收口。**两处幂等判断陷阱**：①sh 文件末尾 `# cmd-shim-target=…` 注释行天然含无引号绝对路径，用不带引号 `Contains($absSh)` 判幂等会把坏版误判为已修（2026-10-07 实战踩中）；②cmd/ps1 的幂等判断同样必须用带引号字串。替换前必须满足「不含新字串（带引号）」或「旧锚点计数>0」，形态不符抛错停止，禁止强改。

**MI-R3 只改 bin.js 入口行；NODE_PATH 默认落点下不动、`-DshPath` 非默认时必须同步改写**（见 MI-R12）。手改 NODE_PATH 易破坏拼接顺序，使依赖解析回退全局旧池——只在确需时改，改完必须实跑验证。

**MI-R4 `.bin` 与 `%APPDATA%\npm` 两处三文件同步修复、逐字节一致。** 修复后两处同名文件 `Get-FileHash` 必须相等；只改 npm 一处则源机 `.bin` 仍是坏版，下次打包把坏版带进新包。

**MI-R5 按报错路径前缀分支，不得见报错就改 shim**——按 §症状反查 第 10–14 行分流（非落点 bin.js=修 shim；落点 bin.js=查落位；插件路径=查落点参数化；裸包名=悬空联接；非模块解析错误=转对应技能）。无法判定时先执行 MI-R6 取证。

**MI-R6 取证顺序：先物证后改动。** ①先确认解包停在哪一步——第 4 步 throw（联接层，MI-R0）与第 7 步自检失败（落位/shim 层）是两类问题；②取 manifest 的 `dshVersion`/`junctionCount`/`danglingJunctionCount` 与解包输出对照；③列两处 `dsh*` 时间戳/长度/`.bak-*`；④隔离临时目录复制可疑 dsh.cmd 实跑 `--version` 捕获报错原文（禁止在系统 npm 目录直接试）；⑤两处同名文件 `Get-FileHash` 两两比对；⑥按 MI-R5 定性。跳过取证直接「再解一遍」= 重复约 20 分钟复制且故障必复现。

**MI-R7 包内缺陷必须双轨固化，否则重打包必重演。** 轨一（救现网）：解包后执行 MI-R2 修复脚本 + MI-R0 迭代重建。轨二（防止复发），打包端 P1–P5 五项门禁 + 解包端 U1–U2，缺一即留重演路径：
- **P1**：`danglingJunctionCount > 0` 中止或人工签收（MI-R11）；
- **P2**：每个存活联接的 target 必须映射到包内实体，不得落在打包排除目录内（`third-party`/`work`/`output`/`logs`/`tmp`/`.cot-anchor-backup-*`/`docs\_backup-*`、`.dsh` 的 `dsh-builtin-browser-host`/`python-engine\.venv`/`profiles\<非 web 与非 node_modules>`，详见 §manifest 与实证速查），否则目标机必然「目标真缺失」；
- **P3**：排除清单必须与 `MIGRATION-BACK.md` 声明的「保留的核心资产」一致——每次改排除清单时的对账动作。〔已修：`dsh-memento`/`evolve-workspace`/`llm-deepseek` 已移出 `$DotExcludeDirs`（合计约 1.7MB，属文档声明保留资产）；`python-engine` 因实测 1012MB 且可重建而继续排除、文档改为「按需单独安装」。〕
- **P4**：工作副本目录必须排除——`<DSH_ROOT>\_migration-back`、`_b1scratch`、`_bc-src`。〔已修。〕此前每个新包携带上一版脚本与旧 SKILL（实测包内 `unpack-back.ps1` 含已废弃报错文案、包内本 SKILL 为改版前旧版），解包回填即完整复现旧故障，是最隐蔽的重演路径；
- **P5**：打包前对将进包的全部 `.ps1/.mjs/.cjs/.cmd/.bat` grep `C:\Users\<打包机用户名>` 字面量（正则同时覆盖 `C:/Users/`），命中清零（豁免见 MI-R29）——异用户名目标机上这类字面量静默失效（详见 MI-R26）；
- **U1**：解包端第 4 步改迭代重建（MI-R0）；**U2**：第 6 步后保留 shim 幂等复核（三个 `Copy-Item` 之后、第 7 步自检之前，对 `$targetNpm` 与 `$shimSrcDir` 两处，形态不符抛错）；
- 随包 `MIGRATION-BACK.md` 删「复制即用、无需改写」，改为「复制后必须把 bin.js 相对锚点替换为绝对落点路径」（P10 行与第 1 节「启动器关键差异」段），并修正 §7 反向索引里「联接目标缺失 → 重新解压解包」这条误导性处置。

**MI-R8 自检只暴露故障，不会自愈，且覆盖不全。** V4 实跑 `dsh.cmd --version` 是有效探针但不含改写逻辑；修复后必须独立跑修复脚本末尾的客观验证，不得以「脚本跑完了」当成功。〔部分已修：V3/V4 版本取 manifest.dshVersion（MI-R13），第 4 步新增联接总数对账。〕**仍在的盲区**：V2 只抽 4 条联接，覆盖不到 MI-R11 那批未进包目录（目标机上不存在，`Test-Path` 永不红灯，只有运行期 `Cannot find module '<包名>'` 才暴露）；`permErrors`（枚举时权限不可达被静默跳过的联接）未进 manifest。补检：解包后按 `junctions.dryrun.json` 全量核对 link 存在性。**对账口径：脚本第 4 步对的是 `junctions.json` 的 `count`，不是 `manifest.junctionCount`**——junctions.json 被截断时该对账发现不了。

**MI-R10 修改前备份、修复幂等、收尾实跑。** 替换前复制为 `<名>.bak-shimfix-<yyyyMMdd-HHmmss>`（可 grep）；脚本可重复执行（已含绝对路径即跳过）；修完按 MI-R8 实跑，禁止以「文件已写入」当成功。

**MI-R14 打包端运行纪律。** ①禁止用 `-Force` 绕过 `Assert-DshNotRunning`（2026-10-23 实测顶着 3 个 dsh node 进程打包，sqlite 处于写入态，H4 形同虚设）；②打包前必须干跑并确认悬空 0；③`$OPTIONAL_GUIDE` 与分卷引导清单必须包含解包所需全部入口脚本——实测 `volumes\` 只有 `office-merge-menu.ps1` 而无 `unpack-menu.ps1`/`②办公机-双击解包.bat`，而前者选项 2 却提示双击后者，引导链断裂。

**MI-R15 子脚本调用一律 pwsh→powershell 回退，禁止裸写 `& pwsh`。**〔已修：pack-back.ps1 两处已统一。〕统一写法：`$psExe = if (Get-Command pwsh -EA SilentlyContinue) { 'pwsh' } else { 'powershell' }`。三个 `.bat` 是 `where pwsh` 静默回退，失败时不打印任何提示——排查时改用命令行等价入口复现。

### D. 用户主目录层（异用户名换机；联接/落位/shim 自检全绿但功能不对时查这里）

**MI-R26 进包脚本不得写死 `C:\Users\<打包机用户>\`，一律 `$env:USERPROFILE` / `os.homedir()` 派生；这一层的失败是静默的。**〔2026-10-29 办公机迁移实锤：打包机 `<OLD_USER>`、目标机 `<TARGET_USER>`，三类自检全过，但启动自检报 `[跳过] session-kit 未安装`、铭文没注入。〕机理：全量模式把 `~\.dsh` 整棵搬过去，脚本内的绝对路径字面量随之迁移；V1–V6 断言对象是落点实体、npm 池、bin.js、联接对账，没有一条检查脚本正文的路径字面量，故解包期完全隐形。失败形态与前几层的区别：不报红字也不报 Cannot find module，报「[跳过] xxx 未安装」或无报错（补丁器 `Test-Path` 判不到就静默继续）。受影响面分级（源清单 `DSH启动链路路径写死的修改记录.md`）：**A 级启动自检链路** `DSH-fix-session-kit-memory.ps1:42 $ProfileRoot`、`patch-auto-memory-wait-discipline.ps1:11`、`tools/patch-agent-loop.mjs:25 .pnpm 扫描根`（当前真实故障源）；**B 级补丁器**（`fix-session-append-comma.mjs`、`patch-goal-round-driver.mjs`、`patch-model-prefix.mjs`、`patch-derive-watcher-events.mjs`、`repair-session-ignorable.mjs` 等，静默打不上）；**C 级技能工具**（`apply-skill-renames.mjs`、`skill-lint-on-save.ps1`、`verify-skill-authoring.mjs` 等，用到才暴露）；**D 级提示文案**（`install-*-to-web.ps1` 若干，只打印错误路径）；**E 级一次性/诊断脚本**（`_tmp/*`、`softcut-port/*`，见 MI-R29 豁免）。替换规律按各文件原有风格处理，不要一刀切：PS 参数默认值走 `Join-Path $env:USERPROFILE '…'`、字符串插值用双引号；node 走 `path.join(os.homedir(), …)`；桌面路径用 `[Environment]::GetFolderPath('Desktop')`；注释里改 `<USERPROFILE>\…` 说明式。**打包端门禁（=MI-R7 P5）**：打包前对将进包全部脚本 grep 字面量，命中即列入白名单核对，仅 MI-R29 功能性字面量可豁免，其余先改掉再打包。

**MI-R27 主目录层修复不得以「脚本跑完没报错」收口，必须三信号验证。**〔2026-10-29〕①体检类脚本跑 `-Status`/`-Silent`：原报 `[跳过] xxx 未安装` 的项必须报出真实版本号（如 `session-kit 6.1.0`、`auto-memory 3.3.15`）才算通过；②补丁器实跑后 grep 目标文件的锚点字串（如 `snapshotInscription`）确认写入；③语法校验：`.mjs/.cjs` 全量 `node --check`、`.ps1` 全量 `[Parser]::ParseFile` 零错误（2026-10-29 口径 19/19 + 8/8）。另：往期望 BOM 的目标机覆盖 `.ps1` 时补回 UTF-8 BOM（MI-R24 同源）；一致性比对按「去 BOM 后逐字节相等」口径。

**MI-R28 补丁器的 `.pnpm`/`node_modules` 扫描根必须覆盖「node 实际加载的那份」，判据是 `require.resolve`，不是「文件存在」。**〔2026-10-29；与 MI-R11 同族——那里是「包内目录不该缺」，这里是「补丁不该打到不被加载的副本」。〕同一包在 `.pnpm` 下可有多份物理副本，profile 树另有实体/联接层；扫描根只写 `<DSH_ROOT>\node_modules\.pnpm` 会漏 `~\.dsh\profiles\web\node_modules\.pnpm`。修法两条都要：①扫描根数组同时含两处（实测 `patch-agent-loop.mjs` 的 `SEARCH_ROOTS` 已是双根形态）；②验收时 `require.resolve('<pkg>')` 实测 node 解析到哪份、那份带 marker；两份 `.pnpm` 副本都写 marker 才算修完。

**MI-R29 参数化批量替换有豁免名单：「拿旧机路径当数据」的字面量必须保留并加注释，改了反而坏。**〔2026-10-29〕`_tmp/remap-cwd.cjs:69` 用旧机 cwd `<HOME>\.dsh\aik_auto_memory_use` 匹配历史会话头；`_tmp/simulate-bootstrap.cjs:5` 用它作探针对照——旧机路径是功能输入，换成 `$env:USERPROFILE` 即失效。`backup\` 下快照按约定不动。判别口诀：**这条路径是「要被写的」还是「要被匹配的」**——被写的参数化；被匹配的保留 + 注释标意图。批量替换脚本先做排除（路径含 `_tmp\`、`backup\` 或在豁免清单），再落刀。

### E. 打包与部署纪律

**MI-R20 全量模式的核心是「断言与清单同源」，不是「把排除项删掉」。**〔2026-10-28〕把 `sessions`/`attachments`/`change-ledger`/`task-board` 移出 `$DotExcludeDirs` 只是第一步；造成故障的是解包端反向断言——V6 原写死「这些目录必须不存在」，不反转断言方向就把正常包判红 `应排除的痕迹仍存在`，操作者随后删除刚拷好的会话即构成数据事故。正解：打包端把实测结果写进 `manifest.includedState`，解包端只读该字段决定每条断言的方向。判定信号：`bundle-manifest.json` 的 `packMode`=`full-state-20261028`、`includedState.sessions`=`true`；旧包无此字段 ⇒ 按旧契约（必须不存在），不误伤历史包。

**MI-R21 「全量」不等于「什么都搬」：锁 / shm / bak / 浏览器档案必须排除。** `task-board\ledger-v2.lock`（0.1KB）→ 看板 404 且不自愈，须手删；`*.sqlite-shm` → 与目标机主库页缓存错配 ⇒ `database disk image is malformed`；`*.bak`/`*.bak-*` → 带源机绝对路径的死文件，`.bak` **目录**落进 `sessions\` 会毒化整个 sessions 根（`corrupt session log` ⇒ 多插件 pending）；`dsh-builtin-browser-host`（1.4GB）→ Edge 用户档案含 Cookie 等隐私且带 profile 锁。判别口诀：**问「搬过去是能被读的状态，还是只能被删的残渣」**——前者进包，后者排除。落地：打包端 `/XF`（`ledger-v2.lock`/`*.sqlite-shm`/`*.bak`/`*.bak-*`）+ 解包端步 3b 第二道清理（防手工改包、防旧包重解）。另：`python-engine` 只排 `.venv`，`models\model_int8.onnx`（543MB 不可再生语义权重）必须进包——整目录排除 `python-engine` 是后果最严重的错误。

**MI-R22 零输入部署入口：`deploy-oneclick.ps1` + `③办公机-一键部署.bat`。** 旧链路（`①办公机-双击合并解包.bat`）要选 1/4、输 `YES`、再判断是否重解，任一次误判都停在半途；新链路全程不询问、四步幂等：前置检查 → 合并（含 SHA256 校验）→ 解压 → 解包（内含联接重建/shim/自检）。**Node 检查在第 0 步**：包不带 Node，而合并+解压要落 1.7GB、耗时十几分钟，把唯一的外部硬前置前置，避免「拷完才告知缺 Node」。探测顺序：`PATH` → `%ProgramFiles%\nodejs` → `%ProgramFiles(x86)%\nodejs` → `D:\Software\nodejs` → `%LOCALAPPDATA%\Programs\nodejs`，命中即插到本次进程 `PATH` 最前供子脚本继承。失败时 bat `pause` 停窗并打印 `[FAIL] …` + `NEXT: …`；脚本幂等，修完重跑即可，不必重拷分卷。

**MI-R23 打包前「DSH 未退出」闸的判据必须精确到内核进程，否则永久误报。**〔2026-10-28 连续拦停两次打包。〕旧写法 `Where-Object { $_.CommandLine -match 'dsh' }` 把三类无关进程一起算入：①编辑器/agent 宿主 node 的 `--require <DSH_ROOT>\...`；②参数带 `.dsh` 的调研脚本（`tsx … <HOME>/.dsh/sessions`）；③任何从 `<DSH_ROOT>` 目录工作的 node 工具——明明未运行 DSH 却拒绝打包，绕过只能 `-Force` 违反 MI-R14，进退两难。正确判据两道（满足其一）：命令行含内核入口 `@deepseek-ai[\\/]dsh[\\/]lib[\\/]bin\.js`（0.2.0 shim 调用它），**或** 3080/3112 有监听。排障信号：报「内核进程仍在运行」但 3080 无监听 ⇒ 按误报处理，`Get-CimInstance Win32_Process` 查看 PID 实际行为，清掉无关进程后重跑。

**MI-R24 目标机只有 PS 5.1 时的三条硬约束**（办公机常见；本机装了 pwsh 会掩盖）：①**ps1 必须带 UTF-8 BOM**——PS 5.1 按系统 ANSI(GBK) 解码无 BOM 的 UTF-8 脚本，中文乱码甚至语法错；校验 `[IO.File]::ReadAllBytes($f)[0..2] -join ','` 须为 `239,187,191`。②**bat 必须 `chcp 65001` 且自身纯 ASCII**——中文注释在 cmd 下乱码；ps1 设 `[Console]::OutputEncoding = UTF8` 而 cmd 未 chcp 65001，输出到 GBK 控制台同样乱码，二者必须配套。③**该 setter 必须用 try/catch 包裹**——stdout 被重定向（如 `③.bat > log.txt`）时 PS 5.1 抛 IOException，在 `$ErrorActionPreference='Stop'` 下直接终止部署；PS 7 不抛，本机测不出。症状锚点：报「未检测到 Node」但本机装了 v24 → 先查是不是 ③ 未兜住导致脚本开头即终止。`[FAIL]`/`NEXT:` 等标记刻意用 ASCII，代码页异常时仍可辨认。

**MI-R25 Node 探测不得「命中即 break」，也不得删候选路径。** 办公机常见「PATH 里有旧 v22、v24 装在自定义目录」：命中即 break 会误判「版本不符」并提示用户安装其已有的版本；删除自定义候选（视为写死路径）则探测只剩 PATH 旧版，同样误判。正解：环境变量 + 常见安装位 + 自定义位**全扫一遍**，再按 `Major -eq 24` 筛选；缺失路径由 `Test-Path` 自然跳过。

## manifest 与实证速查（供对照，勿当常量）

每次重打包数值都会变、源机持续漂移；引用前先读 `bundle-manifest.json` 与 `volumes\dsh-bundle-020.manifest`。**不要**把本表写进脚本或断言，也**不要**以数字不符判定「当前包损坏」——数字不符只说明源机变了。

| 项 | 值 |
| --- | --- |
| 进包·用户态（full-state-20261028） | `sessions` 220MB（312 文件/10 工作区）、`change-ledger` 261MB（4681 条）、`attachments` 86MB、`subagent-gc-backup` 45MB、`task-board`、`dsh-usage`、`dsh-session-archive`、`logs`、`cache`——解包即接着上次继续干 |
| 进包·不可再生 | `python-engine\models\model_int8.onnx` 543MB + tokenizer 17MB（语义记忆权重，内网隔离机无法重下） |
| 必排·进了就坏 | `ledger-v2.lock`、`*.sqlite-shm`、`*.bak`/`*.bak-*`（MI-R21；/XF + 解包步 3b 双拦） |
| 必排·隐私/体积/陈旧副本 | `dsh-builtin-browser-host` 1.4GB（Edge 档案+锁）、`python-engine\.venv` 449MB、`third-party` 4GB、`work`/`output`/`logs`/`tmp`、`_migration-back`/`_b1scratch`/`_bc-src`（携带陈旧脚本与旧 SKILL，MI-R7-P4） |
| 必排·测试 profile | `profiles` 下除 `web` 与 `node_modules` 外的一级目录（实验产物且携带死链，MI-R16③）；**`profiles\node_modules` 永不排**（MI-R17） |
| 2026-10-28 实测 | `dshVersion` 0.2.0-rc.2 / node v24.21.0 / `junctionCount` 3765 / `danglingJunctionCount` 0；link 分布 `<DSH_ROOT>` 3284 + `~\.dsh` 481 + npm scope 0；target 分布 `<DSH_ROOT>` 3365 + 全局 npm 399 + `~\.dsh` 1 |
| 迭代重建收敛 | 2–3 轮（依赖最深 3 层：`{1:4163, 2:193, 3:6}`，旧包口径） |
| 包体构成 | 实体约 3.6GB → zip 约 1.8GB → 按 20MiB 切分 |
| 旧包历史值（仅作「必须迭代重建」的原始证据，勿复现为判据） | `junctionCount` 4362 / dangling 83 / 单遍重建必挂 199 条 / 71 卷 1480915155 字节 |
| 已撤回数字 | 本 SKILL 旧版曾写「2026-10-26 有约 666 条联接 target 已不存在」——系脚本把相对 target 当 CWD 解析算出的假值，已撤回；真实悬空为 97 条 |

## 修复脚本

### A. 联接迭代重建（替换 `unpack-back.ps1` 第 4 步主循环；PS 5.1+ 兼容）

```powershell
# 前置：$junctionDoc / Resolve-LinkPath / Resolve-TargetPath 沿用原脚本
function Normalize-Path { param([string]$Path) return $Path.TrimEnd('\').ToLowerInvariant() }

# 1) 建 link 索引：区分「target 是待建联接（顺序依赖）」与「target 真缺失」
$linkIndex = @{}
foreach ($rec in $junctionDoc.junctions) { $linkIndex[(Normalize-Path (Resolve-LinkPath -Record $rec))] = $true }

# 2) 迭代重建：每轮只建 target 已存在的，直到无进展
$pending = New-Object System.Collections.Generic.List[object]
$pending.AddRange([object[]]$junctionDoc.junctions)
$created = 0; $skipped = 0; $mismatch = 0; $round = 0
do {
    $round++
    $next = New-Object System.Collections.Generic.List[object]
    $progress = 0
    foreach ($rec in $pending) {
        $link   = Resolve-LinkPath -Record $rec
        $target = Resolve-TargetPath -OldTarget $rec.target
        if (-not (Test-Path -LiteralPath $target)) { $next.Add($rec); continue }   # 留待下一轮
        if (Test-Path -LiteralPath $link) {
            $item = Get-Item -LiteralPath $link -Force
            if ($item.LinkType -and (($item.Target | Select-Object -First 1) -ieq $target)) { $skipped++; continue }
            $mismatch++; continue
        }
        $parent = Split-Path -Parent $link
        if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
        New-Item -ItemType Junction -Path $link -Target $target -ErrorAction Stop | Out-Null
        $created++; $progress++
    }
    $pending = $next
} while ($progress -gt 0 -and $pending.Count -gt 0)

# 3) 收敛后仍缺失的才是真缺失；按「target 是否待建联接」分类报，禁止笼统说「包不完整」
$orderOnly = 0; $realMissing = 0
foreach ($rec in $pending) {
    $target = Resolve-TargetPath -OldTarget $rec.target
    if ($linkIndex.ContainsKey((Normalize-Path $target))) { $orderOnly++ } else { $realMissing++ }
}
Write-Host ("  轮次 {0}；新建 {1}；一致跳过 {2}；位置占用 {3}；收敛后仍缺 {4}（其中顺序依赖 {5}）" -f
    $round, $created, $skipped, $mismatch, $pending.Count, $orderOnly)
if ($realMissing -gt 0 -and -not $WhatIf) {
    $pending | Where-Object { -not $linkIndex.ContainsKey((Normalize-Path (Resolve-TargetPath -OldTarget $_.target))) } |
        Select-Object -First 10 |
        ForEach-Object { Write-Host ("  MISSING {0} -> {1}" -f (Resolve-LinkPath -Record $_), (Resolve-TargetPath -OldTarget $_.target)) -ForegroundColor Red }
    throw "$realMissing 个联接目标真缺失（多为 target 落在打包排除目录内，见 MI-R7 打包端 P2）：回源机修，不要重解包"
}
# 4) 总数对账（MI-R8 补检）
if (($created + $skipped) -ne $junctionDoc.count) {
    throw "联接总数对不上：已处理 $($created + $skipped) ≠ manifest $($junctionDoc.count)"
}
```

### B. shim 锚点修复（PS 5.1+ 兼容；落点与版本已参数化）

> **优先调用包内 `fix-shims.ps1`，不要照抄下面的简化副本**：包内版另有 `-SourceDshPath`（落点重定位源）与 `Repair-ShimPrefix` 函数，且在改动文件之前就校验 bin.js 存在；非默认落点下缺 `-SourceDshPath` 会使 NODE_PATH 仍指向源机 `.pnpm` 目录。包内完整参数：`-DshPath`（默认 `<DSH_ROOT>`）、`-SourceDshPath`、`-ManifestPath`（取 `dshVersion`）、`-ExpectVersion`（打包端 manifest 生成前传入）、`-BinOnly`（只修 `.bin` 一处，源机打包前用）、`-WhatIf`。**落点重定位对 `dsh.ps1` 与 `dsh`（sh）必须正斜杠与反斜杠各替换一次**：bin.js 入口是正斜杠 `<DSH_ROOT>/...`，NODE_PATH 的 `.pnpm` 哈希目录在这两个文件里是反斜杠（实测 `dsh.ps1:7`、`dsh:83`），只换一种必然漏改。简化副本仅用于「默认落点 `<DSH_ROOT>` + 已确认包内脚本缺失」的手工场景。

```powershell
# 落点参数化（MI-R12）：默认 <DSH_ROOT>，高级模式传 unpack 的 -DshPath
param(
    [string]$DshPath = $env:DSH_MIGRATION_TARGET,
    [string]$ManifestPath = ''
)
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($DshPath)) { $DshPath = '<DSH_ROOT>' }
# 版本参数化（MI-R13）：期望版本取自随包 manifest，禁止硬编码
$expectVer = $null
if ($ManifestPath -and (Test-Path -LiteralPath $ManifestPath)) {
    $expectVer = ((Get-Content -LiteralPath $ManifestPath -Raw | ConvertFrom-Json).dshVersion)
}
if (-not $expectVer) { $expectVer = '0.2.0-rc.2'; Write-Host "[!!] manifest 未提供 dshVersion，回退默认 $expectVer" -ForegroundColor Yellow }

$npmDir  = Join-Path $env:APPDATA 'npm'
$binDir  = Join-Path $DshPath 'node_modules\.bin'
$stamp   = Get-Date -Format 'yyyyMMdd-HHmmss'
$absCmd  = Join-Path $DshPath 'node_modules\@deepseek-ai\dsh\lib\bin.js'
$absSh   = (($DshPath.TrimEnd('\') -replace '\\','/') + '/node_modules/@deepseek-ai/dsh/lib/bin.js')

function Repair-ShimFile {
    param([string]$Path,[string]$Old,[string]$New)
    if (-not (Test-Path -LiteralPath $Path)) { throw "shim 缺失：$Path" }
    $text = [System.IO.File]::ReadAllText($Path)
    if ($text.Contains($New)) { Write-Host "已是绝对路径，跳过：$Path"; return }   # 必须带引号，见 MI-R2
    if (-not $text.Contains($Old)) { throw "未找到旧锚点，shim 形态不符，停止：$Path" }
    Copy-Item -LiteralPath $Path -Destination "$Path.bak-shimfix-$stamp" -Force
    [System.IO.File]::WriteAllText($Path, $text.Replace($Old,$New), (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "已修复：$Path"
}

foreach ($d in @($npmDir,$binDir)) {   # dsh.cmd：反斜杠，全量 Replace
    Repair-ShimFile -Path (Join-Path $d 'dsh.cmd') -Old '"%~dp0\..\@deepseek-ai\dsh\lib\bin.js"' -New ('"' + $absCmd + '"')
}
foreach ($d in @($npmDir,$binDir)) {   # dsh.ps1：正斜杠，处数随模板版本，全换不设门槛
    Repair-ShimFile -Path (Join-Path $d 'dsh.ps1') -Old '"$basedir/../@deepseek-ai/dsh/lib/bin.js"' -New ('"' + $absSh + '"')
}
foreach ($d in @($npmDir,$binDir)) {   # dsh（sh）：两种 basedir 变体全换，残留=0 收口
    $p = Join-Path $d 'dsh'
    if (-not (Test-Path $p)) { throw "sh shim 缺失：$p" }
    $text = [System.IO.File]::ReadAllText($p)
    if ($text.Contains('"' + $absSh + '"')) { Write-Host "已是绝对路径，跳过：$p"; continue }
    $relPattern = '/../@deepseek-ai/dsh/lib/bin.js'
    if (([regex]::Matches($text, [regex]::Escape($relPattern))).Count -eq 0) { throw "sh shim 未找到旧锚点，形态不符，停止：$p" }
    Copy-Item -LiteralPath $p -Destination "$p.bak-shimfix-$stamp" -Force
    $text = $text.Replace('$basedir_win/../@deepseek-ai/dsh/lib/bin.js',$absSh).
                   Replace('$basedir_abs/../@deepseek-ai/dsh/lib/bin.js',$absSh).
                   Replace('$basedir/../@deepseek-ai/dsh/lib/bin.js',$absSh)
    $residual = ([regex]::Matches($text, [regex]::Escape($relPattern))).Count
    if ($residual -ne 0) { throw "sh shim 替换后仍有 $residual 处旧锚点，停止：$p" }
    [System.IO.File]::WriteAllText($p, $text, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "已修复：$p"
}

# 客观验证（MI-R8 / MI-R13）
if (-not (Test-Path $absCmd)) { throw "bin.js 不存在：$absCmd" }
$ver = & cmd /c "`"$(Join-Path $npmDir 'dsh.cmd')`" --version 2>&1"
$verText = $ver -join ' '
if ($LASTEXITCODE -ne 0 -or $verText -notmatch ([regex]::Escape($expectVer))) {
    throw "CLI 验证失败（期望 $expectVer）：$verText"
}
Write-Host "[OK] dsh --version => $verText" -ForegroundColor Green
foreach ($f in @('dsh.cmd','dsh.ps1','dsh')) {
    if ((Get-FileHash (Join-Path $npmDir $f)).Hash -ne (Get-FileHash (Join-Path $binDir $f)).Hash) { throw "两处 $f 哈希不一致" }
}
Write-Host '[OK] npm 与 .bin 两处三文件逐字节一致' -ForegroundColor Green
```

## 交付前自查清单

- [ ] 1. 是否先定位「解包停在第几步」（第 4 步 throw=联接层 MI-R0；第 7 步红=落位/shim 层），并按 §症状反查 对号？〔MI-R6、MI-R5〕
- [ ] 2. 是否先确认脚本版本（2026-10-26 前旧脚本/旧包/包内快照副本会复现已修缺陷）？〔MI-R7〕
- [ ] 3. 联接重建是否已迭代到收敛，且「target 是待建联接」与「target 真缺失」分开报？收敛后仍缺条数是否为 0（不为 0 时核对 target 是否落在打包排除目录）？〔MI-R0、MI-R7-P2〕
- [ ] 4. `manifest.danglingJunctionCount` 是否为 0？（对已发出的旧包该值恒为 83/97，改不了，别空转；不为 0 时把源机 `junctions.dryrun.json` 这批 link 目录名抄下作运行期 Cannot find module 候选清单，逐条确认可承受缺失）源机悬空是否按三分类逐条处理并重扫到「悬空 0」（不是只看修复脚本成功计数）？〔MI-R11、MI-R16〕
- [ ] 5. 解包后联接总数是否与 **`junctions.json` 的 `count`** 对账一致（不是 manifest.junctionCount）？是否按 `junctions.dryrun.json` 全量补检过 link 存在性？〔MI-R8〕
- [ ] 6. 落点是否参数化（`-DshPath`）？`fix-shims.ps1` 调用处、`Resolve-TargetPath` 映射、V1/V3/V4 路径三处是否未写死 `<DSH_ROOT>`？非默认落点时 NODE_PATH 是否随落点重定位（dsh.ps1 与 sh 版正斜杠+反斜杠各一次）？〔MI-R12、MI-R3〕
- [ ] 7. 版本比对是否取自 `manifest.dshVersion` 而非硬编码 `0.2.0-rc.2`？〔MI-R13〕
- [ ] 8. 三 shim 是否斜杠方向按原文件、入口行全换、sh 版通用旧锚点残留=0、幂等判断用带引号字串、形态不符时抛错停止而非强改？`.bin` 与 `%APPDATA%\npm` 两处是否都改且哈希两两一致？〔MI-R2、MI-R4〕
- [ ] 9. 修改前是否备份为 `.bak-shimfix-<时间戳>`，脚本可重复执行，收尾是否实跑客观验证（而非「文件已写入」）？〔MI-R10、MI-R8〕
- [ ] 10. 传输层（卷数/总字节/SHA256 对照**当前** manifest）、抽样 junction、npm 池、内核实体是否已用客观信号逐层排除？〔MI-R9〕
- [ ] 11. 打包端五项门禁是否补齐（悬空 0 / target 不落排除目录 / 排除清单与文档对账 / 工作副本目录排除 / P5 用户主目录字面量清零）？是否禁用 `-Force`？是否先干跑？〔MI-R7、MI-R14〕
- [ ] 12. 打包被「内核进程仍在运行」拦住时，是否按精确判据（内核入口 bin.js 或 3080/3112 监听）核实，而非 `-match 'dsh'` 误报？〔MI-R23〕
- [ ] 13. 所有子脚本调用是否 pwsh→powershell 回退？分卷引导是否含全部解包入口？排除清单里有无带通配符的绝对路径（有则运行时展开，否则 RC=16）？`Join-Path`/`Split-Path` 入参是否都在使用前赋值？动态排除时 `profiles\node_modules` 是否保留？〔MI-R15、MI-R19、MI-R18、MI-R17〕
- [ ] 14. 是否全量包？`manifest.packMode` 是否 `full-state-20261028`、`includedState` 各项 `true`、解包端 V6 断言方向与该字段同源？锁/shm/bak/浏览器档案是否双道排除？`python-engine` 是否只排 `.venv`、`models` 仍在？〔MI-R20、MI-R21〕
- [ ] 15. 目标机 Node v24 是否确认（全扫候选后按版本筛，不命中即 break、不删自定义候选）？分卷与 `deploy-oneclick.ps1`/`③办公机-一键部署.bat` 是否同目录？进包 ps1 是否带 UTF-8 BOM、bat 是否 chcp 65001+纯 ASCII、OutputEncoding setter 是否 try/catch？〔MI-R22、MI-R25、MI-R24〕
- [ ] 16. 打包机与目标机用户名不同时，是否已对进包全部脚本 grep `C:\Users\<打包机用户>` 清到只剩 MI-R29 豁免（体检 `[跳过] xxx 未安装`、补丁静默不生效指向本条）？〔MI-R26〕
- [ ] 17. 主目录参数化后是否做了三信号验证（`-Status` 报真实版本 / 锚点字串 grep 到位 / `node --check` 与 PS Parser 全量通过）？补丁器扫描根是否含 profile 侧 `.pnpm` 副本并用 `require.resolve` 实测加载份带 marker？〔MI-R27、MI-R28〕
- [ ] 18. 批量替换是否排除了「拿旧机路径当数据」的字面量（`_tmp\remap-cwd.cjs`、`_tmp\simulate-bootstrap.cjs`、`backup\`），保留处是否加注释？〔MI-R29〕
- [ ] 19. 兜底核对：逐条比对 MI-R0–MI-R29，任一规则未被以上检查点覆盖即补查。
