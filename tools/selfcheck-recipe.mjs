#!/usr/bin/env node
// selfcheck-recipe.mjs —— 配方自洽性检查（缺陷报告 §6.5）。
//
// 背景：dsh-portable 曾引用 tools/patch-softcut-port-022.mjs 却从未把它入库，
// 新机启动自检直接 MODULE_NOT_FOUND。这类"配方内部引用了不存在的兄弟文件"
// 在打包机上很难发现（工作区里恰好有），只有静态自洽性检查能提前拦住。
//
// 检查项：
//   1. 扫描仓库内所有 .ps1，提取 Join-Path $DshRoot / $PSScriptRoot / $RepoRoot
//      和裸 'tools\xxx.mjs' / 'tools/xxx.mjs' 形式的相对文件引用；
//      对每个引用验证仓库内确实存在对应文件（.mjs/.ps1/.json/.yaml/.yml）。
//   2. 扫描 DSH.ps1 的 $checks 列表里的 File 项，验证文件存在。
//   3. 扫描 bootstrap.ps1 的 profile 部署清单，验证 profile/ 下文件存在。
//
// 用法：node tools/selfcheck-recipe.mjs [--root <repo-root>]
// Exit: 0 全部自洽；1 发现缺失/漂移。

import { existsSync, readFileSync, readdirSync, statSync } from 'node:fs';
import { dirname, join, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = (() => {
  const i = process.argv.indexOf('--root');
  if (i >= 0 && process.argv[i + 1]) return resolve(process.argv[i + 1]);
  return resolve(HERE, '..');
})();

const walk = (dir, out = []) => {
  for (const e of readdirSync(dir, { withFileTypes: true })) {
    if (e.name === '.git' || e.name === 'node_modules') continue;
    const full = join(dir, e.name);
    if (e.isDirectory()) walk(full, out);
    else out.push(full);
  }
  return out;
};

const allFiles = walk(ROOT);
const rel = (p) => p.slice(ROOT.length + 1).split(sep).join('/');
const ps1Files = allFiles.filter((p) => p.endsWith('.ps1'));

const missing = [];
const addMissing = (source, target, kind) => {
  // 目标按仓库根解析；也允许相对 tools/ 目录（脚本自身所在处）
  const candidates = [
    resolve(ROOT, target),
    resolve(HERE, target),
  ];
  if (!candidates.some(existsSync)) missing.push({ source, target, kind });
};

// 1) Join-Path <root-var> '<rel>' 与裸 'tools\xxx.ext' 引用
const joinRe = /Join-Path\s+\$(?:DshRoot|PSScriptRoot|RepoRoot|ProfileSource|ProfileTarget)\s+'([^']+\.(?:mjs|ps1|json|yaml|yml|npmrc))'/g;
const bareRe = /'(tools[\\/][^']+\.(?:mjs|ps1|json|yaml|yml))'/g;
for (const f of ps1Files) {
  const text = readFileSync(f, 'utf8').replace(/^\uFEFF/, '');
  for (const re of [joinRe, bareRe]) {
    re.lastIndex = 0;
    let m;
    while ((m = re.exec(text)) !== null) {
      const target = m[1].replace(/\\/g, '/');
      // 跳过明显是"目标机上才存在"的动态路径（含通配符或 env 变量值）
      if (/[<>*{}$]/.test(target)) continue;
      // 运行时路径不是配方文件：node_modules/ 下的一切由 pnpm 安装产生
      if (target.startsWith('node_modules/')) continue;
      // profile 部署目标：ProfileTarget 下的文件在仓库里对应 profile/ 前缀
      if (m[0].includes('$ProfileTarget') || (rel(f) === 'bootstrap.ps1' && /patch\.yml|package\.json|pnpm-|\.npmrc|cordis\.yml/.test(target))) {
        const mapped = 'profile/' + target;
        if (existsSync(resolve(ROOT, mapped))) continue;
      }
      addMissing(rel(f), target, 'JoinPath/裸引用');
    }
  }
}

// 2) DSH.ps1 $checks 里的 File 项
const dshPath = join(ROOT, 'DSH.ps1');
if (existsSync(dshPath)) {
  const text = readFileSync(dshPath, 'utf8').replace(/^\uFEFF/, '');
  const fileRe = /@\{\s*File\s*=\s*'([^']+)'/g;
  let m;
  while ((m = fileRe.exec(text)) !== null) addMissing('DSH.ps1#checks', m[1], '自检链 File');
}

// 3) bootstrap.ps1 profile 部署清单
const bootPath = join(ROOT, 'bootstrap.ps1');
if (existsSync(bootPath)) {
  const text = readFileSync(bootPath, 'utf8').replace(/^\uFEFF/, '');
  const match = text.match(/foreach\s*\(\s*\$name in @\(([^)]*)\)\s*\)/);
  if (match) {
    const names = [...match[1].matchAll(/'([^']+)'/g)].map((x) => x[1]);
    for (const name of names) addMissing('bootstrap.ps1#profile-deploy', 'profile/' + name, 'profile 部署清单');
  }
}

if (missing.length === 0) {
  console.log('[selfcheck-recipe] ✓ 配方自洽：所有脚本引用/自检链/部署清单指向的文件均存在。');
  process.exit(0);
}
console.log('[selfcheck-recipe] ✗ 发现 ' + missing.length + ' 处悬空引用：');
for (const x of missing) console.log('  - [' + x.kind + '] ' + x.source + ' → ' + x.target + '（不存在）');
process.exit(1);
