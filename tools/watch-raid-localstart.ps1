# watch-raid-localstart.ps1 — 监控用户进战局，捕获 /client/match/local/start 的服务端处理结果
# 用法: pwsh -File watch-raid-localstart.ps1 [监控秒数(默认600)] [间隔秒数(默认10)]
param(
    [int]$DurationSeconds = 600,
    [int]$IntervalSeconds = 10
)

$reqLog = 'D:\Download\EFT5.0\SPT_Runtime\user\logs\requests\requests20261018.log'
$sptLog = 'D:\Download\EFT5.0\SPT_Runtime\user\logs\spt\spt20261018.log'
$gamePidFile = 'D:\dsh\logs\eft-game.pid'
$reportFile = 'D:\dsh\logs\raid-watch-report.txt'

$start = Get-Date
$lastReqSize = if (Test-Path $reqLog) { (Get-Item $reqLog).Length } else { 0 }
$raidSeen = $false
$localStartSeen = $false

function Write-Report([string]$line) {
    Add-Content -Path $reportFile -Value $line -Encoding utf8
    Write-Output $line
}

Set-Content -Path $reportFile -Value "=== raid watch started $(Get-Date -Format 'HH:mm:ss') ===" -Encoding utf8

while ((Get-Date) -lt $start.AddSeconds($DurationSeconds)) {
    # 游戏是否还活着
    $gamePid = if (Test-Path $gamePidFile) { (Get-Content $gamePidFile).Trim() } else { '' }
    $gameAlive = if ($gamePid -and (Get-Process -Id $gamePid -ErrorAction SilentlyContinue)) { $true } else { $false }

    if (Test-Path $reqLog) {
        $curSize = (Get-Item $reqLog).Length
        if ($curSize -gt $lastReqSize) {
            $newLines = Get-Content $reqLog | Select-Object -Skip $lastReqSize 2>$null
            # 用行数增量更可靠
            $allLines = Get-Content $reqLog
            $totalLines = $allLines.Count
            $newBlock = $allLines | Select-Object -Skip ($totalLines - 40) -Last 40
            foreach ($l in $newBlock) {
                if ($l -match 'raid/create' -and -not $raidSeen) {
                    $raidSeen = $true
                    Write-Report "[raid/create 捕获] $l"
                }
                if ($l -match 'local/start' -and -not $localStartSeen) {
                    $localStartSeen = $true
                    Write-Report "[local/start 捕获] $l"
                }
            }
        }
        $lastReqSize = $curSize
    }

    # 若已见 local/start，检查其后 spt 日志是否有 Critical / Method not found
    if ($localStartSeen -and (Test-Path $sptLog)) {
        $critical = Select-String -Path $sptLog -Pattern 'Critical|Method not found|Error handling request' -ErrorAction SilentlyContinue | Select-Object -Last 5
        if ($critical) {
            $first = $critical | Select-Object -First 1
            Write-Report "[结果] 服务端 Critical 出现: $($first.Line.Substring(0, [Math]::Min(200, $first.Line.Length)))"
            Write-Report "[结果] 监控结束（发现 Critical，验证失败）"
            exit 1
        }
        # local/start 后 15 秒无 Critical → 验证通过
        $localStartTime = Get-Date
        if ((Get-Date) -gt $localStartTime.AddSeconds(15)) {
            Write-Report "[结果] local/start 后 15 秒无 Critical — v2 补丁验证通过"
            exit 0
        }
    }

    if (-not $gameAlive) {
        Write-Report "[警告] 游戏进程已退出（PID=$gamePid）"
        exit 2
    }

    Start-Sleep -Seconds $IntervalSeconds
}

Write-Report "[超时] $DurationSeconds 秒内未见 raid/create 或 local/start（游戏可能仍在主菜单）"
exit 3
