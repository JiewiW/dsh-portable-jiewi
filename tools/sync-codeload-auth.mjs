/**
 * sync-codeload-auth.mjs —— 把 pnpm-workspace.yaml 的 codeload 授权条目
 * 同步成 pnpm-lock.yaml 里实际使用的 SHA。
 *
 * 为什么需要：pnpm 对 git 依赖要求 allowBuilds 里有一条「包名@codeload URL+完整SHA」
 * 的授权，且必须与 lock 里的形态逐字符一致，否则报
 * ERR_PNPM_GIT_DEP_PREPARE_NOT_ALLOWED。每次 repin（改 tag/commit）后 lock 的 SHA 变了，
 * 授权条目就得跟着改 —— 手工改极易漏，本脚本负责这件事，且幂等。
 *
 * 用法：node tools/sync-codeload-auth.mjs [profileDir]
 *   profileDir 缺省为脚本同级的 ../profile
 */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const profileDir = process.argv[2] || path.join(here, '..', 'profile');

const lockPath = path.join(profileDir, 'pnpm-lock.yaml');
const wsPath = path.join(profileDir, 'pnpm-workspace.yaml');

const lock = fs.readFileSync(lockPath, 'utf8');
let ws = fs.readFileSync(wsPath, 'utf8');

// 从 lock 里收集 包名 -> SHA（codeload tarball 形态）
const owners = {};
const re = /https:\/\/codeload\.github\.com\/([^/\s]+)\/([^/\s]+)\/tar\.gz\/([a-f0-9]{40})/g;
let m;
while ((m = re.exec(lock))) {
  owners[`${m[1]}/${m[2]}`] = m[3];
}

const names = Object.keys(owners).sort();
let changed = 0;
const missing = [];

for (const ownerRepo of names) {
  const sha = owners[ownerRepo];
  const pkg = ownerRepo.split('/')[1];
  const prefix = `${pkg}@https://codeload.github.com/${ownerRepo}/tar.gz/`;
  const idx = ws.indexOf(prefix);
  if (idx === -1) {
    missing.push(pkg);
    continue;
  }
  const shaStart = idx + prefix.length;
  const oldSha = ws.slice(shaStart, shaStart + 40);
  if (oldSha !== sha) {
    ws = ws.slice(0, shaStart) + sha + ws.slice(shaStart + 40);
    changed += 1;
    console.log(`  更新 ${pkg}: ${oldSha.slice(0, 8)} -> ${sha.slice(0, 8)}`);
  }
}

fs.writeFileSync(wsPath, ws, 'utf8');

console.log(`\nlock 中 git 依赖 ${names.length} 个，授权 SHA 改动 ${changed} 处。`);
if (missing.length) {
  console.log(`⚠ 以下包在 workspace.yaml 中没有授权条目，需手工补：${missing.join(', ')}`);
  process.exitCode = 2;
}

// 复核：每个 lock SHA 都能在 workspace 里找到对应授权
const wsNow = fs.readFileSync(wsPath, 'utf8');
let bad = 0;
for (const ownerRepo of names) {
  const want = `${ownerRepo}/tar.gz/${owners[ownerRepo]}`;
  if (!wsNow.includes(want)) {
    bad += 1;
    console.log(`  ❌ 未匹配: ${want}`);
  }
}
console.log(bad === 0 ? '✅ 全部 git 依赖授权与 lock 一致' : `❌ ${bad} 项不一致`);
if (bad !== 0) process.exitCode = 1;
