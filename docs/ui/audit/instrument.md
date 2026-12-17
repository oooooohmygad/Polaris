# Impeccable UI 审计 — Instrument（仪表 / 主题 / CarPlay 投屏）（2026-12-17 静态审计）

> 范围：`Polaris/Features/Dashboard/**`、`Polaris/Features/Mirror/**`（未排除的生效视图）、`Polaris/Customizations/Projection/**`（生效替换）、`Polaris/Core/Range/RangeLearningCard.swift`；基线 commit 626fc7b；方法：源码级 native audit（无模拟器截图；对比度为 token 十六进制值计算，未做真机/深色/大字号截图验证）。
>
> 生效文件（全运行时）：`project.yml:31-34` 排除了 `Features/Mirror/MirrorView.swift`、`Features/Mirror/MirrorView+Settings.swift`、`Features/Mirror/BMSOverlayCard.swift`、`Core/CarPlayMirror/CPVideoTranscoder.swift`；编译的是 `Polaris/Customizations/Projection/{MirrorView.swift, MirrorView+Settings.swift, BMSOverlayCard.swift, CPVideoTranscoder.swift}`（与 `PolarisIntegration/CustomizationOverlay.json` 一致）。`CPPreviewView.swift`、`WiFiQRScannerView.swift`、`MirrorStore.swift`、`BMSOverlayConfig.swift` 未被排除，仍然生效。本报告对 Mirror 的引用一律使用 `Customizations/Projection` 副本。
>
> 运行档位：`POLARIS_FULL_RUNTIME` 下 `MainTabView.swift:126-132` 挂 `FullInstrumentTabHost` → `PolarisInstrumentRoot`（上游 `ContentView`，不在本仓库，**未验证**）；`DashboardEntryView` / `NativeThemeGallery` / `NativeDashboardSettings` 只在非 full-runtime 的 private preview 档（`canImport(NinebotDashCore)`）挂载。Dashboard 的发现均针对该档，全运行时下这些视图不挂载。

## 结论
- 审核屏幕：21 个；文件：24 个
- 发现：P0 0 / P1 8 / P2 8 / P3 5
- 一句话结论：主题画廊与仪表预览的架构（`LazyVGrid`、actor 缩略图缓存、串行渲染、诚实的“非实时”文案）是这一区域最好的部分，但 CarPlay / Mirror 设置与续航卡片仍停留在固定字号、系统色小字低对比、缺无障碍标签的旧样式，叠加若干状态与触控目标缺陷——**未达到发布前 Impeccable 门槛**（P1 8 项）。

## 屏幕覆盖清单

| 屏幕 / 浮层 | 主要文件 | 结论 | 备注 |
|---|---|---|---|
| 仪表 Tab · 仪表段（含诊断日志展开） | `DashboardEntryView.swift`, `DashboardReferenceRows.swift` | 有问题 | 顶部 仪表/主题 分段 40pt、hero 主题胶囊 <44（INS-08）；非 transport 档投屏入口文案不一致（INS-16） |
| 仪表 Tab · 主题段（主题预览 + 画廊） | `NativeThemeGallery.swift`, `NativeThemeThumbnail.swift`, `NativeThemeStore.swift`, `NativeThumbnailCache.swift` | 有问题 | 32pt 覆盖按钮、长名截断、25 档缩略图失败、空态缺恢复（INS-03/06/08/11/14/20） |
| 主题全屏预览（fullScreenCover） | `NativeThemeGallery.swift:68-83` | 有问题 | 竖屏锁定，未利用 21:9 仪表；「完成」文本按钮 <44（INS-08/13） |
| 主题信息 sheet | `NativeThemeGallery.swift:84-98` | 通过 | 原生 NavigationStack + 完成；非滚动 VStack，大字号未验证 |
| 仪表设置 sheet | `NativeDashboardSettings.swift` | 有问题 | 禁用 Toggle 表「待接入」、自绘分段、双分隔线、`Color.red` 对比度（INS-02/09/10/17） |
| 高德骑行导航 sheet | `DashboardNavigationSheet.swift` | 有问题 | 文本按钮 <44、Key 未配置无就地说明、路线选中态未播报、80 步非懒加载（INS-04/08/14/21） |
| 外接控制器 sheet | `DashboardSuniuSheet.swift` | 通过 | 文案与确认齐全；候选行 padding 8 命中偏小（未单列） |
| 电量与电压 sheet | `DashboardBatteryStatusCard.swift`, `DashboardReferenceRows.swift:43-76` | 通过 | 原生 `LabeledContent`，空/无数据文案明确 |
| 台架投屏卡（仅 `POLARIS_NATIVE_TRANSPORT && DEBUG`） | `NativeBenchProjectionCard.swift` | 有问题 | 静默禁用无原因说明（INS-16 附带） |
| CarPlay 主页 | `MirrorView.swift` | 有问题 | 固定字号、无滚动、对比度、Reduce Motion、退出按钮无标签（INS-01/02/03/05/08/12） |
| 车辆信息 sheet | `MirrorView.swift:433-559` | 有问题 | 固定字号、刷新按钮 36pt（INS-01/08） |
| CarPlay 设置 sheet | `MirrorView+Settings.swift` | 有问题 | 48 处固定字号、选中态只靠颜色、多个无标签图标按钮（INS-01/02/03/04/08/10） |
| 运行日志 sheet | `MirrorView+Settings.swift:30-101` | 有问题 | 固定 11pt 日志、文本按钮目标小（INS-01/08） |
| CarPlay 全屏画面 | `MirrorView.swift:861-962` | 有问题 | 退出按钮无 accessibilityLabel 且 5 秒淡出（INS-03）；旋转/横屏逻辑本身存在 |
| Wi-Fi 扫码 sheet | `WiFiQRScannerView.swift` | 有问题 | 关闭 40pt 无标签、相机被拒无「去设置」动作（INS-03/08/14） |
| 车型选择 sheet | `MirrorView+Settings.swift:665-746` | 通过 | 原生 `List` + `.searchable` + `ContentUnavailableView.search`，正面样本 |
| BMS 叠画卡片（预览拖拽 / 投屏烧录） | `BMSOverlayCard.swift` | 有问题 | 低透明度白字对比度、彩色光晕、raw hex（INS-07/18/19）；等比字号属画布，不计 Dynamic Type |
| 续航自学习摘要行（CarPlay 设置内） | `RangeLearningCard.swift:667-749` | 有问题 | 固定 10–13pt、绿字对比度、嵌套圆角底（INS-01/02/15） |
| 续航自学习详情 sheet | `RangeLearningCard.swift:752-789` | 有问题 | 固定字号（INS-01） |
| 电池满电总容量 sheet | `RangeLearningCard.swift:354-543` | 有问题 | 固定字号、30–36pt 预设按钮（INS-01/08/15） |
| Full-runtime 仪表容器 | `FullInstrumentTabHost.swift`, `FullInstrumentRuntimeLink.swift` | 有问题 | 返回「仪表」44pt 有标签；加载仅无文字 `ProgressView`，未登录一直转（INS-14）；上游 ContentView 未验证 |

