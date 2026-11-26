<#
    install-docreview-github-to-web.ps1

    把 dsh-doc-review 在 web profile 里的挂载方式从「本地源码绝对路径 insert」
    迁移为「GitHub 包依赖」（github:JiewiW/dsh-doc-review），与 dsh-fusion-board
    2026-10-23 完成的迁移完全同构：

      迁移前（file:// 本地源码）          迁移后（GitHub 包）
      ─────────────────────────────     ─────────────────────────────
      package.json 无依赖                package.json dependencies 加
                                          "dsh-doc-review": "github:JiewiW/dsh-doc-review"
      bundles 无声明                     bundles 加 "dsh-doc-review"
      cordis.patch.yml insert            cordis.patch.yml insert name 改为裸包名
        name: 'D:\dsh\dsh-doc-review\lib\index.js'      name: 'dsh-doc-review'

    背景：v0.3.1 已发布（https://github.com/JiewiW/dsh-doc-review/releases），
    含 dsh-jobs 依赖版本修复（0.2.0 → 0.2.0-rc.2），经隔离 profile 冒烟验证
    （安装 + 三信号加载均通过）。

    安全原则：
      · 高危前置：3080 仍在监听则立即退出（exit 2），绝不改动运行中的 profile；
      · 只处理 dsh-doc-review 相关条目，cordis.patch.yml 其余内容一律不碰；
      · 改前整体备份 package.json 与 cordis.patch.yml（.bak-before-docreview-github-<时间戳>）；
      · 幂等：已是裸包名/已是 github: 依赖则跳过；重复执行安全；
      · pnpm install 在 profile 目录执行，PID 落盘，退出码 + 产物四项核验；
      · 写回一律用无 BOM UTF-8（PS 5.1 的 Set-Content -Encoding utf8 会加 BOM，
        带 BOM 的 package.json 会被 JSON.parse 拒读，故显式 WriteAllText 无 BOM）；
      · 完成后提示经 <USERPROFILE>\Desktop\DSH.ps1 重启。

    用法（用户在完全退出 DSH 后，用 Windows PowerShell 5.1 执行）：
      powershell -ExecutionPolicy Bypass -File D:\dsh\tools\install-docreview-github-to-web.ps1
    可选：
      -DryRun            只报告将要做什么，不实际改动（仍先做 3080 端口守卫）。
      -ProfileRoot <路径> 目标 profile 目录（默认 web，测试影子目录时传入）。
      -SkipPortGuard     跳过 3080 守卫（仅自动化影子测试用，生产勿用）。
#>
[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$SkipPortGuard,
    [string]$ProfileRoot = (Join-Path $env:USERPROFILE '.dsh\profiles\web')
)

$ErrorActionPreference = 'Stop'
$exitCode = 0

function Write-Step([string]$msg) { Write-Host "[doc-review 迁移] $msg" -ForegroundColor Cyan }
function Write-Ok([string]$msg)   { Write-Host "    [OK] $msg" -ForegroundColor Green }
function Write-Warn2([string]$msg){ Write-Host "    [跳过] $msg" -ForegroundColor DarkYellow }
function Write-Err([string]$msg)  { Write-Host "    [错误] $msg" -ForegroundColor Red }

# 无 BOM UTF-8 写回（PS 5.1 兼容）
function Write-Utf8NoBom([string]$path, [string]$text) {
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($path, $text, $enc)
}

# ------------------------------------------------------------ ① 3080 端口守卫 ---
if (-not $SkipPortGuard) {
    Write-Step '检查 3080 是否仍在运行……'
    $port3080 = Get-NetTCPConnection -State Listen -LocalPort 3080 -ErrorAction SilentlyContinue
    if ($port3080) {
        $pid3080 = ($port3080 | Select-Object -First 1).OwningProcess
        Write-Host ""
        Write-Host "[ABORT] 3080 仍被 PID $pid3080 占用。" -ForegroundColor Red
        Write-Host "        运行中的 profile 禁止改动（会导致正在 serve 的页面白屏）。" -ForegroundColor Red
        Write-Host "        请先完全退出 DSH（含托盘/后台窗口），再重新运行本脚本。" -ForegroundColor Red
        exit 2
    }
    Write-Ok '3080 未监听，可以继续。'
} else {
    Write-Warn2 '已跳过 3080 端口守卫（-SkipPortGuard，仅测试用）'
}

# ------------------------------------------------------------ ② 路径与备份 ---
$profileRoot = $ProfileRoot
$patchPath   = Join-Path $profileRoot 'cordis.patch.yml'
$pkgPath     = Join-Path $profileRoot 'package.json'

foreach ($f in @($patchPath, $pkgPath)) {
    if (-not (Test-Path -LiteralPath $f)) {
        Write-Err "缺少必需文件：$f"
        exit 3
    }
}

