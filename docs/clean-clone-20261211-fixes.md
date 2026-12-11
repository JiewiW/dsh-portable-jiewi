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

## Bug 3（功能缺失，每次启动必现）残缺锁文件永不接管，profile 写入超时

**现象**：干净安装后每次启动稳定出现

```
[gitbash-shell] persistent terminal adoption failed: atomic-write: timed out
waiting for the writer lock at C:Users....dshprofileswebpackage.json.lock
```

**⚠ 本节结论已被实测推翻并重写（2026-12-11 第三轮）**

上一轮把根因判为"dsh-gitbash-shell 并发两个 profile 写入抢同一把锁、各持锁超过 2000ms"，
并据此加了串行化 + `waitMs: 10_000` 补丁。用真实组件实测后该判断不成立，补丁已摘除。

**推翻原假设的实测数据**（真实 `@deepseek-ai/dsh-atomic-write` 0.2.2-rc.5 + 真实工件）：

| 测量项 | 结果 |
|---|---|
| `adoptTerminalBundlePatch` 真实单跑 | **93 ms** |
| `adoptGlobalPtcPatch` 真实单跑 | **63 ms** |
| 两真实工件真并发 10 轮 × 2 = 20 次 | **失败 0 次，最长 273 ms** |
| 跨进程 4 个 node 同时抢同一把锁 | **4/4 成功** |
| 阈值扫描：持锁 300/800/1500 ms | 竞争者成功 |
| 阈值扫描：持锁 2200/3000 ms | 超时报 `atomic-write: timed out waiting for the writer lock at <lockPath>` |

=> 该插件自己只持锁 63-93 ms，**并发本身远不足以触发 2000 ms 超时**。上一轮的"修补前 1 成功
1 超时 / 修补后 2/2"是用一个**编造的 2.5 秒 workload** 跑出来的，属自证陷阱。

**真实根因**：`withFileLock` 对**无法判定的残留锁永远不接管**。

- `lib/index.js:122` `takeOverExitedLock`：`if (record === void 0 || !holderExited(record)) return false`
- `lib/index.js:92` `holderExited`：要求记录严格匹配 `/^d+
$/`、`pid>0 && <=2147483647`、
  且 `pid !== process.pid`，否则一律 `return false`（永不接管），只能等到 `deadline` 抛
  `atomic-write: timed out waiting for the writer lock at <lockPath>`。

实测（真实库）：

| 残留锁内容 | 结果 | 耗时 | 锁是否残留 |
|---|---|---|---|
| 无锁（基线） | 成功 | 2 ms | 否 |
| **空文件** | **超时** | 2108 ms | **是** |
| **非数字内容** | **超时** | 2115 ms | **是** |
| **记录当前进程自身 PID** | **超时** | 2118 ms | **是** |
| 记录 PID 1 | 成功 | 3 ms | 否 |
| 已退出 PID 999999 | 成功（被接管） | 5 ms | 否 |

=> 空文件 / 非数字 / PID 复用 这三种残缺锁，**每次启动都稳定超时且不自愈**，与报告
"每次启动必现"完全吻合。

**干净机器上残缺锁的来源**：生产中断（Ctrl+C、进程被杀、`bootstrap.ps1:42` 的
`='Stop'` 抛错退出）时，`withFileLock` 的 `finally { await rm(lockPath) }`
没机会执行。而原有 `DSH-fix-stale-locks.ps1` 只认 auto-memory 的 JSON 双键格式
`{pid:N,host:...}`，`atomic-write` 的纯 `<pid>
` 文本**完全不在清理范围内**。

**修复**：扩展 `DSH-fix-stale-locks.ps1` 认识 `atomic-write` 的 `<pid>` 锁格式，并把它上移到
自检链**最前面**（紧跟 encoding 修复之后），因为后面的 `profile-node-modules` 会跑
`pnpm install` 写 `package.json`，先被残缺锁挡住会超时失败并让整条链误判"环境损坏"。

清理判据（宁可漏过，绝不错杀）：

- 记录能解析出 pid 且该 pid 仍存活 → **保留**（真锁，动了会破坏互斥）
- 记录能解析出 pid 但 pid 已不存在 → 删除（库本身也会接管）
- 记录无法解析（空 / 非数字 / pid 越界）→ 只有 mtime 超过 `=60` 秒才删
  （无法证明持有者已死，用时间兜底；60 秒远大于"wx 建文件→写入 pid"的毫秒级窗口）
- `<lockPath>.takeover-<hash>` 认领文件 → 同样按 mtime 兜底清理

**验证**：

- 14 个用例矩阵 **PASS=14 FAIL=0**：空/非数字 × 老(120s)/新(5s)、存活 pid、已死 pid、
  pid=0、pid 越界、auto-memory 死锁/存活/他机、takeover 残留、acquire 门 老/新；
  关键的 KEEP 用例（存活 pid、新锁、他机锁）**零误删**。
- 闭环验证（真实 `atomic-write` 库）：空内容清理前超时 **2108 ms** → 清理后 **1 ms**；
  非数字清理前超时 **2115 ms** → 清理后 **1 ms**；存活进程持锁在清理后**仍存在**。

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
| `bootstrap.ps1` / `DSH.ps1` / `DSH-fix-stale-locks.ps1` PS5.1 语法 | errors=0 |
| 三个 `.ps1` 的 UTF-8 BOM | 均 `efbbbf` |
| `tools/patch-agent-loop.mjs` `node --check` | 通过 |
| `pnpm-workspace.yaml` / `profile/cordis.patch.yml` YAML 解析 | OK |
| Edge argv 无引号 + `fs.existsSync` | true |
| Edge 探测回填端到端（本机） | 命中 `Program Files (x86)` 并幂等判定 |
| P4 变体锚点自愈（两态片段） | pristine→主锚点；volatile→变体自愈，两标记共存 |
| 锁清理脚本 14 用例矩阵 | PASS=14 FAIL=0（含存活 pid / 新锁 / 他机锁 零误删） |
| 锁清理闭环（真实 atomic-write 库） | 空内容 2108ms→1ms；非数字 2115ms→1ms；活锁保留 |
| P4 顺序因果（真实上游原件 + 真实脚本） | volatile-first 走变体自愈 `failures=0`；pristine 走主锚点 `failures=0` |

> 本次**未做新机器端到端干净 clone 复跑**。锁清理脚本只在本机临时目录的真实锁形态上验证，未改动正在运行的 profile；下一次启动时自检链会先跑它再跑其余修复。
>
> **第三轮更正（2026-12-11）**：原 `DSH-fix-gitbash-shell-lock.ps1` 及本节"锁竞争"相关表述建立在已被实测推翻的根因上（真实工件仅持锁 63-93 ms，20 次真并发 0 失败），该脚本已删除、自检链条目已摘除，改为链首的 `DSH-fix-stale-locks.ps1` 清理残缺锁。完整实测数据见 `docs/clean-clone-20261211-rootcause.md`。
