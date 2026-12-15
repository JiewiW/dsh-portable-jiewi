# dsh-portable 新机迁移缺陷修复记录（2026-12-08）

## 背景

2026-12-08 在隔离目录（`D:\migration-test-20261208`）以独立 `USERPROFILE` 完整执行 `bootstrap.ps1`，并在新路径启动 DSH，验证 `0.2.2-rc.5` 配方迁移到新机器的可复现性。测试发现 4 个必现缺陷，本机旧安装因目录和依赖已存在而未暴露。本文记录现象、根因、修复方法与验证结果。

> 说明：远端 `dsh-portable` 不存在名为 `0.2.2-rc2` 的分支；`main` 承载当前 `0.2.2-rc.5` 配方，`0.2.0-rc2` 为冻结的旧 rc2 回退分支。本次测试基于 `main`。

---

## Bug 1：根级缺少 `pnpm-workspace.yaml`，全新安装报 `ERR_PNPM_IGNORED_BUILDS`

**现象**

在干净目录执行 `bootstrap.ps1`，根依赖安装阶段失败：

```
[ERR_PNPM_IGNORED_BUILDS] Ignored build scripts:
@deepseek-ai/dsh-subprocess-local@0.2.2-rc.5, koffi@3.1.1,
node-pty@1.2.0-beta.15, protobufjs@7.6.5
bootstrap.ps1: 引擎依赖安装失败（exit 1）
```

**根因**

根 `package.json` 的 `allowScripts` 白名单版本与 `pnpm-lock.yaml` 实际锁定版本不一致：

| 包 | `allowScripts` 声明 | lock 实际版本 |
|---|---|---|
| `@deepseek-ai/dsh-subprocess-local` | `0.1.5-rc.2` | `0.2.2-rc.5` |
| `koffi` | `3.2.1` | `3.1.1` |
| `protobufjs` | `7.6.6` | `7.6.5` |

旧机器的工作区根目录另有 `pnpm-workspace.yaml`（含无版本约束的 `allowBuilds`），掩盖了该问题；新机 clone 后没有该文件，pnpm 11 按不匹配的版本拒绝构建脚本。

**修复**

在仓库根新增 `pnpm-workspace.yaml`：

```yaml
allowBuilds:
  '@deepseek-ai/dsh-subprocess-local': true
  '@google/genai': true
  koffi: true
  node-pty: true
  protobufjs: true
```

**验证**

再次执行 `bootstrap.ps1`，`node-pty` / `koffi` / `protobufjs` / `dsh-subprocess-local` 的 install 与 postinstall 脚本正常执行，根依赖安装通过。

---

## Bug 2：`bootstrap.ps1` 未创建 web profile 目标目录

**现象**

根依赖安装成功后，profile 部署阶段失败：

```
Copy-Item : Could not find a part of the path
'<HOME>\.dsh\profiles\web\package.json'.
bootstrap.ps1:74  Copy-Item ...
```

**根因**

原代码只创建父目录：

```powershell
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $ProfileTarget) | Out-Null
```

即只创建 `~/.dsh/profiles`，而复制目标是 `~/.dsh/profiles/web`。旧机器该目录已存在，故从未触发。

**修复**

改为直接创建目标目录：

```powershell
New-Item -ItemType Directory -Force -Path $ProfileTarget | Out-Null
```

**验证**

在全新 `USERPROFILE` 下，`bootstrap.ps1` 的“部署 profile”阶段正常完成，并输出账号占位符提示。

---

## Bug 3：`profile/.npmrc` 指向的镜像缺少 `dsh-plugin-dev-kb@1.8.6`

**现象**

插件安装阶段失败：

```
[ERR_PNPM_NO_MATCHING_VERSION] No matching version found for
dsh-plugin-dev-kb@1.8.6 while fetching it from https://registry.npmmirror.com/
The latest release of dsh-plugin-dev-kb is "1.8.5".
```

**根因**

`profile/.npmrc` 固定使用 `registry.npmmirror.com`。该镜像未同步 `dsh-plugin-dev-kb@1.8.6` 的元数据与 tarball，而 `profile/package.json` 与锁文件均要求 1.8.6。README 此前仅提供手工改源指引，`bootstrap.ps1` 未自动处理，新机必现中断。

**修复**

将 `profile/.npmrc` 切换到官方源：

