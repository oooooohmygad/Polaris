# Polaris Impeccable 视觉 / 无障碍验收清单（2026-12-17）

> 交付物：Impeccable 合规的**渲染证据**。静态检查器 + 编译通过不等于视觉合规
> （`AGENTS.md` Reference UI acceptance、`docs/ui/IMPECCABLE_RULES.md` 第 8 节）。
> 本清单列出需要真机 / 模拟器逐屏确认的检查项；勾选后作为合规证据存档。
> **逐屏可勾选文件**：[`acceptance/checks/`](acceptance/checks/)（每屏一个文件，含四态 / 关键检查点 / VoiceOver / 结论；索引见 [`acceptance/README.md`](acceptance/README.md)）。

## 0. 已完成的冒烟证据（legacy host regression 构建，iPhone 15 模拟器）

登录页（`Polaris/Features/Login/LoginView.swift`）三态截图已捕获：

| 外观 | 文件 |
|---|---|
| 默认浅色 | [polaris-login-default.png](acceptance/polaris-login-default.png) |
| 深色 | [polaris-login-dark.png](acceptance/polaris-login-dark.png) |
| 大号 Dynamic Type | [polaris-login-largetype.png](acceptance/polaris-login-largetype.png) |

> 说明：这批截图来自 **legacy host regression** 构建（`POLARIS_REGRESSION_BUILD`），
> 只覆盖登录页；全量页面需要完整运行时（`PolarisIntegration/prepare_full_runtime.py`）+
> 登录账号。登录页已确认：表单卡、输入框（UIKit + `UIFontMetrics` 缩放）、错误播报、
> AutoFill content type 均按预期渲染。

## 1. 环境准备

1. 构建完整运行时：
   ```bash
   python3 PolarisIntegration/prepare_full_runtime.py   # 需要 NinebotDash 闭包（CI 已验证）
   xcodegen generate
   xcodebuild -project Polaris.xcodeproj -scheme Polaris -configuration Debug \
     -destination 'platform=iOS Simulator,name=iPhone 15' build
   ```
2. 真机优先（性能 / 手势 / 投屏）；模拟器可覆盖布局 / 对比度 / Dynamic Type。
3. 准备一个已绑定车辆的测试账号；确认能进四 tab。

## 2. 逐屏检查表

每屏检查四态：**默认浅色**、**深色**（设置 → 显示 → 深色模式）、
**大号字号**（设置 → 辅助功能 → 更大字体，Accessibility XXL）、**Reduce Motion 开启**。

