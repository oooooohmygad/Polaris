---
name: Polaris
description: Apple-native, Aurora Blue phone chrome around licensed electric-vehicle instrument themes.
colors:
  light:
    canvas: "#EBF2F8"
    surface: "#F9FCFF"
    elevated: "#E2EDF7"
    ink: "#0C1D30"
    secondary: "#455E78"
    line: "#C6D8E8"
    accent: "#0B61B8"
    on-accent: "#FFFFFF"
    selection-fill: "#D6EBFF"
    selection-ink: "#094C93"
    charge: "#107549"
    warning: "#98500D"
    danger: "#B92D36"
    tint-lavender: "#DCE0F4"
    tint-amber: "#F2E2C4"
    tint-sage: "#D4ECE8"
    tint-pink: "#ECDCE6"
    tint-sky: "#CFE8FA"
  dark:
    canvas: "#060D18"
    surface: "#0F1A2B"
    elevated: "#17263D"
    ink: "#F1F6FC"
    secondary: "#9EB6D2"
    line: "#263852"
    accent: "#5CC8FF"
    on-accent: "#061524"
    selection-fill: "#153554"
    selection-ink: "#B8E6FF"
    charge: "#52DDA8"
    warning: "#F5C078"
    danger: "#FF9299"
    tint-lavender: "#AEBAEA"
    tint-amber: "#DDBB89"
    tint-sage: "#86C2BA"
    tint-pink: "#C8A3BA"
    tint-sky: "#8ECAF2"
typography:
  large-title:
    fontFamily: "SF Pro"
    fontSize: "34px"
    fontWeight: 700
  title2:
    fontFamily: "SF Pro"
    fontSize: "22px"
    fontWeight: 600
  title3:
    fontFamily: "SF Pro"
    fontSize: "20px"
    fontWeight: 600
  headline:
    fontFamily: "SF Pro"
    fontSize: "17px"
    fontWeight: 600
  body:
    fontFamily: "SF Pro"
    fontSize: "17px"
    fontWeight: 400
  callout:
    fontFamily: "SF Pro"
    fontSize: "16px"
    fontWeight: 400
  footnote:
    fontFamily: "SF Pro"
    fontSize: "13px"
    fontWeight: 400
  caption:
    fontFamily: "SF Pro"
    fontSize: "12px"
    fontWeight: 400
  caption2:
    fontFamily: "SF Pro"
    fontSize: "11px"
    fontWeight: 400
  legacy-fixed-11:
    fontFamily: "SF Pro"
    fontSize: "11px"
  legacy-fixed-12:
    fontFamily: "SF Pro"
    fontSize: "12px"
  legacy-fixed-13:
    fontFamily: "SF Pro"
    fontSize: "13px"
  legacy-fixed-14:
    fontFamily: "SF Pro"
    fontSize: "14px"
  legacy-fixed-15:
    fontFamily: "SF Pro"
    fontSize: "15px"
  legacy-fixed-16:
    fontFamily: "SF Pro"
    fontSize: "16px"
  legacy-fixed-17:
    fontFamily: "SF Pro"
    fontSize: "17px"
  legacy-fixed-18:
    fontFamily: "SF Pro"
    fontSize: "18px"
  legacy-fixed-19:
    fontFamily: "SF Pro"
    fontSize: "19px"
  legacy-fixed-20:
    fontFamily: "SF Pro"
    fontSize: "20px"
rounded:
  small: "8px"
  tile: "11px"
  badge: "12px"
  control: "13px"
  card: "20px"
  hero: "24px"
  sheet: "28px"
  pill: "999px"
spacing:
  xxs: "4px"
  xs: "8px"
  card-gap: "10px"
  sm: "12px"
  page: "16px"
  section: "24px"
  tab-clearance: "118px"
components:
  button-primary:
    backgroundColor: "{colors.light.accent}"
    textColor: "{colors.light.on-accent}"
    typography: "{typography.headline}"
    rounded: "{rounded.control}"
    height: "50px"
  button-header:
    backgroundColor: "{colors.light.surface}"
    textColor: "{colors.light.accent}"
    rounded: "{rounded.pill}"
    size: "44px"
  card:
    backgroundColor: "{colors.light.surface}"
    textColor: "{colors.light.ink}"
    rounded: "{rounded.card}"
    padding: "16px"
  card-hero:
    backgroundColor: "{colors.light.surface}"
    rounded: "{rounded.hero}"
  card-settings:
    backgroundColor: "{colors.light.surface}"
    rounded: "{rounded.card}"
    padding: "0 16px"
  section-label:
    textColor: "{colors.light.ink}"
    typography: "{typography.title3}"
  settings-row:
    textColor: "{colors.light.ink}"
    typography: "{typography.body}"
    height: "52px"
  selection-chip:
    backgroundColor: "{colors.light.selection-fill}"
    textColor: "{colors.light.selection-ink}"
    rounded: "{rounded.pill}"
    height: "44px"
    padding: "0 12px"
  sheet:
    backgroundColor: "{colors.light.canvas}"
    rounded: "{rounded.sheet}"
  tab-bar:
    rounded: "{rounded.pill}"
    height: "48px"
    padding: "6px"
