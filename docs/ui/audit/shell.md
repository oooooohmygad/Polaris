# Impeccable UI 审计 — App Shell / Ride / Map / Login / Settings / Widget（2026-12-17 静态审计）

> 范围：`Polaris/App/**`、`Polaris/Features/Login/**`、`Polaris/Features/Settings/**`、`Polaris/Features/Ride/**`、`Polaris/Features/Map/**`、`Polaris/Features/Update/**`、`Polaris/Core/Design/**`、`Polaris/Customizations/Design/**`、`Polaris/Customizations/Settings/**`、`Polaris/Branding/StartupAnimation.swift`、`PolarisWidget/**`、`Polaris/Core/Personalization/**`；基线 commit 626fc7b；方法：源码级 native audit（无模拟器截图）。另用 `tools/ui_audit/impeccable_ui_check.py` 对 51 个文件跑了一次静态扫描（本次运行快照）：282 条（P1 179 / P2 75 / P3 28），所有行号已在 626fc7b 核对。

## 结论
- 审核屏幕：22 个（含 3 种 Widget 尺寸、2 个 Live Activity、7 个弹层/菜单）；文件：51 个 Swift 文件
- 发现：P0 0 / P1 7 / P2 19 / P3 4
- 一句话结论：壳层结构与 Apple Pro token 已到位，但共享组件层的固定字号、Reduce Motion 缺失、图标按钮无标签与两类对比度失败让它整体**未合规**；回放时间轴与自绘 Tab 栏是平台一致性最薄弱的两处。未运行模拟器，VoiceOver 朗读顺序、最大 Dynamic Type 截断与真机键盘遮挡标注为「未验证」。

## 屏幕覆盖清单

| 屏幕 / 浮层 | 主要文件 | 结论 | 备注 |
|---|---|---|---|
| 启动品牌动画层 | `Polaris/Branding/StartupAnimation.swift` | 通过 | Reduce Motion 分支、`UIFontMetrics` 缩放；1.26s 不可跳过（SHL-30） |
| 登录（手机号 / Token 双模式） | `Polaris/Features/Login/LoginView.swift` | 有问题 | SHL-01、05、07、17、23、25 |
| 免责声明 Sheet | `Polaris/Features/Settings/DisclaimerSheet.swift` | 有问题 | 正文用 `.body`/`.footnote`/`.headline`（好）；「最后更新」11pt 固定字号（SHL-01、26），高亮用 `Theme.orange`（SHL-07） |
| 主壳 / 四 Tab 导航 | `Polaris/App/MainTabView.swift`、`Polaris/Customizations/Design/BentoMainTabBar.swift` | 有问题 | 自绘 Tab 栏（SHL-11）、固定 118 留白（SHL-24）；Reduce Motion/Transparency 已处理（好） |
| 我的（设置主页面） | `Polaris/Features/Settings/SettingsView.swift` | 有问题 | SHL-01、07、22、24、28 |
| 外观模式 Menu | `Polaris/Features/Settings/SettingsView.swift:86` | 通过 | 原生 `Menu`；`accessibilityLabel("外观：…")` |
| 赞赏作者 Sheet | `Polaris/Customizations/Settings/AuthorRewardContent.swift` | 通过 | `SheetShell`、赞赏码有 `accessibilityLabel`、缺图有 fallback 文案 |
| 诊断日志 Sheet 外壳 | `Polaris/Customizations/Settings/SettingsCustomEntries.swift` | 通过（未验证） | `NavigationStack` + 「关闭」；日志内容来自 runtime，未审 |
| 版本更新 Sheet（手动 / 自动） | `Polaris/Features/Update/AppUpdateViews.swift` | 有问题 | SHL-01、06、07、26 |
| 版本更新入口行 | `Polaris/Features/Update/AppUpdateViews.swift:6` | 有问题 | SHL-27；`hasNew` 绿字（SHL-07） |
| 全部行程（列表 / 多选 / 月度总览） | `Polaris/Features/Ride/RideHomeView.swift` | 有问题 | SHL-01、04、05、09、10、13、19、20 |
| 月份选择 Sheet | `Polaris/Features/Ride/RideHomeView.swift:903` | 有问题 | SHL-01、05、06（「确定」白字叠 brand） |
| 轨迹回放（3D/2D、时间轴、速度曲线） | `Polaris/Features/Ride/RideReplayView.swift`、`Polaris/Features/Ride/ReplayMap.swift` | 有问题 | SHL-01、02、03、04、05、06、13、19、21 |
| 车辆位置地图 `TrackMapView` | `Polaris/Features/Map/TrackMapView.swift` | 有问题 | SHL-01、04、05、07、08、26 |
| 车辆页地图容器 `VehicleMapView` | `Polaris/Features/Map/VehicleMapView.swift` | 有问题 | SHL-08、13 |
| 速度图例 `TrackSpeedLegend` | `Polaris/Features/Map/MapAppearance.swift:76` | 有问题 | 有 `accessibilityLabel`；9pt 文案（SHL-26） |
| 小组件 · 小 | `PolarisWidget/PolarisWidget.swift` | 有问题 | SHL-14、15、16 |
| 小组件 · 中 | `PolarisWidget/PolarisWidget.swift` | 有问题 | 同上 |
| 小组件 · 大 | `PolarisWidget/PolarisWidget.swift` | 有问题 | 同上 |
| 充电 Live Activity（锁屏 + 灵动岛） | `PolarisWidget/ChargeLiveActivity.swift` | 有问题 | stale 处理优秀（好）；固定字号（SHL-01、14） |
| 投屏 Live Activity（锁屏 + 灵动岛） | `PolarisWidget/CastLiveActivity.swift` | 有问题 | stale 状态清楚（好）；固定字号（SHL-01、14） |
| 壁纸 / 主题数据层（`ThemeStore` 等） | `Polaris/Core/Personalization/VehicleTheme.swift`、`VideoBackdrop.swift`、`WallpaperStore.swift` | 通过 | 本区无独立视图；选择 UI 归 `vehicle.md`；`BackdropError` 文案有恢复建议 |

> 由 `SettingsView` 打开的 `SigninPanel` / `SigninDetailSheet`（`Polaris/Features/Vehicle/SigninPanel.swift`）属 vehicle 审计范围，本报告不重复评分；`Polaris/Core/Range/RangeLearningCard.swift` 由 instrument 审计，已跳过。
> 静态扫描：`fixed-font-size` 162、`tiny-text` 30、`raw-color-literal` 31、`line-limit-one` 28、`animation-without-reduce-motion` 9、`icon-button-unlabeled` 8、`repeat-forever` 7、`colored-glow-shadow` 6、`on-tap-gesture` 1（按 51 文件范围过滤）。

## 发现

