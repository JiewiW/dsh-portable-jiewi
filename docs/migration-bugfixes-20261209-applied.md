# 2026-12-09 缺陷修复落地记录（配方侧）

## 背景

`docs/migration-bugfixes-20261209.md`（提交 `90e7b1e`）记录了本机原地升级路径暴露的 11 个缺陷，但当时只写了"现象 + 根因 + 建议"，配方侧一处未改。本文记录这 11 项在配方里的**实际落地**，以及落地过程中新发现的 3 个配方自身问题。

修复目标：让 `git clone` + `bootstrap.ps1` 这条路在**受限网络**（github.com 直连不通、代理端口已关、仅 npm 镜像可用）下也能装出可用实例，并且**不破坏已有安装**。

---

## 一、逐项落地

### Bug 2：`autoInstallPeers` 写在 pnpm-workspace.yaml 对 pnpm 11+ 无效

**落地**：`profile/.npmrc` 增加两行并写明原因：

```
auto-install-peers=false
strict-peer-dependencies=false
```

不改 `pnpm-workspace.yaml` 里原有的 `autoInstallPeers: false`（对 pnpm 10 及更早仍有效），两处并存、互不冲突。CLI 侧另有 `--config.auto-install-peers=false` 兜底（见 Bug 4）。

**为什么不靠"补一条预发布 peer"绕过**：插件声明的 `>=0.2.2` / `>=0.2.0 <0.3.0-0` 这类区间按 semver 规则不含预发布版本，而 npm 上只有 `0.2.2-rc.5`。只要开着自动装 peer，解析必然失败，只能关掉。

### Bug 3：pnpm 在 frozen 校验失败前就清空 node_modules

**落地**：`bootstrap.ps1` 第 4 步重写为"备份 → 预演 → 真装"三段：

1. 把 `package.json` / `pnpm-lock.yaml` / `pnpm-workspace.yaml` / `.npmrc` 备份到
   `~/.dsh/profiles/web/.bootstrap-backup-<时间戳>/`；
2. 先跑 `pnpm install --lockfile-only`（只校验，不碰 node_modules），失败即 `throw`，
   在役依赖树保持原样；
3. 预演通过才跑实际安装。

### Bug 4：全量重解析卡在 cloudflared / cpu-features 的 install 脚本

**落地**：`bootstrap.ps1` 新增两个参数并默认取安全值：

```powershell
[string]$RegistryMirror = 'https://registry.npmmirror.com'
[switch]$FullInstallScripts
```

安装命令固定为：

```
pnpm install --frozen-lockfile --prefer-offline --registry=$RegistryMirror --config.auto-install-peers=false [--ignore-scripts]
```

`--ignore-scripts` 默认开启。需要 cloudflared 隧道二进制等完整能力时显式传 `-FullInstallScripts`。

### Bug 5：`@linxin666/*` 0.4.23 要求引擎 `>=0.2.3-alpha.4`

**落地**：在 `profile/pnpm-workspace.yaml` 末尾新增 `overrides:`，把 24 个 `@linxin666/*` 全部钉死 `0.4.21`。

**关键细节（pnpm 12 行为）**：pnpm 12 起**不再读 `package.json` 的 `pnpm.overrides`**，只读 `pnpm-workspace.yaml`；同时 lock 头部必须存在**完全一致**的 `overrides` 块，否则报
`ERR_PNPM_LOCKFILE_CONFIG_MISMATCH: current "overrides" configuration doesn't match the value found in the lockfile`。

因此 `profile/pnpm-lock.yaml` 的 `settings:` 之后、`importers:` 之前也补了同一份 `overrides` 块（24 条）。

> 配方仓库原本就没有 `package.json` 的 `pnpm.overrides` 字段（`git log -S` 查无此历史），所以本次不需要删除任何东西。曾出现的 `The "pnpm" field in package.json is no longer read by pnpm` 警告来自临时试验目录里的样例清单，与配方无关。

