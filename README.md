# dsh-portable

本机定制 DSH 的可复现配方。**私有仓库**——只提交配置、补丁源和引导脚本，不提交任何依赖包体、会话数据或凭据。

> **分支说明（2026-12-17 起）**：`main` 承载当前 `0.3.0-rc.3` 配方（内核 0.3.0-rc.3 + 插件全量对齐最新）；`0.2.2-rc.5` 的旧配方冻结在 tag `recipe-0.2.2-rc.5-20261213`，`0.2.0-rc2` 分支保存更旧的 rc2 配方，均仅供旧机器回退。不同内核的配方不兼容，切换前请确认目标机器的 DSH 引擎版本。
>
> **`linux` 分支（2026-12-07 新增，2026-12-17 同步到 `0.3.0-rc.3` 配方）**：面向 Linux / SteamOS（Steam Deck）的配方，与 `main` 内核版本一致，差异见下文「Linux 分支」一节。**不要**把 `linux` 分支的 `profile/` 用在 Windows 上，反之亦然。

clone `main` 后在另一台 Windows 机器上跑一条命令，即可重建与当前主环境一致的 DSH（Windows + PowerShell + Node.js v24.x + pnpm + Git）。前置工具需自行安装，另有 3 处账号 ID 占位符需回填（见第 4 步）。

## Linux 分支（`linux`）

面向 Linux / SteamOS，尤其是 Steam Deck。与 `main` 的**全部差异**：

| 项目 | `main`（Windows） | `linux` |
|---|---|---|
| 引导脚本 | `bootstrap.ps1` | `bootstrap.sh` |
| 启动前自检 | `DSH.ps1` 的 `$checks` + 14 个 `DSH-fix-*.ps1` | `preflight.sh` |
| `dsh-gitbash-shell` | 需要（给 Windows 补 Unix 语法 bash 工具） | **已移除**（Linux 原生 bash，插件在非 win32 上本就 inert） |
| `@linxin666/dsh-win-bash` | 需要 | 仍会被装上（`dsh-web-all` 的硬依赖，无 `os` 字段，约 15 MB），但不会加载 |
| 侧栏终端 shell 路径 | `C:/Program Files/Git/bin/bash.exe` | `/bin/bash` |
| 平台专属修复脚本 | 5 个（BOM / 硬链接 / junction ×2 / GBK） | 不需要，未移植 |

**为什么删 `dsh-gitbash-shell`**：它存在的理由是「模型多在 Linux 下训练，Windows 上用 PowerShell 常出语法错误和幻觉，所以要给 DSH 一个 Unix 语法的 bash 工具」。Linux 上 `/bin/bash` 就是原生的，这个理由消失。核实过：它在非 win32 主机上所有注册点都被 `process.platform === 'win32'` 包着，`cordis.patch.yml` 注释也写明 *On non-Windows hosts the row mounts inert*；且它 `ctx.provide('gitBash', ...)` 这个服务**没有任何外部消费者**，删除不会让别的插件缺依赖。

**快速开始（Linux / SteamOS）**：

```bash
git clone -b linux https://github.com/JiewiW/dsh-portable.git ~/dsh-portable
cd ~/dsh-portable
./bootstrap.sh
```

`bootstrap.sh` 做四件事：安装引擎依赖 → 部署 `profile/` 配方到 `~/.dsh/profiles/web` → 在 profile 目录 `pnpm install` → 跑一次 `preflight.sh`。

可选参数：

| 参数 | 作用 |
|---|---|
| `--profile <名字>` | 部署到 `~/.dsh/profiles/<名字>` 而不是 `web`。**同一台机器想同时保留已有 web profile 时用它**，例如先 `--profile web-test` 验证再正式部署。 |
| `--skip-skills` | 不复制 `skills/`（保留目标机已有技能）。 |
| `--dry-run` | 只打印将要做什么，不落盘。 |
| `-h` / `--help` | 打印用法。 |

启动：

```bash
cd ~/dsh-portable && ./node_modules/.bin/dsh web
```

