<#
.SYNOPSIS
  清理锁残骸：dsh-auto-memory 的 config-lock 锁 与 @deepseek-ai/dsh-atomic-write 的 <pid> 锁。

.DESCRIPTION
  本脚本在启动自检阶段（旧实例已退出后）运行，识别并清理两类锁残骸。

  ── 一、@a9i5k4/dsh-auto-memory 的 config-lock.js（2026-10-10 实测）
    用两个文件串行化配置读写：
      <file>.lock          —— O_EXCL 独占，内容 {"pid":N,"host":"..."}，有 pid 判活回收；
      <file>.lock.acquire  —— 抢占门，正常只存活毫秒级，且【没有任何死锁回收逻辑】。
    进程在事务中被强杀时两个文件残留：tryAcquire 先抢门、门文件 EEXIST 直接返回失败
    -> 所有 config 读写必等 10 秒抛 config-lock-timeout。前端设置页与多个后台轮询反复
    请求该接口，每个在途请求挂 10 秒，占满浏览器同源仅 6 条的 HTTP/1.1 连接
    -> side-coder 文件列表、切模型、推理等级、插件页全部排队几十秒。
      门文件：mtime 超过 $MinGateAgeSec 才删（真门只存活毫秒）；
      锁文件：内容严格匹配 config-lock.js 写入格式，且属主 pid 已死才删。

  ── 二、@deepseek-ai/dsh-atomic-write 的 <pid> 锁（2026-12-11 第二轮报告 Bug 3）
    <filename>.lock 是 wx 独占创建的旁路文件，内容就是持有者 pid 的纯文本 `${pid}\n`。
    它的回收函数 takeOverExitedLock（lib/index.js:122）只有在能【证明】持有者已退出时
    才接管：
        if (record === void 0 || !holderExited(record)) return false
    而 holderExited（lib/index.js:92）要求记录严格匹配 /^\d+\n$/、pid>0 && <=2147483647、
    且 pid !== process.pid，否则一律 return false —— 也就是【永不接管】，竞争者只能
    耗完 DEFAULT_LOCK_WAIT_MS=2000 的预算后抛
        atomic-write: timed out waiting for the writer lock at <lockPath>
    实测（真实库 0.2.2-rc.5）：
        空文件            -> 超时 2108ms，锁残留
        非数字内容        -> 超时 2115ms，锁残留
        记录当前进程自身 pid -> 超时 2118ms，锁残留
        记录已退出 pid 999999 -> 成功 5ms（被库自己接管）
    => 空文件 / 非数字 / pid 复用 三种残缺锁，每次启动都稳定超时且【不自愈】。
    生产中断（Ctrl+C、进程被杀、$ErrorActionPreference='Stop' 抛错退出）时
    withFileLock 的 finally 里 `rm(lockPath)` 没机会执行，就留下这种残缺锁。

    清理判据（宁可漏过，绝不错杀）：
      · 记录能解析出 pid 且该 pid 仍存活            -> 保留（真锁，动了就会破坏互斥）
      · 记录能解析出 pid 但 pid 已不存在            -> 删除（库本身也会接管，这里提前清）
      · 记录无法解析（空 / 非数字 / pid 越界）      -> 只有 mtime 超过 $MinMalformedAgeSec
                                                      才删（无法证明持有者已死，用时间兜底）
      · <lockPath>.takeover-<hash> 认领文件         -> 同样按 mtime 兜底清理

  ── 为什么用时间兜底而不是直接删
    writeFile 以 wx 标志创建锁文件后立刻写入 pid，中间有一个极短窗口是"文件已存在、
    内容尚未写全"。若在那一刻就判定为残缺锁并删除，会破坏正在生效的互斥。
    真锁的创建与写入在同一毫秒级调用内完成，$MinMalformedAgeSec=60 秒远大于该窗口。
    同理，脚本可能在另一个 DSH 实例仍在运行时被调用（自检链），时间兜底避免误伤。

  -Silent：无残骸时零输出；始终返回 [pscustomobject]@{ FixedItems = @(...) }。
#>
[CmdletBinding()]
param(
    [switch]$Silent,
    [string]$DshHome = (Join-Path $env:USERPROFILE '.dsh'),
    [int]$MinGateAgeSec = 30,
    [int]$MinMalformedAgeSec = 60
)

$fixed = New-Object System.Collections.Generic.List[string]
$now = Get-Date

# 距上次写入的秒数；取不到 mtime 时返回一个很大的值（保守：允许清理）
function Get-AgeSec {
    param($File)
    try { return ($now - $File.LastWriteTime).TotalSeconds } catch { return [double]::MaxValue }
}

