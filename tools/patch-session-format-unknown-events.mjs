// 幂等补丁：让「插件写的未知事件类型」在会话读取时按 ignorable 处理。
//
// 根因：内核只认识 KNOWN_SESSION_EVENT_TYPES 里的类型；插件（cot-anchor 的 trace/* 等）
// 事件天然不在表内，历史写入时又没带 ignorable 字段。读取侧有两道闸会直接拒绝整条日志：
//   1) dsh-session-persistence  validateStoredEvents()
//      → SessionFormatUnsupportedError: contains event type "trace/scan" ... refusing to interpret the log
//   2) dsh-session-format-v3-to-v4  restoreReleasedV4Artifact()（迁移路径）
//      → SessionFormatUnsupportedMigrationError: format v4 contains unknown event type ...
// 任一触发都会让会话 resume 失败（api-session-controller 报 gateway/internal），
// auto-memory 的「记忆中枢」会话因此永远 load 不了 → 弹窗反复出现、点「同意并建立」无效。
//
// 修复：未知类型只可能来自插件，读取时补上 ignorable: true（读取路径本来就允许原地
// 改写事件数组），后续校验按「未知 ignorable 记录」放行、永不进入模型可见层。
//
// 2026-11-27（0.2.2-rc.5）：pnpm isolated 布局下这些包不在仓库顶层 node_modules，
// 而住在多个父包的 .pnpm 虚拟目录里（同一 inode 硬链接）。因此扫描 .pnpm 全量副本
// 逐个打补丁 + node --check 语法校验；锚点失配直接 [fail]，避免静默失效。
// 2026-12-01 复发修复：
//   1) 便携包若用复制/解包更新，会在顶层 node_modules 产生实体副本（非硬链接），
//      require.resolve 命中的是顶层那份，而旧 discover() 只扫 .pnpm → 补丁打到
//      不会被加载的副本上、自检却报成功（静默失效）。现在同时扫描顶层 + .pnpm。
//   2) dsh-session-persistence-jsonl/lib/worker.cjs 自带一份打包后的完整校验器，
//      旧规则表完全没有它 → 无条件漏补，加入规则。
//   3) 出口新增「覆盖自证」：对 require.resolve 实际命中的运行时文件逐一确认补丁标记，
//      缺失即 [fail]，杜绝「扫到的都打过、运行的没打过」再次静默通过。
import { readFileSync, writeFileSync, existsSync, readdirSync, unlinkSync, realpathSync } from "node:fs";
import { join, resolve, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { tmpdir } from "node:os";
import { spawnSync } from "node:child_process";

const HERE = dirname(fileURLToPath(import.meta.url));
const DS_ROOT = resolve(HERE, "..");
const PNPM_DIR = join(DS_ROOT, "node_modules", ".pnpm");

const RULES = [
	{
		name: "session-persistence",
		rel: join("node_modules", "@deepseek-ai", "dsh-session-persistence", "lib", "index.js"),
		marker: "patched: unknown event = plugin, always ignorable (persistence)",
		orig: /if \(!KNOWN_SESSION_EVENT_TYPES\.has\(event\.type\) && event\.ignorable !== true\) throw unsupported\(`session "\$\{meta\.id\}" contains event type "\$\{event\.type\}" \(seq \$\{event\.seq\}\) unknown to this harness and not marked ignorable; refusing to interpret the log — it was likely written by a newer harness`, location\);/,
		patch:
			`if (!KNOWN_SESSION_EVENT_TYPES.has(event.type) && event.ignorable !== true) { /* patched: unknown event = plugin, always ignorable (persistence) */ event.ignorable = true; }`,
	},
	{
		name: "session-format-v3-to-v4",
		rel: join("node_modules", "@deepseek-ai", "dsh-session-format-v3-to-v4", "lib", "index.js"),
		marker: "patched: unknown event = plugin, always ignorable (format)",
		orig: /if \(!knownEventTypes\.has\(event\.type\) && event\["ignorable"\] !== true\) throw new SessionFormatUnsupportedMigrationError\(`format v4 contains unknown event type \$\{JSON\.stringify\(event\.type\)\} at seq \$\{index\}`\);/,
		patch:
			`if (!knownEventTypes.has(event.type)) { /* patched: unknown event = plugin, always ignorable (format) */ if (event["ignorable"] !== true) event["ignorable"] = true; }`,
	},
	{
		// worker 线程自带一份打包后的完整校验器（约 7588 行处同样的拒绝逻辑），
		// 与 index.js 是两份独立文件，漏补它 = JSONL 持久化工作线程仍会拒绝日志。
		name: "session-persistence-jsonl-worker",
		rel: join("node_modules", "@deepseek-ai", "dsh-session-persistence-jsonl", "lib", "worker.cjs"),
		marker: "patched: unknown event = plugin, always ignorable (worker)",
		orig: /if \(!KNOWN_SESSION_EVENT_TYPES\.has\(event\.type\) && event\.ignorable !== true\) throw unsupported\(`session "\$\{meta\.id\}" contains event type "\$\{event\.type\}" \(seq \$\{event\.seq\}\) unknown to this harness and not marked ignorable; refusing to interpret the log — it was likely written by a newer harness`, location\);/,
		patch:
			`if (!KNOWN_SESSION_EVENT_TYPES.has(event.type) && event.ignorable !== true) { /* patched: unknown event = plugin, always ignorable (worker) */ event.ignorable = true; }`,
	},
];

const COMMON_MARKER = "patched: unknown event = plugin, always ignorable";

function discover(rel) {
	// 顶层实体副本（复制/解包更新的产物）优先纳入，再看 .pnpm 各 hash 副本。
	const candidates = [join(DS_ROOT, rel)];
	if (existsSync(PNPM_DIR)) {
		for (const entry of readdirSync(PNPM_DIR, { withFileTypes: true })) {
			if (!entry.isDirectory()) continue;
			candidates.push(join(PNPM_DIR, entry.name, rel));
		}
	}
	const files = [];
	const seen = new Set();
	for (const file of candidates) {
		if (!existsSync(file)) continue;
		let key;
		try { key = realpathSync(file); } catch { key = file; }
		if (seen.has(key)) continue; // 硬链接/符号链接指向同一实体，只打一次
		seen.add(key);
		files.push(file);
	}
	return files;
}

// 运行时真正会加载的文件——用于出口覆盖自证。
// Node 默认跟随符号链接（preserveSymlinks=false），因此顶层入口的 realpath 就是
// 运行时实际加载的实体：isolated 布局下指向 .pnpm 副本，复制/解包布局下就是顶层副本自身。
function runtimeTargets() {
	const targets = [];
	for (const rule of RULES) {
		const topLevel = join(DS_ROOT, rule.rel);
		if (!existsSync(topLevel)) continue; // 该包未安装，discover 阶段已报 fail
		let file;
		try { file = realpathSync(topLevel); } catch { file = topLevel; }
		targets.push({ rule, file });
	}
	return targets;
}

function syntaxCheck(text) {
	const probe = join(tmpdir(), `fmt-probe-${process.pid}-${Math.random().toString(36).slice(2)}.mjs`);
	writeFileSync(probe, text, "utf8");
	try {
		const result = spawnSync(process.execPath, ["--check", probe], { encoding: "utf8" });
		if (result.status !== 0) {
			return { ok: false, detail: `${result.stdout ?? ""}${result.stderr ?? ""}`.trim().split("\n").slice(0, 6).join("\n") };
		}
		return { ok: true };
	} finally {
		try { unlinkSync(probe); } catch { }
	}
}

let already = 0;
const fixed = [];
const failures = [];

for (const rule of RULES) {
	const files = discover(rule.rel);
	if (files.length === 0) {
		failures.push(`${rule.name}: 未找到（node_modules/.pnpm 下无匹配文件）`);
		continue;
	}
	for (const file of files) {
		let text;
		try {
			text = readFileSync(file, "utf8");
		} catch (error) {
			failures.push(`${rule.name} ${file}: 读取失败 ${error.message}`);
			continue;
		}
		if (text.includes(rule.marker) || text.includes("patched: unknown event = plugin, always ignorable")) {
			already += 1;
			continue;
		}
		if (!rule.orig.test(text)) {
			failures.push(`${rule.name} ${file}: 锚点未命中（内核读取校验结构可能又变了），拒绝改写`);
			continue;
		}
		const next = text.replace(rule.orig, rule.patch);
		const check = syntaxCheck(next);
		if (!check.ok) {
			failures.push(`${rule.name} ${file}: 打补丁后语法错误，已放弃写入\n${check.detail}`);
			continue;
		}
		try {
			writeFileSync(file, next, "utf8");
			fixed.push(`${rule.name} ${file}`);
		} catch (error) {
			failures.push(`${rule.name} ${file}: 写入失败 ${error.message}`);
		}
	}
}

// 覆盖自证：对 require.resolve 实际命中的运行时文件逐一确认标记存在。
// 这一道是防「扫到的都打过、运行的没打过」静默失效的最后闸门。
let verified = 0;
for (const { rule, file } of runtimeTargets()) {
	let text;
	try { text = readFileSync(file, "utf8"); }
	catch (error) { failures.push(`覆盖自证 ${rule.name} ${file}: 读取失败 ${error.message}`); continue; }
	if (!text.includes(COMMON_MARKER)) {
		failures.push(`覆盖自证 ${rule.name}: 运行时命中文件未含补丁标记（${file}）`);
		continue;
	}
	verified += 1;
}

for (const item of fixed) console.log(`[session-format] patched: ${item}`);
if (already > 0) console.log(`[session-format] ok already patched: ${already} 处`);
if (verified > 0) console.log(`[session-format] verified runtime targets: ${verified} 处`);
if (failures.length > 0) {
	for (const failure of failures) console.error(`[fail] ${failure}`);
	process.exit(2);
}
process.exit(0);