### [P1] 固定字号系统性绕过 Dynamic Type（220 处 `.system(size:)`，19 个文件） — `IMP-A11Y-03` / `IMP-ADAPT-02`
- **ID**: SHL-01
- **位置**: `Polaris/Core/Design/AppleUI.swift:106`、`Polaris/Features/Ride/RideReplayView.swift:348`、`Polaris/Features/Login/LoginView.swift:170`
- **维度**: Accessibility
- **影响**: 用户把系统字号调大后，状态胶囊、按钮、行程指标、更新说明、回放读数与 Widget 都不变大；低视力用户无法用系统字号读取主要流程的文案。
- **证据**: 本区 51 文件共 220 处 `.font(.system(size:))`（checker 判定其中 162 处为文本，其余多为图标字号），`relativeTo:` 使用 0 处；`RideReplayView` 41、`RideHomeView` 34、`PolarisWidget` 31、`AppUpdateViews` 31、`AppleUI` 19。共享组件全部写死：`SectionHeader` 13pt（`AppleUI.swift:106`）、`StatusPill` 13pt（`:231`）、`PrimaryButton` 17pt（`:289`）、`SoftBanner` 15pt（`:340`）、`InfoRow` 15pt（`:591`/`:595`）、`SheetHeader` 副标题 13pt（`:636`）、`ToastView` 14pt（`:249`）。登录页 UIKit 字段同样固定：`field.font = .systemFont(ofSize: 17)`（`LoginView.swift:314`）与 `.monospacedSystemFont(ofSize: 14…)`（`:361`），且未设 `adjustsFontForContentSizeCategory`。例：`Text("轨迹回放").font(.system(size: 20, weight: .semibold))`（`RideReplayView.swift:347-348`）。
- **建议**: 文本改用系统文本样式（`.body`/`.footnote`/`.caption`）或 `.font(.system(size: 13, relativeTo: .footnote))`；UIKit 字段用 `UIFontMetrics(forTextStyle:).scaledFont` + `adjustsFontForContentSizeCategory = true`（`StartupAnimation.swift:41-51` 已是范本）；在 `AppleUI` 增加统一 `themeFont` 修饰器并批量替换；数值读数可保留固定字号，但必须配 `.minimumScaleFactor`。

### [P1] 动效几乎不响应「减弱动态效果」 — `IMP-A11Y-05` / `IMP-MOTION-03`
- **ID**: SHL-02
- **位置**: `Polaris/Core/Design/AppleUI.swift:141`、`Polaris/Core/Design/Motion.swift:9`、`Polaris/Features/Login/LoginView.swift:164`
- **维度**: Accessibility
- **影响**: 开启 Reduce Motion 的用户仍会看到骨架屏闪烁、状态点脉冲、充电光晕、登录切换和回放追车镜头的持续运动，可能引发不适。
- **证据**: 本区 51 个文件里只有 2 处读取 `accessibilityReduceMotion`（`BentoMainTabBar.swift:7`、`StartupAnimation.swift:75`）；全量 17 处 `withAnimation`、11 处 `.animation(`、10 处 `.scaleEffect(`、7 处 `repeatForever`。例：`SkeletonBar` 0.85s 无限呼吸（`AppleUI.swift:141`）、`StatusPill` 2.8s 脉冲（`:228`）、`RingProgress` 充电 glow（`:452`）、`ChargingBar` 扫光/闪电脉冲（`:544`/`:547`）、`PressableStyle` 缩放（`PressableStyle.swift:15`）、登录模式切换 `withAnimation(Motion.spring)`（`LoginView.swift:164`）、行程返回拖拽 `.animation(Motion.quick…)`（`RideHomeView.swift:91`）、`ReplayMap` 60fps 3D 追车镜头与标注入场弹簧（`ReplayMap.swift:645-707`、`:786-796`）。checker `animation-without-reduce-motion` 命中 9 个文件（`MainTabView`、`RootView`、`AppleUI`、`Motion`、`PowerButton`、`PressableStyle`、`LoginView`、`RideHomeView`、`SettingsView`）。
- **建议**: 把「是否减弱动效」下沉到 `Motion` / `PressableStyle` / `StaggerIn` 与 AppleUI 动画入口（加 `@Environment(\.accessibilityReduceMotion)` 的 ViewModifier）；`repeatForever` 只在 Reduce Motion 关闭时启动；回放提供「不追车、静态全景」替代；以 `BentoMainTabBar` 的 `reduceMotion ? nil : …` 写法为模板。

### [P1] 回放时间轴与速度曲线是纯 DragGesture 自绘控件，VoiceOver 无法调节 — `IMP-A11Y-02` / `IMP-PLAT-04`
- **ID**: SHL-03
- **位置**: `Polaris/Features/Ride/RideReplayView.swift:1197`、`Polaris/Features/Ride/RideReplayView.swift:1284`、`Polaris/Features/Ride/RideReplayView.swift:651`
- **维度**: Accessibility
- **影响**: 视障用户无法在播放/暂停后拖动定位进度，也读不到当前进度；14pt 高的时间轴对精细操作也偏难。
- **证据**: `ReplayTimeline` 用 `GeometryReader` + `Capsule` + `.gesture(DragGesture(minimumDistance: 0))` 计算 progress（`:1197-1226`），外层仅 `.frame(height: 14)`（`:1227`），全程没有 `.accessibilityElement`、`.accessibilityValue`、`.accessibilityAdjustableAction`；`SpeedCurve` 同样只有 DragGesture（`:1284-1290`）。文件里唯一的系统 `Slider` 在 `playbackBar`（`:651`）里，而 `playbackBar` 未被 `body` 引用（`body` 只调用 `fullMap`；`:615` 的 `playbackBar` 是死代码），即当前界面没有任何可被读屏调节的进度控件。
- **建议**: 给时间轴加 `.accessibilityElement(children: .ignore)`、`.accessibilityLabel("回放进度")`、`.accessibilityValue("\(Int(progress * 100))%")` 与 `.accessibilityAdjustableAction`（±5%）；用 `.contentShape(Rectangle())` 把可点高度扩到 ≥44pt；或回收 `playbackBar` 里的系统 `Slider`；速度曲线同样加可调 action。

### [P1] 多处纯图标按钮没有 VoiceOver 名称 — `IMP-A11Y-01`
- **ID**: SHL-04
- **位置**: `Polaris/Features/Ride/RideHomeView.swift:140`、`Polaris/Features/Ride/RideReplayView.swift:922`、`Polaris/Features/Map/TrackMapView.swift:167`
- **维度**: Accessibility
- **影响**: VoiceOver 只会读出符号名（“chevron left” / “play fill”），用户不知道是返回、关闭、播放还是上个月。
- **证据**: checker `icon-button-unlabeled` 在本区命中 8 处：`RideHomeView.swift:140`（返回）、`:180`（关闭）、`:258`/`:287`（上/下月）、`RideReplayView.swift:335`（返回）、`:922`（播放/暂停）、`:617`（未使用的 `playbackBar`）、`TrackMapView.swift:167`（`circleButton` 同时用于关闭与回到车辆位置）。本区 52 处 `Button` 标识符只有 17 处 `accessibilityLabel`。例：`Button { shiftMonth(-1) } label: { Image(systemName: "chevron.left") … } .buttonStyle(…)`（`RideHomeView.swift:258-266`）之后没有任何 label；`RideReplayView.swift:922-940` 的播放/暂停按钮只有 `Image(systemName:)`。
- **建议**: 补中文动作标签：「返回」「关闭」「上个月」「下个月」「播放」「暂停」「关闭地图」「回到车辆位置」；`circleButton(icon:action:)` 增加 `label` 参数；可复用 `AppleProHeaderButton` 的 `label` 模式（`AppleProPageLayout.swift:40-49`）。

### [P1] 主流程点击目标普遍小于 44×44 pt — `IMP-A11Y-04`
- **ID**: SHL-05
- **位置**: `Polaris/Features/Login/LoginView.swift:215`、`Polaris/Features/Ride/RideHomeView.swift:258`、`Polaris/Features/Ride/RideReplayView.swift:954`
- **维度**: Accessibility
- **影响**: 手指稍偏就点不中；「获取验证码」、月份箭头、回放速率等主流程控件尤其明显。
- **证据**: 登录「获取验证码」= 12.5pt 文本 + 上下 6pt 内边距 ≈ 27pt 高（`LoginView.swift:215-227`）；「《免责声明》」链接仅 12pt 文本（`:70-78`）；`RideHomeView` 返回/关闭 34×34（`:146`、`:186`）、月份箭头 28×28（`:264`、`:293`）、「多选」14pt 文本无 padding（`:172`）、「回放」≈38pt 高（`:242`）；`RideReplayView` 返回/全屏 40×40（`:341`、`:364`）、地图上关闭/全览/夜景 40/36/36（`:728`、`:750`、`:764`）、3D/2D 切换 ≈34pt（`:779-792`）、速率 40×32（`:960`）；`TrackMapView.circleButton` 40×40（`:171`）；Widget 控件 36×36（`PolarisWidget/PolarisWidget.swift:539`）。`BentoPhoneTheme.tap = 44`（`:16`）已定义却未用于这些控件。
- **建议**: 统一加 `.frame(minWidth: 44, minHeight: 44)` + `.contentShape(Rectangle())`（不放大视觉尺寸）；文本按钮用 `.padding(.vertical, 12)` 或封装 `HitTarget` 修饰器；速率按钮/3D 切换至少 44 高；Widget 保留 36pt 视觉但扩大 `contentShape`。

