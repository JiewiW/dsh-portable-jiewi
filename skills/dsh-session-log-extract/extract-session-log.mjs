#!/usr/bin/env node
/**
 * extract-session-log.mjs — 从 DSH 会话持久化日志中导出对话原文（明文 JSONL）。
 *
 * DSH 把每个会话的完整事件日志以 Zstandard 压缩块形式落盘在：
 *   <sessionRoot>/<projectKey>/<session-id>/session.v3.jsonl.zstd
 * 本脚本解压并输出为 规范明文 JSONL（每行一个事件，顺序即会话轨迹）。
 *
 * 事件类型（行首 "type" 字段）常见值：
 *   session          会话头（id/createdAt/cwd/agentPreset）
 *   user/message     用户输入
 *   assistant/message 助手消息，content 为数组，块类型：
 *                     - {type:"reasoning", text:"…"}  思考链
 *                     - {type:"text", text:"…"}       正式输出（当前模型常把思考直接铺进 text）
 *   tool/call, tool/result  工具调用与结果
 *   agent/… / session/…   其它过程事件
 *
 * 用法（可用性由 Sys.argv 决定）：
 *   node <本文件路径>.mjs list                        列出各项目下的会话（按修改时间倒序）
 *   node <本文件路径>.mjs find <关键词...> [--in-project]
 *                                                  按对话名（session/title 事件）精准找会话，
 *                                                  默认扫全部项目；--in-project 限当前 cwd 项目段
 *   node <本文件路径>.mjs stats <sessionId>            统计该会话 assistant/message 的 reasoning/text 块分布
 *   node <本文件路径>.mjs dump <sessionId> [out.jsonl] 解压指定会话到明文（可与 stats 组合）
 *   node <本文件路径>.mjs latest <out.jsonl>          解压最近修改的会话（默认取当前项目）
 *
 * 兼容说明：
 *   - 会话目录名可能为 <uuid> 或 session-<uuid> 两种形态，均自动识别。
 *   - 解压内核与 <DSH_ROOT>\_unpack-session.mjs 同源（scanZstdFrames + decompressSync），此处内置。
 *   - 当前项目 projectKey = "project-" 前缀编码的 cwd；脚本尝试按 cwd 辨识，支持显式 --project-key。
 */

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { zstdDecompressSync } from "node:zlib";

const SESSION_ROOT = process.env.DSH_SESSION_ROOT ?? path.join(os.homedir(), ".dsh", "sessions");
const ZSTD_MAGIC = 0xfd2fb528;

/** 把 cwd 转成 projectKey。移植 DSH 的 projectKey 编码：{/,\\,:} 合并为单个 "-"，其余非安全字符 ~XXXX 转义，两侧补 --。 */
function projectKeyFromCwd(cwd) {
	if (!cwd) return null;
	let readable = "";
	let separatorRun = false;
	for (let i = 0; i < cwd.length; i++) {
		const code = cwd.charCodeAt(i);
		const ch = String.fromCharCode(code);
		if (ch === "/" || ch === "\\" || ch === ":") {
			if (!separatorRun) readable += "-";
			separatorRun = true;
		} else if (ch !== "~" && /^[A-Za-z0-9._-]$/.test(ch)) {
			readable += ch;
			separatorRun = false;
		} else {
			readable += "~" + code.toString(16).toUpperCase().padStart(4, "0");
			separatorRun = false;
		}
	}
	return `--${(readable.replace(/^-+/, "") || "root").slice(0, 251)}--`;
}

/** 把 session id 转成目录段。移植 DSH 的 encodeSegment：非安全字符 ~XXXX 转义，~ 本身也转义。 */
function encodeIdSegment(id) {
	if (id.length === 0) throw new Error("empty session id");
	if (id === ".") return "~002E";
	if (id === "..") return "~002E~002E";
	let out = "";
	for (let i = 0; i < id.length; i++) {
		const code = id.charCodeAt(i);
		const ch = String.fromCharCode(code);
		if (ch !== "~" && /^[A-Za-z0-9._-]$/.test(ch)) out += ch;
		else out += "~" + code.toString(16).toUpperCase().padStart(4, "0");
	}
	return out;
}