---

# Design System: Polaris

> 适用范围：第一方 iPhone 手机 UI、Widget、Live Activity 与共享组件（颜色与 widget 共用）；不含授权仪表主题画面与 renderer。当前设计方向：**Apple Pro / Aurora Blue**（owner 批准，见 `PolarisIntegration/APPLE_PRO_DESIGN.md`）。上面 frontmatter 的 token 是规范值，正文解释用法；数值唯一来源是 `Polaris/Customizations/Design/AppleProPalette.swift`（sRGB，`UInt32`），`AppleProColors.swift` 负责自适应映射。组件 token 的 `backgroundColor` / `textColor` 引用浅色值；每个 `colors.light.*` 都有同名 `colors.dark.*` 对应，运行期由 `AppleProColors` 按 `colorScheme` 解析。frontmatter 里 `px` 的数值与 SwiftUI 的 `pt` 是 1:1。

> **Domain colors (`Polaris/Core/Design/DomainColor.swift`).** 骑行速度图、仪表叠画、3D 舞台、
> 地图覆盖与灯具预设等**领域色**集中在该文件，命名沿用原 hex 值以便迁移审阅；它们不是 app chrome
> token，app chrome 仍只用 `AppleProColors` / `AppleProPalette`。详见 `docs/ui/IMPECCABLE_P2_FIXES_2026-12-17.md`。

## Overview

**Creative North Star: "Aurora Instrument"（极光仪表）**

Polaris 的手机界面是一块被极光点亮的仪表：Apple 原生的骨架、SF Symbols 与系统文字负责层级和操作感，Aurora Blue 只在需要行动、需要读数的地方发亮。白天是冷调雾蓝画布上的近白卡片，夜里退进深海蓝；内容始终是主角。它应当像一块校准良好的仪表——安静、精确、可预期，而不是靠渐变、光晕或层层叠叠的卡片证明自己的存在。

这个方向来自 owner 批准的 Apple Pro 迁移：Apple-native layout + SF Symbols，浅色 titanium sage、深色 graphite / ice blue。它**取代了旧的 Color Bento 色板**——`AGENTS.md` 里 `#E8E8E6 / #A79CF4 / …` 的段落是历史记录，不再是依据。三源设计边界仍然有效：jihe-drive-ios 参考截图定义 app 壳与业务结构，NinebotDash 参考截图只定义第三 tab 的仪表 / 主题 / 仪表设置；**授权仪表主题 artwork 与 renderer 不在本设计系统范围内，任何情况下都不重绘**。

**已确认的视觉反例：** 重绘或替换授权仪表主题；嵌套卡片；渐变文字；彩色发光阴影；`repeatForever` 装饰性脉冲；emoji 当图标；未实现却看起来可用的开关；「座舱」式命名；自造通用表盘预览。另一个反例是把材质当装饰：真实内容留在实色 surface 上，玻璃只留给导航 chrome。

**Key Characteristics:**

- Apple 原生骨架：系统导航与弹层、SF Symbols、系统文本样式（Dynamic Type）。
- 单一 Aurora Blue 强调色；浅 / 深成对 token，数值唯一来源 `AppleProPalette`。
- 实色数据面：canvas → surface → elevated 三档 + 0.5 pt 描边；卡片无投影。
- 圆角节奏 13 / 20 / 24 / 28；页面边距 16 pt；最小触控 44 pt。
- 授权仪表主题不在系统内，绝不重绘。

**Known gaps (2026-12-17).** 旧视图仍有固定点值字号、字面圆角与系统语义色；逐页大字号 / 深色 / Reduce Motion 截图验收尚未完成。本文件描述现行系统与迁移方向，不是「已全部合规」的声明；完整清单见 `docs/ui/IMPECCABLE_AUDIT_2026-12-17.md`。

## Colors

冷调极光蓝的语义色板：浅色用雾蓝 canvas 托起近白 surface，深色用深海蓝 canvas 托起墨蓝 surface；`accent` 是唯一的高饱和强调色，`charge` / `warning` / `danger` 只表达状态。所有数值来自 `AppleProPalette.swift`（`*Light` / `*Dark`），由 `AppleProColors` 映射成随 `colorScheme` 自适应的 `Color`；`Theme.*` / `BentoPhoneTheme.*` 是旧视图的兼容别名，最终指向同一组值。

### Primary

