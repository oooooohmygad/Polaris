# Polaris Impeccable UI 规则手册

> **状态**：Binding（强制，全仓库生效） · **版本** 1.0 · 2026-12-17
> **规则源**：Impeccable **v4.13.16** · `pbakaus/impeccable` · commit `476a2f7f355f3787f9239d553344305d546c070d` · Apache-2.0
> **适用基线**：分支 `chore/impeccable-ui-rules` @ `626fc7b`
> **配套**：`AGENTS.md` · `DESIGN.md` · `PRODUCT.md` · `docs/ui/audit/AUDIT_BRIEF.md` · `tools/ui_audit/`

本文件是 Polaris 的 UI 合规唯一规则书：把 Impeccable 的通用设计规则适配为原生 iOS / SwiftUI 的可执行条款。任何 UI 新增或调整（页面、Sheet、组件、文案、token、动效）动手前先读本文件；评审与静态门禁以本文件为准。

**目录**：1 来源与固定 · 2 优先级 · 3 范围与排除 · 4 严重度、评分与合规 · 5 规则目录（8 组） · 6 Web detector 63 条映射 · 7 豁免 · 8 强制工作流 · 9 检查清单 · 10 已知基线债务

---

## 1. 来源与固定（Provenance & pinning）

| 项 | 值 |
|---|---|
| 规则源 | Impeccable **v4.13.16**（两份 `SKILL.md` 的 `version: 4.13.16`） |
| 上游仓库 | `pbakaus/impeccable` |
| 上游 commit | `476a2f7f355f3787f9239d553344305d546c070d` |
| 许可证 | Apache-2.0 |
| 本地 vendored 副本 | `.dsh/skills/impeccable/`（DeepSeek Harness）与 `.agents/skills/impeccable/`（Codex） |
| 采用日期 | 2026-12-17（分支 `chore/impeccable-ui-rules`，审计基线 `626fc7b`） |
| 原生参考 | `reference/ios.md`、`reference/audit.native.md`、`reference/craft-floor.md`、`reference/critique-rubric.md`、`reference/document.md`、`reference/init.md` |

- **Web detector 不解析 Swift。** Impeccable 的确定性 detector 共 **63 条**规则，只扫描 HTML/CSS/JSX（`impeccable detect`）；因此本仓库不以 `impeccable detect` 作为 Swift 的检查依据。
- 因此 Polaris 的合规手段是三层：
  1. **原生源码审计**：按 `reference/audit.native.md` 的 5 个维度 + `reference/ios.md` 的 iOS slop test + `reference/craft-floor.md` 的 craft floor 人工审阅；
  2. **本地静态检查**：`tools/ui_audit/impeccable_ui_check.py`（SwiftUI 可机检子集，确定性、可基线化，规则 ID 见第 5 节）；
  3. **渲染验证**：仅在存在可运行 build 时，用 Simulator 截图（`xcrun simctl io booted screenshot <path>`）；**不得**用浏览器截图替代，也不得声称运行过 web detector。
- 升级 Impeccable 必须在独立 PR 中同时更新：两份 skill 副本、本节的版本/commit、第 6 节映射、checker 规则与 baseline。不要静默漂移。
- 本文件是 native 适配层；Impeccable 默认规则只在第 2 节优先级链的最后一位生效。

---

## 2. 优先级（Precedence）

冲突时，高优先级覆盖低优先级，按顺序：

1. **用户 brief / owner 最新修正** — 最高。Impeccable 原文："**The brief wins.**"
2. **`AGENTS.md` 的边界** — 产品身份、四 tab、13 张参考图、不得发明布局、授权资产、既有业务逻辑。
3. **`DESIGN.md` 的 token 与组件契约** — 数值最终事实源是 `Polaris/Customizations/Design/AppleProPalette.swift`。
4. **本规则书**（`docs/ui/IMPECCABLE_RULES.md`）。
5. **Impeccable 默认规则**（v4.13.16 references）。

- **当前唯一 owner-approved 视觉方向：Apple Pro / Aurora Blue。** 事实源：`AppleProPalette.swift`（数值）、`AppleProColors.swift`（自适应 SwiftUI 颜色）、`AppleProSurfaces.swift`（实色卡片表面）。浅色 canvas `#EBF2F8`、深色 canvas `#060D18`、accent `#0B61B8`（浅）/ `#5CC8FF`（深）、surface `#F9FCFF` / `#0F1A2B`；卡片 20pt、控件 13pt、hero 24pt。
- **`AGENTS.md` 中较早的 "Color Bento" 配色（`#E8E8E6`、`#A79CF4` 等）是历史表述**，已被 Apple Pro 迁移取代。`BentoTokens` / `BentoPhoneTheme` 只是兼容别名，不得据其名恢复旧色或旧调色板。
- **永不改色授权仪表主题美术，永不修改 renderer 输出。** 这些颜色不属于 Polaris token 体系；UI 工作只改手机 chrome。
- 若 owner 的最新指令与本规则书冲突：**按 owner 执行**，并在 PR 写明「偏离的规则 + owner 依据」；不要静默取舍。不得为了「更 Impeccable」而重排既有信息架构或发明新布局。

---

## 3. 适用范围与排除（Scope）

**适用（in scope）**

- `Polaris/` 中 first-party 手机 UI：页面、Tab、导航、Sheet、弹层、Alert、空/错/加载态、共享组件、文案、token、动效。
- `PolarisWidget/`：Widget、Charge / Cast Live Activity（compact / expanded / lock 各状态）。
- 任何影响可见结果的 token、图标、布局、动效与 copy 改动。

**排除（out of scope）**

- 授权仪表主题美术（theme artwork）、主题缩略图原始像素、仪表 renderer 输出：**永不改色、永不改 renderer**。
- 第三方 / 上游代码：`Polaris/ThirdParty/BigInt` 等；`Polaris/ThirdParty/**` 不在静态扫描范围。
- 非 UI 逻辑：BLE / 存储 / 协议 / 同步 / 计费。仅当其直接造成用户可见状态（loading / empty / error / disabled）时按状态规则检查。
- 未被当前构建包含的文件（`project.yml` excludes、条件编译）不按「已发布 UI」判定；若被重新启用，立即纳入。
- Web / 文档 / 工具自身 UI 不在本规则书范围；本文件、checker 与 baseline 属合规基础设施。