### [P1] 深色模式白字叠 `Theme.brand`（#5CC8FF）仅 1.88:1 — `IMP-A11Y-06` / `IMP-THEME-02`
- **ID**: SHL-06
- **位置**: `Polaris/Features/Update/AppUpdateViews.swift:513`、`Polaris/Core/Design/PowerButton.swift:23`、`Polaris/Features/Ride/RideHomeView.swift:241`
- **维度**: Appearance & Theming
- **影响**: 深色模式的主操作按钮（下载更新、解锁、回放、确定）文字几乎读不清。
- **证据**: `Theme.brand` 深色解析为 `accentDark 0x5CC8FF`，`white on #5CC8FF = 1.88:1`（浅色 `#0B61B8` 为 6.15:1，所以只在深色回归）。`UpdatePrimaryStyle` 写死 `.foregroundStyle(.white)` + `.fill(Theme.brand…)`（`AppUpdateViews.swift:512-518`）；`PowerButton.contentColor = locked ? .white : Theme.brand`（`PowerButton.swift:22-23`）；`RideHomeView` 的「回放」「确定」白字（`:241`、`:972`）；`RideReplayView` 播放按钮渐变 `[Theme.brand, 0x4B5BFF]` 上的白字（`:928-938`）。而 `AppleProPalette.onAccentDark (0x061524) on accentDark = 9.79:1`，`AppleProPaletteTests` 断言了 ≥4.5；`AppleProColors.onAction` / `readableInk(on:scheme:)` 已存在（`AppleUI.swift:292` 的 `PrimaryButton` 就用对了）。
- **建议**: 所有 brand 填充上的文字统一用 `AppleProColors.onAction` 或 `AppleProColors.readableInk(on: color, scheme: colorScheme)`；在 `Theme` 暴露 `onBrand` 并禁止 `.white` 直接叠 accent；为「深色 brand 填充 + 前景」补对比度契约测试。

### [P1] 状态色文本对比度不达标：浅色 system 色 1.95–3.55:1，深色白胶囊 1.88–2.06:1 — `IMP-A11Y-06` / `IMP-THEME-03`
- **ID**: SHL-07
- **位置**: `Polaris/Features/Settings/SettingsView.swift:197`、`Polaris/Features/Update/AppUpdateViews.swift:50`、`Polaris/Features/Login/LoginView.swift:117`
- **维度**: Appearance & Theming
- **影响**: 浅色模式下「已登录」「发现新版本」、错误提示、未签到等状态文字对低视力用户不可读；「NEW/最新」白字徽标同样不达标。
- **证据**: `StatusPill(text:"已登录", color: Theme.green)`（`SettingsView.swift:197`）把 13pt 文本画成 systemGreen，叠在 12% green 胶囊上 → 1.96:1；`hasNew ? Theme.green : Theme.secondary`（`AppUpdateViews.swift:50`、`:245`）；`pickHint` 11pt `Theme.orange`（`RideHomeView.swift:230`）；登录错误 12pt `Theme.red`（`LoginView.swift:117`）→ 3.45:1；`TrackMapView` 锁状态用 `Theme.brand`/`Theme.orange` 叠 `Color.white.opacity(0.85)` 胶囊（`:128`、`:131`）→ 深色 1.88 / 2.06:1；`NEW`/`最新` 白字叠 `Theme.green` → 2.22:1（`AppUpdateViews.swift:56`、`:464`）。而 AA 的语义 token 已存在：`AppleProColors.charge` 5.57、`warning` 5.85、`danger` 5.84（浅色 vs `surfaceLight`）。
- **建议**: 状态文本改用 `AppleProColors.charge/warning/danger`（都有 light/dark 双值）；徽标改「浅 tint 底 + 深 ink」而不是实心 systemGreen + 白字；`TrackMapView` 的锁胶囊用 `AppleProColors.surface` 自适应底，不要 `Color.white.opacity(0.85)`。

### [P2] 2D 地图被强制浅色，回放 chrome 却按「深色地图」取白字 — `IMP-THEME-02`
- **ID**: SHL-08
- **位置**: `Polaris/Features/Map/MapAppearance.swift:8`、`Polaris/Features/Ride/RideReplayView.swift:249`、`Polaris/Features/Ride/RideReplayView.swift:855`
- **维度**: Appearance & Theming
- **影响**: 深色模式进入 2D 回放/车辆地图时底图仍是亮的，回放顶部白字与深色渐变按错误假设取色，画面割裂且局部对比不稳。
- **证据**: `MapAppearance.apply` 设 `map.overrideUserInterfaceStyle = .light`（`:8`），`VehicleMapView.swift:26` 与 `ReplayMap` 的 2D 分支（`RideReplayView.swift:425` 调 `MapAppearance.apply`）都用它；但 `mapIsDark = cinematic ? nightMode : mapOnDark`（`:249`）在 2D 下等于系统深色 → `placeLine` 取白字（`:855`）且顶部渐变取黑（`:805`）。`:246-248` 的注释写「2D 跟随系统主题」，与实现矛盾。
- **建议**: 去掉 `.light` 或按 `colorScheme` 设 `overrideUserInterfaceStyle`；若坚持浅色底图，则让 `mapIsDark` 在 2D 恒为 false 并改用浅色 chrome。

### [P2] 行程列表把网络失败显示成「本月暂无骑行记录 / 没有更多」 — `IMP-STATE-01` / `IMP-STATE-04`
- **ID**: SHL-09
- **位置**: `Polaris/Features/Ride/RideHomeView.swift:743`、`Polaris/Features/Ride/RideHomeView.swift:677`、`Polaris/Features/Ride/RideHomeView.swift:772`
- **维度**: Platform Conformance（状态覆盖）
- **影响**: 断网时用户以为本月没骑行；加载更多失败一次后列表永久显示「没有更多骑行记录了」，只能下拉刷新重来。
- **证据**: `RideTrackService.tracks/monthInfo` 在网络错误时返回 nil（`RideTrackService.swift:112`、`:116`）；`loadMonth` 直接 `?? []`（`RideHomeView.swift:743-746`），于是 `merged`/`days` 都空 → `errorText` 不会被赋值（只在 `:772` 的 `days.contains(where: mileage > 0)` 分支才设）→ 落到空状态文案「本月暂无骑行记录」（`:66-71`）。`loadMore` 的 `?? []`（`:677-680`）→ `fresh.isEmpty` → `noMorePages = true`（`:688-692`）→ 永久「没有更多骑行记录了」（`:651-655`）。
- **建议**: 保留 `nil`（用 `Result` 或 `isNetworkFailure`）区分「失败」与「空」；失败时设 `errorText` 并给「重试」按钮（banner 已支持）；`loadMore` 失败不要写 `noMorePages`，保留已加载数据。

