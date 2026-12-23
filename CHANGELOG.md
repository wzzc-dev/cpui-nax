# Changelog

本文件记录 `cpui-nax`（Nax 语言即时模式 CPU 渲染 UI 框架，CPUI 1:1 风格复刻）的阶段提交、关键适配决策与已知限制。所有提交均不带自动署名行。

## [0.1.0] — 阶段 1–6（当前分支 `wzzc-dev/nax-cpui-replica`）

### 阶段 1：骨架与 hello 离屏渲染

- `3ca9ed2 chore: initialize cpui-nax repository`：创建 Nax 包、保留上游 `LICENSE`/`NOTICE`、添加基础目录模块布局。
- `15cd7b0 feat: phase 1 skeleton ...`：建立 `core`（颜色、几何、样式、主题、输入、文本度量、PNG、帧/画布）、`ui`（`ui_t` 节点树、响应、布局、绘制、离屏目标、`context_t`、`app_t`/`options_t`/`run`）与 `examples/hello`；hello 可用 headless 软件光栅化写出离屏 PNG/JSON。
- 关键决策：Nax 目录模块合并规则要求入口文件命名为 `<目录名>.n` 并声明 `mod <目录名>`；采用 pinned Nax 0.7.4 工具链（`scripts/nax.sh`）。

### 阶段 2：布局与基础组件

- `f6c90b7 feat: phase 2 basic components ...`：实现弹性/网格/叠放/流式布局引擎与基础输入/选择/展示组件（按钮、复选框、开关、滑块、文本输入、下拉、分段、标签页、进度、加载、分隔、卡片、富文本等），补全样式 builder 字段与 `examples/gallery`。

### 阶段 3：数据控件、浮层与 100k 虚拟列表

- `f5854c5 feat: phase 3 data widgets, overlays and 100k virtual list`：实现虚拟 List、KeyedList、Table、Tree、日历/日期/时间/颜色控件、表单、折叠/手风琴、菜单/对话框/抽屉/警报对话框/Toast/Tooltip/Popover/悬浮面板、Resizable/Reorderable/Drag-Drop 适配；`examples/list` 支持 100000 行虚拟列表并模拟滚动/选择。

### 阶段 4：CPU 渲染管线与画布示例

- `458a70a`（phase 4 起始提交）：画布/帧/图像管线、PNG 编解码与示例基础设施。
- `6dd82a2 feat: phase 4 core text wrapping, frame image/canvas helpers, clipboard input and trig helpers`：文本换行/省略号/字体度量、frame 图像/画布辅助、剪贴板输入、三角近似与几何辅助。
- `1c52ca7 feat: phase 4 UI canvas/media widgets, 313 icons, IME/clipboard/key helpers and dirty-region repaint`：`ui.canvas`/`custom_area`/图像 widget、313 个内建图标、IME/剪贴板/按键辅助、脏矩形重绘与伤害统计。
- `5019631 feat: phase 4 canvas example with custom area, image widgets, interaction and offscreen PNG/JSON`：`examples/canvas` 展示 CPU 管线、PNG 解码/往返、dirty signature 缓存与离屏输出。

### 阶段 5：其余示例、主题、窗口与 Fluent i18n

- `8d90035 feat: phase 5 Fluent i18n, locale, theme resolution, window settings and platform backends`：`cpui.i18n` Fluent 子集解析/渲染/翻译表、`core.locale_t` 内建多语言框架文案、主题解析（light/dark、base color、accent、font size、radius、compact、text scale、zoom、appearance/system dark）、上下文窗口请求/虚拟多窗口与平台后端信息。
- `5847377 feat: phase 5 catalog/icons/theme/windows/i18n examples with Fluent locale files`：新增 `catalog`（zh-CN 框架 locale）、`icons`、`theme`、`windows`、`i18n`（含 `examples/i18n/locales/en-US/app.ftl`、`zh-CN/app.ftl` 与内嵌 fallback）及 `overlay`/`interaction`/`data` 示例。

