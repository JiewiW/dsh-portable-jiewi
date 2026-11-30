<#
    DSH-fix-softcut-unlimited.ps1

    启动前自检：保证「无限软切」改造的内核改动始终在位。

    背景（2026-10-18，用户需求：不想要 soft-cut 预算上限，要无限软切）：
      内核 dsh-agent-loop 的 soft-cut 机构（DSH-SOFT-CUT-PORT，从 0.1.5-rc.2 移植）
      按 cutClass 分类设预算：heuristic 类每 turn 上限 6 次
      （BUDGET_HEURISTIC，index.js:25）。heuristic 类额度耗尽时
      decideSoftCutBudget 返回 "ignore"，调用点升级为
      phase.abortTurn = { reason: "soft-cut-budget-exhausted" }，
      在步边界终止整个 turn（见 p4-soft-cut-ignore-upgrade 补丁块）。
      用户明确要求取消该上限，永不因 soft-cut 预算耗尽而 abort-turn。

      改造由内核两处纯函数修改组成（标记 p5-softcut-unlimited）：
        1) decideSoftCutBudget 恒返回 "take"——heuristic 类不再有可耗尽上限，
           "ignore"/abort-turn 分支自此不可达；
        2) shouldShortCircuitSoftCut 恒返回 false——禁用 total 总闸
           （BUDGET_TOTAL=29 时不再短路跳过插件询问）。
       计数器（budgetState）仍照常累加，仅作观测，不再触发终止。

     本脚本是 node_modules 源码级补丁，pnpm install / 升级会整包覆盖，
     所以每次启动都必须重打——这正是本脚本存在的理由。
     另注意：与 tools\patch-agent-loop.mjs / apply-softcut-port.mjs 的
     p4 补丁块共存，本脚本不改动 p4 块，只在函数体内叠加 p5 块。

    用法：
      powershell -File DSH-fix-softcut-unlimited.ps1          # 人类可读输出
      powershell -File DSH-fix-softcut-unlimited.ps1 -Silent  # 只返回结果对象

    返回对象字段（-Silent 时）：
      FixedItems      string[]  本次新打 p5 补丁的内核文件
      Failed          bool      是否失败（锚点失配 / 读写出错）
      Detail          string    失败摘要
      MarkerCount     int       含 p5-softcut-unlimited 标记的内核文件数
      AlreadyPatched  int       本就在位（未改动）的文件数
      TotalFiles      int       扫描到的内核 agent-loop 文件数
      AnchorHits      int       最近一次替换的锚点命中次数（供 DSH.ps1 打印）

    退出码：0 成功（或本来就在位），1 失败。
#>
[CmdletBinding()]
param(
    [switch]$Silent,
    [string]$DshRoot = ''
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($DshRoot)) { $DshRoot = $PSScriptRoot }

# 补丁标记（本脚本专属，与 apply-softcut-port.mjs 的 p4 标记并行）。
$PATCH_MARKER = '/* @local-patch p5-softcut-unlimited */'
# 内容二次确认锚点：两处函数体必须都呈现新形态，标记在而内容不对视为未打。
$RETURN_FALSE = 'return false;'
$RETURN_TAKE = 'return "take";'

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

# ── 替换模板（与内核当前文本逐字节对齐） ──────────────────────────────────
# 函数体一律 tab 缩进（源文件用 tab）。
# shouldShortCircuitSoftCut：上游原版即 `return state.total >= BUDGET_TOTAL;`
$GATE_OLD = @(
    'function shouldShortCircuitSoftCut(state) {',
    "`treturn state.total >= BUDGET_TOTAL;",
    '}'
) -join "`n"

$GATE_NEW = @(
    'function shouldShortCircuitSoftCut(state) {',
    "`t/* @local-patch p5-softcut-unlimited */",
    "`t// P5 无限软切（2026-10-18）：禁用总闸——total 达 BUDGET_TOTAL 也不再短路。",
    "`t// 计数器照常累加供观测；配合 decideSoftCutBudget 恒 take，",
    "`t// `"ignore`"→abort-turn 分支自此不可达。需要恢复预算制时删除本块、还原 p4 补丁即可。",
    "`treturn false;",
    "`t/* @local-patch-end */",
    '}'
) -join "`n"

