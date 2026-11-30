# dsh-portable 新机复刻缺陷报告

> 目标：把本仓库（`JiewiW/dsh-portable`，main 分支 = 0.2.2-rc.5 配方）落到一台**没有预置任何 DSH 状态**的 Windows 机器上，跑出一条「与打包机一致」的 DSH。
> 本报告记录实测中**所有让这一步无法一次跑通**的缺陷，按文件缺失 / 代码缺失 / 版本问题 / 环境与可移植性分类，每条给出证据、根因、影响与处置状态。
>
> - 实测机器：Windows 10 19045 x64、Node v24.19.0、pnpm 11.22.0、Windows PowerShell 5.1.19041.6456
> - 仓库：`git@github.com:JiewiW/dsh-portable`，main @ `df6a9d42bdb116e79bf0714a645ac45c8491a6ce`
> - 复现方式：clone 仓库 → `powershell -ExecutionPolicy Bypass -File .\bootstrap.ps1` → `powershell -ExecutionPolicy Bypass -File .\DSH.ps1`
> - 状态图例：`已修` = 已改本仓库并推送；`待修` = 仅有记录，需另行决策

---

## 0. 一览

| # | 类别 | 缺陷 | 严重度 | 状态 |
|---|---|---|---|---|
| 1 | 文件缺失 | `tools/patch-softcut-port-022.mjs` 从未入库（上游也没有） | 高 | 已修（改为跳过）／能力仍缺 |
| 2 | 文件缺失 | `profile/pnpm-workspace.yaml` 从未入库，且 bootstrap 不部署 | 高 | 已修 |
| 3 | 代码缺陷 | PS 5.1 下 `[CmdletBinding()]` 脚本 param 默认值里的 `$PSScriptRoot` 为空 | 高 | 已修 |
| 4 | 代码缺陷 | 5 个 `.ps1` 缺 UTF-8 BOM，PS 5.1 按 ANSI 解码中文注释 | 中 | 已修 |
| 5 | 代码缺陷 | `shadowed-deps` ① 号检查的目标路径在 0.2.2 布局下不存在 → 静默失效 | 高 | 待修 |
| 6 | 代码缺陷 | profile 缺 peer 依赖（`dsh-error`/`cordis`/`react`…），`autoInstallPeers: false` | 高 | 待修（可由 ⑤ 覆盖） |
| 7 | 代码缺陷 | `node_modules` 健康检查的 linker 判定读不到键 → 精简布局 profile 被误判损坏 | 中 | 已修 |
| 8 | 可移植性 | 自检链不传 `-DshRoot`，8 个脚本把根目录写死 `'D:\dsh'` | 高 | 待修 |
| 9 | 版本/源 | `dsh-plugin-dev-kb@1.8.6` 在 npmmirror 上不存在（404） | 中 | 已修（文档兜底） |
| 10 | 版本/源 | `codeload.github.com` 拉 `github:` 依赖频繁超时 | 中 | 已修（文档兜底） |
| 11 | 版本/源 | `dsh-derive-watcher` 锁在 0.4.3，最新 0.5.0 | 低 | 已修 |
| 12 | 版本/布局 | 0.2.2 引擎 `node_modules/@deepseek-ai` 只暴露 `dsh`，工作区外插件解析不到 peer | 高 | 待修（需按机调整） |
| 13 | 配置 | `cordis.patch.yml` 3 处账号占位符需回填，bootstrap 不校验 | 中 | 待修 |
| 14 | 残留 | 旧机遗留脚本（`DSH-fix-chat-history-window.ps1` 等）不在配方内 | 低 | 记录 |

---

## 1. 文件缺失

### 1.1 `tools/patch-softcut-port-022.mjs` 从未入库 —— 最硬的一处

**现象**

自检链跑到内核补丁这一步直接报红：

```
[失败] 内核补丁：生成中途截停 soft-cut 端口（0.2.2）: exit 1 |
  Error: Cannot find module 'D:\dsh\tools\patch-softcut-port-022.mjs'
  code: 'MODULE_NOT_FOUND'
```

**证据**

- 引用位置：`DSH-fix-kernel-patches.ps1:103`（修复前是 101 行的无条件调用，现已改为「存在才执行」）
  ```powershell
  $steps += Invoke-PatchStep -Label '生成中途截停 soft-cut 端口（0.2.2）' -Arguments @(
      (Join-Path $DshRoot 'tools\patch-softcut-port-022.mjs'), 'apply', '--yes'
  )
  ```
