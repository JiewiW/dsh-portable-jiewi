<#
    DSH-fix-compaction-settings.ps1

    用途：把 @deepseek-ai/dsh-compaction-basic 的可调旋钮暴露到 DSH 设置页。
    由桌面 DSH.ps1 在每次启动时以 -Silent 自动调用（preflight $checks）。
    幂等 + 升级安全：所有改动用内容锚点/marker 判重；pnpm install / DSH 升级覆盖后重跑即恢复。

    做三件事：
      1) 调用 dsh-compaction-settings/patch-index.cjs，给 pnpm store 里
         dsh-compaction-basic/lib/index.js 的 10 个标量 Config 字段加 .volatile()，
         modelPolicy 隔离为独立非 volatile 常量，constructor 把 this.config 改成
         getter：解包自身 volatile 引用后，用 globalThis.__DSH_COMPACTION_SETTINGS__
         覆盖（该对象由 dsh-compaction-settings 插件 host 半边写入）。
      2) 维护工作目录下的 dsh-compaction-settings 插件（设置页卡片），确保 profile 的
         package.json 里 dependencies + dsh.profile.bundles 都登记 link:<DshRoot>/dsh-compaction-settings，
         并在 profile node_modules 建立指向工作目录的 junction。
      3) 插件声明自有 volatile Config（namespace = dsh-compaction-settings），设置页
         绑定这个 ns 读写；host 半边把值同步到 globalThis 桥接对象供压缩引擎读取。
         原因：compaction-basic 在 web profile 顶层被 disabled、实例运行在 cordis:group
         隔离组内，不是 dsh-settings.describe() 可见的顶层条目，无法直接绑定它的 ns。
         设置值持久化在 profile patch，重启后仍生效。

    为什么需要重放：升级 / pnpm install 会整包重写 pnpm store 中的 dsh-compaction-basic，
    抹掉 volatile 补丁；profile 的 node_modules junction 也可能被重建。脚本每次启动把两处恢复到期望态。

    用法：
      .\DSH-fix-compaction-settings.ps1                 # 应用（幂等）
      .\DSH-fix-compaction-settings.ps1 -Status          # 只读体检（不写盘）
      .\DSH-fix-compaction-settings.ps1 -Restore         # 从 .dsh-orig-compactschema 还原 index.js
      .\DSH-fix-compaction-settings.ps1 -Silent          # 启动器调用
#>
[CmdletBinding()]
param(
    [string]$DshRoot = '',
    [string]$ProfileRoot = (Join-Path $env:USERPROFILE '.dsh\profiles\web'),
    [switch]$Silent,
    [switch]$Restore,
    [switch]$Status
)

$ErrorActionPreference = 'Stop'
# $PSScriptRoot is empty inside a param default under PS 5.1 + `powershell -File`;
# resolve the repo root in the body so the daily start command stays portable.
if ([string]::IsNullOrWhiteSpace($DshRoot)) { $DshRoot = $PSScriptRoot }

$Marker = 'DSH-PATCH:compaction-volatile-settings'
$BackupSuffix = '.dsh-orig-compactschema'
$PluginName = 'dsh-compaction-settings'
$PluginSource = Join-Path $DshRoot $PluginName
$PatchScript = Join-Path $PluginSource 'patch-index.cjs'
$ProfileModules = Join-Path $ProfileRoot 'node_modules'
$ProfilePkg = Join-Path $ProfileRoot 'package.json'
$ProfileNodeLink = Join-Path $ProfileModules $PluginName
$LinkTarget = "link:$($PluginSource.Replace('\', '/'))"
$NodeExe = if ($env:DSH_NODE_EXECUTABLE -and (Test-Path -LiteralPath $env:DSH_NODE_EXECUTABLE)) { $env:DSH_NODE_EXECUTABLE } else { 'node' }

function Say {
    param([string]$Text, [string]$Color = 'Gray')
    if (-not $Silent) { Write-Host $Text -ForegroundColor $Color }
}

function Read-Text {
    param([string]$Path)
    ([System.IO.File]::ReadAllText($Path)) -replace "`r`n", "`n"
}

function Write-Text {
    param([string]$Path, [string]$Text)
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Text, $enc)
}

# ---- 定位 dsh-compaction-basic（pnpm symlink -> 真实路径）----
$CompactionPkg = $null
# 候选路径逐个构造，且只在基路径非空时 Join-Path。
# DSH_INSTALL_DIR 仅由 dsh 自身进程注入；桌面 DSH.ps1 启动 preflight 时该变量为空，
# 直接 Join-Path 会抛 "无法将自变量绑定到参数 Path，因为它为 null"，
# 使整个检查在启动日志里显示 [fail]（实际上该候选可有可无，补丁并不依赖它）。
$Candidates = @((Join-Path $DshRoot 'node_modules\@deepseek-ai\dsh-compaction-basic'))
if ($env:DSH_INSTALL_DIR) {
    $Candidates += (Join-Path $env:DSH_INSTALL_DIR 'node_modules\@deepseek-ai\dsh-compaction-basic')
}
$Candidates += (Join-Path $ProfileModules '@deepseek-ai\dsh-compaction-basic')
foreach ($c in $Candidates) {
    if ($c -and (Test-Path -LiteralPath (Join-Path $c 'lib\index.js'))) { $CompactionPkg = $c; break }
}
if (-not $CompactionPkg) {
    Say '  [跳过] 未找到 dsh-compaction-basic，无需处理' 'DarkYellow'
    return [pscustomobject]@{ Found = $false }
}
$IndexFile = Join-Path $CompactionPkg 'lib\index.js'
$BackupFile = $IndexFile + $BackupSuffix

