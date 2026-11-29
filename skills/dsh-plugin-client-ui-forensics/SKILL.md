---
name: "dsh-plugin-client-ui-forensics"
description: "宿主注入式 UI 插件的分层取证排查（DSH 及同类 Web 宿主）：当客户端插件按钮/面板/槽位不渲染、渲染了但状态不更新、改动后不生效或整体消失时加载。触发词：排查插件 UI 不渲染、状态失效、点击切换无效、setState 已调用但值不变、改动后按钮消失、热调/会话级状态取不到、combo bundle 不生效、注册失败、面板打开瞬间旧值、卡读取状态中、浏览器挂起fetch污染、读React fiber取证。覆盖症状：data-slot-error 占位、槽位容器 children=0、connection.api.settings 崩溃、settings RPC 返回 ok:true 但 describe 查不到 namespace、未检测到会话 ID、无法获取当前会话 ID、改完 client.js 刷新没区别、effect 依赖 props 每帧重跑。工件：dist/client.js、dist/index.js、package.json 的 dsh.client.inject 段、/plugins/?? combo URL、currentSession 会话路由。报错串：TypeError on mount、invalid client-request message、settings.mutate 404、not found JSON parse error、connection.api undefined、is not defined、Failed to parse URL。"
---

# DSH 客户端插件 UI 不渲染与状态失效的分层取证排查

## TL;DR（一句话最小规则集）

先验探针环境（location.origin 非 null）与改动生效性（fetch combo grep 新标识）→ DOM 信号分层 → 拿真实错误（window 全局标志，别用 console） → 对照官方同槽位插件 → 源码级核对服务字段（别假设 connection.api 存在） → state 不更新先证取数正确再找第二写入方 → 删 hooks 声明必全文搜引用点 → 修复后闭环验证 → 清诊断代码。

本文节序：症状速查（30 项）→ 规则正文（14 条）→ 决策表 → 自查清单（15 项）→ 回滚。

规则编号索引（14 条，无空号）：
UIF-R1 DOM 信号分层 · UIF-R2 服务字段源码级核对 · UIF-R3 settings RPC 信封 · UIF-R4 host Config schema 注册 namespace · UIF-R5 inject 包名真实存在 · UIF-R6 window 全局标志取证 · UIF-R7 隔离实例验证闭环 · UIF-R8 删除 hooks 声明引用一致性 · UIF-R9 第二写入方回滚 · UIF-R10 slot props 依赖禁用 · UIF-R11 combo 动态生效验证 · UIF-R12 探针前核验 origin · UIF-R13 会话级状态取数通道 · UIF-R14 验证陷阱（面板打开瞬间旧值 + 浏览器挂起 fetch 污染）

## 症状速查（报错 → 规则编号）

| 报错 / 症状 | 规则编号 |
| --- | --- |
| DOM 存在 `[data-slot-error="<槽名>"]` | UIF-R1 信号分层 |
| 槽位容器存在但 `children.length === 0` | UIF-R1 信号分层 |
| 容器本身不存在（querySelector 抛 null） | UIF-R1 信号分层 |
| `connection.api.settings.describe` TypeError | UIF-R2 服务字段核对 |
| `ctx.get('connection').api` 是 undefined | UIF-R2 服务字段核对 |
| settings API 正确调用形态是 `ctx.remote.settings.mutate(ns, ops, revision)` | UIF-R2 服务字段核对 |
| 早期守卫 `if (!connection || !connection.api) return` 静默吞掉 TypeError | UIF-R2 服务字段核对 |
| settings/mutate 返回 "invalid client-request message" | UIF-R3 RPC 信封 |
| settings.mutate 返回 404 / "not found" JSON parse error | UIF-R3 RPC 信封 |
| dot-form 端点报 `"not found" is not valid JSON` | UIF-R3 RPC 信封 |
| 缺 args 包裹报 `Remote payload must contain exactly one plain-object args field` | UIF-R3 RPC 信封 |
| 字段名错报 `missing "ns"; unexpected "namespace", "revision"` | UIF-R3 RPC 信封 |
| mutation ok:true 但 describe 查不到 namespace | UIF-R4 host Config schema |
| namespace 名来自 `export const name` | UIF-R4 host Config schema |
| dsh.client.inject 列了不存在的包名 | UIF-R5 启动图 |
| 隔离实例命令行 `--port 3099 --no-open` | UIF-R7 验证闭环 |
| 等待 SPA 加载 `dsh_browser_wait timeoutMs:10000` | UIF-R7 验证闭环 |
| 改动后按钮整体消失、`node --check` 通过、页面抓不到报错 | UIF-R8 声明-引用一致性 |
| `ReferenceError: setCurrentSessionId is not defined` / 组件 mount 即卸载 | UIF-R8 声明-引用一致性 |
| setState 已调用但 hook 值不变 / 点击切换被自动改回 | UIF-R9 第二写入方回滚 |
| effect 依赖 `[props]`、每帧重发请求 | UIF-R10 props 依赖禁用 |
| 改完 dist/client.js 刷新"没区别" / 认为 rev 未变需重启 | UIF-R11 combo 生效验证 |
| `Failed to parse URL from /api/...` | UIF-R12 origin 前置核验 |
| 面板显示"未检测到会话 ID" / "无法获取当前会话 ID" | UIF-R13 取数通道（叠加 UIF-R9） |
| 面板打开瞬间显示上一会话的值（最终收敛正确） | UIF-R14 验证陷阱 |
| 面板卡「读取状态中…」且显示旧会话（浏览器挂起 fetch 污染） | UIF-R14 验证陷阱 |
| 多次 30s 超时脚本后面板 load 卡住 / eff 停在旧值 | UIF-R14 验证陷阱 |
| DOM 显示旧值但 React fiber state 已是新值（读 fiber 而非 DOM） | UIF-R14 验证陷阱 |
| 数据层验证用 `curl.exe --noproxy '*'` 直打路由绕过浏览器 | UIF-R14 验证陷阱 |

