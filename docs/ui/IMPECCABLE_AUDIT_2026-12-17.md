# Polaris Impeccable UI 全量审计报告

> **日期**：2026-12-17 · **基线 commit**：`626fc7b`（branch `chore/impeccable-ui-rules`）
> **规则**：[`IMPECCABLE_RULES.md`](IMPECCABLE_RULES.md)（Impeccable **4.13.16**，`pbakaus/impeccable` @ `476a2f7f`）
> **设计系统**：[`DESIGN.md`](../../DESIGN.md) · **产品**：[`PRODUCT.md`](../../PRODUCT.md)
> **方法**：Impeccable native audit（源码级，5 维 0–4 分） + SwiftUI 静态检查器（`tools/ui_audit/`）
> **分区明细**：[Vehicle](audit/vehicle.md) · [Device](audit/device.md) · [Instrument](audit/instrument.md) · [Shell / Ride / Map / Login / Settings / Widget](audit/shell.md)

> **📌 2026-12-17 后续：P1 修复已完成（`fix/impeccable-p1`）。**
> 30 / 30 条 P1 已修；静态检查器 1,337 → **109** 条（P1 954 → **0**），`baseline.json` 已下调；
> 剩余 109 条均为 `line-limit-one`（advisory）。详见 [`IMPECCABLE_P2_FIXES_2026-12-17.md`](IMPECCABLE_P2_FIXES_2026-12-17.md)。详见 [`IMPECCABLE_P1_FIXES_2026-12-17.md`](IMPECCABLE_P1_FIXES_2026-12-17.md)。
> **本报告保留为修复前的审计快照**（评分 / 发现 / 计数均为审计时点状态），不是当前状态。

---

## 0. 结论

**尚不完全符合 Impeccable 规则。** 全量静态审计未发现 P0 阻断，但发现 **30 个 P1（发布前必须修）、54 个 P2、19 个 P3**；
四个区域的 112 个屏幕/浮层条目中 **89 个判为「有问题」**。静态检查器记录 **1,337 条既有债务**（66 个文件），
其中 **954 条 P1**，主要是固定字号击穿 Dynamic Type、Reduce Motion 缺位、对比度绕过已存在的 AA token、
无障碍标签缺失与触控目标不足。

**Audit Health Score：10 / 20 — Acceptable（significant work needed）**。
四个区域分别为 Vehicle 10/20、Device 9/20、Instrument 10/20、Shell 10/20（按区域多数分合成）。

- **是原生 App，不是网页移植。** 系统导航 / sheet / Toggle / Picker / Stepper / alert / confirmationDialog /
  SF Symbols 广泛使用，Apple Pro 的浅 / 深色自适应 token 与对比度测试到位。
- **主要缺口在可访问性与共享组件层**：不是零散的单点，而是「共享组件没有默认正确」的系统性债务。
- **本次改动不修改任何 UI 源码**：交付的是规则 + 审计 + 静态门禁。既有债务已记入
  `tools/ui_audit/baseline.json`，**后续 UI 改动必须零新增**；本报告不是「已修复」的声明。

---

## 1. 范围与方法

| 项 | 内容 |
|---|---|
| 代码范围 | `Polaris/**` + `PolarisWidget/**` 的 first-party UI（265 个 Swift 文件；静态扫描口径） |
| 屏幕范围 | 112 个用户可见屏幕 / 浮层条目：Vehicle 19、Device 50、Instrument 21、Shell 22 |
| 排除 | 授权仪表主题美术 / 缩略图原图 / renderer 输出（**永不改色**）；`Polaris/ThirdParty/**`；纯 BLE / 存储 / 协议逻辑（除其直接造成用户可见状态）；`project.yml` 排除的旧镜像文件不计入逐屏结论 |
| 规则来源 | Impeccable 4.13.16 的 `reference/ios.md`、`audit.native.md`、`craft-floor.md`、`critique-rubric.md`；本地化为 `docs/ui/IMPECCABLE_RULES.md`（70 条规则 + 63 条 web detector 映射） |
| 自动检查 | `tools/ui_audit/impeccable_ui_check.py`：11 条 SwiftUI 设计规则 + 2 条 waiver 元规则，结果以 `baseline.json` 计数比对 |
| 人工审计 | 四个区域并行逐屏阅读源码，逐条给出严重级、位置、影响、证据、建议；每条发现都回到上下文核对，并单列「误报排查」 |
| 未做 | **没有运行模拟器 / 真机截图**。完整运行时需要私有 NinebotDash 运行时闭包与真实车辆数据；本报告是源码级审计，不声称渲染或 VoiceOver 实测通过 |

**口径说明**

- 静态检查器扫描 265 个 first-party Swift 文件（含 `project.yml` 排除的 5 个遗留镜像文件，例如
  `Features/Mirror/MirrorView*.swift` 与生效的 `Customizations/Projection/MirrorView*.swift` 同名两份，
  基线同时计入）。逐屏结论只按**生效文件**判断，见 [instrument.md](audit/instrument.md) 的生效文件说明。