> `DashboardEntryView` 的 `NativeBenchProjectionCard`、`NativeDashboardPreview` 的实车/GPS 模式只在 `POLARIS_NATIVE_TRANSPORT`（目前仅 smoke 编译定义，见 `PolarisIntegration/NativeSmoke/Package.swift:11`）下出现；其余模式在 preview 档可见。

## 发现

### [P1] 固定字号铺满 CarPlay / Mirror / 续航卡片，Dynamic Type 失效 — `HIG: Accessibility — Dynamic Type`
- **ID**: INS-01
- **位置**: `Polaris/Customizations/Projection/MirrorView+Settings.swift:48`、`Polaris/Customizations/Projection/MirrorView.swift:609`、`Polaris/Core/Range/RangeLearningCard.swift:213`
- **维度**: Accessibility
- **影响**: 用户把字号调大后，CarPlay 设置、CarPlay 主页、扫码、续航自学习这些页面完全不跟随放大；7 处正文/标签只有 10–10.5pt（低于 11pt 下限），`launchSubtitle` 还固定在 16pt 高，补上缩放也会裁切。
- **证据**: `MirrorView+Settings.swift` 48 处、`MirrorView.swift` 15 处、`WiFiQRScannerView.swift` 5 处、`RangeLearningCard.swift` 42 处 `.font(.system(size:))`，合计 **110 处**（`BMSOverlayCard.swift` 7 处按 `cardWidth` 等比派生、属渲染画布，已排除）。例：`MirrorView+Settings.swift:48` `.font(.system(size: 11))`；`RangeLearningCard.swift:213` `.font(.system(size: 10, weight: .medium))`；`MirrorView.swift:609-612` `.font(.system(size: 12.5, weight: .medium)) … .frame(height: 16, alignment: .leading)`。`<11pt` 的 7 处集中在 `RangeLearningCard.swift:204/213/235/242/556/564` 与 `MirrorView+Settings.swift:365`。同一 Tab 的 Dashboard 侧已全部用 `.subheadline/.caption/.footnote` 文字样式（对照 `NativeThemeGallery.swift:42`、`NativeDashboardSettings.swift:213`）。
- **建议**: 统一改为文字样式或 `.system(size:relativeTo:)`；去掉固定 `frame(height:)`；图标尺寸用 `@ScaledMetric`；复用 `Theme.footnote/caption/headline`（`BentoPhoneTheme.swift:19-25`）。优先做 `MirrorView+Settings.swift` 与 `RangeLearningCard.swift`（90 处）。

