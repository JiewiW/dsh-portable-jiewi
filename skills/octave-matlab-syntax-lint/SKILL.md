---
name: octave-matlab-syntax-lint
description: 用本机 Octave 对 .m 文件做纯语法（parse）检查。触发场景：写完/改完 .m 文件后要确认语法合法；报 "syntax error" / "parse error" / "未闭合 end" / "括号不匹配" / "字符串未终止" 需要定位行号；runmat check 与人工判断对某段代码是否合法语法有分歧需要第三方 parse 仲裁。不用于运行时错误、维度/类型检查，不替代 MATLAB Code Analyzer。修复或改动 matlab-lint/Octave CLI 管道（matlab-lint.cmd、octave_lint.m、Octave 路径）后，按本技能做批量 parse 回归与负向样例验收。
---

# Octave MATLAB 语法检查

> TL;DR：跑 `matlab-lint <file.m>`。退出码 0 = 语法能 parse；退出码 1 = stderr 出 `PARSE_ERROR: syntax error near line N`，按行号修。它只抓语法结构错误，运行时错误（未定义变量、维度不匹配）一律报 OK——那些归 runmat check 管。

## 1. 调用方式

```
matlab-lint <file.m>
```

| 退出码 | stdout | stderr | 含义 |
| --- | --- | --- | --- |
| 0 | `OK: <file>` | 空 | 文件语法可 parse（函数/脚本文件均不执行代码） |
| 1 | 空 | `PARSE_ERROR: syntax error near line N, column C in file <path>` | 语法错误，按 N 行修 |
| 2 | 空 | `usage: ...` 或 `file not found: ...` | 参数错或文件不存在 |

真实样例（本机实测）：

```
$ matlab-lint src/control.m
OK: src/control.m
$ echo $?
0

$ matlab-lint src/broken.m
PARSE_ERROR: syntax error near line 7, column 0 in file /.../broken.m
$ echo $?
1
```

命令位置：`%USERPROFILE%\.local\matlab-lint.cmd`（部署后加入用户 PATH；新开会话才可直接调用）。**当前本机未部署**（matlab-lint.cmd 与 Octave 均已不在），使用前先按 §5 依赖节重建管道。

## 2. 它实际抓什么、不抓什么

| 错误类型 | 是否报 | 由谁负责 |
| --- | --- | --- |
| 缺 `end`（function/for/if 未闭合） | ✅ PARSE_ERROR | 本工具 |
| 括号/方括号不配对 | ✅ PARSE_ERROR | 本工具 |
| 字符串未闭合（单引号漏 `'`） | ✅ PARSE_ERROR | 本工具 |
| 全角标点（`（）；，`混入代码） | ✅ PARSE_ERROR | 本工具 |
| 非法 token 序列（`a = 1 2 3`） | ✅ PARSE_ERROR | 本工具 |
| 变量名拼错、调用不存在的函数 | ❌ 报 OK | 运行时 |
| 维度不匹配（`[1 2 3] + [1 2]`） | ❌ 报 OK | 运行时静态检查（若部署 runmat） |
| 未使用变量、`==` 比较浮点 | ❌ 报 OK | MATLAB Code Analyzer（本机无） |
| `arguments` 块（R2019b+ 参数验证） | ⚠️ 可能 warning | 见 §4 误报处理 |
| `classdef` 新特性、`tiledlayout` | ⚠️ 可能 warning | 见 §4 误报处理 |

## 3. 标准工作流

写完或改完一个 `.m` 文件后，按顺序跑两个检查，两者互补：

1. **`matlab-lint <file>`**——先过语法关。退出码 1 就按 `PARSE_ERROR` 里的行号修，不要往下走。
2. **静态分析/维度检查**——若本机部署了 runmat，再跑 `runmat check --json <file>`（仅单文件核查，禁止全工程批量，纪律见每轮注入的 RunMat 规则）。
3. 两个都过 → 语法层与静态层可信；runmat check 报错而 matlab-lint 没报 → 大概率是维度/类型问题，不是语法问题。

