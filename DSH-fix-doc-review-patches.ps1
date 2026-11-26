<#
    DSH-fix-doc-review-patches.ps1   （2026-11-16）

    用途：幂等维护 dsh-doc-review 运行副本上的本地补丁，兜住「上游已修但本地
          node_modules 还没换版本」的窗口期。

    背景：v0.3.5 引入 trace 接线（TRC-R13）后，lib/service.js 的 reviewPrompt
          包装层无条件调用 recordInvocation，而 invocation.jsonl 落在归档目录
          <workspaceRoot>/.doc-review/<chainId>/ 下——archive=false 的调用因此把
          归档目录凭空造出来，破坏「不归档就不落盘」契约（SVC-9 回归）。
          上游修复见 dsh-doc-review v0.3.6（commit b24b051）。

    本脚本做两处等价改写（幂等，marker 判重）：
      1. 在 wrapper 里补 `const shouldArchive = params?.archive !== false;`
      2. 把 recordInvocation(...) 调用包进 `if (shouldArchive) { ... }`

    ⚠ 编码纪律：插件源码是 UTF-8 无 BOM。Windows PowerShell 5.1 的
      Get-Content -Raw 会按 ANSI(GBK) 解码 UTF-8 无 BOM 文件，写回即变乱码。
      本脚本一律用 [IO.File]::ReadAllText/WriteAllText + 显式 UTF8Encoding，
      绝不经过 Get-Content/Out-File。

    硬链接安全：插件文件默认指向 pnpm store 的硬链接；本脚本一律
              「写临时文件 → Move-Item -Force 覆盖」，只换目录项，store 原件不动。

    用法：
      .\DSH-fix-doc-review-patches.ps1              # 打补丁（幂等）
      .\DSH-fix-doc-review-patches.ps1 -Status      # 只读体检，不写盘
      .\DSH-fix-doc-review-patches.ps1 -Restore     # 从 .dsh-orig 还原
      .\DSH-fix-doc-review-patches.ps1 -Silent      # 供启动器调用，不打印

    返回对象（供启动器 $checks 消费）：
      FixedItems  string[]  本次新打补丁的目标文件
      Failed      bool     锚点漂移 / 目标缺失（拒绝写入）
      Detail      string   人读说明
#>
[CmdletBinding()]
param(
    [string]$ProfileRoot = (Join-Path $env:USERPROFILE '.dsh\profiles\web'),
    [switch]$Silent,
    [switch]$Restore,
    [switch]$Status
)

$ErrorActionPreference = 'Stop'
$Utf8 = New-Object System.Text.UTF8Encoding($false)

function Write-Info([string]$Message) {
    if ($Silent) { return }
    Write-Host $Message
}

$TargetRel = 'node_modules\dsh-doc-review\lib\service.js'
$Target = Join-Path $ProfileRoot $TargetRel
$Backup = $Target + '.dsh-orig'
$Marker = 'DSH-PATCH:doc-review-archive-invocation'

# ── 锚点 → 改写 ──────────────────────────────────────────────────────────────
$AnchorDecl = 'const runId = process.env.DSH_TRACE_RUN_ID ?? null;'
$DeclNew = @"
		// DSH-PATCH:doc-review-archive-invocation — archive=false 不写盘：
		// invocation.jsonl 落在归档目录 .doc-review/<chainId>/ 下，无条件写会把归档
		// 目录凭空造出来（SVC-9 语义）。archive=false 时的分母由会话侧 trace/invocation 承担。
		const shouldArchive = params?.archive !== false;
		$AnchorDecl
"@

$AnchorCall = @"
			try {
				recordInvocation({ workspaceRoot, chainId, round, attempt, runId, outcomeKind,
					sessionId: reviewSessionId, toolCallId,
					delivered: outcomeKind === "report" || outcomeKind === "freeform" });
			} catch (error) {
"@
$CallNew = @"
			try {
				if (shouldArchive) {
					recordInvocation({ workspaceRoot, chainId, round, attempt, runId, outcomeKind,
						sessionId: reviewSessionId, toolCallId,
						delivered: outcomeKind === "report" || outcomeKind === "freeform" });
				}
			} catch (error) {
"@

# ── 状态判定 ────────────────────────────────────────────────────────────────
if (-not (Test-Path -LiteralPath $Target)) {
    if (-not $Silent) { Write-Host "[doc-review-patch] 目标不存在：$Target" -ForegroundColor Red }
    return [pscustomobject]@{ FixedItems = @(); Failed = $true; Detail = "missing-target" }
}

$content = [IO.File]::ReadAllText($Target, $Utf8)

if ($Restore) {
    if (Test-Path -LiteralPath $Backup) {
        $orig = [IO.File]::ReadAllBytes($Backup)
        $tmp = $Target + '.dsh-tmp'
        [IO.File]::WriteAllBytes($tmp, $orig)
        Move-Item -LiteralPath $tmp -Destination $Target -Force
        Remove-Item -LiteralPath $Backup -Force
        Write-Info "[doc-review-patch] 已从 .dsh-orig 还原"
        return [pscustomobject]@{ FixedItems = @($Target); Failed = $false; Detail = 'restored' }
    }
    Write-Info "[doc-review-patch] 无 .dsh-orig 备份，无需还原"
    return [pscustomobject]@{ FixedItems = @(); Failed = $false; Detail = 'no-backup' }
}

if ($content.Contains($Marker)) {
    if (-not $Silent) { Write-Host "[doc-review-patch] 已打补丁（幂等跳过）" }
    return [pscustomobject]@{ FixedItems = @(); Failed = $false; Detail = 'already-patched' }
}

# 上游 v0.3.6+ 已原生带守卫：此时本补丁不再重复打（否则会插入第二个 const 声明）。
if ($content -match 'if \(shouldArchive\) \{\s*recordInvocation\(') {
    if (-not $Silent) { Write-Host "[doc-review-patch] 上游已修（含 shouldArchive 守卫），无需本机补丁" }
    return [pscustomobject]@{ FixedItems = @(); Failed = $false; Detail = 'upstream-fixed' }
}

if ($Status) {
    Write-Info "[doc-review-patch] PENDING  $TargetRel"
    return [pscustomobject]@{ FixedItems = @(); Failed = $false; Detail = 'pending' }
}

# ── 应用 ────────────────────────────────────────────────────────────────────
$missing = @()
if (-not $content.Contains($AnchorDecl)) { $missing += '声明锚点' }
if (-not $content.Contains($AnchorCall)) { $missing += '调用锚点' }
if ($missing.Count -gt 0) {
    Write-Info "[doc-review-patch] [fail] 锚点未命中（$($missing -join ',')），拒绝写入：$TargetRel"
    return [pscustomobject]@{ FixedItems = @(); Failed = $true; Detail = "anchor-miss: $($missing -join ',')" }
}

if (-not (Test-Path -LiteralPath $Backup)) {
    [IO.File]::WriteAllBytes($Backup, [IO.File]::ReadAllBytes($Target))
}

$patched = $content.Replace($AnchorDecl, $DeclNew).Replace($AnchorCall, $CallNew)
$tmp = $Target + '.dsh-tmp'
[IO.File]::WriteAllText($tmp, $patched, $Utf8)
Move-Item -LiteralPath $tmp -Destination $Target -Force

Write-Info "[doc-review-patch] 已打补丁：$TargetRel"
return [pscustomobject]@{ FixedItems = @($Target); Failed = $false; Detail = 'patched' }
