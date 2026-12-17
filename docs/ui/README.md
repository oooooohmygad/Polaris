# Polaris UI 规则与 Impeccable 合规体系

> 建立于 2026-12-17。适用于 Polaris 所有第一方 UI：iPhone 主 App、Widget、Live Activity、
> 弹层、共享组件与 UI 文案。受许可的仪表主题美术与渲染器不在范围内（不得为视觉改动重绘
> 美术资源或改渲染器）。

本目录把 [Impeccable](https://github.com/pbakaus/impeccable)（v4.13.16，commit
`476a2f7f355f3787f9239d553344305d546c070d`，Apache-2.0）的设计规则落到 Polaris 的
SwiftUI 代码库：一份可执行的规则手册、一份全量审计报告、一个静态检查器和一道 CI 门禁。

## 文件地图

| 文件 | 作用 |
|---|---|
| [`PRODUCT.md`](../../PRODUCT.md) | Impeccable 产品上下文（用户、目标、边界、约束） |
| [`DESIGN.md`](../../DESIGN.md) | 当前 Apple Pro / Aurora Blue 设计系统的 token 契约（浅色 + 深色） |
| [`IMPECCABLE_RULES.md`](IMPECCABLE_RULES.md) | **约束性规则手册**：规则 ID、验证方式、严重级、豁免政策、UI 改动流程 |
| [`IMPECCABLE_AUDIT_2026-12-17.md`](IMPECCABLE_AUDIT_2026-12-17.md) | 全量审计报告：5 维评分、P0–P3 发现、屏幕覆盖、系统性模式 |
| [`IMPECCABLE_P1_FIXES_2026-12-17.md`](IMPECCABLE_P1_FIXES_2026-12-17.md) | P1 修复记录：30/30 P1 已修、静态债务 1,337 → 109（P1+P2）、验证与残余 |
| [`IMPECCABLE_P2_FIXES_2026-12-17.md`](IMPECCABLE_P2_FIXES_2026-12-17.md) | P2 清理记录：静态债务 109、仅剩 `line-limit-one` advisory |
| [`IMPECCABLE_P3_FIXES_2026-12-17.md`](IMPECCABLE_P3_FIXES_2026-12-17.md) | 手审 P2/P3 修复记录：破坏性确认、错误态、播报、AutoFill |
| [`IMPECCABLE_PERF_FIXES_2026-12-17.md`](IMPECCABLE_PERF_FIXES_2026-12-17.md) | 性能修复记录：缩略图降采样缓存、3D 暂停渲染 |
| [`IMPECCABLE_VISUAL_ACCEPTANCE_2026-12-17.md`](IMPECCABLE_VISUAL_ACCEPTANCE_2026-12-17.md) | 视觉 / 无障碍验收清单：逐屏四态检查 + VoiceOver 抽查 + 登录冒烟截图 |
| [`audit/vehicle.md`](audit/vehicle.md) · [`audit/device.md`](audit/device.md) · [`audit/instrument.md`](audit/instrument.md) · [`audit/shell.md`](audit/shell.md) | 四个区域的逐屏审计明细 |
| [`audit/AUDIT_BRIEF.md`](audit/AUDIT_BRIEF.md) | 审计口径、严重级与输出契约（审计过程记录） |
| [`tools/ui_audit/impeccable_ui_check.py`](../../tools/ui_audit/impeccable_ui_check.py) | SwiftUI 静态检查器（Python 3 标准库，无第三方依赖） |
| [`tools/ui_audit/baseline.json`](../../tools/ui_audit/baseline.json) | 现有债务基线：**只许下降**，不是新违规的许可证 |
| [`tools/ui_audit/README.md`](../../tools/ui_audit/README.md) | 检查器用法、规则表、豁免与基线政策 |
| `.dsh/skills/impeccable/` · `.agents/skills/impeccable/` | 随仓库 vendor 的 Impeccable 技能（DeepSeek Harness / Codex） |
| `.impeccable/config.json` | Impeccable detector 配置（忽略非 UI / 生成路径） |
| [`.github/workflows/polaris-ui-impeccable.yml`](../../.github/workflows/polaris-ui-impeccable.yml) | CI 门禁：跑检查器与测试，新增违规直接失败 |

## 对后续 UI 改动的强制流程

任何新增或调整的 UI（页面、弹层、组件、文案、token、动效）都必须走完这 6 步：

1. **读** [`IMPECCABLE_RULES.md`](IMPECCABLE_RULES.md)、[`DESIGN.md`](../../DESIGN.md)、
   [`PRODUCT.md`](../../PRODUCT.md)。用户最新指令 > AGENTS.md 边界 > DESIGN.md token >
   规则手册 > Impeccable 默认值；有冲突时以用户最新指令为准。
2. **用 token**：`AppleProColors` / `AppleProPalette` / `Theme` / `BentoTokens`；不新增
   裸 hex / `UIColor(red:)`；文本用 Dynamic Type 文本样式或 `.scaledFont(...)`；
   可点区域 ≥ 44×44 pt；纯图标按钮加 `.accessibilityLabel`；动画读
   `accessibilityReduceMotion`。
3. **跑静态门禁**（必须 exit 0，无新增发现）：
   ```bash
   python3 tools/ui_audit/impeccable_ui_check.py --baseline tools/ui_audit/baseline.json
   ```
   改了 UI 文件时可用 `--changed` 聚焦。**不要**通过抬高 `baseline.json` 或加
   `impeccable-disable` 注释来掩盖新违规。
4. **过手动清单**：对照 [`IMPECCABLE_RULES.md`](IMPECCABLE_RULES.md) 的 5 维清单
   （Accessibility / Performance / Appearance & Theming / Platform Conformance /
   Adaptivity）；新增或改动的 UI 不得引入新的 P0/P1。
5. **渲染证据**（有可运行构建时）：默认浅色 + 深色 + 大号 Dynamic Type 截图；这是
   AGENTS.md 既有「Reference UI acceptance」的要求，静态检查和编译通过不能代替它。
6. **同步文档**：token / 组件 / 规则发生变化时，同一次改动更新 `DESIGN.md`；PR 描述写明
   静态检查输出与手工检查结论。

## 豁免（waiver）

只在规则不适用于此处、且理由可被审查时使用，并写在同一行或下一行的注释里：

```swift
// impeccable-disable-next-line fixed-font-size: instrument renderer 的固定像素刻度，不随 Dynamic Type
Text(value).font(.system(size: 10))
```

- 必须写 `<rule>: <具体理由>`；没有理由的 waiver 会被检查器报出。
- 每个 waiver 都要在 PR 描述里解释；`--report-unused-ignores` 会列出已失效的 waiver。
- 基线（`baseline.json`）只记录 2026-12-17 审计时已有的债务，**只许下降**；新增 UI 不能靠
  改基线过关。修复存量债务时同步下调基线。

## 常用命令

```bash
# 1) 静态检查（exit 0 无新增；exit 2 有新增；exit 1 工具错误）
python3 tools/ui_audit/impeccable_ui_check.py --baseline tools/ui_audit/baseline.json

# 2) 机器可读 / 只看改动文件
python3 tools/ui_audit/impeccable_ui_check.py --json --baseline tools/ui_audit/baseline.json
python3 tools/ui_audit/impeccable_ui_check.py --changed --base origin/main --baseline tools/ui_audit/baseline.json

# 3) 规则表 / 未使用豁免
python3 tools/ui_audit/impeccable_ui_check.py --list-rules
python3 tools/ui_audit/impeccable_ui_check.py --report-unused-ignores

# 4) 检查器自测
python3 -m unittest discover -s tools/ui_audit/tests -v

# 5) Impeccable 技能（vendored，v4.13.16；web detector 不解析 Swift，仅作补充）
sh .dsh/skills/impeccable/scripts/impeccable context
```

> 注：Impeccable 的 `detect` 只解析 HTML/CSS/JSX（对本仓库只会扫到 0 个 Swift 文件），
> 所以本仓库的自动门禁是 `tools/ui_audit/impeccable_ui_check.py`（SwiftUI 规则），
> 完整的「视觉 / 交互 / 认知负荷」判断仍按规则手册人工审计。技能可用于
> `/impeccable critique` / `audit` 等更深的设计评审。

## 审计结论速览（2026-12-17）

- 全量静态审计覆盖 4 个区域、**112 个**用户可见屏幕 / 浮层条目（89 个「有问题」、20 个「通过」、3 个未验证）。
  详细评分、发现与证据见 [`IMPECCABLE_AUDIT_2026-12-17.md`](IMPECCABLE_AUDIT_2026-12-17.md)。
- 审计时结论：**尚不完全符合 Impeccable 规则**——**0 P0 / 30 P1 / 54 P2 / 19 P3**，Audit Health Score
  **10/20（Acceptable）**。Apple Pro 的 token 体系、原生导航与深色适配基础良好，但 Dynamic Type、
  Reduce Motion、部分触控目标、对比度与无障碍标签存在系统性缺口；审计时静态基线 1,337 条（66 文件）。
- **2026-12-17 P1 修复（`fix/impeccable-p1`）**：30/30 P1 已修（Dynamic Type 全局 `.scaledFont`、
  Reduce Motion 全局 `Motion.gated`、对比度 token、无障碍标签 / 状态、44pt 热区、INS-06 / DEV-08 / DEV-09），
  静态检查器 **1,337 → 109 条、P1 954 → 0**，baseline 已下调。详见
  [`IMPECCABLE_P1_FIXES_2026-12-17.md`](IMPECCABLE_P1_FIXES_2026-12-17.md)。剩余 109 条为 P2/P3；
  审计报告保留为修复前的历史快照。审计为源码级（无模拟器截图），渲染验收仍按 AGENTS.md 在可运行构建上补做。

## 维护

- **Impeccable 版本固定为 4.13.16**（commit `476a2f7f`）。升级时：同步
  `.dsh/skills/impeccable/` 与 `.agents/skills/impeccable/` 两份 vendor、保留
  `LICENSE`/`NOTICE.md`、更新 `docs/ui/IMPECCABLE_RULES.md` 的来源行，并重新跑审计。
- 规则与检查器由仓库 owner 维护；`baseline.json` 的任何上调都必须在 PR 中说明理由并接受
  审查。
- 本次审计为**源码级静态审计**（`reference/audit.native.md` 规定的 native audit 方式），
  未运行模拟器截图：全量构建需要私有 NinebotDash 运行时的完整闭包与真实设备数据。
  「运行截图验收」仍按 AGENTS.md 的 Reference UI acceptance 在可运行构建上补做。