## 规则正文

**UIF-R1 DOM 信号分层（先查 DOM 再改代码）。**【必须】

做法：在浏览器里跑三段 query，判定方向——

```js
// 1. React error boundary 占位 → register 成功但组件抛错（方向：查组件内部）
document.querySelector('[data-slot-error="conversation.input.right"]') !== null

// 2. 槽位容器存在且 children=0 → 注册成功、渲染失败（方向：查 render 逻辑）
const host = document.querySelector('[data-slot-host="conversation.input.right"]')
host && host.children.length === 0

// 3. 容器不存在 → 注册失败（方向：查 inject 参数、slot 名、register 调用）
document.querySelector('[data-slot-host="conversation.input.right"]') === null
```

条件：任何插件 UI 不渲染排查，第一步必须跑。

后果：跳过 DOM 直接改代码，100% 把渲染失败当注册失败去排 combo/rev/cache 等无关方向。

**UIF-R2 服务字段源码级核对（禁止假设 connection.api 存在）。**【必须】

做法：在 dsh-client-connection 的 `lib/client.js` 里搜 `provide("connection"` 或 `createConnectionHandle`，列出 handle 实际返回的字段。DSH 0.2.x 实测只有 `isLoopback / generation / state / rpc / reconnect / registerGenerationSource`，无 `.api`。settings API 必须改用 `ctx.remote.settings.describe()` / `ctx.remote.settings.mutate(ns, ops, revision)`（官方用法见 dsh-client-ui-settings/lib/client.js）。

条件：插件代码里出现 `ctx.get('connection')` 或 `connection.api`。

后果：`connection.api.settings.describe(...)` 在 mount 时直接 TypeError → React error boundary → `data-slot-error` 占位 → 按钮消失，且早期 `if (!connection || !connection.api) return` 守卫会静默吞掉它。

**UIF-R3 settings RPC 信封格式（实测正确写法）。**【必须】

做法：走 fetch 直打 `/api/settings/describe` 和 `/api/settings/mutate`，信封——

```js
function settingsRpc(endpoint, args) {
  const id = crypto.randomUUID()
  return fetch('/api/' + endpoint, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({
      type: 'client-request',
      rpcId: id,
      method: endpoint,           // slash-form: settings/describe, settings/mutate
      payload: { args: args }      // 必须包一层 { args: {...} }
    })
  }).then(r => r.json())
    .then(full => full.result)   // result 已是 { ok, value, error }
}

// 调用
settingsRpc('settings/mutate', {
  ns: 'your-plugin-namespace',   // 参数是 ns，不是 namespace
  ops: [                         // [{ op: 'set'|'unset', path: ['field'], value }]
    { op: 'set', path: ['temperature'], value: 0.5 },
    { op: 'unset', path: ['maxTokens'] }
  ]
})
// 返回值直接 res.ok / res.value / res.error，不要 res.result.ok
```

条件：客户端插件需要持久化用户配置到 DSH settings 后端。

