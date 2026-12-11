# 第二轮干净 clone 缺陷修复（2026-12-11）

对应问题报告：`docs/clean-clone-20261211.md`（远端 `e3aaf5b`，对 `78922be` 做真清空 + 完整 clone 的验证）。
上一轮 6 项修复中 5 项确认生效，本轮修复**第 4 项的错误改法** + **3 项新缺陷** + **1 项诊断误导** + **1 项版本前置校验建议**。

---

## Bug 1（功能缺失，干净机器必踩）补丁顺序冲突，P4 熔断补丁整组失败

**现象**：干净 clone 后首次 `DSH.ps1`，自检链红两条：

```
[失败] 内核补丁：内核 P4 补丁（agent-loop/compaction/tools）: exit 2 | mode=apply groups=3 targets=68
 | [compaction-basic] ANCHOR DRIFT: ...\dsh-compaction-basic\lib\index.js
 |   - p4-breaker-fields: find matched 0 time(s), no present marker  × 5 个副本
 | summary: applied=1 already=62 failures=5
[fail] kernel P6 blocked-reason + compaction breaker ... anchor '' matched  times (expected 1)
```

**影响**：`p4-compaction-breaker`（拒绝次数熔断字段 + 熔断状态）在 5 个副本上都没打上，**防静默断轮**保护链实际是断的。Web 能开能聊，所以不易发现。

**根因**：两个补丁改同一个构造函数，自检链把执行顺序排反了。

1. `DSH-fix-compaction-settings.ps1`（原 `DSH.ps1:369`）先于 `DSH-fix-kernel-patches.ps1`（原 `:443`）执行。
2. `dsh-compaction-settings/patch-index.cjs:124-155` 的 `ctorNew` 把构造函数改写成 volatile 形态，**删掉了** `this.config = resolveConfig(config);` 这行。
3. `tools/patch-agent-loop.mjs:800-807` 的 `p4-breaker-fields` 锚点依赖那行原文 → 0 命中。

打包机不暴露，是因为旧仓库带着 committed 账本（`tools/patches/agent-loop-p4.SHA256.json`）直接走 `already patched`；`78922be` 把账本移出仓库后，干净机器第一次必须真打，顺序冲突才显形。

**修复（两处）**：

1. **换序（主修）**：`DSH.ps1` 自检清单中 `DSH-fix-kernel-patches.ps1` 提到 `DSH-fix-compaction-settings.ps1` 之前（现 `:470` → `:484`），两处都加了 `ORDER MATTERS` 注释说明原因，避免后人再改回去。
2. **变体锚点自愈（兜底）**：`p4-breaker-fields` 新增 `volatileFind` / `volatileReplace` —— 主锚点 0 命中且变体锚点（`if (this.config.auto) this._registerAutomaticCompaction();`）命中 1 次时，改走变体插入，打印 `[heal] ...`。**顺序再次错也能自愈**，而不是整组判失败后只留一条日志。

**验证**：构造两态片段实测：

| 场景 | 主锚点 | 变体锚点 | 结果 |
|---|---|---|---|
| pristine（正常顺序） | 1 | — | 走主锚点 |
| volatile 改写后（顺序反了） | **0** | 1 | 走变体，自愈成功 |

自愈后构造函数同时含 `DSH-PATCH:compaction-volatile-settings` 与 `p4RefusedStreaks`，与报告里 `p4=True volatile=True` 的对照实验结果一致。

---

## Bug 2（功能缺失，上轮第 4 项修复无效）Edge 路径加引号，引号成了路径的一部分

**现象**：启动日志里 MCP 实际 argv 是 `--executablePath='C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe'`。

**根因**：上一轮 `78922be` 在 YAML 值里加了一对单引号。YAML 的双引号只是字符串界定符，里面的单引号是**值的一部分**；Windows / Node 的 `spawn` 不会替你剥单引号（单引号在 cmd 里根本不是引号字符）。实测 `fs.existsSync("'C:/...'")` => `false`，无引号 => `true`。`chrome-devtools-mcp` 内部走 puppeteer `spawn(executablePath, args)`，拿到的是前者，等于一个不存在的可执行文件 —— 启动时只打一行 `npm notice`，不报错。

