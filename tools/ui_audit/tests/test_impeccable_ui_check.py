#!/usr/bin/env python3
"""Tests for tools/ui_audit/impeccable_ui_check.py.

Run from the repository root:

    python3 -m unittest discover -s tools/ui_audit/tests -v

The suite uses temporary fixture repositories; it never reads or writes the real
Polaris sources (except the CLI's own `--list-rules` catalog).
"""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

TESTS_DIR = Path(__file__).resolve().parent
TOOL_DIR = TESTS_DIR.parent
SCRIPT = TOOL_DIR / "impeccable_ui_check.py"
sys.path.insert(0, str(TOOL_DIR))

import impeccable_ui_check as checker  # noqa: E402


def dedent(text: str) -> str:
    return textwrap.dedent(text).lstrip("\n")


class FixtureCase(unittest.TestCase):
    """Base class with a throwaway scan root and CLI helpers."""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    # -- fixture helpers -------------------------------------------------------------
    def write(self, rel: str, content: str) -> Path:
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(dedent(content), encoding="utf-8")
        return path

    def run_cli(self, *args: str, cwd: Path | None = None) -> subprocess.CompletedProcess:
        return subprocess.run(
            [sys.executable, str(SCRIPT), *args],
            cwd=str(cwd or self.root),
            capture_output=True,
            text=True,
        )

    def scan_json(self, *args: str, cwd: Path | None = None):
        proc = self.run_cli("--json", *args, cwd=cwd)
        try:
            payload = json.loads(proc.stdout)
        except json.JSONDecodeError as exc:  # pragma: no cover - diagnostic aid
            self.fail(f"stdout was not JSON: {exc}\nstdout={proc.stdout!r}\nstderr={proc.stderr!r}")
        return proc, payload

    def rules_of(self, payload: dict) -> dict[str, int]:
        return payload["counts"]["byRule"]

    def git(self, *args: str) -> None:
        proc = subprocess.run(
            ["git", "-C", str(self.root), *args], capture_output=True, text=True
        )
        if proc.returncode != 0:
            self.fail(f"git {' '.join(args)} failed: {proc.stderr}")


# ======================================================================================
# 1. Clean fixture / baseline sanity
# ======================================================================================


class CleanFixtureTests(FixtureCase):
    def test_clean_fixture_exits_zero_with_no_findings(self):
        self.write(
            "Polaris/Features/Clean.swift",
            '''
            import SwiftUI

            struct Clean: View {
                @Environment(\\.accessibilityReduceMotion) private var reduceMotion
                var body: some View {
                    Text("Hello").font(.body).foregroundStyle(Theme.label)
                    Button { close() } label: {
                        Image(systemName: "xmark")
                            .accessibilityLabel("Close")
                    }
                }
            }
            ''',
        )
        proc, payload = self.scan_json()
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(payload["counts"]["total"], 0)
        self.assertEqual(payload["scannedFiles"], 1)
        self.assertEqual(payload["mode"], "no-baseline")
        self.assertEqual(payload["exitCode"], 0)

    def test_no_swift_sources_is_a_tool_error(self):
        proc = self.run_cli()
        self.assertEqual(proc.returncode, 1)
        self.assertIn("no Polaris/ or PolarisWidget/", proc.stderr)

    def test_bad_root_is_a_tool_error(self):
        proc = self.run_cli("--root", str(self.root / "does-not-exist"))
        self.assertEqual(proc.returncode, 1)


# ======================================================================================
# 2. Per-rule detection
# ======================================================================================


class RawColorRuleTests(FixtureCase):
    def test_all_raw_color_forms_are_detected(self):
        self.write(
            "Polaris/Features/Colors.swift",
            '''
            import SwiftUI
            struct Colors: View {
                var body: some View {
                    let a = Color(red: 1, green: 0, blue: 0)
                    let b = UIColor(red: 0.1, green: 0.2, blue: 0.3, alpha: 1)
                    let c = Color(hex: 0x123456)
                    let d = Color(.sRGB, red: 0.1, green: 0.2, blue: 0.3, opacity: 1)
                    let e = Color(white: 0.5)
                    let f = Color(uiColor: .systemRed)
                    let g = Color(hue: 0.5, saturation: 1, brightness: 1)
                    return Text("x")
                }
            }
            ''',
        )
        proc, payload = self.scan_json()
        self.assertEqual(proc.returncode, 2)
        findings = [f for f in payload["findings"] if f["rule"] == "raw-color-literal"]
        self.assertEqual(len(findings), 5)
        self.assertEqual([f["line"] for f in findings], [4, 5, 6, 7, 8])
        # semantic system colors and dynamic hue colors are not raw literals
        self.assertEqual(payload["counts"]["byRule"]["raw-color-literal"], 5)

    def test_allowlisted_token_files_are_not_flagged(self):
        allowed = [
            "Polaris/Customizations/Design/Palette.swift",
            "Polaris/Core/Design/AppleUI.swift",
            "Polaris/Core/Theme.swift",
            "Polaris/Core/Personalization/VehicleTheme.swift",
            "Polaris/Branding/Brand.swift",
            "PolarisWidget/AppleProWidgetStyle.swift",
            "Polaris/Core/AppearanceStore.swift",
            "Polaris/Features/Map/MapAppearance.swift",
            "Polaris/Features/Ride/ReplayMap.swift",
        ]
        for rel in allowed:
            self.write(rel, 'let c = Color(hex: 0x123456)\n')
        self.write("Polaris/Features/Map/Other.swift", 'let c = Color(hex: 0x123456)\n')
        proc, payload = self.scan_json()
        self.assertEqual(proc.returncode, 2)
        self.assertEqual(payload["counts"]["byRule"]["raw-color-literal"], 1)
        self.assertEqual(payload["findings"][0]["file"], "Polaris/Features/Map/Other.swift")

    def test_third_party_is_out_of_scope(self):
        self.write("Polaris/ThirdParty/BigInt/Thing.swift", 'let c = Color(red: 1, green: 0, blue: 0)\n')
        self.write("Polaris/Features/A.swift", 'let c = Color(red: 1, green: 0, blue: 0)\n')
        proc, payload = self.scan_json()
        self.assertEqual(payload["scannedFiles"], 1)
        self.assertEqual(payload["counts"]["total"], 1)

    def test_project_yml_excluded_pinned_files_are_out_of_scope(self):
        for rel in (
            "Polaris/Features/Mirror/MirrorView.swift",
            "Polaris/Features/Mirror/MirrorView+Settings.swift",
            "Polaris/Features/Mirror/BMSOverlayCard.swift",
            "Polaris/Core/CarPlayMirror/CPVideoTranscoder.swift",
            "Polaris/Features/Device/BLE/HuangjinProtocol.swift",
        ):
            self.write(rel, 'let c = Color(red: 1, green: 0, blue: 0)\n')
        self.write("Polaris/Features/A.swift", 'let c = Color(red: 1, green: 0, blue: 0)\n')
        proc, payload = self.scan_json()
        self.assertEqual(payload["scannedFiles"], 1)
        self.assertEqual(payload["counts"]["total"], 1)
        self.assertIn("Polaris/Features/Mirror/MirrorView.swift", payload["excluded"])


