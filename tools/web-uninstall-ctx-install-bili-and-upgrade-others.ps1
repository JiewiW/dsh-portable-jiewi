# ==========================================================================
#  一键脚本：卸载 dsh-context + 装 billion-context@0.1.204 + 升级其余 npm 第三方插件
#  适用：<USERPROFILE>\.dsh\profiles\web
#  运行方式：完全退出 DSH 后，PowerShell（pwsh 或系统默认）以 Bypass 执行
#    pwsh -ExecutionPolicy Bypass -File D:\dsh\tools\web-uninstall-ctx-install-bili-and-upgrade-others.ps1
#  端口预检：若 3080 仍 LISTENING，脚本直接 exit 2 拒绝执行（防白屏）
# ==========================================================================
$ErrorActionPreference = 'Stop'
$env:HTTP_PROXY  = 'http://127.0.0.1:10808'
$env:HTTPS_PROXY = 'http://127.0.0.1:10808'

$webProfile    = Join-Path $env:USERPROFILE '.dsh\profiles\web'
$dshCmd        = 'D:\dsh\node_modules\.bin\dsh.cmd'
$fixShadowed   = 'D:\dsh\DSH-fix-profile-shadowed-deps.ps1'
$backupTag     = Get-Date -Format 'yyyyMMdd-HHmmss'

Write-Host "[1/6] 预检 3080 端口" -ForegroundColor Cyan
$port3080 = Get-NetTCPConnection -State Listen -LocalPort 3080 -ErrorAction SilentlyContinue
if ($port3080) {
    Write-Host "[ABORT] 3080 仍被 PID $($port3080.OwningProcess) 占用 —— 请先完全退出 DSH（托盘后台也要关）再重试" -ForegroundColor Red
    exit 2
}
Write-Host "       3080 空闲 ✓" -ForegroundColor Green

Write-Host "[2/6] 备份 web profile 关键文件 (后缀 .bak-$backupTag)" -ForegroundColor Cyan
$bkFiles = @('package.json','pnpm-workspace.yaml','cordis.patch.yml')
foreach ($f in $bkFiles) {
    $src = Join-Path $webProfile $f
    if (Test-Path $src) { Copy-Item $src "$src.bak-$backupTag" }
}
Write-Host "       备份完成" -ForegroundColor Green

# 2b. 备份 node_modules/.modules.yaml（store 元数据，PI-R13 坏态兜底）
$modYaml = Join-Path $webProfile 'node_modules\.modules.yaml'
if (Test-Path $modYaml) {
    Copy-Item $modYaml "$modYaml.bak-$backupTag"
    Write-Host "       modules.yaml 备份" -ForegroundColor DarkGray
}

Write-Host "[3/6] 卸载 dsh-context" -ForegroundColor Cyan
Push-Location $webProfile
& $dshCmd plugin --profile web remove dsh-context
if ($LASTEXITCODE -ne 0) { Write-Host "[FAIL] dsh-context 卸载 exit=$LASTEXITCODE" -ForegroundColor Red; Pop-Location; exit 3 }
Write-Host "       dsh-context 卸载 exit=$LASTEXITCODE ✓" -ForegroundColor Green

Write-Host "[4/6] 安装 billion-context@0.1.204" -ForegroundColor Cyan
& $dshCmd plugin --profile web add billion-context@0.1.204
$addExit = $LASTEXITCODE
# PI-R13 兜底：遇到 ERR_PNPM_UNEXPECTED_STORE 时备份删除 modules.yaml 重试
if ($addExit -ne 0) {
    Write-Host "       首次安装 exit=$addExit —— 检查是否 store 元数据问题" -ForegroundColor Yellow
    $modYaml2 = Join-Path $webProfile 'node_modules\.modules.yaml'
    if ((Test-Path $modYaml2) -and ((Get-Content $modYaml2 -Raw) -match 'UNEXPECTED_STORE|storeDir')) {
        Write-Host "       命中 store 元数据异常，备份删除 modules.yaml 后重试" -ForegroundColor Yellow
        Copy-Item $modYaml2 "$modYaml2.bak-stale-store-$backupTag"
        Remove-Item $modYaml2
        & $dshCmd plugin --profile web add billion-context@0.1.204
        $addExit = $LASTEXITCODE
    }
}
if ($addExit -ne 0) { Write-Host "[FAIL] billion-context 安装 exit=$addExit" -ForegroundColor Red; Pop-Location; exit 4 }
Write-Host "       billion-context 安装 exit=$addExit ✓" -ForegroundColor Green

# PI-R2 兜底：dsh plugin add 可能未自动登记 bundles（实测空 patches profile 上漏登记）
$pkgJson = Join-Path $webProfile 'package.json'
$pkg = Get-Content $pkgJson -Raw | ConvertFrom-Json
if (($pkg.'dsh.profile.bundles' | Where-Object { $_ -eq 'billion-context' }).Count -eq 0) {
    Write-Host "       补充 dsh.profile.bundles 条目" -ForegroundColor Yellow
    $bundles = @($pkg.'dsh.profile.bundles' | Where-Object { $_ -ne $null }) + 'billion-context'
    # 含句点的 dotted property 可能不存在，先判存在再赋，否则 Add-Member 创建
    if ($pkg.PSObject.Properties['dsh.profile.bundles']) {
        $pkg.'dsh.profile.bundles' = $bundles
    } else {
        $pkg | Add-Member -NotePropertyName 'dsh.profile.bundles' -NotePropertyValue $bundles
    }
    $pkg | ConvertTo-Json -Depth 100 | Set-Content -Encoding utf8 $pkgJson
}

Write-Host "[5/6] 升级其余 npm 第三方插件" -ForegroundColor Cyan
$upgrades = @(
    'billion-context@0.1.204'   # 刚刚装了，不会重复；但先留着不升级它
    '@a9i5k4/dsh-auto-memory@latest',
    'dshmarket@latest',
    'dsh-builtin-browser@latest',
    'dsh-global-rules@latest',
    'dsh-plugin-dev-kb@latest',
    'dsh-session-kit@latest',
    '@deepseek-ai/schemastery@latest'
)
foreach ($u in $upgrades[1..($upgrades.Count-1)]) {
    Write-Host "       升级 $u ..." -ForegroundColor DarkGray
    & $dshCmd plugin --profile web add $u 2>&1 | Select-Object -Last 3
}

Write-Host "[6/6] 跑 junction fix" -ForegroundColor Cyan
Pop-Location
& $fixShadowed
Write-Host ''
Write-Host '=========================================' -ForegroundColor Green
Write-Host "  完成！请用桌面 $env:USERPROFILE\Desktop\DSH.ps1 启动 DSH" -ForegroundColor Green
Write-Host '=========================================' -ForegroundColor Green
