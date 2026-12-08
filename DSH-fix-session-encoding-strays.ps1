<#
    DSH-fix-session-encoding-strays.ps1

    用途：清掉会话根目录里「另一种物理编码」的残留产物。

    背景（真实故障，2026-10-22）：
      dsh-session-persistence-jsonl 的默认压缩方式是 zstd（DEFAULT_COMPRESSION = "zstd"）。
      后端启动时会做 checkRootEncoding()：只要会话目录里出现与当前编码相反的产物文件名
      （session.jsonl / session.vN.jsonl 这种明文后缀，而当前配置是 zstd），
      就直接抛 encodingMismatch：
          session artifact "..." uses .jsonl, but this backend is configured for compression "zstd"
      抛出点在 workspace 的 cordis.init 里，于是 workspaceRegistry 起不来，
      连带 session-controller / workspace-controller / ui-deliverables / session-kit /
      fusion-board 全部 "pending (waiting for service: workspaceRegistry)"，
      启动日志表现为「N entries did not activate」。这跟修复脚本没关系，是会话根被污染。

    这次的元凶：
      <DSH_ROOT>\multi-decompress2.cjs 这类解压脚本把 zstd 解压成明文后，
      直接写在活动会话目录里（out = input.replace(/\.zstd$/, '')），
      于是 ~/.dsh/sessions/<project>/<session>/session.v4.jsonl 与
      session.v4.jsonl.zstd 并存。后端只认 zstd，看到明文那份就整根报错。

    处置原则：
      · 只「搬走」，不删除。搬进隔离目录并留清单，随时可以 -Restore 放回去。
      · 只认严格的上游命名格式（CANONICAL_LOG_FILENAME = /^session(?:\.v([1-9][0-9]*))?\.jsonl$/），
        别的文件一律不碰。
      · 幂等：没有残留时零改动。

    参数：
      -SessionRoot    会话根目录，默认 $env:USERPROFILE\.dsh\sessions
      -QuarantineRoot 隔离目录，默认 <脚本同级>\backup\session-encoding-strays
      -Compression    后端实际使用的压缩方式，默认 zstd（上游默认值）
      -Silent         安静模式（启动器调用时用）
      -Status         只体检不改文件
      -Restore        把最近一次隔离的产物搬回原位
#>
[CmdletBinding()]
param(
    [string]$SessionRoot = (Join-Path $env:USERPROFILE '.dsh\sessions'),
    [string]$QuarantineRoot = '',
    [ValidateSet('zstd', 'none')]
    [string]$Compression = 'zstd',
    [switch]$Silent,
    [switch]$Status,
    [switch]$Restore
)

$ErrorActionPreference = 'Stop'

# $PSScriptRoot is empty in a param default under PS 5.1 + `powershell -File`.
if ([string]::IsNullOrWhiteSpace($QuarantineRoot)) {
    $QuarantineRoot = Join-Path $PSScriptRoot 'backup\session-encoding-strays'
}

function Write-Info {
    param([string]$Message)
    if (-not $Silent) { Write-Host $Message }
}

# 与上游 CANONICAL_LOG_FILENAME 保持一致：session.jsonl / session.v1.jsonl / session.v12.jsonl
function Get-OppositeArtifactPattern {
    param([string]$Configured)
    # 后端认的产物名是 session[.vN].jsonl + 压缩后缀；这里匹配的是「相反编码」的那一份。
    if ($Configured -eq 'zstd') { return '^session(?:\.v[1-9][0-9]*)?\.jsonl$' }
    return '^session(?:\.v[1-9][0-9]*)?\.jsonl\.zstd$'
}