**修复**：

1. **去单引号（主修）**：`profile/cordis.patch.yml:1448` 改为

   ```yaml
   - '--executablePath=C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe'
   ```

   参数作为单个 argv 元素传递，内部空格不需要再引号；正斜杠 Windows 可用。

2. **bootstrap 探测回填（根治）**：`bootstrap.ps1` 新增 `Resolve-EdgeExecutable`，按 `ProgramFiles(x86)` → `ProgramFiles` → `LOCALAPPDATA` 顺序探测 `Microsoft\Edge\Application\msedge.exe`：
   - 命中 → 按真实位置回填该行（正斜杠）；
   - 全不中 → **删掉整条 argv 行**并黄色提示"MCP 工具将不可用，装 Edge 后重跑自动回填"，避免"MCP 启动着但一调用就失败"的静默失效。

**验证**：js-yaml 解析后 `argv` 无引号、`fs.existsSync(path) => true`；PowerShell 端到端跑回填逻辑，本机命中 `C:\Program Files (x86)\...\msedge.exe` 并判定为已正确（幂等）；`edgeLinePattern` 在真实文件上唯一命中 1 行。

---

## Bug 3（功能缺失，每次启动必现）profile 写入锁竞争，terminal bundle 采纳永远失败

**现象**：干净安装后每次启动稳定出现

```
[gitbash-shell] persistent terminal adoption failed: atomic-write: timed out waiting for the writer lock at C:\Users\...\.dsh\profiles\web\package.json.lock
```

**根因**：`dsh-gitbash-shell`（0.55.2）在同一个 ready 钩子里 fire-and-forget 起了**两个** profile 写入，锁目标完全相同 `join(dirname(patchPath), 'package.json')`：

- `src/index.js:1898` persistent terminal 采纳（`adoptTerminalBundlePatch`）；
- `src/index.js:1940` global PTC SDK 补丁（`adoptGlobalPtcPatch`），注释写着 "Same lock target as the terminal adoption: one serialisation point"。

`@deepseek-ai/dsh-atomic-write` 0.2.2-rc.5 的 `DEFAULT_LOCK_WAIT_MS = 2_000`（`lib/index.js:164`），`LOCK_RETRY_INITIAL_MS = 20`、`LOCK_RETRY_MAX_MS = 200`，指数退避约 1.3 秒就耗尽；而 terminal 采纳要读文件 + 解析整份 YAML + 渲染 + 原子写。抢输方直接抛 `atomic-write: timed out waiting for the writer lock at <lockPath>`，异常被 `problemLog` 吞成一行 warning。

**影响**：`~/.dsh/profiles/web/cordis.patch.yml` 的 mtime 停在 bootstrap 时刻，terminal bundle 采纳一次都没成功（侧栏终端的 Git Bash insert 段没被持久化）。抢占结果看时序，属"时好时坏"的静默失效。

**上游状态**：`pnpm view dsh-gitbash-shell version --registry=https://registry.npmmirror.com` → 仍是 **0.55.2**，未修。故在配方仓库侧打本地补丁。

**修复**：新增 `DSH-fix-gitbash-shell-lock.ps1`（挂进自检链 `DSH.ps1:477`，位于 kernel-patches 之后），幂等打两处改动：

1. **进程内串行队列** `writeProfilePatchSerialised(patchPath, atomic, update)`：按锁路径 key 排队，同一 profile 的写入严格串行（上游注释说"one serialisation point"，实际只做了跨进程锁，没做进程内排队）。
2. **显式 `waitMs: 10_000`**：即使仍有跨进程并发（多实例）也排得进去，而不是 2 秒就判超时。

**验证（精确复现 + 消除）**：用与 atomic-write 一致的语义（wx 建锁、指数退避、超时抛错）写最小复现，持锁 2.5 秒（贴近真实 YAML 解析耗时）：

