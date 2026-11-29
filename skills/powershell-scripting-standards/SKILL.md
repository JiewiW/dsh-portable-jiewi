---
name: powershell-scripting-standards
description: 当需要编写 PowerShell 命令/脚本，或遇到命令输出被吞、日志文件不可读（判为 binary）、中文乱码、外部程序输出捕获、.ps1 运行报错、BOM 与编码问题、对象字段取值错误、函数返回值污染，编写或修改 .ps1 脚本、CSV 导出、Tee/Out-File 日志落盘、含中文路径文件处理时使用。触发词：未对文件进行数字签名无法在当前系统上运行该脚本、数字签名、脚本被策略拦截、执行策略、命令输出被吞、日志判为 binary、中文乱码、对象字段取值、BOM 与编码、函数返回值污染、标量比较恒真。
---

# PowerShell Agent 技能

> 定位：**禁忌清单 + 强制铁则**，只收两类高频事故——Unix-Bash 思维迁移、Windows 中文环境输出被吞与编码乱码；不做版本细节与命令大全。
> TL;DR：对象不当文本切；结果不用 `Write-Host`；外部 exe 只信 `$LASTEXITCODE`；编码/BOM 用 .NET API 显式控制；路径单引号；字段存在性查 `PSObject.Properties`；函数返回标量不经输出流；撞环境边界换方案不重试。

## 第一层：强制前置铁则（PS-R1～PS-R8）

### PS-R1 对象管道哲学（最高原则）

PowerShell 管道传递 **.NET 对象**，不是文本流。禁止套用 grep/awk/sed 的逐行文本处理思维：过滤用 `Where-Object`，投影用 `Select-Object`。把对象当字符串切会取错字段（`MatchInfo`/`FileInfo` 被字符串化），过滤与统计全部失真。

### PS-R2 输出可见性铁则（防"被吞"）

"命令跑了但结果/错误消失"在本机有固定成因，逐条堵死：

1. **交付结果禁止 `Write-Host`**：只写屏幕不进输出流，被重定向/捕获时拿不到。返回数据直接输出对象；`Write-Output` 仅在需显式标注数据流时用，二者输出等价。
2. **禁止空 `catch`、禁止只吞不抛**：catch 必须输出错误或重抛；不得在 catch 中覆盖业务状态标志（真实标志被吞会连环出错）。
3. **非终止错误默认不中断、不进 catch**：cmdlet 默认 `ErrorAction=Continue`，出错打印后继续跑。要"出错即停"必须显式 `-ErrorAction Stop`（或 `$ErrorActionPreference = 'Stop'`）。
4. **外部程序的失败信号可能只在 stderr**：只看 stdout 会把失败当成功。调用外部 exe 后必须查 `$LASTEXITCODE`，必要时同时捕获 stderr。
5. **`2>&1` 合并外部命令输出时，stderr 行被包装成 `ErrorRecord` 对象**，不是纯字符串；继续按字符串处理前先 `$_.ToString()`。
6. **非交互/长任务开头关闭进度记录**，防进度信息污染输出：脚本头按 PS-R3-c 设置。

### PS-R3 编码铁则（中文 / 非 ASCII 必守）

**PS-R3-a 本机事故根因（实测）**：PowerShell 5.1 在中文 Windows 上对**无 BOM** 文件默认按系统 ANSI（GBK/CP936）解码。UTF-8 中文被错解码后不只是显示乱码——多字节字符被吞、错位、合并：文件行数失真（实测 1307 行被读成 646 行，误判"内容丢失/被回滚"）、行号偏移（实测约 2 行），按行号定位全部失准。

**PS-R3-b 读写文件的唯一可靠姿势（版本无关，直接抄）**：不要依赖 `Set-Content`/`Out-File` 的 `-Encoding UTF8`——5.1 写带 BOM、7.x 默认无 BOM，行为随版本变。BOM 必须由代码显式控制（BOM 参数按下方决策表选，禁止照搬无 BOM 示例写含中文的 `.ps1`）：

```powershell
$utf8_reader = New-Object System.Text.UTF8Encoding($false)
$text = [System.IO.File]::ReadAllText($path, $utf8_reader)                      # 读：按 UTF-8，无视有无 BOM
[System.IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding($false)))   # 写：$false=无 BOM，$true=带 BOM
```