**为什么必须用 overrides 而不是只改清单**：`dsh-web-all@0.4.21` 的依赖表里，`dsh-pet` / `dsh-client-ui-skin-center` / `dsh-client-ui-preset-center` / `dsh-client-ui-community-plugins` 四个写的是 `^0.4.21`（其余 20 个是精确 `0.4.21`），重新解析必然落到 0.4.24。实测 0.4.24 的 `dsh-web-all` 与 `dsh-client-ui-diagrams` 要求 `>=0.2.3-alpha.4`，`diagrams` 还要 `react ^19.3.1`；而 0.4.21 全部是 `>=0.2.2-rc.2` / `>=0.2.2-rc.3` + `react ^18.2.0`，与引擎 `0.2.2-rc.5` 兼容。

### Bug 6：session-kit 9.1.0 让记忆停用补丁锚点漂移

**落地**：`DSH-fix-session-kit-memory.ps1` 的锚点 4 由

```
      const requested = appendExplicitMemoryRequest(store, agent, messages, decision);
      return store.injectRecall(agent, messages, decision, signal, turn, requested);
```

改为

```
      store.determineTurnFormat(agent, turn);
      const decision = await next();
```

并在 `next()` 之后插入短路语句 `if (!memoryToolsEnabled) return decision;`。

**为什么这样取锚点**：9.1.0 在 `appendExplicitMemoryRequest` 与 `injectRecall` 之间插入了 `appendTurnFormatHint`，原两行不再连续（hits=0）；而 `determineTurnFormat` + `await next()` 这两行在 **7.0.0 与 9.1.0 中都唯一命中**（各 hits=1），且都位于 `appendExplicitMemoryRequest` 之前，插入位置对两个版本等价。

**实测**（双版本隔离目录各跑一遍）：

| 版本 | 输出 | 短路语句计数 | `node --check` | 复跑幂等 |
|---|---|---|---|---|
| 7.0.0 | 4 处全打（工具注册与引导段、自动蒸馏、每轮召回注入、开关常量插入） | 1 | OK | 仍 1（不重复插） |
| 9.1.0 | 4 处全打 | 1 | OK | 仍 1 |

> 注意：脚本在 `DSH_SESSION_KIT_MEMORY_TOOLS` 未设为 `0` 时会主动跳过（设计如此，开关关着就不动文件）。

### Bug 7：`Move-Item -Force` 覆盖已存在文件必失败

**落地**：`DSH-fix-derive-watcher-patches.ps1` 的 `Write-FileSafe` 由

```powershell
Move-Item -Force $tmp $Path
```

改为

```powershell
[System.IO.File]::Copy($tmp, $Path, $true)
Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
```

**实测澄清（重要）**：本机在 NTFS 上单独复现"硬链接目标 + `Move-Item -Force`"时**没有复现失败**（`Move-Item OK`，且 store 原件未被改动）。所以这一条在纯 NTFS 硬链接语义下不是必现。但文档记录的报错是
`当文件已存在时，无法创建该文件。`（`ERROR_ALREADY_EXISTS`），该错误在目标处于 **junction / 重解析点**语义时会出现；profile 里的核心包恰恰大量是 junction（见 Bug 11）。改成覆盖式 `Copy` 对两种语义都安全，且不改变"换目录项、不动 pnpm store 原件"的原有约束，故按文档建议落地。

### Bug 8：`cordis.patch.yml` 被整份覆盖，丢 5 类运行时状态

**落地**：`bootstrap.ps1` 第 2 步把 `cordis.patch.yml` 从"整份复制"的循环里摘出来单独处理：

- 目标不存在 → 复制（首次部署）；
- 目标已存在且传了 `-ForceProfileConfig` → 先备份成
  `cordis.patch.yml.bak-before-bootstrap-<时间戳>`，再覆盖，并明确提示需手工回填；
- 目标已存在且没传 → **保留本机版本**，只输出差异类别摘要（账号占位符 / Git Bash 路径 / `lastCatalog` / 默认模型 / `insert` 段）。

