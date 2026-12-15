# v1.3.0 同步记录（2026-12-10）

> 触发：用户要求「确认本机 DSH 是否已锁定各插件最新版本号、且都是远程源依赖，确认后推一版」。
> 结论：**原状态有两处不达标**——1 个本地 junction 依赖、4 个插件落后最新版；本次全部修正。

## 一、审计发现的问题

### 1.1 非远程源依赖（1 处，已修复）

`~/.dsh/profiles/web/node_modules/dsh-compaction-settings` 是一个 **junction**，指向本地
`D:\dsh\dsh-compaction-settings`。`package.json` 里虽然写着
`github:JiewiW/dsh-compaction-settings#v1.0.0`，但实际加载的是本地目录 —— 等于**版本没真正锁在远程**，
迁移到新机器会失效。

- 修复：`rmdir` 移除 junction（只删链接不删目标目录），再用 pnpm 从 GitHub 重装。
- 核验：该仓库本地 HEAD `6b4d761` 与远程 `main` 完全一致，改动无损失。

### 1.2 版本号未锁定（3 处，已修复）

| 包 | 原声明 | 现声明 |
|---|---|---|
| `@deepseek-ai/schemastery` | `~3.19.0` | `3.19.0` |
| `dsh-gitbash-shell` | `^0.55.2` | `0.55.2` |
| `dsh-session-id` | `^0.1.2` | `0.1.2` |

三者实装版本本就是各自的最新版，只是声明用了范围号，本次改为精确锁定。

### 1.3 插件落后最新版（4 处，已升级）

| 包 | 原 | 新 |
|---|---|---|
| `dsh-connect-trae` | 4.19.11 | **4.19.15** |
| `dsh-connect-workbuddy` | 5.38.6 | **5.38.12** |
| `@a9i5k4/dsh-auto-memory` | 3.4.8 | **3.4.9** |
| `dsh-injection-tune` | v0.6.4 | **v0.6.5** |

### 1.4 声明与实装不符（2 处，已澄清）

- **`dsh-injection-tune`**：本机实装 0.6.5 但声明 `#v0.6.4`。根因是该插件的 0.6.5 提交
  （`9cf698b`，修复「工具门列出已卸载插件的幽灵条目」）**只在本地、未推远程**。
  本次已推送 `main` + tag `v0.6.5` + Release（71 项测试全过），配方随之锁到 `v0.6.5`。
- **`dsh-sampling-sliders`**：声明 `#2a7b54e`（master HEAD），实装 0.1.0 —— **这是正确的，不需要改**。
  该仓库是 `Semidia/dsh-sampling-sliders` 的 fork：
  - `master` 最新提交只是重写 README，版本仍 0.1.0；
  - 远程虽有 `v0.3.0` tag，但它挂在另一条旧分支 `adapt-dsh-0.2.0` 上（2026-10-24），
    依赖 `@deepseek-ai/dsh-client-runtime`、`@deepseek-ai/dsh-api-remotes` 等包，
    这些包在 DSH 0.2.2-rc.5 中**已不存在**，升上去会直接加载失败。
  - 结论：维持 commit 锁定，这是当前唯一可用版本。

## 二、配方侧同步

`profile/package.json` 的 `dependencies` 与 `dsh.profile.bundles` 现已与本机**逐项完全一致**
（39 个依赖 / 26 个 bundles）。此前配方落后本机 3 项：`billion-context` v0.5.0→v0.5.3、
`dsh-cot-anchor` 0.4.7→0.4.8、`dsh-side-coder` v0.1.1→v0.1.3；另缺 3 个 `@deepseek-ai/dsh-*` 包。

### 2.1 移除 `overrides` 整段（23 条）

原 `pnpm-workspace.yaml` 的 `overrides` 把 `@linxin666/*` 全家族钉在 `0.4.21`，起因是
v1.2.0 之前装整套 web-all 时的 **Bug 5**（0.4.24 要求引擎 `>=0.2.3-alpha.4` 且 `react ^19.3.1`，
本机引擎 0.2.2-rc.5 不满足）。

现在 web-all 已瘦身为单个 `diagrams`，且 **0.4.21 的 `dependencies` 为空**，不会带入其他
`@linxin666` 包，overrides 整段失去作用 —— 但它反而把 `diagrams` 卡在旧版，导致本机升到
0.4.24 时配方侧安装结果与声明不符（实测：声明 0.4.24、实装 0.4.21）。故整段移除。

**注意**：`diagrams` 仍须停在 **0.4.21**。本次一度误升到 0.4.24，已回退 ——
0.4.24 的 `peerDependencies` 要求 `@deepseek-ai/dsh >=0.2.3-alpha.4` 与 `react ^19.3.1`，
本机 0.2.2-rc.5 不满足，升上去会在启动日志出现「incompatible with dsh 0.2.2-rc.5」并禁用面板。
升级 DSH 引擎后才可以跟着升。

## 三、新增工具

`tools/sync-codeload-auth.mjs` —— 把 `pnpm-workspace.yaml` 的 codeload 授权条目同步成
`pnpm-lock.yaml` 里实际使用的 SHA。

为什么需要：pnpm 对 git 依赖要求 `allowBuilds` 里有「包名@codeload URL+完整 SHA」授权，
且必须与 lock 逐字符一致，否则报 `ERR_PNPM_GIT_DEP_PREPARE_NOT_ALLOWED`。每次 repin 后
lock 的 SHA 变了，授权就得跟着改，手工极易漏。本脚本幂等，并可复核。

本次 repin 涉及的 3 处 SHA 变更：`billion-context`（c86cd16→f5f5b23）、
`dsh-injection-tune`（38f040a→9cf698b）、`dsh-side-coder`（3c6c2cb→3070b39）。

## 四、验证

| 项目 | 结果 |
|---|---|
| `pnpm install --lockfile-only` | ✅ 通过（244 条） |
| 干净目录 `pnpm install --frozen-lockfile` | ✅ 通过，5.5s |
| 逐包核对实装 vs 声明 | ✅ 39/39 一致 |
| 本地路径依赖残留扫描 | ✅ 0 处 |
| codeload 授权 vs lock SHA | ✅ 11 个 git 依赖全部一致 |

## 五、保留的已知差异

1. **默认模型**：本机 `trae/deepseek-v4.1-flash`，配方 `workbuddy/hy4flash-free`。
   机器相关（取决于本机有哪个账号），`bootstrap.ps1` 不覆盖已有 `cordis.patch.yml`。
2. **`cordis.patch.yml` 的 `lastCatalog` 段**：provider 运行时缓存的模型目录，含账号相关数据，
   不属于配置项，不做同步。账号 ID 在配方里以 `<ACCOUNT_ID_CN>` 占位。
3. **`dsh-session-kit` 停在 7.0.0**：npm latest 是 9.1.0。9.1.0 曾导致记忆补丁锚点漂移（Bug 6），
   稳定优先。`DSH-fix-session-kit-memory.ps1` 已兼容两版，将来要升可直接升，但需冷启动验证。