### 阶段 6：回归修复、组件补齐、测试套件与文档

- `f9b48a9 feat: phase 6 regression fixes, overlay layout component, embedded tests and test runner`：
  - **组件补齐**：新增 `Textarea`（多行输入，Enter 插入换行而非提交；`ui.textarea` + `text_input_t.multiline`）与 `Range Slider`（双滑块区间、`step` 吸附、最近 thumb 拖拽、键盘步进）以覆盖上游组件清单；`examples/catalog` 增加对应行与 `ui.overlay` 行。
  - **Overlay 布局组件**：新增 `ui.placement_t`（`at/below/anchored/center/fill/edge`）、`ui.side_t`、`placement_t.below(rect)` 等工厂等价 CPUI `Place`/`Side`，实现 `ui_t.overlay(placement_t)` 与 `ui_t.overlay_for(response_t, placement_t)`；浮动层挂到根节点、在普通流式布局后按窗口坐标与 4px 边距放置、锚定层跟踪本帧 anchor 布局矩形、绘制置顶并通过 overlay-member 二次 finalize 获得指针/hover 优先级。
  - **渲染回归修复**：修复 `image_t.scale_nearest` / `scale_bilinear` 最后像素被覆盖的问题。诊断确认 Nax 运行时在嵌套循环中通过 `push()` 填充数组并在结构体中返回时会覆盖数组末元素；改为预分配数组后按下标赋值，并增加最后像素/全部角点/双线性中点/crop 回归断言。
  - **测试套件**：新增 `tests/tests.n`，内嵌 12 个 `test` 块覆盖布局、样式、主题、组件交互、文本、内建 locale、Fluent、CPU 渲染（颜色/渐变/圆角/抗锯齿/PNG/缩放/crop/frame）、脏矩形重绘、平台状态、窗口 API 与 Overlay 定位/锚定/绘制。
  - **测试脚本**：新增 `scripts/test.sh`；因为 pinned Nax 在断言失败时仍可能退出码 0，脚本捕获输出检查失败标记与 `All N tests passed.` 摘要，失败时返回非零；已用临时错误断言探针验证（探针随后删除）。
- 文档提交（README/CHANGELOG）：重写中文 `README.md`，包含快速开始、CPUI→cpui-nax API 逐项映射表、完整组件表、示例运行参数与结果、主题/Fluent 说明、测试与已知限制/平台状态；新增 `CHANGELOG.md`。保留原有 `LICENSE`/`NOTICE` 不变。

#### 阶段 6 回归验证（本次收尾）

- 所有 12 个示例重新编译通过：`hello`、`gallery`、`catalog`、`list`、`canvas`、`icons`、`theme`、`windows`、`overlay`、`i18n`、`interaction`、`data`。
- 验收要求示例实际运行并写出 PNG+JSON：
  - `hello`: `frame 800x600 drawn=1 damaged=480000.0 nodes=11`，`png ok`，`json ok`。
  - `gallery`: `frame 900x1400 nodes=123 damaged=1260000.0`，`png ok`，`json ok`。
  - `catalog`: `frame 900x760 nodes=585 damaged=684000.0 locale=zh-CN`，`png ok`，`json ok`（新增 Textarea/RangeSlider/Overlay 行后节点数由 578 → 585）。
  - `list`: `frame 900x640 rows=100000 nodes=71 visible_list=10 visible_keyed=5 visible_table=9`，`png ok`，`json ok`。
  - 额外验证 `overlay`（`nodes=46`, `panel pos=(560,380) size=(260x180)`）与 `i18n`（`nodes=9 verified=1`, `--png/--json ok`）。
- `./scripts/test.sh` 输出 `All 12 tests passed.`，退出码 0。

## 适配决策与已知限制（实现时自主决定并记录）

