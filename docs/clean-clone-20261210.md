# 干净机器 clone 即用验证（2026-12-10）

本轮目的：把本机 DSH **整体清空**，只保留仓库本身，然后 `git clone` 远端 `main`（`234b719`，v1.3.0）到原路径，验证「干净环境能不能 clone 即用」，并记录仍然存在的缺陷。

清空方式：`D:\dsh` → `D:\_dsh-archive-20261210-094744`，`~\.dsh` → `~\.dsh-archive-20261210-094744`（同卷改名，未删除，可回滚）。之后 `git clone git@github.com:JiewiW/dsh-portable.git D:\dsh`，`~\.dsh` 由 bootstrap 从零生成。

结论：**目前还不算 clone 即用**。引导在第 1 步就会硬失败；绕过之后能装完、能启动、Web UI 200、补丁链全绿，但有一个本地插件起不来、账号占位符导致无法对话、模板里有一条机器相关的错误路径，且首次启动会把仓库改脏。

---

## 环境

| 项 | 值 |
|---|---|
| 机器 | WF-YF-00642（Windows 11） |
| Node | v24.19.0（`C:\Program Files\nodejs`） |
| pnpm | 9.15.4（`%APPDATA%\npm\pnpm.cmd`，非 11.x） |
| Git | `D:\Git\cmd\git.exe` |
| 远端 | `main` = `234b719`（v1.3.0） |
| 盘 | D 盘剩余 124.6 GB，C 盘剩余 12.7 GB |
| 端口 | 测试用 3099 |

---

## Bug 1（阻断安装）根 `pnpm-workspace.yaml` 缺 `packages` 字段

**现象**：`bootstrap.ps1` 第 1 步直接抛错退出，`~\.dsh` 还没生成：

```
[bootstrap] 在 D:\dsh 安装 DSH 引擎依赖
 ERROR  packages field missing or empty
For help, run: pnpm help install
Exception: D:\dsh\bootstrap.ps1:70
Line |
 70 |  …    if ($LASTEXITCODE -ne 0) { throw "引擎依赖安装失败（exit $LASTEXITCODE）。" }
引擎依赖安装失败（exit 1）。
```

**根因**：仓库根的 `pnpm-workspace.yaml` 现在只有 `allowBuilds`，没有 `packages`。pnpm 只要在工作目录看到 workspace 文件，就要求 `packages` 非空，否则直接拒绝安装——和锁文件是否匹配无关。

打包机上 `node_modules` 早就存在，第 1 步等于空跑，所以这个字段缺失一直没暴露；`7d6108e`（profile 与配方统一）把根 workspace 精简成只剩 `allowBuilds` 之后，问题才变成"新机器必踩"。

**修复**：在根 `pnpm-workspace.yaml` 补一行即可：

```yaml
packages:
  - '.'
```

本次验证：补上之后 `pnpm install --frozen-lockfile` 正常完成（2m30s，`+ @deepseek-ai/dsh 0.2.2-rc.5`、`+ node-pty 1.2.0-beta.15`）。或者让 bootstrap 在检测到缺字段时自动补写，避免手工改仓库文件。

---

## Bug 2（功能缺失）本地插件 `dsh-compaction-settings` 无法 import

**现象**：引导完成、Web 起来了，但启动日志固定出现一条：

```
dsh: warning: 1 entry did not activate
dsh-compaction-settings (dsh-compaction-settings): failed to import:
Error [ERR_MODULE_NOT_FOUND]: Cannot find package '@deepseek-ai/schemastery'
imported from D:\dsh\dsh-compaction-settings\lib\config.js
Did you mean to import "@deepseek-ai/schemastery/lib/index.cjs"?
```

结果：压缩参数面板整块消失（`thresholdRatio` 等旋钮没有 UI），其余 20 多个插件正常。

**根因**：这个插件是"仓库根目录里的本地插件"（`D:\dsh\dsh-compaction-settings`），config 里按裸名 `dsh-compaction-settings` 引用，DSH 就从仓库根解析它；它 `require('@deepseek-ai/schemastery')` 只能沿目录向上找到 `D:\dsh\node_modules`。

干净 clone 的根安装是 pnpm 默认 **isolated** 布局：`nodeLinker: isolated`、`publicHoistPattern` 为空，`@deepseek-ai/schemastery@3.19.0` 只被私有提升到 `node_modules/.pnpm/node_modules/@deepseek-ai/schemastery`——这个路径不在插件目录的祖先链上，所以解析不到。

打包机不报，是因为那边根 `node_modules\@deepseek-ai` 下有一整套扁平副本（12-09 之前留下的公开提升布局），插件"恰好"能看见。也就是说，**这个插件的能力依赖打包机的历史安装布局，而不是依赖仓库声明**。

