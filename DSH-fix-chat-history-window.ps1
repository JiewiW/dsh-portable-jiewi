<#
    DSH-fix-chat-history-window.ps1

    用途：把 Web 端「打开会话时一次性拉取的历史窗口」从默认的 500 条消息缩到 60 条，
          修掉长会话一打开整个网页就卡死的问题。由 DSH.ps1 启动器每次启动时自动调用。

    为什么会有这个卡顿（2026-10-14 实测定位）：
      1) 初始窗口硬编码在 dsh-api-session-controller 的客户端里。lib/client.js 中
         const HISTORY_PAGE_OPTIONS = { maxMessages: 500, turnWindow: { minMessages: 50, minTurns: 2 } }
         每次 open() 会话都拿它去要历史，没有任何配置项能调（PAGE_MESSAGES 只在本文件内部使用）。
      2) 消息预算只数 user/message 与 assistant/message（服务端 MESSAGE_TYPES），
         区间内的 tool/result 等事件「随页返回但不计入预算」。所以 500 条消息能拖着
         几 MB 工具输出一起进浏览器。
      3) 正文没有虚拟化。dsh-client-ui-chat 的 ChatNodeList 直接 map 全部 entry 建 DOM
         （包里那个 virtualizer 只用于右侧 TurnNavigator 导航条）。
      4) 折叠（transcriptView=standard，默认已开）只是给根节点加 hidden 属性，
         React 组件树和 markdown DOM 照样创建，只是不绘制 —— 不省渲染成本。

      实测样本（.dsh\sessions\--D-dsh--\session-fffebaf4-…，全机最大的一个）：
      压缩 4.28MB → 解压 13.21MB / 4913 条事件，其中计数消息 1188 条、tool/result 2.55MB。
      按 500 条上限估算，首屏要吞下约 5–6MB JSON、上千个节点。

    本补丁改什么：
      lib/client.js（运行期真正加载的入口，package exports "./client" 指向它）
        · maxMessages 500 → 60     单页消息硬上限
        · minMessages  50 → 12     翻页下限
        · minTurns      2 →  1     翻页对齐的轮次数下限
        · JUMP_PAGE_OPTIONS.minMessages 200 → 40
          （点右侧导航条跳转到很早的轮次时用它循环加载；README 明确「500 上限不限制整次跳转」，
            在 1188 条的会话里点第 1 轮等于把整个会话拖下来，是最容易触发全卡的操作。）
      lib/types/client/sessions/session.js（非运行期，仅可读源码，一并同步避免后来人看源码时对不上）

    不改的东西：历史窗口之外的任何行为。「加载更早历史」上翻、右侧导航条跳转都照常可用，
    只是每页小一些；分页仍按轮次开头对齐。

    幂等性：以 marker 注释判重（当前版 DSH-PATCH:chat-history-window-v4.2），逐文件独立判断，重复执行零改动。
    升级安全：锚点取内容特征正则（只认常量名与字段名，不认具体数字），pnpm 升级整包覆盖后
              重跑即恢复；锚点必须唯一命中，否则整份放弃并报 Failed，绝不半打。
    升版：检测到旧版（v1/v2）marker 时，先按 .dsh-orig 把含旧 marker 的文件还原成上游原样，
              再按当前版流程重打；缺备份时拒绝升级，宁可停在旧版也不半打。
    硬链接：写回走「复制→改副本→Move-Item -Force 换目录项」，断掉与 pnpm store 的硬链接，
            避免污染全局 store 波及其他项目。
    回滚：首次打补丁前备份为 <file>.dsh-orig，用 -Restore 还原。

    ── 常驻窗口预算（第二部分，解决「DSH 一直开着、对话长时间工作」的场景）──
    上面的 maxMessages 只管住「打开会话时」那一页。DSH 常开时，历史会随着对话工作
    源源不断流进客户端：MutableSessionEventSource 的 append/prepend 只增不删，
    全代码没有任何 evict/trim/maxWindow，窗口无上限。而正文没有虚拟化，
    每条事件都会变成 DOM，所以开着越久越卡，直到只能重开页面。

    实测证据（全机 176 个会话扫描）：
      · 最近活动的会话 6117 条事件 / 10.05MB / 仅 2 个 turn；
      · context 跨过 256K 时，窗口约 105 条事件 / 1.7MB —— 这是 256K 上下文的真实体量；
      · 但条数与体量几乎不相关：6382 条的会话只有 11.3MB，615 条的却有 19.8MB。
        同样 105 条事件，轻会话 0.61MB、重会话 3.38MB，差 5.5 倍。

    因此按「字节预算」而不是「记录条数」封顶，否则「单条工具结果巨大」那类会话会整个漏掉。
    默认 2MB（≈256K 上下文，留一点余量）。

    裁剪行为：常驻字节超过预算时，从最老一端丢到 floor(预算 × 0.7)，
    同时把 baseSeq 移到新的最老事件并置 hasMore=true —— 这样
      · 顶部「加载更早历史」按钮会重新出现，点它可把内容拉回来；
      · 右侧轮次导航条来自 host 投影 turnOutline，不依赖常驻窗口，跳转同样能拉回。
    代价：DSH 开着期间，超出预算的旧内容会从页面消失。与首屏裁剪是同一个取舍。
    v2（2026-10-15）：修复「当轮输出单条超大、尾部自身就超过预算」时的死循环——
      v1 在丢光「最后一条以外」的全部条目仍无法压到 floor 以下时照样裁剪，
      每次 append 都把「加载更早」拉回的旧页再次丢弃，表现为该按钮永远打不开。
      v2 此时放弃裁剪（trimResident 直接返回 null），尾部超重期间历史保持稳定；
      巨型条随新一轮 append 滑离尾部（变成可丢条目）后自动恢复裁剪。
    v3（2026-10-16）：v2 的守卫只覆盖「尾部单条巨型」一种形态。流式巨型输出实为
      多条小 transient 行（每收一个 chunk 帧产出一条 delta 型 transient entry），
      尾部单条从不超重，v2 守卫不触发，裁剪照常从最老端开刀；而「加载更早」正是
      把页 prepend 到最老端——拉回即被下一次 append 裁掉，按钮依旧永远打不开。
      v3：用户显式加载（prepend）后置 dshTrimSuspended 停用常驻裁剪，直到窗口被
      整页 replace（重开会话/重建历史）才恢复；v2 守卫保留，两者互补覆盖
      「点过加载更早」与「纯被动累积」两种场景。
    v4（2026-10-23）：v3 的挂起只在 prepend（用户点加载更早）时生效，但长 CoT
      流式输出期间，activeAttempt 存在、没人点 prepend → 挂起标志永远是 false，
      trimResident 每 chunk 都触发一次、每次从最老端砍到 floor(1.4MB)，
      裁剪速度远快于 transient 累积速度，历史被逐轮啃光（「所有会话历史消失只剩
      CoT 顶端一行不增长」症状）。v4 两层叠加：
      · 方案 A：activeAttempt 或 retainedAttempt 存在时，trimResident 直接
        return null（流式期间暂停裁剪，settleAssistant 合并成 durable 后恢复）。
      · 方案 B：turn 对齐裁剪——在要丢的边界向前回溯到 turn 边界，保证不会把一个
        turn 从中间劈开（否则 UI 会呈现「只剩半个 turn」的畸形状态）。
    v4.1（2026-10-24）：v4 方案 A 守卫的作用域写错了，等于没修。
      activeAttempt/retainedAttempt 只存在于 Session.assistantStream
      （ClientAssistantStream 实例），而 v4 把守卫写进了 MutableSessionEventSource.
      trimResident —— eventSource 上这两个字段恒为 undefined，守卫永不触发，
      流式期间照样每 chunk 裁剪，「历史消失」症状原样复发（用户实测确认）。
      v4.1 把方案 A 守卫上移到 Session 层 trimResidentWindow：它同时看得到
      assistantStream 与 eventSource，流式期间（activeAttempt/retainedAttempt
      非空）完全跳过裁剪；流式结束 settlement 把 transient 替换成 durable 后，
      照常一次裁到位。方案 B 留在 trimResident 内不受影响。旧 v4 marker 文件
      会被识别为旧版，按「还原 .dsh-orig → 重打」路径升到 v4.1。
    v4.2（2026-11-03）：「加载更早点了没反应（刷新才恢复）」的真正根因——
      网关流基类 RemoteJournalStream（Session.events）维护着独立的一等游标
      firstCursor，prepend 时会把「不早于 firstCursor」的条目整体过滤成空页
      （dsh-api-gateway/lib/client.js 的 prepend: accepted = entries.filter(
      first(entry) < this.firstCursor)）。裁剪只回拨了渲染层 Session.baseSeq，
      网关层 firstCursor 仍停在首屏窗口首条 —— 拉回的页全部被过滤成空页，
      loadOlder 循环请求同一区间，表现为点击无反应；刷新重建 Session 后
      firstCursor 重置才恢复。v4.2：trimResidentWindow 回拨 baseSeq 的同时
      同步回拨 this.events.firstCursor（loadThrough 跳转同款故障一并修好）。
      此前 v2→v4.1 四版测试全绿但真机仍失败，因测试桩只建模了 eventSource/
      Session 两层，从未建模网关层这个协作者。

    用法：
      .\DSH-fix-chat-history-window.ps1                    # 打补丁（幂等）
      .\DSH-fix-chat-history-window.ps1 -Status            # 只读体检，不写盘
      .\DSH-fix-chat-history-window.ps1 -Restore           # 从 .dsh-orig 还原
      .\DSH-fix-chat-history-window.ps1 -DryRun            # 只报告将要改什么
      .\DSH-fix-chat-history-window.ps1 -Silent            # 供启动器调用，不打印
      .\DSH-fix-chat-history-window.ps1 -MaxMessages 100 -MinMessages 20   # 临时换窗口
