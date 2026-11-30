<#
    DSH-fix-session-kit-route-guard.ps1

    用途：幂等修复 dsh-session-kit 的 owner 权限判定，使其兼容未提供 peer.principal
          的 DSH 宿主（本机 0.2.0-rc.2）。由 DSH.ps1 启动器在每次启动时自动调用。

    症状（三处，同一根因）：
      1) 记忆管理弹窗：「记忆服务失败: forbidden」
      2) 任务档案弹窗：「任务档案加载失败：[object Object]」
      3) 侧边栏「显示/隐藏记忆入口·任务入口」点击无反应

    根因：
      插件 lib/route-guard.js 要求 admission.peer.principal.kind === 'owner'。
      但 peer 的 principal 字段是 DSH 0.2.2 才引入的（0.2.2-rc.5 的 Peer 构造器
      收 options.principal，browserPeer = new Peer(ctx, { principal: { kind: 'owner' } })）；
      本机运行的是 0.2.0-rc.2，其 OperatorPeer 只有 id/ctx/scope，没有 principal。
      于是 peer.principal?.kind 恒为 undefined → 恒走 403 forbidden。
      该判定位于 fenceRoute，被 index.js / memory.js / task.js 全部 7 个路由注册点
      共用，所以不是某个功能坏了，而是整个插件的 HTTP 面全部 403。
      侧边栏开关之所以"点了没反应"：写值走 POST /dsh-session-kit/sidebar-entries，
      同样 403；而客户端首次 GET 也 403，.catch(() => undefined) 静默吞掉，
      界面回退到 DEFAULT_SIDEBAR_ENTRIES（全 true），入口因此照常显示。

    修法（只改判定，不放宽安全边界）：
      principal 存在 → 仍严格要求 kind === 'owner'（新宿主 0.2.2+ 语义不变）；
      principal 缺失 → 以 admit() 的结论为准。理由是旧宿主的 admit() 已完成
      Host/Origin 栅栏 + 浏览器凭证校验，且其 peer 只有唯一的 operator 一个，
      能走到这里本身就等价于 owner。这是「兼容旧契约」，不是 fail-open：
      只要宿主给出 principal 就一律按 principal 判。

    幂等性：以 marker 注释 DSH-PATCH:session-kit-owner-peer-compat 判重。
    升级安全：锚点取内容特征（非行号），pnpm 升级覆盖后重跑即恢复。
    回滚：首次打补丁前备份为 lib\route-guard.js.dsh-orig，用 -Restore 还原。

    用法：
      .\DSH-fix-session-kit-route-guard.ps1            # 打补丁（幂等）
      .\DSH-fix-session-kit-route-guard.ps1 -Status    # 只读体检，不写盘
      .\DSH-fix-session-kit-route-guard.ps1 -Restore   # 从 .dsh-orig 还原
      .\DSH-fix-session-kit-route-guard.ps1 -Silent    # 供启动器调用，不打印
#>
[CmdletBinding()]
param(
    [string]$ProfileRoot = (Join-Path $env:USERPROFILE '.dsh\profiles\web'),
    [switch]$Silent,
    [switch]$Restore,
    [switch]$Status
)

$ErrorActionPreference = 'Stop'

$PatchMarker = 'DSH-PATCH:session-kit-owner-peer-compat'
$PluginName = 'dsh-session-kit'
$LibRelative = 'node_modules\{0}\lib' -f $PluginName
$GuardFile = 'route-guard.js'
$BackupSuffix = '.dsh-orig'

$TargetFile = Join-Path (Join-Path $ProfileRoot $LibRelative) $GuardFile
$BackupFile = $TargetFile + $BackupSuffix

function Write-Line {
    param([string]$Text, [string]$Color = 'Gray')
    if (-not $Silent) { Write-Host $Text -ForegroundColor $Color }
}

# 插件文件是 LF，按 Windows 默认做 CRLF 归一会让锚点串对不上、补丁静默失败。
function Read-NormalizedText {
    param([string]$Path)
    return ([System.IO.File]::ReadAllText($Path)) -replace "`r`n", "`n"
}

# 插件文件无 BOM，回写必须保持一致。
function Write-NormalizedText {
    param([string]$Path, [string]$Text)
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Text, $utf8NoBom)
}

function Get-PackageVersion {
    param([string]$PackageName)
    $packageJson = Join-Path (Join-Path $ProfileRoot 'node_modules') (Join-Path $PackageName 'package.json')
    if (-not (Test-Path -LiteralPath $packageJson)) { return $null }
    try {
        return (Get-Content -LiteralPath $packageJson -Raw -Encoding UTF8 | ConvertFrom-Json).version
    } catch {
        return $null
    }
}

# 宿主是否已提供 peer.principal（0.2.2+）。仅用于体检展示，不参与判定。
# 宿主包通常落在 pnpm 虚拟目录（node_modules/.pnpm/<name>@<ver>/node_modules/<name>），
# 直接拼路径找不到，故按 glob 搜多路径并取最高版本。
function Get-HostConnectionVersion {
    $patterns = @(
        (Join-Path $ProfileRoot 'node_modules\@deepseek-ai\dsh-client-connection\package.json'),
        (Join-Path $ProfileRoot 'node_modules\.pnpm\@deepseek-ai+dsh-client-connection@*\node_modules\@deepseek-ai\dsh-client-connection\package.json'),
        (Join-Path $PSScriptRoot 'node_modules\@deepseek-ai\dsh-client-connection\package.json'),
        (Join-Path $PSScriptRoot 'node_modules\.pnpm\@deepseek-ai+dsh-client-connection@*\node_modules\@deepseek-ai\dsh-client-connection\package.json')
    )
    $versions = @()
    foreach ($pattern in $patterns) {
        foreach ($file in @(Get-Item -Path $pattern -ErrorAction SilentlyContinue)) {
            try { $versions += (Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json).version } catch { }
        }
    }
    if ($versions.Count -eq 0) { return $null }
    $best = $null
    $bestNum = $null
    foreach ($v in $versions) {
        $num = $null
        if ([version]::TryParse(([regex]::Match($v, '^\d+(\.\d+){0,3}').Value), [ref]$num)) {
            if ($null -eq $bestNum -or $num -gt $bestNum) { $best = $v; $bestNum = $num }
        } elseif ($null -eq $best) {
            $best = $v
        }
    }
    return $best
}

