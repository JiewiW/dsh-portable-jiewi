<#
    DSH-fix-silent-blocked.ps1

    启动前自检：保证「turn 静默中断」修复的内核改动始终在位。

    背景（2026-10-17 根治报告：docs\DSH静默中断根治报告-20261017.md）：
      内核 dsh-agent-loop 在 agent/pre-step 返回 reject 时，旧代码把
      turnEnds 直接写成 { kind: "blocked" }，把插件给出的 reason/code 全部
      丢弃；前端也没有 blocked 的渲染分支。结果是模型正在连续查代码、
      话说到一半直接消失，用户完全看不到原因。

      修复由两部分组成：
        1) governor 侧软停 + 新颖目标豁免（源码在 <DSH_ROOT>\dsh-step-governor，
           profile 里是 junction，不随 pnpm 升级被覆盖）；
        2) 内核补丁 p6-blocked-reason（tools\patch-agent-loop.mjs 的补丁块）：
           turn/end 保留 reason/code/detail，并补发 agent/turn-blocked 事件。

      第 2 部分是 node_modules 源码级补丁，pnpm install / 升级会整包覆盖，
      所以每次启动都必须重打——这正是本脚本存在的理由。

    用法：
      powershell -File DSH-fix-silent-blocked.ps1          # 人类可读输出
      powershell -File DSH-fix-silent-blocked.ps1 -Silent  # 只返回结果对象

    返回对象字段（-Silent 时）：
      FixedItems  string[]  本次新打补丁的内核文件
      Failed      bool      是否失败（补丁器失败 / 标记缺失 / governor 缺软停）
      Detail      string    失败摘要
      MarkerCount int       含 p6-blocked-reason 标记的内核文件数
      TotalFiles  int       扫描到的内核 agent-loop 文件数
      GovernorOk  bool      governor 是否含软停实现

    退出码：0 成功（或本来就在位），1 失败。
#>
[CmdletBinding()]
param(
    [switch]$Silent,
    [string]$DshRoot = ''
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($DshRoot)) { $DshRoot = $PSScriptRoot }

# 补丁标记（必须与 tools\patch-agent-loop.mjs 中 p6-blocked-reason 的块标记一致）。
$PATCH_MARKER = '/* @local-patch p6-blocked-reason */'
# 补丁块新增的事件名，用于二次确认补丁内容完整而不只是标记在。
$EVENT_MARKER = 'agent/turn-blocked'

function Get-AgentLoopFiles {
    <#
        扫描所有可能被 3080 解析到的 agent-loop 副本。
        同时覆盖工作区 node_modules 与 profile 的 node_modules。
    #>
    param([string]$Root)

    $found = New-Object System.Collections.Generic.List[string]
    $searchRoots = @(
        (Join-Path $Root 'node_modules\.pnpm'),
        (Join-Path $env:USERPROFILE '.dsh\profiles\web\node_modules\.pnpm')
    )
    foreach ($searchRoot in $searchRoots) {
        if (-not (Test-Path -LiteralPath $searchRoot)) { continue }
        $packages = Get-ChildItem -LiteralPath $searchRoot -Directory -Filter '@deepseek-ai+dsh-*' -ErrorAction SilentlyContinue
        foreach ($package in $packages) {
            $candidate = Join-Path $package.FullName 'node_modules\@deepseek-ai\dsh-agent-loop\lib\index.js'
            if (Test-Path -LiteralPath $candidate) {
                if (-not $found.Contains($candidate)) { [void]$found.Add($candidate) }
            }
        }
    }
    return $found
}

function Get-GovernorFiles {
    <#
        扫描所有可能被 web profile 解析到的 governor 副本。
        覆盖工作区根目录（历史遗留路径）与 web profile 的 junction 链接。
    #>
    param([string]$Root)

    $candidates = @(
        (Join-Path $Root 'dsh-step-governor\lib\index.js'),
        (Join-Path $env:USERPROFILE '.dsh\profiles\web\node_modules\dsh-step-governor\lib\index.js')
    )
    return @($candidates | Where-Object { Test-Path -LiteralPath $_ })
}