# ---- 只读体检 ----
if ($Status) {
    $srcNow = Read-Text -Path $IndexFile
    $patched = $srcNow.Contains($Marker)
    $pkgJson = if (Test-Path -LiteralPath $ProfilePkg) { (Read-Text -Path $ProfilePkg | ConvertFrom-Json) } else { $null }
    $registered = $pkgJson -and ($pkgJson.dsh.profile.bundles -contains $PluginName)
    $volCount = ([regex]::Matches($srcNow, '\.volatile\(\)')).Count
    Say ("  [体检] marker={0} volatile字段={1} backup={2} 插件源={3} profile登记={4} junction={5}" -f `
        $patched, $volCount, (Test-Path -LiteralPath $BackupFile), `
        (Test-Path -LiteralPath (Join-Path $PluginSource 'lib\client.js')), `
        $registered, (Test-Path -LiteralPath $ProfileNodeLink))
    return [pscustomobject]@{
        Found = $true; SchemaPatched = $patched; VolatileCount = $volCount
        ProfileRegistered = [bool]$registered
        NodeLinkOk = (Test-Path -LiteralPath $ProfileNodeLink)
    }
}

# ---- 还原 ----
if ($Restore) {
    if (-not (Test-Path -LiteralPath $BackupFile)) { Say '  [跳过] 无备份，无法还原' 'DarkYellow'; return }
    Write-Text -Path $IndexFile -Text (Read-Text -Path $BackupFile)
    Say '  [还原] 已从 .dsh-orig-compactschema 还原 index.js' 'Green'
    return
}

# ---- 1) schema patch（委托 Node 脚本，避开 PS here-string 的 tab 陷阱）----
$srcNow = Read-Text -Path $IndexFile
if (-not $srcNow.Contains($Marker)) {
    if (-not (Test-Path -LiteralPath $PatchScript)) {
        throw "补丁脚本缺失：$PatchScript"
    }
    # 首次打补丁前备份（用规范化文本；后续升级重打不覆盖备份）
    if (-not (Test-Path -LiteralPath $BackupFile)) {
        Write-Text -Path $BackupFile -Text $srcNow
    }
    & $NodeExe $PatchScript $IndexFile
    if ($LASTEXITCODE -ne 0) { throw "patch-index.cjs 失败（exit=$LASTEXITCODE）" }
    Say '  [补丁] dsh-compaction-basic schema volatile + config getter 已应用' 'Green'
}

# ---- 2) profile package.json 登记 link 插件 ----
if (Test-Path -LiteralPath $ProfilePkg) {
    $orig = Read-Text -Path $ProfilePkg
    $pkg = $orig | ConvertFrom-Json
    $depChanged = $false

    if (-not $pkg.dependencies.PSObject.Properties[$PluginName]) {
        $pkg.dependencies | Add-Member -NotePropertyName $PluginName -NotePropertyValue $LinkTarget
        $depChanged = $true
    } elseif ($pkg.dependencies.$PluginName -ne $LinkTarget) {
        $pkg.dependencies.$PluginName = $LinkTarget
        $depChanged = $true
    }
    $bundles = @($pkg.dsh.profile.bundles)
    if ($bundles -notcontains $PluginName) {
        $pkg.dsh.profile.bundles = @($bundles + $PluginName)
        $depChanged = $true
    }
    if ($depChanged) {
        Write-Text -Path $ProfilePkg -Text (($pkg | ConvertTo-Json -Depth 20) + "`n")
        Say "  [登记] profile package.json 已登记 $PluginName（dependencies + bundles）" 'Green'
    }
}

# ---- 3) profile node_modules junction ----
if ((Test-Path -LiteralPath $PluginSource) -and -not (Test-Path -LiteralPath $ProfileNodeLink)) {
    $parent = Split-Path -Parent $ProfileNodeLink
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    New-Item -ItemType Junction -Path $ProfileNodeLink -Target $PluginSource -Force | Out-Null
    Say "  [链接] junction $PluginName -> $PluginSource 已创建" 'Green'
}

# ---- 核验产物 ----
$finalSrc = Read-Text -Path $IndexFile
if (-not $finalSrc.Contains($Marker)) { throw '核验失败：index.js 中未找到补丁 marker' }
$finalPkg = (Read-Text -Path $ProfilePkg | ConvertFrom-Json)
if ($finalPkg.dsh.profile.bundles -notcontains $PluginName) { throw '核验失败：profile bundles 未登记插件' }
if (-not (Test-Path -LiteralPath (Join-Path $ProfileNodeLink 'lib\client.js'))) { throw '核验失败：junction 不可达 client.js' }
Say '  [核验] schema marker / profile 登记 / junction 全部就绪' 'Cyan'

return [pscustomobject]@{ Found = $true; SchemaPatched = $true; ProfileRegistered = $true; NodeLinkOk = $true }
