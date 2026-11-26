<#
.SYNOPSIS
  dsh-portable 一键引导：把当前仓库还原成一套可直接运行的定制 DSH。

.DESCRIPTION
  做四件事（全部幂等，可重复执行）：
    1. 在仓库根目录安装 DSH 引擎依赖（@deepseek-ai/dsh@0.2.0-rc.2 + node-pty）。
    2. 把 profile/ 里的清单、patch 和锁文件部署到 ~/.dsh/profiles/web。
    3. 在 profile 目录执行 pnpm install，按 plugins.txt 锁定的版本安装全部插件
       （第三方插件只记录清单和版本，包体不入库；billion-context 等自定义 fork
       直接指向 JiewiW 名下的 GitHub commit）。
    4. 调用 DSH.ps1 的启动自检链，自动重打所有内核/插件补丁 —— 补丁零手工操作。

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
    [switch]$NoBrowser
)

$ErrorActionPreference = 'Stop'
$RepoRoot = $PSScriptRoot
$ProfileSource = Join-Path $RepoRoot 'profile'
$ProfileTarget = Join-Path $env:USERPROFILE '.dsh\profiles\web'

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
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $ProfileTarget) | Out-Null
# 只覆盖配方文件，不动 node_modules / 会话 / 用户数据
foreach ($name in @('package.json', 'pnpm-lock.yaml', '.npmrc', 'cordis.patch.yml', 'cordis.yml')) {
    $src = Join-Path $ProfileSource $name
    if (Test-Path -LiteralPath $src) {
        Copy-Item -LiteralPath $src -Destination (Join-Path $ProfileTarget $name) -Force
    }
}
Write-Host '  profile 配置已同步（node_modules 与会话数据保持原样）。' -ForegroundColor Green

# ------------------------------------------------------- 3) 安装插件 ---
Write-Step '安装 profile 插件（版本由 pnpm-lock.yaml 锁定）'
Push-Location -LiteralPath $ProfileTarget
try {
    & pnpm install
    if ($LASTEXITCODE -ne 0) { throw "插件安装失败（exit $LASTEXITCODE）。" }
} finally { Pop-Location }

# ------------------------------------------------------- 4) 启动 + 补丁链 ---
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
