<#
    DSH-fix-kernel-patches.ps1

    启动前自检：自动重打内核补丁（pnpm install / 插件更新会整包覆盖 lib 文件，
    把补丁冲掉；不重打就会复发"历史加载失败"等事故）。

    覆盖的补丁：
      1) tools\patch-agent-loop.mjs apply
         agent-loop / compaction-basic / dsh-tools 的 P4/P5 补丁（软切预算、熔断、
         自定义事件带 ignorable 等）
      2) tools\patch-softcut-port-022.mjs apply
         给 0.2.2 内核重新补回 agent/soft-cut（生成中途截停）。旧方案是整文件替换
         0.2.0-rc.2 的 golden 内核（SHA-256 钉死），升级后无法自动补回；新方案只在
         chunk 循环里派发 waterfall + 独立 softCutAbort，锚点失效时直接报 fail。
      3) tools\patch-session-format-unknown-events.mjs
         format-v3-to-v4 的 restoreReleasedV4Artifact() 放行未知事件类型（一律视为
         ignorable）。插件事件（cot-anchor 的 trace/* 等）不在内核 KNOWN 表里且历史
         写入没带 ignorable，缺这条补丁会让含这种事件的会话整个 resume 失败
         （gateway/internal）→ 记忆中枢反复弹窗、「同意并建立」无效。

    2026-11-27（宿主 0.2.2-rc.5）收敛：
      - dsh-session 原生支持 SessionEvent.ignorable（lib/index.js 的 append 契约与
        known-event-types 已内置），tools\patch-session-append-ignorable.mjs 退休；
      - dsh-session-format-v3-to-v4 仍然存在（只是不再被顶层 node_modules 直接链接，
        住在多个父包的 .pnpm 虚拟目录里，同一 inode 硬链接），未知事件放行补丁必须
        保留，工具已改为扫描 .pnpm 全量副本；
      - 内核 agent-loop 的 soft-cut 预算/abortTurn/transition 旧块已不存在，P4/P5 由
        patch-agent-loop.mjs 按内核文本自动跳过，仅保留 p6-blocked-reason 等仍有效的块；
        「生成中途截停」改由 patch-softcut-port-022.mjs 用 0.2.2 原生能力重建。

    输出：-Silent 时只返回结果对象；返回字段：
        FixedItems  string[]  本次新打/升级的目标
        Failed      bool      补丁器报告失败
        Detail      string    失败时的输出摘要
#>
[CmdletBinding()]
param(
    [switch]$Silent,
    [string]$DshRoot = ''
)

$ErrorActionPreference = 'Stop'
# $PSScriptRoot 在 PS 5.1 + `powershell -File` 下的 param 默认值里为空，body 里回落。
if ([string]::IsNullOrWhiteSpace($DshRoot)) { $DshRoot = $PSScriptRoot }

function Invoke-PatchStep {
    param(
        [string]$Label,
        [string[]]$Arguments,
        [string]$PatchedPrefix
    )

    # 两个 PowerShell 5.1 的坑（2026-10-11 实测）：
    #  1) 顶层 $ErrorActionPreference='Stop' 时，node 写到 stderr 的普通行会被 2>&1
    #     包装成终止错误（NativeCommandError），函数直接死在调用表达式上，退出码与
    #     豁免判定根本走不到——补丁器稳态那句 "no file was patched" 就是这样把整个
    #     自检打红的。调用期间临时切 Continue。
    #  2) 合并进 $output 的 stderr 行在 5.1 下是 ErrorRecord 而不是字符串，统一
    #     ToString()，否则匹配/拼接会带类型噪音。
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $rawOutput = & node @Arguments 2>&1
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prevEap
    }
    $output = @($rawOutput | ForEach-Object { $_.ToString() })
    $text = ($output | Out-String)

    $result = [ordered]@{
        Label         = $Label
        Code          = $code
        Text          = $text
        FixedItems    = New-Object System.Collections.Generic.List[string]
        Failed        = $false
    }

    foreach ($line in $output) {
        $s = [string]$line
        if ($s -match '^\s*\S+\] patched:?\s*(.+?)\s*$' -or $s -match '^\s*\[patched\]\s*(.+?)\s*$') {
            $path = $Matches[1].Trim()
            if ($path) { [void]$result.FixedItems.Add($path) }
        }
    }

    # 失败判定：summary failures>0，或退出码非 0（append-ignorable 工具
    # "已打过"时退出 2 且输出含 [ok] already，不算失败）
    if ($text -match 'failures=(\d+)' -and [int]$Matches[1] -gt 0) { $result.Failed = $true }
    if ($code -ne 0 -and -not ($text -match '\[ok\] already patched')) { $result.Failed = $true }

    return [pscustomobject]$result
}

$steps = @()

$steps += Invoke-PatchStep -Label '内核 P4 补丁（agent-loop/compaction/tools）' -Arguments @(
    (Join-Path $DshRoot 'tools\patch-agent-loop.mjs'), 'apply', '--yes'
)

# 「生成中途截停 soft-cut 端口」：上游自 0.1.5-rc.3 起移除 agent/soft-cut 钩子，
# 0.2.2 内核同样没有该能力；patch-softcut-port-022.mjs 随配方入库，负责把已验证
# 的软切机构幂等移植回 0.2.2 内核（dsh-cot-anchor 的打转打断依赖它）。工具缺失
# 时记一条跳过而不是失败——避免旧配方或工具未落盘时把整条自检打红。
$softcutPortTool = Join-Path $DshRoot 'tools\patch-softcut-port-022.mjs'
if (Test-Path -LiteralPath $softcutPortTool) {
    $steps += Invoke-PatchStep -Label '生成中途截停 soft-cut 端口（0.2.2）' -Arguments @(
        $softcutPortTool, 'apply', '--yes'
    )
} else {
    Write-Host "  [skip] 生成中途截停 soft-cut 端口：工具未随配方入库（$softcutPortTool）；dsh-cot-anchor 打断能力将失效" -ForegroundColor DarkYellow
}
$steps += Invoke-PatchStep -Label '会话格式未知事件放行（记忆中枢加载）' -Arguments @(
    (Join-Path $DshRoot 'tools\patch-session-format-unknown-events.mjs')
)

$allFixed = @()
$anyFailed = $false
$details = New-Object System.Collections.Generic.List[string]
foreach ($st in $steps) {
    $allFixed += $st.FixedItems
    if ($st.Failed) {
        $anyFailed = $true
        [void]$details.Add(('{0}: exit {1}' -f $st.Label, $st.Code))
        [void]$details.Add($st.Text.Trim())
    }
}

$return = [pscustomobject]@{
    FixedItems = $allFixed
    Failed     = $anyFailed
    Detail     = ($details -join "`n")
}

# -Silent 下也输出一行状态：DSH.ps1 的自检链用 -Silent 调所有脚本，
# 只在 FixedItems 非空时才汇总"已修 N 处"，如果所有脚本都已在位就整段零输出——
# 用户无法判断内核补丁到底有没有跑过。这里无论 Silent 与否都打一行状态。
if ($anyFailed) {
    Write-Host ("  [失败] 内核补丁：{0}" -f ($return.Detail -replace "`n", " | ")) -ForegroundColor Red
} elseif ($allFixed.Count -gt 0) {
    Write-Host ("  [已修] 内核补丁：{0} 处" -f $allFixed.Count) -ForegroundColor Yellow
} else {
    Write-Host "  内核补丁：全部就位" -ForegroundColor Green
}

if (-not $Silent) {
    "Fixed: $($allFixed.Count)"
    $allFixed | ForEach-Object { "  $_" }
    if ($anyFailed) { "FAILED:`n$($return.Detail)" }
}

$return

if ($anyFailed) { exit 1 } else { exit 0 }
