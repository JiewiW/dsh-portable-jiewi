# dsh-portable

本机定制 DSH 的可复现配方。**私有仓库**——只提交配置、补丁源和引导脚本，不提交任何依赖包体、会话数据或凭据。

clone 后在另一台 Windows 机器上跑一条命令，即可还原与当前环境一致的 DSH（Windows + PowerShell + Node.js v24.x + pnpm + Git）。

## 快速开始

```powershell
git clone <this-repo> D:\dsh
cd D:\dsh
powershell -ExecutionPolicy Bypass -File .\bootstrap.ps1
```

`bootstrap.ps1` 会自动完成：

1. `pnpm install` 安装 DSH 引擎（`@deepseek-ai/dsh@0.2.0-rc.2` + `node-pty`）；
2. 把 `profile/` 的配置同步到 `~/.dsh/profiles/web`；
3. 在该 profile 内 `pnpm install`，按锁文件安装全部插件；
4. 启动 `DSH.ps1`，其自检链自动重打所有内核/插件补丁——**补丁零手工操作**。

可加参数：`-WebPort 3080`（端口）、`-NodeHome 'D:\Software\nodejs'`（Node 路径）、`-SkipLaunch`（只装不启动）、`-NoBrowser`。

## 这是什么 / 不是什么

- 本机 DSH **不是**官方 `deepseek-ai/deepseek-harness` 的源码检出，而是一个 npm 安装式 runtime，叠加了大量就地补丁和第三方插件。本仓库保存的就是这套"配方 + 补丁"，而不是官方上游源码。
- 与官方版的完整差异见 [docs/diff-report.md](docs/diff-report.md)。
- 第三方插件**不入库包体**，只在 `profile/package.json` 和 `pnpm-lock.yaml` 记录名称与版本。其中 `billion-context` 是无法从公共 npm 获取的自定义 fork，指向 `JiewiW/billion-context` 的固定 commit。
- `tools/` 下另有一些一次性维护/诊断脚本，内含本机绝对路径（如 `D:\dsh\logs`）；它们**不参与** bootstrap 与启动自检链，仅作留档参考，在新机器上无需运行。

## 目录结构

| 路径 | 作用 |
|---|---|
| `package.json` / `pnpm-lock.yaml` | DSH 引擎依赖与版本锁定 |
| `DSH.ps1` | 启动器（已改为从脚本所在目录推导根路径） |
| `DSH-fix-*.ps1` / `DSH-restore-*.ps1` | 启动自检补丁链（内核软切、会话窗口、编码、插件 junction 等） |
| `tools/patch-*.mjs`、`tools/patches/` | 补丁事实源与期望 SHA256 |
| `profile/` | web profile 的清单、patch 与锁文件（部署到 `~/.dsh/profiles/web`） |
| `docs/` | 差异报告与迁移/故障记录 |

## 安全说明

- 会话记录（`.jsonl`）、日志、`.env`、API key、凭据文件均由 `.gitignore` 排除，**不入库**。
- `profile/cordis.patch.yml` 中的账号 ID 已脱敏为占位符，首次在新机器启动后需按实际账号回填。
- 本仓库为私有；即便如此，提交前仍应确认无新增的敏感信息。