**平台事实**：iOS 17+，iPhone only（`project.yml` 中 `TARGETED_DEVICE_FAMILY = 1`，iPad 不是目标）；`Polaris/Info.plist` 允许 portrait + landscapeLeft + landscapeRight；`UIUserInterfaceStyle = Automatic`（深浅色都支持）。

---

## 4. 严重度、五维评分与合规判定

### 4.1 严重度（P0–P3）

| 级别 | 定义 | 典型例子 |
|---|---|---|
| **P0 Blocking** | 阻断任务完成；立即修 | 关键控件不可达、关键数值不可读、流程死路、崩溃 |
| **P1 Major** | 显著困难或平台规范违规；发布前必须修 | 图标按钮无标签、Dynamic Type 失效、未处理 Reduce Motion、对比度不达标 |
| **P2 Minor** | 干扰但有 workaround；下一轮修 | 一次性固定尺寸、层级可疑、次要控件点按区偏小、单处原始色值 |
| **P3 Polish** | 锦上添花，无真实用户影响 | 细微间距/文案打磨 |

经验法则：如果用户会为此联系客服，至少 P1。P0 很少用，不要夸大严重度。**静态规则默认严重度以 checker 为准**（见各规则「验证」列）；人工判断可上调/下调，但须写理由。

### 4.2 五维评分（每维 0–4，总分 0–20）

对每个 screen / area 评分（评分用于区域审计，不替代单条 finding 的严重度）：

| 维度 | 0–4 评分锚点 | 主要检查 |
|---|---|---|
| **Accessibility** | 0 读屏不可用 · 1 重大缺口 · 2 部分 · 3 良好 · 4 优秀 | VoiceOver 标签/顺序、Dynamic Type、44pt、Reduce Motion、对比度、不靠颜色 |
| **Performance** | 0 处处卡顿 · 1 重大（未虚拟化列表、启动慢） · 2 部分 · 3 良好 · 4 优秀 | 首帧、Lazy 容器、主线程同步工作、图片解码/缓存、模糊、计时器/动画 |
| **Appearance & Theming** | 0 全硬编码 · 1 极少 token · 2 部分一致 · 3 良好 · 4 优秀 | token、深色模式、语义色、材质、层级、圆角/间距 |
| **Platform Conformance** | 0 web 移植 · 1 严重违规 · 2 明显 1–2 项 · 3 基本合规 · 4 完全原生 | 系统导航、edge-swipe、safe area、原生控件、SF Symbols、模态 |
| **Adaptivity** | 0 单一尺寸 · 1 重大破损 · 2 部分 · 3 良好 · 4 优秀 | 横竖屏、Dynamic Type、键盘、SE 宽度、长中文 |

**总分等级**（audit.native）：18–20 Excellent · 14–17 Good · 10–13 Acceptable · 6–9 Poor · 0–5 Critical。

**Performance 补充检查项（计入评分，非独立规则组）**

- 长列表用 `List` / `LazyVStack`；不要用 `ScrollView { VStack { ForEach } }` 承载长数据。
- 不在 `body` 或滚动/手势路径做同步重活；主线程不做解码、文件 I/O、大 JSON。
- 缩略图降采样并缓存（仪表主题缩略图已有缓存，勿绕过或重复解码）。
- 克制 blur / material 堆叠；循环动画、计时器在 `onDisappear` / scene inactive 时停止。
- 不以「装饰性永久动画」换氛围（见 IMP-VISUAL-08）。

### 4.3 合规判定（Compliance）

一次 UI 变更通过需同时满足：

1. **静态门禁**：在仓库根目录运行 `python3 tools/ui_audit/impeccable_ui_check.py --baseline tools/ui_audit/baseline.json`，退出码 **0**（0 = 无新增 finding；2 = 有新增 finding，未带 baseline 时为全部 finding；1 = 工具/用法错误）；`tools/ui_audit/baseline.json` 未被改动。
2. **人工门禁**：按第 5 节规则与 5 维检查，新增或改动的屏幕/浮层**没有新增 P0/P1**；P2/P3 在 PR 中记录并给出后续计划。
3. **屏幕「合规（compliant）」**：该屏幕当前 **P0 = 0 且 P1 = 0**（含既有债务），且无新增 finding。
4. **证据**：PR 写明 checker 输出、人工 checklist、可运行 build 时的三态截图（default / dark / large Dynamic Type）。

- 只做到「无新增 vs baseline」叫 **no regression**，不等于 compliant；若该屏仍有既有 P0/P1，必须写「未合规，剩余债务见 …」。
- 无法验证的项目写 **「未验证」**，不得当作通过。
- 既有 baseline 债务不是新代码的豁免（见第 7 节）。

---

## 5. 规则目录（Normative rules）

> 规则来源：`reference/ios.md`（iOS slop test）、`reference/audit.native.md`（5 维度）、`reference/craft-floor.md`（craft floor）与 Apple HIG；`manual` 表示人工检查，checker 未覆盖的条目一律以 manual 为准。
> 约定：`IMP-<组>-<序号>` 为规则 ID；**默认严重度**指新违规的默认级别。**验证**列中 `static: <id>` 是 `tools/ui_audit/impeccable_ui_check.py` 的规则 ID（`--list-rules` 可查，括号内为 checker 默认严重度），`manual` 是人工检查。规则引用其他 ID 时两条都适用。checker 目前共 13 条：11 条设计规则 + 2 条 waiver hygiene 元规则（`waiver-without-reason`、`waiver-unknown-rule`）。

### 5.1 Accessibility（IMP-A11Y）

