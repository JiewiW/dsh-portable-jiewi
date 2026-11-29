---
name: dsh-session-repair-collapse
description: DSH 会话修复/维护后「整体崩坏」的定位与修复 —— 症状为：启动后侧栏一个会话都不显示（或会话「全没了」）、auto-memory「建立记忆中枢」遮罩误弹且点「同意并建立」无反应、启动日志出现 corrupt session log / N entries did not activate / 一串 pending (waiting for service)。覆盖四类根因：① .bak 副本目录毒化 sessions 根（最高发）；② 进程内 writers Map 残留（SessionAlreadyOwnedError）；③ 核心 0.2.0-rc.2 逗号缺陷（pnpm install 后复发）；④ auto-memory client.js transient 补丁被包迁移冲掉。也涵盖会话数据完好性核对法、修复会话的标准动作（产物装回后 .bak 必须移出 sessions 根）、归档纪律（archivedSessionIds 是用户手动整理的视图，清空前必须问）。当用户说「DSH 崩了」「侧栏全空」「记忆中枢遮罩点不动」「修完会话就这样」时使用。
agent_created: true
---

# DSH 会话修复后整体崩坏：定位与修复

## 触发场景

- 用户刚让 DSH「自己修了一个会话」，之后**整个 DSH 都不对了**
- 启动后侧栏**一个会话都没有**（或用户说「会话全没了」）
- auto-memory 弹出「要求建立记忆中枢」的全屏覆盖页，点「同意并建立」**没反应/一直转**
- 启动日志出现：`corrupt session log "...session.v4.jsonl.zstd"` / `dsh: warning: N entries did not activate` / `pending (waiting for service: ...)` 一串 / `failed to import`

## 一眼判定：启动日志关键字组合

| 日志关键字 | 根因 | 去向 |
|---|---|---|
| `corrupt session log "...\.bak\session.v4.jsonl.zstd"` | **A. .bak 副本目录毒化**（备份副本留在 sessions 根里） | 修 A |
| 无 corrupt，但侧栏空 + 插件 pending | B. writers Map 残留 / C. 逗号缺陷 / D. 补丁被冲掉 | 按 B→C→D 顺序查 |
| `did not activate` + 某插件 `failed to import` | 多为 A/B 的**连带伤害**（服务没起来 → 依赖它的插件 import 失败），先修根因再看是否消失 | — |

启动日志：启动器 `<HOME>\Desktop\DSH.ps1`（不在 <DSH_ROOT> 下）；测试实例参数 `-WebPort <port> -PortConflict None -NoBrowser -NoPause -NoSelfCheck`。

## A. .bak 副本目录毒化 sessions 根（最高发，2026-10-23 实测根因）

故障链（逐环验证过）：修复/导出会话时旧版以 `session-xxx.bak/` 留在 `~/.dsh/sessions/<ws>/` → workspace 插件 assertStoredIdentity 扫到副本且文件头声明自己是主会话 → 抛 corrupt → workspaceRegistry 不激活 → 6 个插件连带 pending → 侧栏整个空 → auto-memory workbench resolveAgent 拿不到 sessionController（fail-soft null）→ verify 恒 transient → 遮罩误弹且「同意并建立」空转点不动。**与 writers-Map 残留症状同构，但根凶在磁盘上不在进程里。**

修复（有备份，不删只移）：

```bash
ls ~/.dsh/sessions/*/ | grep -v '^session-\|^--'        # 扫出非标准目录
mv "~/.dsh/sessions/<ws>/session-<id>.bak" "/d/dsh/logs/session-<id>-preRepair-bak-<YYYYMMDD>"   # 移出 sessions 根
# 重启验证
```

**纪律：修复会话的规范动作 = 产物装回主目录后，`.bak` 必须移走。**

## B. 进程内 writers Map 残留（症状同 A）

表现：resume 必撞 `SessionAlreadyOwnedError`；**没有锁文件可删，不是跨进程文件锁**。根因：`dsh-session-persistence-jsonl` 的 `claimWrite` 失败路径漏 release。修法：**只有重启进程能清**（杀实例 → 重开）。