**修复（二选一，推荐第一个）**：

1. 根 `package.json` 显式声明该依赖，锁到引擎实际用的版本：

   ```json
   "dependencies": {
     "@deepseek-ai/dsh": "0.2.2-rc.5",
     "node-pty": "^1.2.0-beta.15",
     "@deepseek-ai/schemastery": "3.19.0"
   }
   ```

2. 提交根 `.npmrc` 放开公开提升（会让根依赖树变扁平，接近旧机器）：

   ```ini
   public-hoist-pattern[]=@deepseek-ai/*
   ```

**验证**：本次在 `node_modules\@deepseek-ai\schemastery` 手工建了一个指向 `.pnpm\node_modules\@deepseek-ai\schemastery` 的 junction 后重启，`did not activate` 计数从 1 变 0，插件正常激活，Web 200（`len=47057`）。说明缺的只是"可解析"，不是插件本身坏了。

顺带：`dsh-compaction-settings/package.json` 缺 `"type": "module"`，每次启动都有 `MODULE_TYPELESS_PACKAGE_JSON` 警告（Node 要重解析一遍 `lib/host.js`）。补上即可，纯噪声 + 轻微性能损耗。

---

## Bug 3（阻断对话）账号占位符只提示、不阻断

**现象**：bootstrap 打印一行黄字后继续跑完：

```
[!!] cordis.patch.yml 仍有 1 个账号占位符未回填：<ACCOUNT_ID_CN>
```

引导"成功"，Web UI 也 200，但 `accounts.cn: <ACCOUNT_ID_CN>` 是占位符、默认模型是 `workbuddy / hy4flash-free`，实际发消息时账号无效。

**根因**：`bootstrap.ps1` 的占位符检查只做提示（`Write-Host` 黄色），不参与退出码；README 把"回填 3 处账号 ID"写在"前置条件"里，但脚本行为让新机器很容易以为已经装好。

**修复建议**：把"仍有占位符"升级为 **fail-fast**（默认直接 throw，并给出待填的字段与行号），或者至少把结尾的"引导完成"改成"安装完成，但**不可对话**：还需回填 N 处占位符"。顺便修一下检查逻辑：模板里 `<ACCOUNT_ID_2>`、`<GIT_BASH_PATH>` 已不存在，脚本仍在比对这两个字符串（空跑），提示数量对不上。

---

## Bug 4（路径错误）chrome-devtools MCP 的 Edge 路径反斜杠全丢

**现象**：启动日志里 MCP 的启动参数是这样的：

```
npm notice run npx
npm notice run chrome-devtools-mcp --executablePath=C:Program Files (x86)MicrosoftEdgeApplicationmsedge.exe --no-usage-statistics
```

`C:Program Files (x86)MicrosoftEdgeApplicationmsedge.exe` 这个路径不存在（反斜杠、目录分隔全被吃掉，也没有引号）。模板 `profile/cordis.patch.yml:1443` 就是这么存的：

```yaml
- '--executablePath=C:Program Files (x86)MicrosoftEdgeApplicationmsedge.exe'
```

**影响**：MCP 只能退回自动探测浏览器；目标机器没装 Chrome、或 Edge 不在默认位置时，`mcp__chrome_devtools__*` 工具全部不可用，而日志里只有一行 "npm notice"，不会报错，很难察觉。

**修复**：用正斜杠并整段加引号（Windows 下 Chrome/Edge 都接受正斜杠）：

```yaml
- '--executablePath=C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe'
```

更稳的做法是 bootstrap 探测 `msedge.exe` 实际位置后回填，探测不到就删掉这一段（README 第 1432 行本来也这么建议）。另外这里走的是 `npx`，每次启动都要联网取一次 `chrome-devtools-mcp@1.15.0`，建议改成已安装的本地 bin。

---

## Bug 5（仓库自污）首次启动就把 tracked 文件改脏

**现象**：干净 clone（`git status` 干净）→ 跑一次 `DSH.ps1` → 立刻变成：

```
 M DSH.ps1
 M pnpm-workspace.yaml        ← 本次为绕过 Bug 1 手工加的，属测试改动
 M tools/patches/agent-loop-p4.SHA256.json
```

- `DSH.ps1`：自检链给它补 UTF-8 BOM（`[fixed] plugin .ps1 UTF-8 BOM repair: 1 items`），而仓库里存的是无 BOM 版本 → 每次 clone 后第一次启动必改。
- `tools/patches/agent-loop-p4.SHA256.json`：补丁账本是 **append-only 且入库**，本次新增 40 行，里面含本机绝对路径：

  ```json
  "target": "D:\\dsh\\node_modules\\.pnpm\\@deepseek-ai+dsh-agent-loop@0.2.2-rc.5_...\\lib\\index.js",
  "backup": "D:\\dsh\\node_modules\\...\\lib\\index.js.orig-0.2.2-rc.5",
  "at": "2026-12-10T01:59:07.230Z"
  ```

