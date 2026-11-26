# 本机 DSH 与官方仓库的差异调研

调研日期：2026-11-26。结论：本机 DSH 与官方 `deepseek-ai/deepseek-harness` **不是同一个东西**——官方是源码 monorepo，本机是被深度改造过的 npm 运行时安装。

## 1. 版本与形态

| 维度 | 官方仓库 | 本机 DSH |
|---|---|---|
| 仓库 | `deepseek-ai/deepseek-harness` | `/d/dsh` 不是 git 仓库 |
| 形态 | 完整 pnpm monorepo（packages/apps/python/native/website） | npm 安装式 runtime |
| 根版本 | `0.2.3-alpha.2`（master） | `@deepseek-ai/dsh@0.2.0-rc.2` |
| npm dist-tags | latest/next=`0.2.2-rc.5`，alpha=`0.2.3-alpha.2` | 落后约 2 个小版本 |
| 许可 | MIT (c) 2026 DeepSeek | 继承上游 MIT |

## 2. 三类核心差异

### 2.1 内核就地补丁（最本质）

- `agent-loop/lib/index.js` 被打了 `DSH-SOFT-CUT-PORT` 与 `p4/p5/p6` 系列补丁：软切无限预算、熔断/熔断压力、blocked-reason、kind/undef guard、abort-turn 等（30+ 个标记块）。
- 事实源是 `tools/patch-agent-loop.mjs`；因 pnpm 升级会覆盖源码，靠 `DSH-fix-kernel-patches.ps1`、`DSH-fix-softcut-unlimited.ps1`、`DSH-fix-silent-blocked.ps1` 在每次启动时重打。
- 另有会话窗口 500→60、编码残留隔离、插件脚本 BOM 规范化、profile junction / shadowed-deps 修复等十余个 `DSH-fix-*.ps1`，全部挂在 `DSH.ps1` 自检链。

### 2.2 第三方插件（官方版没有）

- web profile（1.1G，98 个 scoped 包）包含 `@linxin666/dsh-web-all`、`@a9i5k4/dsh-auto-memory@3.3.15`、`dsh-session-kit@6.1.0`、`dsh-connect-workbuddy/trae`、qoder-connect、side-coder、skill-quality-gate 等。
- 自研插件：`dsh-cot-anchor@0.4.7`、`dsh-derive-watcher@0.4.3`、`dsh-doc-review@0.3.6`、`dsh-injection-tune@0.6.2`、`dsh-step-governor@0.3.0`，以及 JiewiW 名下多个 GitHub 插件。
- `billion-context` 为自定义 fork（分支 `improved/bcdsh-quote-fidelity`，commit `2cf0e92`），npm registry 无该版本，必须指向 GitHub。
- 插件包体不入库，只在 profile 清单/锁文件中记录版本。

### 2.3 运行数据（必须排除）

- 69 个根目录会话 `.jsonl`、`.doc-review/`、`.dsh-memory/`、`.~` 配置，以及 `/d` 下的明文 API key 文件。全部由 `.gitignore` 排除。

## 3. 打包可行性与边界

- **可行**：官方 MIT 许可允许修改和分发，需保留版权声明。
- **必须排除**：node_modules、会话/日志、凭据、账号 ID（已脱敏）。
- **需逐个确认许可**：第三方插件来源不一；本方案只记录清单不分发包体，规避再分发风险。
- **可维护性**：提交"可复现配方"而非运行产物，避免 747M+1.1G 体积和 junction/硬链接的不可移植性。

## 4. 还原方式

见仓库根目录 `bootstrap.ps1`。设计目标：clone 后一条命令，自动完成依赖安装、profile 部署、插件安装和补丁重打，无需任何手工修补。