if (Test-Path -LiteralPath $DshHome) {
    # ── 1) 残留的 acquire 门文件（排除 node_modules；yarn.lock 等不匹配此前缀）
    Get-ChildItem -LiteralPath $DshHome -Recurse -File -Force -Filter '*.lock.acquire' -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '\\node_modules\\' -and (Get-AgeSec $_) -gt $MinGateAgeSec } |
        ForEach-Object {
            try {
                Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop
                $fixed.Add(('残留门文件 ' + $_.FullName))
            } catch {}
        }

    # ── 2) 逐文件分类处理所有 .lock（单次遍历，避免一条规则把另一条规则的文件误删）
    Get-ChildItem -LiteralPath $DshHome -Recurse -File -Force -Filter '*.lock' -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '\\node_modules\\' } |
        ForEach-Object {
            $lockFile = $_
            $raw = $null
            try { $raw = Get-Content -LiteralPath $lockFile.FullName -Raw -ErrorAction Stop } catch { }

            $handled = $false

            # 2a) config-lock.js 风格：严格两键 pid/host + 本机 + 属主 pid 已死
            if (-not $handled -and -not [string]::IsNullOrWhiteSpace($raw)) {
                try {
                    $obj = $raw | ConvertFrom-Json -ErrorAction Stop
                    $propNames = @($obj.PSObject.Properties | ForEach-Object { $_.Name })
                    if ($propNames.Count -eq 2 -and $propNames -contains 'pid' -and $propNames -contains 'host') {
                        $handled = $true
                        $ownerPid = 0
                        if ([int64]::TryParse([string]$obj.pid, [ref]$ownerPid) -and $ownerPid -gt 0 -and
                            [string]$obj.host -eq $env:COMPUTERNAME -and
                            $null -eq (Get-Process -Id $ownerPid -ErrorAction SilentlyContinue)) {
                            try {
                                Remove-Item -LiteralPath $lockFile.FullName -Force -ErrorAction Stop
                                $fixed.Add(('config-lock 死锁(pid={0}) {1}' -f $ownerPid, $lockFile.FullName))
                            } catch {}
                        }
                    }
                } catch { }
            }

            # 2b) atomic-write 风格：纯 <pid> 文本
            if (-not $handled) {
                $text = if ($null -eq $raw) { '' } else { $raw.Trim() }
                if ($text -match '^\d+$') {
                    $handled = $true
                    $ownerPid = 0
                    $parsed = [int64]::TryParse($text, [ref]$ownerPid)
                    if ($parsed -and $ownerPid -gt 0 -and $ownerPid -le 2147483647) {
                        # 格式合法：只有确认持有者已死才删；pid 存活一律保留
                        if ($null -eq (Get-Process -Id $ownerPid -ErrorAction SilentlyContinue)) {
                            try {
                                Remove-Item -LiteralPath $lockFile.FullName -Force -ErrorAction Stop
                                $fixed.Add(('atomic-write 死锁(pid={0}) {1}' -f $ownerPid, $lockFile.FullName))
                            } catch {}
                        }
                    } else {
                        # pid 越界（0 或 > int32 上限）：holderExited 恒 false，属残缺锁
                        if ((Get-AgeSec $lockFile) -gt $MinMalformedAgeSec) {
                            try {
                                Remove-Item -LiteralPath $lockFile.FullName -Force -ErrorAction Stop
                                $fixed.Add(('atomic-write 残缺锁(pid 越界 {0}) {1}' -f $text, $lockFile.FullName))
                            } catch {}
                        }
                    }
                } else {
                    # 空内容 / 非数字：无法证明持有者已死，用时间兜底
                    if ((Get-AgeSec $lockFile) -gt $MinMalformedAgeSec) {
                        $kind = if ([string]::IsNullOrWhiteSpace($text)) { '空' } else { '非数字' }
                        try {
                            Remove-Item -LiteralPath $lockFile.FullName -Force -ErrorAction Stop
                            $fixed.Add(('atomic-write 残缺锁({0}内容) {1}' -f $kind, $lockFile.FullName))
                        } catch {}
                    }
                }
            }
        }

    # ── 3) atomic-write 的认领文件 <lockPath>.takeover-<hash>：只存 pid，无回收逻辑
    Get-ChildItem -LiteralPath $DshHome -Recurse -File -Force -Filter '*.lock.takeover-*' -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '\\node_modules\\' -and (Get-AgeSec $_) -gt $MinMalformedAgeSec } |
        ForEach-Object {
            try {
                Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop
                $fixed.Add(('atomic-write 残留认领文件 ' + $_.FullName))
            } catch {}
        }
}

if ($fixed.Count -gt 0) {
    Write-Host ("[stale-locks] 清理 {0} 个锁残骸" -f $fixed.Count) -ForegroundColor Yellow
    foreach ($item in ($fixed | Select-Object -First 10)) { Write-Host ("         · {0}" -f $item) -ForegroundColor Yellow }
    if ($fixed.Count -gt 10) { Write-Host ("         ... {0} more omitted" -f ($fixed.Count - 10)) -ForegroundColor DarkGray }
} elseif (-not $Silent) {
    Write-Host '[stale-locks] 未发现锁残骸'
}

[pscustomobject]@{ FixedItems = @($fixed) }
