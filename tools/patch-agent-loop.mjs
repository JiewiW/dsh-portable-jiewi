#!/usr/bin/env node
// P4 联调补丁安装器（任务卡 m00001 A1-A7）。
//
// 目标包：
//   - @deepseek-ai/dsh-agent-loop      items 1-3、5、7（软切预算抑制升级、abort-turn、
//                                       transitionTextMode、出站通知、闭标签转写）
//   - @deepseek-ai/dsh-compaction-basic item 4（dsh_compaction_refused 403 连续熔断）
//   - @deepseek-ai/dsh-tools            item 6（deny 结果透传发起插件标识 error.info.plugin）
//
// 全部锚点式（find 恰好 1 次 → replace），幂等；每块自带 /* @local-patch p4-* */ 标记。
// Usage:
//   node tools/patch-agent-loop.mjs apply [--yes] [--target <lib/index.js|包目录>]...
//   node tools/patch-agent-loop.mjs verify [--target ...]
// Exit codes: 0 成功/已打；2 锚点漂移或写后校验失败（已回滚备份）；3 未找到目标；64 用法错误。
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { copyFileSync, existsSync, mkdirSync, readFileSync, readdirSync, statSync, writeFileSync } from 'node:fs'
import { dirname, isAbsolute, join, resolve } from 'node:path'
import os from 'node:os'
import { fileURLToPath } from 'node:url'

const HERE = dirname(fileURLToPath(import.meta.url))
const REPO_ROOT = dirname(HERE)
// 2026-12-10 干净 clone 修复（Bug 5）：补丁账本是 append-only 的运行产物，记录里含
// 本机绝对路径 / pnpm 哈希目录。写进仓库会首次启动即改脏 tracked 文件，换机器后
// 无限追加。改写到 ~/.dsh/storages/patch-ledgers/（机器本地，跟随 profile 生命周期）。
const HASH_LOG = join(os.homedir(), '.dsh', 'storages', 'patch-ledgers', 'agent-loop-p4.SHA256.json')
// 搜索根一律动态推导，不写死任何本机盘符/目录：
//   1) 仓库自身 node_modules（bootstrap 在仓库根安装引擎依赖）
//   2) profile 的 node_modules（插件安装树）
//   3) 可选：DSH_EXTRA_KERNEL_ROOTS 环境变量（分号/逗号分隔），供特殊布局补充
const SEARCH_ROOTS = [
  join(REPO_ROOT, 'node_modules', '.pnpm'),
  join(os.homedir(), '.dsh', 'profiles', 'web', 'node_modules', '.pnpm'),
  ...(process.env.DSH_EXTRA_KERNEL_ROOTS || '')
    .split(/[;,]/)
    .map((s) => s.trim())
    .filter(Boolean)
    .map((p) => (p.endsWith('.pnpm') ? p : join(p, 'node_modules', '.pnpm'))),
]
const VERSION = '0.3.0-rc.1'

const L = (...lines) => lines.join('\n')

