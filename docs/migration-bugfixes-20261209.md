# dsh-portable 本机原地升级缺陷修复记录（2026-12-09）

## 背景

2026-12-09 在一台已在跑 `0.2.2-rc.5` 的旧机器上，把配方从 `82c2025` 更新到 `d223c4e` 并"原地"同步到在役 profile（`~/.dsh/profiles/web`），而不是新机克隆。升级目标：`billion-context v0.5.0`、`dsh-injection-tune v0.6.4`，外加配方本身带来的版本矩阵更新（`session-kit 9.1.0`、`auto-memory 3.4.8`、`pi-ai 1.8.0`、`connect-trae 4.19.11`、`connect-workbuddy 5.38.6`）。

测试环境：Windows 10 19045 / Node v24.19.0（PATH 前置 `C:\Program Files\nodejs`）/ pnpm 11.22.0 / DSH `0.2.2-rc.5`。全部验证在 `--port 3099` 的独立实例上完成，未触碰用户的 3080 会话。

新机冷启动迁移（2026-12-08）已记录在 `docs/migration-bugfixes-20261208.md`；本文只记录"已有安装在原地升级"这条路径才会暴露的缺陷，以及修复方法。

---

## Bug 1：仓库名与 npm 包 `dsh-portable` 同名不同物，极易误装

**现象**

按"更新 dsh-portable"的直觉执行：

```powershell
dsh plugin --profile web add dsh-portable@0.1.11
```

profile 的 `package.json` 多出 `"dsh-portable": "0.1.11"` 依赖与一条 `bundles` 条目，`~/.dsh/dsh-portable/{exports,uploads}` 被创建，但配方（`profile/`、`skills/`、补丁脚本）没有任何变化。

**根因**

npm 上的 `dsh-portable`（作者 wjf1，仓库 `wjf1/dsh-portable`）是另一个产品：把整个 DSH home 打成 `.dshpkg`、再在别处恢复的"导出/导入迁移工具插件"。它与本仓库同名、同领域、但完全无关。本仓库的部署入口只有 `git clone` + `bootstrap.ps1`，从未发布到 npm。

**修复**

- 文档层面：README「这是什么 / 不是什么」新增同名包区分说明（本次一并提交）。
- 操作层面：`dsh plugin --profile web remove dsh-portable`，随后清理状态目录与 store 缓存：

```powershell
Remove-Item ~\.dsh\dsh-portable -Recurse -Force
pnpm store prune
```

**验证**

`package.json` / `pnpm-lock.yaml` / `cordis.yml` / `cordis.patch.yml` / `pnpm-workspace.yaml` / `.modules.yaml` 中 `dsh-portable` 引用数均为 0，状态目录不存在，配方文件未被这个插件改动过。

---

## Bug 2：`autoInstallPeers: false` 写在 `pnpm-workspace.yaml` 里对 pnpm 11 不生效，导致升级解析直接失败

**现象**

按配方清单升级后执行 `pnpm install --no-frozen-lockfile`，解析阶段失败：

```
ERR_PNPM_NO_MATCHING_VERSION  No matching version found for @deepseek-ai/dsh@>=0.2.2 <0.3.0
This error happened while installing a direct dependency of C:\Users\<user>\.dsh\profiles\web
The latest release of @deepseek-ai/dsh is "0.2.2-rc.5".
```

忽略该 peer 后又换一个包报同样的错：

```
ERR_PNPM_NO_MATCHING_VERSION  No matching version found for @deepseek-ai/dsh-client-connection@>=0.2.0 <0.3.0-0
```

**根因**

`profile/pnpm-workspace.yaml` 里写着 `autoInstallPeers: false`，`pnpm-lock.yaml` 的 `settings` 段也是 `false`，但 pnpm 11 读取该设置的实际来源是 `.npmrc` / CLI，工作区 yaml 中的值不参与解析。于是 pnpm 按默认 `true` 把插件声明的 `@deepseek-ai/dsh*` peer 当作必须安装的依赖，而这些包在 npm 上只有预发布版本（`0.2.2-rc.5`），`>=0.2.2`、`>=0.2.0 <0.3.0-0` 这类不含预发布标识的区间永远匹配不到，解析必然失败。

**修复**

`profile/.npmrc` 显式写入（连字符形式）：

```ini
auto-install-peers=false
strict-peer-dependencies=false
```

