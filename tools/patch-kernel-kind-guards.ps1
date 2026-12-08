<#
.SYNOPSIS
    幂等补丁：为 @deepseek-ai/dsh-agent-loop 内核加 .kind 安全守卫 + 生产级告警日志。

.DESCRIPTION
    修两个独立 bug，并把排查 "Cannot read properties of undefined (reading 'kind')"
    所需的观测日志以"生产级"方式落盘（不是 console.log 噪音）：

    Bug A — abortedCancelCause() 崩溃（必修）
      症状: AbortController.abort() 无参数被调用时 signal.reason=undefined
            → switch(cause.kind) 直接 TypeError
      位置: function abortedCancelCause(signal) { ... switch (cause.kind) ... }
      修法: switch 前加 `if (cause === void 0) return void 0;`

    Bug B — preStep() decision.kind 无 guard（防御性加固）
      症状: agent/pre-step waterfall 异常时 decision 可能 undefined
            → preStep() 内 `decision.kind === "reject"` TypeError
      修法: 加 typeof 检查，吞掉坏值转 reject（不 throw，让模型知道 blocked）

    观测日志（长期留用）
      turn() catch 块里落结构化 JSON 到 <DSH_ROOT>\logs\kind-warning-*.log（<DSH_ROOT> 运行时推导）
      - 触发条件: catch 到 TypeError 且 message 含 "reading 'kind'"
      - 内容: error.message / stack top / signal 状态 / turn/step/target
      - 目的: 用户下次撞到同类错误时日志永久留存，事后不用盯着 stdout 等

.NOTES
    幂等判定：文件头有 `/* @local-patch kernel-kind-guards */` marker 则跳过。
    备份：第一次打补丁时把原文件拷贝成 .bak-kind-guards。
    兼容：可接受文件处于"原始干净态"或"已有调试 patch 态"，两种形态都能精确匹配替换。
#>
[CmdletBinding()]
param(
    [switch]$Silent,
    [string]$DshRoot = ''
)

$ErrorActionPreference = 'Stop'
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
# 脚本在 tools/ 子目录；$DshRoot 为空时回落到父目录（PS 5.1 param 默认值里 $PSScriptRoot 为空）。
if ([string]::IsNullOrWhiteSpace($DshRoot)) { $DshRoot = Split-Path -Parent $PSScriptRoot }

function Log-Info { param([string]$Message) if (-not $Silent) { Write-Host ("  [patch-kind] " + $Message) -ForegroundColor DarkCyan } }
function Log-Warn { param([string]$Message) if (-not $Silent) { Write-Host ("  [patch-kind] !!! " + $Message) -ForegroundColor Yellow } }
function Log-Ok   { param([string]$Message) if (-not $Silent) { Write-Host ("  [patch-kind] ✓ " + $Message) -ForegroundColor Green } }

# ========================================================== 1) 定位内核文件 ---
$kernelDir = Get-ChildItem (Join-Path $DshRoot 'node_modules\.pnpm') -Directory -Filter '@deepseek-ai+dsh-agent-loop*' -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $kernelDir) { return [PSCustomObject]@{ ok = $false; reason = 'kernel-dir-not-found' } }

$targetFile = Join-Path $kernelDir.FullName 'node_modules\@deepseek-ai\dsh-agent-loop\lib\index.js'
if (-not (Test-Path -LiteralPath $targetFile)) {
    return [PSCustomObject]@{ ok = $false; reason = 'target-file-missing'; path = $targetFile }
}

$content = [System.IO.File]::ReadAllText($targetFile)
$changed = @()

# ========================================================== 幂等检查 ---
if ($content -match '/\* @local-patch kernel-kind-guards') {
    Log-Ok "已打过补丁（marker 存在），跳过"
    return [PSCustomObject]@{ ok = $true; alreadyPatched = $true; path = $targetFile }
}

# ========================================================== 先备份 ---
$bakFile = $targetFile + '.bak-kind-guards'
if (-not (Test-Path -LiteralPath $bakFile)) {
    Copy-Item -LiteralPath $targetFile -Destination $bakFile -Force
    Log-Info "备份 $bakFile"
}

