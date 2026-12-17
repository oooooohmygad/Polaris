# Impeccable UI 审计 — Device（2026-12-17 静态审计）

> 范围：`Polaris/Features/Device/Views/**`、`Polaris/Features/Device/Dashcam/**`（视图 / 播放器）、`Polaris/Customizations/Device/**`（视图 / 呈现）；基线 commit `626fc7b`；方法：源码级 native audit（无模拟器截图）。

规则 ID 约定：`ios-*` 为 Impeccable native 审计（`audit.native.md` 五维 + `ios.md` 平台规则）的条目名，`impeccable/*` 为 Impeccable 4.13.16 检测器的同名 slop 规则，`HIG-*` 为 Apple HIG 条目。状态覆盖（loading / empty / error / disabled / confirmation）类发现归入 Platform Conformance，文案类发现归入 Appearance & Theming。

## 结论
- 审核屏幕：50 个；文件：23 个（另核对 1 个生命周期协调器与 `DashcamStore` / `DeviceBLEManager` 等状态出口）
- 发现：P0 0 / P1 9 / P2 16 / P3 4
- 一句话结论：Device 区已经完成 Apple Pro 的"颜色层"迁移（共享详情栈、原生 Picker/Stepper/Sheet、SF Symbols 为主），但**未达到 Impeccable 规则合规**——旧版手写视图的固定字号、对比度、无障碍标签、Reduce Motion、触控区与深色主题仍有系统性缺口，集中在可集中修复的共享控件层。

## 屏幕覆盖清单
| 屏幕 / 浮层 | 主要文件 | 结论 | 备注 |
|---|---|---|---|
| 设备 Tab 主页（含计量模块 / 控制器卡） | `Polaris/Features/Device/Views/DeviceTabView.swift` | 有问题 | 固定字号、摘要磁贴 10.5pt、记忆格 `onTapGesture`、嵌套按钮、无标签 Toggle |
| 设备设置 sheet | `DeviceTabView.swift:786` | 有问题 | `labelsHidden` 开关无名称；云盒为未实现功能的可用开关 |
| 蓝牙日志 sheet | `DeviceTabView.swift:890` | 通过 | 等宽 11pt 日志为数据文本；清空 / 完成齐全 |
| 连接设备扫描 sheet（含筛选 / 品牌 / 未知设备 / 控制器扫描） | `Polaris/Features/Device/Views/DeviceSharedViews.swift:201` | 有问题 | 筛选与连接 chip 低于 44pt；Menu 无标签；渐变连接按钮 |
| 清除全部蓝牙缓存确认 | `Polaris/Customizations/Device/DeviceSheets.swift:94` | 通过 | 破坏性操作有明确后果说明 |
| 控制器概览页 | `Polaris/Customizations/Device/ControllerDeviceDetail.swift:7` | 有问题 | 48pt 固定数字、无 Reduce Motion、标题与导航重复 |
| 控制器设置表单（`PolarisControllerDeviceDetail`） | `PolarisInstrumentRuntime`（仓库外） | 未验证 | 源码不在本 checkout，仅审计 host 入口与调用 |
| 电量来源设置 sheet（`PolarisBatteryDeviceSettings`） | `PolarisInstrumentRuntime`（仓库外） | 未验证 | 同上 |
| BMS 详情页 | `Polaris/Features/Device/Views/BMSDetailView.swift` | 有问题 | Dynamic Type、浅色对比度、无数据时显示 0 值、嵌套磁贴 |
| BMS 设置 sheet | `BMSDetailView.swift:598` | 有问题 | 复制 toast 深色对比度；续学入口为共享组件（超出文件范围） |
| 计量模块共用详情页（zx / 蓝宝 / 达锂） | `BMSDetailView.swift`（`source` 切换） | 有问题 | 同 BMS 详情页；轮询按钮无标签 |
| zx 计量详情页 | `Polaris/Features/Device/Views/ZxMeterDetailView.swift` | 有问题 | 2 个无标签 toolbar 按钮、固定字号、SOC 环 raw hex |
| zx 设备与电池信息 sheet | `ZxMeterDetailView.swift:56` | 有问题 | 固定字号；4 列 14pt 数据格 |
| 蓝宝计量详情页 | `Polaris/Features/Device/Views/BlueBabeMeterDetailView.swift` | 有问题 | 无效 SF Symbol、轮询按钮无标签、固定字号 |
| 蓝宝设备设置 sheet | `BlueBabeMeterDetailView.swift:425` | 有问题 | 清除能量记录 / 设备重启无二次确认 |
| 蓝宝匹配码 sheet | `BlueBabeMeterDetailView.swift:506` | 有问题 | 非 6 位保存无任何反馈（P3） |
| 蓝宝电压 / 电流校准 alert | `BlueBabeMeterDetailView.swift:71` | 通过 | 系统 alert + 说明文字 |
| 达锂计量详情页 | `Polaris/Features/Device/Views/DLMeterDetailView.swift` | 有问题 | 抓包 token 编辑器面向开发者、固定字号 |
| 达锂登录 token 编辑器 | `DLMeterDetailView.swift:66` | 有问题 | 开发向文案（P3）；胶囊按钮小 |
| 充电机详情页（蚂蚁 / 富格 / 多品牌只读） | `Polaris/Features/Device/Views/ChargerDetailView.swift` | 有问题 | 103 处固定字号；控制台 10 键 40pt；协议术语；对比度 |
| 充电参数 sheet | `ChargerDetailView.swift:1316` | 有问题 | 写入按钮 34×34 且无标签；固定字号；协议术语 |
| 权限密码 sheet | `ChargerDetailView.swift:1539` | 有问题 | 固定字号；深色模式白字按钮对比度 |
| 充电机诊断 sheet | `ChargerDetailView.swift:1606` | 有问题 | 固定字号；复制 toast 深色对比度 |
| 充电机设置 sheet | `ChargerDetailView.swift:1745` | 有问题 | 20pt 边距与其余 sheet 不一致；固定字号 |
| 充电控制确认 / 强制输出确认 dialog | `ChargerDetailView.swift:126-158` | 通过 | 危险动作均有二次确认与后果说明 |
| LED 大灯详情页 | `Polaris/Features/Device/Views/HeadlightDetailView.swift` | 有问题 | 固定字号、9pt 标注、30pt 加号、彩色光晕（图内光晕属合理） |
| 大灯设置 sheet | `HeadlightDetailView.swift:569` | 有问题 | 固定字号、10pt 范围文字、原生分段/开关正确 |
| 保存记忆 sheet | `HeadlightDetailView.swift:411` | 有问题 | 固定字号；保存按钮 44pt 正确 |
| 大灯诊断 sheet | `HeadlightDetailView.swift:479` | 有问题 | 复制 toast 深色对比度；固定字号 |
| 日行灯详情页 | `Polaris/Features/Device/Views/LampDetailView.swift` | 有问题 | 色轮 / 色板 VoiceOver 不可用、`repeatForever`、光晕、小触点 |
| 附近的灯具 sheet | `LampDetailView.swift:334` | 有问题 | 固定字号、10.5pt 名称 |
| 日行灯诊断 sheet | `LampDetailView.swift:833` | 有问题 | 复制 toast 深色对比度；固定字号 |
| 点睛仪表详情页 | `Polaris/Features/Device/Views/DianjingDetailView.swift` | 有问题 | 全局 `isConnected` 判断、手写分段、tap target |
| 仪表配置 sheet | `DianjingDetailView.swift:366` | 有问题 | `labelsHidden` Toggle 无名称、40pt 清零按钮 |
| 水冷详情页 | `Polaris/Features/Device/Views/WaterCoolerDetailView.swift` | 有问题 | 固定字号、32pt 预设按钮、激活态橙色光晕 |
| 水冷设置 sheet | `WaterCoolerDetailView.swift:372` | 有问题 | 38pt 导出按钮、10pt 日志、toast 深色对比度 |
| 水冷日志分享 | `WaterCoolerDetailView.swift:507` | 通过 | 原生 `UIActivityViewController` |
| 记录仪详情页（未连接 / 已连接） | `Polaris/Features/Device/Dashcam/DashcamDetailView.swift` | 有问题 | 无标签 toolbar 与录像按钮、固定字号、失败无反馈 |
| 记录仪通信日志 sheet | `DashcamDetailView.swift:74` | 有问题 | 固定字号；无显式关闭按钮（依赖下滑） |
| 记录仪设置页 | `Polaris/Features/Device/Dashcam/DashcamSettingsView.swift` | 有问题 | 固定字号、`labelsHidden` Toggle 无名称 |
| 参数编辑 sheet | `DashcamSettingsView.swift:596` | 有问题 | 固定字号；原生 sheet 结构正确 |
| 选项选择 sheet | `DashcamSettingsView.swift:555` | 通过 | 原生 `List` + checkmark |
| WiFi 密码修改 alert | `DashcamSettingsView.swift:385` | 通过 | 系统 alert + 说明 |
| 设备文件页 | `Polaris/Features/Device/Dashcam/DashcamFilesView.swift` | 有问题 | body 内读盘 / 写 `@Published`、筛选无空态、10.5pt 文件名 |
| 删除文件确认 | `DashcamFilesView.swift:172` | 通过 | 二次确认 + 后果说明 |
| 照片回放页 | `DashcamFilesView.swift:320` | 有问题 | 固定字号；保存按钮可及性一般 |
| .ts 回放页 | `DashcamFilesView.swift:387` | 有问题 | 播放按钮为 40pt 图标且无标签 |
| mp4 下载回放页 | `DashcamFilesView.swift:465` | 有问题 | 主线程逐字节写盘 + 逐字节进度更新（P1） |
| 兼容电池协议入口（扫描 sheet 内） | `Polaris/Customizations/Device/BatteryDeviceViews.swift:115` | 通过 | 卡片文字清晰、有 chevron |
| 续航自学习入口行（BMS 设置内） | `Polaris/Core/Range/RangeLearningCard.swift:667` | 通过 | 共享组件，超出本区域文件范围，仅核对存在 |

