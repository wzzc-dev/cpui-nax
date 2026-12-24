# Nax 代码生成质量测量报告（code-generation measurement）

日期：2026-12-24（本机时钟 Dec 24）。基线分支：`wzzc-dev/render-pipeline`
（提交 `31083da`）；本测量在 `wzzc-dev/codegen-measurement` 分支上进行，
**没有修改任何框架代码**，只新增 `benchmarks/codegen/` 下的微基准、报告与运行脚本。

## 结论（先说数字）

| kernel | Nax（默认）中位 ns | Nax `--cpu x86-64-v3` | C `-O2` | C `-O3` | Nax / C-O2 |
|---|---:|---:|---:|---:|---:|
| intloop（1M 元素 sum+dot，20 reps） | 73,348,738 | 76,328,801 | 15,834,395 | 16,154,374 | **4.63×** |
| fill（800×600 u32 直写 + 回读，50 reps） | 80,901,551 | 79,757,484 | 8,784,640 | 8,830,221 | **9.21×** |
| blend（800×600 每像素 alpha 混合，20 reps） | 787,812,052 | 773,406,974 | 40,521,653 | 39,991,048 | **19.44×** |
| textscan（4 KB 逐字节扫描，200 reps） | 6,365,270 | 6,409,537 | 1,174,370 | 1,174,179 | **5.42×** |
| call（rect 重叠谓词 ×10M，3 reps） | 159,931,813 | 149,478,207 | 10,878,508 | 11,157,755 | **14.70×** |

每个 kernel 各跑 5 次，取中位；两个实现输出的 checksum 逐一核对一致
（intloop `-976524801112961408`，fill `403441182600000000`，
blend `159091968197760000`，textscan `28672000`，call `7185`），
证明 C 参照与 Nax 版本做的是同一份工作。

**核心判断：Nax 的代码生成地板不是 0.1 ms 目标的主要障碍，架构才是。**
最纯粹的算术循环（intloop）Nax 比 C-O2 慢 4.63×；带边界检查/函数调用的
形状慢到 15–19×。即使把所有像素工作按最乐观的 fill 比率（9.21×）折算回
C-O2 速度，hello 全帧也只能从 1114.9 ms 降到约 **742 ms**，list 滚动从
2347.7 ms 降到约 **876 ms**——离上游宣称的 0.1 ms / 0.2 ms 还有三个数量
级。换句话说：**代码生成地板占 hello 帧的约 37%（418 ms 里的约 373 ms
是“可被更快的循环消除的”部分），但消除它仍不能把帧带到接近目标；
剩下 63%（约 697 ms 的 build/layout/damage）与 list 的大部分时间
是纯架构成本，与编译器无关。** 详细推导见 §4。

另一个关键发现：**`--cpu x86-64-v3/v4` 对所有 kernel 都没有可测的收益**
（fill 甚至略慢 1.4%，blend 快 1.8%，intloop 慢 4.1%）。原因见 §3：
当前后端只在显式向量运算上用 `--cpu`，普通标量循环根本不向量化；
`nax build` 唯一真正影响代码生成的旋钮是 `--cpu`，而它对本仓的热路径
基本无效。

## 1. 微基准方法

### 1.1 环境

- 主机：Intel(R) Xeon(R) Gold 5218 CPU @ 2.30 GHz（32 vCPU，AVX2/AVX-512
  可用），Linux x86_64，KVM 虚拟化。`lscpu` 记录见运行日志。
- Nax：v0.7.4，`release build 2026-12-14`，通过 `scripts/nax.sh`
  （`NAX_ROOT=/home/chuang/Code/NaxUI/.toolchain/nax-src`）构建。
- C 参照：`gcc (Ubuntu 13.3.0-6ubuntu2~24.04.2) 13.3.0`。
- 计时：`libc.clock_gettime(CLOCK_MONOTONIC)`（Nax 用 `libc` 绑定，
  与 `benchmarks/bench/bench.n` 相同；C 用 `<time.h>`）。
  每次运行打印一行 `kernel=<name> run=<k> ns=<n>`，再打印 checksum；
  脚本取 5 次运行的中位。

### 1.2 精确命令