// ─── agent-loop 补丁块 ─────────────────────────────────────────────────────────
const AGENT_LOOP_BLOCKS = [
  {
    name: 'p4-budget-policy',
    find: L(
      'function decideSoftCutBudget(state, cutClass) {',
      '\tconst key = softCutBudgetKey(cutClass);',
      '\tconst limit = key === "confirmedRepeat" ? BUDGET_CONFIRMED_REPEAT',
      '\t\t: key === "pseudoTool" ? BUDGET_PSEUDO_TOOL : BUDGET_HEURISTIC;',
      '\treturn state[key] >= limit ? "ignore" : "take";',
      '}',
    ),
    replace: L(
      'function decideSoftCutBudget(state, cutClass) {',
      '\tconst key = softCutBudgetKey(cutClass);',
      '\t/* @local-patch p4-budget-policy */',
      '\t// P4 预算策略（2026-10-09）：confirmed-repeat（字节级确证）与 pseudoTool 高置信',
      '\t// 命中不计入可耗尽预算——恒 "take"，计数器仍照常累加供观测；仅 heuristic',
      '\t// 保留类上限（>= BUDGET_HEURISTIC → "ignore"，由调用点升级为 abort-turn）。',
      '\tif (key !== "heuristic") return "take";',
      '\t/* @local-patch-end */',
      '\treturn state[key] >= BUDGET_HEURISTIC ? "ignore" : "take";',
      '}',
    ),
  },
  {
    name: 'p4-soft-cut-gate-notify',
    // runtime upgrade pair (2026-10-11): upgrade old-patched files
    oldClose: `\t\t\t\t\t\t\t\t\tbudgetState: { ...budgetState }\n\t\t\t\t\t\t\t\t});`,
    newClose: `\t\t\t\t\t\t\t\t\tbudgetState: { ...budgetState }\n\t\t\t\t\t\t\t\t}, { ignorable: true });`,
    find: L(
      '\t\t\t\t\t// waterfall 前的廉价总闸：三类额度之和已满则不再询问插件。',
      '\t\t\t\t\tif (shouldShortCircuitSoftCut(budgetState)) continue;',
    ),
    replace: L(
      '\t\t\t\t\t// waterfall 前的廉价总闸：total 达 BUDGET_TOTAL 时不再询问插件。',
      '\t\t\t\t\t// P4：不再静默——首次到达时发 agent/soft-cut-suppressed(total-gate)，',
      '\t\t\t\t\t// 之后保持静默（每 turn 一次通知，避免事件风暴）。',
      '\t\t\t\t\tif (shouldShortCircuitSoftCut(budgetState)) {',
      '\t\t\t\t\t\t/* @local-patch p4-soft-cut-suppressed */',
      '\t\t\t\t\t\tif (this.phase.softCutGateNotified !== true) {',
      '\t\t\t\t\t\t\tthis.phase.softCutGateNotified = true;',
      '\t\t\t\t\t\t\ttry {',
      '\t\t\t\t\t\t\t\tconst gateEvent = this.session.append("agent/soft-cut-suppressed", {',
      '\t\t\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\t\t\t\treason: "total-gate",',
      '\t\t\t\t\t\t\t\t\tthreshold: BUDGET_TOTAL,',
      '\t\t\t\t\t\t\t\t\tbudgetState: { ...budgetState }',
      '\t\t\t\t\t\t\t\t}, { ignorable: true });',
      '\t\t\t\t\t\t\t\tthis.dispatch.emit("agent/soft-cut-suppressed", {',
      '\t\t\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\t\t\t\treason: "total-gate",',
      '\t\t\t\t\t\t\t\t\tthreshold: BUDGET_TOTAL,',
      '\t\t\t\t\t\t\t\t\tbudgetState: { ...budgetState },',
      '\t\t\t\t\t\t\t\t\tevidenceSeq: gateEvent.seq',
      '\t\t\t\t\t\t\t\t});',
      '\t\t\t\t\t\t\t} catch {',
      '\t\t\t\t\t\t\t}',
      '\t\t\t\t\t\t}',
      '\t\t\t\t\t\t/* @local-patch-end */',
      '\t\t\t\t\t\tcontinue;',
      '\t\t\t\t\t}',
    ),
  },
  {
    name: 'p4-soft-cut-ignore-upgrade',
    // runtime upgrade pair (2026-10-11): upgrade old-patched files
    oldClose: `\t\t\t\t\t\t\t\tbudgetState: { ...budgetState }\n\t\t\t\t\t\t\t});`,
    newClose: `\t\t\t\t\t\t\t\tbudgetState: { ...budgetState }\n\t\t\t\t\t\t\t}, { ignorable: true });`,
    find: L(
      '\t\t\t\t\t// 分类预算判定：该类已达上限则静默忽略本次软切决策（流继续，',
      '\t\t\t\t\t// 不赋值 softCutDecision、不 abort、不裁尾、不 splice）。',
      '\t\t\t\t\tconst budgetKey = softCutBudgetKey(cutDecision.cutClass);',
      '\t\t\t\t\tif (decideSoftCutBudget(budgetState, cutDecision.cutClass) === "ignore") continue;',
    ),
    replace: L(
      '\t\t\t\t\t// 分类预算判定（P4）：heuristic 类额度耗尽时不再静默——发',
      '\t\t\t\t\t// agent/soft-cut-suppressed(budget-exhausted) 并升级为 agent/abort-turn',
      '\t\t\t\t\t//（在步边界终止 turn，上下文保留）；confirmed-repeat/pseudoTool 恒',
      '\t\t\t\t\t// take，不会到达本分支。',
      '\t\t\t\t\tconst budgetKey = softCutBudgetKey(cutDecision.cutClass);',
      '\t\t\t\t\t/* @local-patch p4-soft-cut-suppressed */',
      '\t\t\t\t\tif (decideSoftCutBudget(budgetState, cutDecision.cutClass) === "ignore") {',
      '\t\t\t\t\t\ttry {',
      '\t\t\t\t\t\t\tconst suppressEvent = this.session.append("agent/soft-cut-suppressed", {',
      '\t\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\t\t\treason: "budget-exhausted",',
      '\t\t\t\t\t\t\t\tcutClass: cutDecision.cutClass ?? "heuristic",',
      '\t\t\t\t\t\t\t\tbudgetState: { ...budgetState }',
      '\t\t\t\t\t\t\t}, { ignorable: true });',
      '\t\t\t\t\t\t\tthis.dispatch.emit("agent/soft-cut-suppressed", {',
      '\t\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\t\t\treason: "budget-exhausted",',
      '\t\t\t\t\t\t\t\tcutClass: cutDecision.cutClass ?? "heuristic",',
      '\t\t\t\t\t\t\t\tbudgetState: { ...budgetState },',
      '\t\t\t\t\t\t\t\tevidenceSeq: suppressEvent.seq',
      '\t\t\t\t\t\t\t});',
      '\t\t\t\t\t\t} catch {',
      '\t\t\t\t\t\t}',
      '\t\t\t\t\t\tthis.phase.abortTurn = {',
      '\t\t\t\t\t\t\treason: "soft-cut-budget-exhausted",',
      '\t\t\t\t\t\t\tdetail: { cutClass: cutDecision.cutClass ?? "heuristic" }',
      '\t\t\t\t\t\t};',
      '\t\t\t\t\t\tcontinue;',
      '\t\t\t\t\t}',
      '\t\t\t\t\t/* @local-patch-end */',
    ),
  },
  {
    name: 'p4-transition-decls',
    find: L(
      '\t\t\tlet softCutDecision = null;',
      '\t\t\tlet visibleText = "";',
      '\t\t\tlet newCharsSinceCheck = 0;',
    ),
    replace: L(
      '\t\t\tlet softCutDecision = null;',
      '\t\t\tlet visibleText = "";',
      '\t\t\t/* @local-patch p4-transition-mode */',
      '\t\t\tlet textStreamText = "";',
      '\t\t\tlet reasoningStreamText = "";',
      '\t\t\t/* @local-patch-end */',
      '\t\t\tlet newCharsSinceCheck = 0;',
    ),
  },
  {
    name: 'p4-transition-accumulate',
    find: L(
      '\t\t\t\t\tif (chunk.type !== "text-delta" && chunk.type !== "reasoning-delta") continue;',
      '\t\t\t\t\tvisibleText += chunk.text;',
      '\t\t\t\t\tnewCharsSinceCheck += chunk.text.length;',
    ),
    replace: L(
      '\t\t\t\t\t/* @local-patch p4-transition-mode */',
      '\t\t\t\t\tif (chunk.type !== "text-delta" && chunk.type !== "reasoning-delta") continue;',
      '\t\t\t\t\tvisibleText += chunk.text;',
      '\t\t\t\t\tif (chunk.type === "text-delta") textStreamText += chunk.text;',
      '\t\t\t\t\telse reasoningStreamText += chunk.text;',
      '\t\t\t\t\t// separateThreshold 模式只按 text 流长度推进检查间隔。',
      '\t\t\t\t\tnewCharsSinceCheck += DSH_TRANSITION_TEXT_MODE === "separateThreshold" && chunk.type !== "text-delta" ? 0 : chunk.text.length;',
      '\t\t\t\t\t/* @local-patch-end */',
    ),
  },
  {
    name: 'p4-transition-waterfall-payload',
    find: L(
      '\t\t\t\t\t\tcutDecision = await this.dispatch.waterfall("agent/soft-cut", {',
      '\t\t\t\t\t\t\tsessionId: this.session.id,',
      '\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\t\tvisibleLength: visibleText.length,',
      '\t\t\t\t\t\t\ttail: visibleText.slice(-SOFT_CUT_TAIL_CHARS),',
      '\t\t\t\t\t\t\tfullVisibleText: visibleText,',
      '\t\t\t\t\t\t\tsignal: requestSignal',
      '\t\t\t\t\t\t}, () => Promise.resolve(null));',
    ),
    replace: L(
      '\t\t\t\t\t\t/* @local-patch p4-transition-mode */',
      '\t\t\t\t\t\tcutDecision = await this.dispatch.waterfall("agent/soft-cut", {',
      '\t\t\t\t\t\t\tsessionId: this.session.id,',
      '\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\t\tvisibleLength: visibleText.length,',
      '\t\t\t\t\t\t\ttail: visibleText.slice(-SOFT_CUT_TAIL_CHARS),',
      '\t\t\t\t\t\t\tfullVisibleText: visibleText,',
      '\t\t\t\t\t\t\t...(DSH_TRANSITION_TEXT_MODE === "separateThreshold" ? {',
      '\t\t\t\t\t\t\t\tstreams: {',
      '\t\t\t\t\t\t\t\t\tmode: "separateThreshold",',
      '\t\t\t\t\t\t\t\t\ttextLength: textStreamText.length,',
      '\t\t\t\t\t\t\t\t\ttextTail: textStreamText.slice(-SOFT_CUT_TAIL_CHARS),',
      '\t\t\t\t\t\t\t\t\treasoningLength: reasoningStreamText.length,',
      '\t\t\t\t\t\t\t\t\treasoningTail: reasoningStreamText.slice(-SOFT_CUT_TAIL_CHARS)',
      '\t\t\t\t\t\t\t\t}',
      '\t\t\t\t\t\t\t} : {}),',
      '\t\t\t\t\t\t\tsignal: requestSignal',
      '\t\t\t\t\t\t}, () => Promise.resolve(null));',
      '\t\t\t\t\t\t/* @local-patch-end */',
    ),
  },
  {
    name: 'p4-abort-turn-consume',
    find: L(
      '\t\t\t\tsignal.throwIfAborted();',
      '\t\t\t\tif (turnEnds && this.inbox.nextStep.length === 0) {',
    ),
    replace: L(
      '\t\t\t\t/* @local-patch p4-abort-turn */',
      '\t\t\t\tconst pendingAbortTurn = phase.abortTurn;',
      '\t\t\t\tif (pendingAbortTurn !== void 0) {',
      '\t\t\t\t\tphase.abortTurn = void 0;',
      '\t\t\t\t\tconst abortDecision = await this.dispatch.waterfall("agent/abort-turn", {',
      '\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\treason: pendingAbortTurn.reason,',
      '\t\t\t\t\t\tdetail: pendingAbortTurn.detail,',
      '\t\t\t\t\t\tsignal',
      '\t\t\t\t\t}, () => Promise.resolve({ kind: "abort" }));',
      '\t\t\t\t\tif (abortDecision?.kind !== "continue") turnEnds = {',
      '\t\t\t\t\t\tkind: "abort-turn",',
      '\t\t\t\t\t\treason: pendingAbortTurn.reason,',
      '\t\t\t\t\t\tdetail: pendingAbortTurn.detail',
      '\t\t\t\t\t};',
      '\t\t\t\t}',
      '\t\t\t\t/* @local-patch-end */',
      '\t\t\t\tsignal.throwIfAborted();',
      '\t\t\t\tif (turnEnds && this.inbox.nextStep.length === 0) {',
    ),
  },
  {
    name: 'p4-abort-turn-clear-on-turn-start',
    find: L(
      '\t\tlet turnEnds = null;',
      '\t\tlet target = "next-turn";',
    ),
    replace: L(
      '\t\tlet turnEnds = null;',
      '\t\t/* @local-patch p4-abort-turn */',
      '\t\tphase.abortTurn = void 0;',
      '\t\t/* @local-patch-end */',
      '\t\tlet target = "next-turn";',
    ),
  },
  {
    name: 'p4-helpers',
    find: L('var AgentLoop = class extends Service {'),
    replace: L(
      '/* @local-patch p4-outbound-notify */',
      'const NOTIFY_GUI_EVENT = "agent/notify";',
      'function createOutboundNotify(ctx) {',
      '\tconst channels = (process.env.DSH_NOTIFY_CHANNELS ?? "GUI").split(",").map((channel) => channel.trim().toUpperCase()).filter((channel) => channel.length > 0);',
      '\tconst webhookUrl = process.env.DSH_NOTIFY_WEBHOOK_URL;',
      '\tconst webhookTimeoutMsRaw = Number.parseInt(process.env.DSH_NOTIFY_WEBHOOK_TIMEOUT_MS ?? "10000", 10);',
      '\tconst webhookTimeoutMs = Number.isNaN(webhookTimeoutMsRaw) ? 10000 : webhookTimeoutMsRaw;',
      '\tconst effective = channels.filter((channel) => {',
      '\t\tif (channel === "IM") {',
      '\t\t\tctx.logger?.warn?.("agent-notify: IM channel is not implemented in P4; route it through the webhook channel instead");',
      '\t\t\treturn false;',
      '\t\t}',
      '\t\treturn channel === "GUI" || channel === "WEBHOOK" || channel === "BOARD";',
      '\t});',
      '\treturn {',
      '\t\tchannels: effective,',
      '\t\tnotify({ title, body, severity = "info", sessionId } = {}) {',
      '\t\t\tconst payload = { title, body, severity, sessionId, ts: new Date().toISOString(), source: "dsh-agent-notify" };',
      '\t\t\tfor (const channel of effective) {',
      '\t\t\t\ttry {',
      '\t\t\t\t\tif (channel === "GUI") {',
      '\t\t\t\t\t\tconst args = [NOTIFY_GUI_EVENT, payload];',
      '\t\t\t\t\t\tfor (const callback of ctx.events.dispatch("emit", args)) try {',
      '\t\t\t\t\t\t\tconst returned = callback(...args);',
      '\t\t\t\t\t\t\tPromise.resolve(returned).catch(() => {});',
      '\t\t\t\t\t\t} catch {',
      '\t\t\t\t\t\t}',
      '\t\t\t\t\t} else if (channel === "WEBHOOK") {',
      '\t\t\t\t\t\tif (webhookUrl === void 0 || webhookUrl === "") continue;',
      '\t\t\t\t\t\tvoid fetch(webhookUrl, {',
      '\t\t\t\t\t\t\tmethod: "POST",',
      '\t\t\t\t\t\t\theaders: { "content-type": "application/json" },',
      '\t\t\t\t\t\t\tbody: JSON.stringify(payload),',
      '\t\t\t\t\t\t\tsignal: AbortSignal.timeout(webhookTimeoutMs)',
      '\t\t\t\t\t\t}).catch((error) => {',
      '\t\t\t\t\t\t\tctx.logger?.warn?.(`agent-notify: webhook POST failed: ${error instanceof Error ? error.message : String(error)}`);',
      '\t\t\t\t\t\t});',
      '\t\t\t\t\t}',
      '\t\t\t\t\t// BOARD 渠道：面板看板由宿主消费 agent/notify 事件呈现，此处无需额外动作。',
      '\t\t\t\t} catch (error) {',
      '\t\t\t\t\tctx.logger?.warn?.(`agent-notify: channel "${channel}" failed: ${error instanceof Error ? error.message : String(error)}`);',
      '\t\t\t\t}',
      '\t\t\t}',
      '\t\t}',
      '\t};',
      '}',
      '/* @local-patch-end */',
      '/* @local-patch p4-escape-closing-tags */',
      'const P4_ESCAPE_MAP = [',
      '\t[/<\\/parameter>/g, "＜/parameter＞"],',
      '\t[/<\\/function>/g, "＜/function＞"]',
      '];',
      '/** Escape literal closing tags in one text (fullwidth form); invert with p4UnescapeClosingTags. */',
      'function p4EscapeClosingTags(text) {',
      '\tlet escaped = text;',
      '\tfor (const [pattern, fullwidth] of P4_ESCAPE_MAP) escaped = escaped.replace(pattern, fullwidth);',
      '\treturn escaped;',
      '}',
      'function p4UnescapeClosingTags(text) {',
      '\tlet unescaped = text;',
      '\tfor (const [pattern, fullwidth] of P4_ESCAPE_MAP) unescaped = unescaped.replace(fullwidth, pattern.source.replace(/\\\\/g, ""));',
      '\treturn unescaped;',
      '}',
      '/** Escape literal closing tags across assistant content blocks (length-preserving per replacement pair). */',
      'function p4EscapeBlocks(blocks) {',
      '\tif (!Array.isArray(blocks)) return { blocks, escapedAny: false };',
      '\tlet escapedAny = false;',
      '\tconst next = blocks.map((block) => {',
      '\t\tif (typeof block?.text !== "string" || !block.text.includes("</")) return block;',
      '\t\tconst text = p4EscapeClosingTags(block.text);',
      '\t\tif (text !== block.text) escapedAny = true;',
      '\t\treturn text === block.text ? block : { ...block, text };',
      '\t});',
      '\treturn { blocks: next, escapedAny };',
      '}',
      '/* @local-patch-end */',
      'var AgentLoop = class extends Service {',
    ),
  },
  {
    name: 'p4-provide-agent-notify',
    find: L('\t\tctx.effect(() => ctx.agents.setFactory(this), "agentLoop.setFactory()");'),
    replace: L(
      '\t\tctx.effect(() => ctx.agents.setFactory(this), "agentLoop.setFactory()");',
      '\t\t/* @local-patch p4-outbound-notify */',
      '\t\t// P4 出站通知最小服务：渠道 DSH_NOTIFY_CHANNELS（GUI|WEBHOOK|BOARD，默认 GUI），',
      '\t\t// webhook 目标 DSH_NOTIFY_WEBHOOK_URL，超时 DSH_NOTIFY_WEBHOOK_TIMEOUT_MS（默认 10000）。',
      '\t\tctx.provide("agent-notify", createOutboundNotify(ctx));',
      '\t\t/* @local-patch-end */',
    ),
  },
  {
    name: 'p4-escape-interrupted',
    find: L('\t\t\t\t\t\tconst content = live.interruptedBlocks();'),
    replace: L('\t\t\t\t\t\tconst content = p4EscapeBlocks(live.interruptedBlocks()).blocks;'),
  },
  {
    name: 'p4-escape-cut-message',
    find: L('\t\t\t\t\tcontent: keptBlocks,'),
    replace: L('\t\t\t\t\tcontent: p4EscapeBlocks(keptBlocks).blocks,'),
  },
  {
    name: 'p4-escape-normal-message',
    find: L('\t\t\t\t\tcontent: live.blocks(),'),
    replace: L('\t\t\t\t\tcontent: p4EscapeBlocks(live.blocks()).blocks,'),
  },
  {
    name: 'p4-transition-mode-const',
    find: L('//#endregion DSH-SOFT-CUT-PORT'),
    replace: L(
      '//#endregion DSH-SOFT-CUT-PORT',
      '/* @local-patch p4-transition-mode */',
      '/** text/reasoning delta 合并策略："merged"（合流入 visibleText）|"separateThreshold"（分流累计，检查间隔只看 text 流，默认）。 */',
      'const DSH_TRANSITION_TEXT_MODE = process.env.DSH_TRANSITION_TEXT_MODE === "merged" ? "merged" : "separateThreshold";',
      '/* @local-patch-end */',
    ),
  },
  {
    name: 'p5-abort-env',
    find: L('const DSH_TRANSITION_TEXT_MODE = process.env.DSH_TRANSITION_TEXT_MODE === "merged" ? "merged" : "separateThreshold";'),
    replace: L(
      'const DSH_TRANSITION_TEXT_MODE = process.env.DSH_TRANSITION_TEXT_MODE === "merged" ? "merged" : "separateThreshold";',
      '/* @local-patch p5-abort-turn */',
      '// P5 硬 break 后门（仅测试用）：置 DSH_ABORT_TURN_HARD_BREAK=1 时，abort-turn 确认后不授予 draining step，',
      '// 直接 break 丢弃未投递 contexts（已在会话日志保存，不丢信息）。默认关闭，走粘性 draining。',
      'const DSH_ABORT_TURN_HARD_BREAK = process.env.DSH_ABORT_TURN_HARD_BREAK === "1";',
      '// P5：为续命/被丢弃的 additionalContexts 生成只读来源描述符，供事故回放客观定位是哪个插件挂的 context。',
      '// dispatcher 不暴露监听器身份，故以 context 自带标识字段 + 内容头作为归因证据。',
      'function p5DescribeAbortContexts(contexts) {',
      '  return (contexts ?? []).map((context) => {',
      '    if (context === null || typeof context !== "object") return { type: typeof context };',
      '    const descriptor = {};',
      '    for (const key of ["role", "type", "tag", "source", "origin", "plugin", "pluginId"]) {',
      '      if (context[key] !== void 0) descriptor[key] = String(context[key]).slice(0, 80);',
      '    }',
      '    if (typeof context.content === "string") descriptor.contentHead = context.content.slice(0, 120);',
      '    else if (context.content !== void 0) descriptor.contentType = Array.isArray(context.content) ? "array" : typeof context.content;',
      '    return descriptor;',
      '  });',
      '}',
      '/* @local-patch-end */',
    ),
  },
  {
    name: 'p5-exec-budget',
    find: L(
      '\tconst planned = toolCalls.map((block) => ({',
      '\t\tblock,',
      '\t\texec: {',
      '\t\t\tcallId: block.id,',
      '\t\t\tname: block.name,',
      '\t\t\targuments: parseArguments(block.arguments),',
      '\t\t\tagent,',
      '\t\t\tsignal',
      '\t\t}',
      '\t}));',
    ),
    replace: L(
      '\tconst planned = toolCalls.map((block) => ({',
      '\t\tblock,',
      '\t\texec: {',
      '\t\t\tcallId: block.id,',
      '\t\t\tname: block.name,',
      '\t\t\targuments: parseArguments(block.arguments),',
      '\t\t\tagent,',
      '\t\t\tsignal,',
      '\t\t\t/* @local-patch p5-exec-budget */',
      '\t\t\t// P5：向 exec 载荷透出只读的终止状态，供插件在 tools/post-execute / guards 感知。',
      '\t\t\tget budgetState() {',
      '\t\t\t\tconst budget = agent.phase?.softCutBudget;',
      '\t\t\t\treturn budget === void 0 ? { heuristic: 0, confirmedRepeat: 0, pseudoTool: 0, total: 0 } : {',
      '\t\t\t\t\theuristic: budget.heuristic,',
      '\t\t\t\t\tconfirmedRepeat: budget.confirmedRepeat,',
      '\t\t\t\t\tpseudoTool: budget.pseudoTool,',
      '\t\t\t\t\ttotal: budget.total',
      '\t\t\t\t};',
      '\t\t\t},',
      '\t\t\tget abortTurn() {',
      '\t\t\t\tconst pending = agent.phase?.abortTurn;',
      '\t\t\t\treturn pending === void 0 ? null : { reason: pending.reason, detail: pending.detail };',
      '\t\t\t}',
      '\t\t\t/* @local-patch-end */',
      '\t\t}',
      '\t}));',
    ),
  },
  {
    name: 'p5-soft-cut-taken',
    // TRC-R14：已打旧模板的内核走 PRESENT_MARKER 分支，用 upgrade pair 补字段而非跳过。
    oldClose: `\t\t\t\t\t\t\tbudgetState: { ...budgetState }\n\t\t\t\t\t\t}, { ignorable: true });`,
    newClose: `\t\t\t\t\t\t\tbudgetState: { ...budgetState },\n\t\t\t\t\t\t\tdetector: cutDecision.detector ?? cutDecision.cutClass ?? "heuristic",\n\t\t\t\t\t\t\tthresholds: { budgetKey, budgetTotal: budgetState.total }\n\t\t\t\t\t\t}, { ignorable: true });`,
    find: L(
      '\t\t\t\t\tsoftCutDecision = cutDecision;',
      '\t\t\t\t\tbudgetState[budgetKey] += 1;',
      '\t\t\t\t\tbudgetState.total += 1;',
      '\t\t\t\t\tsoftCutAbort.abort();',
    ),
    replace: L(
      '\t\t\t\t\tsoftCutDecision = cutDecision;',
      '\t\t\t\t\tbudgetState[budgetKey] += 1;',
      '\t\t\t\t\tbudgetState.total += 1;',
      '\t\t\t\t\t/* @local-patch p5-soft-cut-taken */',
      '\t\t\t\t\t// P5：记录一次"实际 take"的软切（区别于 suppressed）。三态可观测：',
      '\t\t\t\t\t// 无 suppressed=检测器未触发；suppressed+draining=触发被续跑吃掉；vetoed=升级被否决。',
      '\t\t\t\t\ttry {',
      '\t\t\t\t\t\tconst takenEvent = this.session.append("agent/soft-cut-taken", {',
      '\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\t\tcutClass: cutDecision.cutClass ?? "heuristic",',
      '\t\t\t\t\t\t\tbudgetKey,',
      '\t\t\t\t\t\t\tbudgetState: { ...budgetState },',
      '\t\t\t\t\t\t\tdetector: cutDecision.detector ?? cutDecision.cutClass ?? "heuristic",',
      '\t\t\t\t\t\t\tthresholds: { budgetKey, budgetTotal: budgetState.total }',
      '\t\t\t\t\t\t}, { ignorable: true });',
      '\t\t\t\t\t\tthis.dispatch.emit("agent/soft-cut-taken", {',
      '\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\t\tcutClass: cutDecision.cutClass ?? "heuristic",',
      '\t\t\t\t\t\t\tbudgetKey,',
      '\t\t\t\t\t\t\tbudgetState: { ...budgetState },',
      '\t\t\t\t\t\t\tdetector: cutDecision.detector ?? cutDecision.cutClass ?? "heuristic",',
      '\t\t\t\t\t\t\tthresholds: { budgetKey, budgetTotal: budgetState.total },',
      '\t\t\t\t\t\t\tevidenceSeq: takenEvent.seq',
      '\t\t\t\t\t\t});',
      '\t\t\t\t\t} catch {',
      '\t\t\t\t\t}',
      '\t\t\t\t\t/* @local-patch-end */',
      '\t\t\t\t\tsoftCutAbort.abort();',
    ),
  },
  {
    name: 'p5-sticky-exempt',
    find: L(
      '\t\t\t\t\tconst stepEnd = await this.step(decision);',
      '\t\t\t\t\tif (turnEnds === null || turnEnds.kind !== "max-tokens") turnEnds = stepEnd;',
    ),
    replace: L(
      '\t\t\t\t\tconst stepEnd = await this.step(decision);',
      '\t\t\t\t\t/* @local-patch p5-sticky-exempt */',
      '\t\t\t\t\t// P5：draining step 期间 turnEnds 是粘性 abort-turn，禁止被 stepEnd（新一步的结束原因）覆盖。',
      '\t\t\t\t\tif (this.phase.p5AbortDraining !== true && (turnEnds === null || turnEnds.kind !== "max-tokens")) turnEnds = stepEnd;',
      '\t\t\t\t\t/* @local-patch-end */',
    ),
  },
  {
    name: 'p5-abort-turn',
    find: L(
      '\t\t\t\t/* @local-patch p4-abort-turn */',
      '\t\t\t\tconst pendingAbortTurn = phase.abortTurn;',
      '\t\t\t\tif (pendingAbortTurn !== void 0) {',
      '\t\t\t\t\tphase.abortTurn = void 0;',
      '\t\t\t\t\tconst abortDecision = await this.dispatch.waterfall("agent/abort-turn", {',
      '\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\treason: pendingAbortTurn.reason,',
      '\t\t\t\t\t\tdetail: pendingAbortTurn.detail,',
      '\t\t\t\t\t\tsignal',
      '\t\t\t\t\t}, () => Promise.resolve({ kind: "abort" }));',
      '\t\t\t\t\tif (abortDecision?.kind !== "continue") turnEnds = {',
      '\t\t\t\t\t\tkind: "abort-turn",',
      '\t\t\t\t\t\treason: pendingAbortTurn.reason,',
      '\t\t\t\t\t\tdetail: pendingAbortTurn.detail',
      '\t\t\t\t\t};',
      '\t\t\t\t}',
      '\t\t\t\t/* @local-patch-end */',
      '\t\t\t\tsignal.throwIfAborted();',
      '\t\t\t\tif (turnEnds && this.inbox.nextStep.length === 0) {',
      '\t\t\t\t\tawait this.dispatch.serial("agent/turn-stopping", {',
      '\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\tsignal',
      '\t\t\t\t\t});',
      '\t\t\t\t\tsignal.throwIfAborted();',
      '\t\t\t\t}',
      '\t\t\t\tif (turnEnds && this.inbox.nextStep.length === 0) break;',
      '\t\t\t\ttarget = "next-step";',
    ),
    replace: L(
      '\t\t\t\t/* @local-patch p5-abort-turn */',
      '\t\t\t\t// P5 粘性终止：若前一 loop 迭代已授予一个 draining step（p5AbortDraining），',
      '\t\t\t\t// 该 step 现已完成——无条件收尾，不再检查 inbox（防插件每步挂 context 无限续命）。',
      '\t\t\t\tif (this.phase.p5AbortDraining === true) {',
      '\t\t\t\t\tthis.phase.p5AbortDraining = false;',
      '\t\t\t\t\tif (this.phase.p5AbortSticky !== null) turnEnds = this.phase.p5AbortSticky;',
      '\t\t\t\t\tconst p5StickyReason = turnEnds === null ? void 0 : turnEnds.reason;',
      '\t\t\t\t\tconst p5StickyDetail = turnEnds === null ? void 0 : turnEnds.detail;',
      '\t\t\t\t\tthis.phase.p5AbortSticky = null;',
      '\t\t\t\t\t// 防御：draining step 内即使再次置了 abortTurn 也不得二次生效（本 turn 已确定终止）。',
      '\t\t\t\t\tphase.abortTurn = void 0;',
      '\t\t\t\t\tconst p5Dropped = this.inbox.nextStep.slice();',
      '\t\t\t\t\ttry {',
      '\t\t\t\t\t\tconst finalEvent = this.session.append("agent/abort-turn-final", {',
      '\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\t\treason: p5StickyReason,',
      '\t\t\t\t\t\t\tdetail: p5StickyDetail,',
      '\t\t\t\t\t\t\tvia: "draining",',
      '\t\t\t\t\t\t\tdroppedContexts: p5Dropped.length,',
      '\t\t\t\t\t\t\tcontexts: p5DescribeAbortContexts(p5Dropped)',
      '\t\t\t\t\t\t}, { ignorable: true });',
      '\t\t\t\t\t\tthis.dispatch.emit("agent/abort-turn-final", {',
      '\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\t\treason: p5StickyReason,',
      '\t\t\t\t\t\t\tdetail: p5StickyDetail,',
      '\t\t\t\t\t\t\tvia: "draining",',
      '\t\t\t\t\t\t\tdroppedContexts: p5Dropped.length,',
      '\t\t\t\t\t\t\tcontexts: p5DescribeAbortContexts(p5Dropped),',
      '\t\t\t\t\t\t\tevidenceSeq: finalEvent.seq',
      '\t\t\t\t\t\t});',
      '\t\t\t\t\t} catch {',
      '\t\t\t\t\t}',
      '\t\t\t\t\tsignal.throwIfAborted();',
      '\t\t\t\t\tawait this.dispatch.serial("agent/turn-stopping", {',
      '\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\tsignal',
      '\t\t\t\t\t});',
      '\t\t\t\t\t// 只清 next-step 续命队列；next-turn 用户输入必须保留（与原版退出门语义一致）。',
      '\t\t\t\t\tthis.inbox.splice("next-step", 0, this.inbox.nextStep.length, []);',
      '\t\t\t\t\tsignal.throwIfAborted();',
      '\t\t\t\t\tbreak;',
      '\t\t\t\t}',
      '\t\t\t\tconst pendingAbortTurn = phase.abortTurn;',
      '\t\t\t\tif (pendingAbortTurn !== void 0) {',
      '\t\t\t\t\tphase.abortTurn = void 0;',
      '\t\t\t\t\tconst abortDecision = await this.dispatch.waterfall("agent/abort-turn", {',
      '\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\treason: pendingAbortTurn.reason,',
      '\t\t\t\t\t\tdetail: pendingAbortTurn.detail,',
      '\t\t\t\t\t\tsignal',
      '\t\t\t\t\t}, () => Promise.resolve({ kind: "abort" }));',
      '\t\t\t\t\tif (abortDecision?.kind !== "continue") {',
      '\t\t\t\t\t\tturnEnds = {',
      '\t\t\t\t\t\t\tkind: "abort-turn",',
      '\t\t\t\t\t\t\treason: pendingAbortTurn.reason,',
      '\t\t\t\t\t\t\tdetail: pendingAbortTurn.detail',
      '\t\t\t\t\t\t};',
      '\t\t\t\t\t\ttry {',
      '\t\t\t\t\t\t\tconst decidedEvent = this.session.append("agent/abort-turn-decided", {',
      '\t\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\t\t\treason: pendingAbortTurn.reason,',
      '\t\t\t\t\t\t\t\tdetail: pendingAbortTurn.detail,',
      '\t\t\t\t\t\t\t\tdecision: abortDecision?.kind ?? "abort"',
      '\t\t\t\t\t\t\t}, { ignorable: true });',
      '\t\t\t\t\t\t\tthis.dispatch.emit("agent/abort-turn-decided", {',
      '\t\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\t\t\treason: pendingAbortTurn.reason,',
      '\t\t\t\t\t\t\t\tdetail: pendingAbortTurn.detail,',
      '\t\t\t\t\t\t\t\tdecision: abortDecision?.kind ?? "abort",',
      '\t\t\t\t\t\t\t\tevidenceSeq: decidedEvent.seq',
      '\t\t\t\t\t\t\t});',
      '\t\t\t\t\t\t} catch {',
      '\t\t\t\t\t\t}',
      '\t\t\t\t\t} else {',
      '\t\t\t\t\t\t// abort-turn 被插件否决（waterfall 返回 continue）——记录可观测事件，turn 继续。',
      '\t\t\t\t\t\ttry {',
      '\t\t\t\t\t\t\tconst vetoEvent = this.session.append("agent/abort-turn-vetoed", {',
      '\t\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\t\t\treason: pendingAbortTurn.reason,',
      '\t\t\t\t\t\t\t\tdetail: pendingAbortTurn.detail',
      '\t\t\t\t\t\t\t}, { ignorable: true });',
      '\t\t\t\t\t\t\tthis.dispatch.emit("agent/abort-turn-vetoed", {',
      '\t\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\t\t\treason: pendingAbortTurn.reason,',
      '\t\t\t\t\t\t\t\tdetail: pendingAbortTurn.detail,',
      '\t\t\t\t\t\t\t\tevidenceSeq: vetoEvent.seq',
      '\t\t\t\t\t\t\t});',
      '\t\t\t\t\t\t} catch {',
      '\t\t\t\t\t\t}',
      '\t\t\t\t\t}',
      '\t\t\t\t}',
      '\t\t\t\tsignal.throwIfAborted();',
      '\t\t\t\tif (turnEnds && turnEnds.kind === "abort-turn") {',
      '\t\t\t\t\t/* @local-patch p5-sticky-break */',
      '\t\t\t\t\t// 粘性终止只作用于 abort-turn；其他种类沿用原版 nextStep 门（见下方 else-if / break）。',
      '\t\t\t\t\tconst p5PendingStep = this.inbox.nextStep.slice();',
      '\t\t\t\t\tif (DSH_ABORT_TURN_HARD_BREAK || p5PendingStep.length === 0) {',
      '\t\t\t\t\t\ttry {',
      '\t\t\t\t\t\t\tconst hardEvent = this.session.append("agent/abort-turn-final", {',
      '\t\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\t\t\treason: turnEnds.reason,',
      '\t\t\t\t\t\t\t\tdetail: turnEnds.detail,',
      '\t\t\t\t\t\t\t\tvia: DSH_ABORT_TURN_HARD_BREAK ? "hard-break" : "immediate",',
      '\t\t\t\t\t\t\t\tdroppedContexts: p5PendingStep.length,',
      '\t\t\t\t\t\t\t\tcontexts: p5DescribeAbortContexts(p5PendingStep)',
      '\t\t\t\t\t\t\t}, { ignorable: true });',
      '\t\t\t\t\t\t\tthis.dispatch.emit("agent/abort-turn-final", {',
      '\t\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\t\t\treason: turnEnds.reason,',
      '\t\t\t\t\t\t\t\tdetail: turnEnds.detail,',
      '\t\t\t\t\t\t\t\tvia: DSH_ABORT_TURN_HARD_BREAK ? "hard-break" : "immediate",',
      '\t\t\t\t\t\t\t\tdroppedContexts: p5PendingStep.length,',
      '\t\t\t\t\t\t\t\tcontexts: p5DescribeAbortContexts(p5PendingStep),',
      '\t\t\t\t\t\t\t\tevidenceSeq: hardEvent.seq',
      '\t\t\t\t\t\t\t});',
      '\t\t\t\t\t\t} catch {',
      '\t\t\t\t\t\t}',
      '\t\t\t\t\t\tsignal.throwIfAborted();',
      '\t\t\t\t\t\tawait this.dispatch.serial("agent/turn-stopping", {',
      '\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\tsignal',
      '\t\t\t\t\t\t});',
      '\t\t\t\t\t\tthis.inbox.splice("next-step", 0, this.inbox.nextStep.length, []);',
      '\t\t\t\t\t\tsignal.throwIfAborted();',
      '\t\t\t\t\t\tbreak;',
      '\t\t\t\t\t}',
      '\t\t\t\t\t// 授予恰好一个 draining step：消费已投递的 contexts，结束后在本块顶部无条件收尾。',
      '\t\t\t\t\t// contexts 带来源描述符，事故回放可客观定位"否决终止的 context 由哪个插件挂入"。',
      '\t\t\t\t\tthis.phase.p5AbortDraining = true;',
      '\t\t\t\t\tthis.phase.p5AbortSticky = turnEnds;',
      '\t\t\t\t\ttry {',
      '\t\t\t\t\t\tconst drainEvent = this.session.append("agent/abort-turn-draining", {',
      '\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\t\treason: turnEnds.reason,',
      '\t\t\t\t\t\t\tdetail: turnEnds.detail,',
      '\t\t\t\t\t\t\tpendingContexts: p5PendingStep.length,',
      '\t\t\t\t\t\t\tcontexts: p5DescribeAbortContexts(p5PendingStep)',
      '\t\t\t\t\t\t}, { ignorable: true });',
      '\t\t\t\t\t\tthis.dispatch.emit("agent/abort-turn-draining", {',
      '\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\tstep,',
      '\t\t\t\t\t\t\treason: turnEnds.reason,',
      '\t\t\t\t\t\t\tdetail: turnEnds.detail,',
      '\t\t\t\t\t\t\tpendingContexts: p5PendingStep.length,',
      '\t\t\t\t\t\t\tcontexts: p5DescribeAbortContexts(p5PendingStep),',
      '\t\t\t\t\t\t\tevidenceSeq: drainEvent.seq',
      '\t\t\t\t\t\t});',
      '\t\t\t\t\t} catch {',
      '\t\t\t\t\t}',
      '\t\t\t\t\t/* @local-patch-end */',
      '\t\t\t\t} else if (turnEnds && this.inbox.nextStep.length === 0) {',
      '\t\t\t\t\t// 非 abort-turn 种类：保持厂商原版语义——nextStep 清空才发 turn-stopping。',
      '\t\t\t\t\tsignal.throwIfAborted();',
      '\t\t\t\t\tawait this.dispatch.serial("agent/turn-stopping", {',
      '\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\tsignal',
      '\t\t\t\t\t});',
      '\t\t\t\t\tsignal.throwIfAborted();',
      '\t\t\t\t}',
      '\t\t\t\t/* @local-patch-end */',
      '\t\t\t\tif (turnEnds && turnEnds.kind !== "abort-turn" && this.inbox.nextStep.length === 0) break;',
      '\t\t\t\ttarget = "next-step";',
    ),
  },
  {
    name: 'p6-blocked-reason',
    find: L(
      '\t\t\t\tif (decision.kind === "reject") {',
      '\t\t\t\t\tturnEnds = { kind: "blocked" };',
      '\t\t\t\t\treturn false;',
      '\t\t\t\t}',
    ),
    replace: L(
      '\t\t\t\tif (decision.kind === "reject") {',
      '\t\t\t\t\t/* @local-patch p6-blocked-reason */',
      '\t\t\t\t\t// 2026-10-17 静默中断根治（防御层）：旧代码只记 {"kind":"blocked"}，把',
      '\t\t\t\t\t// pre-step 监听器给出的 reason/code 全部丢弃，客户端也不渲染 blocked，',
      '\t\t\t\t\t// 于是用户看到的就是"话说到一半消失"。这里保留拦截原因，并补一条可观测',
      '\t\t\t\t\t// 的 agent/turn-blocked 事件，供会话回放与前端提示定位。',
      '\t\t\t\t\tconst blockedEnd = { kind: "blocked" };',
      '\t\t\t\t\tif (typeof decision.reason === "string") blockedEnd.reason = decision.reason;',
      '\t\t\t\t\tif (typeof decision.code === "string") blockedEnd.code = decision.code;',
      '\t\t\t\t\tif (decision.detail !== void 0) blockedEnd.detail = decision.detail;',
      '\t\t\t\t\tturnEnds = blockedEnd;',
      '\t\t\t\t\ttry {',
      '\t\t\t\t\t\tthis.session.append("agent/turn-blocked", {',
      '\t\t\t\t\t\t\tturn,',
      '\t\t\t\t\t\t\tstep: phase.step,',
      '\t\t\t\t\t\t\treason: blockedEnd.reason,',
      '\t\t\t\t\t\t\tcode: blockedEnd.code',
      '\t\t\t\t\t\t}, { ignorable: true });',
      '\t\t\t\t\t} catch {',
      '\t\t\t\t\t}',
      '\t\t\t\t\t/* @local-patch-end */',
      '\t\t\t\t\treturn false;',
      '\t\t\t\t}',
    ),
  },
]