### [P2] 层级流程用 `fullScreenCover` + 自绘边缘手势替代系统导航 — `IMP-PLAT-01` / `IMP-PLAT-02` / `IMP-PLAT-06`
- **ID**: SHL-10
- **位置**: `Polaris/Features/Ride/RideHomeView.swift:92`、`Polaris/Features/Ride/RideHomeView.swift:203`、`Polaris/Features/Vehicle/VehicleView.swift:214`
- **维度**: Platform Conformance
- **影响**: 没有系统返回按钮/交互式转场；返回只靠 34pt 的自绘箭头或 32pt 宽的边缘手势；用户肌肉记忆的「左缘拖动跟手返回」被替换成「松手才 dismiss」。
- **证据**: `VehicleView` 用 `.fullScreenCover` 打开 `RideHomeView`（`VehicleView.swift:214-216`）；`RideHomeView` 在 y≥118 的 32pt 宽区域挂 `DragGesture(minimumDistance: 14)`（`:92-102`、`:203-219`），结束时才 `dismiss()`，无交互式 pop；返回箭头 34×34（`:140-149`）。`onDisappear` 还硬编码 `statusBarStyle = .lightContent`（`:110`）。
- **建议**: 列表层级改用 `NavigationStack` push（`fullScreenCover` 留给沉浸式 `RideReplayView` 亦可），让系统 back 手势与返回按钮生效；若必须 cover，内部也套 `NavigationStack` 并保留系统返回。此条按 P2 记：手势仍可用，未到「edge-swipe 被禁用」的 P1。

### [P2] 自绘悬浮 Tab 栏取代 `TabView`：缺系统 Tab 行为 — `IMP-PLAT-01`
- **ID**: SHL-11
- **位置**: `Polaris/App/MainTabView.swift:101`、`Polaris/Customizations/Design/BentoMainTabBar.swift:21`、`Polaris/App/MainTabView.swift:113`
- **维度**: Platform Conformance
- **影响**: 再次点当前 Tab 不会滚回顶部/回根（`guard !selected else { return }`），没有系统 tab bar 的语义与自动 inset，页面只能靠手写 padding 给胶囊让位；系统辅助功能（tab 分组/焦点）也享受不到。
- **证据**: `MainTabView` 用 `ZStack { 四个 pageHost; if !(detailActive && tab == .device) { BentoMainTabBar } }`（`:101-117`），页面常驻 + opacity 切换；`BentoMainTabBar.swift:21` 对已选 tab 直接 return；`detailActive` 用 `PreferenceKey` 手动隐藏 tab bar（`:71`、`:113`）。正面：`accessibilityLabel`、`.isSelected`、`minHeight: 48`、Reduce Motion/Transparency 都处理了。
- **建议**: 评估 iOS 26 的 `TabView`（系统液态玻璃 tab bar，图标+文字天然可见）或给自绘栏补「再次点击滚到顶」并公布 bar 高度（见 SHL-24）。若保留自绘为 owner 设计方向，请在 `DESIGN.md` 记明并接受该项规则偏离。

### [P2] 共享 AppleUI 组件用无限脉冲与零偏移彩色光晕 — `IMP-VISUAL-07` / `IMP-VISUAL-08`
- **ID**: SHL-12
- **位置**: `Polaris/Core/Design/AppleUI.swift:446`、`Polaris/Core/Design/AppleUI.swift:529`、`Polaris/Core/Design/AppleUI.swift:228`
- **维度**: Appearance & Theming
- **影响**: 状态点、充电环、电量条在全局 18 个文件里反复脉冲发光，与 Apple Pro 的克制基调冲突，也加重前庭敏感用户负担。
- **证据**: `RingProgress` 充电时 `.shadow(color: charging ? color.opacity(glow ? 0.75 : 0.22) : .clear, radius: 8)`（`:446`）零偏移光晕 + 0.9s `repeatForever`（`:452`）；`ChargingBar` 扫光 + 闪电 `.shadow(color: Theme.green.opacity(boltPulse ? 0.7 : 0.2), radius: 4)`（`:529`）与两个 `repeatForever`（`:544`/`:547`）；`StatusPill` `.scaleEffect(pulsing && breathe ? 1.35 : 1)`（`:227`）+ `Motion.breathe` 2.8s（`Motion.swift:9`），`StatusPill` 在 18 个文件出现（含定义）；`SkeletonBar` 0.85s 呼吸（`:141`）。
- **建议**: 充电/连接状态用静态图标 + 文本（或只保留一次性的进度动画）；去掉零偏移彩色 shadow，改 `Theme.cardShadow` 或无边；`repeatForever` 仅在 Reduce Motion 关闭时启用；`StatusPill` 默认 `pulsing: false`。

### [P2] Ride 视图内 31 处原始颜色字面量绕过 token — `IMP-THEME-01`
- **ID**: SHL-13
- **位置**: `Polaris/Features/Ride/RideReplayView.swift:736`、`Polaris/Features/Ride/RideHomeView.swift:519`、`Polaris/Features/Map/VehicleMapView.swift:201`
- **维度**: Appearance & Theming
- **影响**: 这些颜色不随深浅色切换（如行程缩略图底色 `0xEEF2F6`、起终点 `0x22C55E/0xF97316`），深色模式下出现亮块/亮字；改品牌色还要逐处改。
- **证据**: checker `raw-color-literal` 在本区 31 条（`RideReplayView` 20、`RideHomeView` 7、`VehicleMapView` 4；`ReplayMap`/`MapAppearance`/`Core/Design/**` 在 allowlist 内不计）。有效界面例：`Color(hex: 0x34D399)` / `0xFB923C` 起终点（`RideReplayView.swift:736-737`）、`0xF2F3F5` 顶部渐变（`:805`）、`0xEEF2F6` 缩略图底（`RideHomeView.swift:570`）、`0x22C55E`/`0xF97316` 起点终点点（`:519-520`）、`0x4B5BFF` 播放渐变（`RideReplayView.swift:933`）。
- **建议**: 换成 `AppleProColors.charge/warning/action`，或把成对的 `routeStart/routeEnd` 语义 token 加进 `AppleProPalette`（带 dark 值）；缩略图底用 `AppleProColors.elevated`。数据可视化色板可留在 allowlist 文件内。

### [P2] Widget 固定字号 + 9–10pt 小字，不随 Dynamic Type 缩放 — `IMP-A11Y-03` / `IMP-VISUAL-01`
- **ID**: SHL-14
- **位置**: `PolarisWidget/PolarisWidget.swift:165`、`PolarisWidget/PolarisWidget.swift:193`、`PolarisWidget/ChargeLiveActivity.swift:22`
- **维度**: Accessibility
- **影响**: 把系统字号调大后小组件和 Live Activity 的字号不变；胎压 9pt、积分/盲盒 10pt 已低于 11pt 下限，年长用户难以辨认。
- **证据**: `PolarisWidget.swift` 31 处、`ChargeLiveActivity` 18 处、`CastLiveActivity` 11 处 `.font(.system(size:))`；如胎压 9pt（`:165`、`:170`）、small「今日 +N」10pt（`:216`）、灵动岛标题 12pt（`ChargeLiveActivity.swift:22`）、副行 10pt（`:25`）。0 处 `relativeTo:`。
- **建议**: 用 `.font(.caption2/.caption)` 等文本样式（Widget 支持 Dynamic Type）；9pt 提到 ≥11pt 或删掉非必要信息；配 `minimumScaleFactor`/`ViewThatFits` 防截断。