说明：`Polaris/Customizations/Settings/AppleProSettingsRows.swift` 与 `SettingsCustomEntries.swift` 未被任何 Device 屏幕引用（已 grep 确认），不纳入本区发现。`DashcamStore` / `DashcamTSParser` / `DashcamRTSPClient` 等非 UI 文件仅在驱动用户可见状态时作为证据引用。

## 发现

### [P1] Dynamic Type 在设备区整体失效 — `ios-a11y.dynamic-type`
- **ID**: DEV-01
- **位置**: `Polaris/Features/Device/Views/ChargerDetailView.swift:715`、`Polaris/Features/Device/Views/DeviceTabView.swift:674`、`Polaris/Features/Device/Views/HeadlightDetailView.swift:254`
- **维度**: Accessibility
- **影响**: 用户调大系统字号后，设备区的读数、标签、按钮文案几乎都不变；`.lineLimit(1)` + `.minimumScaleFactor` 还会把字越缩越小，低视力用户无法放大关键数据。
- **证据**: 18 个 UI 文件共 446 处 `.font(.system(size: ...))`，`relativeTo:` 全仓库 0 处（系统文本样式仅约 100 处）。如 `BMSDetailView.swift:176` 的 SOC 为 46pt、`ChargerDetailView.swift:715` 的电压 40pt，`DeviceTabView.swift:674-686` 的摘要磁贴为 16 / 11 / 10.5pt；`HeadlightDetailView.swift:254` 的 44pt 百分数同样固定。
  ```swift
  Text("\(Int(panel.soc))")
      .font(.system(size: 46, weight: .bold, design: .rounded))
  ```
- **建议**: 建立共享字体（`Font.system(size:weight:design:relativeTo:)`，如 `Theme.metric(relativeTo: .largeTitle)`）或改用 `Theme.headline / caption`；大数字用 `.dynamicTypeSize(...DynamicTypeSize.accessibility3)` 限幅，并取消用 `minimumScaleFactor` 压字替代换行。

### [P1] 浅色模式状态色文字对比度不足 — `ios-a11y.contrast`
- **ID**: DEV-02
- **位置**: `Polaris/Features/Device/Views/BMSDetailView.swift:278`、`Polaris/Features/Device/Views/DeviceTabView.swift:449`、`Polaris/Features/Device/Views/ChargerDetailView.swift:1177`
- **维度**: Accessibility
- **影响**: "已连接 / 电池状态正常 / 无保护触发 / 充电中" 等状态文字在浅色卡片上对比度只有约 2:1，阳光下或低视力用户几乎看不清；12% 同色胶囊内的状态字更差。
- **证据**: `Theme.green = Color(uiColor: .systemGreen)`（`Polaris/Core/Theme.swift:27`），浅色 `#34C759` 对 `Theme.surface` `#F9FCFF` 为 2.16:1，对 12% 同色胶囊为 1.96:1；`Theme.orange` 2.14:1、`Theme.red` 3.45:1、`Theme.teal` 2.50:1、`Color(hex: 0x0EA5E9)` 2.69:1（WCAG AA 小字要求 4.5:1）。`BMSDetailView.swift:278` 的 13pt bold 绿色正文、`DeviceTabView.swift:449` 的 `StatusPill(text: "已连接", color: Theme.green)`（胶囊底 `color.opacity(0.12)`，`AppleUI.swift:238`）、`ChargerDetailView.swift:1177` 的绿色 13pt bold 均为代表。
- **建议**: 文字/图标改用已通过对比度的 token：`AppleProColors.charge`（浅色对 surface 5.57:1、对 12% 胶囊 4.68:1）、`warning`、`danger`、`action`；或系统色只用于填充/图形，文字用 `AppleProColors.readableInk`。