const AGENT_LOOP_VERIFY = [
  // 2026-10-19: p4-budget-policy marker 在 p5-softcut-unlimited 覆写后不再保留
  // （DSH-fix-softcut-unlimited.ps1 做的是增量覆写，不会把 p4 marker 再写回去），
  // 但它的语义已被 p5 完全替代。补丁器 c===1+PRESENT_MARKER 重查修复后，对 golden 内核
  // 会正确跳过 p4-budget-policy block，不会盲目 replace——故此处标记为 ignorable，
  // 让 STALE VERIFY MARKERS 不再因这一条误报。
  // ignorable 标记由计划任务的 verify 逻辑跳过，不影响 apply 路径。
  // 移至 ignorable 项（见末尾），不在主 verify 列表里保留。
  '/* @local-patch p6-blocked-reason */',
  'agent/turn-blocked',
  '/* @local-patch p4-soft-cut-suppressed */',
  '/* @local-patch p4-abort-turn */',
  '/* @local-patch p4-transition-mode */',
  '/* @local-patch p4-outbound-notify */',
  '/* @local-patch p4-escape-closing-tags */',
  '/* @local-patch p5-abort-turn */',
  '/* @local-patch p5-sticky-exempt */',
  '/* @local-patch p5-exec-budget */',
  '/* @local-patch p5-soft-cut-taken */',
  'detector: cutDecision.detector', // TRC-R14：缺此字段即视为旧模板，必须重打注入
  'agent/soft-cut-suppressed',
  'agent/soft-cut-taken',
  'agent/abort-turn',
  'agent/abort-turn-decided',
  'agent/abort-turn-vetoed',
  'agent/abort-turn-draining',
  'agent/abort-turn-final',
  'agent-notify',
  'p4EscapeBlocks',
  'p5AbortDraining',
  'p5DescribeAbortContexts',
  'DSH_ABORT_TURN_HARD_BREAK',
  '}, { ignorable: true })',
]

