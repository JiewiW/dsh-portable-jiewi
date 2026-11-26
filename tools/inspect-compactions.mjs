// 检查 compaction 事件：触发来源、前后 token 水位、阈值；并与模型 compress 工具调用对照
import { readFileSync, writeFileSync } from 'node:fs';
const [,, path, outPath] = process.argv;
const events = readFileSync(path, 'utf8').split('\n').filter(Boolean).map(l => { try { return JSON.parse(l); } catch { return null; } }).filter(Boolean);

// 1. 统计模型主动 compress 调用
const modelCompressCalls = events.filter(e => e.type === 'tool/call' && e.data?.name === 'compress');
const compStarts = events.filter(e => e.type === 'compaction/start');
const compEnds = events.filter(e => e.type === 'compaction/end');

const out = [];
out.push(`模型主动 compress 工具调用: ${modelCompressCalls.length}`);
out.push(`compaction/start 事件: ${compStarts.length}`);
out.push(`compaction/end 事件: ${compEnds.length}`);
out.push('');

// 2. 打印前 3 个 compaction/start 的完整数据结构
out.push('=== compaction/start 原始数据样例（前3个）===');
for (const e of compStarts.slice(0, 3)) out.push(JSON.stringify(e.data ?? e, null, 2).slice(0, 2000));
out.push('');
out.push('=== compaction/end 原始数据样例（前3个）===');
for (const e of compEnds.slice(0, 3)) out.push(JSON.stringify(e.data ?? e, null, 2).slice(0, 2000));

writeFileSync(outPath, out.join('\n'), 'utf8');
console.log(out.slice(0, 4).join('\n'));