| ID | 规范（必须 / 禁止） | 验证 | 默认严重度 |
|---|---|---|---|
| **IMP-A11Y-01** | 每个交互控件必须有 VoiceOver 名称；仅图标按钮必须 `.accessibilityLabel("动作")`（中文、描述动作，不是符号名）。 | `static: icon-button-unlabeled` (P1) + `manual` VoiceOver | P1 |
| **IMP-A11Y-02** | 自绘控件必须暴露角色、值、状态：`.accessibilityValue`、`.accessibilityAddTraits(.isSelected)` / `.isButton`、必要的 `.accessibilityHint`；读屏能分辨已选、已连接、充电中。 | `manual` VoiceOver | P1 |
| **IMP-A11Y-03** | 文本随 Dynamic Type 缩放：用系统文本样式（`.body`、`.title2` …）或 `.scaledFont(size, weight:design:relativeTo:)`（`DynamicType.swift`，基于 `@ScaledMetric`）；禁止裸 `.font(.system(size:))` 的正文/标签文本（仅图标字号除外）。 | `static: fixed-font-size` (P1) + `manual` 最大字号 | P1 |
| **IMP-A11Y-04** | 可点区域 ≥44×44 pt，相邻目标留间距；用 `.frame(minWidth:minHeight:)` / `.contentShape(Rectangle())` 扩热区，不缩小视觉尺寸（32pt 图标放在 44pt 热区内合规）。 | `manual` 目测/尺（checker 无此规则） | P1（主操作）/ P2（次要） |
| **IMP-A11Y-05** | 所有非必要动画/过渡必须尊重「减弱动态效果」：文件内读取 `@Environment(\.accessibilityReduceMotion)`；开启时用交叉淡入或即时状态，禁用视差、大位移与循环动画。 | `static: animation-without-reduce-motion` (P1，按文件) + `manual` 开 Reduce Motion | P1 |
| **IMP-A11Y-06** | 文本对比度满足 WCAG AA：正文/占位 ≥4.5:1，大号文本 ≥3:1，非文本 UI 边界 ≥3:1；浅色与深色都必须成立。 | `manual`（`DESIGN.md` 对比度表 / `AppleProPalette.contrast`） | P1 |
| **IMP-A11Y-07** | 不得仅用颜色表达状态（红=错误、绿=成功、蓝=已选）；必须同时有文字、图标、形状或 `accessibilityValue`。 | `manual`（色盲/灰度视角） | P1 |
| **IMP-A11Y-08** | 标题与阅读顺序：区块标题 `.accessibilityAddTraits(.isHeader)`；视觉顺序与 VoiceOver 焦点顺序一致（必要时 `.accessibilitySortPriority`）；弹层焦点先到标题或关闭控件。 | `manual` VoiceOver | P2 |
| **IMP-A11Y-09** | 可点内容用 `Button`（自带 button trait）；不得以裸 `.onTapGesture` 作为唯一交互入口；确需手势时补 `.accessibilityAddTraits(.isButton)` 与 `.accessibilityAction`。 | `static: on-tap-gesture` (P2, advisory) + `manual` | P2（关键控件可升 P1） |
| **IMP-A11Y-10** | 状态变化可感知：加载/成功/失败通过文案、焦点或 `AccessibilityNotification` 告知；不得静默失败。 | `manual` VoiceOver | P2 |
| **IMP-A11Y-11** | 装饰图标/图片 `.accessibilityHidden(true)`；有信息的图片必须有标签；图片+文字行合并为一个元素（`.accessibilityElement(children: .combine)`）。 | `manual` | P2 |

### 5.2 Theming & tokens（IMP-THEME）

| ID | 规范（必须 / 禁止） | 验证 | 默认严重度 |
|---|---|---|---|
| **IMP-THEME-01** | 视图内禁止原始颜色字面量：`Color(hex:)`、`Color(red:green:blue:)`、`UIColor(red:…)`、`.white`/`.black` 等；用 `AppleProColors.*`、`Theme.*`、`BentoTokens.*`（系统语义色只用于系统级语义，不要拿 `Color(uiColor: .systemGreen)` 等做新的品牌/表面色）。原始值只允许在 checker 白名单的 token/主题文件内（`Polaris/Customizations/Design/**`、`Polaris/Core/Design/**`、`Polaris/Core/Theme.swift`、`Polaris/Core/Personalization/VehicleTheme.swift`、`Polaris/Branding/**`、`PolarisWidget/AppleProWidgetStyle.swift`、`Polaris/Core/AppearanceStore.swift`、`Polaris/Features/Map/MapAppearance.swift`、`Polaris/Features/Ride/ReplayMap.swift`；详见 `tools/ui_audit/README.md`）。 | `static: raw-color-literal` (P2) + `manual` | P2 |
| **IMP-THEME-02** | 深色模式是一等公民：自定义颜色必须有 light/dark 双值（`AppleProColors.adaptive`）或使用系统语义色；新增颜色不得只定义浅色。 | `manual` 双外观 + `static: raw-color-literal` 辅助 | P1 |
| **IMP-THEME-03** | 按语义角色使用 token，不按色相：`canvas` / `surface` / `elevated` / `label`（DESIGN: `ink`）/ `secondary` / `line` / `action`（`accent`）/ `onAction`（`on-accent`）/ `selectionFill` / `selectionInk` / `charge` / `warning` / `danger`；`action` 只用于可交互元素；新 UI 状态色用 `charge` / `warning` / `danger`（`Theme.green` / `orange` / `red` 等只是遗留状态色）。 | `manual` review | P2 |
| **IMP-THEME-04** | 圆角、间距、字号必须来自 `DESIGN.md` frontmatter 的 token 尺度（如 card 20 / control 13 / hero 24 / sheet 28；page 16、card-gap 10、section 24、tab-clearance 118；见 `DESIGN.md` 的 rounded / spacing / typography）；不得发明新值；确需新值先更新 `DESIGN.md` 与 token 源。 | `manual`（对照 `DESIGN.md` / `BentoTokens`） | P2 |
| **IMP-THEME-05** | 任何 token（颜色/字号/圆角/间距/组件）变更必须在同一变更中同步 `DESIGN.md`；数值事实源仍是 `AppleProPalette.swift`，二者不得矛盾。 | `manual` PR 检查 | P2 |
| **IMP-THEME-06** | 不得为「统一 token」而修改授权仪表主题美术、主题缩略图或 renderer 输出；它们不属于 Polaris token 体系。 | `manual` | P1（范围红线） |
| **IMP-THEME-07** | 不得引入与 Apple Pro / Aurora Blue 冲突的调色板或旧 "Color Bento" 配色；`BentoTokens` / `BentoPhoneTheme` 只是兼容别名，不得据其名恢复旧色；`BentoAccent.rawValue` 仍是旧色，勿直接使用。 | `manual` | P2 |
| **IMP-THEME-08** | 材质只用于导航栏 / Sheet 等 chrome（系统 material / `.bar`）；内容卡片用 `AppleProCardSurface`（`appleProCardSurface()`）实色表面；禁止手写玻璃拟态。 | `manual` | P2 |

