# Polaris SwiftUI static UI audit — `tools/ui_audit/`

Deterministic, Python-3-stdlib-only static checker for the **SwiftUI-checkable subset** of the
Impeccable rules for Polaris. It records the current debt in `baseline.json` and fails when a
change adds a finding. It complements — and never replaces — the visual/manual audit described
in [`docs/ui/audit/AUDIT_BRIEF.md`](../../docs/ui/audit/AUDIT_BRIEF.md) and the binding rulebook
[`docs/ui/IMPECCABLE_RULES.md`](../../docs/ui/IMPECCABLE_RULES.md).

> **Note (2026-12-17 P1 + P2 fix passes):** the checked-in `baseline.json` is now **109** findings
> (all `line-limit-one`, advisory; P1/P2 = 0) after the P1 pass and the P2 cleanup. The 5
> `project.yml`-excluded pinned files remain excluded by default (they are locked by
> `CustomizationOverlay.json` and are not shipped UI). The calibration figures quoted later in this README (1,337 findings,
> 894 fixed fonts, …) describe the original audit baseline at `626fc7b` and are kept as the
> record of that pass. See [`docs/ui/IMPECCABLE_P1_FIXES_2026-12-17.md`](../../docs/ui/IMPECCABLE_P1_FIXES_2026-12-17.md).

| File | Purpose |
|---|---|
| `impeccable_ui_check.py` | The checker (single file, stdlib only, no network). |
| `baseline.json` | Current debt after the 2026-12-17 P1+P2 fix passes: **109** findings / 37 files (P1 0; original audit baseline at `626fc7b` was 1,337). Count-based ratchet. |
| `tests/test_impeccable_ui_check.py` | 63 `unittest` tests (fixtures, CLI, baseline, `--changed`). |
| `README.md` | This document: usage, rules, baseline policy, limits. |

## Quick start

Run from the repository root:

```bash
# The gate. Exit 0 = no new findings vs the recorded debt.
python3 tools/ui_audit/impeccable_ui_check.py --baseline tools/ui_audit/baseline.json

# Machine-readable output for one change (or a PR branch).
python3 tools/ui_audit/impeccable_ui_check.py --changed --json
python3 tools/ui_audit/impeccable_ui_check.py --base origin/main --json

# What rules exist, with severity, description and remediation.
python3 tools/ui_audit/impeccable_ui_check.py --list-rules

# Tests.
python3 -m unittest discover -s tools/ui_audit/tests -v
```

## What is scanned

* Default scan root = current directory (`--root DIR` overrides; useful for tests).
* Default scope = all `*.swift` under `Polaris/` and `PolarisWidget/` — **265 first-party Swift
  files** at `626fc7b` (261 after the 5 `project.yml`-excluded pinned files were added to
  `DEFAULT_EXCLUDES` in the P1 fix pass: `CPVideoTranscoder.swift`, the 3 legacy
  `Features/Mirror/*` copies, `HuangjinProtocol.swift`).
* **Excluded by default:** `Polaris/ThirdParty/**` (vendored BigInt; out of scope per the audit
  brief). This is data-driven in `DEFAULT_EXCLUDES`.
* `--paths PATH...` limits the scan to explicit files/directories (relative to the scan root;
  repeatable; paths must exist and be inside the root). Default excludes still apply.
* `--changed` limits to Swift files changed vs `HEAD` (staged + unstaged + untracked).
  `--base REF` uses the merge-base of `REF` and `HEAD` instead of `HEAD` (this is the PR mode);
  it implies `--changed`. Both intersect with `--paths` / default scope when given.
  A clean tree gives `scannedFiles: 0` and exit 0.

All finding paths in output are **repo-relative POSIX paths**; line and column are 1-based.

## Exit codes

| Code | Meaning |
|---|---|
| `0` | Clean: no new findings vs the baseline (or no findings at all when no baseline is given). |
| `2` | Findings: at least one `(rule, file)` count is over its baseline count, **or** every current finding under `--strict` / when no `--baseline` is supplied. |
| `1` | Tool/usage error: bad flag, missing/invalid baseline, unreadable file, git failure, missing scan root, `--update-baseline` misuse. |