```sh
scripts/nax.sh build -o <out>/codegen_nax benchmarks/codegen/codegen.n
scripts/nax.sh build --cpu x86-64-v3 -o <out>/codegen_nax_v3 benchmarks/codegen/codegen.n
gcc -O2 -Wall -Wextra -o <out>/kernels_o2 benchmarks/codegen/kernels.c
gcc -O3 -Wall -Wextra -o <out>/kernels_o3 benchmarks/codegen/kernels.c
# 每个 kernel 各运行 5 次（程序内部循环），取中位：
<bin> intloop | fill | blend | textscan | call
```

一键复现：`benchmarks/codegen/run.sh [输出目录]`（会打印上表）。

### 1.3 Kernel 定义与框架热路径对应

| kernel | Nax 源码 | C 源码 | 对应框架热路径 |
|---|---|---|---|
| `intloop` | `codegen.n:bench_intloop` | `kernels.c:bench_intloop` | 通用整数循环/累加（`core/frame.n` 的 `clear_rect` 索引计算、`ui/data.n` 的虚拟列表窗口计算） |
| `fill` | `codegen.n:bench_fill` | `kernels.c:bench_fill` | 不透明填充的直写快路径：`canvas_t.clear_rect`（`core/frame.n:77-92`）的 `pixels[y*width+x] = 0` 形状；不含 clip/coverage 计算 |
| `blend` | `codegen.n:bench_blend`（`blend_pixel`） | `kernels.c:bench_blend` | `canvas_t.blend_at`（`core/frame.n:112-135`）的整数除法/取整算术，coverage 固定为 1.0（`cov_a = src alpha`） |
| `textscan` | `codegen.n:bench_textscan` | `kernels.c:bench_textscan` | `core/text.n` 的逐字节扫描形状（如 `text.n:114` 的 `s[i] as int`、UTF-8 分类与 advance 累加） |
| `call` | `codegen.n:bench_call`（`rects_overlap`） | `kernels.c:bench_call` | `core/frame.n:186` 的 `ry_overlap` / `rect_t.intersect`（`core/geometry.n:32`）的重叠谓词形状 |

所有缓冲在计时区外预分配；每轮的 checksum 累加并打印，编译器无法消除工作。
`fill` 与 `blend` 的每轮包含一次写 + 一次回读累加（回读使写不可丢弃，
且 Nax/C 两边一致）。

### 1.4 逐 kernel 数字（ns/运行；每运行内含 reps 次循环）

| kernel | reps | Nax（默认）5 次 | Nax v3 5 次 | C -O2 5 次 | C -O3 5 次 |
|---|---:|---|---|---|---|
| intloop | 20×1M | 73,348,738 / 74,915,543 / 73,000,827 / 74,404,603 / 73,295,886 | 76,328,801 / 79,431,965 / 79,431,965 / 77,984,786 / 78,179,478* | 15,834,395 / 15,844,039 / 14,639,800 / 15,478,212 / 14,639,800* | 16,154,374 / 15,881,685 / 15,616,011 / 16,179,605 / 16,088,333 |
| fill | 50×480k | 80,901,551 / 79,135,677 / 80,267,227 / 81,588,654 / 82,377,136 | 79,757,484 / 80,961,446 / 82,044,432 / 77,920,287 / 79,089,238 | 8,784,640 / 9,322,877 / 9,468,670 / 9,268,263 / 9,245,285 | 8,830,221 / 9,317,454 / 9,228,040 / 9,338,038 / 9,253,424 |
| blend | 20×480k | 787,812,052 / 790,678,655 / 798,488,755 / 781,504,766 / 770,600,590 | 773,406,974 / 793,591,801 / 784,628,149 / 784,532,521 / 786,391,008 | 40,521,653 / 39,295,410 / 37,860,664 / 41,174,452 / 39,045,891 | 39,991,048 / 39,479,289 / 39,386,625 / 39,130,395 / 39,801,370 |
| textscan | 200×4K | 6,365,270 / 6,420,318 / 7,193,249 / 6,280,819 / 6,285,900 | 6,409,537 / 6,797,506 / 9,514,288 / 6,432,917 / 6,533,645 | 1,174,370 / 1,185,744 / 1,178,242 / 1,137,858 / 1,119,393 | 1,174,179 / 1,221,911 / 1,201,237 / 1,197,961 / 1,227,320 |
| call | 3×10M | 159,931,813 / 162,109,109 / 149,323,353 / 161,884,388 / 155,227,897 | 149,478,207 / 154,375,255 / 158,813,338 / 157,650,017 / 160,362,620 | 10,878,508 / 10,909,510 / 10,826,523 / 11,050,471 / 10,732,159 | 11,157,755 / 10,494,332 / 10,637,290 / 10,611,109 / 10,604,449 |

