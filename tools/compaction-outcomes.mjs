// 统计 372 次 compaction 的成败、触发间隔、与前后 step 的关系
import { readFileSync, writeFileSync } from 'node:fs';
const [,, path, outPath] = process.argv;
const events = readFileSync(path, 'utf8').split('\n').filter(Boolean).map(l => { try { return JSON.parse(l); } catch { return null; } }).filter(Boolean);

const starts = events.filter(e => e.type === 'compaction/start');
const ends = events.filter(e => e.type === 'compaction/end');
const endById = new Map(ends.map(e => [e.data?.compactionId, e]));

let ok = 0, refused = 0, otherErr = 0;
const byTurn = {};
const gaps = [];
let prevTime = null;
for (const s of starts) {
  const turn = s.data?.turn;
  byTurn[turn] = (byTurn[turn] ?? 0) + 1;
  if (prevTime !== null) gaps.push(s.time - prevTime);
  prevTime = s.time;
  const end = endById.get(s.data?.compactionId);
  if (!end) { otherErr++; continue; }
  if (end.data?.error) {
    if (end.data.error.includes('dsh_compaction_refused')) refused++;
    else otherErr++;
  } else ok++;
}

const out = [];
out.push(`成功=${ok}  被bili拒绝=${refused}  其他错误/无end=${otherErr}`);
out.push(`各 turn compaction 次数: ${JSON.stringify(byTurn)}`);
gaps.sort((a, b) => a - b);
const stat = arr => arr.length ? { min: arr[0], p50: arr[Math.floor(arr.length/2)], max: arr[arr.length-1] } : null;
out.push(`触发间隔(ms) min/p50/max: ${JSON.stringify(stat(gaps))}`);
const under5 = gaps.filter(g => g < 5000).length;
const under15 = gaps.filter(g => g < 15000).length;
out.push(`间隔<5s: ${under5}/${gaps.length} ; <15s: ${under15}/${gaps.length}`);

// 看成功的（若有）end 长什么样
const successEnd = ends.find(e => !e.data?.error);
if (successEnd) out.push('\n成功 end 样例: ' + JSON.stringify(successEnd.data ?? successEnd).slice(0, 1500));
// 其他错误样例
const other = ends.find(e => e.data?.error && !e.data.error.includes('dsh_compaction_refused'));
if (other) out.push('\n其他错误样例: ' + other.data.error.slice(0, 800));

writeFileSync(outPath, out.join('\n'), 'utf8');
console.log(out.join('\n'));