class FixedFontSizeRuleTests(FixtureCase):
    def test_text_fonts_are_flagged_and_icons_are_excluded(self):
        self.write(
            "Polaris/Features/Fonts.swift",
            '''
            import SwiftUI
            struct Fonts: View {
                var body: some View {
                    Text("A").font(.system(size: 13))
                    Text("B").font(.custom("Avenir", size: 14))
                    Text("C").scaledFont(13)
                    Text("D").font(.body)
                    Text("E").font(.system(size: someValue))
                    Image(systemName: "xmark").font(.system(size: 20))
                    Image(systemName: "checkmark").foregroundStyle(.red).font(.system(size: 18, weight: .bold))
                    Image(systemName: "star").resizable().font(.system(size: 17))
                    Label("L", systemImage: "star").font(.system(size: 12))
                    Text("F").font(.system(size: 13, weight: .semibold, design: .rounded))
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        fixed = [f for f in payload["findings"] if f["rule"] == "fixed-font-size"]
        # Text A, Text B, Label, Text F. Image receivers and relativeTo/non-literal are excluded.
        self.assertEqual(len(fixed), 4)
        self.assertEqual([f["line"] for f in fixed], [4, 5, 12, 13])

    def test_tiny_text_uses_same_receiver_exclusion(self):
        self.write(
            "Polaris/Features/Tiny.swift",
            '''
            import SwiftUI
            struct Tiny: View {
                var body: some View {
                    Text("a").font(.system(size: 10))
                    Text("b").font(.system(size: 10.5))
                    Text("c").font(.system(size: 11))
                    Text("d").font(.system(size: 9))
                    Image(systemName: "xmark").font(.system(size: 9))
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        tiny = [f for f in payload["findings"] if f["rule"] == "tiny-text"]
        self.assertEqual(len(tiny), 3)
        self.assertEqual([f["line"] for f in tiny], [4, 5, 7])
        self.assertEqual(payload["counts"]["byRule"]["fixed-font-size"], 4)

    def test_scaled_font_is_dynamic_type_aware_but_still_checks_tiny_text(self):
        self.write(
            "Polaris/Features/Scaled.swift",
            '''
            import SwiftUI
            struct Scaled: View {
                var body: some View {
                    Text("a").scaledFont(13, weight: .semibold)
                    Text("b").scaledFont(10, weight: .bold, design: .rounded)
                    Text("c").scaledFont(10.5)
                    Text("d").scaledFont(11)
                    Image(systemName: "xmark").font(.system(size: 9))
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        self.assertNotIn("fixed-font-size", payload["counts"]["byRule"])
        tiny = [f for f in payload["findings"] if f["rule"] == "tiny-text"]
        self.assertEqual([f["line"] for f in tiny], [5, 6])

    def test_custom_fixed_size_and_fixedSize_label(self):
        self.write(
            "Polaris/Features/Custom.swift",
            '''
            import SwiftUI
            struct Custom: View {
                var body: some View {
                    Text("a").font(.custom("Avenir", fixedSize: 13))
                    Text("b").font(.custom("Avenir", size: 13, relativeTo: .body))
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        self.assertEqual(payload["counts"]["byRule"].get("fixed-font-size"), 1)


class AnimationRuleTests(FixtureCase):
    def test_file_level_animation_without_reduce_motion_is_reported_once(self):
        self.write(
            "Polaris/Features/Animated.swift",
            '''
            import SwiftUI
            struct Animated: View {
                @State private var on = false
                var body: some View {
                    Text("x")
                        .opacity(on ? 1 : 0)
                        .animation(.easeInOut, value: on)
                        .onAppear { withAnimation { on = true } }
                        .transition(.opacity)
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        anim = [f for f in payload["findings"] if f["rule"] == "animation-without-reduce-motion"]
        self.assertEqual(len(anim), 1)  # once per file even with 3 animation APIs
        self.assertEqual(anim[0]["line"], 7)
        self.assertIn("3 animation site(s)", anim[0]["message"])

    def test_reduce_motion_in_code_suppresses_the_file_level_rule(self):
        self.write(
            "Polaris/Features/Gated.swift",
            '''
            import SwiftUI
            struct Gated: View {
                @Environment(\\.accessibilityReduceMotion) private var reduceMotion
                @State private var on = false
                var body: some View {
                    Text("x").animation(.easeInOut, value: on)
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        self.assertNotIn("animation-without-reduce-motion", payload["counts"]["byRule"])

    def test_reduce_motion_only_in_comment_does_not_suppress(self):
        self.write(
            "Polaris/Features/CommentOnly.swift",
            '''
            import SwiftUI
            // TODO: respect accessibilityReduceMotion
            struct CommentOnly: View {
                @State private var on = false
                var body: some View {
                    Text("x").animation(.easeInOut, value: on)
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        self.assertEqual(payload["counts"]["byRule"]["animation-without-reduce-motion"], 1)

    def test_symbol_effect_and_transition_count_as_animation_apis(self):
        self.write(
            "Polaris/Features/Symbol.swift",
            '''
            import SwiftUI
            struct Symbol: View {
                var body: some View {
                    Image(systemName: "star").symbolEffect(.pulse)
                    Text("x").transition(.opacity)
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        self.assertEqual(payload["counts"]["byRule"]["animation-without-reduce-motion"], 1)


class IconButtonRuleTests(FixtureCase):
    def test_icon_only_buttons_need_accessibility_labels(self):
        self.write(
            "Polaris/Features/Buttons.swift",
            '''
            import SwiftUI
            struct Buttons: View {
                var body: some View {
                    Button { go() } label: { Image(systemName: "xmark") }
                    Button(action: go) { Image(systemName: "chevron.left") }
                    Button { go() } label: { Image(systemName: "xmark") }.accessibilityLabel("Close")
                    Button { go() } label: { Image(systemName: "xmark").accessibilityLabel("Close") }
                    Button { go() } label: { Label("Close", systemImage: "xmark") }
                    Button { go() } label: { VStack { Image(systemName: "xmark"); Text("Close") } }
                    Button("Close") { go() }
                    Button(role: .destructive) { go() } label: { Image(systemName: "trash") }
                    Button(action: go) { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("Close")
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        found = [f for f in payload["findings"] if f["rule"] == "icon-button-unlabeled"]
        self.assertEqual([f["line"] for f in found], [4, 5, 11])
        self.assertEqual(len(found), 3)

    def test_helper_row_with_text_is_not_icon_only(self):
        self.write(
            "Polaris/Features/HelperRow.swift",
            '''
            import SwiftUI
            struct HelperRow: View {
                var body: some View {
                    Button { go() } label: {
                        DashboardReferenceRow(title: "CarPlay", subtitle: "x", symbol: "airplayvideo") {
                            Image(systemName: "chevron.right")
                        }
                    }
                    Button { go() } label: { themeTile(selected: true, name: "默认") { Image(systemName: "circle.slash") } }
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        self.assertNotIn("icon-button-unlabeled", payload["counts"]["byRule"])

    def test_string_with_brace_in_trailing_label_does_not_break_chain(self):
        self.write(
            "Polaris/Features/BraceLabel.swift",
            '''
            import SwiftUI
            struct BraceLabel: View {
                var body: some View {
                    Button { go() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Close } window")
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        self.assertNotIn("icon-button-unlabeled", payload["counts"]["byRule"])


class GradientTextRuleTests(FixtureCase):
    def test_gradient_foreground_is_detected(self):
        self.write(
            "Polaris/Features/Gradient.swift",
            '''
            import SwiftUI
            struct Gradient: View {
                var body: some View {
                    Text("Hi").foregroundStyle(LinearGradient(colors: [.red, .blue], startPoint: .top, endPoint: .bottom))
                    Text("Hi").foregroundStyle(Theme.label)
                    Text("Hi").foregroundStyle(.linearGradient(colors: [.red, .blue], startPoint: .top, endPoint: .bottom))
                    Text("Hi").foregroundColor(Color.red)
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        self.assertEqual(payload["counts"]["byRule"]["gradient-text"], 2)


class ColoredGlowShadowRuleTests(FixtureCase):
    def test_colored_shadow_is_flagged_and_neutral_is_not(self):
        self.write(
            "Polaris/Features/Shadows.swift",
            '''
            import SwiftUI
            struct Shadows: View {
                var body: some View {
                    RoundedRectangle(cornerRadius: 8).shadow(color: Theme.brand.opacity(0.4), radius: 8)
                    RoundedRectangle(cornerRadius: 8).shadow(color: Color.black.opacity(0.2), radius: 8)
                    RoundedRectangle(cornerRadius: 8).shadow(color: on ? Theme.green.opacity(0.4) : .clear, radius: 8)
                    RoundedRectangle(cornerRadius: 8).shadow(color: .black.opacity(0.2), radius: 4, x: 0, y: 2)
                    RoundedRectangle(cornerRadius: 8).shadow(color: Theme.cardShadow, radius: 4)
                    RoundedRectangle(cornerRadius: 8).shadow(radius: 4)
                    RoundedRectangle(cornerRadius: 8).shadow(color: Theme.ink.opacity(0.10), radius: 12)
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        found = [f for f in payload["findings"] if f["rule"] == "colored-glow-shadow"]
        self.assertEqual([f["line"] for f in found], [4, 6])


class MiscRuleTests(FixtureCase):
    def test_repeat_forever_on_tap_and_line_limit_one(self):
        self.write(
            "Polaris/Features/Misc.swift",
            '''
            import SwiftUI
            struct Misc: View {
                var body: some View {
                    Text("x").onTapGesture { print("x") }
                    Text("y").lineLimit(1)
                    Circle().animation(Animation.easeInOut(duration: 1).repeatForever(autoreverses: true), value: flag)
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        rules = payload["counts"]["byRule"]
        self.assertEqual(rules["repeat-forever"], 1)
        self.assertEqual(rules["on-tap-gesture"], 1)
        self.assertEqual(rules["line-limit-one"], 1)
        self.assertEqual(rules["animation-without-reduce-motion"], 1)

    def test_gated_repeat_forever_is_not_a_finding(self):
        self.write(
            "Polaris/Features/GatedRepeat.swift",
            '''
            import SwiftUI
            struct GatedRepeat: View {
                @State private var pulse = false
                var body: some View {
                    Circle()
                        .opacity(pulse ? 1 : 0.5)
                        .onAppear {
                            withAnimation(Motion.gated(Animation.easeInOut(duration: 1).repeatForever(autoreverses: true))) {
                                pulse = true
                            }
                        }
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        self.assertNotIn("repeat-forever", payload["counts"]["byRule"])
        self.assertNotIn("animation-without-reduce-motion", payload["counts"]["byRule"])

    def test_accessible_on_tap_gesture_is_not_a_finding(self):
        self.write(
            "Polaris/Features/AccessibleTap.swift",
            '''
            import SwiftUI
            struct AccessibleTap: View {
                var body: some View {
                    Text("open")
                        .onTapGesture { print("open") }
                        .accessibilityAddTraits(.isButton)
                    Text("dismiss")
                        .onTapGesture { hideKeyboard() }
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        self.assertNotIn("on-tap-gesture", payload["counts"]["byRule"])

    def test_emoji_as_icon(self):
        self.write(
            "Polaris/Features/Emoji.swift",
            '''
            import SwiftUI
            // Text("🚀 comment emoji")
            let sample = "🚀 not a view"
            struct Emoji: View {
                var body: some View {
                    Text("🔒 Locked")
                    Text("plain")
                    Image(systemName: "lock")
                    Image(systemName: "🚀")
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        found = [f for f in payload["findings"] if f["rule"] == "emoji-as-icon"]
        self.assertEqual([f["line"] for f in found], [6, 9])

    def test_advisory_flags_are_metadata_only(self):
        _, payload = self.scan_json("--list-rules")
        by_id = {r["id"]: r for r in payload["rules"]}
        for rule_id in ("line-limit-one", "on-tap-gesture", "emoji-as-icon"):
            self.assertTrue(by_id[rule_id]["advisory"], rule_id)
        for rule_id in ("fixed-font-size", "raw-color-literal", "icon-button-unlabeled"):
            self.assertFalse(by_id[rule_id]["advisory"], rule_id)


# ======================================================================================
# 3. Comment / string stripping and brace matching
# ======================================================================================


class MaskingTests(FixtureCase):
    def test_comments_and_strings_are_masked(self):
        text = dedent(
            '''
            import SwiftUI

            // Color(red: 1, green: 0, blue: 0) .font(.system(size: 9)) .onTapGesture { }
            /* Color(hex: 0x123456)
               /* nested Color(hex: 0x654321) */
               .shadow(color: Theme.brand.opacity(0.5), radius: 4) */
            let sample = "Color(red: 1, green: 0, blue: 0) .onTapGesture {}"
            let raw = #"Color(hex: 0xABCDEF) .repeatForever()"#
            let multi = """
            Color(hex: 0x111111)
            Text("🔒")
            """
            let interp = "prefix \\(foo("Color(hex: 0x222222)")) suffix"
            struct Clean: View {
                var body: some View {
                    Text("// not a comment, Color(hex: 0x333333)")
                }
            }
            '''
        )
        masked, comments, strings = checker.strip_swift(text)
        self.assertEqual(len(masked), len(text))
        self.assertEqual(masked.count("\n"), text.count("\n"))
        self.assertNotIn("Color(hex", masked)
        self.assertNotIn("Color(red", masked)
        self.assertNotIn("onTapGesture", masked)
        self.assertIn("Color(hex", text)
        self.assertGreaterEqual(len(comments), 2)
        self.assertGreaterEqual(len(strings), 4)
        self.assertEqual(checker.scan_source(checker.Source("Polaris/Features/Clean.swift", text)), [])

    def test_line_numbers_are_preserved_after_multiline_strings(self):
        self.write(
            "Polaris/Features/Lines.swift",
            '''
            import SwiftUI
            let multi = """
            line one
            """
            let c = Color(red: 1, green: 0, blue: 0)
            ''',
        )
        _, payload = self.scan_json()
        raw = [f for f in payload["findings"] if f["rule"] == "raw-color-literal"]
        self.assertEqual(len(raw), 1)
        self.assertEqual(raw[0]["line"], 5)
        self.assertEqual(raw[0]["column"], 9)

    def test_interpolated_strings_do_not_confuse_the_scanner(self):
        text = dedent(
            '''
            let s = "value: \\(items.map { "\\($0)" }.joined(separator: ", ")) end"
            let c = Color(red: 1, green: 0, blue: 0)
            '''
        )
        masked, _, _ = checker.strip_swift(text)
        self.assertNotIn("value:", masked)
        self.assertEqual(masked.count("Color(red"), 1)  # only the real code line remains
        src = checker.Source("Polaris/Features/Interp.swift", text)
        findings = checker.scan_source(src)
        self.assertEqual([(f.rule, f.line) for f in findings], [("raw-color-literal", 2)])


class ButtonBraceMatchingTests(FixtureCase):
    def test_nested_braces_inside_button_label_are_matched(self):
        self.write(
            "Polaris/Features/Nested.swift",
            '''
            import SwiftUI
            struct Nested: View {
                var body: some View {
                    Button {
                        if flag { action() }
                    } label: {
                        ZStack {
                            if flag {
                                Image(systemName: "xmark")
                            }
                        }
                    }
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        self.assertEqual(payload["counts"]["byRule"]["icon-button-unlabeled"], 1)

    def test_nested_text_after_nested_brace_means_not_icon_only(self):
        self.write(
            "Polaris/Features/NestedText.swift",
            '''
            import SwiftUI
            struct NestedText: View {
                var body: some View {
                    Button { action() } label: {
                        VStack {
                            Image(systemName: "xmark")
                            if flag { Text("Close") }
                        }
                    }
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        self.assertNotIn("icon-button-unlabeled", payload["counts"]["byRule"])

    def test_comment_with_brace_inside_label_does_not_end_the_block(self):
        self.write(
            "Polaris/Features/CommentBrace.swift",
            '''
            import SwiftUI
            struct CommentBrace: View {
                var body: some View {
                    Button { action() } label: {
                        Image(systemName: "xmark") /* } */
                    }
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        self.assertEqual(payload["counts"]["byRule"]["icon-button-unlabeled"], 1)

    def test_button_action_closures_with_nested_braces_are_not_the_label(self):
        self.write(
            "Polaris/Features/ActionBraces.swift",
            '''
            import SwiftUI
            struct ActionBraces: View {
                var body: some View {
                    Button(action: { if flag { action() } }) {
                        Image(systemName: "xmark")
                    }
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        self.assertEqual(payload["counts"]["byRule"]["icon-button-unlabeled"], 1)


# ======================================================================================
# 4. Waivers
# ======================================================================================


class WaiverTests(FixtureCase):
    def test_next_line_waiver_suppresses_and_is_counted_as_waived(self):
        self.write(
            "Polaris/Features/Waived.swift",
            '''
            import SwiftUI
            struct Waived: View {
                var body: some View {
                    // impeccable-disable-next-line raw-color-literal: brand seed for this demo
                    Text("x").foregroundStyle(Color(red: 1, green: 0, blue: 0))
                }
            }
            ''',
        )
        proc, payload = self.scan_json()
        self.assertEqual(proc.returncode, 0)
        self.assertEqual(payload["counts"]["total"], 0)
        self.assertEqual(payload["waived"], 1)
        self.assertEqual(payload["unusedWaivers"], [])

    def test_same_line_waiver_suppresses(self):
        self.write(
            "Polaris/Features/SameLine.swift",
            '''
            import SwiftUI
            struct SameLine: View {
                var body: some View {
                    Text("x").foregroundStyle(Color(red: 1, green: 0, blue: 0)) // impeccable-disable raw-color-literal: demo seed
                }
            }
            ''',
        )
        proc, payload = self.scan_json()
        self.assertEqual(proc.returncode, 0)
        self.assertEqual(payload["counts"]["total"], 0)
        self.assertEqual(payload["waived"], 1)

    def test_next_line_waiver_only_applies_to_the_immediately_following_line(self):
        self.write(
            "Polaris/Features/Gap.swift",
            '''
            import SwiftUI
            struct Gap: View {
                var body: some View {
                    // impeccable-disable-next-line raw-color-literal: should not reach past a blank line

                    Text("x").foregroundStyle(Color(red: 1, green: 0, blue: 0))
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        self.assertEqual(payload["counts"]["byRule"].get("raw-color-literal"), 1)
        self.assertEqual(payload["waived"], 0)
        self.assertEqual(len(payload["unusedWaivers"]), 1)

    def test_multiple_rules_and_wildcard(self):
        self.write(
            "Polaris/Features/Multi.swift",
            '''
            import SwiftUI
            struct Multi: View {
                var body: some View {
                    // impeccable-disable-next-line tiny-text, raw-color-literal: sample
                    Text("x").font(.system(size: 10)).foregroundStyle(Color(red: 1, green: 0, blue: 0))
                    // impeccable-disable-next-line *: generated fixture
                    Text("y").font(.system(size: 10)).foregroundStyle(Color(red: 1, green: 0, blue: 0))
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        self.assertEqual(payload["counts"]["byRule"], {"fixed-font-size": 1})
        self.assertEqual(payload["waived"], 5)
        self.assertEqual(payload["unusedWaivers"], [])

    def test_waiver_without_reason_is_reported_and_does_not_suppress(self):
        self.write(
            "Polaris/Features/NoReason.swift",
            '''
            import SwiftUI
            struct NoReason: View {
                var body: some View {
                    // impeccable-disable-next-line raw-color-literal
                    Text("x").foregroundStyle(Color(red: 1, green: 0, blue: 0))
                }
            }
            ''',
        )
        proc, payload = self.scan_json()
        self.assertEqual(proc.returncode, 2)
        self.assertEqual(payload["counts"]["byRule"]["waiver-without-reason"], 1)
        self.assertEqual(payload["counts"]["byRule"]["raw-color-literal"], 1)

    def test_unknown_rule_waiver_is_reported(self):
        self.write(
            "Polaris/Features/Unknown.swift",
            '''
            import SwiftUI
            struct Unknown: View {
                var body: some View {
                    // impeccable-disable-next-line raw-color: typo
                    Text("x").foregroundStyle(Color(red: 1, green: 0, blue: 0))
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        self.assertEqual(payload["counts"]["byRule"]["waiver-unknown-rule"], 1)
        self.assertEqual(payload["counts"]["byRule"]["raw-color-literal"], 1)

    def test_known_and_unknown_rules_in_one_waiver(self):
        self.write(
            "Polaris/Features/MixedWaiver.swift",
            '''
            import SwiftUI
            struct MixedWaiver: View {
                var body: some View {
                    // impeccable-disable-next-line raw-color-literal, nope: mixed
                    Text("x").foregroundStyle(Color(red: 1, green: 0, blue: 0))
                }
            }
            ''',
        )
        _, payload = self.scan_json()
        self.assertEqual(payload["counts"]["byRule"], {"waiver-unknown-rule": 1})

    def test_unused_waiver_reporting(self):
        self.write(
            "Polaris/Features/Unused.swift",
            '''
            import SwiftUI
            struct Unused: View {
                var body: some View {
                    // impeccable-disable-next-line raw-color-literal: not needed here
                    Text("clean")
                }
            }
            ''',
        )
        proc, payload = self.scan_json("--report-unused-ignores")
        self.assertEqual(proc.returncode, 0)
        self.assertEqual(len(payload["unusedWaivers"]), 1)
        self.assertEqual(payload["unusedWaivers"][0]["rule"], "raw-color-literal")
        self.assertEqual(payload["unusedWaivers"][0]["line"], 4)
        human = self.run_cli("--report-unused-ignores")
        self.assertIn("Unused waivers (1)", human.stdout)
        self.assertIn("raw-color-literal", human.stdout)
        # Without the flag the human summary stays quiet; JSON still carries the list.
        quiet = self.run_cli()
        self.assertNotIn("Unused waivers", quiet.stdout)
        self.assertIn("pass --report-unused-ignores", quiet.stdout)

    def test_waivers_are_applied_before_baseline_counts(self):
        self.write(
            "Polaris/Features/WaivedBaseline.swift",
            '''
            import SwiftUI
            struct WaivedBaseline: View {
                var body: some View {
                    Text("x").font(.system(size: 13))
                    // impeccable-disable-next-line raw-color-literal: demo
                    Text("y").foregroundStyle(Color(red: 1, green: 0, blue: 0))
                }
            }
            ''',
        )
        proc = self.run_cli("--update-baseline", "tools/ui_audit/baseline.json")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        baseline = json.loads((self.root / "tools/ui_audit/baseline.json").read_text())
        self.assertEqual(baseline["total"], 1)
        self.assertEqual(baseline["counts"], [{"rule": "fixed-font-size", "file": "Polaris/Features/WaivedBaseline.swift", "count": 1}])


# ======================================================================================
# 5. Baseline ratchet, round trip and exit codes
# ======================================================================================


class BaselineTests(FixtureCase):
    def _seed(self) -> None:
        self.write(
            "Polaris/Features/Baseline.swift",
            '''
            import SwiftUI
            struct Baseline: View {
                var body: some View {
                    Text("x").font(.system(size: 13))
                }
            }
            ''',
        )

    def test_update_baseline_then_clean_run_exits_zero(self):
        self._seed()
        proc = self.run_cli("--update-baseline", "tools/ui_audit/baseline.json")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        baseline_path = self.root / "tools/ui_audit/baseline.json"
        self.assertTrue(baseline_path.exists())

        proc, payload = self.scan_json("--baseline", "tools/ui_audit/baseline.json")
        self.assertEqual(proc.returncode, 0)
        self.assertEqual(payload["mode"], "baseline")
        self.assertEqual(payload["newCount"], 0)
        self.assertEqual(payload["baseline"]["total"], 1)
        self.assertEqual(payload["counts"]["total"], 1)

    def test_line_move_does_not_break_the_baseline(self):
        self._seed()
        self.run_cli("--update-baseline", "tools/ui_audit/baseline.json")
        # Insert blank lines above the finding: counts per (rule, file) stay identical.
        self.write(
            "Polaris/Features/Baseline.swift",
            '''
            import SwiftUI


            struct Baseline: View {
                var body: some View {
                    Text("x").font(.system(size: 13))
                }
            }
            ''',
        )
        proc, payload = self.scan_json("--baseline", "tools/ui_audit/baseline.json")
        self.assertEqual(proc.returncode, 0)
        self.assertEqual(payload["newCount"], 0)

    def test_new_finding_exits_two_and_is_listed_with_file_and_line(self):
        self._seed()
        self.run_cli("--update-baseline", "tools/ui_audit/baseline.json")
        self.write(
            "Polaris/Features/Baseline.swift",
            '''
            import SwiftUI
            struct Baseline: View {
                var body: some View {
                    Text("x").font(.system(size: 13))
                    Text("y").font(.system(size: 14))
                }
            }
            ''',
        )
        proc, payload = self.scan_json("--baseline", "tools/ui_audit/baseline.json")
        self.assertEqual(proc.returncode, 2)
        self.assertEqual(payload["newCount"], 1)
        self.assertEqual(payload["newByRule"], {"fixed-font-size": 1})
        group = payload["newGroups"][0]
        self.assertEqual(group["rule"], "fixed-font-size")
        self.assertEqual(group["file"], "Polaris/Features/Baseline.swift")
        self.assertEqual(group["baseline"], 1)
        self.assertEqual(group["current"], 2)
        self.assertEqual(group["excess"], 1)
        self.assertEqual(group["lines"], [4, 5])

        human = self.run_cli("--baseline", "tools/ui_audit/baseline.json")
        self.assertEqual(human.returncode, 2)
        self.assertIn("New findings over baseline (1)", human.stdout)
        self.assertIn("Polaris/Features/Baseline.swift:4", human.stdout)
        self.assertIn("Polaris/Features/Baseline.swift:5", human.stdout)

    def test_new_file_with_findings_is_all_new(self):
        self._seed()
        self.run_cli("--update-baseline", "tools/ui_audit/baseline.json")
        self.write("Polaris/Features/New.swift", 'let c = Color(hex: 0x123456)\n')
        proc, payload = self.scan_json("--baseline", "tools/ui_audit/baseline.json")
        self.assertEqual(proc.returncode, 2)
        self.assertEqual(payload["newCount"], 1)
        self.assertEqual(payload["newGroups"][0]["file"], "Polaris/Features/New.swift")

    def test_strict_ignores_the_baseline(self):
        self._seed()
        self.run_cli("--update-baseline", "tools/ui_audit/baseline.json")
        proc, payload = self.scan_json("--strict", "--baseline", "tools/ui_audit/baseline.json")
        self.assertEqual(proc.returncode, 2)
        self.assertEqual(payload["mode"], "strict")
        self.assertIsNone(payload["baseline"])
        self.assertEqual(payload["newCount"], payload["counts"]["total"])

    def test_update_baseline_is_deterministic_and_sorted(self):
        self.write(
            "Polaris/Features/Two.swift",
            '''
            import SwiftUI
            struct Two: View {
                var body: some View {
                    Text("a").font(.system(size: 13))
                    Text("b").lineLimit(1)
                }
            }
            ''',
        )
        self.write("Polaris/Core/One.swift", 'let c = Color(hex: 0x123456)\n')
        first = self.run_cli("--update-baseline", "tools/ui_audit/baseline.json")
        self.assertEqual(first.returncode, 0)
        path = self.root / "tools/ui_audit/baseline.json"
        bytes_one = path.read_bytes()
        second = self.run_cli("--update-baseline", "tools/ui_audit/baseline.json")
        self.assertEqual(second.returncode, 0)
        self.assertEqual(bytes_one, path.read_bytes())

        doc = json.loads(bytes_one)
        self.assertEqual(doc["schemaVersion"], checker.SCHEMA_VERSION)
        self.assertEqual(doc["tool"], "impeccable-ui-check")
        self.assertEqual(doc["toolVersion"], checker.TOOL_VERSION)
        self.assertEqual(doc["scannedFiles"], 2)
        self.assertEqual(doc["total"], sum(e["count"] for e in doc["counts"]))
        self.assertEqual(doc["total"], doc["byRule"].get("fixed-font-size", 0) + doc["byRule"].get("line-limit-one", 0) + doc["byRule"].get("raw-color-literal", 0))
        keys = [(e["rule"], e["file"]) for e in doc["counts"]]
        self.assertEqual(keys, sorted(keys))
        self.assertEqual(sum(doc["bySeverity"].values()), doc["total"])

    def test_update_baseline_refuses_subset_scans(self):
        self._seed()
        proc = self.run_cli("--update-baseline", "tools/ui_audit/baseline.json", "--paths", "Polaris/Features/Baseline.swift")
        self.assertEqual(proc.returncode, 1)
        self.assertIn("full scan", proc.stderr)
        self.assertFalse((self.root / "tools/ui_audit/baseline.json").exists())

    def test_invalid_baselines_are_tool_errors(self):
        self._seed()
        proc = self.run_cli("--baseline", "tools/ui_audit/nope.json")
        self.assertEqual(proc.returncode, 1)
        self.assertIn("baseline not found", proc.stderr)

        bad = self.root / "bad.json"
        bad.write_text("{not json", encoding="utf-8")
        proc = self.run_cli("--baseline", "bad.json")
        self.assertEqual(proc.returncode, 1)

        bad.write_text(json.dumps({"schemaVersion": 999, "counts": []}), encoding="utf-8")
        proc = self.run_cli("--baseline", "bad.json")
        self.assertEqual(proc.returncode, 1)

        bad.write_text(json.dumps({"schemaVersion": 1, "counts": "nope"}), encoding="utf-8")
        proc = self.run_cli("--baseline", "bad.json")
        self.assertEqual(proc.returncode, 1)

    def test_debt_reduction_is_reported_without_failing(self):
        self._seed()
        self.run_cli("--update-baseline", "tools/ui_audit/baseline.json")
        self.write("Polaris/Features/Baseline.swift", 'import SwiftUI\nlet ok = 1\n')
        proc, payload = self.scan_json("--baseline", "tools/ui_audit/baseline.json")
        self.assertEqual(proc.returncode, 0)
        self.assertEqual(payload["newCount"], 0)
        self.assertEqual(payload["baseline"]["reduced"], 1)


class ExitCodeAndCliTests(FixtureCase):
    def test_findings_without_baseline_exit_two(self):
        self.write("Polaris/Features/A.swift", 'let c = Color(hex: 0x123456)\n')
        proc, payload = self.scan_json()
        self.assertEqual(proc.returncode, 2)
        self.assertEqual(payload["mode"], "no-baseline")
        self.assertEqual(payload["exitCode"], 2)

    def test_usage_errors_exit_one_not_two(self):
        proc = self.run_cli("--definitely-not-a-flag")
        self.assertEqual(proc.returncode, 1)

    def test_list_rules_exits_zero_and_contains_every_rule(self):
        proc, payload = self.scan_json("--list-rules")
        self.assertEqual(proc.returncode, 0)
        ids = [r["id"] for r in payload["rules"]]
        expected = [
            "raw-color-literal",
            "fixed-font-size",
            "animation-without-reduce-motion",
            "icon-button-unlabeled",
            "gradient-text",
            "colored-glow-shadow",
            "repeat-forever",
            "on-tap-gesture",
            "tiny-text",
            "line-limit-one",
            "emoji-as-icon",
            "waiver-without-reason",
            "waiver-unknown-rule",
        ]
        self.assertEqual(ids, expected)
        for rule in payload["rules"]:
            self.assertIn(rule["severity"], ("P1", "P2", "P3"))
            self.assertTrue(rule["description"])
            self.assertTrue(rule["remediation"])
        patterns = {e["pattern"] for e in payload["rawColorAllowlist"]}
        self.assertIn("Polaris/Customizations/Design/**", patterns)
        self.assertIn("Polaris/Core/Design/**", patterns)
        self.assertIn("Polaris/Features/Map/MapAppearance.swift", patterns)

    def test_human_list_rules_mentions_all_ids(self):
        proc = self.run_cli("--list-rules")
        self.assertEqual(proc.returncode, 0)
        for rule in checker.RULES:
            self.assertIn(rule.id, proc.stdout)

    def test_json_is_deterministic(self):
        self.write(
            "Polaris/Features/Det.swift",
            '''
            import SwiftUI
            struct Det: View {
                var body: some View {
                    Text("a").font(.system(size: 13)).lineLimit(1)
                    Button { go() } label: { Image(systemName: "xmark") }
                }
            }
            ''',
        )
        one = self.run_cli("--json")
        two = self.run_cli("--json")
        self.assertEqual(one.stdout, two.stdout)
        self.assertEqual(one.returncode, two.returncode)

    def test_json_report_shape(self):
        self.write("Polaris/Features/Shape.swift", 'let c = Color(hex: 0x123456)\n')
        _, payload = self.scan_json()
        for key in (
            "tool",
            "version",
            "mode",
            "scannedFiles",
            "counts",
            "findings",
            "waived",
            "waivers",
            "unusedWaivers",
            "baseline",
            "newCount",
            "newByRule",
            "newGroups",
            "exitCode",
        ):
            self.assertIn(key, payload)
        self.assertEqual(payload["tool"], "impeccable-ui-check")
        self.assertEqual(payload["counts"]["total"], len(payload["findings"]))
        finding = payload["findings"][0]
        for key in ("rule", "severity", "advisory", "file", "line", "column", "message"):
            self.assertIn(key, finding)
        self.assertFalse(finding["file"].startswith("/"))

    def test_paths_scope_limits_the_scan(self):
        self.write("Polaris/Features/A.swift", 'let c = Color(hex: 0x123456)\n')
        self.write("Polaris/Core/B.swift", 'let c = Color(hex: 0x123456)\n')
        proc, payload = self.scan_json("--paths", "Polaris/Features")
        self.assertEqual(proc.returncode, 2)
        self.assertEqual(payload["scannedFiles"], 1)
        self.assertEqual(payload["findings"][0]["file"], "Polaris/Features/A.swift")

        proc, payload = self.scan_json("--paths", "Polaris/Features/A.swift", "Polaris/Core/B.swift")
        self.assertEqual(payload["scannedFiles"], 2)
        self.assertEqual(payload["counts"]["total"], 2)

        proc = self.run_cli("--paths", "Polaris/Nope")
        self.assertEqual(proc.returncode, 1)


# ======================================================================================
# 6. --changed / --base
# ======================================================================================


@unittest.skipUnless(
    subprocess.run(["git", "--version"], capture_output=True).returncode == 0,
    "git is required for --changed/--base tests",
)
class ChangedScopeTests(FixtureCase):
    def setUp(self) -> None:
        super().setUp()
        self.git("init", "-q")
        self.git("config", "user.name", "Audit Test")
        self.git("config", "user.email", "audit@example.com")
        self.git("config", "commit.gpgsign", "false")
        self.write(
            "Polaris/Features/One.swift",
            '''
            import SwiftUI
            struct One: View {
                var body: some View {
                    Text("ok")
                }
            }
            ''',
        )
        self.write("README.md", "fixture\n")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "initial")

    def test_changed_is_empty_after_a_clean_commit(self):
        proc, payload = self.scan_json("--changed")
        self.assertEqual(proc.returncode, 0)
        self.assertEqual(payload["scannedFiles"], 0)
        self.assertEqual(payload["counts"]["total"], 0)

    def test_changed_includes_modified_and_untracked_swift_files(self):
        self.write(
            "Polaris/Features/One.swift",
            '''
            import SwiftUI
            struct One: View {
                var body: some View {
                    Text("ok")
                    Text("new").font(.system(size: 13))
                }
            }
            ''',
        )
        self.write("Polaris/Features/Two.swift", 'let x = Color(hex: 0x123456)\n')
        self.write("README.md", "changed\n")
        proc, payload = self.scan_json("--changed")
        self.assertEqual(proc.returncode, 2)
        self.assertEqual(payload["scannedFiles"], 2)
        files = sorted(f["file"] for f in payload["findings"])
        self.assertEqual(files, ["Polaris/Features/One.swift", "Polaris/Features/Two.swift"])

    def test_changed_can_be_combined_with_paths(self):
        self.write("Polaris/Features/One.swift", 'let x = Color(hex: 0x123456)\n')
        self.write("Polaris/Features/Two.swift", 'let x = Color(hex: 0x123456)\n')
        proc, payload = self.scan_json("--changed", "--paths", "Polaris/Features/One.swift")
        self.assertEqual(payload["scannedFiles"], 1)
        self.assertEqual(payload["findings"][0]["file"], "Polaris/Features/One.swift")

    def test_base_scans_files_changed_since_merge_base(self):
        self.write(
            "Polaris/Features/One.swift",
            '''
            import SwiftUI
            struct One: View {
                var body: some View {
                    Text("ok")
                    Text("new").font(.system(size: 13))
                }
            }
            ''',
        )
        self.write("Polaris/Features/Two.swift", 'let x = Color(hex: 0x123456)\n')
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "change")
        proc, payload = self.scan_json("--base", "HEAD~1")
        self.assertEqual(proc.returncode, 2)
        self.assertEqual(payload["scannedFiles"], 2)
        self.assertEqual(sorted(f["file"] for f in payload["findings"]), ["Polaris/Features/One.swift", "Polaris/Features/Two.swift"])

    def test_invalid_base_ref_is_a_tool_error(self):
        proc = self.run_cli("--base", "not-a-real-ref")
        self.assertEqual(proc.returncode, 1)

    def test_changed_with_baseline_is_a_ratchet(self):
        self.run_cli("--update-baseline", "tools/ui_audit/baseline.json")
        self.write(
            "Polaris/Features/One.swift",
            '''
            import SwiftUI
            struct One: View {
                var body: some View {
                    Text("ok")
                    Text("new").font(.system(size: 13))
                }
            }
            ''',
        )
        proc, payload = self.scan_json("--changed", "--baseline", "tools/ui_audit/baseline.json")
        self.assertEqual(proc.returncode, 2)
        self.assertEqual(payload["newCount"], 1)
        self.assertEqual(payload["newGroups"][0]["file"], "Polaris/Features/One.swift")


if __name__ == "__main__":
    unittest.main(verbosity=2)