| # | 屏幕 / 入口 | 浅色 | 深色 | 大字号 | Reduce Motion | 关键检查点 |
|---|---|---|---|---|---|---|
| 1 | 车辆首页（`VehicleView` + `HeroStage`） | ☐ | ☐ | ☐ | ☐ | 电量 / 续航 / 状态行对比 ≥4.5:1；顶栏 4 按钮 44pt；车名切换、电池块读屏读出「24%，续航 N 公里」；胎压条可读 |
| 2 | 电池详情（`BatterySheet`） | ☐ | ☐ | ☐ | ☐ | 大数字随字号缩放；充电 pulse 在 Reduce Motion 下停止 |
| 3 | 胎压（`TireSheet`） | ☐ | ☐ | ☐ | ☐ | 空态文案；历史图表读屏有摘要；刷新按钮 44pt |
| 4 | 车辆设置（`VehicleSettingsView`） | ☐ | ☐ | ☐ | ☐ | Toggle 有名称；行控件 ≥44pt |
| 5 | 设备 Tab（`DeviceTabView`） | ☐ | ☐ | ☐ | ☐ | 卡片图标统一 SF Symbols；状态胶囊对比；连接状态读屏 |
| 6 | 设备详情（BMS / 充电机 / 灯具 / 大灯 / 水冷 / 记录仪） | ☐ | ☐ | ☐ | ☐ | 控制台按钮 44pt；色板 / 色轮读屏可调；危险操作有确认；mp4 下载不卡 UI |
| 7 | 仪表 Tab 首页（`DashboardEntryView`） | ☐ | ☐ | ☐ | ☐ | 顶部 仪表/主题 分段；hero 卡；分组行；投屏状态 |
| 8 | 主题画廊（`NativeThemeGallery`） | ☐ | ☐ | ☐ | ☐ | 缩略图真实主题（不重绘 artwork）；上一/下一/全屏/收藏 44pt + label；筛选 isSelected；25 km/h 满刻度缩略图不失败 |
| 9 | 仪表设置（`NativeDashboardSettings`） | ☐ | ☐ | ☐ | ☐ | 分组；未实现项明确不可用；TextField label；44pt |
| 10 | CarPlay 投屏（`MirrorView` 设置 → CarPlay） | ☐ | ☐ | ☐ | ☐ | chipRow 选中态 selectionFill；地址 / SSID / 密码 label；BMS 叠画白字在最低透明度仍 ≥4.5:1 |
| 11 | 骑行列表（`RideHomeView`，车辆页入口） | ☐ | ☐ | ☐ | ☐ | 起/终点读「起点/终点 …」；多选已选/未选读出；加载失败有重试；缩略图滚动不掉帧 |
| 12 | 轨迹回放（`RideReplayView`） | ☐ | ☐ | ☐ | ☐ | 时间轴 / 速度曲线 VoiceOver 可调；返回 / 全屏 44pt；暂停时 3D 不耗 GPU |
| 13 | 登录（`LoginView`） | ☐ | ☐ | ☐ | ☐ | 见 §0 截图；手机号 / 验证码 / Token label；错误播报；AutoFill |
| 14 | 我的 / 设置（`SettingsView`） | ☐ | ☐ | ☐ | ☐ | 外观 Menu；退出登录有确认；状态胶囊对比；Toast 播报 |
| 15 | Widget（小 / 中 / 大） | ☐ | ☐ | ☐ | — | 「更新于 HH:mm」；>15 分钟显示「数据可能已过期」；锁按钮读「解锁/关锁」 |
| 16 | Live Activity（充电 / 投屏） | ☐ | ☐ | ☐ | — | stale 状态清楚；字号 ≥11pt |

## 3. VoiceOver 抽查清单（本次修复过的控件）

| 控件 | 期望 |
|---|---|
| 车辆首页电池块 | 读「电池详情，24%，续航 N 公里」而不是只有「电池详情」 |
| 车辆首页顶栏 4 按钮 | 各自 label（车辆背景 / 官方主题 / 仪表壁纸 / 消息，N 条未读） |
| `VehicleSettingsView` Toggle | 读出设置项名称 |
| 签到卡 | 读出「今日签到，已签/未签」+ 摘要 |
| 日行灯色板 / 色轮 | 色板读「红色 #FF0000，已选中」；色轮可调（上下轻扫改色相） |
| 回放时间轴 / 速度曲线 | 读「回放进度，当前时刻，NN%」；上下轻扫 ±5% |
| 多选行程行 | 读「已选 / 未选」 |
| Toast / 登录错误 | 出现时播报 |
| 纯图标按钮（全仓） | 有动作 label，不出现符号名 |

## 4. `line-limit-one`（109 条 advisory）review

1. 开大号字号（Accessibility XXL），逐屏滚动。
2. 只标记**真正截断用户文案**的行（数字读数 / 状态胶囊 / 日志行预期可接受）。
3. 需要修复的：去掉 `.lineLimit(1)` 或加 `ViewThatFits` / 换行；改后重跑静态门禁。

## 5. 通过标准

- 每屏四态无截断、无重叠、关键文本对比达标。
- VoiceOver 抽查全部通过。
- 静态门禁 `python3 tools/ui_audit/impeccable_ui_check.py --baseline tools/ui_audit/baseline.json` exit 0。
- 勾选结果 + 截图存档到 `docs/ui/acceptance/`，作为合规证据。