- **语言/API 形态**：CPUI Rust 泛型/负载枚举/trait 语法与 Nax 不完全相同。Nax 侧以 `ui.app_t` interface 实现 App 接口，以 `ui.widget_t` interface 实现 Widget::show，以 builder 结构体实现链式组件操作与就地 response 查询，以 `ui.placement_t` 工厂结构体等价 `Place` 负载枚举。详见 README 映射表。
- **即时模式交互模型**：每帧 `context_t.frame` 新建 `ui_t` 节点数组，组件在被声明时创建节点并通过 `response_t`/builder 方法返回结果；交互最终化在 `ui_finalize_all` 中执行，overlay member 节点按二次遍历取得指针/hover 优先级；deferred popup/dialog 面板在 `ui_flush_overlays` 中追加到根节点末尾并按 overlay member 处理。
- **Nax 运行时数组限制**：嵌套循环 `push()` 返回结构体数组末元素可能被覆盖；相关路径（图像缩放、PNG 解码、crop 等）统一采用预分配下标赋值；测试覆盖最后像素回归。
- **Fluent**：`translations_t.add(tag, source_text)` 接收 FTL 源文本而非文件路径；示例从仓库读取 `.ftl` 文件并带内嵌 fallback。解析/渲染为常用子集（消息、属性、续行、注释、原始 pattern、`$var`、嵌套 placeable、select 与 numeric/exact/one/star 复数、属性选择、语言回退、check 问题清单）；未实现完整 Fluent 规范（函数调用、term 引用、完整日期/数字本地化格式等）。
- **平台后端**：Linux 为 **functional headless software backend**，`linux_native_windowing_available()==false`（无 X11/Wayland 原生窗口循环）；macOS/Windows/Web/Android 为 **honest stub**（`backend_info.kind='stub'`，run/run_* 返回明确 `error_t` not implemented）。屏幕列表为空、系统深色提示为空、文本缩放 1.0、首选语言 `['en-US']`、剪贴板为进程内状态。
- **窗口与输入**：headless 单帧渲染；多窗口打开/隐藏/最小化/最大化/焦点请求以虚拟窗口状态记录；IME 提供 preedit/caret 状态但无原生 OS IME 桥接；无真实事件循环（示例 `--simulate` 同进程驱动多帧输入）。
- **并行与缓冲**：`offscreen_t.with_threads` 仅记录配置，`parallel_workers()` 恒为 1，按顺序光栅化；`with_buffers` 保存元数据，未实现多缓冲并行管线。
- **脏矩形重绘**：支持 dirty-region 过滤与 `frame_output_t.dirty_rects`/damage 统计（测试验证保留伤害区外像素），但脏矩形粗粒度合并/clamp，重叠区域会合并成更大矩形，常见整帧 damage，不是最小像素级增量绘制。
- **`.x` 热路径未用**：所有源码/入口为普通 `.n`，采用 pinned compiler 常规 build/test；未使用 `.x` 增量/热路径。
- **字体/图标/资产**：字体为 `scripts/gen_font.py` 原创生成的 5x7 位图字形（ASCII 32..126，非 ASCII fallback）；图标表为仓库内 313 个内建条目；**未复制上游字体、图标、Logo、商标资源或源代码**；保留 `LICENSE`（Apache-2.0）与 `NOTICE`。
- **图像解码**：PNG CPU 编解码/flip/缩放/crop/合成完整；`from_jpeg`/`from_webp` 为未实现空值 stub。
- **可访问性与系统集成**：node 保存 `aria_*` 元数据但未向操作系统 accessibility tree 暴露；无文件对话框、系统菜单/托盘通知、真实窗口装饰与任务栏集成；高级浮层/交互采用无头坐标与状态模拟。
- **测试 runner 行为**：pinned Nax 对断言失败可能返回 0，因此必须通过 `scripts/test.sh`（或检查输出摘要）判断测试结果；不要只依赖 `nax test` 退出码。
