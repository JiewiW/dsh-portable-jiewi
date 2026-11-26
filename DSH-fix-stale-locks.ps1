<#
.SYNOPSIS
  清理 dsh-auto-memory config-lock.js 强杀遗留的锁残骸（防止全局卡顿复发）。

.DESCRIPTION
  @a9i5k4/dsh-auto-memory 的 config-lock.js 用两个文件串行化配置读写：
    <file>.lock          —— O_EXCL 独占，内容 {"pid":N,"host":"..."}，有 pid 判活回收；
    <file>.lock.acquire  —— 抢占门，正常只存活毫秒级，且【没有任何死锁回收逻辑】。
  进程在事务中被强杀时（2026-10-10 14:03 实测），两个文件残留：
  tryAcquire 先抢门、门文件 EEXIST 直接返回失败 -> 所有 config 读写必等 10 秒
  抛 config-lock-timeout。前端设置页与多个后台轮询反复请求该接口，每个在途请求
  挂 10 秒，占满浏览器同源仅 6 条的 HTTP/1.1 连接 -> side-coder 文件列表、
  切模型、推理等级、插件页全部排队几十秒。
  本脚本在启动自检阶段（旧实例已退出后）运行，双重保险绝不误伤存活进程：
    门文件：mtime 超过 30 秒才删（真门只存活毫秒）；
    锁文件：内容严格匹配 config-lock.js 写入格式，且属主 pid 已死才删。
  -Silent：无残骸时零输出；始终返回 [pscustomobject]@{ FixedItems = @(...) }。
#>
[CmdletBinding()]
param(
    [switch]$Silent,
    [string]$DshHome = (Join-Path $env:USERPROFILE '.dsh')
)

$fixed = New-Object System.Collections.Generic.List[string]
$MinGateAgeSec = 30
$now = Get-Date

if (Test-Path -LiteralPath $DshHome) {
    # 1) 残留的 acquire 门文件（排除 node_modules；yarn.lock 等不匹配此前缀）
    Get-ChildItem -LiteralPath $DshHome -Recurse -File -Force -Filter '*.lock.acquire' -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '\\node_modules\\' -and ($now - $_.LastWriteTime).TotalSeconds -gt $MinGateAgeSec } |
        ForEach-Object {
            try {
                Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop
                $fixed.Add(('残留门文件 ' + $_.FullName))
            } catch {}
        }

    # 2) config-lock.js 风格的 .lock：严格两键 pid/host + 本机 + 属主 pid 已死
    Get-ChildItem -LiteralPath $DshHome -Recurse -File -Force -Filter '*.lock' -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '\\node_modules\\' } |
        ForEach-Object {
            $lockFile = $_
            try {
                $obj = Get-Content -LiteralPath $lockFile.FullName -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
                $propNames = @($obj.PSObject.Properties | ForEach-Object { $_.Name })
                if ($propNames.Count -ne 2 -or $propNames -notcontains 'pid' -or $propNames -notcontains 'host') { return }
                $ownerPid = 0
                if (-not [int64]::TryParse([string]$obj.pid, [ref]$ownerPid) -or $ownerPid -le 0) { return }
                if ([string]$obj.host -ne $env:COMPUTERNAME) { return }
                if ($null -eq (Get-Process -Id $ownerPid -ErrorAction SilentlyContinue)) {
                    Remove-Item -LiteralPath $lockFile.FullName -Force -ErrorAction Stop
                    $fixed.Add(('死锁(pid={0}) {1}' -f $ownerPid, $lockFile.FullName))
                }
            } catch {}
        }
}

if ($fixed.Count -gt 0) {
    Write-Host ("[stale-locks] 清理 {0} 个 auto-memory 锁残骸" -f $fixed.Count) -ForegroundColor Yellow
    foreach ($item in $fixed) { Write-Host ("         · {0}" -f $item) -ForegroundColor Yellow }
} elseif (-not $Silent) {
    Write-Host '[stale-locks] 未发现锁残骸'
}

[pscustomobject]@{ FixedItems = @($fixed) }