- 完整运行时由 `PolarisInstrumentRuntime` 提供的两个设置页源码不在本 checkout，标为「未验证」。
- 对比度按 `AppleProPalette.contrast` 的 sRGB 相对亮度公式从 token 计算；没有测量图片 / 材质上的实际像素。
- 扫描时点：`626fc7b`（main 当前 HEAD）。审计期间未修改任何 Swift 源文件。

---

## 2. 审计健康分

| # | 维度 | 分数 | 关键发现 |
|---|---|---|---|
| 1 | Accessibility | **1** / 4 | 894 处文本固定字号击穿 Dynamic Type（0 处 `relativeTo:`）；仅 2 处接入 Reduce Motion；多处对比度 1.88:1–2.6:1；24 个无标签图标按钮；大量 <44pt 目标；自绘时间轴 / 色轮不可读屏 |
| 2 | Performance | **3** / 4 | Lazy 容器、图片缓存、3D 离屏暂停、`ResourceCache` 到位；Device 区有主线程逐字节写 mp4（DEV-09，P1），滚动路径仍有每帧写 `@State`，均未真机测量 |
| 3 | Appearance & Theming | **2** / 4 | Apple Pro token 与对比度契约存在且正确，但 130 处 raw color literal、17 个彩色 glow、12 处 `repeatForever`、100 处 <11pt 文本、旧 system 状态色绕过 `charge/warning/danger`；嵌套卡片 / 嵌套按钮仍多 |
| 4 | Platform Conformance | **2** / 4 | 原生导航 / sheet / 控件 / SF Symbols 为主；owner 批准的自绘悬浮 tab bar、回放时间轴 / 速度曲线纯 DragGesture、若干自绘分段 / 选择器、3D 舞台玻璃圆与光晕属于偏离；存在未挂载 / 空操作入口与静默失败 |
| 5 | Adaptivity | **2** / 4 | 固定字号 + 118 处 `lineLimit(1)` + 固定高度；横屏 388pt 主视觉、375pt 宽 7 天行溢出、SE 错误态被裁；键盘 / 大字号 / 横屏均未运行验证 |
| **Total** | | **10 / 20** | **Acceptable — significant work needed**（18–20 Excellent · 14–17 Good · 10–13 Acceptable · 6–9 Poor · 0–5 Critical） |

**分区评分**（各区域报告末尾的「建议的维度评分」的汇总；综合取区域多数分）：

| 区域 | Accessibility | Performance | Appearance & Theming | Platform Conformance | Adaptivity | 合计 |
|---|---|---|---|---|---|---|
| Vehicle | 1 | 3 | 2 | 2 | 2 | 10 / 20 |
| Device | 1 | 2 | 2 | 2 | 2 | 9 / 20 |
| Instrument | 1 | 3 | 2 | 2 | 2 | 10 / 20 |
| Shell | 1 | 3 | 2 | 2 | 2 | 10 / 20 |
| **综合** | **1** | **3** | **2** | **2** | **2** | **10 / 20** |

---

## 3. Platform Conformance 判定

**读起来是原生 App，不是网页移植 —— 通过（有偏离）。** 系统 `NavigationStack`（40 处）、`.sheet`（64）、
`.fullScreenCover`（6）、`Toggle` / `Picker(.segmented)` / `Stepper` / `List` / `alert` / `confirmationDialog` /
`PhotosPicker`、SF Symbols、动态颜色（`UIUserInterfaceStyle = Automatic`）都在用；没有 hover 依赖、
没有 web 字体或第三方图标集、没有渐变文字（静态规则 0 命中）、没有 emoji 代替图标（仅 1 处文案里的 🔒）。

**具体偏离**

- owner 批准的 Color Bento 时代的**自绘悬浮 tab bar**（`BentoMainTabBar`，已是 Apple Pro 材质 + Reduce Motion /
  Transparency 的正确范例）——保留，但它是非系统 tab bar，按 owner brief 豁免于「系统 TabView」默认。
- `RideReplayView` 的**时间轴与速度曲线**是纯 `DragGesture` 自绘（`RideReplayView.swift:1197, 1284`，高 14pt），
  没有 `accessibilityValue` / `accessibilityAdjustableAction`；唯一的 `Slider` 在未引用的 `playbackBar` 死代码里。
- 若干**自绘分段 / 选择器**（如 `DianjingDetailView` 的表盘选择）与 `onTapGesture` 交互（5 处）。
- 3D 主视觉的玻璃圆、径向光、白 55% 圆底与彩色 glow 与 Apple Pro 的实色语言不一致（`HeroStage.swift`）。
- 未挂载 / 空操作入口：`VehicleDetailView`、`ReplayVehiclePickerSheet` 无调用点；`Vehicle3DSheet` 的 `show3D`
  从未置 true（`VehicleView.swift:45/196`）；`HeroStage.onPickModel` 传空闭包（`VehicleView.swift:379`）。
- 失败静默或「失败被当空态」：胎压请求失败显示「暂无传感器读数」、官方主题刷新失败静默、行程网络失败显示
  「本月暂无骑行记录」、记录仪失败无反馈。

---

## 4. 发现总览