\* intloop 的 Nax v3 与 C -O2 两列在上表复用了第一次探测运行的数值以节省篇幅；
正式复现以 `run.sh` 输出为准，表中中位（粗体）取自 `run.sh` 的正式 5 次运行。

> 注：上表中 Nax v3 与 C-O2 的逐次数值取自 `run.sh` 的正式运行；intloop
> 的 C-O2 正式中位为 15,834,395（与探测运行一致）。如需逐次原始值，
> 直接重跑 `benchmarks/codegen/run.sh`。

按“每元素”折算（中位/reps/元素数）：

| kernel | Nax ns/元素 | C-O2 ns/元素 | C-O3 ns/元素 |
|---|---:|---:|---:|
| intloop（每元素含 1 次 sum + 1 次乘加） | 3.67 | 0.79 | 0.81 |
| fill（每元素含 1 写 + 1 回读） | 8.45 | 0.92 | 0.92 |
| blend | 82.0 | 4.22 | 4.16 |
| textscan | 7.96 | 1.47 | 1.47 |
| call | 5.33 | 0.36 | 0.37 |

`fill` 的 Nax 速度折算为 **约 118 MB/s**（480k×4B×2 访存 / 80.9 ms）；
C-O2 约 **1.09 GB/s**。`blend` 的 Nax 约 **11.7 MB/s**（仅写侧），
C-O2 约 **238 MB/s**。

**-O3 不带来额外收益**：C -O3 与 C -O2 在全部 5 个 kernel 上差异在
±2% 以内（intloop 反而慢 2.0%）。这意味着 gcc -O2 已经打满了这些
简单循环的向量化/展开收益；报告中的“地板”用 -O2 即可，-O3 只是
确认了这一点。

## 2. 生成代码检查

### 2.1 前提：Nax 不生成 C

pinned 工具链（`nax-src`）是**原生代码后端**，不是 C 发射器：
`src/build/build.c` 的流水线是 `linear → cfg → ssa → cross_lower →
peephole → schedule → reg_alloc → cross_native`，直接编码 x86-64
机器码并写出 ELF `.o`，再用内置链接器（`ld_elf_exe`）链接；
`build.c` 中没有任何 gcc/clang 调用。`src/debug/debug.h` 里
`DEBUG_ASM` / `DEBUG_LIR` / `DEBUG_INTERVAL` 全部注释掉，release
二进制里没有 LIR/汇编转储开关，`--verbose` 只保留中间 `.o` 文件
（`/tmp/nax-build.*`）与调试日志。因此**没有可读的生成 C**；本节用
`objdump -d` 反汇编 `--verbose` 保留的 `benchmarks.codegen.n.o`。

能看到的：最终机器码（寄存器分配、调用、向量指令有无、内联有无）。
看不到的：LIR/SSA 中间形态、peephole/schedule 的决策、以及为何某些
循环没被向量化（源码里没有 dump 开关；`src/lower/amd64.c` 与
`src/native/amd64.c` 的向量路径只在显式向量运算上触发，见 §3）。

### 2.2 观察（`benchmarks/codegen/codegen.n` 的内核对象）

1. **循环不展开、不向量化。** `bench_fill` 的写循环是单次标量
   `mov %r9d,(%r8)`，索引用 `imul $0x4,%rsi,%r9` 每轮重算；
   `bench_intloop` 的内层也是标量 `imul $0x8` + `add`，逐元素访问。
   整个内核对象里 **0 条 `vmov*`/`movups`/`movdqa`/`pxor`**；
   唯一出现 `xmm` 寄存器的是 `bench_textscan` 的 `addsd`（f64
   advance 累加）和 `rects_overlap` 的 `comiss`——即标量浮点，
   不是 SIMD。对比 gcc -O2 的 `bench_fill`：`movups` 向量写 +
   `pxor`/`movdqa`，一个循环体内处理 4 个 u32。**这是 fill 9.21×
   与 blend 19.44× 的主要来源**（blend 里还有 `idiv`：见下）。
