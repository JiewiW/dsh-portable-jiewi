// Compute the real token waterline from per-message usage, and check whether
// bili's compaction-refusal errors were ever surfaced into model-visible messages.
import fs from 'node:fs';

const lines = fs.readFileSync('D:/dsh/554d7536-2b99-4f09-a6ee-3b5621a09056.jsonl', 'utf8').split('\n').filter(Boolean);

const byTurn = new Map();
let peak = { v: 0, at: '' };
let refusalInAnyMessage = 0;
let refusalInUserMessage = 0;

for (const line of lines) {
  let e;
  try { e = JSON.parse(line); } catch { continue; }

  if (e.type === 'assistant/message' && e.data?.usage) {
    const u = e.data.usage;
    const t = e.data.turn;
    const seen = (u.cacheReadTokens || 0) + (u.inputTokens || 0); // what the model actually received
    const g = byTurn.get(t) || { n: 0, maxSeen: 0, sumOut: 0, sumUncached: 0, sumCache: 0 };
    g.n++;
    g.maxSeen = Math.max(g.maxSeen, seen);
    g.sumOut += u.outputTokens || 0;
    g.sumUncached += u.inputTokens || 0;
    g.sumCache += u.cacheReadTokens || 0;
    byTurn.set(t, g);
    if (seen > peak.v) peak = { v: seen, at: new Date(e.time).toISOString(), turn: t };
  }

  const raw = JSON.stringify(e.data ?? {});
  if (raw.includes('dsh_compaction_refused')) {
    refusalInAnyMessage++;
    if (e.type === 'user/message') refusalInUserMessage++;
  }
}

console.log('peak model-visible input tokens =', peak);
console.log('\nper turn (n assistant msgs | max input seen by model | sum output | sum uncached input | sum cache-read):');
for (const [t, g] of [...byTurn].sort((a, b) => a[0] - b[0])) {
  console.log(`T${t}: n=${g.n} maxSeen=${g.maxSeen} out=${g.sumOut} uncached=${g.sumUncached} cacheRead=${g.sumCache}`);
}
console.log('\nevents carrying dsh_compaction_refused:', refusalInAnyMessage, '| of which user/message (model-visible):', refusalInUserMessage);
