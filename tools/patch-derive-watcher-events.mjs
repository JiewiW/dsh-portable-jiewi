// 幂等补丁：让 dsh-derive-watcher/lib/events.js 的 emit() 在 session.append 时传 { ignorable: true }，
// 使插件事件符合宿主契约（未知类型必须带 ignorable），避免再写出本 harness 拒绝回读的日志。
import { readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import os from "node:os";

const OLD = 'session.append(name, p);\n\t\t\t\tappended = true;';
const NEW = 'session.append(name, p, { ignorable: true });\n\t\t\t\tappended = true;';
const files = [
  "D:\\dsh\\dsh-derive-watcher\\lib\\events.js",
  path.join(os.homedir(), ".dsh", "profiles", "web", "node_modules", "dsh-derive-watcher", "lib", "events.js"),
];

let patched = 0;
for (const f of files) {
  let text;
  try { text = readFileSync(f, "utf8"); } catch (e) { console.error(`skip ${f}: ${e.message}`); continue; }
  if (!text.includes(OLD)) { console.log(`[ok] no target / already patched: ${f}`); continue; }
  const out = text.replace(OLD, NEW);
  writeFileSync(f, out, "utf8");
  patched++;
  console.log(`[patched] ${f} (+${out.length - text.length} bytes)`);
}
if (patched === 0) { console.error("no file was patched"); process.exit(2); }
console.log(`done: ${patched} file(s) patched`);