### [P2] Widget 不显示数据时效，时钟看起来像「刚刚更新」 — `IMP-STATE-01`
- **ID**: SHL-15
- **位置**: `PolarisWidget/PolarisWidget.swift:581`、`PolarisWidget/PolarisWidget.swift:34`、`PolarisWidget/PolarisWidget.swift:94`
- **维度**: Platform Conformance（状态覆盖）
- **影响**: 快照可能因刷新失败/网络断开而过期，但小组件右上角显示的是当前时钟（HH:mm），用户会误以为电量/坐垫/锁车状态是实时的，可能据此操作车辆。
- **证据**: `timeText` 用 `Date()` 现算（`:581-585`）并在 header/pointsCorner 展示（`:347`、`:391`）；`snap.updatedAt` 只在 sample（`:94`）赋值，界面从未展示；时间线 5 分钟一次（`:34`）。对比：`ChargeLiveActivity` 已用 `context.isStale` + 「上次更新 HH:mm」区分（`ChargeLiveActivity.swift:38`、`:56`、`:154`）。
- **建议**: 用 `snap.updatedAt` 显示「更新于 HH:mm」，超过阈值（如 15 分钟）显示「数据可能已过期」或降低强调；与 Live Activity 的 stale 处理保持一致。

### [P2] Widget 锁车按钮的 VoiceOver 名称是状态而不是动作 — `IMP-A11Y-01` / `IMP-STATE-03`
- **ID**: SHL-16
- **位置**: `PolarisWidget/PolarisWidget.swift:496`、`PolarisWidget/PolarisWidget.swift:550`
- **维度**: Platform Conformance（文案 / 可访问性）
- **影响**: 读屏听到「已锁车，按钮」时不知道点按会解锁（反之亦然）。
- **证据**: `controlButton(intent: WidgetLockIntent(), … label: snap.locked ? "已锁车" : "已开锁")`（`:496`），该 label 直接作 `.accessibilityLabel(label)`（`:550`）；而 `WidgetLockIntent.title` 是「开关锁」（`WidgetIntents.swift:83`）。
- **建议**: `.accessibilityLabel(snap.locked ? "解锁" : "关锁")` + `.accessibilityValue(snap.locked ? "已锁车" : "已开锁")`；文案用「动词+对象」而不是状态句。

### [P2] 登录输入框关闭了 AutoFill，且 token 占位符不是可访问标签 — `IMP-PLAT-04` / `IMP-A11Y-01`
- **ID**: SHL-17
- **位置**: `Polaris/Features/Login/LoginView.swift:322`、`Polaris/Features/Login/LoginView.swift:373`、`Polaris/Features/Login/LoginView.swift:361`
- **维度**: Platform Conformance
- **影响**: 短信验证码不能从系统短信自动填充，手机号也不能自动填；读屏用户进入 Token 输入框时听不到字段名称。
- **证据**: 两个 `LoginKitField` 共用 `field.textContentType = .none`（`:322`），验证码没有 `.oneTimeCode`、手机号没有 `.telephoneNumber`；`LoginKitArea` 的占位符是手加的 `UILabel`（`:373-379`），`UITextView` 自身无 accessibilityLabel；`view.textContentType = .none`（`:370`）。
- **建议**: 手机号 `.textContentType(.telephoneNumber)`、验证码 `.textContentType(.oneTimeCode)`（`keyboardType` 已是 numberPad）；给 `UITextField`/`UITextView` 设 `.accessibilityLabel`（「手机号」「短信验证码」「Access Token」）；Token 占位符用 `attributedPlaceholder` 或 `.accessibilityLabel`。

### [P2] Toast 与登录错误出现时不向 VoiceOver 播报 — `IMP-A11Y-10`
- **ID**: SHL-18
- **位置**: `Polaris/Core/Design/AppleUI.swift:244`、`Polaris/Core/Design/AppleUI.swift:260`、`Polaris/Features/Login/LoginView.swift:114`
- **维度**: Accessibility
- **影响**: 视障用户看不到「操作失败」「已复制」等瞬时提示，误以为操作成功。
- **证据**: `ToastView` 只有 `.accessibilityAddTraits(.updatesFrequently)`（`:260`），没有任何 announcement；`updatesFrequently` 只影响朗读节奏，不触发播报。`ToastView` 被 5 个文件使用（Vehicle / Signin / Lamp 等）。登录错误 `if let message { Text(message) … }`（`LoginView.swift:114-120`）也是静默出现。
- **建议**: 出现时 `UIAccessibility.post(notification: .announcement, argument: text)`（或 iOS 17+ 的 `AccessibilityNotification`），登录错误同理并可把焦点移过去；给 Toast 加 `.accessibilityElement(children: .combine)`。

### [P2] 起/终点仅靠绿橙圆点区分；多选行没有选中语义 — `IMP-A11Y-07` / `IMP-A11Y-02`
- **ID**: SHL-19
- **位置**: `Polaris/Features/Ride/RideHomeView.swift:519`、`Polaris/Features/Ride/RideReplayView.swift:736`、`Polaris/Features/Ride/RideHomeView.swift:452`
- **维度**: Accessibility
- **影响**: 色觉障碍用户/读屏用户无法分辨哪行是起点哪行是终点；多选模式下听不出哪些行程已勾选。
- **证据**: `placeLine(text:tint:)` 只画同尺寸 6pt `Circle().fill(tint)` 后接地址文本（`RideHomeView.swift:536-549`），调用处只有绿 `0x22C55E` / 橙 `0xF97316` 两种颜色（`:519-520`）；回放页 `placeLine(color:text:onMap:)` 同样只有绿/橙（`RideReplayView.swift:736-737`、`:845-862`）。`rideRow` 的勾选只是 `Image(systemName: checked ? "checkmark.circle.fill" : "circle")`（`RideHomeView.swift:487`），Button 没有 `.accessibilityAddTraits(.isSelected)` / `accessibilityValue`。
- **建议**: 文案前加「起点」「终点」（或 `accessibilityLabel("起点 \(text)")`），圆点改不同形状（空心/实心）；多选 Button 加 `.accessibilityValue(checked ? "已选" : "未选")` 与 `.isSelected`。

### [P2] 行程缩略图在滚动时对全部轨迹点重复投影 — Performance
- **ID**: SHL-20
- **位置**: `Polaris/Features/Ride/RideHomeView.swift:571`、`Polaris/Features/Ride/RideHomeView.swift:1001`
- **维度**: Performance
- **影响**: 长行程（10 秒一点，数小时可达上千点）的列表滚动时，每行 `Canvas` 都要做多次 O(n) 映射，可能掉帧。
- **证据**: 每行 `thumb(track)` → `RouteThumbnail(points: track.points)`（`:571`）→ `Canvas` 里 `let lats = points.map…; let lngs = points.map…`（`:1006-1009`）并逐点建 path（`:1024-1028`），无降采样、无缓存；`Canvas` 每次重绘都重算。
- **建议**: 按 `track.id` 预计算并缓存降采样后的归一化点（例如 ≤120 点）或离屏位图；用 `Canvas(opaque: …)` / `rendersAsynchronously`；或抽 `RideTrackThumbnailCache`。

### [P2] ReplayMap 3D 车模在暂停时仍连续 60fps 渲染 — Performance
- **ID**: SHL-21
- **位置**: `Polaris/Features/Ride/ReplayMap.swift:1045`、`Polaris/Features/Ride/ReplayMap.swift:1097`、`Polaris/Features/Ride/ReplayMap.swift:1113`
- **维度**: Performance
- **影响**: 回放页停留（暂停/查看）时 `SCNView` 仍持续渲染，耗电发热；页面退出前一直运行。
- **证据**: `sceneView.rendersContinuously = true`（`:1045`）、`preferredFramesPerSecond = 60`（`:1046`）；`apply(...)` 里 `sceneView.rendersContinuously = showModel && modelScene != nil && glbFile == nil`（`:1097`）与 `sceneView.isPlaying = true`（`:1113`）未判断 `playing`。
- **建议**: 用 `playing`（或 `followEnabled`）控制 `rendersContinuously` / `isPlaying`；在 `didMoveToWindow` / `onDisappear` 暂停；GLB WebView 的 `jhSetPaused` 已有（`:1277-1281`），可对齐。