### [P1] 浅色模式下 systemGreen / Orange / Teal 小字与白字压色块只有 1.9–2.6:1 — `HIG: Accessibility — Contrast`
- **ID**: INS-02
- **位置**: `Polaris/Customizations/Projection/MirrorView+Settings.swift:221`、`Polaris/Customizations/Projection/MirrorView+Settings.swift:288`、`Polaris/Core/Range/RangeLearningCard.swift:78`
- **维度**: Appearance & Theming
- **影响**: 浅色模式下「投屏中」「已启用实测」、选中分段、同步状态等文字对比度 1.9–2.6:1，小字看不清；WCAG AA 要求 ≥4.5:1。
- **证据**: 按 token 十六进制值计算：`Theme.green`(#34C759) 在 `AppleProColors.surface`(#F9FCFF) 上 **2.16:1**，在 12% 绿底上 **1.96:1**；`Theme.orange`(#FF9500) **2.14:1**；`Theme.teal`(#30B0C7) **2.50:1**；白字压 teal **2.57:1**、压 orange **2.20:1**、压 green **2.22:1**；`NativeDashboardSettings.swift:74` 的 `Color.red` **3.55:1**。实例：`chipRow` 选中 `.foregroundStyle(.white)` + `.fill(selected ? tint : …)`（`MirrorView+Settings.swift:221-226`，tint 为 teal/orange，见 140/151 行）；BMS 位置选中白字压 `Theme.green`（288-293）；`RangeLearningCard.swift:76-78` 绿字压 12% 绿底；`StatusPill` 文字用 `color` 压 `color.opacity(0.12)`（`AppleUI.swift:230-238`，`MirrorView.swift:435-436`、`:615-617` 传入 green）。暗色同组 token 8.17–10.55:1，问题只在浅色。
- **建议**: 用自适应语义 token `AppleProColors.charge / warning / danger`（浅色 5.57–5.85:1、深色 8.17–10.55:1）替代 `Theme.green/orange/red` 作前景；填充上的文字用 `AppleProColors.readableInk(on:scheme:)` 或 `onAction`（`AppleProColors.swift:36-46`），不要直接 `Color.white`。

### [P1] 图标按钮 / 空标签开关没有可读名称 — `HIG: Accessibility — VoiceOver labels`
- **ID**: INS-03
- **位置**: `Polaris/Customizations/Projection/MirrorView+Settings.swift:573`、`Polaris/Customizations/Projection/MirrorView.swift:904`、`Polaris/Features/Mirror/WiFiQRScannerView.swift:25`
- **维度**: Accessibility
- **影响**: VoiceOver 只能念 SF Symbol 的通用名（或空白），用户不知道「刷新 Wi-Fi / 裁剪 / 退出全屏 / 关闭扫码 / BMS 叠画开关 / 后台学习开关 / 缩略图按钮」是什么。
- **证据**: 全区域只有 16 个 `accessibility*` 修饰符（其中 `accessibilityHidden` 占 2 个）；`MirrorView+Settings.swift` 仅 1 个 label（572 行）。缺 label 的：`MirrorView+Settings.swift:573-580` Wi-Fi 刷新 32pt 图标按钮；`:477-493` 裁剪 `Menu`（label 只有 `Image(systemName: "crop.rotate")`）；`MirrorView.swift:904-915` 全屏退出按钮（同屏 902 行旋转按钮有 label）；`WiFiQRScannerView.swift:25-32` 关闭 `xmark`；`MirrorView+Settings.swift:263` `Toggle("", isOn: $bmsOverlayEnabled)` 与 `RangeLearningCard.swift:569` `Toggle("", isOn: $keepAlive.isEnabled)` 都是空 label + `.labelsHidden()`；`NativeThemeGallery.swift:207-211` 缩略图按钮的 label 加载后是 `Image(decorative:)`（`NativeThemeThumbnail.swift:17`）→ 无名按钮；`NativeDashboardSettings.swift:68` 仪表地址 `TextField` 的标签是占位符「自动查找 / 默认 IP」，不是「仪表地址」。
- **建议**: 每个 icon-only 按钮加 `.accessibilityLabel`（与可见文字一致，如「刷新 Wi-Fi 名称」「裁剪方式」「退出全屏」）；Toggle 保留可见标题当 label（`Toggle("BMS 叠画", isOn:)` 再 `.labelsHidden()`）；缩略图按钮 `.accessibilityLabel("查看主题 \(theme.displayName)")`；地址 `TextField` 加 `.accessibilityLabel("仪表地址")`。可复用已带 label 的 `AppleProHeaderButton`（`AppleProPageLayout.swift:40-51`）。

### [P1] 选中 / 开关状态只靠颜色，VoiceOver 不播报 — `HIG: Accessibility — Don't rely on color alone / selected state`
- **ID**: INS-04
- **位置**: `Polaris/Customizations/Projection/MirrorView+Settings.swift:202-230`、`Polaris/Customizations/Projection/MirrorView+Settings.swift:326-385`、`Polaris/Features/Dashboard/NativeThemeGallery.swift:157-159`
- **维度**: Accessibility
- **影响**: 自绘选择器的选中 / 开关状态只靠底色和颜色；VoiceOver 用户不知道当前是哪个外观、哪个图标大小、哪些叠画字段开着、是否已收藏、选中了哪条路线。
- **证据**: `MirrorView+Settings.swift` 里 `accessibilityAddTraits` 为 **0** 次（grep）。`chipRow` 选中只有 `fill(selected ? tint : surfaceAlt)` + 文字色（221-226）；BMS 字段 on/off 只有 `foregroundStyle(on ? Theme.brand : Theme.secondary)` 与 12% 底色（371-382）；BMS 位置/尺寸同理（288-293、333-338）；收藏按钮 label 固定为「收藏主题」（`NativeThemeGallery.swift:159`）不随 `favorites.contains` 变化；`DashboardNavigationSheet.swift:62` 的路线选中只有 `checkmark.circle.fill` 图标；`NativeThemeGallery.swift:131-135` 的「避让框」也没有 `isSelected`。反例（做对了）：`NativeThemeGallery.swift:46`、`:240`、`NativeDashboardSettings.swift:125` 都加了 `.accessibilityAddTraits(.isSelected)`。
- **建议**: 自绘选择器加 `.accessibilityAddTraits(.isSelected)` 或 `.accessibilityValue("已选中"/"已开启")`；收藏用 `accessibilityLabel(isFavorite ? "取消收藏" : "收藏")`；路线选中加 trait；更彻底地换成 `Picker(.segmented)` / `Toggle`。

### [P1] 入场错峰、无限脉冲、拖拽弹簧都不响应 Reduce Motion — `HIG: Motion — Reduce Motion`
- **ID**: INS-05
- **位置**: `Polaris/Customizations/Projection/MirrorView.swift:85`、`Polaris/Customizations/Projection/MirrorView.swift:617`、`Polaris/Customizations/Projection/BMSOverlayCard.swift:303`、`Polaris/Core/Range/RangeLearningCard.swift:114`
- **维度**: Accessibility
- **影响**: 开启系统「减弱动态效果」后仍有错峰位移入场、无限呼吸脉冲、拖拽放大弹簧、进度条与退出按钮动画；前庭敏感用户无法关闭。
- **证据**: 全仓只有 `Polaris/Customizations/Design/BentoMainTabBar.swift:7` 读取 `accessibilityReduceMotion`，本区域 **0 处**。`MirrorView.swift:85/88/90` 的 `.staggerIn` → `Motion.swift:14-33` 的 `offset(y: 10)` + spring；`:617` `StatusPill(pulsing: awaitingPicture)` → `AppleUI.swift:228` 的 `Motion.breathe`（`repeatForever`）；`BMSOverlayCard.swift:300-303` `scaleEffect(1.04)` + `.animation(.spring(...), value: dragging)`；`RangeLearningCard.swift:114` `.animation(.easeOut(duration: 0.25), value: progress.progressRatio)`；`MirrorView.swift:954/959`、`MirrorView+Settings.swift:614` 的 `withAnimation`；`PressableStyle.swift:15` 全局按压缩放。
- **建议**: 在 `Motion` / `PressableStyle` / `StatusPill` 里读 `@Environment(\.accessibilityReduceMotion)`（照 `BentoMainTabBar.swift:7`），reduceMotion 时把 stagger / scale / 脉冲换成无位移的淡入或静态圆点；`StatusPill` 的 `pulsing` 在 reduceMotion 下不启动 `Motion.breathe`。

### [P1] 选择 25 km/h 满刻度后，全部主题缩略图显示「原生预览生成失败」 — `Impeccable craft-floor: states — broken state`
- **ID**: INS-06
- **位置**: `Polaris/Features/Dashboard/NativeThemeStore.swift:14`、`Polaris/Features/Dashboard/NativeThumbnailCache.swift:23`、`Polaris/Features/Dashboard/NativeThemeThumbnail.swift:19-32`、`Polaris/Features/Dashboard/NativeDashboardSettings.swift:161-165`
- **维度**: Platform Conformance（状态覆盖）
- **影响**: 设置里「速度表满刻度」提供 25 档，选中后画廊所有缩略图都显示「原生预览生成失败」，而 hero 预览却正常；用户无从恢复，只能改回别的刻度。
- **证据**: `scaleOptions = [25.0, 60, 80, 100, 120]`（`NativeThemeStore.swift:14`）且 `setMaxScale` 接受 25（102-106）；`NativeThumbnailCache.image` 的 guard 只放行 `[60.0, 80, 100, 120]`（`:23`）→ 返回 nil；`NativeThemeThumbnail` 在 nil 时仍写 `renderedKey = requested`（`:29-32`），于是走 `renderedKey == key ? "原生预览生成失败"`（`:19`）。`NativeDashboardPreview` 没有这个 guard，所以 hero 仍渲染，前后矛盾。
- **建议**: 抽一个 `NativeThemeStore.isSupportedScale` 单一来源，`NativeThumbnailCache` 直接引用 `NativeThemeStore.scaleOptions`；要么补 25 档，要么从设置去掉 25；失败态要给出「重试 / 恢复默认」而不是「生成失败」。

### [P1] BMS 叠画的白字 / 半透明白字随背景透明度失效 — `HIG: Accessibility — Contrast`
- **ID**: INS-07
- **位置**: `Polaris/Customizations/Projection/BMSOverlayCard.swift:108`、`Polaris/Customizations/Projection/BMSOverlayCard.swift:121`、`Polaris/Customizations/Projection/BMSOverlayCard.swift:170`、`Polaris/Features/Mirror/BMSOverlayConfig.swift:114`
- **维度**: Appearance & Theming
- **影响**: 叠画背景透明度可在 0.15–0.95 之间调；低档时卡片近乎透明，白色 50% / 42% 的文字与单位压在白底画面上只有约 1.2–1.5:1，投到仪表或预览都读不出。
- **证据**: `%` 单位 `.white.opacity(0.5)`（121）、页脚 `.white.opacity(0.5)`（170）、未连接状态 `.white.opacity(0.42)`（108）；背景渐变 alpha = `backgroundOpacity`（184-186），下限 0.15（`BMSOverlayConfig.swift:114`）。按 token 估算（白底视频 + 默认 0.55）：纯白字 4.0:1、white50 2.2:1；0.15 时 1.4:1 / 1.2:1。
- **建议**: 提高不透明度下限或改用带不透明底的文字（实色 scrim）；把 0.5/0.42 的辅助字提到 ≥0.82 白；用 `AppleProPalette.contrast` 给滑杆两端定对比度合同，默认值要过 4.5:1。

### [P1] 至少 20 处可点区域小于 44×44 pt（含「应用」、上一/下一主题等主操作） — `HIG: Touch targets — 44×44 pt minimum`
- **ID**: INS-08
- **位置**: `Polaris/Features/Dashboard/NativeThemeGallery.swift:200`、`Polaris/Features/Dashboard/NativeThemeGallery.swift:155`、`Polaris/Customizations/Projection/MirrorView+Settings.swift:568`、`Polaris/Core/Range/RangeLearningCard.swift:456`
- **维度**: Accessibility
- **影响**: 主题「应用」、上一/下一主题、收藏、全屏、扫码、刷新、BMS 字段/尺寸、电压/容量预设、顶部 仪表/主题 分段等命中区过小；主操作也中招，误触 / 漏触明显。
- **证据**: `overlayButton` 32×32（`NativeThemeGallery.swift:200`）；缩略图收藏 28×28（215）；「应用」按钮只有 `.font(.caption2).padding(5)`（153-155，约 24pt 高）；避让框胶囊 `.padding(6)`（133）；QR/刷新 32×32（`MirrorView+Settings.swift:568/577`）；BMS 尺寸 32（335）、字段 30（373）、保存 32（624）、裁剪 36（486）、车型 40（518）；`DashboardEntryView.swift:130` 顶部分段 `minHeight: 40`；`RangeLearningCard.swift:389` 电压 36、456 容量 30、525 恢复 42、655 「重置样本」纯文本无 padding；`WiFiQRScannerView.swift:29` 40×40。全仓的 `BentoTokens.tap` 就是 44（`BentoPhoneTheme.swift:16`）却没被用上。
- **建议**: 给命中区统一 `.frame(minWidth: 44, minHeight: 44)` 或 `.contentShape(Rectangle())` 扩热区（视觉可保持 32）；文本按钮加 `.padding(.vertical, 11)`；封装 `IconButton` 默认 44×44；用 `BentoTokens.tap`。

### [P2] 未实现的功能仍用 disabled Toggle 呈现，看起来像「关着的开关」 — `Impeccable craft-floor: states — unavailable 要 clearly unavailable`
- **ID**: INS-09
- **位置**: `Polaris/Features/Dashboard/NativeDashboardSettings.swift:192-197`、`:87`、`:101`、`:107`、`:170`
- **维度**: Platform Conformance
- **影响**: 未接入的功能用 disabled Toggle 表现成「关着的开关」，用户会以为点了能开；同屏 `pending()` 又是无控件的「待接入」行，两种样式不一致。AGENTS 明确要求「clearly unavailable, not fake working toggles」。
- **证据**: `unavailableSwitch` = `Toggle(title, isOn: .constant(false)).labelsHidden().disabled(true)`（192-197），用于 锁屏后台保活(87)、防官方投屏抢屏(101)、下雨天气提醒(107)、网页预览(170)；而 `pending()`（209-220）是不带控件的 HStack + 「待接入」。副标题里有「待接入」，但控件形态仍像可用开关。
- **建议**: 统一用非交互的 `PendingRow`（trailing「待接入」+ `.accessibilityValue("不可用，待接入")`），不要渲染 Toggle；如果保留，至少把 disabled 原因写在行内并给 `accessibilityHint`。

### [P2] 自绘分段 / 选择控件替代系统控件，尺寸与朗读角色不一 — `HIG: Platform controls — segmented / picker`
- **ID**: INS-10
- **位置**: `Polaris/Features/Dashboard/NativeThemeGallery.swift:172-186`、`Polaris/Customizations/Projection/MirrorView+Settings.swift:199-231`、`Polaris/Customizations/Projection/MirrorView+Settings.swift:274-298`、`Polaris/Features/Dashboard/NativeDashboardSettings.swift:113-127`
- **维度**: Platform Conformance
- **影响**: 自绘分段与同屏原生 `.pickerStyle(.segmented)` 的朗读角色、选中反馈、点按高度都不一致（34pt / 44pt / 46pt / 30pt），维护两套。
- **证据**: 数据模式是 3 个自绘 Button `minHeight: 34`（`NativeThemeGallery.swift:172-186`）；`chipRow` 自绘（`MirrorView+Settings.swift:199-231`）；BMS 位置/尺寸/字段自绘按钮（274-385）；氮气配色 4 列自绘 `minHeight: 34`（`NativeDashboardSettings.swift:113-127`）。同一设置文件在 77-81 / 129-131 / 137-139 / 161-165 又用原生 `Picker(.segmented)`。也没有系统控件自带的选中态朗读。
- **建议**: 3–5 项选择改用原生 `Picker(.segmented)`；无法用原生时统一一个 `AppleProSegmented` 组件，补齐 role / value、44pt 命中与 `isSelected`。

### [P2] 长主题名 / 元数据被强制单行截断 — `Impeccable craft-floor: type — overflow / truncation`
- **ID**: INS-11
- **位置**: `Polaris/Features/Dashboard/NativeThemeGallery.swift:148`、`:221`、`:228`、`Polaris/Features/Dashboard/DashboardEntryView.swift:175`
- **维度**: Adaptivity
- **影响**: 主题名 / 风格 + 作者被强制单行截断（没有 `minimumScaleFactor`），长中文名会显示成「…」而无法区分；hero 里名称还与「使用中 / 收藏 / 信息」同挤一行。上游主题目录不在本仓库，**实际最长名称未验证**。
- **证据**: `Text(theme.displayName).font(.subheadline.weight(.semibold)).lineLimit(1)`（148）；缩略图 `displayName` `lineLimit(1)`（221）；`styleTags + " · " + author` `lineLimit(1)`（228）；`Label(theme.displayName, systemImage: "chevron.right")…lineLimit(1)`（`DashboardEntryView.swift:175`）。全文没有 `minimumScaleFactor`。
- **建议**: 名称允许 2 行或 `.minimumScaleFactor(0.85)`；把 hero 的标题行拆成独立一行；用 `.accessibilityLabel(theme.displayName)` 提供全名。

### [P2] CarPlay 主页是固定 VStack 不滚动，小屏 / 错误态会被裁掉 — `HIG: Layout — adaptivity / small screen`
- **ID**: INS-12
- **位置**: `Polaris/Customizations/Projection/MirrorView.swift:72-96`、`:343-344`、`:386`
- **维度**: Adaptivity
- **影响**: 固定 VStack 且不滚动；iPhone SE（375×667）叠加错误提示 / 「将使用…」/ 投仪表展开时，底部内容被推到屏幕外且不能滚，最需要看的失败原因被裁掉。注释说「小屏靠预览区自适应高度」，但预览用 `.aspectRatio(..., contentMode: .fit)`，不会随高度收缩。
- **证据**: `mainContent` = `VStack { LargeTitle; previewSection; launchCard; Spacer(minLength: 0) }`，`.padding(.bottom, 118)`，无 `ScrollView`（74-96）；`streamAspect = 1024.0/480.0`（343-344）→ 375 宽时固定约 161pt 高（386 `.aspectRatio`）；`FullInstrumentTabHost.swift:34-46` 还额外叠 44pt 返回行。错误态 `issueText` 块在 `launchCard` 内（628-640）。
- **建议**: 把 `mainContent` 放进 `ScrollView`（至少 launchCard），或 `.ViewThatFits` / `GeometryReader` 在高度不足时缩小预览；保证 `issueText` 首屏可见。

### [P2] 主题全屏预览竖屏锁定，未利用横屏与 21:9 仪表 — `HIG: Layout — landscape`
- **ID**: INS-13
- **位置**: `Polaris/Features/Dashboard/NativeThemeGallery.swift:68-83`、`Polaris/App/PolarisApp.swift:35`、`Polaris/App/PolarisApp.swift:67-76`
- **维度**: Adaptivity
- **影响**: 主题全屏预览只有竖屏：1024×480 的仪表在 390pt 宽屏上只剩约 183pt 高，全屏意义打折；同 App 的 CarPlay 全屏有旋转按钮，主题全屏却没有。
- **证据**: `fullScreenCover` 里是 `VStack { HStack(标题+完成); Spacer; NativeDashboardPreview(...); Spacer }`（68-83），没有任何方向请求；非 full-runtime 档从未调用 `AppDelegate.setInstrumentRotationAllowed`（仅 `FullInstrumentTabHost.swift:57-59` 在 `#if POLARIS_FULL_RUNTIME` 里调用），`orientationMask` 默认 `.portrait`（`PolarisApp.swift:35`），`supportedInterfaceOrientationsFor` 返回它（67-76）。
- **建议**: 在主题全屏 cover 里允许 `.allButUpsideDown`（或加与 `MirrorView.swift:888-902` 同款「旋转」按钮 + `requestGeometryUpdate`），横屏时按 `model.width/height` 放大预览。

### [P2] 空态 / 加载态 / 权限态缺恢复路径或说明 — `Impeccable craft-floor: states — empty / loading / permission`
- **ID**: INS-14
- **位置**: `Polaris/Features/Dashboard/NativeThemeGallery.swift:57`、`Polaris/Features/Dashboard/DashboardNavigationSheet.swift:32`、`Polaris/Features/Mirror/WiFiQRScannerView.swift:61-66`、`Polaris/Features/Dashboard/FullInstrumentRuntimeLink.swift:152`
- **维度**: Platform Conformance（状态覆盖）
- **影响**: 用户会停在无说明的空白 / 禁用 / 转圈态，不知道下一步。
- **证据**: 筛选为空时只有一行 `Text("当前筛选暂无主题")`，hero 的 `if let theme = focused` 直接不渲染（35-36、57）；高德 Key 未配置时 `Button("搜索")` 被禁用（32），但状态仍是「请输入目的地」，Key 分组在页面最下方（99-114）；相机被拒只 `Text(errorMessage)`（61-66）没有「去设置」；`FullInstrumentRuntimeLink` 的加载是裸 `ProgressView().task { if model.isLoggedIn { … } }`（152），未登录时永远转圈、无文案无失败态。
- **建议**: 空态用 `ContentUnavailableView`（车型选择 sheet 已经这么做，`MirrorView+Settings.swift:689`）；搜索按钮旁显示「请先在下方配置高德 Web 服务 Key」；相机拒绝给 `UIApplication.openSettingsURLString` 按钮；加载态加「正在载入仪表…」并区分未登录 / 失败重试。

### [P2] 卡片内再套圆角底色（嵌套卡片） — `Impeccable craft-floor: nested cards`
- **ID**: INS-15
- **位置**: `Polaris/Core/Range/RangeLearningCard.swift:38`、`:158`、`:255`、`:575`
- **维度**: Appearance & Theming
- **影响**: 一张外卡里又叠 3 个圆角底色块；CarPlay 设置的 `AppleCard` 里再嵌 `RangeLearningSummaryRow` 的圆角块，层级重复、底色 / 描边叠加，视觉噪音高。
- **证据**: `RangeLearningStatusCard` 外层 `.appleProCardSurface(radius:)`（38），内部 `statsRow` 有 `Theme.surfaceAlt.opacity(0.65)` 圆角底（158）、`batterySpecRow`（255）、`backgroundLearningRow`（575）；`MirrorView+Settings.swift:251-270` 的 `AppleCard` 内嵌 `RangeLearningSummaryRow`，后者自身又是 `surfaceAlt` 圆角（`RangeLearningCard.swift:719`）。
- **建议**: 外卡内改用 Divider / 留白，不再叠圆角底色；给 `RangeLearningSummaryRow` 一个「嵌入式」样式（无背景、无圆角）供设置内使用。

### [P2] 非 transport 构建仍说「连接仪表 Wi-Fi 后开始投屏」，但页面上没有投屏入口 — `Impeccable craft-floor: states — unavailable 文案`
- **ID**: INS-16
- **位置**: `Polaris/Features/Dashboard/DashboardEntryView.swift:111-115`、`:198-212`、`:246-251`
- **维度**: Platform Conformance（状态覆盖 / 文案）
- **影响**: 未定义 `POLARIS_NATIVE_TRANSPORT` 的 private preview 构建里，hero 文案「连接仪表 Wi-Fi 后开始投屏。当前仅支持静止台架开发验证。」和「模拟骑行（驱动投屏）」开关仍显示，但页面上没有任何投屏启动入口（`NativeBenchProjectionCard` 只在 `POLARIS_NATIVE_TRANSPORT && DEBUG` 编译）。用户照着文案找不到「开始投屏」。
- **证据**: bench card 在 `#if canImport(NinebotDashCore) && POLARIS_NATIVE_TRANSPORT && DEBUG`（111-115）；非该 flag 下 `projectionStatus` 恒为「未投屏」、`projectionDetail` 恒为该文案（198-212）；「模拟骑行（驱动投屏）」的 `.disabled` 也只在同一 flag 下（248-250）。`POLARIS_NATIVE_TRANSPORT` 仅在 `PolarisIntegration/NativeSmoke/Package.swift:11` 的 smoke 编译里定义（`PolarisIntegration/README.md:50`）。
- **建议**: 非 transport 构建把 hero 改成「当前构建未启用原生投屏」，把「模拟骑行（驱动投屏）」改为「模拟预览」并只影响预览；或把启动入口放进普通构建（即使不可用也要说明）。

### [P3] 设置里连续两个 `Divider()` — `Impeccable craft-floor: spacing — redundant separator`
- **ID**: INS-17
- **位置**: `Polaris/Features/Dashboard/NativeDashboardSettings.swift:85-86`
- **维度**: Appearance & Theming
- **证据**: `Divider()` 紧挨着 `Divider()`，位于「仪表地址」块与「画面帧率」块之间（84-86）；行距 10（202）下出现两条相邻 0.5pt 分隔线。
- **建议**: 删掉一个。

### [P3] BMS 叠画状态点的零偏移彩色光晕 + 卡片彩色阴影 — `Impeccable slop: colored glow shadows`
- **ID**: INS-18
- **位置**: `Polaris/Customizations/Projection/BMSOverlayCard.swift:105`、`:191`
- **维度**: Appearance & Theming
- **证据**: 状态点 `.shadow(color: accent.opacity(0.7), radius: flowSize * 0.28)`（105，零偏移彩色光晕）；卡片 `.shadow(color: accent.opacity(…), radius: 8, y: 2)`（191，彩色光晕阴影）。`craft-floor.md` 的 Depth 规则：「零偏移彩色光晕是装饰」。
- **建议**: 删掉状态点光晕，用实心色点 + 文字；卡片阴影改黑色低透明或去掉。

### [P3] BMS 叠画里 8 处 raw hex / RGB — `HIG: Color & materials — semantic colors`
- **ID**: INS-19
- **位置**: `Polaris/Customizations/Projection/BMSOverlayCard.swift:41`、`:47`、`:55-57`、`:154`、`:184-185`
- **维度**: Appearance & Theming
- **证据**: 8 处 `Color(hex:)` / `Color(red:green:blue:)` 在视图里：充放电蓝 `0x38BDF8`、SOC 红/橙/绿 `0xEF4444/0xF59E0B/0x22C55E`、暗色渐变 RGB；不随深浅色 / 高对比度调整，与 token 体系脱节。
- **建议**: 集中到 `BMSOverlayPalette` 或 `AppleProPalette` 的语义条目；叠画如需固定暗色主题，也请命名 token 并注明不随外观切换。

### [P3] 切换 仪表/主题 或打开设置会重置画廊筛选状态 — `Impeccable craft-floor: states — state preservation`
- **ID**: INS-20
- **位置**: `Polaris/Features/Dashboard/DashboardEntryView.swift:98-108`、`:68`
- **维度**: Platform Conformance
- **证据**: 主题画廊是 `else` 分支里的条件视图（104）；切回「仪表」或打开设置（`showingSettings` 为 true 时 `if !showingCarPlay && !showingSettings` 不渲染）会销毁 `NativeThemeGallery` 的 `@State`：`category`、`style`、`inspected`、`simulated`、`mode` 全部重置（`NativeThemeGallery.swift:12-19`）。
- **建议**: 把筛选状态提到 `NativeThemeStore` 或 `DashboardEntryView`；用 `@SceneStorage` 持久化 category / style。

### [P3] 导航「路线方案」步骤列表最多 80 行，未懒加载 — `Impeccable: Performance — unvirtualized list`
- **ID**: INS-21
- **位置**: `Polaris/Features/Dashboard/DashboardNavigationSheet.swift:75-77`
- **维度**: Performance
- **证据**: `ForEach(Array(route.steps.prefix(80).enumerated()), id: \.offset) { … Text(step.instruction) }` 在 `ScrollView` 的 `VStack` 中，最多 80 行一次性创建（非 `LazyVStack`）。
- **建议**: 换 `LazyVStack` / `List`，或折叠成前 N 步 + 展开。

## 系统性模式

1. **同一 Tab 里两套排版 / 无障碍标准。** Dashboard 新层（`NativeThemeGallery`、`NativeDashboardSettings`、`DashboardReferenceRows`）已用文字样式、`appleProCardSurface`、`isSelected` trait 和 44pt 筛选胶囊；CarPlay / Mirror 旧层（`MirrorView`、`MirrorView+Settings`、`RangeLearningCard`）仍是 110 处固定字号、`Theme.green/orange` 系统色、几乎零 `accessibility` 修饰符。根因是 Apple Pro 迁移只覆盖了 Dashboard，`APPLE_PRO_DESIGN.md:17,26` 自述「CarPlay 设置、native instrument settings cards 待验收」；修复杠杆是现成的共享组件（`AppleProSectionLabel`、`appleProCardSurface`、`AppleProSelectionStyle`、`AppleProHeaderButton`）。
2. **无障碍属性是逐处补丁，不是组件默认值。** 整个 Instrument 区域（9 个主视图文件约 4700 行 SwiftUI）只有 16 个 `accessibility*` 修饰符；`MirrorView+Settings.swift` 仅 1 个 `accessibilityLabel`。`AppleProHeaderButton` 已经示范了「44pt + label」的正确写法却没被 icon button 复用。杠杆：把 label / 44pt / isSelected / Reduce Motion 下沉到共享 icon-button 与 segmented 组件。
3. **44pt 只写在 token 里。** `BentoTokens.tap = 44`、`AppleProSelectionStyle` 的 `minHeight: 44` 都正确，但 `frame(width: 32/28/30/36/40)` 仍然遍地（≥20 处），且覆盖了「应用」「上一/下一主题」这类主操作。杠杆：`IconButton` 组件默认 44×44，视觉尺寸与命中区分开。
4. **对比度绕过已经达标的 ApplePro 语义色。** `AppleProColors.charge/warning/danger`（5.57–5.85 / 8.17–10.55）和 `readableInk(on:scheme:)` 已经存在，但 Mirror 设置与 RangeLearningCard 仍直接用 `Theme.green/orange/teal` 和 `Color.white`，浅色模式 1.9–2.6:1。杠杆：静态 gate 增加「system 色作前景」检查，替换为语义 token。
5. **常量两份维护导致漂移。** `NativeThemeStore.scaleOptions` 有 25，`NativeThumbnailCache` 的 guard 没有 25 → 25 档让全部缩略图「生成失败」。杠杆：把允许值收成一个 `static let`，两处引用同一来源并加单测。
6. **状态覆盖只做到成功路径。** 空筛选的 hero 消失、Key 未配置无就地说明、相机被拒无动作、加载只有裸 `ProgressView`、未实现功能用 disabled Toggle、非 transport 构建仍说「开始投屏」。根因是视图层没有 `LoadState`/`PendingRow` 统一表达；杠杆是统一 empty / loading / unavailable / permission 四种组件。

## 做得好的地方

- **主题画廊的渲染架构**：`LazyVGrid` 双列（`NativeThemeGallery.swift:58-60`）、`NativeThumbnailCache` actor 20 条 LRU（`NativeThumbnailCache.swift:9-50`）、缩略图最大宽 360、`NativeThemeThumbnail` 的 `.task(id:)` 可取消；未审过主题不生成占位图（`NativeThemeSelection.canRender`），失败文案明确（「预览待核查 / 加载中 / 生成失败」）。
- **原生预览的串行与节能**：`NativePreviewRenderer` actor（`NativeDashboardPreview.swift:7-24`）串行渲染；`.task(id: key)` 在 tab / 前后台 / routeRevision 变化时取消；`.still` 只渲染一帧就 `return`（161）；不伪造实时数据，明确标「主题预览 · 非实时画面」「模拟骑行 · 非实时车速」「电池端功率 · 非电机输出」（`NativeDashboardPreview.swift:72`、`DashboardEntryView.swift:161`）。
- **CarPlay 视频层**：`CPVideoFrameHub` 在接收线程分发、`CPDisplaySurface` 解码在专用串行队列（`CPPreviewView.swift:138-165`、`:219`）；触摸 ≤60Hz 合并（`:486-601`）；全屏时 `paused` 停卡片订阅避免双路解码（`:117-122`）；0.8s 无帧补关键帧、解码失败自动恢复（`:154-159`、`:297-324`）。
- **无障碍的正确样本**：画廊分类 / 风格筛选有 `.accessibilityAddTraits(.isSelected)`（`NativeThemeGallery.swift:46/240`）；上一/下一/全屏/收藏/信息覆盖按钮都有 `accessibilityLabel`（`:159/161/201/216`）；`DashboardEntryView` 齿轮 48pt 带「设置」label（`:140`）；`SheetHeader` 关闭 44×44 + 「关闭」label（`AppleUI.swift:646-654`）。
- **原生控件的选择**：设置用 `Toggle` / `Slider` / `Picker(.segmented)` / `Menu`；车型选择用原生 `List` + `.searchable` + `ContentUnavailableView.search`（`MirrorView+Settings.swift:685-746`）；危险动作有 `confirmationDialog`（`DashboardEntryView.swift:76-81`、`DashboardSuniuSheet.swift:69-72`、`NativeBenchProjectionCard.swift:38-49`），文案说明后果。
- **Apple Pro 颜色契约**：正文 / 次要 / 强调对比达标（`AppleProColors.label/secondary/action` 5.66–15.06:1，`selectionInk` on `selectionFill` 6.97 / 9.47）；`NativeDashboardSettings` 整屏用文字样式与 `AppleProSectionLabel`（带 `.isHeader`）；`BentoTokens` 与 `AppleProColors` 均为自适应。
- **诚实的失败与边界文案**：`issueText` 把预检失败原因内联显示而非弹窗（`MirrorView.swift:628-640`、`762-772`）；「仪表地址无效，请输入有效 IPv4 地址」（`NativeDashboardSettings.swift:73`）、「当前筛选暂无主题」（`NativeThemeGallery.swift:57`）、「暂无新鲜设备数据」（`DashboardBatteryStatusCard.swift:14`）；`RangeLearningCard` 区分「实测续航」/「官方续航」兜底。
- **保留控制器、隐藏层隔离**：`FullInstrumentTabHost` 常驻同一 `MirrorView`（不销毁 controller），用 `opacity` + `allowsHitTesting` + `accessibilityHidden` 控制隐藏层（`FullInstrumentTabHost.swift:27-55`）；切 tab / 后台停 bench、停 Suniu（`DashboardEntryView.swift:69-75`、`:84-89`）。
- **横屏路径存在**：CarPlay 全屏有 44pt 旋转按钮 + `requestGeometryUpdate`（`MirrorView.swift:888-902`、`:935-949`）；full runtime 仪表 tab 允许 `allButUpsideDown`（`FullInstrumentTabHost.swift:57-59`）。

## 误报排查（已核对，不列为发现）

- **BMS 叠画的等比字号不算 Dynamic Type 违规**：`BMSOverlayCard.swift:62-68` 的 `cardWidth * 0.09` 等按卡片宽度推导，与 `ImageRenderer` 烧录共用，属仪表画布；INS-01 的 110 处已剔除这 7 处。
- **44pt 合格项不重复计**：`SheetHeader` 关闭 44×44（`AppleUI.swift:650`）、`AppleProHeaderButton` 44×44、`appleProSelection` 筛选胶囊 `minHeight: 44`（`AppleProSelectionStyle.swift:10`）、`previewActionButton` 44 高（`MirrorView.swift:416`）、开始按钮 48 高（`:799`）、`DashboardReferenceRow` 整行 60 高（`DashboardReferenceRows.swift:35`）、CarPlay 全屏两个按钮 44（`:896`、`:910`）、BMS 位置 46 高（`MirrorView+Settings.swift:290`）、chipRow 44 高（`:223`）——均合格，未计入 INS-08。
- **`Theme.secondary` 对比度没问题**：`AppleProColors.secondary` 在 surface/canvas 上浅色 5.66–6.53:1、深色 8.38–9.34:1，不是 INS-02 的对象；问题只出在 `Theme.green/orange/teal` 与白字压 tint。
- **`Theme.tertiary` 与 `Theme.secondary` 同值**：都映射 `AppleProColors.secondary`（`Theme.swift:15-16`），是冗余别名，不是缺陷，未报。
- **`NativeThemeGallery` 的 `accessibilityAddTraits` 是有的**：分类（46）和风格（240）都加了 `.isSelected`，不能并入 INS-04；INS-04 只列没加的自绘选择器（chipRow / BMS 位置尺寸字段 / 收藏 / 路线 / 避让框）。
- **`NativeDashboardSettings` 的大部分设置不是自绘**：帧率、触发方式、灵敏度、满刻度、仪表尺寸都是原生 `Picker`，不算 INS-10；INS-10 只列自绘的 4 组。
- **`StatusPill(pulsing:)` 默认 false**：只有 `MirrorView.swift:617` 传 `awaitingPicture` 时真的在呼吸，因此只按实际触发的连接等待态计入 INS-05；不把 `AppleUI.swift` 里的默认值当装饰。
- **`BMSOverlayCard` 的 `backgroundOpacity` 滑杆是产品功能**：不反对可调；报的是最低档时文字对比度失守（INS-07），不是「不该有滑杆」。
- **`DashboardEntryView` 的 `.system(size: 21)`**（`:137`）是齿轮图标而非文本，不计 INS-01。
- **主题画面、缩略图、仪表渲染结果**属授权 artwork/renderer，按 brief 不复色、不评判；INS-06 只针对缩略图失败文案（缓存 guard 不一致），不针对画面。
- **「原生预览加载中」「原生渲染失败」「正在准备原生预览」**是真实状态，不是假数据；未列为「假状态」。
- **未验证项**：真实渲染 / 深色 / 大字号截图、上游 `ContentView`（full runtime）的横屏与无障碍、实际最长主题名、键盘避让与焦点滚动——均未在源码外假设。

## 建议的维度评分

| 维度 | 建议分（0–4） | 依据 |
|---|---|---|
| Accessibility | 1 | 110 处固定字号（7 处 <11pt）击穿 Dynamic Type；`MirrorView+Settings` 仅 1 个 accessibilityLabel，5 个 icon-only 按钮 + 2 个空 label Toggle 无名；选中态只靠颜色；Reduce Motion 全区域 0 处；浅色对比 1.9–2.6:1；≥20 处 <44pt 命中区（含「应用」）。 |
| Performance | 3 | `LazyVGrid` + actor LRU 20 缩略图缓存 + 串行渲染 + 取消；视频解码离开主线程、触摸 60Hz 合并、全屏停双路解码；扣分：导航步骤 80 行 `VStack` 未懒加载（INS-21）、画廊 hero 5fps 预览持续渲染、1s 轮询多处。 |
| Appearance & Theming | 2 | Apple Pro 自适应 token 与 `selectionInk`/`selectionFill` 对比达标；但浅色 systemGreen/Orange/Teal 小字 1.9–2.6:1、BMS 叠画 raw hex + 彩色光晕、嵌套卡片、双分隔线。 |
| Platform Conformance | 2 | 原生 sheet / Toggle / Picker / List / searchable / confirmationDialog 使用正确；但自绘分段、选中态无 trait、disabled Toggle 伪装「待接入」、状态覆盖缺口（空/加载/权限/Key）、非 transport 构建投屏文案无入口。 |
| Adaptivity | 2 | Dashboard 用 `ScrollView` + 文字样式；CarPlay 主页固定 VStack 不滚动（SE 错误态被裁）、主题全屏竖屏锁定、长主题名 `lineLimit(1)` 截断；Dynamic Type 在旧层完全不增长。 |

**合计 10/20（Acceptable — significant work needed）。**
