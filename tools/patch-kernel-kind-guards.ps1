<#
.SYNOPSIS
    .kind 安全守卫补丁的 Windows 入口（薄包装）。

.DESCRIPTION
    真正的补丁逻辑只有一份：tools/patch-kernel-kind-guards.mjs（跨平台 Node 实现）。
    本脚本此前是同一套锚点的 PowerShell 副本，结果两份实现各自漂移：.ps1 里的锚点
    停在 0.2.2-rc.5，0.3.0 内核上 Bug B 静默失配（只打 Log-Warn，不报错）。现在
    取消重复实现，Windows 也走 .mjs，锚点只维护一处。

    行为：
      · 枚举所有可能被宿主/插件解析到的 dsh-agent-loop 内核副本（pnpm 虚拟目录、
        hoisted 平铺、0.3.x 嵌套安装、各 profile），逐个 check → 未打则 apply；
      · 任一副本锚点漂移或写后语法校验失败 → 整个自检项判失败（Failed=$true，带明细）；
      · 幂等：已打过 marker 的副本直接跳过。

.NOTES
    DSH.ps1 自检链按 @{ File='tools/patch-kernel-kind-guards.ps1'; ... } 调用，
    需要返回 FixedItems / Failed / Detail 字段，故这里保持同样的返回契约。
#>
[CmdletBinding()]
param(
    [switch]$Silent,
    [string]$DshRoot = ''
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($DshRoot)) { $DshRoot = Split-Path -Parent $PSScriptRoot }

$tool = Join-Path $PSScriptRoot 'patch-kernel-kind-guards.mjs'
if (-not (Test-Path $tool)) {
    return [pscustomobject]@{
        Failed = $true
        Detail = "缺少补丁工具: $tool"
    }
}

function Write-Line([string]$Text, [string]$Color = 'Gray') {
    if (-not $Silent) { Write-Host $Text -ForegroundColor $Color }
}

# ---------------------------------------------------------------- 目标枚举 ---
# 与 .mjs 的 find_kernel_dirs 对齐：凡是宿主或插件可能解析到的副本都要覆盖。
function Get-KernelTargets {
    param([string]$Root)

    $targets = New-Object System.Collections.Generic.List[string]
    $flat = @(
        (Join-Path $Root 'node_modules\@deepseek-ai\dsh-agent-loop\lib\index.js'),
        (Join-Path $Root 'node_modules\@deepseek-ai\dsh\node_modules\@deepseek-ai\dsh-agent-loop\lib\index.js')
    )

    $virtualStores = New-Object System.Collections.Generic.List[string]
    $virtualStores.Add((Join-Path $Root 'node_modules\.pnpm'))
    $profilesDir = Join-Path $env:USERPROFILE '.dsh\profiles'
    if (Test-Path $profilesDir) {
        Get-ChildItem -Path $profilesDir -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            $virtualStores.Add((Join-Path $_.FullName 'node_modules\.pnpm'))
            $flat += (Join-Path $_.FullName 'node_modules\@deepseek-ai\dsh-agent-loop\lib\index.js')
            $flat += (Join-Path $_.FullName 'node_modules\@deepseek-ai\dsh\node_modules\@deepseek-ai\dsh-agent-loop\lib\index.js')
        }
    }

    foreach ($store in $virtualStores) {
        if (-not (Test-Path $store)) { continue }
        Get-ChildItem -Path $store -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -like '@deepseek-ai+dsh-agent-loop*' } |
            ForEach-Object {
                $candidate = Join-Path $_.FullName 'node_modules\@deepseek-ai\dsh-agent-loop\lib\index.js'
                if (Test-Path $candidate) { $targets.Add($candidate) }
            }
    }
    foreach ($candidate in $flat) {
        if (Test-Path $candidate) { $targets.Add($candidate) }
    }

    return ($targets | Sort-Object -Unique)
}

$targets = @(Get-KernelTargets -Root $DshRoot)
if ($targets.Count -eq 0) {
    Write-Line '  [skip] .kind 守卫：未找到 dsh-agent-loop 内核副本' 'DarkGray'
    return [pscustomobject]@{ FixedItems = @() }
}

# ---------------------------------------------------------------- 逐个打补丁 ---
$fixedItems = @()
$failures = @()

foreach ($target in $targets) {
    $checkOut = & node $tool check --target $target 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Line ("  [ok] .kind 守卫已在位: {0}" -f $target) 'DarkGray'
        continue
    }

    $applyOut = & node $tool apply --target $target --yes 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Line ("  [fixed] .kind 守卫: {0}" -f $target) 'Yellow'
        $fixedItems += $target
    } else {
        $failures += ("{0}: {1}" -f $target, (($applyOut | Out-String).Trim()))
        Write-Line ("  [fail] .kind 守卫打补丁失败: {0}" -f $target) 'Red'
    }
}

if ($failures.Count -gt 0) {
    return [pscustomobject]@{
        FixedItems = $fixedItems
        Failed     = $true
        Detail     = ($failures -join "`n")
    }
}

return [pscustomobject]@{ FixedItems = $fixedItems }
