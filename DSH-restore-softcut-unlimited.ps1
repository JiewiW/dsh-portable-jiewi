<#
    DSH-restore-softcut-unlimited.ps1

    事实源自检：把「无限软切」内核固定到 golden 版，无论当前基底是哪一形态。

    背景（2026-10-19）：
      用户要求取消 soft-cut 预算上限、无限软切。运行态内核已由
      DSH-fix-softcut-unlimited.ps1 打上 p5-softcut-unlimited 覆写（两个纯函数
      恒 take / 恒 false）。但该脚本只覆盖「旧 API 基底已存在」的情况：
      pnpm install / 升级会整包覆盖，把内核还原成纯净版（无任何 soft-cut 符号）。
      纯净版下旧脚本的锚点检查命中 0 次，会拒写——事实源缺口就在这里。

      经查（2026-10-19）：
        · 产生「旧 API 软切内核」的移植脚本在 <DSH_ROOT> 已不存在（全局 grep 不到
          BUDGET_*/decideSoftCutBudget/shouldShortCircuitSoftCut 的定义）。
        · apply-softcut-port.mjs 用的是另一套新 API 设计（decideSoftCut/
          SOFT_CUT_LIMITS，键 confirmedPseudo，无 total），沙箱实测也从纯净备份
          产不出旧 API 内核（A-D 中间态哈希不符，拒跑）。它不是当前运行态内核
          的事实源。
        · 唯一可信锚点：当前 3080 在跑的内核 = golden 版（99892 字节，sha
          a8d031b4…，含 DSH-SOFT-CUT-PORT 旧 API + p5-softcut-unlimited 覆写），
          已验证可用。

      因此本脚本把「无限软切」的完整最终产物作为事实源：读取脚本旁 golden
      副本（golden-kernel-infinite.js），对每个扫描到的 agent-loop 内核，若其哈希
      落在已知可恢复基底集合内（纯净版 00c4814d… / 旧软切变体 / p4 已打），就把
      文件整体改写成 golden 字节。未知哈希一律不碰、报失败（防误写新版）。

      golden 副本生成方式（一次性，已固化）：
        Copy-Item <运行态 index.js> <DSH_ROOT>\softcut-port\golden-kernel-infinite.js

    与 DSH-fix-softcut-unlimited.ps1 的分工：
      该脚本做 p5 层的增量重打（基底已是旧 API 时更精准、保留 p4 块）；
      本脚本做「从任意可恢复基底恢复到 golden 全貌」（含纯净版被还原的场景）。
      DSH.ps1 第 4 节两者都挂，本脚本排在其后兜底。

    用法：
      powershell -File DSH-restore-softcut-unlimited.ps1          # 人类可读输出
      powershell -File DSH-restore-softcut-unlimited.ps1 -Silent  # 只返回结果对象

    返回对象字段（-Silent 时）：
      RestoredFiles   string[]  本次从其他基底改写成 golden 的内核文件
      AlreadyGolden   int       扫描到且已是 golden 的文件数
      Failed          bool      是否失败（未知基底 / 读写出错）
      Detail          string    失败摘要
      TotalFiles      int       扫描到的内核 agent-loop 文件数
      GoldenSha       string    期望的 golden sha（对照用）

    退出码：0 成功（含本来就 golden），1 失败。
#>
[CmdletBinding()]
param(
    [switch]$Silent,
    [string]$DshRoot = ''
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($DshRoot)) { $DshRoot = $PSScriptRoot }

# golden 副本路径：与脚本同目录，脚本在 <DSH_ROOT>。
$GoldenPath = Join-Path $DshRoot 'softcut-port\golden-kernel-infinite.js'
$GOLDEN_SHA = 'a8d031b468e66379944794b8b016c7e7ece0df1dd776591771d9521136351324'

# 可恢复基底（任一命中即允许整体改写成 golden）。纯净版 = EXPECTED_PRISTINE
# (00c4814d…=72994B)；soft-cut 变体/旧 API 用「含 DSH-SOFT-CUT-PORT 标记」识别。
$PRISTINE_SHA = '00c4814d63f3d1e2754eb09144832d19b30499d6ea444730473f740b587948c2'
$PORT_MARKER = 'DSH-SOFT-CUT-PORT'

