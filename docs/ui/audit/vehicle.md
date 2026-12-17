# Impeccable UI 审计 — Vehicle（2026-12-17 静态审计）

> 范围：`Polaris/Features/Vehicle/**`、`Polaris/Customizations/Vehicle/**`（含其引用的 `Polaris/Core/Design/AppleUI.swift`、`ApplePro*` 布局/表面/token 与 `Theme`）；基线 commit 626fc7b；方法：源码级 native audit（无模拟器截图）。

## 结论
- 审核屏幕：19 个（含 3 个未挂载/未触发界面、3 个二级弹层、2 个内嵌共享组件）；文件：30 个（17 个含 SwiftUI `View` 定义）
- 发现：P0 0 / P1 6 / P2 11 / P3 6
- 一句话结论：主流程可用、原生组件与 Apple Pro token 已接入，但 Dynamic Type 被固定字号击穿、Reduce Motion 全区域缺失、对比度与无障碍名称多处不达标，**尚未达到 Impeccable 规则要求**（主要债务在无障碍与主题细节）。

## 屏幕覆盖清单

| 屏幕 / 浮层 | 主要文件 | 结论 | 备注 |
|---|---|---|---|
| 车辆首页（`VehicleView` + `HeroStage` / `HeroTopBar`） | `VehicleView.swift`, `HeroStage.swift` | 有问题 | 主流程可用；Dynamic Type、对比度、44pt、读屏标签见 VEH-01/03/04/05/06 |
| 首页位置/骑行卡（内嵌 `duoCards` / `ridingCard` / `sharedHint`） | `VehicleView+Location.swift` | 有问题 | 8.5–10pt 文字、26pt 眼睛按钮、10pt「导航」；固定 176 高（VEH-06/13/15） |
| 车辆设置 | `VehicleSettingsView.swift` | 有问题 | `Toggle("")` 无名开关、30pt 下拉/执行按钮（VEH-03/06） |
| 车辆详情（**未挂载**，无调用点） | `VehicleDetailView.swift` | 有问题 | 当前无入口；复制 VIN 触控区 ~14pt、无成功反馈（VEH-06/09） |
| 3D 看车（**未触发**，`show3D` 从未置 true） | `Vehicle3DSheet.swift` | 有问题 | 2 个无标签 36pt 按钮、隐藏把手无替代、状态卡用快照（VEH-03/10/18） |
| 电池详情（含续航自学习卡、电池规格弹层） | `BatterySheet.swift` | 有问题 | 深色白字主按钮、44pt 固定字号、旧蓝色骨架渐变（VEH-01/04/12） |
| 胎压监测（含 `TireHistoryChart`） | `TireSheet.swift` | 有问题 | 请求失败被显示成「暂无传感器读数」；9pt 坐标；状态色对比（VEH-04/07/13/23） |
| 车辆背景 | `ThemeSheet.swift` | 有问题 | 「清除我的素材」无确认；照片导入失败静默；主题格无选中 trait（VEH-07/08/19） |
| 官方主题（含全屏预览） | `OfficialThemeSheet.swift` | 有问题 | 白字压 systemGreen/Orange 徽标、28pt 刷新、刷新失败静默（VEH-04/06/07） |
| 仪表壁纸（含轮廓预览、壁纸详情） | `DashboardWallpaperSheet.swift` | 有问题 | 删除云端壁纸无确认；子弹层内错误不可见（VEH-07/08） |
| 消息中心 | `MessageInboxView.swift` | 有问题 | 未读仅 7pt 红点（颜色/读屏都缺失）；原生 `LazyVStack` 正确（VEH-13/16） |
| 消息详情 | `MessageInboxView.swift`（`MessageDetailView`） | 有问题 | 「查看详情」白字压 `Theme.brand`，深色 1.88:1（VEH-04） |
| 今日签到卡（嵌于「我的」） | `SigninPanel.swift` | 有问题 | `accessibilityLabel` 覆盖「已签/未签」与摘要；状态色对比（VEH-03/04） |
| 签到与盲盒 | `SigninPanel.swift`（`SigninDetailSheet`） | 有问题 | 32pt 齿轮；375 宽下 7 天行 316pt > 311pt；「当天高亮」文案（VEH-06/15/17） |
| 签到设置 | `SigninPanel.swift`（`SigninSettingsSheet`） | 有问题 | 无名 Toggle；42pt 按钮（VEH-03/06） |
| 切换车辆 | `VehiclePickerSheet.swift` | 通过 | `.isSelected` trait 正确；10pt「共享」徽标（VEH-13 已合并） |
| 车辆外观（**未挂载**，无调用点） | `ReplayVehiclePickerSheet.swift` | 通过（基本） | 原生 `List` + `NavigationStack`；行内同步读图、选中态未播报（VEH-19/22） |
| 3D 舞台（内嵌渲染面） | `VehicleSceneView.swift`, `ModelViewerWebView.swift` | 有问题 | `autoSpin: true` 无 Reduce Motion；舞台无无障碍描述（VEH-02） |
| 续航自学习卡 / 电池规格弹层（内嵌共享） | `Polaris/Core/Range/RangeLearningCard.swift` | 有问题 | 固定字号、`Toggle("")` 无名、白字压 `Theme.brand`（VEH-01/03/04） |

> 由车辆页打开但属其它区域的页面：`TrackMapView`（`Features/Map`）、`RideHomeView`（`Features/Ride`）——未纳入本次逐条结论。
> `VehicleDetailView`、`ReplayVehiclePickerSheet` 无任何调用点；`Vehicle3DSheet` 的 `show3D` 只在 `VehicleView.swift:45` 声明、`196` 绑定、从未置 `true`（VEH-09）。

## 发现

### [P1] 固定字号击穿 Dynamic Type（305 处 `.system(size:)`） — `HIG: Accessibility — Dynamic Type`
- **ID**: VEH-01
- **位置**: `Polaris/Features/Vehicle/HeroStage.swift:542`、`Polaris/Features/Vehicle/BatterySheet.swift:230`、`Polaris/Features/Vehicle/SigninPanel.swift:177`
- **维度**: Accessibility
- **影响**: 用户在「设置 → 显示与亮度」调大字体后，车辆首页的电量、续航、胎压、电池/胎压数值、签到数值、设置行文案全部不变；低视力用户无法用系统字号读取核心车况。
- **证据**: 两个目录共 305 处 `.font(.system(size:))`（按视图归属约 230 处直接作用于 `Text`、69 处作用于 `Image` 图标）；字号分布含 8 / 8.5 / 9 / 9.5 / 10 / 10.5 pt，**<11 pt 的 Text 约 35 处**；头部文件：`SigninPanel.swift` 43、`BatterySheet.swift` 43、`TireSheet.swift` 37、`MessageInboxView.swift` 29、`VehicleView+Location.swift` 27、`HeroStage.swift` 20。例：
  ```swift
  // HeroStage.swift:541-542
  Text("\(soc)")
      .font(.system(size: 24, weight: .semibold))
  // BatterySheet.swift:229-230
  Text("\(soc)")
      .font(.system(size: 44, weight: .bold))
  ```
  同时有 44 处 `.frame(height:)`（多数为固定值，如 `VehicleView+Location.swift:14` `.frame(height: 176)`、`OfficialThemeSheet.swift:252` `.frame(height: 46)`、`HeroStage.swift:133` `.frame(height: height)` 为动态高度）与 `.lineLimit(1)`（`OfficialThemeSheet.swift:249`）——即便补上相对字号也会截断。
