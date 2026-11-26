#!/usr/bin/env node
/**
 * find-skill-name-refs.mjs — 改名前引用面普查（只读）
 *
 * 用途：在固定根目录集合内查找 6 个待改技能旧名的全部引用点（file:line + 行内容），
 *      区分「技能库内」「工具/质量门」「文档」「记忆」四类，供改名同步清单使用。
 * 跳过：node_modules、.git、chrome-devtools-frontend、sessions、storages、archive、logs、.pnpm
 * 输出：stdout 摘要 + JSON 落盘 D:\dsh\logs\skill-name-refs.json
 */
import { readdirSync, statSync, readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { join, relative, dirname } from 'node:path';
import os from 'node:os';

const OLD_NAMES = [
  'mem-skill-web-e0-ad98872c7a57',
  'dsh-plugin-dev-hotrules',
  'powershell',
  'trim-code-diagnosis',
  'evolve-memory-distillation',
  'matlab-code-reading-comprehension',
];

const ROOTS = [
  join(os.homedir(), '.dsh', 'skills'),
  join(os.homedir(), '.dsh', 'AGENTS.md'),
  join(os.homedir(), '.dsh', 'memory'),
  join(os.homedir(), '.dsh', 'agents'),
  join(os.homedir(), '.dsh', 'evolve-workspace'),
  join(os.homedir(), '.trae'),
  join(os.homedir(), '.qoder'),
  join(os.homedir(), '.qwen'),
  'D:/dsh/tools',
  'D:/dsh/docs',
  'D:/dsh/dsh-skill-quality-gate',
  'D:/dsh/dsh-plugin-dev-kb',
  'D:/dsh/DSH.ps1',
  'D:/dsh/DSH-fix-stale-locks.ps1',
];

const SKIP_DIR = new Set([
  'node_modules', '.git', 'chrome-devtools-frontend', 'sessions', 'storages',
  'archive', 'logs', '.pnpm', 'dist', 'coverage', '.cache', 'reflections',
]);
const TEXT_EXT = new Set(['.md', '.json', '.mjs', '.js', '.cjs', '.ts', '.ps1', '.yml', '.yaml', '.txt', '.cmd', '.bat']);
const MAX_BYTES = 4 * 1024 * 1024;

/** 递归收集文本文件绝对路径 */
function collectFiles(target, out) {
  let st;
  try { st = statSync(target); } catch { return; }
  if (st.isFile()) { out.push(target); return; }
  if (!st.isDirectory()) return;
  let entries;
  try { entries = readdirSync(target, { withFileTypes: true }); } catch { return; }
  for (const entry of entries) {
    if (SKIP_DIR.has(entry.name)) continue;
    const full = join(target, entry.name);
    if (entry.isSymbolicLink()) continue;
    if (entry.isDirectory()) collectFiles(full, out);
    else if (entry.isFile()) out.push(full);
  }
}

/** 判断一行是否为「噪声」（代码围栏语言标记 / 可执行文件路径 / 语言映射） */
function isNoise(line) {
  const trimmed = line.trim();
  if (/^```/.test(trimmed)) return true;
  if (/powershell\.exe/i.test(line)) return true;
  if (/\b(pwsh|powershell)\s*-\s*(Command|File|NoProfile)/i.test(line)) return true;
  if (/["']?ps1["']?\s*:\s*["']powershell["']/i.test(line)) return true;
  if (/language[- ]?id|monaco|codemirror|highlight/i.test(line)) return true;
  return false;
}

const files = [];
for (const root of ROOTS) collectFiles(root, files);

const hits = [];
for (const file of files) {
  const ext = '.' + (file.split('.').pop() || '').toLowerCase();
  if (!TEXT_EXT.has(ext)) continue;
  let st;
  try { st = statSync(file); } catch { continue; }
  if (st.size > MAX_BYTES) continue;
  let text;
  try { text = readFileSync(file, 'utf8'); } catch { continue; }
  if (text.charCodeAt(0) === 0xfeff) text = text.slice(1);
  const lines = text.split(/\r?\n/);
  lines.forEach((line, idx) => {
    for (const name of OLD_NAMES) {
      // powershell 需词边界匹配，避免 PowerShell（大小写不敏感）之外的误伤由 isNoise 兜底
      const pattern = name === 'powershell'
        ? /powershell/gi
        : new RegExp(name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'gi');
      if (!pattern.test(line)) continue;
      pattern.lastIndex = 0;
      const noise = name === 'powershell' ? isNoise(line) : false;
      hits.push({
        name,
        file,
        line: idx + 1,
        noise,
        text: line.trim().slice(0, 220),
      });
    }
  });
}

const byName = {};
for (const name of OLD_NAMES) byName[name] = { real: [], noise: [] };
for (const hit of hits) {
  (hit.noise ? byName[hit.name].noise : byName[hit.name].real).push(hit);
}

mkdirSync(dirname('D:/dsh/logs/x'), { recursive: true });
writeFileSync('D:/dsh/logs/skill-name-refs.json', JSON.stringify({ generatedAt: new Date().toISOString(), byName }, null, 2), 'utf8');

console.log('scanned files:', files.length, ' total hits:', hits.length);
for (const name of OLD_NAMES) {
  const bucket = byName[name];
  console.log(`\n=== ${name} === real=${bucket.real.length} noise=${bucket.noise.length}`);
  for (const hit of bucket.real) {
    console.log(`  ${hit.file}:${hit.line}: ${hit.text}`);
  }
}