// ─── compaction-basic 补丁块（item 4 熔断） ───────────────────────────────────
const COMPACTION_BLOCKS = [
  {
    name: 'p4-breaker-fields',
    find: L(
      '\tconstructor(ctx, config = {}) {',
      '\t\tsuper(ctx);',
      '\t\tthis.config = resolveConfig(config);',
      '\t\tif (this.config.auto) this._registerAutomaticCompaction();',
      '\t}',
    ),
    replace: L(
      '\tconstructor(ctx, config = {}) {',
      '\t\tsuper(ctx);',
      '\t\tthis.config = resolveConfig(config);',
      '\t\t/* @local-patch p4-compaction-breaker */',
      '\t\t// session id → 连续 dsh_compaction_refused 计数 / 熔断状态。',
      '\t\tthis.p4RefusedStreaks = new Map();',
      '\t\tthis.p4BreakerOpen = new Map();',
      '\t\t/* @local-patch-end */',
      '\t\tif (this.config.auto) this._registerAutomaticCompaction();',
      '\t}',
    ),
    // 2026-12-11 干净 clone Bug 1 自愈锚点：DSH-fix-compaction-settings.ps1 会把构造函数
    // 改写成 volatile 形态，删掉 `this.config = resolveConfig(config);`，原始 5 行锚点因此
    // 0 命中。DSH.ps1 已把 kernel-patches 提到该脚本之前（主修），此处兜底：volatile 改写
    // 已在场时改用 `if (this.config.auto)` 这行做锚点，把熔断字段插到它之前——与原始锚点的
    // 插入位置等价，于是两种改写产物可共存，即使顺序再次错也能自愈。
    volatileFind: L(
      '\t\tif (this.config.auto) this._registerAutomaticCompaction();',
    ),
    volatileReplace: L(
      '\t\t/* @local-patch p4-compaction-breaker */',
      '\t\t// session id → 连续 dsh_compaction_refused 计数 / 熔断状态。',
      '\t\tthis.p4RefusedStreaks = new Map();',
      '\t\tthis.p4BreakerOpen = new Map();',
      '\t\t/* @local-patch-end */',
      '\t\tif (this.config.auto) this._registerAutomaticCompaction();',
    ),
    // 版本分叉锚点（0.3.0 起）：构造函数在自动压缩注册之前新增了 answeredRoute 投影注册，
    // 且 config 访问已被 dsh-compaction-settings 的 volatility 补丁改写，原始锚点不再命中。
    // 语义不变：仍在 _registerAutomaticCompaction() 之前挂上熔断状态容器。
    variants: [
      {
        find: L(
          '\t\tthis.answeredRoute = this.ctx.sessionProjections.register(answeredRouteProjectionDefinition);',
          '\t\tif (this.config.auto) this._registerAutomaticCompaction();',
        ),
        replace: L(
          '\t\tthis.answeredRoute = this.ctx.sessionProjections.register(answeredRouteProjectionDefinition);',
          '\t\t/* @local-patch p4-compaction-breaker */',
          '\t\t// session id → 连续 dsh_compaction_refused 计数 / 熔断状态。',
          '\t\tthis.p4RefusedStreaks = new Map();',
          '\t\tthis.p4BreakerOpen = new Map();',
          '\t\t/* @local-patch-end */',
          '\t\tif (this.config.auto) this._registerAutomaticCompaction();',
        ),
      },
    ],
  },
  {
    name: 'p4-breaker-helper',
    // runtime upgrade pair (2026-10-11): upgrade old-patched files
    oldClose: `\t\t\t\t\t\ttrigger\n\t\t\t\t\t}).seq;`,
    newClose: `\t\t\t\t\t\ttrigger\n\t\t\t\t\t}, { ignorable: true }).seq;`,
    find: L(
      '\t/**',
      '\t* Compact for replayed step-boundary pressure or one provider-confirmed context',
    ),
    replace: L(
      '\t/* @local-patch p4-compaction-breaker */',
      '\t_isCompactionRefused(error) {',
      '\t\tlet current = error;',
      '\t\tfor (let depth = 0; current !== void 0 && current !== null && depth < 5; depth += 1) {',
      '\t\t\tconst message = current instanceof Error ? current.message : String(current);',
      '\t\t\tif (message.includes("dsh_compaction_refused")) return true;',
      '\t\t\tcurrent = current.cause;',
      '\t\t}',
      '\t\treturn false;',
      '\t}',
      '\t/**',
      '\t* P4 熔断包装：本会话熔断已打开 → 直接返回 null（pressure 路径继续 turn，',
      '\t* request-error 路径透传原错误）；否则执行 compactIfNeeded，失败链含',
      '\t* dsh_compaction_refused 时累加连续计数，达到 3 次打开熔断并落',
      '\t* compaction/breaker-open 事件（evidenceSeq 即该事件 seq）。',
      '\t*/',
      '\tasync guardedCompactIfNeeded(agent, trigger, signal) {',
      '\t\tconst sessionKey = agent.session.id;',
      '\t\tif (this.p4BreakerOpen.get(sessionKey) === true) return null;',
      '\t\ttry {',
      '\t\t\tconst result = await this.compactIfNeeded(agent, trigger, signal);',
      '\t\t\tif (result !== null) this.p4RefusedStreaks.delete(sessionKey);',
      '\t\t\treturn result;',
      '\t\t} catch (error) {',
      '\t\t\tif (!this._isCompactionRefused(error)) throw error;',
      '\t\t\tconst streak = (this.p4RefusedStreaks.get(sessionKey) ?? 0) + 1;',
      '\t\t\tthis.p4RefusedStreaks.set(sessionKey, streak);',
      '\t\t\tif (streak >= 3 && this.p4BreakerOpen.get(sessionKey) !== true) {',
      '\t\t\t\tthis.p4BreakerOpen.set(sessionKey, true);',
      '\t\t\t\tlet evidenceSeq;',
      '\t\t\t\ttry {',
      '\t\t\t\t\tevidenceSeq = agent.session.append("compaction/breaker-open", {',
      '\t\t\t\t\t\tcode: "dsh_compaction_refused",',
      '\t\t\t\t\t\tconsecutiveRefused: streak,',
      '\t\t\t\t\t\tthreshold: 3,',
      '\t\t\t\t\t\ttrigger',
      '\t\t\t\t\t}, { ignorable: true }).seq;',
      '\t\t\t\t} catch (appendError) {',
      '\t\t\t\t\tthis.ctx.logger.warn(`compaction-basic: could not record compaction/breaker-open: ${appendError instanceof Error ? appendError.message : String(appendError)}`);',
      '\t\t\t\t}',
      '\t\t\t\tthis.ctx.logger.warn(`compaction-basic: dsh_compaction_refused circuit breaker OPEN for session "${sessionKey}" after ${streak} consecutive refusals; compaction suppressed for this session (evidenceSeq: ${evidenceSeq})`);',
      '\t\t\t}',
      '\t\t\tthrow error;',
      '\t\t}',
      '\t}',
      '\t/* @local-patch-end */',
      '\t/**',
      '\t* Compact for replayed step-boundary pressure or one provider-confirmed context',
    ),
  },
  {
    name: 'p4-breaker-call-pressure',
    find: L('\t\t\t\tconst result = await this.compactIfNeeded(agent, "pressure", signal);'),
    replace: L('\t\t\t\tconst result = await this.guardedCompactIfNeeded(agent, "pressure", signal);'),
  },
  {
    name: 'p4-breaker-call-overflow',
    find: L('\t\t\t\tresult = await this.compactIfNeeded(agent, "context-overflow", signal);'),
    replace: L('\t\t\t\tresult = await this.guardedCompactIfNeeded(agent, "context-overflow", signal);'),
  },
]