`--update-baseline` writes the baseline and exits `0` on success (it is a write action, not a
check). `--report-unused-ignores` is a non-failing warning and does not change the exit code.
Argument-parse errors deliberately exit `1`, not argparse's default `2`.

## CLI reference

| Flag | Behaviour |
|---|---|
| `--json` | Print only the JSON report (plus nothing else on stdout). |
| `--baseline PATH` | Load baseline counts and compare (ratchet mode). Missing/invalid file → exit 1. |
| `--update-baseline PATH` | Full-scan only; writes deterministic baseline JSON and exits 0. Refused with `--paths`/`--changed`/`--base`/`--strict` (a subset would silently drop debt). |
| `--strict` | Ignore the baseline; every current finding fails (exit 2). Cannot be combined with `--update-baseline`. |
| `--list-rules` | Print the rule catalog (+ raw-color allowlist, waiver syntax, exit codes). With `--json`, JSON. Exit 0. |
| `--changed` | Scan only Swift files changed vs `HEAD` (working tree, staged and untracked). |
| `--base REF` | Scan only Swift files changed since `merge-base(REF, HEAD)` (implies `--changed`). |
| `--report-unused-ignores` | Add an "Unused waivers" section to the human summary (JSON always carries `unusedWaivers`). |
| `--paths PATH...` | Explicit scope. Repeatable. Files may live outside `Polaris/`/`PolarisWidget/` if inside the root. |
| `--root DIR` | Scan root (default: cwd). |
| `--version` / `--help` | Usual behaviour (exit 0). |

**No baseline supplied:** every finding counts as new (exit 2 if any). This is deliberate: run
without `--baseline` to see debt, run with `--baseline tools/ui_audit/baseline.json` for the
ratchet gate.

**Human output** shows: scanned files, counts by rule (severity, `*` = advisory), total by
severity, baseline status, new findings grouped by `(rule, file)` with `file:line` (up to 30
locations; `--json` has the full list), optional unused waivers, and a debt note.

### JSON report (check mode)

```json
{
  "tool": "impeccable-ui-check", "version": "1.0.0", "mode": "baseline",
  "scannedFiles": 265,
  "scope": {"roots": ["Polaris", "PolarisWidget"], "changedOnly": false, "base": null},
  "counts": {
    "total": 1337, "filesWithFindings": 66,
    "byRule": {"fixed-font-size": 894, "raw-color-literal": 130},
    "bySeverity": {"P1": 954, "P2": 265, "P3": 118}
  },
  "findings": [
    {"rule": "fixed-font-size", "severity": "P1", "advisory": false,
     "file": "Polaris/…swift", "line": 123, "column": 17, "message": "…"}
  ],
  "waived": 0,
  "waivers": {"directives": 0, "unusedRules": 0, "withoutReason": 0, "unknownRule": 0},
  "unusedWaivers": [],
  "baseline": {"file": "tools/ui_audit/baseline.json", "total": 1337, "reduced": 0},
  "newCount": 0,
  "newByRule": {},
  "newGroups": [],
  "exitCode": 0
}
```

`mode` is `baseline`, `strict`, `no-baseline`, or `update-baseline`. `newGroups` entries are
`{rule, file, baseline, current, excess, lines}`; a group exists only when `current > baseline`
for that `(rule, file)`. Because the baseline is count-based, **all current lines of an excess
group are listed** — the tool cannot know which specific line is the new one.

## Rules

`--list-rules` is the source of truth (and the same ids are used by
`docs/ui/IMPECCABLE_RULES.md`). Severity is the rule's default; `*` = advisory / review-only
(the finding is still counted and baselined, but treat it as a prompt to look, not a hard fail).