function Test-GovernorSoftStop {
    <#
        governor 是 junction 源码，不随包管理器覆盖；这里只做在位体检，
        缺失时报告，不自动改写（改业务逻辑应走代码评审，不是启动脚本）。
        返回 true 当且仅当至少找到一个 governor 副本含有全部软停标记。
    #>
    param([string]$Root)

    $governorFiles = Get-GovernorFiles -Root $Root
    if ($governorFiles.Count -eq 0) { return $false }
    foreach ($governorFile in $governorFiles) {
        $text = Get-Content -LiteralPath $governorFile -Raw -Encoding UTF8
        if ($text.Contains('SOFT_STOP_SOURCE') -and $text.Contains('softStopTurn') -and $text.Contains('novelTarget')) {
            return $true
        }
    }
    return $false
}

$fixedItems = New-Object System.Collections.Generic.List[string]
$detailLines = New-Object System.Collections.Generic.List[string]
$failed = $false

# ── 1) 重打内核补丁（幂等：已打过时补丁器输出 already patched） ──────────────
$patcher = Join-Path $DshRoot 'tools\patch-agent-loop.mjs'
if (-not (Test-Path -LiteralPath $patcher)) {
    $failed = $true
    [void]$detailLines.Add("未找到补丁器：$patcher")
} else {
    $previousPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $rawOutput = & node $patcher apply --yes 2>&1
        $patcherExit = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousPreference
    }
    $outputLines = @($rawOutput | ForEach-Object { $_.ToString() })
    $outputText = ($outputLines | Out-String)
    foreach ($line in $outputLines) {
        if ($line -match '^\s*\[[^\]]+\]\s*patched:\s*(.+?)\s*$') {
            [void]$fixedItems.Add($Matches[1].Trim())
        }
    }
    $summaryMatch = [regex]::Match($outputText, 'failures=(\d+)')
    if ($summaryMatch.Success -and [int]$summaryMatch.Groups[1].Value -gt 0) {
        $failed = $true
        [void]$detailLines.Add(($outputText -split "`n" | Where-Object { $_ -match 'fail|anchor|漂移' } | Select-Object -First 5) -join '; ')
    }
    if ($patcherExit -ne 0 -and $outputText -notmatch 'already patched') {
        $failed = $true
        [void]$detailLines.Add("补丁器退出码 $patcherExit")
    }
}

# ── 2) 逐文件核对补丁是否真的在位（只看标记不够，还要看事件名） ────────────
$agentLoopFiles = Get-AgentLoopFiles -Root $DshRoot
$markerCount = 0
$missingFiles = New-Object System.Collections.Generic.List[string]
foreach ($file in $agentLoopFiles) {
    $content = Get-Content -LiteralPath $file -Raw -Encoding UTF8
    if ($content.Contains($PATCH_MARKER) -and $content.Contains($EVENT_MARKER)) {
        $markerCount += 1
        continue
    }
    [void]$missingFiles.Add($file)
}
if ($agentLoopFiles.Count -eq 0) {
    $failed = $true
    [void]$detailLines.Add('未找到任何 dsh-agent-loop 的 lib/index.js')
}
if ($missingFiles.Count -gt 0) {
    $failed = $true
    [void]$detailLines.Add(("以下内核文件缺少 p6 补丁：" + (($missingFiles | Select-Object -First 3) -join ' | ')))
}

# ── 3) governor 软停实现体检 ────────────────────────────────────────────────
$governorOk = Test-GovernorSoftStop -Root $DshRoot
if (-not $governorOk) {
    $failed = $true
    [void]$detailLines.Add('governor 缺少软停/新颖目标豁免实现（<DSH_ROOT>\dsh-step-governor\lib\index.js）')
}

$result = [pscustomobject]@{
    FixedItems  = @($fixedItems)
    Failed      = $failed
    Detail      = ($detailLines -join "`n")
    MarkerCount = $markerCount
    TotalFiles  = $agentLoopFiles.Count
    GovernorOk  = $governorOk
}

if (-not $Silent) {
    if ($fixedItems.Count -gt 0) {
        Write-Host ("[已修] turn 阻断原因保留：{0} 个内核文件" -f $fixedItems.Count) -ForegroundColor Yellow
    }
    if ($failed) {
        Write-Host ("[失败] turn 阻断原因保留：{0}" -f $result.Detail) -ForegroundColor Red
    } else {
        Write-Host ("[ok] turn 阻断原因保留：{0}/{1} 个内核文件已打补丁，governor 软停{2}" -f `
            $markerCount, $agentLoopFiles.Count, $(if ($governorOk) { '在位' } else { '缺失' })) -ForegroundColor Green
    }
}

# -Silent：只输出结果对象，供 DSH.ps1 的自检循环消费。
$result

if ($failed) { exit 1 } else { exit 0 }
