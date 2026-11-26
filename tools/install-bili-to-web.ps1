# install-bili-to-web.ps1
# 在正式 web profile 安装 billion-context（必须在完全退出 DSH/3080 后运行）。
# 背景：@aiwayds/dsh-subagent-registry@0.13.0 发布包 postinstall 引用了未发布的
# scripts/link-dsh-closure.mjs，全新 pnpm 安装必失败，故先关闭该包 allowBuilds；
# closure 链接由 DSH-fix-profile-shadowed-deps.ps1 承担。
# 用法：完全退出 DSH 后，在 PowerShell 中运行
#   powershell -ExecutionPolicy Bypass -File D:\dsh\tools\install-bili-to-web.ps1
# （直接路径调用会被系统执行策略拦截，必须带 -ExecutionPolicy Bypass -File）

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$profileDir = Join-Path $env:USERPROFILE '.dsh\profiles\web'
$dshCmd     = 'D:\dsh\node_modules\.bin\dsh.cmd'
$fixScript  = 'D:\dsh\DSH-fix-profile-shadowed-deps.ps1'
$pkg        = 'billion-context@latest'
$stamp      = Get-Date -Format 'yyyyMMdd-HHmmss'

function Assert-Step($cond, $msg) {
    if (-not $cond) { Write-Host "[FAIL] $msg" -ForegroundColor Red; exit 1 }
    Write-Host "[OK]   $msg" -ForegroundColor Green
}

# 0. 前置：3080 必须已释放（DSH 已完全退出）
$port3080 = Get-NetTCPConnection -State Listen -LocalPort 3080 -ErrorAction SilentlyContinue
if ($port3080) {
    Write-Host "[ABORT] 3080 仍被 PID $($port3080.OwningProcess) 占用——请先完全退出 DSH（含托盘/后台窗口）后再运行本脚本。" -ForegroundColor Red
    exit 2
}
Assert-Step (Test-Path $profileDir) "web profile 目录存在：$profileDir"

# 1. 备份
$pkgJson  = Join-Path $profileDir 'package.json'
$wsYaml   = Join-Path $profileDir 'pnpm-workspace.yaml'
Copy-Item $pkgJson "$pkgJson.bak-before-bili-$stamp" -Force
Copy-Item $wsYaml  "$wsYaml.bak-before-bili-$stamp"  -Force
Assert-Step $true "已备份 package.json 与 pnpm-workspace.yaml（后缀 .bak-before-bili-$stamp）"

# 2. 关闭损坏包的 postinstall（幂等：已是 false 则不改）
$wsText = [System.IO.File]::ReadAllText($wsYaml)
if ($wsText -match "'@aiwayds/dsh-subagent-registry':\s*true") {
    $wsText = $wsText -replace "'@aiwayds/dsh-subagent-registry':\s*true", "'@aiwayds/dsh-subagent-registry': false"
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($wsYaml, $wsText, $utf8NoBom)
    Assert-Step $true "已将 subagent-registry 的 allowBuilds 置为 false"
} else {
    Assert-Step $true "subagent-registry allowBuilds 已非 true，跳过修改"
}

# 3. 安装（工作目录必须是 profile 目录，保证读到 nodeLinker: hoisted）
Push-Location $profileDir
try {
    Write-Host "[RUN]  dsh plugin --profile web add $pkg ..." -ForegroundColor Cyan
    & $dshCmd plugin --profile web add $pkg
    Assert-Step ($LASTEXITCODE -eq 0) "dsh plugin add 退出码 0"
} finally {
    Pop-Location
}

# 4. 修核心包 / 本地插件 junction
Assert-Step (Test-Path $fixScript) "fix 脚本存在：$fixScript"
& $fixScript | Out-Null
Assert-Step $true "已执行 DSH-fix-profile-shadowed-deps.ps1"

# 5. 产物核验
$j = Get-Content $pkgJson -Raw | ConvertFrom-Json
$depOk    = $j.dependencies.PSObject.Properties.Name -contains 'billion-context'
$bundleOk = $j.dsh.profile.bundles -contains 'billion-context'
$entryOk  = Test-Path (Join-Path $profileDir 'node_modules\billion-context\dsh.bundle.patch.yml')
$modulesOk = Test-Path (Join-Path $profileDir 'node_modules\.modules.yaml')
Assert-Step $depOk    'package.json dependencies 已登记 billion-context'
Assert-Step $bundleOk 'dsh.profile.bundles 已登记 billion-context'
Assert-Step $entryOk  'node_modules/billion-context 含 dsh.bundle.patch.yml'
Assert-Step $modulesOk 'node_modules/.modules.yaml 存在（安装树完整）'

Write-Host ''
Write-Host '=== 安装完成 ===' -ForegroundColor Green
Write-Host '请用 DSH.ps1 正常启动 DSH（启动前会自动再跑一次 shadowed deps 自检）。'
Write-Host '启动后在 设置 中应能看到 "bili设置"，billion-context 会自拉起本地压缩代理。'
