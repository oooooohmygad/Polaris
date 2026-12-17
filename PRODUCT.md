# Product

<!-- impeccable:product-schema 1 -->

## Platform

ios

> 事实基线：commit `626fc7b`（branch `chore/impeccable-ui-rules`），2026-12-17。未标注「推断」的内容都能在引用的仓库文件里直接核对；`inferred from repository` 表示由代码/文档推导、未经 owner 单独确认。视觉 token 见 `DESIGN.md`，约束性规则见 `docs/ui/IMPECCABLE_RULES.md`。

## Users

- **主要用户**（`README.md`「适合谁」）：每天通勤、习惯看数据的骑士；想把骑行过程留作记录的人；喜欢折腾仪表界面、追求个性化的玩家。
- **典型场景**：出发前在手机上看电量、续航、总里程、胎压与在线状态；骑行结束后回看 3D 轨迹与速度曲线；在「设备」里管理控制器、保护板、电量表、灯具与行车记录仪；在「仪表」里切换主题、配置仪表与投屏；在车内使用 CarPlay 或投屏。
- **界面语言**：简体中文（`README.md`、`DISCLAIMER.md` 与界面文案均为中文）。
- **推断（inferred from repository）**：使用者是拥有极核电动车、愿意自行安装非官方安装包的个人车主；以单人本地使用为主，无自有服务器（`DISCLAIMER.md` 五.1）。仓库没有用户调研、画像或用户数量数据，以上画像来自 README 自述，不应被当作已验证的用户研究结论。

## Product Purpose

POLARIS 是「为极核电动车打造的 iOS 伴侣应用」：把散落在多个应用里的电动车信息收拢到一处，让车辆状态、骑行记录、设备连接与仪表设置都在手边（`README.md`）。产品自述明确「不追求功能堆砌，而是把每天真正会用到的几件事做扎实」。

它同时是一次「合并既有功能应用」的整合，而不是从零重写的仪表盘：宿主壳保留 jihe-drive-ios 的四 tab 结构与业务逻辑，第三 tab 挂载 NinebotDash 的仪表运行时、主题库与设置（`AGENTS.md`、`PolarisIntegration/README.md`）。成功以 owner 的 13 张参考截图做逐页结构验收，并以真机运行验证为准；仓库未记录任何增长、留存或性能指标，不得补写或编造。

## Positioning

- **非官方、个人开发**：与极核官方及其关联公司无隶属、合作、授权或认可关系（`README.md`、`DISCLAIMER.md`）。
- **一个 app 装下两个品牌**：同时保留两套品牌的投屏与必要遥测；第三 tab 使用 NinebotDash 的原生渲染、主题、作者、收藏、筛选与 keepout 行为，而不是通用假表盘。
- **原生 iOS 外壳**：Apple-native 布局与 SF Symbols；当前手机 UI 采用 owner 批准的 Apple Pro / Aurora Blue 方向。授权仪表主题画面保持原样，不重绘。
- **不依赖自有云**：无自有服务器；登录凭据与个人数据仅保存在本机 Keychain / UserDefaults / App Group（`DISCLAIMER.md`）。

## Operating Context

- **随身手机**：以竖屏握持为主（inferred from repository）；`Info.plist` 允许竖屏与左右横屏，宿主只在「仪表」tab 可见且未展示 CarPlay 时放开横屏（`PolarisIntegration/README.md`）。
- **蓝牙设备**：控制器、保护板、电量表（BlueBabe / ZX / DL）、灯具、行车记录仪等通过 BLE 连接；`DeviceBLEManager` 是唯一的 BLE 连接所有者，不得新增重复的 poller。
- **位置与投屏**：仪表 GPS 车速与高德导航需要前台定位；CarPlay 与自定义投屏共享 `ProjectionSessionGate`，必须互斥；真机行为仍需验证。
- **构建与验证**：工程由 `project.yml` + XcodeGen 生成；完整应用必须经 `PolarisIntegration/prepare_full_runtime.py` 生成（普通 XcodeGen 生成只允许显式 regression 模式，`Polaris/App/MainTabView.swift` 有 `#error` 守卫）。本机验证脚本是 `PolarisIntegration/validate_full_runtime.sh`；BLE / CarPlay / MFi 与逐页截图验收以真机为准。
- **参考材料**：owner 最新 13 张参考截图（映射见 `AGENTS.md`：1 车辆；2–4 车辆设置；5 设备；6 设备设置；7 原 CarPlay；8 我的；9 仪表；10 主题；11–13 仪表设置）。这些截图未随仓库保存；仓库内只有 6 张 `docs/images/` 预览图。