- **Aurora Blue accent** (`accent`; `AppleProColors.action`, `Theme.brand`) — 浅 `#0B61B8` / 深 `#5CC8FF`。用于主按钮填充、可交互强调与图标 tint；不用于装饰。
- **On-accent** (`on-accent`; `AppleProColors.onAction`) — 浅 `#FFFFFF` / 深 `#061524`。accent 填充上的规范文字色，直接用于 `AppleProColors.onAction` 的调用点。

### Neutral

- **Canvas** — 浅 `#EBF2F8` / 深 `#060D18` — 页面与弹层背景（`AppleProColors.canvas`, `Theme.groupedBackground`）。
- **Surface** — 浅 `#F9FCFF` / 深 `#0F1A2B` — 卡片、设置组、sheet 头部与导航 chrome 的实色底（`AppleProColors.surface`）。
- **Elevated** — 浅 `#E2EDF7` / 深 `#17263D` — 次级填充：指标 chip、图标徽章、非填充按钮（`AppleProColors.elevated`, `Theme.surfaceAlt`）。
- **Ink** — 浅 `#0C1D30` / 深 `#F1F6FC` — 主文本（`AppleProColors.label`, `Theme.label`）。
- **Secondary** — 浅 `#455E78` / 深 `#9EB6D2` — 次要文本、说明与图标（`AppleProColors.secondary`, `Theme.secondary`）。
- **Line** — 浅 `#C6D8E8` / 深 `#263852` — 0.5 pt 描边与分隔线（`AppleProColors.line`, `Theme.separator`）；只做线，不做文字色。

### Semantic & selection

- **Selection fill / selection ink** — 浅 `#D6EBFF` / `#094C93`，深 `#153554` / `#B8E6FF` — 选中态：筛选 chip 与 tab 选中透镜（`AppleProColors.selectionFill` / `.selectionInk`）。
- **Charge** — 浅 `#107549` / 深 `#52DDA8`；**Warning** — 浅 `#98500D` / 深 `#F5C078`；**Danger** — 浅 `#B92D36` / 深 `#FF9299` — 仅状态语义（`AppleProColors.charge` / `.warning` / `.danger`）。

### Tint accents

- **lavender** 浅 `#DCE0F4` / 深 `#AEBAEA`；**amber** 浅 `#F2E2C4` / 深 `#DDBB89`；**sage** 浅 `#D4ECE8` / 深 `#86C2BA`；**pink** 浅 `#ECDCE6` / 深 `#C8A3BA`；**sky** 浅 `#CFE8FA` / 深 `#8ECAF2` — 图标徽章与分类点缀的底色（`BentoAccent.fill`）。徽章文字固定用 `inkLight`（`BentoTokens.coloredInk` = `AppleProColors.chipInk`），对比度 12.92–13.75（浅色 tint）/ 7.62–9.63（深色 tint）。
- 注意：`BentoAccent` 的 `rawValue` 仍是旧 Color Bento 的十六进制，但 `fill` 已改为上面的 Apple Pro 值；不要直接使用 `rawValue`。

### Contrast

按 `AppleProPalette.contrast` 的 sRGB 相对亮度公式计算（保留两位小数）。这 18 组正是 `PolarisIntegration/Tests/AppleProPaletteTests.swift` 的 ≥ 4.5:1 断言集。

| 文本 / 背景 | 浅色 | 对比度 | 深色 | 对比度 |
|---|---|---|---|---|
| ink / canvas | `#0C1D30` on `#EBF2F8` | 15.06 | `#F1F6FC` on `#060D18` | 17.92 |
| ink / surface | `#0C1D30` on `#F9FCFF` | 16.53 | `#F1F6FC` on `#0F1A2B` | 16.07 |
| secondary / surface | `#455E78` on `#F9FCFF` | 6.53 | `#9EB6D2` on `#0F1A2B` | 8.38 |
| accent / surface | `#0B61B8` on `#F9FCFF` | 5.97 | `#5CC8FF` on `#0F1A2B` | 9.28 |
| on-accent / accent | `#FFFFFF` on `#0B61B8` | 6.15 | `#061524` on `#5CC8FF` | 9.79 |
| selection-ink / selection-fill | `#094C93` on `#D6EBFF` | 6.97 | `#B8E6FF` on `#153554` | 9.47 |
| charge / surface | `#107549` on `#F9FCFF` | 5.57 | `#52DDA8` on `#0F1A2B` | 10.20 |
| warning / surface | `#98500D` on `#F9FCFF` | 5.85 | `#F5C078` on `#0F1A2B` | 10.55 |
| danger / surface | `#B92D36` on `#F9FCFF` | 5.84 | `#FF9299` on `#0F1A2B` | 8.17 |

