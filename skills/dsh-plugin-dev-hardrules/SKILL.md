---
name: dsh-plugin-dev-hardrules
description: DSH 插件开发硬约束速查（动手前必读）。写或修改 dsh 插件、新增插件行、做客户端 UI、卸载插件、排查"插件树加载失败/UI 全挂/启动崩溃"时先读本技能。含两种半边的模块格式、挂载与卸载、inject、本地依赖与编码陷阱，以及完成前必须执行的全量校验闭环。安装第三方插件前核对 peerDependencies 宽范围与注册点契约，装完出现 Failed to load plugins、UI 崩或功能打不开、dock 或卡片颜色宽度异常时，按本技能分层验收与 UI 像素自检处理。具体 API 契约查 dsh-plugin-dev-kb 知识库。触发词：lib/client.js、lib/host.js、package.json exports、cordis.patch.yml、dsh.profile.bundles、combo bundle。
---

# DSH 插件开发硬约束（速查）

> TL;DR：client.js 必须套 `__ModuleLoader__.load` 壳；用到的服务必须进 inject；挂载/卸载两处登记必须同删同加；.ps1 带 BOM、JSON 无 BOM；校验换端口、禁碰 3080。

## 按任务加载哪些技能（指名道姓，不得凭印象写）

| 技能名 | 何时必须加载 |
|---|---|
| `dsh-plugin-dev-hardrules`（本技能） | **任何**插件增删改之前，先读完本技能 |
| `dsh-plugin-dev-kb` | 需要具体 API 契约时：Tool DSL、事件、Service、slots、settings、发布、LLM 适配器。先读其 `kb/meta/topics.md` 按场景定位，≥100KB 的文件先 grep 再局部 read，禁止整读 |
| `cordis-plugin-development` | 使用动态插件工具链（`cordis_define`/`cordis_run`/`cordis_stop`/`cordis_undefine`），或要查 Host Service / Event / Client Slot / 动态 Tool 的官方 API。该技能不在当前目录时，改查 dsh-plugin-dev-kb 对应章节 |
| `editing-cordis-compositions` | 改 `cordis.yml` / agent preset / 插件的挂载行（`cordis.patch.yml` 的 insert 行、profile 的 `bundles` 与 `dependencies`）。该技能不在当前目录时，按本技能第 3 节执行并直接核对目标文件 |

写完后的全量校验闭环见第 6 节《完成前必须执行的校验闭环》；只跑通宿主 API 不算完成。

## 0. 两种半边 = 两种模块格式（最易错，错一次全站 UI 挂）

| 半边 | 入口 | 正确格式 |
|---|---|---|
| Host | `lib/host.js` | CommonJS：`module.exports = { inject: [...], apply(ctx) {…} }` |
| Client | `lib/client.js` | **必须**套 `window.__ModuleLoader__.load({ id, factory })` 壳 |

客户端**禁止**顶层 `return {…}` 或顶层 `module.exports = {…}`。打包器把各插件 client.js **原样拼进成品 combo**（当前为 3 分片，实测共 18.39MB：12.98/5.37/0.04MB，见技能 `dsh-plugin-install-isolated-profile` PI-R8；旧"单 combo 约 15MB"口径已过时），顶层 `return` 落在脚本顶层作用域 → `SyntaxError: Illegal return statement` → **整个 client bundle 解析失败 → Web UI 全挂（"Failed to load plugins"）**，且报错会误指向 hmr entry。

客户端正确骨架：

```js
window.__ModuleLoader__.load({
  id: '<plugin-id>',
  factory: function (require) {
    var module = { exports: {} }
    var exports = module.exports
    var React = require('react')        // 不能依赖全局 React
    function apply(ctx) {
      var slots = ctx.slots             // 不是 ctx.get('slots')
      // …注册 UI…
    }
    exports.inject = ['slots']
    exports.apply = apply
    return module.exports
  }
})
```

## 1. package.json 必填项

```json
{
  "main": "lib/host.js",
  "exports": { ".": "./lib/host.js", "./client": "./lib/client.js" },
  "dsh": {
    "bundle": { "patch": "./cordis.patch.yml" },
    "client": { "platform": "web", "inject": [] }
  }
}
```

**声明了 `dsh.client` 就必须在 `exports` 里给出 `./client`**，否则报
`dsh.client but exports no "./client" bundle` → 插件树加载失败、进程崩退。

## 2. inject：用到宿主服务必须声明