若用 `--profile` 部署到了非默认 profile，启动时带上同名参数：

```bash
cd ~/dsh-portable && ./node_modules/.bin/dsh --profile web-test
```

（`web` 是 profile 里的默认 app，`dsh --profile <名字>` 会自动启动它；只有要换 app 时才在末尾追加 app 名。）

**SteamOS 注意事项**：

- 根文件系统是只读的 A/B 镜像，`pacman -S` 装的东西重启后会丢失。请用 `steamos-readonly disable` 临时解锁，或把 node/pnpm 装在用户目录（推荐后者）。
- 需要 Node **24.22.3+** 或 **26.13.1+**（DSH 引擎要求）。发行版自带的 node 通常偏旧，建议用 nvm 或官方 tarball 装到 `~/.local`。
- `bash-sandbox` 依赖 bubblewrap + unprivileged user namespaces。SteamOS 内核若限制该特性，沙箱会退化为非隔离模式（功能不受影响，只是少一层隔离）。
- 首次 `pnpm install` 会提示 `ERR_PNPM_IGNORED_BUILDS`（`node-pty`、`koffi` 等需跑 postinstall）。这是 pnpm v12 的供应链策略提示，**不是安装失败**；需要原生模块生效时执行 `pnpm approve-builds`。


## 快速开始

```powershell
git clone https://github.com/JiewiW/dsh-portable.git D:\dsh
cd D:\dsh
powershell -ExecutionPolicy Bypass -File .\bootstrap.ps1
```

`bootstrap.ps1` 会自动完成：

1. `pnpm install --frozen-lockfile` 安装 DSH 引擎（`@deepseek-ai/dsh@0.3.0-rc.3` + `node-pty`）；
2. 把 `profile/` 的配置同步到 `~/.dsh/profiles/web`（不动已有 node_modules 与会话数据）；
3. 把 `skills/` 里的技能目录同步到 `~/.dsh/skills`（只覆盖仓库带来的同名技能，目标机其余技能保留；技能已参数化脱敏，不含打包机路径/邮箱/账号）；
3b. 把仓库根 `AGENTS.md`（用户级强制规则，技能表的触发映射写在里面）部署到 `~/.dsh/AGENTS.md`，覆盖前自动备份；
4. 在该 profile 内 `pnpm install`，按锁文件安装全部插件；
5. 调用 `DSH.ps1` 的自检链，自动重打所有内核/插件补丁——**补丁零手工操作**。

可加参数：`-WebPort 3080`（端口）、`-NodeHome 'D:\Software\nodejs'`（Node 路径）、`-SkipLaunch`（只装不启动）、`-NoBrowser`、`-SkipSkills`（不部署技能）。

2026-12-09 新增（详见 [docs/migration-bugfixes-20261209-applied.md](docs/migration-bugfixes-20261209-applied.md)）：

| 参数 | 默认 | 作用 |
|---|---|---|
| `-RegistryMirror` | `https://registry.npmmirror.com` | 安装时使用的 npm 镜像；改回官方源传 `https://registry.npmjs.org` |
| `-FullInstallScripts` | 关 | 默认 `--ignore-scripts`（cloudflared / cpu-features 的 install 脚本在受限网络下会挂死）；需要这些二进制时打开 |
| `-ForceProfileConfig` | 关 | `cordis.patch.yml` 是**机器本地活配置**（运行时会回写账号 / Git Bash 路径 / 模型 catalog / 默认模型 / insert 段），默认**只在目标不存在时复制**；已存在则只打印差异类别。要整份覆盖配方模板才传本开关，会先自动备份 |

安装流程本身也加固了：装前把清单备份到 `~/.dsh/profiles/web/.bootstrap-backup-<时间戳>/`，先跑 `pnpm install --lockfile-only` 预演（只校验不碰 node_modules），通过才真装——避免 pnpm 在 frozen 校验失败前就把在役依赖树清空。装完自动跑一次 `DSH-fix-profile-shadowed-deps.ps1`，不用等手动冷启动才发现插件 junction 失效。