```
修补前（并发、默认 2000ms）: fulfilled=1 rejected=1
   reason: atomic-write: timed out waiting for the writer lock at ...package.json.lock
修补后（进程内队列 + waitMs 10000）: fulfilled=2 rejected=0
```

**补丁安全性**：
- 三处锚点在 0.55.2 上各唯一命中 1 次（已在副本上实测）；
- 写入后自动 `node --check`，失败立即从备份还原；
- 幂等：二次执行判 `APPLIED` 跳过；
- 上游修好后自动判 `UPSTREAM-FIXED` 跳过（检测源码已含 `waitMs: 10_000`）；
- 回滚：`-Restore` 从 `.dsh-orig-gitbashlock` 还原。

---

## Bug 4（诊断信息误导）失败汇总打出 `anchor '' matched  times`

**现象**：Bug 1 里那条 `[fail] ... anchor '' matched  times (expected 1)`，锚点名与命中次数都是空的。

**根因**：`DSH.ps1:503` 附近对"脚本用 `Failed=$true` 报失败"的分支，无条件读 `$result.AnchorName` / `$result.AnchorHits`；而 `DSH-fix-kernel-patches.ps1:130` 返回的只有 `Failed` + `Detail`，没这两个字段。

**修复**：该分支改为三分支：

- `AnchorName` 非空 → 维持原锚点报错格式；
- `AnchorName` 为空但 `Detail` 非空 → 逐行打印 `Detail`（脚本已把 `ANCHOR DRIFT / failures=5` 写在里面）；
- 两者都空 → 打印"脚本报告失败但未提供锚点或明细（上游结构可能已变化，文件未改动）"。

---

## 建议项：pnpm 版本前置校验

`78922be` 把生命周期脚本白名单交给根 `pnpm-workspace.yaml` 的 `allowBuilds`，但**那是 pnpm 10+ 的语义**。pnpm 9 不认该字段，会执行全部 postinstall —— 报告实测在 9.15.4 上第 1 步跑了 **14m42s**，换台网络差的机器很可能复现十几分钟卡死。

**修复**：`bootstrap.ps1` 第 0 步新增 pnpm 主版本校验：`pnpm --version` 解析主版本，**< 10 时黄色警告**（说明 allowBuilds 不生效、生命周期脚本将全部执行、第 1 步可能十几分钟甚至卡住、建议 `npm i -g pnpm@latest`），≥ 10 时打绿字确认。**只警告不阻断** —— pnpm 9 仍能装成功，强行中止反而挡住可用环境。

---

## 验证汇总

| 项 | 结果 |
|---|---|
| `bootstrap.ps1` / `DSH.ps1` / `DSH-fix-gitbash-shell-lock.ps1` PS5.1 语法 | errors=0 |
| 三个 `.ps1` 的 UTF-8 BOM | 均 `efbbbf` |
| `tools/patch-agent-loop.mjs` `node --check` | 通过 |
| `pnpm-workspace.yaml` / `profile/cordis.patch.yml` YAML 解析 | OK |
| Edge argv 无引号 + `fs.existsSync` | true |
| Edge 探测回填端到端（本机） | 命中 `Program Files (x86)` 并幂等判定 |
| P4 变体锚点自愈（两态片段） | pristine→主锚点；volatile→变体自愈，两标记共存 |
| 锁竞争最小复现 | 修补前 1 成功 1 超时；修补后 2/2 成功 |
| 锁竞争补丁脚本（副本实测） | 三锚点唯一命中、`node --check` 通过、二次执行幂等、`-Status` 正确 |
| 真实 profile `-Status` | `PENDING`（未在本机运行中的 profile 上改动） |

> 本次**未做新机器端到端干净 clone 复跑**。锁竞争补丁只在本机 profile 的**副本**上验证，未改动正在运行的 profile —— 补丁会在下次启动时由自检链自动应用。端到端复现仍按 `docs/clean-clone-20261211.md` 的复现清单执行。