| 区域 | 屏幕 / 浮层 | 文件 | P0 | P1 | P2 | P3 | 合计 | 报告 |
|---|---|---|---|---|---|---|---|---|
| Vehicle | 19 | 30 | 0 | 6 | 11 | 6 | 23 | [vehicle.md](audit/vehicle.md) |
| Device | 50 | 23 | 0 | 9 | 16 | 4 | 29 | [device.md](audit/device.md) |
| Instrument | 21 | 24 | 0 | 8 | 8 | 5 | 21 | [instrument.md](audit/instrument.md) |
| Shell / Ride / Map / Login / Settings / Widget | 22 | 51 | 0 | 7 | 19 | 4 | 30 | [shell.md](audit/shell.md) |
| **合计** | **112** | 104* | **0** | **30** | **54** | **19** | **103** | |

\* 文件数按区域统计有重叠（共享组件被多个区域引用），不等于全仓文件数；静态扫描口径为 265 个 Swift 文件。

**屏幕覆盖结论**：112 个条目中 **89 个「有问题」、20 个「通过」（含 1 个基本通过）、1 个「通过（未验证）」、2 个「未验证」**。
逐屏表见各区域报告；「未验证」的两个页面由仓库外的 `PolarisInstrumentRuntime` 提供
（控制器设置表单、电量来源设置 sheet）。

**静态检查器快照**（`python3 tools/ui_audit/impeccable_ui_check.py --baseline tools/ui_audit/baseline.json`，exit 0）：

| 规则 | 级别 | 数量 | 说明 |
|---|---|---:|---|
| `fixed-font-size` | P1 | 894 | 文本固定字号；另有 237 个 `Image(systemName:)` 图标字号被正确排除，26 个非字面量跳过 |
| `animation-without-reduce-motion` | P1 | 36 | 文件级：用了动画 API 但整文件未读 `accessibilityReduceMotion` |
| `icon-button-unlabeled` | P1 | 24 | 仅图标 `Button` 标签块 + 尾部修饰符均无 `.accessibilityLabel` |
| `raw-color-literal` | P2 | 130 | token 白名单之外的颜色字面量（25 个文件） |
| `tiny-text` | P2 | 100 | 文本字号 <11pt（advisory） |
| `colored-glow-shadow` | P2 | 17 | 非中性 `.shadow(color:)` 彩色发光 |
| `repeat-forever` | P2 | 12 | 无限循环动画 |
| `on-tap-gesture` | P2* | 5 | 裸 `onTapGesture` 交互（review） |
| `emoji-as-icon` | P2* | 1 | `ChargerDetailView.swift:858` 文案中的 🔒（review） |
| `line-limit-one` | P3* | 118 | `.lineLimit(1)` 截断风险（review） |
| `gradient-text` | P2 | 0 | 无 |
| `waiver-without-reason` / `waiver-unknown-rule` | P2 | 0 | 当前无 waiver |

合计 **1,337 条 / 66 个文件**（P1 954 · P2 265 · P3 118）。`*` = advisory / review-only。
按文件 Top：`ChargerDetailView.swift` 108、`LampDetailView.swift` 68、`RideReplayView.swift` 64、
`PolarisWidget.swift` 56、`TireSheet.swift` 48、`RangeLearningCard.swift` 47、`BatterySheet.swift` 46。

> 计数口径：静态检查器扫 265 个文件，`fixed-font-size` 只计**文本** receiver（894 条），237 个
> `Image(systemName:)` 图标字号被排除，26 个非字面量跳过（原始 `.font(.system(size:` 匹配 1,157）。
> `DESIGN.md` 里的 1,068 是「排除 `project.yml` 排除文件后的 260 个文件、含图标字号」的口径——两者不矛盾，
> 引用时请注明口径。`tiny-text` 100 条与 `fixed-font-size` 有重叠（<11pt 文本同时计入两者）。

---

## 5. P1 发现（发布前必须修）

完整证据、代码片段与建议见各区域报告；下表是跨区域的 P1 索引（30 条）。

### 5.1 Dynamic Type 被固定字号击穿（4 条）

| ID | 发现 | 代表位置 | 区域 |
|---|---|---|---|
| VEH-01 | 固定字号击穿 Dynamic Type（305 处 `.system(size:)`） | `Polaris/Features/Vehicle/HeroStage.swift:542`、`BatterySheet.swift:230` | Vehicle |
| DEV-01 | Dynamic Type 在设备区整体失效（446 处） | `Polaris/Features/Device/Views/ChargerDetailView.swift:715`、`DeviceTabView.swift:674` | Device |
| INS-01 | 固定字号铺满 CarPlay / Mirror / 续航卡片（110 处） | `Polaris/Customizations/Projection/MirrorView+Settings.swift:48`、`MirrorView.swift:609` | Instrument |
| SHL-01 | 固定字号系统性绕过 Dynamic Type（220 处，19 文件） | `Polaris/Core/Design/AppleUI.swift:106`、`RideReplayView.swift:348` | Shell |