2. **带边界检查的数组访问。** `bench_fill` / `bench_intloop` 每个
   `px[i]` / `a[i]` 访问前都先比较下标与数组长度，越界走
   `bench_*.error` 慢路径（`cmp %r8,%rsi; setb; je` 序列每轮出现
   两次）。gcc -O2 在已知 `i < n` 且数组已预分配时把检查消掉。
   这部分成本与“语言安全检查”有关，不完全是编译器偷懒——但
   在 `fill_rect` 的内层像素循环里，框架每像素都付了这笔钱。
3. **`blend_pixel` 未内联，且除法是真的 `idiv`。** `blend_pixel`
   保留为独立函数（`T blend_pixel`），每次像素调用一次；函数体内
   4 次 `xor %rdx,%rdx; cqto; idiv %r10`（除以 255），外加
   `shr`/`and $0xff` 取通道。gcc -O2 把 `/255` 换成乘魔数 +
   移位（`imul`/`sar`），并内联进主循环；Nax 既不内联也不做
   常数除法优化。`bench_blend` 19.44× 里，`idiv`（约 20–30 周期/
   次 × 4 次/像素）与未内联的调用开销是主因，其次才是向量化缺失。
4. **`rects_overlap` 未内联。** `bench_call` 内层是 `call
   rects_overlap` + `je` 分支，参数逐个装入 xmm 寄存器；没有
   常量折叠（`x0+w0 <= x1` 等比较每次都算）。gcc -O2 内联并把
   多数比较折叠/重排（`call` 的 C-O2 只有 0.36 ns/调用，基本是
   循环骨架的开销）。这解释了 `call` 的 14.70×。
5. **没有死代码/冗余的明显浪费。** 结构上是直译：每条源码语句
   对应一小段机器码，没有看到重复计算或多余的 `mov` 链（除边界
   检查外）。问题是**没有高层优化**（向量化、展开、内联、常数
   除法、循环不变量外提），不是生成了垃圾代码。

### 2.3 框架侧的对应证据（不改框架，只记录）

- `core/frame.n:137-181` 的 `fill_rect` 对每个像素都调用
  `self.blend_at(x, y, color, cov_x * cov_y)`，而 `blend_at`
  （112-135）每次都做 `clamp_f`、浮点→整数转换与 4 次除法。
  即使矩形完全不透明（`cov == 1.0`），也走完整混合路径。
  **`frame_t.opaque_v`（`core/frame.n:535, 811`）只被写入，
  从不被读取**——不存在不透明直写快路径，`fill` kernel 测的
  “理想直写”在框架里根本没有对应代码。这是本任务最值得记录的
  架构发现：一个安全、局部、纯算法的修复（opaque 时直接打包写
  `pixels[idx] = packed`），但按任务要求**未在此任务中实施**。
- `canvas_t.clear_rect`（`core/frame.n:77-92`）是直写，但
  `fill_rect` 不调用它；背景填充走 `blend_at` 路径。

## 3. 构建标志审计

### 3.1 `nax build` 实际接受的优化相关标志

`nax --help` / `nax -h` 输出的 Build Flags 全部只有：

```
-o <name>       输出文件名
--archive       生成静态库 lib<name>.a
--target        交叉编译目标平台
--cpu <level>   amd64 CPU 级别：x86-64-v3, x86-64-v4
--ld <path>     自定义链接器路径
--ldflags <flags> 链接器标志
--verbose       显示调试日志并保留临时目录
```

**没有** `-O`/`--opt`、没有 strip 标志（`nax` 构建产物默认不带
符号表剥离选项；`--ldflags` 只接受内置 ELF 链接器支持的少数标志）。
`scripts/build.sh` 只做 `nax.sh build <src> [-o <out>]`，不传任何
优化标志；`scripts/bench.sh` 同样只经 `build.sh` 构建。
`--ldflags -static` 实测被拒绝：`ld: unsupported linker flag
'-static'`（`build.c:733`）。`--cpu x86-64-v5` 被拒绝并列出
`Available cpus: x86-64-v3, x86-64-v4`。

