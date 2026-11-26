import { readFileSync } from "node:fs";
import { zstdDecompressSync } from "node:zlib";
import path from "node:path";
import os from "node:os";

// 用法：node probe-session-header.mjs [sessionId ...]
// 不传参数时探测下列两个历史会话；sessionId 可带或不带 "session-" 前缀。
const defaults = [
  "2edca196-7e2b-40af-9091-967c966e1d71",
  "554d7536-2b99-4f09-a6ee-3b5621a09056",
];
const ids = process.argv.slice(2).length > 0 ? process.argv.slice(2) : defaults;
const base = path.join(os.homedir(), ".dsh", "sessions", "--D-dsh--");

for (const rawId of ids) {
  const id = rawId.startsWith("session-") ? rawId.slice(8) : rawId;
  const f = `${base}\\session-${id}\\session.v4.jsonl.zstd`;
  let text;
  try {
    text = zstdDecompressSync(readFileSync(f)).toString("utf8");
  } catch (e) {
    console.log(id, "READ/DECOMPRESS FAIL:", e.message);
    continue;
  }
  const firstLine = text.split("\n").find((l) => l.trim().startsWith("{"));
  let parsed = null;
  try { parsed = JSON.parse(firstLine); } catch {}
  // ground truth（2026-10-08 实测）：持久化元数据为顶层 type/id/cwd，无 header 嵌套。
  console.log("=== ", id);
  console.log("type =", parsed?.type ?? "N/A");
  console.log("id   =", parsed?.id ?? "N/A");
  console.log("cwd  =", parsed?.cwd ?? "N/A");
  console.log("header.cwd =", parsed?.header?.cwd ?? "N/A", "(compat 字段，预期 N/A)");
}
