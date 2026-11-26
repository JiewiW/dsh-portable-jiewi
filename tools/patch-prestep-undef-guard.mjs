#!/usr/bin/env node
/**
 * patch-prestep-undef-guard.mjs — 幂等地给 dsh-agent-loop 内核打 pre-step/request 未定义守卫补丁。
 *
 * 背景：某个 agent/pre-step（或 agent/request）waterfall 监听器若未 return next() 的决策
 * （async 漏 return / 竞态），waterfall 会 resolve 成 undefined；内核随后裸读 decision.kind
 * 抛 "Cannot read properties of undefined (reading 'kind')"，turn 以 code:"UNKNOWN" 硬失败、
 * 会话僵死（2026-10-12 session-980b2795 事故）。补丁在 waterfall 后 fail-open 回退默认决策。
 *
 * 用法：
 *   node patch-prestep-undef-guard.mjs [file.js ...]
 *   不传参数时，修补两个已知位置：
 *     - 运行副本  %USERPROFILE%\.dsh\profiles\node_modules\@deepseek-ai\dsh-agent-loop\lib\index.js
 *     - 开发副本  D:\dsh\node_modules\@deepseek-ai\dsh-agent-loop\lib\index.js
 *
 * 退出码：0=已就绪（含原本就已打补丁）；2=锚点漂移（拒绝写入）；3=目标文件不存在。
 */
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFileSync } from "node:child_process";

const MARKER = "@local-patch pre-step-undef-guard";
const T = "\t";

const defaultTargets = [
	path.join(os.homedir(), ".dsh", "profiles", "node_modules", "@deepseek-ai", "dsh-agent-loop", "lib", "index.js"),
	"D:\\dsh\\node_modules\\@deepseek-ai\\dsh-agent-loop\\lib\\index.js"
];

const targets = process.argv.slice(2).length > 0 ? process.argv.slice(2) : defaultTargets;

/** 精确锚点：pre-step waterfall 结束到裸读 decision.kind 之前。 */
const PRE_ANCHOR =
	[
		`${T}${T}const decision = await this.dispatch.waterfall("agent/pre-step", {`,
		`${T}${T}${T}messages: claimed,`,
		`${T}${T}${T}...position,`,
		`${T}${T}${T}signal`,
		`${T}${T}}, () => Promise.resolve({`,
		`${T}${T}${T}kind: "enter",`,
		`${T}${T}${T}messages: context === void 0 ? claimed : [...claimed, context]`,
		`${T}${T}}));`,
		`${T}${T}signal.throwIfAborted();`,
		`${T}${T}if (decision.kind === "reject") return decision;`
	].join("\n");

const PRE_REPLACEMENT =
	[
		`${T}${T}let decision = await this.dispatch.waterfall("agent/pre-step", {`,
		`${T}${T}${T}messages: claimed,`,
		`${T}${T}${T}...position,`,
		`${T}${T}${T}signal`,
		`${T}${T}}, () => Promise.resolve({`,
		`${T}${T}${T}kind: "enter",`,
		`${T}${T}${T}messages: context === void 0 ? claimed : [...claimed, context]`,
		`${T}${T}}));`,
		`${T}${T}signal.throwIfAborted();`,
		`${T}${T}/* ${MARKER} (2026-10-12):`,
		`${T}${T}${T}   pre-step 监听器漏 return 决策时 waterfall resolve undefined；fail-open 回退默认 enter。 */`,
		`${T}${T}if (decision === null || decision === void 0) {`,
		`${T}${T}${T}this.ctx.logger?.warn?.(\`agent "\${this.id}": agent/pre-step waterfall resolved to \${String(decision)} (a listener returned no decision); failing open with the default "enter" decision\`);`,
		`${T}${T}${T}decision = {`,
		`${T}${T}${T}${T}kind: "enter",`,
		`${T}${T}${T}${T}messages: context === void 0 ? claimed : [...claimed, context]`,
		`${T}${T}${T}};`,
		`${T}${T}}`,
		`${T}${T}if (decision.kind === "reject") return decision;`
	].join("\n");