### [P2] 「退出登录」无二次确认，立即清空会话 — `IMP-STATE-07`
- **ID**: SHL-22
- **位置**: `Polaris/Features/Settings/SettingsView.swift:271`、`Polaris/Core/AppModel.swift:265`
- **维度**: Platform Conformance（状态 / 文案）
- **影响**: 页面底部的全宽按钮误触一次就退出，需要重新登录（还要重新走短信验证码），且不可撤销。
- **证据**: `logoutButton` 直接 `withAnimation(Motion.spring) { model.logout() }`（`:271-274`），`logout()` 清空 `client.clearSession()`、车辆与电池缓存（`AppModel.swift:265-279`）；本文件没有 `confirmationDialog`/`alert`。
- **建议**: 加 `confirmationDialog("退出登录？", isPresented:)` + 破坏性按钮「退出登录」+「取消」，说明不会删除本机数据/偏好。

### [P2] 登录方式切换是手写分段控件 — `IMP-PLAT-04`
- **ID**: SHL-23
- **位置**: `Polaris/Features/Login/LoginView.swift:160`
- **维度**: Platform Conformance
- **影响**: 没有系统 Segmented Control 的选中朗读/键盘焦点/动态字号固有行为；`matchedGeometryEffect` 动画还绕过了 Reduce Motion（见 SHL-02）。
- **证据**: `HStack(spacing: 4) { ForEach(Mode.allCases) { Button { … } label: { Text… .frame(minHeight: 44) … matchedGeometryEffect } } }`（`:160-189`）。已加 `.accessibilityAddTraits(mode == item ? .isSelected : [])`（`:184`），故按 P2 记（默认 P1 下调：仅两项且已暴露 selected）。
- **建议**: `Picker("登录方式", selection: $mode) { … }.pickerStyle(.segmented)`；若保留自绘，补 `accessibilityValue` 与 Reduce Motion。

### [P2] 固定 118pt 底部留白不随 Tab 栏高度 / Dynamic Type 增长 — `IMP-ADAPT-02`
- **ID**: SHL-24
- **位置**: `Polaris/Customizations/Design/AppleProPageLayout.swift:7`、`Polaris/Features/Settings/SettingsView.swift:47`
- **维度**: Adaptivity
- **影响**: 大字号下 tab 栏的 `caption2` 文本与 `minHeight: 48` 会撑高胶囊，而页面底部仍固定留 118pt，最后一行内容可能被悬浮 Tab 栏压住；各页手写值（VehicleView 128/104、Device 118、Settings 118）也不一致。
- **证据**: `bottomClearance = 118`（`AppleProPageLayout.swift:7`）用于 `SettingsView.swift:47` 与 `DeviceTabView.swift:174`；`BentoMainTabBar` 高度由内容（`caption2` + icon + padding 6）决定，没有向页面公布真实高度；`VehicleView` 另写 `.padding(.bottom, 128)` / `104`（`VehicleView.swift:72`、`:163`）。
- **建议**: 把 Tab 栏改成 `safeAreaInset(edge: .bottom)` 的布局（自动 inset），或通过 `PreferenceKey` 发布实际高度；至少用 `@ScaledMetric(relativeTo: .caption2)` 计算留白。

### [P2] 登录页关闭了键盘安全区且没有 ScrollView，SE 上提交按钮可能被键盘盖住 — `IMP-ADAPT-03`
- **ID**: SHL-25
- **位置**: `Polaris/Features/Login/LoginView.swift:56`、`Polaris/App/RootView.swift:26`、`Polaris/Features/Login/LoginView.swift:40`
- **维度**: Adaptivity
- **影响**: 在 667pt 高度的 iPhone 上弹出数字键盘（约 260pt）后，内容无法滚动、不会避让，登录按钮/免责声明可能被键盘遮挡。**未在模拟器验证**（静态推算）。
- **证据**: `LoginView` 用 `.locksKeyboardAvoidance()`（`:56`），`RootView` 又对 LoginView 加 `.ignoresSafeArea(.keyboard)`（`:26`）；`body` 是非滚动的 `ZStack { VStack { header; dialog; disclaimerFooter; Spacer } }`（`:35-55`）；`KeyboardAvoidance.applyLoginLock()` 通过私有 selector 把 safeAreaRegions 设为 1（`KeyboardAvoidanceLock.swift:23-26`、`:71-79`）。按代码尺寸估算，头部+表单卡+页脚 ≈500pt，SE 可用高度 ≈667−260=407pt。
- **建议**: 用 `ScrollView` + `.scrollDismissesKeyboard(.interactively)` + `ScrollViewReader` 聚焦到当前字段；保留「点背景收起键盘」；提交按钮用 `safeAreaInset(edge: .bottom)` 常驻；不建议全局关闭系统键盘避让。

### [P2] 30 处 <11pt 功能文本 — `IMP-VISUAL-01`
- **ID**: SHL-26
- **位置**: `Polaris/Features/Ride/RideHomeView.swift:404`、`Polaris/Features/Ride/RideReplayView.swift:1234`、`Polaris/Features/Map/MapAppearance.swift:84`
- **维度**: Appearance & Theming
- **影响**: 9–10pt 的中文标签（「耗时/均速/极速」、时间轴起止时刻、速度图例「慢/快」、胎压）在户外强光下很难读，也低于 11pt 下限。
- **证据**: checker `tiny-text` 30 条。例：`RideHomeView.swift:404`（图表日期 10pt）、`:561`（`rideMetric` 标签 10pt）；`RideReplayView.swift:1234`（时间轴起止 10pt）、`:1359`（峰值 10pt）；`MapAppearance.swift:84`/`:95`（图例 9pt）；`TrackMapView.swift:124`（锁图标 9pt）；`PolarisWidget/PolarisWidget.swift:165`（胎压 9pt，已并入 SHL-14）。这些多为说明/刻度，不是唯一信息，故 P2。
- **建议**: 统一升到 `.caption2`（11pt）或更高；极小的纯装饰/刻度在 `DESIGN.md` 明确豁免并记录。

### [P3] 「版本更新」入口行没有复用 `AppleProSettingsRow`，与同组行不一致 — `IMP-THEME-04`
- **ID**: SHL-27
- **位置**: `Polaris/Features/Update/AppUpdateViews.swift:39`、`Polaris/Customizations/Settings/AppleProSettingsRows.swift:14`
- **维度**: Appearance & Theming
- **影响**: 同一张「应用与支持」卡片里，更新行的图标 28pt 无瓦片、标题 17pt 固定字号、副标题 12pt，与上下行的 36pt 图标瓦片 / `.body` / `.footnote` 不一致，看起来像另一个组件。
- **证据**: `UpdateEntryCard` 自己拼 `HStack`：`Image(systemName:).frame(width: 28, height: 28)`、`Text("版本更新").font(.system(size: 17))`、副标题 12pt（`:39-51`）；`AppleProSettingsRow` 是 36×36 图标瓦片 + `.body` + `.footnote` + `minHeight: 52`（`:13-29`）。
- **建议**: 复用 `AppleProSettingsRow` 或 `AppleProSettingsLink`（trailing 放 NEW 徽标），只保留 `hasNew` 状态文案。

### [P3] 顶层「我的」用固定 LargeTitle 自绘头，未用 `navigationTitle`，滚动不折叠 — `IMP-PLAT-09`
- **ID**: SHL-28
- **位置**: `Polaris/Features/Settings/SettingsView.swift:30`、`Polaris/Core/Design/AppleUI.swift:57`
- **维度**: Platform Conformance
- **影响**: 没有系统大标题的滚动收窄/导航栏融合效果；标题长期占高，小屏内容更少。非阻断。
- **证据**: `SettingsView` 把 `LargeTitle("我的") { appearanceMenu }` 放在 `ScrollView` 之外的 `VStack` 里（`:29-49`），没有 `NavigationStack`/`navigationTitle`；`LargeTitle` 只是 `Text(...).font(Theme.largeTitle)`（`AppleUI.swift:69-87`）。`AppleProSectionLabel` 有 `.isHeader`，但这个自绘头没有 header trait。
- **建议**: 顶层页用 `NavigationStack { ScrollView … .navigationTitle("我的") }` 获取系统大标题折叠；或在 `LargeTitle` 加 `.accessibilityAddTraits(.isHeader)` 并记录为有意偏离。

