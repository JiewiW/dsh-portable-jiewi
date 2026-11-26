// 只读探查：定位 mem-skill-* 技能的导出器源码，以及 DSH 技能加载器如何取名。
// 用法：node D:\dsh\tools\probe-mem-skill-exporter.mjs
import fs from "node:fs";
import path from "node:path";
import os from "node:os";

const EXPORTER_PATTERNS = [
  "mem-skill",
  "proc_pre_",
  "mem-skill-export-pre-v1",
  "exportSkill",
  "skills-dir",
];
const LOADER_PATTERNS = ["SKILL.md", "frontmatter", "available_skills"];

const ROOTS = [
  path.join(os.homedir(), ".dsh", "profiles", "web", "node_modules"),
  path.join(os.homedir(), ".dsh", "plugins"),
  path.join(os.homedir(), ".dsh", "skills"),
  "D:/dsh/node_modules/.pnpm",
  "D:/dsh/third-party/deepseek-harness/packages",
];

const SKIP_DIRS = new Set([
  "node_modules/.cache",
  ".git",
  "chrome-devtools-frontend",
  "dist",
  "coverage",
]);
const TEXT_EXT = new Set([".js", ".mjs", ".cjs", ".ts", ".json", ".md", ".yml", ".yaml", ".ps1"]);
const MAX_FILE_BYTES = 4 * 1024 * 1024;

function shouldSkip(rel) {
  return [...SKIP_DIRS].some((s) => rel.includes(s));
}

function walk(dir, root, depth, hits, budget) {
  if (depth > 7 || budget.scanned > 40000) return;
  let entries;
  try {
    entries = fs.readdirSync(dir, { withFileTypes: true });
  } catch {
    return;
  }
  for (const entry of entries) {
    const full = path.join(dir, entry.name);
    const rel = path.relative(root, full);
    if (shouldSkip(rel)) continue;
    if (entry.isSymbolicLink()) continue;
    if (entry.isDirectory()) {
      walk(full, root, depth + 1, hits, budget);
      continue;
    }
    if (!entry.isFile()) continue;
    if (!TEXT_EXT.has(path.extname(entry.name).toLowerCase())) continue;
    let stat;
    try {
      stat = fs.statSync(full);
    } catch {
      continue;
    }
    if (stat.size > MAX_FILE_BYTES) continue;
    budget.scanned += 1;
    let text;
    try {
      text = fs.readFileSync(full, "utf8");
    } catch {
      continue;
    }
    const lines = text.split("\n");
    for (let i = 0; i < lines.length; i += 1) {
      const line = lines[i];
      for (const pat of EXPORTER_PATTERNS) {
        if (line.includes(pat)) {
          hits.push({ kind: "exporter", pat, file: full, line: i + 1, text: line.trim().slice(0, 200) });
        }
      }
      for (const pat of LOADER_PATTERNS) {
        if (line.includes(pat) && /packages|node_modules/.test(full) && !/\.dsh[\\/]skills/.test(full)) {
          hits.push({ kind: "loader", pat, file: full, line: i + 1, text: line.trim().slice(0, 200) });
        }
      }
    }
  }
}

const hits = [];
const budget = { scanned: 0 };
for (const root of ROOTS) {
  if (!fs.existsSync(root)) {
    console.log(`SKIP root (missing): ${root}`);
    continue;
  }
  const before = hits.length;
  walk(root, root, 0, hits, budget);
  console.log(`ROOT ${root} → hits ${hits.length - before}`);
}

const grouped = new Map();
for (const h of hits) {
  const key = `${h.kind}|${h.file}`;
  if (!grouped.has(key)) grouped.set(key, []);
  grouped.get(key).push(h);
}

console.log(`\nSCANNED FILES ${budget.scanned} · HIT FILES ${grouped.size}`);
const ranked = [...grouped.entries()].sort((a, b) => b[1].length - a[1].length);
for (const [key, list] of ranked.slice(0, 40)) {
  console.log(`\n=== ${key} (${list.length}) ===`);
  for (const h of list.slice(0, 8)) {
    console.log(`  ${h.pat} @${h.line}: ${h.text}`);
  }
}
