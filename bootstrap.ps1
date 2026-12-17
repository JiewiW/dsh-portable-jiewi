<#
.SYNOPSIS
  dsh-portable 一键引导：把当前仓库还原成一套可直接运行的定制 DSH。

.DESCRIPTION
  做五件事（全部幂等，可重复执行）：
    1. 在仓库根目录安装 DSH 引擎依赖（@deepseek-ai/dsh@0.3.0-rc.3 + node-pty）。
    2. 把 profile/ 里的清单、patch 和锁文件部署到 ~/.dsh/profiles/web。
    3. 把仓库 skills/ 里的技能目录部署到 ~/.dsh/skills（只覆盖仓库带来的技能，
       不动目标机上其余技能；可用 -SkipSkills 跳过）。仓库内技能均已参数化脱敏，
       不含打包机绝对路径/邮箱/账号。
    4. 在 profile 目录执行 pnpm install，按 pnpm-lock.yaml 锁定的版本安装全部插件
       （第三方插件只记录清单和版本，包体不入库；dsh-proactive-compaction 为公共 npm 包，
       dsh-doc-review / dsh-injection-tune 等以 github: 指向 JiewiW 名下的版本标签。
    5. 调用 DSH.ps1 的启动自检链，自动重打所有内核/插件补丁 —— 补丁零手工操作。

  用法（在新机器上）：
      powershell -ExecutionPolicy Bypass -File .\bootstrap.ps1
      # 或指定引擎目录 / 端口：
      powershell -ExecutionPolicy Bypass -File .\bootstrap.ps1 -WebPort 3080 -NodeHome 'D:\Software\nodejs'

  前置要求：Node.js v24.x、pnpm、Git（含 GitHub 凭据）。
#>
[CmdletBinding()]
param(
    [string]$NodeHome = '',
    [int]$WebPort = 3080,
    [switch]$SkipLaunch,
    [switch]$NoBrowser,
    [switch]$SkipSkills,
    # 2026-12-09 缺陷修复（Bug 8）：cordis.patch.yml 是「机器本地活配置」，
    # 运行时会被 DSH 回写（模型 catalog、账号、Git Bash 路径、默认模型、insert 段）。
    # 默认不再整份覆盖；只有显式传本开关才覆盖。
    [switch]$ForceProfileConfig,
    # 2026-12-09 缺陷修复（Bug 4）：国内网络下 registry.npmjs.org 可达但慢，
    # 且 cloudflared / cpu-features 的 install 脚本会去 GitHub Release 拉二进制而挂死。
    # 默认走国内镜像 + 跳过生命周期脚本；需要完整能力时用 -FullInstallScripts 放开。
    [string]$RegistryMirror = 'https://registry.npmmirror.com',
    [switch]$FullInstallScripts
)

$ErrorActionPreference = 'Stop'
$RepoRoot = $PSScriptRoot
$ProfileSource = Join-Path $RepoRoot 'profile'
$ProfileTarget = Join-Path $env:USERPROFILE '.dsh\profiles\web'
$SkillsSource = Join-Path $RepoRoot 'skills'
$SkillsTarget = Join-Path $env:USERPROFILE '.dsh\skills'

function Write-Step([string]$msg) { Write-Host "`n[bootstrap] $msg" -ForegroundColor Cyan }

# ---------------------------------------------------------------- 0) 前置检查 ---
Write-Step '检查前置工具（node / pnpm / git）'
foreach ($tool in @('node', 'pnpm', 'git')) {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
        throw "缺少 $tool，请先安装并加入 PATH。"
    }
}
$nodeVersion = & node --version
if ($nodeVersion -notmatch '^v24\.') {
    Write-Host "  [!!] 检测到 node $nodeVersion；本机补丁针对 v24 ABI 编译，版本不符可能导致原生模块崩溃。" -ForegroundColor Yellow
} else {
    Write-Host "  node $nodeVersion OK" -ForegroundColor Green
}

