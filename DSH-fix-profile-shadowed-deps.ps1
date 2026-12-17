<#
    DSH-fix-profile-shadowed-deps.ps1

    启动前自检 ①：修 profile 环境里的"实体副本"，防止模块级 Symbol 分裂与启动卡死。

    背景（实测 <DSH_ROOT> 布局）：
      · 安装树  = <DSH_ROOT>\node_modules\@deepseek-ai\<pkg>          （权威副本）
      · profile = $env:USERPROFILE\.dsh\profiles\<name>\node_modules
      · profile 里 @deepseek-ai 下少数"核心包"应为指向安装树的 junction。
        一旦 pnpm 把它落成实体目录，同一个包就会有两份 module 实例，
        模块级 Symbol（例如 cordis Service/Symbol.for 注册表）随之分裂，
        工具调用或插件注册会随机崩。

      · profile 里本地插件（dsh-*）同样应为指向 <DSH_ROOT> 下开发目录的 junction。
        开发目录里的测试/文档/备份文件不在 profile 副本中，两边共有文件逐字节一致，
        所以 profile 副本是开发目录的子集快照，落成实体目录就会出现双份插件实例。

    开发源按「包名」匹配，不只看目录名：
      目录 dsh-turn-review-main 的包名是 dsh-turn-review，装进 profile 后条目叫
      dsh-turn-review —— 只按目录名会找不到，按包名才能认出来。
      匹配顺序：① <DSH_ROOT>\<条目名> 且其 package.json 的 name 与条目名相同（最明确）；
                ② 否则在 <DSH_ROOT> 下按 package.json 的 name 反查。
      若同一包名对应多个开发目录（如 dsh-cot-anchor 与 dsh-cot-anchor-mirror 同为
      dsh-cot-anchor），一律跳过并报告，绝不猜——猜错会把 profile 指到镜像目录。

    动作原则（与原脚本一致）：
      · 只建/改链接，或把实体目录移入 profile 内的备份目录后再建链接；
      · 不删除任何包，不改动任何脚本内容；
      · 实体目录一律先整体移走备份（不是删除），可原样还原；
      · 只有"副本内容是开发目录的严格子集"时才允许替换，否则跳过并报告。

    输出：-Silent 时只返回结果对象、零打印；否则打印人读报告。
      返回对象字段：
        FixedSymbolSplit  string[]  @deepseek-ai 核心包：实体副本/缺失/错链 → 已改回 junction
        FixedLinks        string[]  本地插件：实体副本/错链 → 已改回 junction
        Skipped           string[]  内容已分叉或目标缺失，为安全跳过
        Profiles          string[]  实际检查到的 profile 目录
#>
[CmdletBinding()]
param(
    [switch]$Silent,
    [switch]$DryRun,
    [string]$DshRoot        = '',
    [string]$ProfilesRoot   = '',
    [string[]]$CorePackages = @('cosmokit', 'dsh-tools', 'schemastery')
)

$ErrorActionPreference = 'Stop'
# 2026-12-07: $PSScriptRoot is empty inside a param default under PS 5.1 + `powershell -File`,
# so the repo root is resolved here instead of hardcoding a machine-specific path.
# These scripts live at <DshRoot>, so $PSScriptRoot is the root itself.
if ([string]::IsNullOrWhiteSpace($DshRoot)) { $DshRoot = $PSScriptRoot }

if ([string]::IsNullOrWhiteSpace($ProfilesRoot)) {
    $ProfilesRoot = Join-Path $env:USERPROFILE '.dsh\profiles'
}

# ---------------------------------------------------------------- helpers ---

function Get-ItemInfo {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) { return $null }

    $linkType = $null
    try { $linkType = $item.LinkType } catch { $linkType = $null }
    $isLink  = $linkType -eq 'Junction' -or $linkType -eq 'SymbolicLink'

    $target = $null
    if ($isLink) {
        $t = $item.Target
        if ($t -is [array]) { $t = $t[0] }
        $target = [string]$t
    }
    return [pscustomobject]@{
        Exists   = $true
        IsLink   = $isLink
        LinkType = $linkType
        Target   = $target
    }
}

