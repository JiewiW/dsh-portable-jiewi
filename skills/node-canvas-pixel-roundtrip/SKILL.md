---
name: node-canvas-pixel-roundtrip
description: 在 Node/无浏览器环境下验证 canvas 绘图或图像编解码端到端正确性时使用——用 canvas 替身（getContext/getImageData/drawImage 最小实现）承接被测脚本的渲染调用，再用真实解码库对渲染产物做编码→解码→逐像素/逐字节比对的像素级往返自检。触发词：canvas 替身、像素往返、png/jpeg 编解码自检、Node 端图像断言、getImageData 像素比对、无浏览器渲染测试、ImageData 断言、经典脚本(IIFE)在 Node 加载、canvas/document is not defined、navigator 赋值抛 only a getter、instanceof 判错渲染后端、测试全绿但断言恒真（假通过）、无浏览器渲染验证。
---

# Node 端 canvas 替身 + 真实解码库的像素级往返自检

> TL;DR：在 Node 无浏览器环境验证 canvas/编解码链路时，用最小 canvas 替身承接渲染调用，但编解码被测端必须用**真实库**；跑"渲染→编码→真实解码→逐像素/逐字节比对"，并以"回滚已知坏修复后断言必须变红"反向证明断言有判别力。

## 何时适用

- 需要在 Node（无浏览器、无网络）环境验证一段依赖 canvas 的绘图/编解码链路端到端是否正确
- 被测核心逻辑与 DOM 解耦（算法在独立脚本/模块中，渲染只经过 canvas 2D API）
- 链路两端是经典脚本（IIFE，立即调用函数表达式，通过挂 `window.xxx` 暴露接口）或 CommonJS 模块，且至少一端有可在 Node 直接调用的真实编解码库

不适用：被测代码强依赖真实浏览器渲染特性（字体光栅、WebGL、CSS 布局）的场合——替身不模拟这些。

## 前置依赖

- Node 18+（注意其 `navigator` 是只读 getter，见步骤 5）
- 链路中至少一个真实编解码库（CommonJS 可 require，或经典脚本可用 vm 加载）；被验证端禁用替身（判据见成功判据第 4 条与检查点 1）。
- 测试脚本本身零第三方依赖、可 `node` 直接运行，不侵入产品代码。
- 无 CommonJS 真实库时替代：①换纯 JS/WASM 解码库（如 pngjs 等）；②用可被 vm 加载的 UMD 构建；③均不可用则降级为浏览器人工验证，禁止用替身充当被测端。
- Node <18 时步骤 5 先实测 `global.navigator` 是否可写，再决定覆盖方式。

## 步骤

> 顺序语义：严格按序执行。1 为可行性闸门（不满足则本方法不适用，按前置依赖的替代路径处理）；2～8 搭建测试环境，存在前置依赖（3/4 依赖 2 的替身对象、6/7 依赖 3 的 document）；9～11 为执行与定位，11 依赖 10 的产物。颠倒时的症状：未先确认真实库可 require 会在第 8 步才发现链路不可测；未做 9 高熵数据会得到"全绿但测不出压缩缺陷"的假通过。

1. **确认可行前提**：链路两端都是经典脚本（IIFE + `window.xxx`）或模块，且真实解码库有 CommonJS 导出（`module.exports` 是函数/对象，可直接 `require`）。
2. **写最小 canvas 替身**：`{width, height, getContext()}`；context 实现 `fillRect`/`clearRect`/`getImageData`/`putImageData`/`drawImage`。
   - `drawImage` 必须支持 3 参（直贴）、5 参（缩放）、9 参（裁剪+缩放）三种形式，缩放用最近邻即可；缺任一形式会在裁剪/缩放环节静默出错。
   - 像素存 `Uint8ClampedArray`，每像素 RGBA 四字节；`getImageData` 返回切片副本，不要每次重建整块缓冲（性能会塌）。
3. **定义 `global.document`**：`createElement('canvas')` 返回 canvas 替身；`createElement('div')` 返回带 `appendChild/querySelector/removeChild/hasChildNodes/lastChild` 的最小元素；补 `documentElement.tagName='DIV'`，让依赖库走 canvas 后端而非 SVG 渲染分支。
4. **补全局类型**：`global.CanvasRenderingContext2D`（库常靠 `instanceof` 它判断渲染后端）、`global.ImageData`、`global.devicePixelRatio`。
5. **覆盖 navigator 用 `Object.defineProperty`**：Node 18+ 的 `global.navigator` 是只读 getter，直接赋值抛 "only a getter"。
6. **经典脚本用 vm 加载，不能 require**：CommonJS 会把 `var XXX` 关进模块作用域；改用 vm 让声明落到 global：

```js
const fs = require('fs');
const vm = require('vm');
vm.runInThisContext(fs.readFileSync('<脚本绝对路径>', 'utf8'));
```