**PS-R3-c 脚本头固定样板**（含中文输出、调用外部程序时必放）：

```powershell
$OutputEncoding = [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ProgressPreference = 'SilentlyContinue'
```

`$OutputEncoding` 管"向外部程序送数据"的编码，`[Console]::OutputEncoding` 管"解码外部程序输出"，两者必须同时设。

**PS-R3-d** 内容判定优先用宿主自带 read/grep 工具（UTF-8 解码正确）；PowerShell 仅在必须脚本化处理时用，并按 PS-R3-b 写法。

### PS-R4 路径一律单引号

所有文件路径用单引号（`'C:\data\my file.txt'`），规避双引号下反斜杠与引号的隐蔽转义问题。

### PS-R5 禁止 `&&` / `||`

即使 7+ 支持也不用（语义基于 `$?`，不捕获终止错误，与 Bash 不同）。顺序执行用 `;`；cmdlet 成败 `if ($?) {}`；异常 `try/catch`；**判断外部 exe 成败必须用 `$LASTEXITCODE`，不用 `$?`**（`$?` 对原生程序不可靠）。

### PS-R6 对象字段存在性检查（用 `PSObject.Properties`，别信 `@($obj.field)`）

`@($result.FixedItems)` 在字段不存在时把 `$null` 包成单元素数组（`Count = 1` 不是 0），遍历时凭空多一行"修复了 1 处"，下游统计全部偏一。正确姿势（直接抄）：

```powershell
$prop = $result.PSObject.Properties[$field]
if ($null -eq $prop) { continue }        # 字段不存在，跳过
$items = @($prop.Value)
if ($items.Count -eq 0) { continue }    # 字段存在但为空，也跳过
```

### PS-R7 日志文件编码必须显式（PS 5.1 的 Tee/Out-File 默认 UTF-16LE）

- **错**：`& 'x.ps1' args | Tee-Object -FilePath log.txt` → 5.1 下日志落成 UTF-16LE，宿主 read 工具判为 binary 拒绝显示、`ReadAllText` 读出 1 行空。
- **对**（直接抄）：`& 'x.ps1' args *>&1 | Tee-Object -FilePath log.txt -Encoding utf8`。`*>&1` 接管全部流（含 Write-Host 走的 Information 流），`-Encoding utf8` 强制 UTF-8 带 BOM。
- **补救已落盘的 UTF-16LE 日志**：优先用 .NET——`[System.IO.File]::WriteAllText('log_utf8.txt', [System.IO.File]::ReadAllText('log.txt'))`（ReadAllText 自动识别 UTF-16LE，WriteAllText 输出 UTF-8 带 BOM）；本机装有 iconv 时也可 `iconv -f UTF-16LE -t UTF-8 log.txt > log_utf8.txt`。

### PS-R8 函数返回值纪律：标量不经函数输出流

函数体内任何 `Write-Output`（含封装的日志函数）都会冒进函数返回值流，`return $scalar` 与之拼成数组，调用方 `$x -ne 0` 等比较恒真、假报失败。函数既要打日志又要返回标量（退出码/布尔）时：标量必须走 `[ref]$OutRef` 参数或 `$script:` 变量，**函数不 return**；判断外部 exe 退出码在调用后立即取 `$LASTEXITCODE`，不经函数输出流中转。

## 症状速查表（报错/症状 → 条款）