- 仓库 `tools/` 下只有 `apply-softcut-port.mjs` 的同族（`trace-softcut.mjs`），**没有 022 变体**。
- 上游 `JiewiW/dsh-cot-anchor`（main）全仓递归查 `softcut` 也只有：
  ```
  docs/incident-20261007-softcut-budget-exhaustion.md
  docs/softcut-kernel-port.md
  test-softcut-budget.mjs / test-softcut-fix.mjs / test-softcut.mjs
  test/external-softcut.test.mjs
  tools/apply-softcut-port.mjs
  tools/trace-softcut.mjs
  ```
  → 这个补丁器**在任何公开/上游位置都不存在**，只可能存在于打包机的未提交工作区。
- 现有的 `apply-softcut-port.mjs` 不能顶替：其白名单写死
  ```js
  const SUPPORTED_KERNEL_VERSIONS = ["0.2.0-rc.2"];
  ```
  在 0.2.2-rc.5 上会「内核版本自检失败，拒跑」。
- 本机全盘搜索 `patch-softcut-port*` → 0 命中，确认不是「本机丢了」而是「从未入库」。

**影响**

1. 新机每次启动都把自检链打红；由于该步骤与 P6 补丁在同一个脚本里，失败还会连带把**已经成功应用**的 P6 blocked-reason 补丁标成 `[fail]`，干扰判读。
2. 功能缺失：`dsh-cot-anchor` 启动时打印
   ```
   [cot-anchor] 当前内核没有掐断能力：宿主钩子 agent/soft-cut 不存在（上游自 0.1.5-rc.3 起移除）。
   插件的「生成中途截停」（伪工具调用 / 重复循环 / 语义空转 / 转折句 / 数字流退化）本次全部不会生效
   ```
   即 rc.5 内核原生没有 soft-cut 钩子，本应由 022 补丁器重建。cot-anchor 其余能力（纪律注入、恢复指引）不受影响。

**处置**

- 已修：脚本改为「工具存在才执行，缺失则记一条 `[skip]` 而不是失败」，并在 README 排错节写明代价。
- 仍缺：要把「生成中途截停」真正做回来，需要**重新实现**一个面向 0.2.2 内核的补丁器（在 chunk 循环里派发 waterfall + 独立 softCutAbort），并提交进 `tools/`。这是独立工程。

### 1.2 `profile/pnpm-workspace.yaml` 从未入库

**现象**

`pnpm install` 在 profile 里可能报：

```
ERR_PNPM_GIT_DEP_PREPARE_NOT_ALLOWED
```

且刚发布的包会被 pnpm 11 的发布年龄策略拦下。

**证据**

仓库 `profile/` 只有 `.npmrc / cordis.patch.yml / cordis.yml / package.json / pnpm-lock.yaml`。而配方里有 **10 个 `github:` fork 依赖**（billion-context、dsh-doc-review、dsh-injection-tune、dsh-naonao、dsh-sampling-sliders、dsh-session-window、dsh-side-coder、dsh-skill-quality-gate、dsh-subtodo-trace、dsh-token-badges），它们需要构建脚本授权。

这台机器上原本存在的 `~/.dsh/profiles/web/pnpm-workspace.yaml` 带着全部必需设置，**但它不在配方里**：

```yaml
packages: [ . ]
nodeLinker: hoisted
autoInstallPeers: false
onlyBuiltDependencies: [node-pty, protobufjs, esbuild, '@swc/core', '@deepseek-ai/dsh-subprocess-local', '@google/genai', koffi, onnxruntime-node, sharp]
allowBuilds:
  # ---- git 仓库整体授权（pnpm 11+ 仓库形式，不含 #commit）----
  'billion-context@git+https://github.com/JiewiW/billion-context.git': true
  'dsh-injection-tune@git+https://github.com/JiewiW/dsh-injection-tune.git': true
  ... (共 10 条)
minimumReleaseAgeExclude:
  - '...@3.18.3 || 3.24.1'   # 共 37 条
```

两条硬性规则都在这里：

