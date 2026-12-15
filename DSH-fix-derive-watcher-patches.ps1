<#
    DSH-fix-derive-watcher-patches.ps1   （2026-11-05 裁剪版）

    用途：幂等维护两处仍需本机补丁的改动，挂载在 DSH.ps1 的 $checks 启动自检链上。

    ★ 2026-11-05 裁剪记录
      原脚本含 9 项补丁（derive-watcher 7 项 + step-governor 1 项 + cordis.patch.yml 1 项）。
      2026-11-05 体检发现其中 7 项在当前插件版本里已被上游修好（体检状态 UPSTREAM-FIXED），
      继续保留只会让脚本在每次启动时重复判断"锚点未命中、上游已改版"，徒增噪声与误判风险。
      故裁剪为仅保留下面 2 项——它们都写在会被 pnpm 升级覆盖的位置，升级后必须重打：

        1. governor-banner-stdout
           文件：<profile>\node_modules\dsh-step-governor\lib\index.js
           原因：启动横幅走 console.warn(stderr) → PowerShell 的 2>&1 把它渲染成
                 红色 NativeCommandError 报错行，看着像启动失败。改成 console.log。

        2. terminal-shell-gitbash-path
           文件：<profile>\cordis.patch.yml
           原因：侧栏终端的 shell 路径指向 C:/Program Files/Git/bin/bash.exe（本机不存在），
                 真实 Git Bash 在 D:/Git/bin/bash.exe → gitbash-shell 插件接管不了侧栏终端。
                 （此文件在 profile 内、不在 node_modules，pnpm 升级不会覆盖，但一并保留以防被重置。）

      被裁掉的 7 项（watcher-zombie-sweep-sessions / watcher-backfill-await /
      watcher-onsweep-sessions / watcher-summary-route-priority / watcher-resume-path /
      watcher-zombie-threshold-key / watcher-settings-hints）已由上游 npm 版本修复，
      不再需要本机补丁；若将来上游回退，再按本文件的历史记录补回。

    幂等性：以 marker 注释判重，重复执行不改文件。
    升级安全：锚点取内容特征（非行号），pnpm 升级覆盖后重跑即恢复。
    硬链接安全：插件文件默认是指向 pnpm store 的硬链接；本脚本一律
              「写临时文件 → 覆盖式复制（Copy -Force）」，换目录项而不动 store 原件。
    回滚：首次打补丁前备份为 <file>.dsh-orig，用 -Restore 还原。

    用法：
      .\DSH-fix-derive-watcher-patches.ps1                    # 打补丁（幂等）
      .\DSH-fix-derive-watcher-patches.ps1 -Status            # 只读体检，不写盘
      .\DSH-fix-derive-watcher-patches.ps1 -Restore           # 从 .dsh-orig 还原
      .\DSH-fix-derive-watcher-patches.ps1 -Silent            # 供启动器调用，不打印

    可移植性：
      · 2026-12-07：补丁 2（terminal-shell-gitbash-path）已退役删除，本脚本现在只
        维护补丁 1（governor-banner-stdout），不再有任何路径参数。侧栏终端的 shell
        路径改由 profile 的 cordis.patch.yml 直接承载：Windows 写 Git Bash 路径，
        linux 分支写 /bin/bash。

    返回对象（供 DSH.ps1 的 $checks 消费）：
      FixedItems  string[]  本次新打补丁的目标文件
      Failed      bool      锚点漂移 / 目标缺失（拒绝写入）
      AnchorName  string    失配的补丁名
      AnchorHits  string    锚点命中次数描述
      Detail      string    人读说明
#>
[CmdletBinding()]
param(
    [string]$ProfileRoot = (Join-Path $env:USERPROFILE '.dsh\profiles\web'),
    [switch]$Silent,
    [switch]$Restore,
    [switch]$Status
)

$ErrorActionPreference = 'Stop'

function Write-Info([string]$Message) {
    if ($Silent) { return }
    Write-Host $Message
}

# ── 补丁清单：每项 = 一个文件 + 一组「锚点文本 → 补丁后文本」 ──────────────────
$Patches = @(
    @{
        Name    = 'governor-banner-stdout'
        Marker  = 'DSH-PATCH:governor-banner-stdout'
        File    = 'node_modules\dsh-step-governor\lib\index.js'
        Signature = 'console.log(`[${PLUGIN_ID}]'
        Summary = 'governor 启动横幅走 stdout（不再被 PowerShell 当红色报错行）'
        Edits   = @(
            @{
                Find    = 'try { console.warn(`[${PLUGIN_ID}] ${JSON.stringify(payload)}`); } catch { /* ignore */ }'
                Replace = 'try { console.log(`[${PLUGIN_ID}] ${JSON.stringify(payload)}`); } catch { /* ignore */ } // DSH-PATCH:governor-banner-stdout'
            }
        )
    }
    # RETIRED 2026-12-07: the 'terminal-shell-gitbash-path' patch was removed.
    # It rewrote cordis.patch.yml's terminal-controller shell path from
    # 'C:/Program Files/Git/bin/bash.exe' to the -GitBashPath value. The profile
    # already carries the real path (state reported UPSTREAM-FIXED for months:
    # no marker, but the file already contains the target value), so the patch
    # only ever reported its own redundancy. The shell path is now a plain
    # configuration value owned by the profile: Windows keeps the Git Bash path,
    # and the linux branch sets it to /bin/bash. Nothing here needs re-applying.
)