$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
$backupDir = Join-Path $profileRoot ('.bak-before-docreview-github-' + $stamp)
if ($DryRun) {
    Write-Warn2 '[DryRun] 跳过备份（不产生任何实际改动）'
} else {
    New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
    Copy-Item -LiteralPath $pkgPath   -Destination (Join-Path $backupDir 'package.json')
    Copy-Item -LiteralPath $patchPath -Destination (Join-Path $backupDir 'cordis.patch.yml')
    Write-Ok "已备份 package.json / cordis.patch.yml → $backupDir"
}

$changed = @()

# ------------------------------------------------------------ ③ package.json ---
Write-Step '处理 package.json：加 github: 依赖 + bundles 声明……'
$pkg = Get-Content -LiteralPath $pkgPath -Raw | ConvertFrom-Json

# ③a dependencies 加 dsh-doc-review
$depAdded = $false
if ($null -eq $pkg.dependencies) { $pkg.dependencies = @{} }
if ($pkg.dependencies.PSObject.Properties.Name -contains 'dsh-doc-review') {
    $cur = $pkg.dependencies.'dsh-doc-review'
    if ($cur -eq 'github:JiewiW/dsh-doc-review') {
        Write-Warn2 'dependencies 已是 github:JiewiW/dsh-doc-review，跳过'
    } else {
        Write-Err "dependencies['dsh-doc-review'] 现有值 '$cur' 与目标不一致，请人工核查后重试"
        exit 4
    }
} else {
    if ($DryRun) { Write-Warn2 '[DryRun] 将添加 dependencies["dsh-doc-review"]="github:JiewiW/dsh-doc-review"' }
    else {
        $props = @($pkg.dependencies.PSObject.Properties | Sort-Object Name)
        $newHash = [ordered]@{}
        foreach ($pr in $props) { $newHash[$pr.Name] = $pr.Value }
        $newHash['dsh-doc-review'] = 'github:JiewiW/dsh-doc-review'
        $pkg.dependencies = $newHash
        $depAdded = $true
        Write-Ok 'dependencies 已登记 github:JiewiW/dsh-doc-review'
    }
}

# ③b bundles 加 dsh-doc-review
$bundleAdded = $false
if ($null -eq $pkg.dsh -or $null -eq $pkg.dsh.profile -or $null -eq $pkg.dsh.profile.bundles) {
    Write-Err 'package.json 缺少 dsh.profile.bundles 结构，无法定位 bundles 声明'
    exit 5
}
if ($pkg.dsh.profile.bundles -contains 'dsh-doc-review') {
    Write-Warn2 'bundles 已含 dsh-doc-review，跳过'
} else {
    if ($DryRun) { Write-Warn2 '[DryRun] 将向 bundles 追加 dsh-doc-review' }
    else {
        $pkg.dsh.profile.bundles += 'dsh-doc-review'
        $bundleAdded = $true
        Write-Ok 'bundles 已追加 dsh-doc-review'
    }
}

if (-not $DryRun -and ($depAdded -or $bundleAdded)) {
    $json = $pkg | ConvertTo-Json -Depth 8
    Write-Utf8NoBom $pkgPath $json
    Write-Ok 'package.json 已写回（无 BOM UTF-8）'
    $changed += 'package.json'
}

# ------------------------------------------------------------ ④ cordis.patch.yml ---
Write-Step '处理 cordis.patch.yml：doc-review insert 改裸包名……'
$patchText = Get-Content -LiteralPath $patchPath -Raw -Encoding utf8
$oldName = 'D:\dsh\dsh-doc-review\lib\index.js'
$newName = 'dsh-doc-review'

if ($patchText -notmatch [regex]::Escape($oldName)) {
    Write-Warn2 'patch 中未找到绝对路径 insert（可能已迁移），跳过'
} else {
    if ($DryRun) {
        Write-Warn2 '[DryRun] 将把 name 从绝对路径改为裸包名'
    } else {
        $patchText = $patchText.Replace($oldName, $newName)
        $patchText = $patchText -replace '(?m)^# 2026-10-13：dsh-doc-review v0\.2\.1 本地开发副本.*$',
            '# 2026-10-23：dsh-doc-review v0.3.1 已发布 GitHub（JiewiW/dsh-doc-review），此处改裸包名解析 package 目录内的副本。'
        $patchText = $patchText -replace '(?m)^# 绝对路径 insert：内核（dsh-app-boot）将绝对路径转 file:// URL 加载；卸载时删除本条即可，$',
            '# 卸载时删除本条即可；依赖在 package.json 的 github:JiewiW/dsh-doc-review 声明。'
        $patchText = $patchText -replace '(?m)^# 只删源文件会留悬空 import 导致插件树加载失败。$', ''
        $patchText = $patchText -replace '(?m)^# 源码：D:\\dsh\\dsh-doc-review；版本库（仅本地 commit、未 push）：D:\\dsh\\release\\dsh-doc-review。$', ''
        Write-Utf8NoBom $patchPath $patchText
        Write-Ok 'cordis.patch.yml 已改为裸包名'
        $changed += 'cordis.patch.yml'
    }
}

