---
name: dsh-session-log-extract
description: 从 DSH 会话持久化日志实时导出对话原文。当需要获取某次对话的完整原始记录、按对话名/会话名定位某次对话、分析模型输出的思考块与正式输出块分布、复现历史故障、统计 reasoning 与 text 内容、或排查"为什么轨迹拿不到、解压失败、缺块"时使用。触发词：trajectory、轨迹、会话原文、对话记录、session log、解压会话、思考链原始内容、reasoning text 块统计、故障复现、@会话名称、按会话名查找、按对话名定位、不知道 sessionId、session/title、对话名。
---

# DSH 会话日志提取（拿到对话原文）

> TL;DR：DSH 把每次对话完整落盘成一段段 Zstandard 压缩的事件日志，配套脚本可一键解压成明文 JSONL（每行一个事件），拿到未经截断或润色的对话原文，并统计每条助手消息的 reasoning 与 text 块分布。是分析"思考链被当正式输出"、回放故障、统计思考占比的可靠数据源。

配套脚本：同目录 `extract-session-log.mjs`。要求 Node >= 18（需 `node:zlib` 的 `zstdDecompressSync`）。Node<18 时改用系统 `zstd -d` 解压后自行按行解析 JSONL，或先升级 Node。

## 一、什么时候用（触发场景）

| 场景 | 用脚本的什么命令 |
| --- | --- |
| 要某次对话的完整原始原文（含思考链） | `dump <sessionId>` |
| 看最近一次对话原文 | `latest` |
| 统计这次对话里 reasoning 块 vs text 块的数量与占比 | `stats <sessionId>` |
| 先看有哪些历史会话、对应哪个项目目录 | `list` |
| **用户已给出会话名/对话名（如 `@会话名称`、直接报出对话标题），要定位该会话** | **`find <名字关键词>`（首选，按 `session/title` 精准匹配）** |
| 名字残缺、只记得一句原文，或 `find` 0 命中（会话尚无 title 事件） | 第五节 5.1/5.2 兜底流程（`list` + 逐个 `dump` 搜） |
| "会话明明存在却找不到文件" | 见第三节踩坑（编码） |

## 二、快速上手（原理 + 命令）

### 数据从哪来

DSH 每次对话 = 一个 session，落盘路径固定：

```
<sessionRoot>/<projectKey>/<session-id>/session.v4.jsonl.zstd
```