补充计算：ink / elevated 14.34 / 14.00；secondary / canvas 5.95 / 9.34；accent / canvas 5.44 / 10.35。`line` 只用于 0.5 pt 描边（line / surface 1.42 / 1.47），不可用作文字颜色。`Theme.green` / `orange` / `red` / `teal` / `indigo` / `yellow` 仍映射系统语义色（旧代码大量引用），新 UI 改用 `charge` / `warning` / `danger`。

`PrimaryButton` 的文字不是直接取 `on-accent`，而是 `AppleProColors.readableInk(on:scheme:)` 在白 / 黑之间选对比度更高者：浅色 accent 上取 `#FFFFFF`（6.15:1），深色 accent 上取 `#000000`（11.16:1；`on-accent` 的 `#061524` 为 9.79:1，也达标）。

### Named Rules

**The Aurora Pair Rule.** 每个语义色都同时有 light / dark 值，统一由 `AppleProColors` 的自适应映射解析；视图中不得出现裸 hex 或 `UIColor(red:)` 字面量。新颜色先加入 `AppleProPalette`，再补 `AppleProColors` 映射。

**The One Accent Rule.** `accent` 只给行动与可交互强调；`charge` / `warning` / `danger` 只给状态，不做装饰。

**The Solid Data Rule.** 真实内容与数据永远落在实色 `surface` 上；材质与玻璃只用于导航 chrome（tab bar、sheet 头部、悬浮标签）。

## Typography

**Font:** 全部 UI 文字使用 iOS 系统字体 SF Pro（SwiftUI `.system` 与系统文本样式）；仓库没有 `Font.custom`，也没有自带字体。`BentoPhoneTheme` 定义语义文本样式别名，`Theme.*` 转发；行高沿用系统文本样式的默认值，代码中不自定义。frontmatter 的字号是 iOS 默认（Large）内容尺寸下的系统值。

### Hierarchy

- **Large Title** — `Theme.largeTitle` = `.largeTitle.weight(.bold)`（34 pt, bold）：`LargeTitle` 页面主标题。
- **Title 2** — `Theme.title2` / `SheetHeader`（22 pt, semibold）：弹层标题。
- **Title 3** — `.title3.weight(.semibold)`（20 pt）：`AppleProSectionLabel` 分组标题。
- **Headline** — `Theme.headline`（17 pt, semibold）：`CardTitle`、`BentoActionRow` 行标题。
- **Body** — `.body`（17 pt, regular）：`AppleProSettingsRow` 行标题。
- **Callout** — `Theme.callout`（16 pt）：`LargeTitle` 的副标题。
- **Footnote** — `Theme.footnote`（13 pt）：副标题、行说明、section subtitle。
- **Caption** — `Theme.caption`（12 pt）：`MetricChip` 标签等；`Theme.captionStrong` = `.caption.weight(.semibold)`。
- **Caption 2** — `.caption2`（11 pt）：`BentoMainTabBar` 的 tab 标签。

### Fixed point-size ramp（遗留现状，不是新增许可）

2026-12-17 审计时点对活动源码做 grep（`Polaris/` 排除 `ThirdParty` 与 `project.yml` 排除的旧 Mirror 副本，加上 `PolarisWidget/`，共 260 个 Swift 文件）：`.font(.system(size: …))` 共 **1,068** 处，`relativeTo:` **0** 处。整数 11–20 pt 共 839 处：11 pt 148、12 pt 189、13 pt 172、14 pt 116、15 pt 112、16 pt 45、17 pt 19、18 pt 15、19 pt 5、20 pt 18；低于 11 pt 共 116 处（9–10 pt 为主），>20 pt 64 处，半档 77 处（22–54 pt 主要给大数字与仪表式读数）。

**2026-12-17 P1 修复后**：文本字号的 `.font(.system(size: …))` 已全部改为
[`Polaris/Core/Design/DynamicType.swift`](Polaris/Core/Design/DynamicType.swift) 的
`.scaledFont(size, weight:design:relativeTo:)`（`@ScaledMetric` 驱动，默认字号不变、随系统字号缩放）；
只有 `Image(systemName:)` 图标字号仍用 `.font(.system(size:))`。`relativeTo:` 仍为 0，因为缩放由
`@ScaledMetric` 提供。新文字优先用系统文本样式；必须用固定点值时用 `.scaledFont(...)`，不得回退到
裸 `.font(.system(size:))`。

frontmatter 的 `legacy-fixed-*` 只是这条历史刻度的记录，不是新代码的许可。**新文字必须用系统文本样式，
或 `.scaledFont(...)`，且不低于 11 pt。**

### Named Rules

**The System Type Rule.** 文字只用系统文本样式（`Theme.largeTitle` … `Theme.caption`）或
`.scaledFont(size, weight:design:relativeTo:)`；不新增裸固定点值。

