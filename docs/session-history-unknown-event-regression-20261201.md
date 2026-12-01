# dsh-portable 历史会话加载失败复发问题报告（2026-12-01）

> 症状：打开历史会话报 `历史加载失败`，内核拒绝解释整条日志；桌面 `DSH.ps1` 已挂载修复脚本却仍然复发。
> 结论：**仓库配方缺陷为主因，本机非标准更新为诱因**。补丁器打到了不会被运行时加载的副本上，属于静默失效。
> 状态：本机已修复并验证；**代码改动尚未回仓**，本仓库仅先提交本问题文档。

---

## 0. 一览

| # | 类别 | 问题 | 严重度 | 归因 | 状态 |
|---|---|---|---|---|---|
| 1 | 代码缺陷 | `patch-session-format-unknown-events.mjs` 只扫 `node_modules/.pnpm`，不扫顶层实体副本 | 高 | 仓库 | 本机已修，待回仓 |
| 2 | 代码缺陷 | `dsh-session-persistence-jsonl/lib/worker.cjs` 打包校验器从未纳入补丁规则 | 高 | 仓库 | 本机已修，待回仓 |
| 3 | 代码缺陷 | `repair-session-ignorable.mjs` 白名单路径硬编码旧 pnpm hash，升级后失效 | 中 | 仓库 | 本机已修，待回仓 |
| 4 | 安装/操作 | 便携包更新未走 `bootstrap.ps1` 的 `pnpm install --frozen-lockfile`，产生顶层实体副本 | 中 | 本机 | 已记录，需规范流程 |
| 5 | 数据 | 已有会话日志写入了无 `ignorable` 的插件事件，共 3 个会话受影响 | 高 | 上游写入方 | 本机已修 |

---

## 1. 故障现象

报错原文（gateway/internal）：

```
历史加载失败：failed to observe session "session-32b63321-3a2b-48de-9990-43bbc7dd1656":
session "..." contains event type "trace/scan" (seq 7) unknown to this harness and not marked
ignorable; refusing to interpret the log — it was likely written by a newer harness
(raw log: C:\Users\lingfeng.zhang\.dsh\sessions\--C-Users-lingfeng.zhang-.dsh-aik_auto_memory_use--\
session-32b63321-3a2b-48de-9990-43bbc7dd1656\session.v4.jsonl.zstd)
```

误导点：`written by a newer harness` 只是错误文案的猜测。真正的判定条件只有两个——**事件类型不在内核白名单、且未带 `ignorable: true`**。`trace/scan` 来自 dsh-cot-anchor / derive-watcher 等插件埋点，不是版本错配。

受影响会话日志解码后共 475 条事件，其中插件事件全部无 `ignorable`：

```
trace/scan                                  336
trace/action                                  9
trace/outcome                                16
trace/decision                                1
semantic-watcher/heartbeat                   70
semantic-watcher/silent-abort/*               6
```

seq 7 正是第一条 `trace/scan`，内核在校验阶段直接抛错，整条日志无法加载。

---

## 2. 证据链

### 2.1 运行时命中的文件没有被打补丁

```
require.resolve('@deepseek-ai/dsh-session-persistence')
  => D:\dsh\node_modules\@deepseek-ai\dsh-session-persistence\lib\index.js   ← 未打补丁
```

而补丁器打的是：

```
D:\dsh\node_modules\.pnpm\@deepseek-ai+dsh-session-pe_a950...\node_modules\
  @deepseek-ai\dsh-session-persistence\lib\index.js                          ← 已打补丁（11/30 13:08）
```

`fsutil hardlink list` 显示顶层文件只有自身一个路径，**不是硬链接**，因此两份文件内容互不相干。全仓搜索该错误字符串共 4 处运行时代码：顶层 `dsh-session-persistence/lib/index.js`、`.pnpm` 同名副本、顶层与 `.pnpm` 的 `dsh-session-persistence-jsonl/lib/worker.cjs`；其中顶层两份均未打补丁。

### 2.2 仓库自带补丁器的覆盖假设已经过时

本仓库 `tools/patch-session-format-unknown-events.mjs` 原版：

```js
const PNPM_DIR = join(DS_ROOT, "node_modules", ".pnpm");
function discover(rel) {
	if (!existsSync(PNPM_DIR)) return [];
	for (const entry of readdirSync(PNPM_DIR, { withFileTypes: true })) {
		const file = join(PNPM_DIR, entry.name, rel);
		if (existsSync(file)) files.push(file);
	}
	return files;
}
```

两个漏洞：
1. 假设目标包**只**存在于 `.pnpm` 虚拟目录。一旦出现顶层实体副本，补丁器扫到的全是"已打过"，返回成功，但运行时加载的顶层副本没补丁——**静默失效**。
2. 规则表里根本没有 `dsh-session-persistence-jsonl/lib/worker.cjs`。该文件是一份打包后的完整校验器（第 7588 行含同样的 `unknown to this harness` 检查），无论 pnpm 布局如何都不会被覆盖。

### 2.3 今日更新绕过了标准安装流程

| 路径 | 修改时间 |
|---|---|
| `package.json` / `pnpm-lock.yaml` | 2026-11-30 12:41 |
| `node_modules/.modules.yaml`（`nodeLinker: isolated`） | 2026-11-30 12:48 |
| `node_modules/@deepseek-ai/*` 顶层实体副本 | **2026-12-01 09:58** |
| `backup/portable-sync*-20261201-*` | 2026-12-01 10:10 / 10:41 |

若按 `bootstrap.ps1` 执行 `pnpm install --frozen-lockfile`，lock 与 `.modules.yaml` 必然刷新，且 isolated 布局下不应出现独立顶层实体副本。现在 lock 文件纹丝不动而顶层多了一批实体目录，说明本次更新走了复制/解包而非标准安装——这正是补丁器覆盖假设被打破的触发条件。