- **建议**: 用 `Theme.largeTitle/title2/headline/callout/footnote/caption`（已是 text style）或 `.system(size: N, relativeTo: .body)` 替换；仪表数字用 `@ScaledMetric(relativeTo: .largeTitle)`；固定高度改 `minHeight`/padding，多行文案 `.fixedSize(horizontal: false, vertical: true)`；头部双列用 `ViewThatFits`。在 Dynamic Type XXXL 下回归 `HeroStage`、`BatterySheet`、`TireSheet`、`SigninDetailSheet`。

### [P1] 所有脉冲/自转/入场动效忽略 Reduce Motion — `HIG: Motion — Reduce Motion`
- **ID**: VEH-02
- **位置**: `Polaris/Features/Vehicle/HeroStage.swift:835`、`Polaris/Features/Vehicle/Vehicle3DSheet.swift:187`、`Polaris/Core/Design/AppleUI.swift:544`
- **维度**: Accessibility
- **影响**: 开启「减弱动态效果」的用户仍会看到充电闪电脉冲、电量条扫光、骨架呼吸、3D 车模自转与滚动定位动画，可能诱发眩晕。
- **证据**: 全仓只有 `Polaris/Customizations/Design/BentoMainTabBar.swift:7` 读取 `accessibilityReduceMotion`；Vehicle 区域 0 处。`Motion`（`Polaris/Core/Design/Motion.swift:9-10`）本身是无条件 `repeatForever`，`AppleUI.swift` 另有 5 处 `repeatForever`（`:141` `SkeletonBar`、`:452`/`:462` `RingProgress`、`:544`/`:547` `ChargingBar`）。代表：
  ```swift
  // HeroStage.swift:834-837（ChargingChip）
  .onAppear {
      withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { pulse = true }
  }
  // Vehicle3DSheet.swift:187
  VehicleSceneView(scene: scene, interactive: true, autoSpin: true, resetToken: resetToken)
  ```
  另有 `ThemeSheet.swift:57` 的 `withAnimation(Motion.spring) { reader.scrollTo(...) }` 与全部 `Motion.spring/quick` 转场。
- **建议**: 在共享层统一注入 `@Environment(\.accessibilityReduceMotion)`：`reduceMotion` 时 `autoSpin` 传 `false`、`ChargingBar`/`RingProgress`/`ChargingChip`/`SkeletonBar` 用静态色或一次淡入、`scrollTo` 不加动画、`PressableStyle` 缩放降为 opacity；在 `Motion` 增加 `static func animation(_ a: Animation, reduce: Bool) -> Animation?` 之类的门控。

### [P1] 无障碍名称缺失或覆盖关键读数 — `HIG: Accessibility — VoiceOver labels/values`
- **ID**: VEH-03
- **位置**: `Polaris/Features/Vehicle/Vehicle3DSheet.swift:322`、`Polaris/Features/Vehicle/VehicleSettingsView.swift:131`、`Polaris/Features/Vehicle/HeroStage.swift:586`
- **维度**: Accessibility
- **影响**: 读屏用户遇到两个无名图标按钮与一组无名开关（不知开的是哪项设置）；而首页电池按钮只读「电池详情」，24% 电量与续航数值反而听不到——关键信息丢失。
- **证据**:
  - `Vehicle3DSheet.swift:322-333`（复位 `arrow.counterclockwise`）与 `:335-344`（关闭 `xmark`）均无 `.accessibilityLabel`（同文件坐垫按钮 `:319` 有）。
  - `VehicleSettingsView.swift:131-142` `Toggle("", isOn: …)` + `.labelsHidden()`，行标题 `item.title` 是同级独立 `Text`，开关无名称；`SigninPanel.swift:565`、`Polaris/Core/Range/RangeLearningCard.swift:569` 同样写法。
  - `HeroStage.swift:586` `.accessibilityLabel("电池详情")` 直接加在含 `Text("\(soc)")` / 续航的 `content` 上，覆盖了子元素自动合成的标签；同类覆盖：`Polaris/Customizations/Vehicle/VehicleActionControls.swift:98`（丢掉「车辆已关机 / 离线 · 指令将排队 / 请求中…」）、`SigninPanel.swift:48`（丢掉已签/未签与摘要）。
  - `HeroStage.swift:814` 消息按钮的 label 只有「消息」，未读角标 `:803-811` 的数字不播报。
- **建议**: 图标按钮补 `.accessibilityLabel("复位 3D 视角")` / `"关闭"`；开关改 `Toggle(item.title, isOn:)` 或加 `.accessibilityLabel(item.title)`；电池块改 `.accessibilityLabel("电池")` + `.accessibilityValue("\(soc)%，续航 \(shownRange) km")`（或 `.accessibilityElement(children: .combine)` 保留子文案）；电源按钮把状态放进 `accessibilityValue`；消息 label 拼上「\(unreadCount) 条未读」。

### [P1] 对比度不达标：浅色状态色 2.1:1，深色白字压 accent 1.88:1 — `HIG: Accessibility — Contrast / AppleProPalette contrast contract`
- **ID**: VEH-04
- **位置**: `Polaris/Features/Vehicle/SigninPanel.swift:269`、`Polaris/Features/Vehicle/TireSheet.swift:171`、`Polaris/Features/Vehicle/HeroStage.swift:799`
- **维度**: Accessibility
- **影响**: 浅色模式下的绿色/橙色状态文字（已签、正常、充电中、偏低、在线）和深色模式下的主按钮文字对比度不足，强光/低视力用户读不清。
- **证据**（按 `AppleProPalette.contrast` 公式实算）:
  - `Theme.green` = `systemGreen`（浅色 `#34C759`）在 `#F9FCFF` 上 **2.16:1**；`Theme.orange` = `systemOrange`（`#FF9500`）**2.14:1**——远低于 4.5:1。用于 11pt 状态文字：`TireSheet.swift:171-172`、`SigninPanel.swift:72-76`、`HeroStage.swift:832-833`、`HeroStage.swift:612`（`Color(hex: 0xFF9F0A)`）、`OfficialThemeSheet.swift:232-233`。`OfficialThemeSheet.swift:201-204` / `DashboardWallpaperSheet.swift:144-147` 的「使用中」徽标是白字压 `systemGreen`/`systemOrange`（2.2:1）。
  - `Theme.brand` 深色解析为 `accentDark #5CC8FF`，白字 `#FFFFFF` 仅 **1.88:1**：`SigninPanel.swift:269-275`、`MessageInboxView.swift:481-487`、`DashboardWallpaperSheet.swift:214-219`、`BatterySheet.swift:687-692`、`VehicleView.swift:718-721`、`RangeLearningCard.swift:510`；`OfficialThemeSheet.swift:70-73` 的 toast 是白字压 `Theme.label.opacity(0.85)`（深色 `label` 近白 → 约 1.4:1）。
  - 深色首页顶栏：`HeroStage.swift:799-801` 固定 `Color.white.opacity(0.55)` 圆底 + `Theme.label`（深色近白图标）→ 混合后 **2.87:1**（<3:1 非文字阈值），4 个顶栏按钮与坐垫按钮同构（`HeroStage.swift:448-451`）。
  - 项目自带 `AppleProPalette.chargeLight`（5.57:1）/`warningLight`（5.85:1）与 `AppleProColors.onAction`（深色 9.79:1）已满足对比契约，但视图绕过了它们；`PrimaryButton` 的 `readableInk` 只在 `AppleUI.swift` 内使用。