## C. 核心 0.2.0-rc.2 逗号缺陷（换包/重装后复发）

位置：`<DSH_ROOT>/node_modules/.pnpm/@deepseek-ai+dsh-session@0.*/.../lib/index.js`，`append()` 里 `...surfaceMetadataSnapshot` **缺逗号** → 建/恢复会话必抛 TypeError。顶层 `node_modules/@deepseek-ai/dsh-session` 是 symlink 指向 .pnpm，**改 .pnpm 那份即生效**。**任何 pnpm install / 包迁移后必须重打此补丁**（该补丁尚未接入 DSH.ps1 启动自检链，不会自动重打；备份命名 `<file>.bak-before-commafix-<YYYYMMDD>`）。

## D. auto-memory transient 补丁被包迁移冲掉

位置：`~/.dsh/profiles/web/node_modules/@a9i5k4/dsh-auto-memory/lib/client.js` 的 `wbExistsPre`。补丁：`if (v.transient === true) return true`（服务端明说「未加载、会自愈」⇒ 静默撤窗，遮罩少弹一层）。**凌晨 file-migration 重装插件会冲掉它**（2026-10-23 00:34 冲掉过一次）——任何 `pnpm install` / 包迁移后 grep 复查，改完 `node --check` + grep 核对行号。

## 验证（务必用测试实例，别直接动 3080 主实例）

1. 冷门端口起测试实例（**3112**，修完即关；查 LISTENING 再杀，TIME_WAIT 不用管）
2. 启动日志：零 `corrupt`、零 `pending`、零 `did not activate`
3. workbench 探活（只读诊断）：
   ```bash
   curl -s --noproxy '*' -c ck.txt "http://127.0.0.1:3112/?token=<启动日志里的 token>"
   curl -s --noproxy '*' -b ck.txt -X POST -H "Content-Type: application/json" -d '{}' \
     "http://127.0.0.1:3112/api/dsh-auto-memory/workbench"
   # 期望：ready:true, verify:{ok:true, reason:"ok", ...}
   ```
   workbench 状态文件在 `~/.dsh/memory/workbench.json`（不在 auto-memory 目录）
4. 杀实例：netstat 找 LISTENING pid → `taskkill /F /T /PID`；杀完用 `Get-CimInstance Win32_Process` 核对命令行查孤儿 worker（auto-memory 的 semantic-js-worker 等会 detach）

## 会话「消失」时的数据完好性核对（先证明数据没丢再修）

- 对比 `~/.dsh/storages/workspace.json` 的 `tables.workspaces[*].sessionIds` 与磁盘目录名（**目录名分 `session-*`（老）与纯 UUID（新）两种**，都要试）
- 索引与磁盘一致 = 数据完好，问题在视图层（归档/pending），不在数据
- 归档归因：auto-memory 账本 `~/.dsh/auto-memory-archive-ledger.json` vs session-archive 账本 `~/.dsh/dsh-session-archive/archive-ledger.json`，条数与 archivedSessionIds 对不上即不是它写的（**账本为空只能证伪不能指认**）

## 归档纪律（2026-10-23 用户纠正，最高优先）

- **`archivedSessionIds` 是用户手动整理的视图，绝不擅自清空**（要清先问）
- 侧栏「只剩几个会话」≠ 数据丢失，先核对归档数再决定动不动手
- 误清后的恢复：改前必须备份 `workspace.json`（命名 `.bak-before-<change>-<YYYYMMDD>`），从备份精确还原 `archivedSessionIds` 数组

## 备份与补丁纪律

- 改 `node_modules` / profile 内任何文件前先备份 `<file>.bak-before-<change>-<YYYYMMDD>`；同一文件多处改动**串行 Edit**，改完 grep 核对每一处落地
- 改完 JS 先 `node --check` 再重启实例；修好的会话文件装回后 **md5sum 对比**确认一致