/** 扫描缓冲区中的全部 Zstandard frame 边界。 */
function scanZstdFrames(buffer, maxFrames = Number.POSITIVE_INFINITY) {
	const frames = [];
	let offset = 0;
	while (offset < buffer.length) {
		const start = offset;
		if (buffer.length - offset < 4) return { frames, tornStart: start };
		if (buffer.readUInt32LE(offset) !== ZSTD_MAGIC) throw new Error(`not Zstandard: bad magic at byte ${offset}`);
		offset += 4;
		if (offset === buffer.length) return { frames, tornStart: start };
		const descriptor = buffer.readUInt8(offset);
		offset += 1;
		if ((descriptor & 24) !== 0) throw new Error(`corrupt frame: reserved header bit at byte ${offset - 1}`);
		const contentSizeFlag = descriptor >>> 6;
		const singleSegment = (descriptor & 32) !== 0;
		const checksum = (descriptor & 4) !== 0;
		const dictionaryFlag = descriptor & 3;
		const dictionaryBytes = dictionaryFlag === 3 ? 4 : dictionaryFlag;
		const contentSizeBytes = contentSizeFlag === 0 ? (singleSegment ? 1 : 0) : 1 << contentSizeFlag;
		const remainingHeaderBytes = (singleSegment ? 0 : 1) + dictionaryBytes + contentSizeBytes;
		if (buffer.length - offset < remainingHeaderBytes) return { frames, tornStart: start };
		offset += remainingHeaderBytes;
		for (;;) {
			if (buffer.length - offset < 3) return { frames, tornStart: start };
			const blockHeader = buffer.readUIntLE(offset, 3);
			offset += 3;
			const lastBlock = (blockHeader & 1) !== 0;
			const blockType = (blockHeader >>> 1) & 3;
			const blockSize = blockHeader >>> 3;
			if (blockType === 3) throw new Error(`corrupt frame: reserved block type at byte ${offset - 3}`);
			const payloadBytes = blockType === 1 ? 1 : blockSize;
			if (buffer.length - offset < payloadBytes) return { frames, tornStart: start };
			offset += payloadBytes;
			if (lastBlock) break;
		}
		if (checksum) {
			if (buffer.length - offset < 4) return { frames, tornStart: start };
			offset += 4;
		}
		frames.push({ start, end: offset });
		if (frames.length === maxFrames) return { frames };
	}
	return { frames };
}

/** 解压一个会话 zstd 文件为明文 JSONL 字符串。 */
function decompressSession(file) {
	const buf = fs.readFileSync(file);
	const { frames, tornStart } = scanZstdFrames(buf);
	if (tornStart !== undefined) process.stderr.write(`WARN tornStart=${tornStart}（尾部不完整帧，忽略）\n`);
	let plain = "";
	for (const f of frames) {
		try {
			plain += zstdDecompressSync(buf.subarray(f.start, f.end)).toString("utf8");
		} catch (e) {
			process.stderr.write(`WARN frame failed: ${e.message}\n`);
		}
	}
	return plain;
}

/** 列出 sessionRoot 下所有项目与会话（排除 _no-cwd 等占位）。 */
function listSessions() {
	if (!fs.existsSync(SESSION_ROOT)) {
		console.error(`session root not found: ${SESSION_ROOT}`);
		process.exit(1);
	}
	const projects = fs.readdirSync(SESSION_ROOT, { withFileTypes: true }).filter((d) => d.isDirectory());
	for (const proj of projects) {
		if (proj.name.startsWith("--") === false) continue;
		const dir = path.join(SESSION_ROOT, proj.name);
		const sessions = fs.readdirSync(dir, { withFileTypes: true }).filter((d) => d.isDirectory())
			.map((d) => {
				const z = fs.readdirSync(path.join(dir, d.name)).find((f) => f.endsWith(".zstd"));
				const f = z ? path.join(dir, d.name, z) : null;
				return { id: d.name, file: f, size: f ? fs.statSync(f).size : 0, mtime: f ? fs.statSync(f).mtime : new Date(0) };
			})
			.sort((a, b) => b.mtime - a.mtime);
		console.log(`\n[${proj.name}]`);
		for (const s of sessions.slice(0, 12)) {
			console.log(`  ${s.id}  ${s.mtime.toISOString()}  ${s.size ? (s.size / 1024).toFixed(1) + "KB" : "(no zstd)"}`);
		}
	}
}