# ── 工具：读写一律经临时文件 + 覆盖式复制，避免改动 pnpm store 原件 ──────────────
# 注意（2026-12-09 缺陷修复）：原实现用 `Move-Item -Force $tmp $Path` 覆盖已存在文件，
# 在 Windows 上（目标处于 junction / pnpm store 硬链接语义时）rename 会返回
# ERROR_ALREADY_EXISTS（"当文件已存在时，无法创建该文件。"），$ErrorActionPreference='Stop'
# 让整份脚本中断，补丁永远停在 PENDING。改为 Copy(覆盖) + 删临时文件。
function Write-FileSafe([string]$Path, [string]$Text) {
    $tmp = "$Path.dshpatch.tmp"
    [System.IO.File]::WriteAllText($tmp, $Text, (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::Copy($tmp, $Path, $true)
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
}

function Get-BackupPath([string]$Path) { return "$Path.dsh-orig" }

# ── 体检 ───────────────────────────────────────────────────────────────────────
$patchStatus = @()
foreach ($patch in $Patches) {
    $path = Join-Path $ProfileRoot $patch.File
    if (-not (Test-Path -LiteralPath $path)) {
        $patchStatus += [pscustomobject]@{ Patch = $patch.Name; State = 'MISSING'; Detail = $patch.File }
        continue
    }
    $text = ([System.IO.File]::ReadAllText($path)) -replace "`r`n", "`n"
    # APPLIED = 本机带 marker 打过补丁；UPSTREAM-FIXED = 文件已是上游修好的形态
    if ($text.Contains($patch.Marker)) {
        $state = 'APPLIED'
    } elseif ($patch.Signature -and $text.Contains($patch.Signature)) {
        $state = 'UPSTREAM-FIXED'
    } else {
        $state = 'PENDING'
    }
    $patchStatus += [pscustomobject]@{ Patch = $patch.Name; State = $state; Detail = $patch.File }
}

if ($Status) {
    $patchStatus | Format-Table -AutoSize | Out-String | Write-Output
    return
}

if ($Restore) {
    foreach ($patch in $Patches) {
        $path = Join-Path $ProfileRoot $patch.File
        $bak = Get-BackupPath $path
        if (Test-Path -LiteralPath $bak) {
            Copy-Item -Force $bak $path
            Write-Info ("[restore] {0} <- {1}" -f $patch.File, (Split-Path -Leaf $bak))
        }
    }
    Write-Info '[restore] 已从 .dsh-orig 还原。'
    return
}

# ── 打补丁（幂等） ────────────────────────────────────────────────────────────
$fixedItems = @()
$failed     = $false
$anchorName = ''
$anchorHits = ''
$detail     = ''

foreach ($patch in $Patches) {
    $path = Join-Path $ProfileRoot $patch.File
    if (-not (Test-Path -LiteralPath $path)) {
        $failed = $true
        if (-not $anchorName) { $anchorName = $patch.Name; $anchorHits = 'missing'; $detail = ("目标文件不存在: {0}" -f $patch.File) }
        continue
    }
    # 统一换行：文件与锚点都折算成 LF 再比对，脚本自身是 CRLF/LF 都不影响匹配
    $text = ([System.IO.File]::ReadAllText($path)) -replace "`r`n", "`n"
    if ($text.Contains($patch.Marker)) { continue }   # 幂等：已打补丁
    if ($patch.Signature -and $text.Contains($patch.Signature)) { continue }   # 上游已修

    $bak = Get-BackupPath $path
    if (-not (Test-Path -LiteralPath $bak)) { Copy-Item -Force $path $bak }

    $missing = @()
    foreach ($edit in $patch.Edits) {
        $find = ($edit.Find) -replace "`r`n", "`n"
        if (-not $text.Contains($find)) { $missing += $find.Split("`n")[0].Trim() }
    }
    if ($missing.Count -gt 0) {
        # 锚点漂移：拒绝写入（不打歪比不打更危险），并明确报给启动器
        $failed = $true
        if (-not $anchorName) {
            $anchorName = $patch.Name
            $anchorHits = '0'
            $detail = ("[anchor-drift] {0} :: {1} 锚点命中 0 次（期望 1），拒绝写入: {2}" -f `
                $path, $patch.Name, ($missing -join ' | '))
        }
        Write-Info ("[skip] {0}: 锚点未命中（上游已改版，需人工看）: {1}" -f $patch.Name, ($missing -join ' | '))
        continue
    }
    foreach ($edit in $patch.Edits) {
        $find = ($edit.Find) -replace "`r`n", "`n"
        $replace = ($edit.Replace) -replace "`r`n", "`n"
        $text = $text.Replace($find, $replace)
    }
    Write-FileSafe $path $text
    $fixedItems += $path
    Write-Info ("[patch] {0}: {1}" -f $patch.Name, $patch.Summary)
}

# ── 报告 ──────────────────────────────────────────────────────────────────────
if (-not $Silent) {
    Write-Host ''
    Write-Host '[DSH-fix-derive-watcher-patches] 补丁体检' -ForegroundColor Cyan
    $patchStatus | Format-Table -AutoSize | Out-String | Write-Host
    Write-Host ("  本次新打: {0}" -f $fixedItems.Count) -ForegroundColor Green
    Write-Host ("  失败    : {0}" -f $failed) -ForegroundColor $(if ($failed) { 'Red' } else { 'DarkGray' })
}

return [pscustomobject]@{
    FixedItems = @($fixedItems)
    Failed     = $failed
    AnchorName = $anchorName
    AnchorHits = $anchorHits
    Detail     = $detail
    Patches    = @($patchStatus)
}
