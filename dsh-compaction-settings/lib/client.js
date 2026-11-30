/**
 * lib/client.js —— 压缩调优设置页。
 *
 * 在设置面板注册「压缩调优」独立页（settings.section），读写 profile 中
 * compaction-basic 条目的 volatile Config 字段。namespace 固定为
 * "compaction-basic"（= 该条目在 dsh-base/cordis.patch.yml 里的 id）。
 *
 * 模块格式遵循 cordis client bundle 契约：
 *   window.__ModuleLoader__.load({ id, factory: (require) => { ...; return module.exports; } })
 *
 * 依赖（package.json dsh.client.inject 已声明）：
 *   @deepseek-ai/cordis, @deepseek-ai/dsh-client-ui-settings, @deepseek-ai/dsh-client-locale
 */
window.__ModuleLoader__.load({
  id: 'dsh-compaction-settings',
  factory: (require) => {
    var module = { exports: {} };
    var exports = module.exports;
    Object.defineProperty(exports, Symbol.toStringTag, { value: 'Module' });

    var React = require('react');
    var NS = 'dshCompactionSettings';
    // compaction-basic 在 web profile 里被顶层 disabled，运行在隔离组内，
    // 不会出现在 dsh-settings.describe() 的 namespace 列表里，无法直接绑定。
    // 改绑本插件自己的 namespace（顶层已激活，会被 describe 收录）；host 半边
    // 负责把值镜像到 compaction-basic 的 config，重启后生效。
    var PLUGIN_NS = 'dsh-compaction-settings';

    var zh = {
      tab: '压缩调优',
      title: '上下文压缩',
      intro: '调节 DSH 原生自动压缩的触发时机与保留量。设置保存在当前 profile 并同步到压缩后端，重启 DSH 后生效。',
      groupTrigger: '触发时机',
      groupRetain: '保留量',
      groupSummary: '摘要与目标',
      groupRetry: '重试与开关',
      hintTrigger: 'token 压力达到阈值时先修剪工具输出，再把最早的历史摘要掉。',
      hintRetain: '压缩后逐字保留多少近期历史。调大可减少信息丢失，但会给自动压缩留下更少空间。',
      hintSummary: '用哪个模型写摘要；留空则跟随当前会话模型。',
      hintRetry: 'auto 关闭后只剩手动 /compact；小窗口模型请下调 headroomTokens。',
      thresholdRatio: '触发窗口比例',
      thresholdRatioHint: '阈值公式里的窗口占比，默认 0.8。调高=更晚压缩。',
      headroomTokens: '压力余量（token）',
      headroomTokensHint: '输出预留之外的额外余量，默认 65536。小窗口模型必须下调，否则会过早且反复压缩。',
      retainRatio: '近期保留比例',
      retainRatioHint: '逐字保留的近期历史占 (窗口-输出) 的比例，默认 0.16。与下方的绝对 token 二选一。',
      retainTokens: '近期保留 token',
      retainTokensHint: '绝对预算版本；留空表示使用上面的比例。填了会覆盖比例。',
      summarizationProvider: '摘要提供方',
      summarizationProviderHint: '留空=跟随当前路由。',
      summarizationModel: '摘要模型',
      summarizationModelHint: '留空=跟随当前路由。',
      maxTokens: '摘要输出上限',
      maxTokensHint: '摘要请求的输出 token 上限，默认跟随 headroomTokens。',
      compactionRetries: '压缩重试次数',
      compactionRetriesHint: '压缩后压力仍高时的额外尝试次数，默认 1。',
      maxOverflowRetries: '溢出恢复次数',
      maxOverflowRetriesHint: '确认上下文溢出后的最多重试次数，默认 1；0=禁用恢复。',
      auto: '启用自动压缩',
      autoHint: '关闭后仅保留手动 /compact 与溢出恢复之外 none。',
      reset: '重置为默认',
      status: '已保存',
      saving: '保存中…',
      unavailable: '未检测到压缩调优配置（本插件 namespace 未就绪）。请确认补丁脚本已运行并重启 DSH。',
      numHint: '输入数字后按 Enter 或点击别处保存。',
    };

    var en = {
      tab: 'Compaction',
      title: 'Context Compaction',
      intro: 'Tune when DSH compacts automatically and how much recent history is kept verbatim. Settings persist to the current profile and are mirrored to the compaction backend; restart DSH to apply.',
      groupTrigger: 'Trigger',
      groupRetain: 'Retention',
      groupSummary: 'Summary target',
      groupRetry: 'Retries & switch',
      hintTrigger: 'When token pressure crosses the threshold, oversized tool output is pruned first, then the oldest history is summarized.',
      hintRetain: 'How much recent history is kept verbatim. Larger values reduce information loss but leave less room for compaction.',
      hintSummary: 'Which model writes the summary; leave blank to follow the current route.',
      hintRetry: 'With auto off only manual /compact remains; lower headroomTokens on small-window models.',
      thresholdRatio: 'Threshold window ratio',
      thresholdRatioHint: 'Window fraction in the threshold formula, default 0.8. Higher = compact later.',
      headroomTokens: 'Pressure headroom (tokens)',
      headroomTokensHint: 'Extra margin beyond the output reservation, default 65536. Lower it on small windows or compaction fires early and repeatedly.',
      retainRatio: 'Recent retain ratio',
      retainRatioHint: 'Fraction of (window - output) kept verbatim, default 0.16. Mutually exclusive with the absolute token budget below.',
      retainTokens: 'Recent retain tokens',
      retainTokensHint: 'Absolute budget; blank means use the ratio above. A value overrides the ratio.',
      summarizationProvider: 'Summary provider',
      summarizationProviderHint: 'Blank = follow the current route.',
      summarizationModel: 'Summary model',
      summarizationModelHint: 'Blank = follow the current route.',
      maxTokens: 'Summary max tokens',
      maxTokensHint: 'Output cap for the summary request, defaults to headroomTokens.',
      compactionRetries: 'Compaction retries',
      compactionRetriesHint: 'Extra attempts when pressure stays above threshold, default 1.',
      maxOverflowRetries: 'Overflow retries',
      maxOverflowRetriesHint: 'Max retries after a confirmed context overflow, default 1; 0 disables recovery.',
      auto: 'Automatic compaction',
      autoHint: 'When off, only manual /compact remains.',
      reset: 'Reset to default',
      status: 'Saved',
      saving: 'Saving…',
      unavailable: 'No compaction settings namespace detected (this plugin entry not ready). Ensure the patch script ran and restart DSH.',
      numHint: 'Type a number then press Enter or click away to save.',
    };

    var s = {
      section: { width: '100%', maxWidth: '760px', display: 'flex', flexDirection: 'column', gap: '12px' },
      intro: { margin: 0, color: 'var(--dsw-alias-label-tertiary)', fontSize: '13px', lineHeight: '20px' },
      block: { border: '1px solid var(--dsw-alias-border-l2)', borderRadius: '8px', padding: '14px 16px', display: 'flex', flexDirection: 'column', gap: '10px' },
      blockTitle: { margin: 0, fontSize: '14px', fontWeight: 600 },
      hint: { margin: 0, color: 'var(--dsw-alias-label-tertiary)', fontSize: '12px', lineHeight: '18px' },
      row: { display: 'flex', alignItems: 'flex-start', gap: '12px', paddingTop: '8px' },
      rowMain: { flex: 1, display: 'flex', flexDirection: 'column', gap: '2px' },
      label: { fontSize: '13px', fontWeight: 500 },
      fieldHint: { fontSize: '11px', color: 'var(--dsw-alias-label-tertiary)', lineHeight: '16px' },
      input: { width: '180px', boxSizing: 'border-box', border: '1px solid var(--dsw-alias-border-l2)', borderRadius: '6px', padding: '5px 8px', font: 'inherit', fontSize: '13px', background: 'transparent', color: 'var(--dsw-alias-label-primary)' },
      checkbox: { width: '16px', height: '16px', cursor: 'pointer', marginTop: '2px' },
      status: { fontSize: '12px', color: 'var(--dsw-alias-label-tertiary)', minHeight: '18px' },
      unavailable: { padding: '20px', color: 'var(--dsw-alias-label-tertiary)', fontSize: '13px', border: '1px solid var(--dsw-alias-border-l2)', borderRadius: '8px' },
    };

    var FIELDS = [
      { key: 'thresholdRatio', kind: 'number', group: 'trigger' },
      { key: 'headroomTokens', kind: 'number', group: 'trigger' },
      { key: 'retainRatio', kind: 'number', group: 'retain' },
      { key: 'retainTokens', kind: 'number', group: 'retain' },
      { key: 'summarizationProvider', kind: 'text', group: 'summary' },
      { key: 'summarizationModel', kind: 'text', group: 'summary' },
      { key: 'maxTokens', kind: 'number', group: 'summary' },
      { key: 'compactionRetries', kind: 'number', group: 'retry' },
      { key: 'maxOverflowRetries', kind: 'number', group: 'retry' },
      { key: 'auto', kind: 'bool', group: 'retry' },
    ];

    function CompactionSection(props) {
      var t = props.t;
      var scope = props.scope;
      var pair = React.useState({ message: '', busy: false });
      var state = pair[0];
      var setState = pair[1];

      var snap = scope.getSnapshot();
      var value = snap.value || {};

      function write(key, raw) {
        var parsed = raw;
        var field = FIELDS.filter(function (f) { return f.key === key; })[0];
        if (field && field.kind === 'number') {
          if (String(raw).trim() === '') {
            setState({ message: t('numHint'), busy: false });
            return;
          }
          parsed = Number(raw);
          if (!isFinite(parsed)) {
            setState({ message: t('numHint'), busy: false });
            return;
          }
        }
        setState({ message: t('saving'), busy: true });
        var rev = scope.getSnapshot().revision;
        scope.mutate([{ op: 'set', path: [key], value: parsed }], rev).then(function () {
          setState({ message: t('status'), busy: false });
        }, function () {
          setState({ message: t('saving'), busy: false });
        });
      }

      function renderField(field) {
        var current = value[field.key];
        var shown = current === undefined || current === null ? '' : String(current);
        var control;
        if (field.kind === 'bool') {
          control = React.createElement('input', {
            type: 'checkbox',
            style: s.checkbox,
            checked: current === true,
            onChange: function (e) { write(field.key, e.target.checked); },
          });
        } else {
          control = React.createElement('input', {
            type: field.kind === 'number' ? 'number' : 'text',
            style: s.input,
            defaultValue: shown,
            key: field.key + ':' + String(current),
            onBlur: function (e) {
              if (e.target.value !== shown) write(field.key, e.target.value);
            },
            onKeyDown: function (e) {
              if (e.key === 'Enter') { e.preventDefault(); e.currentTarget.blur(); }
            },
          });
        }
        return React.createElement('div', { key: field.key, style: s.row },
          React.createElement('div', { style: s.rowMain },
            React.createElement('span', { style: s.label }, t(field.key)),
            React.createElement('span', { style: s.fieldHint }, t(field.key + 'Hint'))
          ),
          control
        );
      }

      function block(titleKey, hintKey, group) {
        var fields = FIELDS.filter(function (f) { return f.group === group; });
        return React.createElement('div', { key: group, style: s.block },
          React.createElement('h4', { style: s.blockTitle }, t(titleKey)),
          React.createElement('p', { style: s.hint }, t(hintKey)),
          fields.map(renderField)
        );
      }

      return React.createElement('div', { style: s.section },
        React.createElement('h3', { style: s.blockTitle }, t('title')),
        React.createElement('p', { style: s.intro }, t('intro')),
        block('groupTrigger', 'hintTrigger', 'trigger'),
        block('groupRetain', 'hintRetain', 'retain'),
        block('groupSummary', 'hintSummary', 'summary'),
        block('groupRetry', 'hintRetry', 'retry'),
        React.createElement('div', { style: s.status }, state.busy ? state.message : state.message)
      );
    }

    function apply(ctx) {
      var t = ctx.locale.bind(NS);
      ctx.effect(function () { return ctx.locale.register(NS, { zh: zh, en: en }); }, NS + ':locale');

      ctx.effect(function () {
        return ctx.configForms.whileServed([PLUGIN_NS], function () {
          var scope = ctx.configForms.get(PLUGIN_NS);
          var Section = function () {
            React.useSyncExternalStore(
              function (cb) { return scope.subscribe(cb); },
              function () { return scope.getSnapshot(); },
              function () { return scope.getSnapshot(); }
            );
            return React.createElement(CompactionSection, { t: t, scope: scope });
          };
          return ctx.slots.inject('settings.section', function () {
            return ctx.slots.register({
              name: 'settings.section',
              id: 'compaction-settings',
              order: 26,
              label: function () { return t('tab'); },
              locale: NS,
            }, Section);
          });
        });
      }, NS + ':settings-section');
    }

    exports.apply = apply;
    exports.inject = ['slots', 'locale', 'configForms'];
    exports.CompactionSection = CompactionSection;
    exports.FIELDS = FIELDS;
    return module.exports;
  },
});
