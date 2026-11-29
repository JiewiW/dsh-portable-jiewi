---
name: matlab-code-error-diagnosis
description: 排查与诊断 MATLAB 代码常见错误场景，覆盖索引数组、维度形状、数值类型、变量作用域、语法结构与调试操作。当用户遇到 MATLAB 报错（Not enough input arguments、Too many input arguments、Index exceeds matrix dimensions / array bounds、Matrix dimensions must agree、Unrecognized function or variable、Out of memory、Array indices must be positive integers or logical values、Output argument not assigned、Subscripted assignment、Dimensions of arrays being concatenated）、程序运行结果异常、需要调试或定位 .m 函数/脚本文件问题时使用；工件类：.m 函数/脚本文件。不用于性能优化（性能优化见 matlab-performance-optimizer）。
---

# MATLAB 代码错误排查与诊断

> TL;DR：按 8 步清单（ED-01～ED-08）从报错信息与堆栈入手定位；报错文本直接查速查表；程序不报错但结果异常属静默错误，先查「静默错误与索引陷阱」再按嫌疑清单 SE-1～SE-6 逐项排除；修复后用自查清单闭环。

## 快速排查清单（8 步，编号 ED-01～ED-08 稳定引用）

1. **ED-01 读错误信息与堆栈，在出错处暂停**。最顶层（最先显示）的错误位置是问题起点，下方是调用链（`Error in rtcoef at 22` 显示在 `Error in TZtranscoefs at 6` 之上 ⇒ 问题在 rtcoef 内部）。用 `dbstop if error` / `dbstop if naninf` / `dbstop if warning` 自动暂停，`dbcont`/`dbstep`/`dbquit` 控制；`keyboard` 进交互模式查工作区，别只靠 `disp`。
2. **ED-02 检查拼写、大小写、路径与名称冲突**。MATLAB 区分大小写；`which 函数名 -all` 查同名冲突、`pwd` 确认目录。变量覆盖内置（`size/sum/i/j/pi/inf/nan/path/mode/char` 等）时 `size(A)` 被解释为对变量索引而非函数调用，且**报错延迟到后续调用处才爆发——报错行不一定是源头**，须向前追溯变量首次赋值处；冲突时 `clear 变量名`。
3. **ED-03 检查数组维度、形状与索引**。`size()`/`length()`/`numel()`/`isempty()` 确认维度；注意行/列向量、拼接维度、`reshape` 列优先、空数组形状。索引从 **1** 开始、必须为正整数或逻辑值；逻辑索引返回列向量；线性索引按列优先。区分 `*`/`.*`、`/`/`./`、`\`/`.\`、`^`/`.^`、`'`/`.'`；从 C/Python 迁移的代码优先查索引是否误从 0 开始。
4. **ED-04 检查数值、类型与逻辑运算**。浮点比较禁止 `==`，按量级机械分档：`max(abs(A),abs(B)) < 1` ⇒ 绝对容差 `abs(A-B) < 1e-10`；`max(abs(A),abs(B)) ≥ 1`（分界端点归本档）⇒ 相对容差 `abs(A-B) <= 1e-9 * max(abs(A),abs(B))`。集合归属/批量匹配只用 `ismembertol`（默认相对 1e-6，是匹配半径语义，禁止与前两档混用）。`isnan`/`isinf`/`isfinite` 检查污染；整数溢出饱和不报错；复数无全序，比 `abs/real/imag`。`&`/`|` 用于数组、`&&`/`||` 仅标量短路；if/while 条件需标量逻辑，用 `all`/`any`。
5. **ED-05 检查变量作用域、函数调用与输出**。函数工作区独立；慎用 `global`/`persistent`/`eval`/`assignin`/`evalin`（persistent 跨调用保留状态、调试难复现，用 `clear 函数名` 清除）。输入/输出参数数量匹配，**输出参数每个分支都必须赋值**，用 `nargin`/`nargout` 做兼容；递归必须有终止条件。结构体动态字段用 `isfield` 检查；`c{1}` 取内容、`c(1)` 取 cell；char 与 string 用 `strcmp`/`strcmpi` 比较，不用 `==`。
6. **ED-06 检查循环、预分配与容器**。循环前预分配且类型正确（数值 `zeros`、cell `cell`、string `strings`、逻辑 `false`）；禁止动态增长数组；while 设最大迭代次数防死循环；`break`/`continue` 只作用最内层；循环中改变数组长度会导致跳过或越界。
7. **ED-07 检查语法、标点与文件操作**。中文全角标点、续行 `...`、块注释、字符串未终止、单引号转义 `''`；循环内遗漏分号刷屏。`fopen` 必查 `fid == -1`；`fullfile` 拼路径；`onCleanup` 或确保 `fclose`；`save`/`load` 指定变量避免覆盖。
8. **ED-08 检查错误处理与可复现性**。try-catch 打印 `ME.message`/`ME.identifier`/`ME.stack`，必要时 `rethrow`，禁止吞错；不忽略警告（`warning('on','all')` + Code Analyzer/`checkcode` 逐条处理）；调试固定随机种子 `rng(1)`（跨版本复现优先）或 `rng('default')`；用二分法、注释代码块逐步缩小范围。

## 错误信息速查表

| 报错文本 | 根因 | 处置 |
|---|---|---|
| `Array indices must be positive integers or logical values.` | 索引为 0、负数或小数；数值与逻辑索引混用；循环计数器算术后变浮点 | 报错行前 `disp()` 索引变量；转换为正整数或 logical |
| `Matrix dimensions must agree.` | 二元运算操作数维数不兼容（`.*` 要求同维）；混淆矩阵与元素运算 | `size()` 检查操作数；确认 `*` 还是 `.*` |
| `Index exceeds matrix dimensions.` / `Index in position 1 exceeds array bounds.` | 访问不存在元素：`A(end+1)` 读取、循环边界 `1:n+1`、误以为索引从 0 开始 | 打印 `size/length/numel` 与当前索引；读取勿越界，赋值 `A(end+1)=x` 才自动扩展 |
| `Unable to perform assignment because the size of the left side is ...` | 左边已固定大小，右边返回多个元素 | 检查左右 `size()`；用 `A(i,:) = B(:).'` 或预分配正确形状 |
| `Dimensions of arrays being concatenated are not consistent.` | `[A B]` 要求行数相同，`[A; B]` 要求列数相同 | `size()` 检查；统一转置或 `reshape` |
| `Unrecognized function or variable 'xxx'.` | 拼写错误；不在搜索路径；未保存/未 addpath；路径硬编码换机失效；含空格未加引号 | `which 函数名`、`pwd` 确认；修正拼写或 `addpath` |
| `Function definition not supported in this context.` | `function` 只能出现在 .m 函数文件且前无可执行语句 | 移到函数文件 |
| `A MATLAB string constant is not terminated properly.` | 字符串缺闭合单引号；内部单引号未双写 `''` | 检查引号配对，编辑器标红提示 |
| `Output argument "y" (and maybe others) not assigned during call to "fun".` | 某分支未给输出赋值或提前 return | 函数开头初始化所有输出；每分支赋值；`nargout` 检查 |
| `Not enough input arguments.` / `Too many input arguments.` / `Too many output arguments.` | 调用方式与函数签名不一致 | 查函数定义；`nargin`/`nargout` 兼容 |
| `Maximum recursion limit reached.` | 递归无终止或终止永不满足 | 检查递归入口与终止；打印深度；`dbstop if error` 定位 |
| `Out of memory.` | 大数组、未预分配的动态增长、一次性读入过大文件 | `memory` 查可用内存；`whos` 定位大变量；分块；必要时 `single` |
| `Operands to the \|\| and && operators must be convertible to logical scalar values.` | `&&`/`\|\|` 只用于标量短路 | 数组逻辑用 `&`/`\|`；条件用 `all()`/`any()`/`isequal()` |
| `Cell contents reference from a non-cell array object.` | 对非 cell 数组用 `{}` | `c(1)` 取 cell，`c{1}` 取内容 |
| `Reference to non-existent field.` | 动态字段名拼写错误或不存在 | `isfield(s,name)`；`fieldnames(s)` 查看 |
| `Parse error` / `Invalid use of operator` / `Unexpected MATLAB expression` | 全角标点；续行未用 `...`；块注释位置不对；字符串未终止 | 切英文输入法；`...` 续行；块注释单独成行 |
| （无报错但结果异常：静默错误） | 隐式扩展、浮点 `==`、变量覆盖内置、`NaN`/`Inf`、空数组、赋值自动扩展 | 见「静默错误与索引陷阱」；按嫌疑清单 SE-1～SE-6 逐项排除 |

