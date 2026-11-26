// 技能库命名审查结论的验证脚本（只读，不改盘）
// 目的：把审查报告里的每条断言落到可核对的原文/计数上。
import { readdirSync, readFileSync, existsSync, statSync } from 'node:fs';
import { join, basename, dirname } from 'node:path';
import os from 'node:os';
import { writeFileSync, mkdirSync } from 'node:fs';

const HOME = os.homedir();
const SKILLS_DIR = join(HOME, '.dsh', 'skills');
const OUT = join('D:', 'dsh', 'logs', 'skill-names-verify.json');

const CANDIDATES = [
  'web-jank-forensics-lock-sweep',
  'dsh-plugin-dev-hardrules',
  'powershell-scripting-standards',
  'auto-memory-distillation',
  'trim-solver-diagnosis',
  'matlab-project-walkthrough',
  'evidence-attribution-falsification',
  'cleanup-exit-code-forensics',
];

function parseFrontmatter(text) {
  const m = /^\uFEFF?---\r?\n([\s\S]*?)\r?\n---/.exec(text);
  if (!m) return {};
  const out = {};
  let cur = null;
  for (const line of m[1].split(/\r?\n/)) {
    const kv = /^([A-Za-z_][A-Za-z0-9_-]*)\s*:\s?(.*)$/.exec(line);
    if (kv) {
      cur = kv[1];
      let v = kv[2].trim();
      if ((v.startsWith('"') && v.endsWith('"')) || (v.startsWith("'") && v.endsWith("'"))) v = v.slice(1, -1);
      out[cur] = v;
    } else if (cur && /^\s+\S/.test(line)) out[cur] = (out[cur] + ' ' + line.trim()).trim();
  }
  return out;
}

// ---------- 1. 收集全部技能（含插件内 .md 形态） ----------
const all = [];