命令行再加一层保险：`pnpm install --config.auto-install-peers=false`。

**验证**

安装不再尝试解析 `@deepseek-ai/dsh*` peer，`resolved` 稳定在 236 个包后直接进入 linking；frozen 与非 frozen 两条路径均可完成。

---

## Bug 3：frozen 校验失败前已 `Recreating node_modules`，把在役 profile 的依赖树清空

**现象**

```powershell
pnpm install --frozen-lockfile
```

日志先打印：

```
Recreating C:\Users\<user>\.dsh\profiles\web\node_modules
```

随后报错退出：

```
ERR_PNPM_LOCKFILE_CONFIG_MISMATCH  Cannot proceed with the frozen installation.
The current "settings.autoInstallPeers" configuration doesn't match the value found in the lockfile
```

此时 `node_modules` 里只剩 `.pnpm`、`.package-map.json` 等 4 项，顶层包目录为 0，DSH 立即不可用（启动即 `Cannot find package`）。

**根因**

pnpm 在进入 frozen 一致性校验之前，已经开始"重建 node_modules"（先删后装）。校验失败时旧树已被删除，失败现场没有回滚。搭配 Bug 2 的配置不一致，这条路径必现。

**修复 / 规避**

升级流程应在此之前加一道预演与备份，建议写进 `bootstrap.ps1` 与升级清单：

```powershell
Copy-Item package.json,pnpm-lock.yaml -Destination <backup> -Force
pnpm install --lockfile-only --no-frozen-lockfile   # 只解析，不动物理树
# 解析通过后再执行真实安装
```

已清空时不要重试 frozen：用 `--prefer-offline` 从 store 重装，或回滚 `package.json` + `pnpm-lock.yaml` 到备份后再装。

**验证**

本次先做 `--lockfile-only` 预演，确认无 `NO_MATCHING_VERSION` 后再完整安装；中途被清空的树用备份 manifest + `--prefer-offline` 恢复，最终 236 包齐全。

---

## Bug 4：全量重解析走 `registry.npmjs.org` 且无超时，卡死在 `cloudflared` postinstall

**现象**

`pnpm install --no-frozen-lockfile` 重解析 236 个包，下载完成 235 个后进程 CPU 静止（`cpu` 长时间不变）、`node_modules` 顶层只有 4 项，十余分钟无进展。进程树显示卡在：

```
cmd.exe /d /s /c node scripts/postinstall.mjs && node lib/cloudflared.js bin install
```

`cloudflared` 的 postinstall 在从 GitHub Release 拉二进制，连接建立后长时间不返回。同类问题还出现在 `cpu-features` 的 node-gyp 编译失败（`gyp ERR! not ok`）。

**根因**

1. `profile/.npmrc` 指定 `registry=https://registry.npmjs.org`，国内网络下大包下载极慢；换 lock 后 store 命中率从 64% 掉到 1~19%（`reused` 1，`downloaded` 200+），等于全量重下。
2. `cloudflared` 的二进制下载没有超时与重试上限，postinstall 阶段直接挂住整条安装链。
3. `cpu-features` 属 ssh2 的可选依赖，本机没有编译工具链，build 脚本必然失败。

**修复**

安装时显式指定镜像、离线优先并跳过构建脚本：

```powershell
pnpm install --frozen-lockfile --prefer-offline `
  --registry=https://registry.npmmirror.com `
  --config.auto-install-peers=false `
  --ignore-scripts
```

`ignore-scripts` 的代价：`cloudflared` 二进制不会下载，`cpu-features` 不编译（可忽略）。如果确实要用 cloudflared 隧道，再单独进 `node_modules/cloudflared` 补跑一次它的 install，不要把它塞回全量安装。

**验证**

同一条命令 2m01.9s 完成（`EXIT=0`），`node_modules` 完整，`sharp`/`onnxruntime-node` 等带预编译产物的包均可用（`.pnpm` 内已含 `@img/sharp-win32-x64`、`onnxruntime-node@1.21.0`）。

---

## Bug 5：配方 UI 插件版本超出本机引擎兼容范围，启动时 4 个面板被禁用

**现象**

按配方装完后启动，日志出现 4 条：

```
dsh: disabling profile plugin row "web-ui-community-plugins": Plugin @linxin666/dsh-client-ui-community-plugins@0.4.23
     is incompatible with dsh 0.2.2-rc.5: requirements {"@deepseek-ai/dsh":">=0.2.3-alpha.4"}.
```