| 报错 / 症状 | 对应条款 |
| --- | --- |
| `ParserError`、`Illegal characters in path`（运行含中文 `.ps1`） | BOM 决策表第 1 行：5.1 无 BOM 按 GBK 解码 |
| `Invalid token '<BOM>'` | BOM 决策表「RunMat 等解析器输入文件」行：输入文件必须无 BOM |
| `EPERM`（管道捕获外部程序输出时） | 环境边界 2：不换绕法重试，改直接执行/落文件中转/拆步 |
| `node -e` 内联代码报 `SyntaxError` | 环境边界 3：引号被命令行层吞掉，改落纯 ASCII 文件执行 |
| 文件行数失真 / 行号偏移 | PS-R3-a：无 BOM 中文文件被按 GBK 错码解码 |
| Excel 打开 CSV 中文乱码 | BOM 决策表「中文版 Excel 直接打开的 CSV」行：必须带 BOM |
| 结果被重定向或调用方捕获后消失 | PS-R2 第 1 条：误用 `Write-Host` 交付 |
| 中文作为命令行参数偶发 `Illegal characters in path` | BOM 决策表「临时 `.ps1`」行：中文不入命令行参数 |
| 日志文件被 read 工具判为 binary / ReadAllText 读出单行空 | PS-R7：5.1 Tee/Out-File 默认 UTF-16LE，须显式 `-Encoding utf8` |
| 自检输出凭空多出"修复了 1 处"等行（字段本不存在） | PS-R6：`@($obj.field)` 对缺失字段是单元素数组，用 `PSObject.Properties` |
| `Start-Process powershell ...` 被拦（"bypasses PowerShell command validation"） | 环境边界 6：改前台 `& script *>&1 \| Tee-Object log` |
| `Set-ExecutionPolicy` 命令 BLOCKED（reg.exe 黑名单） | 环境边界 7：脚本里那行可保留，沙箱验证走临时副本 |
| 返回 `[exit code: 1]` 且 stdout 为空 / 进程疑似被中止 | 环境边界 4：先按中止核实，非零再定位逻辑原因 |
| 跨版本补 BOM 在 PS7 静默无效（`GetEncoding(936)` 返回 `$null`） | BOM 节「跨版本坑」：统一用 `UTF8Encoding` API，不依赖 ACP |
| 调用函数拿布尔/退出码，`$x -ne 0` 比较恒真、假报失败 | PS-R8：日志函数的 Write-Output 冒进返回值流 |

## Unix 思维迁移的真陷阱（其余映射为常规语法，现查即得）

- **`curl` 是别名陷阱**：5.1 指向 `Invoke-WebRequest`、7 可能调用真 curl.exe，禁止裸写；下载用 `Invoke-WebRequest -Uri $url -OutFile 'output.bin'` 或显式 `curl.exe`。
- **`Select-String` 返回 `MatchInfo` 对象**：取文本行访问 `.Line`，不要当字符串切。
- **`Format-List`/`Format-Table` 破坏对象结构**：只能放整条管道**最末尾**展示用，夹在业务处理中间会失真。
- 进程操作用 `Get-Process`/`Stop-Process -Id <精确PID>`，禁止按进程名/命令行通配批量杀。

## BOM 场景决策表

> 同一份"UTF-8"，BOM 有无在不同消费方手里结果相反。按下表显式选择，不要凭习惯。

| 场景 | BOM 要求 | 实测后果 |
| --- | --- | --- |
| PowerShell 5.1 运行**含中文**的 `.ps1` | **必须带 BOM** | 无 BOM 按 GBK 解码 → `ParserError`、`Illegal characters in path`，整份无法执行 |
| RunMat 等解析器的输入文件 / 探针脚本 | **必须无 BOM** | 有 BOM 报 `Invalid token '<BOM>'` |
| 给中文版 Excel 直接打开的 CSV | **带 BOM** | 无 BOM 时 Excel 按 GBK 解析，中文列乱码 |
| 宿主 read/grep 消费的 `.md`/`.txt` | 均可 | 宿主按 UTF-8 正确解码 |
| 临时 `.ps1` | **无 BOM 且全文纯 ASCII** | 含中文字面量、中文路径或中文匹配模式时被按 GBK 解码，触发解析或路径错误；需定位中文文件时用 ASCII 特征串（如 `'(?m)^## run_smi\.m\s*$'`）；中文不要作为命令行参数传入 `.ps1`（偶发 `Illegal characters in path`），改由脚本自行遍历；无法避免中文时按第 1 行带 BOM |
| 其它未列场景（JSON/HTML/配置） | 默认无 BOM；消费方为 PS 5.1 且含中文时按第 1 行 | —— |

**改含中文 `.ps1` 后的 BOM 修复与解析复检**（write/edit 会剥 BOM，改完必须执行）：