- **建议**: 状态文字统一用 `AppleProColors.charge/warning/danger`（不要 `Theme.green/orange`）；`Theme.brand` 上的文字统一用 `AppleProColors.onAction`（或直接复用 `PrimaryButton`/`readableInk`）；徽标改「浅色 tint 底 + `charge`/`warning` 文字」；深色 toast 改 `AppleProColors.elevated` 底 + `Theme.label` 字；顶栏圆按钮改 `AppleProColors.surface.opacity(0.8)`/`.regularMaterial` 并让图标用自适应 `Theme.label`。

### [P1] 主视觉白字在浅色照片上无保护（scrim 28% 即归零） — `HIG: Accessibility — Contrast`
- **ID**: VEH-05
- **位置**: `Polaris/Features/Vehicle/HeroStage.swift:309`、`Polaris/Features/Vehicle/HeroStage.swift:541`、`Polaris/Features/Vehicle/HeroStage.swift:90`
- **维度**: Accessibility
- **影响**: 选「我的照片」或浅色官方主题后，车名、24pt 电量/续航、状态行是白字；顶部 scrim 只覆盖约 109pt 且从 42% 迅速归零，浅色照片上电量与状态行对比度可低至 ~1.1:1，核心车况读不清。
- **证据**:
  ```swift
  // HeroStage.swift:309-318
  stops: [
      .init(color: Color(hex: 0x080E18).opacity(0.42), location: 0),
      .init(color: Color.clear, location: 0.28)
  ]
  // HeroStage.swift:90-91
  private var primary: Color { onDark ? .white : Theme.label }
  ```
  `onDark = !selection.isDefault || videoURL != nil`（`:88`）；`hero height ≥ 388`，0.28 × 388 ≈ 109pt；`topInset` 约 55 + 顶栏 38 + 10 后电量块正好从 ~103pt 开始（`VehicleView.swift:370-371`）——电量 24pt 白字与状态行（`statusRow`，`:598`）已落在 scrim 之外。42% 黑压在纯白照片上也只有 ~3.0:1（19pt heavy 属大字号，刚过线）。
- **建议**: 把 scrim 延长到覆盖 `topRow + batteryBlock + statusRow`（约 `topInset + 180`）并提高起始不透明度（≥0.55），或给文字区加自适应 `AppleProColors.surface` 半透明/`.regularMaterial` 底；`HeroTopBar` 的四个白底圆按钮在 `onDark` 时也需换深色材质。改完用最亮/最暗两张官方主题图各拍一张验证。

### [P1] 44×44 pt 触控目标普遍不达标 — `HIG: Touch targets — 44×44 pt minimum`
- **ID**: VEH-06
- **位置**: `Polaris/Features/Vehicle/HeroStage.swift:799`、`Polaris/Features/Vehicle/Vehicle3DSheet.swift:315`、`Polaris/Features/Vehicle/SigninPanel.swift:124`
- **维度**: Accessibility
- **影响**: 首页顶栏四个高频入口（主题/官方主题/仪表壁纸/消息）只有 38pt，3D 弹层 36pt，签到设置 32pt、官方主题刷新 28pt、隐藏位置 26pt、设置下拉/执行 30pt、文字按钮「导航」「复制 VIN」仅 10–11pt 字高——手指按不中，湿手/骑行场景更明显。
- **证据**: `HeroStage.swift:799` `.frame(width: 38, height: 38)`（`frostedCircle`，`HStack(spacing: 7)`）；`Vehicle3DSheet.swift:315/329/341` 三枚 `36×36`；`SigninPanel.swift:124` `32×32`；`OfficialThemeSheet.swift:97` `28×28`；`VehicleView+Location.swift:106` `26×26`；`VehicleSettingsView.swift:183/205` `frame(height: 30)`；`VehicleView+Location.swift:66-68` 仅 10pt 文字「导航」无 padding；`VehicleDetailView.swift:76-86`「复制 VIN」只有 HStack 字高；`BatterySheet.swift:688` 空态按钮高 40；`SigninPanel.swift:608/625` 高 42；`RangeLearningCard.swift` 电压预设 36 / 容量预设 30。对照正面：`AppleProHeaderControl` 44×44（`AppleProPageLayout.swift:26-38`）、`SheetHeader` 关闭 44×44（`AppleUI.swift:650`）、`appleProSelection` `minHeight: 44`、首页 dock 卡 66×72 与电源按钮 72 高均合格。
- **建议**: 统一包一层 `.frame(width: 44, height: 44).contentShape(Rectangle())`（或 `AppleProHeaderControl`）；设置行控件改 `minHeight: 44`；文字按钮补 `.padding(.vertical, 12)`；不要只放大 `contentShape` 而 frame 不变。可用一个 `HitTarget` modifier 做全局替换。

### [P2] 请求失败被显示成「空态」或干脆无反馈 — `Impeccable craft-floor: states — error / empty 可区分`
- **ID**: VEH-07
- **位置**: `Polaris/Features/Vehicle/TireSheet.swift:366`、`Polaris/Features/Vehicle/OfficialThemeSheet.swift:30`、`Polaris/Features/Vehicle/DashboardWallpaperSheet.swift:433`
- **维度**: Platform Conformance
- **影响**: 用户网络差时被误告知「未安装胎压传感器」；点刷新/删除/上传失败后界面毫无反应，不知道发生了什么、也不知道怎么恢复。
- **证据**: `TireSheet.swift:366-382` 的 `empty` 把无数据一律说成「暂无胎压传感器读数 / 需要车辆安装胎压传感器并已上报有效读数」，而 `AppModel.loadTire` 失败只是静默（`Polaris/Core/AppModel.swift:356-364` 无 error 状态），历史也仅「传感器上报一段时间后可看走势」（`:442-446`）。`OfficialThemeSheet.swift:30-37` 只在 `snapshot == nil` 时显示 `errorText`，已有快照后 `reload()` 失败（`:396-405`）静默。`DashboardWallpaperSheet.swift:402-452` 的 `errorText` 写在主 sheet 的 `:77-79` banner 上，但删除/上传发生在 `wallpaperDetail` / `draftPreviewSheet` 子弹层里，用户看不到。`ThemeSheet.swift:276-285` 照片导入 `guard … else { return }` 完全无提示。
- **建议**: `TireService.fetch` 返回错误/区分「无传感器」与「请求失败」，TireSheet 增加 error 态 + 重试；`OfficialThemeSheet` 在已有快照时也显示「刷新失败」行内提示（保留旧数据）；`DashboardWallpaperSheet` 把 `errorText` 传入详情/预览子视图或改用 `.alert`；`ThemeSheet` 的 `importPhoto` 捕获失败写 `videoStore.errorText` 同款 banner。