- `allowBuilds` 的键必须是**仓库形式** `pkg@git+https://github.com/owner/repo.git`，不能钉 `#commit`（pnpm 11 会把 codeload tarball 归一化成仓库形式再比对，SHA 形式每轮 repin 必然失配）。
- `minimumReleaseAgeExclude` 用来豁免「刚发布不久」的版本（本次新增 `dsh-derive-watcher@0.5.0` 就靠它）。

**影响**

新机按 README 走 bootstrap，这一步必然出问题：git 依赖构建被拦 / 新版本被年龄策略拒。

**处置**

已修：把合并后的 `pnpm-workspace.yaml` 纳入 `profile/`，并让 `bootstrap.ps1` 的部署清单带上它（原来只部署 5 个文件）。

### 1.3 配方外的本机脚本（残留风险）

本机 `D:\dsh` 上有、但**不在配方里**的脚本：

| 文件 | 说明 |
|---|---|
| `DSH-fix-chat-history-window.ps1` | 早期用内核常量裁剪长会话窗口的补丁。README 已说明「长会话窗口已改为 `dsh-session-window` 插件，该脚本已从仓库移除」——**留在旧机上会与插件互斥**（两个裁剪器打架）。 |
| `DSH-fix-doc-review-patches.ps1` | 配方改为 `github:JiewiW/dsh-doc-review#v0.3.7` + `tools/install-docreview-github-to-web.ps1` 一套，旧脚本不再参与自检链。 |
| `DSH-fix-profile-local-plugin-junctions.ps1` | 在仓库里，但**不在** `DSH.ps1` 的自检链里，属于手动收尾脚本（依赖 `D:\dsh` 下有同名本地检出目录，新机不会有）。 |

---

## 2. 代码缺失 / 逻辑缺陷

### 2.1 PS 5.1：`[CmdletBinding()]` 脚本的 `$PSScriptRoot` 在 param 默认值里为空

**现象**

`powershell -ExecutionPolicy Bypass -File D:\dsh\DSH.ps1` 一启动就满屏红字，且**服务起不来**：

```
  Workspace
Test-Path : Cannot bind argument to parameter 'LiteralPath' because it is an empty string.
  At D:\dsh\DSH.ps1:112 char:34
+ if (-not (Test-Path -LiteralPath $DshRoot)) {
Join-Path : Cannot bind argument to parameter 'Path' because it is an empty string.
  At D:\dsh\DSH.ps1:115 char:26
+ $dshLauncher = Join-Path $DshRoot 'node_modules\.bin\dsh.cmd'
```

自检链 10 个检查项**全部** `[fail]`，最后 `& $dshLauncher` 报
`The expression after '&' in a pipeline element produced an object that was not valid.`

**根因（最小复现）**

```powershell
# p3_cbt.ps1
[CmdletBinding()]
param([string]$D = $PSScriptRoot)
Write-Host ("A=[{0}]" -f $D)
```

| 启动方式 | 结果 |
|---|---|
| PS 5.1 `powershell -File` | `A=[]` ← **空** |
| PS 5.1 `& p3_cbt.ps1`（调用运算符） | `A=[D:\dsh\_tmp]` ✅ |
| PS 7 `pwsh -File` | `A=[D:\dsh\_tmp]` ✅ |

带 `[CmdletBinding()]` 的脚本在**参数绑定阶段** `$PSScriptRoot` / `$PSCommandPath` 尚未赋值；`powershell -File` 这种启动方式会在绑定后才设置它们，于是默认值拿到空串。去掉 `[CmdletBinding()]` 或改用 `&` 调用即正常。

**受影响文件**

- `DSH.ps1:34` — `[string]$DshRoot  = $PSScriptRoot,`（致命：整条自检链与启动都废）
- `DSH-fix-liangshen-lever-state.ps1:12` — `param([switch]$Silent, [string]$DshRoot = $PSScriptRoot)`
- `DSH-fix-session-encoding-strays.ps1:40` — `[string]$QuarantineRoot = (Join-Path $PSScriptRoot 'backup\session-encoding-strays'),`

**为什么打包机没暴露**：`bootstrap.ps1` 显式传了 `-DshRoot $RepoRoot`，绕过了默认值；只有 README 里「以后每天怎么开」那条命令（不带 `-DshRoot`）会踩。

**处置**

已修：三处默认值改为 `''`，在 param 块之后的 body 里解析（body 中取 `$PSScriptRoot` 在 5.1 下可靠）。

### 2.2 5 个 `.ps1` 缺 UTF-8 BOM

