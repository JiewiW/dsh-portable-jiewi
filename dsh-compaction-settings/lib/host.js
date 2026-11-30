/**
 * lib/host.js —— dsh-compaction-settings 的宿主半边。
 *
 * 导出自有 volatile Config（namespace = "dsh-compaction-settings"），
 * 让 dsh-settings.describe() 收录它——这是设置页标签出现的前提。
 * 真正的 @deepseek-ai/dsh-compaction-basic 在 web profile 里顶层 disabled，
 * 实例运行在 cordis:group 隔离组内，不是 describe() 可见的顶层条目，
 * 因此不能直接绑定它的 namespace。
 *
 * 桥接：本插件把自己的 volatile 配置值持续同步到 globalThis 上的共享对象，
 * compaction engine 的 config getter（由修补脚本注入）读取该对象并覆盖自身
 * 配置。跨隔离组共享同一 Node 进程的 globalThis，因此设置页改动能实时生效。
 */
import { Config } from './config.js';

const inject = [];
const name = 'dsh-compaction-settings';

const BRIDGE_KEY = '__DSH_COMPACTION_SETTINGS__';
const FIELDS = [
  'thresholdRatio', 'headroomTokens', 'retainRatio', 'retainTokens',
  'summarizationProvider', 'summarizationModel', 'maxTokens',
  'compactionRetries', 'maxOverflowRetries', 'auto',
];

/** 读 volatile 字段的实时值（兼容普通值 / { get() } 引用）。 */
function unwrap(value) {
  return value && typeof value.get === 'function' ? value.get() : value;
}

function snapshotConfig(config) {
  const out = {};
  for (const key of FIELDS) {
    const value = unwrap(config && config[key]);
    if (value !== undefined) out[key] = value;
  }
  return out;
}

function apply(ctx, config) {
  const bridge = () => {
    const snap = snapshotConfig(config);
    if (Object.keys(snap).length === 0) {
      // 设置被清空：删除桥接对象，让 engine 回退到 compaction-basic 自身默认。
      delete globalThis[BRIDGE_KEY];
      return;
    }
    globalThis[BRIDGE_KEY] = snap;
  };
  bridge();
  const timer = setInterval(bridge, 1500);
  timer.unref?.();
  ctx.effect(() => () => clearInterval(timer), 'compaction-settings:bridge');
}

export { inject, name, Config, apply };