# pnpm 主版本校验（2026-12-11 第二轮报告建议项）：
# 根 pnpm-workspace.yaml 用 allowBuilds 白名单管控生命周期脚本，而 allowBuilds 是 pnpm 10+
# 的语义。pnpm 9 不认这个字段，会把所有 postinstall 全都跑一遍 —— 实测 9.15.4 上第 1 步
# 耗时 14m42s（含 node-pty 拷 conpty.dll），网络差或脚本挂死时可能十几分钟卡住。
# 这里只警告不阻断：pnpm 9 仍能装成功，强行中止反而挡住可用环境。
$pnpmVersionLine = [string]((& pnpm --version) 2>$null)
# 2026-12-11 第三轮：原正则 '^(\d+)\.' 不匹配带前导空白的输出（如 " 9.15.4"），
# 一旦命中不了就静默走"未知版本"分支、完全跳过下面这段警告，用户得不到任何提示。
# 先 Trim() 再匹配，并容忍 v 前缀（`pnpm --version` 本身不带 v，但某些包装脚本会加）。
$pnpmVersionLine = $pnpmVersionLine.Trim()
$pnpmMajor = $null
if ($pnpmVersionLine -match '^v?(\d+)\.') { $pnpmMajor = [int]$Matches[1] }
if ($null -ne $pnpmMajor -and $pnpmMajor -lt 10) {
    Write-Host "  [!!] 检测到 pnpm $pnpmVersionLine（主版本 < 10）。" -ForegroundColor Yellow
    Write-Host '       pnpm-workspace.yaml 的 allowBuilds 白名单只在 pnpm 10+ 生效，' -ForegroundColor Yellow
    Write-Host '       当前版本会执行全部 postinstall（node-pty 等），第 1 步可能耗时十几分钟甚至卡住。' -ForegroundColor Yellow
    Write-Host '       建议先升级：npm i -g pnpm@latest' -ForegroundColor Yellow
} elseif ($null -ne $pnpmMajor) {
    Write-Host "  pnpm $pnpmVersionLine OK（allowBuilds 生效）" -ForegroundColor Green
}

# ------------------------------------------------------- 1) 引擎依赖安装 ---
Write-Step "在 $RepoRoot 安装 DSH 引擎依赖"
Push-Location -LiteralPath $RepoRoot
try {
    # 2026-12-10 干净 clone 修复（Bug 6）：该步曾为裸命令，-RegistryMirror 传了也白传，
    # 国内网络下直连 registry.npmjs.org 极慢甚至卡死。与第 4 步保持一致走镜像。
    # 故意不加 --ignore-scripts：node-pty 的 postinstall 要拷 conpty.dll/OpenConsole.exe，
    # 跳过会缺终端能力；云构建脚本挂死由根 pnpm-workspace.yaml 的 allowBuilds 白名单管控。
    & pnpm install --frozen-lockfile "--registry=$RegistryMirror"
    if ($LASTEXITCODE -ne 0) { throw "引擎依赖安装失败（exit $LASTEXITCODE）。" }
} finally { Pop-Location }
if (-not (Test-Path -LiteralPath (Join-Path $RepoRoot 'node_modules\.bin\dsh.cmd'))) {
    throw '引擎依赖安装后未找到 node_modules\.bin\dsh.cmd。'
}

# ------------------------------------------------------- 2) 部署 profile ---
Write-Step "部署 profile 到 $ProfileTarget"
New-Item -ItemType Directory -Force -Path $ProfileTarget | Out-Null

# 2026-12-09 缺陷修复（Bug 8）：清单类文件（package.json / pnpm-lock.yaml /
# pnpm-workspace.yaml / .npmrc）是配方资产，整份同步；
# cordis.patch.yml 是「机器本地活配置」——运行时会被 DSH 回写真实账号、
# Git Bash 路径、模型 catalog、默认模型与 insert 段，整份覆盖会丢 5 类内容。
# 因此它只在目标不存在时复制，已存在时输出差异摘要并要求显式 -ForceProfileConfig。
foreach ($name in @('package.json', 'pnpm-lock.yaml', 'pnpm-workspace.yaml', '.npmrc', 'cordis.yml')) {
    $src = Join-Path $ProfileSource $name
    if (Test-Path -LiteralPath $src) {
        Copy-Item -LiteralPath $src -Destination (Join-Path $ProfileTarget $name) -Force
    }
}

