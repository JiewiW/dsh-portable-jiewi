// 提取真实用户消息（排除 system-reminder / runtime context 等注入）
import { readFileSync, writeFileSync } from 'node:fs';
const [,, path, outPath] = process.argv;
const events = readFileSync(path, 'utf8').split('\n').filter(Boolean).map(l => { try { return JSON.parse(l); } catch { return null; } }).filter(Boolean);

const real = [];
for (const e of events) {
  if (e.type !== 'user/message') continue;
  if (e.data?.source?.kind !== 'user') continue;
  const text = (e.data?.content ?? []).map(p => p.text ?? '').join('\n');
  if (!text.trim()) continue;
  if (text.startsWith('<system-reminder>')) continue;
  if (text.startsWith('Current runtime context')) continue;
  real.push(`[${new Date(e.time).toISOString()}] seq=${e.seq} rpc=${(e.data?.source?.rpcId ?? '').slice(0,8)} (${text.length} chars)\n${text}`);
}
writeFileSync(outPath, real.join('\n\n' + '='.repeat(80) + '\n\n'), 'utf8');
console.log(`real user messages: ${real.length}, chars=${real.reduce((s, m) => s + m.length, 0)}`);