**现象**：PS 5.1 把无 BOM 的 UTF-8 按 ANSI(GBK) 解码，中文注释变乱码，个别位置会连带破坏字符串边界 → 解析错或语义损坏。

**缺失清单**（已补）：

```
bootstrap.ps1
DSH-fix-liangshen-lever-state.ps1
DSH.ps1
tools/bili-ref-watch.ps1
tools/diag-parsecheck.ps1
```

其余 `.ps1` 本来就带 BOM。

**处置**：已修（补 `EF BB BF`，并已推送到仓库）。

### 2.3 `shadowed-deps` ① 号检查在 0.2.2 布局下静默失效

**脚本意图**（`DSH-fix-profile-shadowed-deps.ps1` 头部注释）：

> profile 里 `@deepseek-ai` 下少数「核心包」应为指向安装树的 junction。一旦 pnpm 把它落成实体目录，同一个包就会有两份 module 实例，模块级 Symbol（例如 cordis Service/Symbol.for 注册表）随之分裂。

**实现**：默认核心包清单

```powershell
[string[]]$CorePackages = @('cosmokit', 'dsh-tools', 'schemastery')
```

目标路径 = `<DshRoot>\node_modules\@deepseek-ai\<pkg>`。

**问题**：0.2.2-rc.5 的引擎安装树里，这个目录**只有 `dsh`**：

```
D:\dsh\node_modules\@deepseek-ai\
└── dsh            (Junction → .pnpm\@deepseek-ai+dsh@0.2.2-rc.5_…\node_modules\@deepseek-ai\dsh)

cosmokit       → 不存在
dsh-tools      → 不存在
schemastery    → 不存在
```

