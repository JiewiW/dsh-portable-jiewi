<#
.SYNOPSIS
  检测并重建 profile 级 node_modules（插件安装树）。

.DESCRIPTION
  DSH 插件不装在 D:\dsh\node_modules（那是引擎），而是装在
    $env:USERPROFILE\.dsh\profiles\<name>\node_modules
  迁移/换用户/换盘后，这个目录里的 pnpm 硬链接会断到原机器路径，
  表现为 DSH 启动时 20+ 个 bundle 全部 skipping / cannot resolve。

  损坏判据（任一满足即认定需重建）：
    ① node_modules 目录整体不存在
    ② .modules.yaml 缺失（pnpm 元数据文件，hoisted 也会生成）
    ③ 顶层目录数 < 20（hoisted linker 正常 100+）

  修复流程：
    1. 损坏的 node_modules 先重命名为 node_modules.bak-broken-<时间戳>（不是删除）
    2. cd <profileDir> && pnpm install --prefer-offline
       （profile 的 .npmrc 已指向本机 store-dir：
        store-dir=C:\Users\<当前用户>\AppData\Local\pnpm\store\v11）
    3. 验证 .modules.yaml 存在 + 顶层目录数 ≥ 20

  -Silent：无改动时零输出；始终返回 [pscustomobject]。
  -ForceProfile：即使未检测到损坏也强制重建（用于迁移后预防性重建）。
#>
[CmdletBinding()]
param(
    [switch]$Silent,
    [switch]$ForceProfile,
    [int]$MinTopLevelDirs = 20,
    [string]$ProfilesRoot = '',
    [string]$NodeHome      = '',
    [string]$PnpmCmd       = ''
)

$ErrorActionPreference = 'Continue'

if ([string]::IsNullOrWhiteSpace($ProfilesRoot)) {
    $ProfilesRoot = Join-Path $env:USERPROFILE '.dsh\profiles'
}

# 确保 pnpm 可用：先查 PATH，再尝试注入 NodeHome
function Get-PnpmCommand {
    param([string]$Preferred)
    if (-not [string]::IsNullOrWhiteSpace($Preferred)) {
        if (Get-Command $Preferred -ErrorAction SilentlyContinue) { return $Preferred }
    }
    $cmd = Get-Command pnpm -ErrorAction SilentlyContinue
    if ($null -ne $cmd) { return 'pnpm' }
    return $null
}

function Test-ProfileNodeModulesHealth {
    param([string]$NodeModulesPath, [int]$MinDirs, [string]$PackageJsonPath = '')

    if (-not (Test-Path -LiteralPath $NodeModulesPath)) {
        return [pscustomobject]@{ Healthy = $false; Reason = 'node_modules 目录不存在'; TopDirs = 0; HasModulesYaml = $false }
    }

    $hasYaml = Test-Path -LiteralPath (Join-Path $NodeModulesPath '.modules.yaml')
    $topDirs = (Get-ChildItem -LiteralPath $NodeModulesPath -Directory -Force -ErrorAction SilentlyContinue | Measure-Object).Count

    if (-not $hasYaml) {
        return [pscustomobject]@{ Healthy = $false; Reason = '.modules.yaml 缺失'; TopDirs = $topDirs; HasModulesYaml = $false }
    }

    # 布局差异（2026-11-27）：新版 pnpm 默认 isolated linker，顶层 node_modules 只链
    # 直接依赖（docrev022-compat 只有 dsh-doc-review，顶层就是 3 个条目 + .bin/.pnpm），
    # 旧 hoisted 布局才是 100+。死守"顶层 < 20 即损坏"会让 isolated profile 每次启动
    # 都被误判、反复重建并堆积 node_modules.bak-broken-*。改为按 .modules.yaml 的
    # nodeLinker 分流：isolated 校验 package.json 的直接依赖是否都在位；hoisted 保留旧阈值。
    $linker = 'unknown'
    try {
        $yamlText = Get-Content -LiteralPath (Join-Path $NodeModulesPath '.modules.yaml') -Raw -Encoding UTF8
        if ($yamlText -match '"nodeLinker":\s*"([A-Za-z]+)"') { $linker = $Matches[1] }
    } catch { }

    if ($linker -eq 'isolated') {
        if ([string]::IsNullOrWhiteSpace($PackageJsonPath) -or -not (Test-Path -LiteralPath $PackageJsonPath)) {
            return [pscustomobject]@{ Healthy = $true; Reason = 'OK (isolated, 无 package.json 可校验)'; TopDirs = $topDirs; HasModulesYaml = $hasYaml }
        }
        $deps = @()
        try {
            $pkg = Get-Content -LiteralPath $PackageJsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($null -ne $pkg.dependencies) { $deps = @($pkg.dependencies.PSObject.Properties.Name) }
        } catch {
            return [pscustomobject]@{ Healthy = $false; Reason = "package.json 解析失败：$($_.Exception.Message)"; TopDirs = $topDirs; HasModulesYaml = $hasYaml }
        }
        $missing = @($deps | Where-Object { -not (Test-Path -LiteralPath (Join-Path $NodeModulesPath $_)) })
        if ($missing.Count -gt 0) {
            return [pscustomobject]@{ Healthy = $false; Reason = ("isolated 布局缺少直接依赖：" + ($missing -join ', ')); TopDirs = $topDirs; HasModulesYaml = $hasYaml }
        }
        return [pscustomobject]@{ Healthy = $true; Reason = 'OK (isolated)'; TopDirs = $topDirs; HasModulesYaml = $hasYaml }
    }

    if ($topDirs -lt $MinDirs) {
        # 精简布局（单依赖沙箱 profile，如 sb-side-coder-flash 只有 .pnpm + 1 个插件）
        # 顶层目录天然 < 阈值；只要 package.json 声明的直接依赖都在位，就不是损坏。
        # 否则每次启动都会把它判死、重建一遍并堆积 node_modules.bak-broken-*。
        if (-not [string]::IsNullOrWhiteSpace($PackageJsonPath) -and (Test-Path -LiteralPath $PackageJsonPath)) {
            try {
                $thinPkg = Get-Content -LiteralPath $PackageJsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
                $thinDeps = @()
                if ($null -ne $thinPkg.dependencies) { $thinDeps = @($thinPkg.dependencies.PSObject.Properties.Name) }
                $thinMissing = @($thinDeps | Where-Object { -not (Test-Path -LiteralPath (Join-Path $NodeModulesPath $_)) })
                if ($thinMissing.Count -eq 0) {
                    return [pscustomobject]@{ Healthy = $true; Reason = "OK (直接依赖齐全 $($thinDeps.Count) 个；顶层 $topDirs 属精简布局)"; TopDirs = $topDirs; HasModulesYaml = $hasYaml }
                }
            } catch { }
        }
        return [pscustomobject]@{ Healthy = $false; Reason = "顶层目录仅 $topDirs（阈值 $MinDirs）"; TopDirs = $topDirs; HasModulesYaml = $hasYaml }
    }
    return [pscustomobject]@{ Healthy = $true; Reason = 'OK'; TopDirs = $topDirs; HasModulesYaml = $hasYaml }
}