#>
[CmdletBinding()]
param(
    [string]$DshRoot = 'D:\dsh',
    [switch]$Silent,
    [switch]$DryRun,
    [switch]$Restore,
    [switch]$Status,
    [int]$MaxMessages      = 60,
    [int]$MinMessages      = 12,
    [int]$MinTurns         = 1,
    [int]$JumpMinMessages  = 40,
    # 常驻事件窗口的字节上限（MB）。超过就把最老的一段丢弃，置 hasMore 让「加载更早历史」可拉回。
    # 标定见下方「常驻窗口预算」一节；按 0 关闭该行为。
    [int]$ResidentMaxMB    = 2
)

$ErrorActionPreference = 'Stop'

$PatchMarker  = 'DSH-PATCH:chat-history-window-v4.2'
$OldPatchMarker = 'DSH-PATCH:chat-history-window'
$BackupSuffix = '.dsh-orig'
$PkgRel       = 'node_modules\@deepseek-ai\dsh-api-session-controller'

function Write-Line {
    param([string]$Text, [string]$Color = 'Gray')
    if (-not $Silent) { Write-Host $Text -ForegroundColor $Color }
}

# 包内文件为 LF 且无 BOM；统一按 LF 读入，回写保持一致，否则锚点会静默失配、
# 文件指纹也会被 CRLF 归一意外改变。
function Read-NormalizedText {
    param([string]$Path)
    return ([System.IO.File]::ReadAllText($Path)) -replace "`r`n", "`n"
}

# 断硬链接写回：先在同目录写一份新文件，再用 Move-Item -Force 换掉目录项。
# MoveFile 只换目录项、不写入原 inode，因此 pnpm store 里那份完全不受影响。
function Write-BreakingHardlink {
    param([string]$Path, [string]$Text)
    $dir  = Split-Path -Parent $Path
    $leaf = Split-Path -Leaf $Path
    $temp = Join-Path $dir ('.{0}.dsh-new-{1}' -f $leaf, [Guid]::NewGuid().ToString('N'))
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($temp, $Text, $utf8NoBom)
    Move-Item -LiteralPath $temp -Destination $Path -Force
}

# 列出一个文件当前的全部硬链接路径。
function Get-HardlinkPaths {
    param([string]$Path)
    try {
        $out = & fsutil.exe hardlink list $Path 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $out) { return @() }
        return @($out | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    } catch { return @() }
}

# 自证硬链接有没有污染 pnpm store。
# 注意不能用「路径字符串不相等」来判断：node_modules\@deepseek-ai\* 本身是指向
# .pnpm\…\node_modules\@deepseek-ai\* 的 junction，fsutil 返回的是解析后的真实路径，
# 字符串不同但指向同一个文件，会被误报成共享硬链接。真正要防的是同一条 inode
# 还挂在 store 下面（会连带改坏别的项目），所以只认 store 根目录下的路径。
function Get-StoreSharedLinks {
    param([string]$Path)
    $links = Get-HardlinkPaths -Path $Path
    $storeRoot = $null
    try {
        $sp = & pnpm.exe store path 2>$null | Select-Object -First 1
        if ($sp) { $storeRoot = ([string]$sp).Trim() }
    } catch { $storeRoot = $null }
    if (-not $storeRoot) { return @() }
    $shared = @()
    foreach ($p in $links) {
        if (-not $p) { continue }
        if ($p.StartsWith($storeRoot, [System.StringComparison]::OrdinalIgnoreCase)) { $shared += $p }
    }
    return $shared
}

# 数字字段解析，供 -Status 报告当前生效值。
function Get-CurrentWindow {
    param([string]$Text)
    $m = [regex]::Match($Text, 'const HISTORY_PAGE_OPTIONS = \{\s*maxMessages:\s*(\d+),\s*turnWindow:\s*\{\s*minMessages:\s*(\d+),\s*minTurns:\s*(\d+)')
    $j = [regex]::Match($Text, '\.\.\.HISTORY_PAGE_OPTIONS\.turnWindow,\s*minMessages:\s*(\d+)')
    $r = [regex]::Match($Text, 'const DSH_RESIDENT_MAX_BYTES = (\d+);')
    return [pscustomobject]@{
        MaxMessages     = $(if ($m.Success) { [int]$m.Groups[1].Value } else { $null })
        MinMessages     = $(if ($m.Success) { [int]$m.Groups[2].Value } else { $null })
        MinTurns        = $(if ($m.Success) { [int]$m.Groups[3].Value } else { $null })
        JumpMinMessages = $(if ($j.Success) { [int]$j.Groups[1].Value } else { $null })
        ResidentMaxBytes = $(if ($r.Success) { [int]$r.Groups[1].Value } else { $null })
    }
}