`apply` 里要用的服务必须写进插件对象的 `inject`，否则 `apply` 时服务尚未就绪（症状：日志打出 "not available, skipping"，路由 404）：

```js
module.exports = { inject: ['webServer'], apply(ctx) { ctx.webServer.register(…) } }
```

可选服务才用 `ctx.get('name')` + undefined 判断（此时**不**声明 inject）。必需与可选的可观测判别：服务缺失时插件核心功能无法成立为必需；服务缺失时功能可降级跳过为可选。

## 3. 挂载与卸载：两条路，不要混

| 形态 | 挂载 | 卸载时必须清 |
|---|---|---|
| bundle 插件 | `package.json` 的 `dependencies` **和** `dsh.profile.bundles`（或 `dsh plugin add` 自动登记） | 两处都删 + `pnpm install` |
| `cordis.patch.yml` insert 注入 | profile 的 `cordis.patch.yml` 里 `- insert: {id, name}` | **必须删掉该 insert 条目** |

- 只清 package.json 而漏掉 `cordis.patch.yml` 的 insert → 启动时 loader 仍去 import 已不存在的包 → `ERR_MODULE_NOT_FOUND` → 插件树 `Include._apply` 失败 → **直接崩退**。
- 只加 `dependencies` 不加 `bundles`（或反之）→ reconciler 会自动"复活"，必须两处一致。

## 4. 本地依赖与安装后处理

- **`file:` 依赖是拷贝，不是链接**：改了源码必须两处同步——源码目录与 `node_modules/<pkg>/` 各改一次。
- `pnpm install` 或 `dsh plugin add` 之后：会重写 `@deepseek-ai/{dsh-tools,cosmokit,schemastery}` 的 junction；手工挂载的本地插件 junction 是否被清掉无固定规律。
  处理规则（两种启动方式同层列示）：
  - 经 `DSH.ps1` 启动时：无需手动处理，启动前自动调用 `<DSH_ROOT>\DSH-fix-profile-shadowed-deps.ps1`；
  - 经 `dsh.cmd` 直启（如校验闭环第 2 步）时：启动前必须手动执行该脚本。

## 4B. 装第三方插件前核对（防“装完全体崩”）

动手前先备份 profile 的 package.json（第 3 点的回滚线），再按序核对：

1. **peerDependencies 范围判定**：兼容范围覆盖整个次版本（如 `^0.1.x-alpha`）、或带预发布版本下限的，视为无兼容承诺的高风险，装前必须完成第 2 点，不得照单全收。其余范围（精确版本、不含预发布下限的正式 semver 如 `^x.y.z`）默认按常规安装，但第 2 点 SlotMap 契约核对仍必须执行；无法判定范围归属时按高风险处理。
2. **注册点契约逐条核对**：按 `dsh-plugin-dev-kb` 知识库 `kb/site/reference/subsystems/slots.md`（中文版；英文版在 `kb/site/en/reference/subsystems/slots.md`）的 SlotMap 章逐条比对；定位不到该文件时先读包内 `kb/meta/topics.md` 由索引跳转。逐条比对插件每个注册点——chain 注册点须提供纯 `select(owner)`（只读 owner props，不依赖外部可变状态决定 decline）；keyed 注册点以 `entryKey` 匹配；list 注册点按 `id` 注册。契约不符的注册点必须 decline 或移除；**禁止靠“补宽 select”蒙混**——chain 槽首命中者独占渲染，补宽会遮蔽官方 UI 与其他插件贡献。
3. **安装、校验与回滚线**：装前的 npm pack 审计与隔离 profile 安装全流程（不冲垮 3080）、装后的静态→运行时→端到端分层验收与精确 PID 收尾，**统一按技能 `dsh-plugin-install-isolated-profile` 的 PI-R2、PI-R3、PI-R5～PI-R11 执行**，步骤不在此重复（两处登记仍按本技能第 3 节）。本技能补充两点验收判据：3099 stderr 干净不代表注册成功——注册期失败只发生在页面端；整体加载失败或 UI 整体崩 = 立即还原安装前 package.json 备份后重装，**不就地硬修多个注册点**。

## 5. Windows / PowerShell 编码陷阱（本机实测）