### 5.3 Visual craft（IMP-VISUAL）

| ID | 规范（必须 / 禁止） | 验证 | 默认严重度 |
|---|---|---|---|
| **IMP-VISUAL-01** | 字号/字重形成清晰层级（页标题 > 区块 > 正文 > 脚注）；正文用 `.body`（17pt）；功能文本不得 <11pt；不用超大标题压过内容。 | `static: tiny-text` (P2) + `manual` | P2（<11pt 功能文本可升 P1） |
| **IMP-VISUAL-02** | 间距有节奏：相关元素紧、区块之间松；标题上方留白大于下方；遵循 8pt 网格（4pt 细分）与 16/10 尺度；无 cramped padding、无文本贴边。 | `manual` | P2 |
| **IMP-VISUAL-03** | 可读性：正文行高 ≥1.3×，行宽合理；不对正文用负字距、宽字距、全大写长文或两端对齐；长中文允许换行；数字读数用 `.monospacedDigit()`。 | `manual` | P2 |
| **IMP-VISUAL-04** | 颜色角色正确：secondary 文本在彩色表面上从该色相取色，不直接用灰；交互元素统一用 `action` 着色；装饰不使用交互色。 | `manual` | P2 |
| **IMP-VISUAL-05** | **禁止嵌套卡片**：一层内容只允许一层卡片容器；卡片内用间距、分隔线、区块标题组织。 | `manual` | P2 |
| **IMP-VISUAL-06** | **禁止渐变文字**：文本必须实色；层级只用字号/字重，不用渐变、发光或阴影。 | `static: gradient-text` (P2) + `manual` | P2 |
| **IMP-VISUAL-07** | **禁止发光阴影**：不用彩色发光阴影、零偏移光晕、装饰性径向渐变/聚光；卡片用 `AppleProCardSurface` 的实色 + 0.5pt 边线。 | `static: colored-glow-shadow` (P2) + `manual` | P2 |
| **IMP-VISUAL-08** | **禁止脉冲装饰**：`repeatForever` 只允许用于真实持续变化的状态（如充电），且必须有 Reduce Motion 替代；禁止脉冲点、闪烁光标、跑马灯。 | `static: repeat-forever` (P2) + `manual` | P2 |
| **IMP-VISUAL-09** | 图标用 SF Symbols，风格/字重/尺度一致，与文本基线对齐；禁止 emoji 当图标、禁止混用第三方图标集。 | `static: emoji-as-icon` (P2, advisory) + `manual` | P2 |
| **IMP-VISUAL-10** | 每屏一个主焦点、一个主操作；每组选项 ≤4；次级操作不抢主操作；不让用户记住上一屏的信息。 | `manual`（cognitive load checklist） | P2 |
| **IMP-VISUAL-11** | 内容可见：不得被遮罩、透明度、叠加层永久遮住；图片缺失不得留下破图/空占位；图片裁切不伤主体。 | `manual` | P2 |

### 5.4 Platform conformance（IMP-PLAT）

| ID | 规范（必须 / 禁止） | 验证 | 默认严重度 |
|---|---|---|---|
| **IMP-PLAT-01** | 使用系统导航：`NavigationStack` 负责层级、底部 `TabView` 负责 4 个顶层分区（车辆 / 设备 / 仪表 / 我的，图标+文字都可见）、`sheet` / `fullScreenCover` 负责模态。禁止自建全局导航；不得新增第五个 tab。 | `manual` | P1 |
| **IMP-PLAT-02** | 边缘滑动返回必须可用：不得禁用或覆盖左缘手势，不得用自绘返回替换系统返回。 | `manual`（模拟器/真机手势） | P1 |
| **IMP-PLAT-03** | 尊重安全区：内容不进入刘海/灵动岛/Home 指示条/圆角；底部操作栏用 `safeAreaInset(edge: .bottom)`；滚动内容在横竖屏都正确 inset。 | `manual` + 截图 | P1 |
| **IMP-PLAT-04** | 优先系统控件：`Toggle`、`Picker`、`Stepper`、`DatePicker`、`confirmationDialog`/`alert`、`contextMenu`、`swipeActions`、`List`；禁止手写开关/分段器/选择器。 | `manual` | P1 |
| **IMP-PLAT-05** | 字体与图标原生：正文与控件用 SF Pro（系统文本样式），图标用 SF Symbols；不引入 web 字体/图标库；品牌字体仅用于 display。 | `manual` + `static: emoji-as-icon` | P2 |
| **IMP-PLAT-06** | 模态语义正确：`sheet` 用于可取消的聚焦子任务，`fullScreenCover` 用于沉浸流程；提供清晰「取消/完成」；除数据丢失保护外支持下滑关闭。 | `manual` | P2 |
| **IMP-PLAT-07** | 设置型内容用 grouped/inset list 或 `AppleProSettingsGroup` + `AppleCard`；不要用自造卡片堆替代系统设置形态。 | `manual` | P2 |
| **IMP-PLAT-08** | 不使用 web 式悬停交互或 hover-only affordance；按下反馈用系统按钮样式或 `PressableStyle`。 | `manual` | P3 |
| **IMP-PLAT-09** | 顶层页面使用大标题（系统 large title 或既定 `LargeTitle`），滚动后收为 inline；详情页 inline；不重复标题。 | `manual` | P3 |
| **IMP-PLAT-10** | 保持 owner 已确认的 shell 与路由：四个 tab、13 张参考图的结构、既有 sheet 入口；不得未经 owner 批准发明/重排布局。 | `manual` + owner 对照 | P1 |

