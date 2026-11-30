<#
    DSH-fix-plugin-script-encoding.ps1

    启动前自检 ②：规范化 .ps1 的 UTF-8 BOM（缺了补、多了剥）。

    背景：powershell.exe 5.1 在读一个「无 BOM 的 .ps1」时，按系统 ANSI 代码页解码
    （本机 ACP = 936 / GBK），而不是 UTF-8。含中文的脚本会被解成乱码，轻则输出错乱，
    重则因为乱码里冒出引号/反斜杠而直接语法报错、插件起不来。
    补上 3 字节 EF BB BF 后，5.1 才会按 UTF-8 读。
    反向故障：编辑工具异常保存会留下「双 BOM」（EF BB BF EF BB BF）。5.1 只剥首个
    BOM，第二个 U+FEFF 残存在 <#/param 之前，同样让整个脚本解析失败——2026-10-11
    启动链上 3 个 DSH-fix-*.ps1 同时双 BOM，自检静默全废就是这种。

    扫描范围：插件随包脚本（@deepseek-ai、profiles 下 dsh-*）之外，还包括
      · $DshRoot 自身（启动链上的 DSH-fix-*.ps1、tools\*.ps1，坏了影响更大）；
      · 桌面 DSH.ps1（双击入口，存在才扫）。

    判定规则（保守，宁可不修也不乱修）：
      · 形态正常（含中文=恰好 1 个 BOM；纯 ASCII=0 个）→ 跳过；
      · 无 BOM 的合法 UTF-8 中文脚本 → 只在开头插入 3 字节 BOM，一个字节都不动；
      · 多 BOM                   → 剥到恰好 1 个（纯 ASCII 则剥光）；
      · 字节不是合法 UTF-8        → 跳过（疑似 ANSI / GBK 源码，加 BOM 只会更糟）。

    与原脚本的一处刻意偏差（已实测确认）：
      原脚本还要求"补 BOM 后解析错误数确实减少"才落盘。该判据依赖运行时能取到
      系统 ANSI 编码——在 PowerShell 7 下 [Text.Encoding]::GetEncoding(936) 返回
      $null（CodePagesEncodingProvider 不可用），判据永远为假，脚本会静默变成空操作；
      而在 ACP=936 下实测，UTF-8 中文被误解为 GBK 极少改变解析错误计数
      （已扫描 U+4E00–U+4FFF，无一构成语法错误）。
      故此判据既不可靠也不解决问题，改为只保留上面三条硬门槛（严格 UTF-8 + 非 ASCII），
      语义更准确且可预期。

    输出：-Silent 时只返回结果对象、零打印；否则打印人读报告。
      返回对象字段：
        FixedItems      string[]  BOM 被规范化（补/剥）的文件
        Checked         int       实际检查的 .ps1 数量
        Skipped         string[]  判定为不该修、已跳过的文件及原因
        NoChangeNeeded  int       形态正常、无需处理的数量
#>
[CmdletBinding()]
param(
    [switch]$Silent,
    [switch]$DryRun,
    [string]$DshRoot      = '',
    [string]$ProfilesRoot = '',
    [switch]$IncludeProfilePlugins   = $true
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($DshRoot)) { $DshRoot = $PSScriptRoot }

if ([string]::IsNullOrWhiteSpace($ProfilesRoot)) {
    $ProfilesRoot = Join-Path $env:USERPROFILE '.dsh\profiles'
}

$bomBytes   = [byte[]](0xEF, 0xBB, 0xBF)
$utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)   # throwOnInvalidBytes = true

# 规范化单个脚本的 BOM。返回：
#   $null                                    形态正常，未改动
#   @{ Action='fixed';   Message=... }       已补/剥 BOM
#   @{ Action='skipped'; Message=... }       读取/UTF-8 校验/写入异常，未改动
function Repair-ScriptBom {
    param([string]$File)
    try {
        $bytes = [System.IO.File]::ReadAllBytes($File)
    }
    catch {
        return @{ Action = 'skipped'; Message = "$File（读取失败：$($_.Exception.Message)）" }
    }

    # 数清并剥光文件头连续的 BOM：编辑器异常保存会留下 0 个或 2+ 个，两者在 5.1 下都炸
    $lead = 0; $pos = 0
    while (($pos + 2) -lt $bytes.Length -and
           $bytes[$pos] -eq 0xEF -and $bytes[$pos + 1] -eq 0xBB -and $bytes[$pos + 2] -eq 0xBF) {
        $lead++; $pos += 3
    }
    if ($pos -gt 0) { $body = $bytes[$pos..($bytes.Length - 1)] } else { $body = $bytes }

    $hasNonAscii = $false
    foreach ($b in $body) { if ($b -gt 0x7F) { $hasNonAscii = $true; break } }

    if ($hasNonAscii) {
        # 含中文等非 ASCII：目标恰好 1 个 BOM
        if ($lead -eq 1) { return $null }
        try { [void]$utf8Strict.GetString($body) }
        catch { return @{ Action = 'skipped'; Message = "$File（非法 UTF-8，疑似 ANSI/GBK，未改动）" } }

        if (-not $DryRun) {
            $out = New-Object byte[] ($body.Length + 3)
            [Array]::Copy($bomBytes, 0, $out, 0, 3)
            [Array]::Copy($body, 0, $out, 3, $body.Length)
            try { [System.IO.File]::WriteAllBytes($File, $out) }
            catch { return @{ Action = 'skipped'; Message = "$File（写入失败：$($_.Exception.Message)）" } }
        }
        if ($lead -eq 0) { return @{ Action = 'fixed'; Message = "$File（已补 UTF-8 BOM）" } }
        return @{ Action = 'fixed'; Message = "$File（检测到 $lead 个连续 BOM，已规范化为 1 个）" }
    }

    # 纯 ASCII：正常形态是 0 个 BOM；只有出现 2+ 个异常 BOM（第二个 U+FEFF 会致解析失败）才动手
    if ($lead -ge 2) {
        if (-not $DryRun) {
            try { [System.IO.File]::WriteAllBytes($File, $body) }
            catch { return @{ Action = 'skipped'; Message = "$File（写入失败：$($_.Exception.Message)）" } }
        }
        return @{ Action = 'fixed'; Message = "$File（纯文本但带 $lead 个 BOM，已剥除）" }
    }
    return $null
}