**根因**：从固定设计稿迁移时没有做 Dynamic Type 改造；`Theme` 已有 text style 却少用。全仓 0 处 `relativeTo:`，
`@ScaledMetric` 0 处；100 处 <11pt 文本（8–10.5pt）。固定高度与 118 处 `lineLimit(1)` 会让「只补相对字号」仍截断。
**杠杆**：在 `Theme` 建立统一 type ramp（text style 或 `.system(size:relativeTo:)`，读数用 `@ScaledMetric`），
批量替换共享组件（`AppleUI` 的 `SectionHeader` / `StatusPill` / `PrimaryButton` / `SheetHeader` 等），
再按区域清扫；CI 的 `fixed-font-size` 阻止新增。

### 5.2 对比度不达标（8 条）

| ID | 发现 | 代表位置 | 区域 |
|---|---|---|---|
| VEH-04 | 浅色状态色 2.1:1；深色白字压 accent 1.88:1 | `SigninPanel.swift:269`、`TireSheet.swift:171` | Vehicle |
| VEH-05 | 主视觉白字在浅色照片上无保护（scrim 28% 即归零） | `HeroStage.swift:309`、`HeroStage.swift:541` | Vehicle |
| DEV-02 | 浅色模式状态色文字对比度不足 | `BMSDetailView.swift:278`、`DeviceTabView.swift:449` | Device |
| DEV-03 | 深色模式白字落在自适应亮色底上（toast 近白底白字，1.51:1） | `ChargerDetailView.swift:169`、`BMSDetailView.swift:724` | Device |
| INS-02 | 浅色 systemGreen / Orange / Teal 小字 1.9–2.6:1 | `MirrorView+Settings.swift:221`、`MirrorView+Settings.swift:299` | Instrument |
| INS-07 | BMS 叠画的白字 / 半透明白字随背景透明度失效（1.2–1.5:1） | `BMSOverlayCard.swift:108`、`:121` | Instrument |
| SHL-06 | 深色模式白字叠 `Theme.brand`（#5CC8FF）仅 1.88:1 | `AppUpdateViews.swift:513`、`PowerButton.swift:23` | Shell |
| SHL-07 | 状态色文本对比度不达标：浅色 1.95–3.55:1，深色白胶囊 1.88–2.06:1 | `SettingsView.swift:197`、`AppUpdateViews.swift:50` | Shell |

**根因**：`AppleProPalette` 的对比契约（18 组 ≥4.5:1 的测试）本身通过，`AppleProColors.charge/warning/danger`
与 `onAction` / `readableInk` 也已存在；但视图大量直接使用 `Theme.green/orange/red`（系统亮色）当文字色，
或在 `Theme.brand`（深色 `#5CC8FF`）上写 `.white`，或把 `Theme.label.opacity(0.85)` 当 toast 底。
**杠杆**：把 `charge / warning / danger / onAction` 定为唯一可作文字色的 token；`Theme.green/orange/red` 退出文字用途；
徽标改「浅 tint 底 + 语义文字」；toast 改 `AppleProColors.elevated` 底 + `Theme.label` 字。

### 5.3 Reduce Motion 缺位（4 条）

| ID | 发现 | 代表位置 | 区域 |
|---|---|---|---|
| VEH-02 | 所有脉冲 / 自转 / 入场动效忽略 Reduce Motion | `HeroStage.swift:835`、`Vehicle3DSheet.swift:187` | Vehicle |
| DEV-05 | 设备区完全未接入，且有常驻循环动效 | `LampDetailView.swift:953`、`AppleUI.swift:227` | Device |
| INS-05 | 入场错峰、无限脉冲、拖拽弹簧都不响应 Reduce Motion | `MirrorView.swift:85`、`MirrorView.swift:617` | Instrument |
| SHL-02 | 动效几乎不响应「减弱动态效果」 | `AppleUI.swift:141`、`Motion.swift:9` | Shell |

**根因**：全仓只有 2 处读取 Reduce Motion：`BentoMainTabBar.swift:7`（SwiftUI 环境值）与
`StartupAnimation.swift:75`（`UIAccessibility.isReduceMotionEnabled`）。静态规则按文件计 36 个动画文件未读取；
`repeatForever` 12 处、`SkeletonBar` / `RingProgress` / `ChargingBar` / 充电脉冲 / 3D `autoSpin` 无条件播放。
**杠杆**：共享层统一注入 `@Environment(\.accessibilityReduceMotion)`，提供 `Motion.gated(...)`；共享组件默认尊重；
CI 的 `animation-without-reduce-motion` 阻止新增。

### 5.4 无障碍名称、状态与可操作语义（7 条）

| ID | 发现 | 代表位置 | 区域 |
|---|---|---|---|
| VEH-03 | 无障碍名称缺失或覆盖关键读数（`accessibilityLabel("电池详情")` 盖掉 24%/续航；3 处无名 Toggle） | `Vehicle3DSheet.swift:322`、`VehicleSettingsView.swift:131`、`HeroStage.swift:586` | Vehicle |
| DEV-04 | 11 个图标控件缺少无障碍标签 | `BMSDetailView.swift:138`、`DashcamDetailView.swift:48` | Device |
| DEV-07 | 日行灯色轮与色板对 VoiceOver 不可用 | `LampDetailView.swift:486`、`:508` | Device |
| INS-03 | 图标按钮 / 空标签开关没有可读名称 | `MirrorView+Settings.swift:573`、`MirrorView.swift:90` | Instrument |
| INS-04 | 选中 / 开关状态只靠颜色，VoiceOver 不播报 | `MirrorView+Settings.swift:202-230` | Instrument |
| SHL-03 | 回放时间轴与速度曲线是纯 DragGesture 自绘，VoiceOver 无法调节 | `RideReplayView.swift:1197`、`:1284` | Shell |
| SHL-04 | 多处纯图标按钮没有 VoiceOver 名称 | `RideHomeView.swift:140`、`RideReplayView.swift:922` | Shell |