### [P1] 深色模式白字落在自适应亮色底上（toast 近白底白字） — `ios-theming.dark-mode`
- **ID**: DEV-03
- **位置**: `Polaris/Features/Device/Views/ChargerDetailView.swift:169`、`Polaris/Features/Device/Views/BMSDetailView.swift:724`、`Polaris/Features/Device/Views/DianjingDetailView.swift:331`
- **维度**: Accessibility
- **影响**: 深色模式下 6 个复制 / 控制 toast 变成近白底白字（约 1.5:1），信息基本不可读；主按钮白字落在浅蓝 `Theme.brand`（`#5CC8FF`）上约 1.9:1，操作文案难辨。
- **证据**: `Theme.label` 深色为 `#F1F6FC`（`AppleProColors.swift:8`）；`Text(...).foregroundStyle(.white)` + `.background(Theme.label.opacity(0.85…0.9))` 出现在 `ChargerDetailView.swift:169-172`、`:1677-1680`、`BMSDetailView.swift:724-727`、`HeadlightDetailView.swift:543-546`、`LampDetailView.swift:887-890`、`WaterCoolerDetailView.swift:492-495`（白字对混合后底色约 1.51:1）。另有约 18 处 `.foregroundStyle(.white)` 按钮 / 徽标覆在 `Theme.brand` / 设备 tint 上：`ChargerDetailView.swift:1580-1581`、`DianjingDetailView.swift:331-336`、`DashcamSettingsView.swift:531-534`；深色 `Theme.brand = #5CC8FF`，白字 1.88:1，`waterCoolerTint` 深色 `#38BDF8` 白字 2.14:1。仓库已有 `AppleProColors.onAction`（深色 `#061524`，9.79:1）与 `readableInk(on:scheme:)`（`AppleProColors.swift:37-47`）。
- **建议**: 所有填充按钮改用 `AppleProColors.onAction` 或 `AppleProColors.readableInk(on:scheme:)`；toast 统一到固定深色胶囊（如 `Color.black.opacity(0.82)` 的 `ToastView`）或 `Theme.surface` 底 + `Theme.label` 字，不要用 `Theme.label` 当深色底。

### [P1] 11 个图标控件缺少无障碍标签 — `ios-a11y.control-label`
- **ID**: DEV-04
- **位置**: `Polaris/Features/Device/Views/BMSDetailView.swift:138`、`Polaris/Features/Device/Dashcam/DashcamDetailView.swift:48`、`Polaris/Features/Device/Views/ZxMeterDetailView.swift:31`
- **维度**: Accessibility
- **影响**: VoiceOver 用户听到的是未本地化的符号名或"按钮"，无法知道是"暂停轮询 / 打开日志 / 设置 / 读取参数 / 发送 / 开始录像"；同一 toolbar 里有的按钮有 label、有的没有，说明是遗漏而非设计。
- **证据**: 7 个 toolbar 图标按钮缺 `.accessibilityLabel`：`BMSDetailView.swift:138-140`、`ChargerDetailView.swift:78-82`、`BlueBabeMeterDetailView.swift:41-45`、`ZxMeterDetailView.swift:31-35` 与 `:38-40`、`DashcamDetailView.swift:48-53` 与 `:54-59`。对照同 toolbar 有 label 的按钮：`BMSDetailView.swift:144`、`LampDetailView.swift:109`、`:116`。另有 4 类无标签图标控件：`ChargerDetailView.swift:1519-1529` 每行参数的纸飞机写入按钮（34×34）、`DashcamDetailView.swift:205-233` 录像主按钮（只有 Circle，文字在 Button 外）、`DashcamFilesView.swift:419-425` 播放/暂停 40pt 图标、`DeviceSharedViews.swift:596-610` 的 `ellipsis.circle` Menu（30×30）。
- **建议**: 所有图标按钮补 `.accessibilityLabel`（"暂停轮询"/"继续轮询"、"读取参数"、"发送参数"、"开始录像"/"暂停录像"、"播放"/"暂停"、"按类型打开"）；用 `AppleProHeaderButton` 的 44×44 + label 模式统一 toolbar 按钮；录像按钮加 `.accessibilityValue(store.recording ? "录像中" : "待机")`。

### [P1] Reduce Motion 在设备区完全未接入，且有常驻循环动效 — `ios-a11y.reduce-motion` / `impeccable/pulsing-dot`
- **ID**: DEV-05
- **位置**: `Polaris/Features/Device/Views/LampDetailView.swift:953`、`Polaris/Core/Design/AppleUI.swift:227`、`Polaris/Core/Design/Motion.swift:18`
- **维度**: Accessibility
- **影响**: 开启"减弱动态效果"后，设备页仍有错峰滑入、常驻呼吸点、灯效预览的彩虹 / 呼吸 / 频闪 / 流光循环（频闪 0.35s 交替）；前庭敏感与光敏用户会不适，也持续耗电。
- **证据**: 设备区 0 处 `accessibilityReduceMotion`（全仓库仅 `BentoMainTabBar` 与启动动画 2 处使用）。`StaggerIn` 以 offset 10→0 弹簧入场，在 `DeviceTabView.swift:142-163`、`DeviceSharedViews.swift:342` 逐卡调用；`StatusPill(pulsing: true)` 使用 `Motion.breathe` 的 `.repeatForever`（`AppleUI.swift:227-240`），设备区 16 处 `pulsing:`（如 `DeviceTabView.swift:303`、`:449`）；`LampModePreviewChip` 有 4 个 `repeatForever`（`LampDetailView.swift:956-962`）。另有 SOC 环 / 条动画：`BMSDetailView.swift:170`、`ZxMeterDetailView.swift:109`、`BlueBabeMeterDetailView.swift:191`、`WaterCoolerDetailView.swift:133`、`:239`、`ChargerDetailView.swift:780`。
- **建议**: 读取 `@Environment(\.accessibilityReduceMotion)`；Reduce Motion 时 `StaggerIn` 直接显示、`StatusPill` 不 pulsing（"已连接"常驻呼吸点本身也属 `impeccable/pulsing-dot`，建议整体去掉 pulsing）、`LampModePreviewChip` 只显示静态色带、进度环无动画更新。

### [P1] 大量按钮低于 44pt 触控区 — `ios-a11y.touch-target`
- **ID**: DEV-06
- **位置**: `Polaris/Features/Device/Views/ChargerDetailView.swift:884`、`Polaris/Features/Device/Views/ChargerDetailView.swift:336`、`Polaris/Features/Device/Views/DeviceSharedViews.swift:608`
- **维度**: Accessibility
- **影响**: 充电控制台的 10 个核心按钮仅 40pt 高，预设电压/电流 30pt，扫描页类型筛选与"连接"胶囊约 30pt，色板 30pt，加号 30pt——手指稍偏就点错；控制台里还混着"恢复出厂 / 重启"等危险指令。
- **证据**: 17 个 Button 以固定 30–42pt 高度绘制：`ChargerDetailView.swift:336,417`（30）、`:884`（40，控制台 10 键 `LazyVGrid` `:845-856`）、`:919,930`（38）、`:1356,1642,1707`（42）、`:1525`（34×34）；`WaterCoolerDetailView.swift:327`（32）、`:425,439`（38）；`DianjingDetailView.swift:427`（40）；`LampDetailView.swift:273`（38）、`:868`（42）；`HeadlightDetailView.swift:330`（30×30）、`:524`（42）。另有 `DeviceSharedViews.swift:608` 的 30×30 Menu，以及仅靠 6–7pt 垂直 padding 的胶囊 chip：`DeviceSharedViews.swift:539`、`:641`、`:738`、`:828`，`DeviceTabView.swift:777`，`DianjingDetailView.swift:211`，`LampDetailView.swift:689`。`BentoTokens.controlHeight = 48` 已定义但未使用。
- **建议**: 统一最小 44×44：控制台按钮改 `BentoTokens.controlHeight`（48）或 `frame(minHeight: 44)`；30pt 预设 / 色板 / 加号外扩 `contentShape` 到 44pt；chip 使用 `AppleProSelectionStyle`（已 `minHeight: 44`）或 `.frame(minHeight: 44)`。

