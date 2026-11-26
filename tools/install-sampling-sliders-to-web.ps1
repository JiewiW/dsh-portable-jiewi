# ============================================================
# dsh-sampling-sliders 正式装入 web profile 一键脚本
# 适用: DSH 0.2.0-rc.2 (web profile)
# 前置: 3080 完全关闭(含托盘/后台窗口)后由用户自行运行
# 运行: powershell -ExecutionPolicy Bypass -File D:\dsh\tools\install-sampling-sliders-to-web.ps1
# 说明: 插件为本地 link 包 (D:\dsh\third-party\dsh-sampling-sliders),
#        安装方式为修改 package.json 登记 link 依赖 + pnpm install(幂等)。
# 版本: v2 (2026-10-24 自查修订)
#   - 修复 pnpm 路径: 经 Get-Command 解析 PATH, 兼容 corepack shim
#   - 修复 JSON 写盘: 无 BOM 写入([IO.File]::WriteAllText + UTF8Encoding($false)),
#     pnpm/Node 拒读带 BOM 的 package.json(实测 Invalid package.json)
#   - 移除 --config.confirmModulesPurge (非必需, 默认增量安装; 键名在 12.9.1 源码无明文命中)
#   - 守卫取首条连接; dependencies 空守卫; 产物核验增加插件目录检查
# ============================================================

$ErrorActionPreference = 'Stop'
$OutputEncoding = [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ProgressPreference = 'SilentlyContinue'

$ProfileDir = Join-Path $env:USERPROFILE '.dsh\profiles\web'
$PkgJson    = Join-Path $ProfileDir 'package.json'
$PluginId   = 'dsh-sampling-sliders'
$PluginLink = 'link:D:/dsh/third-party/dsh-sampling-sliders'

# 无 BOM UTF-8 读写器(PS 5.1/7 行为一致)
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

Write-Host '[1/7] 端口守卫: 检查 3080 是否仍在监听...'
$conn3080 = Get-NetTCPConnection -State Listen -LocalPort 3080 -ErrorAction SilentlyContinue | Select-Object -First 1
if ($null -ne $conn3080) {
    Write-Host ("[ABORT] 3080 仍被 PID {0} 占用。请完全退出 DSH(含托盘/后台窗口)后重试。" -f $conn3080.OwningProcess)
    exit 2
}
Write-Host '[OK] 3080 未监听, 可安全安装。'

Write-Host '[2/7] 备份 package.json...'
if (Test-Path $PkgJson) {
    $stamp = Get-Date -Format 'yyyyMMddHHmmss'
    $bak = "$PkgJson.bak-before-sampling-$stamp"
    Copy-Item $PkgJson $bak -Force
    Write-Host "[OK] 已备份到 $bak"
} else {
    Write-Host '[FAIL] web profile package.json 不存在, 中止。'
    exit 3
}

Write-Host '[3/7] 幂等登记依赖与 bundle...'
$pj = [System.IO.File]::ReadAllText($PkgJson, $Utf8NoBom) | ConvertFrom-Json
$changed = $false

# 3a. dependencies 登记 link 依赖
if ($null -eq $pj.dependencies) {
    $pj | Add-Member -NotePropertyName 'dependencies' -NotePropertyValue ([PSCustomObject]@{})
}
if (-not ($pj.dependencies.PSObject.Properties.Name -contains $PluginId)) {
    $pj.dependencies | Add-Member -NotePropertyName $PluginId -NotePropertyValue $PluginLink
    $changed = $true
    Write-Host "[ADD] dependencies.$PluginId = $PluginLink"
} else {
    Write-Host "[SKIP] dependencies.$PluginId 已存在: $($pj.dependencies.$PluginId)"
}

# 3b. dsh.profile.bundles 登记
if ($null -eq $pj.dsh) { $pj | Add-Member -NotePropertyName 'dsh' -NotePropertyValue ([PSCustomObject]@{}) }
if ($null -eq $pj.dsh.profile) { $pj.dsh | Add-Member -NotePropertyName 'profile' -NotePropertyValue ([PSCustomObject]@{}) }
if ($null -eq $pj.dsh.profile.bundles) { $pj.dsh.profile | Add-Member -NotePropertyName 'bundles' -NotePropertyValue @() }
if ($pj.dsh.profile.bundles -notcontains $PluginId) {
    $pj.dsh.profile.bundles += $PluginId
    $changed = $true
    Write-Host "[ADD] dsh.profile.bundles += $PluginId"
} else {
    Write-Host "[SKIP] dsh.profile.bundles 已含 $PluginId"
}

if ($changed) {
    $jsonOut = $pj | ConvertTo-Json -Depth 12
    [System.IO.File]::WriteAllText($PkgJson, $jsonOut, $Utf8NoBom)
    Write-Host '[OK] package.json 已更新(无 BOM UTF-8 写入)。'
} else {
    Write-Host '[SKIP] package.json 无变更, 已是最新。'
}

Write-Host '[4/7] 在 profile 目录执行 pnpm install (增量, 幂等)...'
# 解析 pnpm 可执行路径: PATH 优先, 回退 corepack shim, 再回退 corepack 缓存 mjs
$pnpmCmd = $null
$pnpmResolved = Get-Command pnpm -ErrorAction SilentlyContinue | Select-Object -First 1
if ($null -ne $pnpmResolved) { $pnpmCmd = $pnpmResolved.Source }
if (-not $pnpmCmd -and (Test-Path 'D:\Software\nodejs\pnpm.CMD')) { $pnpmCmd = 'D:\Software\nodejs\pnpm.CMD' }
if (-not $pnpmCmd) {
    $corepackRoot = Join-Path $env:LOCALAPPDATA 'node\corepack\v1\pnpm'
    if (Test-Path $corepackRoot) {
        $latestVer = Get-ChildItem $corepackRoot -Directory -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending | Select-Object -First 1
        if ($null -ne $latestVer) {
            $mjs = Join-Path $latestVer.FullName 'bin\pnpm.mjs'
            if (Test-Path $mjs) { $pnpmCmd = 'node'; $pnpmMjs = $mjs }
        }
    }
}
if (-not $pnpmCmd) {
    Write-Host '[FAIL] 未找到 pnpm 可执行文件, 中止。'
    exit 6
}
Write-Host "[INFO] 使用 pnpm: $pnpmCmd"

Push-Location $ProfileDir
try {
    if ($pnpmMjs) {
        & $pnpmCmd $pnpmMjs install 2>&1 | ForEach-Object { $_.ToString() } | Write-Host
    } else {
        & $pnpmCmd install 2>&1 | ForEach-Object { $_.ToString() } | Write-Host
    }
    $rc = $LASTEXITCODE
    if ($rc -ne 0) {
        Write-Host "[FAIL] pnpm install 退出码 $rc, 中止。"
        exit 4
    }
    Write-Host '[OK] pnpm install 完成。'
} finally {
    Pop-Location
}

Write-Host '[5/7] 运行 junction fix 脚本(自动扫描全部 profile)...'
$fix = 'D:\dsh\DSH-fix-profile-shadowed-deps.ps1'
if (Test-Path $fix) {
    & $fix 2>&1 | ForEach-Object { $_.ToString() } | Write-Host
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[WARN] junction fix 退出码 $LASTEXITCODE (非致命, 继续)"
    } else {
        Write-Host '[OK] junction fix 完成。'
    }
} else {
    Write-Host '[WARN] junction fix 脚本不存在, 跳过(需人工确认布局健康)。'
}

