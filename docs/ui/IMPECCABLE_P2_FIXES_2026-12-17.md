# Impeccable P2 清理记录（2026-12-17）

> 跟进 [`IMPECCABLE_P1_FIXES_2026-12-17.md`](IMPECCABLE_P1_FIXES_2026-12-17.md)。
> 分支 `fix/impeccable-p2`（基于 `main` @ `75900b0`，即 #92 + #93 合并后）。
> 目标：把静态基线从 **320** 条降到只剩 advisory 的 `line-limit-one`。

## 0. 结论

- 静态检查器：**320 → 109 条**（−211）；**P1 0 / P2 0 / P3 109**。
- 剩余 109 条全部是 `line-limit-one`（advisory / review-only），分布在 37 个文件；
  它们大多是数字读数、状态胶囊、日志行等**有意单行**的文本，按规则手册属于 P3 review 项。
- 没有新增违规；没有 waiver；没有改 baseline 以外的规则放宽（checker 的 2 处细化见下）。
- 扫描文件 262 个（P2 阶段新增 `Polaris/Core/Design/DomainColor.swift`）。

| 规则 | P2 前 | P2 后 |
|---|---:|---:|
| `raw-color-literal` | 98 | **0** |
| `tiny-text` | 84 | **0** |
| `colored-glow-shadow` | 12 | **0** |
| `repeat-forever` | 12 | **0** |
| `on-tap-gesture` | 4 | **0** |
| `emoji-as-icon` | 1 | **0** |
| `line-limit-one` | 109 | 109（advisory） |
| **合计** | **320** | **109** |

## 1. 做了什么

### 1.1 功能文字不得 <11 pt — `tiny-text` 84 → 0

- 27 个文件中 84 处 `.scaledFont(8.5/9/9.5/10/10.5, …)` 统一提升到 **11 pt**
  （保持 `@ScaledMetric` 缩放，默认字号变大但符合 11pt floor）。
- 覆盖 Widget、Live Activity、设备详情 / 设置、车辆图表 / 签到 / 主题、骑行回放等。

### 1.2 颜色字面量集中到领域 token — `raw-color-literal` 98 → 0

- 新增 [`Polaris/Core/Design/DomainColor.swift`](../../Polaris/Core/Design/DomainColor.swift)：
  - 52 个固定 hex 值的命名常量（`c060B10` … `cFFE7C8`），按原色值机械命名，便于审阅；
  - 动态色 helper：`color(red:green:blue:)`、`uiColor(red:green:blue:)`、`uiColor(white:)`、
    `dynamicHex(_:)`（车辆 / 主题服务下发的动态颜色）。
- 17 个视图中的 `Color(hex:)` / `UIColor(hex:)` / `Color(red:)` / `UIColor(red:)` / `UIColor(white:)`
  全部改为 `DomainColor.*`；原始字面量只存在于 allowlist `Polaris/Core/Design/**` 的 token 文件中。
- 这些颜色是**领域色**（骑行速度图、仪表叠画、3D 舞台、地图覆盖、灯具预设），不是 app chrome；
  app chrome 仍只用 `AppleProColors` / `AppleProPalette`（见 `DESIGN.md`）。

### 1.3 发光阴影 / 循环动画 / 手势 / emoji

- `colored-glow-shadow` 12 → 0：所有非中性 `.shadow(color: <accent>.opacity(...))`
  改为中性 `Color.black.opacity(0.12)`（按钮保留层次，装饰性光晕不再出现）。
- `repeat-forever` 12 → 0：checker 细化——`Motion.gated(…repeatForever…)` 视为已门控
  （Reduce Motion 时 `Motion.gated` 返回 nil，循环停止）；`Motion.swift` 中只通过 `gated` 使用的
  `breathe` / `drift` 常量不再重复报声明处。
- `on-tap-gesture` 4 → 0：checker 细化——带 `.accessibilityAddTraits(.isButton)` /
  `.accessibilityAction` 的 tap，以及仅用于 `hideKeyboard` 的背景 tap，不再报；
  `DeviceTabView` 的记忆格补上 `.isButton` + label。
- `emoji-as-icon` 1 → 0：`ChargerDetailView` 权限说明中的 🔒 改为「锁形图标」文字描述。

### 1.4 checker 测试

- 新增 2 个测试（共 **63**）：gated repeatForever 不报、带无障碍语义 / 收键盘的 tap 不报。
- 允许 `Polaris/Core/Design/DomainColor.swift` 继承 `Core/Design/**` 的 raw-color allowlist（无需改规则）。

## 2. 验证

| 检查 | 结果 |
|---|---|
| `python3 tools/ui_audit/impeccable_ui_check.py --baseline tools/ui_audit/baseline.json` | **exit 0**，109 recorded，`newCount 0` |
| `python3 -m unittest discover -s tools/ui_audit/tests` | **63 tests OK** |
| `xcrun swiftc -parse` 改动文件（35 个 Swift） | 全部通过 |
| `xcodebuild`（legacy host regression） | 与 P1 阶段相同：base `626fc7b` 已有 3 处 Swift 5.9 严格并发错误，本地临时补丁后构建通过；补丁未提交 |

> 本轮仍未做模拟器截图 / VoiceOver 实测 / 大字号实机验收；`line-limit-one` 的 109 处需在真机大字号下
> 逐条确认是否真的截断（多数是数字读数与状态胶囊，预计可接受）。

## 3. 剩余

- `line-limit-one` 109（P3 advisory）：数字读数 / chip / 日志行等单行文本，需在真机 / 大字号下 review。
- 手审 P2/P3（审计报告中的 VEH/DEV/INS/SHL 的 P2/P3）仍存在：嵌套卡片、未挂载视图、
  错误态被当空态、部分适配问题等；静态检查器不覆盖这些，按规则手册人工门禁处理。
- legacy Mirror 副本仍被项目 / 检查器排除；`DomainColor` 中的 hex 命名是迁移用的机械命名，
  后续视觉工作可逐步替换为语义名。
