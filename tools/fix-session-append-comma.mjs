// 幂等修复：dsh-session append 的 ignorable 补丁在 rc.2 上被打坏。
// 正确形态（event 对象里两个相邻展开属性）：
//     ...surfaceMetadataSnapshot,
//     ...(surfaceOpts?.ignorable === true ? { ignorable: true } : {})
// 两种坏法：
//   A) MARKER 行缺 '...' 前缀 => 对象字面量里出现裸括号表达式 => 语法错误；
//   B) 上一行 ...surfaceMetadataSnapshot 缺尾逗号 => 被解析成函数调用
//      ...surfaceMetadataSnapshot(...) => 运行期 TypeError:
//      surfaceMetadataSnapshot is not a function（工作台/记忆中枢建会话必败）。
// 本脚本扫描全部 dsh-session 副本，把两份 append 实现规范化为正确形态，并逐文件 node --check。
import { readFileSync, readdirSync, writeFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import path from "node:path";
import os from "node:os";

const roots = [
  "D:\\dsh\\node_modules\\.pnpm",
  path.join(os.homedir(), ".dsh", "profiles", "web", "node_modules", ".pnpm"),
];
const MARKER_BARE = "(surfaceOpts?.ignorable === true ? { ignorable: true } : {})";
const MARKER_SPREAD = "..." + MARKER_BARE;

function findFiles(base, name, acc = []) {
  let ents;
  try { ents = readdirSync(base, { withFileTypes: true }); } catch { return acc; }
  for (const e of ents) {
    const p = base + "\\" + e.name;
    if (e.isDirectory()) findFiles(p, name, acc);
    else if (e.name === name) acc.push(p);
  }
  return acc;
}

let bad = 0, fixed = 0, failed = 0;
for (const root of roots) {
  const files = findFiles(root, "index.js").filter(
    (p) => p.includes("dsh-session") &&
      (p.endsWith("\\lib\\index.js") || p.endsWith("\\lib\\types\\index.js"))
  );
  for (const f of files) {
    const text = readFileSync(f, "utf8");
    if (!text.includes(MARKER_BARE)) continue;
    const eol = text.includes("\r\n") ? "\r\n" : "\n";
    const lines = text.split(/\r?\n/);
    let changed = false;

    for (let i = 0; i < lines.length; i++) {
      const t = lines[i].trim();

      // 坏法 A：MARKER 行缺 '...' 前缀（保留其原有缩进）
      if (t === MARKER_BARE) {
        const indent = lines[i].match(/^\s*/)[0];
        lines[i] = indent + MARKER_SPREAD;
        changed = true;
      }

      // 坏法 B：...surfaceMetadataSnapshot 缺尾逗号，且下一行是（即将修好的）MARKER
      if (t === "...surfaceMetadataSnapshot") {
        const next = (lines[i + 1] || "").trim();
        if (next === MARKER_BARE || next === MARKER_SPREAD) {
          lines[i] = lines[i].trimEnd() + ",";
          changed = true;
        }
      }
    }

    if (!changed) continue;
    bad++;
    const out = lines.join(eol);
    try {
      writeFileSync(f, out, "utf8");
      execFileSync(process.execPath, ["--check", f], { stdio: "pipe" });
      fixed++;
      console.log(`[fixed] ${f}（node --check 通过）`);
    } catch (e) {
      failed++;
      const detail = e.stderr ? e.stderr.toString().split("\n").slice(0, 4).join(" | ") : e.message;
      console.error(`[FAIL ] ${f}：${detail}`);
    }
  }
}
console.log(`---\n检出坏文件=${bad} 已修复=${fixed} 失败=${failed}`);
process.exit(failed > 0 ? 1 : 0);