**根因**：无障碍是事后补丁，不是组件默认值。全仓 68 处 `accessibilityLabel`、14 处 `accessibilityAddTraits`、
7 处 `accessibilityElement`，而 `Button` 出现 473 次；`Toggle("", isOn:)` + `.labelsHidden()` 多处；
容器级 label 覆盖子元素自动合成值；自绘时间轴 / 色轮无 adjustable action。
**杠杆**：把 label / 44pt / isSelected / Reduce Motion 下沉到共享组件（`AppleProHeaderControl`、`SheetHeader`、
`LabeledToggle`、可调节的 `AccessibilityAdjustable` 控件）。

### 5.5 44×44 pt 触控目标（4 条）

| ID | 发现 | 代表位置 | 区域 |
|---|---|---|---|
| VEH-06 | 44pt 目标普遍不达标（首页顶栏 38、3D 弹层 36、齿轮 32、刷新 28、眼睛 26、设置 pill 30、10pt 文字链） | `HeroStage.swift:799`、`Vehicle3DSheet.swift:315` | Vehicle |
| DEV-06 | 大量按钮低于 44pt（17 个 30–42pt，充电控制台 40pt） | `ChargerDetailView.swift:884`、`:336` | Device |
| INS-08 | 至少 20 处可点区域 <44×44 pt（含「应用」、上一/下一主题） | `NativeThemeGallery.swift:200`、`:155` | Instrument |
| SHL-05 | 主流程点击目标普遍 <44×44 pt（验证码 27pt、月份箭头 28、返回 34/40、时间轴 14pt） | `LoginView.swift:215`、`RideHomeView.swift:258` | Shell |

**根因**：视觉尺寸直接等于命中区域，没有 `.contentShape(Rectangle())` / `minWidth:minHeight` 扩热区；
小字号文字按钮没有 padding。**杠杆**：共享按钮组件默认 `minHeight: 44`；图标按钮统一 44×44 热区（视觉可 32）。

### 5.6 正确性、状态与性能（3 条）

| ID | 发现 | 代表位置 | 区域 |
|---|---|---|---|
| DEV-08 | 点睛仪表详情页用全局 `ble.isConnected` 判断连接（多设备连接时点睛断开仍显示已连接） | `DianjingDetailView.swift:23`（另 `:99`、`:136`、`:246`…） | Device |
| DEV-09 | mp4 回放在 MainActor 上逐字节写盘并逐字节刷新进度 | `DashcamFilesView.swift:536` | Device |
| INS-06 | 选「速度表满刻度 25」后全部主题缩略图「原生预览生成失败」 | `NativeThemeStore.swift:14`、`NativeThumbnailCache.swift:23` | Instrument |

**说明**：INS-06 是代码级状态不一致（`NativeThemeStore` 有 25 档，`NativeThumbnailCache` guard 只放行
`[60, 80, 100, 120]` → nil → 缩略图失败文案，而 hero 正常）；DEV-08 是多设备连接状态的错误来源；
DEV-09 是主线程性能与潜在卡顿。三条都建议在下一批修复中优先处理。

### 5.7 P2 / P3（73 条，摘要）

P2/P3 的逐条证据见各区域报告。高频系统性模式：

- **失败被当空态 / 静默失败**：胎压失败 →「暂无传感器读数」、行程网络失败 →「本月暂无骑行记录」、
  官方主题刷新失败静默、记录仪失败无反馈、壁纸删除 / 上传错误被遮住（VEH-07、SHL-09 等）。
- **破坏性操作缺确认 / 缺反馈**：`ThemeSheet` 的「清除我的素材」、`DashboardWallpaperSheet` 删除云壁纸、
  蓝宝清除能量记录 / 设备重启（VEH-07、DEV 区 P2）。
- **未挂载 / 死代码 / 空操作入口**：`VehicleDetailView`、`ReplayVehiclePickerSheet` 无调用点；
  `Vehicle3DSheet.show3D` 永不置 true；`HeroStage.onPickModel` 空闭包；`RideReplayView.playbackBar` 死代码。
- **嵌套卡片 / 嵌套按钮**：`AppleCard(onTap:)` 内再嵌断开 / 电量来源 / 记忆 tile；详情页里磁贴套磁贴。
- **未实现功能看起来可用**：云盒「可用开关」、disabled Toggle 伪装「待接入」、非 transport 构建的「开始投屏」。
- **自绘控件**：自绘分段 / 选择器选中态只靠颜色；`onTapGesture` 交互（5 处）。
- **文本 <11pt（100 处）与 `.lineLimit(1)`（118 处）**：大字号下截断风险，长中文主题名 / 设备名被裁。
- **raw color literal 130 处、彩色 glow 17 处、`repeatForever` 12 处**：旧主视觉 / 灯效 / 地图数据色之外的漂移。
- **适配**：横屏 388pt 主视觉占满视口、375pt 宽 7 天行 316 > 311pt、SE 错误态被裁、固定 176 / 46 高。
- **文案**：协议术语直接暴露给用户、达锂 token 编辑器面向开发者、详情页标题与导航重复。
- **无效 SF Symbol**：`dot.radioworld.left.and.right` 拼写错误（另有 7 个 iOS 17.2 符号库缺失，iOS 18 未验证）。
- **Widget**：无 stale 指示；Live Activity 状态有改进但仍需看 stale 状态。

