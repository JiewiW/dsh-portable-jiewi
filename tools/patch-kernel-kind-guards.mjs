#!/usr/bin/env node
// patch-kernel-kind-guards.mjs —— 内核 .kind 安全守卫（跨平台版）
//
// 对应 Windows 侧 tools/patch-kernel-kind-guards.ps1，改用 Node 实现，
// 因此 Windows / Linux / macOS 都能直接跑，不再需要 PowerShell。
//
// 修的是什么：
//   Bug A — abortedCancelCause() 在 signal.reason 为 undefined 时读 cause.kind 崩溃
//   Bug B — preStep() 的 decision.kind 无 guard，waterfall 返回坏值时 TypeError
//   Bug C — turn() catch 里只有调试 console.error，真出问题时无线索落盘
//
// 三处都按「锚点式」改写：每个锚点必须恰好命中 1 次，否则整批拒绝、零写入。
// 幂等：文件里已有 `/* @local-patch kernel-kind-guards */` marker 则直接跳过。
//
// Usage:
//   node tools/patch-kernel-kind-guards.mjs check  [--target <lib/index.js>]
//   node tools/patch-kernel-kind-guards.mjs apply  [--target <lib/index.js>] [--yes]
//   node tools/patch-kernel-kind-guards.mjs revert [--target <lib/index.js>]
//
// Exit: 0 成功/已应用/已回滚；1 未应用（check 模式）；2 锚点漂移/写后校验失败；3 未找到内核；64 用法错误。
import { spawnSync } from 'node:child_process';
import { copyFileSync, existsSync, readFileSync, readdirSync, statSync, unlinkSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import os from 'node:os';

const MARKER = '/* @local-patch kernel-kind-guards */';
const BAK_SUFFIX = '.bak-kind-guards';

function die(code, msg) {
	console.error(msg);
	process.exit(code);
}

// ------------------------------------------------------------------ 目标定位 ---
function resolveTarget(explicit) {
	if (explicit) {
		let p = resolve(explicit);
		if (existsSync(p) && statSync(p).isDirectory()) p = join(p, 'lib', 'index.js');
		if (!existsSync(p)) die(3, '[kind-guards] 未找到目标文件: ' + p);
		return p;
	}
	if (process.env.KIND_GUARDS_TARGET) {
		let p = resolve(process.env.KIND_GUARDS_TARGET);
		if (existsSync(p) && statSync(p).isDirectory()) p = join(p, 'lib', 'index.js');
		if (!existsSync(p)) die(3, '[kind-guards] KIND_GUARDS_TARGET 不存在: ' + p);
		return p;
	}
	// 自动定位：优先当前工作区的 node_modules/.pnpm，其次 ~/.dsh/profiles/*/node_modules/.pnpm。
	// pnpm 内容寻址目录每次升级都变，所以运行时重解析而不是写死。
	const roots = [
		join(process.cwd(), 'node_modules', '.pnpm'),
		join(process.cwd(), 'node_modules'),
	];
	// 补上 ~/.dsh/profiles/* 下的各 profile（web / web-align 等都可能装内核）
	const profilesDir = join(os.homedir(), '.dsh', 'profiles');
	if (existsSync(profilesDir)) {
		try {
			for (const e of readdirSync(profilesDir, { withFileTypes: true })) {
				if (!e.isDirectory()) continue;
				roots.push(join(profilesDir, e.name, 'node_modules', '.pnpm'));
				roots.push(join(profilesDir, e.name, 'node_modules'));
			}
		} catch { }
	}

	const cand = (base) => join(base, '@deepseek-ai', 'dsh-agent-loop', 'lib', 'index.js');

	for (const root of roots) {
		if (!existsSync(root)) continue;
		let found = null;
		try {
			const walk = (d, depth) => {
				if (depth > 6 || found) return;
				for (const e of readdirSync(d, { withFileTypes: true })) {
					if (!e.isDirectory()) continue;
					const full = join(d, e.name);
					// pnpm 目录名两种形态都要认：
					//   @deepseek-ai+dsh-agent-loop@0.2.2-rc.5_<hash>
					//   @deepseek-ai+dsh-agent-loop_<hash>      （peer 依赖复杂时省略版本段）
					if (e.name.startsWith('@deepseek-ai+dsh-agent-loop@')
						|| e.name.startsWith('@deepseek-ai+dsh-agent-loop_')) {
						const c = join(full, 'node_modules', '@deepseek-ai', 'dsh-agent-loop', 'lib', 'index.js');
						if (existsSync(c)) { found = c; return; }
					}
					walk(full, depth + 1);
				}
			};
			walk(root, 0);
		} catch { }
		if (found) return found;
		// 非 pnpm 布局（hoisted / npm 平铺）
		const flat = cand(root);
		if (existsSync(flat)) return flat;
	}
	die(3, '[kind-guards] 未能自动定位 dsh-agent-loop/lib/index.js；请用 --target 或 KIND_GUARDS_TARGET 指定。');
}

// ------------------------------------------------------------------ 锚点定义 ---
// 每个条目：name / find（字符串数组，按行拼接，制表符缩进）/ repl。
// find 用 \t 表示缩进，与内核源码一致（内核用 tab 缩进）。

const T = (n) => '\t'.repeat(n);

const BLOCKS = [];

// Bug A：abortedCancelCause 的 cause 空值守卫
BLOCKS.push({
	name: 'abortedCancelCause-null-guard',
	find: [
		'function abortedCancelCause(signal) {',
		T(1) + 'if (!signal.aborted) return void 0;',
		T(1) + 'const cause = signal.reason;',
		T(1) + 'switch (cause.kind) {',
	].join('\n'),
	repl: [
		'function abortedCancelCause(signal) {',
		T(1) + 'if (!signal.aborted) return void 0;',
		T(1) + 'const cause = signal.reason;',
		T(1) + 'if (cause === void 0) return void 0;',
		T(1) + 'switch (cause.kind) {',
	].join('\n'),
});

// Bug B：preStep() decision.kind 生产级守卫
// 注意：锚点必须与 0.2.2-rc.5 registry 原版逐字符一致。该版本里 waterfall 的
// 第二参数是函数体（不是 Promise.resolve 字面量），且带 modelSelection: selection。
const PRE_STEP_HEAD = [
	T(3) + 'const decision = await this.dispatch.waterfall("agent/pre-step", {',
	T(4) + 'messages: claimed,',
	T(4) + '...position,',
	T(4) + 'signal,',
	T(4) + 'modelSelection: selection',
	T(3) + '}, () => {',
	T(4) + 'const sections = renderContextSections(assembly);',
	T(4) + 'const context = this.runtimeContext.project(sections);',
	T(4) + 'return Promise.resolve({',
	T(5) + 'kind: "enter",',
	T(5) + 'messages: context === void 0 ? claimed : [...claimed, context]',
	T(4) + '});',
	T(3) + '});',
	T(3) + 'signal.throwIfAborted();',
].join('\n');

const PRE_STEP_GUARD = [
	T(3) + 'if (typeof decision !== "object" || decision === null || typeof decision.kind !== "string") {',
	T(4) + 'console.warn(\'[kernel-kind-guards] preStep() decision malformed\', { kind: decision?.kind, decision });',
	T(4) + 'toolSet.dispose();',
	T(4) + 'return { kind: "reject", reason: "pre-step decision malformed: waterfall returned no kind", code: "MALFORMED_DECISION" };',
	T(3) + '}',
	T(3) + 'if (decision.kind === "reject") {',
	T(4) + 'toolSet.dispose();',
	T(4) + 'return decision;',
	T(3) + '}',
].join('\n');

// 形态 1：原始干净态（0.2.2-rc.5 registry 原版）
BLOCKS.push({
	name: 'preStep-decision-guard',
	find: PRE_STEP_HEAD + '\n' + T(3) + 'if (decision.kind === "reject") {\n' + T(4) + 'toolSet.dispose();\n' + T(4) + 'return decision;\n' + T(3) + '}',
	repl: PRE_STEP_HEAD + '\n' + PRE_STEP_GUARD,
});

// 形态 2：曾被旧调试 patch 改过（带 DEBUG console.log）
BLOCKS.push({
	name: 'preStep-decision-guard(from-debug)',
	find: PRE_STEP_HEAD
		+ '\n' + T(2) + 'console.log(\'[DEBUG] pre-step waterfall done, decision kind=\' + (decision?.kind ?? \'NULL/UNDEFINED\') + \' type=\' + typeof decision);'
		+ '\n' + T(2) + 'signal.throwIfAborted();'
		+ '\n' + T(2) + 'if (decision === void 0 || decision === null) {'
		+ '\n' + T(3) + 'throw new Error(\'preStep() decision is \' + JSON.stringify(decision));'
		+ '\n' + T(2) + '}'
		+ '\n' + T(2) + 'if (decision.kind === "reject") return decision;',
	repl: PRE_STEP_HEAD + '\n' + PRE_STEP_GUARD,
});

// 形态 3：0.3.0-rc.1 起 preStep() 里 toolSet 改名为 toolStep，
// reject 分支也简化成单行 `if (decision.kind === "reject") return decision;`，
// 原来的 `toolSet.dispose();` 整段不存在了。
// 已核对 dsh-tools@0.3 的 ToolStep 类只有 capture / declarations / declares，
// 没有 dispose 或等价释放方法，所以 0.3.0 守卫里不做任何释放调用。
const PRE_STEP_HEAD_030 = [
	T(2) + 'const decision = await this.dispatch.waterfall("agent/pre-step", {',
	T(3) + 'messages: claimed,',
	T(3) + '...position,',
	T(3) + 'signal,',
	T(3) + 'modelSelection: selection',
	T(2) + '}, () => {',
	T(3) + 'const sections = renderContextSections(assembly);',
	T(3) + 'const context = this.runtimeContext.project(sections);',
	T(3) + 'return Promise.resolve({',
	T(4) + 'kind: "enter",',
	T(4) + 'messages: context === void 0 ? claimed : [...claimed, context]',
	T(3) + '});',
	T(2) + '});',
	T(2) + 'signal.throwIfAborted();',
].join('\n');

const PRE_STEP_GUARD_030 = [
	T(2) + 'if (typeof decision !== "object" || decision === null || typeof decision.kind !== "string") {',
	T(3) + 'console.warn(\'[kernel-kind-guards] preStep() decision malformed\', { kind: decision?.kind, decision });',
	T(3) + 'return { kind: "reject", reason: "pre-step decision malformed: waterfall returned no kind", code: "MALFORMED_DECISION" };',
	T(2) + '}',
	T(2) + 'if (decision.kind === "reject") return decision;',
].join('\n');

// 形态 3：0.3.0-rc.1 干净态（preStep 体缩进 2 个 tab，reject 单行返回）
BLOCKS.push({
	name: 'preStep-decision-guard(from-030)',
	find: PRE_STEP_HEAD_030 + '\n' + T(2) + 'if (decision.kind === "reject") return decision;',
	repl: PRE_STEP_HEAD_030 + '\n' + PRE_STEP_GUARD_030,
});

// Bug C：turn() catch 里加生产落盘
// 0.2.2-rc.5 原版实际缩进是 2 个 tab（catch 在 step 循环内），不是 1 个。
// 0.3.0-rc.1 的 turn() catch 缩进与上下文未变（`} catch (error) {` 之后紧跟
// `const cause = abortedCancelCause(signal);`），所以两个 Bug C 形态直接复用。
const CATCH_REPL = [
	T(2) + '} catch (error) {',
	T(3) + MARKER,
	T(3) + 'try {',
	T(4) + 'if (error instanceof TypeError && /reading \'kind\'/.test(error.message)) {',
	T(5) + 'const fs = await import("node:fs");',
	T(5) + 'const path = await import("node:path");',
	T(5) + 'const logsDir = path.join(process.env.DSH_HOME || process.cwd(), "logs");',
	T(5) + 'try { fs.mkdirSync(logsDir, { recursive: true }); } catch {}',
	T(5) + 'const logFile = path.join(logsDir, "kind-warning-" + new Date().toISOString().replace(/[:.]/g, "-") + ".log");',
	T(5) + 'fs.appendFileSync(logFile, JSON.stringify({',
	T(6) + 'ts: new Date().toISOString(),',
	T(6) + 'turn, step: phase.step, target,',
	T(6) + 'message: error.message,',
	T(6) + 'stack: error.stack?.split("\\n").slice(0, 8),',
	T(6) + 'signalAborted: signal.aborted,',
	T(6) + 'signalReason: String(signal.reason),',
	T(5) + '}, null, 2) + "\\n");',
	T(5) + 'console.error(\'[kernel-kind-guards] TypeError logged to\', logFile);',
	T(4) + '}',
	T(3) + '} catch {}',
	T(3) + 'const cause = abortedCancelCause(signal);',
].join('\n');

BLOCKS.push({
	name: 'turn-catch-warning-log(clean)',
	find: [T(2) + '} catch (error) {', T(3) + 'const cause = abortedCancelCause(signal);'].join('\n'),
	repl: CATCH_REPL,
});

BLOCKS.push({
	name: 'turn-catch-warning-log(from-debug)',
	find: [
		T(1) + '} catch (error) {',
		T(2) + 'console.error(\'[DEBUG] turn() CAUGHT error:\', error?.message);',
		T(2) + 'console.error(\'[DEBUG] stack top:\', error?.stack?.split(\'\\n\').slice(0, 8).join(\'\\n\'));',
		T(2) + 'console.error(\'[DEBUG] signal.aborted=\', signal.aborted, \'signal.reason=\', signal.reason);',
		T(2) + 'const cause = abortedCancelCause(signal);',
	].join('\n'),
	repl: CATCH_REPL,
});

// ------------------------------------------------------------------ 工具函数 ---
function countOccurrences(hay, needle) {
	if (!needle) return 0;
	let n = 0, i = 0;
	for (;;) {
		const j = hay.indexOf(needle, i);
		if (j === -1) break;
		n += 1;
		i = j + needle.length;
	}
	return n;
}

function syntaxCheck(file, text) {
	const r = spawnSync(process.execPath, ['--check', file], {
		encoding: 'utf8',
		env: { ...process.env, NODE_OPTIONS: '' },
	});
	if (r.status === 0) return { ok: true };
	// --check 读的是磁盘文件，这里已经写过盘才有效；先临时写入再回滚由调用方负责
	return { ok: r.status === 0, detail: (r.stderr || '').trim() };
}

// 真正校验候选内容：写到临时 .mjs 文件再 --check
// 注意：node --check 按扩展名判断解析方式，.tmp 会报 ERR_UNKNOWN_FILE_EXTENSION，
// 所以临时文件必须用 .mjs 后缀。
function checkCandidate(original, next) {
	const tmp = original + '.kind-guards-check.mjs';
	try {
		writeFileSync(tmp, next, 'utf8');
		const r = spawnSync(process.execPath, ['--check', tmp], { encoding: 'utf8' });
		return { ok: r.status === 0, detail: (r.stderr || '').trim() };
	} finally {
		try { unlinkSync(tmp); } catch { }
	}
}

// ------------------------------------------------------------------ 主流程 ---
function main() {
	const argv = process.argv.slice(2);
	const mode = argv[0];
	if (!['check', 'apply', 'revert'].includes(mode)) {
		console.error('用法: node tools/patch-kernel-kind-guards.mjs <check|apply|revert> [--target <lib/index.js>] [--yes]');
		process.exit(64);
	}
	let explicit = null;
	const ti = argv.indexOf('--target');
	if (ti !== -1) explicit = argv[ti + 1];
	const yes = argv.includes('--yes');

	const target = resolveTarget(explicit);
	const bak = target + BAK_SUFFIX;

	if (mode === 'revert') {
		if (!existsSync(bak)) die(2, '[kind-guards] 没有备份文件，无法回滚: ' + bak);
		copyFileSync(bak, target);
		console.log('[kind-guards] ✓ 已回滚: ' + target);
		return;
	}

	const text = readFileSync(target, 'utf8');
	const hasMarker = text.includes(MARKER);

	if (mode === 'check') {
		if (hasMarker) {
			console.log('[kind-guards] 移植状态: 已应用 ✓');
			console.log('[kind-guards] 目标: ' + target);
			process.exit(0);
		}
		console.log('[kind-guards] 移植状态: 未应用');
		console.log('[kind-guards] 目标: ' + target);
		process.exit(1);
	}

	// apply
	if (hasMarker) {
		console.log('[kind-guards] ✓ 已处于守卫状态（幂等跳过）: ' + target);
		return;
	}
	if (!yes) {
		console.error('[kind-guards] 将改写内核文件，请加 --yes 确认。目标: ' + target);
		process.exit(64);
	}

	let next = text;
	const applied = [];
	const problems = [];

	// 按 name 前缀取同一处 Bug 的所有形态（0.2.2 原版 / 旧调试态 / 0.3.0 起的新写法）
	const variants = (prefix) => BLOCKS.filter((b) => b.name.startsWith(prefix));

	// Bug A：必须命中
	{
		const b = BLOCKS[0];
		const hits = countOccurrences(next, b.find);
		if (hits === 1) {
			next = next.replace(b.find, b.repl);
			applied.push(b.name);
		} else if (hits === 0 && next.includes(T(1) + 'if (cause === void 0) return void 0;')) {
			applied.push(b.name + '（已存在）');
		} else {
			problems.push(`${b.name}: 锚点命中 ${hits} 次（应为 1）`);
		}
	}

	// Bug B：多种形态任一命中即可（0.2.2 原版 / 旧调试态 / 0.3.0 起的新写法）
	{
		let done = false;
		for (const b of variants('preStep-decision-guard')) {
			const hits = countOccurrences(next, b.find);
			if (hits === 1) {
				next = next.replace(b.find, b.repl);
				applied.push(b.name);
				done = true;
				break;
			}
		}
		if (!done) {
			if (next.includes('MALFORMED_DECISION')) applied.push('preStep-decision-guard（已存在）');
			else problems.push('preStep-decision-guard: 所有形态均未命中');
		}
	}

	// Bug C：两种形态二选一
	{
		let done = false;
		for (const b of variants('turn-catch-warning-log')) {
			const hits = countOccurrences(next, b.find);
			if (hits === 1) {
				next = next.replace(b.find, b.repl);
				applied.push(b.name);
				done = true;
				break;
			}
		}
		if (!done) problems.push('turn-catch-warning-log: 两种形态均未命中');
	}

	if (problems.length > 0) {
		console.error('[kind-guards] 拒绝改写，零写入：');
		for (const p of problems) console.error('  - ' + p);
		process.exit(2);
	}

	// 若 Bug C 未写入 marker，补到文件头，保证幂等判定可靠
	if (!next.includes(MARKER)) {
		next = MARKER + '\n' + next;
	}

	// 写后语法校验
	const chk = checkCandidate(target, next);
	if (!chk.ok) {
		console.error('[kind-guards] 打补丁后语法错误，已放弃写入：\n' + chk.detail);
		process.exit(2);
	}

	// 备份（只在首次）
	if (!existsSync(bak)) {
		copyFileSync(target, bak);
		console.log('[kind-guards] 备份: ' + bak);
	}
	writeFileSync(target, next, 'utf8');
	console.log('[kind-guards] ✓ .kind 守卫移植完成: ' + target);
	console.log('[kind-guards]   应用: ' + applied.join(', '));
	console.log('[kind-guards]   重启 DSH 后生效。');
}

main();
