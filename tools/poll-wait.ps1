<#
.SYNOPSIS
    合规等待工具：带 10 秒轮询与停滞自动中断的等待，替代一切盲等。

.DESCRIPTION
    这是 AGENTS.md 第 0 节「等待纪律」的机械执行体。任何需要等待的场合都应调用本脚本，
    而不是直接 Start-Sleep 长延时或用带长 timeout 的阻塞式查询。

    核心行为：
    - 每轮最多等 10 秒（硬编码，不可通过参数放大）；
    - 每轮结束后测量一个「增长型标量」，打印出来；
    - 连续 2 轮零增长即判定停滞，立即返回 STALLED 并终止被等待进程（若给了 PID）；
    - 到达 --MaxSeconds 仍无结果则返回 TIMEOUT。

.PARAMETER ProbePath
    增长型标量来源：文件或目录。存在且字节数增长即视为有进展。

.PARAMETER ExpectPath
    完成标志路径：该路径出现即视为成功，立即返回 DONE。

.PARAMETER ExpectPattern
    完成标志文本：配合 --LogPath 使用，日志中出现该正则即视为成功。

.PARAMETER LogPath
    日志文件路径，用于测量增长量并匹配 ExpectPattern。

.PARAMETER ProcessId
    被等待进程的精确 PID。判定停滞或超时时据此定点终止（不使用通配杀）。

.PARAMETER MaxSeconds
    总等待上限，默认 120 秒。注意：单轮始终不超过 10 秒，本参数只控制总时长。

.PARAMETER KillOnStall
    传此开关时才在判定停滞/超时时终止 -ProcessId。默认不杀——本脚本的职责是
    「发现停滞并把控制权交还调用者」，是否终止进程由调用者决定，避免误伤。

.OUTPUTS
    每轮一行进展记录，末行以 DONE / STALLED / TIMEOUT / NO_TARGET 之一开头。

.EXAMPLE
    pwsh -File <DSH_ROOT>\tools\poll-wait.ps1 -ExpectPath 'C:\path\artifact.bin' -ProcessId 1234
#>
[CmdletBinding()]
param(
    [string]$ProbePath,
    [string]$ExpectPath,
    [string]$ExpectPattern,
    [string]$LogPath,
    [int]$ProcessId = 0,
    [int]$MaxSeconds = 120,
    [switch]$KillOnStall
)

$ErrorActionPreference = 'Stop'

# 单轮等待上限：硬编码 10 秒，不开放参数，防止被放大成盲等
$POLL_INTERVAL_SECONDS = 10
# 连续零增长轮数达到该值即判停滞
$STALL_ROUNDS_LIMIT = 2

function Get-GrowthScalar {
    param([string]$ProbeFile, [string]$LogFile)

    if ($ProbeFile -and (Test-Path $ProbeFile)) {
        $item = Get-Item $ProbeFile -ErrorAction SilentlyContinue
        if ($item -and -not $item.PSIsContainer) { return [int64]$item.Length }
        if ($item -and $item.PSIsContainer) {
            $sum = (Get-ChildItem $item -Recurse -File -ErrorAction SilentlyContinue |
                    Measure-Object -Property Length -Sum).Sum
            if ($null -eq $sum) { return [int64]0 }
            return [int64]$sum
        }
        return [int64]0
    }

    if ($LogFile -and (Test-Path $LogFile)) {
        $logItem = Get-Item $LogFile -ErrorAction SilentlyContinue
        if ($logItem) { return [int64]$logItem.Length }
    }

    return [int64]-1
}

function Stop-TrackedProcess {
    param([int]$TargetProcessId)

    # 默认不杀：本脚本只负责"发现停滞并交还控制权"，杀进程是调用者的决定。
    # 只有显式传入 -KillOnStall 才在这里定点终止，避免误伤用户进程。
    if (-not $KillOnStall) {
        if ($TargetProcessId -gt 0) {
            Write-Output "  [停滞判定完成；未终止 PID $TargetProcessId（如需终止请用 -KillOnStall，或由调用者自行精准处理）]"
        }
        return
    }
    if ($TargetProcessId -le 0) { return }
    $proc = Get-Process -Id $TargetProcessId -ErrorAction SilentlyContinue
    if ($proc) {
        Stop-Process -Id $TargetProcessId -Force -ErrorAction SilentlyContinue
        Write-Output "  [已定点终止 PID $TargetProcessId]"
    }
}

if (-not $ProbePath -and -not $LogPath -and -not $ExpectPath) {
    Write-Output 'NO_TARGET: 必须提供 --ProbePath、--LogPath 或 --ExpectPath 之一作为进展来源'
    exit 2
}

$deadline = (Get-Date).AddSeconds($MaxSeconds)
# 初值取当前实测量，使第 1 轮判定基于"相对起点是否增长"，而不是与一个魔法数比较
# （用 -2 之类哨兵值会让"目标始终不存在"（恒为 -1）在首轮被误判为有增长）。
$lastScalar = Get-GrowthScalar -ProbeFile $ProbePath -LogFile $LogPath
$stallRounds = 0
$round = 0

while ((Get-Date) -lt $deadline) {
    $round++
    Start-Sleep -Seconds $POLL_INTERVAL_SECONDS

    # 完成标志优先判定
    if ($ExpectPath -and (Test-Path $ExpectPath)) {
        Write-Output "DONE: 第 $round 轮检测到完成标志 $ExpectPath"
        exit 0
    }
    if ($ExpectPattern -and $LogPath -and (Test-Path $LogPath)) {
        $tail = Get-Content $LogPath -Raw -ErrorAction SilentlyContinue
        if ($tail -and $tail -match $ExpectPattern) {
            Write-Output "DONE: 第 $round 轮日志命中完成标志 /$ExpectPattern/"
            exit 0
        }
    }

    # 增长型标量测量
    $scalar = Get-GrowthScalar -ProbeFile $ProbePath -LogFile $LogPath
    if ($scalar -gt $lastScalar) {
        $stallRounds = 0
        Write-Output "round=$round growth=$scalar (有增长)"
    }
    else {
        $stallRounds++
        Write-Output "round=$round growth=$scalar (零增长 $stallRounds/$STALL_ROUNDS_LIMIT)"
    }
    $lastScalar = $scalar

    if ($stallRounds -ge $STALL_ROUNDS_LIMIT) {
        Write-Output "STALLED: 连续 $STALL_ROUNDS_LIMIT 轮零增长，判定僵死，立刻换办法（换镜像源/换工具/复用缓存/降级/上报）"
        Stop-TrackedProcess -TargetProcessId $ProcessId
        exit 3
    }
}

Write-Output "TIMEOUT: 已达总上限 ${MaxSeconds}s 仍无结果"
Stop-TrackedProcess -TargetProcessId $ProcessId
exit 4
