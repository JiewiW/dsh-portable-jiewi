#!/usr/bin/env node
// 取证 2：turn 边界前后的事件序列 + 全部事件类型分布 + 衔接消息来源
import { readFileSync } from "node:fs";

const lines = readFileSync(process.argv[2], "utf8").split("\n").filter((l) => l.trim().startsWith("{"));
const events = [];
for (const line of lines) {
  try { events.push(JSON.parse(line)); } catch {}
}

// 1) 事件类型分布
const typeCounts = new Map();
for (const e of events) typeCounts.set(e.type, (typeCounts.get(e.type) ?? 0) + 1);
console.log("== 事件类型分布 ==");
for (const [t, c] of [...typeCounts].sort((a, b) => b[1] - a[1])) console.log(`${c}\t${t}`);

// 2) 每个 turn/end 前 8 个事件
console.log("\n== turn/end 前序事件 ==");
for (let i = 0; i < events.length; i++) {
  const e = events[i];
  if (e.type !== "turn/end") continue;
  console.log(`\n--- turn ${e.data.turn} end seq=${e.seq} reason=${JSON.stringify(e.data.reason)} ---`);
  for (const p of events.slice(Math.max(0, i - 8), i + 1)) {
    let extra = "";
    if (p.type === "user/message" || p.type === "assistant/message") {
      const src = p.data.message?.source ? JSON.stringify(p.data.message.source) : "";
      const text = (p.data.message?.content ?? []).filter((b) => b.type === "text").map((b) => b.text).join("").replace(/\s+/g, " ").slice(0, 70);
      extra = ` src=${src} text="${text}"`;
    } else if (p.type === "tool/call") {
      extra = ` tool=${p.data.name}`;
    } else if (p.type === "agent/inbox/spliced") {
      extra = ` target=${p.data.target} inserted=${(p.data.inserted ?? []).map((m) => JSON.stringify(m.source) + ":" + (m.content ?? []).filter((b) => b.type === "text").map((b) => b.text).join("").replace(/\s+/g, " ").slice(0, 50)).join(" | ")}`;
    } else {
      extra = " " + JSON.stringify(p.data).slice(0, 150);
    }
    console.log(`  seq=${p.seq} ${p.type}${extra}`);
  }
}

// 3) turn/end 到下一个 turn/start 之间的事件
console.log("\n== turn/end → 下一 turn/start 之间 ==");
for (let i = 0; i < events.length; i++) {
  const e = events[i];
  if (e.type !== "turn/end") continue;
  const gap = [];
  for (let j = i + 1; j < events.length && events[j].type !== "turn/start"; j++) gap.push(events[j]);
  if (gap.length === 0) { console.log(`T${e.data.turn}: (无事件直接衔接下一turn或无下一turn)`); continue; }
  console.log(`T${e.data.turn} end → ${gap.length} 事件:`);
  for (const p of gap.slice(0, 12)) {
    let extra = "";
    if (p.type === "user/message") {
      const src = p.data.message?.source ? JSON.stringify(p.data.source) : "";
      const text = (p.data.message?.content ?? []).filter((b) => b.type === "text").map((b) => b.text).join("").replace(/\s+/g, " ").slice(0, 90);
      extra = ` src=${src} text="${text}"`;
    } else if (p.type === "agent/inbox/spliced") {
      extra = ` target=${p.data.target} n=${(p.data.inserted ?? []).length} srcs=${(p.data.inserted ?? []).map((m) => JSON.stringify(m.source)).join(",")}`;
    } else {
      extra = " " + JSON.stringify(p.data).slice(0, 120);
    }
    console.log(`   seq=${p.seq} ${p.type}${extra}`);
  }
}

// 4) 最后 25 个事件（T10 无 end 的尾部）
console.log("\n== 日志最后 25 个事件 ==");
for (const p of events.slice(-25)) {
  let extra = "";
  if (p.type === "assistant/message") {
    const text = (p.data.message?.content ?? []).filter((b) => b.type === "text").map((b) => b.text).join("").replace(/\s+/g, " ").slice(0, 80);
    const reasoning = (p.data.message?.content ?? []).filter((b) => b.type === "reasoning").map((b) => b.text).join("").length;
    extra = ` T${p.data.turn}S${p.data.step} text="${text}" reasoning=${reasoning} interrupted=${p.data.interrupted === true}`;
  } else if (p.type === "tool/call") extra = ` T${p.data.turn}S${p.data.step} ${p.data.name}`;
  else extra = " T" + p.data?.turn + (p.data?.step !== undefined ? "S" + p.data.step : "") + " " + JSON.stringify(p.data).slice(0, 100);
  console.log(`seq=${p.seq} ${p.type}${extra}`);
}