## 这是什么 / 不是什么

- 本机 DSH **不是**官方 `deepseek-ai/deepseek-harness` 的源码检出，而是一个 npm 安装式 runtime，叠加了大量就地补丁和第三方插件。本仓库保存的就是这套"配方 + 补丁"，而不是官方上游源码，也不是压缩包式开箱即用的安装包。
- **长会话窗口已从内核补丁改为插件**：早期靠 `DSH-fix-chat-history-window.ps1` 就地改内核常量，但每次 pnpm 升级都会覆盖、锚点失配后静默失效，长会话又变慢。现改用 `dsh-session-window` 插件（`github:JiewiW/dsh-session-window`）在运行时包裹会话事件源，升级不会破坏。**不要再用内核补丁实现同一功能**——两个裁剪器会互相打架。该脚本已从仓库移除。
- **仓库名与 npm 包重名，别装错**：npm 上的 `dsh-portable`（`wjf1/dsh-portable`）是"把 DSH home 导出为 `.dshpkg`、再在别处导入恢复"的迁移工具插件，与本仓库无关；执行 `dsh plugin add dsh-portable` 装到的是那个工具，本配方只通过 `git clone` + `bootstrap.ps1` 部署。
- 与官方版的完整差异见 [docs/diff-report.md](docs/diff-report.md)。
- 干净机器"clone 即用"的分轮验证记录：[docs/clean-clone-20261210.md](docs/clean-clone-20261210.md)（首轮，6 项）、[docs/clean-clone-20261211.md](docs/clean-clone-20261211.md)（第二轮，复查修复 + 3 项新缺陷）。
- 已有安装原地升级（而非新机克隆）的缺陷与修复记录见 [docs/migration-bugfixes-20261209.md](docs/migration-bugfixes-20261209.md)；这 11 项缺陷**在配方里的实际落地**（改了什么、为什么这么改、验证结果）见 [docs/migration-bugfixes-20261209-applied.md](docs/migration-bugfixes-20261209-applied.md)。
- 第三方插件**不入库包体**，只在 `profile/package.json` 和 `pnpm-lock.yaml` 记录名称与版本。其中 `dsh-proactive-compaction`（原 `billion-context`）现为公共 npm 包 `0.9.1`，不再指向 GitHub fork。
- **必须能访问公网**：引擎与大部分插件走 npm 官方源（`registry.npmjs.org`），另有 **11 个**插件以 `github:` 形式从 `github.com` / `codeload.github.com` 拉取（均为公开仓库，但需网络可达）。内网物理隔离机无法使用本配方。
  - 国内网络若 `github.com` 不可达，`pnpm install` 会在 git 依赖处失败。先配代理再跑 bootstrap，例如 `$env:HTTPS_PROXY='http://127.0.0.1:10808'`、`$env:HTTP_PROXY='http://127.0.0.1:10808'`。
  - 判断方法：`curl.exe -sI https://github.com` 有响应再继续。
   - 只想先跑起来时，可临时删掉 `profile/package.json` 里这 11 个 `github:` 依赖再装（会失去对应插件能力，但引擎与其余插件可正常起）。

- `tools/` 只保留**仍在使用**的脚本：被 `DSH.ps1` 自检链调用的补丁器、补丁事实源（`patches/`）、以及 `selfcheck-recipe.mjs`。这些脚本内部一律用 `$PSScriptRoot` / `import.meta.url` / `os.homedir()` 动态推导路径，**不含任何本机盘符字面量**，仓库放在哪个盘都能直接跑。一次性诊断/探针脚本已于 2026-12-09 清理出库（历史版本可从 git 记录取回）。

## 排障：历史会话加载失败（unknown event type）

**症状**：打开旧会话时报

```
failed to observe session "session-…": session "session-…" contains event type
"trace/scan" (seq N) unknown to this harness and not marked ignorable;
refusing to interpret the log — it was likely written by a newer harness（gateway/internal）
```