### [P2] 破坏性操作无二次确认 — `HIG: Modality — destructive actions / Nielsen H5 错误预防`
- **ID**: VEH-08
- **位置**: `Polaris/Features/Vehicle/DashboardWallpaperSheet.swift:268`、`Polaris/Features/Vehicle/ThemeSheet.swift:98`
- **维度**: Platform Conformance
- **影响**: 「删除此壁纸」一点即删云端壁纸；「清除我的素材」一点即清掉自己导入的视频和照片——不可撤销、无确认、无 undo。
- **证据**: `DashboardWallpaperSheet.swift:268-289` `Button(role: .destructive) { Task { await delete(item) } }` 直接调用删除接口（`:433-452`），没有 `confirmationDialog`/`alert`；`ThemeSheet.swift:98-119` 清除按钮直接 `videoStore.clear(); wallpaperStore.clear()`。同项目已有正确范例：`MessageInboxView.swift:85-96` 用 `confirmationDialog` 确认清空，`VehicleView.swift:205-213` 确认开坐垫，`RangeLearningCard.swift:45-52` 确认重置样本。
- **建议**: 两处都套 `confirmationDialog`（标题「删除这张壁纸？」/「清除我的素材？」+ `Button(role: .destructive)` + 取消），说明影响范围；`ThemeSheet` 的清除只清当前选中项也应在文案里写清。

### [P2] 未挂载界面与空操作入口（`onPickModel: {}`） — `Impeccable craft-floor: coverage / HIG: controls name their action`
- **ID**: VEH-09
- **位置**: `Polaris/Features/Vehicle/VehicleView.swift:379`、`Polaris/Features/Vehicle/HeroStage.swift:471`、`Polaris/Features/Vehicle/VehicleView.swift:45`
- **维度**: Platform Conformance
- **影响**: 双击车模、点按车图、VoiceOver 的「更换车辆外观」动作全部没有任何反应——一个读屏用户可触发却承诺了功能的动作是空操作；同时 `Vehicle3DSheet`、`VehicleDetailView`、`ReplayVehiclePickerSheet` 三套完整界面没有入口。
- **证据**: `VehicleView.swift:379` `onPickModel: {}`；`HeroStage.swift:362/388/416/470` 四处把它接到 tap/双击/点击手势，`:471` `.accessibilityAction(named: Text("更换车辆外观")) { onPickModel() }` 也随之空转。`VehicleView.swift:45` `@State private var show3D = false` 只在 `:196` 的 `.sheet(isPresented:)` 绑定，全仓无赋值点；`VehicleDetailView`、`ReplayVehiclePickerSheet` 在仓库内无任何引用。
- **建议**: 要么把 `show3D` 接到车模点击/双击（或统一到 `ReplayVehiclePickerSheet` 的「车辆外观」），要么删掉双击、`accessibilityAction` 与未挂载文件；不允许保留「看起来能点但没反应」的入口。若暂时不开放，至少去掉 `accessibilityAction` 与手势，并让 `Vehicle3DSheet` 的 `show3D` 状态有明确归属。

### [P2] `Vehicle3DSheet` 的「整车状态」读的是打开瞬间快照 — `Impeccable craft-floor: states — real content / live data`
- **ID**: VEH-10
- **位置**: `Polaris/Features/Vehicle/Vehicle3DSheet.swift:389`、`Polaris/Features/Vehicle/Vehicle3DSheet.swift:122`
- **维度**: Platform Conformance
- **影响**: 弹层打开后每 15 秒轮询车况，但电量、续航、总里程、车锁、在线状态、信号、坐垫（部分）显示的是打开那一刻的 `vehicle` 值，用户会看到与实际不同的状态。
- **证据**: 文件顶部注释说「展示瞬间的快照；真实车况（坐垫/电量/3D 地址）统一走 live」（`:6`），`:83-89` 也确实实现了 `live`，坐垫 `:92`、`:94` 与 3D 地址 `:89` 都走 `live`；但 `:389-400` 的 `metric("电量", "\(vehicle.soc)%" …)`、`vehicle.rangeKm`、`vehicle.totalMileKm`、`vehicle.isLocked`、`vehicle.isOnline`、`vehicle.signalLevel` 全部还是 `vehicle.*`。`:122-125` 的 15 秒轮询只刷新 `model.loadBattery`，不会刷新 `vehicle` 入参。
- **建议**: 全部改读 `live.soc`、`live.rangeKm`、`live.totalMileKm`、`live.isLocked`、`live.isOnline`、`live.signalLevel`（与 `seatCaption` 一致）；`InfoRow` 的 VIN 可留 `vehicle`。

### [P2] 滚动每帧写入 `@State scrollY`，整页 body 每帧重算 — `Impeccable: Performance — main-thread jank`
- **ID**: VEH-11
- **位置**: `Polaris/Features/Vehicle/VehicleView.swift:84`、`Polaris/Features/Vehicle/VehicleView.swift:54`
- **维度**: Performance
- **影响**: 首页滚动时每一帧（含 120Hz ProMotion）都触发整个 `VehicleView.body`（`HeroStage` + 所有卡片）重新求值，可能掉帧/耗电；这是静态风险，未在真机测量。
- **证据**:
  ```swift
  // VehicleView.swift:84-86
  .onPreferenceChange(VehicleScrollOffsetKey.self) { y in
      scrollY = y
  ```
  `scrollY`（`:54`）驱动 `showSpinner = refreshing || scrollY > 40`（`:61`）；其余用法只有阈值判断（`:87` `y > 72`、`:94` `y < -36`），却把连续偏移量写进 `@State`。`VehicleView.body` 包着整页 `GeometryReader` + `ScrollView` + `HeroStage`。
- **建议**: 只保存布尔阈值状态（如 `@State private var pulled = false`），或在独立子视图中读取 offset；用 `y` 局部变量做阈值比较，仅在跨阈值时写 `@State`；iOS 17+ 可用 `.onScrollGeometryChange`/`scrollPosition`。把 offset 读取器拆成小视图，避免整页重算。

