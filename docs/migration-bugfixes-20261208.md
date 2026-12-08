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