### 5.5 Motion（IMP-MOTION）

| ID | 规范（必须 / 禁止） | 验证 | 默认严重度 |
|---|---|---|---|
| **IMP-MOTION-01** | 使用系统过渡：push 滑动、sheet 升起、dismiss 反向；自定义 transition 不得与导航模型冲突。 | `manual` | P2 |
| **IMP-MOTION-02** | 动效服务状态变化（反馈、进度、层级），不装饰；一屏至多一个「作者时刻」，不堆无意义淡入/重复动画。 | `manual` | P2 |
| **IMP-MOTION-03** | 禁止装饰性循环：`repeatForever` 只允许用于真实持续变化的状态，并须有 Reduce Motion 替代；禁止脉冲点、闪烁光标、跑马灯。 | `static: repeat-forever` (P2) + `manual` | P2 |
| **IMP-MOTION-04** | 使用 `Motion.*` 曲线（`spring` 0.45/0.78、`softSpring` 0.62/0.86、`quick` 0.2）；不使用 bounce/elastic；动画不阻塞任务、不延迟首个可操作帧。 | `manual` | P3 |
| **IMP-MOTION-05** | 动画可被打断，在 `onDisappear` / scene inactive 时停止；循环动画后台不空转。 | `manual` | P2 |

### 5.6 States & copy（IMP-STATE）

| ID | 规范（必须 / 禁止） | 验证 | 默认严重度 |
|---|---|---|---|
| **IMP-STATE-01** | 每个数据/异步界面必须覆盖适用状态：loading、empty、error、disabled、offline、permission-denied；不得只有 happy path。 | `manual`（状态矩阵） | P1（导致无路可走）/ P2 |
| **IMP-STATE-02** | 未实现/不可用功能必须明确不可用（禁用 + 说明），不得伪装成可工作开关或假装成功。 | `manual` | P1 |
| **IMP-STATE-03** | 控件文案命名动作：按钮用「动词 + 对象」（如「重新扫描」「保存主题」），导航用目标名词；不用模糊「确定/提交」；破坏性操作写明对象。 | `manual` | P2 |
| **IMP-STATE-04** | 错误文案说明「问题 + 恢复方式」并用用户语言（不暴露错误码），就近显示，不清空已输入内容。 | `manual` | P2 |
| **IMP-STATE-05** | 反馈及时：异步操作有加载/进度，成功有确认，失败不静默，禁用态有原因。 | `manual` | P2 |
| **IMP-STATE-06** | 文案真实克制：不编造事实或未验证的声称；不用营销 buzzword、格言腔、em-dash 堆叠或 "theater" 式措辞；保留 owner 确认的术语与事实。 | `manual` | P3 |
| **IMP-STATE-07** | 破坏性/不可逆操作需 `confirmationDialog`/`alert` 确认并可取消；错误后保留用户输入。 | `manual` | P1/P2 |
| **IMP-STATE-08** | 同一容器内不重复同一文案 ≥3 次；空状态给出下一步行动，而不只是「暂无数据」。 | `manual` | P3 |

### 5.7 Adaptivity（IMP-ADAPT）

| ID | 规范（必须 / 禁止） | 验证 | 默认严重度 |
|---|---|---|---|
| **IMP-ADAPT-01** | 支持竖屏 + 横屏（`Info.plist` 允许 portrait / landscapeLeft / landscapeRight）；不得无故锁方向；横屏不裁切不重叠。 | `manual` + 截图 | P1 |
| **IMP-ADAPT-02** | Dynamic Type 放大到最大无障碍字号仍可用：避免固定高度/宽度卡死文本；用换行、`ViewThatFits`、可滚动容器；关键信息不被截断。 | `manual` 最大字号 + `static: fixed-font-size` | P1 |
| **IMP-ADAPT-03** | 键盘适配：输入不被键盘遮挡（系统自动或 `KeyboardAvoidanceLock`）；可滚动到焦点；有收起键盘的方式。 | `manual` | P1 |
| **IMP-ADAPT-04** | 页面左右留白 ≥16pt（`BentoTokens.pageInset` / `AppleProPageLayout`），正文不贴屏幕边缘；横向滚动卡片不贴容器边缘。 | `manual` | P2 |
| **IMP-ADAPT-05** | 适配最窄 iPhone（SE 375pt 宽）与长中文：可换行或合理截断；`.lineLimit(1)` 仅用于可省略的次要信息或数字读数（配 `minimumScaleFactor`），关键文本禁止单行截断。 | `static: line-limit-one` (P3, advisory) + `manual` | P3（关键文本截断 P2） |
| **IMP-ADAPT-06** | 不硬编码屏幕尺寸/安全区（如 `UIScreen.main.bounds`）；用 safe area、`GeometryReader` 或 container-relative 尺寸。 | `manual` | P2 |

### 5.8 Anti-slop（IMP-SLOP）