- `sessionRoot` 默认 `~/.dsh/sessions`（可用环境变量 `DSH_SESSION_ROOT` 覆盖）。
- `projectKey`：把 cwd 编码，`/`、`\`、`:` 连续合并成一个 `-`；其余非安全字符按 `~` + 该字符 `charCodeAt` 的 4 位大写十六进制（UTF-16 码元，不足 4 位前补 0）转义，整体两侧包 `--`。例：`<DSH_ROOT>` → `--D-dsh--`。**编码一律以脚本输出为准，禁止手算**：让脚本解析 cwd/sessionId，不要手工拼路径。
- `<session-id>` 目录名有两种形态：`session-<uuid>` 或裸 `<uuid>`，脚本都认。
- 事件文件名当前为 `session.v4.jsonl.zstd`（2026-10-24 实测 286 个会话全为 v4；早期文档写 v3）。**脚本按 `endsWith('.zstd')` 模糊查找，对 v3/v4 均有效**，手工拼路径时须核对实际文件名。

### 命令

```bash
node extract-session-log.mjs list                       # 列出所有项目下最近的会话（项目 key、会话 id、时间、大小）
node extract-session-log.mjs find <名字关键词...> [--in-project]   # 按对话名精准定位：扫全部项目的 session/title；多词 AND；--in-project 限当前 cwd
node extract-session-log.mjs dump <sessionId>           # 解压指定会话为明文 JSONL 到 <sessionId>.jsonl
node extract-session-log.mjs latest [out.jsonl]         # 解压最近修改的会话（默认当前 cwd 对应项目）
node extract-session-log.mjs stats <sessionId>          # 只统计某会话的 reasoning/text 块分布
```

入口选择：已知对话名/会话名 → 先 `find`，**禁止跳过 find 直接 `list` 按大小/时间逐个 `dump` 猜**；已知确切 sessionId → 直接 `dump`/`stats`；浏览 → `list`；取最近 → `latest`；名字残缺/find 0 命中 → 第五节兜底。

### 解读明文 JSONL

每个对象是一行，`type` 字段区分事件类型。取对话原文看这几种：

| type | 含义 | 关键字段 |
| --- | --- | --- |
| `session` | 会话头（id、cwd、createdAt） | 排除 |
| `user/message` | 用户输入 | `.data.message.content[].text` |
| `assistant/message` | 助手输出 | `.data.message.content[]`（块数组） |
| `tool/call`、`tool/result` | 工具调用与结果 | 需要时读，通常排除 |

assistant/message 的 content 是块数组，关键看块的 `type`：`reasoning`（思考链）与 `text`（正式输出）。

> 注意（2026-10-03 实测）：当前模型常在 70% 以上的 assistant/message 上不产出 reasoning 块，思考直接铺进 text。判定"思考链被当正式输出"不能假设 reasoning 必有内容，必须用 `stats` 实测某会话的块分布再下结论。

## 三、踩坑与处理（症状 → 做法）

| 症状 | 原因 | 处理 |
| --- | --- | --- |
| 报 `ENOENT ... --D__dsh--` 一类目录差一个字符 | projectKey 编码手写错（把 `\` 换成 `_`） | 用脚本自带编码，`\` 与 `:` 应合并成单个 `-`，不要手工猜 |
| `dump`/`stats` 找不到会话但 `list` 能看到 | 手工拼了错误目录路径 | 让脚本解析 sessionId（自动处理两种目录名 + 全项目模糊搜），别手拼绝对路径 |
| 解压产物第一行是 `frames=N` 而非 JSON | 某些工具把 stderr 混进 stdout | 本脚本已自动剔除 `frames=` 前缀行；若用别的方式解压记得过滤 |
| 明文末尾报 torn / 帧不完整 | 会话仍在写入，尾部帧没落全 | 正常现象：等会话结束后重跑同一 dump；确需写入中读取时忽略末尾 torn 帧，仅统计完整帧 |
| `stats` 显示 reasoning 全为 0 却大量 text | 不是 bug，是模型不产 reasoning 的真实表现 | 以 `stats` 数字为准，别用"应该有 reasoning"的先验 |
| 用户已给出会话名，却先 `list` 按大小/时间逐个 `dump` 碰运气 | 把"名字已知"误走成 5.1 兜底流程 | 直接 `find <名字关键词>`：全项目扫 `session/title`，命中即得 sessionId |
| `find` 退出码非 0、命中 0 个 | 不是脚本报错：没有标题含该词的会话（名字记错），或该会话尚无 `session/title` 事件 | 换更短/更核心的词重 find；仍 0 命中则走 5.1/5.2 兜底 |

## 四、验证信号（客观通过标准）

| 命令 | 通过信号 |
| --- | --- |
| `list` | 至少列出 1 个会话行，且能看到 `--...--` 项目段 |
| `find <词>` | 首行打印 `扫描 N 个会话…命中 M 个`；命中时给出 `[项目段] sessionId 时间` 与标题（命中标题标 ✔）；命中退出码 0、0 命中退出码 2 |
| `dump <id>` | 退出码 0；输出文件首行是 `{"type":"session",…}`；文件非空 |
| `latest` | 退出码 0；提示解压来源 id；文件首行是 session 头 |
| `stats <id>` | 打印统计，`assistant/message 总数` 非 0 |

## 五、定位会话：名字已知用 find（首选），只记得碎片才兜底

`list` 只显示项目段、sessionId、时间、大小，**不显示对话名**（中文名不存在磁盘文件里，只在 `session/title` 事件里）。

### 5.0 已知会话名 → 直接 find，禁止猜

```bash
node extract-session-log.mjs find 兼容性调研          # 单词
node extract-session-log.mjs find DSH 兼容性          # 多词 AND（消歧重名）
node extract-session-log.mjs find 兼容性调研 --in-project   # 确定在当前工程时收窄（非必需，默认全项目更稳）
```

1. **第一条命令就是 `find`**，不要先 `list`、不要按 ≥1MB/时间挑候选、不要逐个 `dump` 碰运气。
2. `find` 默认扫**全部项目段**（全量扫描秒级完成），避免"名字对但项目段猜错导致漏"。
3. 一个会话的**全部历史标题**都参与匹配（改过名旧名也能命中）；命中的标题标 `✔`。多词为 AND，用于重名消歧。
4. 拿到 sessionId 后再 `dump` / `stats`。
5. 0 命中（退出码 2）不是文件缺失：换更短/更核心的词重试；仍 0 命中说明该会话尚无 `session/title` 事件或名字记错，转 5.1/5.2。

### 5.1 只记得名字碎片、或 find 0 命中（兜底）

1. `list` 圈定项目段（项目 key 通常等于工程路径，如 `<DSH_ROOT>` → `--D-dsh--`）。
2. 逐个 `dump <sessionId>`：按 `list` 输出的大小列，优先 dump ≥1MB 的。
3. 在 dump 出的 `.jsonl` 里搜对话名关键词。对话名以专属事件落盘：`{"type":"session/title","data":{"title":"…", ...}}`，命中即锁定该 sessionId；`session/title-llm-request` 事件也含同一批消息，可作次确认。

### 5.2 只记得一段原文（用户复述的一句/模型输出的一句）

1. `list` 圈定项目段，把目标对话前后 24 小时内的候选会话逐个 `dump`。
2. 搜那**句原文里最有辨识度的 3~5 个字词**（不要搜整个长句——`\n`、转义、被 `spliced` 拆分都可能让整体串不上）。
3. 命中后用所在行的前后事件判断它属于 `user/message`、`assistant/message` 还是 `session/title`。

### 5.3 信噪比注意（避免误判）

- 搜对话名：同一串字可能在多条 `session/*` 或 `agent/inbox/spliced` 里重复出现（重发/重放/插件拼接），**以 `type=="session/title"` 的那条为准**。
- 搜原文：**当前会话**的 jsonl 里常夹着对旧对话的转述/引用，会命中但不代表是来源；怀疑时改用更长/更独特的特征词，或对照该行是否为引用别的会话的 text 块。
- 对话名只存在于 `session/title` 事件里，搜不到就换 `list` + 全项目 dump 扫原文，而不是怀疑文件缺失。

## 六、交付自查清单

- [ ] 1. 入口选择是否按已知信息走：已知会话名 → `find`、已知确切 id → `dump`/`stats`、浏览 → `list`、取最近 → `latest`，而非一律先 `list`？〔二、入口选择〕
- [ ] 2. 用户已给出会话名时，第一条命令是否就是 `find <词>`？`find` 0 命中（退出码 2）时是否先换更短/更核心的词重试、仍不中再转 5.1/5.2，而非怀疑文件缺失？〔五、5.0；三、踩坑〕
- [ ] 3. 只记得名字碎片/一句原文时，是否才按 5.1/5.2 兜底（圈定项目段 → 逐个 `dump` → 搜 `session/title` 或 3~5 个原文特征词；按名优先 dump ≥1MB、按原文取前后 24 小时候选）？〔五、5.1、5.2〕
- [ ] 4. `dump`/`stats` 是否传脚本可解析的 sessionId（自动识别两种目录形态、全项目模糊搜），而非手拼绝对路径？〔二、数据从哪来；三、踩坑〕
- [ ] 5. projectKey 非安全字符是否以脚本 encodeProjectKey 输出为准，未手工计算？〔二、数据从哪来〕
- [ ] 6. 解压后首行是否为 `{"type":"session",…}`？〔四、验证信号〕
- [ ] 7. 是否已剔除 `frames=` 前缀行（脚本自动剔除，自行解压时手动过滤）？〔三、踩坑〕
- [ ] 8. 判定"思考链被当正式输出"时，是否以 `stats` 实测块分布为依据，而非先验假设？〔二、解读明文 JSONL〕
- [ ] 9. 手工搜对话名时，是否以 `type=="session/title"` 那条作为命中准据，避开重放/spliced 噪声命中？〔五、5.3〕
- [ ] 10. 搜原文时是否只取 3~5 个高辨识度字词，并排除对旧对话转述/引用造成的命中？〔五、5.2、5.3〕
- [ ] 11. 尾部 torn 警告是否识别为"会话仍写入中"（等会话结束重跑同一 dump），未调用脚本不存在的 flush 动作？〔三、踩坑〕
- [ ] 12. 运行环境是否满足 Node >= 18；不满足时是否改用系统 `zstd -d` 自行按行解析 JSONL 或先升级 Node？〔文首前置〕
- [ ] 13. 兜底核对：逐条比对第一～五节全部规则点（路径编码、五子命令、find 全项目扫描与多词 AND、两种目录形态、v4 文件名、frames 剔除、torn、title 为准、≥1MB/24 小时候选口径、3~5 特征词、转述排除、Node>=18 前置与降级），任一规则未被检查点覆盖即补查。〔R13〕
