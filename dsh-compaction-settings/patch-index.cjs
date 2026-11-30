/**
 * patch-index.js —— 由 DSH-fix-compaction-settings.ps1 调用的原子补丁器。
 *
 * 用 Node 直接改 dsh-compaction-basic/lib/index.js，避开 PowerShell here-string
 * 把 \t 当字面量导致多行锚点失配的问题。幂等：检测 marker 后直接退出。
 *
 * 补丁内容：
 *   1) 10 个标量 schema 常量追加 .volatile()，让 dsh-settings 把它们投影成可编辑字段。
 *   2) Config 里的 auto 字段同样 .volatile()。
 *   3) modelPolicy 内部改用独立的非 volatile 常量（避免 volatile 嵌套在数组对象里
 *      触发 validateVolatileSchema 错误）。
 *   4) constructor 里保留原始 config 引用，把 this.config 定义为 getter，每次读取
 *      都解包 volatile .get()，并用 globalThis.__DSH_COMPACTION_SETTINGS__（由
 *      dsh-compaction-settings 插件 host 半边写入）覆盖后重新 resolveConfig。
 *      跨 cordis:group 隔离组共享同一 Node 进程的 globalThis，设置页改动即时生效。
 *
 * 用法：node patch-index.js <index.js 绝对路径>
 */
'use strict';
const fs = require('fs');

const file = process.argv[2];
if (!file || !fs.existsSync(file)) {
  console.error('[patch-index] 目标文件不存在:', file);
  process.exit(2);
}

const MARKER = 'DSH-PATCH:compaction-volatile-settings';
let src = fs.readFileSync(file, 'utf8');

if (src.includes(MARKER)) {
  console.log('[patch-index] 已补丁，跳过');
  process.exit(0);
}

// ---- 锚点 1：10 个标量 schema 常量 ----
const fields = [
  ['thresholdRatio', 'const thresholdRatioSchema = z.number();', 'const thresholdRatioSchema = z.number().volatile();'],
  ['headroomTokens', 'const headroomTokensSchema = z.number().step(1).min(0);', 'const headroomTokensSchema = z.number().step(1).min(0).volatile();'],
  ['retainRatio', 'const retainRatioSchema = z.number();', 'const retainRatioSchema = z.number().volatile();'],
  ['retainTokens', 'const retainTokensSchema = z.number().step(1).min(0);', 'const retainTokensSchema = z.number().step(1).min(0).volatile();'],
  ['summarizationProvider', 'const summarizationProviderSchema = z.string();', 'const summarizationProviderSchema = z.string().volatile();'],
  ['summarizationModel', 'const summarizationModelSchema = z.string();', 'const summarizationModelSchema = z.string().volatile();'],
  ['maxTokens', 'const maxTokensSchema = z.number().step(1).min(1);', 'const maxTokensSchema = z.number().step(1).min(1).volatile();'],
  ['compactionRetries', 'const compactionRetriesSchema = z.number().step(1).min(0);', 'const compactionRetriesSchema = z.number().step(1).min(0).volatile();'],
  ['maxOverflowRetries', 'const maxOverflowRetriesSchema = z.number().step(1).min(0);', 'const maxOverflowRetriesSchema = z.number().step(1).min(0).volatile();'],
];

const missing = [];
for (const [name, oldText] of fields) {
  if (!src.includes(oldText)) missing.push(name);
}
const autoOld = 'auto: z.boolean()';
if (!src.includes(autoOld)) missing.push('auto');

// modelPolicy 原始块（用真实制表符）
const modelPolicyOld = [
  'const modelPolicy = z.object({',
  '\tprovider: z.string().required(),',
  '\tmodel: z.string().required(),',
  '\tthresholdRatio: thresholdRatioSchema,',
  '\theadroomTokens: headroomTokensSchema,',
  '\tretainRatio: retainRatioSchema,',
  '\tretainTokens: retainTokensSchema,',
  '\tsummarizationProvider: summarizationProviderSchema,',
  '\tsummarizationModel: summarizationModelSchema,',
  '\tmaxTokens: maxTokensSchema,',
  '\tcompactionRetries: compactionRetriesSchema,',
  '\tmaxOverflowRetries: maxOverflowRetriesSchema',
  '});',
].join('\n');
if (!src.includes(modelPolicyOld)) missing.push('modelPolicy');