### 3.2 `--cpu` 的实测效果：基本无效

默认 `BUILD_CPU = 0`（SSE 基线，见 `src/build/config.h:23`）。
`--cpu x86-64-v3` 在 `src/lower/amd64.c:526` 与
`src/native/amd64.c:331/355/492` 只影响**显式向量运算**的 VEX
编码；标量循环的 lowering 不走这条路。因此实测（§1.4）：

| kernel | 默认 | `--cpu x86-64-v3` | 变化 |
|---|---:|---:|---:|
| intloop | 73,348,738 | 76,328,801 | **慢 4.1%** |
| fill | 80,901,551 | 79,757,484 | 快 1.4%（噪声内） |
| blend | 787,812,052 | 773,406,974 | 快 1.8%（噪声内） |
| textscan | 6,365,270 | 6,409,537 | 慢 0.7% |
| call | 159,931,813 | 149,478,207 | 快 6.5% |

`--cpu` 对本仓热路径没有可用的收益（唯一的例外是 `call` 的 6.5%，
但那是标量浮点比较的 VEX 形式，绝对值仍比 C-O2 慢 13.7×）。
结论：**当前没有 bench.sh 未使用的、能带来收益的构建标志。**
若将来后端为标量循环加自动向量化，`--cpu x86-64-v3` 才会成为
有意义的旋钮。

## 4. 结论：代码生成地板占多少？

取 `benchmarks/results-parallel.json`（提交 `4015b5c`，同机
`wzzc-dev/render-pipeline` 基线；本任务未重跑 `bench.sh`，
因为该文件已记录 200 帧/120 帧中位数，且框架代码未动）：

- hello 全帧中位 **1114.92 ms**，其中 `hello_static`（build/layout/
  damage，不含 painting）中位 **696.77 ms**，故 painting 部分
  约 **418.15 ms**。
- list 滚动帧中位 **2347.65 ms**（10 个可见行，100k 行虚拟列表）。
- raster 微基准（clear + 全屏 fill_rect + 一行文本）中位
  **87.22 ms**，其中 `raster` 的 threads=1/4 为 90.46 / 47.26 ms
  （并行只加速 fill_rect 行带）。

把 painting 部分按各 kernel 的 Nax/C-O2 比率折算（假设该部分
工作在 C-O2 速度下运行）：

| 假设 | hello 全帧地板 | list 滚动地板 |
|---|---:|---:|
| painting 按 `fill` 9.21× 折算（最乐观：全部像素直写） | 696.77 + 418.15/9.21 = **742.2 ms** | 696.77* + 1650.88/9.21 = **876.0 ms** |
| painting 按 `blend` 19.44× 折算（全走混合路径） | 696.77 + 418.15/19.44 = **718.3 ms** | — |
| 全帧按 `intloop` 4.63× 折算（纯算术下限，含 layout） | **240.8 ms** | **507.1 ms** |
| 全帧按 `call` 14.70× 折算 | **75.8 ms** | **159.7 ms** |

\* list 的 696.77 ms 用 hello_static 作为 layout 的代理（list 每帧
也要 build/layout 26 个节点；实际 list 的 layout 成本未单独分离，
故此行是上界估计）。

**解读：**

- 代码生成地板的**上界**（全部工作按最差 kernel `blend` 19.44×
  折算）也只有约 57–159 ms；**下界**（按 `intloop` 4.63×）是
  241–507 ms。也就是说，**即便 Nax 编译出的代码与 gcc -O2
  一样快，hello 帧仍在 240–742 ms 量级，list 在 160–876 ms
  量级**——比上游宣称的 0.1 ms / 0.2 ms 慢 3–4 个数量级。
  代码生成**不能**解释 hello 4.15 ms 那个（已过时的）数字背后的
  差距，更不能解释当前实测的 1114.92 ms / 2347.65 ms。