/** 枚举全部项目（或指定 projectKey）下的会话文件。 */
function enumerateSessionFiles(projectKey) {
	const roots = projectKey
		? [path.join(SESSION_ROOT, projectKey)]
		: fs.readdirSync(SESSION_ROOT).filter((d) => d.startsWith("--")).map((d) => path.join(SESSION_ROOT, d));
	const out = [];
	for (const dir of roots) {
		if (!fs.existsSync(dir)) continue;
		for (const d of fs.readdirSync(dir, { withFileTypes: true })) {
			if (!d.isDirectory()) continue;
			const z = fs.readdirSync(path.join(dir, d.name)).find((f) => f.endsWith(".zstd"));
			if (!z) continue;
			const file = path.join(dir, d.name, z);
			out.push({ project: path.basename(dir), id: d.name, file, mtime: fs.statSync(file).mtime });
		}
	}
	return out;
}

/**
 * 按对话名精准找会话：解压每个会话，只认 type=="session/title" 事件里的 data.title。
 * 一个会话的全部历史标题都参与匹配（改名后旧名仍可命中）；多个关键词为 AND
 * （标题须同时含每个词），大小写不敏感的子串匹配。
 * 返回命中数。扫全部项目是默认行为：名称已知时不该再靠项目段/大小猜。
 */
function findSessions(words, projectKey) {
	const needles = words.map((w) => w.trim().toLowerCase()).filter(Boolean);
	if (!needles.length) throw new Error("find 需要至少一个关键词");
	const hits = [];
	let scanned = 0, untitled = 0, bad = 0;
	for (const s of enumerateSessionFiles(projectKey)) {
		let plain;
		try { plain = decompressSession(s.file); } catch { bad++; continue; }
		const titles = [];
		for (const line of plain.split("\n")) {
			if (!line || line.indexOf("session/title") === -1) continue;
			let ev;
			try { ev = JSON.parse(line); } catch { continue; }
			if (ev.type !== "session/title") continue;
			const title = ev?.data?.title;
			if (typeof title === "string" && title && !titles.includes(title)) titles.push(title);
		}
		scanned++;
		if (!titles.length) { untitled++; continue; }
		const matched = titles.filter((t) => {
			const lower = t.toLowerCase();
			return needles.every((n) => lower.includes(n));
		});
		if (matched.length) hits.push({ ...s, titles, matched });
	}
	hits.sort((a, b) => b.mtime - a.mtime);
	console.log(`扫描 ${scanned} 个会话（无 session/title 事件 ${untitled}${bad ? `，解压失败 ${bad}` : ""}），关键词「${words.join(" / ")}」命中 ${hits.length} 个（多词为 AND）`);
	for (const h of hits) {
		console.log(`\n[${h.project}] ${h.id}  ${h.mtime.toISOString()}`);
		for (const t of h.titles) console.log(`  ${h.matched.includes(t) ? "✔" : " "} ${t}`);
	}
	return hits.length;
}

/** 统计 assistant/message 的 reasoning/text 块分布。 */
function statsSession(plain) {
	let total = 0, withReasoning = 0, withText = 0, textOnly = 0, reasonChars = 0, textChars = 0, headErr = 0;
	for (const line of plain.split("\n")) {
		if (!line) continue;
		let ev;
		try { ev = JSON.parse(line); } catch { headErr++; return { error: `非 JSON 行 ${headErr} 条，文件含 stderr 前缀？先摘 frames= 行再解析` }; }
		if (ev.type !== "assistant/message") continue;
		const content = ev?.data?.message?.content;
		if (!Array.isArray(content)) continue;
		total++;
		let r = 0, t = 0;
		for (const b of content) {
			if (!b || typeof b.text !== "string") continue;
			if (b.type === "reasoning") r += b.text.length;
			else if (b.type === "text") t += b.text.length;
		}
		if (r > 0) withReasoning++;
		if (t > 0) withText++;
		if (r === 0 && t > 0) textOnly++;
		reasonChars += r;
		textChars += t;
	}
	console.log("assistant/message 总数         :", total);
	console.log("含 reasoning 块               :", withReasoning);
	console.log("含 text 块                    :", withText);
	console.log("只有 text 且无 reasoning      :", textOnly, `(${total ? Math.round((textOnly / total) * 100) : 0}%)`);
	console.log("reasoning 总字符              :", reasonChars);
	console.log("text 总字符                   :", textChars);
}

