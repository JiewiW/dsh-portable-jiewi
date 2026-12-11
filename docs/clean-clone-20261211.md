# 干净机器 clone 即用验证（第二轮，2026-12-11）

上一轮（`docs/clean-clone-20261210.md`）报了 6 项，`78922be` 全部改了。本轮按"真清空 + 完整 clone"重跑一遍，验证这些修复是否真的落地，并找出干净环境仍然存在的问题。

**结论：6 项修复里 5 项确认生效，第 4 项（chrome-devtools 的 Edge 路径）改法有问题、仍然不可用；另外露出 2 个只有在"从零安装"时才会踩到的新缺陷，其中内核补丁那条会让"防静默断轮"能力整体不生效。**

---

## 清空方式（与上轮不同）

用户要求不做归档：

- `D:\dsh`、`~\.dsh`、`D:\_dsh-archive-20261210-094744`、`~\.dsh-archive-20261210-094744` 四项全部移入回收站（Shell `SendToRecycleBin`），不保留可回滚副本；
- 然后 `git clone git@github.com:JiewiW/dsh-portable.git D:\dsh`（`78922be`），`~\.dsh` 由 `bootstrap.ps1` 从零生成。

环境：Windows 11、Node v24.19.0、**pnpm 9.15.4**、Git `D:\Git\cmd\git.exe`、测试端口 3099。

---

## 上轮 6 项的复查结果

| # | 上轮缺陷 | 本轮结果 |
|---|---|---|
| 1 | 根 `pnpm-workspace.yaml` 缺 `packages` | **已修**。`packages: ['.']` 就位，第 1 步正常安装（651 包） |
| 2 | `dsh-compaction-settings` 解析不到 `@deepseek-ai/schemastery` | **已修**。根 `.npmrc` 加 `public-hoist-pattern[]=@deepseek-ai/*`、`package.json` 显式声明 3.19.0；启动日志 `did not activate` 计数为 **0**，插件正常激活 |
| 3 | 账号占位符只提示不阻断 | **已修**。改为 fail-fast，并精确报到行：`cordis.patch.yml:19`、`:768`。回填后重跑，检查通过 |
| 4 | chrome-devtools 的 Edge 路径反斜杠丢失 | **未修好**，见下面 Bug 2 |
| 5 | 首次启动把 tracked 文件改脏 | **已修**。`DSH.ps1` 仓库内已带 BOM；补丁账本改写到 `~/.dsh/storages/patch-ledgers/`。首次启动后 `git status` **完全干净** |
| 6 | `-RegistryMirror` 管不到第 1 步引擎安装 | **已修**。第 1 步已带 `--registry`，实测走镜像完成（14m42s，含 node-pty postinstall 拷 `conpty.dll`） |

引导链路本身也顺：profile 同步、29 个 skills 部署、`.bootstrap-backup-20261211-105501` 自动备份、profile 208 包安装、`dsh-mcp-client` 补装、shadowed-deps junction 修复，全部完成，`EXIT=0`；Web UI `HTTP 200`。

---

## Bug 1（功能缺失，干净机器必踩）补丁顺序冲突，P4 熔断补丁整组失败

**现象**：干净 clone 后第一次 `DSH.ps1`，自检链直接红两条：

```
[失败] 内核补丁：内核 P4 补丁（agent-loop/compaction/tools）: exit 2 | mode=apply groups=3 targets=68
 | [compaction-basic] ANCHOR DRIFT: ...\dsh-compaction-basic\lib\index.js
 |   - p4-breaker-fields: find matched 0 time(s), no present marker
 |     × 5 个副本（dsh-base / dsh-compaction-basic / dsh-sdk-minimal / dsh-web-app / dsh）
 | summary: applied=1 already=62 failures=5

[fail] kernel P6 blocked-reason + compaction breaker (prevents silent turn ends):
       anchor '' matched  times (expected 1); upstream structure may have changed, file left untouched
[!!] turn silent-blocked repair NOT applied: ...ANCHOR DRIFT...
```

**影响**：`p4-compaction-breaker`（拒绝次数熔断字段 + 熔断状态）在 5 个副本上都没打上，`防静默断轮` 这条保护链实际是断的。Web 能开、能聊，所以不容易发现。

**根因**：两个补丁改同一个构造函数，而自检链的执行顺序把它们排反了。