Write-Host '[6/7] 核验产物...'
$checkOk = $true
# ① package.json dependencies 登记
$pj2 = [System.IO.File]::ReadAllText($PkgJson, $Utf8NoBom) | ConvertFrom-Json
if ($null -ne $pj2.dependencies -and ($pj2.dependencies.PSObject.Properties.Name -contains $PluginId)) {
    Write-Host "[OK] ① dependencies 已登记: $($pj2.dependencies.$PluginId)"
} else { Write-Host '[FAIL] ① dependencies 未登记'; $checkOk = $false }

# ② dsh.profile.bundles 登记
if ($null -ne $pj2.dsh.profile.bundles -and ($pj2.dsh.profile.bundles -contains $PluginId)) {
    Write-Host '[OK] ② bundles 已登记'
} else { Write-Host '[FAIL] ② bundles 未登记'; $checkOk = $false }

# ③ node_modules\<pkg> 目录存在(link 包为 junction/symlink)
$pkgDir = Join-Path $ProfileDir "node_modules\$PluginId"
if (Test-Path $pkgDir) {
    $linkType = (Get-Item $pkgDir -Force -ErrorAction SilentlyContinue).LinkType
    Write-Host "[OK] ③ 插件目录存在: $pkgDir (LinkType: $linkType)"
    # ③b dsh.bundle.patch.yml 存在
    $patch = Join-Path $pkgDir 'dsh.bundle.patch.yml'
    if (Test-Path $patch) {
        Write-Host '[OK] ③b dsh.bundle.patch.yml 存在'
    } else {
        Write-Host "[WARN] ③b dsh.bundle.patch.yml 不存在 ($patch) - 继续但请留意"
    }
} else {
    Write-Host "[FAIL] ③ 插件目录不存在: $pkgDir"
    $checkOk = $false
}

# ④ node_modules\.modules.yaml 存在
$modulesYaml = Join-Path $ProfileDir 'node_modules\.modules.yaml'
if (Test-Path $modulesYaml) {
    Write-Host '[OK] ④ .modules.yaml 存在'
} else { Write-Host '[FAIL] ④ .modules.yaml 不存在'; $checkOk = $false }

if (-not $checkOk) {
    Write-Host '[FAIL] 产物核验未全通过, 请检查后重试。'
    exit 5
}

Write-Host '[7/7] 安装完成。'
Write-Host ''
Write-Host "下一步: 通过 $env:USERPROFILE\Desktop\DSH.ps1 启动 DSH。"
Write-Host '启动后在对话输入区右侧应出现 Sampling sliders 面板(Persist/Hot 模式)。'
Write-Host '首次使用: 勾选 Temperature / Max tokens 覆盖开关即可注入采样参数。'
exit 0