---

## 6. 屏幕覆盖

完整逐屏表（屏幕 / 浮层、主要文件、结论、备注）在四个区域报告中，共 **112 个唯一条目**：

| 区域 | 条目 | 有问题 | 通过 | 未验证 | 明细 |
|---|---:|---:|---:|---:|---|
| Vehicle | 19 | 17 | 2 | 0 | [vehicle.md](audit/vehicle.md) |
| Device | 50 | 38 | 10 | 2 | [device.md](audit/device.md) |
| Instrument | 21 | 17 | 4 | 0 | [instrument.md](audit/instrument.md) |
| Shell | 22 | 17 | 4 | 1 | [shell.md](audit/shell.md) |
| **合计** | **112** | **89** | **20** | **3** | |

- 「未验证」：Device 区的控制器设置表单与电量来源设置 sheet 由仓库外 `PolarisInstrumentRuntime` 提供；
  Shell 区 1 个「通过（未验证）」。
- 未挂载 / 未触发界面（`VehicleDetailView`、`ReplayVehiclePickerSheet`、`Vehicle3DSheet`）在覆盖表中单列并标注。
- 重要屏幕：车辆首页、设备 Tab、仪表 / 主题 / 设置、CarPlay Mirror、Ride 回放、登录、我的、Widget、Live Activity
  都在覆盖表内；各自的 P1 与评分见区域报告。
- 覆盖粒度是**用户可见屏幕 / 浮层**；全仓 140 个 `: View` 结构体中的共享子组件（`AppleUI` 的 `SectionHeader` /
  `StatusPill` / `PrimaryButton` / `SheetHeader`、`BentoComponents`、`DeviceSharedViews` 等）随宿主屏幕与
  「共享组件 / 系统性模式」一并审查，不单列为屏幕行。

---

## 7. 系统性模式（跨区域根因）

1. **Dynamic Type 不是默认值，而是例外。** 894 条固定文本字号 / 66 个文件、0 处 `relativeTo:` / `@ScaledMetric`；
   共享组件（`AppleUI` 的 `SectionHeader`、`StatusPill`、`PrimaryButton`、`SheetHeader`、`RideListSkeleton`）本身写死字号，
   所以每个页面都继承债务。修复杠杆是**共享层**：一套 `Theme` type ramp + 批量替换 + CI 规则。
2. **对比度契约写了但没被执行。** `AppleProPalette.contrast` / `AppleProColors.readableInk` / `onAccentDark`
   满足 AA 并有测试，但视图绕开它们使用 `Theme.green/orange/red` 或 `.white` on `Theme.brand`；
   `Theme.green` 等是 `UIColor.systemGreen` 等系统语义色，浅色下天然不达文字对比度。杠杆：只允许
   `charge/warning/danger/onAction` 作文字色；把 `Theme.green/orange/red` 降级为图形/非文本用色。
3. **Reduce Motion 只有两处接入。** `BentoMainTabBar` 与 `StartupAnimation` 是正面范例，其余 36 个动画文件
   未读环境值；`repeatForever` 12 处常驻。杠杆：`Motion` 统一门控 + 共享组件默认 + CI 规则。
4. **无障碍是事后补丁，不是组件默认。** 68 个 `accessibilityLabel` / 14 个 traits 对 473 个 `Button`；
   `Toggle("", isOn:)` + `.labelsHidden()` 多处；容器 label 覆盖子值；自绘时间轴 / 色轮不可调节。
   杠杆：共享 `LabeledToggle`、`IconButton`、可调节控件模板。
5. **44pt 触控目标普遍不足。** 视觉尺寸 = 命中区，没有扩热区；10pt 文字链、26–42pt 图标按钮常见。
6. **状态覆盖只做成功路径。** service 用 Optional 无法区分「空数据」与「请求失败」，视图把失败当空态或静默；
   未实现功能用可用开关伪装。杠杆：统一 `LoadState<T>`（idle/loading/loaded/empty/failed）。
7. **旧主视觉 / 旧文件与 Apple Pro 是两套语言。** 3D 舞台的 raw hex / 径向光 / 玻璃圆 / 彩色 glow；
   `project.yml` 排除的旧镜像文件还在仓库里，且被静态检查器计入债务（已在报告中注明）。
   杠杆：舞台色进 `AppleProPalette`，删掉 glow；清理未挂载视图与空闭包。
8. **token 之外的手写值在累积。** 130 处 raw color literal、12 种圆角、4 类圆角/间距 / 100 处 tiny text；
   DESIGN.md 的 token 是事实源，但视图层仍写死。杠杆：新 UI 一律用 token；`raw-color-literal` / `tiny-text` 已入基线。