### [P3] `AppleUI.SectionHeader` 缺少 `.isHeader` trait — `IMP-A11Y-08`
- **ID**: SHL-29
- **位置**: `Polaris/Core/Design/AppleUI.swift:97`
- **维度**: Accessibility
- **影响**: VoiceOver 的「按标题跳转」找不到这些分组标题；新组件 `AppleProSectionLabel` 已加，旧的没有。
- **证据**: `SectionHeader` 仅 `Text(text).font(.system(size: 13, weight: .semibold))…`（`:104-112`），无 `.accessibilityAddTraits(.isHeader)`；对照 `AppleProPageLayout.swift:16` 的 `AppleProSectionLabel` 有该 trait。
- **建议**: 给 `SectionHeader` 补 `.accessibilityAddTraits(.isHeader)`，或统一迁移到 `AppleProSectionLabel`。

### [P3] 启动动画固定约 1.5s 且不可跳过 — `IMP-MOTION-04`
- **ID**: SHL-30
- **位置**: `Polaris/Branding/StartupAnimation.swift:135`、`Polaris/Branding/PolarisBrand.swift:35`
- **维度**: Platform Conformance
- **影响**: 每次冷启动都被品牌动画占用约 1.26s 才进入 App；对频繁打开、快速查看车辆的用户是延迟（Reduce Motion 下已缩短为 400ms）。
- **证据**: `dismiss(window, after: holdMs/1000, duration: dismissMs/1000)`（`:135-139`）；`holdMs = 1260`、`dismissMs = 240`（`Polaris/Branding/PolarisBrand.swift:35-36`）；Reduce Motion 分支 `reducedHoldMs = 400`（`:37`）；无点击跳过。
- **建议**: 允许轻点跳过，或把 hold 降到 ~600ms；保留 Reduce Motion 的 400ms 分支。属 owner 品牌动效，改动前先确认。

### 已排除的假阳性（核对后未计入）

- **44pt 合格项**：`AppleProHeaderControl` 16pt 图标放在 44×44 frame（`AppleProPageLayout.swift:34`）、`BentoMainTabBar` item `minHeight: 48`、`SheetHeader` 关闭 44×44（`AppleUI.swift:650`）、`AppleProSelectionStyle` `minHeight: 44`（`:10`）——未计入 SHL-05。
- **死代码不按用户可见界面记**：`RideReplayView` 的 `routeCard` / `metricsCard` / `speedCard` / `placeCard` / `footnote` / `playbackBar` / `locationBanner` 与 `RouteCanvas` 均未被 `body` 引用（`body` 只调用 `fullMap`）；只把 `playbackBar` 的 `Slider` 当作「当前时间轴没有系统 Slider」的证据。
- **`onTapGesture` 合理用法**：`LoginView.swift:38` 的背景点按只用于收起键盘，不是控件的唯一入口——未计 `IMP-A11Y-09`。
- **allowlist 内的原始色**：`VehicleTheme.swift` 的 43 处是壁纸目录数据；`ReplayMap.swift`（12 个 `UIColor`）、`MapAppearance.swift`（9 个）与 `Core/Design/**` 在 checker 白名单内——不计 SHL-13；只把 31 条非 allowlist 字面量计入。
- **数值读数的固定字号**：`MetricChip` 20pt（`AppleUI.swift:380`）、`RideHomeView.swift:504` 的 20pt km、`RideReplayView.swift:482` 的 21pt 数值都带 `.minimumScaleFactor` 与 `.monospacedDigit()`，不单独判 Dynamic Type 违规（仍包含在 SHL-01 的计数里）。
- **不是仅靠颜色**：`StatusPill` 自带文案（「已连接」）；`TrackMapView` 的锁状态有「已上锁/未上锁」文字——未计 `IMP-A11Y-07`（对比度问题另见 SHL-07）。
- **对比度正确的实现**：`PrimaryButton` 用 `readableInk(on:scheme:)`（`AppleUI.swift:292`）；`AppleProColors.onAction` 在其它区域已有正确用法（如 `VehicleActionControls.swift:45`）——未计入 SHL-06。
- **`StartupAnimation` 的 Dynamic Type**：`UIFontMetrics(forTextStyle: .headline).scaledFont` + `adjustsFontForContentSizeCategory = true`（`:41-51`）合规，未计入 SHL-01。
- **`RingProgress` / `ChargingBar` 的读屏值**：调用处紧邻显示同一数值的文本（`HeroStage` 的 SOC 文本、`SigninPanel` 的「本轮进度」）——未判「关键数值不可读」；只记动效/光晕。
- **`sheetChrome` 隐藏系统把手**：`SheetHeader` 自绘了 36×5 把手（`AppleUI.swift:623-626`）——合规，未报。
- **`AppleProSettingsRow` 的 Toggle**：`labelsHidden()` + `accessibilityLabel("坐垫联动")`（`SettingsView.swift:118-121`）——合规。
- **`RideHomeView` 的 `fullScreenCover` 有可用边缘手势**：未判「edge-swipe 被禁用」P1，按 SHL-10 记 P2。

## 系统性模式

1. **AA 对比度 token 存在，视图却绕开它。** `AppleProPalette` 的 `onAccentDark` / `charge` / `warning` / `danger` 都过了 `AppleProPaletteTests` 的 ≥4.5 断言，但视图层还在用 `Theme.brand` + `.white`、`Theme.green/orange/red`（system 色）。根因：旧 `Theme` 兼容桥没有 `onBrand`，也没有把状态色重映射到 AA token。杠杆：`Theme` 增 `onBrand = AppleProColors.onAction`，把 `Theme.green/orange/red` 指向 `charge/warning/danger`，并加「accent 填充 + 前景」的对比度契约测试。
2. **没有排版系统：220 处固定字号、0 处 `relativeTo:`。** 共享 `AppleUI` 与 Ride / Widget / Update 各自写死 9–40pt；`Theme.largeTitle/headline/…` 只覆盖少数文字样式。杠杆：在 `AppleUI` 提供语义 text style 修饰器并批量替换；数值读数保留 `.minimumScaleFactor` 白名单；把 `fixed-font-size` 门禁的既有基线逐文件清零。
3. **动效没有统一的 Reduce Motion 闸门。** 51 个文件仅 2 处读取 `accessibilityReduceMotion`；`Motion`、`PressableStyle`、`StaggerIn` 与 AppleUI 的循环动画都没有条件分支。杠杆：在 `Motion` 提供带环境判断的 helper，`repeatForever` 收敛到一处；回放提供静态替代。
4. **可点区域由图标 frame 决定，`Theme.tap = 44` 基本没用上。** 28 / 34 / 36 / 40pt 的图标按钮遍布 Ride / Map / Login。杠杆：加 `.hitTarget()` 修饰器或统一 `IconButton` 组件（`AppleProHeaderButton` 已是对的样子）；对仅 `Image(systemName:)` 的 Button 默认 minWidth/minHeight 44。
5. **自绘交互原件替代系统控件。** 自绘 Tab 栏、登录分段器、回放时间轴、`fullScreenCover` 返回手势。杠杆：优先 `TabView` / `Picker(.segmented)` / `Slider` / `NavigationStack`；至少给自绘控件补 accessibility value 与 adjustable action。
6. **状态与错误覆盖是「乐观空态」。** 网络 `nil` 被 `?? []` 吃掉，变成「暂无骑行 / 没有更多」；Widget 无 stale 指示；toast / 错误不播报。杠杆：领域层保留 `nil`（或 `Result`），UI 区分 error / empty / stale，统一 announcement helper。
7. **原始色值集中在 Ride / Map，2D 地图被强制浅色。** 31 条非 allowlist 字面量 + `MapAppearance.apply` 的 `.light`；深色模式出现亮块、白字、亮底图。杠杆：补成对语义 token，去掉 `.light` 或让 chrome 跟真实地图明暗走。
8. **无障碍标注是事后补丁。** 52 个 `Button` 只有 17 处 `accessibilityLabel`；多选/选中没有 value；起终点靠颜色。杠杆：把 label / 44pt / isSelected / Reduce Motion 下沉到共享组件，并纳入新组件验收。
9. **固定留白不随内容增长。** `bottomClearance = 118` 与各页手写 104/128 不一致，不随 Dynamic Type 与 tab bar 实际高度变化。杠杆：`safeAreaInset` 或发布 bar 高度。