# 收集要检查的 .ps1。刻意不进嵌套 node_modules / .pnpm：
# 这里只关心"包自己发布的"脚本，那些才是被 powershell.exe 5.1 直接执行的部分。
function Get-ScriptFiles {
    param([string]$Root)
    $out = @()
    if (-not (Test-Path -LiteralPath $Root)) { return $out }
    Get-ChildItem -LiteralPath $Root -Recurse -Filter '*.ps1' -File -Force -ErrorAction SilentlyContinue |
        Where-Object {
            $rel = $_.FullName.Substring($Root.Length)
            ($rel -notmatch '\\node_modules\\') -and ($rel -notmatch '\\\.pnpm\\')
        } |
        ForEach-Object { $out += $_.FullName }
    return $out
}

# ------------------------------------------------------------------ main ---

$fixed    = @()
$skipped  = @()
$checked  = 0
$noChange = 0

# $DshRoot 自身排在最前：启动链上的 DSH-fix-*.ps1、tools\*.ps1 一旦 BOM 损坏，
# 表现为自检静默全废或启动器直接闪退，比插件脚本更致命。Get-ScriptFiles 已排除
# node_modules / .pnpm，整树递归是安全的。
$roots = @($DshRoot, (Join-Path $DshRoot 'node_modules\@deepseek-ai'))
if ($IncludeProfilePlugins -and (Test-Path -LiteralPath $ProfilesRoot)) {
    Get-ChildItem -LiteralPath $ProfilesRoot -Directory -Force -ErrorAction SilentlyContinue | ForEach-Object {
        $nm = Join-Path $_.FullName 'node_modules'
        if (-not (Test-Path -LiteralPath $nm)) { return }
        $roots += (Join-Path $nm '@deepseek-ai')
        # 本地插件目录（dsh-*）逐个加入；scope 目录（@scope）整体加入
        Get-ChildItem -LiteralPath $nm -Directory -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -like 'dsh-*' -or $_.Name -like '@*' } |
            ForEach-Object { $roots += $_.FullName }
    }
}

# 桌面双击入口：它在 $DshRoot 之外，坏了连本自检都跑不到；
# 只要它还能正常启动一次，这里就能把未来丢失/重复的 BOM 补回来。
$extraFiles = @()
$desktopLauncher = Join-Path $env:USERPROFILE 'Desktop\DSH.ps1'
if (Test-Path -LiteralPath $desktopLauncher) { $extraFiles += $desktopLauncher }

$allFiles = @()
foreach ($root in ($roots | Select-Object -Unique)) {
    $allFiles += Get-ScriptFiles -Root $root
}
$allFiles += $extraFiles

$seen = @{}
foreach ($file in $allFiles) {
    if ($seen.ContainsKey($file)) { continue }
    $seen[$file] = $true
    $checked++

    $r = Repair-ScriptBom -File $file
    if ($null -eq $r) { $noChange++; continue }
    if ($r.Action -eq 'fixed') { $fixed += $r.Message } else { $skipped += $r.Message }
}

$result = [pscustomobject]@{
    FixedItems     = @($fixed)
    Checked        = $checked
    Skipped        = @($skipped)
    NoChangeNeeded = $noChange
}

if (-not $Silent) {
    Write-Host ''
    Write-Host '[DSH-fix-plugin-script-encoding] .ps1 BOM 编码自检' -ForegroundColor Cyan
    Write-Host ("  已检查   : {0} 个 .ps1（其中 {1} 个形态正常）" -f $checked, $noChange)
    Write-Host ("  规范化   : {0}" -f $fixed.Count)
    $fixed | ForEach-Object { Write-Host ("    · {0}" -f $_) -ForegroundColor Yellow }
    Write-Host ("  跳过   : {0}" -f $skipped.Count) -ForegroundColor DarkGray
    $skipped | ForEach-Object { Write-Host ("    · {0}" -f $_) -ForegroundColor DarkGray }
    if ($DryRun) { Write-Host '  [DryRun] 未做任何实际改动。' -ForegroundColor Green }
}

return $result