**原因**：`trace/*`、`semantic-watcher/*` 这类插件事件不在内核的
`KNOWN_SESSION_EVENT_TYPES` 白名单里。内核只放行**带 `ignorable: true`** 的未知事件；
更早版本的插件写日志时没带这个标记，于是读取侧拒绝解释整条日志。
（`patch-session-append-ignorable.mjs` / `patch-session-format-unknown-events.mjs`
这两个读取侧补丁已于 2026-11-27 退役——内核现在原生支持该标记，退役不影响本问题。）

**修法（手动，幂等，先备份）**：

```bash
# 1) 先看要改什么
node tools/repair-session-ignorable.mjs --dry-run \
  ~/.dsh/sessions/<workspace>/<session-id>/session.v4.jsonl.zstd

# 2) 备份后修复
cp ~/.dsh/sessions/<workspace>/<session-id>/session.v4.jsonl.zstd /tmp/session.bak.zstd
node tools/repair-session-ignorable.mjs \
  ~/.dsh/sessions/<workspace>/<session-id>/session.v4.jsonl.zstd
```

工具按当前内核的白名单解析，只给"内核不认识且没带 ignorable"的事件补
`"ignorable": true` 并重写 zstd 帧；再跑一次 `--dry-run` 应为空输出。

**不要把它加进启动链**：它改的是用户会话数据，只在真遇到该报错时手动跑一次。

## 目录结构

| 路径 | 作用 |
|---|---|
| `package.json` / `pnpm-lock.yaml` | DSH 引擎依赖与版本锁定 |
| `bootstrap.sh` | **Linux 引导脚本**（本分支实际使用） |
| `preflight.sh` | **Linux 启动前自检**（本分支实际使用，七项检查，支持 `--profile` / `--status`） |
| `tools/patch-*.mjs` | **跨平台补丁工具**（Node 实现，Linux 直接可跑）；`tools/patches/` 存期望 SHA256 |
| `profile/` | profile 的清单、patch 与锁文件（部署到 `~/.dsh/profiles/web`，可用 `--profile` 改名） |
| `profile/pnpm-workspace.yaml` | profile 的 pnpm 工作区设置：`nodeLinker: hoisted`、`autoInstallPeers: false`、原生构建白名单、**github 依赖的 `allowBuilds` 仓库形式授权**、以及 `minimumReleaseAgeExclude` 发布年龄豁免。**必须随配方一起部署**，否则 git 依赖的构建脚本会被 pnpm 拦下（`ERR_PNPM_GIT_DEP_PREPARE_NOT_ALLOWED`） |
| `skills/` | 13 个自研/整理技能目录（部署到 `~/.dsh/skills`；均已参数化脱敏） |
| `docs/` | 差异报告与迁移/故障记录 |
| `DSH.ps1` / `DSH-fix-*.ps1` / `DSH-restore-*.ps1` / `bootstrap.ps1` / `patch-*.ps1` / `tools/patch-kernel-kind-guards.ps1` | **Windows 专用，Linux 分支上不参与任何流程**（`bootstrap.sh` 与 `preflight.sh` 对它们零引用）。保留只是为了 `linux` 与 `main` 仍能互相 cherry-pick；Linux 上直接忽略即可。对应能力见下方「Windows 脚本在 Linux 上的替代」。 |

**Windows 脚本在 Linux 上的替代**（本分支实际生效的等价物）：

| Windows 侧 | Linux 侧 |
|---|---|
| `bootstrap.ps1` | `bootstrap.sh` |
| `DSH.ps1` 的 `$checks` 数组 + 14 个 `DSH-fix-*.ps1` | `preflight.sh`（七项：环境 / memory 补丁 / 内核补丁 / governor banner / .kind 守卫 / 锁残留 / p6 覆盖核验） |
| `tools/patch-kernel-kind-guards.ps1` | `tools/patch-kernel-kind-guards.mjs`（Node 跨平台版，同样三处守卫） |


## 安全说明

