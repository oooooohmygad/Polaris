#!/usr/bin/env python3
"""Inject Polaris first-party DashCanvas themes into a disposable NinebotDashCore checkout.

Keeps upstream LICENSE/NOTICE and all existing themes untouched; only adds
first-party Polaris themes and optional DashCanvas comic text primitives
(with default extension fallbacks).
"""
import shutil
from pathlib import Path

HERE = Path(__file__).resolve().parent
THEMES_DIR = HERE / "Themes"

DASH_CANVAS_EXT = """
    func drawHalftoneText(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        weight: DashFontWeight,
        fillColor: DashColor,
        dotColor: DashColor,
        strokeColor: DashColor,
        strokeWidth: Double,
        shadowColor: DashColor,
        shadowOffsetX: Double,
        shadowOffsetY: Double,
        glowColor: DashColor?,
        skew: Double,
        align: DashTextAlign,
        monoDigits: Bool,
        halftoneSplitFrac: Double,
        dotSpacing: Double,
        dotRadius: Double
    )
    func drawRotatedText(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        weight: DashFontWeight,
        color: DashColor,
        strokeColor: DashColor?,
        strokeWidthPercent: Double,
        angleDeg: Double,
        skew: Double
    )
"""

DASH_CANVAS_FALLBACKS = """
    func drawHalftoneText(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        weight: DashFontWeight,
        fillColor: DashColor,
        dotColor: DashColor,
        strokeColor: DashColor,
        strokeWidth: Double,
        shadowColor: DashColor,
        shadowOffsetX: Double,
        shadowOffsetY: Double,
        glowColor: DashColor?,
        skew: Double,
        align: DashTextAlign,
        monoDigits: Bool,
        halftoneSplitFrac: Double,
        dotSpacing: Double,
        dotRadius: Double
    ) {
        drawText(
            text: text,
            x: x + shadowOffsetX,
            y: y + shadowOffsetY,
            size: size,
            weight: weight,
            color: shadowColor,
            align: align,
            monoDigits: monoDigits,
            glowColor: glowColor,
            skew: skew
        )
        drawText(
            text: text,
            x: x,
            y: y,
            size: size,
            weight: weight,
            color: fillColor,
            align: align,
            monoDigits: monoDigits,
            glowColor: nil,
            skew: skew,
            strokeColor: strokeColor,
            strokeWidthPercent: -6.5
        )
    }

    func drawRotatedText(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        weight: DashFontWeight,
        color: DashColor,
        strokeColor: DashColor?,
        strokeWidthPercent: Double,
        angleDeg: Double,
        skew: Double
    ) {
        drawText(
            text: text,
            x: x,
            y: y,
            size: size,
            weight: weight,
            color: color,
            align: DashTextAlign.center,
            skew: skew,
            strokeColor: strokeColor,
            strokeWidthPercent: strokeWidthPercent
        )
    }
"""

