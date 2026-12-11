<#
    DSH-fix-gitbash-shell-lock.ps1   （2026-12-11 新增）

    用途：修复 dsh-gitbash-shell 每次启动必现的 profile 写入锁竞争，挂在 DSH.ps1 的
          $checks 启动自检链上（在 DSH-fix-kernel-patches.ps1 之后）。

    ── 现象（第二轮干净机器报告 Bug 3）
        [gitbash-shell] persistent terminal adoption failed: atomic-write: timed out
        waiting for the writer lock at C:\Users\...\.dsh\profiles\web\package.json.lock

    ── 根因
      dsh-gitbash-shell 在同一个 ctx.inject(['profileContext']) 就绪钩子里 fire-and-forget
      起了两个 profile 写入，锁目标完全相同 —— join(dirname(patchPath), 'package.json')：
        · src/index.js:1904  persistent terminal 采纳（adoptTerminalBundlePatch）
        · src/index.js:1940  global PTC SDK 补丁（adoptGlobalPtcPatch）
      两者同时抢同一把 <profile>/package.json.lock。@deepseek-ai/dsh-atomic-write 的
      DEFAULT_LOCK_WAIT_MS = 2000（lib/index.js:164），指数退避 LOCK_RETRY_INITIAL_MS 起步、
      上限 LOCK_RETRY_MAX_MS，大约 1.3 秒就耗尽预算；而 terminal 采纳那一侧要读文件 +
      解析整份 YAML + 渲染 + 原子写，抢输的一方直接抛
      "atomic-write: timed out waiting for the writer lock at <lockPath>"，异常被
      problemLog 吞成一行 warning。后果是 cordis.patch.yml 的 mtime 停在 bootstrap 时刻，
      terminal bundle 采纳一次都没成功（侧栏终端的 Git Bash insert 段没被持久化）。

    ── 修法（两处，都幂等）
      1) 串行化：把两个分支的 withFileLock 拆成对同一把"进程内队列"的调用，使第二次写入
         排队等第一次释放，而不是并发抢锁。上游注释里写 "one serialisation point"，实际
         只做到了同一把跨进程锁，没做进程内排队。
      2) 加大等待：给 withFileLock 显式传 waitMs（默认 2000 对"读+解析 YAML+写"偏短），
         让即使仍有并发也能排到，而不是 1.3 秒就判超时。

    ── 为什么打在本地而不是上游
      `pnpm view dsh-gitbash-shell version --registry=https://registry.npmmirror.com`
      2026-12-11 查得仍是 0.55.2，上游未修。插件文件位于 profile 的 node_modules，
      pnpm install / 插件升级会整包覆盖，所以本脚本每次启动按 marker 判重后重打；
      上游修好后本脚本会自动识别为 UPSTREAM-FIXED 并跳过，不再改动文件。

    ── 幂等 / 升级安全
      · 以 marker 注释判重，重复执行不改文件；
      · 锚点取内容特征（源码行），版本升级导致锚点消失时只报 drift、拒绝写入；
      · 上游把 waitMs 或串行化做进去后，锚点消失 + 无 marker ⇒ 判 UPSTREAM-FIXED 跳过。

    ── 回滚
      首次打补丁前备份为 <file>.dsh-orig-gitbashlock，用 -Restore 还原。

    用法：
      .\DSH-fix-gitbash-shell-lock.ps1              # 打补丁（幂等）
      .\DSH-fix-gitbash-shell-lock.ps1 -Status      # 只读体检，不写盘
      .\DSH-fix-gitbash-shell-lock.ps1 -Restore     # 从备份还原
      .\DSH-fix-gitbash-shell-lock.ps1 -Silent      # 供启动器调用

    返回对象（供 DSH.ps1 的 $checks 消费）：
      FixedItems  string[]  本次新打补丁的目标文件
      Failed      bool      锚点漂移 / 目标缺失（拒绝写入）
      AnchorName  string    失配的补丁名
      AnchorHits  string    锚点命中次数描述
      Detail      string    人读说明
#>
[CmdletBinding()]
param(
    [string]$ProfileRoot = (Join-Path $env:USERPROFILE '.dsh\profiles\web'),
    [switch]$Silent,
    [switch]$Restore,
    [switch]$Status
)

$ErrorActionPreference = 'Stop'

function Write-Info([string]$Message) {
    if ($Silent) { return }
    Write-Host $Message
}