后果（每条违反后果即对应一个报错串）：
- 裸 JSON（无 client-request 信封）→ `invalid client-request message`
- dot-form endpoint（`settings.mutate`）→ 404，或 `"not found" is not valid JSON`（网关把 "not found" 文本当 JSON 解析）
- 缺 `payload.args` 包裹 → `Remote payload must contain exactly one plain-object args field`
- 字段名叫 `namespace` / `revision` → `missing "ns"; unexpected "namespace", "revision"`
- 解包成 `res.result.ok` → `undefined` → 显示"失败：未知错误"（settingsRpc 已返回 `full.result`，再 `.result` 就是 undefined）

**UIF-R4 host 端 Config schema 自动注册 namespace。**【必须】

做法：host `dist/index.js` 里必须 `export const Config = z.object({...})` 用 schemastery 声明字段。DSH 内核自动把它注册成 settings namespace（`autoGenerate=true`），namespace 名 = 插件名（`export const name`）。describe 返回时会带上该 namespace，用户写的值出现在 `value.user` 下，revision 由内核管理。

条件：settings/mutate 返回 ok:true，但 settings/describe 里找不到插件 namespace。

后果：mutation ok:true 但 describe 查不到，因为内核根本没注册过该 namespace，写的值被 drop 了。

**UIF-R5 dsh.client.inject 包名必须真实存在。**【必须】

做法：打开 `package.json`，`dsh.client.inject` 数组里每个包名必须能在 `node_modules` 里找到真实目录。用 `ls node_modules/<包名>` 或 `Test-Path node_modules/<包名>` 验证。

条件：插件 client.js 有 `ctx.inject(['某服务名'], ...)`，且启动时报 slot 未声明或 UI 不渲染。

后果：注入一个不存在的包名会让 boot 图卡死，插件的依赖包可能根本没被加载。

**UIF-R6 用 window 全局标志拿真实错误（禁止依赖 console）。**【必须】

做法：在 `client.js` 的 `apply(ctx)` 和 `ctx.inject` 回调里硬写——

```js
window.__MY_PLUGIN_DIAG__ = {
  applyCalled: true,
  injectCBFired: true,
  remoteType: typeof ctx.remote,        // 应为 object
  connectionFields: ctx.get ? Object.keys(ctx.get('connection') || {}) : [],
  registerOK: false,
  registerError: null
}
// 在 scope.slots.register 成功后置 registerOK=true
// 在 catch 里 registerError = String(e.message)
```

页面侧用 `dsh_browser_execute` 读 `window.__MY_PLUGIN_DIAG__`。console 会被 DSH 覆写或时序丢失导致零输出，取证一律改用 window 全局标志。

条件：任何排查过程中需要确认某段代码是否执行、某变量实际值是什么。

后果：console 探针返回零输出 → 100% 是探针本身被吞了，不是没执行。

**UIF-R7 隔离实例验证闭环（3099，不动 3080）。**【必须】

做法：
1. 用 DSH.ps1 起 `--port 3099 --no-open` 的隔离实例，token URL 落盘
2. 浏览器开 token URL，等 SPA 加载完成（`dsh_browser_wait timeoutMs:10000`）
3. 完整探针：按钮存在 → 点击开面板 → 设一个字段 → 应用 → 直接 fetch settings/describe 确认值写入且 revision 递增
4. 关面板重开 → 读回值确认持久化
5. 收尾：PID 精确 Stop-Process，确认端口释放

条件：任何插件 UI 修改的验收环节。

后果：直接重启 3080 主实例可能冲垮用户正在运行的会话；不直接 fetch 验证只看 UI 状态，会漏过 mutation ok:true 但 describe 查不到的静默失败。

**UIF-R8 删除 hooks 声明的引用一致性（防整插件静默卸载）。**【必须】

做法：删除或重命名任一 `useState` / `useRef` 声明前，先在同一 `client.js` 全文 grep 其 setter、ref 名（如 `setCurrentSessionId`），把 `load` / `apply` / `reset` 及其他回调里的调用点一并改写；改完刷新页面确认插件根节点仍在（如 `.dsp-trigger` 或本插件自身 class）。

条件：修改插件 React 组件的 hooks 声明（含把 useState 换成 ref、把受控状态改成派生值）。

后果：遗留调用点 → mount 阶段 `ReferenceError: setCurrentSessionId is not defined` → React 错误边界吞掉整棵子树 → 按钮整体消失；错误发生在探针安装之前，页面侧读不到任何报错，表象与"文件根本没被加载"完全相同。

**UIF-R9 同一 state 的第二写入方回滚（setState 无效先查覆盖者）。**【必须】