1. `DSH.ps1` 的自检清单里，`DSH-fix-compaction-settings.ps1` 在 **:369**，`DSH-fix-kernel-patches.ps1` 在 **:443** —— 前者先跑。
2. `DSH-fix-compaction-settings.ps1` 会把 `compaction-basic` 的构造函数改写成 volatile 配置版本，插入 `/* DSH-PATCH:compaction-volatile-settings */` 和 `Object.defineProperty(this, "config", …)`。
3. `tools/patch-agent-loop.mjs` 的 `p4-breaker-fields` 锚点是**改写前**的原文：

   ```js
   constructor(ctx, config = {}) {
       super(ctx);
       this.config = resolveConfig(config);
       if (this.config.auto) this._registerAutomaticCompaction();
   }
   ```

   改写后 `this.config = resolveConfig(config)` 这行没了，锚点自然 0 命中。

打包机上一直没暴露，是因为那边 P4 早就打过了（旧仓库里还带着 committed 的 `tools/patches/agent-loop-p4.SHA256.json` 账本，脚本读到就 `already patched` 直接跳过）。`78922be` 把账本挪出仓库、改成机器本地，干净机器第一次必须真打 —— 顺序冲突这才显形。

**验证（做过的对照实验）**：

1. 5 个副本都有 `.dsh-orig-compactschema` 备份（volatile 改写前的原文），把它们还原成 pristine；
2. 先跑 `DSH-fix-kernel-patches.ps1` → `内核补丁：1 处`（5 个路径是同一 inode 的硬链接，实际一处即全部），**无 ANCHOR DRIFT**；
3. 再跑 `DSH-fix-compaction-settings.ps1` → `[patch-index] 补丁成功：schema volatile + modelPolicy 隔离 + config getter`，两个标记同时存在（`p4=True volatile=True`）；
4. 再启动 DSH → `内核补丁：全部就位`，P6 无 fail，`turn blocked-reason markers in 3/3`。

**修复建议**：把 `DSH-fix-kernel-patches.ps1` 在自检清单里提到 `DSH-fix-compaction-settings.ps1` **之前**（P4 先占住构造函数的原始锚点，volatile 改写在其后叠加，两者可共存，上面的实验已证明）。另外建议给 `p4-breaker-fields` 加一个"已含 volatile 块"的变体锚点，让顺序错了也能自愈，而不是把整组 5 个目标判失败后只留一条日志。

注意这不是"第一次启动偶发"：volatile 标记一旦写进去，`DSH-fix-compaction-settings.ps1` 后续会判 `already` 直接跳过，而 P4 每次启动仍会 DRIFT —— 不手工还原 + 换序，它会一直红（本机是手工还原 pristine 并按新顺序重跑后才转绿的）。

---

## Bug 2（功能缺失，上轮第 4 项修复无效）Edge 路径加引号，引号成了路径的一部分

**现象**：启动日志里 MCP 的实际参数是：

```
npm notice run chrome-devtools-mcp --executablePath='C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe' --no-usage-statistics
```

**根因**：`profile/cordis.patch.yml:1443` 现在写的是

```yaml
- "--executablePath='C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe'"
```

YAML 的双引号只是 YAML 的字符串界定符，里面的单引号是**值的一部分**。传给子进程的 argv 就是带单引号的这一整串，而 Windows / Node 的 `spawn` 不会替你剥单引号（单引号在 cmd 里根本不是引号字符）。

实测：

```
fs.existsSync("'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe'")  => false
fs.existsSync("C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe")    => true
```

`chrome-devtools-mcp` 内部走 puppeteer `spawn(executablePath, args)`，拿到的是前者，等于一个不存在的可执行文件。

**影响**：`mcp__chrome_devtools__*` 这组工具在真正调用时会以"启动浏览器失败"告终；而启动阶段只打一行 `npm notice`，不报错，很难察觉。

**修复**：**去掉单引号**，只保留正斜杠即可（参数是作为单个 argv 元素传的，空格不需要额外加引号）：

```yaml
- '--executablePath=C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe'
```

更稳的做法仍是 bootstrap 探测 `msedge.exe` 实际位置后回填，探测不到就删掉整段（README 里本来也是这个建议）；顺带这里用 `npx` 每次启动都要联网取包，建议换成已安装的本地 bin。

