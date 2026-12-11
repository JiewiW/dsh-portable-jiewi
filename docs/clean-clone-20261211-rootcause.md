# 第二轮缺陷根因排查结论（2026-12-11，turn 6）

排查原则：每一条都用【真实上游文件 / 真实脚本 / 真实库】验证，不用仿真的等价代码。
本机是历史遗留环境（旧账本存在时这些补丁曾成功打过），不是干净机器；因此凡是"本机已打上"的状态，
都是从真实上游原件 `index.js.orig-0.2.2-rc.5` 重建起点后再验证。

---

## Bug 1 — P4 熔断补丁整组失败

**根因（已用真实脚本闭环证实）**

两个补丁改同一个构造函数，自检链顺序把它们排反：

1. `DSH.ps1` 自检清单在 78922be 时为：`DSH-fix-compaction-settings.ps1` 在 `:369`，
   `DSH-fix-kernel-patches.ps1` 在 `:443` —— **compaction-settings 先跑**。
2. `dsh-compaction-settings/patch-index.cjs:77` 的 `ctorOld`（3 行）含
   `this.config = resolveConfig(config);`；`:124-155` 的 `ctorNew` 把它替换成
   `const rawConfig = config;` + `Object.defineProperty(this, "config", { get: () => resolveConfig(merged) })`
   —— **这一行被彻底删除**。
3. `tools/patch-agent-loop.mjs:801-807` 的 `p4-breaker-fields` 主锚点是 5 行，**包含那一行**。

**实测证据链**

- 真实上游原件 `D:/dsh/node_modules/.pnpm/@deepseek-ai+dsh-compaction_8f97edb8dda0e41fa33467df0aa2d39c/node_modules/@deepseek-ai/dsh-compaction-basic/lib/index.js.orig-0.2.2-rc.5`（1045 行）：
  - 含 volatile 标记 `false`、含 `p4RefusedStreaks` `false`
  - **P4 主锚点命中 = 1**（可正常打）
  - compaction-settings `ctorOld` 命中 = 1
- 用**真实** `node dsh-compaction-settings/patch-index.cjs <target>` 改写该原件后：
  - **P4 主锚点命中 = 0**，volatile 标记 = `true`
  - => 顺序一旦颠倒，P4 锚点永久消失，**不可自愈**（与执行次数无关）
- 用真实 `node tools/patch-agent-loop.mjs apply --yes --target <pkg>`：
  - 对 volatile-only 现场：`[heal] p4-breaker-fields: pristine anchor gone (volatile rewrite present), applied via variant anchor`
    → `applied=1 failures=0`
  - 对真实上游原件（P4 先）：`[compaction-basic] patched` → `applied=1 failures=0`
- heal 后文件同时含 `DSH-PATCH:compaction-volatile-settings` 与
  `this.p4RefusedStreaks = new Map(); this.p4BreakerOpen = new Map();`，
  且 p4 块正好插在 `Object.defineProperty(...)` 之后、`if (this.config.auto) this._registerAutomaticCompaction();` 之前
  —— getter 已生效，`this.config.auto` 读取正常。

**结论**：根因成立；我这一轮的换序修复 + 变体锚点自愈，两条路径都实测有效。

**为什么打包机不暴露**：旧仓库带 committed 账本（`tools/patches/agent-loop-p4.SHA256.json`），直接
`already patched` 短路；78922be 把账本移出仓库到 `~/.dsh/storages/patch-ledgers/` 后，干净机器第一次必须真打。

---

## Bug 2 — Edge 路径引号入 argv

**根因**：上一轮把报告示例 `- '--executablePath=C:/...'`（外层单引号 = YAML 界定符）
误读成"值里要加引号"，提交成 `- "--executablePath='C:/...'"`。YAML 双引号内的单引号是**值的一部分**。

**实测证据**

- js-yaml 解析 78922be 版本：解析**成功**（无异常），argv = `--executablePath='C:/...msedge.exe'`，
  `fs.existsSync("'C:/...'")` => **false**
- 现版本 argv = `--executablePath=C:/...msedge.exe`，`fs.existsSync` => **true**
- 运行中 `~/.dsh/profiles/web/cordis.patch.yml:1647` 是 YAML 多行折叠标量 + 反斜杠形态，
  解析后路径 `C:\Program Files (x86)\...msedge.exe`，`fs.existsSync` => **true**
  —— 运行中 profile 正常，坏的只有仓库模板

**结论**：根因成立，修复正确。

---

## Bug 3 — profile 写入锁竞争

**我原来的根因分析是错的，已用真实组件推翻。**

**原假设（错）**：gitbash-shell 两个并发写入抢同一把锁，各持锁时间超过 2000ms 预算 → 抢输方超时。

**推翻证据（真实 `@deepseek-ai/dsh-atomic-write` 0.2.2-rc.5 + 真实工件）**

- `adoptTerminalBundlePatch` 真实单跑 `93 ms`（`mounted:true` 走真实写路径，返回 `action:adopt`）
- `adoptGlobalPtcPatch` 真实单跑 `63 ms`
- 两个真实工件并发抢同一把真实锁：**10 轮 × 2 调用 = 20 次，失败 0 次，单轮最长 273 ms**
- 跨进程 4 个 node 同时抢锁：**4/4 成功**
- 阈值扫描（真实库，默认 2000ms 预算）：持锁 300/800/1500ms → 竞争者成功；
  **持锁 2200/3000ms → 超时**，报错 `atomic-write: timed out waiting for the writer lock at <lockPath>`