CG_CANVAS_IMPL = """
    func drawHalftoneText(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        weight: DashFontWeight,
        fillColor: DashColor,
        dotColor: DashColor,
        strokeColor: DashColor,
        strokeWidth: Double,
        shadowColor: DashColor,
        shadowOffsetX: Double,
        shadowOffsetY: Double,
        glowColor: DashColor?,
        skew: Double,
        align: DashTextAlign,
        monoDigits: Bool,
        halftoneSplitFrac: Double,
        dotSpacing: Double,
        dotRadius: Double
    ) {
        let font = fontProvider.makeFont(size: CGFloat(size), weight: weight, monoDigits: monoDigits, design: currentFontDesign)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): cgColor(fillColor)
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &a, &d, &l))
        let cap = CTFontGetCapHeight(font)

        let x0: CGFloat
        switch align {
        case .left: x0 = CGFloat(x)
        case .center: x0 = CGFloat(x) - width * 0.5
        case .right: x0 = CGFloat(x) - width
        }
        let baseline = CGFloat(y) + cap * 0.5

        let glyphPath = CGMutablePath()
        for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            let runAttrs = CTRunGetAttributes(run) as NSDictionary
            guard let fontRef = runAttrs[kCTFontAttributeName as String] else { continue }
            let runFont = fontRef as! CTFont
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            for i in 0..<count {
                var t = CGAffineTransform(a: 1, b: 0, c: CGFloat(skew), d: -1, tx: x0 + positions[i].x, ty: baseline - positions[i].y)
                if let gp = CTFontCreatePathForGlyph(runFont, glyphs[i], &t) {
                    glyphPath.addPath(gp)
                }
            }
        }
        guard !glyphPath.isEmpty else { return }
        let bounds = glyphPath.boundingBoxOfPath

        // Pass 1: Outer neon aura glow
        if let glowColor {
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: scaledShadowBlur(22), color: cgColor(glowColor))
            ctx.addPath(glyphPath)
            ctx.setFillColor(cgColor(glowColor))
            ctx.fillPath()
            ctx.restoreGState()
        }

        // Pass 2: Hard offset comic pop-shadow (cyan/accent fill + crisp black border)
        ctx.saveGState()
        ctx.translateBy(x: CGFloat(shadowOffsetX), y: CGFloat(shadowOffsetY))
        ctx.addPath(glyphPath)
        ctx.setFillColor(cgColor(shadowColor))
        ctx.fillPath()
        ctx.addPath(glyphPath)
        ctx.setStrokeColor(cgColor(strokeColor))
        ctx.setLineWidth(CGFloat(strokeWidth * 1.15))
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()

        // Pass 3: Outer thick comic black outline (drawn behind fill so variable-font internal contours never appear)
        ctx.saveGState()
        ctx.addPath(glyphPath)
        ctx.setStrokeColor(cgColor(strokeColor))
        ctx.setLineWidth(CGFloat(strokeWidth * 1.90))
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()

        // Pass 4: Base paper-white fill + lower-half halftone dot matrix clipped strictly inside glyphs
        ctx.saveGState()
        ctx.addPath(glyphPath)
        ctx.clip()
        ctx.setFillColor(cgColor(fillColor))
        ctx.fill(bounds.insetBy(dx: -4, dy: -4))

        let splitY = bounds.minY + bounds.height * CGFloat(dClamp(halftoneSplitFrac, 0.15, 0.90))
        let step = max(3.5, CGFloat(dotSpacing))
        let baseR = max(1.0, CGFloat(dotRadius))
        ctx.setFillColor(cgColor(dotColor))
        var row = 0
        var py = splitY + baseR * 0.5
        while py <= bounds.maxY + step {
            let progress = max(0.0, min(1.0, (py - splitY) / max(1.0, bounds.maxY - splitY)))
            let r = baseR * (0.72 + 0.40 * progress)
            let offsetX = (row % 2 == 0) ? CGFloat(0) : (step * 0.5)
            var px = bounds.minX - step + offsetX
            while px <= bounds.maxX + step {
                ctx.fillEllipse(in: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2))
                px += step
            }
            py += step * 0.86
            row += 1
        }
        ctx.restoreGState()
    }

    func drawRotatedText(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        weight: DashFontWeight,
        color: DashColor,
        strokeColor: DashColor?,
        strokeWidthPercent: Double,
        angleDeg: Double,
        skew: Double
    ) {
        let font = fontProvider.makeFont(size: CGFloat(size), weight: weight, monoDigits: false, design: currentFontDesign)
        let fillAttrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): cgColor(color)
        ]
        let fillLine = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: fillAttrs))
        var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
        let lineWidth = CGFloat(CTLineGetTypographicBounds(fillLine, &a, &d, &l))
        let capHeight = CTFontGetCapHeight(font)

        ctx.saveGState()
        ctx.translateBy(x: CGFloat(x), y: CGFloat(y))
        if angleDeg != 0.0 {
            ctx.rotate(by: CGFloat(angleDeg * .pi / 180.0))
        }
        ctx.textMatrix = CGAffineTransform(a: 1, b: 0, c: CGFloat(skew), d: -1, tx: 0, ty: 0)

        // Two-pass comic lettering: outer stroke behind, then solid fill on top so thin glyphs stay bold & legible
        if let strokeColor, strokeWidthPercent != 0.0 {
            let strokeAttrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTStrokeColorAttributeName as String): cgColor(strokeColor),
                NSAttributedString.Key(kCTStrokeWidthAttributeName as String): NSNumber(value: abs(strokeWidthPercent))
            ]
            let strokeLine = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: strokeAttrs))
            ctx.setLineJoin(.round)
            ctx.textPosition = CGPoint(x: -lineWidth * 0.5, y: capHeight * 0.5)
            CTLineDraw(strokeLine, ctx)
        }

        ctx.textPosition = CGPoint(x: -lineWidth * 0.5, y: capHeight * 0.5)
        CTLineDraw(fillLine, ctx)
        ctx.restoreGState()
    }
"""


