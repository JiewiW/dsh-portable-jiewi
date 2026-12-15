// 幂等补丁：让 dsh-session 的 Session.append() 支持 opts[0].ignorable === true，
// 从而把 out-of-repo 插件事件写入 envelope 的 ignorable 标记（宿主契约要求）。
// 覆盖两份 append 实现：lib/index.js（tab、无尾逗号）与 lib/types/index.js（空格、有尾逗号）。
//
// 关键：插入的必须是「展开属性」，MARKER 必须带 '...' 前缀，且上一行必须有尾逗号。
//   正确：
//     ...surfaceMetadataSnapshot,
//     ...(surfaceOpts?.ignorable === true ? { ignorable: true } : {})
//   2026-10-11 事故：旧版 MARKER 漏了 '...'，在 rc.2 上打成
//     ...surfaceMetadataSnapshot
//     (surfaceOpts?.ignorable === true ? ...)
//   —— 无逗号时被解析成函数调用 ...surfaceMetadataSnapshot(...)，运行期抛
//   TypeError: surfaceMetadataSnapshot is not a function；带逗号时是裸括号表达式，
//   语法错误。两者都让建会话后第一条事件 append 失败，记忆中枢永远建不起来。
//   本版会自愈这两种坏形态。
//
// 2026-10-29 根因修复：旧版硬编码 pnpm store 的版本哈希路径
//   （@deepseek-ai+dsh-session@0._c9dee8de...），DSH 升级后哈希一变路径就不存在，
//   补丁静默 skip 而不是报错，自检链也不报失败→补丁丢失→auto-memory 插件事件
//   无 ignorable 标记→会话加载失败复发。本版用 createRequire 动态 resolve。
import { readFileSync, writeFileSync, existsSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { createRequire } from "node:module";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import os from "node:os";

// —— 动态解析 dsh-session 根目录 ——
// 候选上下文按顺序尝试，全部从"运行时自身位置"或"用户主目录"推导，不写死任何盘符：
//   1) DSH_SESSION_ROOT 环境变量（显式覆盖）
//   2) 仓库根（本文件位于 <repo>/tools/，引擎依赖装在 <repo>/node_modules）
//   3) profile 的 node_modules（插件安装树）
// 这样无论仓库放在哪个盘、pnpm store 路径里的版本哈希怎么变都能找到正确位置。
const HERE = dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = dirname(HERE);
const CONTEXT_ANCHORS = [
  join(REPO_ROOT, "package.json"),
  join(os.homedir(), ".dsh", "profiles", "web", "package.json"),
];

let root;
if (process.env.DSH_SESSION_ROOT) {
  root = resolve(process.env.DSH_SESSION_ROOT);
} else {
  let lastErr;
  for (const anchor of CONTEXT_ANCHORS) {
    if (!existsSync(anchor)) continue;
    try {
      const requireFromCtx = createRequire(anchor);
      const pkgPath = requireFromCtx.resolve("@deepseek-ai/dsh-session/package.json");
      root = dirname(pkgPath);
      break;
    } catch (e) {
      lastErr = e;
    }
  }
  if (!root) {
    console.error(
      "[patch-session-append-ignorable] 无法定位 @deepseek-ai/dsh-session；" +
        "已尝试：" + CONTEXT_ANCHORS.join(", ") +
        (lastErr ? `；最后一次错误：${lastErr.message}` : "")
    );
    process.exit(3);
  }
}

const MARKER_BARE = "(surfaceOpts?.ignorable === true ? { ignorable: true } : {})";
const MARKER = "..." + MARKER_BARE; // 必须带展开前缀
const files = [join(root, "lib", "index.js"), join(root, "lib", "types", "index.js")];

console.log(`[patch] dsh-session root: ${root}`);

let patched = 0;
let missing = 0;
for (const f of files) {
  if (!existsSync(f)) { console.error(`MISSING ${f}`); missing++; continue; }
  let text;
  try { text = readFileSync(f, "utf8"); } catch (e) { console.error(`skip ${f}: ${e.message}`); missing++; continue; }
  const eol = text.includes("\r\n") ? "\r\n" : "\n";
  const lines = text.split(/\r?\n/);
  let changed = false;

  // —— 自愈：把历史上打坏的行规范化 ——
  for (let i = 0; i < lines.length; i++) {
    const t = lines[i].trim();
    if (t === MARKER_BARE) { // 坏法 A：MARKER 缺 '...'
      lines[i] = lines[i].match(/^\s*/)[0] + MARKER;
      changed = true;
    }
    if (t === "...surfaceMetadataSnapshot") { // 坏法 B：缺尾逗号
      const next = (lines[i + 1] || "").trim();
      if (next === MARKER_BARE || next === MARKER) { lines[i] = lines[i].trimEnd() + ","; changed = true; }
    }
  }

  // —— 幂等：已是正确形态则跳过插入 ——
  if (lines.some((l) => l.trim() === MARKER)) {
    if (changed) { writeFileSync(f, lines.join(eol), "utf8"); execFileSync(process.execPath, ["--check", f], { stdio: "pipe" }); console.log(`[healed] ${f}`); patched++; }
    else console.log(`[ok] already patched: ${f}`);
    continue;
  }

  // —— 全新打入：在唯一的 ...surfaceMetadataSnapshot 行后插入展开属性 ——
  const idxs = [];
  for (let i = 0; i < lines.length; i++) if (lines[i].includes("...surfaceMetadataSnapshot")) idxs.push(i);
  if (idxs.length !== 1) { console.error(`FAIL ${f}: expected exactly 1 '...surfaceMetadataSnapshot' line, found ${idxs.length}`); process.exit(2); }
  const i = idxs[0];
  const indent = (lines[i].match(/^(\t*|\s*)/) || ["", ""])[1];
  if (!lines[i].trimEnd().endsWith(",")) lines[i] = lines[i].trimEnd() + ",";
  lines.splice(i + 1, 0, `${indent}${MARKER}`);
  const out = lines.join(eol);
  if (!out.includes(MARKER)) { console.error(`FAIL ${f}: no change`); process.exit(2); }
  writeFileSync(f, out, "utf8");
  try { execFileSync(process.execPath, ["--check", f], { stdio: "pipe" }); }
  catch (e) { console.error(`FAIL ${f}: syntax check after patch failed`); process.exit(2); }
  patched++;
  console.log(`[patched] ${f} at line ${i + 1} (+${out.length - text.length} bytes)`);
}

if (missing > 0) { console.error(`FAIL: ${missing} file(s) missing`); process.exit(2); }
if (patched === 0) console.log("no file needed patching");
console.log(`done: ${patched} file(s) patched/healed`);