const COMPACTION_VERIFY = [
  '/* @local-patch p4-compaction-breaker */',
  'guardedCompactIfNeeded',
  'compaction/breaker-open',
  '}, { ignorable: true }).seq',
]

// ─── dsh-tools 补丁块（item 6 deny 插件标识透传） ─────────────────────────────
const TOOLS_BLOCKS = [
  {
    name: 'p4-deny-plugin-info',
    find: L(
      '\t\t\tconst denialReason = decision.kind === "allow" ? this.guardReason(exec) : decision.reason;',
      '\t\t\tconst denialInfo = decision.kind === "deny" ? decision.info : void 0;',
      '\t\t\tif (denialReason !== void 0) return await next({',
      '\t\t\t\tkind: "post-result",',
      '\t\t\t\texec,',
      '\t\t\t\tresult: this.materializeFinalResult({',
      '\t\t\t\t\tcontent: [{',
      '\t\t\t\t\t\ttype: "text",',
      '\t\t\t\t\t\ttext: `Error: ${denialReason}`',
      '\t\t\t\t\t}],',
      '\t\t\t\t\tisError: true,',
      '\t\t\t\t\terror: {',
      '\t\t\t\t\t\tmessage: denialReason,',
      '\t\t\t\t\t\t...denialInfo === void 0 ? {} : { info: denialInfo }',
      '\t\t\t\t\t}',
      '\t\t\t\t})',
      '\t\t\t});',
    ),
    replace: L(
      '\t\t\t/* @local-patch p4-deny-plugin-info */',
      '\t\t\tconst denialReason = decision.kind === "allow" ? this.guardReason(exec) : decision.reason;',
      '\t\t\tconst denialInfo = decision.kind === "deny" ? decision.info : void 0;',
      '\t\t\tconst denialPlugin = decision.plugin ?? (denialInfo !== null && typeof denialInfo === "object" ? denialInfo.plugin : void 0);',
      // p4-denial-info-sanitize：剔除 undefined 值键，防插件 deny info 携带
      // undefined 使 materializeFinalResult 抛 losslessly JSON-serializable
      // TypeError、deny 文案被吞（step-governor G2 历史缺陷的内核侧兜底）。
      '\t\t\tconst isJsonSafeValue = (value) => value !== void 0;',
      '\t\t\tconst pickJsonSafeEntries = (infoObject) => infoObject === void 0 || infoObject === null || typeof infoObject !== "object" ? {} : Object.fromEntries(Object.entries(infoObject).filter(([, entryValue]) => isJsonSafeValue(entryValue)));',
      '\t\t\tconst denialErrorInfo = {',
      '\t\t\t\t...pickJsonSafeEntries(denialInfo),',
      '\t\t\t\t...(denialPlugin === void 0 ? {} : { plugin: denialPlugin })',
      '\t\t\t};',
      '\t\t\tif (denialReason !== void 0) return await next({',
      '\t\t\t\tkind: "post-result",',
      '\t\t\t\texec,',
      '\t\t\t\tresult: this.materializeFinalResult({',
      '\t\t\t\t\tcontent: [{',
      '\t\t\t\t\t\ttype: "text",',
      '\t\t\t\t\t\ttext: `Error: ${denialReason}`',
      '\t\t\t\t\t}],',
      '\t\t\t\t\tisError: true,',
      '\t\t\t\t\terror: {',
      '\t\t\t\t\t\tmessage: denialReason,',
      '\t\t\t\t\t\t...denialPlugin === void 0 && denialInfo === void 0 ? {} : { info: denialErrorInfo }',
      '\t\t\t\t\t}',
      '\t\t\t\t})',
      '\t\t\t});',
      '\t\t\t/* @local-patch-end */',
    ),
  },
]