### [P1] 日行灯色轮与色板对 VoiceOver 不可用 — `ios-a11y.custom-control`
- **ID**: DEV-07
- **位置**: `Polaris/Features/Device/Views/LampDetailView.swift:486`、`Polaris/Features/Device/Views/LampDetailView.swift:508`
- **维度**: Accessibility
- **影响**: 读屏用户无法知道 9 个色点是什么颜色，也无法选色或调饱和度；"颜色调节"整块对 VoiceOver 不可用，等于无法完成灯具主要任务。
- **证据**: 9 个 30×30 色点只用 `.onTapGesture`（`:496-500`），无 label、无选中语义；色轮是 `Circle()` + `DragGesture(minimumDistance: 0)`（`:550-565`），没有 `.accessibilityLabel` / `.accessibilityValue` / `.accessibilityAdjustableAction`。旁边的 `#hex` 与 RGB 文本不是可聚焦控件。
- **建议**: 色板改为 `Button` + `.accessibilityLabel("红色")` + `.accessibilityValue(hex)` + `.isSelected`；色轮包一层无障碍元素，提供 `accessibilityValue("H 120 S 80")` 与 `accessibilityAdjustableAction`，或以"预设色 + 饱和度滑块"作为等价路径。

### [P1] 点睛仪表详情页用全局 `isConnected` 判断连接 — `ios-platform.state`
- **ID**: DEV-08
- **位置**: `Polaris/Features/Device/Views/DianjingDetailView.swift:23`（并在 `:99`、`:136`、`:246`、`:306`、`:313`、`:348`、`:431`、`:473`、`:489` 使用）
- **维度**: Platform Conformance
- **影响**: 多设备同时连接时（`DeviceTabView.swift:72` 明确支持"多类同时连接"），点睛仪表已断开，本页仍显示"已连接"、菜单 / 表盘 / 确认按钮全部可点；用户切换表盘会失败且无解释。
- **证据**: `private var connected: Bool { ble.isConnected }`（`:23`）；`DeviceBLEManager.swift:261` 的 `var isConnected: Bool { !connectedDevices.isEmpty }` 是"任意设备已连接"，不是 `.dianjingMeter`。其余详情页均按类型判断：`ChargerDetailView.swift:25`、`LampDetailView.swift:33`、`WaterCoolerDetailView.swift:17`、`BMSDetailView` 的 `panel.connected`。
- **建议**: 改为 `ble.isConnected(.dianjingMeter)`，顶部状态在断开时回到"未连接"并禁用下发。

### [P1] mp4 回放在 MainActor 上逐字节写盘并逐字节刷新进度 — `ios-perf.main-thread`
- **ID**: DEV-09
- **位置**: `Polaris/Features/Device/Dashcam/DashcamFilesView.swift:536`
- **维度**: Performance
- **影响**: 回放 mp4/mov 时几十 MB 的视频会产生千万次循环和 UI 更新（`progress` 是 `@State`），下载期间滚动 / 返回卡顿甚至假死。
- **证据**: `downloadAndPlay()` 标注 `@MainActor`（`:514`），循环内逐字节写盘并改 `progress`：
  ```swift
  for try await byte in bytes {
      try handle.write(contentsOf: [byte])
      received += 1
      if total > 0 { progress = Double(received) / Double(total) }
  }
  ```
- **建议**: 用 `URLSession.download(for:)`，或按 256KB 块批量 `write`，进度按 1–2% 节流更新；下载完成后再 `AVPlayer(url:)`。

### [P2] `AppleCard(onTap:)` 内再嵌 Button / onTapGesture — `ios-platform.nested-controls`
- **ID**: DEV-10
- **位置**: `Polaris/Features/Device/Views/DeviceTabView.swift:419`、`:466`、`:532`
- **维度**: Platform Conformance
- **影响**: `AppleCard(onTap:)` 把整张卡包成 `Button`（`AppleUI.swift:38-40`），卡内又有"断开""电量来源设置"按钮与石栏记忆格的 `onTapGesture`；SwiftUI 嵌套 Button 的命中与朗读可能互相吞并，内层动作可能不触发或同时触发外层路由（静态结构风险，需真机确认）。
- **证据**: 外层 `AppleCard(padding: 14, onTap: { ... })`（`:419`）；内层 `Button { ble.disconnect(kind) }`（`:466`）、`instrumentBatterySettingsLink` → `PolarisBatterySettingsLink` 的 `Button`（`BatteryDeviceViews.swift:90-108`）、石栏记忆 `summaryTile(...).onTapGesture { triggerHeadlightMemory(...) }`（`:529-533`）。`meterGroupCard` 结构相同（`:280-293` + `:331`）。
- **建议**: 卡片主体改普通容器，仅让可点区域（`.contentShape` + `onTapGesture`）负责路由，内层保留真正的 Button；避免 Button 套 Button。

### [P2] 选中态只靠颜色，手写分段控件无选中语义 — `ios-a11y.color-only`
- **ID**: DEV-11
- **位置**: `Polaris/Features/Device/Views/DeviceSharedViews.swift:526`、`Polaris/Features/Device/Views/DianjingDetailView.swift:200`、`Polaris/Features/Device/Views/LampDetailView.swift:677`
- **维度**: Accessibility
- **影响**: 扫描类型筛选、点睛分组、日行灯分组 / 模式 tile、水冷模式、充电预设等选中态只靠背景 / 文字色变化；读屏不播报"已选中"，色觉障碍用户也难分辨。
- **证据**: `filterChip` 只改 `.foregroundStyle(selected ? AppleProColors.onAction : Theme.label)` 与 `.background(selected ? tint : Theme.surface)`，无 `.accessibilityAddTraits(.isSelected)`（`:526-543`）；`groupSegmented`（`DianjingDetailView.swift:200-222`）是手写 HStack 分段控件，同样没有选中 trait；`LampDetailView.swift:689-694`、`:741-755` 与 `WaterCoolerDetailView.swift:260-274` 仅改颜色 / 填充。对照 `DashcamFilesView.swift:199` 已正确使用 `.accessibilityAddTraits(filter == option ? .isSelected : [])`。
- **建议**: 统一加 `.accessibilityAddTraits(.isSelected)` + `accessibilityValue`；视觉补 checkmark（点睛表盘 `:280-286` 已有）；分组选择改用原生 `Picker(.segmented)` 或给手写分段补 trait。

### [P2] `Toggle("", isOn:).labelsHidden()` 没有可访问名称 — `ios-a11y.control-label`
- **ID**: DEV-12
- **位置**: `Polaris/Features/Device/Views/DeviceTabView.swift:804`、`Polaris/Features/Device/Views/DianjingDetailView.swift:483`、`Polaris/Features/Device/Dashcam/DashcamSettingsView.swift:458`
- **维度**: Accessibility
- **影响**: VoiceOver 只读"开关，打开"，不知道是"靠近自动回连""绑定智能云盒""磁控开关""视频水印"；四个设置开关都没有名称。
- **证据**: `Toggle("", isOn: ...).labelsHidden()` 与 `Text(...)` 是兄弟节点，未用 `Toggle` 的标签形式，也没有 `.accessibilityLabel`；见 `DeviceTabView.swift:804-809`、`:857-859`、`DianjingDetailView.swift:483-488`、`DashcamSettingsView.swift:458-469`。对照 `ChargerDetailView.swift:439-446` 的 `Toggle(isOn:) { Text("充满关机") }` 写法正确。
- **建议**: 用 `Toggle(isOn:){ Text("靠近自动回连") }`（说明作为 `.accessibilityHint`），或给 `Toggle` 加 `.accessibilityLabel("靠近自动回连")`。