$Marker = 'DSH-PATCH:gitbash-profile-lock-serialise'
$BackupSuffix = '.dsh-orig-gitbashlock'
$TargetFile = 'node_modules\dsh-gitbash-shell\src\index.js'

# 统一换行再比对：脚本自身 CRLF/LF 都不影响匹配
function Normalize-Newlines([string]$Text) { return ($Text -replace "`r`n", "`n") }

function Write-FileSafe([string]$Path, [string]$Text) {
    # 插件文件常是指向 pnpm store 的硬链接：写临时文件 + 覆盖式复制，换目录项不动 store 原件。
    # 不用 Move-Item -Force（Windows 上覆盖已存在文件会 ERROR_ALREADY_EXISTS，见 2026-12-09 记录）。
    $tmp = "$Path.dshpatch.tmp"
    [System.IO.File]::WriteAllText($tmp, $Text, (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::Copy($tmp, $Path, $true)
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
}

$targetPath = Join-Path $ProfileRoot $TargetFile
$backupPath = "$targetPath$BackupSuffix"

if (-not (Test-Path -LiteralPath $targetPath)) {
    $msg = "目标文件不存在: $TargetFile（dsh-gitbash-shell 未安装到该 profile？）"
    if ($Status) { Write-Output "[MISSING] $msg"; return }
    Write-Info "[skip] $msg"
    return [pscustomobject]@{
        FixedItems = @(); Failed = $false; AnchorName = ''; AnchorHits = ''
        Detail = $msg; State = 'MISSING'
    }
}

$rawText = [System.IO.File]::ReadAllText($targetPath)
$text = Normalize-Newlines $rawText

# ── 状态判定 ──────────────────────────────────────────────────────────────────
# APPLIED        = 本机带 marker 打过补丁
# UPSTREAM-FIXED = 无 marker，但上游已自带 waitMs（修好了），无需再打
# PENDING        = 需要打补丁
$hasMarker = $text.Contains($Marker)
$hasUpstreamWaitMs = $text.Contains('waitMs: 10_000') -or $text.Contains('waitMs: 10000')

$state = if ($hasMarker) { 'APPLIED' } elseif ($hasUpstreamWaitMs) { 'UPSTREAM-FIXED' } else { 'PENDING' }

if ($Status) {
    [pscustomobject]@{
        Target = $TargetFile; State = $state
        Marker = $hasMarker; UpstreamWaitMs = $hasUpstreamWaitMs
        Backup = (Test-Path -LiteralPath $backupPath)
    } | Format-List | Out-String | Write-Output
    return
}

if ($Restore) {
    if (Test-Path -LiteralPath $backupPath) {
        Copy-Item -Force $backupPath $targetPath
        Write-Info "[restore] $TargetFile <- $(Split-Path -Leaf $backupPath)"
    } else {
        Write-Info "[restore] 无备份可还原（可能从未打过补丁）：$TargetFile"
    }
    return
}

if ($state -ne 'PENDING') {
    Write-Info "[skip] $TargetFile : $state（无需改动）"
    return [pscustomobject]@{
        FixedItems = @(); Failed = $false; AnchorName = ''; AnchorHits = ''
        Detail = ''; State = $state
    }
}

# ── 补丁定义 ──────────────────────────────────────────────────────────────────
# 锚点 1：terminal 采纳那一侧的 withFileLock 调用（src/index.js:1898，行首 10 空格缩进）。
#   补丁：改用本插件的进程内串行队列 + 显式 waitMs。保留原行首缩进。
$find1 = "          const result = await atomic.withFileLock(join(dirname(patchPath), 'package.json'), update)"

# 锚点 2：global PTC 那一侧（src/index.js:1940，行首 8 空格缩进）。原文：
#     return atomic.withFileLock(join(dirname(patchPath), 'package.json'), update)
$find2 = "        return atomic.withFileLock(join(dirname(patchPath), 'package.json'), update)"

# 锚点 0：把串行队列的辅助实现插到 persistent terminal 段落之前。
#   选一个稳定且唯一的锚点：win32 判断 + 注释行。
$find0 = '  if (process.platform === ''win32'') {
    try {
      ctx.inject([''profileContext''], (patchCtx) => {'

$replace0 = @'
  // DSH-PATCH:gitbash-profile-lock-serialise  (2026-12-11)
  // 两个 profile 写入（terminal 采纳 + global PTC）抢同一把
  // <profile>/package.json.lock。上游注释称"one serialisation point"，但只做了
  // 跨进程锁，没做进程内排队；atomic-write 的 DEFAULT_LOCK_WAIT_MS=2000 且指数退避，
  // 约 1.3 秒就耗尽 → 抢输方抛 "timed out waiting for the writer lock"，异常被
  // problemLog 吞成一行 warning，terminal bundle 采纳静默失败。
  // 这里补两层：①进程内 promise 队列，同一 profile 的写入严格串行；
  //            ②显式 waitMs，即使跨进程（多实例）也排得进去而不是秒判超时。
  const __profileWriteQueue = new Map()
  const writeProfilePatchSerialised = (patchPath, atomic, update) => {
    const key = join(dirname(patchPath), 'package.json')
    const previous = __profileWriteQueue.get(key) ?? Promise.resolve()
    const next = previous
      .catch(() => {})
      .then(() => atomic.withFileLock(key, update, { waitMs: 10_000 }))
    __profileWriteQueue.set(key, next)
    next.catch(() => {}).then(() => {
      if (__profileWriteQueue.get(key) === next) __profileWriteQueue.delete(key)
    })
    return next
  }
  // DSH-PATCH:gitbash-profile-lock-serialise END

  if (process.platform === 'win32') {
    try {
      ctx.inject(['profileContext'], (patchCtx) => {
'@

$replace1 = "          const result = await writeProfilePatchSerialised(patchPath, atomic, update)"

$replace2 = "        return writeProfilePatchSerialised(patchPath, atomic, update)"

# ── 锚点校验（全部命中才写，避免打半截补丁） ──────────────────────────────────
$edits = @(
    @{ Name = 'serialiser-helper'; Find = (Normalize-Newlines $find0); Replace = (Normalize-Newlines $replace0) },
    @{ Name = 'terminal-adoption';  Find = (Normalize-Newlines $find1); Replace = $replace1 },
    @{ Name = 'global-ptc';         Find = (Normalize-Newlines $find2); Replace = $replace2 }
)

$missing = @()
foreach ($edit in $edits) {
    $hits = ([regex]::Matches($text, [regex]::Escape($edit.Find))).Count
    if ($hits -ne 1) { $missing += ("{0}: find matched {1} time(s) (expected 1)" -f $edit.Name, $hits) }
}

if ($missing.Count -gt 0) {
    $detail = ("[anchor-drift] {0} :: {1}" -f $TargetFile, ($missing -join ' | '))
    Write-Info "[skip] 锚点漂移，拒绝写入：$($missing -join ' | ')"
    return [pscustomobject]@{
        FixedItems = @(); Failed = $true
        AnchorName = 'gitbash-profile-lock-serialise'; AnchorHits = '0'
        Detail = $detail; State = 'PENDING'
    }
}

# ── 备份 + 写入 ───────────────────────────────────────────────────────────────
if (-not (Test-Path -LiteralPath $backupPath)) {
    Copy-Item -Force $targetPath $backupPath
}

foreach ($edit in $edits) {
    # 用 Replace 而非正则替换：锚点里含引号/括号，转义容易出错
    $text = $text.Replace($edit.Find, $edit.Replace)
}

Write-FileSafe $targetPath $text

# ── 语法自检（写坏比不写更糟） ────────────────────────────────────────────────
$nodeCheck = & node --check $targetPath 2>&1
if ($LASTEXITCODE -ne 0) {
    Copy-Item -Force $backupPath $targetPath
    $detail = ("[syntax-error] 写入后 node --check 失败，已从备份还原: {0}" -f ($nodeCheck -join ' '))
    Write-Info "[!!] $detail"
    return [pscustomobject]@{
        FixedItems = @(); Failed = $true
        AnchorName = 'gitbash-profile-lock-serialise'; AnchorHits = '1'
        Detail = $detail; State = 'PENDING'
    }
}

Write-Info "[patch] gitbash-profile-lock-serialise: 两个 profile 写入已串行化并加大锁等待（waitMs 10000）"

return [pscustomobject]@{
    FixedItems = @($targetPath)
    Failed     = $false
    AnchorName = ''
    AnchorHits = ''
    Detail     = ''
    State      = 'APPLIED'
}