**The Tabular Number Rule.** 数字读数用 `.monospacedDigit()`；不要用等宽字体做装饰性的「技术感」。

**The 11-Point Floor.** 功能文字不低于 11 pt；9–10 pt 的微字是遗留债务，不得扩散。

### Known gaps

- P1 修复后文本字号已走 `.scaledFont`（Dynamic Type）；尚未在模拟器 / 真机大字号下逐页验收。
- 半档（11.5、12.5、13.5 等）与 22–54 pt 的展示字号没有进入 frontmatter，只存在于代码。
- 仍有 84 处 `<11pt` 的 `tiny-text` 与 109 处 `lineLimit(1)`（P2/P3 债务，见 `tools/ui_audit/baseline.json`）。

## Layout

iPhone-only 的纵向布局（`TARGETED_DEVICE_FAMILY=1`，iOS 17+）。`Info.plist` 允许竖屏 + 左右横屏；宿主只在「仪表」tab 可见且未展示 CarPlay 时放开横屏。没有 iPad / Mac Catalyst 目标，不做多列布局。

- **页面边距** 16 pt（`Theme.page` = `BentoPhoneTheme.page` = `BentoTokens.pageInset`）；卡片内边距默认 16 pt（`AppleCard(padding: 16)`，`BentoTokens.cardInset`）。
- **纵向节奏**：分组间 16 pt（`AppleProPageLayout.sectionSpacing`），卡片间 10 pt（`cardSpacing`）；`SectionHeader` 上 24 / 下 8；`AppleProSectionLabel` 上 4、内部 4；`AppleProSettingsGroup` 行间 0。
- **底部**：页面为悬浮 tab bar 预留 118 pt（`AppleProPageLayout.bottomClearance`，见 `SettingsView`、`DeviceTabView`）。tab bar 横向 14、底部 8、内边距 6、项间距 4；单项最小高 48，图标 20 pt + `caption2` 文字。
- **触控**：最小 44×44（`Theme.tap`）；主按钮最小高 50；设置行最小高 52；`BentoActionRow` 最小高 48。
- **弹层**：`sheetChrome(detents:)` 默认 `.large`，`presentationCornerRadius(28)`，隐藏系统把手（`SheetHeader` 自绘 36×5 把手），`presentationBackground(Theme.groupedBackground)`；头部用 `safeAreaInset(edge: .top)` 固定。
- **安全区**：背景可以 `ignoresSafeArea`，内容与控件保持在安全区内；滚动内容底部避开 tab bar。
- **长文案**：中文文本用 `fixedSize(horizontal: false, vertical: true)` 允许换行；只有数字读数可用 `lineLimit(1)` + `minimumScaleFactor`（如 `MetricChip` 0.6）。

### Named Rules

**The 16-Point Page Rule.** 页面左右边距与卡片内边距统一 16 pt；不要在同一屏混用 12 / 20 的页面 gutter。

**The Four-Tab Rule.** 底部固定四个 tab（车辆 / 设备 / 仪表 / 我的），图标与文字同时可见；不加第五个 tab，不隐藏文字。

## Elevation & Depth

**三档实色 + 细描边，而不是阴影。** 层级由 `canvas → surface → elevated` 的底色差表达：`AppleProCardSurface` 用实色 `surface`（或 `tint`）填满圆角矩形，再叠 0.5 pt 的 `line.opacity(0.50)` 描边。`Theme.cardShadow` 是 `Color.clear`——现有 11 处 `.shadow(color: Theme.cardShadow, …)` 实际不可见，卡片就是不投影。

**玻璃只属于导航 chrome。** `BentoMainTabBar` 在 iOS 26 使用 `glassEffect(.regular)`，旧系统退回 `.regularMaterial`，`accessibilityReduceTransparency` 时改为实色 `surface` + 0.5 pt 描边；`SheetHeader` 用 `.bar`；`HeaderAction`、`GlassTag` 用 `.ultraThinMaterial`。数据与正文不使用玻璃。

**允许的投影**只有带 y 偏移的中性黑浮层阴影：tab bar `black.opacity(0.10)` / radius 10 / y 4；`ToastView` `black.opacity(0.2)` / radius 12 / y 4。**不允许**彩色 glow 或零偏移光晕；`RingProgress` / `ChargingBar` 的发光与呼吸、`PowerButton` 与 `BMSOverlayCard` 的彩色投影都是待清理的遗留债务，不要复制。

### Named Rules

**The Flat Card Rule.** 卡片不投影：`Theme.cardShadow` 为 `Color.clear`，层级只用 canvas → surface → elevated 三档底色与 0.5 pt 描边。

**The Chrome-Only Glass Rule.** 玻璃 / 材质只用于导航 chrome；数据面必须实色。

**The No Glow Rule.** 不使用彩色发光阴影；阴影只允许中性黑、带 y 偏移的浮层投影。

