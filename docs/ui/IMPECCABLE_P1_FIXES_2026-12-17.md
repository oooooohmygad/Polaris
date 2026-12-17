# Impeccable P1 修复记录（2026-12-17）

> 跟进 [`IMPECCABLE_AUDIT_2026-12-17.md`](IMPECCABLE_AUDIT_2026-12-17.md) 的 30 条 P1。
> 分支 `fix/impeccable-p1`（基于 `chore/impeccable-ui-rules` / PR #92）；审计基线 `626fc7b`。
> 方法：源码修复 + SwiftUI 静态检查器 + `swiftc -parse` + 临时补丁后的模拟器构建验证（无模拟器截图）。

---

## 0. 结论

- **30 / 30 条 P1 已修复**（4 个区域：Vehicle 6、Device 9、Instrument 8、Shell 7）。
- 静态检查器：**1,337 → 320 条**（−1,017）；**P1 954 → 0**；`baseline.json` 已按「只许下降」下调并复核。
  剩余 320 条全部是 P2/P3：`raw-color-literal` 98、`line-limit-one` 109（advisory）、`tiny-text` 84、
  `colored-glow-shadow` 12、`repeat-forever` 12、`on-tap-gesture` 4（advisory）、`emoji-as-icon` 1（advisory）。
  检查器默认排除 `project.yml` 排除的 5 个 pinned upstream 文件（`CPVideoTranscoder`、`Features/Mirror` 的
  3 个旧 Mirror 文件、`HuangjinProtocol`）——它们被 base-drift 校验锁定、不属于已发布 UI；生效的
  `Customizations/Projection` 副本仍被扫描（扫描 261 个文件）。
- 没有新增违规（checker exit 0）；没有 waiver；没有修改规则手册与审计结论（审计报告保留为历史快照）。
- 不改变信息架构、路由、文案含义、业务逻辑；不触碰授权仪表主题美术 / renderer。

---

## 1. 全局修复（跨区域，杠杆最高）

### 1.1 Dynamic Type — VEH-01 / DEV-01 / INS-01 / SHL-01

- 新增 [`Polaris/Core/Design/DynamicType.swift`](../../Polaris/Core/Design/DynamicType.swift)：
  `ScaledSystemFont`（`@ScaledMetric(relativeTo:)`）+ `View.scaledFont(size, weight:design:relativeTo:)`。
  默认字号（Large）与旧固定值一致，随系统字号缩放；`Image(systemName:)` 图标字号保持原样。
- 将 **52 个文件、894 处文本** `.font(.system(size: N, …))` 改写为 `.scaledFont(N, …)`（保留 weight / design）。
- 处理 `Text + Text` 连排不能接 View 修饰符的例外：`MessageInboxView` 用 `@ScaledMetric` 字号 +
  `.font(.system(size: systemBodySize, …))`；`MessageInboxView` 的 AttributedString 14pt 同样改为 `@ScaledMetric`。
- `PolarisWidget` 目标加入 `DynamicType.swift`（`project.yml`），Widget 也跟随 Dynamic Type。
- 顺带把 `RideHomeView`、`MapAppearance`、`UpdateNotesView`、`PolarisWidget`、`LoginView`（UIKit
  `UIFontMetrics` + `adjustsFontForContentSizeCategory`）等表达式字号 / UIKit 字号补上缩放。
- 静态检查器：`.scaledFont` 视为 Dynamic Type-aware（不计 `fixed-font-size`）；`<11pt` 仍计 `tiny-text`。
  新增 2 个测试（`.scaledFont` / `project.yml` 排除文件）；共 **61** 个测试。
- 仍有 `tiny-text` 84 条（部分被顺带提升到 11pt）与 118 条 `lineLimit(1)`（advisory）留作 P2/P3。

### 1.2 Reduce Motion — VEH-02 / DEV-05 / INS-05 / SHL-02