# --- Polaris reconnect resilience: low-frequency standby recovery timer -------------
STANDBY_FIELD_ANCHOR = "    private var reconnectWorkItem: DispatchWorkItem?\n"
STANDBY_FIELD_ADD = (
    "    private var reconnectWorkItem: DispatchWorkItem?\n"
    "    // Polaris: independent low-frequency recovery timer for background standby.\n"
    "    // Not cleared by cancelTimers() so a stopped-streaming background session can\n"
    "    // still recover a dropped controller link instead of staying offline for 30+ min.\n"
    "    private var standbyRecoveryTimer: DispatchSourceTimer?\n"
    "    private static let standbyRecoveryIntervalSec: TimeInterval = 45.0\n"
)

STANDBY_ENTER_OLD = """            if enabled {
                let hadPendingReconnect = (self.reconnectWorkItem != nil)
                self.cancelTimers()
                if self.userWantsConnection && !self.state.isConnected && hadPendingReconnect {
                    self.deferredReconnectAfterStandby = true
                }
                if self.userWantsConnection {
                    self.emitLog("未推流退入后台，外接控制器蓝牙已进入低功耗待机（暂停轮询与后台重连）")
                }
"""

STANDBY_ENTER_NEW = """            if enabled {
                let hadPendingReconnect = (self.reconnectWorkItem != nil)
                self.cancelTimers()
                if self.userWantsConnection && !self.state.isConnected && hadPendingReconnect {
                    self.deferredReconnectAfterStandby = true
                }
                if self.userWantsConnection {
                    self.emitLog("未推流退入后台，外接控制器蓝牙已进入低功耗待机（暂停轮询；保留低频兜底重连）")
                    self.startStandbyRecoveryTimerOnQueue()
                }
"""

STANDBY_EXIT_GUARD_OLD = """                guard self.userWantsConnection else {
                    self.deferredReconnectAfterStandby = false
                    return
                }
                let now = self.uptimeProvider()
"""
STANDBY_EXIT_GUARD_NEW = """                self.stopStandbyRecoveryTimerOnQueue()
                guard self.userWantsConnection else {
                    self.deferredReconnectAfterStandby = false
                    return
                }
                let now = self.uptimeProvider()
"""

CANCEL_TIMERS_OLD = """    private func cancelTimers() {
        watchdogTimer?.cancel()
        watchdogTimer = nil
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        cancelPendingBursts()
    }
"""
CANCEL_TIMERS_NEW = CANCEL_TIMERS_OLD + """
    /// Polaris: start an independent, very low duty-cycle recovery timer while in
    /// background standby. Every 45s it re-arms one reconnect attempt if the user
    /// still wants the controller and no link is present. This removes the 30+ min
    /// "standby black hole" seen in long rides where streaming had been stopped.
    private func startStandbyRecoveryTimerOnQueue() {
        stopStandbyRecoveryTimerOnQueue()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let intervalMs = Int((Self.standbyRecoveryIntervalSec * 1000.0).rounded())
        timer.schedule(deadline: .now() + .milliseconds(intervalMs),
                       repeating: .milliseconds(intervalMs),
                       leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.queue.async {
                guard self.backgroundStandbyMode, self.userWantsConnection,
                      !self.state.isConnected, self.reconnectWorkItem == nil else { return }
                if case .connecting = self.state { return }
                self.emitLog("后台待机低频兜底：控制器长时间未连接，唤醒一次重连")
                self.deferredReconnectAfterStandby = false
                self.reconnectAttempt = 0
                self.isReconnectingDisconnect = false
                self.connectionAttemptToken &+= 1
                let attempt = self.connectionAttemptToken
                self.setState(.connecting)
                self.transport.connect(
                    deviceID: self.activeConfig.preferredDeviceID,
                    nameHint: self.activeConfig.deviceNameHint,
                    profile: self.driver.bleProfile(for: self.activeConfig),
                    attemptToken: attempt
                )
            }
        }
        standbyRecoveryTimer = timer
        timer.resume()
    }

    private func stopStandbyRecoveryTimerOnQueue() {
        standbyRecoveryTimer?.cancel()
        standbyRecoveryTimer = nil
    }
"""