- **PS 5.1 按 ANSI 解码无 BOM 的 `.ps1`** → 含中文的脚本报语法错误、无法执行。给 `.ps1` 加 UTF-8 BOM（`<DSH_ROOT>\DSH-fix-plugin-script-encoding.ps1` 已覆盖）。
- **写文件统一用 .NET，按文件类型选 BOM 参数**，不使用 `Set-Content -Encoding UTF8`（5.1 写带 BOM、行为随版本变）：
  ```powershell
  $utf8_no_bom = New-Object System.Text.UTF8Encoding($false)   # JSON、普通文本：无 BOM
  $utf8_with_bom = New-Object System.Text.UTF8Encoding($true)  # 含中文的 .ps1：带 BOM
  [System.IO.File]::WriteAllText($p, $text, $utf8_with_bom)
  [System.IO.File]::Copy($src, $dst, $true)   # 字节复制，替代 Copy-Item
  ```
- **JSON 文件不能带 BOM**，否则 Node 报 `Unexpected token '\ufeff'`、profile 直接起不来。
- `edit` / `write` 工具会**剥掉 BOM**：改完带 BOM 的 `.ps1` 必须补回 BOM，并执行解析器复检（通过信号：错误数为 0）：
  ```powershell
  $parse_tokens = $null; $parse_errors = $null
  [System.Management.Automation.Language.Parser]::ParseFile($p, [ref]$parse_tokens, [ref]$parse_errors) | Out-Null
  $parse_errors.Count   # 必须为 0
  ```

## 6. 完成前必须执行的校验闭环（不得跳过，按序执行）

**步骤 1：模块格式预检**（构建 combo 前，针对插件自己的 `lib/client.js`）：
- 全文必须被 `window.__ModuleLoader__.load({` 包裹；禁止顶层 `return`、顶层 `module.exports`。
- 可观测判别：`Select-String -Path 'lib/client.js' -Pattern 'window\.__ModuleLoader__\.load\('` 必须有命中；顶层语句中无 `return`。
- 说明：`node --check` 抓不到模块格式错误（语法合法，加载时才报 `module is not defined`），必须先做本步。

**步骤 2：启动独立实例**（换端口，禁止碰 3080）：
```powershell
& '<DSH_ROOT>\DSH-fix-profile-shadowed-deps.ps1'   # dsh.cmd 直启前必须手动执行，见第 4 节
<DSH_ROOT>\node_modules\.bin\dsh.cmd web --no-open --port 3099
```
通过信号（同时满足）：stdout 打印 token URL、stderr 为空。

**步骤 3：抓取并校验 combo 分片**（token URL 来自步骤 2 输出；分片口径详见技能 `dsh-plugin-install-isolated-profile` PI-R8）：
```powershell
$token_url = '<步骤2 stdout 打印的完整 token URL>'  # 手工粘贴，或用正则从步骤2 stdout 提取
$html = Invoke-WebRequest -Uri $token_url
$combo_href = [regex]::Match($html.Content, 'href="(/plugins/[^"]+)"').Groups[1].Value   # 多分片时逐个 href 全部抓取
Invoke-WebRequest -Uri ("http://127.0.0.1:3099$combo_href") -OutFile 'combo.js'
node --check 'combo.js'     # 退出码必须 0；多分片时每片都要抓下来逐片 node --check
```
尺寸口径：当前 combo 为 **3 分片、实测共 18.39MB（12.98/5.37/0.04MB）**；旧的"单 combo ≥14MB"下限已过时，产物异常缩小仍可作为 bundle 损坏的告警信号。

**步骤 4：页面端验证**：UI HTML 返回 200；浏览器控制台无 `module is not defined`、`Illegal return statement`、`Failed to load plugins` 报错；插件 UI 实际渲染。

- **UI 视觉改动像素自检**（凡改客户端样式/尺寸必做，不靠“看起来对”验收）：临时渲染读取真实元素的 `getBoundingClientRect`（left/top/width/height）定位尺寸与位置；截图核对，文字太小就裁剪目标区域放大后再看；再沿横向、纵向做像素采样，确认实际底色与尺寸符合预期，肉眼判断会漏掉被上层规则覆盖的底纹与几像素错位。调试中临时用内联 `!important` 压样式的，压之前必须记录每个属性的原值与优先级，收尾时逐条还原并移除全部诊断代码（诊断文本、临时展开态、采样脚本）；不还原会污染宿主页面，且下次改版时无法区分问题来源。

**红线（适用全部步骤）**：监听 `127.0.0.1:3080` 的进程就是**正在运行本会话的 DSH 宿主**，`Stop-Process` 它 = 自杀式中断会话；测试实例必须换端口。

## 6B. 生效与刷新时机（信息条，非校验步骤）