```ini
ignore-workspace-root-check=true
registry=https://registry.npmjs.org/
```

**验证**

再次执行 `bootstrap.ps1`，235 个 profile 包解析并安装成功；已安装模块版本核对为 `dsh-plugin-dev-kb@1.8.6`、`billion-context@0.2.29`、`dsh-compaction-settings@1.0.0`、`dsh-session-window@0.2.1`。

---

## Bug 4：内核补丁器硬编码 `D:\dsh`，新路径内核未被修补

**现象**

在新目录启动 DSH，自检报告：

```
[!!] turn silent-blocked repair NOT applied:
以下内核文件缺少 p6 补丁：<NEWROOT>\node_modules\.pnpm\...
Kernel p6-blocked-reason patch re-apply failed
```

单独运行补丁器时，输出的目标路径却是 `<OLDMACHINE>\D:\dsh\node_modules\.pnpm\...`；新目录的 3 个 `dsh-agent-loop` 副本均无 `p6-blocked-reason` 标记。

**根因**

`tools/patch-agent-loop.mjs` 的搜索根写死为本机路径：

```js
const SEARCH_ROOTS = [
  'D:\\dsh\\node_modules\\.pnpm',
  join(os.homedir(), '.dsh', 'profiles', 'web', 'node_modules', '.pnpm'),
]
```

配方迁移到其他盘符或目录时，补丁实际打到旧机器路径，新安装的内核完全未修补。自检脚本因此报红，但功能已静默缺失。

**修复**

以脚本自身位置推导仓库根，并置于搜索顺序首位；旧路径保留为兼容回退：

```js
const REPO_ROOT = dirname(HERE)
const SEARCH_ROOTS = [
  join(REPO_ROOT, 'node_modules', '.pnpm'),
  'D:\\dsh\\node_modules\\.pnpm',
  join(os.homedir(), '.dsh', 'profiles', 'web', 'node_modules', '.pnpm'),
]
```

**验证**

修复后在隔离目录运行 `node tools/patch-agent-loop.mjs apply --yes`，输出优先指向 `<NEWROOT>\node_modules\.pnpm`，并成功应用补丁。重新启动隔离 DSH，自检无 `NOT applied` 或 `fail`，内核补丁全部就位。

---

## 修复文件清单

| 文件 | 变更 |
|---|---|
| `pnpm-workspace.yaml`（新增） | 根级 `allowBuilds` 白名单 |
| `bootstrap.ps1` | 创建 `$ProfileTarget` 而非仅父目录 |
| `profile/.npmrc` | registry 改为 `https://registry.npmjs.org/` |
| `tools/patch-agent-loop.mjs` | 搜索根改为脚本相对路径优先 |

## 回归结论

- 隔离目录全新部署：`bootstrap.ps1` 全流程退出码 0。
- 隔离目录新路径启动：自检链无失败项，端口监听正常，关键插件版本与锁文件一致。
- `node tools/selfcheck-recipe.mjs --root <repo>`：通过。

---

# 第二轮排查与修复（2026-12-09）

第一轮四项修复经复核**均已真实落地并验证有效**（根 `allowBuilds` 实测可放行 `koffi` 构建；`bootstrap.ps1:69` 已建 `$ProfileTarget`；`profile/.npmrc` 已切官方源；`patch-agent-loop.mjs` 已优先仓库根）。本轮在真实迁移复现中又发现五类问题，已全部修复。

## 新增缺陷与修复

### 缺陷 5（严重）`82c2025` 静默删除 `dsh-gitbash-shell`

该提交信息只写「升级插件依赖到最新版本」，实际把 `dsh-gitbash-shell` 从 `dependencies` 与 `dsh.profile.bundles` **两处同时删除**。该插件是 Windows 上 bash 工具的唯一提供者（私有 Git Bash 执行器 + MSYS 盘根路径方言），删除后新机装完**没有 bash 工具且不报错**。

> 说明：`linux` 分支删除该插件是**有意设计**（该分支 `cordis.patch.yml` 明确使用 `path: /bin/bash`，原生 bash 不需要 Git for Windows），不应恢复。`main` 分支必须保留。

**修复**：`profile/package.json` 恢复 `"dsh-gitbash-shell": "^0.55.2"` 与 bundles 条目，重算锁文件。`0.55.2` 为当前 npm latest，与本机运行版本一致。

### 缺陷 6（严重）Git Bash 路径写死