const TOOLS_VERIFY = ['/* @local-patch p4-deny-plugin-info */', 'denialPlugin']

const KINDS = {
  'agent-loop': { dir: 'dsh-agent-loop', blocks: AGENT_LOOP_BLOCKS, verify: AGENT_LOOP_VERIFY },
  'compaction-basic': { dir: 'dsh-compaction-basic', blocks: COMPACTION_BLOCKS, verify: COMPACTION_VERIFY },
  'dsh-tools': { dir: 'dsh-tools', blocks: TOOLS_BLOCKS, verify: TOOLS_VERIFY },
}

function sha256(text) {
  return createHash('sha256').update(text).digest('hex')
}

function countOccurrences(text, needle) {
  let count = 0
  let index = 0
  while ((index = text.indexOf(needle, index)) !== -1) {
    count += 1
    index += needle.length
  }
  return count
}

/** Scan one .pnpm root for <entry>/node_modules/@deepseek-ai/<pkg>/lib/index.js candidates. */
function* candidatesUnder(root, pkgDir) {
  if (!existsSync(root)) return
  let entries
  try { entries = readdirSync(root) } catch { return }
  for (const entry of entries) {
    const candidate = join(root, entry, 'node_modules', '@deepseek-ai', pkgDir, 'lib', 'index.js')
    if (existsSync(candidate)) yield candidate
  }
}