DEINIT_OLD = """    deinit {
"""
DEINIT_ADD = """    deinit {
        standbyRecoveryTimer?.cancel()
"""

ARBITER_GEAR_BRIDGE_OLD = """        // Gear is strictly read from Ninebot vehicle BLE `DIS 0x01:0x09` — never from external motor controllers.
        if ninebotConnected {
            snap.vehicleGear = freshNinebot.gearReading
        } else {
            snap.vehicleGear = VehicleGearReading()
        }
"""

ARBITER_GEAR_BRIDGE_NEW = """        // Polaris: honor the external-controller gear so first-party themes
        // (SpiderPop P/E/X/S) can render the real gear position. Ninebot vehicle
        // BLE gear still wins when the original dashboard link is available.
        if ninebotConnected {
            snap.vehicleGear = freshNinebot.gearReading
        } else if activeControllerConnected, let ctrlGear = controllerTelemetry.gear {
            snap.vehicleGear = VehicleGearReading.fromExternalControllerRaw(ctrlGear)
        } else {
            snap.vehicleGear = VehicleGearReading()
        }
"""


def replace_once(text: str, before: str, after: str) -> str:
    if text.count(before) != 1:
        raise ValueError("Polaris theme overlay anchor changed: " + before[:120])
    return text.replace(before, after, 1)


