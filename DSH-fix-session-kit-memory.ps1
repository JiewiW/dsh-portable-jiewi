<#
    DSH-fix-session-kit-memory.ps1

    用途：幂等停用 dsh-session-kit 的记忆功能，只保留它的会话管理/归档/任务/话题导航。
    由 DSH.ps1 启动器在每次启动时自动调用（见 -Silent）。

    为什么需要停用：
      session-kit 的 registerMemoryTools 会注册 memory_search / memory_read，与
      dsh-auto-memory 的同名工具撞车。DSH 对重名工具直接抛
      tool "memory_read" is already registered，于是：
        registerMemoryTools 抛错 → installMemoryFeature 返回 undefined
        → index.js 的 if (memoryStore !== undefined) 把 installTaskFeature 整个跳过
        → /dsh-session-kit/tasks 404（任务档案打不开）
      该异常被 ctx.logger 吞掉，表面只看到"任务打不开"，根因要读源码才找得到。
      历史上（2026-09-29）曾手工改过安装副本，2026-10-05 升级到 5.0.0 / 5.0.1 时
      整包被 pnpm 覆盖，补丁丢失、故障复发。故改为可重跑的脚本。

    停用范围（四处，与 2026-09-29 的手工改动一致）：
      1. 记忆工具注册（memory_add/stop/search/read/update/relate）—— 撞名的根源
      2. 记忆引导段 installMemoryGuideSection —— 工具没了再引导会误导模型
      3. 自动蒸馏 queueDistill —— 与 auto-memory 的沉淀重复，且各写各的库
      4. 每轮召回 injectRecall —— 同上，避免双份记忆注入
      保留：MemoryStore 本体与三条 HTTP 路由，任务档案共用同一 SQLite，
            记忆面板仍可打开只读查看（侧边栏入口不动）。

    开关：环境变量 DSH_SESSION_KIT_MEMORY_TOOLS
      '0'（DSH.ps1 默认）= 停用；其它值/未设 = 保持原样（两边都开，会再次撞名）。
      注意该变量必须由补丁读，插件上游并不认它。

    幂等性：以 marker 注释 DSH-PATCH:session-kit-memory-off 判重，重复执行不改文件。
    升级安全：补丁锚点取内容特征（非行号），pnpm 升级覆盖后重跑即恢复。
    回滚：首次打补丁前备份为 lib\memory.js.dsh-orig，用 -Restore 还原。

    用法：
      .\DSH-fix-session-kit-memory.ps1                    # 打补丁（幂等）
      .\DSH-fix-session-kit-memory.ps1 -Status            # 只读体检，不写盘
      .\DSH-fix-session-kit-memory.ps1 -Restore           # 从 .dsh-orig 还原
      .\DSH-fix-session-kit-memory.ps1 -Silent            # 供启动器调用，不打印
#>
[CmdletBinding()]
param(
    [string]$ProfileRoot = (Join-Path $env:USERPROFILE '.dsh\profiles\web'),
    [switch]$Silent,
    [switch]$Restore,
    [switch]$Status
)

$ErrorActionPreference = 'Stop'

# 补丁标记：判重与体检都靠它。改这里必须同步改下面的注释文本。
$PatchMarker = 'DSH-PATCH:session-kit-memory-off'
# 停用开关的环境变量名与"停用"取值。插件上游不认该变量，只有本补丁读它。
$MemorySwitchName = 'DSH_SESSION_KIT_MEMORY_TOOLS'
$MemorySwitchOffValue = '0'

$PluginName = 'dsh-session-kit'
$AutoMemoryName = '@a9i5k4/dsh-auto-memory'
$LibRelative = 'node_modules\{0}\lib' -f $PluginName
$MemoryFile = 'memory.js'
$BackupSuffix = '.dsh-orig'

# 本脚本只碰这一个文件；client.js / index.js 一律不动（保留记忆面板与侧边栏入口）。
$TargetFile = Join-Path (Join-Path $ProfileRoot $LibRelative) $MemoryFile
$BackupFile = $TargetFile + $BackupSuffix

function Write-Line {
    param([string]$Text, [string]$Color = 'Gray')
    if (-not $Silent) { Write-Host $Text -ForegroundColor $Color }
}

# 统一按 LF 读入：插件文件是 LF，若按 Windows 默认做 CRLF 归一，
# 锚点串会与文件内容对不上，补丁会静默失败。
function Read-NormalizedText {
    param([string]$Path)
    return ([System.IO.File]::ReadAllText($Path)) -replace "`r`n", "`n"
}

# 插件文件无 BOM，回写必须保持一致，否则会改变文件指纹、也让后续判重逻辑失真。
function Write-NormalizedText {
    param([string]$Path, [string]$Text)
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Text, $utf8NoBom)
}

