<#
.SYNOPSIS
  Idempotent self-check: repair dsh-liangshen 0.4.21 lever so a committed
  preset switch updates the visible state even when the session projection
  lags. Verifies 3 LS-LEVER-STATE-FIX markers in lib/client.js and the bundled
  src; if any target is missing a marker (e.g. pnpm reinstall overwrote it),
  re-patches it from a golden copy kept under <DshRoot>\backup\liangshen-lever-golden.
  Paths are derived from $env:USERPROFILE / $PSScriptRoot so the self-check is
  portable; a missing golden copy is reported as a warning, not a hard failure.
#>
[CmdletBinding()]
param([switch]$Silent, [string]$DshRoot = '')

$ErrorActionPreference = 'Stop'
# $PSScriptRoot is empty in a param default under PS 5.1 + `powershell -File`.
if ([string]::IsNullOrWhiteSpace($DshRoot)) { $DshRoot = $PSScriptRoot }
$profileRoot = Join-Path $env:USERPROFILE '.dsh\profiles\web'
$lib  = Join-Path $profileRoot 'node_modules\@linxin666\dsh-liangshen\lib\client.js'
$src  = Join-Path $profileRoot 'node_modules\@linxin666\dsh-liangshen\src\client\lever-controller.ts'
$gLib = Join-Path $DshRoot 'backup\liangshen-lever-golden\client.js'
$gSrc = Join-Path $DshRoot 'backup\liangshen-lever-golden\lever-controller.ts'

$fixed  = @()
$failed = @()

function Test-Patched([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $false }
    $text = [System.IO.File]::ReadAllText($path)
    return ([regex]::Matches($text, 'LS-LEVER-STATE-FIX')).Count -ge 3
}

function Apply-One([string]$target, [string]$golden, [string]$name) {
    if (-not (Test-Path -LiteralPath $golden)) {
        $script:failed += ($name + ': golden copy missing at ' + $golden)
        return
    }
    if (Test-Patched $target) { return }
    Copy-Item -LiteralPath $golden -Destination $target -Force
    if (Test-Patched $target) { $script:fixed += ($name + ': re-patched from golden') }
    else { $script:failed += ($name + ': re-patch verification failed') }
}

Apply-One $lib $gLib 'lib/client.js'
Apply-One $src $gSrc 'src/client/lever-controller.ts'

$ok = ($failed.Count -eq 0)
if (-not $Silent) {
    foreach ($f in $fixed)  { Write-Host ('[fixed] ' + $f) }
    foreach ($e in $failed) { Write-Host ('[FAIL ] ' + $e) }
    if ($ok -and $fixed.Count -eq 0) { Write-Host '[ok] lever state patch already in place' }
}
[pscustomobject]@{ Ok = $ok; FixedItems = $fixed; Failed = $failed }