function Backup-BrokenNodeModules {
    param([string]$NodeModulesPath)
    $parent = Split-Path -Parent $NodeModulesPath
    $name   = Split-Path -Leaf $NodeModulesPath
    $stamp  = (Get-Date).ToString('yyyyMMdd-HHmmss')
    $backup = Join-Path $parent "$name.bak-broken-$stamp"
    Move-Item -LiteralPath $NodeModulesPath -Destination $backup -Force
    return $backup
}

function Repair-ProfileNodeModules {
    param(
        [string]$ProfileDir,
        [string]$PnpmCommand,
        [string]$NodeHome
    )

    $nodeModulesPath = Join-Path $ProfileDir 'node_modules'
    $packageJson     = Join-Path $ProfileDir 'package.json'
    $lockYaml        = Join-Path $ProfileDir 'pnpm-lock.yaml'
    $npmrc           = Join-Path $ProfileDir '.npmrc'

    # 前置检查：必需文件都在
    if (-not (Test-Path -LiteralPath $packageJson)) {
        return [pscustomobject]@{ Success = $false; Detail = "package.json 不存在：$packageJson" }
    }
    if (-not (Test-Path -LiteralPath $lockYaml)) {
        return [pscustomobject]@{ Success = $false; Detail = "pnpm-lock.yaml 不存在：$lockYaml" }
    }

    # pnpm 可用
    if ([string]::IsNullOrWhiteSpace($PnpmCommand)) {
        $PnpmCommand = Get-PnpmCommand -Preferred $PnpmCmd
    }
    if ([string]::IsNullOrWhiteSpace($PnpmCommand)) {
        # 尝试从 NodeHome 注入 PATH 后再找
        if (-not [string]::IsNullOrWhiteSpace($NodeHome) -and (Test-Path -LiteralPath (Join-Path $NodeHome 'pnpm.cmd'))) {
            $PnpmCommand = Join-Path $NodeHome 'pnpm.cmd'
        }
    }
    if ([string]::IsNullOrWhiteSpace($PnpmCommand)) {
        return [pscustomobject]@{ Success = $false; Detail = 'pnpm 不可用，请先安装 pnpm' }
    }

    # 备份损坏的 node_modules（若存在）
    $backupPath = $null
    if (Test-Path -LiteralPath $nodeModulesPath) {
        try {
            $backupPath = Backup-BrokenNodeModules -NodeModulesPath $nodeModulesPath
        } catch {
            return [pscustomobject]@{ Success = $false; Detail = "备份 node_modules 失败：$($_.Exception.Message)" }
        }
    }

    # 重建
    Push-Location -LiteralPath $ProfileDir
    try {
        $installOutput = & $PnpmCommand install --prefer-offline 2>&1
        $installOk = ($LASTEXITCODE -eq 0)
    } finally {
        Pop-Location
    }

    if (-not $installOk) {
        # 重建失败 → 把备份还原回去
        if ($null -ne $backupPath -and -not (Test-Path -LiteralPath $nodeModulesPath)) {
            Move-Item -LiteralPath $backupPath -Destination $nodeModulesPath -Force
        }
        $lastLines = $installOutput | Select-Object -Last 5
        return [pscustomobject]@{
            Success = $false
            Detail  = "pnpm install 失败（exit $LASTEXITCODE）。最后几行: $($lastLines -join ' | ')"
            Backup  = $backupPath
        }
    }

    # 验证
    $verify = Test-ProfileNodeModulesHealth -NodeModulesPath $nodeModulesPath -MinDirs $MinTopLevelDirs -PackageJsonPath $packageJson
    if (-not $verify.Healthy) {
        return [pscustomobject]@{
            Success = $false
            Detail  = "重建后仍不健康：$($verify.Reason)"
            Backup  = $backupPath
        }
    }

    return [pscustomobject]@{
        Success       = $true
        Detail        = "重建完成：$($verify.TopDirs) 个顶层目录"
        Backup        = $backupPath
        TopDirs       = $verify.TopDirs
        HasModulesYaml = $verify.HasModulesYaml
    }
}