## 静默错误与索引陷阱（非显而易见项；通用教材常识不在此重复）

- **隐式扩展掩盖维度错误**：`x = 1:10; y = (1:10)';` 时 `x + y` 不报错但生成 10×10 矩阵。R2016a 及更早升级来的旧代码，原本的维度报错可能变成"成功执行"的错误结果。显式写 `x + y'`、`x(:) + y(:)` 表达意图。
- **赋值自动扩展掩盖越界**：`A(5)=1` 把 1×3 的 `A` 静默补零扩展为 1×5。预分配；赋值前核对索引范围。
- **空数组语义反直觉**：`[]` 是 0×0、`zeros(1,0)` 是 1×0；`sum([])`=0、`max([])`=`[]`、`all([])`=true、`any([])`=false。可能为空的数组用 `isempty()` 显式判断，勿直接进条件。
- **正向循环内删除元素**：`for i=1:length(A)` 里 `A(i)=[]` 会漏检/越界；倒序删除或逻辑索引一次性 `A(cond)=[]`。
- **索引返回形状**：线性索引按列优先（`A(2)` 是第 2 行第 1 列）；`A(A>0)` 恒返回列向量，保形状用 `reshape` 或 `A.*(A>0)`；`find` 单输出线性索引、双输出行列索引，`sub2ind`/`ind2sub` 互转。
- **冒号序列浮点端点**：`0:0.1:1` 端点可能不精确、`1:0` 为空；固定点数用 `linspace`，端点比较用容差。
- **`reshape` 按列填充**：按行重排先转置 `reshape(A.',2,3).'`，或 `permute`。
- **转置与除法**：`A'` 共轭转置（虚部变号）、`A.'` 非共轭；`'` 兼作字符串定界符易误用。解线性方程用 `A\b`，不用 `inv(A)*b`。
- **NaN/Inf 静默污染**：`NaN == NaN` 为 false、`0/0` 得 NaN、`1/0` 得 Inf；容忍 NaN 的相等判断用 `isequaln`。
- **load 覆盖变量**：`load` 默认导入当前工作区、覆盖同名变量；用 `S = load(...)` 结构体输出或点名变量。