涉及 `web-ui-community-plugins`、`web-ui-pet`、`web-ui-preset-center`、`web-ui-skin-center`。功能上表现为社区插件、宠物、预设中心、皮肤中心四个入口消失。

**根因**

配方把 `@linxin666/dsh-web-all` 提到了 `0.4.23`，该版本的子包要求引擎 `>=0.2.3-alpha.4`；本机配方仍是 `0.2.2-rc.5`，DSH 的兼容性闸门在加载阶段直接禁用这些行（错误信息里提示可用 `dsh plugin allow-version` 显式豁免，但那等于绕过版本约束，不建议）。

**修复**

顶层精确钉回 `0.4.21`。注意 `dsh-web-all@0.4.21` 的依赖清单里，`dsh-pet`、`dsh-client-ui-skin-center`、`dsh-client-ui-preset-center` 写的是 `^0.4.21`，会被重新解析到 `0.4.23`，所以这四项必须一起显式钉：

```powershell
pnpm add '@linxin666/dsh-web-all@0.4.21' '@linxin666/dsh-pet@0.4.21' `
  '@linxin666/dsh-client-ui-skin-center@0.4.21' `
  '@linxin666/dsh-client-ui-preset-center@0.4.21' `
  '@linxin666/dsh-client-ui-community-plugins@0.4.21'
```

若目标机器升级到 `0.2.3-alpha.4` 及以上，可整体解除这个钉子。

**验证**

重启后 `disabling profile plugin row` 计数为 0，四个面板恢复。

---

## Bug 6：`session-kit 9.1.0` 让记忆停用补丁的锚点漂移，`tasks` 404 有复发风险

**现象**

启动日志：

```
[fail] session-kit memory-tools disabled (avoid collision with auto-memory): anchor '每轮召回注入' matched 0 times
[!!] session-kit 9.1.0 memory tools NOT disabled; will collide with auto-memory 3.4.8 (task archive 404)
```

`DSH-fix-session-kit-memory.ps1` 报"上游结构可能已变，已放弃全部改动"，文件未修改。按脚本注释描述的历史链路，`memory_read` 撞名会让 `installTaskFeature` 被跳过，表现为 `/dsh-session-kit/tasks` 404。

**根因**

v9.1.0 的 `agent/pre-step` 钩子里，在上游两次调用之间插入了轮尾格式提示：

```js
const requested = appendExplicitMemoryRequest(store, agent, messages, decision);
appendTurnFormatHint(store, agent, messages, decision, turn);   // 9.1.0 新增
return store.injectRecall(agent, messages, decision, signal, turn, requested);
```

脚本原来的两行连续锚点（`appendExplicitMemoryRequest` + `injectRecall`）因此不再连续，命中 0 次；而脚本的设计是"任一锚点不唯一即整份放弃"，于是另外 3 处本来能匹配的补丁也一并未打。

**修复**

锚点 4 改为 `agent/pre-step` 中 `next()` 之前的两行，并在 `next()` 之后短路整段：

```js
      store.determineTurnFormat(agent, turn);
      const decision = await next();
      if (!memoryToolsEnabled) return decision;
