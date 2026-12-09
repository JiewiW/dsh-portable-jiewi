# 本机 profile 与配方仓库统一（2026-12-09）

> 承接 `docs/migration-bugfixes-20261209-applied.md`（v1.1.0）。
> 本次目标是**把 `~/.dsh/profiles/web` 与 `profile/` 收敛到同一套**，不再是单向修复。

## 一、起始判断的修正

原假设「本机配置全面超前于配方」**不成立**。实测是双向分叉：

| 维度 | 本机领先 | 配方领先 |
|---|---|---|
| 插件版本 | billion-context 0.5.0、dsh-injection-tune 0.6.4、dsh-derive-watcher 0.6.0 | session-kit 9.1.0、auto-memory 3.4.8、pi-ai 1.8.0、connect-trae 4.19.11、connect-workbuddy 5.38.6 |
| 运行时配置 | `compaction-acp`（billion-context 定档）、`dsh-compaction-settings`、`mcp-chrome-devtools` insert | — |
| 依赖治理 | — | `.npmrc`（auto-install-peers=false）、`overrides` 块、git tag 钉版 |
| lock 可装性 | codeload tarball 形态（能命中 store 缓存） | git+https 形态（需 git fetch，本机不通） |

结论：**不能简单「把本机抄给配方」或反之**，要按项逐一定向。

## 二、四项决策（用户拍板）

| # | 议题 | 决定 | 理由 |
|---|---|---|---|
| 1 | `dsh-web-all` vs `dsh-client-ui-diagrams` | **两边都用 diagrams** | 本机 12-08 有意瘦身；配方跟随，放弃 23 个 web-all 子包 |
| 2 | `dsh-session-kit` 7.0.0 vs 9.1.0 | **配方降到 7.0.0** | 9.1.0 曾导致记忆停用补丁锚点漂移（Bug 6）；本机稳定优先 |
| 3 | git 依赖 lock 形态 | **配方改 codeload** | 本机 github.com 直连不通，git+https 必然 `ERR_PNPM_GIT_FETCH_FAILED` |
| 4 | 默认模型 | **保留差异** | 机器相关（取决于本机有哪个账号），bootstrap 不覆盖 |

## 三、实际改动

### 3.1 `profile/package.json`

- `dsh-session-kit`：`9.1.0` → `7.0.0`
- 移除 `@linxin666/dsh-web-all@0.4.21`，改为 `@linxin666/dsh-client-ui-diagrams@0.4.21`
- `dsh.profile.bundles` 中同步替换

### 3.2 `profile/pnpm-lock.yaml`

**（a）三个 git 依赖转 codeload 形态**

| 包 | SHA | 说明 |
|---|---|---|
| `billion-context` | `c86cd1660424e70e7080e8e1f783dd453b71a864` | v0.5.0 |
| `dsh-compaction-settings` | `6b4d76140399044cf70c7132d4181b35ce207fed` | v1.0.0 |
| `dsh-injection-tune` | `38f040a5d525d9a557c8b18ebcd1a15bb16944ca` | v0.6.4 |

把 `resolution: {commit, repo, type: git}` 改为
`resolution: {gitHosted: true, integrity: sha512-…, tarball: https://codeload.github.com/…/tar.gz/<sha>}`，
并把 packages 段、snapshots 段、importers 段三处的键名与 version 引用全部同步。

**（b）补全 8 个缺失的 integrity**

原有 8 个 codeload 条目只有 `tarball`、**没有 `integrity`**，导致 pnpm 无法校验、也无法写入 store
（`ERR_PNPM_NO_OFFLINE_TARBALL` / 下载后反复重试）。补齐清单：

```
dsh-doc-review        dsh-naonao           dsh-sampling-sliders   dsh-session-window
dsh-side-coder        dsh-skill-quality-gate  dsh-subtodo-trace    dsh-token-badges
```

**（c）`dsh-session-kit` 9.1.0 → 7.0.0**

- integrity：`sha512-Fj6vzvtlsblyaHb/bfQwBElXb7bowmXljQmF3hUHBNJjNJ3U3FHE5nDsbEWN00lCFmMBztc6MbPpVwSs0ysPHw==`
- 键名两处（packages + snapshots）+ importers 的 specifier/version 一并改