```powershell
$path = 'D:\scripts\tool.ps1'
$utf8_with_bom = New-Object System.Text.UTF8Encoding($true)
$text = [System.IO.File]::ReadAllText($path, (New-Object System.Text.UTF8Encoding($false)))
[System.IO.File]::WriteAllText($path, $text, $utf8_with_bom)

$parse_tokens = $null; $parse_errors = $null
[System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$parse_tokens, [ref]$parse_errors) | Out-Null
$parse_errors.Count  # 必须为 0
```

**BOM 修复判据（保守，直接抄）**：已有 BOM → 跳过；非法 UTF-8（疑似 ANSI/GBK 源码）→ 一律不碰（补了只会更糟）；纯 ASCII → 跳过；仅当"合法 UTF-8 且含非 ASCII"时在开头插 3 字节，内容一字节不动。

**BOM 校验**：`($bytes = [System.IO.File]::ReadAllBytes($path))[0..2] -join ' '` 应输出 `239 187 191`（即 EF BB BF）。

**跨版本坑**：`[Text.Encoding]::GetEncoding(936)` 在 PS7 下返回 `$null`（CodePagesEncodingProvider 不可用），旧判据"补 BOM 后解析错误是否减少"会在 PS7 静默变空操作。跨版本脚本不得依赖 ACP 能力，统一用 `UTF8Encoding` API。

## 宿主运行环境边界（实测）

1. **每次命令调用都是全新进程**：变量、函数、当前目录不跨调用保留。多步逻辑写进同一条命令或落盘成文件再调用；固定工作目录由调用参数指定。
2. **EPERM 是环境边界，不是写法错误**：受限环境下程序无法建立命名管道，典型触发是管道捕获外部程序输出（如 Node `spawn`/`exec` 默认 pipe）。报 EPERM 后不换绕法重试同一命令；改直接执行不捕获、输出落文件中转、或拆分多步。PowerShell 自身 cmdlet 间的对象管道不受此限。
3. **内联解释器命令的引号会被命令行层吞掉**：`node -e "..."` 出现单引号或中文时实测报 `SyntaxError`。代码写成临时 `.js`/`.ps1`（纯 ASCII）文件再执行。
4. **退出码判读**：`[exit code: N]` 是真实退出码，非零先定位原因；命令被外部强制中止时可能只报 `[exit code: 1]`，按中止处理，不当命令逻辑失败。
5. **"程序起来了"不等于成功**：验证外部服务启动要同时核对 stdout 出现期望内容、stderr 为空；只看进程存在或端口占用会漏掉启动即崩。
6. **`Start-Process powershell ...` 被拦**（"spawns a child process that bypasses PowerShell command validation"）。长任务脚本改走前台 `& script *>&1 | Tee-Object log.txt`；工具到超时自动转后台，之后读日志、按端口或命令行反查 PID 收尾。
7. **`Set-ExecutionPolicy` 写注册表** → 沙箱里触发 reg.exe 黑名单，整条命令 BLOCKED。脚本里那行可保留（用户双击正常），沙箱内验证走临时副本。

## 生成后自检清单（32 项）

