// 通用回写（白名单驱动）：给会话日志中「当前内核不认识且未带 ignorable」的事件
// 补上 "ignorable":true，使宿主 validateStoredEvents 不再拒绝整条日志。
// 白名单直接从已安装的 @deepseek-ai/dsh-session 生成目录里解析，新增任何事件
// 类型都自动覆盖，无需手工维护名单。逐帧处理（zstd magic 切帧）。
// 用法：node repair-session-ignorable.mjs [--dry-run] [--sessions-root <path>] [文件...]
import { readFileSync, writeFileSync, readdirSync, statSync } from "node:fs";
import { zstdDecompressSync, zstdCompressSync } from "node:zlib";
import path from "node:path";
import os from "node:os";

const MAGIC = Buffer.from([0x28, 0xb5, 0x2f, 0xfd]);

// ── 1) 解析当前内核的事件白名单 ──────────────────────────────────────────────
const SESSION_PKG_HASH_DIR =
  "D:\\dsh\\node_modules\\.pnpm\\@deepseek-ai+dsh-session@0._c9dee8deba3bd498ce58eb9c566c157f\\" +
  "node_modules\\@deepseek-ai\\dsh-session";

const FALLBACK_TYPES = new Set([
  "agent-preset/selected","agent/inbox/spliced","approval/asked","approval/decided","approval/policy",
  "assistant/attempt","assistant/message","command/done","command/run","compaction/end","compaction/prune",
  "compaction/start","compaction/summary","deliverables/presented","developer/message","feedback/message-delete",
  "feedback/message-put","feedback/record","goal/change","hook/invoked","hook/result","image/offload",
  "llm/retry","llm/retry-started","model/selection","permission/preset","plan/mode","request/context",
  "request/header","sandbox/mode","schedule/change","session-log-deepseek/delivery-accepted","session/end-seed",
  "session/title","session/title-llm-request","step/end","step/start","subagent/catalog","subagent/descriptor",
  "subagent/model-selection-policy","system/message","team/member","team/message/delivered","team/message/queued",
  "team/task","todo/write","tool-workflow/agent-end","tool-workflow/agent-start","tool-workflow/run-end",
  "tool-workflow/run-start","tool/call","tool/ptc-dispatch","tool/ptc-dispatch-start","tool/result",
  "turn/end","turn/start","user/message","web/deepseek-search-llm-request","workspace/changes",
]);

function loadKnownTypes() {
  const sources = [
    SESSION_PKG_HASH_DIR + "\\lib\\types\\known-event-types.js",
    SESSION_PKG_HASH_DIR + "\\lib\\index.js",
  ];
  for (const f of sources) {
    let text;
    try { text = readFileSync(f, "utf8"); } catch { continue; }
    const start = text.indexOf("KNOWN_SESSION_EVENT_TYPES");
    if (start === -1) continue;
    const block = text.slice(start, text.indexOf("]);", start) + 2);
    const set = new Set();
    for (const m of block.matchAll(/'([^']+)'\s*,/g)) set.add(m[1]);
    if (set.size > 0) {
      console.log(`[whitelist] ${f}: ${set.size} known event types`);
      return set;
    }
  }
  console.log(`[whitelist] 未找到生成目录，使用内置兜底名单 ${FALLBACK_TYPES.size} 项`);
  return FALLBACK_TYPES;
}

const KNOWN_TYPES = loadKnownTypes();

// ── 2) 帧切分与修复 ─────────────────────────────────────────────────────────
function splitFrames(buf) {
  const mags = [];
  let i = buf.indexOf(MAGIC);
  while (i !== -1) { mags.push(i); i = buf.indexOf(MAGIC, i + MAGIC.length); }
  return mags.map((start, k) => ({ start, end: k + 1 < mags.length ? mags[k + 1] : buf.length }));
}

function repairFrameText(frameText) {
  const lines = frameText.split(/\r?\n/);
  let changed = 0;
  const repairedTypes = new Set();
  for (let k = 0; k < lines.length; k++) {
    if (!lines[k].trim()) continue;
    let obj;
    try { obj = JSON.parse(lines[k]); } catch { continue; }
    if (obj.type === "session") continue; // header
    if (!KNOWN_TYPES.has(obj.type) && obj.ignorable !== true) {
      lines[k] = JSON.stringify({ ...obj, ignorable: true });
      changed++;
      repairedTypes.add(obj.type);
    }
  }
  return { text: lines.join("\n"), changed, repairedTypes };
}

function processFile(path, dryRun) {
  const buf = readFileSync(path);
  const frames = splitFrames(buf);
  let totalChanged = 0;
  const allTypes = new Set();
  const parts = [];
  let cursor = 0;
  for (const f of frames) {
    if (f.start > cursor) parts.push(buf.subarray(cursor, f.start));
    const raw = zstdDecompressSync(buf.subarray(f.start, f.end)).toString("utf8");
    const { text, changed, repairedTypes } = repairFrameText(raw);
    if (changed > 0) {
      totalChanged += changed;
      for (const t of repairedTypes) allTypes.add(t);
    }
    parts.push(dryRun || changed === 0 ? buf.subarray(f.start, f.end) : zstdCompressSync(text, { level: 3 }));
    cursor = f.end;
  }
  if (cursor < buf.length) parts.push(buf.subarray(cursor));
  if (!dryRun && totalChanged > 0) writeFileSync(path, Buffer.concat(parts));
  if (totalChanged > 0) {
    console.log(`[${dryRun ? "dry-run" : "patched"}] ${path}: +${totalChanged} ignorable (${[...allTypes].join(", ")})`);
  }
  return totalChanged;
}

// ── 3) 入口 ─────────────────────────────────────────────────────────────────
let argvList = process.argv.slice(2).filter(Boolean);
const dryRun = argvList.includes("--dry-run");
let sessionsRoot = path.join(os.homedir(), ".dsh", "sessions");
const rootIdx = argvList.indexOf("--sessions-root");
if (rootIdx !== -1) {
  sessionsRoot = argvList[rootIdx + 1];
  argvList.splice(rootIdx, 2);
}
argvList = argvList.filter((a) => a !== "--dry-run");

if (argvList.length === 0) {
  const walk = (d) => {
    for (const e of readdirSync(d)) {
      const p = `${d}\\${e}`;
      let st;
      try { st = statSync(p); } catch { continue; }
      if (st.isDirectory()) walk(p);
      else if (e === "session.v4.jsonl.zstd") processFile(p, dryRun);
    }
  };
  walk(sessionsRoot);
} else {
  for (const p of argvList) processFile(p, dryRun);
}
console.log(dryRun ? "[dry-run] done" : "done");
