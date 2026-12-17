# Impeccable UI audit — shared brief (2026-12-17)

This is the single source of truth for every audit teammate. Read it fully before touching a file.

## Mission

Audit **every user-facing SwiftUI surface** in one Polaris area against the Impeccable design
rules, adapted for native iOS. The deliverable is a written audit, not a redesign: **do not
edit UI source code**. Findings must be verifiable from the repository at commit `626fc7b`
(branch `chore/impeccable-ui-rules`).

Impeccable is a design vocabulary for coding agents. It ships a deterministic web detector
(63 rules, HTML/CSS/JSX only) and native iOS guidance. Its web detector does not parse Swift,
so the native audit is a **source-level audit** (`reference/audit.native.md`) — exactly what
you are doing. Do not pretend to have run rendered screenshots.

## Repository and inputs

- Repo: `/Users/hanlin/Documents/Polaris/polaris` (branch `chore/impeccable-ui-rules`)
- Impeccable source: `/tmp/impeccable-src` — version **4.13.16**, commit `476a2f7f`.
  Read at minimum:
  - `.dsh/skills/impeccable/reference/audit.native.md` — 5 audit dimensions, severity, report format
  - `.dsh/skills/impeccable/reference/ios.md` — the iOS slop test and platform rules
  - `.dsh/skills/impeccable/reference/craft-floor.md` — contrast, type, spacing, motion, states, copy
  - `.dsh/skills/impeccable/reference/critique-rubric.md` — Nielsen heuristics + cognitive load (scan relevant sections)
- Polaris constraints: `AGENTS.md` (design boundary, owner corrections, no invented layout),
  `PolarisIntegration/APPLE_PRO_DESIGN.md` (approved Apple Pro direction and its known gaps),
  `PolarisIntegration/README.md` (screenshot mapping and pending visual acceptance).
- Tokens: `Polaris/Customizations/Design/AppleProPalette.swift` + `AppleProColors.swift`,
  `Polaris/Core/Theme.swift`, `Polaris/Core/Design/Bento/*`, `Polaris/Core/Design/AppleUI.swift`.
- **Design direction in force (owner-approved): Apple Pro / Aurora Blue.** Apple-native layout
  and SF Symbols; light canvas `#EBF2F8`, dark canvas `#060D18`, blue accent `#0B61B8` light /
  `#5CC8FF` dark; white/near-white cards, 20 pt card radius, 13 pt control radius, 24 pt hero
  radius. Earlier "Color Bento" notes are historical; do not audit against the old palette.
- Licensed dashboard theme artwork / renderer output is **out of scope** (never recolor it).
  Audit the phone chrome around it. Upstream third-party code (`Polaris/ThirdParty/BigInt`) is
  out of scope. Non-visual BLE/store/protocol logic is out of scope unless it directly affects
  a user-facing state (loading/empty/error/disabled).

## How to audit

Work from the source, reading whole view bodies where practical. For every candidate finding:

1. Open the file and confirm the line number and surrounding code. No finding may come from
   a grep hit you did not read in context.
2. Classify against one of the five native audit dimensions:
   **Accessibility**, **Performance**, **Appearance & Theming**, **Platform Conformance**,
   **Adaptivity**. (Copy quality and state coverage can sit under Appearance & Theming or
   Platform Conformance as appropriate; say which.)
3. Assign a severity:
   - **P0 Blocking** — prevents task completion (unreachable control, unreadable critical value,
     broken state). Should be rare; only real blockers.
   - **P1 Major** — significant difficulty or platform-guideline violation; fix before release
     (unlabeled icon-only control, Dynamic Type defeated, no Reduce Motion, contrast fail, etc.).
   - **P2 Minor** — annoyance, workaround exists; next pass (e.g. one-off fixed frame,
     questionable hierarchy, small tap target in a secondary control).
   - **P3 Polish** — nice-to-fix, no real user impact.
4. State the Impeccable rule or iOS HIG rule it breaks in one line, the user impact, and a
   concrete recommendation (name the token/component to use).
5. Prefer **one finding per systemic pattern** (with count and representative locations) over
   one finding per occurrence. Example: "`.font(.system(size:))` is used 103× in this file
   and defeats Dynamic Type" — list 2–3 representative lines. A finding should be actionable.
6. Check for **false positives** before writing. E.g. a 32 pt icon inside a 44 pt hit area is
   fine; a fixed font size inside an instrument-renderer canvas may be intentional; a numeric
   readout with `.minimumScaleFactor` is not the same as body copy. Say why you kept it.
7. Note what is **working well** (positive findings) — Impeccable's report format requires it.
8. Do not invent product facts. If copy claims something unverifiable, say so; don't rewrite it.

