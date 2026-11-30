# 本机 DSH 与官方仓库的差异调研

> 更新：2026-11-29。当前 `main` 分支对应 `@deepseek-ai/dsh@0.2.2-rc.5`；`0.2.0-rc2` 分支保存 rc2 历史配方。

结论：本机 DSH 与官方 `deepseek-ai/deepseek-harness` **不是同一个东西**——官方是源码 monorepo，本机是被深度改造过的 npm 运行时安装。

## 1. 版本与形态

| 维度 | 官方仓库 | 本机 DSH（main） |
|---|---|---|
| 仓库 | `deepseek-ai/deepseek-harness` | `/d/dsh` 不是 git 仓库 |
| 形态 | 完整 pnpm monorepo（packages/apps/python/native/website） | npm 安装式 runtime |
| 根版本 | `0.2.3-alpha.2`（master） | `@deepseek-ai/dsh@0.2.2-rc.5` |
| npm dist-tags | latest/next=`0.2.2-rc.5`，alpha=`0.2.3-alpha.2` | 与 latest/next 一致 |
| 许可 | MIT (c) 2026 DeepSeek | 继承上游 MIT |

## 2. 三类核心差异

### 2.1 内核就地补丁（最本质）

- `agent-loop/lib/index.js` 等内核文件被就地打补丁：熔断/熔断压力、blocked-reason、kind/undef guard、abort-turn、P6 blocked-reason 等。
- **rc5 变化**：上游 0.2.2 已从 `dsh-agent-loop` 移除 soft-cut 机构（无限预算成为上游默认行为），composer 也重写为原生 placeholder，`patch-claim-split-tail-style.ps1` 的旧锚点不再匹配；`DSH.ps1` 自检链中对应项已 retire（脚本保留供旧机器用）。
- **长会话窗口改为插件（2026-11-28）**：原 `DSH-fix-chat-history-window.ps1` 就地改内核常量（首屏 500→60、常驻上限 2MB），但每次 pnpm 升级都会覆盖源码、锚点失配后静默失效，症状是长会话又变慢且难以归因。现由 `dsh-session-window` 插件（`github:JiewiW/dsh-session-window`）在运行时包裹会话事件源实现，升级不破坏。该内核补丁脚本已从仓库移除；**不可再以内核补丁形式重加，两个裁剪器会互相打架**。`DSH.ps1` 改为检测 profile 的 `dsh.profile.bundles` 是否含该插件并给出安装提示（仅提示，不影响启动）。
- 事实源是 `tools/patch-agent-loop.mjs` 等；pnpm 升级会覆盖源码，靠 `DSH.ps1` 自检链在每次启动时重打。
- 另有编码残留隔离、插件 junction / shadowed-deps 修复、session-kit route-guard 兼容等 `DSH-fix-*.ps1`，全部挂在 `DSH.ps1` 自检链。

### 2.2 第三方插件（官方版没有）