| Rule id | Sev | What it detects | Remediation |
|---|---|---|---|
| `raw-color-literal` | P2 | `Color(red:)`, `UIColor(red:)`, `Color(hex:)`, `UIColor(hex:)`, `Color(.sRGB)`/`.displayP3`, `Color(white:)`, `UIColor(white:)`, `displayP3Red:` outside the allowlist. | Use `AppleProColors` / `Theme` semantic tokens, or add the value to an allowlisted design-token file. |
| `fixed-font-size` | P1 | Literal `.font(.system(size: N…))` or `.font(.custom(…, size:/fixedSize: N))` on **text** receivers. `.system(size: N, relativeTo:)` is allowed. `Image(systemName:)` receivers are excluded (icon sizing). | Use a Dynamic Type text style or `.system(size: N, relativeTo: .body)`. |
| `animation-without-reduce-motion` | P1 | File uses an animation API (`withAnimation`, `.animation(`, `.transition(`, `repeatForever`, `.symbolEffect(`, `.phaseAnimator(`, `.keyframeAnimator(`, `.contentTransition(`) but never reads `accessibilityReduceMotion` in code. **Once per file**, at the first animation site. | Read `@Environment(\.accessibilityReduceMotion)` and gate/replace the animation. |
| `icon-button-unlabeled` | P1 | `Button` whose label closure has `Image(systemName:)` and no visible text, and no `accessibilityLabel` in the label block or trailing modifier chain. | Add `.accessibilityLabel("…")` to the Button or its Image; keep a ≥44 pt hit area. |
| `gradient-text` | P2 | `.foregroundStyle(...)` / `.foregroundColor(...)` whose argument mentions a gradient (`LinearGradient`, `.linearGradient`, `brandGradient`, …). | Use a solid semantic text color. |
| `colored-glow-shadow` | P2 | `.shadow(color: …)` where the color expression is not a neutral shadow (black/white/clear/`Theme.cardShadow`/`Theme.ink`/gray/secondary), including ternaries with a colored branch. | Use a neutral shadow or remove the glow. |
| `repeat-forever` | P2 | Any `repeatForever` in code (animation that never settles). | Bound it and gate it on Reduce Motion. |
| `on-tap-gesture` | P2* | `.onTapGesture` — tappable view without Button semantics. | Prefer `Button`; otherwise add accessibility traits/actions and a 44 pt target. |
| `tiny-text` | P2 | Literal **text** font size `< 11` pt (same `Image(systemName:)` exclusion as `fixed-font-size`). Overlaps `fixed-font-size` by design. | Use a Dynamic Type caption style or ≥11 pt. |
| `line-limit-one` | P3* | `.lineLimit(1)` (truncation risk for localized copy). | Confirm the longest copy fits; allow wrapping / `.minimumScaleFactor` where acceptable. |
| `emoji-as-icon` | P2* | Emoji character (or `\u{…}` escape) inside a `Text(...)` literal or `Image(systemName:)` literal. | Use an SF Symbol with an `accessibilityLabel`. |
| `waiver-without-reason` | P2 | `impeccable-disable…` waiver without `: <reason>`; the waiver is ignored. | Add a specific reason. |
| `waiver-unknown-rule` | P2 | Waiver names a rule id that is not in `--list-rules`; that rule is not suppressed. | Use a valid rule id. |

The last two are **waiver hygiene** meta rules; they cannot themselves be waived. They are
counted and baselined like any finding.

### Raw-color allowlist

Data-driven in `RAW_COLOR_ALLOWLIST` in `impeccable_ui_check.py` (pattern + reason; shown by
`--list-rules`). The allowlist applies **only** to `raw-color-literal` — design-token files are
still checked for the other rules.

| Pattern | Why |
|---|---|
| `Polaris/Customizations/Design/**` | Apple Pro / Aurora Blue design tokens and shared surfaces (`AppleProPalette`, `AppleProColors`, `AppleProSurfaces`, …). |
| `Polaris/Core/Design/**` | Shared design-system components and token definitions (`AppleUI`, Bento tokens, `Motion`, …). |
| `Polaris/Core/Theme.swift` | Legacy semantic `Theme` facade that resolves to ApplePro / system tokens. |
| `Polaris/Core/Personalization/VehicleTheme.swift` | Vehicle theme presets — this file *is* the theme data. |
| `Polaris/Branding/**` | Brand marks, launch animation, brand-owned colors. |
| `PolarisWidget/AppleProWidgetStyle.swift` | Widget-side shared token mapping. |
| `Polaris/Core/AppearanceStore.swift` | Appearance persistence; resolves theme colors once. |
| `Polaris/Features/Map/MapAppearance.swift` | MapKit basemap palette — map canvas colors are not app chrome and cannot use SwiftUI tokens. |
| `Polaris/Features/Ride/ReplayMap.swift` | Map / data-viz palette — speed-segment gradient, route pins, map markers. |