if ($DryRun) {
    Write-Host ""
    Write-Host '[DryRun] 未做任何实际改动。' -ForegroundColor Green
    Write-Host '        将改动：package.json（依赖+bundles）、cordis.patch.yml（insert 裸包名）。' -ForegroundColor Green
    exit 0
}

# ------------------------------------------------------------ ⑤ GitHub 可达性预检 ---
Write-Step '预检 GitHub 可达性（非阻断警告）……'
$ghProbe = curl.exe --noproxy '*' -s -o NUL -w '%{http_code}' --connect-timeout 6 --max-time 10 'https://codeload.github.com/JiewiW/dsh-doc-review/tar.gz/refs/heads/main' 2>$null
if ($ghProbe -eq '200') {
    Write-Ok "codeload.github.com 可达（HTTP $ghProbe）"
} else {
    Write-Host "    [警告] codeload.github.com 探测返回 '$ghProbe'（预期 200）。" -ForegroundColor Yellow
    Write-Host "           pnpm 安装 dsh-doc-review（github: 依赖）需要联网拉取 GitHub tarball。" -ForegroundColor Yellow
    Write-Host "           若下方 pnpm install 长时间无进展，请检查代理/网络后重试。" -ForegroundColor Yellow
}

# ------------------------------------------------------------ ⑥ pnpm install ---
Write-Step '在 profile 目录执行 pnpm install（后台，PID 落盘）……'
$logDir  = 'D:\dsh\logs'
New-Item -ItemType Directory -Path $logDir -Force | Out-Null
$outLog  = Join-Path $logDir 'docreview-github-install.log'
$errLog  = Join-Path $logDir 'docreview-github-install.log.err'
$pidFile = Join-Path $logDir 'docreview-github-install.pid'
Remove-Item -LiteralPath $outLog, $errLog -Force -ErrorAction SilentlyContinue

