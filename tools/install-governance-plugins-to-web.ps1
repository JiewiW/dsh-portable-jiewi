<#
    install-governance-plugins-to-web.ps1

    把空转治理三插件（dsh-cot-anchor / dsh-step-governor / dsh-derive-watcher）
    在 web profile 里的“实体副本”替换为指向开发源码目录 D:\dsh\dsh-* 的 junction。

    为什么用 junction：
      web profile 的 package.json 已把三插件登记为 file:D:/dsh/dsh-* 依赖，
      权威源就是开发目录。profile node_modules 下落成实体副本会变成一份
      不会随源码更新的旧快照（本次整改后即与源码分叉）。替换成 junction 后，
      profile 直接读取 D:\dsh 下源码，今后源码改动经 DSH.ps1 重启即生效，
      无需再次拷贝或重装。

    安全原则：
      · 高危前置：3080 仍在监听则立即退出（exit 2），绝不改动运行中的 profile；
      · 只处理上述三个插件，其他 dsh-* 插件一律不碰；
      · 旧实体目录整体移动到 profile 内备份目录（移动，不删除），可原样还原；
      · 幂等：已是指向正确源码的 junction 则跳过；目标源码目录不存在则报错退出；
      · 完成后逐项核验 junction 目标，再提示经 DSH.ps1 重启。

    用法（用户在完全退出 DSH 后，用 Windows PowerShell 5.1 执行）：
      powershell -ExecutionPolicy Bypass -File D:\dsh\tools\install-governance-plugins-to-web.ps1
    可选：
      -DryRun   只报告将要做什么，不实际改动（仍先做 3080 端口守卫）。
#>
[CmdletBinding()]
param(
    [switch]$DryRun,
    [string]$DshRoot = ''
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($DshRoot)) { $DshRoot = Split-Path -Parent $PSScriptRoot }
$exitCode = 0

function Write-Step([string]$msg) { Write-Host "[治理插件更新] $msg" -ForegroundColor Cyan }
function Write-Ok([string]$msg)   { Write-Host "    [OK] $msg" -ForegroundColor Green }
function Write-Warn2([string]$msg){ Write-Host "    [跳过] $msg" -ForegroundColor DarkYellow }
function Write-Err([string]$msg)  { Write-Host "    [错误] $msg" -ForegroundColor Red }

# 只删除 junction/符号链接“链接本身”，绝不递归进目标目录。
# 禁用 Remove-Item -Recurse（会顺着链接删掉目标源码内容）；
# 也禁用 Remove-Item -Force（Windows PowerShell 5.1 删除 reparse point 存在
# NullReferenceException 已知缺陷）。Directory.Delete(path,$false) 仅移除链接项。
function Remove-LinkSafe([string]$linkPath) {
    if ([System.IO.Directory]::Exists($linkPath)) {
        [System.IO.Directory]::Delete($linkPath, $false)
    } elseif ([System.IO.File]::Exists($linkPath)) {
        [System.IO.File]::Delete($linkPath)
    }
}

# ------------------------------------------------------------ ① 3080 端口守卫 ---
Write-Step '检查 3080 是否仍在运行……'
$port3080 = Get-NetTCPConnection -State Listen -LocalPort 3080 -ErrorAction SilentlyContinue
if ($port3080) {
    $pid3080 = ($port3080 | Select-Object -First 1).OwningProcess
    Write-Host ""
    Write-Host "[ABORT] 3080 仍被 PID $pid3080 占用。" -ForegroundColor Red
    Write-Host "        运行中的 profile 禁止改动（会导致正在 serve 的页面白屏）。" -ForegroundColor Red
    Write-Host "        请先完全退出 DSH（含托盘/后台窗口），再重新运行本脚本。" -ForegroundColor Red
    exit 2
}
Write-Ok '3080 未监听，可以继续。'

# ------------------------------------------------------------ ② 路径与目标表 ---
$profileRoot = Join-Path $env:USERPROFILE '.dsh\profiles\web'
$profileNm   = Join-Path $profileRoot 'node_modules'
if (-not (Test-Path -LiteralPath $profileNm)) {
    Write-Err "web profile node_modules 不存在：$profileNm"
    exit 3
}

# 条目名 => 权威源码目录（与 package.json 的 file: 依赖一致）
$targets = [ordered]@{
    'dsh-cot-anchor'     = (Join-Path $DshRoot 'dsh-cot-anchor')
    'dsh-step-governor'  = (Join-Path $DshRoot 'dsh-step-governor')
    'dsh-derive-watcher' = (Join-Path $DshRoot 'dsh-derive-watcher')
}

# 源码目录必须都在，否则一个都不改（避免半成品状态）
foreach ($name in $targets.Keys) {
    $src = $targets[$name]
    $srcPkg = Join-Path $src 'package.json'
    if (-not (Test-Path -LiteralPath $srcPkg)) {
        Write-Err "权威源码缺失：$srcPkg"
        exit 4
    }
}
Write-Ok '三个权威源码目录均存在。'

$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
$backupRoot = Join-Path $profileRoot ('.dsh-governance-update-backup-' + $stamp)

$fixed   = @()
$skipped = @()
$failed  = @()

