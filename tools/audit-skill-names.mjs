// 技能库名称审计：扫描所有 SKILL.md，提取 frontmatter 的 name / description，
// 与所在目录名比对，输出结构化清单供人工审查命名语义。
import { readdirSync, readFileSync, existsSync, statSync } from 'node:fs';
import { join, basename, dirname } from 'node:path';
import os from 'node:os';

const ROOTS = [
  join(os.homedir(), '.dsh', 'skills'),
  join('D:', 'dsh', 'third-party', 'deepseek-harness', 'packages', 'skill'),
  join(os.homedir(), '.dsh', 'profiles'),
];

const OUT = join('D:', 'dsh', 'logs', 'skill-names-audit.json');

const seen = [];

function parseFrontmatter(text) {
  const m = /^\uFEFF?---\r?\n([\s\S]*?)\r?\n---/.exec(text);
  if (!m) return null;
  const block = m[1];
  const result = {};
  let currentKey = null;
  for (const rawLine of block.split(/\r?\n/)) {
    const kv = /^([A-Za-z_][A-Za-z0-9_-]*)\s*:\s?(.*)$/.exec(rawLine);
    if (kv) {
      currentKey = kv[1];
      let val = kv[2].trim();
      if ((val.startsWith('"') && val.endsWith('"')) || (val.startsWith("'") && val.endsWith("'"))) {
        val = val.slice(1, -1);
      }
      result[currentKey] = val;
    } else if (currentKey && /^\s+\S/.test(rawLine)) {
      result[currentKey] = (result[currentKey] + ' ' + rawLine.trim()).trim();
    }
  }
  return result;
}

function walk(dir, depth = 0) {
  if (depth > 7) return;
  let entries;
  try {
    entries = readdirSync(dir);
  } catch {
    return;
  }
  for (const e of entries) {
    const p = join(dir, e);
    let st;
    try {
      st = statSync(p);
    } catch {
      continue;
    }
    if (st.isDirectory()) {
      if (e === 'SKILL.md' || existsSync(join(p, 'SKILL.md'))) {
        const file = join(p, 'SKILL.md');
        const text = readFileSync(file, 'utf8');
        const fm = parseFrontmatter(text) ?? {};
        seen.push({
          dirName: e === 'SKILL.md' ? basename(dirname(p)) : e,
          path: file,
          name: fm.name ?? null,
          description: fm.description ?? null,
          descChars: (fm.description ?? '').length,
          bodyChars: text.length,
          extraKeys: Object.keys(fm).filter((k) => k !== 'name' && k !== 'description'),
        });
      }
      if (e !== 'node_modules' || true) walk(p, depth + 1);
    }
  }
}

for (const r of ROOTS) {
  if (existsSync(r)) walk(r);
}

// 去重（同一 dirName 在多个 profile 里重复）
const uniq = new Map();
for (const s of seen) {
  const key = `${s.name ?? s.dirName}`;
  if (!uniq.has(key)) {
    uniq.set(key, { ...s, duplicates: 1 });
  } else {
    const cur = uniq.get(key);
    cur.duplicates += 1;
  }
}

const list = [...uniq.values()].sort((a, b) => (a.name ?? a.dirName).localeCompare(b.name ?? b.dirName));

for (const s of list) {
  s.dirMismatch = s.name !== s.dirName;
}

const { writeFileSync, mkdirSync } = await import('node:fs');
mkdirSync(dirname(OUT), { recursive: true });
writeFileSync(OUT, JSON.stringify(list, null, 2), 'utf8');
console.log('SKILL_COUNT=' + list.length + ' SCANNED=' + seen.length);
console.log('OUTPUT=' + OUT + ' BYTES=' + statSync(OUT).size);
for (const s of list) {
  console.log(`- ${s.name ?? '(NO name)'} | dir=${s.dirName} | mismatch=${s.dirMismatch} | descChars=${s.descChars} | dup=${s.duplicates}`);
}
