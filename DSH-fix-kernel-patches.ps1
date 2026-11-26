<#
    DSH-fix-kernel-patches.ps1

    启动前自检：自动重打内核补丁（pnpm install / 插件更新会整包覆盖 lib 文件，
    把补丁冲掉；不重打就会复发"历史加载失败"等事故）。

    覆盖三套补丁：
      1) tools\patch-agent-loop.mjs apply
         agent-loop / compaction-basic / dsh-tools 的 P4 补丁（软切预算、熔断、
         自定义事件带 ignorable 等）
      2) tools\patch-session-append-ignorable.mjs
         dsh-session 的 Session.append 支持 opts.ignorable
      3) tools\patch-session-format-unknown-events.mjs
         session-format-v3-to-v4 的 restoreReleasedV4Artifact() 对未知事件类型
         一律视为 ignorable（插件写的事件，内核永远不认识；旧会话里没 ignorable
         字段的插件事件不该被拒绝）。不修 → 任何一个带插件事件的坏会话都能在
         workspace 初始化时卡整个工作区

    输出：-Silent 时只返回结果对象；返回字段：
        FixedItems  string[]  本次新打/升级的目标
        Failed      bool      补丁器报告失败
        Detail      string    失败时的输出摘要
#>
[CmdletBinding()]
param(
    [switch]$Silent,
    [string]$DshRoot = 'D:\dsh'
)

$ErrorActionPreference = 'Stop'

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

$appendTool = Join-Path $DshRoot 'tools\patch-session-append-ignorable.mjs'
if (Test-Path -LiteralPath $appendTool) {
    $steps += Invoke-PatchStep -Label 'dsh-session append ignorable' -Arguments @($appendTool)
}

$fmtTool = Join-Path $DshRoot 'tools\patch-session-format-unknown-events.mjs'
if (Test-Path -LiteralPath $fmtTool) {
    $steps += Invoke-PatchStep -Label 'session-format unknown events' -Arguments @($fmtTool)
}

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
