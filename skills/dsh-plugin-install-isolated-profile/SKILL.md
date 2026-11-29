---
name: dsh-plugin-install-isolated-profile
description: "在 DSH 本机安装/升级/测试第三方插件（npm 包，如 billion-context）而不冲垮正在运行的 3080 实例时使用。触发词：安装插件、测试插件、升级插件、插件市场安装、dsh plugin add、隔离 profile、bili-test、3099 端口、装完白屏、3080 白屏、postinstall 失败、Cannot find module link-dsh-closure.mjs、ERR_PNPM_EXECUTOR_LIFECYCLE_SCRIPT_FAILED、@aiwayds/dsh-subagent-registry、allowBuilds、nodeLinker hoisted、autoInstallPeers false、.modules.yaml 消失、.pnpm 0 条目、error too many arguments got 1 web、裸 URL 401、token URL、/bili/origin、/__bili/health、watchdog parentPid、combo 分片 node check、window.__BILI__、降级态、shadowed copies、DSH-fix-profile-shadowed-deps.ps1、ExecutionPolicy Bypass、install-bili-to-web.ps1、DSH.ps1、MissingEndCurlyBrace、UTF-8 with BOM、GBK 误读、Windows PowerShell 5.1 实跑验收、ERR_PNPM_UNEXPECTED_STORE、Unexpected store location、隔离测试复刻真实坏态。生成脚本看着能跑实则 bug、产物文件名写死、锁 sha 没变版本没升、脚本中途死于 ConvertFrom-Json、Out-Null 吞关键输出、范例值当通用值。钉版本、钉 commit、改依赖规格、改 pnpm-lock.yaml、重装本地依赖、file: 依赖、github: 规格、pnpm install、pnpm.cmd 找不到、CommandNotFoundException、脚本静默终止、CommandNotFound、长 hash 被截断、SHA 位数不对、ls-remote 无输出、commit hash 臆造、升级 web profile 本地插件。"
---

# 用隔离 profile 安装并验收 DSH 第三方插件（不冲垮运行中的 3080）

> TL;DR：**运行中的 profile 禁止装/升级插件**——市场 UI 与命令行都会重建 node_modules、改写 serve 中的 client 产物即白屏。测试一律新建隔离 profile（复制四件套 + cordis.patch.yml 写 `[]`），但**"全新安装态"复刻不出真实迁移遗留坏态，验证升级/加包路径须连损坏的 .modules.yaml 一并复刻（PI-R13）**；损坏的 postinstall 用 allowBuilds=false 规避，装后跑 junction fix，另起 --port 3099 实例，按静态→运行时→端到端三层验收，精确 PID 收尾。正式装入 web 只能在 3080 完全关闭后由用户跑一键脚本（UTF-8 with BOM、Windows PowerShell 5.1 实跑验收）；AI 会话本身跑在 3080 上，用户退出后无法远程代操。add/remove 报 ERR_PNPM_UNEXPECTED_STORE 时备份删除 .modules.yaml 让 pnpm 用真实 store 增量重建（PI-R13）。
> **标准执行顺序（即规则编号顺序）**：PI-R1 查 3080 → PI-R2 npm pack 审计 → PI-R3 建隔离 →〔PI-R13① 复刻坏态〕→ PI-R5 安装（PI-R4 在撞 postinstall 缺陷时介入）→ PI-R6 junction fix → PI-R7 起 3099 → PI-R8/9/10 三层验收 → PI-R11 收尾；PI-R12 为正式入 web 的独立收尾。
> **生成物纪律总纲（PI-R14～PI-R18，横切全流程，2026-10-25 增补）**：本技能所有产出（一键脚本、探针、改写的配置）交付前必须过「目标解释器实跑/实解析」门；脚本读写的每个文件都显式控制编码（脚本自身 BOM 按消费方选，读文件一律显式 UTF-8）；包相关字段（patch 文件名、端点、端口）从现场元数据推导，**严禁把 billion-context 范例值当通用值写进别的插件脚本**；安装成功以「读出真实版本与锁解析」为准而非退出码；生成脚本必须自守卫、退出码有语义、失败可诊断。**动笔写任何 .ps1 前，先读并遵守 `~/.dsh/skills/powershell-scripting-standards`（PS-R1～R8 + BOM 决策表）与 `~/.dsh/skills/tool-prereq-verify`（TPR-1～TPR-6）**——本技能不重复其内容，冲突时以 PS 规范的编码铁则为准。作用点：PI-R14/15/18 管「生成任何脚本」的时刻（R5/R12 一键脚本、R8/R9 探针）；PI-R16 管 R2 审计与 R5/R12 产物核验；PI-R17 管 R5/R12 的成功判定。

> **★「钉版本重装」专用门禁（PI-R19～PI-R21，2026-10-26 cot-anchor 事故后增补）**：本技能长期只覆盖「全新装包到隔离 profile」，而真实高频动作是**在 web profile 上改 package.json 规格 / 改 pnpm-lock.yaml 钉 commit 后重装**——这条路径曾整条漏触发，导致一次性脚本写出三处 bug。**凡是「改 manifest/lockfile 重装」类任务，动笔前必须先过 PI-R19（外部工具动态定位，pnpm 不在 `node_modules\.bin`）、PI-R20（长字面量运行时解析，禁止从工具输出复制 commit hash）、PI-R21（pnpm 规格 ≠ git URL）**，再回主流程。