做法：出现"setState 已调用、hook 值却停在初始值"时，先用 UIF-R6 探针证明取数本身正确（`fetch` 的 `.then` 已执行、返回值为目标值），再全文枚举该 state setter 的全部写入点，逐个确认是否存在另一条 effect/回调以旧值回写（典型：`load()` 里 `setCurrentSessionId(getCurrentSessionIdSync(props))` 写入空串、describe 回调 `setMode('persist')` 覆盖用户点击）；修复方式是从冗余写入点删除回写，或改用"由数据派生"替代"由配置赋值"。

条件：UI 显示值与后端实际值不一致、点击切换无效、轮询到的数据不落地。

后果：误判为 fetch、闭包或 StrictMode 问题去重写轮询，实测连续三版无效——"点热调被 `setMode('persist')` 盖回"即此型。

**UIF-R10 slot props 不得作 effect/useCallback 依赖。**【禁止】

做法：宿主注入的 slot props 每次 render 都是新对象；依赖数组禁止放 props 本体或其派生对象，需要"最新 props"时改用 `useRef` 每帧赋值做镜像，需要重跑信号时只依赖解构出的原始值字段（如 `props.sessionId`）。

条件：插件组件的 `useEffect` / `useCallback` / `useMemo` 依赖数组涉及 props。

后果：`[props]` 使 effect 每帧重建，每帧清掉上一帧的取消标志并重发请求，异步回调落地前就被 `cancelled` 拦掉，state 永远停在初始值。

**UIF-R11 combo 动态生效验证（改前改后各 fetch 一次 bundle）。**【必须】

做法：宿主 `/plugins/??…&rev=…` 组合路由每次请求都从 profile `node_modules`（junction 到插件源码）现读文件，改完 `dist/client.js` 刷新页面即生效，无需重启宿主、也不要等 `rev` 变化；生效判据 = 页面内 fetch 该 combo 完整 URL（从 `window.__DSH_BOOT__.batches[*].url` 取）并 grep 新增标识（新函数名或探针名）命中。

条件：修改插件前端代码后确认改动是否已进入浏览器。

后果：不验 bundle 就断言"改动已生效"，或反向误判"宿主把 client.js 打成启动快照、必须重启"，两种都会把排查引向缓存与重启等无关方向，用户侧表现为"改完完全没区别"。

**UIF-R12 探针前核验 origin（about:blank 下相对 fetch 必假失败）。**【必须】

做法：跑任何页面侧探针前先读 `location.href` 与 `location.origin`，确认已在 DSH token URL 页面（origin 形如 `http://127.0.0.1:3080`）；`origin` 为 `null` 时先用 `dsh_browser_open` 打开带 token 的目标地址，再执行探针。

条件：用浏览器探针诊断插件的网络请求或宿主路由。

后果：`about:blank` 下 `fetch('/api/...')` 抛 `Failed to parse URL from /api/...`，被误读成"前端取不到宿主路由"，进而错判 host 侧实现或前端取数逻辑，浪费整轮排查。

**UIF-R13 会话级状态取数通道（前端活动会话优先于宿主 recentSessionId）。**【必须】

做法：slot props 不含当前会话 ID，DOM 普通 data 属性与 window 全局等同步兜底链实测全部取不到（返回空串）；但宿主 UI 的会话列表（侧边栏）会渲染当前选中会话——`document.querySelector('[role="treeitem"][aria-selected="true"][data-row-key^="session:"]')` 的 `data-row-key` 即前端正在查看的会话 ID，且比 host 端 `recentSessionId`（最近发消息的会话，与前端在看哪个会话无关）更准。取数优先级：① 同步读侧边栏选中行（无 fetch，实时跟随用户切换）→ ② host `recentSessionId` 路由 `GET /api/plugin/<ns>/currentSession` 轮询兜底（异步，仅当同步源无值时采用，**同步源有值不得被异步结果覆盖**）。UI 必须容忍冷启动空值（用户发出第一条消息前该值必然为空）。

条件：插件需要知道"当前活跃会话"（热调、按会话存档、会话级覆盖等）。

后果：面板永久显示"未检测到会话 ID"，点应用报"失败：无法获取当前会话 ID"；若同步源有值却仍被 recentSessionId 异步结果覆盖，切会话后面板显示上一个会话的设置（用户误判为"B 的持久化覆盖了 A 的热调"）；若同时存在 UIF-R9 的回写点，新值还会被立刻冲掉，形成"永远取不到"的假象。

**UIF-R14 验证陷阱：面板打开瞬间旧值 + 浏览器挂起 fetch 污染。**【必须】