**（d）移除 `@linxin666/dsh-web-all`**

packages 段、snapshots 段、importers 段、`overrides` 顶层映射表四处全部删除。

### 3.3 `profile/pnpm-workspace.yaml`

- `overrides` 块移除 `'@linxin666/dsh-web-all': 0.4.21`
- `minimumReleaseAgeExclude` 移除 `'@linxin666/dsh-web-all@0.3.23 || 0.4.5'`，
  给 `dsh-session-kit` 追加 `|| 7.0.0`
- `allowBuilds` 的 13 条 git 仓库整体授权（`<pkg>@git+https://…`）**全部改为 codeload tarball 形式**：

```yaml
'billion-context@https://codeload.github.com/JiewiW/billion-context/tar.gz/c86cd1660424e70e7080e8e1f783dd453b71a864': true
```

共 11 条（另有 `dsh-sidebar-qa`、`dsh-qoder-connect` 两条陈旧条目已不在依赖清单里，一并移除）。
**必须与 lock 里的形态严格一致**，否则报 `ERR_PNPM_GIT_DEP_PREPARE_NOT_ALLOWED`。

### 3.4 `profile/cordis.patch.yml`

- **删除** 5 个依赖 web-all 子包的段：`web-ui-pet`（`@linxin666/dsh-pet`）、
  `web-ui-task-board`、`web-ui-usage`、`web-ui-skin-center`、`web-ui-session-archive`
- **新增** `compaction-acp`（billion-context 的 T2/T3 定档，含完整实测注释）
- **新增** `dsh-compaction-settings`（`thresholdRatio: 0.8`）
- **新增** `mcp-chrome-devtools` insert 段（`@deepseek-ai/dsh-mcp-client` + Edge 路径）

改后配方 19 个顶层条目，与本机 19 个**结构完全一致**（仅默认模型值不同）。

## 四、关键踩坑记录

### 4.1 codeload 下载被 timeout 截断 → integrity 算错

首次下载 `dsh-side-coder` 时用了 `timeout 90 curl`，实际文件 5781 KiB、速率约 37 KiB/s，
90 秒只下到 4472832 字节就被杀掉。用这个**残缺文件**算出的 integrity 写进 lock，
安装时报：

```
Failed to verify the integrity of .../dsh-side-coder/tar.gz/3c6c2cb4cb01e159c5ffd8b31a955b5fae16485e
  Wanted: sha512-8xuGt3NKuokq/2PFG97CU/0dCe0Q+nwjo9fCzrEY7xz3+/PMBCAEtYMLmlp2FStFBABt4WTQ4i1OmNcXLllwvw==
  Actual: sha512-Dh0SQwTUPkNSoLDqPd1gw/O5qVMGShC2Cjb6UZZ1GizXe21OtkMZXtC6CuCd+/Gb5U+wdteD04RfrFQgZOow==
```

**教训**：给 git 依赖补 integrity 前，必须确认 tarball 已完整下载（对比 pnpm 报的 `Actual` 值，
或交叉比对另一份已知正确的 lock）。本次用「本机 lock 的 integrity」交叉校验，
11 个包中只有 `dsh-side-coder` 一个不一致，其余 10 个完全吻合——这个交叉校验方法有效。

### 4.2 手改 lock 的连锁面比预想大

改一个包的版本要同步 **4 处**：packages 段键名、packages 段 `version:`、snapshots 段键名
（含 peer 后缀）、importers 段的 `specifier:` + `version:`。
漏任何一处报的错都不一样：

- 漏 importers → `ERR_PNPM_OUTDATED_LOCKFILE: specifiers in the lockfile don't match`
- 漏 snapshots 键 → `ERR_PNPM_LOCKFILE_MISSING_DEPENDENCY: Broken lockfile: no entry for '...'`
- 漏 lock 头部 `overrides` → `ERR_PNPM_LOCKFILE_CONFIG_MISMATCH`

