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
      2) 维护 profile 的 dsh-compaction-settings 插件登记（设置页卡片）：确保
         package.json 里 dependencies + dsh.profile.bundles 都已登记。
         ★2026-12-07 起依赖改用 github 源（JiewiW/dsh-compaction-settings#v1.0.0），
         不再写 link:<DshRoot>/... 本机绝对路径 —— 那会让 profile 绑定到单机路径，
         Steam Deck 等其它机器无法安装。历史遗留的 link: 会被自动改写为 github spec。
         插件目录由 pnpm install 从 github 拉取，脚本不再创建 junction。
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
# 2026-12-07：profile 依赖改用 github 源，不再写本机绝对路径 link:（Steam Deck 等其它机器可直接安装）。
# 插件源码仍保留在 $PluginSource，作为 patch-index.cjs 的本地事实源与开发副本。
$GitSpec = 'github:JiewiW/dsh-compaction-settings#v1.0.0'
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

# ---- 2) profile package.json 登记插件（github 依赖，不再是 link:） ----
if (Test-Path -LiteralPath $ProfilePkg) {
    $orig = Read-Text -Path $ProfilePkg
    $pkg = $orig | ConvertFrom-Json
    $depChanged = $false

    # 2026-12-07：依赖改为 github 源（插件已发布到 JiewiW/dsh-compaction-settings#v1.0.0）。
    # 原先强制写 link:<DshRoot>/... 会让 profile 绑定本机绝对路径，Steam Deck 等其它机器无法安装。
    # 现在只做「登记」：缺则补上 github spec，已有则不动（允许人工 pin 到别的 ref）。
    if (-not $pkg.dependencies.PSObject.Properties[$PluginName]) {
        $pkg.dependencies | Add-Member -NotePropertyName $PluginName -NotePropertyValue $GitSpec
        $depChanged = $true
    } elseif ($pkg.dependencies.$PluginName -like 'link:*') {
        # 迁移：把历史遗留的 link: 绝对路径依赖改写成 github spec
        $pkg.dependencies.$PluginName = $GitSpec
        $depChanged = $true
    }
    $bundles = @($pkg.dsh.profile.bundles)
    if ($bundles -notcontains $PluginName) {
        $pkg.dsh.profile.bundles = @($bundles + $PluginName)
        $depChanged = $true
    }
    if ($depChanged) {
        Write-Text -Path $ProfilePkg -Text (($pkg | ConvertTo-Json -Depth 20) + "`n")
        Say "  [登记] profile package.json 已登记 $PluginName（$GitSpec + bundles）" 'Green'
    }
}

# ---- 3) profile node_modules 中的插件目录（由 pnpm 安装，脚本不再建 junction） ----
# 2026-12-07：改为 github 依赖后，node_modules/<name> 由 pnpm install 创建。
# 若仍是历史 junction（指向仓库内 dsh-compaction-settings 目录），说明尚未重装，提示而不擅自删除。
if (Test-Path -LiteralPath $ProfileNodeLink) {
    $item = Get-Item -LiteralPath $ProfileNodeLink -Force
    if ($item.LinkType -eq 'Junction') {
        Say "  [提示] $ProfileNodeLink 仍是 junction -> $($item.Target)；请执行 profile 目录的 pnpm install 让它变成正式安装包" 'Yellow'
    }
}

# ---- 核验产物 ----
$finalSrc = Read-Text -Path $IndexFile
if (-not $finalSrc.Contains($Marker)) { throw '核验失败：index.js 中未找到补丁 marker' }
$finalPkg = (Read-Text -Path $ProfilePkg | ConvertFrom-Json)
if ($finalPkg.dsh.profile.bundles -notcontains $PluginName) { throw '核验失败：profile bundles 未登记插件' }
if (-not (Test-Path -LiteralPath (Join-Path $ProfileNodeLink 'lib\client.js'))) { throw '核验失败：插件目录不可达 lib/client.js（可能需要先 pnpm install）' }
Say '  [核验] schema marker / profile 登记 / 插件目录全部就绪' 'Cyan'

return [pscustomobject]@{ Found = $true; SchemaPatched = $true; ProfileRegistered = $true; NodeLinkOk = $true }