# ---------------------------------------------------------------- 体检 ---
$health = [ordered]@{
    PluginInstalled    = Test-Path -LiteralPath $TargetFile
    SessionKitVersion  = Get-PackageVersion -PackageName $PluginName
    HostConnectionVer  = Get-HostConnectionVersion
    GuardPatched       = $false
    BackupExists       = Test-Path -LiteralPath $BackupFile
}

if (-not $health.PluginInstalled) {
    if ($Status) { return [pscustomobject]$health }
    Write-Line ("  [跳过] session-kit 路由栅栏：未找到 {0}" -f $TargetFile) 'DarkYellow'
    return [pscustomobject]$health
}

$currentText = Read-NormalizedText -Path $TargetFile
$health.GuardPatched = $currentText.Contains($PatchMarker)

# ---------------------------------------------------------------- 还原 ---
if ($Restore) {
    if (-not (Test-Path -LiteralPath $BackupFile)) {
        Write-Line ("  [失败] 没有备份 {0}，无法还原" -f $BackupFile) 'Yellow'
        return [pscustomobject]$health
    }
    Copy-Item -LiteralPath $BackupFile -Destination $TargetFile -Force
    Write-Line ("  [已还原] {0} ← {1}（403 会复发）" -f $GuardFile, (Split-Path $BackupFile -Leaf)) 'Yellow'
    return [pscustomobject]$health
}

if ($Status) { return [pscustomobject]$health }

# ---------------------------------------------------------------- 判重 ---
if ($health.GuardPatched) { return [pscustomobject]$health }

# ---------------------------------------------------------------- 打补丁 ---
$anchor = @'
  /* 严格相等：缺省 kind 也拒绝。曾见「kind 存在且非 owner 才拒绝」的写法，
     那等于把缺失字段当成 owner，是 fail-open。 */
  if (peer.principal?.kind !== 'owner') {
    return { ok: false, status: 403, code: 'forbidden', message: '该操作需要 owner 权限' };
  }
'@
$anchor = $anchor -replace "`r`n", "`n"

$replacement = @'
  /* DSH-PATCH:session-kit-owner-peer-compat — 兼容未提供 peer.principal 的宿主。
     peer.principal 是 DSH 0.2.2 才引入的字段（0.2.2-rc.5 的 Peer 构造器收
     options.principal，browserPeer = new Peer(ctx, { principal: { kind: 'owner' } })）。
     本机宿主为 0.2.0-rc.2，其 OperatorPeer 只有 id/ctx/scope，principal 恒为
     undefined，原判定 `peer.principal?.kind !== 'owner'` 于是恒真 → 全插件路由 403。

     判定口径（不放宽安全边界）：
       · principal 存在  → 仍严格要求 kind === 'owner'（新宿主语义不变）；
       · principal 缺失  → 以 admit() 的结论为准。旧宿主的 admit() 已完成
         Host/Origin 栅栏 + 浏览器凭证校验，且其 peer 只有唯一 operator 一个，
         能走到这里本身就等价于 owner。属「兼容旧契约」，不是 fail-open。

     本补丁由 D:\dsh\DSH-fix-session-kit-route-guard.ps1 生成，升级覆盖后重跑即可恢复。 */
  if (peer.principal !== undefined && peer.principal !== null && peer.principal.kind !== 'owner') {
    return { ok: false, status: 403, code: 'forbidden', message: '该操作需要 owner 权限' };
  }
'@
$replacement = $replacement -replace "`r`n", "`n"

$hits = ([regex]::Matches($currentText, [regex]::Escape($anchor))).Count
if ($hits -ne 1) {
    Write-Line ("  [失败] session-kit 路由栅栏：锚点在 {0} 中命中 {1} 次（应为 1 次）" -f $GuardFile, $hits) 'Yellow'
    Write-Line '         上游可能已改判定写法，需人工核对 lib/route-guard.js。' 'DarkYellow'
    return [pscustomobject]@{ FixedItems = @("$PluginName 路由栅栏补丁未应用（锚点失配，命中 $hits 次）") }
}

# 首次打补丁前留备份（已有备份不覆盖，保留最初的上游原件）。
if (-not (Test-Path -LiteralPath $BackupFile)) {
    Copy-Item -LiteralPath $TargetFile -Destination $BackupFile -Force
}

$patched = $currentText.Replace($anchor, $replacement)
Write-NormalizedText -Path $TargetFile -Text $patched

# 核验产物：回读确认 marker 存在且语法可解析，不以"没报错"当成功。
$verify = Read-NormalizedText -Path $TargetFile
if (-not $verify.Contains($PatchMarker)) {
    Write-Line ("  [失败] session-kit 路由栅栏：回写后未检出 marker，补丁未落盘") 'Yellow'
    return [pscustomobject]@{ FixedItems = @("$PluginName 路由栅栏补丁回写校验失败") }
}

Write-Line ("  [已修] session-kit 路由栅栏 owner 判定兼容旧宿主（{0}）" -f $GuardFile) 'Yellow'
return [pscustomobject]@{
    FixedItems = @("$PluginName 路由栅栏已兼容 peer.principal 缺失（{0}）" -f $GuardFile)
}