## Capabilities and Constraints

### 结构（owner 约束，不得擅自更改）

- 四个底部 tab：**车辆 / 设备 / 仪表 / 我的**；图标与文字同时可见，没有第五个 tab。
- 第三 tab 顶部为 **仪表 / 主题** 双向选择器 + 齿轮；不使用「座舱」一词。预览必须渲染所选的真实主题，不能是通用表盘。
- **仪表页**：一个 hero 卡展示当前主题与投屏状态；「车辆与导航」分组（高德骑行导航、CarPlay、原有条件项）；「工具」分组（模拟骑行、清零 App 行程统计等）；底部 start/stop 操作。不得出现独立遥测四宫格、顶层模拟/实车模式选择器或独立 bench 面板。
- **主题页**：原生预览（图内上一张/下一张、引导线、全屏）、名称/使用状态/收藏/信息/作者/模拟开关、实车功率 / 手机测速 / 高德导航、机型选择、来源与风格筛选、双列真实缩略图与应用态反馈。不得重绘 artwork。
- **仪表设置**：分组 功能 / 仪表与投屏 / 测速与表盘 / 网页预览服务；未实现的功能必须明确不可用，不能是假开关。
- 主题页只用固定的 5 个 NinebotDash 机型：4.3inch、5inch、7inch、zeeho6.2inch、zeehoae3；不得从分辨率推断新机型。
- CarPlay 是「车辆与导航」里的一行，打开既有 MirrorView 流程；不新增独立的 CarPlay 入口。

### 技术约束

- **iOS 17+**（`IPHONEOS_DEPLOYMENT_TARGET: "17.0"`）；**iPhone-only**（`TARGETED_DEVICE_FAMILY: "1"`），`SUPPORTS_MACCATALYST: "NO"`；`UIUserInterfaceStyle: Automatic`。
- SwiftUI 宿主；身份：app `com.hanlin.polaris`、widget `com.hanlin.polaris.widget`、App Group `group.com.hanlin.polaris`、Keychain 前缀 `$(AppIdentifierPrefix)com.hanlin.polaris`；widget target 为 `PolarisWidget`。
- 单一 BLE 所有权；CarPlay 与自定义投屏互斥；保留车辆控制确认与权威回执；不得把控制器功率与电池包功率混为一谈。
- 数据要保留来源与新鲜度（BMS / 电量表的新鲜度阈值、实车功率只用新鲜数据）；不得用模拟值冒充实车数据，也不做「模拟兜底」。
- 仪表主题 artwork 与 renderer 属授权素材，任何视觉改动都不得触碰；上游 GPL / 资源授权未核实前不得分发。
- 构建与发布有硬门禁：未签名不打包；不写入、轮换或打印凭据；不得编造发布 URL。

### 公开仓库（public repo）约束

- owner 已请求 public visibility；`AGENTS.md` 的 Public visibility safety gate 要求：在历史凭据对象、refs 与 PR 引用清理，以及来源/资源再分发权利核验完成前，不得变更可见性。
- 仓库内容按「任何人可见」的标准书写：不得出现密钥、私有凭据或未授权素材，不得打印 secret 值。当前仓库没有记录任何发布授权或完整视觉验收结论；「未验证」不等于通过。

## Brand Commitments

- **名称与标识**：产品名 POLARIS（显示名）；独立 bundle 身份见上。现行 App Icon 为 Aurora Blue 上的 Kinetic P，BrandMark 为钛金属 + Aurora Blue；矢量稿是 `branding/ApplePro.svg`。旧品牌 mark 与启动动画在获准复用前保留；保留上游署名与许可证，但不得把上游名称当作自己的产品名。
- **设计方向（owner 批准，当前唯一有效）**：**Apple Pro / Aurora Blue** —— Apple-native 布局与 SF Symbols，浅色为 titanium sage、深色为 graphite / ice blue 的冷调外观。完整 token 见 `DESIGN.md`。
- **旧 Color Bento 已过时**：`AGENTS.md` 中把 Color Bento 色值写成手机 UI 风格的段落属历史记录，已被 owner 批准的 Apple Pro 迁移取代（`PolarisIntegration/APPLE_PRO_DESIGN.md`、`AGENTS.md` 的 2026-12-17 UI quality gate）。不得据此重新引入旧色板。
- **三源设计边界**：jihe-drive-ios 参考截图定义 app 壳、四 tab、车辆、设备、我的与原设置；NinebotDash 参考截图只定义第三 tab 内的仪表 / 主题 / 仪表设置；仪表 artwork 不重绘。任何结构改动都需要 owner 批准。
- **文案与语气**：简体中文、直接，按钮以动作命名；错误说明问题与恢复路径；不夸大、不编造指标；未实现的功能写清楚不可用。作者赞赏仅限微信，并使用 owner 提供的原图；无支付宝或替代二维码。
- **价值姿态**：把常用的事做扎实；保留既有结构与业务逻辑，不造「看起来能工作」的替代品。