7. **同名全局模块的隔离加载助手**：两端脚本写同一个全局命名空间时，写加载助手：先 `delete require.cache[require.resolve(relPath)]`，再 `delete global.XXX`，然后 require 并取回 `global.XXX`，避免后加载的版本覆盖前一个。两次加载后必须断言拿到的是两个不同对象。
8. **真解码库直接挂 global，不要替身**（判据见成功判据第 4 条与检查点 1）：如 `global.decoder = require('真实解码库路径')`；链路中仅作占位、不在被测路径上的备用库才给最小替身（避免顶层报错即可）。
9. **造高熵测试数据**：用伪随机字节/hex 列而非重复文本——重复内容压缩率虚高、分块太少，测不出问题；量化判据：重复字节占比 < 10%。
10. **跑完整往返**：用真实渲染函数产出像素 → 按实际布局（含格子间缝隙/边距）拼成整帧 → 编码输出（PNG/JPEG 等）→ 用真实解码库解码整帧 → 收块还原 → 与源数据逐字节比对。
    - alpha 口径选择判据：需验证 alpha 通道保真时（PNG/RGBA 链路）按 255 补齐后比对；被测链路本不传输 alpha（JPEG 三通道）时仅比 RGB 三通道、跳过 alpha；同一测试只允许一种口径并在报告中写明。
11. **先定位后收全量**：先做单格独占画面的解码，定位到具体失败块；再做全量分页收块与还原。

## 检查点

- [ ] 1. 步骤 1 闸门：真实解码库的 `module.exports` 是否可直接 `require`（不可 require 则按前置替代路径处理，不进入后续步骤）？〔步骤 1〕
- [ ] 2. 替身 `drawImage` 的 3/5/9 参三种形式是否都已实现？〔步骤 2〕
- [ ] 3. `global.document` 加载后，`createElement('canvas'/'div')` 返回对象与 `documentElement.tagName='DIV'` 是否均可取？〔步骤 3〕
- [ ] 4. 全局类型加载后，`global.CanvasRenderingContext2D`、`global.ImageData`、`global.devicePixelRatio` 是否均可取？〔步骤 4〕
- [ ] 5. navigator 是否用 `Object.defineProperty` 覆盖（Node <18 先实测 `global.navigator` 是否可写）？〔步骤 5〕
- [ ] 6. 经典脚本是否经 vm 加载，且 vm 外可直接取到其 `var` 声明（未误用 require）？〔步骤 6〕
- [ ] 7. 同名模块两次隔离加载后，断言拿到的是否为两个不同对象？〔步骤 7〕
- [ ] 8. 被验证端加载的是否为真实编解码库而非替身？〔步骤 8〕
- [ ] 9. 测试数据是否为伪随机高熵（重复字节占比 < 10%）？〔步骤 9〕
- [ ] 10. 是否按 RGBA 四通道逐像素比对？〔步骤 10〕
- [ ] 11. 无 alpha 格式（JPEG）的 alpha 口径（按 255 补齐或仅比 RGB）是否已按步骤 10 判据选定并在报告写明？〔步骤 10〕
- [ ] 12. 是否先做单格独占画面解码定位失败块、再跑全量分页收块？〔步骤 11〕
- [ ] 13. 单帧解码耗时是否 < 1000 ms（用 `console.time` 打印实测毫秒数）；超限是否先排查替身 `getImageData` 每次重建整块缓冲？〔步骤 2〕
- [ ] 14. 成功判据 1：所有断言 PASS 且进程退出码 0？〔成功判据〕
- [ ] 15. 成功判据 2：还原出的字节与源数据是否逐字节相同（严格相等，不靠人眼看图）？〔成功判据〕
- [ ] 16. 成功判据 3：测试是否覆盖链路全部数据通路（不同输入模式/分页路径）？〔成功判据〕
- [ ] 17. 成功判据 4：回滚已知会失败的修复后测试是否变红（证明断言有判别力、非恒真）？〔成功判据〕
- [ ] 18. 兜底核对：逐条比对步骤 1～11 与成功判据 1～4，任一要求未被以上检查点覆盖即补查。

## 成功判据

- 所有断言 PASS 且进程退出码 0
- 还原出的字节与源数据逐字节相同（严格相等，不靠人眼看图）
- 测试同时覆盖链路的全部数据通路（如不同输入模式/分页路径）
- 反向验证：把已知会失败的修复回滚后测试必须变红，证明断言有判别力、不是恒真

## 报错/症状 → 步骤反向索引

| 报错 / 症状 | 定位 |
| --- | --- |
| 直接赋值 navigator 抛 "only a getter" | 步骤 5 |
| `canvas is not defined` / `document is not defined` | 步骤 3、4 |
| 被判定为 SVG 后端 / `instanceof` 渲染后端判断失败 | 步骤 4 |
| vm 外取不到脚本里的 `var` 声明 | 步骤 6 |
| 测试全绿但测不出压缩缺陷 | 步骤 9 ＋ 成功判据第 4 条 |

## 回滚

- 删除测试脚本即可完整回滚，不改动被测脚本与内置库目录。