| ID | 规范（必须 / 禁止） | 验证 | 默认严重度 |
|---|---|---|---|
| **IMP-SLOP-01** | 禁止 kicker / eyebrow 小标签、编号章节标签（01 / 02 / 03）、斜体衬线大标题、超大 H1、极端负字距。 | `manual` | P3 |
| **IMP-SLOP-02** | 禁止「图标瓦片堆在标题上」的模板、同尺寸 icon+标题+正文卡片网格、首屏 hero-metric 模板。 | `manual` | P2 |
| **IMP-SLOP-03** | 禁止 AI 调色板（紫色渐变、暗底青色）与奶油/米色默认底；Polaris 只用 Apple Pro / Aurora Blue token。 | `manual` | P2 |
| **IMP-SLOP-04** | 禁止营销 buzzword、格言腔（"X. No Y."）、em-dash 过载、"theater" 措辞。 | `manual` | P3 |
| **IMP-SLOP-05** | 禁止硬偏移阴影、细边线+大模糊阴影的卡片签名、装饰性玻璃拟态。 | `manual` | P3 |
| **IMP-SLOP-06** | 禁止单调间距、拥挤 padding、过紧行高（<1.3×）、<11pt 功能文本、全大写长文。 | `manual` + `static: tiny-text` | P2 |
| **IMP-SLOP-07** | 禁止假功能：未实现的开关/按钮不得可点并假装成功；不得用占位内容冒充真实数据或渲染。 | `manual` | P1 |
| **IMP-SLOP-08** | 禁止装饰性渐变、径向光晕/聚光、重复条纹、网格线背景。 | `manual` | P2 |
| **IMP-SLOP-09** | 禁止圆角卡片上的单侧色条（side-tab）与厚描边；用完整边线、背景 tint 或前置图标/标签。 | `manual` | P2 |
| **IMP-SLOP-10** | 禁止形状拼贴式插画、装饰性 sparkline、几何遮罩假造轮廓。 | `manual` | P3 |
| **IMP-SLOP-11** | 禁止装饰性动效（marquee、闪烁光标、无数据含义的循环动画）。 | `manual` | P3 |

---

## 6. Impeccable web detector 63 条 → SwiftUI 映射

**处置图例**：**映射** = 有直接 SwiftUI/Polaris 对应（通常为 manual 或 static）；**改写** = web 检测机制不存在，但质量意图保留，改为原生人工检查；**N/A** = iOS/SwiftUI 无对应机制，明确记录而非静默丢弃。

**统计**：映射 46 · 改写 6 · N/A 11（共 63）。

| # | Impeccable 规则 ID | 处置 | SwiftUI / Polaris 对应 |
|---|---|---|---|
| 1 | `side-tab` | 映射 | IMP-SLOP-09（圆角卡片单侧色条） |
| 2 | `border-accent-on-rounded` | 映射 | IMP-SLOP-09 |
| 3 | `overused-font` | N/A | iOS 固定 SF Pro，无 web 字体选择（另见 IMP-PLAT-05） |
| 4 | `flat-type-hierarchy` | 映射 | IMP-VISUAL-01 |
| 5 | `gradient-text` | 映射 | `static: gradient-text` → IMP-VISUAL-06 |
| 6 | `ai-color-palette` | 映射 | IMP-SLOP-03（调色板由 owner 固定） |
| 7 | `cream-palette` | N/A | 调色板由 owner 固定，无自由底色选择 |
| 8 | `nested-cards` | 映射 | IMP-VISUAL-05 |
| 9 | `monotonous-spacing` | 映射 | IMP-VISUAL-02 / IMP-SLOP-06 |
| 10 | `bounce-easing` | 映射 | IMP-MOTION-04 |
| 11 | `pulsing-dot` | 映射 | `static: repeat-forever` → IMP-VISUAL-08 |
| 12 | `blinking-cursor` | 改写 | 无闪烁光标；同类装饰循环禁用（IMP-VISUAL-08） |
| 13 | `shape-assembled-illustration` | 改写 | 人工看自绘 `Shape` 插画不是原始几何拼贴（IMP-SLOP-10） |
| 14 | `organic-clip-path` | N/A | 无 CSS `clip-path`；SwiftUI mask 滥用按 IMP-VISUAL-11 审 |
| 15 | `buried-raster` | 改写 | 图片被遮罩/近透明 → IMP-VISUAL-11 |
| 16 | `hard-offset-shadow` | 映射 | IMP-SLOP-05 |
| 17 | `dark-glow` | 映射 | `static: colored-glow-shadow` → IMP-VISUAL-07 |
| 18 | `radial-halo` | 映射 | IMP-SLOP-08（装饰性渐变） |
| 19 | `radial-spotlight-glow` | 映射 | IMP-SLOP-08 |
| 20 | `marquee` | 改写 | 无跑马灯；自动滚动内容同样禁止（IMP-SLOP-11） |
| 21 | `icon-tile-stack` | 映射 | IMP-SLOP-02 |
| 22 | `italic-serif-display` | N/A | 系统无衬线字体，无衬线 display 选择 |
| 23 | `hero-eyebrow-chip` | 映射 | IMP-SLOP-01 |
| 24 | `kicker-above-heading` | 映射 | IMP-SLOP-01 |
| 25 | `numbered-section-labels` | 映射 | IMP-SLOP-01 |
| 26 | `em-dash-overuse` | 映射 | IMP-STATE-06 |
| 27 | `marketing-buzzword` | 映射 | IMP-STATE-06 |
| 28 | `aphoristic-cadence` | 映射 | IMP-STATE-06 |
| 29 | `oversized-h1` | 映射 | IMP-VISUAL-01 / IMP-SLOP-01 |
| 30 | `extreme-negative-tracking` | 映射 | IMP-VISUAL-03 |
| 31 | `broken-image` | 改写 | 缺图/空 `Image` → IMP-VISUAL-11 |
| 32 | `script-error` | N/A | 无 JS 运行时；崩溃由构建/测试覆盖 |
| 33 | `content-hidden-at-rest` | 改写 | `opacity(0)` 未触发 → IMP-VISUAL-11 |
| 34 | `edge-flush-cards` | 映射 | IMP-ADAPT-04 |
| 35 | `text-occlusion` | 映射 | IMP-VISUAL-11 |
| 36 | `first-viewport-column-overflow` | N/A | 无多列首屏；近义见 IMP-ADAPT-02 |
| 37 | `hover-layout-shift` | N/A | iOS 无 hover |
| 38 | `gray-on-color` | 映射 | IMP-VISUAL-04 / IMP-A11Y-06 |
| 39 | `low-contrast` | 映射 | IMP-A11Y-06 |
| 40 | `line-length` | 映射 | IMP-VISUAL-03 |
| 41 | `cramped-padding` | 映射 | IMP-VISUAL-02 |
| 42 | `body-text-viewport-edge` | 映射 | IMP-ADAPT-04 |
| 43 | `tight-leading` | 映射 | IMP-VISUAL-03 |
| 44 | `skipped-heading` | 映射 | IMP-A11Y-08 |
| 45 | `heading-rhythm` | 映射 | IMP-VISUAL-02 |
| 46 | `justified-text` | N/A | SwiftUI `Text` 默认自然对齐，无 justify 选项 |
| 47 | `straggler` | N/A | 无 `text-wrap: pretty`；可选人工看孤字 |
| 48 | `unbalanced-heading` | N/A | 无 `text-wrap: balance` |
| 49 | `tiny-text` | 映射 | `static: tiny-text` → IMP-VISUAL-01 |
| 50 | `undersized-ui-text` | 映射 | `static: tiny-text` → IMP-VISUAL-01 |
| 51 | `all-caps-body` | 映射 | IMP-VISUAL-03 / IMP-SLOP-06 |
| 52 | `wide-tracking` | 映射 | IMP-VISUAL-03 |
| 53 | `text-overflow` | 映射 | IMP-ADAPT-05 |
| 54 | `repeated-container-text` | 映射 | IMP-STATE-08 |
| 55 | `clipped-overflow-container` | N/A | 无绝对定位子元素；SwiftUI overlay/popover 不受 clip |
| 56 | `design-system-font` | 映射 | IMP-THEME-04 |
| 57 | `design-system-color` | 映射 | `static: raw-color-literal` → IMP-THEME-01 |
| 58 | `design-system-radius` | 映射 | IMP-THEME-04 |
| 59 | `design-system-font-size` | 映射 | `static: fixed-font-size` → IMP-A11Y-03 / IMP-THEME-04 |
| 60 | `gpt-thin-border-wide-shadow` | 映射 | IMP-SLOP-05 |
| 61 | `repeating-stripes-gradient` | 映射 | IMP-SLOP-08 |
| 62 | `codex-grid-background` | 映射 | IMP-SLOP-08 |
| 63 | `theater-slop-phrase` | 映射 | IMP-STATE-06 |