function Get-PackageVersion {
    param([string]$PackageName)
    $packageJson = Join-Path (Join-Path $ProfileRoot 'node_modules') (Join-Path $PackageName 'package.json')
    if (-not (Test-Path -LiteralPath $packageJson)) { return $null }
    try {
        return (Get-Content -LiteralPath $packageJson -Raw -Encoding UTF8 | ConvertFrom-Json).version
    } catch {
        return $null
    }
}

# ---------------------------------------------------------------- 体检 ---
$health = [ordered]@{
    PluginInstalled     = Test-Path -LiteralPath $TargetFile
    SessionKitVersion   = Get-PackageVersion -PackageName $PluginName
    AutoMemoryVersion   = Get-PackageVersion -PackageName $AutoMemoryName
    MemoryToolsDisabled = $false
    SwitchValue         = $env:DSH_SESSION_KIT_MEMORY_TOOLS
    BackupExists        = Test-Path -LiteralPath $BackupFile
}

if (-not $health.PluginInstalled) {
    if ($Status) {
        Write-Line ("  [跳过] {0} 未安装，无需处理" -f $PluginName) 'DarkYellow'
        return [pscustomobject]$health
    }
    Write-Line ("  [跳过] session-kit 记忆停用：未找到 {0}" -f $TargetFile) 'DarkYellow'
    return [pscustomobject]$health
}

$currentText = Read-NormalizedText -Path $TargetFile
$health.MemoryToolsDisabled = $currentText.Contains($PatchMarker)

# ---------------------------------------------------------------- 还原 ---
if ($Restore) {
    if (-not (Test-Path -LiteralPath $BackupFile)) {
        Write-Line ("  [失败] 没有备份 {0}，无法还原" -f $BackupFile) 'Yellow'
        return [pscustomobject]$health
    }
    Copy-Item -LiteralPath $BackupFile -Destination $TargetFile -Force
    Write-Line ("  [已还原] {0} ← {1}" -f $MemoryFile, (Split-Path $BackupFile -Leaf)) 'Yellow'
    return [pscustomobject]@{ FixedItems = @("$PluginName 记忆功能已还原（记忆工具重新启用，会与 auto-memory 撞名）") }
}

# ---------------------------------------------------------------- 体检模式 ---
if ($Status) {
    return [pscustomobject]$health
}

