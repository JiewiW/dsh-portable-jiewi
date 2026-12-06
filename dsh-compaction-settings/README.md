# dsh-compaction-settings — 压缩调优设置页

[![version](https://img.shields.io/badge/version-1.0.0-blue.svg)](https://github.com/JiewiW/dsh-compaction-settings/releases)
[![license](https://img.shields.io/badge/license-MIT-green.svg)](./LICENSE)

给 DeepSeek Harness (DSH) 的插件：把 `@deepseek-ai/dsh-compaction-basic` 的可调旋钮暴露到设置页，无需改代码即可调压缩阈值。

仓库：<https://github.com/JiewiW/dsh-compaction-settings>

## 解决什么

`dsh-compaction-basic` 的压缩参数（`thresholdRatio`、`headroomTokens`、`retainRatio` 等）是硬编码的 Config 标量，只能在 `cordis.patch.yml` 里改并重启。而它在 web profile 顶层被 `disabled`、实例运行在 `cordis:group` 隔离组内，**不是 `dsh-settings.describe()` 可见的顶层条目**，因此无法直接绑定它的 namespace。

本插件用三层配合解决：

1. **设置页卡片** —— 在设置面板注册「压缩调优」独立页（`settings.section`），读写自有 volatile Config（namespace = `dsh-compaction-settings`）。
2. **host 半边桥接** —— 把设置值同步到 `globalThis.__DSH_COMPACTION_SETTINGS__`，供压缩引擎读取。
3. **schema 补丁** —— 给 `compaction-basic` 的 10 个标量 Config 字段加 `.volatile()`，并把 `constructor` 的 `this.config` 改成 getter：解包自身 volatile 引用后，用上述桥接对象覆盖。

> ⚠️ 第 3 步修改的是 pnpm store 里的 `dsh-compaction-basic/lib/index.js`，**`pnpm install` 或 DSH 升级会整包覆盖、抹掉补丁**。需要用 `patch-index.cjs` 重放（见下）。

## 安装

```bash
dsh plugin --profile web add github:JiewiW/dsh-compaction-settings#v1.0.0
```

或手工在 profile 的 `package.json` 里加：

```json
"dsh-compaction-settings": "github:JiewiW/dsh-compaction-settings#v1.0.0"
```

并把 `dsh-compaction-settings` 加进 `dsh.profile.bundles`。

## schema 补丁（必需）

插件本身只提供设置页与桥接对象；`compaction-basic` 的 Config 还需要被改成 volatile 才能被设置页驱动。用仓库内的 `patch-index.cjs`：

```bash
# 应用（幂等）
node patch-index.cjs apply

# 只读体检
node patch-index.cjs status

# 还原
node patch-index.cjs restore
```

`patch-index.cjs` 是**内容锚点式**的（find 恰好一次 → replace），每块自带 `DSH-PATCH:compaction-volatile-settings` marker，重复执行安全。备份后缀 `.dsh-orig-compactschema`。

> 本文件**不随 npm 包分发**（不在 `files` 字段里），因为它操作的是宿主的 pnpm store，属于部署期维护工具而非插件运行时的一部分。

## 配置

插件自有 Config（设置页可调）：

| 字段 | 说明 |
|---|---|
| `thresholdRatio` | 触发压缩的上下文占比阈值 |
| `headroomTokens` | 预留余量（token） |
| `retainRatio` | 压缩后保留比例 |

完整字段见 `lib/config.js`。

## 平台

纯 JS，无原生绑定，**Windows / macOS / Linux 全平台可用**。

## 许可

MIT