1. 是否把对象管道当文本流做 grep/sed 式处理？〔PS-R1〕
2. 业务结果是否误用 `Write-Host` 交付？〔PS-R2〕
3. 是否存在空 `catch`，或在 catch 中覆盖了业务状态标志？〔PS-R2〕
4. 需要"出错即停"的 cmdlet 是否加了 `-ErrorAction Stop`？〔PS-R2〕
5. 调用外部 exe 后是否查了 `$LASTEXITCODE` 并核对 stderr；`2>&1` 合并后是否把 `ErrorRecord` 先 `ToString` 再处理？〔PS-R2〕
6. 是否出现 `&&` / `||`？〔PS-R5〕
7. 文件读写是否显式控制编码与 BOM（不用 `-Encoding UTF8` 碰运气）？〔PS-R3-b〕
8. BOM 方向是否与消费方匹配（PS 5.1 中文脚本带、RunMat 输入不带、Excel CSV 带）？〔BOM 决策表〕
9. 用 write/edit 改过含中文的 `.ps1` 后，是否补回 BOM 并用 `Parser::ParseFile` 复检解析错误数为 0？〔BOM 决策表〕
10. 临时 `.ps1` 是否为无 BOM 且全文纯 ASCII（无法避免中文时按决策表第 1 行带 BOM）？〔BOM 决策表〕
11. 路径是否全部单引号？〔PS-R4〕
12. `Format-*` 是否只出现在管道末尾？〔陷阱节〕
13. 是否裸写 `curl`？〔陷阱节〕
14. 杀进程是否用 `Stop-Process -Id` 精确 PID，未按进程名/命令行通配批量杀？〔陷阱节〕
15. 是否裸写 `==` / `!=`（应用 `-eq`/`-ne`）？〔附录 A.2〕
16. 是否假设变量/工作目录能跨调用保留？〔环境边界 1〕
17. 是否内联 `node -e` 带引号或中文（应落文件执行）？〔环境边界 3〕
18. 变量名大小写不敏感，是否已用语义前缀命名区分物理量、防止静默覆盖？〔附录 A.1〕
19. `-f` 格式化中的括号方法调用/负号表达式是否已提取为独立变量？〔附录 A.3〕
20. 脚本头是否同时设置 `$OutputEncoding` 与 `[Console]::OutputEncoding`？〔PS-R3-c〕
21. 是否把中文作为命令行参数传入 `.ps1`（应避免，改由脚本自行遍历、ASCII 特征识别）？〔BOM 决策表〕
22. 报 EPERM 后是否停止换绕法重试同一命令（改直接执行/落文件中转/拆步）？〔环境边界 2〕
23. 外部服务启动是否同时核对 stdout 出现期望内容且 stderr 为空？〔环境边界 5〕
24. 返回 `[exit code: 1]` 时是否先按中止场景核实，非零再定位逻辑原因？〔环境边界 4〕
25. 沙箱内是否未执行 `Set-ExecutionPolicy`（脚本保留该行、验证走临时副本）？〔环境边界 7〕
26. 读取/检索文件内容时是否优先用宿主 read/grep 工具？〔PS-R3-d〕
27. 判断对象字段存在/数量时是否用了 `PSObject.Properties[$field]`，而非信任 `@($obj.field)`？〔PS-R6〕
28. Tee-Object/Out-File 是否显式 `-Encoding utf8`，落盘日志能否被宿主 read 直接读出（非 UTF-16LE、未判 binary）？〔PS-R7〕
29. 长任务脚本是否用前台 `& script *>&1 | Tee-Object log`，而非 `Start-Process powershell`？〔环境边界 6〕
30. 含中文 `.ps1` 写完后是否校验首 3 字节 EF BB BF；BOM 修复是否按保守判据（已有 BOM/非法 UTF-8/纯 ASCII 均跳过）？〔BOM 决策表〕
31. 既要打日志又要返回标量的函数，标量是否走 `[ref]`/`$script:` 而非 return；外部 exe 退出码是否在调用后立即取、不经函数输出流中转？〔PS-R8〕
32. 兜底核对：逐条比对 PS-R1～PS-R8（含 PS-R3-a～d）及环境边界 1～7 全部规则，任一规则未被检查点覆盖即补查。〔全文〕

## 附录 A：易错点速查

### A.1 变量
- **变量名大小写不敏感**：`$V` 与 `$v` 是同一变量。数值脚本必须用语义前缀命名区分物理量（如 `$uBody`/`$vSide`/`$wBody`/`$Vmag`），防止大小写差异造成静默覆盖。

### A.2 比较与匹配
- 比较禁止 `==`、`!=`，用 `-eq` / `-ne`（另有 `-gt`/`-lt`/`-ge`/`-le`）；匹配用 `-match` / `-notmatch`；逻辑用 `-and` / `-or` / `-not`。

### A.3 字符串
- 路径与正则永远单引号，防 .NET 正则反斜杠被字符串层吃掉。
- **`-f` 格式化歧义**：参数中出现"带括号的方法调用"或"负号表达式"时解析不可靠；先赋独立变量再格式化：`$speed_value = [math]::Round($Vmag, 2); 'speed={0}' -f $speed_value`。

### A.4 执行策略
- 向权限受限机器分发 `.ps1` 时，在启动命令上按进程放开，不修改系统级策略：`pwsh -ExecutionPolicy Bypass -File 'task.ps1'`。脚本运行期间无法自行绕过执行策略，必须由启动方指定。