### [P2] 32 处功能性文字低于 11pt 下限 — `impeccable/tiny-text`
- **ID**: DEV-13
- **位置**: `Polaris/Features/Device/Views/DeviceTabView.swift:685`、`Polaris/Features/Device/Views/HeadlightDetailView.swift:768`、`Polaris/Features/Device/Dashcam/DashcamFilesView.swift:266`
- **维度**: Accessibility
- **影响**: 摘要标签、单位、fps 角标、文件名、紧急角标只有 9–10.5pt；中文小字在 9pt 下几乎不可读，也让 Dynamic Type 问题更严重。
- **证据**: 32 处 `<11pt` 声明：`DeviceTabView.swift:685`（10.5 摘要标签）、`BMSDetailView.swift:527`（10 单位）、`LampDetailView.swift:740`（10.5 模式名）、`DashcamDetailView.swift:179`（10 fps）、`DashcamFilesView.swift:266`（9 "紧急"）、`HeadlightDetailView.swift:768,772`（9 "高/低"）、`BlueBabeMeterDetailView.swift:313`（10 单位）。
- **建议**: 功能文字统一 `Theme.caption`（12pt 动态样式）或 `Font.caption2`；"高/低"至少 `caption2` 并配文字说明；单位可小一号但仍用 `relativeTo: .caption`。

### [P2] 卡片内嵌磁贴 + 12 种一次性圆角 / 间距 — `impeccable/nested-cards`
- **ID**: DEV-14
- **位置**: `Polaris/Features/Device/Views/ChargerDetailView.swift:979`、`Polaris/Features/Device/Views/BMSDetailView.swift:534`、`Polaris/Features/Device/Views/WaterCoolerDetailView.swift:367`
- **维度**: Appearance & Theming
- **影响**: `AppleCard`（surface + 0.5pt 描边 + 20 圆角）内部再放 `Theme.surfaceAlt` 圆角磁贴 → 双层卡片（`impeccable/nested-cards`）；圆角 / 间距取值分散，视觉节奏不统一。
- **证据**: `ChargerDetailView.swift:983` 的 `AppleCard(padding: 14)` 内 `metricTile` 用 `.background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 11, ...))`（`:979`）；`BMSDetailView.swift:459-492` 的 `cellChip`（`:534`）嵌在 AppleCard 里；`WaterCoolerDetailView.swift:344-368`、`ZxMeterDetailView.swift:190-235` + `:266`、`BlueBabeMeterDetailView.swift:272-297` + `:319` 同样。圆角字面量统计：`cornerRadius: 10` ×25、`12` ×20、`8` ×19、`9` ×18、`14` ×12，共 12 个不同值；sheet 水平内边距 16 与 20 混用（`BMSDetailView.swift:708` vs `ChargerDetailView.swift:1325`）。
- **建议**: 磁贴不再画独立圆角卡片，改为无背景的分隔网格或统一 `Theme.buttonRadius`（13）；圆角只用 `Theme.cardRadius`（20）/ `Theme.buttonRadius`（13）/ `BentoTokens.heroRadius`（24）；sheet 内边距统一 `Theme.page`。

### [P2] 充电控制台 10 个同权重按钮、危险操作与日常操作混排 — `impeccable/cognitive-load`
- **ID**: DEV-15
- **位置**: `Polaris/Features/Device/Views/ChargerDetailView.swift:845`
- **维度**: Platform Conformance
- **影响**: 10 个按钮平铺 2 列（开/关充电、主动均衡、故障清除、保存应用、自检、开/关输出、重启、恢复出厂），危险指令与日常操作相邻且同样式；一次要在 10 个选项里做决定（远超 ≤4），容易误触。
- **证据**: `LazyVGrid` 内连续 10 个 `controlButton(...)`（`:846-855`），统一 `.background((unlocked ? color : Theme.secondary).opacity(0.10))`（`:885-886`），仅图标颜色区分风险；权限与后果只在 `:858` 的长段说明里解释。
- **建议**: 按"日常充放电 / 校准与自检 / 维护（重启、恢复出厂）"分组或折叠；危险项独立区块 + 红色样式 + 确认（已有 `confirmationDialog`）；不常用项收进"更多"菜单。

### [P2] 充电机 / 达锂页面把协议术语与内部联调笔记直接给用户看 — `impeccable/clarify`
- **ID**: DEV-16
- **位置**: `Polaris/Features/Device/Views/ChargerDetailView.swift:908`、`:1362`、`:1713`
- **维度**: Appearance & Theming
- **影响**: 面向普通用户的主界面暴露 `func 0x51`、`寄存器`、`9 级权限`、`CRC 小端`、`7E+C1` 等协议术语，还出现"枚举值与文案对应关系未验证"的内部笔记，认知负荷高且显得未完成。
- **证据**: `:908` "「充电模式」走充电参数/协议充；……（func 51 setVoltage/setCurrent，需 5 级权限）"；`:1362` "写入走 func 22……数值超范围设备会回错误码（02/03）"；`:1411` "充电模式/充电设置的枚举值与文案对应关系未验证（官方文案含：……）"；`:1713` CRC / 帧头说明；`:1804` "协议表 packetConfig 为 7EC1"；`:858` "9 级 / 5 级 / 3 级"。
- **建议**: 主界面只保留用户语言（"需要管理员权限""写入后会自动读回"）；协议细节与未验证笔记移到"诊断"或开发者开关；未验证文案不要直接展示。

### [P2] 详情页标题层级不一致：导航标题下再放 24pt 设备名 — `ios-theming.hierarchy`
- **ID**: DEV-17
- **位置**: `Polaris/Features/Device/Views/ChargerDetailView.swift:184`、`Polaris/Features/Device/Views/BlueBabeMeterDetailView.swift:110`、`Polaris/Features/Device/Views/WaterCoolerDetailView.swift:95`
- **维度**: Appearance & Theming
- **影响**: 导航栏 inline 标题（"充电机 / 蓝宝计量 / 水冷"）下又出现 24pt 设备名 + 状态胶囊，重复占位；BMS 已按用户指令删掉同一行，详情页族层级不统一。
- **证据**: `BMSDetailView.swift:47-48` 注释 "蓝牙标题栏（设备名+已连接胶囊）已去掉（2026-12-04 用户指令）"；而 `ChargerDetailView.swift:184-204`、`BlueBabeMeterDetailView.swift:110-123`、`WaterCoolerDetailView.swift:95-113`、`DashcamDetailView.swift:123-141` 仍保留 `headerRow`；`DianjingDetailView.swift:93-161` 又有自己的 `topBar`。
- **建议**: 统一一种模式：导航标题用设备类型名，页面不再重复大号设备名（或标题用设备名、导航栏只留返回）；连接状态只出现一处。

### [P2] 不可恢复操作无二次确认 — `ios-platform.confirmation`
- **ID**: DEV-18
- **位置**: `Polaris/Features/Device/Views/BlueBabeMeterDetailView.swift:450`、`:463`、`Polaris/Features/Device/Views/DianjingDetailView.swift:418`
- **维度**: Platform Conformance
- **影响**: "清除充电 / 放电能量记录"（副标题自己都写着"不可恢复，谨慎操作"）和"设备重启"点一下立即执行；点睛"清零单次里程"同样无确认，与同区 Dashcam / 充电机的确认模式不一致，误触不可恢复。
- **证据**: `settingButton("清除充电能量记录", subtitle: "不可恢复，谨慎操作") { Task { toast = await store.clearEnergyRecord(charge: true) } }`（`:450-452`）；`:463-466` 设备重启直接调用；`DianjingDetailView.swift:418-431` "清零单次里程" 直接 `clearSingleTrip()`。
- **建议**: 不可恢复操作加 `confirmationDialog`（参考 `DashcamSettingsView.swift:361-384`、`ChargerDetailView.swift:146-158`）；"设备重启"先说明会断连。