def apply(upstream: Path) -> None:
    upstream = Path(upstream).resolve()
    core = upstream / "Sources" / "NinebotDashCore"
    if not (core / "GeneratedThemeRegistry.swift").is_file():
        raise ValueError(f"Missing NinebotDashCore at {core}")

    # 1. Copy first-party Polaris themes
    src_theme = THEMES_DIR / "SpiderPopTheme.swift"
    if not src_theme.is_file():
        raise ValueError(f"Missing Polaris theme source: {src_theme}")
    shutil.copyfile(src_theme, core / "Themes" / "SpiderPopTheme.swift")

    # 2. Extend DashCanvas with optional comic halftone + rotated text primitives
    canvas_path = core / "Themes" / "DashCanvas.swift"
    canvas_text = canvas_path.read_text(encoding="utf-8")
    if "func drawHalftoneText(" not in canvas_text:
        canvas_text = replace_once(
            canvas_text,
            "    /// Draws the active custom wallpaper full-bleed inside `rect` with bounded AspectFill pan/zoom.\n"
            "    func drawCustomWallpaper(rect: DashRect)\n}",
            "    /// Draws the active custom wallpaper full-bleed inside `rect` with bounded AspectFill pan/zoom.\n"
            "    func drawCustomWallpaper(rect: DashRect)\n" + DASH_CANVAS_EXT + "}",
        )
        canvas_text = replace_once(
            canvas_text,
            "    func drawCustomWallpaper(rect: DashRect) {}\n}",
            "    func drawCustomWallpaper(rect: DashRect) {}\n" + DASH_CANVAS_FALLBACKS + "}",
        )
        canvas_path.write_text(canvas_text, encoding="utf-8")

    # 3. Implement CoreGraphics halftone + rotated text in DashboardRenderer.swift
    #    and allow .spiderPop to render full-bleed 1024x480 on ZEEHO 6.2" without 848x480 letterbox.
    renderer_path = core / "DashboardRenderer.swift"
    renderer_text = renderer_path.read_text(encoding="utf-8")
    if "func drawHalftoneText(" not in renderer_text:
        renderer_text = replace_once(
            renderer_text,
            "    // MARK: - Conversions\n",
            CG_CANVAS_IMPL + "\n    // MARK: - Conversions\n",
        )
    zeeho_anchor = (
        "            let needsZeehoViewport = (screenProfile.id == DashScreenProfile.zeehoSixTwoInch.id)\n"
        "            let needsLegacyViewport = !needsZeehoViewport && !theme.capabilities.isReactiveLayout"
    )
    if zeeho_anchor in renderer_text:
        renderer_text = replace_once(
            renderer_text,
            zeeho_anchor,
            "            let needsZeehoViewport = (screenProfile.id == DashScreenProfile.zeehoSixTwoInch.id) && theme != .spiderPop\n"
            "            let needsLegacyViewport = !needsZeehoViewport && !theme.capabilities.isReactiveLayout",
        )
    renderer_path.write_text(renderer_text, encoding="utf-8")

    # 4. Register .spiderPop at the top of GeneratedThemeRegistry.swift
    reg_path = core / "GeneratedThemeRegistry.swift"
    reg_text = reg_path.read_text(encoding="utf-8")
    if 'case spiderPop = "spiderpop"' not in reg_text:
        replacements = [
            (
                '    case cyberSport = "cyber"\n',
                '    case spiderPop = "spiderpop"\n    case cyberSport = "cyber"\n',
            ),
            (
                '        case .cyberSport: return .official\n',
                '        case .spiderPop: return .official\n        case .cyberSport: return .official\n',
            ),
            (
                '        case .cyberSport: return false\n',
                '        case .spiderPop: return false\n        case .cyberSport: return false\n',
            ),
            (
                '        case .cyberSport: return ThemeCapabilities(',
                '        case .spiderPop: return ThemeCapabilities(isReactiveLayout: true, supportsNavigation: true, usesMapBackdrop: true, isContinuousDynamic: true, usesFullScreenMap: false, requiresNinebotBLE: false, usesGear: true, hasCustomNitroEffect: true, nitroOpaqueTakeover: false, supportsCustomWallpaper: false)\n'
                '        case .cyberSport: return ThemeCapabilities(',
            ),
            (
                '        case .cyberSport: return ThemeCompatibility(',
                '        case .spiderPop: return ThemeCompatibility(brands: [.ninebot, .zeeho], screens: [.fourThreeInch, .fiveInch, .sixTwoInch, .sevenInch], supportsAllBrands: true, supportsAllScreens: true)\n'
                '        case .cyberSport: return ThemeCompatibility(',
            ),
            (
                '        case .cyberSport: return [.scifi, .racing]\n',
                '        case .spiderPop: return [.racing, .scifi]\n        case .cyberSport: return [.scifi, .racing]\n',
            ),
            (
                '        case .cyberSport: return "运动霓虹"\n',
                '        case .spiderPop: return "纵横涂鸦 · SpiderPop"\n        case .cyberSport: return "运动霓虹"\n',
            ),
            (
                '        case .cyberSport: return "霓虹圆弧"\n',
                '        case .spiderPop: return "漫画波普"\n        case .cyberSport: return "霓虹圆弧"\n',
            ),
            (
                '        case .cyberSport: return "双弧速度表 · 响应式导航 · 功率G值一体"\n',
                '        case .spiderPop: return "波普漫画涂鸦 · 五态全屏变色 · 警戒条驻车 · 专属氮气特效"\n'
                '        case .cyberSport: return "双弧速度表 · 响应式导航 · 功率G值一体"\n',
            ),
            (
                '        case .cyberSport: return "赛博霓虹车机风格',
                '        case .spiderPop: return "灵感源自波普漫画与街头涂鸦美学：深邃暗紫半调网点斜切分格、下缘网点填充立体车速、手绘荧光绿标注箭头与霓虹涂鸦贴纸。驻车时自动拉出红黄交叉 PARKED 警戒封条与 LOCKED 挂锁章；经济/标准/运动/氮气/回收五态全屏联动变色，搭配双向涂鸦功率条、专属 OVERDRIVE 氮气特效与自适应高德导航。纯矢量零图片资源，适配极核 6.2 寸与全尺寸仪表。"\n'
                '        case .cyberSport: return "赛博霓虹车机风格',
            ),
            (
                '        case .cyberSport: return "@Fancy"\n',
                '        case .spiderPop: return "@Polaris"\n        case .cyberSport: return "@Fancy"\n',
            ),
            (
                '        case .cyberSport: return "https://github.com/zyfzsi"\n',
                '        case .spiderPop: return nil\n        case .cyberSport: return "https://github.com/zyfzsi"\n',
            ),
            (
                '    case .cyberSport: drawCyberSportTheme(canvas: canvas, powerFX: powerFX, reactiveFX: reactiveFX, s: snapshot)\n',
                '    case .spiderPop: drawSpiderPopTheme(canvas: canvas, powerFX: powerFX, reactiveFX: reactiveFX, s: snapshot)\n'
                '    case .cyberSport: drawCyberSportTheme(canvas: canvas, powerFX: powerFX, reactiveFX: reactiveFX, s: snapshot)\n',
            ),
            (
                '    case .cyberSport: drawDefaultNitroEffect(canvas: canvas, ctx: ctx)\n',
                '    case .spiderPop: drawSpiderPopNitroEffect(canvas: canvas, ctx: ctx)\n'
                '    case .cyberSport: drawDefaultNitroEffect(canvas: canvas, ctx: ctx)\n',
            ),
        ]
        for old, new in replacements:
            reg_text = replace_once(reg_text, old, new)
        reg_path.write_text(reg_text, encoding="utf-8")

    # 5. Bridge external-controller gear into the render snapshot.
    # Upstream deliberately discards controller gear; Polaris vehicles without a
    # Ninebot BLE key (ZEEHO + Suniu) otherwise render a guessed gear forever.
    arbiter_path = core.parent / "Controllers" / "TelemetrySourceArbiter.swift"
    if not arbiter_path.is_file():
        # NinebotDashCore package layout: Controllers/ sits next to DashboardRenderer.swift
        arbiter_path = core / "Controllers" / "TelemetrySourceArbiter.swift"
    if not arbiter_path.is_file():
        raise ValueError(f"Missing TelemetrySourceArbiter.swift near {core}")
    arb_text = arbiter_path.read_text(encoding="utf-8")
    if ARBITER_GEAR_BRIDGE_OLD in arb_text:
        arb_text = replace_once(arb_text, ARBITER_GEAR_BRIDGE_OLD, ARBITER_GEAR_BRIDGE_NEW)
        arbiter_path.write_text(arb_text, encoding="utf-8")

    # 6. External controller reconnect resilience in background standby.
    ctrl_client_path = core / "Controllers" / "ExternalControllerBLEClient.swift"
    if not ctrl_client_path.is_file():
        raise ValueError(f"Missing ExternalControllerBLEClient.swift near {core}")
    ctrl_text = ctrl_client_path.read_text(encoding="utf-8")
    if "standbyRecoveryTimer" not in ctrl_text:
        ctrl_text = replace_once(ctrl_text, STANDBY_FIELD_ANCHOR, STANDBY_FIELD_ADD)
        ctrl_text = replace_once(ctrl_text, STANDBY_ENTER_OLD, STANDBY_ENTER_NEW)
        ctrl_text = replace_once(ctrl_text, STANDBY_EXIT_GUARD_OLD, STANDBY_EXIT_GUARD_NEW)
        ctrl_text = replace_once(ctrl_text, CANCEL_TIMERS_OLD, CANCEL_TIMERS_NEW)
        ctrl_text = replace_once(ctrl_text, DEINIT_OLD, DEINIT_ADD)
        ctrl_client_path.write_text(ctrl_text, encoding="utf-8")

    print("Applied Polaris first-party theme overlay: SpiderPopTheme (.spiderPop)")