两个工具对同一段代码结论不一致时：
- matlab-lint 报 OK 且 runmat check 报"语法错误" → 信 matlab-lint，runmat 的 parser 对 MATLAB 新语法不认，属于 runmat 误报。
- matlab-lint 报 PARSE_ERROR → 一定是真语法错，先修，再跑 runmat。

## 4. 已知误报与处理

Octave 11.3 的 parser 对以下 MATLAB 现代语法不认识，会打 warning（stderr 有输出）：

- `arguments (Repeating) ... end` 参数验证块
- `classdef (Sealed)` 类属性
- 双引号字符串 `"..."`（一般兼容，少数边缘情况 warning）

处理规则（可观测判据：stderr 出现 warning 但退出码为 0；同一条 warning 只走一个分支）：
- warning 命中上方已知语法白名单（arguments/classdef 属性/双引号）→ 一律忽略且不写入报告，这是 Octave 兼容缺口，不是用户代码问题。
- warning 不在白名单 → 提示用户该语法需 MATLAB 本机验证，不要让用户改代码迁就 Octave。

## 5. 边界（禁止臆测）

- 本工具**不执行代码**：函数文件（以 `function`/`classdef` 开头）直接 `source`（Octave 只定义不执行函数体），脚本文件同样只 parse 不调用；因此 `.m` 里的 `delete`、`system`、`fopen('w')` 等副作用不会被触发。
- 本工具**不检查 `.mlx`**（Live Script）。
- 本工具没有 MATLAB 许可证，不做 Code Analyzer 级别的警告（未使用变量、浮点 `==`、变量遮蔽内置函数等）。这些需要 MATLAB 本机。
- 文件名建议与函数名一致（MATLAB 推荐、Octave 强制）；不一致 Octave 会 warning 但不影响 parse 结论。
- 依赖：GNU Octave（原经 winget 安装 11.3.0）。**本机当前未安装**：需要时 `winget install GNU.Octave` 后重建 `matlab-lint.cmd` 管道；Octave 路径变动时修 `matlab-lint.cmd` 里的 `OCTAVE` 变量。
- 实现说明（排查误报时看）：`matlab-lint.cmd` 必须用 **CRLF 行尾**（Windows 批处理要求，纯 LF 会导致 `'M' is not recognized` 这类乱解析）；底层 `octave_lint.m` 读取文件用 **uint8 原样保留字节**（不能用 `char(fread(...))` 转码，否则 UTF-8 中文注释触发 range error 破坏内容）；判定函数/脚本前先跳过注释行与空行（函数文件首行常是 `%####` 分隔注释）。
- 改动管道后的双向回归（修 `matlab-lint.cmd`、`octave_lint.m` 或 Octave 路径后必做）：对一批已知合法的 `.m`（函数文件与脚本文件都要覆盖）批量 parse，断言全部 exit 0、stdout 仅 `OK: <file>` 且 stderr 无 `runtime check skipped`、dir/`'M'` 等噪音；再加含真语法错的负向样例（如双引号字符串未闭合）确认 exit 1 且报出 `PARSE_ERROR: syntax error near line N` 行号。只验合法文件会漏掉"管道修好了却把语法错吞成 OK"的回归。

## 6. 交付前自查

- [ ] 1. 传的是 `.m` 文件路径，不是目录？
- [ ] 2. 退出码 0 是否被正确理解为"语法能 parse"，而不是"代码没问题"？
- [ ] 3. runmat check 与 matlab-lint 结论冲突时，是否按 §3 的判据处理（语法错信 matlab-lint，维度错信 runmat）？
- [ ] 4. Octave warning 是否被区分于 PARSE_ERROR，没有被当成错误报告给用户？
- [ ] 5. 本工具报 OK 的情况下，是否没有向用户承诺"代码没有任何问题"？
- [ ] 6. 若本次改动过 matlab-lint/Octave 管道，是否已做双向回归（一批合法 .m 全部 exit 0 + 真语法错负向样例 exit 1 且报行号）？〔§5 管道回归条〕
- [ ] 7. 兜底核对：逐条比对本技能全部规则（含 §3 仲裁、§5 边界与管道回归），任一规则未被以上检查点覆盖即补查。
