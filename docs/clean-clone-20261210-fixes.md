# 干净 clone 6 项缺陷修复（2026-12-10）

对应问题报告：`docs/clean-clone-20261210.md`（远端 `a6537c9`，基于 v1.3.0 `234b719` 的干净机器验证）。
本报告逐项修复其中 6 项缺陷 + 1 项启动噪声，全部在配方仓库侧落地，无需新机器手工改文件。

---

## Bug 1（阻断安装）根 `pnpm-workspace.yaml` 缺 `packages` 字段

- **修复**：`pnpm-workspace.yaml` 顶部补 `packages: ['.']`。
- **原理**：pnpm 只要在工作目录看到 workspace 文件就要求 `packages` 非空，与锁文件无关；根包本身即 workspace 成员。
- **验证**：`pnpm install --frozen-lockfile --lockfile-only` 通过（723 entries supply-chain policies，EXIT=0）。

## Bug 2（功能缺失）本地插件 `dsh-compaction-settings` 无法 import

- **修复（双保险）**：
  1. 根 `package.json` 直接声明 `"@deepseek-ai/schemastery": "3.19.0"`，`pnpm-lock.yaml` 根 importer 同步该声明；
  2. 新增根 `.npmrc`，`public-hoist-pattern[]=@deepseek-ai/*`，让根 `node_modules` 顶层可见该包；
  3. `dsh-compaction-settings/package.json` 补 `"type": "module"`，消除 `MODULE_TYPELESS_PACKAGE_JSON` 警告。
- **原理**：pnpm 默认 isolated 布局下 schemastery 只被私有提升到 `.pnpm/node_modules`，不在本地插件的祖先解析链上；直接依赖 + 公开提升使其可解析。
- **验证**：锁文件 frozen 预演通过；插件 package.json JSON 合法。原报告实测手工建 junction 后 `did not activate` 从 1→0，证明缺的只是可解析性。

## Bug 3（阻断对话）账号占位符只提示、不阻断

- **修复**：`bootstrap.ps1` 的账号校验改为 fail-fast：检出 `<ACCOUNT_ID_CN>` 时打印每个命中的 `文件:行号` 后 `throw`，未回填直接中止引导。
- **顺带**：差异摘要与账号校验均移除已不存在的 `<ACCOUNT_ID_2>` / `<GIT_BASH_PATH>` 比对（旧版空跑、提示数量对不上）。
- **验证**：`bootstrap.ps1` 经 PS5.1 Parser 解析 errors=0。

## Bug 4（路径错误）chrome-devtools MCP 的 Edge 路径反斜杠全丢

- **修复**：`profile/cordis.patch.yml` 的 `--executablePath` 改为正斜杠 + 整段引号：
  `--executablePath='C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe'`
- **原理**：原值无引号、反斜杠被 YAML/参数层吃成分隔符；Windows 下 Edge/Chrome 接受正斜杠。
- **验证**：`profile/cordis.patch.yml` 经 js-yaml 解析 OK。

## Bug 5（仓库自污）首次启动就改脏 tracked 文件

- **修复 1（BOM）**：仓库内 `DSH.ps1` 直接以 UTF-8 BOM 存储，启动自检不再改写它。
- **修复 2（账本本地化）**：`tools/patch-agent-loop.mjs` 与 `tools/patch-goal-round-driver.mjs` 的哈希账本路径从仓库 `tools/patches/` 改到机器本地 `~/.dsh/storages/patch-ledgers/`；追加逻辑不变（文件不存在则新建）。
- **修复 3（gitignore）**：`.gitignore` 增加 `tools/patches/*.SHA256.json` 与 `*.SHA256.before-after.json`；两个历史账本文件已 `git rm --cached`（工作区副本保留，历史提交不动）。
- **验证**：两个 mjs `node --check` 通过；账本目录在首次打补丁时按需创建。

## Bug 6（参数不一致）`-RegistryMirror` 管不到第 1 步

- **修复**：`bootstrap.ps1` 第 1 步由裸 `pnpm install --frozen-lockfile` 改为 `pnpm install --frozen-lockfile "--registry=$RegistryMirror"`。
- **刻意不加 `--ignore-scripts`**：`node-pty` 的 postinstall 要拷 `conpty.dll` / `OpenConsole.exe`，跳过会缺终端能力；生命周期脚本白名单由根 `pnpm-workspace.yaml` 的 `allowBuilds` 管控。
- **验证**：`bootstrap.ps1` PS5.1 Parser errors=0。

---

## 验证汇总

| 项 | 结果 |
|---|---|
| 根 lockfile frozen 预演 | 通过（723 entries，EXIT=0） |
| `bootstrap.ps1` / `DSH.ps1` PS5.1 语法 | errors=0 |
| `tools/patch-*.mjs` node --check | 通过 |
| `pnpm-workspace.yaml` / `profile/cordis.patch.yml` YAML | 解析 OK |
| 插件 / 根 package.json | JSON 合法 |

> 本次未做新机器端到端干净 clone 复跑；上述为配方仓库内的静态与一致性验证。端到端复现仍可按 `docs/clean-clone-20261210.md` 的复现清单执行。