# decideSoftCutBudget：兼容两个旧形态——P4 已打版与上游原版（未打 p4）。
$BUDGET_OLD_P4 = @(
    'function decideSoftCutBudget(state, cutClass) {',
    "`tconst key = softCutBudgetKey(cutClass);",
    "`t/* @local-patch p4-budget-policy */",
    "`t// P4 预算策略（2026-10-09）：confirmed-repeat（字节级确证）与 pseudoTool 高置信",
    "`t// 命中不计入可耗尽预算——恒 `"take`"，计数器仍照常累加供观测；仅 heuristic",
    "`t// 保留类上限（>= BUDGET_HEURISTIC → `"ignore`"，由调用点升级为 abort-turn）。",
    "`tif (key !== `"heuristic`") return `"take`";",
    "`t/* @local-patch-end */",
    "`treturn state[key] >= BUDGET_HEURISTIC ? `"ignore`" : `"take`";",
    '}'
) -join "`n"

$BUDGET_OLD_PRISTINE = @(
    'function decideSoftCutBudget(state, cutClass) {',
    "`tconst key = softCutBudgetKey(cutClass);",
    "`tconst limit = key === `"confirmedRepeat`" ? BUDGET_CONFIRMED_REPEAT",
    "`t`t: key === `"pseudoTool`" ? BUDGET_PSEUDO_TOOL : BUDGET_HEURISTIC;",
    "`treturn state[key] >= limit ? `"ignore`" : `"take`";",
    '}'
) -join "`n"

$BUDGET_NEW = @(
    'function decideSoftCutBudget(state, cutClass) {',
    "`t/* @local-patch p5-softcut-unlimited */",
    "`t// P5 无限软切（2026-10-18）：取消 heuristic 类预算上限，恒 `"take`"。",
    "`t// 计数器仍照常累加供观测；`"ignore`"→abort-turn 分支自此不可达。",
    "`t// 需要恢复预算制时删除本块、还原 p4-budget-policy 补丁即可。",
    "`treturn `"take`";",
    "`t/* @local-patch-end */",
    '}'
) -join "`n"

$fixedItems = New-Object System.Collections.Generic.List[string]
$detailLines = New-Object System.Collections.Generic.List[string]
$failed = $false
$alreadyPatched = 0
$lastAnchorHits = 0

# ── 逐文件：校验 → 重打（幂等） ───────────────────────────────────────────
$agentLoopFiles = Get-AgentLoopFiles -Root $DshRoot
if ($agentLoopFiles.Count -eq 0) {
    $failed = $true
    [void]$detailLines.Add('未找到任何 dsh-agent-loop 的 lib/index.js')
}