- `Polaris/Core/Design/Motion.swift` 新增：
  `Motion.gated(_:)`（`UIAccessibility.isReduceMotionEnabled` 时返回 nil，状态立即切换）、
  `Motion.gatedTransition(_:)`（→ `.identity`）、`Motion.gatedContentTransition(_:)`（→ `.identity`）；
  `StaggerIn` 同时读 `@Environment(\.accessibilityReduceMotion)`，开启时不位移、不做动画。
- 34 个文件、93 个动画站点（`withAnimation` 46、`.animation` 29、`.transition` 15、`.contentTransition` 3）
  统一走门控；`repeatForever` 的脉冲 / 扫光 / 呼吸在 Reduce Motion 时不再循环。
- `Vehicle3DSheet` 的 `autoSpin` 读取 Reduce Motion；`BentoMainTabBar` / `StartupAnimation` 原实现保留。
- 静态检查器：接受 `Motion.gated*` 作为门控；忽略 `.animation(nil, value:)` 这种关闭动画的写法。
- 静态 `animation-without-reduce-motion`：36 → 0。

### 1.3 对比度 — VEH-04/05、DEV-02/03、INS-02/07、SHL-06/07

- 浅色状态文字：`Theme.green/orange/red/teal` → `AppleProColors.charge/warning/danger/action`
  （浅色 5.57–5.85:1，深色 8.17–10.55:1）；`Theme.brand` 上的白字 → `AppleProColors.onAction`
  （深色 9.79:1）或 `readableInk(on:scheme:)`。
- toast 统一 `ToastView`（黑底白字），不再用 `Theme.label.opacity(0.85)` 当底。
- `HeroStage`：scrim 覆盖顶栏 + 电量块 + 状态行（`@ScaledMetric` 随字号延伸，最亮照片上白字 ≥4.5:1）；
  浅色照片 / 视频主题改用 `onDarkStatus` 与 `chargeOnDark` / `warningDark` / `dangerDark` 等深色 token。
- `BMSOverlayCard` / `BMSOverlayConfig`：叠画背景透明度范围 0.15–0.95 → **0.80–0.95**，默认 0.55 → 0.80；
  辅助白字 0.42/0.5 → 0.82 / 0.92（0.80 下限时最差 4.99:1）。
- `PowerButton` 深色文字改 `onAction`；`SoftBanner` 默认 tone 改 `warning`；`ChargingBar` 闪电改
  `AppleProColors.charge` 并去掉彩色 glow。
- 静态 `raw-color-literal` 130 → 106、`colored-glow-shadow` 17 → 14（顺带清掉的旧色 / 发光）。

### 1.4 无障碍标签与状态 — VEH-03、DEV-04/07、INS-03/04、SHL-03/04

- 24 个 checker 可见的纯图标按钮 + 审计中额外的图标控件（Dashcam 录像按钮、`ellipsis` Menu、
  replay 速度按钮、widget 锁按钮等）补 `.accessibilityLabel` / `.accessibilityValue`。
- 电池块不再用「电池详情」覆盖读数：`.accessibilityLabel("电池详情")` + `.accessibilityValue("24%，续航 …")`；
  签到卡、电源按钮、消息未读、车辆设置 `Toggle("")` 等补齐名称 / 值 / 状态。
- `LampDetailView` 色板改真 `Button`（名称、hex 值、`.isSelected`），色轮可调（label / value / adjustable
  action + 提高 / 降低饱和度）。
- `RideReplayView` 时间轴与速度曲线：`.accessibilityElement(children: .ignore)` + label / value +
  `.accessibilityAdjustableAction`（±5%），44pt 命中区。
- 选中态补 `.accessibilityAddTraits(.isSelected)`（主题画廊、chipRow、路线行、预设等）。

### 1.5 44×44 pt 触控目标 — VEH-06、DEV-06、INS-08、SHL-05