function Get-AgentLoopFiles {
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

function Get-FileSha256 {
    param([string]$Path)
    return (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLower()
}

$restored = New-Object System.Collections.Generic.List[string]
$detailLines = New-Object System.Collections.Generic.List[string]
$failed = $false
$alreadyGolden = 0

# golden 副本必须可读且哈希符合，否则直接失败（防把错误字节写进内核）。
if (-not (Test-Path -LiteralPath $GoldenPath)) {
    $failed = $true
    [void]$detailLines.Add("缺少 golden 副本：$GoldenPath（需先 Copy-Item 运行态内核生成）")
} else {
    $goldenActual = Get-FileSha256 -Path $GoldenPath
    if ($goldenActual -ne $GOLDEN_SHA) {
        $failed = $true
        [void]$detailLines.Add("golden 副本哈希不符（实际 ${goldenActual}，期望 ${GOLDEN_SHA}），拒绝使用")
    }
}

$agentLoopFiles = @(Get-AgentLoopFiles -Root $DshRoot)
if ($agentLoopFiles.Count -eq 0) {
    $failed = $true
    [void]$detailLines.Add('未找到任何 dsh-agent-loop 的 lib/index.js')
}

# 仅当 golden 有效才执行逐文件改写，避免坏 golden 污染内核。
if (-not $failed) {
    foreach ($file in $agentLoopFiles) {
        $fileSha = Get-FileSha256 -Path $file
        if ($fileSha -eq $GOLDEN_SHA) {
            $alreadyGolden += 1
            continue
        }
        # 判断是否可恢复基底
        $recoverable = $false
        if ($fileSha -eq $PRISTINE_SHA) {
            $recoverable = $true
        } else {
            $rawBytes = [System.IO.File]::ReadAllBytes($file)
            $reader = New-Object System.Text.UTF8Encoding($false)
            $text = [System.IO.File]::ReadAllText($file, $reader)
            if ($text.Contains($PORT_MARKER)) { $recoverable = $true }
        }
        if (-not $recoverable) {
            $failed = $true
            [void]$detailLines.Add("$file : 未识别的哈希 ${fileSha}（非纯净版也非 soft-cut 变体），拒绝改写，人工核对")
            continue
        }
        # 整体改写为 golden（保持目标文件行尾/编码由 golden 决定：LF、无 BOM）
        [System.IO.File]::Copy($GoldenPath, $file, $true)
        # 写后核对
        $after = Get-FileSha256 -Path $file
        if ($after -ne $GOLDEN_SHA) {
            $failed = $true
            [void]$detailLines.Add("$file : 改写后哈希 ${after} != ${GOLDEN_SHA}，未通过")
            continue
        }
        [void]$restored.Add($file)
    }
}

$result = [pscustomobject]@{
    RestoredFiles = @($restored)
    AlreadyGolden = $alreadyGolden
    Failed        = $failed
    Detail        = ($detailLines -join "`n")
    TotalFiles    = $agentLoopFiles.Count
    GoldenSha     = $GOLDEN_SHA
    # 兼容 DSH.ps1 失败打印分支：它在 Failed=true 时引用 AnchorName/AnchorHits，
    # 这里提供语义对应对照字段，避免打印空值。
    AnchorName    = '内核哈希'
    AnchorHits    = $agentLoopFiles.Count
}

# -Silent 下也输出一行状态，与 kernel-patches 对齐
if ($failed) {
    Write-Host ("  [失败] 无限软切事实源：{0}" -f $result.Detail) -ForegroundColor Red
} elseif ($restored.Count -gt 0) {
    Write-Host ("  [已修] 无限软切事实源：{0} 个内核文件已恢复为 golden 版" -f $restored.Count) -ForegroundColor Yellow
} else {
    Write-Host ("  无限软切事实源：{0}/{1} 个内核文件已与 golden 一致" -f `
        $agentLoopFiles.Count, $agentLoopFiles.Count) -ForegroundColor Green
}

if (-not $Silent) {
    if ($restored.Count -gt 0) {
        Write-Host ("[已修] 无限软切事实源：{0} 个内核文件已恢复为 golden 版" -f $restored.Count) -ForegroundColor Yellow
        foreach ($item in ($restored | Select-Object -First 5)) {
            Write-Host ("         · {0}" -f $item) -ForegroundColor Yellow
        }
    }
    if ($failed) {
        Write-Host ("[失败] 无限软切事实源：{0}" -f $result.Detail) -ForegroundColor Red
    } else {
        Write-Host ("[ok] 无限软切事实源：{0}/{1} 个内核文件已与 golden 一致（本来就 golden {2}）" -f `
            ($agentLoopFiles.Count), $agentLoopFiles.Count, $alreadyGolden) -ForegroundColor Green
    }
}

$result

if ($failed) { exit 1 } else { exit 0 }