### [P2] 37 处 UI raw hex：离调色、无深色变体 — `Impeccable: Appearance — raw hex / semantic tokens`
- **ID**: VEH-12
- **位置**: `Polaris/Features/Vehicle/VehicleView+Location.swift:276`、`Polaris/Features/Vehicle/TireSheet.swift:259`、`Polaris/Features/Vehicle/BatterySheet.swift:662`
- **维度**: Appearance & Theming
- **影响**: 深色模式下出现浅色硬编码块（地图占位渐变）与旧蓝色渐变骨架；后轮胎压用 `#E08A2C` 在浅色表面仅 2.6:1，且颜色不随深浅切换；与已批准的 Apple Pro / Aurora Blue 不一致。
- **证据**: 两目录共 41 处 `Color(hex:)`/`UIColor(hex:)`，其中 4 处在 `VehicleScene.swift` 的 3D 灯光材质（非 UI，已剔除）→ **37 处 UI 硬编码色**：`VehicleView+Location.swift:276/284`（地图占位 `0xE8EEF5 → 0xD5DFEA`，深色下仍是亮块）、`:27` `0x00B6FF`、`:141` `0xFF3B64`、`:150` `0x0B84FF`；`TireSheet.swift:259` `0xFF8A3D`、`:457/:650` `0xE08A2C`（浅色表面 2.60:1、`surfaceAlt` 2.26:1）；`BatterySheet.swift:436` 充电图标绿色渐变 `0x4ADE80→0x30D158`、`:662` 骨架旧蓝渐变 `0x0F3D74→0x0B6BCB`；`Vehicle3DSheet.swift:72-73` 舞台 6 个色值、`:151` 径向光；`HeroStage.swift:612` `0xFF9F0A`、`:705` `0xE08A2C`；`OfficialThemeSheet.swift:121` `0x0B1220`；`MessageInboxView.swift:241` `0xFF3B30`。
- **建议**: 地图占位用 `Theme.surfaceAlt`/`AppleProColors.elevated`；胎压色用 `AppleProColors.warning/charge/danger`；删掉骨架与充电图标的渐变改用 `AppleProColors.charge`/`surfaceAlt`；3D 舞台色进 `AppleProPalette` 并给 `stageDark` 分支；`0xFF3B30` 换 `AppleProColors.danger`。图片 scrim 的 `0x080E18` 可保留（压图可读性用），但应注明。

### [P2] 35 处低于 11pt 的功能文字 — `Impeccable slop: tiny text (<11 pt functional)`
- **ID**: VEH-13
- **位置**: `Polaris/Features/Vehicle/HeroStage.swift:667`、`Polaris/Features/Vehicle/VehicleView+Location.swift:242`、`Polaris/Features/Vehicle/TireSheet.swift:641`
- **维度**: Accessibility
- **影响**: 胎压轮位、单位、时间、图表坐标、徽标等用 8–10.5pt 字号，小屏 + 强光下几乎不可读；而且与 VEH-01 的固定字号叠加。
- **证据**: 文本固定字号 <11pt 共约 35 处：`HeroStage.swift:667`（前轮/后轮 9）、`:561`（「实测」9.5）、`:675`（`bar` 9）、`:679`（温度 9）；`VehicleView+Location.swift:242`（`km/min/km/h` 8.5）、`:220`（标签 9.5）、`:26`（「高德地图」8）、`:79`（时间 9.5）；`TireSheet.swift:641`（图表 Y 轴 9）、`:669`（X 轴 9）、`:481`（`histStat` 标题 10）、`:489`（`bar` 10）；`SigninPanel.swift:466`（「已获取」9）、`:449`（日期 10）；`OfficialThemeSheet.swift:348`（诊断 10.5）、`VehiclePickerSheet.swift:48`（「共享」10）、`DashboardWallpaperSheet.swift:143`（「使用中」10）、`VehicleActionControls.swift:77`（副标题 10）。
- **建议**: 功能文字统一不低于 11pt（用 `Theme.caption2` 或 `.caption`），图表轴用 `caption2` 并随 Dynamic Type 缩放；能合并的单位与标签合并（如 `2.3 bar` 一组），不要用 `minimumScaleFactor` 压字号来省空间。

### [P2] 彩色发光阴影与脉冲装饰 — `Impeccable slop: colored glow shadows / pulsing decoration`
- **ID**: VEH-14
- **位置**: `Polaris/Features/Vehicle/HeroStage.swift:544`、`Polaris/Features/Vehicle/HeroStage.swift:833`、`Polaris/Features/Vehicle/TireSheet.swift:312`
- **维度**: Appearance & Theming
- **影响**: 电量数字带白色光晕、充电徽标持续绿色发光、胎压指针带彩色投影——零偏移的彩色 halo 是装饰而非层级，与 Apple Pro 的实色表面方向冲突，还分散对数值的注意。
- **证据**: `HeroStage.swift:544` `.shadow(color: Color.white.opacity(0.7), radius: 8)` 加在 24pt SOC 上；`:833` `.shadow(color: Theme.green.opacity(pulse ? 0.55 : 0.15), radius: 6)`；`TireSheet.swift:312` `.shadow(color: tint.opacity(0.4), radius: 5, y: 1)`；共享件 `AppleUI.swift:446`（`RingProgress` glow）、`:529`（`ChargingBar` bolt 阴影）；`Vehicle3DSheet.swift:151-155` 径向蓝色光晕（舞台装饰，可接受但要与 3D 内容区分）。
- **建议**: 删除这些 colored shadow（用字重/字号区分主数值）；需要阴影时用 `Color.black.opacity(0.06)` 的 offset 软阴影；充电状态用 `AppleProColors.charge` 的实色 + 文案，不再脉冲发光。

### [P2] 横屏与 375pt 宽度未适配 — `HIG: Layout — landscape / size classes`
- **ID**: VEH-15
- **位置**: `Polaris/Features/Vehicle/VehicleView.swift:60`、`Polaris/Features/Vehicle/SigninPanel.swift:320`、`Polaris/Features/Vehicle/VehicleView+Location.swift:14`
- **维度**: Adaptivity
- **影响**: `Info.plist` 允许横屏（`:55-60`），但横屏时 388pt 的主视觉占满约 390pt 的视口，车辆控制/信息需先滚过整屏；iPhone SE 375pt 宽下「7 天积分循环」的 7 个 40pt 圆 + 6 个 6pt 间距 = 316pt，超过卡片内宽 311pt，最右一格会被裁切；固定 176/46 高在大字号下会截断。
- **证据**: `VehicleView.swift:60` `heroSeam = max(388, (proxy.size.height + bar) * 0.47)` 与 `:371` `height: max(388, fullHeight * 0.47)` → 横屏 `proxy.size.height≈390` 时主视觉仍 388；全区域无 `verticalSizeClass`/`horizontalSizeClass` 判断（grep 0 命中）。`SigninPanel.swift:320-344`：`HStack(spacing: 6)` + `Circle().frame(width: 40, height: 40)` × 7；`AppleCard` 默认 padding 16（`AppleUI.swift:13`）+ 页面 `Theme.page` 16 → 375 − 64 = 311 < 316。`VehicleView+Location.swift:14` `.frame(height: 176)`、`OfficialThemeSheet.swift:252` `.frame(height: 46)` 固定高。`Theme.swift:74-82` 的 `ScreenMetrics.statusBarHeight` 在横屏状态栏隐藏时回退到硬编码 47（`:80`），会把顶栏再下推 47pt。
- **建议**: 用 `@Environment(\.verticalSizeClass)`：横屏把 hero 高度降到约 `min(388, height * 0.62)` 并把顶栏做成紧凑行；7 天行改 `LazyVGrid`/`GridItem(.flexible())` 或圆径 34；固定高改 `minHeight`；`statusBarHeight` 用 `GeometryReader.safeAreaInsets.top` 取代 47 回退（`ignoresSafeArea` 后可用 `proxy.safeAreaInsets`）。