## Shapes

圆角语言是**连续的圆角矩形 + 胶囊**。所有 `RoundedRectangle` 使用 `style: .continuous`；可选中的 chip、状态 pill、tab bar、toast 与圆形头部按钮用 `Capsule` / `Circle`。

- **13 pt — control**：主按钮、指标 chip、输入类控件（`rounded.control`，`BentoTokens.controlRadius` / `Theme.buttonRadius`）。
- **20 pt — card**：`AppleCard` 与 `appleProCardSurface` 的默认圆角（`rounded.card`，`BentoTokens.cardRadius`）。
- **24 pt — hero**：仪表 hero 卡与电池 hero（`rounded.hero`，`BentoTokens.heroRadius`）。
- **28 pt — sheet**：`presentationCornerRadius(28)`（`rounded.sheet`）。
- **12 / 11 pt — badge / tile**：`BentoIconBadge` 40×40 用 12 pt；设置行图标 36×36 用 11 pt。
- **8 pt — small**：`SkeletonBar` 等小件。
- **999 pt — pill**：`Capsule()` 的语义别名（选择 chip、状态 pill、tab bar、toast）。
- **描边**：0.5 pt；卡片 / 未选中 chip 用 `line.opacity(0.50)`，分隔用 `HairLine`（0.5 pt，`Theme.separator`）。
- **遗留**：旧代码里还有 8 / 10 / 12 / 14 / 16 / 18 / 22 等字面圆角（活动源码约 242 处 `cornerRadius:`）；新代码只从 `rounded.*` 取值。

### Named Rules

**The Continuous Corner Rule.** 所有圆角矩形用 `style: .continuous`；新圆角只从 `rounded.*` 取。

**The Capsule-for-Choice Rule.** 可选项 / 状态 / 导航用胶囊或圆；内容容器用 13 / 20 / 24 / 28 的圆角矩形。

## Components

### Buttons

**Primary action — `PrimaryButton`** (`Polaris/Core/Design/AppleUI.swift:266–304`) · 一屏一个的主操作，实心 Aurora Blue，占满宽度。`RoundedRectangle(cornerRadius: Theme.buttonRadius = 13, style: .continuous)`，填充 `Theme.brand`（= accent）；文字由 `readableInk(on:scheme:)` 选白 / 黑，未填充变体用 `Theme.surfaceAlt` + accent 文字。最小高 50，文字 17 pt semibold，图标 16 pt semibold，间距 8。禁用 / loading 时 `.disabled` + `opacity(0.4)`，loading 用 `ProgressView`（scale 0.8）；按压 `PressableStyle(scale: 0.985, brightness: 0)`。

**Header button — `AppleProHeaderButton` / `AppleProHeaderControl`** (`Polaris/Customizations/Design/AppleProPageLayout.swift:26–50`) · 顶部图标操作。44×44 `Circle()`，`surface` 填充，0.5 pt `line.opacity(0.5)` 描边；SF Symbol 16 pt medium、单色、默认 `accent`；按压 0.94；必须传 `label`，内部 `.accessibilityLabel(label)`。

**Press feedback — `PressableStyle`** (`Polaris/Core/Design/PressableStyle.swift:5–17`) · 默认 scale 0.96、brightness 0.05，按压动画用 `Motion.quick`（easeOut 0.2 s）。主按钮用 0.985、头部按钮 0.94、设置行 0.97。

### Cards

**Card — `AppleCard` + `appleProCardSurface`** (`AppleUI.swift:6–53`, `AppleProSurfaces.swift:4–23`) · 唯一的内容容器，安静、实色、无投影。20 pt continuous 圆角，`surface` 填充（可传 `tint`），0.5 pt `line.opacity(0.50)` 描边，默认内边距 16，`maxWidth: .infinity`、左对齐。`onTap` 时包一层 Button 并用 `PressableStyle(scale: 0.99)`。

**Hero card — `card-hero`** · 用 `appleProCardSurface(radius: BentoTokens.heroRadius)`（24 pt），见 `BatterySheet.swift:264`、`DashboardEntryView.swift:187`。用于仪表 hero 与电池 hero，不要把它当普通卡片复用。

**Settings group — `AppleProSettingsGroup`** (`AppleProPageLayout.swift:52–63`) · `AppleProSectionLabel` + `AppleCard(padding: EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))`，内部 `VStack(spacing: 0)`，行之间不插空格。

**Section label — `AppleProSectionLabel`** (`AppleProPageLayout.swift:10–24`) · `title3.weight(.semibold)` + 可选 `footnote` 副标题（`Theme.secondary`），间距 4，上边距 4，加 `.isHeader`。