其余 `@deepseek-ai/*` 全在 `.pnpm\<pkg>@<ver>_<hash>\node_modules\@deepseek-ai\` 下。三个目标全部不存在 → ① 号检查**全部跳过**，不报错、不提示。

**后果**

1. profile 里的 `@deepseek-ai/*` 全部保持**实体副本**（实测 `LinkType` 为空），与引擎实例各存一份 → 正是该脚本要防的 Symbol 分裂风险。
2. 实体副本**缺 peer 依赖**，运行时解析失败（见 2.4）。

### 2.4 profile 缺 peer 依赖，`autoInstallPeers: false` 让实体副本不可用

**现象**

从 profile 目录里直接 import：

```
$ cd ~/.dsh/profiles/web
$ node --input-type=module -e "import('@deepseek-ai/dsh-llm').then(...).catch(e=>console.log(e.code, e.message))"
FAIL ERR_MODULE_NOT_FOUND Cannot find package '@deepseek-ai/dsh-error'
  imported from C:\Users\…\.dsh\profiles\web\node_modules\@deepseek-ai\dsh-llm\lib\index.js
```

**证据**

`@deepseek-ai/dsh-llm@0.2.2-rc.5` 的 `package.json`：

```json
"dependencies": { "@deepseek-ai/dsh-util-crypto": "...", "schemastery": "...", "zod": "...",
                  "@deepseek-ai/dsh-timeout": "...", "@deepseek-ai/dsh-brand": "...",
                  "@deepseek-ai/dsh-util-values": "...", "@deepseek-ai/dsh-typert-protocol": "..." },
"peerDependencies": { "@deepseek-ai/cordis": "~4.1.0",
                       "@deepseek-ai/dsh-brand": "0.2.2-rc.5",
                       "@deepseek-ai/dsh-error": "0.2.2-rc.5" }
```

`dsh-error` 是 **peer**，不是 dependency。而 profile 的 `autoInstallPeers: false`，配方 `package.json` 也没直接声明它 → 不会被安装。

**缺什么（对配方全部直接依赖逐个枚举 peerDependencies 与实际在位情况比对）——24 项**：

| 缺失 peer | 谁需要 |
|---|---|
| `@deepseek-ai/dsh-error` | dsh-llm、dsh-attachment |
| `@deepseek-ai/cordis` | dsh-llm / dsh-settings / dsh-attachment / dsh-atomic-write / dsh-client-ui-* / dsh-home-paths / dsh-host-webserver / dsh-llm-pi-ai / dsh-auto-memory / dsh-connect-* / dsh-gitbash-shell / dsh-plugin-dev-kb / dsh-session-kit |
| `@deepseek-ai/dsh-brand` | dsh-llm（本次已在位） |
| `react` / `react-dom` | dsh-connect-trae / dsh-connect-workbuddy / dsh-session-kit / dsh-skill-manager |
| `@deepseek-ai/dsh` | dsh-web-all / cot-anchor / derive-watcher / gitbash-shell / step-governor |
| `@deepseek-ai/dsh-session` | dsh-settings、dsh-session-kit |
| `@deepseek-ai/dsh-system-prompt` / `dsh-client-ui-*` / `dsh-compaction-basic` / `dsh-api-*` / `dsh-fs` / `dsh-launch-environment` / `dsh-credentials` / `dsh-authorization` / `dsh-storage-domain` / `dsh-session-log-export` / `dsh-bash-sandbox` / `dsh-client-locale` / `dsh-client-connection` | dsh-session-kit、dsh-llm-pi-ai 等 |

**影响**：profile 里的实体副本**在运行时不可用**。之所以整机仍能跑，是因为 DSH 宿主自带一个模块解析钩子，把 `@deepseek-ai/*` 解析到引擎树；**只有当插件的真实路径落在 profile 之外时**，钩子不兜底，就会炸（见 4.3）。

**处置**：待修。两条可行路线：
- (a) 修 2.3：让引擎根 `@deepseek-ai` 重新暴露这些包（junction 到 `.pnpm` 副本），`shadowed-deps` ① 号即可正常工作，profile 全部变成指向引擎实例的 junction —— peer 自然齐全、Symbol 不分裂。
- (b) 在 profile 里显式声明这些 peer 并让 `autoInstallPeers` 保持 false —— 但会引入一份独立实例，与该脚本的设计意图相悖。

推荐 (a)。

### 2.5 `node_modules` 健康检查的 linker 判定读不到键

**现象**

每次启动都出现：

```
[fail] profile node_modules health (auto-rebuild broken hard links after migration): 1 items
       - sb-side-coder-flash：重建后仍不健康：顶层目录仅 2（阈值 20）
```

**根因**

`DSH-fix-profile-node-modules.ps1` 按 `.modules.yaml` 里的 `nodeLinker` 分流：

```powershell
if ($yamlText -match '"nodeLinker":\s*"([A-Za-z]+)"') { $linker = $Matches[1] }
...
if ($linker -eq 'isolated') { /* 校验直接依赖是否齐全 */ }
if ($topDirs -lt $MinDirs) { /* 判死：顶层目录仅 N（阈值 20） */ }
```

但 **pnpm 11 的 `.modules.yaml` 根本不写 `nodeLinker` 键**（实测 web 与 sb-side-coder-flash 两个 profile 的 `.modules.yaml` 都没有）→ `$linker` 恒为 `unknown` → isolated 分支永不命中 → 一律落到「顶层 < 20 即损坏」的旧阈值。

`sb-side-coder-flash` 是单依赖沙箱 profile（只有一个 `file:` 依赖指向 web 的 side-coder），isolated 布局下顶层天然只有 `.pnpm` + 1 个插件 = 2 项 → 被误判损坏。

**后果**：每次启动都把它的 `node_modules` 移走备份、重装一遍、再判定失败 → `node_modules.bak-broken-*` 目录持续堆积，且拖慢启动。

**处置**：已修：阈值分支先看「`package.json` 声明的直接依赖是否都在位」，齐全即判健康（精简布局），只有缺依赖才判死。

---

## 3. 版本问题

### 3.1 `dsh-derive-watcher` 锁在 0.4.3，最新 0.5.0

- 配方 `profile/package.json` 锁 `"dsh-derive-watcher": "0.4.3"`；npm 最新 **0.5.0**（发布于 2026-11-30 03:59，对应上游 tag `v0.5.0`，commit `4aa81ec`）。
- 0.5.0 的 peer 范围 `@deepseek-ai/dsh >=0.2.0-rc.1 <0.3.0-0` 覆盖 0.2.2-rc.5 → 兼容。
- 0.5.0 当天发布 → 会被 pnpm 的发布年龄策略拦下，需要 `minimumReleaseAgeExclude` 放行。

**处置**：已修 —— `profile/package.json` 与 `profile/pnpm-lock.yaml` 均锁到 0.5.0（integrity `sha512-1C+OoWIfAFZ1YddkIP3Q20iidHfFA09LbvGP4HesV1JkpWAjAL2wInDKCWpEw7eVxA7L78TO5d0FNS1dOVYjNg==`），并在 `pnpm-workspace.yaml` 补 `dsh-derive-watcher@0.5.0` 豁免。

### 3.2 npmmirror 落后于 npm 官方源

**现象**

```
[ERR_PNPM_FETCH_404] GET https://registry.npmmirror.com/dsh-plugin-dev-kb/-/dsh-plugin-dev-kb-1.8.6.tgz: Not Found - 404
No authorization header was set for the request.
```

重解析时还会报：

```
[ERR_PNPM_NO_MATCHING_VERSION] No matching version found for dsh-plugin-dev-kb@1.8.6 while fetching it from https://registry.npmmirror.com/
The latest release of dsh-plugin-dev-kb is "1.8.5".
```

**证据**：逐个核对配方全部 registry 依赖在 npmmirror 上的可用性 —— **只有这一个**缺失：

| 源 | 最新版本 |
|---|---|
| registry.npmmirror.com | 1.8.5 |
| registry.npmjs.org | 1.8.6 |

**关键性质**：锁文件对 registry 包只记 `integrity`、**不记 tarball URL**，所以两个源通用，官方源装出来的树与镜像源可互换。

**处置**：已修 —— 本次安装用 `pnpm install --registry=https://registry.npmjs.org` 完成；README 排错节写入兜底命令。配方 `.npmrc` 仍默认 npmmirror（国内更快）。