```

这样显式记忆请求提示、轮尾格式提示、召回注入三者都不执行——既不会双份注入，也不会引导模型去调用已停用的 `memory_add`。

**验证**

重跑脚本输出"4 处（工具注册与引导段、自动蒸馏、每轮召回注入、开关常量插入）"，启动日志变为 `session-kit 9.1.0 (session-kit memory disabled)`，`/dsh-session-kit/tasks` 返回 200。

---

## Bug 7：`DSH-fix-derive-watcher-patches.ps1` 用 `Move-Item -Force` 覆盖已存在文件必失败

**现象**

每次启动都打印：

```
[fail] governor banner stdout + sidebar terminal gitbash path (trimmed 2026-11-05): 当文件已存在时，无法创建该文件。
```

单独运行脚本，第 97 行失败：

```
Move-Item: D:\dsh\DSH-fix-derive-watcher-patches.ps1:97
| Move-Item -Force $tmp $Path
| 当文件已存在时，无法创建该文件。
```

目标 `node_modules\dsh-step-governor\lib\index.js` 无 marker，目录里残留 `index.js.dshpatch.tmp`（内容是正确的补丁后文本）。

**根因**

`Write-FileSafe` 采用"写临时文件再 `Move-Item -Force` 覆盖"。当目标文件已存在（本例还处于 junction 目录、且来自 pnpm store 的硬链接语义）时，Windows 的 rename 返回 `ERROR_ALREADY_EXISTS`，PowerShell 直接抛异常；`$ErrorActionPreference='Stop'` 让整个脚本退出，补丁永远停在 PENDING。

**修复**

改为覆盖式复制再删临时文件：

```powershell
function Write-FileSafe([string]$Path, [string]$Text) {
    $tmp = "$Path.dshpatch.tmp"
    [System.IO.File]::WriteAllText($tmp, $Text, (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::Copy($tmp, $Path, $true)
    Remove-Item -LiteralPath $tmp -Force
}
```

**验证**

脚本体检输出 `State=APPLIED`，下一次冷启动 `[fail]` 行消失，DSH 终端里 governor 启动横幅不再以红色 stderr 呈现。

---

## Bug 8：`cordis.patch.yml` 是"机器本地活配置"，整份覆盖会丢账号、模型与浏览器能力

**现象**

对比在役文件与配方文件，`cordis.patch.yml` 差异 618 行，其中包含四类不可直接覆盖的内容：

| 项 | 在役文件 | 配方文件 |
|---|---|---|
| trae 账号 | 真实 `cn` 账号 | `<ACCOUNT_ID_CN>` 占位符 |
| 终端 shell 路径 | `C:/Program Files/Git/bin/bash.exe` | `<GIT_BASH_PATH>` |
| 模型目录 `lastCatalog` | 运行时刷新后的最新快照 | 打包时的旧快照 |
| 默认模型 | `trae / Kuka-T` | `workbuddy / hy4flash-free` |
| browser-use | 保留 `browser-use-core` / `chrome-devtools` insert | 已删除 |

直接覆盖的后果：模型提供商拿到占位符账号不可用、默认模型被切换、catalog 回退、侧边栏浏览器入口消失。

**根因**

配方为了脱敏与可移植，把这份文件做成了"模板 + 占位符"；而它在运行机器上是"活配置"，会被 DSH 运行时回写（模型 catalog、账号、路径）。两者天然分叉，且分叉方向不一致（配方在版本号上领先，本机在运行时状态上领先）。

**修复建议**

`bootstrap.ps1` 第 2 步对 `cordis.patch.yml` 改为：

- 目标文件不存在时才复制；
- 目标已存在时，输出差异摘要（账号/路径/默认模型/catalog/insert 五类）并要求显式 `-ForceProfileConfig` 才覆盖；
- 文档里标注该文件为"机器本地状态，不随配方同步"。

**验证**

本次保留本机版 `cordis.patch.yml`，只同步 `package.json` 的版本矩阵与 `pnpm-workspace.yaml`，启动后默认模型、账号、browser-use 段均保持原状。

---

## Bug 9：配方 `profile/package.json` 缺 5 个本机在用依赖，frozen 装配方清单会丢浏览器能力

**现象**

用配方清单（`bootstrap.ps1` 第 2 步的整份复制）装配后，以下依赖消失：

```
@deepseek-ai/dsh-agent
@deepseek-ai/dsh-browser-use
@deepseek-ai/dsh-experimental-browser-use-chrome-devtools-mcp
@deepseek-ai/dsh-system-prompt
@deepseek-ai/dsh-working-directory
```

而本机 `cordis.patch.yml` 仍保留 browser-use 的 insert 段，运行时会因包不存在而加载失败。

**根因**

这 5 个包是旧机器为浏览器/系统提示/工作目录能力后补的，配方清单没有收录；配方作者环境里这些能力可能由别的 bundle 提供，或已不再使用（配方同时删掉了 browser-use 的 insert，两处改动是配套的）。只同步清单不同步 insert，就会出现"配置要插件、清单没插件"的错位。

**修复**

升级后按本机清单补装 5 个包（本机引擎同版本 `0.2.2-rc.5`）：

```powershell
pnpm add '@deepseek-ai/dsh-agent@0.2.2-rc.5' '@deepseek-ai/dsh-browser-use@0.2.2-rc.5' `
  '@deepseek-ai/dsh-experimental-browser-use-chrome-devtools-mcp@0.2.2-rc.5' `
  '@deepseek-ai/dsh-system-prompt@0.2.2-rc.5' '@deepseek-ai/dsh-working-directory@0.2.2-rc.5'
```

长期方案：在配方里把 browser-use 组做成可选清单（或与 insert 段同进同出），避免清单与配置再次错位。

**验证**

补装后冷启动无 "Cannot find package"，browser-use 段正常加载。

---

## Bug 10：`DSH.ps1` 在 `-NodeHome` 为空时对空路径做 `Join-Path`

**现象**

以 `pwsh -NoProfile -File DSH.ps1` 启动、且 PATH 中的 node 不是 v24 时，stderr 出现：

```
Join-Path: D:\dsh\DSH.ps1:120
Line |
120 |  … ch '^v24\.' -and (Test-Path -LiteralPath (Join-Path $NodeHome 'node.e …
    | Cannot bind argument to parameter 'Path' because it is an empty string.
```

启动会继续（随后回退到 PATH 里的 node），但 stderr 被污染，容易被误判为启动失败。

**根因**

`$NodeHome` 默认空字符串，脚本在探测 v24 时无条件 `Join-Path $NodeHome 'node.exe'`。

**修复**

先判空再拼接，例如：

```powershell
if ($NodeHome) {
    $candidate = Join-Path $NodeHome 'node.exe'
    if ((Test-Path -LiteralPath $candidate) -and (& $candidate --version) -match '^v24\.') { ... }
}
```

**验证**

同一启动方式下 stderr 不再出现该错误，node 探测结果与修复前一致。

---

## Bug 11：pnpm 升级会清掉 profile 里的"影子副本"，必须冷启动一次让 junction 修复生效

**现象**

升级安装完成后，`profiles/web/node_modules` 里的 `cosmokit`、`dsh-tools`、`schemastery` 物理副本被清掉（`dsh-tools` 直接消失），插件解析可能失败；第一次冷启动的 preflight 才打印：

```
[fixed] profile physical copies -> junction: 3 items
       - node_modules\@deepseek-ai\cosmokit（缺失 → junction）
       - node_modules\@deepseek-ai\dsh-tools（缺失 → junction）
       - node_modules\@deepseek-ai\schemastery（错链 → junction）
```

**根因**

pnpm 只保留 `pnpm-lock.yaml` 里声明的包，profile 中手工放置的核心包副本（为了让插件按旧名解析到宿主实现）属于"多余项"，每次安装/重建都会被裁掉；`DSH-fix-profile-shadowed-deps.ps1` 只在启动器 preflight 调用。

**修复**

升级清单末尾固定加一步：安装完成后必须冷启动一次（或显式 `pwsh -File DSH-fix-profile-shadowed-deps.ps1`），确认输出里 `profile physical copies -> junction` 修复项已归零，再算升级完成。

**验证**

冷启动日志出现 3 条 junction 修复，随后第二次启动归零，插件全部激活。

---

## 本次升级的最终版本矩阵

| 组件 | 升级前 | 升级后 |
|---|---|---|
| billion-context | v0.3.0 | **v0.5.0** |
| dsh-injection-tune | v0.6.3 | **v0.6.4** |
| dsh-session-kit | 7.0.0 | **9.1.0** |
| @a9i5k4/dsh-auto-memory | 3.4.6 | **3.4.8** |
| @earendil-works/pi-ai | 1.6.1 | **1.8.0** |
| dsh-connect-trae | 4.19.3 | **4.19.11** |
| dsh-connect-workbuddy | 5.33.0 | **5.38.6** |
| dsh-naonao | 无 tag | **v0.1.1** |
| dsh-skill-quality-gate | 无 tag | **v0.1.0** |
| dsh-token-badges | 无 tag | **v0.1.0** |
| @linxin666/dsh-web-all | 0.4.21 | 0.4.21（钉住，配方 0.4.23 需 0.2.3+ 引擎） |

## 遗留问题

1. `D:\dsh` 工作区不是 git 仓库，配方 `d223c4e` 里的脚本清理与路径动态化改动**只落在克隆目录**，没有同步到工作区的 `DSH.ps1` 与补丁脚本；下次需要另行逐文件比对铺过去。
2. 安装使用 `--ignore-scripts`，`cloudflared` 二进制未下载；若启用 cloudflared 隧道需单独补跑其 install。
3. `~/.dsh/backup/` 下的历史快照仍保留着误装 `dsh-portable@0.1.11` 那一次的 `package.json`，仅作历史留档，不参与运行时。