function discover() {
  const byContent = new Map()
  for (const [kind, spec] of Object.entries(KINDS)) {
    for (const root of SEARCH_ROOTS) {
      for (const candidate of candidatesUnder(root, spec.dir)) {
        const text = readFileSync(candidate, 'utf8')
        const digest = sha256(text)
        const bucket = byContent.get(digest) ?? { kind, targets: [], text }
        bucket.targets.push(candidate)
        byContent.set(digest, bucket)
      }
    }
  }
  const found = []
  for (const bucket of byContent.values()) {
    const spec = KINDS[bucket.kind]
    found.push({
      kind: bucket.kind,
      version: readPkgVersion(bucket.targets[0]),
      targets: bucket.targets,
      text: bucket.text,
      spec,
    })
  }
  return found
}

function readPkgVersion(target) {
  try {
    const pkg = JSON.parse(readFileSync(join(dirname(target), '..', 'package.json'), 'utf8'))
    return pkg.version ?? 'unknown'
  } catch {
    return 'unknown'
  }
}

function syntaxCheck(file) {
  const result = spawnSync(process.execPath, ['--check', file], { encoding: 'utf8' })
  if (result.error) return `spawn failed: ${result.error.message}`
  if (result.status !== 0) return (result.stderr ?? '').trim() || `exit ${result.status}`
  return null
}

function appendHashLog(records) {
  mkdirSync(dirname(HASH_LOG), { recursive: true })
  let existing = []
  if (existsSync(HASH_LOG)) {
    try { existing = JSON.parse(readFileSync(HASH_LOG, 'utf8')) } catch { existing = [] }
  }
  existing.push(...records)
  writeFileSync(HASH_LOG, `${JSON.stringify(existing, null, 2)}\n`, 'utf8')
}

function resolveExplicitTargets(inputs) {
  const resolved = []
  for (const input of inputs) {
    const abs = isAbsolute(input) ? input : resolve(process.cwd(), input)
    const file = statSync(abs).isDirectory() ? join(abs, 'lib', 'index.js') : abs
    if (!existsSync(file)) throw new Error(`--target not found: ${abs}`)
    const text = readFileSync(file, 'utf8')
    const kind = Object.entries(KINDS).find(([, spec]) => spec.blocks.every((block) => text.includes(block.find)) || spec.verify.every((marker) => text.includes(marker)) || text.includes(spec.dir))?.[0]
    resolved.push({ file, text, kind: kind ?? 'agent-loop' })
  }
  return resolved
}

//
// Present markers: prove a block is applied even when its original anchor is gone.
const PRESENT_MARKERS = {
  // 2026-10-19: golden 内核的 p4-budget-policy 由旧 softcut port + p5 覆写共同引入，
  // marker 短串 "p4-budget-policy" 在文本中已稳定存在，作为 present 判定足够。
  'p4-budget-policy': 'p4-budget-policy',
  'p4-soft-cut-gate-notify': 'softCutGateNotified',
  'p4-soft-cut-ignore-upgrade': 'soft-cut-budget-exhausted',
  'p4-transition-decls': 'textStreamText',
  'p4-transition-accumulate': 'reasoningStreamText',
  'p4-transition-waterfall-payload': 'streams: {',
  'p4-abort-turn-consume': 'pendingAbortTurn',
  'p4-abort-turn-clear-on-turn-start': 'p4-abort-turn',
  'p4-helpers': 'createOutboundNotify',
  'p4-provide-agent-notify': 'provide("agent-notify"',
  'p4-escape-interrupted': 'p4EscapeBlocks(live.interruptedBlocks())',
  'p4-escape-cut-message': 'p4EscapeBlocks(keptBlocks)',
  'p4-escape-normal-message': 'p4EscapeBlocks(live.blocks())',
  'p4-transition-mode-const': 'DSH_TRANSITION_TEXT_MODE',
  'p4-breaker-fields': 'p4RefusedStreaks',
  'p4-breaker-helper': 'guardedCompactIfNeeded',
  'p4-breaker-call-pressure': 'guardedCompactIfNeeded(agent, "pressure"',
  'p4-breaker-call-overflow': 'guardedCompactIfNeeded(agent, "context-overflow"',
  'p4-deny-plugin-info': 'p4-deny-plugin-info',
  'p5-abort-env': 'DSH_ABORT_TURN_HARD_BREAK',
  'p5-exec-budget': 'p5-exec-budget',
  'p5-soft-cut-taken': 'p5-soft-cut-taken',
  'p5-sticky-exempt': 'p5AbortDraining',
  'p5-abort-turn': 'abort-turn-draining',
  // 2026-10-19: p6-blocked-reason 补丁的 find 锚点（原始 reject 四行）被 replace 完全改写后
  // 无残留，但补丁产物 `agent/turn-blocked` 事件名在文本中唯一且稳定，适合作为 present 判定。
  'p6-blocked-reason': 'agent/turn-blocked',
}

// find 锚点在 replace 后仍保留的块 → 重跑旧补丁文件时 count 仍为 1，须用"独有产物串"在
// count 前判已施加。仅 p4-transition-mode-const：锚点 //#endregion 保留，但完整 const 声明
// 行只由该块产出（更早块仅引用标识符，不含此声明行），故唯一且安全。
const SURVIVING_ANCHOR_SENTINELS = {
  'p4-transition-mode-const': 'const DSH_TRANSITION_TEXT_MODE = process.env.DSH_TRANSITION_TEXT_MODE === "merged" ? "merged" : "separateThreshold";',
  // 2026-10-19: p5-softcut-unlimited 覆写了 p4-budget-policy 的全部语义（decideSoftCutBudget
  // 恒 take、shouldShortCircuitSoftCut 恒 false），但 p4 原始 find 锚点四行文本仍在（p5 是
  // 增量覆写而非替换）。补丁器先 c===1 判定再 PRESENT_MARKER fallback，导致 p4 replace 在
  // p5 已在位时仍执行，把无限软切打回 p4 原版。用 p5 marker 作前置哨兵拦住。
  'p4-budget-policy': '/* @local-patch p5-softcut-unlimited */',
}

