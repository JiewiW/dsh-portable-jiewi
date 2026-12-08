<#
.SYNOPSIS
  dsh-portable 一键引导：把当前仓库还原成一套可直接运行的定制 DSH。

.DESCRIPTION
  做五件事（全部幂等，可重复执行）：
    1. 在仓库根目录安装 DSH 引擎依赖（@deepseek-ai/dsh@0.2.2-rc.5 + node-pty）。
    2. 把 profile/ 里的清单、patch 和锁文件部署到 ~/.dsh/profiles/web。
    3. 把仓库 skills/ 里的技能目录部署到 ~/.dsh/skills（只覆盖仓库带来的技能，
       不动目标机上其余技能；可用 -SkipSkills 跳过）。仓库内技能均已参数化脱敏，
       不含打包机绝对路径/邮箱/账号。
    4. 在 profile 目录执行 pnpm install，按 pnpm-lock.yaml 锁定的版本安装全部插件
       （第三方插件只记录清单和版本，包体不入库；billion-context 等自定义 fork
       直接指向 JiewiW 名下的 GitHub commit）。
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
    [switch]$SkipSkills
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

# ------------------------------------------------------- 1) 引擎依赖安装 ---
Write-Step "在 $RepoRoot 安装 DSH 引擎依赖"
Push-Location -LiteralPath $RepoRoot
try {
    & pnpm install --frozen-lockfile
    if ($LASTEXITCODE -ne 0) { throw "引擎依赖安装失败（exit $LASTEXITCODE）。" }
} finally { Pop-Location }
if (-not (Test-Path -LiteralPath (Join-Path $RepoRoot 'node_modules\.bin\dsh.cmd'))) {
    throw '引擎依赖安装后未找到 node_modules\.bin\dsh.cmd。'
}

# ------------------------------------------------------- 2) 部署 profile ---
Write-Step "部署 profile 到 $ProfileTarget"
New-Item -ItemType Directory -Force -Path $ProfileTarget | Out-Null
# 只覆盖配方文件，不动 node_modules / 会话 / 用户数据
foreach ($name in @('package.json', 'pnpm-lock.yaml', 'pnpm-workspace.yaml', '.npmrc', 'cordis.patch.yml', 'cordis.yml')) {
    $src = Join-Path $ProfileSource $name
    if (Test-Path -LiteralPath $src) {
        Copy-Item -LiteralPath $src -Destination (Join-Path $ProfileTarget $name) -Force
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

# 账号占位符校验（缺陷报告 #13）：cordis.patch.yml 里的 <ACCOUNT_ID_CN>/<ACCOUNT_ID_2>
# 是脱敏占位符，需在本机回填为真实账号才能命中私聊/群聊路由。bootstrap 不自动猜值，
# 只在未回填时醒目提示，避免"配置看着对、实际路由全不生效"的静默失效。
if (Test-Path -LiteralPath $patchFile) {
    $patchText = Get-Content -LiteralPath $patchFile -Raw -Encoding UTF8
    $placeholders = @()
    foreach ($ph in @('<ACCOUNT_ID_CN>', '<ACCOUNT_ID_2>')) {
        if ($patchText.Contains($ph)) { $placeholders += $ph }
    }
    if ($placeholders.Count -gt 0) {
        Write-Host ''
        Write-Host ("  [!!] cordis.patch.yml 仍有 {0} 个账号占位符未回填：{1}" -f $placeholders.Count, ($placeholders -join ', ')) -ForegroundColor Yellow
        Write-Host '       请在 ~/.dsh/profiles/web/cordis.patch.yml 中把占位符替换为你的真实账号 ID，' -ForegroundColor Yellow
        Write-Host '       否则私聊/群聊路由规则不会命中。回填后重启 DSH 生效。' -ForegroundColor Yellow
        Write-Host ''
    } else {
        Write-Host '  账号占位符已回填（cordis.patch.yml 无 <ACCOUNT_ID_*> 残留）。' -ForegroundColor Green
    }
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

# ------------------------------------------------------- 4) 安装插件 ---
Write-Step '安装 profile 插件（版本由 pnpm-lock.yaml 锁定）'
Push-Location -LiteralPath $ProfileTarget
try {
    & pnpm install
    if ($LASTEXITCODE -ne 0) { throw "插件安装失败（exit $LASTEXITCODE）。" }
} finally { Pop-Location }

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
