<#
bili-ref-watch.ps1

Purpose
    Tail the billion-context (bili) proxy log from OUTSIDE the DSH process and record
    every line that concerns one DSH session (its own lane plus its |sub: persona
    forks) and everything about compression. Run this in a separate PowerShell window
    so it survives a DSH restart, and the restart itself becomes an observable event.

Usage
    pwsh -NoProfile -File '<DSH_ROOT>\tools\bili-ref-watch.ps1' -SessionId 'session-xxxxxxxx-....'
    optional: -MaxSeconds 7200   -PollSeconds 5

Output
    <DSH_ROOT>\logs\bili-ref-experiment\watch-<sessionid>-<stamp>.log
    （<DSH_ROOT> 由脚本所在位置推导，见下方 $DshRoot）
    Every line is prefixed with a local timestamp. Special markers:
        WATCH START / WATCH PATTERN / WATCH END
        HEARTBEAT logBytes=... biliPid=... idleRounds=...
        ROTATED logBytes=...
        === BILI RESTARTED pid X -> Y at HH:mm:ss ===

Design notes
    ASCII-only source, so no BOM handling is needed.
    Never blocks for longer than PollSeconds; prints a growth scalar every round.
#>
param(
    [Parameter(Mandatory = $true)][string]$SessionId,
    [int]$MaxSeconds = 7200,
    [int]$PollSeconds = 5,
    [long]$FromOffset = -1
)

$OutputEncoding = [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ProgressPreference = 'SilentlyContinue'

$logPath = Join-Path $env:USERPROFILE '.local\state\billion-context\bili.log'
# 输出目录由脚本所在位置推导：<repo>/tools/ → <repo>/logs/，与仓库放在哪个盘无关
$DshRoot = Split-Path -Parent $PSScriptRoot
$outDir  = Join-Path $DshRoot 'logs\bili-ref-experiment'
$utf8    = New-Object System.Text.UTF8Encoding($false)

if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
$stamp   = Get-Date -Format 'yyyyMMdd-HHmmss'
$safeId  = $SessionId -replace '[^A-Za-z0-9\-]', '_'
$outPath = Join-Path $outDir ('watch-{0}-{1}.log' -f $safeId, $stamp)

function Write-Watch {
    param([string]$text)
    $line = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $text
    [System.IO.File]::AppendAllText($outPath, $line + "`r`n", $utf8)
    Write-Output $line
}

function Get-BiliProcess {
    Get-CimInstance Win32_Process -Filter "Name='node.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*billion-context*' } |
        Select-Object -First 1
}

$esc     = [regex]::Escape($SessionId)
$pattern = '(sess=' + $esc + ')|(' + $esc + '\|sub:)|(stale persona parent)|(CIRCUIT BREAKER)|(Compression FAILED)|(compress FAILED)|(compress-loop)'
$regex   = [regex]$pattern

$proc    = Get-BiliProcess
$biliPid = if ($proc) { $proc.ProcessId } else { 0 }
if ($FromOffset -ge 0) {
    $offset = $FromOffset
} else {
    $offset = if (Test-Path $logPath) { (Get-Item $logPath).Length } else { 0 }
}
$started = Get-Date

Write-Watch ('WATCH START session={0} biliPid={1} logBytes={2}' -f $SessionId, $biliPid, $offset)
Write-Watch ('WATCH OUT   {0}' -f $outPath)
Write-Watch ('WATCH PATTERN {0}' -f $pattern)

$stallRounds = 0
$lastSize    = $offset
$pollIndex   = 0

while (((Get-Date) - $started).TotalSeconds -lt $MaxSeconds) {
    Start-Sleep -Seconds $PollSeconds
    $pollIndex = $pollIndex + 1

    if (-not (Test-Path $logPath)) { Write-Watch 'WARN bili.log missing'; continue }
    $size = (Get-Item $logPath).Length

    if ($size -lt $offset) {
        Write-Watch ('ROTATED logBytes={0} below offset={1}; restarting from 0' -f $size, $offset)
        $offset = 0
    }

    if ($size -gt $offset) {
        $stream = [System.IO.File]::Open($logPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try {
            $stream.Seek($offset, [System.IO.SeekOrigin]::Begin) | Out-Null
            $reader = New-Object System.IO.StreamReader($stream, $utf8)
            $chunk = $reader.ReadToEnd()
            $reader.Dispose()
        }
        finally {
            $stream.Dispose()
        }
        $offset = $size
        foreach ($raw in ($chunk -split "`n")) {
            $t = $raw.TrimEnd("`r")
            if ($t -and $regex.IsMatch($t)) { Write-Watch $t }
        }
    }

    if ($size -gt $lastSize) { $stallRounds = 0; $lastSize = $size }
    else { $stallRounds = $stallRounds + 1 }

    if (($pollIndex % 4) -eq 0) {
        $procNow = Get-BiliProcess
        $pidNow  = if ($procNow) { $procNow.ProcessId } else { 0 }
        if ($pidNow -ne $biliPid) {
            Write-Watch ('=== BILI RESTARTED pid {0} -> {1} at {2} ===' -f $biliPid, $pidNow, (Get-Date -Format 'HH:mm:ss'))
            $biliPid = $pidNow
        }
    }

    Write-Watch ('HEARTBEAT logBytes={0} biliPid={1} idleRounds={2}' -f $size, $biliPid, $stallRounds)
}

Write-Watch 'WATCH END'
