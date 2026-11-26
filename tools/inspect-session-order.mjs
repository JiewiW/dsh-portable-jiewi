// 会话事件顺序探针（多帧 zstd 版）：DSH 的 session.v4.jsonl.zstd 是「每行一个 zstd 帧」
// 的追加式文件，node 的 zstdDecompressSync 只解第一帧，因此这里手工按魔数 28 B5 2F FD
// 切帧后逐帧解压，再按事件顺序打印，用于确认 cot-anchor 注入落在历史中的位置。
import { readFileSync } from "node:fs";
import { zstdDecompressSync } from "node:zlib";

const MAGIC = Buffer.from([0x28, 0xb5, 0x2f, 0xfd]);

/** 按 zstd 帧魔数把追加式文件切成若干帧。 */
function splitFrames(buffer) {
	const offsets = [];
	let cursor = buffer.indexOf(MAGIC, 0);
	while (cursor !== -1) {
		offsets.push(cursor);
		cursor = buffer.indexOf(MAGIC, cursor + 4);
	}
	const frames = [];
	for (let index = 0; index < offsets.length; index += 1) {
		const start = offsets[index];
		const end = index + 1 < offsets.length ? offsets[index + 1] : buffer.length;
		frames.push(buffer.subarray(start, end));
	}
	return frames;
}

const filePath = process.argv[2];
const frames = splitFrames(readFileSync(filePath));
const events = [];
for (const frame of frames) {
	let text;
	try {
		text = zstdDecompressSync(frame).toString("utf8");
	} catch {
		continue;
	}
	for (const line of text.split("\n")) {
		if (line.trim() === "") continue;
		try {
			events.push(JSON.parse(line));
		} catch {
			// 半截帧或非事件行，跳过
		}
	}
}

const filter = process.argv[3] ?? "";
let index = 0;
for (const event of events) {
	index += 1;
	const type = event.type ?? "?";
	const data = event.data ?? {};
	const head = `#${index} seq=${event.seq} turn=${event.turn ?? "-"} step=${event.step ?? "-"}`;
	if (type === "user/message") {
		const source = data.source ?? {};
		const body = (Array.isArray(data.content) ? data.content : [])
			.filter((block) => block?.type === "text")
			.map((block) => block.text)
			.join(" ")
			.replace(/\s+/g, " ")
			.slice(0, 60);
		const line = `${head} user/message plugin=${source.plugin ?? "-"} kind=${source.kind ?? "-"} form=${source.form ?? "-"} summary=${source.summary ?? "-"} :: ${body}`;
		if (filter === "" || line.includes(filter)) console.log(line);
		continue;
	}
	if (type === "tool/result") {
		console.log(`${head} tool/result callId=${data.callId ?? "-"}`);
		continue;
	}
	if (type === "tool/call") {
		console.log(`${head} tool/call name=${data.name ?? "-"}`);
		continue;
	}
	if (type === "assistant/message" || type === "system/message" || type === "turn/start" || type === "turn/end" || type === "step/start" || type === "step/end" || type === "agent/inbox/spliced") {
		console.log(`${head} ${type}`);
	}
}
console.log(`FRAMES=${frames.length} EVENTS=${events.length}`);