---

## 7. 豁免（Waiver policy）

**标准语法**（放在被豁免行紧邻的上一行；`<rule>` 必须是 checker 规则 ID）：

```swift
// impeccable-disable-next-line raw-color-literal: 二维码必须纯黑/白以保证扫码器识别
let qrInk = Color.black
```

- `<reason>` **必填**且必须具体：说明「为什么不能用 token/替代方案 + 为什么安全」。checker 只强制 reason 存在且非空（缺失时 `waiver-without-reason` P2，且不抑制 finding）；`legacy`、`temporary`、`design`、`旧代码` 等空泛理由会被 review 拒绝，不能靠它过关。
- 规则 ID 必须存在（未知规则报 `waiver-unknown-rule` P2）。checker 允许用 `,` 列多条、也支持同行的 `// impeccable-disable <rule>: <reason>`，但 Polaris 政策要求**一条 waiver 只豁免一条规则**、优先 `disable-next-line`，多条时分两行书写。
- checker 接受 `*` 通配，但 **Polaris 政策不允许通配豁免**（owner 书面批准除外）；一个 waiver 只对应一条规则。
- 只豁免下一行；禁止整文件/整段豁免。豁免行应尽量靠近原代码，不隔空行。
- 用 `--report-unused-ignores` 查「未命中任何 finding」的死豁免；死豁免必须删除（PR 中附输出）。
- **baseline ≠ waiver**：`tools/ui_audit/baseline.json` 只冻结既有债务（按 `(rule, file)` 计数的 ratchet），不是新代码的许可证；不得复制既有违规模式。
- **禁止为了让 PR 变绿而更新 baseline**（`--update-baseline`）。baseline 更新只能发生在独立的「接受既有债务」变更中，由 owner / lead 批准并说明；**任何情况下不得删减或调低 baseline 来掩盖新违规**（never weaken the baseline to hide new violations）。
- **P0 不可豁免**；P1 豁免需 owner 明确同意并在 PR 记录。所有 waiver 在 PR 描述中列出（规则、文件、理由、替代方案、后续计划）。

---

## 8. 强制工作流（任何 UI 新增 / 调整）

> 适用：新屏幕、新组件、布局 / 文案 / 动效 / token 的任何可见改动，含 Widget、Live Activity、Sheet。

1. **读**：`PRODUCT.md` → `DESIGN.md` → 本规则书 → `AGENTS.md` 的 UI quality gate 与 owner 最新指令；涉及 token 时读 `AppleProPalette.swift` / `AppleProColors.swift` / `AppleProSurfaces.swift`；涉及审计口径时读 `docs/ui/audit/AUDIT_BRIEF.md`。
2. **定界**：确认改动属于 first-party phone UI（第 3 节）；排除授权 artwork / renderer / 第三方 / 非 UI 逻辑；不得发明布局或改路由。
3. **复用**：先找现有 token 与共享组件（`AppleProColors`、`Theme`、`BentoTokens`、`AppleCard`、`appleProCardSurface()`、`SectionHeader`、`PrimaryButton`、`SheetShell`、`AppleProHeaderButton`、`AppleProSectionLabel`、`AppleProSettingsGroup` 等）；不得新造平行 token。
4. **改**：小步修改；新代码不得新增违规；状态/文案按第 5 节；新 token 同时更新 `DESIGN.md`（数值源 `AppleProPalette.swift`）。
5. **静态门禁（必须，在仓库根目录运行）**：

   ```bash
   python3 tools/ui_audit/impeccable_ui_check.py --baseline tools/ui_audit/baseline.json
   ```

   必须 **exit 0**（0 = 无新增 finding；2 = 有 finding，回去修；1 = 工具/输入错误）。PR 贴命令与输出/退出码。辅助选项：`--json`、`--list-rules`、`--changed --base <ref>`、`--strict`（忽略 baseline）、`--report-unused-ignores`。**不要用 `--update-baseline` 让自己变绿。**