$markerCount = 0
foreach ($file in $agentLoopFiles) {
    # 读原文（保持字节级：UTF-8 解码，无 BOM 判定按首 3 字节）
    $rawBytes = [System.IO.File]::ReadAllBytes($file)
    $hasBom = $rawBytes.Length -ge 3 -and $rawBytes[0] -eq 0xEF -and $rawBytes[1] -eq 0xBB -and $rawBytes[2] -eq 0xBF
    $reader = New-Object System.Text.UTF8Encoding($false)
    $text = [System.IO.File]::ReadAllText($file, $reader)

    # 已打校验：标记 + 两处新形态都要在
    if ($text.Contains($PATCH_MARKER) -and $text.Contains($RETURN_FALSE) -and $text.Contains($RETURN_TAKE)) {
        $markerCount += 1
        $alreadyPatched += 1
        continue
    }

    # 未打：先校验两个旧锚点，命中次数必须恰为 1，否则拒绝写入
    $anchorMismatch = $false
    $counts = @(
        [pscustomobject]@{ Name = 'shouldShortCircuitSoftCut'; Text = $GATE_OLD; Hits = 0 },
        [pscustomobject]@{ Name = 'decideSoftCutBudget(P4)'; Text = $BUDGET_OLD_P4; Hits = 0 },
        [pscustomobject]@{ Name = 'decideSoftCutBudget(pristine)'; Text = $BUDGET_OLD_PRISTINE; Hits = 0 }
    )
    foreach ($entry in $counts) {
        $entry.Hits = ([regex]::Matches($text, [regex]::Escape($entry.Text))).Count
    }
    $gateCount = ($counts | Where-Object { $_.Name -eq 'shouldShortCircuitSoftCut' }).Hits
    $budgetCandidates = $counts | Where-Object { $_.Name -like 'decideSoftCutBudget*' }
    $budgetHit = $budgetCandidates | Where-Object { $_.Hits -eq 1 } | Select-Object -First 1
    $budgetTotalHits = ($budgetCandidates | Measure-Object -Property Hits -Sum).Sum

    $lastAnchorHits = $gateCount
    if ($gateCount -ne 1) {
        $anchorMismatch = $true
        [void]$detailLines.Add("$file : shouldShortCircuitSoftCut 锚点命中 $gateCount 次（应为 1）")
    }
    if ($null -eq $budgetHit -or $budgetTotalHits -ne 1) {
        $anchorMismatch = $true
        [void]$detailLines.Add("$file : decideSoftCutBudget 锚点命中 $budgetTotalHits 次（应为 1，P4 版或原版任一）")
    }
    if ($anchorMismatch) {
        $failed = $true
        [void]$detailLines.Add('  → 上游结构可能已变，文件未修改。')
        continue
    }

    # 精确替换（P4 版优先，其次原版；总命中已保证恰 1）
    $newText = $text.Replace($GATE_OLD, $GATE_NEW)
    if ($BUDGET_OLD_P4 -ne $BUDGET_OLD_PRISTINE) {
        if ($text.Contains($BUDGET_OLD_P4)) {
            $newText = $newText.Replace($BUDGET_OLD_P4, $BUDGET_NEW)
        } else {
            $newText = $newText.Replace($BUDGET_OLD_PRISTINE, $BUDGET_NEW)
        }
    }

    # 写回：保持原 BOM 状态
    $writer = New-Object System.Text.UTF8Encoding($hasBom)
    [System.IO.File]::WriteAllText($file, $newText, $writer)
    [void]$fixedItems.Add($file)

    # 写后二次确认：标记与新形态必须都在
    $verifyText = [System.IO.File]::ReadAllText($file, $reader)
    if (-not ($verifyText.Contains($PATCH_MARKER) -and $verifyText.Contains($RETURN_FALSE) -and $verifyText.Contains($RETURN_TAKE))) {
        $failed = $true
        [void]$detailLines.Add("$file : 写入后复检未通过（标记或新形态缺失）")
        continue
    }
    $markerCount += 1
}

$result = [pscustomobject]@{
    FixedItems     = @($fixedItems)
    Failed         = $failed
    Detail         = ($detailLines -join "`n")
    MarkerCount    = $markerCount
    AlreadyPatched = $alreadyPatched
    TotalFiles     = $agentLoopFiles.Count
    AnchorHits     = $lastAnchorHits
    AnchorName     = 'shouldShortCircuitSoftCut / decideSoftCutBudget'
}

# -Silent 下也输出一行状态，与 kernel-patches 对齐
if ($failed) {
    Write-Host ("  [失败] 无限软切：{0}" -f $result.Detail) -ForegroundColor Red
} elseif ($fixedItems.Count -gt 0) {
    Write-Host ("  [已修] 无限软切：{0} 个内核文件已打 p5 补丁" -f $fixedItems.Count) -ForegroundColor Yellow
} else {
    Write-Host ("  无限软切：{0}/{1} 个内核文件 p5 补丁在位" -f $markerCount, $agentLoopFiles.Count) -ForegroundColor Green
}

if (-not $Silent) {
    if ($fixedItems.Count -gt 0) {
        Write-Host ("[已修] 无限软切：{0} 个内核文件已打 p5 补丁" -f $fixedItems.Count) -ForegroundColor Yellow
        foreach ($item in ($fixedItems | Select-Object -First 5)) {
            Write-Host ("         · {0}" -f $item) -ForegroundColor Yellow
        }
    }
    if ($failed) {
        Write-Host ("[失败] 无限软切：{0}" -f $result.Detail) -ForegroundColor Red
    } else {
        Write-Host ("[ok] 无限软切：{0}/{1} 个内核文件 p5 补丁在位（本就在位 {2}）" -f `
            $markerCount, $agentLoopFiles.Count, $alreadyPatched) -ForegroundColor Green
    }
}

# -Silent：只输出结果对象，供 DSH.ps1 的自检循环消费。
$result

if ($failed) { exit 1 } else { exit 0 }
