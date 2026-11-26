// 只读分析：定位案例日志中第一个 kind=blocked 的 turn/end，打印其前后各 12 个事件的类型与关键载荷。
import { readFileSync } from "node:fs";

const LOG_PATH = "D:/dsh/session-7ed2bf7a-15be-46ed-8350-241068931e16.jsonl";
const CONTEXT = 12;

const rows = readFileSync(LOG_PATH, "utf8").split(/\r?\n/).filter(Boolean).map((line) => {
  try { return JSON.parse(line); } catch { return null; }
}).filter(Boolean);

// 日志可能是外层包了 event 字段的形态；兼容两种。
const events = rows.map((row, index) => {
  const event = row.event ?? row;
  return { index, seq: event.seq ?? row.seq, type: event.type, data: event.data ?? event };
});

const blockedIndexes = [];
for (const event of events) {
  if (event.type === "turn/end" && event.data?.reason?.kind === "blocked") blockedIndexes.push(event.index);
}
console.log(`blocked turn/end count=${blockedIndexes.length}, indexes=${blockedIndexes.slice(0, 10).join(",")}`);

const first = blockedIndexes[0];
const windowEvents = events.slice(Math.max(0, first - CONTEXT), first + CONTEXT + 1);
for (const event of windowEvents) {
  const data = event.data;
  let detail = "";
  if (event.type === "assistant/message") {
    const replay = data.message?.replayState ?? data.replayState;
    detail = `turn=${data.turn} step=${data.step} interrupted=${data.interrupted === true} stopReason=${replay?.response?.stopReason ?? "?"} blocks=${(replay?.blocks ?? []).map((block) => block.type).join("|")}`;
  } else if (event.type === "user/message") {
    const source = data.source ?? data.message?.source;
    detail = `turn=${data.turn ?? "-"} source=${source?.kind ?? "?"}${source?.plugin ? "/" + source.plugin : ""} textHead=${String(data.text ?? data.message?.content ?? "").slice(0, 40).replace(/\s+/g, " ")}`;
  } else if (event.type === "agent/inbox/spliced") {
    detail = `target=${data.target} outcome=${data.outcome ?? "-"} inserted=${(data.inserted ?? []).map((message) => message.source?.kind ?? "?").join("|")}`;
  } else if (event.type === "turn/end") {
    detail = `turn=${data.turn} reason=${JSON.stringify(data.reason)}`;
  } else if (event.type === "step/start" || event.type === "step/end") {
    detail = `turn=${data.turn} step=${data.step}`;
  } else if (event.type === "tool/call") {
    detail = `turn=${data.turn} step=${data.step} name=${data.name}`;
  } else {
    detail = JSON.stringify(data).slice(0, 160);
  }
  console.log(`${event.index === first ? ">>" : "  "} #${event.index} seq=${event.seq} ${event.type} :: ${detail}`);
}
