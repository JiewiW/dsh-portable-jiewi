/**
 * lib/config.js —— 本插件自有的配置 schema。
 *
 * 背景：@deepseek-ai/dsh-compaction-basic 在 web profile 里被 dsh-web-app
 * 顶层 disabled，真正的实例运行在 cordis:group 隔离组内，因此它的 entry
 * 不会出现在 dsh-settings.describe() 里，无法作为 settings namespace 绑定。
 *
 * 因此本插件声明同名字段的自有 volatile Config：namespace =
 * "dsh-compaction-settings"（顶层已激活，会被 describe 收录）。设置页读写
 * 这个 namespace，host 半边订阅变更并把值镜像到 compaction-basic 的 config
 * 条目，使其生效。
 *
 * 默认值与 @deepseek-ai/dsh-compaction-basic 的 resolveConfig 保持一致；
 * 字段设为 optional，留空表示沿用 compaction 后端默认。
 */
import z from '@deepseek-ai/schemastery';

const Config = z.object({
  thresholdRatio: z.number().volatile(),
  headroomTokens: z.number().step(1).min(0).volatile(),
  retainRatio: z.number().volatile(),
  retainTokens: z.number().step(1).min(0).volatile(),
  summarizationProvider: z.string().volatile(),
  summarizationModel: z.string().volatile(),
  maxTokens: z.number().step(1).min(1).volatile(),
  compactionRetries: z.number().step(1).min(0).volatile(),
  maxOverflowRetries: z.number().step(1).min(0).volatile(),
  auto: z.boolean().volatile(),
});

export { Config };