$patchSource = Join-Path $ProfileSource 'cordis.patch.yml'
$patchTarget = Join-Path $ProfileTarget 'cordis.patch.yml'
if (Test-Path -LiteralPath $patchSource) {
    if (-not (Test-Path -LiteralPath $patchTarget)) {
        Copy-Item -LiteralPath $patchSource -Destination $patchTarget -Force
        Write-Host '  cordis.patch.yml 首次部署（目标机原本没有）。' -ForegroundColor Green
    } elseif ($ForceProfileConfig) {
        $backup = "$patchTarget.bak-before-bootstrap-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
        Copy-Item -LiteralPath $patchTarget -Destination $backup -Force
        Copy-Item -LiteralPath $patchSource -Destination $patchTarget -Force
        Write-Host "  [!!] 已按 -ForceProfileConfig 覆盖 cordis.patch.yml（原文件备份为 $(Split-Path -Leaf $backup)）。" -ForegroundColor Yellow
        Write-Host '       账号 / Git Bash 路径 / 默认模型 / 模型 catalog / insert 段会回到配方模板值，需手工回填。' -ForegroundColor Yellow
    } else {
        # 差异摘要：只报 5 类会丢的内容，不做逐行 diff
        $srcText = Get-Content -LiteralPath $patchSource -Raw -Encoding UTF8
        $dstText = Get-Content -LiteralPath $patchTarget -Raw -Encoding UTF8
        $diffNotes = @()
        # 2026-12-10：模板里实际仍存在的占位符只有 <ACCOUNT_ID_CN>；
        # <ACCOUNT_ID_2>/<GIT_BASH_PATH> 早已移除，不再参与差异检查（空跑还会误导数量）。
        if ($srcText.Contains('<ACCOUNT_ID_CN>') -and -not $dstText.Contains('<ACCOUNT_ID_CN>')) { $diffNotes += '账号（配方为占位符 <ACCOUNT_ID_CN>，本机已有真实值）' }
        if ($dstText -match 'lastCatalog') { $diffNotes += '模型目录 lastCatalog（运行时回写）' }
        if ($srcText -match '(?m)^\s*model:\s' -and ($srcText -split '(?m)^\s*model:\s')[1] -ne ($dstText -split '(?m)^\s*model:\s')[1]) { $diffNotes += '默认模型' }
        if ($srcText.Contains('insert:') -ne $dstText.Contains('insert:')) { $diffNotes += 'insert 段（可选能力挂载点）' }
        if ($diffNotes.Count -gt 0) {
            Write-Host '  cordis.patch.yml 已存在，保留本机版本（未覆盖）。差异类别：' -ForegroundColor Yellow
            foreach ($n in $diffNotes) { Write-Host "    - $n" -ForegroundColor Yellow }
            Write-Host '  如需用配方模板整份覆盖，请加 -ForceProfileConfig（会先自动备份）。' -ForegroundColor Yellow
        } else {
            Write-Host '  cordis.patch.yml 已存在，保留本机版本（未检测到 5 类差异）。' -ForegroundColor Green
        }
    }
}
Write-Host '  profile 配置已同步（node_modules 与会话数据保持原样）。' -ForegroundColor Green

