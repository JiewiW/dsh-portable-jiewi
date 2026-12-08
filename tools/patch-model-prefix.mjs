#!/usr/bin/env node
/**
 * patch-model-prefix.mjs — 给 DSH 模型选择器的显示名自动加 provider 前缀
 * （Qwen3.8-Max -> Qoder/Qwen3.8-Max）。
 *
 * 目标文件：@deepseek-ai/dsh-client-ui-model-selection/lib/client.js
 * 幂等：文件里出现 MARKER 即视为已打补丁，直接退出 0。
 * 退出码：0 成功/已打过；2 锚点漂移（任何锚点命中数 != 1，整份不改）；3 找不到目标文件。
 * 落盘方式：临时文件 + rename 覆盖，先断开 pnpm store 硬链接，避免污染 store 原版。
 */
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { fileURLToPath } from 'node:url';

const MARKER = 'dsh-provider-prefix:v1';
const PKG = path.join('@deepseek-ai', 'dsh-client-ui-model-selection', 'lib', 'client.js');
// 搜索根一律动态推导：仓库自身（本文件在 <repo>/tools/）+ 本机 profile。
// 需要补充其它布局时用 DSH_EXTRA_KERNEL_ROOTS（分号/逗号分隔）。
const REPO_ROOT = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const ROOTS = [
  path.join(REPO_ROOT, 'node_modules', '.pnpm'),
  path.join(os.homedir(), '.dsh', 'profiles', 'web', 'node_modules'),
  path.join(os.homedir(), '.dsh', 'profiles', 'web', 'node_modules', '.pnpm'),
  ...(process.env.DSH_EXTRA_KERNEL_ROOTS || '')
    .split(/[;,]/)
    .map((s) => s.trim())
    .filter(Boolean),
];

/** 在 .pnpm 哈希目录里找包；返回所有命中的绝对路径。 */
function findTargets() {
  const hits = new Set();
  for (const root of ROOTS) {
    if (!fs.existsSync(root)) continue;
    const direct = path.join(root, PKG);
    if (fs.existsSync(direct)) hits.add(fs.realpathSync(direct));
    for (const entry of fs.readdirSync(root, { withFileTypes: true })) {
      if (!entry.isDirectory() || !entry.name.startsWith('@deepseek-ai+dsh-client-ui-')) continue;
      const candidate = path.join(root, entry.name, 'node_modules', PKG);
      if (fs.existsSync(candidate)) hits.add(fs.realpathSync(candidate));
    }
  }
  return [...hits];
}

/** 行级锚点：每条按「trim 后等值 / 包含」精确匹配一行，命中数必须为 1。 */
const ANCHORS = {
  orderFn: { kind: 'startsWith', text: 'function orderModelProviders(groups) {' },
  modelLabel: { kind: 'includes', text: 'const modelLabel = waiting ?' },
  titleName: { kind: 'equals', text: 'title: model.name,' },
  childrenName: { kind: 'equals', text: 'children: model.name' },
  paletteLabel: { kind: 'equals', text: 'label: model.name,' },
  rankByName: { kind: 'includes', text: 'rankByName)(group.models, showSearch ? query.trim() : "")' },
};

function locate(lines, anchor, file) {
  const matches = [];
  for (let index = 0; index < lines.length; index += 1) {
    const trimmed = lines[index].trim();
    if (anchor.kind === 'equals' && trimmed === anchor.text) matches.push(index);
    else if (anchor.kind === 'startsWith' && trimmed.startsWith(anchor.text)) matches.push(index);
    else if (anchor.kind === 'includes' && trimmed.includes(anchor.text)) matches.push(index);
  }
  if (matches.length !== 1) {
    throw new Error(`锚点漂移 [${anchor.text}] 命中 ${matches.length} 次（需要 1 次）于 ${file}`);
  }
  return matches[0];
}

/** 追加在 orderModelProviders 之后的辅助函数块，缩进跟随宿主（1 个制表符基准）。 */
const HELPER = [
  '\t\t/** bili dsh-provider-prefix:v1 — provider 显示名作模型名前缀（去掉 CN/国际版 之类地区后缀）。 */',
  '\t\tfunction providerPrefixName(group, t) {',
  '\t\t\tconst raw = group.id === "deepseek-account" ? t("provider.account") : group.name ?? group.id;',
  '\t\t\treturn String(raw ?? "").replace(/\\s*(CN|国际版|International|Global|国际)\\s*$/i, "").trim();',
  '\t\t}',
  '\t\t/** 渲染用显示名：已带同一前缀则原样返回，避免重复。仅影响显示，选择与请求体仍用 id。 */',
  '\t\tfunction prefixedModelLabel(group, model, t) {',
  '\t\t\tconst name = model.name ?? model.id;',
  '\t\t\tconst prefix = providerPrefixName(group, t);',
  '\t\t\tif (prefix === "" || name.startsWith(`${prefix}/`)) return name;',
  '\t\t\treturn `${prefix}/${name}`;',
  '\t\t}',
];