清单类文件（`package.json` / `pnpm-lock.yaml` / `pnpm-workspace.yaml` / `.npmrc` / `cordis.yml`）仍整份同步——它们是配方资产，不是运行时状态。

### Bug 9：浏览器能力依赖不在配方清单里

**落地**：文档建议补装 5 个 `@deepseek-ai/dsh-*` 包，但**实测这 5 个包在本机 node_modules 里全部 ABSENT**；本机浏览器能力实际走的是 `cordis.patch.yml` 的 `mcp-chrome-devtools` 段，依赖的是
`@deepseek-ai/dsh-mcp-client` + `npx chrome-devtools-mcp@1.15.0`（`failOnStartupError: false`）。

因此按实际情况改为：`bootstrap.ps1` 在装完插件后，检测目标 `cordis.patch.yml` 是否含 `dsh-mcp-client`；含则单独 `pnpm add @deepseek-ai/dsh-mcp-client@0.2.2-rc.5`，装失败只降级浏览器 MCP 一项能力，不中断引导。

该包**没有**进 `profile/package.json` 依赖与锁文件——因为把它写进清单就必须联网重算锁文件，而本机 `codeload.github.com` 速度约 18–35 KiB/s，`pnpm install --lockfile-only` 每次都会卡在 git 依赖的 tarball 下载上（实测 6 次，均以精确 PID 终止）。这个取舍写在 `bootstrap.ps1` 的注释里。

### Bug 10：`DSH.ps1` 对空 `$NodeHome` 做 `Join-Path`

**落地**：先判空再拼接：

```powershell
if ([string]::IsNullOrWhiteSpace($NodeHome)) {
    $nodeHomeCandidate = $null
} else {
    $nodeHomeCandidate = Join-Path $NodeHome 'node.exe'
}
if ($nodeVersion -notmatch '^v24\.' -and $nodeHomeCandidate -and (Test-Path -LiteralPath $nodeHomeCandidate)) {
```

### Bug 11：pnpm 清掉 profile 影子副本，junction 修复只在冷启动跑

**落地**：`bootstrap.ps1` 在插件安装完成后新增独立一步，显式调用
`DSH-fix-profile-shadowed-deps.ps1 -DshRoot <repo>`，并提示"第二次运行应归零"。这样不必等用户手动冷启动才发现插件解析失败。

---

## 二、本轮新发现并修复的 3 个配方问题

### 新增 1：锁文件里的 git 依赖 commit 与清单版本脱节

`profile/package.json` 写 `billion-context#v0.3.0` / `dsh-injection-tune#v0.6.3`，锁文件里对应
`commit: 2208380…` / `commit: 026ae1c…`。升级到 `v0.5.0` / `v0.6.4` 后必须同步三处：**键名**（含 commit 的 `packages` 与 `snapshots` 段）、**`version:` 字段**、**`importers` 里的 specifier 与 version**。只改键名会报
`ERR_PNPM_LOCKFILE_MISSING_DEPENDENCY: Broken lockfile: no entry for 'dsh-injection-tune@git+…#026ae1c…'`。

新 commit 由 GitHub API 解引用注解 tag 得到（`git/refs/tags/<tag>` → `git/tags/<sha>` → `object.sha`）：

| 包 | tag | tag 对象 | commit |
|---|---|---|---|
| billion-context | v0.5.0 | `ff812484d3575bdfeb3bddce57356402063450e7` | `c86cd1660424e70e7080e8e1f783dd453b71a864` |
| dsh-injection-tune | v0.6.4 | `00cb9209440a18ef80628968078356323fa4566c` | `38f040a5d525d9a557c8b18ebcd1a15bb16944ca` |

`dsh-derive-watcher` 是 npm 包，走 `integrity` 而不是 commit：0.6.0 的
`sha512-+MBI6WZ+CqTOr6TFRzakvrsN9DYGrikFZkPtg7ST2LxnBtQNuk8rHPq0CHJxLmuCeItq+oroU1wr1DI89qC9TQ==`。

### 新增 2：`minimumReleaseAge` 会拦住刚发布的版本