=> 这个插件自己只持锁 63-93ms，**并发本身不足以触发超时**。

**真实根因（已实测复现）**：`withFileLock` 对**无法判定的残留锁**永远不接管。

`lib/index.js:122` `takeOverExitedLock`：`if (record === void 0 || !holderExited(record)) return false`
`lib/index.js:92` `holderExited`：要求记录严格匹配 `/^\d+\n$/`、`pid>0 && <=2147483647`、`pid !== process.pid`，
否则一律 `return false`（永不接管），只能等到 `deadline` 抛 `atomic-write: timed out waiting for the writer lock at <lockPath>`。

实测（真实库）：

| 残留锁内容 | 结果 | 耗时 | 锁是否残留 |
|---|---|---|---|
| 无锁（基线） | 成功 | 2 ms | 否 |
| 记录**当前进程自身** PID | **超时** | 2118 ms | **是** |
| 记录 PID 1 | 成功（PID 1 不存在于 Windows） | 3 ms | 否 |
| **空文件** | **超时** | 2108 ms | **是** |
| **非数字内容** | **超时** | 2115 ms | **是** |
| 已退出 PID 999999 | 成功（被接管） | 5 ms | 否 |

=> 空文件 / 非数字 / PID 复用 这三种残缺锁，**每次启动都稳定超时且不自愈**，与报告"每次启动必现"完全吻合。

**为什么干净机器会有残缺锁**：本机已有的 `DSH-fix-stale-locks.ps1`（`DSH.ps1:436`）只清理
`@a9i5k4/dsh-auto-memory` 的锁，判定条件是 JSON 双键 `{"pid":N,"host":"..."}`（`:41-56`）；
`atomic-write` 的锁是纯 `<pid>\n` 文本，**完全不在清理范围内**。生产中断（Ctrl+C、进程被杀、
`bootstrap.ps1:42` 的 `$ErrorActionPreference='Stop'` 抛错退出）时 `finally` 里的 `rm(lockPath)` 没机会执行，
就留下残缺锁，此后永久阻塞。

**我这一轮补丁是否对症**：**部分不对症**。串行化两个写入解决的是"并发"这个已被证伪的前提；
`waitMs: 10_000` 也只是把超时点从 2s 推到 10s，对"永不接管"的残缺锁**无效**（10s 后照样超时，且锁仍残留）。
真正对症的是**清理残缺锁**（扩展 `DSH-fix-stale-locks.ps1` 认识 `<pid>\n` 格式）。

---

## Bug 4 — 失败汇总打出 `anchor '' matched  times`

**根因**：`DSH.ps1` 对"脚本用 `Failed=$true` 报失败"的分支无条件读 `$result.AnchorName` /
`$result.AnchorHits`，而 `DSH-fix-kernel-patches.ps1:130` 返回的只有 `Failed` + `Detail`。

**实测证据**：构造三个返回不同形态的桩脚本跑真实分支逻辑：

- 有 `AnchorName` → `[fail] stub-s1: anchor 'p4-breaker-fields' matched 0 times (expected 1); ...` ✓
- 只有 `Failed` + `Detail`（kernel-patches 真实形态）→ 逐行打出
  `[agent-loop] ANCHOR DRIFT: ...` / `- p6-blocked-reason: find matched 0 time(s), no present marker` /
  `summary: applied=0 already=0 failures=1` ✓ **不再出现空锚点**
- 两者皆空 → `脚本报告失败但未提供锚点或明细（上游结构可能已变化，文件未改动）` ✓
- `Failed=$false` → 不误报 ✓

**结论**：根因成立，修复正确且已实测。

---

## 建议项 — pnpm 版本前置校验

**根因**：`pnpm-workspace.yaml` 的 `allowBuilds` 是 pnpm 10+ 语义，pnpm 9 不认，会执行全部 postinstall
（报告实测 9.15.4 → 14m42s）。

**实测发现的实现缺陷**：现正则 `'^(\d+)\.'` 对带前导空格的输出匹配失败：

| 输入 | 主版本 | 判定 | 是否符合预期 |
|---|---|---|---|
| `9.15.4` | 9 | warn | ✓ |
| `10.0.0` / `10.12.1` / `11.2.0` | 10/10/11 | ok | ✓ |
| `10.0.0\r\n` | 10 | ok | ✓（尾部不影响） |
| **`" 9.15.4\r\n"`（前导空格）** | **null** | **unknown** | **✗ 静默跳过警告** |
| `""` / `pnpm: not found` | null | unknown | ✓ |

修法：`'^\s*(\d+)\.'`（容忍前导空白），或先 `.Trim()` 再匹配。

**环境差异**：本机实测 `pnpm --version` = **12.9.1**（≥10，不受影响）；
报告用的是 **9.15.4**。所以这条只影响用 pnpm 9 的机器。

---

## 汇总

| 项 | 根因是否证实 | 我这轮的修复是否正确 |
|---|---|---|
| Bug 1 | ✅ 真实脚本闭环 | ✅ 换序 + 变体锚点，两条路实测均 `failures=0` |
| Bug 2 | ✅ 真实解析+existsSync | ✅ 正确 |
| Bug 3 | ✅ **原假设被推翻**，真因是残缺锁不可接管 | ❌ **不对症**：串行化解决的是已证伪的并发前提；`waitMs` 对残缺锁无效 |
| Bug 4 | ✅ 桩脚本三分支实测 | ✅ 正确 |
| 建议项 | ✅ 报告说法成立 | ⚠️ 正则漏前导空格会静默跳过警告 |