### [P2] 仅用颜色表达状态（首页胎压条、未读红点） — `HIG: Accessibility — Don't rely on color alone`
- **ID**: VEH-16
- **位置**: `Polaris/Features/Vehicle/HeroStage.swift:701`、`Polaris/Features/Vehicle/HeroStage.swift:663`、`Polaris/Features/Vehicle/MessageInboxView.swift:239`
- **维度**: Accessibility
- **影响**: 色觉障碍用户看不出胎压偏低/偏高（首页胎压条只有数值被染成橙/红，没有文字或图标）；消息的「未读」只是 7pt 红点，视觉与 VoiceOver 都没有「未读」语义。
- **证据**: `HeroStage.swift:701-706` `tireTint` 按 `bar < 1.8` 红、`< 2.1 || > 2.9` 橙返回颜色，`tireColumn`（`:663-685`）把「前轮」、数值、`bar`、温度全染成 `tint`，无状态文案/图标；`MessageInboxView.swift:239-243` `if item.unread { Circle().fill(Color(hex: 0xFF3B30)).frame(width: 7, height: 7) }`，`MessageCard` 无 `.accessibilityValue("未读")`，系统/活动/互动卡没有未读指示。对照正面：`TireSheet` 的 `wheelCard` 有「正常/偏低/偏高」文字 + 圆点（`:166-178`），`BatterySheet` 的在线点旁有「车辆在线」（`:285-286`）。
- **建议**: 首页胎压异常时加 `exclamationmark.triangle.fill` 或「偏低」小字（并用 `AppleProColors.warning`）；未读用 `.accessibilityValue("未读")`/`accessibilityLabel` 前缀「未读」，视觉上给未读标题加粗或加「未读」徽标，不只红点。

### [P2] 调试信息与实现口吻文案暴露到界面 — `Impeccable craft-floor: copy — the product's own language`
- **ID**: VEH-17
- **位置**: `Polaris/Features/Vehicle/Vehicle3DSheet.swift:412`、`Polaris/Features/Vehicle/SigninPanel.swift:315`、`Polaris/Features/Vehicle/Vehicle3DSheet.swift:289`
- **维度**: Appearance & Theming
- **影响**: 3D 弹层里「模型坐垫」一行显示 `seatDebug`（注释写明「真机排查」），是开发诊断文本；「当天高亮」像实现备注而非用户文案，让界面显得未完成。
- **证据**: `Vehicle3DSheet.swift:412-416` `if !seatDebug.isEmpty { HairLine…; InfoRow(title: "模型坐垫", value: seatDebug, mono: true) }`，`seatDebug` 由 `ModelViewerWebView` 的 JS 回调持续写入（`ModelViewerWebView.swift:298-302`）；`SigninPanel.swift:315` `Text("当天高亮")` 作为「7 天积分循环」的右侧说明；`Vehicle3DSheet.swift:289` 「该车型接口未返回 3D 模型」把接口术语直接给用户。
- **建议**: 诊断行仅在 `DebugModeStore.shared.isEnabled` 时显示（同 `OfficialThemeSheet` 的 diagnosticCard 已有此门控 `:47`）；「当天高亮」改成在当天圆点里写「今天」或去掉；接口口吻改成「该车型暂无 3D 模型，已显示官方图片」。

### [P3] `Vehicle3DSheet` 隐藏系统拖拽把手却没有自绘把手 — `HIG: Modality — sheet dismiss affordance`
- **ID**: VEH-18
- **位置**: `Polaris/Features/Vehicle/Vehicle3DSheet.swift:108`、`Polaris/Core/Design/AppleUI.swift:723`
- **维度**: Platform Conformance
- **影响**: 该 sheet 没有 `SheetHeader` 的胶囊把手，但 `sheetChrome()` 又统一 `presentationDragIndicator(.hidden)`，用户不知道可以下滑关闭，只能找右上角 36pt 的关闭按钮（该按钮还没 label，见 VEH-03）。
- **证据**: `Vehicle3DSheet.swift:108` 直接 `.sheetChrome()`；`AppleUI.swift:723` `.presentationDragIndicator(.hidden)`，注释写「自带把手（所以隐藏系统把手）」，而 `Vehicle3DSheet` 未使用带胶囊把手的 `SheetShell`/`SheetHeader`（`AppleUI.swift:621-626`）。
- **建议**: 给 `Vehicle3DSheet` 加同样的 36×5 胶囊把手（可抽 `SheetGrabber`），或该 sheet 改用 `sheetChrome` 之外显式 `.presentationDragIndicator(.visible)`；补关闭按钮 label。

### [P3] 主题/车模选择格的选中态未向 VoiceOver 暴露 — `HIG: Accessibility — selected state`
- **ID**: VEH-19
- **位置**: `Polaris/Features/Vehicle/ThemeSheet.swift:196`、`Polaris/Features/Vehicle/ReplayVehiclePickerSheet.swift:119`
- **维度**: Accessibility
- **影响**: 读屏用户无法确认当前选中了哪个背景主题/车模（选中仅靠描边、checkmark 图标与文字颜色）；`VehiclePickerSheet` 与 `TireSheet` 的筛选已正确加了 `.isSelected`，这两处遗漏。
- **证据**: `ThemeSheet.swift:196-211` `videoThemeCell` 的 `Button` 未加 `.accessibilityAddTraits(selected ? .isSelected : [])`，`:241-248` 的 checkmark 只是 `Image`；`ReplayVehiclePickerSheet.swift:119-131` `status(for:)` 的 `checkmark.circle.fill` 无 label，行 Button 也无 isSelected。对照 `VehiclePickerSheet.swift:88`、`MessageInboxView.swift:145`、`TireSheet.swift:525`。
- **建议**: 两个 `Button` 加 `.accessibilityAddTraits(selected ? .isSelected : [])` 并 `.accessibilityLabel("\(name)，\(selected ? "已选中" : "未选中")")`。

### [P3] 分区标题与内容的间距节奏不一致 — `Impeccable craft-floor: spacing — more space above a heading than below it`
- **ID**: VEH-20
- **位置**: `Polaris/Features/Vehicle/VehicleView.swift:552`、`Polaris/Customizations/Design/AppleProPageLayout.swift:5`、`Polaris/Customizations/Design/AppleProPageLayout.swift:22`
- **维度**: Appearance & Theming
- **影响**: 首页每个 section 标题（`AppleProSectionLabel`）只有 `.padding(.top, 4)`、无 `.bottom`，而外层 `VStack(spacing: 16)` 上下同距 → 标题与它所属卡片的距离和上一组到标题的距离一样，分组关系弱。
- **证据**: `VehicleView.swift:552` `VStack(spacing: AppleProPageLayout.sectionSpacing)`（16）；`AppleProPageLayout.swift:10-24` 的 `AppleProSectionLabel` 仅 `.padding(.top, 4)`（`:22`），无 bottom padding；对比 `AppleUI.swift:110-111` 的 `SectionHeader` 有 top 24 / bottom 8。
- **建议**: 给 `AppleProSectionLabel` 加 `.padding(.bottom, 4)` 并把 `.padding(.top, 12)` 提高，或把 section label 与它的卡片包成 `VStack(spacing: 8)`，组间维持 20–24。

