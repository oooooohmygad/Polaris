#!/usr/bin/env python3
"""Offline regression tests for Polaris first-party DashCanvas themes and overlay injector."""
import tempfile
import unittest
from pathlib import Path

from apply_polaris_themes import THEMES_DIR, apply


class PolarisThemeOverlayTests(unittest.TestCase):
    def test_spiderpop_theme_is_platform_portable(self):
        src = (THEMES_DIR / "SpiderPopTheme.swift").read_text(encoding="utf-8")
        for forbidden in ("import UIKit", "import SwiftUI", "import AppKit", "import CoreGraphics", "import CoreText"):
            self.assertNotIn(forbidden, src, f"Theme must stay DashCanvas-portable: found {forbidden}")
        for required in (
            "// id: spiderpop",
            "// swiftCase: spiderPop",
            "// entry: drawSpiderPopTheme",
            "// nitroEntry: drawSpiderPopNitroEffect",
            "public func drawSpiderPopTheme(",
            "public func drawSpiderPopNitroEffect(",
            "public func resolveSpiderPopModeTheme(",
        ):
            self.assertIn(required, src)

    def test_overlay_applies_cleanly_and_is_idempotent(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            core = root / "Sources" / "NinebotDashCore"
            (core / "Themes").mkdir(parents=True)

            (core / "Themes" / "DashCanvas.swift").write_text(
                "public protocol DashCanvas: AnyObject {\n"
                "    /// Draws the active custom wallpaper full-bleed inside `rect` with bounded AspectFill pan/zoom.\n"
                "    func drawCustomWallpaper(rect: DashRect)\n"
                "}\n"
                "public extension DashCanvas {\n"
                "    func drawCustomWallpaper(rect: DashRect) {}\n"
                "}\n",
                encoding="utf-8",
            )
            (core / "DashboardRenderer.swift").write_text(
                "final class CoreGraphicsDashCanvas {\n"
                "            let needsZeehoViewport = (screenProfile.id == DashScreenProfile.zeehoSixTwoInch.id)\n"
                "            let needsLegacyViewport = !needsZeehoViewport && !theme.capabilities.isReactiveLayout\n"
                "    // MARK: - Conversions\n"
                "}\n",
                encoding="utf-8",
            )
            (core / "GeneratedThemeRegistry.swift").write_text(
                'public enum DashboardTheme: String {\n'
                '    case cyberSport = "cyber"\n'
                '        case .cyberSport: return .official\n'
                '        case .cyberSport: return false\n'
                '        case .cyberSport: return ThemeCapabilities()\n'
                '        case .cyberSport: return ThemeCompatibility()\n'
                '        case .cyberSport: return [.scifi, .racing]\n'
                '        case .cyberSport: return "运动霓虹"\n'
                '        case .cyberSport: return "霓虹圆弧"\n'
                '        case .cyberSport: return "双弧速度表 · 响应式导航 · 功率G值一体"\n'
                '        case .cyberSport: return "赛博霓虹车机风格"\n'
                '        case .cyberSport: return "@Fancy"\n'
                '        case .cyberSport: return "https://github.com/zyfzsi"\n'
                '    case .cyberSport: drawCyberSportTheme(canvas: canvas, powerFX: powerFX, reactiveFX: reactiveFX, s: snapshot)\n'
                '    case .cyberSport: drawDefaultNitroEffect(canvas: canvas, ctx: ctx)\n'
                '}\n',
                encoding="utf-8",
            )

            apply(root)
            # Second call must remain idempotent
            apply(root)

            self.assertTrue((core / "Themes" / "SpiderPopTheme.swift").is_file())
            canvas = (core / "Themes" / "DashCanvas.swift").read_text(encoding="utf-8")
            self.assertEqual(canvas.count("func drawHalftoneText("), 2)
            self.assertEqual(canvas.count("func drawRotatedText("), 2)

            renderer = (core / "DashboardRenderer.swift").read_text(encoding="utf-8")
            self.assertEqual(renderer.count("func drawHalftoneText("), 1)
            self.assertIn("&& theme != .spiderPop", renderer)

            reg = (core / "GeneratedThemeRegistry.swift").read_text(encoding="utf-8")
            self.assertEqual(reg.count('case spiderPop = "spiderpop"'), 1)
            self.assertIn("drawSpiderPopTheme(", reg)
            self.assertIn("drawSpiderPopNitroEffect(", reg)


if __name__ == "__main__":
    unittest.main()