**Legacy section header — `SectionHeader`** (`AppleUI.swift:97–113`) · 13 pt semibold `secondary`，上 24 / 下 8、左 4；旧页面仍在使用。

### Rows

**Settings row — `AppleProSettingsRow` / `AppleProSettingsLink`** (`Polaris/Customizations/Settings/AppleProSettingsRows.swift:5–52`) · HStack 间距 12；36×36 图标块（16 pt medium 符号、accent、`accent.opacity(0.10)` 底、11 pt 圆角）；标题 `.body` + 副标题 `.footnote`（`secondary`）；最小高 52，上下 8；尾部 chevron 为 `.footnote.weight(.semibold)` `secondary`；按压 0.97；`.accessibilityElement(children: .combine)`。绑定 / 路由仍归宿主。

**Bento action row — `BentoActionRow`** (`Polaris/Core/Design/Bento/BentoComponents.swift:35–65`) · 声明给后续仪表行（本 commit 无调用点）：40×40 `BentoIconBadge` + `headline` / `footnote` 文案；最小高 48，内边距 16，20 pt 卡片圆角；`.buttonStyle(.plain)` + `.combine`。

**Info row — `InfoRow`** (`AppleUI.swift:582–601`) · 15 pt `secondary` 标题 + 15 pt medium 值（可 `.monospaced`），HStack 间距 10，值右对齐并允许换行。

**Divider — `HairLine`** (`AppleUI.swift:117–126`) · 0.5 pt `Theme.separator`，可传前导缩进。

### Selection & status

**Selection chip — `.appleProSelection(_:)`** (`Polaris/Customizations/Design/AppleProSelectionStyle.swift:4–22`) · 胶囊，横向 12，最小高 44。选中：`selectionFill` 底 + `selectionInk` 文字、无边框；未选中：`surface` 底 + `secondary` 文字 + 0.5 pt `line.opacity(0.5)` 描边。

**Status pill — `StatusPill`** (`AppleUI.swift:215–242`) · 7 pt 圆点 + 13 pt medium 文字，颜色取状态色；内边距 10 / 6；`Capsule` 内 `color.opacity(0.12)` 底。`pulsing` 用 `Motion.breathe`（`repeatForever`）——旧实现，新用途必须先接 Reduce Motion。

**Glass tag — `GlassTag`** (`AppleUI.swift:401–423`) · 13 pt medium 文字、可选 10 pt 图标，内边距 10 / 5，`Capsule` + `.ultraThinMaterial`；只用于主视觉上的悬浮标签。

### Navigation

**Tab bar — `BentoMainTabBar`** (`Polaris/Customizations/Design/BentoMainTabBar.swift:4–112`) · 四个 tab（车辆 / 设备 / 仪表 / 我的），20 pt 图标 + `caption2` 文字，最小高 48，项间距 4，内边距 6，横向 14、底部 8。胶囊外壳：iOS 26 `glassEffect(.regular)`，回退 `.regularMaterial`；`reduceTransparency` 时 `surface` + 0.5 pt `line`。选中透镜：iOS 26 `glassEffect(.regular.tint(selectionFill))`，否则 `Capsule().fill(selectionFill)`。选中项用 `selectionInk`（图标 semibold，1.045 缩放 + symbol replace），未选中 `secondary`；动画 spring 0.38 / damping 0.86，`accessibilityReduceMotion` 时全部关闭。阴影 `black.opacity(0.10)` / 10 / y 4。`accessibilityLabel(title)` + `.isSelected`。设备详情推入时隐藏 tab bar。

**Sheet — `SheetShell` / `SheetHeader` / `sheetChrome`** (`AppleUI.swift:603–726`) · `SheetShell` 用 `safeAreaInset(edge: .top, spacing: 4)` 固定头部，背景 `Theme.groupedBackground`。`SheetHeader`：36×5 把手、`title2.weight(.semibold)` 标题、13 pt `secondary` 副标题、44×44 `xmark` 关闭按钮（`surfaceAlt` 圆底，`.accessibilityLabel("关闭")`）、`.bar` 背景与 0.5 pt 底部描边。`.sheetChrome` 默认 `.large` detent、隐藏系统把手、28 pt 圆角、`presentationBackground(Theme.groupedBackground)`。

### Feedback & data