# Git Bash 路径自动回填：cordis.patch.yml 里保留 <GIT_BASH_PATH> 占位符，
# 这里按本机实际安装位置探测并替换，避免把盘符写死导致新机侧栏终端失效。
# 探测顺序：git 可执行文件反推 → 常见安装位置 → PATH 上的 bash。
function Resolve-GitBashPath {
    # 1) 由 git 的安装位置反推：<GitRoot>\cmd\git.exe 或 <GitRoot>\mingw64\bin\git.exe
    $gitCmd = Get-Command git -ErrorAction SilentlyContinue
    if ($gitCmd) {
        $gitExe = $gitCmd.Source
        $gitRoot = $null
        if ($gitExe -match '^(.*?)\\cmd\\git\.exe$') { $gitRoot = $Matches[1] }
        elseif ($gitExe -match '^(.*?)\\mingw64\\bin\\git\.exe$') { $gitRoot = $Matches[1] }
        elseif ($gitExe -match '^(.*?)\\bin\\git\.exe$') { $gitRoot = $Matches[1] }
        if ($gitRoot) {
            $candidate = Join-Path $gitRoot 'bin\bash.exe'
            if (Test-Path -LiteralPath $candidate) { return $candidate }
        }
    }
    # 2) 常见安装位置
    foreach ($base in @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:LOCALAPPDATA)) {
        if ([string]::IsNullOrWhiteSpace($base)) { continue }
        $candidate = Join-Path $base 'Git\bin\bash.exe'
        if (Test-Path -LiteralPath $candidate) { return $candidate }
    }
    # 3) PATH 上的 bash
    $bashCmd = Get-Command bash -ErrorAction SilentlyContinue
    if ($bashCmd) { return $bashCmd.Source }
    return $null
}

$patchFile = Join-Path $ProfileTarget 'cordis.patch.yml'
if (Test-Path -LiteralPath $patchFile) {
    $patchText = Get-Content -LiteralPath $patchFile -Raw -Encoding UTF8
    if ($patchText.Contains('<GIT_BASH_PATH>')) {
        $gitBash = Resolve-GitBashPath
        if ($gitBash) {
            # 统一成正斜杠，YAML 里无需转义
            $gitBashYaml = $gitBash -replace '\\', '/'
            $patchText = $patchText.Replace('<GIT_BASH_PATH>', $gitBashYaml)
            Set-Content -LiteralPath $patchFile -Value $patchText -Encoding UTF8 -NoNewline
            Write-Host "  Git Bash 路径已回填：$gitBashYaml" -ForegroundColor Green
        } else {
            Write-Host ''
            Write-Host '  [!!] 未探测到 Git Bash，cordis.patch.yml 仍保留 <GIT_BASH_PATH> 占位符。' -ForegroundColor Yellow
            Write-Host '       侧栏终端将不可用；安装 Git for Windows 后重跑 bootstrap 即可自动回填。' -ForegroundColor Yellow
            Write-Host ''
        }
    }
}