## Evidence on Hand

- 产品自述：`README.md`、`DISCLAIMER.md`、`branding/README.md`。
- 约束与 owner 修正：`AGENTS.md`（含 2026-12-17 UI quality gate 与多轮 owner 修正）；`PolarisIntegration/APPLE_PRO_DESIGN.md`（Stage 1–7 与 Remaining visual acceptance）。
- 集成事实与未验证项：`PolarisIntegration/README.md`（Phase 0–3.18a、CI 阻塞记录、真机验收待办）。
- 设计 token 与对比度契约：`Polaris/Customizations/Design/AppleProPalette.swift`（数值唯一源）、`AppleProColors.swift`、`AppleProSurfaces.swift`、`Polaris/Core/Design/Bento/BentoTokens.swift`、`Polaris/Core/Theme.swift`、`Polaris/Core/Design/AppleUI.swift`、`Polaris/Core/Design/Motion.swift`、`Polaris/Customizations/Design/BentoMainTabBar.swift`；`PolarisIntegration/Tests/AppleProPaletteTests.swift`（18 组文本对比度 ≥ 4.5 的便携断言）。
- 参考图：`docs/images/` 有 6 张预览图（hero、models、启动动画、kinetic P、CarPlay picker、instrument menu）；另有 `branding/polaris-master.jpg`、`branding/ApplePro.svg`。owner 的 13 张最新参考截图在 `AGENTS.md` 有映射，但仓库内未找到对应图片文件。
- **不存在的证据（不得编造）**：没有用户数量、留存、性能或温度、下载量、评测、用户证言；没有已完成的全页真机截图对照；`PolarisIntegration/README.md` 记录的多轮 CI 处于阻塞 / 未执行状态。任何新文档都不得补写这些数字或结论。

## Product Principles

1. **把四件常用的事做扎实** —— 车辆、设备、仪表、我的各司其职；拒绝功能堆砌，也拒绝「假功能」。
2. **结构听 owner，细节守边界** —— 三源设计边界与 13 张参考截图是结构验收依据；不擅自发明布局，不拿 NinebotDash 当全 app 的模板。
3. **数据要真，状态要诚实** —— 只显示有来源、够新鲜的数据；未实现 / 不可用就明说；不模拟成功、不编造指标。
4. **Apple 原生优先，仪表尊重原作** —— Apple-native 控件、SF Symbols、Dynamic Type；授权主题画面保持原样，不重绘。
5. **可验证才算完成** —— 静态检查通过不等于视觉合规；需要编译、真机与逐页截图证据，未验证就写「未验证」。

## Accessibility & Inclusion

- **强制标准**（`AGENTS.md` 2026-12-17 UI quality gate）：语义 token；Dynamic Type 文本样式或 `.scaledFont(...)`（`Polaris/Core/Design/DynamicType.swift`）；触控目标 ≥ 44×44 pt；纯图标按钮有 `.accessibilityLabel`；所有动画 / 过渡尊重 `accessibilityReduceMotion`（`Motion.gated*`）；浅色与深色都满足 WCAG AA；不只用颜色传达信息。
- **现有基础**：`AppleProPalette` + `AppleProPaletteTests` 对 18 组文本色对断言 ≥ 4.5:1；`BentoMainTabBar` 在 `accessibilityReduceMotion` 时关闭弹簧、符号替换与缩放，并在 `accessibilityReduceTransparency` 时改用实色；`Theme.tap = 44`、`AppleProHeaderControl` 为 44×44、sheet 关闭按钮为 44×44；`AppleProSectionLabel` 添加 `.isHeader`。
- **已知未完成（不得声称已通过）**：2026-12-17 P1 修复后，894 处文本固定字号已改为 `.scaledFont`，静态检查器 P1 = 0、债务 1,337 → 339（剩余 P2/P3）；但**没有** VoiceOver、大字号或深色的逐页截图 / 真机验收记录，`APPLE_PRO_DESIGN.md` 的「Remaining visual acceptance」待办仍在。
- **包容性**：中文界面与长文案必须可换行（`fixedSize(horizontal: false, vertical: true)`），不得截断关键状态；只面向 iPhone，不承诺 iPad；状态不能只靠颜色区分。