function Test-SameTarget {
    param([string]$Existing, [string]$Wanted)
    if ([string]::IsNullOrWhiteSpace($Existing)) { return $false }
    $a = [System.IO.Path]::GetFullPath($Existing).TrimEnd('\')
    $b = [System.IO.Path]::GetFullPath($Wanted).TrimEnd('\')
    return [string]::Equals($a, $b, [System.StringComparison]::OrdinalIgnoreCase)
}

# 把实体目录移进 profile 内的备份目录（移动，不是删除）
function Backup-RealDir {
    param([string]$Path, [string]$BackupRoot, [string]$Label)
    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
    $destDir = Join-Path $BackupRoot $Label
    [void](New-Item -ItemType Directory -Path $BackupRoot -Force)
    $dest = Join-Path $destDir "$($Label)-$stamp"
    [void](New-Item -ItemType Directory -Path $destDir -Force)
    Move-Item -LiteralPath $Path -Destination $dest
    return $dest
}

function New-JunctionAt {
    param([string]$Path, [string]$Target)
    if (-not (Test-Path -LiteralPath $Target)) { throw "junction 目标不存在: $Target" }
    [void](New-Item -ItemType Junction -Path $Path -Target $Target)
}

# 副本是否为开发目录的严格子集（共有文件逐字节一致）。
# 只有 true 才允许把副本换成 junction —— 防止抹掉用户尚未同步的改动。
function Test-CopyIsSubset {
    param([string]$CopyRoot, [string]$DevRoot)
    $copyFiles = @(Get-ChildItem -LiteralPath $CopyRoot -Recurse -File -Force -ErrorAction SilentlyContinue)
    foreach ($f in $copyFiles) {
        $rel = $f.FullName.Substring($CopyRoot.Length + 1)
        $dev = Join-Path $DevRoot $rel
        if (-not (Test-Path -LiteralPath $dev)) { return $false }
        if ((Get-Item -LiteralPath $dev).Length -ne $f.Length) { return $false }
        $h1 = (Get-FileHash -LiteralPath $f.FullName -Algorithm MD5).Hash
        $h2 = (Get-FileHash -LiteralPath $dev     -Algorithm MD5).Hash
        if ($h1 -ne $h2) { return $false }
    }
    return $true
}

function Get-PackageName {
    param([string]$Dir)
    $pj = Join-Path $Dir 'package.json'
    if (-not (Test-Path -LiteralPath $pj)) { return $null }
    try {
        $o = Get-Content -LiteralPath $pj -Raw | ConvertFrom-Json
        if ($null -eq $o.name) { return $null }
        return [string]$o.name
    }
    catch { return $null }
}

# 建立「包名 -> 开发目录列表」索引。只收录包名以 dsh- 开头的目录，
# 这样开发目录本身叫什么名字都不影响（例如 turn-review-main）。
function Get-DevSourceIndex {
    param([string]$Root)
    $index = @{}
    if (-not (Test-Path -LiteralPath $Root)) { return $index }
    Get-ChildItem -LiteralPath $Root -Directory -Force -ErrorAction SilentlyContinue | ForEach-Object {
        $pkgName = Get-PackageName $_.FullName
        if ([string]::IsNullOrWhiteSpace($pkgName)) { return }
        if ($pkgName -notlike 'dsh-*') { return }
        if (-not $index.ContainsKey($pkgName)) { $index[$pkgName] = @() }
        $index[$pkgName] += $_.FullName
    }
    return $index
}

# 解析 profile 条目对应的开发目录。返回 $null 表示没有可用开发源；
# 返回 Ambiguous 标记表示同一包名有多个候选，交由调用方跳过并报告。
function Resolve-DevSource {
    param([string]$EntryName, [string]$DshRoot, [hashtable]$DevIndex)

    # ① 目录名与包名都一致的，最明确，优先
    $exact = Join-Path $DshRoot $EntryName
    if (Test-Path -LiteralPath $exact) {
        $pn = Get-PackageName $exact
        if ($pn -eq $EntryName) {
            return [pscustomobject]@{ DevRoot = $exact; MatchedBy = '目录名+包名'; Ambiguous = $false }
        }
    }

    # ② 按包名反查
    if ($DevIndex.ContainsKey($EntryName)) {
        $hits = @($DevIndex[$EntryName])
        if ($hits.Count -eq 1) {
            return [pscustomobject]@{ DevRoot = $hits[0]; MatchedBy = '包名'; Ambiguous = $false }
        }
        return [pscustomobject]@{ DevRoot = $null; MatchedBy = '包名'; Ambiguous = $true; Candidates = $hits }
    }

    return [pscustomobject]@{ DevRoot = $null; MatchedBy = ''; Ambiguous = $false }
}

# ------------------------------------------------------------------ main ---

$fixedSymbolSplit = @()
$fixedLinks       = @()
$skipped          = @()
$profilesSeen     = @()

$installScope = Join-Path $DshRoot 'node_modules\@deepseek-ai'
$devIndex    = Get-DevSourceIndex -Root $DshRoot

if (Test-Path -LiteralPath $ProfilesRoot) {
    $profiles = @(Get-ChildItem -LiteralPath $ProfilesRoot -Directory -Force -ErrorAction SilentlyContinue)
    foreach ($profile in $profiles) {
        $profileRoot = $profile.FullName
        $nm = Join-Path $profileRoot 'node_modules'
        if (-not (Test-Path -LiteralPath $nm)) { continue }
        $profilesSeen += $profileRoot

        # ---- ① @deepseek-ai 核心包：实体副本 → 指向安装树的 junction ----
        $scopeDir = Join-Path $nm '@deepseek-ai'
        if (Test-Path -LiteralPath $scopeDir) {
            foreach ($pkg in $CorePackages) {
                $linkPath = Join-Path $scopeDir $pkg
                $tgtPath  = Join-Path $installScope $pkg
                $label    = "$($profile.Name)@deepseek-ai/$pkg"

                if (-not (Test-Path -LiteralPath $tgtPath)) {
                    $skipped += "$label（安装树里没有 $tgtPath）"
                    continue
                }

                $info = Get-ItemInfo $linkPath
                try {
                    if ($null -eq $info) {
                        # 缺失：安装树是权威副本，直接补 junction
                        if ($DryRun) { $fixedSymbolSplit += "$label [DryRun] 缺失 → 将建 junction" ; continue }
                        New-JunctionAt -Path $linkPath -Target $tgtPath
                        $fixedSymbolSplit += "$linkPath（缺失 → junction → $tgtPath）"
                    }
                    elseif ($info.IsLink) {
                        if (Test-SameTarget $info.Target $tgtPath) { continue }
                        if ($DryRun) { $fixedSymbolSplit += "$label [DryRun] 错链 → 将重建"; continue }
                        Remove-Item -LiteralPath $linkPath -Force
                        New-JunctionAt -Path $linkPath -Target $tgtPath
                        $fixedSymbolSplit += "$linkPath（错链 → junction → $tgtPath）"
                    }
                    else {
                        # 实体副本：先整体移入备份，再建 junction
                        if ($DryRun) { $fixedSymbolSplit += "$label [DryRun] 实体副本 → 将备份后改 junction"; continue }
                        $backupDir = Join-Path $profileRoot '.dsh-copies-to-junction-backup'
                        $backupTo  = Backup-RealDir -Path $linkPath -BackupRoot $backupDir -Label $pkg
                        New-JunctionAt -Path $linkPath -Target $tgtPath
                        $fixedSymbolSplit += "$linkPath（实体副本 → junction → $tgtPath；原目录已移至 $backupTo）"
                    }
                }
                catch {
                    $skipped += "$label（$($_.Exception.Message)）"
                }
            }
        }

        # ---- ② 本地插件 dsh-*: 实体副本 → 指向开发目录的 junction ----
        $candidates = @(Get-ChildItem -LiteralPath $nm -Directory -Force -ErrorAction SilentlyContinue |
                        Where-Object { $_.Name -like 'dsh-*' })
        foreach ($cand in $candidates) {
            $name     = $cand.Name
            $linkPath = $cand.FullName
            $label    = "$($profile.Name)/$name"

            # 只有 profile 清单里声明成本地目录依赖（file:/link:/portal:）的插件才是指向
            # 开发目录的 junction。配方改成全远程源后，同名 dsh-* 由 pnpm 从 registry /
            # github 安装，再把它换成开发目录 junction 会让实际运行的代码脱离锁文件，
            # 还会把 pnpm 装好的那份挪进备份目录（2026-12-17 实测 dsh-ctx-visualizer 被这样替换）。
            $profileManifest = Join-Path $profileRoot 'package.json'
            $declaredSpec    = $null
            if (Test-Path -LiteralPath $profileManifest) {
                try {
                    $manifest = Get-Content -LiteralPath $profileManifest -Raw | ConvertFrom-Json
                    if ($null -ne $manifest.dependencies) {
                        $declaredSpec = $manifest.dependencies.PSObject.Properties[$name].Value
                    }
                } catch { }
            }
            if (-not [string]::IsNullOrWhiteSpace([string]$declaredSpec) -and
                ([string]$declaredSpec) -notmatch '^(file:|link:|portal:)') {
                continue   # 远程源依赖：交给 pnpm，保持原样
            }

            # 开发源：先看目录名+包名是否都对得上，再按包名反查
            $resolved = Resolve-DevSource -EntryName $name -DshRoot $DshRoot -DevIndex $devIndex

            if ($resolved.Ambiguous) {
                $skipped += "$label（包名 $name 对应多个开发目录：$($resolved.Candidates -join ' / ')；为避免指错，未处理）"
                continue
            }
            if ([string]::IsNullOrWhiteSpace($resolved.DevRoot)) {
                continue   # 没有对应开发源（如部分第三方插件），保持原样
            }

            $devRoot  = $resolved.DevRoot
            $viaPkg   = if ($resolved.MatchedBy -eq '包名') { '（按包名匹配）' } else { '' }

            $info = Get-ItemInfo $linkPath
            try {
                if ($null -ne $info -and $info.IsLink) {
                    if (Test-SameTarget $info.Target $devRoot) { continue }
                    if ($DryRun) { $fixedLinks += "$label [DryRun] 错链 → 将重建为 junction → $devRoot$viaPkg"; continue }
                    Remove-Item -LiteralPath $linkPath -Force
                    New-JunctionAt -Path $linkPath -Target $devRoot
                    $fixedLinks += "$linkPath（错链 → junction → $devRoot$viaPkg）"
                    continue
                }

                if ($null -ne $info -and -not $info.IsLink) {
                    # 实体副本：仅当它是开发目录的严格子集时才替换
                    if (-not (Test-CopyIsSubset -CopyRoot $linkPath -DevRoot $devRoot)) {
                        $skipped += "$label（profile 副本与 $devRoot 已分叉，为安全不替换）"
                        continue
                    }
                    if ($DryRun) { $fixedLinks += "$label [DryRun] 实体副本 → 将备份后改 junction → $devRoot$viaPkg"; continue }
                    $backupDir = Join-Path $profileRoot '.dsh-shadowed-copies-backup'
                    $backupTo  = Backup-RealDir -Path $linkPath -BackupRoot $backupDir -Label $name
                    New-JunctionAt -Path $linkPath -Target $devRoot
                    $fixedLinks += "$linkPath（实体副本 → junction → $devRoot$viaPkg；原目录已移至 $backupTo）"
                }
            }
            catch {
                $skipped += "$label（$($_.Exception.Message)）"
            }
        }
    }
}

$result = [pscustomobject]@{
    FixedSymbolSplit = @($fixedSymbolSplit)
    FixedLinks       = @($fixedLinks)
    Skipped          = @($skipped)
    Profiles         = @($profilesSeen)
}

if (-not $Silent) {
    Write-Host ''
    Write-Host '[DSH-fix-profile-shadowed-deps] profile 实体副本自检' -ForegroundColor Cyan
    Write-Host ("  安装树      : {0}" -f $installScope)
    Write-Host ("  profiles 根 : {0}" -f $ProfilesRoot)
    Write-Host ("  已检查      : {0} 个 profile" -f $profilesSeen.Count) -ForegroundColor DarkGray
    Write-Host ("  改回 junction（核心包）: {0}" -f $fixedSymbolSplit.Count)
    $fixedSymbolSplit | ForEach-Object { Write-Host ("    · {0}" -f $_) -ForegroundColor Yellow }
    Write-Host ("  改回 junction（本地插件）: {0}" -f $fixedLinks.Count)
    $fixedLinks | ForEach-Object { Write-Host ("    · {0}" -f $_) -ForegroundColor Yellow }
    Write-Host ("  安全跳过: {0}" -f $skipped.Count) -ForegroundColor DarkGray
    $skipped | ForEach-Object { Write-Host ("    · {0}" -f $_) -ForegroundColor DarkGray }
    if ($DryRun) { Write-Host '  [DryRun] 未做任何实际改动。' -ForegroundColor Green }
}

return $result
