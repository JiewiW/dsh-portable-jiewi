// 探测会话 JSONL 中各事件的真实字段形状
import { readFileSync } from 'node:fs';
const [,, path] = process.argv;
const events = readFileSync(path, 'utf8').split('\n').filter(Boolean).map(l => { try { return JSON.parse(l); } catch { return null; } }).filter(Boolean);

const seen = {};
for (const e of events) {
  if (!seen[e.type]) {
    seen[e.type] = e;
  }
}
for (const t of ['user/message', 'assistant/message', 'turn/start', 'agent/inbox/spliced', 'session/title', 'tool/call']) {
  const e = seen[t];
  if (!e) { console.log(`\n### ${t}: NONE`); continue; }
  console.log(`\n### ${t}`);
  console.log('top keys:', Object.keys(e).join(', '));
  const clone = JSON.parse(JSON.stringify(e));
  const str = JSON.stringify(clone, null, 1);
  console.log(str.slice(0, 1500));
}

// user/message 里找有实际文字的
console.log('\n### user/message samples with non-empty text:');
let n = 0;
for (const e of events) {
  if (e.type !== 'user/message') continue;
  const s = JSON.stringify(e);
  if (s.length > 200) {
    console.log('---', s.slice(0, 800));
    if (++n >= 3) break;
  }
}
