# Nax 代码生成质量测量报告（code-generation measurement）

日期：2026-12-24（本机时钟 Dec 24）。基线分支：`wzzc-dev/render-pipeline`
（提交 `845885f`，含 PR #9 round-2 与 PR #11）；本测量在
`wzzc-dev/codegen-measurement` 分支上进行，**没有修改任何框架代码**，
只新增 `benchmarks/codegen/` 下的微基准、报告与运行脚本。
（注：kernel 测量最初在 `31083da` 基线上完成，§4 地板推导与 §2.3
已按当前栈顶数字勘误。）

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

**核心判断（以当前栈顶 `845885f` 数字为准，见 §4）：Nax 的代码生成
地板是 painting 内的放大因素（7–20×），但不是全部差距。**
最纯粹的算术循环（intloop）Nax 比 C-O2 慢 4.63×；带边界检查/函数调用的
形状慢到 15–19×。当前 hello 全帧 4.15 ms 中 painting 占 89.6%
（3.72 ms），build/layout 仅 0.43 ms。即使把 painting 按最乐观的
fill 比率（9.21×）折算回 C-O2 速度，全帧也只能降到约 **0.83 ms**，
仍高于上游 0.1 ms 约 8×；按 blend 比率（19.44×）则为约 **0.62 ms**。
也就是说：**代码生成至多把帧差距缩小约一个数量级，剩下的仍是
painting 内部的架构成本（文本渲染、边缘 blend、脏矩形计算），
而非 build/layout。** 详细推导见 §4。注意：早期基线
（`results-parallel.json` 的 1114.9 ms）已作废，round-2 优化后
数字已更新。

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
| intloop | 20×1M | 73,348,738 / 74,915,543 / 73,000,827 / 74,404,603 / 73,295,886 | 76,865,605 / 74,861,025 / 77,537,439 / 76,328,801 / 74,685,477 | 15,924,276 / 16,024,387 / 15,834,395 / 15,763,943 / 15,215,439 | 16,368,568 / 16,154,374 / 16,221,593 / 15,643,998 / 15,656,636 |
| fill | 50×480k | 79,135,677 / 80,901,551 / 80,267,227 / 81,588,654 / 82,377,136 | 77,814,812 / 76,796,428 / 80,739,745 / 79,757,484 / 80,022,845 | 10,309,258 / 8,736,736 / 8,784,640 / 8,992,088 / 8,687,076 | 9,677,640 / 8,830,221 / 8,566,026 / 8,742,327 / 9,525,953 |
| blend | 20×480k | 790,678,655 / 787,812,052 / 798,488,755 / 781,504,766 / 770,600,590 | 775,157,793 / 771,870,643 / 773,406,974 / 766,323,599 / 780,261,691 | 40,521,653 / 40,120,996 / 40,253,434 / 41,717,144 / 40,784,100 | 42,017,615 / 39,963,002 / 40,023,830 / 39,272,322 / 39,991,048 |
| textscan | 200×4K | 6,420,318 / 7,193,249 / 6,280,819 / 6,285,900 / 6,365,270 | 6,487,933 / 6,793,915 / 6,401,752 / 6,307,108 / 6,409,537 | 1,185,550 / 1,178,911 / 1,150,732 / 1,173,304 / 1,174,370 | 1,203,633 / 1,179,035 / 1,174,179 / 1,168,620 / 1,170,768 |
| call | 3×10M | 162,109,109 / 149,323,353 / 161,884,388 / 159,931,813 / 155,227,897 | 156,610,506 / 165,146,008 / 149,478,207 / 145,218,824 / 147,448,949 | 11,428,354 / 10,751,856 / 10,936,930 / 10,878,508 / 10,857,398 | 11,157,432 / 11,430,460 / 11,183,657 / 11,117,053 / 11,157,755 |

（上表逐次数值与各中位均取自 `benchmarks/codegen/run.sh` 的正式运行；
每个 kernel 的 Nax 与 C 输出 checksum 逐一核对一致，见 §1.1。）

按“每元素”折算（中位 / reps / 元素数）：

| kernel | Nax ns/元素 | C-O2 ns/元素 | C-O3 ns/元素 |
|---|---:|---:|---:|
| intloop（每元素含 1 次 sum + 1 次乘加） | 3.67 | 0.79 | 0.81 |
| fill（每元素含 1 写 + 1 回读） | 3.37 | 0.37 | 0.37 |
| blend | 82.06 | 4.22 | 4.17 |
| textscan | 7.77 | 1.43 | 1.43 |
| call | 5.33 | 0.36 | 0.37 |

`fill` 的 Nax 速度折算为 **约 2.4 GB/s**（每 rep 480k×4B 写 + 480k×4B
回读 = 3.84 MB，1.618 ms/rep）；C-O2 约 **21.9 GB/s**（0.176 ms/rep）。
`blend` 的 Nax 约 **48.8 MB/s**（仅写侧 1.92 MB/rep，39.39 ms/rep），
C-O2 约 **948 MB/s**（2.03 ms/rep）。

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