**结论**：4 个以上包的版本变更，用 `pnpm install --lockfile-only` 重解析比自己改可靠。
本次最终就是丢掉手改的 lock，从备份重新解析生成的。

### 4.3 npmmirror 缺包导致策略校验误判

用 `--registry=https://registry.npmmirror.com` 时：

```
ERR_PNPM_MINIMUM_RELEASE_AGE_VIOLATION
  dsh-plugin-dev-kb@1.8.6 could not be checked against minimumReleaseAge
  (version not present in registry manifest)
```

`dsh-plugin-dev-kb@1.8.6` 在 npmjs 上有、在 npmmirror 上 404。这不是 lock 的问题，
是镜像同步滞后。**策略校验必须用 `registry.npmjs.org`**，日常下载再用镜像。

### 4.4 `$PSScriptRoot` 在 Node 脚本里的坑（无关但记录）

MSYS 的 `/tmp` 在 Node 里解析成 `D:\tmp`，`fs.readFileSync('/tmp/x')` 会 ENOENT。
Node 脚本里一律用 `C:/Users/Administrator/AppData/Local/Temp/...` 全路径。

## 五、验证结果

### 5.1 配方侧（干净目录安装）

```
✓ Lockfile passes supply-chain policies (281 entries in 8s)
Done in 11.9s using pnpm v12.9.1
node_modules 条目: 126
```

| 包 | 实装版本 |
|---|---|
| dsh-session-kit | 7.0.0 |
| @linxin666/dsh-client-ui-diagrams | 0.4.21 |
| billion-context | 0.5.0 |
| dsh-injection-tune | 0.6.4 |
| @a9i5k4/dsh-auto-memory | 3.4.8 |
| @earendil-works/pi-ai | 1.8.0 |
| dsh-connect-trae | 4.19.11 |
| dsh-connect-workbuddy | 5.38.6 |

`@linxin666/` 下只有 `dsh-client-ui-diagrams`，未误装 web-all ✓

### 5.2 本机 profile（实际目录安装）

```
Done in 1.1s using pnpm v12.9.1
node_modules 条目: 141
```

版本与配方完全一致，另含本机独有的 `@deepseek-ai/dsh-mcp-client@0.2.2-rc.5`。

### 5.3 lock 自洽性

| 检查 | 结果 |
|---|---|
| 配方 lock frozen 校验 | ✓ 281 entries |
| 本机 lock frozen 校验 | ✓ 244 entries |
| 所有 codeload 条目含 integrity | ✓（snapshots 段按规范不写） |
| `cordis.patch.yml` YAML 语法 | ✓ 19 条，两边 id 集合完全一致 |

## 六、遗留项

1. **默认模型差异保留**：本机 `trae/deepseek-v4.1-flash`，配方 `workbuddy/hy4flash-free`。
   这是机器相关配置，`bootstrap.ps1` 不会覆盖已有的 `cordis.patch.yml`。
2. **`dsh-session-kit` 停在 7.0.0**：npm latest 是 9.1.0。`DSH-fix-session-kit-memory.ps1`
   已兼容两版（双版本隔离目录实测各 4 处全打、幂等），将来要升可直接升，但需冷启动验证。
3. **`mcp-chrome-devtools` 段含机器相关路径**（`C:\Program Files (x86)\Microsoft\Edge\...`）。
   非 Windows 或未装 Edge 的机器需删除本段或改路径，段内注释已说明。
4. **`profile/cordis.patch.yml` 仍是模板**，含 `<ACCOUNT_ID_CN>` 等占位符。
   新机器 `bootstrap.ps1` 首次运行时复制；已存在的本机文件不会被覆盖（除 `-ForceProfileConfig`）。
5. **codeload 速率约 30–40 KiB/s**：`dsh-side-coder`（5.8 MB）单包需约 150 秒。
   新机器首次 `pnpm install` 要有耐心，不要按「10 秒没动静就是僵死」判定。

## 七、涉及文件

```
profile/package.json            4 处改动
profile/pnpm-lock.yaml          89 行变动
profile/pnpm-workspace.yaml     35 行变动
profile/cordis.patch.yml        118 行变动
```