### [P2] 设备文件缩略图在 body 内同步读盘并写 `@Published` — `ios-perf.view-body-side-effects`
- **ID**: DEV-19
- **位置**: `Polaris/Features/Device/Dashcam/DashcamFilesView.swift:248`、`Polaris/Features/Device/Dashcam/DashcamTSParser.swift:169`
- **维度**: Performance
- **影响**: 网格 body 里调用 `thumbs.thumbnail(for:)` 会对每个新文件同步 `UIImage(contentsOfFile:)` 解码，并在 body 求值期间修改 `@Published` 的 `thumbs` / `loadingKeys` → 滚动掉帧、SwiftUI "Publishing changes from within view updates" 警告。
- **证据**: `if let image = thumbs.thumbnail(for: item)`（`DashcamFilesView.swift:248`）；`@MainActor` 的 `DashcamThumbnailStore.thumbnail(for:)` 内 `UIImage(contentsOfFile: file.path)` → `thumbs[item.name] = image`（`DashcamTSParser.swift:173-175`），`requestGenerate` 里 `loadingKeys.insert(item.name)`（`:185`）。
- **建议**: body 只读 `thumbs[item.name]`；加载与缓存写入放到 `.task(id: item.name)` 或 store 的异步方法（后台解码，主线程只发布结果）。

### [P2] 记录仪失败反馈与筛选空态缺失 — `ios-platform.state`
- **ID**: DEV-20
- **位置**: `Polaris/Features/Device/Dashcam/DashcamStore.swift:440`、`:470`、`Polaris/Features/Device/Dashcam/DashcamFilesView.swift:144`
- **维度**: Platform Conformance
- **影响**: 录像开始 / 停止失败、一键拍照失败只写进通信日志，主界面没有任何反馈；设备文件按"视频 / 照片 / 紧急"筛选无结果时是空白网格，没有空态说明。
- **证据**: `capture()` 失败只 `appendLog("拍照失败")`（`:440`）；`toggleRecord()` 失败只 `appendLog("录像…失败")`（`:470-472`）；`DashcamDetailView` 没有展示这类结果。`DashcamFilesView.swift:151-155` 只在 `files.items.isEmpty` 时显示 `emptyState`；`filteredItems` 为空但 `files.items` 非空时 `fileGrid` 渲染空 `LazyVGrid`（`:144-146`、`:207-217`）。
- **建议**: 把 `capture` / `toggleRecord` 结果提升为 `@Published` 消息并在屏幕显示 toast / 错误条；筛选为空时显示"没有『紧急』文件" + 清除筛选按钮。

### [P2] 无效 SF Symbol：`dot.radioworld.left.and.right` — `impeccable/icon-integrity`
- **ID**: DEV-21
- **位置**: `Polaris/Features/Device/Views/BlueBabeMeterDetailView.swift:162`
- **维度**: Appearance & Theming
- **影响**: 已连接时状态条图标名拼错，`Image(systemName:)` 渲染为空，状态条左侧缺图标（"已连接"文字仍在，非阻断）。
- **证据**: `if connected { return "dot.radioworld.left.and.right" }`（`:162`）；与本机 iOS 17.2 `CoreGlyphs.bundle/name_availability.plist` 对照不存在，正确名为 `dot.radiowaves.left.and.right`（`DeviceSharedViews.swift:667` 已在用）。同库核对另有 7 个名称缺失：`bolt.badge.fill`（`DashcamDetailView.swift:274`）、`link.slash`（`LampDetailView.swift:107`）、`photo.badge.exclamationmark`（`DashcamFilesView.swift:334`）、`antenna.rtl.fill` / `antenna.rtl.slash`（`DeviceSharedViews.swift:94`）、`bluetooth.slash`（`DeviceSharedViews.swift:864`）、`odometer`（`DianjingDetailView.swift:423`）；CI 用较新 Xcode（macos-15，未固定 SDK），它们是否已在 iOS 18 增补 **未验证**。
- **建议**: 拼写改为 `dot.radiowaves.left.and.right`；把 `Image(systemName:)` 字面量集中到 `PolarisDeviceIconCatalog`，并在 CI 用 `UIImage(systemName:)` 单测校验 7 个待复核名称。

### [P2] 装饰性渐变 / 彩色光晕 + 21 个视图内 raw hex — `impeccable/dark-glow`
- **ID**: DEV-22
- **位置**: `Polaris/Features/Device/Views/DeviceSharedViews.swift:644`、`Polaris/Features/Device/Views/LampDetailView.swift:456`、`Polaris/Features/Device/Views/WaterCoolerDetailView.swift:265`
- **维度**: Appearance & Theming
- **影响**: 连接按钮用同色相渐变填充、色板 / 水冷激活态用零偏移彩色光晕（`impeccable/dark-glow`）；15 行 21 个视图内 raw hex（`0x0EA5E9` ×7 等）绕过 token，浅色下对比也不达标。
- **证据**: `LinearGradient(colors: [accent, accent.opacity(0.75)], ...)`（`DeviceSharedViews.swift:644-649`）；`.shadow(color: currentColor.opacity(0.5), radius: 8)`（`LampDetailView.swift:456`）、`.shadow(color: preset.color.opacity(selected ? 0.55 : 0.25), radius: 9)`（`:494`）、`.shadow(color: dotColor.opacity(0.4), radius: 4)`（`:299`）；`WaterCoolerDetailView.swift:265` 激活橙光。raw hex：`BMSDetailView.swift:368-369`（`0x0EA5E9`）、`:378-382`（`0xF59E0B`）、`:411`（`0xF5A623`）、`ZxMeterDetailView.swift:154`（`0x86EFAC/0x0F9D77`）、`BlueBabeMeterDetailView.swift:238`（`0xFDBA74/0xF2730C`）、`HeadlightDetailView.swift:48-49`（舞台渐变）。
- **建议**: 删除彩色 glow，选中态用描边 / checkmark（点睛已有）；按钮用纯色 `Theme.brand`；状态 / 进度色改用 `AppleProColors.charge / warning / danger / action`。Headlight 舞台与 Lamp 色板属插画 / 颜色数据，不在此项（见误报排除）。

### [P2] "绑定智能云盒"是未实现功能的可用开关 — `ios-platform.state`
- **ID**: DEV-23
- **位置**: `Polaris/Features/Device/Views/DeviceTabView.swift:843`
- **维度**: Platform Conformance
- **影响**: "绑定 POLARIS 智能云盒"开关可以打开并持久化，但打开后只有禁用输入框 + "设备号录入即将开放"；副标题却宣称"已连接的设备将支持 4G 远程数据监测以及调试" → 假可用开关（`AGENTS.md` 要求未实现功能清晰不可用）。
- **证据**: `Toggle("", isOn: $polarisCloudBoxEnabled)`（`:857`）；`TextField(...).disabled(true)`（`:867-878`）；`Text("设备号录入即将开放")`（`:879`）；副标题 `:851`。
- **建议**: 整卡 `.disabled(true)` 并标"即将开放"（去掉开关），或保留开关但明确"即将开放"且不持久化；不要用可开开关表示未上线能力。