- 通过 `frame(minHeight: 44)` / `frame(minWidth:minHeight:)` / `contentShape(Rectangle())` / padding
  扩大热区（尽量保持视觉尺寸）：HeroStage 顶栏、Vehicle3DSheet、SigninPanel、TireSheet、OfficialThemeSheet、
  ChargerDetailView 控制台、WaterCooler / Lamp / Headlight / Dianjing / Dashcam 控件、NativeThemeGallery
  上一/下一/应用、RangeLearningCard 预设、LoginView 验证码 / 链接 / 输入框、RideHome 月份箭头 / 返回、
  RideReplay 返回 / 全屏 / 地图按钮 / 3D-2D / 速度、TrackMapView、Widget 按钮等。

### 1.6 正确性 / 性能

- **INS-06**：`NativeThumbnailCache` 的 scale 白名单加入 `25.0`（与 `NativeThemeStore.scaleOptions` 同步），
  选「速度表满刻度 25」不再让全部主题缩略图显示「原生预览生成失败」。
- **DEV-08**：`DianjingDetailView.connected` 改为 `ble.isConnected(.dianjingMeter)`（不再用全局 `isConnected`）。
- **DEV-09**：`DashcamDownloadPlayer` 改为 `URLSessionDownloadDelegate` 下载任务，字节写盘离开 MainActor；
  进度 1% 节流后回主线程更新；同样的临时路径与错误文案，取消时清理。

---

## 2. 逐条 P1 状态

| ID | 原 P1 | 状态 | 主要改动 |
|---|---|---|---|
| VEH-01 | Dynamic Type | ✅ | 全局 `.scaledFont` |
| VEH-02 | Reduce Motion | ✅ | 全局 `Motion.gated` + autoSpin |
| VEH-03 | 无障碍名称 / 读数 | ✅ | 电池 value、Toggle、签到卡、电源状态、未读 |
| VEH-04 | 对比度 | ✅ | 状态色 token、onAction、toast |
| VEH-05 | HeroStage 照片白字 | ✅ | scrim 覆盖文字区 |
| VEH-06 | 44pt 触控 | ✅ | 顶栏 / 弹层 / 文字链热区 |
| DEV-01 | Dynamic Type | ✅ | 全局 `.scaledFont` |
| DEV-02 | 浅色状态色 | ✅ | charge/warning/danger |
| DEV-03 | 深色白字 / toast | ✅ | ToastView、onAction |
| DEV-04 | 图标控件标签 | ✅ | 11 + 录像 / Menu |
| DEV-05 | Reduce Motion | ✅ | 全局 `Motion.gated` |
| DEV-06 | 44pt 触控 | ✅ | 控制台 / 预设 / chip / Menu |
| DEV-07 | 色轮 / 色板 VoiceOver | ✅ | Button + adjustable |
| DEV-08 | 点睛全局 isConnected | ✅ | 类型化连接判断 |
| DEV-09 | mp4 主线程写盘 | ✅ | URLSessionDownloadDelegate |
| INS-01 | Dynamic Type | ✅ | 全局 `.scaledFont` |
| INS-02 | 浅色状态色 | ✅ | charge/warning/danger |
| INS-03 | 标签 | ✅ | 缩略图 / TextField / Toggle |
| INS-04 | 选中态 | ✅ | isSelected |
| INS-05 | Reduce Motion | ✅ | 全局 `Motion.gated` |
| INS-06 | 25 档缩略图失败 | ✅ | 白名单加 25 |
| INS-07 | 叠画低透明度白字 | ✅ | 透明度下限 0.80、辅助白字 0.82 |
| INS-08 | 44pt 触控 | ✅ | 画廊 / 预设 / 分段 / 扫码 |
| SHL-01 | Dynamic Type | ✅ | 全局 `.scaledFont` |
| SHL-02 | Reduce Motion | ✅ | 全局 `Motion.gated` |
| SHL-03 | 回放时间轴 / 速度曲线 | ✅ | adjustable action |
| SHL-04 | 图标按钮标签 | ✅ | 补 label / value |
| SHL-05 | 44pt 触控 | ✅ | 登录 / 回放 / 月份 / 地图 / widget |
| SHL-06 | 深色白字压 brand | ✅ | onAction |
| SHL-07 | 浅色状态色 | ✅ | charge/warning/danger |

