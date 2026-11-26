// 幂等补丁：format-v3-to-v4 的 restoreReleasedV4Artifact() 对未知事件类型做 ignorable 检查
// 只在 event["ignorable"] === true 时放过，undefined 视为非 ignorable → 抛 SessionFormatUnsupportedMigrationError。
//
// 根因：DSH 内核事件全部注册在 KNOWN_SESSION_EVENT_TYPES 里；只有插件会产生未知类型。
// ignorable 补丁打之前（或 pnpm 升级冲掉之后）写的插件事件 envelope 里根本没有 ignorable 字段，
// undefined !== true → 被误判为非法 → 整个会话加载失败 → 如果这个会话在 workspace 初始化时被扫描
// （哪怕归档了），没有 try/catch 隔离 → 整个工作区卡主 → auto-memory 初始化卡主 → 
// 记忆中枢界面反复弹、点了"同意并建立"也无效。
//
// 修复：直接跳过 ignorable 要求 — 未知事件类型本身就只可能是插件写的，一律视为 ignorable。
// 内核生命周期关系校验在 assertReleasedV4Relationships 里已经有 knownEventTypes.has 守卫，
// 未知类型不会被污染。
import { readFileSync, writeFileSync, existsSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { createRequire } from "node:module";
import { dirname, join, resolve } from "node:path";

// 动态定位 dsh-session-format-v3-to-v4 包（版本哈希会随升级变）
let root;
if (process.env.DSH_FORMAT_V3TOV4_ROOT) {
  root = resolve(process.env.DSH_FORMAT_V3TOV4_ROOT);
} else {
  const requireFromDsh = createRequire(resolve("D:\\dsh\\package.json"));
  const pkgPath = requireFromDsh.resolve("@deepseek-ai/dsh-session-format-v3-to-v4/package.json");
  root = dirname(pkgPath);
}

const target = join(root, "lib", "index.js");
console.log(`[patch] session-format-v3-to-v4 root: ${root}`);

if (!existsSync(target)) {
  console.error(`MISSING ${target}`);
  process.exit(2);
}

let text = readFileSync(target, "utf8");

// 原始：
//   if (!knownEventTypes.has(event.type) && event["ignorable"] !== true) throw new SessionFormatUnsupportedMigrationError(`format v4 contains unknown event type ${JSON.stringify(event.type)} at seq ${index}`);
// 替换为（幂等：MARKER 已存在时跳过）：
//   if (!knownEventTypes.has(event.type)) { /* patched: unknown event = plugin, always ignorable */ }
const ORIG_PATTERN =
  /if \(!knownEventTypes\.has\(event\.type\) && event\["ignorable"\] !== true\) throw new SessionFormatUnsupportedMigrationError\(`format v4 contains unknown event type \$\{JSON\.stringify\(event\.type\)\} at seq \$\{index\}`\);/;
const PATCHED_LINE =
  `if (!knownEventTypes.has(event.type)) { /* patched: unknown event = plugin, always ignorable */ }`;

if (text.includes("patched: unknown event = plugin, always ignorable")) {
  console.log("[ok] already patched");
  process.exit(0);
}

const match = text.match(ORIG_PATTERN);
if (!match) {
  console.error("FAIL: anchor pattern not found (DSH 版本可能变了，需要重新审)");
  process.exit(2);
}

text = text.replace(ORIG_PATTERN, PATCHED_LINE);

// 自愈：如果已经被打坏（比如上次手动打补丁时只替换了 ignorable 检查但没删 throw 语句），
// 检查是不是有坏形态存在
if (text.match(/event\["ignorable"\]\s*!==\s*true/) && !text.includes("patched:")) {
  console.error("FAIL: found ignorable !== true but patched marker missing");
  process.exit(2);
}

writeFileSync(target, text, "utf8");

// 语法校验
try {
  execFileSync(process.execPath, ["--check", target], { stdio: "pipe" });
} catch (e) {
  console.error(`FAIL syntax check after patch: ${e.message}`);
  process.exit(2);
}

console.log(`[patched] ${target}`);
console.log("done: 1 file patched");
