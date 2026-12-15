# 修复 DSH composer 领衔占位（claim token）拆分后尾节点继承高亮样式导致的死循环
# 故障：/doc-review 占位后失焦再输入，Lexical 归一化循环超过 99 次抛 error #14，编辑器停摆，
#       此后键入的字符只进 DOM 不进编辑器状态（显示为占位色、退格删不掉），刷新页面才恢复。
# 修复：splitText 后把尾部节点的 TOKEN_STYLE 清掉，避免相邻同样式纯文本节点被归一化合并回去，
#       从而打断「拆分 → 合并 → 再拆分」的无限循环。
# 用法：pwsh -File <DSH_ROOT>\patch-claim-split-tail-style.ps1 [-Silent] [-DshRoot <工作区根>]
# 幂等：已修复则零改动；找不到锚点（宿主升级/结构变更）时返回 Failed 且不修改文件。
# 可移植性：目标路径由 -DshRoot 决定；不传时以本脚本所在目录（= 工作区根）为默认，
#            整个文件夹搬到别的机器/别的路径也能打中，不必改脚本。

[CmdletBinding()]
param(
    [switch]$Silent,
    [string]$DshRoot = ''
)

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($DshRoot)) {
    # 本脚本就放在工作区根目录 <DSH_ROOT> 下，其所在目录即工作区根
    $DshRoot = $PSScriptRoot
}

$targetFile = Join-Path $DshRoot 'node_modules\@deepseek-ai\dsh-client-ui-conversation\lib\client.js'
$originalLine = 'const [tokenNode] = node.splitText(token.length);'
$patchedLine = 'const [tokenNode, tailNode] = node.splitText(token.length); if (tailNode !== void 0 && tailNode.getStyle() === TOKEN_STYLE) tailNode.setStyle("");'
$marker = 'tailNode'
$label = 'claim 拆分尾部 TOKEN_STYLE 已清除（打断归一化合并死循环）'

function Write-Status {
    param([string]$Message)

    if (-not $Silent) {
        Write-Host $Message
    }
}

function New-Result {
    param(
        [string]$Status,
        [string]$Message,
        [string[]]$FixedItems = @(),
        [bool]$Failed = $false,
        [int]$AnchorHits = 0
    )

    return [pscustomobject]@{
        Status       = $Status
        Message      = $Message
        File         = $targetFile
        FixedItems   = $FixedItems
        Failed       = $Failed
        AnchorName   = $originalLine
        AnchorHits   = $AnchorHits
    }
}

if (-not (Test-Path -LiteralPath $targetFile)) {
    $result = New-Result -Status 'Missing' -Message "目标文件不存在：$targetFile" -Failed $true -AnchorHits 0
    Write-Status $result.Message
    return $result
}

$content = Get-Content -LiteralPath $targetFile -Raw -Encoding utf8

if ($content.Contains($marker)) {
    $result = New-Result -Status 'AlreadyPatched' -Message 'claim 拆分尾部样式修复已存在，无需改动'
    Write-Status $result.Message
    return $result
}

$anchorHits = ([regex]::Matches($content, [regex]::Escape($originalLine))).Count
if ($anchorHits -ne 1) {
    $result = New-Result -Status 'Missing' -Message "锚点命中 $anchorHits 次（应为 1 次），宿主结构可能已变，文件未修改" -Failed $true -AnchorHits $anchorHits
    Write-Status $result.Message
    return $result
}

$backupFile = "$targetFile.bak-claimfix"
if (-not (Test-Path -LiteralPath $backupFile)) {
    Copy-Item -LiteralPath $targetFile -Destination $backupFile -Force
}

$updated = $content.Replace($originalLine, $patchedLine)
if ($updated -eq $content) {
    $result = New-Result -Status 'Failed' -Message '替换未生效' -Failed $true -AnchorHits $anchorHits
    Write-Status $result.Message
    return $result
}

Set-Content -LiteralPath $targetFile -Value $updated -Encoding utf8 -NoNewline

$verify = Get-Content -LiteralPath $targetFile -Raw -Encoding utf8
if ($verify.Contains($patchedLine)) {
    $result = New-Result -Status 'Patched' -Message '已写入 claim 拆分尾部样式修复' -FixedItems @($label) -AnchorHits 1
} else {
    $result = New-Result -Status 'Failed' -Message '写入后校验失败' -Failed $true -AnchorHits 1
}

Write-Status $result.Message
return $result
