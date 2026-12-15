#!/usr/bin/env node
// patch-softcut-port-022.mjs —— 面向 DSH 0.2.2-rc.5 内核的「生成中途软切」移植器。
//
// 背景：上游自 0.1.5-rc.3 起移除宿主钩子 agent/soft-cut 及其流内中断机构；
// 0.2.2-rc.5 的 dsh-agent-loop/lib/index.js 完全没有 soft-cut 代码。
// dsh-cot-anchor 的「打转打断」（伪工具调用 / 重复 / 语义空转 / 转折句 / 数字流）
// 依赖该钩子，缺此补丁时全部静默失效（插件启动日志会提示「当前内核没有掐断能力」）。
//
// 本脚本把从已验证的 0.2.2 内核反推、并经 node --check 校验的 3 个软切 hunk
// 幂等应用到 pristine 0.2.2-rc.5 内核；只补「流内询问 + 只中止本次上游请求 +
// 前缀正常落盘 + contexts 进 next-step」，不碰 turn 主 signal，不重复实现
// P4/P5 预算抑制（那些在 0.2.2 由上游本身满足）、也不碰其它内核补丁。
//
// 幂等：已应用时直接跳过（检测 \/* @local-patch softcut-port-022 *\/ 与 region 标记）。
// 锚点式：每个 hunk 的 find 必须恰好匹配 1 次，否则整批拒绝、零写入。
// 写后：node --check 语法校验，失败自动回滚备份。
//
// Usage:
//   node tools/patch-softcut-port-022.mjs check  [--target <lib/index.js>]
//   node tools/patch-softcut-port-022.mjs apply  [--target <lib/index.js>] [--yes]
//   node tools/patch-softcut-port-022.mjs revert [--target <lib/index.js>]
// Exit: 0 成功/已应用/已回滚；1 未应用或版本不符（check 未应用时）；2 锚点漂移/写后校验失败；3 未找到内核；64 用法错误。
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { copyFileSync, existsSync, readFileSync, readdirSync, realpathSync, statSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import os from 'node:os';
import { fileURLToPath } from 'node:url';

const VERSION = '0.2.2-rc.5';
// 0.3.x（含 rc）与 0.2.2-rc.5 的 chunk 循环/结算结构同构，三个锚点均可直接命中；
// 允许列表只在锚点全量预检通过后才会写盘，命中不了仍然是零写入报错。
const SUPPORTED = /^0\.(?:2\.2-rc\.5|3\.\d+(?:-[a-z0-9.]+)?)$/;
const MARK = '/* @local-patch softcut-port-022 */';
const REGION = '//#region DSH-SOFT-CUT-PORT';
const BACKUP_SUFFIX = '.bak-pre-softcut-022';

const HUNKS = [
  { name: "A-constants", before: "default: return assertNever(cause);", after: "var ReactLoopAgent = class {", find: "default: return assertNever(cause);\n\t}\n}\n/** Drives one session through turn and step boundaries. */\nvar ReactLoopAgent = class {", replace: "default: return assertNever(cause);\n\t}\n}\n/* @local-patch softcut-port-022 */\n//#region DSH-SOFT-CUT-PORT（0.2.2 轻量移植）\n// 上游 0.2.2 已移除 soft-cut：不再派发 agent/soft-cut，也没有 phase.abortTurn。\n// 这里只补回「流内询问 + 只中止本次上游请求」；turn 主 signal 保持不动，\n// 命中后前缀正常落盘、contexts 进 next-step，由 turn 循环续开下一次请求。\nconst SOFT_CUT_CHECK_INTERVAL_CHARS = 32;\nconst SOFT_CUT_TAIL_CHARS = 240;\nfunction softCutBudgetKey(cutClass) {\n\tif (cutClass === \"confirmed-repeat\") return \"confirmedRepeat\";\n\tif (cutClass === \"pseudoTool\") return \"pseudoTool\";\n\treturn \"heuristic\";\n}\n//#endregion DSH-SOFT-CUT-PORT\n/* @local-patch-end */\n/** Drives one session through turn and step boundaries. */\nvar ReactLoopAgent = class {" },
  { name: "B-init", before: "firstAttempt = false;", after: "const live = new AssistantStreamAttempt(this.session.id", find: "firstAttempt = false;\n\t\t\tconst request = this.buildRequest(config, preparedCall, assembly.tools, {\n\t\t\t\tturn,\n\t\t\t\tstep\n\t\t\t}, startsRequestSeries, signal);\n\t\t\tconst live = new AssistantStreamAttempt(this.session.id", replace: "firstAttempt = false;\n\t\t\t/* @local-patch softcut-port-022 */\n\t\t\tconst softCutAbort = new AbortController();\n\t\t\tconst requestSignal = AbortSignal.any([signal, softCutAbort.signal]);\n\t\t\tlet softCutDecision = null;\n\t\t\tlet softCutVisibleText = \"\";\n\t\t\tlet softCutCharsSinceCheck = 0;\n\t\t\t/* @local-patch-end */\n\t\t\tconst request = this.buildRequest(config, preparedCall, assembly.tools, {\n\t\t\t\tturn,\n\t\t\t\tstep\n\t\t\t}, startsRequestSeries, requestSignal);\n\t\t\tconst live = new AssistantStreamAttempt(this.session.id" },
  { name: "C-loop-catch-boundary", before: "for await (const chunk of stream) {", after: "const finish = live.finish;", find: "for await (const chunk of stream) {\n\t\t\t\t\tsignal.throwIfAborted();\n\t\t\t\t\tlive.push(chunk);\n\t\t\t\t}\n\t\t\t\tsignal.throwIfAborted();\n\t\t\t} catch (error) {\n\t\t\t\tif (!started) throw error;\n\t\t\t\ttry {\n\t\t\t\t\tif (signal.aborted) {\n\t\t\t\t\t\tconst content = live.interruptedBlocks();\n\t\t\t\t\t\tif (content.length > 0) live.settle(\"assistant/message\", () => this.session.append(\"assistant/message\", {\n\t\t\t\t\t\t\tturn,\n\t\t\t\t\t\t\tstep,\n\t\t\t\t\t\t\tmessage: createAssistantMessage({\n\t\t\t\t\t\t\t\tcontent,\n\t\t\t\t\t\t\t\tsource: {\n\t\t\t\t\t\t\t\t\tprovider: request.provider,\n\t\t\t\t\t\t\t\t\tmodel: request.model,\n\t\t\t\t\t\t\t\t\t...live.replayState === void 0 ? {} : { replayState: live.replayState }\n\t\t\t\t\t\t\t\t}\n\t\t\t\t\t\t\t}),\n\t\t\t\t\t\t\tinterrupted: true,\n\t\t\t\t\t\t\t...live.usage === void 0 ? {} : { usage: live.usage },\n\t\t\t\t\t\t\tstream: live.stream\n\t\t\t\t\t\t}, { surfaceOp: \"append\" }).seq);\n\t\t\t\t\t\telse live.settle(\"assistant/attempt\", () => this.session.append(\"assistant/attempt\", {\n\t\t\t\t\t\t\tturn,\n\t\t\t\t\t\t\tstep,\n\t\t\t\t\t\t\tstream: live.stream\n\t\t\t\t\t\t}).seq);\n\t\t\t\t\t} else live.settle(\"assistant/attempt\", () => this.session.append(\"assistant/attempt\", {\n\t\t\t\t\t\tturn,\n\t\t\t\t\t\tstep,\n\t\t\t\t\t\tstream: live.stream\n\t\t\t\t\t}).seq);\n\t\t\t\t} catch (settlementError) {\n\t\t\t\t\tthrow new AggregateError([error, settlementError], \"Assistant stream failed and its durable settlement was rejected\", { cause: error });\n\t\t\t\t}\n\t\t\t\tthrow error;\n\t\t\t}\n\t\t\ttry {\n\t\t\t\tconst finish = live.finish;", replace: "for await (const chunk of stream) {\n\t\t\t\t\tsignal.throwIfAborted();\n\t\t\t\t\tlive.push(chunk);\n\t\t\t\t\t/* @local-patch softcut-port-022 */\n\t\t\t\t\tif (chunk.type !== \"text-delta\" && chunk.type !== \"reasoning-delta\") continue;\n\t\t\t\t\tsoftCutVisibleText += chunk.text;\n\t\t\t\t\tsoftCutCharsSinceCheck += chunk.text.length;\n\t\t\t\t\tif (softCutCharsSinceCheck < SOFT_CUT_CHECK_INTERVAL_CHARS) continue;\n\t\t\t\t\tsoftCutCharsSinceCheck = 0;\n\t\t\t\t\tlet cutDecision = null;\n\t\t\t\t\ttry {\n\t\t\t\t\t\tcutDecision = await this.dispatch.waterfall(\"agent/soft-cut\", {\n\t\t\t\t\t\t\tsessionId: this.session.id,\n\t\t\t\t\t\t\tturn,\n\t\t\t\t\t\t\tstep,\n\t\t\t\t\t\t\tvisibleLength: softCutVisibleText.length,\n\t\t\t\t\t\t\ttail: softCutVisibleText.slice(-SOFT_CUT_TAIL_CHARS),\n\t\t\t\t\t\t\tfullVisibleText: softCutVisibleText,\n\t\t\t\t\t\t\tsignal: requestSignal\n\t\t\t\t\t\t}, () => Promise.resolve(null));\n\t\t\t\t\t} catch {\n\t\t\t\t\t\t// 软切只是可选优化：监听器抛错（正则写坏、决策畸形）不能影响主生成流。\n\t\t\t\t\t\tcutDecision = null;\n\t\t\t\t\t}\n\t\t\t\t\tif (cutDecision?.kind !== \"cut\" || !Array.isArray(cutDecision.contexts) || cutDecision.contexts.length === 0) continue;\n\t\t\t\t\tsoftCutDecision = cutDecision;\n\t\t\t\t\ttry {\n\t\t\t\t\t\tconst budgetState = this.phase.softCutBudget ?? (this.phase.softCutBudget = { heuristic: 0, confirmedRepeat: 0, pseudoTool: 0, total: 0 });\n\t\t\t\t\t\tconst budgetKey = softCutBudgetKey(cutDecision.cutClass);\n\t\t\t\t\t\tbudgetState[budgetKey] += 1;\n\t\t\t\t\t\tbudgetState.total += 1;\n\t\t\t\t\t\tconst takenEvent = this.session.append(\"agent/soft-cut-taken\", {\n\t\t\t\t\t\t\tturn,\n\t\t\t\t\t\t\tstep,\n\t\t\t\t\t\t\tcutClass: cutDecision.cutClass ?? \"heuristic\",\n\t\t\t\t\t\t\tbudgetKey,\n\t\t\t\t\t\t\tbudgetState: { ...budgetState }\n\t\t\t\t\t\t}, { ignorable: true });\n\t\t\t\t\t\tthis.dispatch.emit(\"agent/soft-cut-taken\", {\n\t\t\t\t\t\t\tturn,\n\t\t\t\t\t\t\tstep,\n\t\t\t\t\t\t\tcutClass: cutDecision.cutClass ?? \"heuristic\",\n\t\t\t\t\t\t\tbudgetKey,\n\t\t\t\t\t\t\tbudgetState: { ...budgetState },\n\t\t\t\t\t\t\tevidenceSeq: takenEvent.seq\n\t\t\t\t\t\t});\n\t\t\t\t\t} catch {\n\t\t\t\t\t}\n\t\t\t\t\tsoftCutAbort.abort();\n\t\t\t\t\tbreak;\n\t\t\t\t\t/* @local-patch-end */\n\t\t\t\t}\n\t\t\t\tif (!softCutDecision) signal.throwIfAborted();\n\t\t\t} catch (error) {\n\t\t\t\tif (!started) throw error;\n\t\t\t\t/* @local-patch softcut-port-022 */\n\t\t\t\tif (softCutDecision) {\n\t\t\t\t\t// expected: 本次请求是被我们自己的软切控制器中止的，下面按边界逻辑正常结算。\n\t\t\t\t} else {\n\t\t\t\t/* @local-patch-end */\n\t\t\t\ttry {\n\t\t\t\t\tif (signal.aborted) {\n\t\t\t\t\t\tconst content = live.interruptedBlocks();\n\t\t\t\t\t\tif (content.length > 0) live.settle(\"assistant/message\", () => this.session.append(\"assistant/message\", {\n\t\t\t\t\t\t\tturn,\n\t\t\t\t\t\t\tstep,\n\t\t\t\t\t\t\tmessage: createAssistantMessage({\n\t\t\t\t\t\t\t\tcontent,\n\t\t\t\t\t\t\t\tsource: {\n\t\t\t\t\t\t\t\t\tprovider: request.provider,\n\t\t\t\t\t\t\t\t\tmodel: request.model,\n\t\t\t\t\t\t\t\t\t...live.replayState === void 0 ? {} : { replayState: live.replayState }\n\t\t\t\t\t\t\t\t}\n\t\t\t\t\t\t\t}),\n\t\t\t\t\t\t\tinterrupted: true,\n\t\t\t\t\t\t\t...live.usage === void 0 ? {} : { usage: live.usage },\n\t\t\t\t\t\t\tstream: live.stream\n\t\t\t\t\t\t}, { surfaceOp: \"append\" }).seq);\n\t\t\t\t\t\telse live.settle(\"assistant/attempt\", () => this.session.append(\"assistant/attempt\", {\n\t\t\t\t\t\t\tturn,\n\t\t\t\t\t\t\tstep,\n\t\t\t\t\t\t\tstream: live.stream\n\t\t\t\t\t\t}).seq);\n\t\t\t\t\t} else live.settle(\"assistant/attempt\", () => this.session.append(\"assistant/attempt\", {\n\t\t\t\t\t\tturn,\n\t\t\t\t\t\tstep,\n\t\t\t\t\t\tstream: live.stream\n\t\t\t\t\t}).seq);\n\t\t\t\t} catch (settlementError) {\n\t\t\t\t\tthrow new AggregateError([error, settlementError], \"Assistant stream failed and its durable settlement was rejected\", { cause: error });\n\t\t\t\t}\n\t\t\t\tthrow error;\n\t\t\t\t/* @local-patch softcut-port-022 */\n\t\t\t\t}\n\t\t\t\t/* @local-patch-end */\n\t\t\t}\n\t\t\ttry {\n\t\t\t\t/* @local-patch softcut-port-022 */\n\t\t\t\t// 软切边界：已生成前缀作为「正常」assistant 消息落盘（不是 interrupted），\n\t\t\t\t// 按 trimTo 裁掉重复尾巴，把 contexts 排进 next-step，再由 turn 循环续开请求。\n\t\t\t\tif (softCutDecision) {\n\t\t\t\t\tconst cutBlocks = live.interruptedBlocks();\n\t\t\t\t\tif (cutBlocks.length === 0) {\n\t\t\t\t\t\tlive.settle(\"assistant/attempt\", () => this.session.append(\"assistant/attempt\", {\n\t\t\t\t\t\t\tturn,\n\t\t\t\t\t\t\tstep,\n\t\t\t\t\t\t\tstream: live.stream\n\t\t\t\t\t\t}).seq);\n\t\t\t\t\t\tthrow new Error(\"agent/soft-cut returned a cut decision but the stream had no visible content\");\n\t\t\t\t\t}\n\t\t\t\t\tconst trimTo = Number.isInteger(softCutDecision.trimTo) && softCutDecision.trimTo > 0 ? softCutDecision.trimTo : null;\n\t\t\t\t\tlet keptBlocks = cutBlocks;\n\t\t\t\t\tif (trimTo !== null) {\n\t\t\t\t\t\tkeptBlocks = [];\n\t\t\t\t\t\tlet used = 0;\n\t\t\t\t\t\tfor (const block of cutBlocks) {\n\t\t\t\t\t\t\tif (used >= trimTo) break;\n\t\t\t\t\t\t\tconst text = typeof block.text === \"string\" ? block.text : \"\";\n\t\t\t\t\t\t\tconst room = trimTo - used;\n\t\t\t\t\t\t\tif (text.length <= room) {\n\t\t\t\t\t\t\t\tkeptBlocks.push(block);\n\t\t\t\t\t\t\t\tused += text.length;\n\t\t\t\t\t\t\t} else {\n\t\t\t\t\t\t\t\tkeptBlocks.push({ ...block, text: text.slice(0, room) });\n\t\t\t\t\t\t\t\tused = trimTo;\n\t\t\t\t\t\t\t\tbreak;\n\t\t\t\t\t\t\t}\n\t\t\t\t\t\t}\n\t\t\t\t\t\tif (keptBlocks.length === 0) keptBlocks = cutBlocks;\n\t\t\t\t\t}\n\t\t\t\t\tconst cutMessage = createAssistantMessage({\n\t\t\t\t\t\tcontent: keptBlocks,\n\t\t\t\t\t\tsource: {\n\t\t\t\t\t\t\tprovider: request.provider,\n\t\t\t\t\t\t\tmodel: request.model,\n\t\t\t\t\t\t\t...live.replayState === void 0 ? {} : { replayState: live.replayState }\n\t\t\t\t\t\t}\n\t\t\t\t\t});\n\t\t\t\t\tlive.settle(\"assistant/message\", () => this.session.append(\"assistant/message\", {\n\t\t\t\t\t\tturn,\n\t\t\t\t\t\tstep,\n\t\t\t\t\t\tmessage: cutMessage,\n\t\t\t\t\t\t...live.usage === void 0 ? {} : { usage: live.usage },\n\t\t\t\t\t\tstream: live.stream\n\t\t\t\t\t}, { surfaceOp: \"append\" }).seq);\n\t\t\t\t\tthis.inbox.splice(\"next-step\", this.inbox.nextStep.length, 0, softCutDecision.contexts);\n\t\t\t\t\treturn null;\n\t\t\t\t}\n\t\t\t\t/* @local-patch-end */\n\t\t\t\tconst finish = live.finish;" }
];

const count = (s, sub) => { let n = 0, i = 0; while ((i = s.indexOf(sub, i)) >= 0) { n++; i += sub.length; } return n; };
const sha = (s) => createHash('sha256').update(s).digest('hex');
const log = (...a) => console.error(...a);
const die = (code, msg) => { if (msg) log(msg); process.exit(code); };

function resolveTarget(explicit) {
  if (explicit) {
    let p = resolve(explicit);
    if (existsSync(p) && statSync(p).isDirectory()) p = join(p, 'lib', 'index.js');
    if (!existsSync(p)) die(3, '[softcut-022] 未找到目标文件: ' + p);
    return p;
  }
  if (process.env.SOFTCUT_TARGET) {
    let p = resolve(process.env.SOFTCUT_TARGET);
    if (existsSync(p) && statSync(p).isDirectory()) p = join(p, 'lib', 'index.js');
    if (!existsSync(p)) die(3, '[softcut-022] SOFTCUT_TARGET 不存在: ' + p);
    return p;
  }
  // 自动定位：dsh-agent-loop/lib/index.js（pnpm 内容寻址目录每次升级都变，运行时重解析）
  // 直接命中：hoisted 安装（npm/hoisted pnpm）下顶层 node_modules 就是宿主实际加载的那份
  const hoisted = join(process.cwd(), 'node_modules', '@deepseek-ai', 'dsh-agent-loop', 'lib', 'index.js');
  if (existsSync(hoisted)) return hoisted;
  // 嵌套安装（0.3.x 采用：全部官方包在 node_modules\@deepseek-ai\dsh\node_modules\ 下，
  // 且 .pnpm 目录可能为空）：在 node_modules 内做有界递归查找 dsh-agent-loop。
  {
    const base = join(process.cwd(), 'node_modules');
    const walkNested = (d, depth) => {
      if (depth > 8) return null;
      let ents;
      try { ents = readdirSync(d, { withFileTypes: true }); } catch { return null; }
      for (const e of ents) {
        if (!e.isDirectory() || e.name === '.pnpm') continue;
        const full = join(d, e.name);
        if (e.name === 'dsh-agent-loop') {
          const cand = join(full, 'lib', 'index.js');
          if (existsSync(cand)) return cand;
        }
        const hit = walkNested(full, depth + 1);
        if (hit) return hit;
      }
      return null;
    };
    const found = existsSync(base) ? walkNested(base, 0) : null;
    if (found) return found;
  }
  const roots = [
    join(process.cwd(), 'node_modules', '.pnpm'),
    join(os.homedir(), '.dsh', 'profiles', 'web', 'node_modules', '.pnpm'),
  ];
  for (const root of roots) {
    if (!existsSync(root)) continue;
    let found = null;
    try {
      const walk = (d, depth) => {
        if (depth > 6 || found) return;
        for (const e of readdirSync(d, { withFileTypes: true })) {
          if (!e.isDirectory()) continue;
          const full = join(d, e.name);
          // pnpm 目录名有两种形态，必须都匹配：
          //   @deepseek-ai+dsh-agent-loop@0.2.2-rc.5_<hash>   （常规：包名@版本_hash）
          //   @deepseek-ai+dsh-agent-loop_<hash>              （peer 依赖复杂时省略版本段）
          // 2026-12-07 实测：本机是第二种，旧代码只认 '...loop@' 前缀，导致自动定位
          // 失败、只能靠 --target 手动指定。
          if (e.name.startsWith('@deepseek-ai+dsh-agent-loop@')
              || e.name.startsWith('@deepseek-ai+dsh-agent-loop_')) {
            const cand = join(full, 'node_modules', '@deepseek-ai', 'dsh-agent-loop', 'lib', 'index.js');
            if (existsSync(cand)) { found = cand; return; }
          }
          walk(full, depth + 1);
        }
      };
      walk(root, 0);
    } catch { }
    if (found) return found;
  }
  die(3, '[softcut-022] 未能自动定位 dsh-agent-loop/lib/index.js；请用 --target 或 SOFTCUT_TARGET 指定。');
}

function kernelVersion(target) {
  let dir = dirname(target);
  for (let i = 0; i < 4; i++) {
    const pj = join(dir, 'package.json');
    if (existsSync(pj)) {
      try { return JSON.parse(readFileSync(pj, 'utf8')).version || '?'; } catch { }
    }
    dir = dirname(dir);
  }
  return '?';
}

function syntaxCheck(target) {
  const r = spawnSync(process.execPath, ['--check', target], { encoding: 'utf8' });
  return r.status === 0 ? null : (r.stderr || r.stdout || 'unknown syntax error').trim().slice(0, 500);
}

/**
 * 收集同机其他 agent-loop 副本（宿主内核一份、profile/node_modules 一份、.pnpm 多份）。
 * 插件探测软切能力时按自己的 require 基点解析，命中的往往不是宿主正在跑的那一份，
 * 只补一份会出现「内核已生效但设置页显示掐断能力缺失」。按 realpath 去重。
 */
function collectCopies() {
  const found = new Set();
  const addFile = (p) => {
    try {
      const rp = realpathSync(p);
      if (existsSync(rp)) found.add(rp);
    } catch { }
  };
  const scan = (base, maxDepth) => {
    if (!existsSync(base)) return;
    const walk = (d, depth) => {
      if (depth > maxDepth) return;
      let ents;
      try { ents = readdirSync(d, { withFileTypes: true }); } catch { return; }
      for (const e of ents) {
        if (!e.isDirectory()) continue;
        const full = join(d, e.name);
        if (e.name === 'dsh-agent-loop') addFile(join(full, 'lib', 'index.js'));
        if (e.name === '.git') continue;
        walk(full, depth + 1);
      }
    };
    walk(base, 0);
  };
  scan(join(process.cwd(), 'node_modules'), 8);
  const profiles = join(os.homedir(), '.dsh', 'profiles');
  try {
    for (const e of readdirSync(profiles, { withFileTypes: true })) {
      if (e.isDirectory()) scan(join(profiles, e.name, 'node_modules'), 6);
    }
  } catch { }
  return [...found];
}

function patchCopy(file) {
  const s = readFileSync(file, 'utf8');
  if (s.includes(REGION)) return 'already';
  for (const h of HUNKS) {
    if (count(s, h.find) !== 1) return 'anchor-drift';
  }
  let o = s;
  for (const h of HUNKS) o = o.replace(h.find, h.replace);
  if (count(o, MARK) !== 6 || count(o, REGION) !== 1) return 'anchor-drift';
  const bak = file + BACKUP_SUFFIX;
  if (!existsSync(bak)) copyFileSync(file, bak);
  writeFileSync(file, o, 'utf8');
  const err = syntaxCheck(file);
  if (err) {
    writeFileSync(file, s, 'utf8');
    return 'syntax-error';
  }
  return 'applied';
}

const argv = process.argv.slice(2);
const cmd = argv[0];
if (!['check', 'apply', 'revert'].includes(cmd)) die(64, 'Usage: node patch-softcut-port-022.mjs <check|apply|revert> [--target p] [--yes]');
let explicit = null, yes = false;
for (let i = 1; i < argv.length; i++) {
  if (argv[i] === '--target' && argv[i + 1]) { explicit = argv[++i]; }
  else if (argv[i] === '--yes') { yes = true; }
}
const TARGET = resolveTarget(explicit);
const version = kernelVersion(TARGET);
const source = readFileSync(TARGET, 'utf8');
const applied = source.includes(REGION) && count(source, MARK) >= 1;
const backup = TARGET + BACKUP_SUFFIX;

if (cmd === 'check') {
  console.log('[softcut-022] 内核文件: ' + TARGET);
  console.log('[softcut-022] 内核版本: ' + version + ' (期望 ' + VERSION + ')');
  console.log('[softcut-022] 原文 sha256: ' + sha(source));
  console.log('[softcut-022] 移植状态: ' + (applied ? '已应用 ✓' : '未应用 ✗'));
  console.log('[softcut-022] 备份存在: ' + (existsSync(backup) ? '是' : '否'));
  process.exit(applied ? 0 : 1);
}

if (cmd === 'revert') {
  if (!existsSync(backup)) die(1, '[softcut-022] 无备份文件，未做过移植或已被覆盖: ' + backup);
  const restored = readFileSync(backup, 'utf8');
  writeFileSync(TARGET, restored, 'utf8');
  const err = syntaxCheck(TARGET);
  if (err) die(2, '[softcut-022] 回滚后语法校验失败: ' + err);
  console.log('[softcut-022] ✓ 已回滚到移植前内核: ' + TARGET);
  process.exit(0);
}

// ---- apply ----
if (!SUPPORTED.test(version)) die(2, '[softcut-022] 内核版本不受支持（' + version + '），拒跑。');
if (applied) {
  console.log('[softcut-022] ✓ 已处于移植状态（幂等跳过）: ' + TARGET);
  let pr = TARGET;
  try { pr = realpathSync(TARGET); } catch { }
  let a = 0, s2 = 0;
  for (const f of collectCopies()) {
    if (f === pr) continue;
    let st;
    try { st = patchCopy(f); } catch { st = 'error'; }
    if (st === 'applied') { a++; console.log('[softcut-022]   + 副本已补齐: ' + f); }
    else if (st !== 'already') { s2++; console.log('[softcut-022]   ! 副本跳过(' + st + '): ' + f); }
  }
  if (a || s2) console.log('[softcut-022]   副本统计: 新补 ' + a + ' / 跳过 ' + s2);
  process.exit(0);
}
if (count(source, MARK) > 0 || count(source, REGION) > 0) die(2, '[softcut-022] 检测到部分软切标记但 region 不完整，拒绝在漂移内核上补丁；请先 --revert 或重装。');
if (!yes && process.stdin && process.stdin.isTTY) {
  log('[softcut-022] 即将修改内核文件（会先备份）。加 --yes 可跳过确认。');
}

// 锚点全量预检：每个 hunk 的 before/after 必须各唯一，find 必须恰好 1 次
for (const h of HUNKS) {
  const c = count(source, h.find);
  if (c !== 1) die(2, '[softcut-022] hunk ' + h.name + ' 的 find 匹配 ' + c + ' 次（期望 1），锚点漂移，零写入。');
  if (count(source, h.before) !== 1 || count(source, h.after) !== 1) {
    die(2, '[softcut-022] hunk ' + h.name + ' 的 before/after 锚点不唯一，零写入。');
  }
}

let out = source;
for (const h of HUNKS) out = out.replace(h.find, h.replace);
if (count(out, MARK) !== 6 || count(out, REGION) !== 1) die(2, '[softcut-022] 写后标记数异常 (mark=' + count(out, MARK) + ', region=' + count(out, REGION) + ')，零写入。');
if (sha(out) === sha(source)) die(2, '[softcut-022] 补丁未产生任何字节变化，零写入。');

// 先备份再写
if (!existsSync(backup)) copyFileSync(TARGET, backup);
writeFileSync(TARGET, out, 'utf8');
const err = syntaxCheck(TARGET);
if (err) {
  writeFileSync(TARGET, source, 'utf8');
  die(2, '[softcut-022] 写后 node --check 失败，已回滚: ' + err);
}
console.log('[softcut-022] ✓ 软切移植完成（3 hunks / 6 标记）: ' + TARGET);
console.log('[softcut-022]   备份: ' + backup);

// 追加：把同机其他 agent-loop 副本补齐（插件能力探测按自身 require 基点解析）
let primaryReal = TARGET;
try { primaryReal = realpathSync(TARGET); } catch { }
let extraApplied = 0, extraAlready = 0, extraSkipped = 0;
for (const f of collectCopies()) {
  if (f === primaryReal) continue;
  let st;
  try { st = patchCopy(f); } catch { st = 'error'; }
  if (st === 'applied') { extraApplied++; console.log('[softcut-022]   + 副本已补齐: ' + f); }
  else if (st === 'already') extraAlready++;
  else { extraSkipped++; console.log('[softcut-022]   ! 副本跳过(' + st + '): ' + f); }
}
if (extraApplied || extraAlready || extraSkipped) {
  console.log('[softcut-022]   副本统计: 新补 ' + extraApplied + ' / 已打 ' + extraAlready + ' / 跳过 ' + extraSkipped);
}
console.log('[softcut-022]   重启 DSH 后生效；设置页 COT 锚点应显示「掐断能力正常」。');
process.exit(0);