# ------------------------------------------------------------------ 目标 ---
$clientRel = 'lib\client.js'                       # 运行期真正加载（exports "./client"）
$sourceRel = 'lib\types\client\sessions\session.js'  # 仅可读源码，同步用

$clientFile = Join-Path (Join-Path $DshRoot $PkgRel) $clientRel
$sourceFile = Join-Path (Join-Path $DshRoot $PkgRel) $sourceRel

# ── 候选目标路径列表：所有可能被 runtime require.resolve 命中的 session-controller ──
# 真实运行路径可能不止一处：pnpm workspace node_modules、全局 npm dsh 安装内嵌依赖、
# 以及用户 profile 目录下若单独装了的那份。全部枚举出来逐处 patch，幂等性由 marker 保证。
# 2026-11-27（宿主 0.2.2-rc.5）：仓库根改用 pnpm isolated linker，顶层
# node_modules\@deepseek-ai\<pkg> 只剩直接依赖 dsh，运行期副本实际住在
# .pnpm\<父包>\node_modules\@deepseek-ai\dsh-api-session-controller。同一份文件被多个
# 父包各自硬链接，只有全部副本都打上补丁才能保证浏览器加载到的那份生效，故这里把
# .pnpm 下的所有副本一并枚举。
$globalNpmRoot = Join-Path $env:APPDATA 'npm\node_modules\@deepseek-ai\dsh\node_modules\@deepseek-ai\dsh-api-session-controller'
$profileRoot   = Join-Path $env:USERPROFILE '.dsh\profiles\web\node_modules\@deepseek-ai\dsh-api-session-controller'
$workspaceRoot = Join-Path $DshRoot $PkgRel