// constructor 锚点
const ctorOld = [
  '\tconstructor(ctx, config = {}) {',
  '\t\tsuper(ctx);',
  '\t\tthis.config = resolveConfig(config);',
].join('\n');
if (!src.includes(ctorOld)) missing.push('constructor');

if (missing.length) {
  console.error('[patch-index] 以下锚点未匹配，拒绝打半截补丁:', missing.join(', '));
  console.error('[patch-index] DSH 升级后字段名/缩进可能变化，请人工核对锚点。');
  process.exit(3);
}

// ---- 应用锚点 1 ----
for (const [, oldText, newText] of fields) {
  src = src.replace(oldText, newText);
}
src = src.replace(autoOld, 'auto: z.boolean().volatile()');

// ---- 锚点 3：modelPolicy 用独立非 volatile 常量 ----
const plainConsts = [
  'const dshPlain_thresholdRatioSchema = z.number();',
  'const dshPlain_headroomTokensSchema = z.number().step(1).min(0);',
  'const dshPlain_retainRatioSchema = z.number();',
  'const dshPlain_retainTokensSchema = z.number().step(1).min(0);',
  'const dshPlain_summarizationProviderSchema = z.string();',
  'const dshPlain_summarizationModelSchema = z.string();',
  'const dshPlain_maxTokensSchema = z.number().step(1).min(1);',
  'const dshPlain_compactionRetriesSchema = z.number().step(1).min(0);',
  'const dshPlain_maxOverflowRetriesSchema = z.number().step(1).min(0);',
].join('\n');
const modelPolicyNew = [
  plainConsts,
  'const modelPolicy = z.object({',
  '\tprovider: z.string().required(),',
  '\tmodel: z.string().required(),',
  '\tthresholdRatio: dshPlain_thresholdRatioSchema,',
  '\theadroomTokens: dshPlain_headroomTokensSchema,',
  '\tretainRatio: dshPlain_retainRatioSchema,',
  '\tretainTokens: dshPlain_retainTokensSchema,',
  '\tsummarizationProvider: dshPlain_summarizationProviderSchema,',
  '\tsummarizationModel: dshPlain_summarizationModelSchema,',
  '\tmaxTokens: dshPlain_maxTokensSchema,',
  '\tcompactionRetries: dshPlain_compactionRetriesSchema,',
  '\tmaxOverflowRetries: dshPlain_maxOverflowRetriesSchema',
  '});',
].join('\n');
src = src.replace(modelPolicyOld, modelPolicyNew);

// ---- 锚点 4：constructor 保留引用 + this.config getter ----
const ctorNew = [
  '\tconstructor(ctx, config = {}) {',
  '\t\tsuper(ctx);',
  '\t\t/* ' + MARKER + ' */',
  '\t\t// 保留原始的 volatile 配置引用；每次读取 this.config 时解包 .get() 实时值。',
  '\t\t// 设置页改动通过 volatile 引用即时生效，无需事件监听或插件重挂。',
  '\t\tconst rawConfig = config;',
  '\t\tconst unwrap = (raw) => {',
  '\t\t\tconst out = {};',
  '\t\t\tfor (const [k, v] of Object.entries(raw ?? {})) {',
  "\t\t\t\tout[k] = (v && typeof v.get === 'function') ? v.get() : v;",
  '\t\t\t}',
  '\t\t\treturn out;',
  '\t\t};',
  '\t\tObject.defineProperty(this, "config", {',
  '\t\t\tconfigurable: true,',
  '\t\t\tenumerable: true,',
  '\t\t\tget: () => {',
  '\t\t\t\tconst base = unwrap(rawConfig);',
  '\t\t\t\tconst bridge = globalThis.__DSH_COMPACTION_SETTINGS__;',
  '\t\t\t\tconst merged = bridge && typeof bridge === "object" ? { ...base, ...bridge } : base;',
  '\t\t\t\treturn resolveConfig(merged);',
  '\t\t\t},',
  '\t\t});',
].join('\n');
src = src.replace(ctorOld, ctorNew);

fs.writeFileSync(file, src, 'utf8');
console.log('[patch-index] 补丁成功：schema volatile + modelPolicy 隔离 + config getter');