Changing the allowlist is a reviewed policy change: update the list, this table, and regenerate
the baseline with justification. Do not add a view file to the allowlist to hide a finding; use
a waiver with a reason for a one-off.

### Rule details and calibration notes

* **`fixed-font-size` receiver inference.** A lightweight backwards walk over the modifier chain
  classifies the receiver of `.font(`. `Image(systemName:)` (through any number of modifiers) is
  treated as an icon and excluded; `Text`, `Label`, `TextField`, `Toggle`, `Button`, etc. are
  text. Unknown receivers (e.g. a helper variable or closure) default to **text** and are
  flagged. On the current repo: **1157** `.font(.system(size:` occurrences → **1131** literal →
  **894** text findings + **237** `Image` receivers excluded; **26** non-literal sizes (e.g.
  `size: size * 0.44`, `size: iconSize`) are skipped. `.font(.custom(` count: 0.
* **`animation-without-reduce-motion` is file-level.** It cannot prove a specific animation is
  unguarded; a shared wrapper that reads `accessibilityReduceMotion` in another file will not
  be seen. Treat it as a review flag. On the current repo: 37 files use animation APIs, 1
  (`Polaris/Customizations/Design/BentoMainTabBar.swift`) reads `accessibilityReduceMotion`
  → **36** findings.
* **`icon-button-unlabeled`** matches SwiftUI brace/paren structure, not a regex on the line.
  It understands `Button { action } label: { … }`, `Button(action:) { … }`,
  `Button(role:) { action } label: { … }`, `Button(intent:) { … }`, `Button(action:, label:)`
  and titled `Button("Title") { … }`. A label block that contains `Text`/`Label`, text-bearing
  arguments (`title:`, `name:`, `subtitle:`, …) or string literals outside `Image(systemName:)`
  is treated as text-bearing (this is what keeps helper rows like
  `DashboardReferenceRow(title: "CarPlay", …)` from being called icon-only). The trailing
  modifier chain after the Button is scanned for `.accessibilityLabel(...)`.
  On the current repo: **31** syntactic candidates → **7** text-bearing helper-row/preview
  labels excluded → **24** findings. It does not inspect `NavigationLink`, `Link`,
  `Menu`, `onTapGesture` or labels on ancestor containers.
* **`colored-glow-shadow`** classifies the `color:` argument structurally (strips
  `.opacity(...)`, outer parens, and top-level ternaries). Neutral bases are `.black`,
  `Color.black`, `.white`, `Color.white`, `.clear`, `Color.clear`, `Theme.cardShadow`,
  `Theme.ink`, `.gray`, `Color.gray`, `.secondary`, `Color.secondary`; everything else
  (e.g. `Theme.brand`, `accent`, `tint`, `color`, `Theme.green`) is colored. Current repo:
  58 `.shadow(` calls → 17 colored, 41 neutral.
* **`emoji-as-icon`** looks at emoji code points (and `\u{…}` escapes) only inside
  `Text(...)` / `Image(systemName:)` literals. Comments, log strings and other literals are
  ignored. Current repo: 1 finding (`ChargerDetailView.swift:858`, a 🔒 in a `Text`).
* **`gradient-text`** is name-based (`gradient` substring in the foreground argument); a
  gradient passed through an opaque variable name would be missed. Current repo: 0.
* **`repeat-forever`**: 12 in code (a 13th grep hit is a comment). **`on-tap-gesture`**: 5.
  **`line-limit-one`**: 118. **`tiny-text`**: 100. **`emoji-as-icon`**: 1.

## Baseline and ratchet policy

`baseline.json` is a **count-based fingerprint**, not a list of line numbers:

```json
{
  "schemaVersion": 1,
  "tool": "impeccable-ui-check",
  "toolVersion": "1.0.0",
  "baseCommit": "626fc7b3f2e5606edfad75f85502986f1fde6cd4",
  "scannedFiles": 265,
  "total": 1337,
  "counts": [{"rule": "fixed-font-size", "file": "Polaris/…swift", "count": 3}],
  "byRule": {"fixed-font-size": 894},
  "bySeverity": {"P1": 954, "P2": 265, "P3": 118},
  "filesWithFindings": 66
}
```