/** 精确锚点：agent/request waterfall 结束到裸读 proposedConfig.provider 之前。 */
const REQ_ANCHOR =
	[
		`${T}${T}const proposedConfig = await this.dispatch.waterfall("agent/request", {`,
		`${T}${T}${T}turn,`,
		`${T}${T}${T}step,`,
		`${T}${T}${T}signal`,
		`${T}${T}}, () => Promise.resolve(seedConfig));`,
		`${T}${T}signal.throwIfAborted();`,
		`${T}${T}if (!proposedConfig.provider || !proposedConfig.model) throw new Error(\`agent "\${this.id}" has no provider/model: set AgentOptions.provider and AgentOptions.model or supply both via the agent/request waterfall\`);`
	].join("\n");

const REQ_REPLACEMENT =
	[
		`${T}${T}let proposedConfig = await this.dispatch.waterfall("agent/request", {`,
		`${T}${T}${T}turn,`,
		`${T}${T}${T}step,`,
		`${T}${T}${T}signal`,
		`${T}${T}}, () => Promise.resolve(seedConfig));`,
		`${T}${T}signal.throwIfAborted();`,
		`${T}${T}/* ${MARKER} (2026-10-12): request 监听器漏 return 时回退 seedConfig。 */`,
		`${T}${T}if (proposedConfig === null || proposedConfig === void 0) {`,
		`${T}${T}${T}this.ctx.logger?.warn?.(\`agent "\${this.id}": agent/request waterfall resolved to \${String(proposedConfig)} (a listener returned no config); failing open with seedConfig\`);`,
		`${T}${T}${T}proposedConfig = seedConfig;`,
		`${T}${T}}`,
		`${T}${T}if (!proposedConfig.provider || !proposedConfig.model) throw new Error(\`agent "\${this.id}" has no provider/model: set AgentOptions.provider and AgentOptions.model or supply both via the agent/request waterfall\`);`
	].join("\n");

function occurrences(haystack, needle) {
	let count = 0;
	let idx = haystack.indexOf(needle);
	while (idx !== -1) {
		count++;
		idx = haystack.indexOf(needle, idx + 1);
	}
	return count;
}

let worstExit = 0;

for (const file of targets) {
	if (!fs.existsSync(file)) {
		console.error(`[skip] 文件不存在: ${file}`);
		worstExit = Math.max(worstExit, 3);
		continue;
	}
	let src = fs.readFileSync(file, "utf8");
	const already = src.includes(MARKER);
	if (already) {
		// 两个守卫随同一标记一起落地；已带标记即视为就绪，避免注释文本差异导致锚点误报。
		console.log(`[ready]   ${file}（补丁已在）`);
		continue;
	}
	let patched = false;

	for (const [name, anchor, replacement] of [
		["pre-step", PRE_ANCHOR, PRE_REPLACEMENT],
		["request", REQ_ANCHOR, REQ_REPLACEMENT]
	]) {
		if (src.includes(replacement)) continue; // 该锚点已打
		const hits = occurrences(src, anchor);
		if (hits !== 1) {
			console.error(`[anchor-drift] ${file} :: ${name} 锚点命中 ${hits} 次（期望 1），拒绝写入。`);
			worstExit = Math.max(worstExit, 2);
			continue;
		}
		src = src.replace(anchor, replacement);
		patched = true;
	}

	if (worstExit === 2) {
		console.error(`[abort] 锚点漂移，未写回: ${file}`);
		continue;
	}

	if (patched) {
		const backup = `${file}.bak-pre-undef-guard-20261012`;
		if (!fs.existsSync(backup)) fs.copyFileSync(file, backup);
		fs.writeFileSync(file, src, "utf8");
		try {
			execFileSync(process.execPath, ["--check", file], { stdio: "pipe" });
		} catch (error) {
			fs.copyFileSync(backup, file);
			console.error(`[syntax-error] node --check 失败，已回滚 ${file}: ${error.stderr?.toString() ?? error.message}`);
			worstExit = Math.max(worstExit, 2);
			continue;
		}
		console.log(`[patched] ${file}${already ? "（补齐缺失锚点）" : ""}`);
	} else {
		console.log(`[ready]   ${file}（补丁已在）`);
	}
}

process.exit(worstExit);
