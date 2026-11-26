# watch-sharp-modules.ps1 — 采样 3080 宿主进程已加载的 sharp/libvips 模块，用于捕捉图片发送失败的现场
# 用法：pwsh -NoProfile -File D:\dsh\tools\watch-sharp-modules.ps1
# 输出：D:\dsh\logs\sharp-watch.log（追加，UTF8）
# 停止：读取 D:\dsh\logs\sharp-watch.pid 里的 PID 后 Stop-Process -Id <PID>
$ErrorActionPreference = 'Continue'
$logPath = 'D:\dsh\logs\sharp-watch.log'
$pidPath = 'D:\dsh\logs\sharp-watch.pid'
$port = 3080
$intervalSeconds = 30

$PID | Out-File -FilePath $pidPath -Encoding utf8
"$([DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss')) [watch] start pid=$PID interval=${intervalSeconds}s" | Out-File $logPath -Append -Encoding utf8

$lastPid = -1
while ($true) {
    $stamp = [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss')
    try {
        $conn = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction Stop | Select-Object -First 1
        $hostPid = $conn.OwningProcess
        if ($hostPid -ne $lastPid) {
            "$stamp [watch] host pid changed: $lastPid -> $hostPid" | Out-File $logPath -Append -Encoding utf8
            $lastPid = $hostPid
        }
        $mods = Get-Process -Id $hostPid -Module -ErrorAction Stop |
            Where-Object { $_.ModuleName -match 'vips|sharp' } |
            ForEach-Object { "$($_.ModuleName)@$(Split-Path $_.FileName -Leaf)" }
        $joined = if ($mods) { ($mods -join ' | ') } else { '<none loaded>' }
        "$stamp pid=$hostPid mods: $joined" | Out-File $logPath -Append -Encoding utf8
    } catch {
        "$stamp [watch] sample failed: $($_.Exception.Message)" | Out-File $logPath -Append -Encoding utf8
    }
    Start-Sleep -Seconds $intervalSeconds
}