**影响**：新机器 clone 完第一次启动就带 2 个 `M`，之后 `git pull` 会撞车；账本还把本机盘符/长 hash 目录名写进仓库（换机器/换 pnpm 布局后 hash 段不同，会无限追加）。

**修复**：① 仓库直接以 BOM 存 `DSH.ps1`（或让 BOM 修复只在 `~\.dsh` 侧文件上做，不碰仓库文件）；② 补丁账本改写到 `~\.dsh\storages\` 之类的机器本地路径，或把 `tools/patches/*.SHA256.json` 加进 `.gitignore`（保留一份模板也可）。

---

## Bug 6（参数不一致）`-RegistryMirror` / `-FullInstallScripts` 管不到第 1 步

**现象**：README 的参数表写的是"安装时使用的 npm 镜像 / 默认 `--ignore-scripts`"，但 `bootstrap.ps1` 里：

- 第 1 步（:69）：`& pnpm install --frozen-lockfile` —— 裸命令，**既不走镜像，也不跳脚本**；
- 第 4 步（:234/:237/:278）：才用到 `--registry=$RegistryMirror` 和 `--ignore-scripts`。

**影响**：国内网络下第 1 步仍会直连 `registry.npmjs.org` 拉 650 多个包（本次 2m30s ~ 5m41s 才完成，视网络而定），而这正是 12-09 记录过的卡死场景的同一类问题；`-RegistryMirror` 传了也白传。

**修复**：第 1 步加上 `--registry=$RegistryMirror`。注意**不要**顺手给它加 `--ignore-scripts`：`node-pty` 的 postinstall 要拷 `conpty.dll`/`OpenConsole.exe`，跳过会让终端能力残缺（本次干净安装里这两个拷贝都执行了，属正常路径）。

另外，未加 `--ignore-scripts` 的重装实测会挂在生命周期脚本上（10 分钟无进展、CPU 空转，`cloudflared` 同类），和 12-09 的 Bug 4 完全一致；bootstrap 默认已规避，但"手动重装"的说明里没写，容易复踩。

---

## 轻微项

- 每次启动固定 4 行 `TRACE_CONFIG_MISSING plugin=dsh-cot-anchor / dsh-derive-watcher / dsh-step-governor / dsh-doc-review`（`runId=null groupId=null`）。不致命，但会掩盖真正的加载失败，建议降级为 debug 或补上解释。
- 根 `pnpm-workspace.yaml` 的 `allowBuilds` 在 `--ignore-scripts` 下不生效，两处配置语义重叠，容易误读。

---

## 这次干净克隆"能用"的部分（供对照）

- 引擎与全部插件安装成功：`@deepseek-ai/dsh 0.2.2-rc.5`、`node-pty 1.2.0-beta.15`、profile 侧 208 包（含 11 个 `github:` 源，全部走 codeload 成功）。
- bootstrap 五步全跑完：profile 同步、29 个 skills 部署、`.bootstrap-backup-20261210-095327` 自动备份、profile 安装、自检链。
- 自检链：内核补丁 5 处、P6 blocked-reason + compaction breaker 5 项、session-kit memory 4 项禁用、governor banner 1 项——全部 APPLIED，无 PENDING。
- 运行时：auto-memory `22 tools / 87 routes`、session-kit 7.0.0（memory 已禁用）、`dsh-session-window` 生效、Web UI `HTTP 200`。
- 二次启动同样 200，BOM/补丁不再重复提示（除 Bug 5 的 tracked 文件改写）。

---

## 复现清单（给作者）

```powershell
# 1. 干净 clone（本机实测路径）
git clone git@github.com:JiewiW/dsh-portable.git D:\dsh
cd D:\dsh
# 2. 现版本会在这一步失败（Bug 1）
powershell -ExecutionPolicy Bypass -File .\bootstrap.ps1 -NodeHome 'C:\Program Files\nodejs' -WebPort 3099 -SkipLaunch
# 3. 补 packages 字段后重跑，装完启动
powershell -ExecutionPolicy Bypass -File .\DSH.ps1 -DshRoot 'D:\dsh' -NodeHome 'C:\Program Files\nodejs' -WebPort 3099 -NoBrowser
# 4. 看这三处：启动日志的 failed to import / did not activate（Bug 2）、
#    git status 的 M 列表（Bug 5）、chrome-devtools-mcp 的 executablePath（Bug 4）
```