# ---------------------------------------------------------------- 开关判定 ---
# 启动器把开关设为 '0' 表示停用；设成别的值或不设表示"保持原样"（两边都开）。
if ($health.SwitchValue -ne $MemorySwitchOffValue) {
    Write-Line ("  [跳过] session-kit 记忆停用：{0} 未设为 '{1}'（当前 {2}），保持原样" -f `
        $MemorySwitchName, $MemorySwitchOffValue, $(if ($null -eq $health.SwitchValue) { '未设置' } else { "'" + $health.SwitchValue + "'" })) 'DarkYellow'
    return [pscustomobject]$health
}

# ---------------------------------------------------------------- 判重 ---
if ($health.MemoryToolsDisabled) {
    # 已经打过补丁：不写盘、不报噪音，但把体检结果带回去供启动器打印。
    return [pscustomobject]$health
}

# ---------------------------------------------------------------- 打补丁 ---
$fixedItems = @()

# 锚点 1：MemoryStore 构造之后插入开关常量。
$anchorStoreCtor = @'
  const store = new MemoryStore(ctx, options);
'@
$anchorStoreCtor = $anchorStoreCtor -replace "`r`n", "`n"

$insertAfterStoreCtor = @'

  /* DSH-PATCH:session-kit-memory-off — 记忆工具/引导段/自动蒸馏/每轮召回统一停用。
     原因：本插件的 memory_search / memory_read 与 dsh-auto-memory 同名，DSH 对重名工具
     直接抛 tool "memory_read" is already registered；registerMemoryTools 抛错会让
     installMemoryFeature 返回 undefined，进而连累 index.js 的
     if (memoryStore !== undefined) 跳过 installTaskFeature（表现为任务档案 404）。
     开关：启动器 DSH.ps1 默认设 DSH_SESSION_KIT_MEMORY_TOOLS=0；设为其它值可临时开回。
     保留：MemoryStore 与三条 HTTP 路由，任务档案共用同一 SQLite，记忆面板仍可只读查看。
     本补丁由 <DSH_ROOT>\DSH-fix-session-kit-memory.ps1 生成，升级覆盖后重跑即可恢复。 */
  const memoryToolsEnabled = process.env.DSH_SESSION_KIT_MEMORY_TOOLS !== '0';
'@
$insertAfterStoreCtor = $insertAfterStoreCtor -replace "`r`n", "`n"

# 锚点 2：工具注册 + 引导段，整体包进条件分支。
$anchorToolsBlock = @'
  const tools = ctx.get?.('tools', false);
  if (typeof tools?.register === 'function') ctx.effect(() => registerMemoryTools(ctx, store, tools), `${PLUGIN_NAME}: memory tools`);
  installMemoryGuideSection(ctx);
'@
$anchorToolsBlock = $anchorToolsBlock -replace "`r`n", "`n"

$replacementToolsBlock = @'
  if (memoryToolsEnabled) {
    const tools = ctx.get?.('tools', false);
    if (typeof tools?.register === 'function') ctx.effect(() => registerMemoryTools(ctx, store, tools), `${PLUGIN_NAME}: memory tools`);
    installMemoryGuideSection(ctx);
  } else {
    ctx.logger?.info?.(`[${PLUGIN_NAME}] memory tools/guide disabled by DSH_SESSION_KIT_MEMORY_TOOLS=0 (dsh-auto-memory owns memory)`);
  }
'@
$replacementToolsBlock = $replacementToolsBlock -replace "`r`n", "`n"

# 锚点 3：自动蒸馏开关。
$anchorAutoDistill = @'
      const autoEnabled = store.autoDistillEnabled();
'@
$anchorAutoDistill = $anchorAutoDistill -replace "`r`n", "`n"

$replacementAutoDistill = @'
      const autoEnabled = memoryToolsEnabled && store.autoDistillEnabled();
'@
$replacementAutoDistill = $replacementAutoDistill -replace "`r`n", "`n"

# 锚点 4：每轮召回注入。停用时原样返回 decision，等价于不注入。
#
# ★2026-12-09 缺陷修复（Bug 6）：原锚点取的是「appendExplicitMemoryRequest + return injectRecall」
#   这两行连续文本。session-kit 9.1.0 在两者之间插入了 appendTurnFormatHint（轮尾格式提示），
#   两行不再连续 ⇒ hits=0 ⇒ 脚本按「任一锚点不唯一/不命中即整份放弃」的闸门整体退出，
#   补丁永远 PENDING，于是 session-kit 9.1.0 的 memory_* 工具重新注册、与 auto-memory 撞名
#   （报错：tool "memory_read" is already registered → 任务档案 404）。
#   现锚点改取「determineTurnFormat 行 + const decision = await next()」——
#   这两行在 7.0.0 与 9.1.0 中都唯一命中（各 hits=1），且都位于 appendExplicitMemoryRequest
#   之前，插入短路语句的位置对两个版本等价。上游若再插新行，此处同样会先命中唯一性闸门。
$anchorInjectRecall = @'
      store.determineTurnFormat(agent, turn);
      const decision = await next();
'@
$anchorInjectRecall = $anchorInjectRecall -replace "`r`n", "`n"

$replacementInjectRecall = @'
      store.determineTurnFormat(agent, turn);
      const decision = await next();
      if (!memoryToolsEnabled) return decision;
'@
$replacementInjectRecall = $replacementInjectRecall -replace "`r`n", "`n"

# 逐个锚点先验唯一性再替换：锚点不唯一就整份放弃，绝不半打。
# 这一步是防"上游改了结构、补丁打歪"的关键闸门——打歪比不打更危险。
$edits = @(
    @{ Name = '工具注册与引导段'; Old = $anchorToolsBlock;    New = $replacementToolsBlock },
    @{ Name = '自动蒸馏';         Old = $anchorAutoDistill;   New = $replacementAutoDistill },
    @{ Name = '每轮召回注入';     Old = $anchorInjectRecall;  New = $replacementInjectRecall },
    @{ Name = '开关常量插入';     Old = $anchorStoreCtor;     New = $anchorStoreCtor + $insertAfterStoreCtor }
)

$workingText = $currentText
foreach ($edit in $edits) {
    $hits = ([regex]::Matches($workingText, [regex]::Escape($edit.Old))).Count
    if ($hits -ne 1) {
        Write-Line ("  [失败] session-kit 记忆停用：锚点「{0}」在 {1} 中命中 {2} 次（应为 1 次）" -f `
            $edit.Name, $MemoryFile, $hits) 'Yellow'
        Write-Line '         上游结构可能已变，已放弃全部改动，文件未修改。' 'Yellow'
        return [pscustomobject]@{ Failed = $true; AnchorName = $edit.Name; AnchorHits = $hits }
    }
    $workingText = $workingText.Replace($edit.Old, $edit.New)
    $fixedItems += $edit.Name
}

# 首次打补丁前留一份原件，供 -Restore 回滚。
if (-not (Test-Path -LiteralPath $BackupFile)) {
    Copy-Item -LiteralPath $TargetFile -Destination $BackupFile -Force
}

Write-NormalizedText -Path $TargetFile -Text $workingText

Write-Line ("  [已修] session-kit 记忆功能停用：{0} 处（{1}）" -f $fixedItems.Count, ($fixedItems -join '、')) 'Yellow'

# 体检字段按打完补丁后的真实状态重算：$health 是打补丁前算的，直接用会报"未停用"。
return [pscustomobject]@{
    FixedItems          = $fixedItems
    SessionKitVersion   = $health.SessionKitVersion
    AutoMemoryVersion   = $health.AutoMemoryVersion
    MemoryToolsDisabled = (Read-NormalizedText -Path $TargetFile).Contains($PatchMarker)
    BackupExists        = Test-Path -LiteralPath $BackupFile
}