### 3.3 `codeload.github.com` 拉 `github:` 依赖频繁超时

**现象**

```
[WARN] GET https://codeload.github.com/JiewiW/dsh-side-coder/tar.gz/3c6c2cb… error (23). Will retry in 1 minute.
TimeoutError: The operation was aborted due to timeout
```

`github:` 依赖的 tarball 走 codeload，实测单包 5.7 MB、速率仅 14–29 KiB/s，默认超时必挂。

**处置**：已修 —— 用 `--fetch-timeout=300000 --fetch-retries=5 --network-concurrency=3` 重试成功；README 已记录。

### 3.4 0.2.2 引擎的 `node_modules` 布局变化

见 2.3 / 2.4：引擎根 `@deepseek-ai` 只暴露 `dsh`，其余包下沉到 `.pnpm`。这直接导致：

- `shadowed-deps` ① 号检查的目标路径全部失效；
- profile 的实体副本缺 peer 而不可用。

### 3.5 插件集合换代（旧机残留 / 新机缺件）

| 配方（rc.5） | 旧机（rc.2） | 说明 |
|---|---|---|
| `dsh-session-window` | — | 新增，取代内核层的 `DSH-fix-chat-history-window.ps1` |
| `dsh-subtodo-trace` | — | 新增（GitHub pin） |
| `dsh-session-id` | `dsh-session-info` | 改名 |
| — | `dsh-qoder-connect` | 配方已移除 |
| — | `dsh-context` | 配方已移除 |
| `@a9i5k4/dsh-auto-memory` 3.3.15 → **3.4.6** | | |
| `dsh-cot-anchor` ^0.4.7 → **0.4.7**（定版） | | |
| `dsh-step-governor` 0.3.0 → **0.3.1** | | |
| `dsh-session-kit` 6.1.0 → **7.0.0** | | |
| `dsh-connect-trae` 4.8.0 → **4.19.3**；`dsh-connect-workbuddy` 5.18.1 → **5.33.0** | | |

旧机直接套用配方时，`node_modules` 里会残留 `dsh-qoder-connect` / `dsh-context` / `dsh-session-info` 的实体目录；`pnpm install` 不会自动清理它们，可能被插件扫描误加载。

### 3.6 已退休但仍在配方里的脚本

- `tools/patch-session-append-ignorable.mjs`：宿主 0.2.2 的 `dsh-session` 已原生支持 `SessionEvent.ignorable`，该补丁退休。
- `DSH-fix-softcut-unlimited.ps1` / `DSH-restore-softcut-unlimited.ps1`：0.2.2 已移除 `decideSoftCutBudget` / `shouldShortCircuitSoftCut` / `phase.abortTurn`，锚点全部失效，只会产生 ANCHOR DRIFT 噪音（`DSH.ps1` 已把它们从链里注释掉，但文件仍留在仓库里）。

---

## 4. 环境与可移植性

