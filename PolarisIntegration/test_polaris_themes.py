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

    def test_gear_mapping_p_e_x_s(self):
        src = (THEMES_DIR / "SpiderPopTheme.swift").read_text(encoding="utf-8")
        self.assertIn("public enum SpiderPopGearMap", src)
        self.assertIn("case 1: return (\"E\", \"ECO\", .eco)", src)
        self.assertIn("case 2: return (\"X\", \"STD\", .x)", src)
        self.assertIn("case 3, 4: return (\"S\", \"SPORT\", .sport)", src)
        # P must be derived from parked state, never a gear byte
        self.assertIn('up == "P" || up == "N"', src)
        self.assertIn("case x\n", src)

    def test_top_chrome_yields_to_global_weather_banner(self):
        """SpiderPop 顶中徽标与导航卡片顶部必须在天气预警横幅出现时让出顶部带（Spec §3.4）。

        横幅由渲染器在主题之后统一绘制，占 topInset 下方 clamp(H*0.096, 30, 52) 高的带；
        主题内容若留在该带内会被横幅盖住（用户反馈：提醒把主题内容盖住、只显示几秒）。
        """
        src = (THEMES_DIR / "SpiderPopTheme.swift").read_text(encoding="utf-8")
        # 1) 必须按上游同一版式公式算出横幅下缘，不能写死比例
        self.assertIn("private func spiderPopWeatherBannerBottom(_ sp: DashScreenProfile)", src)
        self.assertIn("let h = dClamp(sp.height * 0.096, 30.0, 52.0)", src)
        self.assertIn("return sp.topInset + dMax(6.0, h * 0.18) + h", src)
        # 2) 横幅可见期由上游统一 alpha 判定，主题不得自行再画第二条下雨提示
        self.assertIn("weatherAlertBannerAlpha(s: s) > 0.01", src)
        self.assertNotIn("drawWeatherAlertBanner(", src)
        # 3) 徽标与导航卡片顶部都要被推开到横幅带之外
        self.assertIn("stageRect.height * (bannerShowing ? 0.155 : 0.068)", src)
        self.assertIn(
            "dMax(stageRect.minY + stageRect.height * 0.08, bannerBandBottom + 6.0)",
            src,
        )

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
            controllers = core / "Controllers"
            controllers.mkdir(exist_ok=True)
            (controllers / "TelemetrySourceArbiter.swift").write_text(
                "        // Gear is strictly read from Ninebot vehicle BLE `DIS 0x01:0x09` — never from external motor controllers.\n"
                "        if ninebotConnected {\n"
                "            snap.vehicleGear = freshNinebot.gearReading\n"
                "        } else {\n"
                "            snap.vehicleGear = VehicleGearReading()\n"
                "        }\n",
                encoding="utf-8",
            )
            (controllers / "ExternalControllerBLEClient.swift").write_text(
                "    deinit {\n"
                "    private var reconnectWorkItem: DispatchWorkItem?\n"
                "    private func cancelTimers() {\n"
                "        watchdogTimer?.cancel()\n"
                "        watchdogTimer = nil\n"
                "        reconnectWorkItem?.cancel()\n"
                "        reconnectWorkItem = nil\n"
                "        cancelPendingBursts()\n"
                "    }\n"
                "            if enabled {\n"
                "                let hadPendingReconnect = (self.reconnectWorkItem != nil)\n"
                "                self.cancelTimers()\n"
                "                if self.userWantsConnection && !self.state.isConnected && hadPendingReconnect {\n"
                "                    self.deferredReconnectAfterStandby = true\n"
                "                }\n"
                "                if self.userWantsConnection {\n"
                "                    self.emitLog(\"未推流退入后台，外接控制器蓝牙已进入低功耗待机（暂停轮询与后台重连）\")\n"
                "                }\n"
                "            } else {\n"
                "                guard self.userWantsConnection else {\n"
                "                    self.deferredReconnectAfterStandby = false\n"
                "                    return\n"
                "                }\n"
                "                let now = self.uptimeProvider()\n",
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

            arb = (controllers / "TelemetrySourceArbiter.swift").read_text(encoding="utf-8")
            self.assertIn("VehicleGearReading.fromExternalControllerRaw(ctrlGear)", arb)
            self.assertEqual(arb.count("fromExternalControllerRaw(ctrlGear)"), 1)

            ctrl_client = (controllers / "ExternalControllerBLEClient.swift").read_text(encoding="utf-8")
            self.assertIn("private var standbyRecoveryTimer", ctrl_client)
            self.assertIn("startStandbyRecoveryTimerOnQueue()", ctrl_client)
            self.assertIn("后台待机低频兜底", ctrl_client)
            # Recovery timer must be independent from cancelTimers() (not cancelled there)
            self.assertNotIn("standbyRecoveryTimer?.cancel()\n        standbyRecoveryTimer = nil\n        cancelPendingBursts()", ctrl_client)


if __name__ == "__main__":
    unittest.main()