* `counts` is sorted by `(rule, file)`; JSON keys are sorted; there are **no timestamps**, so
  regenerating at the same commit is byte-identical (tests assert this). `baseCommit` is the
  git `HEAD` when generated (`null` outside git).
* **Comparison:** for every `(rule, file)` in the current scan, `current > baseline` means new
  findings (`excess = current - baseline`). New keys (new file, new rule) start from 0.
  Fewer findings than baseline is a debt reduction: reported as `baseline.reduced`, never a
  failure. Line moves, blank-line shifts and formatting changes do not churn the baseline.
* **What is "new":** only the excess count. Since the baseline has no line identities, the
  human/JSON report lists all current lines of an excess group. The authoritative number is
  `newCount` / `newByRule`; do not read "which line" into it.
* **Count-based blind spot:** within the same `(rule, file)`, replacing one finding with
  another (same count) is not detected as new. The gate is a ratchet, not a diff review;
  reviewers still inspect the code diff. Use `--strict` or manual review for a fully clean
  file.
* A **renamed file** is a new path → its findings are new until the baseline is regenerated
  (with review). A **rule set change** may also make baseline keys stale; regenerate with
  justification in the PR description.
* **Do not raise the baseline or add a waiver to hide a new violation.** The baseline is a
  ratchet: it only goes down (or changes after a reviewed rule/allowlist change). New UI must
  be clean without baseline help.
* **Regenerate only with justification** (debt went down after fixes, a rule/allowlist change
  was reviewed, or an audited exception was accepted):
  ```bash
  python3 tools/ui_audit/impeccable_ui_check.py --update-baseline tools/ui_audit/baseline.json
  ```
  This is a **full scan**; the tool refuses `--paths`/`--changed`/`--base` with
  `--update-baseline` because a subset would silently drop debt. Review the `counts` diff in
  the PR: every increased/added entry needs a stated reason; most diffs should only remove
  entries. `--update-baseline` always exits 0 on success — never wire it into CI.
* Missing or malformed baseline → exit 1 with a message (fail closed).

## Waivers

Comment-only; **a reason is required**. Waived findings are excluded from counts, from the
baseline, and from `newCount`.

```swift
// impeccable-disable-next-line raw-color-literal: brand seed for the onboarding illustration
Text("…").foregroundStyle(Color(hex: 0x0B61B8))

Text("…").foregroundStyle(Color(hex: 0x0B61B8)) // impeccable-disable raw-color-literal: documented one-off
```

| Syntax | Target |
|---|---|
| `// impeccable-disable-next-line <rule>[, <rule>...]: <reason>` | The **immediately following line** (literal next line — a blank line in between does not count). |
| `// impeccable-disable <rule>[, <rule>...]: <reason>` | The **same line** (put it after the code). |

* `<rule>` is an exact id from `--list-rules`; multiple ids are comma-separated; `*` waives every
  rule on the target line. **Polaris policy is stricter than the checker**
  (`docs/ui/IMPECCABLE_RULES.md` §7): one waiver per rule, prefer `disable-next-line`, no `*`
  wildcard and no file/block waivers without owner approval. The checker accepts comma lists
  and `*` for tooling flexibility; code review follows the rulebook.
* Missing `: <reason>` → a `waiver-without-reason` finding and the waiver **does not suppress**
  anything. The checker only enforces that a reason is **present**; whether it is specific
  enough ("why no token + why safe") is a review/rulebook policy — `legacy`/`temporary` are
  still rejected in review. Unknown rule id → `waiver-unknown-rule` (known ids in the same
  waiver still apply). Waiver hygiene findings are not waivable.
* Directives are parsed only from `//` comments (never from strings, never from block comments).
* **Unused waivers:** a waiver rule id that suppressed nothing is "unused". Run with
  `--report-unused-ignores` to list them in the human summary; `--json` always includes
  `unusedWaivers`. Unused waivers are a **non-failing warning** (exit code is unaffected).
* Keep waivers narrow (one line, one rule) and put the justification in the PR description.
  A waiver is not a baseline; use the baseline only for pre-existing debt.