- 会话记录（`.jsonl`）、日志、`.env`、API key、凭据文件均由 `.gitignore` 排除，**不入库**。
- `profile/cordis.patch.yml` 中的账号 ID 已脱敏为占位符，首次在新机器启动后需按实际账号回填。
- `skills/` 下的技能正文已把打包机路径/用户名/邮箱参数化为 `<HOME>` / `<DSH_ROOT>` / `<GIT_EMAIL>` 等占位符；记忆与会话转录**不入库**。
- 本仓库为私有；即便如此，提交前仍应确认无新增的敏感信息。

---

## 傻瓜式使用说明（第一次用，照着做就行）

这一节写给没配过的人。按顺序做，不用懂每一步的原理。

### 第 1 步：装三样工具

| 要装什么 | 怎么装 | 怎么确认装好了 |
|---|---|---|
| Node.js 24 | 去 nodejs.org 下载 24.x 版本，双击安装包，一路"下一步" | PowerShell 里输 `node --version`，显示 `v24.x.x` |
| pnpm | 装好 Node 后，PowerShell 里输 `npm install -g pnpm` | 输 `pnpm --version`，能显示版本号 |
| Git | 去 git-scm.com 下载安装，一路"下一步" | 输 `git --version`，能显示版本号 |

已经装过的可以跳过，但一定确认 Node 是 24 版。版本不对时 `bootstrap.ps1` **只打印警告、不会中断**，但原生模块（`node-pty` 等）是按 v24 ABI 编译的，版本不符可能在加载时崩溃——请按 24.x 装，或用 `-NodeHome '你的Node路径'` 指到 24 的安装目录。

### 第 2 步：把仓库下载到本机

这是私有仓库，只有加了权限的 GitHub 账号才能下载。下载时会弹窗让你登录，用 JiewiW 这个账号登。

在 PowerShell 里一条条输：

```powershell
cd D:\
git clone https://github.com/JiewiW/dsh-portable.git D:\dsh
```

跑完出现 `D:\dsh` 这个文件夹，就好了。想放别的地方也行，把路径换成你自己的。

### 第 3 步：一条命令装好并打开

```powershell
powershell -ExecutionPolicy Bypass -File D:\dsh\bootstrap.ps1
```

然后等着，别关窗口。它会自动装依赖、装插件、打补丁、启动服务。第一次要下载东西，会慢一些。

看到窗口里出现 `http://127.0.0.1:3080` 这样的地址，浏览器一般会自动打开。如果没自动打开，就把这个地址复制到浏览器里打开。

看到界面，就算装好了。**接着做第 4 步**，否则依赖账号的功能会不对。

### 第 4 步：把账号 ID 换成你自己的

配置里有 3 处 ID 被抹成了占位符（`<ACCOUNT_ID_CN>` 出现 2 次、`<ACCOUNT_ID_2>` 出现 1 次），得换回你这台机器实际用的。

打开这个文件：

```
C:\Users\你的用户名\.dsh\profiles\web\cordis.patch.yml
```

把 `<ACCOUNT_ID_CN>` 和 `<ACCOUNT_ID_2>` 全部替换为你原来那台机器上对应的账号 ID（两个占位符合计 3 处），保存。3 处都换完再重启一次服务（见下一节）。

这两个 ID 是从旧机器带过来的，你手上应该留着；如果没留，先别乱填，问清楚再填。

### 以后每天怎么开、怎么关

第一次装完之后，日常启动不用再跑 bootstrap（那个每次都会重新下载，慢）。直接跑这个：

```powershell
powershell -ExecutionPolicy Bypass -File D:\dsh\DSH.ps1
```

它启动时会自动把所有补丁重新打一遍，不用你管。

- 想关掉：在那个 PowerShell 窗口里按 `Ctrl + C`，或者直接把窗口关了。
- 端口被占用：默认（`OrphanOnly`）只清理上次没关干净留下的孤儿进程；若被别的正常进程占着，脚本会报错并提示，此时用 `-PortConflict KillAll` 强制清理（只在你确认那个进程可以杀时用）。完全不想让它碰端口就传 `-PortConflict None`。
- 想换端口：在命令后面加 `-WebPort 8080`，比如 `... DSH.ps1 -WebPort 8080`。