---

## 3. 验证

| 检查 | 结果 |
|---|---|
| `python3 tools/ui_audit/impeccable_ui_check.py --baseline tools/ui_audit/baseline.json` | **exit 0**，`newCount 0`，P1 0，320 条剩余（原 1,337）；baseline 已下调（1,337 → 320） |
| `python3 -m unittest discover -s tools/ui_audit/tests` | **61 tests OK** |
| `xcrun swiftc -parse` 每个改动文件（53 个） | 全部通过 |
| `xcodebuild`（legacy host regression，`generic/platform=iOS Simulator`，Debug） | 在临时补丁 3 个**基线已存在**的 Swift 5.9 主线程隔离错误后：**BUILD SUCCEEDED**（补丁仅本地验证，未提交） |
| `PolarisIntegration/run_portable_contracts.sh` | exit 0（子代理验证） |
| `git diff --check` | 通过（CRLF 文件的行尾保持原样） |

> 构建说明：本机 Xcode 15.2 在 base `626fc7b` 就报 3 处 Swift 5.9 严格并发错误
> （`DeviceBLEManager.swift:395/1350` captured var、`MainTabView.swift:132` `DashboardEntryView()`、
> `ReplayVehiclePickerSheet.swift:125/138/155` 主线程隔离）。它们不在本 PR 范围；为了完成编译验证，
> 仅在本地临时修复这些错误后构建，构建成功后已还原。没有在模拟器里运行或截图。

---

## 4. 残余与未验证

- **P2/P3 未修**（320 条，详见审计报告）：`line-limit-one` 109（advisory）、`raw-color-literal` 98、
  `tiny-text` 84、`colored-glow-shadow` 12、`repeat-forever` 12、`on-tap-gesture` 4、`emoji-as-icon` 1；
  以及手审的 P2（嵌套卡片、未挂载视图、状态 / 文案、适配等）。
- **legacy Mirror 副本**（`Polaris/Features/Mirror/MirrorView*.swift`、`BMSOverlayCard.swift`）被
  `project.yml` 排除，且被 `CustomizationOverlay.json` 的 `reviewed_base_blob` 锁定：改动它们会让
  full-runtime CI 的 base-drift 校验失败。本轮先误改后已**还原**；检查器已把它们与另外 2 个被排除文件
  加入默认排除（扫描 261 个文件）。全运行时使用 `Customizations/Projection` 的生效副本。
- **残余视觉风险**（需真机 / 截图确认）：HeroStage 的胎压条在 scrim 之下，最亮照片上仍可能对比不足；
  `ChargingBar` 的 `charge` 深色 token 在浅色照片 scrim 上可能偏暗。这两处未在本次 P1 中单独修。
- **未做模拟器截图 / VoiceOver 实测 / 大字号实机验收**：本轮仍为源码级修复 + 编译验证；
  AGENTS.md 的 Reference UI acceptance（default + dark + large Dynamic Type 截图）仍需在完整运行时补做。
- 审计报告（[`IMPECCABLE_AUDIT_2026-12-17.md`](IMPECCABLE_AUDIT_2026-12-17.md)）与四份区域审计保持
  修复前状态（历史快照）；当前状态以本文件与 `tools/ui_audit/baseline.json` 为准。

---

## 5. 相关提交（分支 `fix/impeccable-p1`）

- `dbc6475` — Dynamic Type：`scaledFont` + 894 处改写
- `a5e8e0b` — Reduce Motion 门控 + 24 个图标按钮标签
- `c93b14a` — 对比度 token + HeroStage 可读性（第一批）
- 其余：各区域剩余 P1（见 PR 描述）