### 2.4 桌面 DSH.ps1 的挂载本身没有问题

桌面副本是本机定制版（带 preflight 自检链），仓库原版 `DSH.ps1` 是另一份；`DSH-fix-kernel-patches.ps1 -Silent` 现在正常返回「内核补丁：全部就位」。挂载没问题，问题在被它调用的补丁器覆盖不全。

---

## 3. 根因

1. **直接原因**：`validateStoredEvents()` 校验到 `trace/scan` 时，顶层副本里仍是原始代码：
   ```js
   if (!KNOWN_SESSION_EVENT_TYPES.has(event.type) && event.ignorable !== true)
     throw unsupported(`... unknown to this harness and not marked ignorable ...`);
   ```
   未知事件没有被就地标成 `ignorable`，整条日志被拒。
2. **仓库主因**：补丁器按"包只住在 `.pnpm`"这一脆弱假设设计，且遗漏 worker.cjs 打包副本；自检只看补丁器退出码，无法发现"打了但没打到运行时文件"。
3. **本机诱因**：更新方式改变了依赖布局（顶层实体副本），使上述假设破灭。
4. **数据面**：插件写日志时未带 `ignorable`，历史遗留日志本身是坏的；即使读取侧修好，旧日志仍应单独修复。

---

## 4. 归因结论

- **仓库缺陷（主因，必须回仓修复）**：#1 / #2 / #3。任何一台机器按配方部署，只要依赖布局不是纯 `.pnpm` isolated，都会复发；worker.cjs 则是无条件漏补。
- **本机操作（诱因）**：#4。严格按 `bootstrap.ps1` 更新时暂不会触发，但仓库补丁器不该依赖这个前提。
- **上游写入方（数据面）**：#5。插件 `session.append()` 写自定义事件时应带 `ignorable: true`，否则每产生一条新事件就埋一个炸点。

---

## 5. 本机已采取的修复

### 5.1 `tools/patch-session-format-unknown-events.mjs`

- `discover(rel)` 改为同时扫描 `DS_ROOT/<rel>`（顶层）与 `.pnpm/<hash>/<rel>`，并去重。
- 新增 `session-persistence-jsonl-worker` 规则，覆盖 `dsh-session-persistence-jsonl/lib/worker.cjs`。

执行结果：

```
[session-format] patched: session-persistence D:\dsh\node_modules\@deepseek-ai\dsh-session-persistence\lib\index.js
[session-format] patched: session-persistence-jsonl-worker ...\dsh-session-persistence-jsonl\lib\worker.cjs
[session-format] patched: session-format-v3-to-v4 ...\dsh-session-format-v3-to-v4\lib\index.js
[session-format] ok already patched: 20 处
```

### 5.2 `tools/repair-session-ignorable.mjs`

白名单原硬编码为 `@deepseek-ai+dsh-session@0._c9dee8...`（该 hash 已不存在，会退回 63 项兜底名单，可能把新官方事件误标）。改为从脚本位置推导 `DS_ROOT`，动态发现顶层与全部 `.pnpm` 副本的 `known-event-types.js`。

### 5.3 受损会话修复

全量扫描后修复 3 个会话，原文件均备份为 `session.v4.jsonl.zstd.bak-before-ignorable-20261201`：

| 会话 | 补标事件数 |
|---|---|
| `--C-Users-lingfeng.zhang-.dsh-aik_auto_memory_use--/session-32b63321-…` | 437 |
| 同上工作区 `/3a449084-…` | 418 |
| `--D-trim--/session-dd48ad5f-…` | 4513 |

### 5.4 验证

- 运行时命中的 `dsh-session-persistence/lib/index.js` 与 jsonl `worker.cjs` 均含补丁标记；
- 报错会话 475 条事件中未标记插件事件 = **0**；
- `node tools/repair-session-ignorable.mjs --dry-run` 全量复扫无残留；
- `DSH-fix-kernel-patches.ps1 -Silent` 输出「内核补丁：全部就位」，退出码 0。

---

## 6. 建议回仓动作

1. 将 5.1 / 5.2 的两处改动合入本仓库同名工具（本次提交仅含本文档）。
2. 给 `patch-session-format-unknown-events.mjs` 的出口增加**覆盖自证**：对 `require.resolve()` 实际命中的目标逐一确认标记存在，缺失即 `[fail]`，避免"扫到的都打过、运行的没打过"再次静默通过。
3. 插件写入侧统一给自定义事件补 `ignorable: true`，从源头减少坏日志。
4. `bootstrap.ps1` 更新后，自检应校验顶层与 `.pnpm` 两条路径的补丁状态；禁止用复制/解包替代 `pnpm install --frozen-lockfile`。
5. 将 `repair-session-ignorable.mjs` 纳入可选的启动自检（默认 dry-run 报告，不自动改写用户数据），让存量坏日志可被提前发现。

---

## 7. 复现与排查命令

```powershell
# 看运行时到底加载哪份
node -e "console.log(require.resolve('@deepseek-ai/dsh-session-persistence'))"

# 列出所有仍含原始拒绝逻辑的运行时文件
Get-ChildItem node_modules -Recurse -Include *.js,*.cjs |
  Select-String 'unknown to this harness and not marked ignorable' |
  ForEach-Object { "$($_.Path):$($_.LineNumber)" }

# 全量预演扫描坏日志
node tools/repair-session-ignorable.mjs --dry-run

# 验证启动自检
powershell -ExecutionPolicy Bypass -File .\DSH-fix-kernel-patches.ps1 -Silent
```