### [P3] 读屏遍历顺序：顶栏 overlay 在整页内容之后（静态推断，未验证） — `HIG: Accessibility — reading order`
- **ID**: VEH-21
- **位置**: `Polaris/Features/Vehicle/VehicleView.swift:108`、`Polaris/Features/Vehicle/HeroStage.swift:114`
- **维度**: Accessibility
- **影响**: 首页顶栏（车名切换、主题、官方主题、仪表壁纸、消息）是 `ScrollView` 的 `.overlay(alignment: .top)` 后置兄弟，`HeroStage` 的 `ZStack` 里 `carLayer`（坐垫按钮）又在 `topRow` 之前——读屏可能先念完整页内容/坐垫按钮，最后才到顶栏入口。**未在真机 VoiceOver 实测**。
- **证据**: `VehicleView.swift:108-143` 顶栏作为 `VStack` 的 `.overlay` 写在 `ScrollView` 之后；`HeroStage.swift:100-136` 的 `ZStack` 顺序为 backdrop → bottomWash → `carLayer`（含坐垫按钮 `:442-459`）→ `VStack`（`topRow`、`batteryBlock`、`statusRow`、`tireBar`）。
- **建议**: 在真机 VoiceOver 验证；如需固定顺序，用 `.accessibilitySortPriority` 或把顶栏移到内容前的 `safeAreaInset(edge: .top)`；`carLayer` 内非交互层加 `.accessibilityHidden(true)`。

### [P3] `ReplayVehiclePickerSheet` 在行 body 里同步读图 — `Impeccable: Performance — image handling`
- **ID**: VEH-22
- **位置**: `Polaris/Features/Vehicle/ReplayVehiclePickerSheet.swift:41`
- **维度**: Performance
- **影响**: 每个 2D 车图行在 `body` 里 `UIImage(contentsOfFile:)` 同步解码，滚动时占用主线程；车图多时列表卡顿（当前该 sheet 未挂载，故 P3）。
- **证据**: `ReplayVehiclePickerSheet.swift:41` `if let image = UIImage(contentsOfFile: asset.file.path) { Image(uiImage: image)… }`，在 `ForEach(OfflineVehicleAssets.photos)` 的行里。
- **建议**: 复用 `CachedRemoteImage`/`ResourceCache` 的异步缩略图缓存，或先读一张小缩略图并 `.task` 解码；不要在 `body` 同步读盘。

### [P3] `TireHistoryChart` 对 VoiceOver 只暴露散点文字，无摘要 — `HIG: Accessibility — data visualization`
- **ID**: VEH-23
- **位置**: `Polaris/Features/Vehicle/TireSheet.swift:605`、`Polaris/Features/Vehicle/TireSheet.swift:431`
- **维度**: Accessibility
- **影响**: 读屏会逐个念出 9pt 的轴刻度（1.9/2.4/3.2、时间）和数值标签，噪音大且读不出趋势；虽然下方 `historySummary` 有最低/平均/最高，但图表本身没有可理解的描述。
- **证据**: `TireSheet.swift:562-676` 的 `TireHistoryChart` 无 `.accessibilityElement`/`.accessibilityLabel`/`.accessibilityHidden`，`GeometryReader` 内的 `Text` 会各自成为元素；`:439-441` 的 `historySummary` 已给出每轮 `最低/平均/最高`。
- **建议**: 给图表 `.accessibilityElement(children: .ignore)` + `.accessibilityLabel("胎压走势图，前轮最低 x，平均 y，最高 z；后轮…")`，或 `.accessibilityHidden(true)` 并确认 `historySummary` 可被读出（其数值目前是独立 Text，最好加组合 label）。

## 系统性模式

1. **固定字号是全局默认，不是个别遗漏。** 30 个文件 305 处 `.system(size:)`、230 处作用于 `Text`、35 处 <11pt；`Theme` 明明提供了 text style（`largeTitle/title2/headline/callout/footnote/caption`）却只在少数地方使用。根因是这批页面从固定设计稿迁移时没有做 Dynamic Type 改造；杠杆是在 `Theme` 增加统一的 type ramp（`@ScaledMetric` + `relativeTo`）并批量替换，配合一个 `.system(size:)` 的 lint 门禁。
2. **对比度契约写了但没被执行。** `AppleProPalette.contrast`、`AppleProColors.readableInk`、`onAccentDark` 都满足 AA，`PrimaryButton` 也正确使用了 `readableInk`；但页面里大量直接用 `Theme.green`（systemGreen 浅色 2.16:1）、`Theme.orange`（2.14:1）当文字色，以及在 `Theme.brand`（深色 `#5CC8FF`）上写 `.foregroundStyle(.white)`。根因是「语义色」与「对比契约色」两套并存，修复杠杆是把 `charge/warning/danger/onAction` 定为唯一可作文字色的 token，并让 `Theme.green/orange` 退出文字用途。
3. **无障碍是事后补丁，不是组件默认值。** 30 个文件只有 17 行 `accessibility*` 修饰符；`SheetHeader` 的关闭按钮有 label、`AppleProHeaderControl` 有 44pt，但各页自绘的按钮/开关没有。`accessibilityLabel` 一旦加在容器上就把可见数值覆盖掉（电池块、电源按钮、签到卡）。修复杠杆：把 label/44pt/isSelected/Reduce Motion 下沉到共享组件（`AppleProHeaderControl`、`SheetHeader`、一个 `LabeledToggle`），页面只传文案。
4. **状态覆盖只做了「成功路径」。** 首页/电池有 skeleton、空态、error banner；胎压把失败当「无传感器」、官方主题刷新失败静默、仪表壁纸的删除/上传错误写在被遮住的主 sheet、照片导入失败 `return`。根因是 service 返回 `Optional` 而非错误，视图没有 error 状态变量。修复杠杆：让 service 区分「空数据」与「请求失败」，统一 `LoadState<T>`（idle/loading/loaded/empty/failed）。
5. **3D 主视觉与页面其它区域是两套语言。** `HeroStage`/`Vehicle3DSheet` 用 raw hex 舞台渐变、径向光、白 55% 玻璃圆、彩色发光阴影、纯色状态；页面主体是 Apple Pro 实色卡。根因是主视觉先于 Apple Pro 迁移、按「舞台」单独调色；杠杆是把舞台色进 `AppleProPalette` 并删掉 glow，把顶栏玻璃圆改成自适应材质。
6. **未挂载 UI 在累积。** `VehicleDetailView`、`ReplayVehiclePickerSheet` 无调用点，`Vehicle3DSheet` 的 `show3D` 永不置 true，`HeroStage.onPickModel` 传空闭包——旧入口被删后视图还在，带来「看起来能点却没反应」。杠杆：删除未挂载文件或接线，并在 CI 检查无引用 View / 空闭包。

## 做得好的地方