- 改 `lib/host.js` 需**重启 dsh web**；改 `lib/client.js` 刷新页面即可。
- `~/.dsh/skills/<name>/SKILL.md` 是**热加载**（新建后立即出现在技能目录，无需重启）；插件自带的 `skills/` 需**重启**（插件行挂载后才被扫描）。

## 7. 深度文档（按需）

`dsh-plugin-dev-kb` 知识库：
先读 `kb/meta/topics.md` 按任务场景定位 → 大文件（`config-catalog` / `tool-catalog` / `module-graph` / `subsystems/core` 等 ≥100KB）**先 grep 再局部 read，禁止整读** → 全量检索用 `kb/meta/search-index.json`。

## 8. 交付前自查清单

- [ ] 1. `lib/client.js` 是否全文被 `window.__ModuleLoader__.load({` 包裹、无顶层 `return` 与顶层 `module.exports`（`Select-String` 有命中）？〔第0节、第6节步骤1〕
- [ ] 2. `lib/host.js` 是否为 CommonJS `module.exports = { inject, apply }` 壳？〔第0节〕
- [ ] 3. 声明了 `dsh.client` 时，`package.json` 的 `exports` 是否含 `./client`？〔第1节〕
- [ ] 4. `apply` 中用到的必需宿主服务是否全部写进 `inject`，可选服务才用 `ctx.get` + undefined 判断？〔第2节〕
- [ ] 5. bundle 插件挂载/卸载是否两处登记（`dependencies` 与 `dsh.profile.bundles`）同加同删并 `pnpm install`？〔第3节〕
- [ ] 6. `cordis.patch.yml` 的 insert 注入卸载时是否已删掉该 insert 条目？〔第3节〕
- [ ] 7. `file:` 依赖改源码后，源码目录与 `node_modules/<pkg>/` 是否两处同步？〔第4节〕
- [ ] 8. `dsh.cmd` 直启前是否已手动执行 `<DSH_ROOT>\DSH-fix-profile-shadowed-deps.ps1`（经 `DSH.ps1` 启动可免）？〔第4节、第6节步骤2〕
- [ ] 9. peerDependencies 范围是否已判定：高风险（覆盖整个次版本/带预发布下限）与默认常规范围都已执行第 2 点 SlotMap 契约核对，无法判定时是否按高风险处理？〔第4B节第1点〕
- [ ] 10. 每个注册点是否已按 `kb/site/reference/subsystems/slots.md` 的 SlotMap 章逐条比对（chain 纯 select、keyed 按 entryKey、list 按 id），不符的是否 decline 或移除而非补宽 select？〔第4B节第2点〕
- [ ] 11. 装第三方插件前是否已备份 profile 的 package.json；安装与验收是否按 `dsh-plugin-install-isolated-profile` 的 PI-R2/R3/R5～R11 执行；装后是否先确认无 `Failed to load plugins` 再逐个功能验收，整体失败时是否还原备份而非就地硬修？〔第4B节第3点〕
- [ ] 12. 含中文的 `.ps1` 是否带 UTF-8 BOM；JSON 文件是否无 BOM；用 edit/write 改完带 BOM 的 .ps1 是否补回 BOM 并通过 Parser 复检（错误数为 0）？〔第5节〕
- [ ] 13. 校验实例是否换端口（如 3099）启动，且未对监听 3080 的宿主进程做任何停止操作？〔第6节步骤2、红线〕
- [ ] 14. 步骤 2 通过信号是否同时满足（stdout 打印 token URL、stderr 为空）？〔第6节步骤2〕
- [ ] 15. combo 分片是否全部抓取并逐片 `node --check` 退出码 0；分片总尺寸是否接近实测口径（3 片共 18.39MB，异常缩小视为 bundle 损坏告警）？〔第6节步骤3〕
- [ ] 16. 页面端是否验证 UI HTML 200、控制台无 `module is not defined`/`Illegal return statement`/`Failed to load plugins`，且插件 UI 实际渲染？〔第6节步骤4〕
- [ ] 17. 凡改客户端样式/尺寸，是否已用 `getBoundingClientRect` 与横纵像素采样自检；临时 `!important` 与诊断代码是否已逐条还原移除？〔第6节步骤4 像素自检〕
- [ ] 18. 改 `lib/host.js` 是否安排重启 dsh web、改 `lib/client.js` 是否刷新页面；插件自带 `skills/` 是否安排重启？〔第6B节〕
- [ ] 19. 兜底核对：逐条比对第 0～6B 节全部规则编号，任一规则未被以上检查点覆盖即补查。〔R13〕