* Meta rule `waiver-*` findings cannot be waived.

## CI usage

The gate command is:

```bash
python3 tools/ui_audit/impeccable_ui_check.py --baseline tools/ui_audit/baseline.json
```

A CI step (workflow ownership is outside this directory; no workflow file was changed here):

```yaml
- name: SwiftUI static UI gate (Impeccable)
  run: python3 tools/ui_audit/impeccable_ui_check.py --baseline tools/ui_audit/baseline.json
```

* Exit 0 → no new findings; exit 2 → fail the job and read the `file:line` list; exit 1 → fail
  the job (tool/baseline error — do not swallow it).
* PR-scoped alternative: `--base "${{ github.event.pull_request.base.sha }}" --baseline
  tools/ui_audit/baseline.json` (scans only Swift files changed since the merge-base; still a
  ratchet against the same baseline). Add `--json` and store the report as a CI artifact if you
  want machine-readable detail.
* Do **not** run `--update-baseline` in CI. Baseline regeneration is a reviewed, human action.
* The static gate is necessary but not sufficient: new/changed UI still needs the manual
  Impeccable checklist and rendered evidence (default + dark + large Dynamic Type) where a
  runnable build exists. This tool cannot judge contrast, state coverage, hierarchy, copy or
  layout.

## Calibration snapshot — 2026-12-17, `626fc7b`

`python3 tools/ui_audit/impeccable_ui_check.py --baseline tools/ui_audit/baseline.json` → **exit
0**. Scanned **265** Swift files; **1337** findings in **66** files (P1 954 / P2 265 / P3 118).

| Rule | Sev | Count |
|---|---:|---:|
| `fixed-font-size` | P1 | 894 |
| `animation-without-reduce-motion` | P1 | 36 |
| `icon-button-unlabeled` | P1 | 24 |
| `raw-color-literal` | P2 | 130 |
| `tiny-text` | P2 | 100 |
| `colored-glow-shadow` | P2 | 17 |
| `repeat-forever` | P2 | 12 |
| `on-tap-gesture` | P2* | 5 |
| `emoji-as-icon` | P2* | 1 |
| `line-limit-one` | P3* | 118 |

`gradient-text` is 0; the three waiver-hygiene rules are 0 (there are no waivers today).