`profile/cordis.patch.yml` 的 `terminal-controller` 硬编码 `C:/Program Files/Git/bin/bash.exe`，Git 装在非默认位置时侧栏终端直接失效。

**修复**：仓库内改为占位符 `<GIT_BASH_PATH>`；`bootstrap.ps1` 新增 `Resolve-GitBashPath`，按「git 可执行文件反推 → 常见安装位置 → PATH 上的 bash」三级探测后回填（统一正斜杠）。探测失败时保留占位符并给出醒目提示，不静默。

### 缺陷 7（中）`allowBuilds` git 授权漏项

`profile/pnpm-workspace.yaml` 的 git 仓库授权列表覆盖 10 个 github 依赖，唯独漏 `dsh-compaction-settings`。该包当前无构建脚本，暂无实际影响；一旦上游加 `prepare` 就会触发 `ERR_PNPM_GIT_DEP_PREPARE_NOT_ALLOWED`。

**修复**：补 `'dsh-compaction-settings@git+https://github.com/JiewiW/dsh-compaction-settings.git': true`。

### 缺陷 8（中）根 `package.json` 的 `allowScripts` 是无效键

实测：即使版本完全匹配，pnpm 仍报 `ERR_PNPM_IGNORED_BUILDS` —— pnpm 不读 `package.json` 顶层 `allowScripts`，真正生效的是根 `pnpm-workspace.yaml` 的 `allowBuilds`。原配置还残留与锁文件不符的版本号（`koffi@3.2.1` vs 实际 `3.1.1`、`protobufjs@7.6.6` vs `7.6.5`）。

**修复**：删除根 `package.json` 的 `allowScripts` 段；授权统一由根 `pnpm-workspace.yaml` 按包名声明（不限版本，不会漂移）。

### 缺陷 9（低）硬编码路径与过时脚本残留

- `tools/` 下 38 个一次性诊断/探针/已完成使命的迁移脚本已清理出库（含过时的 `skill-lint` 工具链、引用 `0.2.0-rc.2` 失效哈希的 `install-*` 脚本）。
- 保留脚本中的硬编码一律改为动态推导：`patch-agent-loop.mjs`、`patch-model-prefix.mjs`、`patch-session-append-ignorable.mjs` 改用 `import.meta.url` + `os.homedir()`，并支持 `DSH_EXTRA_KERNEL_ROOTS` 环境变量补充；`bili-ref-watch.ps1` 改用 `$PSScriptRoot`；各 `DSH-fix-*.ps1`、`DSH.ps1`、`cordis.patch.yml` 的注释/提示文案统一为 `<DSH_ROOT>` 占位符。
- README 中「走 npmmirror 镜像」的过期描述已改为 npm 官方源。

## 本轮修复文件清单

| 文件 | 变更 |
|---|---|
| `profile/package.json` | 恢复 `dsh-gitbash-shell` 依赖与 bundles |
| `profile/pnpm-lock.yaml` | 重算，含 `dsh-gitbash-shell@0.55.2` |
| `profile/cordis.patch.yml` | Git Bash 路径改占位符；清除硬编码引用 |
| `profile/pnpm-workspace.yaml` | 补 `dsh-compaction-settings` git 授权 |
| `package.json` | 删除无效的顶层 `allowScripts` |
| `bootstrap.ps1` | 新增 Git Bash 动态探测与回填；补 UTF-8 BOM |
| `tools/` | 剔除 38 个过时脚本；保留脚本去硬编码 |
| `README.md` | 镜像源描述、tools 目录说明更新 |

## 本轮验证

- `pnpm install --lockfile-only` 重算锁文件：退出码 0。
- 根 `pnpm install --frozen-lockfile --dry-run`：锁文件一致，无待变更。
- 全部 29 个 `.ps1` 经 PS 5.1 解析器校验：**0 错误**。
- `Resolve-GitBashPath` 实测：正确探测到 `C:\Program Files\Git\bin\bash.exe`。
- Git Bash 回填端到端实测：临时 profile 副本上 `<GIT_BASH_PATH>` 成功替换为 `C:/Program Files/Git/bin/bash.exe`。
- `node tools/selfcheck-recipe.mjs`：通过。
- 全仓 `D:\dsh` / `D:/dsh` 扫描（排除 `docs/` 历史记录）：可执行文件与配置**零残留**。