# ---------------------------------------------------------------- main ---

$fixedItems   = @()
$failedItems   = @()
$checkedCount  = 0

if (-not (Test-Path -LiteralPath $ProfilesRoot)) {
    if (-not $Silent) {
        Write-Host ("[profile-node-modules] profiles 根不存在：{0}（首次安装？跳过）" -f $ProfilesRoot) -ForegroundColor DarkGray
    }
    return [pscustomobject]@{ FixedItems = @($fixedItems); Failed = @($failedItems); ProfilesChecked = 0 }
}

# 确保 pnpm 可用（脚本入口再查一次，免得多次调用时漏掉）
$pnpmAvailable = Get-PnpmCommand -Preferred $PnpmCmd

# 只认含 package.json + pnpm-lock.yaml 的子目录为 profile——
# profiles 根下会混进 node_modules 残留等非 profile 目录。
$profiles = @(Get-ChildItem -LiteralPath $ProfilesRoot -Directory -Force -ErrorAction SilentlyContinue |
              Where-Object {
                  (Test-Path -LiteralPath (Join-Path $_.FullName 'package.json')) -and
                  (Test-Path -LiteralPath (Join-Path $_.FullName 'pnpm-lock.yaml'))
              })
foreach ($profile in $profiles) {
    $checkedCount++
    $profileDir = $profile.FullName
    $profileNm  = Join-Path $profileDir 'node_modules'
    $label      = $profile.Name

    $health = Test-ProfileNodeModulesHealth -NodeModulesPath $profileNm -MinDirs $MinTopLevelDirs -PackageJsonPath (Join-Path $profileDir 'package.json')

    $needRepair = $ForceProfile.IsPresent -or -not $health.Healthy
    if (-not $needRepair) {
        continue
    }

    $reasonText = if ($ForceProfile.IsPresent) { '强制重建' } else { "检测到损坏：$($health.Reason)" }
    if (-not $Silent) {
        Write-Host ''
        Write-Host ("[profile-node-modules] {0}  {1}" -f $label, $reasonText) -ForegroundColor Yellow
        Write-Host ("  正在 pnpm install 重建…" -f $label) -ForegroundColor Cyan
    }

    $result = Repair-ProfileNodeModules -ProfileDir $profileDir -PnpmCommand $pnpmAvailable -NodeHome $NodeHome

    if ($result.Success) {
        $msg = if ($null -ne $result.Backup) {
            ("{0}：损坏备份 → {1}，重建 {2} 个顶层目录" -f $label, (Split-Path $result.Backup -Leaf), $result.TopDirs)
        } else {
            ("{0}：新建 {1} 个顶层目录" -f $label, $result.TopDirs)
        }
        $fixedItems += $msg
        if (-not $Silent) {
            Write-Host ("  [已修] {0}" -f $msg) -ForegroundColor Green
        }
    } else {
        $msg = ("{0}：{1}" -f $label, $result.Detail)
        $failedItems += $msg
        if (-not $Silent) {
            Write-Host ("  [失败] {0}" -f $msg) -ForegroundColor Red
            if ($null -ne $result.Backup) {
                Write-Host ("         原损坏目录备份在：{0}" -f $result.Backup) -ForegroundColor DarkGray
            }
        }
    }
}

if (-not $Silent -and $checkedCount -gt 0 -and $fixedItems.Count -eq 0 -and $failedItems.Count -eq 0) {
    Write-Host ("[profile-node-modules] {0} 个 profile 全部健康" -f $checkedCount) -ForegroundColor Green
}

return [pscustomobject]@{
    FixedItems      = @($fixedItems)
    Failed          = @($failedItems)
    ProfilesChecked = $checkedCount
    HealthyProfiles = $checkedCount - $fixedItems.Count - $failedItems.Count
}
