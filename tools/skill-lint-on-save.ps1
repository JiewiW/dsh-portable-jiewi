#!/usr/bin/env pwsh
<#
.SYNOPSIS
    编辑器保存 SKILL.md 后触发 skill-lint 的一键入口（方案三 3.3「首选：工具后校验，不拦 turn」）。

.DESCRIPTION
    把「保存后跑 lint」从记忆负担降为一条命令。退出码与 skill-lint.mjs 对齐：
    0 = 通过；1 = 存在缺口（stdout 逐条 FAIL 行）；2 = 用法/读文件错误。

    两种接法：
      1) 手动：编辑器保存后手敲 `pwsh D:\dsh\tools\skill-lint-on-save.ps1 -Path <SKILL.md>`
      2) 脚本/hook：在编辑器「保存时运行外部命令」里填同一条命令；
         或用 -All 在提交前扫全量技能目录。

.PARAMETER Path
    单个 SKILL.md 的绝对路径。

.PARAMETER All
    扫描技能目录下所有 */SKILL.md 并逐个 lint；任一失败即整体非 0。

.PARAMETER SkillsDir
    技能目录，默认 <USERPROFILE>\.dsh\skills。

.PARAMETER Quiet
    只输出失败项与汇总行。

.EXAMPLE
    pwsh D:\dsh\tools\skill-lint-on-save.ps1 -Path <USERPROFILE>\.dsh\skills\powershell-scripting-standards\SKILL.md
#>
[CmdletBinding()]
param(
    [string]$Path,
    [switch]$All,
    [string]$SkillsDir = (Join-Path $env:USERPROFILE '.dsh\skills'),
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'

# skill-lint.mjs 与本脚本同目录，避免依赖 cwd。
$linterPath = Join-Path $PSScriptRoot 'skill-lint.mjs'

if (-not (Test-Path -LiteralPath $linterPath)) {
    [Console]::Error.WriteLine("skill-lint.mjs 不存在：$linterPath")
    exit 2
}

if (-not $All -and [string]::IsNullOrWhiteSpace($Path)) {
    [Console]::Error.WriteLine('用法：skill-lint-on-save.ps1 -Path <SKILL.md 绝对路径> | -All [-SkillsDir <目录>]')
    exit 2
}

# 待检文件清单：-All 时递归取所有 SKILL.md。
if ($All) {
    if (-not (Test-Path -LiteralPath $SkillsDir)) {
        [Console]::Error.WriteLine("技能目录不存在：$SkillsDir")
        exit 2
    }
    $targets = @(Get-ChildItem -LiteralPath $SkillsDir -Recurse -File -Filter 'SKILL.md' |
        Select-Object -ExpandProperty FullName)
} else {
    $targets = @((Resolve-Path -LiteralPath $Path -ErrorAction SilentlyContinue).Path)
    if ($targets.Count -eq 0 -or [string]::IsNullOrWhiteSpace($targets[0])) {
        [Console]::Error.WriteLine("目标文件不存在：$Path")
        exit 2
    }
}

$failed = 0
foreach ($target in $targets) {
    # 调用真实 linter：恰好 1 个位置参数，只认退出码。
    $output = & node $linterPath $target 2>&1
    $code = $LASTEXITCODE
    if ($code -eq 0) {
        if (-not $Quiet) { $output | ForEach-Object { Write-Output $_ } }
    } else {
        $failed++
        Write-Output "FAIL 文件：$target（退出码 $code）"
        $output | ForEach-Object { Write-Output "  $_" }
    }
}

if ($All) {
    Write-Output "扫描 $($targets.Count) 个 SKILL.md，未过检 $failed 个。"
}

exit $(if ($failed -gt 0) { 1 } else { 0 })