# Edge 可执行路径自动回填（2026-12-11 第二轮报告 Bug 2 的根治做法）：
# cordis.patch.yml 的 chrome-devtools MCP 段带了一条机器相关路径
#   --executablePath=C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe
# 换机器 / 没装 Edge 时这条要么指向不存在的位置，要么整段该删。上一轮在值里加单引号
# 反而把引号变成了 argv 的一部分（spawn 拿到 "'C:/...'"，fs.existsSync 为 false），
# 所以这里不靠猜：按候选清单探测真实存在的位置，命中就回填，全不中就把整条 argv 删掉
# 并在 YAML 里留下说明，避免"MCP 启动着但一调用就失败"的静默失效。
function Resolve-EdgeExecutable {
    $candidates = @(
        (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe'),
        (Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe'),
        (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\Application\msedge.exe')
    )
    foreach ($c in $candidates) {
        if ([string]::IsNullOrWhiteSpace($c)) { continue }
        if (Test-Path -LiteralPath $c) { return $c }
    }
    return $null
}

if (Test-Path -LiteralPath $patchFile) {
    $edgeLinePattern = "(?m)^(\s*)- '--executablePath=[^']*'\s*$"
    $patchEdgeText = Get-Content -LiteralPath $patchFile -Raw -Encoding UTF8
    if ($patchEdgeText -match $edgeLinePattern) {
        $edgeExe = Resolve-EdgeExecutable
        if ($edgeExe) {
            $edgeYaml = $edgeExe -replace '\\', '/'
            # 只换值，保留原有缩进与单引号形态（单引号是 YAML 界定符，不在值内）
            $newText = [regex]::Replace($patchEdgeText, $edgeLinePattern, { param($m) "$($m.Groups[1].Value)- '--executablePath=$edgeYaml'" })
            if ($newText -ne $patchEdgeText) {
                Set-Content -LiteralPath $patchFile -Value $newText -Encoding UTF8 -NoNewline
                Write-Host "  Edge 可执行路径已回填：$edgeYaml" -ForegroundColor Green
            } else {
                Write-Host "  Edge 可执行路径已正确（$edgeYaml）。" -ForegroundColor Green
            }
        } else {
            Write-Host ''
            Write-Host '  [!!] 未探测到 Microsoft Edge，chrome-devtools MCP 的 --executablePath 行已移除。' -ForegroundColor Yellow
            Write-Host '       mcp__chrome_devtools__* 工具将不可用；安装 Edge 后重跑 bootstrap 会自动回填。' -ForegroundColor Yellow
            Write-Host '       如需用其它 Chromium 内核浏览器，请手工把该行改成你的浏览器可执行文件路径。' -ForegroundColor Yellow
            Write-Host ''
            $newText = [regex]::Replace($patchEdgeText, $edgeLinePattern + "\r?\n?", '')
            Set-Content -LiteralPath $patchFile -Value $newText -Encoding UTF8 -NoNewline
        }
    }
}

# 账号占位符校验（2026-12-10 干净 clone 修复 Bug 3）：
# 模板里的 <ACCOUNT_ID_CN> 是脱敏占位符，必须在本机回填真实账号才能对话。旧版只提示
# 不阻断，导致 bootstrap "成功"、Web 也 200，但发消息时账号无效。这里改为 fail-fast，
# 并定位到具体行号，方便一次改完。<ACCOUNT_ID_2>/<GIT_BASH_PATH> 已不存在于模板，
# 不再比对（旧版比对这两个字符串属于空跑，提示数量对不上）。
if (Test-Path -LiteralPath $patchFile) {
    $patchLines = Get-Content -LiteralPath $patchFile -Encoding UTF8
    $accountHits = @()
    for ($i = 0; $i -lt $patchLines.Count; $i++) {
        if ($patchLines[$i].Contains('<ACCOUNT_ID_CN>')) {
            $accountHits += ('{0}:{1}' -f $patchFile, ($i + 1))
        }
    }
    if ($accountHits.Count -gt 0) {
        Write-Host ''
        Write-Host ("  [!!] cordis.patch.yml 仍有 {0} 处账号占位符未回填：" -f $accountHits.Count) -ForegroundColor Yellow
        foreach ($hit in $accountHits) { Write-Host "       $hit" -ForegroundColor Yellow }
        Write-Host ''
        throw "账号占位符 <ACCOUNT_ID_CN> 未回填（$($accountHits.Count) 处）。请在 ~/.dsh/profiles/web/cordis.patch.yml 中替换为真实账号 ID 后重跑 bootstrap；未回填时 DSH 虽能启动但无法对话。"
    }
    Write-Host '  账号占位符已回填（cordis.patch.yml 无 <ACCOUNT_ID_CN> 残留）。' -ForegroundColor Green
}

# ------------------------------------------------------- 3) 部署 skills ---
if ($SkipSkills) {
    Write-Step '已跳过 skills 部署（-SkipSkills）。'
} elseif (Test-Path -LiteralPath $SkillsSource) {
    Write-Step "部署 skills 到 $SkillsTarget"
    New-Item -ItemType Directory -Force -Path $SkillsTarget | Out-Null
    $deployed = 0
    foreach ($dir in Get-ChildItem -LiteralPath $SkillsSource -Directory) {
        # 只覆盖仓库带来的同名技能目录；目标机其余技能原样保留
        Copy-Item -LiteralPath $dir.FullName -Destination $SkillsTarget -Recurse -Force
        $deployed++
    }
    Write-Host "  $deployed 个技能目录已同步到 ~/.dsh/skills（其余技能未触碰）。" -ForegroundColor Green
} else {
    Write-Host "  [!!] 仓库无 skills/ 目录，跳过技能部署。" -ForegroundColor Yellow
}

# ------------------------------------------------- 3b) 部署用户级规则 AGENTS.md ---
# ~/.dsh/AGENTS.md 是用户级强制规则（技能表的触发映射都写在这里），技能正文大量
# 引用它；漏部署会出现「AGENTS.md 指向的技能名在磁盘上不存在」。整份覆盖，
# 覆盖前备份，保持与新机可复现。
$agentsSource = Join-Path $RepoRoot 'AGENTS.md'
$agentsTarget = Join-Path $env:USERPROFILE '.dsh\AGENTS.md'
if (Test-Path -LiteralPath $agentsSource) {
    Write-Step "部署用户级规则到 $agentsTarget"
    if (Test-Path -LiteralPath $agentsTarget) {
        $agentsBackup = "$agentsTarget.bak-before-bootstrap-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
        Copy-Item -LiteralPath $agentsTarget -Destination $agentsBackup -Force
        Write-Host "  已备份原 AGENTS.md 为 $(Split-Path -Leaf $agentsBackup)。" -ForegroundColor DarkGray
    }
    Copy-Item -LiteralPath $agentsSource -Destination $agentsTarget -Force
    Write-Host '  AGENTS.md 已部署。' -ForegroundColor Green
} else {
    Write-Host '  [note] 仓库无 AGENTS.md，跳过用户级规则部署。' -ForegroundColor DarkYellow
}

# ------------------------------------------------------- 4) 安装插件 ---
Write-Step '安装 profile 插件（版本由 pnpm-lock.yaml 锁定）'

# 2026-12-09 缺陷修复（Bug 3）：pnpm 在 frozen 校验失败之前就已经执行了
# "Recreating node_modules"，会把在役 profile 的依赖树整个清空（只剩 .pnpm 等
# 4 项），随后 DSH 直接 Cannot find package。这里先把清单与锁文件备份，
# 再用 --lockfile-only 做一次「预演」：能通过才真装，不通过就立刻停手并保留备份。
$manifestBackupDir = Join-Path $ProfileTarget ".bootstrap-backup-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
New-Item -ItemType Directory -Force -Path $manifestBackupDir | Out-Null
foreach ($name in @('package.json', 'pnpm-lock.yaml', 'pnpm-workspace.yaml', '.npmrc')) {
    $src = Join-Path $ProfileTarget $name
    if (Test-Path -LiteralPath $src) { Copy-Item -LiteralPath $src -Destination $manifestBackupDir -Force }
}
Write-Host "  清单已备份到 $(Split-Path -Leaf $manifestBackupDir)（安装失败可原样还原）。" -ForegroundColor DarkGray

Push-Location -LiteralPath $ProfileTarget
try {
    # Bug 4：镜像 + 跳过生命周期脚本。cloudflared 会从 GitHub Release 拉二进制、
    # cpu-features 会跑 node-gyp，两者在受限网络下会无限挂住。
    $installArgs = @(
        'install', '--frozen-lockfile', '--prefer-offline',
        "--registry=$RegistryMirror",
        '--config.auto-install-peers=false'
    )
    if (-not $FullInstallScripts) { $installArgs += '--ignore-scripts' }

    Write-Host '  预演：只校验锁文件与清单是否一致（不触碰 node_modules）' -ForegroundColor DarkGray
    & pnpm @installArgs '--lockfile-only'
    if ($LASTEXITCODE -ne 0) {
        throw "锁文件预演失败（exit $LASTEXITCODE）：清单与 pnpm-lock.yaml 不一致，已中止，node_modules 未被改动。备份在 $manifestBackupDir"
    }

    Write-Host '  预演通过，开始实际安装' -ForegroundColor DarkGray
    & pnpm @installArgs
    if ($LASTEXITCODE -ne 0) { throw "插件安装失败（exit $LASTEXITCODE）。清单备份在 $manifestBackupDir" }
} finally { Pop-Location }

# Bug 11：pnpm 只保留锁文件里声明的包，profile 里手工放置的核心包「影子副本」
# （cosmokit / dsh-tools / schemastery）每次安装都会被裁掉，插件按旧名解析失败。
# 修复脚本挂在 DSH.ps1 的启动自检链里，只在冷启动时跑 —— 所以安装完必须
# 显式跑一次，确认修复项归零再算安装完成。
Write-Step '修复 profile 影子副本（junction 化）'
$shadowFix = Join-Path $RepoRoot 'DSH-fix-profile-shadowed-deps.ps1'
if (Test-Path -LiteralPath $shadowFix) {
    Push-Location -LiteralPath $RepoRoot
    try {
        & $shadowFix -DshRoot $RepoRoot
        Write-Host '  影子副本修复已执行（详见上方 [fixed] 行；第二次运行应归零）。' -ForegroundColor Green
    } catch {
        Write-Host "  [!!] 影子副本修复脚本报错：$($_.Exception.Message)" -ForegroundColor Yellow
        Write-Host '       插件可能因模块实例分裂而加载失败；可手工重跑该脚本。' -ForegroundColor Yellow
    } finally { Pop-Location }
} else {
    Write-Host "  [!!] 未找到 DSH-fix-profile-shadowed-deps.ps1，跳过（插件可能解析失败）。" -ForegroundColor Yellow
}

# Bug 9：浏览器能力靠 cordis.patch.yml 的 mcp-chrome-devtools 段，依赖
# @deepseek-ai/dsh-mcp-client。该包无法进锁文件（需联网重算，受限网络下会挂死），
# 因此在 profile 里单独补装；装不上只降级该能力，不影响整体启动。
$patchTargetPath = Join-Path $ProfileTarget 'cordis.patch.yml'
if ((Test-Path -LiteralPath $patchTargetPath) -and
    (Get-Content -LiteralPath $patchTargetPath -Raw -Encoding UTF8).Contains('dsh-mcp-client')) {
    Write-Step '补装浏览器 MCP 客户端（cordis.patch.yml 的 mcp-chrome-devtools 段依赖）'
    Push-Location -LiteralPath $ProfileTarget
    try {
        & pnpm add '@deepseek-ai/dsh-mcp-client@0.3.0-rc.3' "--registry=$RegistryMirror" '--ignore-scripts' '--config.auto-install-peers=false'
        if ($LASTEXITCODE -ne 0) {
            Write-Host '  [!!] dsh-mcp-client 补装失败：浏览器 MCP 段将加载失败（failOnStartupError:false，其余功能不受影响）。' -ForegroundColor Yellow
            Write-Host '       可稍后手工重跑：pnpm add @deepseek-ai/dsh-mcp-client@0.3.0-rc.3' -ForegroundColor Yellow
        } else {
            Write-Host '  dsh-mcp-client 已装。' -ForegroundColor Green
        }
    } finally { Pop-Location }
}

# ------------------------------------------------------- 5) 启动 + 补丁链 ---
if ($SkipLaunch) {
    Write-Step '已跳过启动（--SkipLaunch）。首次启动请运行：'
    Write-Host "  powershell -ExecutionPolicy Bypass -File .\DSH.ps1 -DshRoot '$RepoRoot'" -ForegroundColor Yellow
} else {
    Write-Step '启动 DSH（DSH.ps1 会自动重打全部内核 / 插件补丁）'
    $launchArgs = @('-DshRoot', $RepoRoot, '-WebPort', $WebPort)
    if (-not [string]::IsNullOrWhiteSpace($NodeHome)) { $launchArgs += @('-NodeHome', $NodeHome) }
    if ($NoBrowser) { $launchArgs += '-NoBrowser' }
    & (Join-Path $RepoRoot 'DSH.ps1') @launchArgs
}

Write-Step '引导完成。'
