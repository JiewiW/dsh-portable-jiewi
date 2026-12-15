# DSH-fix-profile-local-plugin-junctions.ps1
# 用途：把 web profile 里「指向 <DSH_ROOT> 开发目录的本地插件」恢复成 junction。
#
# ── 为什么需要 ────────────────────────────────────────────────────────────
#   pnpm 每次在 profile 里执行 install/update/add，都可能把本地插件目录
#   （dsh-injection-tune 等）替换成实体副本 —— 实体会丢掉：
#     · 上游合并到开发目录的最新代码（如 injection-tune v0.6.1 的 tool-gate 修复）
#     · 尚未提交的本地 WIP（如 lib/inject-order.js 注入源排序）
#   DSH-fix-profile-shadowed-deps.ps1 只在「profile 副本是开发目录的严格子集」
#   时才替换成 junction；一旦分叉就报「已分叉，为安全不替换」并跳过。
#   本脚本无条件把指定插件指回开发目录（先备份实体副本），用于安装收尾。
#
# 用法：
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\DSH-fix-profile-local-plugin-junctions.ps1
#   powershell ... -Plugin dsh-injection-tune -Plugin dsh-cot-anchor
param(
  [string[]]$Plugin = @('dsh-injection-tune', 'dsh-cot-anchor'),
  [string]$ProfileRoot = "$env:USERPROFILE\.dsh\profiles",
  [string]$DshRoot = '',
  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($DshRoot)) { $DshRoot = $PSScriptRoot }
$utf8 = New-Object System.Text.UTF8Encoding $false
function Read-JsonUtf8([string]$p) {
  # PS 5.1 的 Get-Content -Raw 按 ANSI(GBK) 解码 UTF-8，会把中文读坏导致
  # ConvertFrom-Json 报「Invalid object passed in」。一律走 .NET 显式 UTF-8。
  return ([IO.File]::ReadAllText($p, [Text.Encoding]::UTF8) | ConvertFrom-Json)
}
function Write-Utf8([string]$p, [string]$s) { [IO.File]::WriteAllText($p, $s, $utf8) }

$results = @()
foreach ($profDir in Get-ChildItem -LiteralPath $ProfileRoot -Directory -ErrorAction SilentlyContinue) {
  $nm = Join-Path $profDir.FullName 'node_modules'
  if (-not (Test-Path -LiteralPath $nm)) { continue }

  foreach ($name in $Plugin) {
    $linkPath = Join-Path $nm $name
    if (-not (Test-Path -LiteralPath $linkPath)) { continue }

    # 开发源：优先 <DSH_ROOT>\<名>，其次按 package.json 的 name 反查
    $dev = Join-Path $DshRoot $name
    if (-not (Test-Path -LiteralPath (Join-Path $dev 'package.json'))) {
      $dev = (Get-ChildItem -LiteralPath $DshRoot -Directory -ErrorAction SilentlyContinue |
              Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'package.json') } |
              Where-Object { (Read-JsonUtf8 (Join-Path $_.FullName 'package.json')).name -eq $name } |
              Select-Object -First 1).FullName
    }
    if (-not $dev -or -not (Test-Path -LiteralPath (Join-Path $dev 'package.json'))) {
      $results += "$($profDir.Name)/$name：找不到开发目录，跳过"
      continue
    }

    $item = Get-Item -LiteralPath $linkPath -Force
    $isLink = $item.LinkType -eq 'Junction' -or $item.LinkType -eq 'SymbolicLink'
    if ($isLink) {
      $tgt = @($item.Target)[0]
      if ($tgt -and (Resolve-Path $tgt -ErrorAction SilentlyContinue) -and
          ((Resolve-Path $tgt).Path.TrimEnd('\') -ieq (Resolve-Path $dev).Path.TrimEnd('\'))) {
        $results += "$($profDir.Name)/$name：已是 junction → $dev（跳过）"
        continue
      }
    }

    if ($DryRun) {
      $results += "$($profDir.Name)/$name [DryRun]：将改回 junction → $dev"
      continue
    }

    # 备份实体副本（不删除任何内容），再建 junction
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $bkRoot = Join-Path (Join-Path (Join-Path $profDir.FullName '.dsh-shadowed-copies-backup') $name) "$name-$stamp"
    if (-not $isLink) {
      New-Item -ItemType Directory -Force -Path $bkRoot | Out-Null
      Move-Item -LiteralPath $linkPath -Destination (Join-Path $bkRoot 'copy') -Force
    } else {
      Remove-Item -LiteralPath $linkPath -Force
    }
    [void](New-Item -ItemType Junction -Path $linkPath -Target $dev)
    $ver = (Read-JsonUtf8 (Join-Path $linkPath 'package.json')).version
    $results += "$($profDir.Name)/$name：已改回 junction → $dev（v$ver；原副本备份于 $bkRoot）"
  }
}

$results | ForEach-Object { Write-Host "  · $_" }
if ($DryRun) { Write-Host '[DryRun] 未做任何实际改动。' }
return $results
