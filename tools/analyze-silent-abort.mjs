#!/usr/bin/env node
// 分析会话中每个 turn 的结束形态，为「静默中断」机械判据取证。
// 用法: node analyze-silent-abort.mjs <session.jsonl>
import { readFileSync } from "node:fs";

const filePath = process.argv[2];
if (!filePath) {
  console.error("usage: node analyze-silent-abort.mjs <session.jsonl>");
  process.exit(2);
}

const lines = readFileSync(filePath, "utf8").split("\n").filter((line) => line.trim().startsWith("{"));

/** @typedef {{turn:number, startSeq:number, startTs?:string, steps:number, assistant:number, textChars:number, reasoningChars:number, toolCalls:number, lastEvent:string, lastSeq:number, interrupted:boolean, endReason?:string, endSeq?:number, endTs?:string, nextUserSource?:string, nextUserPreview?:string, gapMs?:number}} TurnInfo */
/** @type {Map<number, TurnInfo>} */
const turns = new Map();
let lastUserAfterEnd = []; // 暂存 turn 间 user/message

function blockText(message, type) {
  const content = Array.isArray(message?.content) ? message.content : [];
  return content
    .filter((block) => block?.type === type)
    .map((block) => (typeof block.text === "string" ? block.text : ""))
    .join("");
}

for (const line of lines) {
  let event;
  try {
    event = JSON.parse(line);
  } catch {
    continue;
  }
  const { type, data, seq, time } = event;
  if (type === "turn/start") {
    turns.set(data.turn, {
      turn: data.turn,
      startSeq: seq,
      startTs: time,
      steps: 0,
      assistant: 0,
      textChars: 0,
      reasoningChars: 0,
      toolCalls: 0,
      lastEvent: type,
      lastSeq: seq,
      interrupted: false,
    });
    continue;
  }
  if (type === "step/end") {
    const info = turns.get(data.turn);
    if (info) {
      info.steps += 1;
      info.lastEvent = type;
      info.lastSeq = seq;
    }
    continue;
  }
  if (type === "assistant/message") {
    const info = turns.get(data.turn);
    if (info) {
      info.assistant += 1;
      info.textChars += blockText(data.message, "text").length;
      info.reasoningChars += blockText(data.message, "reasoning").length;
      if (data.interrupted === true) info.interrupted = true;
      info.lastEvent = type;
      info.lastSeq = seq;
    }
    continue;
  }
  if (type === "tool/call") {
    const info = turns.get(data.turn);
    if (info) {
      info.toolCalls += 1;
      info.lastEvent = type;
      info.lastSeq = seq;
    }
    continue;
  }
  if (type === "turn/end") {
    const info = turns.get(data.turn);
    if (info) {
      info.endReason = JSON.stringify(data.reason);
      info.endSeq = seq;
      info.endTs = time;
      info.lastEvent = type;
      info.lastSeq = seq;
    }
    continue;
  }
  if (type === "user/message") {
    const turn = data.turn;
    const info = turns.get(turn);
    // turn/end 之后的 user/message（同 turn 编号）= 拉起下一 turn 的输入
    const text = blockText(data.message, "text");
    const source = data.message?.source ? JSON.stringify(data.message.source) : "(none)";
    if (info?.endSeq && seq > info.endSeq && info.nextUserSource === undefined) {
      info.nextUserSource = source;
      info.nextUserPreview = text.replace(/\s+/g, " ").slice(0, 80);
      if (info.endTs && time) info.gapMs = new Date(time).getTime() - new Date(info.endTs).getTime();
    }
  }
}

const sorted = [...turns.values()].sort((a, b) => a.turn - b.turn);
console.log(`turn 总数: ${sorted.length}`);
console.log("turn | steps | asst | textChars | reasoningChars | tools | interrupted | endReason | 末事件→end | 下个user来源 | gap(s) | 预览");
for (const info of sorted) {
  const silent = info.textChars === 0 ? "🔇静默" : "";
  console.log(
    [
      `T${info.turn}`,
      info.steps,
      info.assistant,
      info.textChars,
      info.reasoningChars,
      info.toolCalls,
      info.interrupted ? "INT" : "-",
      (info.endReason ?? "(无end)").slice(0, 60),
      info.lastEvent === "turn/end" ? "end" : info.lastEvent,
      (info.nextUserSource ?? "-").slice(0, 34),
      info.gapMs !== undefined ? (info.gapMs / 1000).toFixed(1) : "-",
      silent + (info.nextUserPreview ?? "").slice(0, 50),
    ].join(" | "),
  );
}

// 汇总 reason 分布
const reasonCounts = new Map();
for (const info of sorted) {
  const key = info.endReason ?? "(无turn/end)";
  reasonCounts.set(key, (reasonCounts.get(key) ?? 0) + 1);
}
console.log("\n== turn/end reason 分布 ==");
for (const [reason, count] of [...reasonCounts.entries()].sort((a, b) => b[1] - a[1])) {
  console.log(`${count}x  ${reason}`);
}

// 静默 turn 清单（0 text）
const silentTurns = sorted.filter((info) => info.textChars === 0);
console.log(`\n== 零 text 的 turn: ${silentTurns.length}/${sorted.length} ==`);
for (const info of silentTurns) {
  console.log(
    `T${info.turn} steps=${info.steps} tools=${info.toolCalls} reasoning=${info.reasoningChars} reason=${info.endReason} 下一来源=${info.nextUserSource} gap=${info.gapMs !== undefined ? (info.gapMs / 1000).toFixed(1) + "s" : "-"}`,
  );
}
