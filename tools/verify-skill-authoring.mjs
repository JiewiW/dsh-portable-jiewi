// 校验 skill-authoring 交付物的验收客观信号（ASCII-only 源，避免引号/编码陷阱）
// 用法: node D:\dsh\tools\verify-skill-authoring.mjs
import { readFileSync, existsSync } from 'node:fs';
import { createRequire } from 'node:module';
import path from 'node:path';
import os from 'node:os';

const require = createRequire('file:///D:/dsh/');
const yaml = require('js-yaml');

const SKILL = path.join(os.homedir(), '.dsh', 'skills', 'skill-authoring', 'SKILL.md');
const NOTES = path.join(os.homedir(), '.dsh', 'skills', 'skill-authoring', 'INJECTION-NOTES.md');

const fails = [];
const passes = [];
function check(name, ok, detail) {
  if (ok) passes.push(name + (detail ? ' :: ' + detail : ''));
  else fails.push(name + (detail ? ' :: ' + detail : ''));
}

// 1. existence
check('SKILL.md exists', existsSync(SKILL));
check('INJECTION-NOTES.md exists', existsSync(NOTES));
if (fails.length) { report(); }

const raw = readFileSync(SKILL);
check('SKILL.md no UTF-8 BOM', !(raw[0] === 0xef && raw[1] === 0xbb && raw[2] === 0xbf));
const text = raw.toString('utf8');
const lines = text.split(/\r?\n/);

// 2. frontmatter legal YAML with name + description
const start = lines.findIndex((l) => l.trim() === '---');
const end = lines.findIndex((l, i) => i > start && l.trim() === '---');
check('frontmatter delimited', start === 0 && end > 0, 'start=' + start + ' end=' + end);
let fm = null;
try {
  fm = yaml.load(lines.slice(start + 1, end).join('\n'));
  check('frontmatter parses as YAML', true);
} catch (err) {
  check('frontmatter parses as YAML', false, String(err.message));
}
if (fm && typeof fm === 'object') {
  check('frontmatter has name', typeof fm.name === 'string' && fm.name.length > 0, String(fm.name));
  check('frontmatter has description', typeof fm.description === 'string' && fm.description.length > 0,
    'len=' + (fm.description ? fm.description.length : 0));
} else {
  check('frontmatter is a mapping', false);
}

// 3. coverage matrix template: 6 columns, exact headers
const EXPECT = [
  '\u6e90\u6750\u6599\u6761\u76ee\uff08\u539f\u6587\u6458\u5f55\uff09',
  '\u843d\u70b9\u89c4\u5219\u7f16\u53f7',
  '\u75c7\u72b6\u8868\u662f\u5426\u65b0\u589e',
  '\u6e05\u5355\u9879',
  'description \u89e6\u53d1\u8bcd',
  '\u5904\u7f6e\uff08\u65b0\u589e/\u5408\u5e76/\u4e0d\u6539\uff09',
];
const headerIdx = lines.findIndex((l) => l.startsWith('| ' + EXPECT[0]));
check('matrix header line found', headerIdx >= 0, 'line=' + (headerIdx + 1));
let headerCells = [];
if (headerIdx >= 0) {
  headerCells = lines[headerIdx].split('|').map((c) => c.trim()).filter((c) => c.length > 0);
  check('matrix header has 6 columns', headerCells.length === 6, 'got ' + headerCells.length);
  const same = EXPECT.every((e, i) => headerCells[i] === e);
  check('matrix header columns exact', same, JSON.stringify(headerCells));
}
const headerCount = lines.filter((l) => l.startsWith('| ' + EXPECT[0])).length;
check('matrix header repeated in template + sample', headerCount >= 2, 'count=' + headerCount);

// 4. sample table filled: rows under the sample heading == 6 and no empty cells
const sampleIdx = lines.findIndex((l) => l.startsWith('### ') && l.includes('\u771f\u5b9e\u6837\u4f8b'));
check('sample heading found', sampleIdx >= 0, 'line=' + (sampleIdx + 1));
if (sampleIdx >= 0) {
  const rows = [];
  let inTable = false;
  for (let i = sampleIdx + 1; i < lines.length; i++) {
    const l = lines[i];
    if (!inTable) {
      if (l.startsWith('| ' + EXPECT[0])) { inTable = true; continue; }
      if (l.startsWith('### ') || l.startsWith('## ')) break;
      continue;
    }
    if (l.startsWith('| ---')) continue;
    if (l.startsWith('| ')) { rows.push(l); continue; }
    break;
  }
  check('sample has 6 data rows', rows.length === 6, 'rows=' + rows.length);
  const empty = rows.filter((r) => r.split('|').slice(1, -1).some((c) => c.trim().length === 0));
  check('sample rows have no empty cell', empty.length === 0, 'emptyRows=' + empty.length);
  const placeholder = rows.filter((r) => /TBD|\u5f85\u8865\u5145|\u6682\u4e0d/.test(r));
  check('sample rows have no TBD placeholder', placeholder.length === 0, 'hits=' + placeholder.length);
  const noReason = rows.filter((r) => r.includes('\u4e0d\u6539') && !r.includes('\u4e0d\u6539\uff1a'));
  check('every "no-change" row carries a reason', noReason.length === 0, 'violations=' + noReason.length);
}

// 5. three mechanical checks documented
for (const kw of ['\u6761\u76ee\u6570\u5bf9\u9f50', '\u65e0\u7a7a\u5904\u7f6e', '\u4e0d\u6539']) {
  check('mechanical-check keyword present: ' + kw, text.includes(kw));
}

// 6. INJECTION-NOTES: two forms + pending-verification markers
const notes = readFileSync(NOTES, 'utf8');
check('notes: form 1 (skill load) present', notes.includes('\u5f62\u6001\u4e00'));
check('notes: form 2 (pre-step) present', notes.includes('\u5f62\u6001\u4e8c'));
check('notes: pre-step marked not implemented', notes.includes('\u672a\u5b9e\u73b0'));
const pendingCount = (notes.match(/\u5f85\u6838\u5b9e/g) || []).length;
check('notes: pending-verification markers >= 3', pendingCount >= 3, 'count=' + pendingCount);
check('notes: no kernel change claimed', notes.includes('\u4e0d\u5b9e\u73b0\u5185\u6838\u6539\u52a8') || notes.includes('\u4e0d\u5b9e\u73b0'));

report();

function report() {
  console.log('--- PASS (' + passes.length + ') ---');
  for (const p of passes) console.log('  OK   ' + p);
  console.log('--- FAIL (' + fails.length + ') ---');
  for (const f of fails) console.log('  FAIL ' + f);
  console.log(fails.length === 0 ? 'RESULT: ALL PASS' : 'RESULT: FAILURES PRESENT');
  process.exit(fails.length === 0 ? 0 : 1);
}