# ========================================================== Bug A: abortedCancelCause ---
$oldA = @"
function abortedCancelCause(signal) {
	if (!signal.aborted) return void 0;
	const cause = signal.reason;
	switch (cause.kind) {
"@
$newA = @"
function abortedCancelCause(signal) {
	if (!signal.aborted) return void 0;
	const cause = signal.reason;
	if (cause === void 0) return void 0;
	switch (cause.kind) {
"@
if ($content.Contains($oldA)) {
    $content = $content.Replace($oldA, $newA)
    $changed += 'abortedCancelCause-null-guard'
    Log-Ok "Bug A: abortedCancelCause 加 cause===void 0 guard"
} else {
    Log-Warn "Bug A 目标片段未匹配，可能文件已升级"
}

# ========================================================== Bug B: preStep() decision guard ---
# 先尝试匹配 "已有调试 patch" 形态（当前最可能）
$oldB_debug = @"
		const decision = await this.dispatch.waterfall("agent/pre-step", {
			messages: claimed,
			...position,
			signal
		}, () => Promise.resolve({
			kind: "enter",
			messages: context === void 0 ? claimed : [...claimed, context]
		}));
		console.log('[DEBUG] pre-step waterfall done, decision kind=' + (decision?.kind ?? 'NULL/UNDEFINED') + ' type=' + typeof decision);
		signal.throwIfAborted();
		if (decision === void 0 || decision === null) {
			throw new Error('preStep() decision is ' + JSON.stringify(decision));
		}
		if (decision.kind === "reject") return decision;
"@
# 再尝试匹配 "原始干净" 形态
$oldB_clean = @"
		const decision = await this.dispatch.waterfall("agent/pre-step", {
			messages: claimed,
			...position,
			signal
		}, () => Promise.resolve({
			kind: "enter",
			messages: context === void 0 ? claimed : [...claimed, context]
		}));
		signal.throwIfAborted();
		if (decision.kind === "reject") return decision;
"@
$newB = @"
		const decision = await this.dispatch.waterfall("agent/pre-step", {
			messages: claimed,
			...position,
			signal
		}, () => Promise.resolve({
			kind: "enter",
			messages: context === void 0 ? claimed : [...claimed, context]
		}));
		signal.throwIfAborted();
		if (typeof decision !== "object" || decision === null || typeof decision.kind !== "string") {
			console.warn('[kernel-kind-guards] preStep() decision malformed', { kind: decision?.kind, decision });
			return { kind: "reject", reason: "pre-step decision malformed: waterfall returned no kind", code: "MALFORMED_DECISION" };
		}
		if (decision.kind === "reject") return decision;
"@
if ($content.Contains($oldB_debug)) {
    $content = $content.Replace($oldB_debug, $newB)
    $changed += 'preStep-decision-guard'
    Log-Ok "Bug B: preStep() 从调试 patch 升级为生产 guard（吞坏值转 reject）"
} elseif ($content.Contains($oldB_clean)) {
    $content = $content.Replace($oldB_clean, $newB)
    $changed += 'preStep-decision-guard'
    Log-Ok "Bug B: preStep() 原始干净态直接加 guard"
} else {
    Log-Warn "Bug B 两种形态均未匹配"
}

# ========================================================== turn() while: 移除调试 console.log ---
$content = [regex]::Replace($content, "`t*console\.log\('\[DEBUG\] turn\(\) loop:[^\r\n]*[\r\n]+", '')
$content = [regex]::Replace($content, "`t*console\.log\('\[DEBUG\] about to run[^\r\n]*[\r\n]+", '')

# ========================================================== turn() catch: 调试 console.error → 生产落盘 ---
$oldC_debug = @"
		} catch (error) {
			console.error('[DEBUG] turn() CAUGHT error:', error?.message);
			console.error('[DEBUG] stack top:', error?.stack?.split('\n').slice(0, 8).join('\n'));
			console.error('[DEBUG] signal.aborted=', signal.aborted, 'signal.reason=', signal.reason);
			const cause = abortedCancelCause(signal);
"@
$oldC_clean = @"
		} catch (error) {
			const cause = abortedCancelCause(signal);
"@
$newC = @"
		} catch (error) {
			/* @local-patch kernel-kind-guards */
			try {
				if (error instanceof TypeError && /reading 'kind'/.test(error.message)) {
					const fs = await import("node:fs");
					const path = await import("node:path");
					const logsDir = path.join(process.env.DSH_HOME || process.cwd(), "logs");
					try { fs.mkdirSync(logsDir, { recursive: true }); } catch {}
					const logFile = path.join(logsDir, "kind-warning-" + new Date().toISOString().replace(/[:.]/g, "-") + ".log");
					fs.appendFileSync(logFile, JSON.stringify({
						ts: new Date().toISOString(),
						turn, step: phase.step, target,
						message: error.message,
						stack: error.stack?.split("\n").slice(0, 8),
						signalAborted: signal.aborted,
						signalReason: String(signal.reason),
					}, null, 2) + "\n");
					console.error('[kernel-kind-guards] TypeError logged to', logFile);
				}
			} catch {}
			const cause = abortedCancelCause(signal);
"@
if ($content.Contains($oldC_debug)) {
    $content = $content.Replace($oldC_debug, $newC)
    $changed += 'turn-catch-warning-log'
    Log-Ok "turn() catch: 调试 console.error → 生产落盘 logs/kind-warning-*.log"
} elseif ($content.Contains($oldC_clean)) {
    $content = $content.Replace($oldC_clean, $newC)
    $changed += 'turn-catch-warning-log'
    Log-Ok "turn() catch: 原始干净态直接加落盘日志"
} else {
    Log-Warn "turn() catch 两种形态均未匹配"
}

# ========================================================== 注入幂等 marker ---
if (-not ($content -match '/\* @local-patch kernel-kind-guards')) {
    $content = "/* @local-patch kernel-kind-guards */`n" + $content
}

# ========================================================== 写回 ---
if ($changed.Count -gt 0) {
    [System.IO.File]::WriteAllText($targetFile, $content, [System.Text.UTF8Encoding]::new($false))
    Log-Ok ("补丁写入: " + ($changed -join ', '))
} else {
    Log-Info "无变更（片段未匹配或已打过）"
}

return [PSCustomObject]@{
    ok       = ($changed.Count -gt 0) -or $content.Contains('@local-patch kernel-kind-guards')
    changed  = $changed
    path     = $targetFile
}
