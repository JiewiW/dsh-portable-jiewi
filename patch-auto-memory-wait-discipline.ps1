# 把"等待纪律"一行挂进 dsh-auto-memory 的每轮铭文位（幂等，可重复执行）
#
# 背景：auto-memory 的 snapshotInscription 常量位于动态快照倒数第二段，
#       每轮注入且 recency 最高，是"必须让模型每轮都知道"的最强通道。
# 风险：该常量写在第三方插件 lib/index.js 内，插件升级会被覆盖 —— 故本脚本
#       设计为幂等，升级后重跑一次即可恢复。
# 用法：pwsh -File <仓库根>\patch-auto-memory-wait-discipline.ps1

$ErrorActionPreference = 'Stop'

$targetFile = Join-Path $env:USERPROFILE '.dsh\profiles\web\node_modules\@a9i5k4\dsh-auto-memory\lib\index.js'
$backupFile = "$targetFile.bak-wait-discipline"

$anchorLine = "  snapshotInscription: '[铭文 · 每轮提醒 {date}]\n'"
$injectLine = "    + '⓪ **等待纪律（最高优先，高于一切）**：任何等待单次 ≤10 秒且必须轮询查「增长型标量」（文件/日志/字节数是否增加）；「进程还在」不算进展；连续 2 轮零增长即判僵死，立刻中断换办法；禁止 timeout_ms≥60000 的阻塞式等待、禁止 Start-Sleep 长延时。详见 ~/.dsh/AGENTS.md 第 0 节。\n'"

if (-not (Test-Path $targetFile)) {
    Write-Error "目标文件不存在：$targetFile"
}

$content = Get-Content $targetFile -Raw

if ($content -match '等待纪律（最高优先') {
    Write-Output 'ALREADY_PATCHED: 已包含等待纪律铭文，无需重复注入'
    exit 0
}

if ($content -notmatch [regex]::Escape($anchorLine)) {
    Write-Error "锚点行未找到，插件结构可能已变化，需人工核对：$anchorLine"
}

if (-not (Test-Path $backupFile)) {
    Copy-Item $targetFile $backupFile -Force
    Write-Output "备份已建立：$backupFile"
}

$newContent = $content -replace [regex]::Escape($anchorLine), ($anchorLine + "`r`n" + $injectLine)

Set-Content -Path $targetFile -Value $newContent -NoNewline -Encoding utf8

Write-Output 'PATCHED: 已注入等待纪律铭文'

# 语法校验：必须 node --check 退出码 0
& node --check $targetFile
if ($LASTEXITCODE -ne 0) {
    Write-Error "node --check 失败，回滚"
    Copy-Item $backupFile $targetFile -Force
    exit 1
}
Write-Output 'VERIFIED: node --check 退出码 0'