---

## 8. 做得好的地方

- **Apple Pro 双外观 token 体系**：`AppleProPalette` 的 36 个色值与 18 组对比度测试全部通过（最低 5.57:1），
  `AppleProColors.adaptive` 自适应浅 / 深色，`AppleProCardSurface` 的实色 + 0.5pt 描边替代阴影。
- **`BentoMainTabBar`**：读 `accessibilityReduceMotion` / `accessibilityReduceTransparency`、`isSelected` trait、
  44pt+ 目标、tab 文案 + 图标都可见——全仓最正确的可访问性范例。
- **`SheetShell` + `SheetHeader`**：`safeAreaInset` 固定头部、44×44 关闭按钮带 `accessibilityLabel("关闭")`、
  可缩放 `title2` 标题；大多数 sheet 复用它。
- **正确的 44pt / 选中态范例**：`AppleProHeaderControl` 44×44、`AppleProSelectionStyle` `minHeight: 44`、
  `VehiclePickerSheet` / `MessageInboxView` / `TireSheet` 的 `.isSelected` trait。
- **原生控件使用正确**：`Toggle`、`Picker(.segmented)`、`Stepper`、`PhotosPicker`、`Menu`、`alert`、
  `confirmationDialog`、`.refreshable`、`List` + `NavigationStack`、`VideoPlayer`、`UIActivityViewController`；
  没有手搓开关 / 分段（个别自绘例外已列）。
- **破坏性动作确认扎实**：充电机恢复出厂 / 重启 / 强制输出、记录仪格式化 / 恢复出厂、删除文件、
  清空蓝牙缓存、清空消息、开坐垫——都有二次确认与后果说明。
- **性能意识**：`LazyVStack` / `LazyVGrid`、3D / 视频离屏暂停、WebView 池、`ResourceCache` 缓存与
  `CachedRemoteImage` 异步加载、`.task` 随视图取消轮询、`screenActive` 停 display link。
- **状态骨架细**：`VehicleView.loadingState`、`BatterySheet` 的 skeleton / empty / error / footer、
  `TireSheet` 双入口刷新、`MessageInboxView` 的 loading / error / empty、`DashboardWallpaperSheet` 空态、
  `OfficialThemeSheet` loadingCard 与 error banner。
- **其它**：无渐变文字；无 emoji 代替图标（仅 1 处文案 🔒）；SF Symbols 使用一致；`StartupAnimation`
  的 `UIFontMetrics` + reduce motion；`Live Activity` stale 状态；`PrimaryButton` 的 `readableInk`。

---

## 9. 建议行动（按优先级）

1. **先修共享层（最高杠杆）**：`Theme` type ramp（text style / `relativeTo` / `@ScaledMetric`）、`Motion` 的
   Reduce Motion 门控、`IconButton` 44pt + label 默认、`LabeledToggle`、`AppleProColors.charge/warning/danger/onAction`
   唯一文字色。命令：`/impeccable typeset` + `/impeccable audit` + `/impeccable animate`。
2. **清扫四个区域的 P1**（30 条）：按上面的 5.1–5.6 顺序，先 VEH-01 / DEV-01 / INS-01 / SHL-01，再对比度、
   Reduce Motion、标签、触控目标。命令：`/impeccable audit`。
3. **修三条正确性 / 状态 P1**：INS-06（25 档缩略图）、DEV-08（全局 isConnected）、DEV-09（主线程写盘）。
   命令：`/impeccable harden`。
4. **P2 系统性项**：错误态 / 空态区分、破坏性确认、未挂载视图清理、嵌套卡片、自绘控件、<11pt 文本、
   横屏 / SE 适配、无效 SF Symbol。命令：`/impeccable harden` · `/impeccable adapt` · `/impeccable polish`。
5. **渲染验证**：有可运行构建时，按 AGENTS.md 的 Reference UI acceptance 补做默认浅色 + 深色 +
   大号 Dynamic Type 截图（车辆、设备、仪表 / 主题 / 设置、CarPlay、回放、我的、Widget、Live Activity），
   以及 VoiceOver / Reduce Motion / 横屏 / 键盘实测。静态审计不能替代这一步。
6. **最后**：`/impeccable polish` 作为收尾。

> 以上命令可用 vendored 技能（`.dsh/skills/impeccable/`、`.agents/skills/impeccable/`）；它们读
> `PRODUCT.md` / `DESIGN.md`。所有新改动仍需通过 `tools/ui_audit/impeccable_ui_check.py --baseline ...`（exit 0）。

---

## 10. 合规门禁与后续流程（本次交付）

本次改动**只新增文档、工具、技能与门禁**，不改 Swift 源码；因此没有「已修复」的 UI 声明，也不声称视觉验收。

