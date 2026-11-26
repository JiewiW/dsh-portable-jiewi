// 只读分析脚本：解析 dump 出的会话 JSONL，输出轨迹摘要
// 用法: node analyze-sidecoder-session.mjs <input.jsonl> <outdir>
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { resolve } from 'node:path';

const [,, inputPath, outDirArg] = process.argv;
if (!inputPath || !outDirArg) {
  console.error('usage: node analyze-sidecoder-session.mjs <input.jsonl> <outdir>');
  process.exit(1);
}
const outDir = resolve(outDirArg);
mkdirSync(outDir, { recursive: true });

const lines = readFileSync(resolve(inputPath), 'utf8').split('\n').filter(Boolean);
const events = [];
for (const line of lines) {
  try { events.push(JSON.parse(line)); } catch { /* torn */ }
}

const w = (name, content) => {
  writeFileSync(resolve(outDir, name), content, 'utf8');
  console.log(`${name}: ${content.length} chars`);
};

// 1. 会话头
const head = events.find(e => e.type === 'session');
w('00-head.txt', JSON.stringify(head?.data ?? head, null, 2));

// 2. 时间范围与事件类型分布
const typeCount = {};
let firstTs = null, lastTs = null;
for (const e of events) {
  typeCount[e.type] = (typeCount[e.type] ?? 0) + 1;
  const ts = e.time ?? e.ts ?? e.timestamp ?? e.data?.timestamp ?? e.data?.createdAt;
  if (ts) {
    if (!firstTs || ts < firstTs) firstTs = ts;
    if (!lastTs || ts > lastTs) lastTs = ts;
  }
}

// 3. 用户消息全文时间线
const fmtTime = t => (typeof t === 'number') ? new Date(t).toISOString() : (t ?? '');
const userMsgs = [];
for (const e of events) {
  if (e.type !== 'user/message') continue;
  const parts = e.data?.content ?? [];
  const text = parts.map(p => p.text ?? '').join('\n');
  // 过滤系统注入的提示块，只保留真实用户输入：无 system-reminder 前缀且 source.kind=user
  const kind = e.data?.source?.kind;
  userMsgs.push(`[${fmtTime(e.time)}] seq=${e.seq} kind=${kind} (${text.length} chars)\n${text}`);
}
w('01-user-messages.txt', userMsgs.join('\n\n' + '='.repeat(80) + '\n\n'));

// 4. assistant 正式 text 输出（仅 text，不含 reasoning），带序号与时间
const texts = [];
let assistantIdx = 0;
for (const e of events) {
  if (e.type !== 'assistant/message') continue;
  assistantIdx += 1;
  const parts = e.data?.message?.content ?? [];
  const t = parts.filter(p => p.type === 'text').map(p => p.text ?? '').join('\n');
  if (t.trim()) texts.push(`#${assistantIdx} seq=${e.seq} [${fmtTime(e.time)}] turn=${e.data?.turn} step=${e.data?.step} (${t.length} chars)\n${t}`);
}
w('02-assistant-text.txt', texts.join('\n\n' + '-'.repeat(60) + '\n\n'));

// 5. 工具调用统计：按工具名 + 参数摘要
const toolCalls = {};
const toolSeq = [];
for (const e of events) {
  if (e.type !== 'tool/call') continue;
  const name = e.data?.name ?? e.data?.toolName ?? 'unknown';
  toolCalls[name] = (toolCalls[name] ?? 0) + 1;
  let argSummary = '';
  try {
    const args = typeof e.data?.arguments === 'string' ? JSON.parse(e.data.arguments) : e.data?.arguments;
    if (args) {
      if (args.command) argSummary = String(args.command).slice(0, 160).replace(/\s+/g, ' ');
      else if (args.file_path) argSummary = args.file_path;
      else if (args.pattern) argSummary = 'pattern=' + String(args.pattern).slice(0, 100);
      else if (args.url) argSummary = args.url;
      else if (args.prompt) argSummary = 'prompt: ' + String(args.prompt).slice(0, 120);
      else argSummary = JSON.stringify(args).slice(0, 160);
    }
  } catch { argSummary = '(parse fail)'; }
  toolSeq.push(`${String(toolSeq.length + 1).padStart(4)} [${fmtTime(e.time)}] ${name}  ${argSummary}`);
}
const statLines = Object.entries(toolCalls).sort((a, b) => b[1] - a[1]).map(([n, c]) => `${String(c).padStart(5)}  ${n}`);
w('03-tool-stats.txt', `时间范围: ${firstTs} ~ ${lastTs}\n事件类型:\n${Object.entries(typeCount).sort((a,b)=>b[1]-a[1]).map(([t,c])=>`  ${String(c).padStart(5)} ${t}`).join('\n')}\n\n工具调用:\n${statLines.join('\n')}`);
w('04-tool-sequence.txt', toolSeq.join('\n'));

// 6. 关键词定位：停止内核考古 / 停止猜测 / 考古 / 猜测
const keywords = ['停止内核考古', '内核考古', '停止猜测', '停止', '考古'];
const hits = [];
for (let i = 0; i < events.length; i++) {
  const e = events[i];
  let body = '';
  if (e.type === 'assistant/message') {
    const parts = e.data?.message?.content ?? [];
    body = parts.map(p => `[${p.type}] ${p.text ?? ''}`).join('\n');
  } else if (e.type === 'user/message') {
    body = e.data?.content?.map(p => p.text ?? '').join('\n') ?? '';
  }
  for (const kw of keywords) {
    if (body.includes(kw)) {
      const idx = body.indexOf(kw);
      hits.push(`event#${i} type=${e.type} seq=${e.seq} [${fmtTime(e.time)}] kw=${kw}\n...${body.slice(Math.max(0, idx - 300), idx + 400)}...`);
      break;
    }
  }
}
w('05-keyword-hits.txt', hits.join('\n\n' + '='.repeat(80) + '\n\n'));

console.log(`\nevents=${events.length}, users=${userMsgs.length}, assistantText=${texts.length}, toolCalls=${toolSeq.length}, kwHits=${hits.length}`);