Notes on the numbers (vs. the Lead's recon, which was a rough grep):

* `.font(.system(size:` — **1157** matches (same as recon). Of those, **1131** are literal:
  **894** text findings (`fixed-font-size`) and **237** attached to `Image(systemName:)` (icon
  sizing, deliberately excluded). **26** are non-literal expressions and are skipped. A further
  **100** of the 894 are `< 11 pt` → `tiny-text` (overlapping by design).
* Raw colors — **254** matches after comment/string masking, **124** of them in allowlisted
  token files (21 of those are the map / data-viz palette files) → **130** findings in 25
  files. (The recon's ~194 was a raw grep count: 293 raw grep hits → 254 after masking → 130
  after the allowlist.) The bulk is `RideReplayView` (20), `LampDetailView` (13),
  `HeroStage` (8), `BMSOverlayCard` ×2 (14).
* Animation — **37** files use animation APIs; **1** (`BentoMainTabBar.swift`) reads
  `accessibilityReduceMotion` → **36** findings. (Recon's 38 included one more raw grep hit;
  `TimelineView` clock updates are deliberately **not** treated as animation.)
* Shadows — **58** `.shadow(` calls: **17** colored glow findings, **41** neutral.
* `repeatForever` — **12** in code (a 13th grep hit is a doc comment).
* Icon buttons — **31** syntactic candidates → **7** text-bearing helper-row/preview labels
  excluded → **24** findings. (Recon's ~29 was a regex heuristic that did not do brace matching
  or helper-row text detection.)
* `lineLimit(1)` 118; `onTapGesture` 5; emoji 1 (`ChargerDetailView.swift:858`); gradient text 0.

## Honest limits

This is a **static heuristic scanner**, not a Swift compiler, a renderer, or a substitute for
the visual/manual audit. It cannot see contrast, hierarchy, spacing, state coverage, copy,
dark mode rendering, VoiceOver order, 44 pt hit areas, or whether an animation actually looks
good.

* **Swift handling** is a lightweight lexer: it masks line/block (nested) comments, string
  literals (single-line, multiline, raw `#"…"#`, interpolation), and matches braces/parens on
  the masked code. It is not a full parser: no type checking, no macros, no generics, no
  cross-file analysis, no `#if` evaluation.
* **Receiver inference is local.** `.font(...)` on an `Image(systemName:)` chain is excluded;
  a font applied through a helper variable or function is treated as text (may flag an icon)
  or not seen at all (if there is no `.font(` call). A `Text` inside a helper view is not
  visible to the label analysis.
* **`animation-without-reduce-motion` is file-level** and cannot prove a specific animation is
  unguarded; a shared wrapper that handles Reduce Motion elsewhere is not seen. `TimelineView`
  clock ticks are not counted as animation. Review every hit.
* **`icon-button-unlabeled`** handles the common SwiftUI `Button` forms listed above. It does
  not inspect `NavigationLink`, `Link`, `Menu`, `onTapGesture`, or labels applied to an
  enclosing container; text-bearing helper rows are heuristically detected via text-ish
  arguments/strings (a custom view with only non-string title arguments could be misclassified).
  A button whose label is a variable containing `Image(systemName:)` is not detected.
* **`colored-glow-shadow`** classifies the color expression syntactically (neutral allowlist +
  ternary); a neutral-looking token that is actually colored (or a colored variable named
  `shadowColor`) can be misclassified. No opacity threshold is applied.
* **`gradient-text`** is name-based; an opaque gradient variable is missed. **`emoji-as-icon`**
  uses Unicode ranges and only looks inside `Text(...)` / `Image(systemName:)`; an emoji in a
  `Button("…")` title or a custom view is missed.
* **`tiny-text` / `line-limit-one` / `on-tap-gesture` / `emoji-as-icon`** are review aids
  (`*`), not automatic failures of the design rules. `lineLimit(1)` in particular is often
  intentional; `tiny-text` overlaps `fixed-font-size`.
* **Raw-color allowlist** is directory-wide for design-token directories; a raw literal in
  those files is not flagged (they are token sources and are audited manually). `--paths` can
  scan files outside `Polaris/`/`PolarisWidget/` but `Polaris/ThirdParty/**` stays excluded.
* **`--changed`/`--base`** use git merge-base + working tree + untracked files; a shallow
  clone without the merge-base fails (exit 1). Renames look like new files. Deleted files are
  ignored. `--base` is not a substitute for the full gate when the baseline has drifted.
* **Count-based baseline**: line moves are stable, but the tool cannot point at the *new* line
  within an excess group (it lists all current lines of that group), and a file rename / rule
  change needs a reviewed baseline update.
* **Not covered:** UIKit/AppKit/SceneKit/WebKit rendering code, assets, storyboards, widget
  timelines beyond Swift source patterns, runtime behavior, performance measurement.
* A green run means "no new findings under these heuristics vs. recorded debt" — not
  "UI-compliant".

## Adding or changing a rule

1. Add a `Rule(...)` to `RULES` in `impeccable_ui_check.py` with a kebab-case id, severity
   (`P1`/`P2`/`P3`), one-line description, remediation, and `advisory=True` if it is
   review-only. Update `docs/ui/IMPECCABLE_RULES.md` (owned by the rulebook author) and this
   README's table.
2. Add a detector using the masked `Source` (`src.code`), returning `Finding`s via
   `_finding(rule, src, index, message)`; call it from `scan_source`.
3. Add tests (clean case, positive case, false-positive guard, waiver) under `tests/`.
4. Regenerate the baseline **with justification** (new rule ⇒ new debt entries are expected;
   state the reason in the PR).
5. Bump `TOOL_VERSION`; bump `SCHEMA_VERSION` only if the baseline/JSON structure changes.

## Maintenance

* Tool version: `1.0.0`; baseline schema: `1`.
* The rule IDs and CLI contract are cited by `docs/ui/IMPECCABLE_RULES.md` and `AGENTS.md`
  ("Static gate before claiming a UI change is done"). Treat them as a public interface.
* This directory owns only the checker, its baseline, tests and this README. No Swift source,
  docs, or workflows were changed by the tooling task.