6. **人工门禁**：按第 5 节 8 组规则 + 5 维评分自查；新增/改动屏幕不得新增 P0/P1；记录 P2/P3 与未验证项。
7. **渲染证据**（有可运行 build 时必需）：Simulator 截三组图——默认外观、深色（`xcrun simctl ui booted appearance dark`）、大号 Dynamic Type；覆盖竖屏 + 横屏（如该屏支持）。截图必须来自 Simulator，不能是浏览器。没有可运行 build 时写 **「未验证：无可运行 build」**，不得声称通过。
8. **PR 证据**：checker 命令 + 退出码/摘要；人工 checklist（含五维分数与 P0/P1=0）；截图路径 / 设备 / 外观 / 字号；waiver 清单与理由；token 变更时 `DESIGN.md` 同步说明。
9. **完成**：任何 P0/P1 未清零的屏幕只能称「no regression / 未合规」，不能称「compliant」。

**PR 描述最小模板**

```text
Impeccable: python3 tools/ui_audit/impeccable_ui_check.py --baseline tools/ui_audit/baseline.json → exit 0
Manual 5-dim: A11y _ / Perf _ / Appearance _ / Platform _ / Adaptivity _ ; new P0=0, P1=0
Evidence: default / dark / large Dynamic Type screenshots: <paths> (device, iOS, orientation)
Waivers: none | <rule>: <reason> (file:line)
Unverified: ...
```

---

## 9. 检查清单（Quick checklists）

### 9.1 Before editing UI（动手前）

- [ ] 已读 `PRODUCT.md`、`DESIGN.md`、本规则书；已看 `AGENTS.md` UI gate 与 owner 最新指令。
- [ ] 明确改动范围（screen / sheet / widget），确认不触碰授权 artwork、renderer、第三方代码。
- [ ] 找到可复用的 token 与共享组件；列出将使用的颜色 / 圆角 / 间距 / 文字样式。
- [ ] 确认该屏的 loading / empty / error / disabled / offline 状态。
- [ ] 若新增或修改 token：计划同 PR 更新 `DESIGN.md`（数值源 `AppleProPalette.swift`）。
- [ ] 若新增交互：用原生控件与 `Button`（不是裸 `onTapGesture`）；计划 VoiceOver 标签与 44pt 热区。
- [ ] 记住：既有 baseline 债务不是新代码的借口；不得以 `--update-baseline` 或 waiver 掩盖新违规。

### 9.2 Before claiming UI done（宣布完成前）

- [ ] `python3 tools/ui_audit/impeccable_ui_check.py --baseline tools/ui_audit/baseline.json` → **exit 0**；baseline 未改。
- [ ] 人工 5 维：无新增 P0/P1；P2/P3 已记录；未验证项已声明。
- [ ] **A11Y**：VoiceOver 标签/值/状态；44×44 热区；Dynamic Type 最大字号；Reduce Motion；浅/深对比度；不靠颜色。
- [ ] **Theming**：无原始色值；深浅双值；语义 token；未改 artwork；材质仅用于 chrome。
- [ ] **Visual / Anti-slop**：无嵌套卡片、渐变文字、发光阴影、循环装饰、emoji 图标；层级与间距正确。
- [ ] **Platform**：系统导航/控件；边缘返回；安全区；sheet 语义；SF Symbols；不发明布局。
- [ ] **State / copy**：loading / empty / error / disabled 覆盖；按钮命名动作；错误给恢复；破坏性确认；不假工作。
- [ ] **Adaptivity**：竖/横屏；SE 宽度；键盘；大字号；长中文；无硬编码屏幕尺寸。
- [ ] **证据**：checker 输出；人工 checklist；可运行 build 时 default + dark + large Dynamic Type 截图。
- [ ] Waiver 有具体理由并写入 PR；无 P0 waiver；`DESIGN.md` 已同步（如 token 变更）。

---

## 10. 已知基线债务（摘要）

- 审计报告：`docs/ui/IMPECCABLE_AUDIT_2026-12-17.md`；区域审计：`docs/ui/audit/*.md`；静态基线：`tools/ui_audit/baseline.json`。
- 2026-12-17 首次静态基线：**1,337 条 / 66 个文件**（P1 954 / P2 265 / P3 118；扫描 265 个 Swift 文件）。按规则：`fixed-font-size` 894、`raw-color-literal` 130、`line-limit-one` 118、`tiny-text` 100、`animation-without-reduce-motion` 36、`icon-button-unlabeled` 24、`colored-glow-shadow` 17、`repeat-forever` 12、`on-tap-gesture` 5、`emoji-as-icon` 1。
- **2026-12-17 P1 修复后（`fix/impeccable-p1`）**：30/30 P1 已修；静态基线 **320 条 / 46 个文件**（P1 **0** / P2 211 / P3 109；扫描 261 个 Swift 文件；默认排除 `project.yml` 排除的 5 个 pinned upstream 文件）。按规则：`raw-color-literal` 98、`line-limit-one` 109、`tiny-text` 84、`colored-glow-shadow` 12、`repeat-forever` 12、`on-tap-gesture` 4、`emoji-as-icon` 1。详见 `docs/ui/IMPECCABLE_P1_FIXES_2026-12-17.md`。
- 这些债务只在**不新增**的前提下被接受；修到哪算哪，**不得把基线当豁免**；`baseline.json` 只应下降。具体文件 / 行号见审计报告，本文件不复制。

---

*维护：规则改动走 owner / lead 评审的单独 PR；同时更新 `AGENTS.md` UI gate（如需）、checker 规则 ID 与 baseline。*