// 内核版本分叉（2026-11-27，宿主 0.2.2-rc.5）：
//   上游 0.2.2 已彻底移除 soft-cut 机制——agent-loop 里不再有 decideSoftCutBudget /
//   shouldShortCircuitSoftCut / phase.abortTurn / transition 流，"无限软切"由上游本身
//   满足，旧 P4/P5 补丁块在新内核上既无锚点也无语义。若仍按键重打，启动自检会在三份
//   agent-loop 上持续报 ANCHOR DRIFT（61 条），把真正的故障淹掉。
//   因此按目标文本自动识别：老内核照旧全量重打；新内核只保留仍然有效的
//   p6-blocked-reason（turn 静默中断原因保留 + agent/turn-blocked 事件）。
const NEW_KERNEL_AGENT_BLOCK_NAMES = new Set(['p6-blocked-reason'])
const NEW_KERNEL_AGENT_VERIFY = ['/* @local-patch p6-blocked-reason */', 'agent/turn-blocked']

function selectPatchPlan(kind, spec, text) {
  if (kind === 'agent-loop' && !text.includes('decideSoftCutBudget') && !text.includes('shouldShortCircuitSoftCut')) {
    return {
      blocks: spec.blocks.filter((block) => NEW_KERNEL_AGENT_BLOCK_NAMES.has(block.name)),
      verify: NEW_KERNEL_AGENT_VERIFY,
    }
  }
  // dsh-tools 0.2.2 起把 deny 判定/结果物料化整体拆到 lib/pipeline.js，deny 决策的 info
  // 原生透传到 result.error.info（`info: denialInfo`）。旧锚点所在的 lib/index.js 已不含
  // materializeFinalResult，p4-deny-plugin-info（含 undefined 键剔除）的语义由上游覆盖，
  // 不再重打；老内核（lib/index.js 内联 deny 构造）仍走原补丁路径。
  if (kind === 'dsh-tools' && !text.includes('materializeFinalResult')) {
    return { blocks: [], verify: [] }
  }
  return { blocks: spec.blocks, verify: spec.verify }
}

function planGroups(groups, mode) {
  let applied = 0
  let already = 0
  const records = []
  const failures = []
  for (const group of groups) {
    const { spec, version } = group
    for (const target of group.targets) {
      const text = readFileSync(target, 'utf8')
      const { blocks, verify } = selectPatchPlan(group.kind, spec, text)
      const verified = verify.every((marker) => text.includes(marker))
      if (verified) {
        already += 1
        console.log('[' + group.kind + '] already patched: ' + target)
        continue
      }
      let nextText = text
      const problems = []
      for (const block of blocks) {
        // 唯一需要"先于 count 判定已施加"的块：find 锚点在 replace 后仍保留（如 region 结束
        // 注释 //#endregion），对旧补丁文件重跑时 count 仍为 1，会重复插入。@local-patch 特性
        // 标记可能被多个块共用（p4-transition-mode 被 4 块共用），故这里用每块独有的产物串作
        // 哨兵（SURVIVING_ANCHOR_SENTINELS），不能用通用标记。
        const survivingSentinel = SURVIVING_ANCHOR_SENTINELS[block.name]
        if (survivingSentinel !== void 0 && nextText.includes(survivingSentinel)) {
          if (block.oldClose && nextText.includes(block.oldClose)) nextText = nextText.split(block.oldClose).join(block.newClose)
          continue
        }
        const c = countOccurrences(nextText, block.find)
        // 先于 replace 判定已施加：增量补丁（p5-abort-env 等）的 replace 第一行就是 find 本身，
        // replace 后 find count 仍为 1，每次跑都会重复插入导致 SyntaxError（如 HARD_BREAK 重复声明）。
        // 故无论 c 是否为 1，都先查 PRESENT_MARKER——marker 命中则跳过，不盲目 replace。
        const marker = PRESENT_MARKERS[block.name]
        if (marker && nextText.includes(marker)) {
          if (block.oldClose && nextText.includes(block.oldClose)) nextText = nextText.split(block.oldClose).join(block.newClose)
          continue
        }
        if (c === 1) { nextText = nextText.replace(block.find, block.replace); continue }
        // 版本分叉锚点：同一语义在上游结构调整后可能换了上下文，按顺序取第一个唯一命中的变体。
        if (block.variants !== void 0) {
          const variant = block.variants.find((item) => countOccurrences(nextText, item.find) === 1)
          if (variant !== void 0) { nextText = nextText.replace(variant.find, variant.replace); continue }
        }
        // 变体锚点自愈（2026-12-11）：主锚点 0 命中、且该补丁声明了 volatileFind 时，
        // 说明构造函数已被 DSH-fix-compaction-settings.ps1 改写（`this.config = resolveConfig`
        // 那行被删）。此时用变体锚点插入同样内容，避免整组判失败后留一条日志了事。
        if (c === 0 && block.volatileFind !== void 0) {
          const cv = countOccurrences(nextText, block.volatileFind)
          if (cv === 1) {
            nextText = nextText.replace(block.volatileFind, block.volatileReplace)
            console.log('  [heal] ' + block.name + ': pristine anchor gone (volatile rewrite present), applied via variant anchor')
            continue
          }
          problems.push(block.name + ': find matched ' + c + ' time(s) and variant anchor matched ' + cv + ' time(s) (expected 1)')
          continue
        }
        // 锚点已被消费（c!==1）且 marker 也不在 → 真·漂移。
        const marker2 = PRESENT_MARKERS[block.name]
        problems.push(block.name + ': find matched ' + c + ' time(s), no present marker')
      }
      if (problems.length > 0) {
        failures.push({ target, kind: group.kind, problems })
        console.error('[' + group.kind + '] ANCHOR DRIFT: ' + target)
        for (const p of problems) console.error('  - ' + p)
        continue
      }
      if (mode === 'verify') {
        failures.push({ target, kind: group.kind, problems: ['verify: patch markers missing'] })
        console.error('[' + group.kind + '] VERIFY FAILED (not patched): ' + target)
        continue
      }
      if (nextText === text) {
        failures.push({ target, kind: group.kind, problems: ['verify markers missing but no change possible'] })
        console.error('[' + group.kind + '] STALE VERIFY MARKERS: ' + target)
        continue
      }
      const backup = target + '.orig-' + version
      if (!existsSync(backup)) copyFileSync(target, backup)
      writeFileSync(target, nextText, 'utf8')
      const syntaxError = syntaxCheck(target)
      if (syntaxError !== null) {
        copyFileSync(backup, target)
        failures.push({ target, kind: group.kind, problems: ['node --check failed (restored backup): ' + syntaxError] })
        console.error('[' + group.kind + '] SYNTAX CHECK FAILED (backup restored): ' + target + '\n  ' + syntaxError)
        continue
      }
      const after = readFileSync(target, 'utf8')
      const missing = verify.filter((marker) => !after.includes(marker))
      if (missing.length > 0) {
        copyFileSync(backup, target)
        failures.push({ target, kind: group.kind, problems: ['post-write verify missing: ' + missing.join(', ') + ' (backup restored)'] })
        console.error('[' + group.kind + '] POST-WRITE VERIFY FAILED (backup restored): ' + target)
        continue
      }
      applied += 1
      records.push({ kind: group.kind, target, version, backup, beforeSha256: sha256(text), afterSha256: sha256(after), at: new Date().toISOString(), result: 'applied' })
      console.log('[' + group.kind + '] patched: ' + target + '\n  backup: ' + backup + '\n  ' + sha256(text) + '\n  -> ' + sha256(after))
    }
  }
  if (records.length > 0) appendHashLog(records)
  return { applied, already, failures }
}
function main() {
  const args = process.argv.slice(2)
  let mode = 'apply'
  const targets = []
  for (const arg of args) {
    if (arg === 'apply' || arg === 'verify') mode = arg
    else if (arg === '--yes') continue
    else if (arg === '--target') targets.push(null)
    else if (targets.length > 0 && targets[targets.length - 1] === null) targets[targets.length - 1] = arg
    else throw new Error(`unknown argument: ${arg} (usage: apply|verify [--yes] [--target <path>]...)`)
  }
  if (targets.some((target) => target === null)) throw new Error('--target requires a value')
  const groups = targets.length > 0
    ? resolveExplicitTargets(targets).map((entry) => ({
        kind: entry.kind,
        version: readPkgVersion(entry.file),
        targets: [entry.file],
        text: entry.text,
        spec: KINDS[entry.kind],
      }))
    : discover()
  if (groups.length === 0) {
    console.error('no matching installed copies found under search roots')
    process.exit(3)
  }
  console.log(`mode=${mode} groups=${groups.length} targets=${groups.reduce((sum, group) => sum + group.targets.length, 0)}`)
  const { applied, already, failures } = planGroups(groups, mode)
  console.log(`summary: applied=${applied} already=${already} failures=${failures.length}`)
  if (failures.length > 0) process.exit(2)
  process.exit(0)
}

try {
  main()
} catch (error) {
  console.error(error instanceof Error ? error.message : error)
  process.exit(error.message?.startsWith('--target') || error.message?.startsWith('unknown argument') ? 64 : 1)
}