function addEntry(filePath, layer) {
  let text;
  try {
    text = readFileSync(filePath, 'utf8');
  } catch {
    return;
  }
  const fm = parseFrontmatter(text);
  const lines = text.split(/\r?\n/);
  const title = (lines.find((l) => /^#\s+\S/.test(l)) ?? '').replace(/^#\s+/, '').trim();
  const tldrRaw = lines.find((l) => /^>\s*TL;DR/i.test(l)) ?? lines.find((l) => /^>\s*\*\*TL;DR/i.test(l)) ?? '';
  const h2 = lines.filter((l) => /^##\s+\S/.test(l)).map((l) => l.replace(/^##\s+/, '').trim());
  const name = fm.name ?? null;
  all.push({
    name,
    nameFromFrontmatter: fm.name != null && fm.name !== '',
    dirName: basename(filePath) === 'SKILL.md' ? basename(dirname(filePath)) : basename(filePath).replace(/\.md$/, ''),
    file: filePath,
    layer,
    description: fm.description ?? '',
    descChars: (fm.description ?? '').length,
    nameLen: (name ?? '').length,
    hasTriggerSection: /触发词|触发场景|Use (this|when)|当.*时使用|何时适用/.test(fm.description ?? ''),
    title,
    tldr: tldrRaw.replace(/^>\s*/, '').slice(0, 300),
    h2,
    bodyChars: text.length,
  });
}

function walkSkillDirs(root, layer, depth = 0) {
  if (depth > 8 || !existsSync(root)) return;
  let entries;
  try {
    entries = readdirSync(root);
  } catch {
    return;
  }
  for (const e of entries) {
    const p = join(root, e);
    let st;
    try {
      st = statSync(p);
    } catch {
      continue;
    }
    if (!st.isDirectory()) continue;
    const inner = join(p, 'SKILL.md');
    if (existsSync(inner)) {
      addEntry(inner, layer);
      continue;
    }
    walkSkillDirs(p, layer, depth + 1);
  }
}

function walkFlatMdSkills(root, layer, depth = 0) {
  // 插件内 skills/<name>.md 形态
  if (depth > 6 || !existsSync(root)) return;
  let entries;
  try {
    entries = readdirSync(root);
  } catch {
    return;
  }
  for (const e of entries) {
    const p = join(root, e);
    let st;
    try {
      st = statSync(p);
    } catch {
      continue;
    }
    if (st.isDirectory()) {
      if (e === 'skills') {
        for (const f of readdirSync(p)) {
          if (f.endsWith('.md')) addEntry(join(p, f), layer);
        }
      }
      walkFlatMdSkills(p, layer, depth + 1);
    }
  }
}

// 自建技能库
for (const d of readdirSync(SKILLS_DIR)) {
  const p = join(SKILLS_DIR, d, 'SKILL.md');
  if (existsSync(p)) addEntry(p, 'self-built(~/.dsh/skills)');
}
// 官方内置包（全部 packages 下 SKILL.md）
walkSkillDirs(join('D:', 'dsh', 'third-party', 'deepseek-harness', 'packages'), 'official-package');
// agent 预设包
walkSkillDirs(join(HOME, '.dsh', 'profiles', 'node_modules', '@deepseek-ai', 'dsh-agent-presets', 'presets'), 'agent-preset');
// 第三方插件 SKILL.md
walkSkillDirs(join(HOME, '.dsh', 'profiles', 'web', 'node_modules', '@aiwayds'), 'third-party-plugin');
// 本机插件内扁平 .md 技能
for (const pkg of ['dsh-skill-quality-gate', 'dsh-plugin-dev-kb', 'dsh-skill-manager']) {
  walkFlatMdSkills(join(HOME, '.dsh', 'profiles', 'web', 'node_modules', pkg), 'local-plugin(' + pkg + ')');
}

// ---------- 2. 机械核对：家族 / 后缀 / 重名 / 目录名不一致 ----------
const selfBuilt = all.filter((s) => s.layer.startsWith('self-built'));
function firstToken(n) {
  return (n ?? '').split('-')[0];
}
function lastToken(n) {
  const parts = (n ?? '').split('-');
  return parts[parts.length - 1];
}
function tally(list, fn) {
  const m = new Map();
  for (const x of list) {
    const k = String(fn(x) ?? '(null)');
    m.set(k, (m.get(k) ?? 0) + 1);
  }
  return [...m.entries()].sort((a, b) => b[1] - a[1] || String(a[0]).localeCompare(String(b[0])));
}

const familySelf = tally(selfBuilt, (s) => firstToken(s.name));
const suffixAll = tally(all, (s) => lastToken(s.name));
const suffixSelf = tally(selfBuilt, (s) => lastToken(s.name));
const dupNames = tally(all, (s) => s.name).filter(([, c]) => c > 1);
const mismatches = all.filter((s) => s.name !== s.dirName);
const noTrigger = all.filter((s) => !s.hasTriggerSection);
const shortDesc = all.filter((s) => s.descChars < 160).sort((a, b) => a.descChars - b.descChars);
const longDesc = all.filter((s) => s.descChars > 500).sort((a, b) => b.descChars - a.descChars);

// ---------- 3. 引用面：候选旧名在何处被引用（file:line，排除自身文件） ----------
const REF_ROOTS = [
  join(HOME, '.dsh', 'skills'),
  join(HOME, '.dsh', 'agents'),
  join(HOME, '.dsh', 'memory'),
  join(HOME, '.dsh', 'AGENTS.md'),
  join('D:', 'dsh', '.dsh-memory'),
  join('D:', 'dsh', 'docs'),
  join('D:', 'dsh', 'tools'),
  join('D:', 'dsh', 'scripts'),
];
const PLUGIN_DIRS = readdirSync(join('D:', 'dsh'))
  .filter((n) => n.startsWith('dsh-') || n === 'softcut-port')
  .map((n) => join('D:', 'dsh', n));

const refFiles = [];
function collectRefs(root) {
  let st;
  try {
    st = statSync(root);
  } catch {
    return;
  }
  if (st.isFile()) {
    if (/\.(md|ps1|mjs|js|cjs|json|ts)$/i.test(root)) refFiles.push(root);
    return;
  }
  for (const e of readdirSync(root)) {
    if (e === 'node_modules' || e === '.git' || e === 'dist' || e === 'archive') continue;
    collectRefs(join(root, e));
  }
}
for (const r of [...REF_ROOTS, ...PLUGIN_DIRS]) collectRefs(r);

const refs = {};
for (const cand of CANDIDATES) refs[cand] = [];
let scannedFiles = 0;
for (const f of refFiles) {
  let text;
  try {
    text = readFileSync(f, 'utf8');
  } catch {
    continue;
  }
  scannedFiles++;
  const lines = text.split(/\r?\n/);
  for (const cand of CANDIDATES) {
    lines.forEach((l, i) => {
      if (l.includes(cand)) {
        const self = f.replace(/\\/g, '/').includes('/skills/' + cand + '/');
        refs[cand].push({ file: f, line: i + 1, self, snippet: l.trim().slice(0, 140) });
      }
    });
  }
}

// ---------- 4. 输出 ----------
const report = {
  totals: {
    allScanned: all.length,
    selfBuilt: selfBuilt.length,
    byLayer: tally(all, (s) => s.layer),
    refFilesScanned: scannedFiles,
  },
  familySelfBuilt: familySelf,
  suffixAll: suffixAll.filter(([, c]) => c > 1),
  suffixSelfBuilt: suffixSelf.filter(([, c]) => c > 1),
  duplicateNames: dupNames,
  dirNameMismatch: mismatches.map((s) => ({ name: s.name, dirName: s.dirName, file: s.file })),
  noTriggerWords: noTrigger.map((s) => ({ name: s.name, descChars: s.descChars, layer: s.layer })),
  shortDescriptions: shortDesc.map((s) => ({ name: s.name, descChars: s.descChars, layer: s.layer })),
  longDescriptions: longDesc.map((s) => ({ name: s.name, descChars: s.descChars })),
  candidates: CANDIDATES.map((c) => {
    const s = all.find((x) => x.name === c);
    return {
      name: c,
      found: !!s,
      file: s?.file,
      layer: s?.layer,
      title: s?.title,
      tldr: s?.tldr,
      h2: s?.h2,
      descChars: s?.descChars,
      description: s?.description,
      externalRefs: (refs[c] ?? []).filter((r) => !r.self),
      selfRefs: (refs[c] ?? []).filter((r) => r.self).length,
    };
  }),
  fullList: all.map((s) => ({ name: s.name, layer: s.layer, descChars: s.descChars, nameLen: s.nameLen, title: s.title, nameFromFrontmatter: s.nameFromFrontmatter })),
};

mkdirSync(dirname(OUT), { recursive: true });
writeFileSync(OUT, JSON.stringify(report, null, 2), 'utf8');

console.log('=== TOTALS ===');
console.log('all=' + report.totals.allScanned + ' selfBuilt=' + report.totals.selfBuilt + ' refFiles=' + scannedFiles);
console.log('byLayer: ' + report.totals.byLayer.map(([k, v]) => `${k}=${v}`).join(' | '));
console.log('=== SELF-BUILT FAMILY (first token) ===');
for (const [k, v] of familySelf) console.log(`  ${k}: ${v}`);
console.log('=== SUFFIX REUSE (self-built, >1) ===');
for (const [k, v] of suffixSelf) console.log(`  -${k}: ${v}`);
console.log('=== DUP NAMES ===', dupNames.length ? JSON.stringify(dupNames) : 'none');
console.log('=== DIR MISMATCH ===', mismatches.length ? JSON.stringify(mismatches) : 'none');
console.log('=== NO TRIGGER WORDS ===');
for (const x of noTrigger) console.log(`  ${x.name} (desc=${x.descChars}, ${x.layer})`);
console.log('=== SHORT DESC (<160) ===');
for (const x of shortDesc) console.log(`  ${x.name}: ${x.descChars}`);
console.log('=== LONG DESC (>500) ===');
for (const x of longDesc) console.log(`  ${x.name}: ${x.descChars}`);
console.log('=== CANDIDATES ===');
for (const c of report.candidates) {
  console.log(`\n--- ${c.name} [${c.layer}] found=${c.found}`);
  console.log(`    file: ${c.file}`);
  console.log(`    title: ${c.title}`);
  console.log(`    tldr: ${c.tldr}`);
  console.log(`    h2: ${JSON.stringify(c.h2)}`);
  console.log(`    descChars: ${c.descChars}  selfRefs=${c.selfRefs}  externalRefs=${c.externalRefs.length}`);
  for (const r of c.externalRefs) console.log(`      EXT ${r.file}:${r.line} :: ${r.snippet}`);
}
console.log('=== FULL LIST ===');
for (const s of report.fullList) console.log(`  ${s.name} | ${s.layer} | desc=${s.descChars} | fmName=${s.nameFromFrontmatter} | ${s.title}`);
console.log('\nOUTPUT=' + OUT + ' BYTES=' + statSync(OUT).size);