`dsh-derive-watcher@0.6.0` 发布于 2026-12-08T18:51:10Z，被
`minimumReleaseAgeExclude` 之外的默认策略判为"太新"，报
`1 lockfile entries failed verification`。修复：在
`profile/pnpm-workspace.yaml:79` 的排除串末尾追加 `|| 0.6.0`。

### 新增 3：`@linxin666/*` 降版后 lock 的 snapshots 依赖引用也要改

`dsh-web-all@0.4.21` 的 snapshot 依赖表里写着四个子包 `0.4.23`；只改 `packages` 段的键会让 lock 内部自相矛盾。降版时必须同步：

- `packages` 段：键名、`integrity`、`engines`（0.4.23 是 `^24.22.3 || >=26.13.1`，0.4.21 是 `>=24.9.0` 或无）、`peerDependencies`（0.4.23 是 `>=0.2.3-alpha.4` + `react ^19.3.1`，0.4.21 是 `>=0.2.2-rc.2` + `react ^18.2.0`）；
- `snapshots` 段：键名、`@deepseek-ai/schemastery` 由 `3.20.0-alpha.3` 回到 `3.19.0`；
- `dsh-web-all` snapshot 里对这四包的版本引用。

---

## 三、版本矩阵（配方锁定值，本次更新后）

| 组件 | 旧 | 新 | 依据 |
|---|---|---|---|
| billion-context | v0.3.0 | **v0.5.0** | 本机在役 0.5.0 |
| dsh-injection-tune | v0.6.3 | **v0.6.4** | 本机在役 0.6.4 |
| dsh-derive-watcher | 0.5.1 | **0.6.0** | 本机在役 0.6.0，npm latest |
| @linxin666/* 全家族 | 部分 0.4.23 | **全部 0.4.21** | 0.4.24 要求引擎 ≥0.2.3-alpha.4 |
| @deepseek-ai/dsh-mcp-client | 不在清单 | 不在清单（bootstrap 可选补装） | 无法进锁文件 |

其余（session-kit 9.1.0、auto-memory 3.4.8、pi-ai 1.8.0、connect-trae 4.19.11、connect-workbuddy 5.38.6、cot-anchor 0.4.7、step-governor 0.3.1、global-rules 0.2.2、plugin-dev-kb 1.8.6、skill-manager 0.1.3、session-id 0.1.2）**未动**——本机在役版本低于配方，配方保持领先是正确方向，本机未升级不影响配方正确性。

---

## 四、验证清单

| 检查 | 命令 | 结果 |
|---|---|---|
| 锁文件与清单一致 | `pnpm install --lockfile-only --frozen-lockfile` | ✓ `Lockfile passes supply-chain policies (282 entries)` |
| 四个 PS 脚本语法 | `[Parser]::ParseFile` | DSH.ps1 / bootstrap.ps1 / session-kit / derive-watcher 全 OK |
| 配方自洽性 | `node tools/selfcheck-recipe.mjs` | ✓ 所有脚本引用/自检链/部署清单文件均存在 |
| session-kit 补丁 | 7.0.0 / 9.1.0 隔离目录各跑 | 4 处全打、幂等、语法 OK |
| derive-watcher 补丁 | `-Status` / 真跑 | `governor-banner-stdout APPLIED`，失败 False |

---

## 五、遗留

1. `D:\dsh` 工作区不是 git 仓库，配方里的脚本改动**只落在克隆目录**；工作区在役脚本需另行比对铺过去。
2. `--ignore-scripts` 默认开启 → `cloudflared` 二进制未下载；启用隧道需 `-FullInstallScripts` 或单独补跑。
3. `dsh-mcp-client` 不在锁文件里，每次 `pnpm install --frozen-lockfile` 都可能把它当"多余项"清掉；bootstrap 的补装步骤是当前唯一兜底。彻底解决需要能联网重算锁文件的环境。
4. 本机 `~/.dsh/profiles/web` 未按本配方重装（本次只改配方仓库），本机在役版本矩阵与配方存在已知差异（见第三节）。