做法：①面板打开瞬间渲染的是上一次 load 的 eff 快照，load() 异步完成后才更新为当前会话值——判据看「最终收敛态」而非「打开瞬间」：点开面板后等至少一个轮询周期（如 2s+）再读 DOM，勿把打开瞬间的旧值当回归。②浏览器里跑过多个 30s 超时的 fetch 脚本后，挂起的请求会占满连接池，后续面板 load 的 fetch 排队超时 → 卡「读取状态中…」、eff 块停在上一会话旧值——先刷新页面清掉挂起请求，再判逻辑 bug；判定数据层是否正确用 curl 直打路由（`curl.exe --noproxy '*'`）绕过浏览器。③区分「DOM 陈旧快照」与「组件状态真实值」：沿 DOM 节点 `__reactFiber$` 链读组件 memoizedState（如 Panel 的 currentSessionId/effHot/effGlobal），fiber 值才是当前真实状态。

条件：插件 UI 验证阶段出现「显示旧会话/旧值」「卡读取状态中」「切换会话后不更新」等疑似回归现象。

后果：把打开瞬间的时序旧值当回归 → 误判逻辑 bug 白改代码；把浏览器挂起 fetch 污染当真故障 → 误判 load() 卡死改错方向；不看 fiber 只看 DOM → 把已正确更新的组件状态误读为陈旧。

## 决策表（症状类别 → 首查规则）

| 症状类别 | 首查 | 次查 |
| --- | --- | --- |
| UI 完全不渲染（无按钮/无容器） | UIF-R1 | UIF-R5、UIF-R8 |
| 渲染了但状态不更新 | UIF-R9 | UIF-R10、UIF-R13 |
| 改动不生效 / 刷新没区别 | UIF-R11 | UIF-R12 |
| 配置读写失败或取不到 | UIF-R3 | UIF-R2、UIF-R4 |
| 其他/复合症状 | UIF-R1 | 按规则编号索引顺序排查 |

## 自查清单（每条带规则锚点）

- [ ] 是否先查 DOM 信号（data-slot-error / children.length / 容器存在性）再动代码？〔UIF-R1〕
- [ ] 是否源码级核对了 connection.handle 实际字段，settings 调用改用 ctx.remote 而非假设 .api 存在？〔UIF-R2〕
- [ ] settings RPC 是否用了正确信封（client-request + slash-form + payload.args + ns/ops 无 revision）？〔UIF-R3〕
- [ ] host 端是否 export 了 Config schema，mutation 后是否 fetch settings/describe 确认 namespace 出现且 revision 递增？〔UIF-R4〕
- [ ] dsh.client.inject 里每个包名都能在 node_modules 里找到？〔UIF-R5〕
- [ ] 是否用 window 全局标志而非 console 探针取真实错误，收尾是否清掉全部诊断标志并过 node --check？〔UIF-R6〕
- [ ] 修复后是否在 3099 隔离实例完整闭环验证（渲染 + 打开 + 写入 + 读回 + PID 清理）？〔UIF-R7〕
- [ ] 删除或重命名 hooks 声明后，是否全文 grep 其 setter/ref 引用点，并刷新确认插件根节点仍在？〔UIF-R8〕
- [ ] state 不更新时，是否先用探针证明取数正确，再枚举该 setter 的全部写入点找回滚方？〔UIF-R9〕
- [ ] effect/useCallback 依赖里是否没有 props 对象本体（只放原始值字段或 ref 镜像）？〔UIF-R10〕
- [ ] 是否 fetch 过 combo 完整 URL 并 grep 新增标识，确认改动已进入浏览器？〔UIF-R11〕
- [ ] 页面探针执行前是否核验 location.origin 非 null（不在 about:blank）？〔UIF-R12〕
- [ ] per-session 取数是否走宿主 recentSessionId 路由轮询，且 UI 容忍冷启动空值？〔UIF-R13〕
- [ ] 验证 UI 状态时是否等收敛再判、刷新清挂起请求、必要时读 React fiber 而非只看 DOM？〔UIF-R14〕
- [ ] 兜底核对：逐条比对 UIF-R1–UIF-R14，任一规则未被以上检查点覆盖即补查。

## 回滚

1. 改前复制 `dist/client.js` 为 `dist/client.js.bak`
2. git 仓库 `git show <旧commit>:dist/client.js` 回退
3. 3099 实例用 PID 文件精确 Stop-Process，绝不碰 3080

<!-- mem-skill-export-pre-v1 -->