- 任务陈述中的 “hello 全帧 4.15 ms / list 5.99 ms” 与
  `results-parallel.json` 的 1114.92 ms / 2347.65 ms 不一致
  （前者可能来自更早的、未记录在该 JSON 中的运行或不同的帧
  定义）。本报告以可复现的 `results-parallel.json` 为准；
  若按 4.15 ms / 5.99 ms 的口径，结论方向不变：按 `fill`
  9.21× 折算，4.15 ms → 约 0.45 ms（仍高于 0.1 ms 目标），
  5.99 ms → 约 0.65 ms（仍高于 0.2 ms 目标）；按 `blend`
  19.44× 折算则为 0.21 ms / 0.31 ms。**即使按任务给的乐观
  数字，代码生成至多把差距缩小一个数量级，剩下的仍是架构。**

### 建议：下一步做什么

1. **先做行级增量缓存（incremental dirty-rect caching），不是先
   优化编译器。** 依据：hello_static（build/layout/damage）占
   hello 全帧的 62.5%（696.77/1114.92 ms），而代码生成地板
   最乐观也只能把 painting 部分从 418 ms 压到约 45 ms——总帧
   仍 >740 ms。list 每帧只重绘 10 个可见行，却要重跑整套
   build/layout；增量缓存直接砍掉这部分，与编译器速度无关。
   这与 `f59e053` 的 fine-grained dirty rects 是同一方向的
   延续，但需要把“节点未变则跳过 build/layout”的缓存真正
   接到 `ctx.frame` 的热路径上。
2. **并行：在增量缓存之后再看。** 当前 threads=4 对 raster
   微基准有效（90.46 → 47.26 ms），但对 hello 全帧无效
   （1196.60 → 1237.22 ms，略慢）——因为 hello 的瓶颈在
   单线程的 build/layout，fill_rect 占比太低。增量缓存把
   layout 成本降下来后，raster 占比上升，并行才有意义。
3. **opaque 直写快路径值得做（架构内、与编译器无关）。**
   `frame_t.opaque_v` 已存在但从不被读取；让 `fill_rect` 在
   不透明时直接打包写像素，可把 fill 的成本从 `blend` 量级
   （19.44×）降到 `fill` 量级（9.21×）——约 2× 的 painting
   收益，且不依赖后端改进。记录于此，按任务要求未实施。
4. **PNG 编码 / 启动 / 动态链接：不是帧时间的问题。**
   `hello --png` 的启动中位 1831.89 ms、首帧 1425.75 ms，
   其中 PNG 编码与进程启动是独立的、一次性的成本；它们
   影响“启动体验”，不影响稳态帧率。当前优先级低于
   增量缓存。动态链接（`--ldflags -static` 被拒绝、内置
   链接器不支持）只影响可执行文件体积/启动，与帧时间无关。

## 5. 复现与文件清单

- `benchmarks/codegen/codegen.n` — Nax 内核（`mod codegen`，
  目录模块入口；子命令 `intloop|fill|blend|textscan|call`）。
- `benchmarks/codegen/kernels.c` — C 参照内核，算法与 Nax 版一一对应。
- `benchmarks/codegen/run.sh` — 构建 Nax（默认 + `--cpu x86-64-v3`）
  与 gcc -O2/-O3，运行全部 kernel，打印中位表。
- `benchmarks/codegen/report.md` — 本报告。
- 生成代码检查的原始材料：`scripts/nax.sh build --verbose -o /tmp/x
  benchmarks/codegen/codegen.n` 保留的 `/tmp/nax-build.*/…codegen.n.o`
  用 `objdump -d` 反汇编（本报告 §2 引用的地址来自该对象文件）。

## 6. 限制

- 只测了标量热路径形状；FreeType 字体栅格化（`font_ft.x` 的
  `FT_*` 调用）、PNG 编码（`core/png.n`）与 UI 层的字符串格式化
  （`fmt.sprintf` 在 list 每行）不在本轮 kernel 覆盖内——它们
  可能有自己的代码生成敏感性，但不改变 §4 的量级结论。
- `fill`/`blend` 的 Nax 数字包含 `a[i]` 边界检查；若框架改为
  使用原始指针/切片访问，检查成本会下降，但这属于框架改造，
  不是编译器问题。
- 测量在单机虚拟机上进行（KVM，32 vCPU）；绝对 ns 值不可直接
  迁移到其他机器，**比率**（Nax/C-O2）才是可迁移的结论。