**Banner — `SoftBanner`** (`AppleUI.swift:329–352`) · 15 pt 文本 + 15 pt semibold 图标；内边距 14 / 12，20 pt 圆角，`tone.opacity(0.10)` 底；默认 `Theme.orange` 是遗留值，新代码用 `warning`。
**Toast — `ToastView`** (`AppleUI.swift:244–262`) · 14 pt semibold 白字，`Capsule` 黑 0.82，内边距 16 / 11，`black.opacity(0.2)` / 12 / y 4 阴影。
**Skeleton — `SkeletonBar` / `RideListSkeleton`** (`AppleUI.swift:128–196`) · 默认高 12、圆角 8、`surfaceAlt`；`repeatForever` 呼吸是旧实现，新用途要先接 Reduce Motion。
**Progress — `RingProgress` / `ChargingBar`** (`AppleUI.swift:426–551`) · 遗留充电装饰，带发光与 `repeatForever` 脉冲；不要在新 UI 复用。
**Icon badge — `BentoIconBadge`** (`BentoComponents.swift:21–32`) · 40×40，12 pt 圆角，`BentoAccent.fill`，18 pt semibold 符号，`inkLight`；`.accessibilityHidden(true)`。
**Icon badge — `IconBadge`** (`AppleUI.swift:198–213`) · 默认 40×40，圆角 `min(12, size * 0.28)`，`surfaceAlt`，符号 `size * 0.44` medium。
**Metric chip — `MetricChip`** (`AppleUI.swift:357–399`) · 声明但本 commit 无调用点：20 pt regular 数值（`lineLimit(1)`、`minimumScaleFactor(0.6)`）、caption 标签，内边距 12 / 10，13 pt 圆角，`surfaceAlt`。

## Do's and Don'ts

### Do:

- **Do** 从 `AppleProColors`（或兼容别名 `Theme.*` / `BentoPhoneTheme.*` / `BentoTokens.*`）取色与圆角；新语义色先进 `AppleProPalette`，同时给 light / dark 两值。
- **Do** 用系统文本样式（`Theme.largeTitle` … `Theme.caption`）或 `.scaledFont(size, weight:design:relativeTo:)`；数字读数加 `.monospacedDigit()`。
- **Do** 保持 44×44 pt 最小触控；头部圆形按钮 44×44；主按钮高 50；设置行 minHeight 52。
- **Do** 页面左右 16 pt、卡片内边距 16 pt、分组间 16 pt；卡片 20 / 控件 13 / hero 24 / sheet 28。
- **Do** 内容卡片用实色 `surface` + 0.5 pt `line` 描边（`appleProCardSurface` / `AppleCard`）；层级只用 canvas → surface → elevated 三档。
- **Do** 用 SF Symbols 的既有目录并保持单色渲染；纯图标按钮必须 `.accessibilityLabel`。
- **Do** 动效从 `Motion` 取（`spring` 0.45 / 0.78、`softSpring` 0.62 / 0.86、`quick` 0.2 easeOut）；所有动画 / 过渡在 `accessibilityReduceMotion` 时降级或关闭。
- **Do** 用 `SheetShell` / `.sheetChrome` 统一弹层；保留系统返回手势与安全区。
- **Do** 状态诚实：加载 / 空 / 错误 / 禁用 / 无权限各有 UI；按钮以动作命名；错误说明问题与恢复；未实现的功能明确不可用。
- **Do** 保留四个 tab 的图标 + 文字；文案用简体中文与 owner 的术语（仪表 / 主题、车辆与导航、工具、LED大灯、日行灯）。

### Don't:

- **Don't** 重新引入旧 Color Bento 色值（`#E8E8E6`、`#A79CF4`、`#E5B354`、`#D8EE2E`、`#F2A6D8`、`#121214`）；它们是历史，已被 Apple Pro / Aurora Blue 取代。
- **Don't** 在视图里写裸 hex 或 `UIColor(...)`；不要用 `Color(uiColor: .systemGreen)` 等系统色做新的品牌 / 表面色（`Theme.green` / `orange` / `red` / … 只是遗留状态色）。
- **Don't** 新增裸 `.font(.system(size:))` 文本字号；不要低于 11 pt；用 `.scaledFont(...)` 保持 Dynamic Type。
- **Don't** 重绘、替换或覆盖 NinebotDash 主题 artwork / renderer；不要修改主题颜色、作者、收藏与 keepout。
- **Don't** 嵌套卡片、堆叠同尺寸 icon 卡网格、渐变文字、彩色 glow、`repeatForever` 装饰脉冲；不要复制 `RingProgress` / `ChargingBar` / `SkeletonBar` 的旧动效。
- **Don't** 用玻璃 / 材质铺数据面（只用于导航 chrome）。
- **Don't** 用 emoji 代替图标，或混用非 SF Symbols 的图标集。
- **Don't** 做假开关 / 假数据；不要用模拟值冒充实车数据；不要编造指标。
- **Don't** 用「座舱」称呼仪表；不要加第五个 tab、不要隐藏 tab 文字；不要自行改结构布局（需 owner 批准）。
- **Don't** 只用颜色表达状态；必须同时配文字或符号。

> 冲突时以 owner 的最新指令为最高优先级，其次是 `AGENTS.md` 的结构边界，再是本文件的 token 与 `docs/ui/IMPECCABLE_RULES.md`。