# ------------------------------------------------------------ ③ 逐个替换 ---
foreach ($name in $targets.Keys) {
    $src      = $targets[$name]
    $linkPath = Join-Path $profileNm $name
    Write-Step "处理 $name"

    $item = Get-Item -LiteralPath $linkPath -Force -ErrorAction SilentlyContinue
    $isLink = $false
    $curTarget = $null
    if ($null -ne $item) {
        $lt = $null
        try { $lt = $item.LinkType } catch { $lt = $null }
        if ($lt -eq 'Junction' -or $lt -eq 'SymbolicLink') {
            $isLink = $true
            $t = $item.Target
            if ($t -is [array]) { $t = $t[0] }
            $curTarget = [string]$t
        }
    }

    if ($null -eq $item) {
        # 条目缺失：直接补 junction
        if ($DryRun) { Write-Warn2 "$name 缺失 → [DryRun] 将建 junction → $src"; $skipped += "$name(dryrun-缺失)"; continue }
        try {
            New-Item -ItemType Junction -Path $linkPath -Target $src | Out-Null
            Write-Ok "新建 junction → $src"; $fixed += $name
        } catch { Write-Err "$name 建 junction 失败：$($_.Exception.Message)"; $failed += $name; $exitCode = 5 }
        continue
    }

    if ($isLink) {
        $same = [string]::Equals(
            ([System.IO.Path]::GetFullPath($curTarget).TrimEnd('\')),
            ([System.IO.Path]::GetFullPath($src).TrimEnd('\')),
            [System.StringComparison]::OrdinalIgnoreCase)
        if ($same) { Write-Warn2 "已是正确 junction，跳过 → $src"; $skipped += $name; continue }
        # 错链：重建
        if ($DryRun) { Write-Warn2 "错链($curTarget) → [DryRun] 将重建为 → $src"; $skipped += "$name(dryrun-错链)"; continue }
        try {
            Remove-LinkSafe -linkPath $linkPath
            New-Item -ItemType Junction -Path $linkPath -Target $src | Out-Null
            Write-Ok "错链重建 → $src"; $fixed += $name
        } catch { Write-Err "$name 重建 junction 失败：$($_.Exception.Message)"; $failed += $name; $exitCode = 5 }
        continue
    }

    # 实体副本：先整体移动备份，再建 junction
    if ($DryRun) { Write-Warn2 "实体副本 → [DryRun] 将备份后建 junction → $src"; $skipped += "$name(dryrun-实体)"; continue }
    try {
        if (-not (Test-Path -LiteralPath $backupRoot)) { New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null }
        $dest = Join-Path $backupRoot $name
        Move-Item -LiteralPath $linkPath -Destination $dest
        New-Item -ItemType Junction -Path $linkPath -Target $src | Out-Null
        Write-Ok "实体副本已备份至 $dest，并建 junction → $src"; $fixed += $name
    } catch { Write-Err "$name 备份/替换失败：$($_.Exception.Message)"; $failed += $name; $exitCode = 5 }
}

# ------------------------------------------------------------ ④ 核验 ---
Write-Step '核验 junction 目标……'
foreach ($name in $targets.Keys) {
    $src = $targets[$name]
    $linkPath = Join-Path $profileNm $name
    $item = Get-Item -LiteralPath $linkPath -Force -ErrorAction SilentlyContinue
    $ok = $false
    if ($null -ne $item) {
        $lt = $null
        try { $lt = $item.LinkType } catch { $lt = $null }
        if ($lt -eq 'Junction' -or $lt -eq 'SymbolicLink') {
            $t = $item.Target
            if ($t -is [array]) { $t = $t[0] }
            $ok = [string]::Equals(
                ([System.IO.Path]::GetFullPath([string]$t).TrimEnd('\')),
                ([System.IO.Path]::GetFullPath($src).TrimEnd('\')),
                [System.StringComparison]::OrdinalIgnoreCase)
        }
    }
    if ($ok) { Write-Ok "$name → $src" }
    else {
        if ($DryRun) { Write-Warn2 "$name [DryRun] 未改动，核验跳过" }
        else { Write-Err "$name 核验未通过（不是指向 $src 的 junction）"; $failed += "$name(核验)"; $exitCode = 6 }
    }
}

# ------------------------------------------------------------ ⑤ 收尾 ---
Write-Host ""
Write-Step "汇总：已替换 $($fixed.Count) 个，跳过 $($skipped.Count) 个，失败 $($failed.Count) 个。"
if ($backupRoot -and (Test-Path -LiteralPath $backupRoot)) { Write-Host "    旧副本备份目录：$backupRoot" -ForegroundColor DarkGray }
if ($DryRun) { Write-Host "    [DryRun] 未做任何实际改动。" -ForegroundColor Green }

if ($failed.Count -gt 0) {
    Write-Host ""
    Write-Host "[失败] 以下条目未成功：$($failed -join ', ')" -ForegroundColor Red
    Write-Host "       旧实体副本若已移走，可从上面的备份目录原样移回 $profileNm 还原。" -ForegroundColor Red
    exit $exitCode
}

Write-Host ""
Write-Host '[完成] 三插件在 web profile 中已指向 D:\dsh 权威源码。' -ForegroundColor Green
Write-Host "       请经 $env:USERPROFILE\Desktop\DSH.ps1 启动 DSH，使整改后的插件生效。" -ForegroundColor Green
exit 0