| 新增 / 变更 | 作用 |
|---|---|
| [`IMPECCABLE_RULES.md`](IMPECCABLE_RULES.md) | 70 条 binding 规则 + 63 条 web detector 映射 + 5 维评分 + 豁免 + 强制流程 |
| [`DESIGN.md`](../../DESIGN.md) · [`PRODUCT.md`](../../PRODUCT.md) · `.impeccable/config.json` | Impeccable 的 token / 产品上下文 |
| [`docs/ui/audit/*.md`](audit/AUDIT_BRIEF.md) | 4 个区域的逐屏审计（本报告的证据来源） |
| [`tools/ui_audit/impeccable_ui_check.py`](../../tools/ui_audit/impeccable_ui_check.py) · `baseline.json` · `tests/` · `README.md` | SwiftUI 静态检查器（13 规则）、现有债务基线（1337 条）、59 个测试 |
| `.dsh/skills/impeccable/` · `.agents/skills/impeccable/` | vendored Impeccable 4.13.16 技能（含 LICENSE / NOTICE） |
| `.github/workflows/polaris-ui-impeccable.yml` | CI：跑测试 + 静态门禁（exit 0）；PR 额外做 baseline 只降不升检查 |
| `AGENTS.md` | 新增「UI quality gate — Impeccable」章节：读规则 → 跑检查 → 人工清单 → 截图证据 |
| `docs/ui/README.md` | 文件地图与常用命令 |

**后续 UI 改动的硬性要求**

```bash
# 必须 exit 0（0 = 无新增；2 = 有新增；1 = 工具错误）
python3 tools/ui_audit/impeccable_ui_check.py --baseline tools/ui_audit/baseline.json

# 改动文件聚焦（可选）
python3 tools/ui_audit/impeccable_ui_check.py --changed --base origin/main --baseline tools/ui_audit/baseline.json

# 自测
python3 -m unittest discover -s tools/ui_audit/tests -v
```

- 不要抬高 `baseline.json` 或加 waiver 掩盖新违规；`baseline.json` 只许下降。
- waiver 只在规则不适用时用，写法：`// impeccable-disable-next-line <rule>: <具体理由>`（理由必需，PR 说明）。
- 人工门禁：新增 / 改动的屏幕不得新增 P0/P1；按 `IMPECCABLE_RULES.md` 的 5 维清单与 9 节 checklist 检查。
- 可运行构建存在时，仍需默认 / 深色 / 大号 Dynamic Type 截图。

---

## 11. 局限与未验证

- **没有运行模拟器 / 真机截图**：本次是 Impeccable `audit.native.md` 规定的源码级 native audit。
  完整运行时需要私有 NinebotDash 运行时闭包与真实设备 / 登录数据，无法在本次审计环境里安全构建与登录。
  因此以下均标为 **未验证**：VoiceOver 朗读顺序、最大 Dynamic Type 下的截断 / 重叠、键盘遮挡、
  横屏实际渲染、Reduce Motion 实际观感、图片 / 材质上的真实对比度、真机性能。
- **对比度按 token 公式计算**：`AppleProPalette.contrast` 的 sRGB 相对亮度；白字压照片 / 主题图 / 半透明叠层
  的数值是按 token 估算，不是像素测量。
- **仓库外源码**：完整运行时的 `PolarisInstrumentRuntime` 设置页不在本 checkout，2 个屏幕「未验证」。
- **静态检查器是启发式**：不解析 Swift 类型系统；不覆盖 44pt 触控目标、对比度、状态、层级、视觉；
  `animation-without-reduce-motion` 是文件级；`icon-button-unlabeled` 只识别 SwiftUI `Button` 形式；
  baseline 按 `(rule, file)` 计数，同计数换行有盲点；这些限制在 `tools/ui_audit/README.md`「Honest limits」列明。
- **`project.yml` 排除的旧镜像文件**仍在扫描范围，基线同时计入同名旧 / 新副本债务；逐屏结论只按生效文件。
- **参考截图**：AGENTS.md 的 13 张 owner 参考图未入库（仅 6 张 `docs/images` 预览），无法做逐图像素对照。
- **未被覆盖的 UI 来源**：Widget 时间线 / Live Activity 的运行状态、UIKit / SceneKit / WebKit 渲染代码、
  第三方库内部 UI 不在静态规则覆盖内。

---

## 附录：文件与链接

- 规则：[`IMPECCABLE_RULES.md`](IMPECCABLE_RULES.md) · [`AUDIT_BRIEF.md`](audit/AUDIT_BRIEF.md) · [`README.md`](README.md)
- 审计：[`vehicle.md`](audit/vehicle.md) · [`device.md`](audit/device.md) · [`instrument.md`](audit/instrument.md) · [`shell.md`](audit/shell.md)
- 设计：[`DESIGN.md`](../../DESIGN.md) · [`PRODUCT.md`](../../PRODUCT.md) · `.impeccable/config.json`
- 工具：[`tools/ui_audit/README.md`](../../tools/ui_audit/README.md) · [`impeccable_ui_check.py`](../../tools/ui_audit/impeccable_ui_check.py) · [`baseline.json`](../../tools/ui_audit/baseline.json)
- 门禁：[`polaris-ui-impeccable.yml`](../../.github/workflows/polaris-ui-impeccable.yml) · `AGENTS.md`
- 规则源：<https://github.com/pbakaus/impeccable> · v4.13.16 · commit `476a2f7f355f3787f9239d553344305d546c070d` · Apache-2.0