$env:NODE_PATH = 'D:\dsh\node_modules\.pnpm\@deepseek-ai+dsh@0.2.0-rc.2_8253c9c8dfaafb5c25ba250889e49490\node_modules'
$proc = Start-Process -FilePath 'pnpm.cmd' `
    -ArgumentList 'install', '--prefer-offline' `
    -WorkingDirectory $profileRoot `
    -RedirectStandardOutput $outLog `
    -RedirectStandardError $errLog `
    -PassThru -WindowStyle Hidden
$proc.Id | Out-File -FilePath $pidFile -Encoding utf8
Write-Ok "pnpm install 已启动（PID $($proc.Id)），日志：$outLog"

# 短轮询：≤10s/次。增长标量 = node_modules\.pnpm 目录条目数（每装一个包即增长，最可靠）
# + 日志字节辅助。pnpm 在解析/拉取 GitHub tarball 阶段（--prefer-offline 命中 store 前）
# 进度条用 \r 覆盖同行、日志字节不增长，属真实网络等待而非僵死；故容忍放宽到
# 6 轮（约 48 秒）两标量均零增长才判僵死；另设 600 秒总超时兜底。
$pnpmDir = Join-Path $profileRoot 'node_modules\.pnpm'
$prevEntries = -1
$prevBytes = 0
$stallCount = 0
$elapsed = 0
while (-not $proc.HasExited) {
    Start-Sleep -Seconds 8
    $proc.Refresh()
    $elapsed += 8
    $curEntries = 0
    if (Test-Path -LiteralPath $pnpmDir) {
        $curEntries = @(Get-ChildItem -LiteralPath $pnpmDir -Force -ErrorAction SilentlyContinue).Count
    }
    $cur = 0
    $o = Get-Item -LiteralPath $outLog -ErrorAction SilentlyContinue
    $e = Get-Item -LiteralPath $errLog -ErrorAction SilentlyContinue
    if ($o) { $cur += $o.Length }
    if ($e) { $cur += $e.Length }
    $grew = ($prevEntries -ge 0 -and $curEntries -gt $prevEntries) -or ($cur -gt $prevBytes)
    Write-Host "    轮询：.pnpm 条目 $curEntries（上次 $prevEntries），日志 $cur 字节（上次 $prevBytes）" -ForegroundColor DarkGray
    if ($grew) { $prevEntries = $curEntries; $prevBytes = $cur; $stallCount = 0 }
    else { $prevEntries = $curEntries; $prevBytes = $cur; $stallCount++ }
    if ($stallCount -ge 6) {
        Write-Err "pnpm install 连续 6 轮（约 48 秒）无进展，判定僵死；按 PID $($proc.Id) 终止"
        Write-Host "          若安装 dsh-doc-review 需从 GitHub 拉取 tarball 而网络缓慢，此为网络等待而非僵死。" -ForegroundColor Yellow
        Write-Host "          可配置代理后重试（pnpm 读取 HTTP_PROXY/HTTPS_PROXY 环境变量）。" -ForegroundColor Yellow
        Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
        exit 6
    }
    if ($elapsed -ge 600) {
        Write-Err "pnpm install 超过 600 秒仍未完成，按 PID $($proc.Id) 终止"
        Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
        exit 11
    }
}
$proc.WaitForExit()
try { $proc.Refresh() } catch { }

Write-Step '核验 pnpm install 结果……'
$exit = $null
try { $exit = $proc.ExitCode } catch { $exit = $null }
if ($null -eq $exit) {
    # Start-Process -PassThru + 流重定向的已知怪癖：进程退出后 ExitCode 可能读空（2026-10-24 实踩，
    # pnpm 实际 Done in 3.3s 成功，脚本却误报失败）。不据此判失败，改由下方四项产物核验综合判定
    # （真正失败时产物核验必挂，不会漏放）。
    Write-Host '    pnpm install 退出码：不可读（PassThru 对象已释放），以产物核验为准' -ForegroundColor DarkGray
    if ((Test-Path -LiteralPath $outLog) -and (Select-String -LiteralPath $outLog -Pattern 'Done in' -Quiet)) {
        Write-Ok '日志含 Done in 信号，pnpm 已正常完成'
    }
} else {
    Write-Host "    pnpm install 退出码：$exit" -ForegroundColor DarkGray
    if ($exit -ne 0) {
        Write-Err "pnpm install 失败（exit $exit）。stderr 尾部："
        if (Test-Path -LiteralPath $errLog) { Get-Content -LiteralPath $errLog -Tail 15 | ForEach-Object { Write-Host "        $_" -ForegroundColor Red } }
        Write-Host ""
        Write-Host "[回滚提示] 从 $backupDir 还原 package.json 与 cordis.patch.yml 即可回到迁移前状态。" -ForegroundColor Yellow
        exit 7
    }
}

# 产物四项核验（重读文件，不用内存对象）
$nmDocReview = Join-Path $profileRoot 'node_modules\dsh-doc-review'
$modulesYaml = Join-Path $profileRoot 'node_modules\.modules.yaml'
$pkgNow = Get-Content -LiteralPath $pkgPath -Raw | ConvertFrom-Json
$depOk     = $pkgNow.dependencies.PSObject.Properties.Name -contains 'dsh-doc-review'
$bundleOk  = $pkgNow.dsh.profile.bundles -contains 'dsh-doc-review'
$nmOk      = Test-Path -LiteralPath $nmDocReview
$yamlOk    = Test-Path -LiteralPath $modulesYaml

$okAll = $true
foreach ($item in @(
    @{ 名称='dependencies 登记'; 通过=$depOk },
    @{ 名称='bundles 登记';     通过=$bundleOk },
    @{ 名称='node_modules\dsh-doc-review'; 通过=$nmOk },
    @{ 名称='.modules.yaml';    通过=$yamlOk }
)) {
    if ($item['通过']) { Write-Ok "$($item['名称'])" } else { Write-Err "$($item['名称']) 缺失"; $okAll = $false }
}
if (-not $okAll) {
    Write-Host ""
    Write-Host "[回滚提示] 从 $backupDir 还原 package.json 与 cordis.patch.yml 即可回到迁移前状态。" -ForegroundColor Yellow
    exit 8
}

# patch 中裸包名核验
$patchNow = Get-Content -LiteralPath $patchPath -Raw -Encoding utf8
if ($patchNow -match [regex]::Escape($oldName)) {
    Write-Err 'patch 中仍残留绝对路径 name（迁移未完全生效）'
    exit 9
}
if ($patchNow -notmatch "(?m)^\s*name: 'dsh-doc-review'\s*$") {
    Write-Err 'patch 中未找到裸包名 name: dsh-doc-review'
    exit 10
}
Write-Ok 'patch insert 已为裸包名 dsh-doc-review'

# ------------------------------------------------------------ ⑥ 收尾 ---
Write-Host ""
Write-Host '[完成] dsh-doc-review 在 web profile 已迁移为 GitHub 包依赖（github:JiewiW/dsh-doc-review）。' -ForegroundColor Green
Write-Host "       请经 $env:USERPROFILE\Desktop\DSH.ps1 启动 DSH 使迁移生效。" -ForegroundColor Green
if ($changed.Count -gt 0) { Write-Host "       本次改动文件：$($changed -join ', ')" -ForegroundColor DarkGray }
Write-Host "       迁移前备份：$backupDir" -ForegroundColor DarkGray
exit 0