### 4.1 自检链不传 `-DshRoot`，8 个脚本把根目录写死 `'D:\dsh'`

**事实**

`DSH.ps1` 的自检链调用方式：

```powershell
$scriptPath = Join-Path $DshRoot $check.File
...
try { $result = & $scriptPath -Silent }
```

**只传 `-Silent`，不传 `-DshRoot`**。而下列脚本的默认值写死了 `D:\dsh`：

```
DSH-fix-kernel-patches.ps1:39          [string]$DshRoot = 'D:\dsh'
DSH-fix-plugin-script-encoding.ps1:44  [string]$DshRoot = 'D:\dsh'
DSH-fix-profile-local-plugin-junctions.ps1:19  [string]$DshRoot = 'D:\dsh'
DSH-fix-profile-shadowed-deps.ps1:43   [string]$DshRoot = 'D:\dsh'
DSH-fix-silent-blocked.ps1:38          [string]$DshRoot = 'D:\dsh'
DSH-fix-softcut-unlimited.ps1:45       [string]$DshRoot = 'D:\dsh'
DSH-restore-softcut-unlimited.ps1:54   [string]$DshRoot = 'D:\dsh'
tools/install-governance-plugins-to-web.ps1:29 [string]$DshRoot = 'D:\dsh'
```

**影响**：README 明确写着「想放别的地方也行，把路径换成你自己的」，但在**非 `D:\dsh` 路径**下，自检链里的补丁脚本会去操作一个不存在的 `D:\dsh` → 补丁实际没打在新机上（静默 skip 或报错）。也就是说，配方目前**只在 `D:\dsh` 路径下成立**。

**处置**：待修。建议两处一起改：
1. `DSH.ps1` 调用改为 `& $scriptPath -Silent -DshRoot $DshRoot`；
2. 各脚本默认值改为 `''` + body 内回落 `$PSScriptRoot`（与 2.1 同款修法）。

### 4.2 PowerShell 版本：README 用的是 5.1，仓库脚本按 7 假设

README 通篇用 `powershell -ExecutionPolicy Bypass -File`（= Windows PowerShell 5.1），而脚本里大量用 `pwsh 7` 才稳的特性/写法（`$PSScriptRoot` 在 param 默认值中的可用性、UTF-8 无 BOM 的默认解码）。二者的差异就是 2.1 / 2.2 两个缺陷的来源。

**处置**：待修（随 2.1 / 2.2 的修法一并消解）。建议 README 明确写「用 pwsh 7 启动」或让脚本对 5.1 全面兼容。

### 4.3 工作区外的插件（junction 指向本机检出）解析不到 peer

**现象**

```
dsh: warning: 1 entry did not activate
dsh-cot-anchor (dsh-cot-anchor): failed to import:
  Error [ERR_MODULE_NOT_FOUND]: Cannot find package '@deepseek-ai/dsh-llm'
  imported from D:\dsh\dsh-cot-anchor\lib\index.js
```

**根因**：profile 里 `dsh-cot-anchor` 是指向 `D:\dsh\dsh-cot-anchor`（本机开发检出）的 junction。插件的真实路径落在 profile 之外 → 宿主那个「`@deepseek-ai/*` → 引擎树」的解析钩子不覆盖 → 退回普通 Node 解析 → 沿 `D:\dsh\dsh-cot-anchor\lib` → `D:\dsh\dsh-cot-anchor\node_modules` → `D:\dsh\node_modules` 一路向上，而 `D:\dsh\node_modules\@deepseek-ai` 下**只有 `dsh`**，没有 `dsh-llm` → 解析失败。

**处置**（按机调整，未进配方）：在检出目录下建作用域 junction

```
D:\dsh\dsh-cot-anchor\node_modules\@deepseek-ai
  → D:\dsh\node_modules\.pnpm\@deepseek-ai+dsh-llm@0.2.2-_5c1ba…\node_modules\@deepseek-ai
```

该目标目录内 `cordis / dsh-brand / dsh-error / dsh-llm / dsh-timeout / …` 齐全，peer 作为同级兄弟可正常解析。验证：

```
$ cd D:\dsh\dsh-cot-anchor
$ node --input-type=module -e "import('@deepseek-ai/dsh-llm').then(()=>console.log('OK'))"
OK
```