- （勘误：早期基线 `31083da` 的 `fill_rect` 确实对每个像素走
  `blend_at`，不透明也走混合路径，`frame_t.opaque_v` 只写不读。
  但当前栈顶 `845885f`（含 round-2 `91f5a88`）已修复：
  `canvas_t.fill_rect`（`core/frame.n:148+`）在内部矩形
  （`y >= interior_y0 && y < interior_y1` 且 `opaque && cov_y >= 1.0`）
  时调用 `fill_row_opaque` 直写打包像素，仅边缘像素走
  `blend_at`。`frame_t.opaque_v` 仍只被写入不被读取，但
  不影响 `fill_rect` 的快路径。`fill` kernel 测的直写形状
  现已有对应代码。）
- `canvas_t.clear_rect`（`core/frame.n:77-92`）是直写；`fill_rect`
  的内部矩形现已走同类直写路径。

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

取当前栈顶 `845885f`（含 PR #9 round-2 与 PR #11 启动拆分/并行阈值，
`benchmarks/results-startup-split.json`，同机 200 帧/120 帧中位数）：

- hello 全帧中位 **4.15 ms**，其中 `hello_static`（build/layout/
  damage，不含 painting）中位 **0.43 ms**，故 painting 部分
  约 **3.72 ms（占 89.6%）**。
- list 滚动帧中位 **5.99 ms**（10 个可见行，100k 行虚拟列表；
  list 的 layout/static 成本未单独分离）。
- raster 微基准（clear + 全屏 fill_rect + 一行文本）中位
  **1.23 ms**，threads=1/4 为 0.97 / 0.98 ms（已对齐上游
  2^20 像素阈值，800×600 单填充不派发）。

把 painting 部分按各 kernel 的 Nax/C-O2 比率折算（假设该部分
工作在 C-O2 速度下运行；比率取 §1.4 中位表）：

| 假设 | hello 全帧地板 | list 滚动地板 |
|---|---:|---:|
| painting 按 `fill` 9.21× 折算（最乐观：全部像素直写） | 0.43 + 3.72/9.21 = **0.83 ms** | 5.99/9.21* = **0.65 ms** |
| painting 按 `blend` 19.44× 折算（全走混合路径） | 0.43 + 3.72/19.44 = **0.62 ms** | — |
| 全帧按 `intloop` 4.63× 折算（纯算术下限，含 layout） | **0.90 ms** | **1.29 ms** |
| 全帧按 `call` 14.70× 折算 | **0.28 ms** | **0.41 ms** |

\* list 的 layout/static 成本未分离，此行按全帧折算是下界估计，
实际地板介于 0.65 ms（全 painting 假设）与 5.99 ms（全 layout
假设）之间，需先测 `list_static` 才能定量。

**解读：**

- **即便 Nax 编译出的代码与 gcc -O2 一样快，hello 帧仍在
  0.6–0.9 ms 量级（比上游 0.1 ms 高约 6–9×），list 在
  0.4–1.3 ms 量级（比上游 0.2 ms 高约 2–6×）**。代码生成是
  painting 内的放大因素（7–20×），但不是全部差距：当前帧的
  主要剩余成本在 painting（fill/blend/文本路径），而非
  build/layout（仅 0.43 ms）。
- 早期基线（`results-parallel.json`，1114.92 ms / 2347.65 ms）
  的地板推导已作废：round-2 优化已把帧压到 4.15 ms，
  且 `fill_rect` 不透明直写快路径已落地（见 §2.3 勘误）。
  本节结论以当前栈顶数字为准。

### 建议：下一步做什么

1. **先做 painting 路径开销分解，再决定行级增量缓存。**
   当前 painting 占 hello 帧 89.6%（3.72/4.15 ms），
   build/layout 仅 0.43 ms——行级增量缓存最多砍掉 layout
   部分，对 hello 帧收益有限。应先分解 painting 内部：
   文本渲染（FreeType 逐字形）占比、blend 边缘像素占比、
   fill 占比、PNG/脏矩形计算占比，定位真正的 3.72 ms。
   list 需先测 `list_static` 分离 layout 成本，再判断
   增量缓存的位置。
2. **并行：800×600 已不派发（阈值对齐后持平），大画布再看。**
   当前阈值 2^20 像素使 800×600 单填充保持串行（threads=1
   vs 4 持平）；若后续出现 6K/多显示器场景，阈值化并行
   仍有效，但 hello 帧的瓶颈在单线程 painting 循环而非
   fill_rect 派发。
3. **opaque 直写快路径已落地（round-2），不再是待办。**
   `fill_rect` 内部矩形已走 `fill_row_opaque`；剩余 blend
   成本在边缘像素与半透明填充。后续若做 painting 分解，
   重点应放在文本路径与边缘 blend 的 `idiv`/未内联问题，
   而非 fill 直写。
4. **PNG 编码 / 启动 / 动态链接：不是帧时间的问题。**
   `hello --png` 的启动中位 130.90 ms、首帧 13.72 ms，
   其中 PNG 编码 93.26 ms 与进程启动是独立的、一次性的成本；它们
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
