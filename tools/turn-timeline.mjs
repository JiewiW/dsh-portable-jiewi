// 按真实 turn 切分时间线：每段的起止时间、工具调用、压缩次数、助手消息数
import { readFileSync, writeFileSync } from 'node:fs';
const [,, path, outPath] = process.argv;
const events = readFileSync(path, 'utf8').split('\n').filter(Boolean).map(l => { try { return JSON.parse(l); } catch { return null; } }).filter(Boolean);

const turns = [];
let cur = null;
for (const e of events) {
  if (e.type === 'turn/start') {
    cur = { n: e.data.turn, start: e.time, tools: [], compactions: 0, assistant: 0, prunes: 0, userTexts: [] };
    turns.push(cur);
  }
  if (!cur) continue;
  if (e.type === 'turn/end') cur.end = e.time;
  if (e.type === 'tool/call') cur.tools.push(e);
  if (e.type === 'compaction/start') cur.compactions++;
  if (e.type === 'compaction/prune') cur.prunes++;
  if (e.type === 'assistant/message') cur.assistant++;
  if (e.type === 'user/message' && e.data?.source?.kind === 'user') {
    const t = (e.data.content ?? []).map(p => p.text ?? '').join('');
    if (!t.startsWith('<system-reminder>') && !t.startsWith('Current runtime')) cur.userTexts.push(t.slice(0, 80));
  }
}

const fmt = t => new Date(t).toISOString().replace('T', ' ').slice(0, 19);
const out = [];
for (const t of turns) {
  const end = t.end ?? t.tools[t.tools.length - 1]?.time ?? t.start;
  const mins = ((end - t.start) / 60000).toFixed(1);
  const toolNames = {};
  for (const c of t.tools) toolNames[c.data.name] = (toolNames[c.data.name] ?? 0) + 1;
  const topTools = Object.entries(toolNames).sort((a, b) => b[1] - a[1]).map(([n, c]) => `${n}×${c}`).join(', ');
  out.push(`── Turn ${t.n}  ${fmt(t.start)} → ${fmt(end)} (${mins} min)`);
  out.push(`   助手消息=${t.assistant} 工具调用=${t.tools.length} 压缩=${t.compactions} prune=${t.prunes}`);
  if (t.userTexts.length) out.push(`   用户: ${t.userTexts.map(x => x.replace(/\n/g, ' ')).join(' | ')}`);
  out.push(`   工具: ${topTools}`);
  out.push('');
}
writeFileSync(outPath, out.join('\n'), 'utf8');
console.log(out.join('\n'));