本文节序：TL;DR → 规则编号索引 → 症状速查（18 行）→ 规则正文（21 条）→ 决策表 → 自查清单（22 项）。

规则编号索引（21 条，无空号）：PI-R1～PI-R13 为安装/验收主流程；PI-R14～PI-R18 为生成物质量横切规则（见 TL;DR「生成物纪律总纲」）；PI-R19～PI-R21 为钉版本重装专用门禁。
PI-R1、PI-R2、PI-R3、PI-R4、PI-R5、PI-R6、PI-R7、PI-R8、PI-R9、PI-R10、PI-R11、PI-R12、PI-R13、PI-R14、PI-R15、PI-R16、PI-R17、PI-R18、PI-R19、PI-R20、PI-R21

## 症状速查表（15 行）

| 症状 | 判定 | 动作 |
| --- | --- | --- |
| 3080 正在 LISTENING，需要装/测插件（`Get-NetTCPConnection -State Listen -LocalPort 3080` 有返回） | 运行中 profile，禁止动手 | 新建隔离 profile 走全流程，并按 PI-R13 复刻坏态 |
| 安装/升级后正在用的 DSH 页面白屏（市场 UI 或命令行 `dsh plugin add` 同罪） | node_modules 被重建、serve 中 client 产物被改写 | 停止在该 profile 操作；后续安装全走隔离 profile（PI-R1、PI-R3） |
| 3080 已完全退出且隔离验收通过 | 正式安装窗口 | 用户 Bypass 跑一键脚本（PI-R12） |
| add/remove 报 ERR_PNPM_UNEXPECTED_STORE / Unexpected store location | .modules.yaml 的 storeDir 指向不存在的旧路径（迁移遗留） | 备份删除该 .modules.yaml，让 pnpm 增量重建（PI-R13） |
| Cannot find module '...\@aiwayds\dsh-subagent-registry\scripts\link-dsh-closure.mjs' / ERR_PNPM_EXECUTOR_LIFECYCLE_SCRIPT_FAILED | 发布包 files 漏 scripts/，全新安装必失败 | pnpm-workspace.yaml 把该包 allowBuilds 置 false 重装（PI-R4） |
| node_modules 下 .pnpm 0 条目、.modules.yaml 不存在、顶层只剩实体拷贝 | 丢失 nodeLinker: hoisted / autoInstallPeers: false 或安装中断的半损坏布局；shadowed-copies 兜底能跑但不可继续装包 | 弃用现场，新建隔离 profile 重来（PI-R3～R6） |
| error: too many arguments. Expected 0 arguments but got 1: web. | 多写了 web 子命令 | 改用 `dsh --profile <test> --no-open --port 3099`（PI-R7） |
| 打开实例地址得 401 dsh web authentication required | 裸 URL 无 token 的鉴权正常拒绝，不是故障 | 从启动 stdout 取带 ?token= 的完整 URL（PI-R7） |
| 插件端点在 dsh 端口 404（如 3099/__bili/health） | 端点属插件自拉起的独立服务，不在 host 上 | 先查 host 端点 /bili/origin 拿 origin，再打 proxy 自己的端口（PI-R8、PI-R9） |
| 插件设置面板降级态/无服务连接 | client 未探测到自拉起服务 | 查 proxy 健康端点与 watchdog parentPid，勿直接判插件坏（PI-R9） |
| combo 分片下载后 `node --check` 报语法错 | bundle 产物损坏，浏览器验收必白屏 | 逐片过 `node --check` 全部退出 0 再进浏览器验收（PI-R8） |
| 用户在 Windows PowerShell 5.1 跑交付的 .ps1 报 MissingEndCurlyBrace/缺少右"}"（实测第 20 行），pwsh 7 解析同一文件却正常 | 脚本无 BOM，5.1 按 GBK 误读，中文尾字节冲垮引号花括号配对 | 重存 UTF-8 with BOM（EF BB BF）并用 5.1 实跑验证（PI-R12） |
| 安装 exit 0、产物四项齐全，但 `node_modules\<pkg>\package.json` 版本 / 锁 sha 与目标不符 | pnpm 复用 lockfile 已有解析，裸 `github:`/`link:` 规格不会重新解析（`--no-frozen-lockfile` 也不会） | 规格钉到目标 commit/版号（或删该包锁条目）后重装；版本以读出为准（PI-R17） |
| 产物③核验失败：`dsh.bundle.patch.yml` 不存在 | 该包 patch 文件实际叫 `cordis.patch.yml`（或别的名），文件名因包而异，写死必错 | 从包 package.json 的 `dsh.bundle.patch` 字段推导真实文件名（PI-R16） |
| 交付的 .ps1 跑到中途死于 `ConvertFrom-Json`/乱码类错误 | 脚本用裸 `Get-Content -Raw` 读了无 BOM UTF-8 文件，5.1 按 GBK 解码 | 读写一律显式 UTF-8 API；交付前 5.1 实跑守卫分支（PI-R14、PI-R15） |
| 用户跑 .ps1 报 CommandNotFoundException（pnpm/git），换 pwsh 7 仍一样；脚本没走到 install 就停 | pnpm 真身不在 `<DSH_ROOT>\node_modules\.bin\`（在 PATH 的 `D:\Software\nodejs\pnpm.cmd`），硬编码 + `$ErrorActionPreference='Stop'` 静默终止 | 外部工具一律运行时动态定位并 Test-Path，缺失即带诊断退出（PI-R19） |
| 脚本里 git 命令无输出/解析失败（如 `git ls-remote github:user/repo` 空返回） | 把 pnpm 的 `github:user/repo` 规格当 git URL 传给 git，git 不认这个格式 | pnpm 规格与 git URL 分开两个变量：规格给 pnpm、真 URL 给 git（PI-R21） |
| 末道自查验 hash/版本恒 FAIL，但安装其实成功；打印出的 SHA 位数不足 40 | 长 hex 串在「工具输出→模型上下文」链路中被静默截断，复制进脚本即残缺 | commit/版本一律运行时解析并校验长度，禁止把工具输出里的 hash 复制进脚本（PI-R20） |

## 规则正文（PI-R1～PI-R18）

**PI-R1 高危前置：运行中的 profile 禁止安装/升级任何插件。**【必须】
做法：动手前必须 `Get-NetTCPConnection -State Listen -LocalPort 3080` 确认目标 profile 未在运行；在跑则一律改走 PI-R3 隔离。
条件：任何安装/升级动作之前；市场 UI 与命令行 `dsh plugin add` 两条路径同罪，没有"UI 更安全"。
后果：对运行中 profile 安装时 pnpm 重建 node_modules、serve 中的 client 被中途改写即白屏（实测同一次安装打断用户 3 次、手动重启 3 次）。

**PI-R2 装前审计：npm pack 解包，四点不过不装。**【必须】
做法：下载 pkg 的 tarball 到临时目录解包核对：①无高风险 peerDependencies（并核对 engines node 版本）；②该包 `dsh.bundle.patch` 字段指向的 patch 文件的 insert/config 条目非破坏性（不得删除/改写既有条目，关注是否关停宿主内置能力；文件名从字段推导，勿写死，见 PI-R16）；③client 入口整文件被 `window.__ModuleLoader__.load` 工厂壳包裹、无顶层 return、注册点经 ctx.slots.inject 惰性挂载；④host 入口的 inject 列表与声明的工具/命令相符。
条件：任何第三方插件装入隔离 profile 之前。
后果：跳过审计可能装入 client 顶层副作用或悄悄关停内置插件的包，装后白屏才暴露。

**PI-R3 测试一律新建隔离 profile：复制四件套 + 空 patch。**【必须】

```powershell
$src = Join-Path $env:USERPROFILE '.dsh\profiles\web'
$dst = Join-Path $env:USERPROFILE '.dsh\profiles\<test>'
New-Item -ItemType Directory -Force $dst | Out-Null
Copy-Item "$src\package.json","$src\pnpm-workspace.yaml","$src\pnpm-lock.yaml","$src\cordis.yml" $dst
Set-Content -Encoding utf8 "$dst\cordis.patch.yml" '[]'
```

做法：profile 目录固定 `<HOME>\.dsh\profiles\<name>`；edit 既有文件前必须先 read。
条件：所有测试/验证场景；与 PI-R13① 配合复刻坏态。
后果：漏复制 lock 文件会依赖解析漂移；cordis.patch.yml 不写 `[]` 可能把 web 的历史 patch 带进测试现场。

**PI-R4 损坏 postinstall 的识别与规避：allowBuilds 置 false。**【必须】
做法：安装失败先读完整安装日志定位失败的生命周期脚本（不猜）；@aiwayds/dsh-subagent-registry@0.13.0 声明 postinstall 调 `node scripts/link-dsh-closure.mjs`，但发布包 files 字段漏了 scripts/（npm pack 解包证实），规避=把**测试 profile** 的 pnpm-workspace.yaml 中该包的 true 幂等替换为 false 再重装。
条件：仅对已核实"职责有替代"的包使用（该脚本职责由 <DSH_ROOT>\DSH-fix-profile-shadowed-deps.ps1 承担，置 false 不缺功能）。
后果：盲目禁用其他包的 build 脚本可能漏掉原生依赖编译。

**PI-R5 安装执行：cwd 必须是 profile 目录，后台 + PID 落盘 + 产物四项核验。**【必须】

```powershell
Push-Location $dst   # 工作目录必须是 profile 目录
& '<DSH_ROOT>\node_modules\.bin\dsh.cmd' plugin --profile <test> add <pkg>@latest
```

做法：后台运行、精确 PID 落盘（<DSH_ROOT>\logs\<test>-add.pid）、stdout/stderr 分日志、≤10s 轮询日志增长。成功 = `$LASTEXITCODE` 为 0 **且**逐项核验产物四项（唯一定义，PI-R12 与清单均引用）：①package.json dependencies 登记新包；②package.json dsh.profile.bundles 登记新包；③该包 package.json 的 `dsh.bundle.patch` 字段指向的 patch 文件存在（**文件名从字段推导，禁止写死**——实测 `dsh.bundle.patch.yml` 与 `cordis.patch.yml` 两种命名都真实存在，写死任一必错，见 PI-R16）；④`node_modules\.modules.yaml` 存在。
条件：禁止用 --dir 且 cwd 站在 <DSH_ROOT>；等待/轮询/中断总纪律见 ~/.dsh/AGENTS.md 第 0 节。
后果：用 --dir 会丢 profile 的 hoisted 布局（配套 autoInstallPeers: false），node_modules 被重构为 isolated 并可拖垮运行实例；只看"没报错"会把回滚后的失败安装当成功（实测 pnpm 回滚 package.json 但 node_modules 半损坏）。

**PI-R6 装后必跑 junction fix 脚本。**【必须】
做法：执行 <DSH_ROOT>\DSH-fix-profile-shadowed-deps.ps1（hoisted 布局下核心包与 file: 本地插件需 junction 回 <DSH_ROOT> 安装树）；脚本只建链接，实体目录先移备份不删（核心包备份 .dsh-copies-to-junction-backup、file: 插件备份 .dsh-shadowed-copies-backup；实测一次修核心 junction 5 处、本地插件 12 处）。
条件：每次安装/升级之后必跑。
后果：不跑则 @deepseek-ai 核心包与 dsh-cot-anchor、dsh-fold-process、dsh-naonao、dsh-side-coder、dsh-skill-quality-gate、dsh-token-badges 等本地插件可能加载错误副本；shadowed-copies 兜底能让 3080 重启，但兜底不等于布局健康。

**PI-R7 隔离实例启动：无 web 子命令，token URL 从 stdout 取。**【必须】
做法：`& '<DSH_ROOT>\node_modules\.bin\dsh.cmd' --profile <test> --no-open --port 3099`，后台 + PID 落盘 + ≤10s 轮询；成功信号 = stdout 打印带 token 的 URL（http://127.0.0.1:3099/?token=<TOKEN>）且无插件加载错误；正确做法是仅使用 stdout 完整 token URL，禁止反复重试裸 URL。
条件：多写 web 子命令立即退出报 `error: too many arguments. Expected 0 arguments but got 1: web.`；内置浏览器与外置 Chrome 不共享 cookie，裸 URL 必返 401（鉴权健康）。
后果：反复重试裸 URL 把正常鉴权当故障排查，白耗轮次。

**PI-R8 静态与 host 层验收：combo 分片逐片过语法、host 端点 200。**【必须】
做法：①抓实例 HTML，插件 client 以 plugins/?? 多分片引用，逐片下载逐片 `node --check` 全部退出 0（实测 3 片共 18.39MB：12.98/5.37/0.04MB；旧"单 combo 约 14MB"口径已过时）。②打 host 上的插件端点如 http://127.0.0.1:3099/bili/origin，期望 200 返回 proxy origin（实测 `{"origin":"http://127.0.0.1:18787"}`）。
条件：浏览器验收之前先过静态层。
后果：分片语法不过说明 bundle 产物损坏，浏览器验收必白屏；把 proxy 端点（/__bili/*）打到 host 端口得 404 是正常分层，不是插件故障。

**PI-R9 运行时与浏览器验收：proxy 健康 + watchdog + 面板渲染。**【必须】
做法：①对 PI-R8 拿到的 origin 打健康端点（如 http://127.0.0.1:18787/__bili/health），期望 ok:true 且 watchdog armed、watchdog 的 parentPid 指向本次 dsh 实例 PID（proxy 端口自动避让默认 8787，实测选了 18787，勿写死）。②内置浏览器开 token URL，先关两个一次性弹窗（记忆初始化点"稍后"、预览版说明点"继续"），进设置导航确认出现插件条目，面板非降级态；可在控制台核对 window.__BILI__ 的 origin 与 PI-R8 一致。③browser_execute 脚本必须写成 IIFE 表达式（裸 const 开头报 SyntaxError）；截图 savePath 必须在 downloadDir 内（实测 <HOME>\Downloads\）。
条件：静态层（PI-R8）通过之后。
后果：不核对 watchdog parentPid 可能连上个会话遗留的 proxy；面板降级态说明 client 没探测到 proxy，应回头查健康端点。

**PI-R10 端到端验收：真实模型请求必须被插件捕获且计数真实。**【必须】
做法：在隔离实例新建会话发一条短消息（输入框聚焦后用 browser_key 按 Enter 发送；发送按钮 click 可能命中 element not found），按 ≤10s 轮询插件 stats（如 /__bili/stats）至 sessions≥1，且 upstream/protocol 与 token 计数真实非零（实测 upstream https://api.deepseek.com、protocol anthropic、input 38737、output 3、deepseek-flash），页面回复正常可见。
条件：运行时层（PI-R9）通过之后。
后果：只看面板渲染会漏掉"流量根本没过插件"的失效模式（billion-context README 记载上游零流量问题 #1158；本机未复现，但零流量必须靠 stats 证伪，不能靠"没报错"）。

**PI-R11 收尾：精确 PID 终止，子服务看门狗回收后复核端口。**【必须】
做法：用启动时落盘的监听 PID 精确终止——一律以 `Get-NetTCPConnection` 的 OwningProcess 为准（实测 cmd shim PID 18688 之下真正监听的是 node PID 30076）；插件自拉起的子服务（实测 proxy PID 29472）由看门狗在父进程退出后 ≤10s 自动回收，不手杀；终止后等 ≤10s **必须复核**两端口均不再 LISTENING 且 3080 仍 alive，超时残留的 proxy 按 OwningProcess 精确终止。
条件：验收完成后收尾必做。
后果：按进程名通配杀可能误杀 3080 上用户正在用的会话；不复核端口会被"看门狗偶尔没回收"的残留 proxy 在下次测试时造成端口与来源误判。

**PI-R12 正式装入 web：3080 完全关闭后由用户跑一键脚本。**【必须】
做法：唯一窗口 = 用户完全退出 DSH（含托盘/后台窗口）之后；AI 会话本身跑在 3080 上，用户退出即无法远程代操——交付一键脚本由用户自行运行，必须 Bypass 方式启动（执行策略拦截直接路径调用）：`powershell -ExecutionPolicy Bypass -File <DSH_ROOT>\tools\install-bili-to-web.ps1`。脚本职责（以脚本实际内容为准）：①3080 仍 LISTENING 即 exit 2；②备份 package.json/pnpm-workspace.yaml（.bak-before-bili-时间戳）；③幂等把 subagent-registry allowBuilds 改 false；④在 profile 目录执行正式安装并查退出码；⑤跑 DSH-fix-profile-shadowed-deps.ps1；⑥核验产物四项（口径同 PI-R5）；⑦提示经 <HOME>\Desktop\DSH.ps1 启动；⑧存 UTF-8 with BOM 并用 Windows PowerShell 5.1 实跑验收。
做法（编码与验收，实测踩坑，含中文 .ps1 均适用）：write 类工具默认落盘无 BOM；交用户用 powershell.exe（5.1）运行的脚本必须重存 UTF-8 with BOM（头三字节 EF BB BF）：`[System.IO.File]::WriteAllText($p, [System.IO.File]::ReadAllText($p, (New-Object System.Text.UTF8Encoding($false))), (New-Object System.Text.UTF8Encoding($true)))`。落盘后必须用与用户一致的解释器实跑（3080 在跑时端口守卫安全 exit 2，恰好验证解析通过，禁止盲跑安装段）：`& C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File $p`，期望打印 `[ABORT] 3080 仍被 PID <pid> 占用` 且退出码 2。
范例脚本注意（2026-10-25 审查实录）：`<DSH_ROOT>\tools\install-bili-to-web.ps1` 仅作**结构**参考；其①`Get-Content -Raw | ConvertFrom-Json` 读 JSON、②`& $fixScript | Out-Null` 吞掉 junction 修复计数（违反 PI-R6「看到计数」）、③写死 `dsh.bundle.patch.yml` 三处写法已被 PI-R14～PI-R18 取代——**以规则为准，勿照抄范例**。
条件：无 BOM 时 5.1 按 GBK 误读、中文尾字节冲垮配对，报 MissingEndCurlyBrace（实测第 20 行字符 16）；pwsh 7 默认 UTF-8 查不出——**验收解释器必须与用户运行时一致，不得以 pwsh 7 Parser 结果当验收**。
后果：脚本头/交付说明写成直接路径调用会被执行策略拦；装完不从 DSH.ps1 启动会绕过 shadowed-deps 自检链。

**PI-R13 隔离测试必须复刻真实坏态，UNEXPECTED_STORE 兜底删 .modules.yaml。**【必须】
做法：①PI-R3 建出的是**全新安装态，永远复刻不出真实 web 已有的损坏 store 元数据**（迁移遗留 .modules.yaml）。验证目的是用户既有 profile 的升级/加包路径时（时机：PI-R3 之后、PI-R5 安装之前），必须把真实 profile 的 `node_modules\.modules.yaml` 原样拷进隔离 profile（关键字段：storeDir 指向不存在的旧路径、packageManager 记录旧 pnpm 版本），再跑 add/remove 确认报错一致。②add/remove 报 ERR_PNPM_UNEXPECTED_STORE / Unexpected store location 时：读 .modules.yaml 的 storeDir，`Test-Path` 为 false（指向不存在目录=迁移遗留铁证）则**备份为 .backup-stale-store-* 后删除**，再重跑；删除让 pnpm 用当前真实 store 增量重建（reused 保留已有包不重下，实测 exit 0）。
条件：仅验证全新安装兼容性时可免复刻；手工只改 storeDir 会继续撞别的校验错（virtual-store-dir-max-length / hoist-pattern 等），必须整文件删除重建。
后果：拿"全新安装隔离通过"当"用户真机会通过"（6 插件一键更新实测此坑）；无备份直接删则迁移遗留状态无法回溯。

**PI-R14 生成物交付门：目标解释器实跑/实解析，不过不交付。【必须】**
做法：本技能产出的每份脚本/配置，交付前按**消费方解释器**核验：①.ps1——UTF-8 with BOM + 用 `C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe`（5.1，与用户运行一致）`Parser::ParseFile` 错误数 0，并至少实跑到首个守卫分支（如 3080 占用 exit 2）证明前置逻辑真的通；②.mjs/.cjs——`node --check` 退出 0；内联 `node -e` 禁止（引号被命令行层吞，落纯 ASCII 临时文件执行）；③.json/.yaml——结构化解析器验合法（`JSON.parse` / yaml load），不用正则。
条件：任何脚本/探针/一键安装器交付前；与 PI-R12 的 5.1 实跑验收是同一道门。
后果：反例——doc-review 0.3.2 脚本文件本身带 BOM 合规，但脚本**内部**读文件编码错误，跑到第 5 步才炸；只凭 pwsh 7 解析或「看着能跑」交付，把语法/编码类 bug 原样漏给用户。

**PI-R15 编码铁则全域化：管到脚本读写的每一个文件。【必须】**
做法：脚本文件自身 BOM 按 powershell-scripting-standards 的 BOM 决策表（交付用户的 .ps1 带 BOM；node/解析器消费的 .json/.yml/.mjs 无 BOM）；脚本内**所有**文本读写一律 `[System.IO.File]::ReadAllText($p, (New-Object System.Text.UTF8Encoding($false)))` / `WriteAllText` 显式 UTF-8，禁止裸 `Get-Content -Raw`、`Set-Content -Encoding UTF8` 碰运气；完整写法以 `~/.dsh/skills/powershell-scripting-standards` PS-R3 为准。
条件：任何含文件读写的生成脚本。
后果：反例——doc-review 0.3.2 脚本用 `Get-Content -Raw` 读 node_modules 里无 BOM UTF-8 package.json，5.1 按 GBK 解码，`ConvertFrom-Json` 当场炸掉，脚本连校验/还原都没走到；「脚本文件带 BOM」只保护脚本自己，保护不了它读的文件。

**PI-R16 禁止未核实的写死值：包相关字段从现场元数据推导。【必须】**
做法：①patch 文件名——读该包 `node_modules\<pkg>\package.json` 的 `dsh.bundle.patch` 字段值，再 Test-Path 该文件（实测 `dsh.bundle.patch.yml` 与 `cordis.patch.yml` 两种命名都真实存在，写死任一必错）；②端点/端口/全局变量——按 PI-R8/PI-R9 从 host 响应、proxy origin、health 响应**现场取**，禁止把 `/bili/origin`、`/__bili/*`、`window.__BILI__`、18787 等 billion-context 范例值当通用值写进别的插件脚本；③外部位路径（DSH-fix-profile-shadowed-deps.ps1、dsh.cmd、DSH.ps1 等）写入脚本前逐个 Test-Path，缺失即现场定位并在交付说明写明。
条件：R2 审计、R5/R12 产物核验、任何生成脚本落笔前。
后果：反例——install-bili-to-web.ps1 写死 `dsh.bundle.patch.yml`，照抄到 cordis 命名的包必误判；把范例端点写进新插件脚本，验收时 404，还得回头排查「插件是不是坏了」，白耗轮次。

**PI-R17 安装成功 = 读出真实状态，不是退出码 0。【必须】**
做法：安装命令返回后必须：①UTF-8 安全读（PI-R15）`node_modules\<pkg>\package.json` 取 version，与目标版本比对；②从 profile 的 pnpm-lock.yaml 提取该包解析记录（`github:` 规格取 tarball 40 位 sha；registry 规格取 version），与预期比对；③产物四项中第③项按 PI-R16 推导文件名。任一不符 → 走还原或重钉规格，不当成功。
已知陷阱（2026-10-25 实测）：pnpm 对 lockfile 已有解析记录的裸 `github:`/`link:` 规格**不会重新解析**（`--no-frozen-lockfile` 也不会，30ms "Already up to date" 直接复用旧解析）；要变更版本必须把规格钉到目标 commit/版号、或删除该包的锁条目后重装。
条件：R5 与 R12 的成功判定；exit 0 与产物齐全只是必要条件。
后果：反例——doc-review 0.3.2：pnpm exit 0、四产物齐全、bundles 已登记，实际版本没动（锁解析复用 2d171095），只看出退码会当场误报成功。

**PI-R18 生成脚本的失败契约：自守卫 + 退出码语义 + 失败可诊断。【必须】**
做法：①脚本开头自守卫全部前提（3080 状态、cwd、外部位 Test-Path、锁条目/规格存在性），不满足即带诊断退出；约定退出码语义：0=成功、2=前提不满足（如 3080 占用）、3=安装或验证失败；②`$ErrorActionPreference='Stop'` + try/catch/finally 配齐，任何失败路径要么显式还原要么明示，不留半拉子状态；③关键步骤输出禁止 `Out-Null` 吞掉（PI-R6 的 junction 修复计数必须可见），外部 exe 只信 `$LASTEXITCODE`；④交付说明写明：前提、退出码语义、日志与备份位置。
条件：所有生成的安装/验收脚本。
后果：反例——doc-review 0.3.2 脚本中途死于 `ConvertFrom-Json` 栈，用户完全看不出所以然；install-bili-to-web.ps1 用 `Out-Null` 吞掉 fix 脚本输出，违反自家 PI-R6「看到 junction 修复计数」。

**PI-R19 外部工具一律运行时动态定位，pnpm 不在 `node_modules\.bin`。【必须】**
做法：脚本里用到的每个外部 exe（pnpm / git / node / dsh.cmd / junction 修复脚本）都必须：①先 `$cmd = (Get-Command pnpm.cmd -ErrorAction SilentlyContinue).Source` 动态定位，拿不到再试已知候选路径数组（`D:\Software\nodejs\pnpm.cmd` 等，逐个 `Test-Path`）；②定位结果**逐个 `Test-Path` 并打印实际路径**，缺失即带诊断退出（退出码 2），绝不把路径硬编码成"应该在那"的位置；③调用后只信 `$LASTEXITCODE`，且 `$ErrorActionPreference='Stop'` 下必须给外部调用配 try/catch，否则 CommandNotFoundException 会**静默终止**（无红字、无退出码语义，用户完全看不出所以然）。
条件：生成任何调用外部工具的脚本时（R5/R12 一键脚本、R8/R9 探针同罪）。
后果：反例——`pin-cot-anchor-to-f9941cf.ps1` 硬编码 `<DSH_ROOT>\node_modules\.bin\pnpm.cmd`（该文件不存在），配合 `Stop` 静默终止，脚本在备份+改 manifest 之后、install 之前就死掉，5.1 与 pwsh 7 通杀、换解释器救不了；用户看到的现象只是"没升级成功"。

**PI-R20 长字面量（commit hash / 版本号 / 端口 / token）一律运行时解析并校验，禁止从工具输出复制。【必须】**
做法：①commit hash 一律 `git ls-remote <gitUrl> refs/heads/<branch>` 运行时解析，解析结果**校验长度（SHA-1 = 40 位十六进制）**后再使用；②禁止把模型上下文里"看起来像"的 hash、版本号、端点、端口直接写进脚本——**长 hex 串在「工具输出 → 模型上下文」传输链路中会被静默截断**（实测 40 位 SHA 显示成 38 位，缺 `5e7a`），复制即残缺；③确需引用时做字节级校验（读文件原始字节比对），不信显示出来的字符串；④脚本末道自查若比对 hash，必须比对**运行时解析出的同一个值**，不得与硬编码常量比对。
条件：任何"钉版本/钉 commit"类脚本落笔前；与 PI-R17 的成功判定配套（PI-R17 说"要钉规格"，本条限定"钉的值从哪来"）。
后果：反例——cot-anchor 事故第 3 坑：安装其实成功，末道自查拿被截断的 38 位 hash 去比对，判 FAIL；同一根因还造成"臆造 hash"式的错误（把残缺串当目标 commit 写进规格）。

**PI-R21 pnpm 规格与 git URL 是两个不同的东西，脚本里必须分成两个变量。【必须】**
做法：①给 pnpm 用的规格形如 `github:owner/repo`（可带 `#main`/`#<commit>` 后缀），写在 manifest / 安装命令里；②给 git 用的必须是真 URL（`https://github.com/owner/repo.git`），用在 `git ls-remote` / `git clone` 等；③**禁止把同一个变量同时喂给 pnpm 和 git**；④规格里钉 `#<commit>` 前先确认 pnpm 版本吃不吃裸 SHA（pnpm 12.9.1 不吃，`ls-remote` 只列 ref 名 → 会报 `Could not resolve <sha> to a commit`），不吃就钉分支名 `#main`、让 pnpm 把解析出的 SHA 写进 lockfile（此后 install 信任锁不重解析，等效钉死）。
条件：任何同时涉及"改依赖规格"与"查远端 commit"的脚本。
后果：反例——`git ls-remote github:JiewiW/dsh-cot-anchor refs/heads/main` 返回空，脚本在解析 HEAD 那步直接 abort；表面症状是"远端没这个分支"，实际是命令吃错了 URL 格式。

## 决策表

| 问题 | 判定 | 去向 |
| --- | --- | --- |
| 能否直接在目标 profile 装插件？ | 3080 在 LISTENING | 禁止，新建隔离 profile（PI-R1→PI-R3） |
| 能否直接在目标 profile 装插件？ | 已完全退出且验收通过 | 用户跑一键脚本（PI-R12） |
| 隔离测试要不要复刻坏态？ | 验证升级/加包路径 | 必须复刻 .modules.yaml（PI-R13①） |
| 隔离测试要不要复刻坏态？ | 仅验证全新安装 | 兜底：可免复刻，结论标注仅限全新安装态 |
| 安装撞 postinstall 失败？ | 日志定位到缺陷包 | allowBuilds 置 false（PI-R4） |
| add/remove 报 UNEXPECTED_STORE？ | storeDir 指向不存在路径 | 兜底：备份删除 .modules.yaml 重跑（PI-R13②） |
| 验收从哪层开始？ | 默认顺序 | 兜底：静态→运行时→端到端，上层不过不进下层 |
| 任务是「改 manifest/lockfile 钉版本重装」而非全新装包？ | 未走隔离 profile | **仍命中本技能**（2026-10-26 此面曾整条漏触发）：先过 PI-R19～R21，PI-R1 端口守卫照跑，再回主流程 |

## 自查清单

- [ ] 是否先确认 3080 状态、全程未在运行中的 web profile 上执行安装/升级？〔PI-R1〕
- [ ] 装前是否 npm pack 解包核对了 peerDeps/engines、patch.yml 非破坏、client ModuleLoader 壳、host inject 四点？〔PI-R2〕
- [ ] 隔离 profile 是否复制四件套、cordis.patch.yml 写 `[]`、edit 前先 read？〔PI-R3〕
- [ ] 是否用 npm pack 证实发布包缺陷后、只对已核实职责有替代的包置 allowBuilds=false？〔PI-R4〕
- [ ] cwd 是否为 profile 目录（未用 --dir 站在 <DSH_ROOT>）、PID 落盘并 ≤10s 轮询、退出码 0、产物四项（dependencies / dsh.profile.bundles / `dsh.bundle.patch` 字段指向的文件〔文件名推导，见 PI-R16〕 / .modules.yaml）全部核验？〔PI-R5〕
- [ ] 装后是否跑了 <DSH_ROOT>\DSH-fix-profile-shadowed-deps.ps1 并看到 junction 修复计数？〔PI-R6〕
- [ ] 是否用无 web 子命令形态启动、浏览器使用 stdout 完整 token URL（未重试裸 URL）？〔PI-R7〕
- [ ] combo 多分片是否逐片 node --check 退出 0；host 端点 /bili/origin 是否 200；是否未把 proxy 端点 404 当故障？〔PI-R8〕
- [ ] proxy health 是否 ok；watchdog parentPid 是否指向本次 dsh PID；面板是否非降级态；browser_execute 是否 IIFE、截图 savePath 在 downloadDir？〔PI-R9〕
- [ ] 端到端 stats 是否 sessions≥1 且 upstream/各类 token 计数真实非零？〔PI-R10〕
- [ ] 收尾是否按 Get-NetTCPConnection 的 OwningProcess 精确终止（未按名通配杀）、复核插件端口释放且 3080 存活？〔PI-R11〕
- [ ] 正式装入 web：是否安排在 3080 完全关闭后由用户执行、以 ExecutionPolicy Bypass -File 交付、告知经 DSH.ps1 启动、脚本存 UTF-8 with BOM、用 5.1 powershell.exe 实跑验证（未只凭 pwsh 7 解析）？〔PI-R12〕
- [ ] 坏态复刻与 UNEXPECTED_STORE：验证升级/加包路径时是否复刻真实损坏 .modules.yaml（而非只测全新安装态）；遇 UNEXPECTED_STORE 是否备份删除 .modules.yaml 后重试（未只改 storeDir 单字段）？〔PI-R13〕
- [ ] 每份生成的 .ps1/.mjs/配置是否过了目标解释器校验（5.1 `Parser::ParseFile` + 守卫分支实跑 / `node --check` / 结构化解析），未凭 pwsh 7 或「看着能跑」交付？〔PI-R14〕
- [ ] 脚本内所有文件读写是否显式 UTF-8（无裸 `Get-Content -Raw` / `Set-Content -Encoding UTF8` 碰运气）；BOM 方向是否按消费方选对（用户 .ps1 带、node 消费不带）？〔PI-R15〕
- [ ] patch 文件名、端点、端口、外部位路径是否全部从现场元数据推导或逐个 Test-Path，无 billion-context 范例值写死？〔PI-R16〕
- [ ] 安装成功后是否读出了真实 version 与锁解析 sha 并跟目标比对（而非只凭退出码）；遇 `github:`/`link:` 规格未重解析是否钉规格/删锁条目后重装？〔PI-R17〕
- [ ] 生成脚本是否有自守卫、退出码语义（0/2/3）、失败可诊断、无 `Out-Null` 吞关键输出？〔PI-R18〕
- [ ] 外部工具（pnpm/git/node/dsh.cmd/fix 脚本）是否全部运行时动态定位 + Test-Path + 打印实际路径，无「应该在那」的硬编码路径？`$ErrorActionPreference='Stop'` 下外部调用是否配了 try/catch（不会 CommandNotFoundException 静默终止）？〔PI-R19〕
- [ ] commit hash / 版本号是否运行时解析并校验长度（SHA-1 = 40 位），无「从工具输出复制进脚本」的长字面量？〔PI-R20〕
- [ ] pnpm 规格（`github:owner/repo`）与 git URL（`.git`）是否分成两个变量、各归其主？钉 `#<commit>` 前是否确认 pnpm 版本吃裸 SHA？〔PI-R21〕
- [ ] 兜底核对：逐条比对 PI-R1～PI-R21，任一规则未被检查点覆盖即补查。