- web profile（1.1G，98 个 scoped 包）包含 `@linxin666/dsh-web-all`、`@a9i5k4/dsh-auto-memory`、`dsh-session-kit`、`dsh-connect-workbuddy/trae`、qoder-connect、side-coder、skill-quality-gate 等。
- 自研插件：`dsh-cot-anchor`、`dsh-derive-watcher`、`dsh-doc-review`、`dsh-injection-tune`、`dsh-step-governor`，以及 JiewiW 名下多个 GitHub 插件。
- **2026-11-29 新增**：`dsh-subtodo-trace`（当前 `github:JiewiW/dsh-subtodo-trace#2db332f`，v0.2.0）——步骤轨迹插件，机械记录每步工具事实并在子任务边界打语义标签，零 LLM 调用。本机原以 `link:D:/dsh/...` 装入，配方改以固定 commit 的 GitHub 引用记录以保证另一台机器可复现安装。github fork 插件由 9 个增至 10 个。
- **2026-11-29 升级**：`dsh-subtodo-trace` 由 v0.1.0（`89e4124`）升级到 v0.2.0（`2db332f`），侧栏改为 subtodo 时间线、移除机械摘要兜底；配方 pin 与 lock（importer/packages/snapshots 三处）同步更新，integrity 与 codeload tarball 实测一致。
- **2026-11-29 再升级**：`dsh-subtodo-trace` 由 v0.2.0（`2db332f`）连升到 v0.4.0（`c0b4ed4`；中间 v0.3.0 跨 turn 提醒/归属修复与侧栏增强、v0.3.1 漏发 turn/end 切段修复、v0.4.0 侧栏步骤轨迹倒序显示）；配方 pin 与 lock 三处同步，integrity 由 codeload tarball 实测。
- **2026-11-30 升级**：`dsh-derive-watcher` 由 0.5.0 升到 0.5.1（npm registry 包，`dist.integrity=sha512-PQ2QK/WOxftRPD0+34TNM9gXeSe2lenaibjgBWL0w/OpWhKP4+JzeObCt4qBtzjuKdraI6hn8Xbr+GQFJpWeBw==`）；0.5.1 修复"过滤后四区全空时仍注入纯表头"（fix commit `7f74b1c`，release `4f4af876`）——首次 `subtodo_mark` 的 decision 落在 excludeRecentSteps 窗口内时，按 buildInjectionPayload 的 sections 计数判空，全空则透传、不推进注入水位，警示文本照常投递。配方 package.json pin、lock（importer/packages/snapshots 三处）、`pnpm-workspace.yaml` 的 `minimumReleaseAgeExclude` 白名单同步追加 0.5.1；本机 frozen-lockfile 校验通过（280 条策略，lock 零变化）。
- **2026-11-30 模型配置更新**：`profile/cordis.patch.yml` 模型列表由 6 项扩充到 22 项，新增 hy4flash-free / space-bunny / minimax-m3.1-flash / kimi-k3.1-pro / kimi-k3-1 / kimi-k2.8-preview / step-5-preview / mimo-v2.6-pro / deepseek-v4-pro 等，默认模型由 `hy4flash` 改为 `hy4flash-free`。账号 ID 已还原为 `<ACCOUNT_ID_CN>` 占位符（2 处），归一后与本机配置逐字节一致。
- `billion-context` 为自定义 fork，npm registry 无该版本，必须指向 GitHub。
- 插件包体不入库，只在 profile 清单/锁文件中记录版本。
- **2026-11-29 技能迁移**：新增 `skills/`（29 个技能目录 / 38 文件），bootstrap 第 3 步部署到 `~/.dsh/skills`（只覆盖仓库带来的同名技能，目标机其余技能保留，`-SkipSkills` 可跳过）。技能正文已参数化脱敏（`<HOME>` / `<DSH_ROOT>` / `<GIT_EMAIL>` / `<TARGET_USER>`），不含打包机绝对路径、真实邮箱或账号；`memory/`（记忆、会话转录）不入库。

### 2.3 运行数据（必须排除）

- 会话 `.jsonl`、`.doc-review/`、`.dsh-memory/`、`.~` 配置，以及明文 API key 文件。全部由 `.gitignore` 排除。

## 3. 打包可行性与边界

- **可行**：官方 MIT 许可允许修改和分发，需保留版权声明。
- **必须排除**：node_modules、会话/日志、凭据、账号 ID（已脱敏）。
- **需逐个确认许可**：第三方插件来源不一；本方案只记录清单不分发包体，规避再分发风险。
- **可维护性**：提交"可复现配方"而非运行产物，避免 747M+1.1G 体积和 junction/硬链接的不可移植性。

## 4. 还原方式

见仓库根目录 `bootstrap.ps1`。clone `main` 后一条命令，自动完成依赖安装、profile 部署、插件安装和补丁重打。旧 rc2 配方请 checkout `0.2.0-rc2` 分支。