注意：这是**本机开发检出**特有的问题，新机按配方装（npm 版 cot-anchor 0.4.7 实体副本）不会遇到。

### 4.4 账号 ID 占位符需回填，且 bootstrap 不做校验

`profile/cordis.patch.yml` 里 3 处占位符：

```
line  39:  cn: <ACCOUNT_ID_CN>              （dsh-connect-trae 的 accounts.cn）
line 788:  - <ACCOUNT_ID_CN>                （dsh-connect-trae 的 pool.memberAccountIds）
line1262:  - <ACCOUNT_ID_2>                 （dsh-connect-workbuddy 的 pool.memberAccountIds）
```

README 第 4 步要求手工替换，**但 bootstrap 不校验占位符是否已被替换**——填错或不填都不会报错，只是对应功能（账号池/签到）默默不工作。

**处置**：待修。建议 bootstrap 在部署后检查 `cordis.patch.yml` 是否仍含 `<ACCOUNT_ID`，含则打印醒目提示。

### 4.5 其它环境前置

- **Node 必须是 v24.x**（原生模块按 v24 ABI 编译），`bootstrap.ps1` 只警告不阻断。
- **pnpm ≥ 11**（`allowBuilds` 仓库形式键是 11 的行为）。
- **必须能访问公网**：`registry.npmmirror.com` + `codeload.github.com`。
- 插件包体不入库（`profile/package.json` 只记名字与版本），首次安装要联网下载。

---

## 5. 新机复刻验收清单

按此逐项过一遍，全绿才算「配方可用」：

| 步骤 | 期望结果 | 当前状态 |
|---|---|---|
| `git clone` 后 `bootstrap.ps1` | 引擎安装、profile 部署、技能部署、插件安装全过 | ✅（需先补 1.2） |
| profile `pnpm install` | 无 `ERR_PNPM_FETCH_404` / `ERR_PNPM_GIT_DEP_PREPARE_NOT_ALLOWED` | ✅（需 3.2/3.3 兜底） |
| `DSH.ps1` 启动 | `Workspace D:\dsh` 后面**有路径**，不是空 | ✅（2.1 已修） |
| 自检链输出 | 无 `[fail]`；只有 `[fixed]` / `[skip]` / 状态行 | ✅（1.1 改为 skip、2.5 已修） |
| 宿主启动 | **无** `warning: N entries did not activate` | ✅（2.4/4.3 处理后） |
| `dsh-cot-anchor` | 加载且提示能力边界（不再 `failed to import`） | ✅ |
| 插件版本 | 与 `profile/package.json` 逐项一致 | ✅（20/20） |
| `dsh-derive-watcher` | 0.5.0，锁文件 `dsh-derive-watcher@0.5.0` | ✅（3.1 已修） |
| 非 `D:\dsh` 路径下启动 | 补丁打在新机自己的树里 | ❌（4.1 待修） |
| `dsh-cot-anchor` 的「生成中途截停」 | 生效 | ❌（1.1 能力缺口） |

---

## 6. 修复建议清单（按优先级）

1. **重写 `tools/patch-softcut-port-022.mjs`**（面向 0.2.2 内核），补回「生成中途截停」；提交进 `tools/`。
2. **修 `shadowed-deps` ① 号**：目标路径改为在引擎 `.pnpm` 树里解析 `@deepseek-ai/*`（或让引擎根重新暴露这些包），使 profile 的核心包真正变成 junction —— 顺带解决 2.4 的 peer 缺失。
3. **自检链传 `-DshRoot`**，并把 8 个脚本的硬编码默认值改成 `''` + body 回落。
4. **bootstrap 校验账号占位符**，未回填时醒目提示。
5. **补一个「配方自洽性检查」脚本**：遍历 `DSH.ps1` 的 `$checks` 与各脚本的 `Join-Path $DshRoot '…'` 引用，校验被引用文件都在仓库里 —— 本次 1.1 这类缺失正是它能提前发现的。
6. 清理已退休脚本（`patch-session-append-ignorable.mjs`、`DSH-fix-softcut-unlimited.ps1` 等）或在 README 明确标注「仅旧安装保留」。

---

*报告生成于 2026-11-30；对应仓库 main @ `df6a9d42bdb116e79bf0714a645ac45c8491a6ce`（含 1.1 改为跳过、1.2 补齐、2.1/2.2/2.5 修复、3.1 锁定 0.5.0）。*