function Find-StrayArtifacts {
    param([string]$Root, [string]$Configured)

    $pattern = Get-OppositeArtifactPattern -Configured $Configured
    $found = New-Object System.Collections.ArrayList

    if (-not (Test-Path -LiteralPath $Root)) { return $found }

    foreach ($projectDir in (Get-ChildItem -LiteralPath $Root -Directory -Force -ErrorAction SilentlyContinue)) {
        # 上游 listSessionDirs：项目目录下的平铺文件属于废弃布局，同样会让整根初始化失败。
        foreach ($flat in (Get-ChildItem -LiteralPath $projectDir.FullName -File -Force -ErrorAction SilentlyContinue)) {
            if ($flat.Name -match '^session(?:\.v[1-9][0-9]*)?\.jsonl(\.zstd)?$') {
                [void]$found.Add([pscustomobject]@{
                    Path        = $flat.FullName
                    Relative    = $flat.FullName.Substring($Root.Length).TrimStart('\')
                    Kind        = 'legacy-flat-file'
                    HasCounterpart = $false
                })
            }
        }
        foreach ($sessionDir in (Get-ChildItem -LiteralPath $projectDir.FullName -Directory -Force -ErrorAction SilentlyContinue)) {
            foreach ($file in (Get-ChildItem -LiteralPath $sessionDir.FullName -File -Force -ErrorAction SilentlyContinue)) {
                if ($file.Name -notmatch $pattern) { continue }
                # 同名同目录下的正主（当前编码那一份）就是它的对照物
                $counterpartName = if ($Configured -eq 'zstd') { $file.Name + '.zstd' } else { $file.Name -replace '\.zstd$', '' }
                $counterpart = Join-Path $sessionDir.FullName $counterpartName
                [void]$found.Add([pscustomobject]@{
                    Path        = $file.FullName
                    Relative    = $file.FullName.Substring($Root.Length).TrimStart('\')
                    Kind        = 'opposite-encoding'
                    HasCounterpart = (Test-Path -LiteralPath $counterpart)
                    Counterpart = $counterpart
                })
            }
        }
    }
    return $found
}

function Get-LatestManifest {
    param([string]$Dir)
    if (-not (Test-Path -LiteralPath $Dir)) { return $null }
    $manifests = Get-ChildItem -LiteralPath $Dir -Recurse -Filter 'manifest.json' -File -Force -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending
    if (-not $manifests -or $manifests.Count -eq 0) { return $null }
    return $manifests[0]
}

# ------------------------------------------------------------------ Restore ---
if ($Restore) {
    $manifest = Get-LatestManifest -Dir $QuarantineRoot
    if ($null -eq $manifest) {
        Write-Info '[session-encoding-strays] 没有可还原的隔离记录。'
        return [pscustomobject]@{ FixedItems = @(); Failed = $false; Restored = 0 }
    }
    $data = Get-Content -LiteralPath $manifest.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
    $restored = 0
    $items = New-Object System.Collections.ArrayList
    foreach ($entry in $data.items) {
        $target = Join-Path $SessionRoot $entry.relative
        $source = Join-Path $data.quarantineRoot $entry.relative
        if (-not (Test-Path -LiteralPath $source)) { continue }
        $parent = Split-Path -Parent $target
        if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
        Move-Item -LiteralPath $source -Destination $target -Force
        $restored++
        [void]$items.Add($target)
    }
    Write-Info ("[session-encoding-strays] 已还原 {0} 个文件" -f $restored)
    return [pscustomobject]@{ FixedItems = @($items); Failed = $false; Restored = $restored }
}

# ------------------------------------------------------------------- Status ---
$strays = @(Find-StrayArtifacts -Root $SessionRoot -Configured $Compression)

if ($Status) {
    if ($strays.Count -gt 0) {
        Write-Info ("[session-encoding-strays] !! 会话根存在 {0} 个异编码残留（后端压缩={1}），workspace 会整根初始化失败" -f $strays.Count, $Compression)
        foreach ($s in $strays) { Write-Info ("    · {0}" -f $s.Path) }
    } else {
        Write-Info ('[session-encoding-strays] 会话根编码干净（后端压缩={0}）' -f $Compression)
    }
    return [pscustomobject]@{
        StrayCount   = $strays.Count
        Strays       = $strays
        Compression  = $Compression
        SessionRoot  = $SessionRoot
        ClientFileFound = $true
        Patched      = ($strays.Count -eq 0)
    }
}

# --------------------------------------------------------------------- Fix ---
if ($strays.Count -eq 0) {
    return [pscustomobject]@{ FixedItems = @(); Failed = $false; StrayCount = 0 }
}

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$batchRoot = Join-Path $QuarantineRoot $stamp
New-Item -ItemType Directory -Path $batchRoot -Force | Out-Null

$moved = New-Object System.Collections.ArrayList
$failed = $false
$manifestItems = New-Object System.Collections.ArrayList

foreach ($stray in $strays) {
    try {
        $dest = Join-Path $batchRoot $stray.Relative
        $destParent = Split-Path -Parent $dest
        if (-not (Test-Path -LiteralPath $destParent)) { New-Item -ItemType Directory -Path $destParent -Force | Out-Null }
        Move-Item -LiteralPath $stray.Path -Destination $dest -Force
        [void]$moved.Add($stray.Path)
        [void]$manifestItems.Add([pscustomobject]@{
            relative    = $stray.Relative
            kind        = $stray.Kind
            hasCounterpart = $stray.HasCounterpart
            movedAt     = (Get-Date).ToString('o')
        })
    } catch {
        $failed = $true
        Write-Info ("[session-encoding-strays] !! 搬不动：{0}（{1}）" -f $stray.Path, $_.Exception.Message)
    }
}

if ($moved.Count -gt 0) {
    $manifest = [pscustomobject]@{
        sessionRoot     = $SessionRoot
        quarantineRoot  = $batchRoot
        compression     = $Compression
        createdAt       = (Get-Date).ToString('o')
        items           = @($manifestItems)
    }
    $manifest | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $batchRoot 'manifest.json') -Encoding UTF8
}

$noCounterpart = @($strays | Where-Object { -not $_.HasCounterpart })
foreach ($s in $noCounterpart) {
    Write-Info ("[session-encoding-strays] 注意：{0} 没有 {1} 编码的对照物，已隔离保存（内容未删）" -f $s.Path, $Compression)
}
Write-Info ("[session-encoding-strays] 已隔离 {0} 个异编码残留 → {1}（可 -Restore 还原）" -f $moved.Count, $batchRoot)

return [pscustomobject]@{
    FixedItems = @($moved)
    Failed     = $failed
    StrayCount = $strays.Count
    Quarantine = $batchRoot
}