## 使用注意

- **静默错误嫌疑清单**（程序不报错但结果异常时逐项排除，编号 SE-1～SE-6 稳定引用）：
  1. SE-1 隐式扩展（R2016b+，见「静默错误与索引陷阱」）；
  2. SE-2 浮点 `==`（改用 ED-04 容差分档）；
  3. SE-3 变量覆盖内置函数（延迟爆发，向前追溯首次赋值）；
  4. SE-4 `NaN`/`Inf` 污染（`isnan`/`isinf` 排查）；
  5. SE-5 空数组运算（`isempty` 核对）；
  6. SE-6 赋值自动扩展（预分配后再赋值）。
- 两种"报错位置"口径：堆栈最顶层是直接出错点；变量覆盖、隐式扩展类静默错误的根因在更早赋值处，须向前追溯。

## 修复后自查清单

- [ ] 1. 原报错信息是否已不再出现（同路径重跑验证）？〔ED-01〕
- [ ] 2. 修复位置是否为诊断所指根因（ED-01 堆栈顶层/ED-02 名称冲突），未只压住表面报错？〔ED-01、ED-02〕
- [ ] 3. 修复后输出是否已与任一基准在 ED-04 容差内一致——解析解／已知正确版本同输入结果／手工小算例（注明基准与容差），而非仅程序不崩溃？〔ED-04〕
- [ ] 4. 若为静默错误，嫌疑清单 SE-1～SE-6 是否已逐项排除？〔SE-1～SE-6〕
- [ ] 5. 调试用 keyboard/disp/断点是否已移除，随机种子等临时设置（ED-08）是否已还原？〔ED-05、ED-08〕
- [ ] 6. 兜底核对：逐条比对 ED-01～ED-08 与 SE-1～SE-6，任一规则未被以上检查点覆盖即补查。