/** 定位会话文件：支持 <uuid> 或 session-<uuid>，可选 projectKey。 */
function resolveSessionFile(sessionId, projectKey) {
	const dirs = [];
	if (projectKey) dirs.push(path.join(SESSION_ROOT, projectKey));
	else dirs.push(...fs.readdirSync(SESSION_ROOT).filter((d) => d.startsWith("--")).map((d) => path.join(SESSION_ROOT, d)));
	for (const dir of dirs) {
		for (const candidate of [sessionId, `session-${sessionId}`, `session-${sessionId}`.replace(/^session-session-/, "session-")]) {
			const sessDir = path.join(dir, candidate);
			if (fs.existsSync(sessDir)) {
				const z = fs.readdirSync(sessDir).find((f) => f.endsWith(".zstd"));
				if (z) return path.join(sessDir, z);
			}
		}
	}
	// 退化：在全部项目下搜含该 id 的目录
	for (const dir of dirs) {
		const hit = fs.readdirSync(dir, { withFileTypes: true }).filter((d) => d.isDirectory() && d.name.includes(sessionId));
		if (hit.length) {
			const z = fs.readdirSync(path.join(dir, hit[0].name)).find((f) => f.endsWith(".zstd"));
			if (z) return path.join(dir, hit[0].name, z);
		}
	}
	return null;
}

/** 取最近修改的会话文件（默认在整个 sessionRoot；可选 projectKey 限制）。 */
function latestSessionFile(projectKey) {
	let best = null, bestTime = new Date(0);
	const roots = projectKey ? [path.join(SESSION_ROOT, projectKey)] : fs.readdirSync(SESSION_ROOT).filter((d) => d.startsWith("--")).map((d) => path.join(SESSION_ROOT, d));
	for (const dir of roots) {
		if (!fs.existsSync(dir)) continue;
		for (const d of fs.readdirSync(dir, { withFileTypes: true })) {
			if (!d.isDirectory()) continue;
			const z = fs.readdirSync(path.join(dir, d.name)).find((f) => f.endsWith(".zstd"));
			if (!z) continue;
			const f = path.join(dir, d.name, z);
			const m = fs.statSync(f).mtime;
			if (m > bestTime) { bestTime = m; best = f; }
		}
	}
	return best;
}

function main() {
	const cmd = process.argv[2];
	const arg = process.argv[3];
	const cwd = process.cwd();
	const projectKey = projectKeyFromCwd(cwd);
	const extra = process.argv[4];
	if (!cmd) { console.error(`用法见文件头。当前项目 key 推断: ${projectKey}`); process.exit(1); }
	if (cmd === "list") { listSessions(); return; }
	if (cmd === "find") {
		const rest = process.argv.slice(3);
		const inProject = rest.includes("--in-project");
		const words = rest.filter((a) => a !== "--in-project");
		if (!words.length) { console.error("用法: find <对话名关键词...> [--in-project]"); process.exit(1); }
		const n = findSessions(words, inProject ? projectKey : null);
		process.exit(n ? 0 : 2);
	}
	if (cmd === "latest") {
		const file = latestSessionFile(projectKey);
		if (!file) { console.error("未找到任何会话文件"); process.exit(1); }
		const plain = decompressSession(file);
		const out = arg || "session-latest.jsonl";
		const clean = plain.split("\n").filter((l) => !/^frames=/.test(l)).join("\n");
		fs.writeFileSync(out, clean);
		console.log(`解压到 ${out}（源自 ${path.basename(path.dirname(file))}）`);
		return;
	}
	if (cmd === "stats") {
		const file = resolveSessionFile(arg, projectKey);
		if (!file) { console.error(`会话不存在: ${arg}`); process.exit(1); }
		const plain = decompressSession(file);
		const clean = plain.split("\n").filter((l) => !/^frames=/.test(l)).join("\n");
		statsSession(clean);
		return;
	}
	if (cmd === "dump") {
		const file = resolveSessionFile(arg, projectKey);
		if (!file) { console.error(`会话不存在: ${arg}`); process.exit(1); }
		const plain = decompressSession(file);
		const clean = plain.split("\n").filter((l) => !/^frames=/.test(l)).join("\n");
		const out = extra || `${arg}.jsonl`;
		fs.writeFileSync(out, clean);
		console.log(`解压 ${arg} → ${out}（${clean.length} 字符）`);
		return;
	}
	console.error(`未知命令: ${cmd}`);
	process.exit(1);
}

main();