### 出问题先看这几条

- **提示 node 不是 v24**：回去装 24 版，或告诉我你的 Node 装在哪，用 `-NodeHome '你的Node路径'` 指过去。注意这只是警告，不会自动帮你装。
- **提示缺少 pnpm**：回去装 pnpm；装了还认不出，就把 PowerShell 关了重开再试。
- **下载卡住或报网络错**：多半是没走代理。配一下 git 代理再重试：`git config --global https.proxy http://127.0.0.1:端口`（端口换成你本机代理的端口）。pnpm 走的是 npm 官方源（`registry.npmjs.org`），`github:` 依赖走 codeload.github.com，这两处也要能通。
- **报 `ERR_PNPM_FETCH_404`（某个包在镜像上 404）**：本配方已统一走 npm 官方源（`profile/.npmrc` 固定 `registry=https://registry.npmjs.org/`），一般不会遇到。若你自行改回过镜像源，镜像同步慢会缺刚发布版本的 tarball 与元数据；改回官方源重装即可，锁文件里 registry 包只记 integrity、不记 URL，两个源通用：
  ```powershell
  cd $env:USERPROFILE\.dsh\profiles\web
  pnpm install --no-frozen-lockfile --registry=https://registry.npmjs.org
  ```
- **报 codeload.github.com 超时**：`github:` 依赖的 tarball 拉取失败，加长超时重试：
  ```powershell
  pnpm install --fetch-timeout=300000 --fetch-retries=5 --network-concurrency=3
  ```
- **启动时出现 `[skip] 生成中途截停 soft-cut 端口`**：正常情况下不会再出现——`tools/patch-softcut-port-022.mjs` 已随配方入库，自检链会自动把「生成中途截停」能力幂等移植到 0.2.2 内核（补完重启 DSH 生效，`dsh-cot-anchor` 设置页应显示掐断能力正常）。若仍看到 `[skip]`，说明 `tools/` 下缺这个补丁器（旧配方或文件没同步全），补齐即可；这时 `dsh-cot-anchor` 的「生成中途截停」类判定本次不生效。
- **bootstrap 提示「账号占位符未回填」**：`cordis.patch.yml` 里的 `<ACCOUNT_ID_CN>` / `<ACCOUNT_ID_2>` 是脱敏占位符，必须按第 4 步换成你的真实账号 ID，否则私聊/群聊路由不生效。这是提示不是报错，回填后重启即可。
- **想检查配方本身有没有漏文件**：跑 `node tools/selfcheck-recipe.mjs`。它会扫描所有脚本引用、自检链清单、profile 部署清单，发现"配方里引用了但没入库"的文件就报红退出（退出码 1）。
- **clone 说没有权限**：说明这个 GitHub 账号还没被加进仓库成员，找仓库 owner 加一下权限。
- **插件没加载、页面空白**：多半是第 4 步的账号 ID 没填，或者 profile 没装全。重跑一次第 3 步的 bootstrap，再填一遍账号 ID。
- **还是不行**：把 PowerShell 窗口里的报错整段复制下来，别只截最后一行，拿去排查。

### 旧机遗留脚本（保留兼容，新机无需理会）

配方里保留几个仅供旧安装使用的脚本，**新机启动流程不会调用它们**，看到文件名不必处理：

- `patch-claim-split-tail-style.ps1`、`tools/patch-session-append-ignorable.mjs`：旧版文案/会话补丁，0.2.2 内核已不需要。
- `DSH-fix-softcut-unlimited.ps1`、`DSH-restore-softcut-unlimited.ps1`：旧版"无限软切"实验补丁；当前软切能力统一由 `tools/patch-softcut-port-022.mjs` 提供。

它们留在仓库里只是为了给旧安装留一条回退路径；删除与否不影响新机部署。

### 一句话记住

第一次：`bootstrap.ps1` 跑一次。以后每天：跑 `DSH.ps1`。要填账号 ID：改 `cordis.patch.yml` 里那 3 处占位符。