## 做得好的地方

- **`BentoMainTabBar` 是 Reduce Motion / Reduce Transparency 的范本**：`accessibilityReduceMotion` 决定 `selectionAnimation = nil`、`symbolEffect(.identity)`、`scaleEffect` 关闭（`:7-13`、`:28`、`:30`、`:39`、`:55`）；Reduce Transparency 时用实色 `Capsule` 回退（`:69-70`、`:87-89`）；只有导航 chrome 用玻璃，内容用实色；`accessibilityLabel` + `.isSelected`（`:42-43`）；`minHeight: 48`。
- **`StartupAnimation` 的 Reduce Motion 与 Dynamic Type 做对了**：`UIAccessibility.isReduceMotionEnabled` 分支缩短 hold、去掉位移与全部动画（`:75-94`）；`UIFontMetrics(forTextStyle: .headline).scaledFont` + `adjustsFontForContentSizeCategory = true`（`:41-51`）；`accessibilityElementsHidden`（`:19`、`:71`）。
- **对比度契约已存在且通过**：`AppleProPaletteTests` 对 18 对前景/背景断言 ≥4.5:1（含 `onAccentDark` / `accentDark`、charge / warning / danger）；`AppleProColors.adaptive` 用动态 `UIColor` provider 保证深浅两套（`AppleProColors.swift:24-28`）。
- **`PrimaryButton` 的前景自适应**：`readableInk(on:scheme:)`（`AppleUI.swift:282`、`:292`）按填充亮度选白/黑字，是 SHL-06 的正解，可直接复用。
- **设置行可访问性**：`AppleProSettingsLink` `.accessibilityElement(children: .combine)`（`AppleProSettingsRows.swift:50`）；装饰图标/chevron `accessibilityHidden`（`:20`、`:46`）；`minHeight: 52`；外观 Menu 有 `accessibilityLabel("外观：…")`（`SettingsView.swift:102`）；坐垫 Toggle `labelsHidden` + `accessibilityLabel`（`:118-121`）。
- **Sheet 体系**：`SheetHeader` 关闭按钮 44×44 + `accessibilityLabel("关闭")`（`AppleUI.swift:646-654`）；`SheetShell` 用 `safeAreaInset(edge: .top)` 固定头部（`:712-714`）；`sheetChrome` 统一 28 圆角与背景（`:720-726`）；自绘把手替代被隐藏的系统 drag indicator。
- **Live Activity 的 stale 状态是一等公民**：`ChargeLiveActivity` 用 `context.isStale` 切「待刷新 / 上次更新 HH:mm」，隐藏过期 ETA / 功率（`:19`、`:38`、`:56`、`:154`、`:164`）；`CastLiveActivity` 明示「投屏已断开 / App 已停止运行」（`:18-23`、`:77-100`）；`chargingBar` 做 `accessibilityHidden`（`:199`）；用系统 timer 文本而不是自己计时。
- **回放性能意识**：`RideReplayView.init` 预计算时间轴 / 速度 / 墙钟（`:78-88` 注释、`:40-65`）；SwiftUI 进度 30Hz（`:211-217`）而 3D 由 display link 平滑；`ReplayMap` 单 overlay 渲染、线宽按变焦整层重绘（`:918-966`）；`RideHomeView` 用 `LazyVStack` + 分页（`:49`、`:667-697`）。
- **正向状态覆盖**：行程列表有 loading skeleton、空态（「本月暂无骑行记录」）、无车引导（「先在车辆页登录并选择一台车」）、error banner（含「下拉刷新」）、load-more footer、`.refreshable`（`RideHomeView.swift:48-84`）；更新页有 idle / checking / upToDate / available / downloading / downloaded / failed 全状态（`AppUpdateViews.swift:262-411`）。
- **SF Symbols 与系统控件**：全用 SF Symbols（`MainTabIconCatalog`），系统 `Picker(.wheel)` 选月（`RideHomeView.swift:943-957`）、`confirmationDialog` 选导航（`TrackMapView.swift:66-79`）、`Menu` 外观、`Toggle`、`refreshable`、`sensoryFeedback`（`MainTabView.swift:72`）、`Link`、`navigationTitle` + `.toolbar`（`UpdateSheet`，`:221-230`）。
- **Widget 细节**：`containerBackground`、`contentMarginsDisabled`（`:113`、`:627`）、控制按钮都有 `accessibilityLabel`（`:550`）、`SeatIcon` 用模板资源随 tint 变色。
- **深色/夜间地图变体**：`MapAppearance.applyCinematicNight` 专供 3D 夜景（`:47-62`）；回放 chrome 按 `mapIsDark` 切 ink（`RideReplayView.swift:249`、`:869-871`）；`TrackSpeedLegend` 有 `accessibilityLabel("速度图例，从慢到快")`（`MapAppearance.swift:101`）。
- **`AppleProSectionLabel` 带 `.isHeader`**（`AppleProPageLayout.swift:16`）；`AppleProHeaderButton` 44×44 + label（`:34-49`）。

## 建议的维度评分

| 维度 | 建议分（0–4） | 依据 |
|---|---|---|
| Accessibility | 1 | 220 处固定字号（162 处文本）击穿 Dynamic Type；51 文件仅 2 处读 Reduce Motion；回放时间轴不可调（SHL-03）；8 个图标按钮无标签；大量 <44pt；两处 AA 对比度失败（SHL-06/07）；起终点颜色 only（SHL-19）。好的一面：Tab 栏 isSelected + Reduce Motion、Settings 行 combine、关闭按钮 44pt 带标签。 |
| Performance | 3 | `LazyVStack` + 分页、回放时间轴/速度预计算、CADisplayLink 仅播放时；扣分：`RouteThumbnail` 全量重投影（SHL-20）、`SCNView` 暂停仍连续 60fps（SHL-21）。未真机测量。 |
| Appearance & Theming | 2 | Apple Pro 语义 token 齐全且对比度测试通过；但深色白字叠 accent（SHL-06）、浅色状态色文本（SHL-07）、2D 地图强制浅色（SHL-08）、31 处原始色值（SHL-13）、脉冲/光晕（SHL-12）。 |
| Platform Conformance | 2 | 设置/更新/免责等用 `NavigationStack` / sheet / 系统控件；但全屏 cover + 自绘返回（SHL-10）、自绘 Tab 栏（SHL-11）、手写分段器（SHL-23）、退出登录无确认（SHL-22）、状态覆盖（SHL-09/15）。 |
| Adaptivity | 2 | 竖屏与 SE 宽度基本可用；但大字号下 118 固定留白（SHL-24）、登录关闭键盘安全区（SHL-25，未验证）、固定宽度/单行文本多。未做模拟器验证。 |

**合计 10/20（Acceptable — significant work needed）。**