### [P2] 设备卡 VoiceOver 语义不一致 — `ios-a11y.reading-order`
- **ID**: DEV-24
- **位置**: `Polaris/Features/Device/Views/DeviceTabView.swift:335`、`:670`、`:443`
- **维度**: Accessibility
- **影响**: 计量模块卡的 `.accessibilityLabel("计量模块")` 覆盖了卡内"已连接 / 上次连接 / 电量 / 电压"等文本，VoiceOver 只剩名称；其他设备卡未合并朗读，读出 6–10 个碎片（标题、状态、副标题、4 个磁贴的值 / 单位 / 标签），两种卡体验不一致。
- **证据**: `meterGroupCard` 末尾 `.accessibilityLabel("计量模块")`（`:335`）；`summaryTile` 无 `.accessibilityElement(children: .combine)`（`:670-691`）；对照 `PolarisDeviceSummaryTile` 有 combine（`BatteryDeviceViews.swift:75`）；`ControllerDeviceViews.swift:60-61` 用 `.accessibilityElement(children: .contain)` + label。
- **建议**: 设备卡用 `.accessibilityElement(children: .combine)` 并给 label "计量模块，已连接，电量 80%…"；磁贴用 combine + `accessibilityLabel("电量 80%")`；不要把 label 写在会遮住状态的位置。

### [P2] 已连接但未收到首帧时显示 0 值而非"等待数据" — `ios-platform.state`
- **ID**: DEV-25
- **位置**: `Polaris/Features/Device/Views/BatteryPanelData.swift:37`、`:100`、`Polaris/Features/Device/Views/BMSDetailView.swift:22`
- **维度**: Platform Conformance
- **影响**: 非黄金锂电的 BMS / 计量模块连接成功但还没收到首帧（或设备静默不回帧）时，`hasLiveData` 默认 true，`dataReady` 也为 true → 页面显示 `0%`、`0.00 V` 等真实 0 值而不是"等待数据"，用户会以为电池是 0%。
- **证据**: `var hasLiveData = true`、`var flowLabel = "--"`（`BatteryPanelData.swift:37-39`）；`guard let rt = ... else { return }`（`:100`）不改 `hasLiveData`；只有黄金锂电分支 `BatteryPanelData.swift:92-98` 会设 `hasLiveData = false`。`BMSDetailView.swift:22` `dataReady = connected && panel.hasLiveData`；`:388-392` `guard dataReady else { return "--" }`。
- **建议**: 对 zx / 蓝宝 / 达锂 / 普通 BMS 也在 snapshot / realtime / table1 为 nil 时置 `hasLiveData = false`，统一显示"等待数据…"占位（`flowLabel` 用"等待有效数据"）；`value()` 的"已连接就显示 0"约定需要能区分"真 0"与"未读到"。

### [P3] 权限说明用 🔒 emoji 指代图标 — `impeccable/emoji-as-icon`
- **ID**: DEV-26
- **位置**: `Polaris/Features/Device/Views/ChargerDetailView.swift:858`
- **维度**: Appearance & Theming
- **影响**: 权限说明用 🔒 emoji 指代按钮上的 `lock.fill` 图标，与系统 SF Symbols 的图标语言不一致。
- **证据**: `Text("按钮上的 🔒 表示当前权限不足（…）")`（`:858`）。
- **建议**: 改为"带锁形图标的按钮表示当前权限不足…"；文案里不用 emoji 代替图标。

### [P3] sheet 边距 20 / 16 混用，"权限卡"文案对不上 — `impeccable/monotonous-spacing`
- **ID**: DEV-27
- **位置**: `Polaris/Features/Device/Views/ChargerDetailView.swift:1325`、`:1664`、`:858`
- **维度**: Appearance & Theming
- **影响**: 充电机 4 个 sheet 与 Headlight / Lamp 诊断用 20pt 水平内边距，BMS / 蓝宝 / 水冷等用 16pt → 跨页左右边距跳动；`:858` 文案称"点「权限」卡"，实际"权限 1 级"是卡片标题行里的胶囊按钮（`:835`）。
- **证据**: `.padding(.horizontal, 20)`（`:1325`、`:1664`、`:1812`、`:1592`、`HeadlightDetailView.swift:666`、`LampDetailView.swift:874`）vs `.padding(.horizontal, 16)`（`BMSDetailView.swift:708`、`BlueBabeMeterDetailView.swift:469`、`WaterCoolerDetailView.swift:474`）。
- **建议**: 统一 `Theme.page`；"权限卡"改为"权限按钮"。

### [P3] 达锂 token 编辑器仍是开发者说明 — `impeccable/clarify`
- **ID**: DEV-28
- **位置**: `Polaris/Features/Device/Views/DLMeterDetailView.swift:73`
- **维度**: Appearance & Theming
- **影响**: "把抓包工具里请求头的 token 粘贴到这里"是开发者说明，普通用户看不懂也拿不到 token；该编辑器还出现在 BMS 设置里（`BMSDetailView.swift:624-626`）。
- **证据**: `Text("达锂登录 token")`（`:73`）；`Text("把抓包工具里请求头的 token 粘贴到这里。换连接密钥时会带上，只保存在本机。")`（`:76`）。
- **建议**: 放到诊断 / 开发者入口，或改写为"登录凭证（由售后 / 抓包工具提供）"并说明获取路径；默认不展示。

### [P3] 匹配码保存无校验反馈 — `impeccable/harden`
- **ID**: DEV-29
- **位置**: `Polaris/Features/Device/Views/BlueBabeMeterDetailView.swift:534`
- **维度**: Platform Conformance
- **影响**: "匹配码"保存时若非 6 位数字直接 `return`，无任何提示，用户不知道为何没生效。
- **证据**: `guard digits.count == 6 else { return }`（`:536`），无错误文案；保存按钮未在非法输入时 disabled（`:533-540`）。
- **建议**: 非法输入时显示内联错误（"请输入 6 位数字"）并禁用保存；参考 `ChargerDetailView` 的 `fullglowVoltageError` 模式（`:319-323`）。

## 系统性模式