### What Impeccable wants you to look for (native edition)

- **Accessibility**: VoiceOver labels/traits/values, reading order, Dynamic Type (system text
  styles or `relativeTo`), 44×44 pt touch targets, Reduce Motion, contrast in light and dark,
  not relying on color alone, accessibility of custom controls.
- **Performance**: slow first frame, unvirtualized long lists (`VStack` in `ScrollView` vs
  `LazyVStack`), synchronous work on main thread, image decoding/caching, excessive blur or
  effects, timers/animations that never stop.
- **Appearance & Theming**: raw hex / raw UIColor outside token files, dark-mode gaps,
  semantic color misuse, off-palette values, inconsistent radii/spacing, type hierarchy,
  contrast, nested cards, decorative gradients/glows, emoji as icons, crowded padding.
- **Platform Conformance**: system navigation/tab bar/sheets, edge-swipe back, safe areas,
  SF Symbols, native controls vs. hand-rolled switches/segmented pickers, large titles,
  deliberate modality, no web-shaped hover affordances.
- **Adaptivity**: landscape (Info.plist allows portrait + landscape left/right), Dynamic Type
  growth, keyboard avoidance, safe areas, iPhone SE width, iPad is not a target
  (`TARGETED_DEVICE_FAMILY = 1`), long Chinese copy overflow/truncation.
- **Impeccable slop rules that map to native**: nested cards, monotonous spacing, gradient
  text (none found in scan), glowing colored shadows (`shadow(color: <accent>.opacity(...))`),
  pulsing dots / `repeatForever` decoration, tiny text (<11 pt functional), tight leading,
  cramped padding, oversized headline, all-caps long text, emoji standing in for icons,
  icon-tile-stack / same-size icon-card grids, decorative gradients.
- **State coverage & copy**: loading, empty, error, disabled, permission-denied, offline;
  buttons name their action; errors name problem + recovery.

## Required output (write exactly this file, in Chinese, with English rule IDs)

Write to `docs/ui/audit/<your-area>.md` (path given in your task). Structure:

```markdown
# Impeccable UI 审计 — <Area>（2026-12-17 静态审计）

> 范围：<paths>；基线 commit 626fc7b；方法：源码级 native audit（无模拟器截图）。

## 结论
- 审核屏幕：N 个；文件：N 个
- 发现：P0 n / P1 n / P2 n / P3 n
- 一句话结论：<该区域是否符合 Impeccable 规则>

## 屏幕覆盖清单
| 屏幕 / 浮层 | 主要文件 | 结论 | 备注 |
|---|---|---|---|
（每个用户可见的页面/表单/弹层一行：通过 / 有问题）

## 发现

### [P1] <简短标题> — `<RuleID 或 HIG 条目>`
- **ID**: VEH-01（区域前缀 + 两位序号）
- **位置**: `Polaris/...swift:123`（可多个，最多 3 个代表位置）
- **维度**: Accessibility | Performance | Appearance & Theming | Platform Conformance | Adaptivity
- **影响**: 一句话说用户会怎样受损
- **证据**: 代码/计数（引用实际行，可贴 1–3 行代码）
- **建议**: 具体到 token/组件/写法

（按 P0 → P1 → P2 → P3 排序；同类问题合并；不要逐行罗列 100 个点）

## 系统性模式
（跨屏幕重复出现的问题；指出根因和修复杠杆）

## 做得好的地方
（具体、可复用的好实践）

## 建议的维度评分
| 维度 | 建议分（0–4） | 依据 |
|---|---|---|
| Accessibility | | |
| Performance | | |
| Appearance & Theming | | |
| Platform Conformance | | |
| Adaptivity | | |
```

Rules for the file: Chinese prose; keep code identifiers and file paths in backticks; use
`file:line` without a markdown link for audit evidence (the consolidated report will add
links). Keep it honest: if an area is largely conformant, say so and give a 4. If you could
not verify something, write "未验证" instead of assuming.

## Working rules

- **Only write your assigned audit file.** Do not edit Swift source, docs owned by others,
  or the shared brief.
- Do not run `git commit`, do not push, do not open PRs.
- Use `rg`/`grep` for discovery, then read the files. Verify every line number against the
  current checkout (files are unchanged during the audit).
- Scope is large; budget your time: first inventory the screens, then audit high-traffic
  screens deeply (main tab pages + primary flows), then skim secondary sheets. Every screen
  must appear in the coverage table with a verdict, even if only "skimmed, no blocking issue".
- Finish by claiming/completing your shared task and sending the Lead a short summary:
  file path, counts, top 3 findings, suggested scores.