---

## Bug 3（功能缺失，每次启动必现）profile 写入锁竞争，terminal bundle 采纳永远失败

**现象**：干净安装后每次启动都稳定出现一行：

```
[gitbash-shell] persistent terminal adoption failed: atomic-write: timed out waiting for the writer lock at C:\Users\...\.dsh\profiles\web\package.json.lock
```

**根因**：`dsh-gitbash-shell` 在同一个 ready 钩子里并发起了**两个** profile 写入，锁目标完全相同（`<profile>/package.json`）：

- `src/index.js:1898`：persistent terminal 采纳；
- `src/index.js:1940`：global PTC SDK 补丁（注释里也写明"Same lock target as the terminal adoption"）。

两个 `run()` 都是 fire-and-forget，同时抢同一把文件锁，`@deepseek-ai/dsh-atomic-write` 的默认等待时间短，抢输的那个直接 `timed out`，异常被 `problemLog` 吞成一行警告。

**影响**：`~/.dsh/profiles/web/cordis.patch.yml` 的 `LastWriteTime` 停在 bootstrap 时刻（10:54），两次启动都没写进去 —— 说明 terminal bundle 采纳**一次都没成功**，侧栏终端的 Git Bash insert 段没被持久化。抢占结果看时序，属于"时好时坏"的静默失效。

**修复**：插件内部串行化（一个模块级 promise 队列，或两个写入共用同一个 `withFileLock` 调用），不要两个并发；或把锁超时调大 + 重试。判定标准很简单：启动日志不该出现这行，且 `cordis.patch.yml` 的 mtime 应在启动后更新一次。

---

## Bug 4（诊断信息误导）失败汇总打出 `anchor '' matched  times`

**现象**：Bug 1 里那条 `[fail] ... anchor '' matched  times (expected 1)`，锚点名和命中次数都是空的，读者只能猜。

**根因**：`DSH.ps1:503` 附近对"脚本用 `Failed=$true` 报失败"的分支，无条件读 `$result.AnchorName` / `$result.AnchorHits`。但 `DSH-fix-kernel-patches.ps1` 返回的是 `Failed` + `Detail`（`:130`），根本没有这两个字段 —— 于是拼出空值。

**修复**：该分支先判 `AnchorName` 是否为空；为空时改打 `Detail`（脚本本身已经把 `ANCHOR DRIFT / failures=5` 写在 Detail 里了），或在 `DSH-fix-kernel-patches.ps1` 的返回对象里补 `AnchorName`/`AnchorHits`。

---

## 建议补一条：pnpm 版本前置校验

`78922be` 把"跳过会挂死的生命周期脚本"交给根 `pnpm-workspace.yaml` 的 `allowBuilds` 白名单。但 `allowBuilds` 是 **pnpm 10+** 的语义，pnpm 9 不认，**所有** postinstall 照跑。本次在 pnpm 9.15.4 上第 1 步跑了 14m42s（`cloudflared` 那类脚本没挂死，属运气），换台网络差一点的机器很可能复现 12-09 记录过的十几分钟卡死。

建议 `bootstrap.ps1` 第 0 步加一条：`pnpm --version` 主版本 < 10 时明确警告（"allowBuilds 不生效，生命周期脚本将全部执行"），或在 README 的前置要求里把 pnpm 最低版本写死。

---

## 复现清单

```powershell
# 1. 干净机器（本机是把 D:\dsh 与 ~\.dsh 整体丢进回收站后重来）
git clone git@github.com:JiewiW/dsh-portable.git D:\dsh
cd D:\dsh
# 2. 第一次引导：会在账号占位符处 fail-fast（设计如此），按提示回填后重跑
powershell -ExecutionPolicy Bypass -File .\bootstrap.ps1 -NodeHome 'C:\Program Files\nodejs' -WebPort 3099 -SkipLaunch
# 3. 启动：看 Bug 1（内核补丁 ANCHOR DRIFT）、Bug 3（writer lock）
powershell -ExecutionPolicy Bypass -File .\DSH.ps1 -DshRoot 'D:\dsh' -NodeHome 'C:\Program Files\nodejs' -WebPort 3099 -NoBrowser
# 4. git status 应为空（上轮 Bug 5 已修）
git status --porcelain
```