- **共享弹层外壳**：`SheetShell` + `SheetHeader`（`AppleUI.swift:603-667`）用 `safeAreaInset` 固定头部、`.bar` 磨砂底、自绘 36×5 把手、可缩放 `title2` 标题、44×44 关闭按钮带 `accessibilityLabel("关闭")`；`sheetChrome` 统一 28 圆角与背景。大多数 sheet 都复用了它。
- **原生控件的选择是对的**：`PhotosPicker`（`ThemeSheet`、`DashboardWallpaperSheet`）、`Toggle`、`Menu`（`VehicleSettingsView`）、`confirmationDialog`（`MessageInboxView` 清空、`VehicleView` 开坐垫、`RangeLearningCard` 重置）、`.alert`、`.refreshable`、`DisclosureGroup`、`Slider`、`List` + `NavigationStack`（`ReplayVehiclePickerSheet`）——没有手搓开关/分段/弹窗。
- **正确的 44pt 与选中态范例**：`AppleProHeaderControl` 44×44（`AppleProPageLayout.swift:26-38`）、`AppleProSelectionStyle` `minHeight: 44`（`AppleProSelectionStyle.swift:11`）、`VehiclePickerSheet.swift:88`、`MessageInboxView.swift:145`、`TireSheet.swift:525` 的 `.isSelected` trait；`MessageInboxView` 头部「全部已读/清空」有 label。
- **性能意识**：`LazyVStack`（消息）、`LazyVGrid`（主题/壁纸/盲盒）、`screenActive` 暂停主视觉 3D/视频（`VehicleView.swift:358`）、`VehicleSceneView` 的 `active` 停 display link、`ModelViewerWebView` 的 `reuseKey` WebView 池、`ResourceCache` 缓存与 `CachedRemoteImage` 异步加载；`BatterySheet` 的 20s 轮询用 `.task` 随视图取消；`HeroStage` 用 `.transaction { $0.animation = nil }` 抑制多余动画。
- **状态骨架做得细**：`VehicleView.loadingState`（`VehicleView.swift:686-698`）、`BatterySheet` 的 skeleton/empty/error/footer（`BatterySheet.swift:32-50, 659-701`）、`TireSheet` 的空态与「下拉/点刷新」双入口、`MessageInboxView` 的 loading/error/empty、`DashboardWallpaperSheet` 的「暂无壁纸」、`OfficialThemeSheet` 的 loadingCard 与 error banner（首载时）、`Vehicle3DSheet` 的 GLB 下载失败/加载失败文案。
- **对比度正确的示范**：`PolarisVehiclePowerButton`（`VehicleActionControls.swift:44-45, 98`）用 `AppleProColors.onAction` 与 `coloredInk`；`PrimaryButton` 用 `readableInk(on:scheme:)`；`BatterySheet` 的电量/充电文字用 `AppleProBatteryStyle.metricColor`（`AppleProColors.charge/action`）；`AppleProSelectionStyle` 用 `selectionInk` on `selectionFill`（6.97:1 / 9.47:1）。
- **其它**：无 emoji 代替图标（全量正则 0 命中）；SF Symbols 使用一致；无渐变文字、无 all-caps、无典型嵌套卡片；`AppleProSectionLabel` 带 `.isHeader` trait；`Theme.green/orange` 之外的 `AppleProColors` 对比契约本身全部通过；`VehicleScene` 的 4 处 `UIColor(hex:)` 属 3D 灯光材质，不计入 UI raw hex。

## 误报排查（已核对，不列为发现）

- **44pt 合格项不重复计**：`HeaderAction`（`AppleUI.swift:317` 44）、`SheetHeader` 关闭（`:650` 44）、`MessageInboxView` 头部的 `AppleProHeaderControl` 44×44、`TireSheet` 的 `periodChip`（`appleProSelection` minHeight 44）、`VehicleView` 的 dock 卡 66×72 与电源按钮 72 高、`VehiclePickerSheet` 整行按钮——均为合格目标，未计入 VEH-06。
- **3D 渲染器里的字号**：`ModelViewerWebView`、`VehicleSceneView` 无 SwiftUI 文本，不计 Dynamic Type；`VehicleScene.swift` 的 4 处 `UIColor(hex:)` 是 SceneKit 灯光/材质，不属于 UI token。
- **主题/车图数据色不算硬编码**：`theme.colors`（用户主题）与官方主题图是授权素材，按 brief 不重着色，未列入 VEH-12。
- **`minimumScaleFactor` 不视为 Dynamic Type 解法**：数值读数的 `minimumScaleFactor` + `monospacedDigit` 是合理的防溢出手段（`BatterySheet.swift:233`、`:250`），但无法替代字号缩放，仍计入 VEH-01；不另行报「截断」。
- **`Theme.tertiary` 与 `Theme.secondary` 同值**：两者都映射 `AppleProColors.secondary`（`Theme.swift:15-16`），只是冗余别名，不是对比度缺陷，未报。
- **`Theme.cardShadow` 为 `Color.clear`**（`BentoPhoneTheme.swift`）：`.shadow(color: Theme.cardShadow, …)` 是空操作，不算多余阴影。
- **`StatusPill(pulsing:)` 默认 false**、`RingProgress(charging:)` 在签到页为 false：未把这两处当脉冲问题；计入 VEH-02 的是实际默认触发的 `ChargingChip`、`ChargingBar`、`SkeletonBar` 等。
- **`VehicleView` 主视觉高度本身随屏幕高度变化**（`height: max(388, fullHeight * 0.47)`）：竖屏无问题，只有横屏的 388 下限才是问题（VEH-15）。
- **`ReplayVehiclePickerSheet` 用 `List`**：已虚拟化，不是未虚拟化列表；只报行内同步读图（VEH-22）。
- **`VehicleDetailView`/`ReplayVehiclePickerSheet` 的逐屏问题不重复展开**：当前未挂载，统一在 VEH-09 记一次；其内部问题只在覆盖表备注中标注。
- **`Color(hex: 0x080E18)` 的 scrim**：压图保证白字可读是有意为之，未计入 VEH-12；问题在于覆盖范围不够（VEH-05）。

## 建议的维度评分

| 维度 | 建议分（0–4） | 依据 |
|---|---|---|
| Accessibility | 1 | 230 处固定 Text 字号（35 处 <11pt）击穿 Dynamic Type；Reduce Motion 全区域 0 处；Vehicle3DSheet 2 个无名按钮 + 3 处无名 Toggle；浅色状态色 2.1:1、深色白字 1.88:1；`accessibilityLabel` 覆盖电量数值；大量 <44pt 目标。 |
| Performance | 3 | `LazyVStack`/`LazyVGrid`、3D/视频离屏暂停、WebView 复用、`ResourceCache` 都到位；仅滚动 offset 每帧写 `@State` 导致整页重算（VEH-11）与弹层 20s 轮询叠加，未真机测量。 |
| Appearance & Theming | 2 | Apple Pro token 已接入（surface/label/secondary/line/surfaceAlt），但 37 处 UI raw hex、离调橙 2.6:1、旧蓝骨架渐变、彩色发光阴影、状态色绕过 `charge/warning` 契约。 |
| Platform Conformance | 2 | 原生 sheet/PhotosPicker/Toggle/Menu/alert/confirmationDialog/refreshable/List 使用正确；但隐藏把手无替代、破坏性操作无确认、3 个未挂载/未触发界面与空操作入口、错误反馈缺失。 |
| Adaptivity | 2 | 横屏 388pt 主视觉占满视口；375pt 宽 7 天行 316pt > 311pt；固定 176/46 高与 `lineLimit(1)`；无 `verticalSizeClass`/大字号处理；`statusBarHeight` 47 回退。 |

**合计 10/20（Acceptable — significant work needed）。**