$targetFiles = @()
foreach ($root in @($workspaceRoot, $globalNpmRoot, $profileRoot)) {
    if (-not $root) { continue }
    $f = Join-Path $root $clientRel
    if (Test-Path -LiteralPath $f) { $targetFiles += $f }
}
$pnpmRoot = Join-Path $DshRoot 'node_modules\.pnpm'
if (Test-Path -LiteralPath $pnpmRoot) {
    foreach ($pkgDir in (Get-ChildItem -LiteralPath $pnpmRoot -Directory -Force -ErrorAction SilentlyContinue)) {
        $f = Join-Path $pkgDir.FullName ('node_modules\@deepseek-ai\dsh-api-session-controller\' + $clientRel)
        if (Test-Path -LiteralPath $f) { $targetFiles += $f }
    }
}
$targetFiles = @($targetFiles | Select-Object -Unique)

$clientFile = if ($targetFiles.Count -gt 0) { $targetFiles[0] } else { Join-Path $workspaceRoot $clientRel }
# 包根 = <pkg>\lib\client.js 上两级；源码文件只存在于包根下。
$pkgRoot = Split-Path -Parent (Split-Path -Parent $clientFile)
$sourceFile = Join-Path $pkgRoot $sourceRel

Write-Line ("  候选目标路径：{0} 处" -f $targetFiles.Count) 'DarkGray'
$targetFiles | ForEach-Object { Write-Line ("    · {0}" -f $_) 'DarkGray' }

# ------------------------------------------------------------------ 体检 ---
$health = [ordered]@{
    ClientFileFound    = ($targetFiles.Count -gt 0)
    Patched            = $false
    OldPatchPresent    = $false
    CurrentMaxMessages = $null
    CurrentMinMessages = $null
    CurrentMinTurns    = $null
    CurrentJumpMin     = $null
    ResidentMaxMB      = $null
    BackupExists       = (Test-Path -LiteralPath ($clientFile + $BackupSuffix))
}

if (-not $health.ClientFileFound) {
    if ($Status) { return [pscustomobject]$health }
    Write-Line ("  [跳过] 对话历史窗口：未找到 {0}（包未安装？）" -f $clientFile) 'DarkYellow'
    return [pscustomobject]$health
}

$clientText = Read-NormalizedText -Path $clientFile
# 只有所有副本都带 marker 才算已打补丁；否则按未打处理（pnpm 重装会重新硬链接、
# 让部分副本回退到 store 原版）。
$unpatchedCopies = @($targetFiles | Where-Object { -not (Read-NormalizedText -Path $_).Contains($PatchMarker) })
$health.Patched = ($unpatchedCopies.Count -eq 0)
# v3 升版：旧版 marker（v1/v2）是新版 marker（v3）的前缀，必须先判新版、再判旧版。
$health.OldPatchPresent = (-not $health.Patched) -and $clientText.Contains($OldPatchMarker)
$w = Get-CurrentWindow -Text $clientText
$health.CurrentMaxMessages = $w.MaxMessages
$health.CurrentMinMessages = $w.MinMessages
$health.CurrentMinTurns    = $w.MinTurns
$health.CurrentJumpMin     = $w.JumpMinMessages
$health.ResidentMaxMB      = $(if ($null -eq $w.ResidentMaxBytes) { $null } else { [math]::Round($w.ResidentMaxBytes / 1MB, 2) })

# ------------------------------------------------------------------ 还原 ---
if ($Restore) {
    $restored = @()
    foreach ($f in @($targetFiles + $sourceFile)) {
        if (-not $f) { continue }
        $bak = $f + $BackupSuffix
        if (-not (Test-Path -LiteralPath $bak)) { continue }
        if (-not (Test-Path -LiteralPath $f)) { continue }
        $bytes = [System.IO.File]::ReadAllBytes($bak)
        $dir = Split-Path -Parent $f
        $temp = Join-Path $dir ('.{0}.dsh-rest-{1}' -f (Split-Path -Leaf $f), [Guid]::NewGuid().ToString('N'))
        [System.IO.File]::WriteAllBytes($temp, $bytes)
        Move-Item -LiteralPath $temp -Destination $f -Force
        $restored += (Split-Path $f -Leaf)
    }
    if ($restored.Count -eq 0) {
        Write-Line ("  [失败] 对话历史窗口：没有 .dsh-orig 备份，无法还原") 'Yellow'
        return [pscustomobject]$health
    }
    Write-Line ("  [已还原] 对话历史窗口 ← {0}" -f ($restored -join '、')) 'Yellow'
    return [pscustomobject]@{ FixedItems = @("对话历史窗口已还原为上游默认值（首屏会重新拉 500 条，长会话可能再次卡顿）") }
}

# ------------------------------------------------------------------ 体检模式 ---
if ($Status) {
    return [pscustomobject]$health
}

# ------------------------------------------------------------------ 判重 ---
if ($health.Patched) {
    # 已经打过补丁：不写盘、不报噪音，把体检结果带回去供启动器打印。
    return [pscustomobject]$health
}
# 主副本已打、部分副本被 pnpm 重装回退（硬链接被还原成 store 原版）：
# 直接把主副本内容同步过去，不再重跑锚点（锚点已被第一处替换消费）。
if ($clientText.Contains($PatchMarker)) {
    $synced = 0
    foreach ($extra in $unpatchedCopies) {
        try {
            $bak = $extra + $BackupSuffix
            if (-not (Test-Path -LiteralPath $bak)) { Copy-Item -LiteralPath $extra -Destination $bak -Force }
            Write-BreakingHardlink -Path $extra -Text $clientText
            $synced += 1
        } catch {
            Write-Line ("  [注意] 对话历史窗口：副本同步失败 {0}：{1}" -f $extra, $_.Exception.Message) 'DarkYellow'
        }
    }
    Write-Line ("  [已修] 对话历史窗口：同步 {0} 个运行期副本" -f $synced) 'Yellow'
    return [pscustomobject]@{ FixedItems = @("对话历史窗口副本同步：{0} 处" -f $synced) }
}
# ------------------------------------------------------------------ 升版 ---
# 检测到旧版（v1/v2 marker）补丁：先按 .dsh-orig 还原成上游原样，再按 v3 流程重打。
# 只还原含旧 marker 的文件；缺备份时拒绝升级（宁可停在旧版也不半打）。
if ($health.OldPatchPresent) {
    $upgradeList = @()
    foreach ($f in @($clientFile, $sourceFile)) {
        if ((Test-Path -LiteralPath $f) -and (Read-NormalizedText -Path $f).Contains($OldPatchMarker)) {
            $upgradeList += $f
        }
    }
    $missingBak = @($upgradeList | Where-Object { -not (Test-Path -LiteralPath ($_ + $BackupSuffix)) })
    if ($missingBak.Count -gt 0) {
        Write-Line ("  [失败] 对话历史窗口：检测到旧版补丁（v1/v2），但 {0} 缺少 .dsh-orig 备份，无法安全升级。" -f ($missingBak -join '、')) 'Yellow'
        Write-Line '         请先 -Restore 手动还原，再重跑本脚本按 v3 重打。' 'Yellow'
        return [pscustomobject]@{ Failed = $true; AnchorName = 'v1 升版/备份缺失'; AnchorHits = 0 }
    }
    if ($DryRun) {
        Write-Line ("  [DryRun] 对话历史窗口：检测到旧版补丁（v1/v2），将还原后按 v3 重打（maxMessages={0} minMessages={1} minTurns={2} jumpMin={3}；常驻预算 {4}MB）" -f `
            $MaxMessages, $MinMessages, $MinTurns, $JumpMinMessages, $ResidentMaxMB) 'Green'
        return [pscustomobject]@{ FixedItems = @() }
    }
    foreach ($f in $upgradeList) {
        $bak = $f + $BackupSuffix
        $bytes = [System.IO.File]::ReadAllBytes($bak)
        $dir  = Split-Path -Parent $f
        $temp = Join-Path $dir ('.{0}.dsh-rest-{1}' -f (Split-Path -Leaf $f), [Guid]::NewGuid().ToString('N'))
        [System.IO.File]::WriteAllBytes($temp, $bytes)
        Move-Item -LiteralPath $temp -Destination $f -Force
    }
    $upgradeNames = (($upgradeList | ForEach-Object { Split-Path -Leaf $_ }) | Sort-Object -Unique) -join '、'
    Write-Line ("  [升级] 对话历史窗口：已还原旧版补丁（{0}），按 v3 重新打补丁" -f $upgradeNames) 'Green'
    $clientText = Read-NormalizedText -Path $clientFile
    $health.Patched = $clientText.Contains($PatchMarker)
    $health.OldPatchPresent = $false
    $w = Get-CurrentWindow -Text $clientText
    $health.CurrentMaxMessages = $w.MaxMessages
    $health.CurrentMinMessages = $w.MinMessages
    $health.CurrentMinTurns    = $w.MinTurns
    $health.CurrentJumpMin     = $w.JumpMinMessages
    $health.ResidentMaxMB      = $(if ($null -eq $w.ResidentMaxBytes) { $null } else { [math]::Round($w.ResidentMaxBytes / 1MB, 2) })
}


$fixedItems = @()
$tab = "`t"

# ============================================================ 关键文件 A ===
# lib/client.js：运行期真正被浏览器加载的那份，打歪等于没修，故失败即中止。
$markerNote = "/* {0} 首屏历史窗口 maxMessages={1} minMessages={2} minTurns={3} jumpMin={4}；由 {5} 生成 */" -f `
    $PatchMarker, $MaxMessages, $MinMessages, $MinTurns, $JumpMinMessages, (Split-Path -Leaf $PSCommandPath)

$editA1Old = 'const HISTORY_PAGE_OPTIONS = \{\s*maxMessages:\s*\d+,\s*turnWindow:\s*\{\s*minMessages:\s*\d+,\s*minTurns:\s*\d+\s*\}\s*\};'
$editA1New = (
    'const HISTORY_PAGE_OPTIONS = {' + "`n" +
    $tab + $tab + "maxMessages: $MaxMessages," + "`n" +
    $tab + $tab + 'turnWindow: {' + "`n" +
    $tab + $tab + $tab + "minMessages: $MinMessages," + "`n" +
    $tab + $tab + $tab + "minTurns: $MinTurns" + "`n" +
    $tab + $tab + '}' + "`n" +
    $tab + $tab + '}; ' + $markerNote
)

# 只认 "...HISTORY_PAGE_OPTIONS.turnWindow," 后面那个 minMessages，不会误伤别处。
$editA2Old = '(\.\.\.HISTORY_PAGE_OPTIONS\.turnWindow,\s*)minMessages:\s*\d+'
$editA2New = '${1}minMessages: ' + $JumpMinMessages

# ── 常驻窗口预算相关的插入块 ────────────────────────────────────────────────
# 缩进用 «T» 占位再替换，避免 here-string 里的真实 Tab 在编辑/传输中被吞。
$residentBytes = $ResidentMaxMB * 1MB
$T = "`t"   # 真正的 TAB；下面把 here-string 里的 «T» 占位换成它

$blockConst = @'
«T»«T»/* «MARK» 常驻事件窗口字节预算 —— 超过即丢弃最老的一段，置 hasMore 让历史可拉回。
«T»«T» * 标定：实测 256K 上下文约对应 1.7MB 转录窗口（105 条事件）。
«T»«T» * 按字节而非条数封顶：条数与体量几乎不相关（6382 条会话 11.3MB，615 条会话 19.8MB）。
«T»«T» * 设为 0 即关闭常驻裁剪。 */
«T»«T»const DSH_RESIDENT_MAX_BYTES = «BYTES»;
«T»«T»const dshEntryBytes = (entry) => {
«T»«T»«T»try {
«T»«T»«T»«T»return JSON.stringify(entry)?.length ?? 0;
«T»«T»«T»} catch {
«T»«T»«T»«T»return 0;
«T»«T»«T»}
«T»«T»};
«T»«T»const dshSumBytes = (entries) => {
«T»«T»«T»let total = 0;
«T»«T»«T»for (const entry of entries) total += dshEntryBytes(entry);
«T»«T»«T»return total;
«T»«T»};
«T»«T»/** «MARK» — 从任意 entry（transient/durable）中提取 turn id，供 turn 对齐裁剪使用。 */
«T»«T»const dshTurnOf = (entry) => {
«T»«T»«T»const data = entry?.event?.data;
«T»«T»«T»if (data === void 0 || data === null) return -1;
«T»«T»«T»if (typeof data.turn === "number") return data.turn;
«T»«T»«T»return -1;
«T»«T»};
'@
$blockConst = $blockConst.TrimEnd("`n") -replace "`r`n", "`n"
$blockConst = $blockConst.Replace('«T»', $T).Replace('«MARK»', $PatchMarker).Replace('«BYTES»', "$residentBytes")

$blockTrim = @'
«T»«T»/**
«T»«T» * «MARK» — 常驻字节超过预算时，从最老一端丢到 floor(预算 × 0.7)，并置 hasMore。
«T»«T» * materialize 只在超预算时才走，属冷路径。
«T»«T» * v2：丢光「最后一条以外」的全部条目仍压不到 floor 以下 → 尾部自身超重
«T»«T» *     （巨型输出），放弃本次裁剪，避免每次 append 都重丢用户拉回的旧页。
«T»«T» * v3：流式巨型输出实为多条小 transient 行，尾部单条不超重，v2 守卫不触发；
«T»«T» *     而「加载更早」正把页 prepend 到最老端、裁剪恰从最老端丢 → 拉回即被裁。
«T»«T» *     故显式加载（prepend）后置 dshTrimSuspended 停用裁剪，直到整页 replace
«T»«T» *     （重开会话/重建历史）恢复。字节预算只管被动累积，不抢用户主动历史。
«T»«T» * v4A：activeAttempt 或 retainedAttempt 存在时暂停裁剪——长 CoT 期间每 chunk
«T»«T» *     都触发 trim、裁剪速度远快于 transient 累积速度，历史被逐轮啃光。
«T»«T» * v4B：turn 对齐裁剪——在要丢的边界向前回溯到 turn 边界，保证不会把一个 turn
«T»«T» *     从中间劈开。
«T»«T» * @param maxBytes - 常驻字节预算；<= 0 关闭裁剪。
«T»«T» * @returns 新的最老事件；未裁剪时返回 null。
«T»«T» */
«T»«T»trimResident(maxBytes) {
«T»«T»«T»if (this.dshTrimSuspended) return null;
«T»«T»«T»// v4A（v4.1 修正）：流式暂停守卫已上移 Session 层 trimResidentWindow。
«T»«T»«T»// v4 初版在此写 this.activeAttempt/this.retainedAttempt，但这两个字段只存在于
«T»«T»«T»// Session.assistantStream（ClientAssistantStream），eventSource 上恒为 undefined，
«T»«T»«T»// 守卫永不触发 → 方案 A 形同虚设。现由 Session 层在调用前判断，本方法只负责
«T»«T»«T»// 超预算 → 按 turn 对齐裁剪，单一职责。
«T»«T»«T»if (maxBytes <= 0 || this.residentBytes <= maxBytes) return null;
«T»«T»«T»const entries = materialize(this.window);
«T»«T»«T»if (entries.length <= 1) return null;
«T»«T»«T»const floorBytes = Math.floor(maxBytes * .7);
«T»«T»«T»let drop = 0;
«T»«T»«T»let freed = 0;
«T»«T»«T»while (drop < entries.length - 1 && freed < this.residentBytes - floorBytes) {
«T»«T»«T»«T»freed += dshEntryBytes(entries[drop]);
«T»«T»«T»«T»drop += 1;
«T»«T»«T»}
«T»«T»«T»// v2：未达标（丢光可丢条目仍超 floor）→ 尾部自身超重，放弃裁剪。
«T»«T»«T»// 否则每次 append 都会把「加载更早」拉回的旧页再次丢弃，页面抖动且永远看不到旧内容。
«T»«T»«T»if (freed < this.residentBytes - floorBytes) return null;
«T»«T»«T»if (drop <= 0) return null;
«T»«T»«T»// v4B：turn 对齐裁剪——保证不会把一个 turn 从中间劈开。
«T»«T»«T»if (drop >= 1) {
«T»«T»«T»«T»const dropTurn = dshTurnOf(entries[drop - 1]);
«T»«T»«T»«T»let aligned = drop;
«T»«T»«T»«T»while (aligned > 0 && dshTurnOf(entries[aligned - 1]) === dropTurn) aligned -= 1;
«T»«T»«T»«T»if (aligned > 0 && aligned < entries.length - 1) {
«T»«T»«T»«T»«T»drop = aligned;
«T»«T»«T»«T»«T»freed = 0;
«T»«T»«T»«T»«T»for (let i = 0; i < drop; i++) freed += dshEntryBytes(entries[i]);
«T»«T»«T»«T»}
«T»«T»«T»}
«T»«T»«T»const kept = entries.slice(drop);
«T»«T»«T»this.window = leaf(kept);
«T»«T»«T»this.residentBytes = dshSumBytes(kept);
«T»«T»«T»this.publish(true, {
«T»«T»«T»«T»kind: "replace",
«T»«T»«T»«T»entries: kept
«T»«T»«T»});
«T»«T»«T»return kept[0];
«T»«T»}
'@
$blockTrim = $blockTrim.TrimEnd("`n") -replace "`r`n", "`n"
$blockTrim = $blockTrim.Replace('«T»', $T).Replace('«MARK»', $PatchMarker)

# Session 类成员在 3 个 TAB 处，这里按 3 层基准排版；
# 锚点连同行首缩进一起吃掉，避免原缩进残留在插入块前面。
$blockSession = @'
«T»«T»«T»/**
«T»«T»«T» * «MARK» — DSH 常开时历史会随对话工作源源不断流进来，窗口无上限；
«T»«T»«T» * 这里给常驻窗口封顶，丢弃的旧内容可经「加载更早历史」或右侧轮次导航条拉回。
«T»«T»«T» */
«T»«T»«T»trimResidentWindow() {
«T»«T»«T»«T»// «MARK» v4A（v4.1 修正作用域）：流式输出期间暂停裁剪。
«T»«T»«T»«T»// v4 初版把守卫写进了 MutableSessionEventSource.trimResident，而 activeAttempt/
«T»«T»«T»«T»// retainedAttempt 只存在于 Session.assistantStream（ClientAssistantStream），
«T»«T»«T»«T»// eventSource 上这两个字段恒为 undefined，守卫永不触发 → 方案 A 形同虚设。
«T»«T»«T»«T»// 修正：守卫必须在 Session 层判断（this 能同时看到 assistantStream 与 eventSource）。
«T»«T»«T»«T»// 流式期间（activeAttempt 或 retainedAttempt 非空）完全跳过 trim；
«T»«T»«T»«T»// 流式结束（settlement/abandonment 替换 transient 为 durable）后照常 trim，
«T»«T»«T»«T»// 一次裁到位。dshTrimSuspended（「加载更早」置位）语义保留。
«T»«T»«T»«T»if (this.assistantStream !== void 0 && (this.assistantStream.activeAttempt !== void 0 || this.assistantStream.retainedAttempt !== void 0)) return;
«T»«T»«T»«T»const head = this.eventSource.trimResident(DSH_RESIDENT_MAX_BYTES);
«T»«T»«T»«T»if (head === null || head === void 0) return;
«T»«T»«T»«T»this.baseSeq = SessionLogOffset(head.event.seq);
«T»«T»«T»«T»this.hasMore = true;
«T»«T»«T»«T»// «MARK» v4.2：同步回拨网关层一等游标。RemoteJournalStream.prepend 会把
«T»«T»«T»«T»// 「不早于 firstCursor」的条目整体过滤成空页（accepted = entries.filter(
«T»«T»«T»«T»// first(entry) < this.firstCursor)），裁剪只回拨渲染层 baseSeq、不动网关层
«T»«T»«T»«T»// firstCursor 时，loadOlder/loadThrough 拉回的页全部被过滤成空页 ——
«T»«T»«T»«T»// 表现为「加载更早」点了没反应，刷新重建 Session 后才恢复。回拨后网关
«T»«T»«T»«T»// 协议恢复自洽：firstCursor 与本流窗口首条一致，prepend 只滤真正重复的
«T»«T»«T»«T»// 条目。events 尚未建立（早期生命周期）时跳过，等待 open() 正常初始化。
«T»«T»«T»«T»if (this.events !== void 0) this.events.firstCursor = SessionLogOffset(head.event.seq);
«T»«T»«T»«T»this.notifier.markDirty();
«T»«T»«T»}
'@
$blockSession = $blockSession.TrimEnd("`n") -replace "`r`n", "`n"
$blockSession = $blockSession.Replace('«T»', $T).Replace('«MARK»', $PatchMarker)

$editsA = @(
    @{ Name = '初始历史窗口';       Old = $editA1Old; New = $editA1New },
    @{ Name = '跳转翻页窗口';       Old = $editA2Old; New = $editA2New },
    @{ Name = '常驻预算常量与辅助'; Old = 'const HISTORY_PAGE_OPTIONS = \{'; New = $blockConst + "`n" + $T + $T + 'const HISTORY_PAGE_OPTIONS = {' },
    @{ Name = '常驻字节字段';       Old = 'window = leaf\(\[\]\);'; New = 'window = leaf([]);' + "`n" + $T + $T + $T + 'residentBytes = 0;' + "`n" + $T + $T + $T + 'dshTrimSuspended = false;' },
    @{ Name = 'replace 字节记账';   Old = 'replace\(entries, hasMore\) \{\s*this\.window = leaf\(entries\);'; New = 'replace(entries, hasMore) {' + "`n" + $T + $T + $T + $T + 'this.window = leaf(entries);' + "`n" + $T + $T + $T + $T + 'this.residentBytes = dshSumBytes(entries);' + "`n" + $T + $T + $T + $T + 'this.dshTrimSuspended = false;' },
    @{ Name = 'prepend 字节记账';   Old = 'prepend\(entries, hasMore\) \{\s*this\.window = concat\(leaf\(entries\), this\.window\);'; New = 'prepend(entries, hasMore) {' + "`n" + $T + $T + $T + $T + 'this.window = concat(leaf(entries), this.window);' + "`n" + $T + $T + $T + $T + 'this.residentBytes += dshSumBytes(entries);' + "`n" + $T + $T + $T + $T + 'this.dshTrimSuspended = true;' },
    @{ Name = 'append 字节记账';    Old = 'append\(entry\) \{\s*const entries = \[entry\];\s*this\.window = concat\(this\.window, leaf\(entries\)\);'; New = 'append(entry) {' + "`n" + $T + $T + $T + $T + 'const entries = [entry];' + "`n" + $T + $T + $T + $T + 'this.window = concat(this.window, leaf(entries));' + "`n" + $T + $T + $T + $T + 'this.residentBytes += dshEntryBytes(entry);' },
    @{ Name = 'settle 字节重算';    Old = 'this\.window = leaf\(entries\);\s*this\.publish\(this\.snapshot\.hasMore, \{\s*kind: "settle-assistant"'; New = 'this.window = leaf(entries);' + "`n" + $T + $T + $T + $T + 'this.residentBytes = dshSumBytes(entries);' + "`n" + $T + $T + $T + $T + 'this.publish(this.snapshot.hasMore, {' + "`n" + $T + $T + $T + $T + $T + 'kind: "settle-assistant"' },
    @{ Name = 'trimResident 方法';  Old = '(\t\t\t)publish\(hasMore, change\) \{'; New = $blockTrim + "`n" + '${1}publish(hasMore, change) {' },
    @{ Name = 'Session 裁剪方法';   Old = '\t*/\*\* Prepend one stream-validated history page\. \*/'; New = $blockSession + "`n" + $T + $T + $T + '/** Prepend one stream-validated history page. */' },
    @{ Name = 'appendLive 调用';    Old = 'this\.eventSource\.append\(entry\);\s*this\.observeSubmissionEvent\(event\);'; New = 'this.eventSource.append(entry);' + "`n" + $T + $T + $T + $T + 'this.trimResidentWindow();' + "`n" + $T + $T + $T + $T + 'this.observeSubmissionEvent(event);' },
    @{ Name = 'transient 调用';     Old = 'this\.eventSource\.append\(result\.entry\);\s*this\.notifier\.markDirty\(\);'; New = 'this.eventSource.append(result.entry);' + "`n" + $T + $T + $T + $T + $T + 'this.trimResidentWindow();' + "`n" + $T + $T + $T + $T + $T + 'this.notifier.markDirty();' }
)

$workingA = $clientText
foreach ($edit in $editsA) {
    $hits = ([regex]::Matches($workingA, $edit.Old)).Count
    if ($hits -ne 1) {
        Write-Line ("  [失败] 对话历史窗口：锚点「{0}」在 {1} 中命中 {2} 次（应为 1 次）" -f `
            $edit.Name, $clientRel, $hits) 'Yellow'
        Write-Line '         上游结构可能已变，已放弃全部改动，文件未修改。' 'Yellow'
        return [pscustomobject]@{ Failed = $true; AnchorName = $edit.Name; AnchorHits = $hits }
    }
    # 必须用字符串重载：只有它才会把替换串里的 ${1} 当捕获组展开。
    # MatchEvaluator 重载返回的字面量会被原样写入（曾因此把 "${1}minMessages: 40" 写进内核）。
    $workingA = [regex]::Replace($workingA, $edit.Old, $edit.New)
    $fixedItems += ('{0} → {1}' -f $edit.Name, $clientRel)
}

# 落盘前先在内存里复核：宁可一个字节都不写，也不要留下半打状态。
# 除了首屏窗口的四个值，还要确认常驻裁剪的各个符号都真的进去了。
$preview = Get-CurrentWindow -Text $workingA
if (-not $workingA.Contains($PatchMarker) -or $preview.MaxMessages -ne $MaxMessages -or
    $preview.MinMessages -ne $MinMessages -or $preview.MinTurns -ne $MinTurns -or
    $preview.JumpMinMessages -ne $JumpMinMessages) {
    Write-Line ('  [失败] 对话历史窗口：内存复核不符（max={0} min={1} turns={2} jump={3}），已放弃写入，文件未修改。' -f `
        $preview.MaxMessages, $preview.MinMessages, $preview.MinTurns, $preview.JumpMinMessages) 'Yellow'
    return [pscustomobject]@{ Failed = $true; AnchorName = '内存复核'; AnchorHits = 0 }
}

$required = @(
    "const DSH_RESIDENT_MAX_BYTES = $residentBytes;",
    'residentBytes = 0;',
    'trimResident(maxBytes) {',
    'trimResidentWindow() {',
    'this.residentBytes += dshEntryBytes(entry);',
    'this.residentBytes = dshSumBytes(entries);',
    'if (freed < this.residentBytes - floorBytes) return null;',
    ('residentBytes = 0;' + "`n" + $T + $T + $T + 'dshTrimSuspended = false;'),
    'this.dshTrimSuspended = false;',
    'this.dshTrimSuspended = true;',
    'if (this.dshTrimSuspended) return null;',
    'this.events.firstCursor = SessionLogOffset(head.event.seq);'
)
foreach ($needle in $required) {
    if (-not $workingA.Contains($needle)) {
        Write-Line ("  [失败] 常驻裁剪复核：缺少「{0}」，已放弃写入，文件未修改。" -f $needle) 'Yellow'
        return [pscustomobject]@{ Failed = $true; AnchorName = "常驻裁剪复核/$needle"; AnchorHits = 0 }
    }
}

# 语法复核：改动全是文本替换，最怕拼出一个能匹配锚点却不能解析的 JS。
# 用 vm.SourceTextModule 做纯解析（不执行）；探针失效时降级 node --check，双门都死才拦。
# v4.2.1：新增探针自检——用上游 .dsh-orig 先跑一遍，原始文件都过不了说明是探针问题
# 而非补丁文本问题，此时降级 node --check 而不是直接拦（v4.2 首次部署即栽在这）。
function Test-JsParses {
    param([string]$Text, [switch]$UseNodeCheck)
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('dsh-parse-{0}.mjs' -f [Guid]::NewGuid().ToString('N'))
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($tmp, $Text, $utf8NoBom)
    try {
        if ($UseNodeCheck) {
            # 降级路径：node --check 纯语法检查（本机验证对 ESM 也放行）。
            $out = & node.exe --check $tmp 2>&1
            $msg = (($out | ForEach-Object { "$_" }) | Select-Object -First 3) -join ' '
            return [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Message = $msg }
        }
        # v4.2.1：probe 落盘 .cjs 再调用，不用 node -e 传内联脚本。
        # 踩坑：Windows PowerShell 5.1 把含内嵌双引号的参数传给原生 exe 时引号错拆，
        # node 收到残缺的 -e 脚本报 [eval]:1 → 探针假死，正确补丁被语法门永久拦截
        # （v4.2 首次部署即被拦，文件安全回停在未打补丁态；探针对 .dsh-orig 同样报错可证）。
        $probeFile = Join-Path ([System.IO.Path]::GetTempPath()) 'dsh-jsparse-probe.cjs'
        if (-not (Test-Path -LiteralPath $probeFile)) {
            $probeSrc = 'const fs=require("fs"),vm=require("vm");try{new vm.SourceTextModule(fs.readFileSync(process.argv[1],"utf8"));process.exit(0)}catch(e){console.error(e.message);process.exit(1)}'
            [System.IO.File]::WriteAllText($probeFile, $probeSrc, $utf8NoBom)
        }
        $out = & node.exe --experimental-vm-modules $probeFile $tmp 2>&1
        $msg = (($out | ForEach-Object { "$_" }) | Select-Object -First 3) -join ' '
        return [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Message = $msg }
    } catch {
        return [pscustomobject]@{ Ok = $false; Message = $_.Exception.Message }
    } finally {
        if (Test-Path -LiteralPath $tmp) { [System.IO.File]::Delete($tmp) }
    }
}

$parseProbe = Test-JsParses -Text $workingA
if (-not $parseProbe.Ok) {
    # 探针自检：对未改动的上游备份跑一遍。原始文件都解析不了 → 探针在本机失效，
    # 降级 node --check 复核；node --check 也过不了才真拦。
    $selfCheck = $null
    if (Test-Path -LiteralPath ($clientFile + $BackupSuffix)) {
        $selfCheck = Test-JsParses -Text ([System.IO.File]::ReadAllText($clientFile + $BackupSuffix))
    }
    if ($null -ne $selfCheck -and -not $selfCheck.Ok) {
        $check2 = Test-JsParses -Text $workingA -UseNodeCheck
        if ($check2.Ok) {
            Write-Line ('  [注意] vm.SourceTextModule 探针在本机失效（对上游原样同样报错：{0}），已降级 node --check 复核通过。' -f $parseProbe.Message) 'DarkYellow'
            $parseProbe = $check2
        } else {
            $parseProbe = $check2
        }
    }
}
if (-not $parseProbe.Ok) {
    Write-Line ("  [失败] 改动后的 {0} 无法解析：{1}" -f $clientRel, $parseProbe.Message) 'Red'
    Write-Line '         已放弃写入，文件未修改。' 'Red'
    return [pscustomobject]@{ Failed = $true; AnchorName = 'JS 语法复核'; AnchorHits = 0 }
}

if ($DryRun) {
    Write-Line ("  [DryRun] 对话历史窗口：将改 {0}（maxMessages={1} minMessages={2} minTurns={3} jumpMin={4}；常驻预算 {5}MB）" -f `
        $clientRel, $MaxMessages, $MinMessages, $MinTurns, $JumpMinMessages, $ResidentMaxMB) 'Green'
    return [pscustomobject]@{ FixedItems = @() }
}

if (-not (Test-Path -LiteralPath ($clientFile + $BackupSuffix))) {
    Copy-Item -LiteralPath $clientFile -Destination ($clientFile + $BackupSuffix) -Force
}

Write-BreakingHardlink -Path $clientFile -Text $workingA

# 其余运行期副本逐个落盘（各自有独立 inode，只有全部改到浏览器才一定拿到补丁）。
$extraWritten = 0
foreach ($extra in @($targetFiles | Where-Object { $_ -ne $clientFile })) {
    try {
        if ((Read-NormalizedText -Path $extra).Contains($PatchMarker)) { continue }
        $bak = $extra + $BackupSuffix
        if (-not (Test-Path -LiteralPath $bak)) { Copy-Item -LiteralPath $extra -Destination $bak -Force }
        Write-BreakingHardlink -Path $extra -Text $workingA
        $extraWritten += 1
    } catch {
        Write-Line ("  [注意] 对话历史窗口：副本写入失败 {0}：{1}" -f $extra, $_.Exception.Message) 'DarkYellow'
    }
}
if ($extraWritten -gt 0) {
    Write-Line ("  [已修] 对话历史窗口：同步 {0} 个运行期副本" -f $extraWritten) 'Yellow'
    $fixedItems += ('运行期副本同步：{0} 处' -f $extraWritten)
}

# 写完立刻复核：值必须真的进去了，且硬链接必须只剩自己。
$verifyA = Read-NormalizedText -Path $clientFile
$vw = Get-CurrentWindow -Text $verifyA
if (-not $verifyA.Contains($PatchMarker) -or $vw.MaxMessages -ne $MaxMessages -or
    $vw.MinMessages -ne $MinMessages -or $vw.MinTurns -ne $MinTurns -or
    $vw.JumpMinMessages -ne $JumpMinMessages) {
    Write-Line ('  [失败] 对话历史窗口：写入后复核不符（实际 max={0} min={1} turns={2} jump={3}），可 -Restore 回滚' -f `
        $vw.MaxMessages, $vw.MinMessages, $vw.MinTurns, $vw.JumpMinMessages) 'Red'
    return [pscustomobject]@{ Failed = $true; AnchorName = '写入后复核'; AnchorHits = 0 }
}

# ============================================================ 源码文件 B ===
# 非运行期，仅为让可读源码与实际行为一致；失配只提示，不影响关键路径。
if (Test-Path -LiteralPath $sourceFile) {
    $sourceText = Read-NormalizedText -Path $sourceFile
    if (-not $sourceText.Contains($PatchMarker)) {
        $editsB = @(
            @{ Name = 'PAGE_MESSAGES';         Old = 'export const PAGE_MESSAGES = \d+;';            New = "export const PAGE_MESSAGES = $MinMessages;" },
            @{ Name = 'JUMP_PAGE_MESSAGES';    Old = 'export const JUMP_PAGE_MESSAGES = \d+;';       New = "export const JUMP_PAGE_MESSAGES = $JumpMinMessages;" },
            @{ Name = 'HISTORY_PAGE_OPTIONS';  Old = 'const HISTORY_PAGE_OPTIONS = \{ maxMessages: \d+, turnWindow: \{ minMessages: PAGE_MESSAGES, minTurns: \d+ \} \};'
                                                   New = "const HISTORY_PAGE_OPTIONS = { maxMessages: $MaxMessages, turnWindow: { minMessages: PAGE_MESSAGES, minTurns: $MinTurns } }; $markerNote" }
        )
        $workingB = $sourceText
        $bOk = $true
        foreach ($edit in $editsB) {
            $hits = ([regex]::Matches($workingB, $edit.Old)).Count
            if ($hits -ne 1) { $bOk = $false; Write-Line ("  [注意] 源码同步：锚点「{0}」命中 {1} 次，跳过源码同步（不影响运行）" -f $edit.Name, $hits) 'DarkYellow'; break }
            $workingB = [regex]::Replace($workingB, $edit.Old, $edit.New)
        }
        if ($bOk) {
            if (-not (Test-Path -LiteralPath ($sourceFile + $BackupSuffix))) {
                Copy-Item -LiteralPath $sourceFile -Destination ($sourceFile + $BackupSuffix) -Force
            }
            Write-BreakingHardlink -Path $sourceFile -Text $workingB
            Write-Line ("  [已修] 对话历史窗口：源码同步 {0}" -f $sourceRel) 'Yellow'
        }
    }
}

# ------------------------------------------------------------------ 自证 ---
$shared = @(Get-StoreSharedLinks -Path $clientFile)
if ($shared.Count -gt 0) {
    Write-Line ("  [!!] {0} 仍与 pnpm store 共享硬链接（会连带改坏其他项目）：" -f $clientRel) 'Red'
    foreach ($p in $shared) { Write-Line ("         · {0}" -f $p) 'DarkGray' }
} else {
    Write-Line ("  硬链接自检通过：{0} 未挂在 pnpm store 下，store 未被污染" -f $clientRel) 'DarkGray'
}

Write-Line ("  [已修] 对话历史窗口已缩小：首屏 maxMessages {2}→{0}，minMessages {5}→{1}，minTurns {6}→{3}，跳转翻页 {7}→{4}" -f `
    $MaxMessages, $MinMessages, $health.CurrentMaxMessages, $MinTurns, $JumpMinMessages, $health.CurrentMinMessages, `
    $health.CurrentMinTurns, $health.CurrentJumpMin) 'Yellow'
if ($ResidentMaxMB -gt 0) {
    Write-Line ("  [已修] 常驻窗口已封顶 {0}MB（≈256K 上下文）：DSH 常开时历史涨过此值即丢弃最老的一段，" -f $ResidentMaxMB) 'Yellow'
    Write-Line '         顶部的「加载更早历史」和右侧轮次导航条仍可把内容拉回来。' 'DarkGray'
    Write-Line '         v3：点过「加载更早」/导航跳转后，本窗口停用自动裁剪；重开会话或刷新后恢复。' 'DarkGray'
} else {
    Write-Line '  [注意] 常驻窗口裁剪已关闭（-ResidentMaxMB 0），DSH 常开时历史仍会无限增长。' 'Yellow'
}
Write-Line '         浏览器端需硬刷新（Ctrl+F5）才会加载新的前端代码。' 'DarkGray'

# 体检字段按打完补丁后的真实状态重算：$health 是打补丁前算的，直接用会报"未修"。
# 这里先算好，后面的同步逻辑也需要用它覆盖其他候选路径。
$finalText = Read-NormalizedText -Path $clientFile

# ── 同步到其他候选路径 ────────────────────────────────────────────────────
# 若 runtime require.resolve 命中了工作区以外的副本（全局 npm dsh 内嵌、profile 独立安装），
# 这里把刚打好的 client.js 同步过去，避免补丁只在 workspace pnpm 树、实际运行用不上。
# 幂等：marker 已存在则跳过，不覆盖已同步的副本。
$pairs = @(
    @{ Root = $workspaceRoot;   Tag = 'workspace-pnpm' },
    @{ Root = $globalNpmRoot;   Tag = 'global-npm-dsh' },
    @{ Root = $profileRoot;     Tag = 'profile-node-modules' }
) | Where-Object { $_ -and $_.Root -and (Test-Path -LiteralPath (Join-Path $_.Root $clientRel)) }

foreach ($p in $pairs) {
    $target = Join-Path $p.Root $clientRel
    if ($target -ieq $clientFile) { continue }   # 主路径就是目标，跳过
    $tText = Read-NormalizedText -Path $target
    if ($tText.Contains($PatchMarker)) {
        Write-Line ("  [已同步] {0} 已是补丁版本 → {1}" -f $p.Tag, $target) 'DarkGray'
        continue
    }
    if (-not (Test-Path -LiteralPath ($target + $BackupSuffix))) {
        Copy-Item -LiteralPath $target -Destination ($target + $BackupSuffix) -Force
    }
    Write-BreakingHardlink -Path $target -Text $finalText
    Write-Line ("  [同步] {0} → {1}" -f $p.Tag, $target) 'Yellow'
}

# 体检字段按打完补丁后的真实状态重算：$health 是打补丁前算的，直接用会报"未修"。
$finalText = Read-NormalizedText -Path $clientFile
$fw = Get-CurrentWindow -Text $finalText
return [pscustomobject]@{
    FixedItems          = $fixedItems
    Patched             = $true
    CurrentMaxMessages  = $fw.MaxMessages
    CurrentMinMessages  = $fw.MinMessages
    CurrentMinTurns     = $fw.MinTurns
    CurrentJumpMin      = $fw.JumpMinMessages
    ResidentMaxMB       = $ResidentMaxMB
    BackupExists        = (Test-Path -LiteralPath ($clientFile + $BackupSuffix))
}
