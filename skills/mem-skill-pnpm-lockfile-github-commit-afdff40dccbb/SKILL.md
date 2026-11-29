---
name: "mem-skill-pnpm-lockfile-github-commit-afdff40dccbb"
description: "修复被 pnpm lockfile 钉死的 github: 依赖并钉死到新 commit"
---

# 修复被 pnpm lockfile 钉死的 github: 依赖并钉死到新 commit

> **⚠️ 使用约束（必读）**
>
> 本技能由 **dsh-auto-memory** 从一次真实工作过程**自动沉淀**而来，**不是通用最佳实践**。
>
> 1. **附带程序仅供参考**：本目录下的脚本（如 `.py`）是**当时那次工作用过的程序**，
>    **不是可直接调用的工具**。它们可能依赖当时的路径、环境变量、数据格式或版本。
> 2. **场景根本不同时 → 只做迁移，不要直接运行**：若当前任务与下方「来源」描述的场景
>    **有根本差异**，请把附带的程序**当作思路参考**，按当前场景**重写**，而不是直接执行。
> 3. **跨项目使用须先核对**：本技能的「适用项目」若与当前项目**不一致**，
>    **一律只作参考**，不得直接套用其路径、命令与判据。
> 4. **高风险步骤需人工确认**：涉及删除、发布、付费、外部发送等动作，必须先向用户复述确认。

## 来源

- **适用项目**：`dsh`（`<DSH_ROOT>`）
- **沉淀自**：dsh-auto-memory 技能库（procedure `proc_pre_afdff40dccbb3d2417c1972de51badf2`）
- **风险等级**：`medium`
- **导出时间**：2026-10-25T16:15:08.539Z

> 若你的当前项目**不是** `dsh`，请**只作参考**，不要直接套用下方路径与命令。

## 何时适用

- git 全局已配代理（本机 http://127.0.0.1:10808，GPS-R1）与身份（JiewiW，GPS-R9）；DSH 3080 未运行（PI-R1：运行中 profile 禁止安装）。

## 步骤

1. 确认现象：源码改动被 pnpm install 冲掉，运行副本回退旧版。定位根因：profile package.json 用裸 github:owner/repo 规格，pnpm-lock.yaml 钉死旧 commit，install 按锁解析重装旧版。修复源码后在真源 git 提交（commit message 含问题/方案/验证三段）并 push。用 curl GitHub API /commits?per_page=1 验证远程 HEAD = 本地 HEAD。写一键脚本（UTF-8 with BOM、PS 5.1 兼容、$ErrorActionPreference='Stop'）：3080 占用守卫 exit 2 → 备份 package.json 与 pnpm-lock.yaml（后缀 .bak-before-cotanchor-时间戳）→ package.json 规格改为 github:owner/repo#新commit → lockfile 中旧 commit 全量替换为新 commit（依赖表/解析表/快照表各处，先统计替换处数）→ cwd=profile 目录跑 pnpm install（查 $LASTEXITCODE）→ 跑 junction 修复脚本 → 核验安装产物真实 version 与修复标记（读 node_modules 内 package.json/lib 源码，不只看退出码）。5.1 实跑守卫分支验证（3080 占用时应打印 [ABORT] 且 exit 2），Parser::ParseFile 错误数 = 0。交付给用户：完全退出 DSH 后 powershell -ExecutionPolicy Bypass -File 运行，用 DSH.ps1 重启验证。

## 检查点

- [ ] push 后 curl api.github.com/repos/{owner}/{repo}/commits?per_page=1 的 sha 等于 git rev-parse HEAD；一键脚本 5.1 实跑守卫分支时打印预期 [ABORT] 并 exit 2；脚本带 UTF-8 BOM（首 3 字节 EF BB BF）。

## 成功判据

- pnpm install 后 node_modules\<pkg>\package.json version 与目标一致且 lib 含修复标记；lockfile 全部旧 commit 已替换为新 commit；远程 GitHub HEAD 与本地一致。

## 回滚

- 恢复 package.json 规格为 github:JiewiW/dsh-cot-anchor 并删除 #commit 后缀；lockfile 还原备份 .bak-before-cotanchor-* 副本。


<!-- mem-skill-export-pre-v1 -->