function patchOne(file) {
  const original = fs.readFileSync(file, 'utf8');
  if (original.includes(MARKER)) return { file, status: 'already' };

  const lines = original.split('\n');
  const orderIndex = locate(lines, ANCHORS.orderFn, file);
  let closeIndex = -1;
  for (let index = orderIndex + 1; index < lines.length; index += 1) {
    if (lines[index].trim() === '}') { closeIndex = index; break; }
  }
  if (closeIndex === -1) throw new Error(`未找到 orderModelProviders 收尾 } 于 ${file}`);

  const labelIndex = locate(lines, ANCHORS.modelLabel, file);
  const titleIndex = locate(lines, ANCHORS.titleName, file);
  const childrenIndex = locate(lines, ANCHORS.childrenName, file);
  const paletteIndex = locate(lines, ANCHORS.paletteLabel, file);
  const rankIndex = locate(lines, ANCHORS.rankByName, file);

  lines[titleIndex] = lines[titleIndex].replace('title: model.name,', 'title: prefixedModelLabel(group, model, t),');
  lines[childrenIndex] = lines[childrenIndex].replace('children: model.name', 'children: prefixedModelLabel(group, model, t)');
  lines[paletteIndex] = lines[paletteIndex].replace('label: model.name,', 'label: prefixedModelLabel(group, model, t),');
  lines[rankIndex] = lines[rankIndex].replace(
    'rankByName)(group.models, showSearch ? query.trim() : "")',
    'rankByName)(group.models.map((model) => ({ ...model, name: prefixedModelLabel(group, model, t) })), showSearch ? query.trim() : "")',
  );
  lines[labelIndex] = lines[labelIndex].replace(
    'currentChoice?.model.name',
    '(currentChoice ? prefixedModelLabel(currentChoice.group, currentChoice.model, t) : void 0)',
  );
  lines.splice(closeIndex + 1, 0, ...HELPER);

  const patched = lines.join('\n');
  const tempPath = `${file}.dsh-prefix-tmp`;
  fs.writeFileSync(tempPath, patched, 'utf8');
  fs.renameSync(tempPath, file);

  const after = fs.readFileSync(file, 'utf8');
  const checks = [MARKER, 'function prefixedModelLabel(group, model, t) {', 'title: prefixedModelLabel(group, model, t),',
    'children: prefixedModelLabel(group, model, t)', 'label: prefixedModelLabel(group, model, t),',
    'prefixedModelLabel(currentChoice.group, currentChoice.model, t)',
    'rankByName)(group.models.map((model) => ({ ...model, name: prefixedModelLabel(group, model, t) }))'].filter((needle) => after.includes(needle));
  if (checks.length !== 7) throw new Error(`写后校验失败：${checks.length}/7 于 ${file}`);
  return { file, status: 'patched', hardlinks: fs.statSync(file).nlink, bytes: after.length };
}

function main() {
  const checkOnly = process.argv.includes('--check');
  const targets = findTargets();
  if (targets.length === 0) { console.error('未找到目标 client.js（检查 ROOTS）'); process.exit(3); }
  console.log(`目标 ${targets.length} 份：`);
  for (const file of targets) console.log('  ' + file);
  if (checkOnly) {
    for (const file of targets) {
      const lines = fs.readFileSync(file, 'utf8').split('\n');
      const stat = fs.statSync(file);
      const report = Object.entries(ANCHORS).map(([name, anchor]) => {
        let count = 0;
        for (const line of lines) {
          const trimmed = line.trim();
          if (anchor.kind === 'equals' && trimmed === anchor.text) count += 1;
          else if (anchor.kind === 'startsWith' && trimmed.startsWith(anchor.text)) count += 1;
          else if (anchor.kind === 'includes' && trimmed.includes(anchor.text)) count += 1;
        }
        return `${name}=${count}`;
      });
      console.log(`[check] nlink=${stat.nlink} bytes=${stat.size} lines=${lines.length} marker=${fs.readFileSync(file, 'utf8').includes(MARKER)} ${report.join(' ')}`);
    }
    return;
  }
  for (const file of targets) {
    const result = patchOne(file);
    console.log(result.status === 'already' ? `已打过：${result.file}` : `已打补丁：${result.file}（nlink=${result.hardlinks}，${result.bytes}B）`);
  }
  console.log('完成。刷新浏览器页面（Ctrl+F5）生效；pnpm install 后需重跑本脚本。');
}

try { main(); } catch (error) { console.error('中止，未改动任何文件：', error.message); process.exit(2); }