1. **Apple Pro 只迁了颜色层，排版 / 控件层没有迁**：18 个视图文件 446 处 `.system(size:)`、0 处 `relativeTo`；圆角 12 种、按钮固定高度 30–42pt、sheet 边距 16/20 混用；`BentoTokens.controlHeight = 48`、`Theme.buttonRadius = 13`、`Theme.cardRadius = 20` 几乎未在旧版手写视图里使用。修复杠杆是共享 `Font` / 控件高度 / 圆角 token，而不是逐屏改数字。
2. **颜色 token 的 AA 版本已存在但设备区不用**：`AppleProColors.charge / warning / danger / action`、`onAction`、`readableInk(on:scheme:)` 都已过对比度（浅色 4.68–5.97:1，深色 6.7–10.2:1），但设备区仍大量用 `Theme.green / orange / red / teal` 当文字色、用 `.white` 当深色按钮字、用 `Theme.label.opacity` 当 toast 底。这是 P1 对比度问题集中的根因。
3. **图标按钮 / 自定义控件的无障碍没有统一出口**：`AppleProHeaderButton`（44×44 + label）已存在，但 toolbar 内联 `Button { Image(...) }` 多处没跟上（BMS / 充电机 / 蓝宝 / zx / 记录仪）；`Toggle("",...).labelsHidden()` 在 3 个页面重复出现；色轮、手写分段没有 trait / value。共享组件层缺 `IconToolbarButton`、`LabeledSwitch`、`AccessibleSegmented`。
4. **`AppleCard(onTap:)` 的全卡按钮化与内嵌控件冲突**：设备卡、计量卡、控制器卡都是外层 Button + 内层 Button / onTapGesture / Menu；同时视觉上又用 `Theme.surfaceAlt` 圆角磁贴做卡片内卡片。需要统一"卡片主体不可点、只让明确控件可点"的规则。
5. **数据密集页的性能热点集中在记录仪与灯效**：mp4 逐字节主线程下载、缩略图在 body 内读盘写状态、日行灯预览格 4 类 `repeatForever` 常驻动画。其余 `LazyVGrid` / `LazyVStack` / 1s `TimelineView` 用于实时读数，属合理。
6. **状态覆盖"能显示"但缺失败 / 等待语义**：录像 / 拍照失败只进日志、筛选空无空态、BMS 未收到首帧显示 0、云盒开关可开但功能未上线、匹配码非法无提示、破坏性操作无确认。与同区 Dashcam / 充电机已做好的确认模式不一致。

## 复核后排除的误报

- **32pt 图标 + 44pt 热区**：`AppleProHeaderButton` / `AppleProHeaderControl` 为 44×44（`AppleProPageLayout.swift:26-50`），不算小触点。
- **仪表读数的 `.minimumScaleFactor`**：SOC 46pt、电压 40pt 这类大数字本身是数据读数，缩小字号可接受；问题在于它们用固定字号（DEV-01），不是 `minimumScaleFactor` 本身。
- **Headlight 舞台渐变与 Lamp 色板 hex**：`HeadlightDetailView.swift:48-49` 的舞台是 3D 示意图表面、`LampDetailView.swift:63-73` 的 HSV 预设是颜色数据，不是语义 token 违规（已在 DEV-22 排除）。
- **Headlight 灯珠的黄色光晕**（`:762`）：是示意图里的灯珠发光，属物理示意；不按 `dark-glow` 处理。
- **`LampModePreviewChip` 的灯效动画**：预览"呼吸 / 频闪 / 流光"是功能本身（用户要看模式效果），只按 Reduce Motion（DEV-05）处理，不按"装饰动效"处理。
- **`ChargerDetailView` 的 `flowGraphic`**：3 个 bolt / fanblades 是静态能量流示意（`:732-762`），没有循环动画，不构成问题。
- **1s `TimelineView`**：`DeviceTabView.swift:152`、`:383`、`:738`、`BatteryDeviceViews.swift:87` 的周期刷新用于实时电量，合理。
- **11pt 等宽日志**：诊断 / 通信日志（如 `BMSDetailView.swift:690`、`ChargerDetailView.swift:1654`）是机器数据文本，11pt 等宽可接受。
- **`RangeLearningSummaryRow`**（`Polaris/Core/Range/RangeLearningCard.swift:667`）：设备设置里引用的共享组件，超出本区域文件范围，只做存在性核对。

## 做得好的地方

- `AppleProDeviceDetailStack` + `AppleProDeviceSection`（`AppleProDeviceDetailLayout.swift`）统一了 16pt 节距、16pt 页边距与 `accessibilityAddTraits(.isHeader)`，所有详情页的骨架一致。
- 设备主页的标题栏操作统一走 `AppleProHeaderButton`（44×44 + `.accessibilityLabel`），是全仓库图标按钮的正确示范。
- 扫描 sheet（`DeviceSharedViews.swift:201-397`）的状态机完整：扫描中 / 已暂停 / 数量、错误条、记忆提示、未知设备说明、自动连接只触发一次、连接中 spinner 且其余行禁用。
- 破坏性动作的确认做得扎实：充电机恢复出厂 / 重启 / 强制输出（`:126-158`、`:146-158`）、记录仪格式化 / 恢复出厂（`DashcamSettingsView.swift:361-384`）、删除文件（`DashcamFilesView.swift:172-186`）、清空蓝牙缓存（`DeviceSheets.swift:94-103`）。
- `LampDetailView.lampSkeleton`（`:189-205`）给了就绪前的骨架态；空态文案具体（`BMSDetailView.swift:494-498` "该计量模块不上报逐串电压，仅提供最高 / 最低 / 压差"）。
- 选中态有非颜色冗余：点睛表盘用 checkmark + "使用中" 徽标（`DianjingDetailView.swift:268-287`）；`DashcamFilesView.swift:199` 的筛选 chip 已加 `.isSelected` trait。
- 3D 模型不可用时降级为 2D 光束示意图并配文字说明（`HeadlightDetailView.swift:161-180`）。
- 原生组件使用到位：`Picker(.segmented)`（`BMSDetailView.swift:607-614`、`DianjingDetailView.swift:464-472`）、`Stepper`（`DianjingDetailView.swift:145-150`）、`List` 选项（`DashcamSettingsView.swift:557-584`）、`VideoPlayer`（`DashcamFilesView.swift:475`）、`UIActivityViewController`（`WaterCoolerDetailView.swift:507-515`）、`AVSampleBufferDisplayLayer`（`DashcamLiveView.swift`）。
- 长内容用 `LazyVGrid` / `LazyVStack`（`ChargerDetailView.swift:1234-1238`、`DashcamFilesView.swift:209`），历史记录只显示最近 30 条并说明（`ChargerDetailView.swift:1235-1244`）。
- `PolarisDeviceBadge` / `PolarisDeviceCardIcon` 做 `.accessibilityHidden(true)`（装饰图标），`PolarisDeviceSummaryTile` 做 `.accessibilityElement(children: .combine)`（`BatteryDeviceViews.swift:75`）。
- 大多数颜色已走 `AppleProColors` / `Theme` 自适应 token；`PolarisDeviceBadge` 按 `colorScheme` 调整透明度（`DeviceIconViews.swift:48-50`）。

## 建议的维度评分
| 维度 | 建议分（0–4） | 依据 |
|---|---|---|
| Accessibility | 1 | Dynamic Type 446 处固定字号、浅 / 深色对比度失败、11 个无标签图标控件、Reduce Motion 0 接入、17 个 30–42pt 按钮、色轮不可读屏 |
| Performance | 2 | mp4 主线程逐字节写盘（P1）、缩略图 body 内同步读盘写状态、日行灯 4 类 `repeatForever`；其余 Lazy / 1s 实时刷新合理 |
| Appearance & Theming | 2 | token 体系已接入但 system 状态色 / `.white` / raw hex / 嵌套磁贴 / 12 种圆角 / 渐变光晕仍普遍；深色 toast 失效 |
| Platform Conformance | 2 | 原生导航、Sheet、Picker、Stepper 基本到位；手写分段、嵌套 Button、点睛连接状态 bug、缺确认 / 反馈 |
| Adaptivity | 2 | 固定字号使 Dynamic Type 失效、47 处 `lineLimit(1)` 截断风险；横屏 / iPhone SE 未运行验证 |

合计 9 / 20（Poor 区间）。优先顺序：DEV-01（字体）、DEV-02/03（对比度）、DEV-04（标签）、DEV-05（Reduce Motion）、DEV-06（触点）→ 再做 DEV-08（点睛连接判断）、DEV-09（mp4 下载）与 P2 系统项。
