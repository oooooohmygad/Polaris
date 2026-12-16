// Polaris First-Party Built-In Theme — SpiderPop (纵横涂鸦)
// Pure DashCanvas vector + procedural halftone geometry (zero external PNG assets).
// Modularized (Tokens -> State Machine -> Primitives -> Layout -> Renderers)
// for clean portability to embedded/stock instrument firmware.

import Foundation

// @ninebot-theme
// id: spiderpop
// swiftCase: spiderPop
// kotlinCase: SPIDER_POP
// tier: official
// order: 5
// name: 纵横涂鸦 · SpiderPop
// shortTag: 漫画波普
// subtitle: 蜘蛛侠波普涂鸦 · 档位全屏变色 · 警戒条驻车 · 专属氮气特效
// description: 灵感源自波普漫画与街头涂鸦美学：深邃暗紫半调网点斜切分格、下缘网点填充立体车速、手绘荧光绿标注箭头与霓虹涂鸦贴纸。驻车时自动拉出红黄交叉 PARKED 警戒封条与 LOCKED 挂锁章；经济/标准/运动/氮气/回收五态全屏联动变色，搭配双向涂鸦功率条、专属 OVERDRIVE 氮气特效与自适应高德导航。纯矢量零图片资源，适配极核 6.2 寸与全尺寸仪表。
// author: @Polaris
// appearance: dark
// brands: all
// screens: all
// tags: racing, scifi
// entry: drawSpiderPopTheme
// nitroEntry: drawSpiderPopNitroEffect
// reactive: true
// navigation: true
// mapBackdrop: true
// continuousDynamic: true
// usesGear: true
// customWallpaper: false

// MARK: - 1. Portable Design Tokens & Mode State Machine (Firmware-Portable Spec)

public enum SpiderPopMode: String, Equatable, Sendable {
    case parked
    case eco
    case x
    case sport
    case boost
    case regen
}

public struct SpiderPopModeTheme: Equatable, Sendable {
    public let mode: SpiderPopMode
    public let gearLetter: String
    public let gearCaption: String
    public let accent: DashColor
    public let accentDeep: DashColor
    public let powerFill: DashColor
    public let bannerFill: DashColor
    public let speedShadow: DashColor
    public let bgTint: DashColor
    public let streakPrimary: DashColor
    public let streakSecondary: DashColor
    public let badgeLabel: String
    public let badgeFill: DashColor
    public let badgeInk: DashColor
}

public enum SpiderPopTokens {
    // Core comic ink & paper
    public static let bgInk = rgba(12.0, 8.0, 21.0)
    public static let bgRightBase = rgba(22.0, 14.0, 36.0)
    public static let topBarBg = rgba(7.0, 5.0, 12.0)
    public static let botBarBg = rgba(13.0, 10.0, 22.0, 0.94)
    public static let paperWhite = rgba(250.0, 245.0, 240.0)
    public static let inkBlack = rgba(10.0, 8.0, 14.0)
    public static let halftoneInk = rgba(96.0, 92.0, 108.0, 0.88)
    public static let rightDotColor = rgba(118.0, 74.0, 178.0, 0.36)
    public static let seamHighlight = rgba(255.0, 44.0, 122.0, 0.42)

    // Graffiti & annotation accents
    public static let annotationLime = rgba(168.0, 255.0, 58.0)
    public static let nitroCyan = rgba(68.0, 232.0, 255.0)
    public static let nitroEmpty = rgba(42.0, 34.0, 58.0, 0.72)
    public static let neonPink = rgba(255.0, 62.0, 165.0)
    public static let neonYellow = rgba(255.0, 216.0, 64.0)
    public static let neonViolet = rgba(168.0, 102.0, 255.0)
    public static let neonCyan = rgba(76.0, 224.0, 255.0)
    public static let cautionYellow = rgba(255.0, 214.0, 42.0)
    public static let cautionRed = rgba(255.0, 42.0, 82.0)
    public static let regenGreen = rgba(112.0, 255.0, 88.0)
    public static let boostOrange = rgba(255.0, 148.0, 44.0)
    public static let maxPowerRed = rgba(255.0, 40.0, 76.0)
    public static let redlineCap = rgba(164.0, 32.0, 48.0, 0.85)
    public static let readyGreen = rgba(76.0, 232.0, 106.0)
    public static let mutedLabel = rgba(152.0, 144.0, 172.0)
    public static let trackDark = rgba(36.0, 26.0, 52.0, 0.90)
}

/// Suniu external-controller gear bytes map to the vehicle's four physical positions.
/// 1 = ECO, 2 = X (mid), 3 = SUPER, 4 = SUPER reserve.
/// P (parked) is derived from vehicle power / stationary state, never from a gear byte.
public enum SpiderPopGearMap {
    public static func resolved(raw: Int?, source: VehicleGearSource) -> (letter: String, caption: String, mode: SpiderPopMode)? {
        switch (source, raw) {
        case (.externalController, let g?):
            switch g {
            case 1: return ("E", "ECO", .eco)
            case 2: return ("X", "STD", .x)
            case 3, 4: return ("S", "SPORT", .sport)
            default: return nil
            }
        case (_, let g?):
            // Ninebot BLE / demo raw: 1=E, 2=X, 3=S (kept in sync with external mapping).
            switch g {
            case 1: return ("E", "ECO", .eco)
            case 2: return ("X", "STD", .x)
            case 3: return ("S", "SPORT", .sport)
            default: return nil
            }
        default:
            return nil
        }
    }
}

public func resolveSpiderPopModeTheme(
    s: TelemetrySnapshot,
    power: PowerReading,
    effectiveGear: VehicleGearReading,
    nitroMix: Double,
    redlineGlow: Double
) -> SpiderPopModeTheme {
    let watts = power.watts ?? 0.0
    let hasPower = power.watts != nil
    let isNitro = (s.nitro.isEnabled && s.nitro.isActive) || nitroMix > 0.18
    let isRegen = hasPower && watts <= -120.0
    let isPowerOff = (s.vehicleMainPowerOn == false)

    // Determine base gear letter and riding mode.
    // Hardware gear wins (Suniu 1=E, 2=X, 3=S); P is derived from parked state.
    var gearLetter = "S"
    var gearCaption = "SPORT"
    var baseMode = SpiderPopMode.sport

    let gearFromHardware = SpiderPopGearMap.resolved(
        raw: effectiveGear.rawValue,
        source: effectiveGear.source
    )
    let up = effectiveGear.label.uppercased()

    if isPowerOff || up == "P" || up == "N" {
        baseMode = .parked
        gearLetter = "P"
        gearCaption = "PARK"
    } else if let mapped = gearFromHardware {
        baseMode = mapped.mode
        gearLetter = mapped.letter
        gearCaption = mapped.caption
    } else {
        // Smart derivation when no hardware gear byte is available.
        let stationary = s.speedKmh < 0.8 && (!hasPower || dAbs(watts) < 45.0)
        if stationary {
            baseMode = .parked
            gearLetter = "P"
            gearCaption = "PARK"
        } else if s.speedKmh < 26.0 && (!hasPower || watts < 1800.0) {
            baseMode = .eco
            gearLetter = "E"
            gearCaption = "ECO"
        } else if s.speedKmh < 46.0 && (!hasPower || watts < 4200.0) {
            baseMode = .x
            gearLetter = "X"
            gearCaption = "STD"
        } else {
            baseMode = .sport
            gearLetter = "S"
            gearCaption = "SPORT"
        }
    }

    // Override stationary parked check only when explicitly stationary & not moving in gear
    if baseMode != .parked && s.speedKmh < 0.5 && (!hasPower || dAbs(watts) < 35.0) && !isNitro {
        baseMode = .parked
        gearLetter = "P"
        gearCaption = "PARK"
    }

    let maxKwThreshold = dMax(5200.0, power.outputScale * 0.84)
    let isMaxPower = hasPower && (watts >= maxKwThreshold || power.outputFrac >= 0.86 || redlineGlow > 0.62)

    // Base palette by gear mode
    let accent: DashColor
    let accentDeep: DashColor
    let bannerFill: DashColor
    let bgTint: DashColor
    let streakA: DashColor
    let streakB: DashColor

    switch baseMode {
    case .parked:
        accent = rgba(142.0, 136.0, 156.0)
        accentDeep = rgba(92.0, 86.0, 108.0)
        bannerFill = rgba(68.0, 62.0, 82.0, 0.52)
        bgTint = rgba(92.0, 52.0, 148.0, 0.22)
        streakA = SpiderPopTokens.neonViolet
        streakB = SpiderPopTokens.neonPink
    case .eco:
        accent = rgba(48.0, 232.0, 210.0)
        accentDeep = rgba(22.0, 148.0, 142.0)
        bannerFill = rgba(36.0, 152.0, 144.0, 0.56)
        bgTint = rgba(28.0, 186.0, 168.0, 0.22)
        streakA = rgba(58.0, 236.0, 214.0)
        streakB = SpiderPopTokens.neonCyan
    case .x:
        accent = rgba(255.0, 44.0, 86.0)
        accentDeep = rgba(164.0, 22.0, 56.0)
        bannerFill = rgba(154.0, 26.0, 58.0, 0.62)
        bgTint = rgba(220.0, 32.0, 74.0, 0.24)
        streakA = rgba(255.0, 54.0, 96.0)
        streakB = rgba(158.0, 74.0, 255.0)
    case .sport, .boost, .regen:
        accent = rgba(186.0, 102.0, 255.0)
        accentDeep = rgba(114.0, 48.0, 186.0)
        bannerFill = rgba(116.0, 58.0, 168.0, 0.58)
        bgTint = rgba(152.0, 64.0, 245.0, 0.26)
        streakA = rgba(186.0, 102.0, 255.0)
        streakB = SpiderPopTokens.neonPink
    }

    // Dynamic state overrides (BOOST / REGEN / MAX POWER / READY / PARK)
    if isNitro {
        return SpiderPopModeTheme(
            mode: .boost,
            gearLetter: gearLetter == "P" ? "S" : gearLetter,
            gearCaption: gearCaption == "PARK" ? "SPORT" : gearCaption,
            accent: rgba(78.0, 232.0, 255.0),
            accentDeep: rgba(28.0, 142.0, 184.0),
            powerFill: SpiderPopTokens.boostOrange,
            bannerFill: rgba(58.0, 156.0, 184.0, 0.58),
            speedShadow: rgba(255.0, 76.0, 178.0),
            bgTint: rgba(44.0, 198.0, 238.0, 0.30),
            streakPrimary: rgba(74.0, 228.0, 255.0),
            streakSecondary: rgba(255.0, 82.0, 182.0),
            badgeLabel: "BOOST",
            badgeFill: SpiderPopTokens.boostOrange,
            badgeInk: SpiderPopTokens.inkBlack
        )
    }

    if isRegen {
        return SpiderPopModeTheme(
            mode: .regen,
            gearLetter: gearLetter,
            gearCaption: gearCaption,
            accent: accent,
            accentDeep: accentDeep,
            powerFill: SpiderPopTokens.regenGreen,
            bannerFill: bannerFill,
            speedShadow: SpiderPopTokens.nitroCyan,
            bgTint: rgba(74.0, 218.0, 88.0, 0.20),
            streakPrimary: SpiderPopTokens.regenGreen,
            streakSecondary: accent,
            badgeLabel: "REGEN",
            badgeFill: SpiderPopTokens.regenGreen,
            badgeInk: SpiderPopTokens.inkBlack
        )
    }

    if baseMode == .parked {
        return SpiderPopModeTheme(
            mode: .parked,
            gearLetter: gearLetter,
            gearCaption: gearCaption,
            accent: accent,
            accentDeep: accentDeep,
            powerFill: accent,
            bannerFill: bannerFill,
            speedShadow: SpiderPopTokens.nitroCyan,
            bgTint: bgTint,
            streakPrimary: streakA,
            streakSecondary: streakB,
            badgeLabel: "PARK",
            badgeFill: rgba(146.0, 140.0, 162.0),
            badgeInk: SpiderPopTokens.inkBlack
        )
    }

    let badgeLabel = isMaxPower ? "MAX POWER" : "READY"
    let badgeFill = isMaxPower ? SpiderPopTokens.maxPowerRed : SpiderPopTokens.readyGreen
    return SpiderPopModeTheme(
        mode: baseMode,
        gearLetter: gearLetter,
        gearCaption: gearCaption,
        accent: accent,
        accentDeep: accentDeep,
        powerFill: accent,
        bannerFill: bannerFill,
        speedShadow: SpiderPopTokens.nitroCyan,
        bgTint: bgTint,
        streakPrimary: streakA,
        streakSecondary: streakB,
        badgeLabel: badgeLabel,
        badgeFill: badgeFill,
        badgeInk: SpiderPopTokens.inkBlack
    )
}

// MARK: - 2. Theme Entry Point

public func drawSpiderPopTheme(
    canvas: DashCanvas,
    powerFX: PowerFXState,
    reactiveFX: ReactiveThemeState,
    s: TelemetrySnapshot
) {
    let ctx = beginReactiveThemeFrame(
        themeKey: "spiderpop",
        canvas: canvas,
        state: reactiveFX,
        powerFX: powerFX,
        s: s
    )
    let stage = resolveResponsiveStage(ctx: ctx, policy: UpperLayoutPolicy.swapUpperLeftWidget)
    let m = ctx.metrics
    let sp = ctx.screen

    // Pure black keepout canvas outside safe work area
    canvas.fillRect(
        rect: DashRect(x: 0.0, y: 0.0, width: sp.width, height: sp.height),
        color: rgba(0.0, 0.0, 0.0)
    )

    canvas.save()
    canvas.clipOutKeepouts()

    let wr = stage.workRect
    let modeTheme = resolveSpiderPopModeTheme(
        s: s,
        power: ctx.power,
        effectiveGear: ctx.effectiveGear,
        nitroMix: ctx.fx.nitroMix,
        redlineGlow: ctx.fx.redlineGlow
    )

    let drawOwnTopBar = sp.topInset < 16.0
    let topBarH = drawOwnTopBar ? dClamp(wr.height * 0.094, 28.0, 52.0) : 0.0
    let botBarH = dClamp(wr.height * 0.092, 26.0, 48.0)

    let stageRect = DashRect(
        x: wr.minX,
        y: wr.minY + topBarH,
        width: wr.width,
        height: dMax(80.0, wr.height - topBarH - botBarH)
    )

    // 1. Comic Split Background + Tilted Halftone Dot Matrix + Ambient Glow
    drawSpiderPopBackground(canvas: canvas, stage: stageRect, theme: modeTheme, ctx: ctx)

    // 2. Dynamic Comic Speed Streaks (behind foreground chrome, active at speed/boost/regen)
    drawSpiderPopSpeedStreaks(canvas: canvas, stage: stageRect, theme: modeTheme, ctx: ctx)

    // 3. Floating Neon Wireframe Graffiti Stickers
    drawSpiderPopGraffitiStickers(canvas: canvas, stage: stageRect, theme: modeTheme, ctx: ctx)

    // 4. Top-Center Ripped-Paper Status Badge (PARK / READY / MAX POWER / BOOST / REGEN)
    drawSpiderPopRippedBadge(
        canvas: canvas,
        cx: stageRect.minX + stageRect.width * 0.495,
        cy: stageRect.minY + stageRect.height * 0.068,
        label: modeTheme.badgeLabel,
        fill: modeTheme.badgeFill,
        ink: modeTheme.badgeInk,
        scale: dMin(stageRect.width / 1024.0, stageRect.height / 390.0)
    )

    // 5. Left Column: Navigation Viewport OR 03 NITRO Slanted Vertical Gauge
    let navMix = stage.navMixEase
    if navMix > 0.02 {
        let navPal = makeSpiderPopNavPalette(theme: modeTheme)
        let navRect = DashRect(
            x: stageRect.minX + stageRect.width * 0.024,
            y: stageRect.minY + stageRect.height * 0.08,
            width: stageRect.width * 0.305,
            height: stageRect.height * 0.67
        )
        let navSlot = SlotPlacement(rect: navRect, alpha: navMix, scale: 1.0)
        drawSpiderPopNavCard(
            canvas: canvas,
            slot: navSlot,
            slideOffsetX: -18.0 * (1.0 - navMix),
            ctx: ctx,
            pal: navPal,
            theme: modeTheme
        )
    }

    if navMix < 0.92 {
        let nitroAlpha = 1.0 - navMix
        drawSpiderPopNitroColumn(
            canvas: canvas,
            stage: stageRect,
            theme: modeTheme,
            ctx: ctx,
            alpha: nitroAlpha
        )
    }

    // 6. Center Hero: 01 SPEED Massive Halftone Pop-Art Readout (+ Crossed PARKED Tapes & LOCKED Stamp)
    let speedShiftX = navMix * stageRect.width * 0.135
    let speedScale = dLerp(1.0, 0.84, navMix)
    let speedCx = stageRect.minX + stageRect.width * 0.405 + speedShiftX
    let speedCy = stageRect.minY + stageRect.height * 0.435

    drawSpiderPopHeroSpeed(
        canvas: canvas,
        cx: speedCx,
        cy: speedCy,
        stage: stageRect,
        scaleFactor: speedScale,
        theme: modeTheme,
        ctx: ctx
    )

    // 7. Right Panel: 02 GEAR Chamfered Badge + 05 OUTPUT Box (auto-adapts to Ninebot top-right keepout)
    let hasTopRightKeepout = (sp.floatingAnchor == KeepoutAnchor.topRight && sp.floatingKeepout != nil)
    if hasTopRightKeepout, let fk = sp.floatingKeepout {
        drawSpiderPopCompactRightDock(
            canvas: canvas,
            stage: stageRect,
            keepout: fk,
            theme: modeTheme,
            ctx: ctx
        )
    } else {
        drawSpiderPopRightPanel(
            canvas: canvas,
            stage: stageRect,
            theme: modeTheme,
            ctx: ctx
        )
    }

    // 8. Bottom-Center: 04 POWER Bidirectional Organic Graffiti Power Bar
    drawSpiderPopPowerBar(
        canvas: canvas,
        stage: stageRect,
        theme: modeTheme,
        ctx: ctx
    )

    // 9. Top Status Bar (only when screen has no native vehicle top bar keepout)
    if drawOwnTopBar {
        let topRect = DashRect(x: wr.minX, y: wr.minY, width: wr.width, height: topBarH)
        drawSpiderPopTopBar(canvas: canvas, rect: topRect, theme: modeTheme, ctx: ctx)
    }

    // 10. Fixed Bottom Telemetry Strip (TIRE · BATT · RANGE · PAGE DOTS · TRIP · MAX/ODO)
    let botRect = DashRect(x: wr.minX, y: wr.maxY - botBarH, width: wr.width, height: botBarH)
    drawSpiderPopBottomBar(canvas: canvas, rect: botRect, theme: modeTheme, ctx: ctx, m: m)

    canvas.restore()
}

// MARK: - 3. Background Split, Angled Halftone Matrix & Comic Speed Streaks

private func drawSpiderPopBackground(
    canvas: DashCanvas,
    stage: DashRect,
    theme: SpiderPopModeTheme,
    ctx: DashThemeContext
) {
    // Base dark ink canvas
    canvas.fillLinearGradient(
        rect: stage,
        x1: stage.minX, y1: stage.minY,
        x2: stage.maxX, y2: stage.maxY,
        colors: [rgba(10.0, 6.0, 18.0), SpiderPopTokens.bgInk, rgba(16.0, 10.0, 28.0)]
    )

    // Mode-tinted ambient radial glow behind hero speed
    let glowCx = stage.minX + stage.width * 0.41
    let glowCy = stage.minY + stage.height * 0.46
    canvas.drawRadialGlow(
        cx: glowCx,
        cy: glowCy,
        radius: stage.width * 0.42,
        innerColor: theme.bgTint,
        outerColor: withAlpha(theme.bgTint, 0.0)
    )

    // Diagonal comic panel divider (slanted slightly top-right -> bottom-left)
    let splitTopX = stage.minX + stage.width * 0.642
    let splitBotX = stage.minX + stage.width * 0.594

    let rightPanel = DashPath()
    rightPanel.moveTo(splitTopX, stage.minY)
    rightPanel.lineTo(stage.maxX, stage.minY)
    rightPanel.lineTo(stage.maxX, stage.maxY)
    rightPanel.lineTo(splitBotX, stage.maxY)
    rightPanel.close()

    canvas.save()
    canvas.clipPath(path: rightPanel, evenOdd: false)

    canvas.fillLinearGradient(
        rect: stage,
        x1: splitBotX, y1: stage.minY,
        x2: stage.maxX, y2: stage.maxY,
        colors: [
            mixColor(SpiderPopTokens.bgRightBase, theme.accentDeep, 0.22),
            rgba(18.0, 11.0, 32.0)
        ]
    )

    // Procedural tilted halftone dot grid across right comic panel
    let uScale = dMin(stage.width / 1024.0, stage.height / 390.0)
    let step = dMax(11.5, 14.5 * uScale)
    let dotR = dMax(1.6, 2.35 * uScale)
    let dotColor = mixColor(SpiderPopTokens.rightDotColor, withAlpha(theme.accent, 0.34), 0.35)
    let cosA = 0.945 // ~19 deg tilt
    let sinA = -0.326

    let originX = splitBotX - step * 2.0
    let originY = stage.minY - step * 2.0
    let spanW = (stage.maxX - originX) + step * 4.0
    let spanH = (stage.maxY - originY) + step * 4.0
    let cols = iClamp(ceilInt(spanW / step) + 4, 8, 42)
    let rows = iClamp(ceilInt(spanH / step) + 6, 8, 36)

    for r in -2..<rows {
        let gy = Double(r) * step
        for c in -2..<cols {
            let gx = Double(c) * step + (r % 2 == 0 ? 0.0 : step * 0.5)
            let px = originX + gx * cosA - gy * sinA
            let py = originY + gx * sinA + gy * cosA
            if px >= splitBotX - 6.0 && px <= stage.maxX + 6.0 && py >= stage.minY - 6.0 && py <= stage.maxY + 6.0 {
                // Subtle diagonal wave modulation for organic comic print feel
                let edgeFade = dClamp((px - splitBotX) / dMax(1.0, stage.maxX - splitBotX), 0.15, 1.0)
                let rad = dotR * (0.72 + 0.36 * edgeFade)
                canvas.fillCircle(cx: px, cy: py, radius: rad, color: dotColor)
            }
        }
    }

    // Subtle geometric diagonal shards on right halftone field
    let shard = DashPath()
    shard.moveTo(splitTopX + stage.width * 0.10, stage.minY)
    shard.lineTo(stage.maxX, stage.minY + stage.height * 0.28)
    shard.lineTo(stage.maxX, stage.minY + stage.height * 0.42)
    shard.lineTo(splitTopX + stage.width * 0.04, stage.minY + stage.height * 0.16)
    shard.close()
    canvas.fillPath(path: shard, color: withAlpha(theme.accent, 0.07))

    canvas.restore()

    // Crisp comic divider seam with subtle neon edge
    canvas.drawLine(
        x1: splitTopX, y1: stage.minY,
        x2: splitBotX, y2: stage.maxY,
        color: mixColor(SpiderPopTokens.seamHighlight, withAlpha(theme.accent, 0.55), 0.45),
        width: dMax(1.6, 2.2 * uScale),
        cap: DashLineCap.butt
    )
}

private func drawSpiderPopSpeedStreaks(
    canvas: DashCanvas,
    stage: DashRect,
    theme: SpiderPopModeTheme,
    ctx: DashThemeContext
) {
    let speedIntensity = dClamp((ctx.s.speedKmh - 18.0) / 48.0, 0.0, 1.0)
    let powerIntensity = dClamp(ctx.fx.loadOutFrac * 0.85 + ctx.fx.loadRegenFrac * 0.95, 0.0, 1.0)
    let boostExtra = (theme.mode == .boost) ? 0.55 : 0.0
    let activity = dClamp(dMax(speedIntensity, powerIntensity * 0.78) + boostExtra, 0.0, 1.0)
    guard activity > 0.08 && theme.mode != .parked else { return }

    let uScale = dMin(stage.width / 1024.0, stage.height / 390.0)
    let streakCount = iClamp(roundInt(3.0 + activity * 7.0), 3, 10)
    let phase = ctx.fx.ambientPhase * (1.8 + activity * 3.4)

    for i in 0..<streakCount {
        let h1 = hashUnit(i + 11, 31)
        let h2 = hashUnit(i + 29, 73)
        let yFrac = 0.08 + h1 * 0.82
        let y = stage.minY + stage.height * yFrac
        let len = stage.width * (0.14 + h2 * 0.24) * (0.7 + 0.45 * activity)
        let thickness = dMax(2.4, (4.5 + h1 * 5.5) * uScale)

        let travel = dRem(phase * (0.45 + h2 * 0.65) + h1 * 3.7, 1.45) - 0.22
        let x0 = stage.minX + travel * stage.width
        let col = (i % 2 == 0) ? theme.streakPrimary : theme.streakSecondary
        let alpha = dClamp((0.26 + 0.34 * activity) * (0.7 + 0.3 * h2), 0.14, 0.64)

        let p = makeTaperedBrushStreak(x: x0, y: y, length: len, halfHeight: thickness * 0.5)
        canvas.fillPath(path: p, color: withAlpha(col, alpha))
    }
}

private func makeTaperedBrushStreak(x: Double, y: Double, length: Double, halfHeight: Double) -> DashPath {
    let p = DashPath()
    p.moveTo(x, y)
    p.lineTo(x + length * 0.16, y - halfHeight * 0.85)
    p.lineTo(x + length * 0.52, y - halfHeight)
    p.lineTo(x + length * 0.86, y - halfHeight * 0.58)
    p.lineTo(x + length, y)
    p.lineTo(x + length * 0.84, y + halfHeight * 0.62)
    p.lineTo(x + length * 0.46, y + halfHeight * 0.92)
    p.lineTo(x + length * 0.14, y + halfHeight * 0.78)
    p.close()
    return p
}

// MARK: - 4. Neon Wireframe Graffiti Stickers & Hand-Drawn Arrows

private func drawSpiderPopGraffitiStickers(
    canvas: DashCanvas,
    stage: DashRect,
    theme: SpiderPopModeTheme,
    ctx: DashThemeContext
) {
    let u = dMin(stage.width / 1024.0, stage.height / 390.0)
    let lw = dMax(1.6, 2.2 * u)
    let bob = dSin(ctx.fx.ambientPhase * 1.4) * 2.2 * u

    // Top-left asterisk * (yellow neon)
    if theme.mode == .eco || theme.mode == .sport || theme.mode == .boost || theme.mode == .regen {
        drawNeonAsterisk(
            canvas: canvas,
            cx: stage.minX + stage.width * 0.072,
            cy: stage.minY + stage.height * 0.115 + bob * 0.6,
            r: 16.0 * u,
            color: SpiderPopTokens.neonYellow,
            lineWidth: lw
        )
        // Neon magenta/violet X cross
        drawNeonCross(
            canvas: canvas,
            cx: stage.minX + stage.width * 0.136,
            cy: stage.minY + stage.height * 0.215 - bob * 0.5,
            r: 13.0 * u,
            color: theme.mode == .eco ? SpiderPopTokens.neonPink : SpiderPopTokens.neonViolet,
            lineWidth: lw
        )
    } else {
        // PARK / STD: Neon pink zigzag crown + hollow purple triangle at top-left
        drawNeonCrown(
            canvas: canvas,
            cx: stage.minX + stage.width * 0.172,
            cy: stage.minY + stage.height * 0.138 + bob * 0.5,
            w: 64.0 * u,
            h: 22.0 * u,
            color: SpiderPopTokens.neonPink,
            lineWidth: lw
        )
        drawNeonTriangle(
            canvas: canvas,
            cx: stage.minX + stage.width * 0.228,
            cy: stage.minY + stage.height * 0.045,
            r: 14.0 * u,
            color: SpiderPopTokens.neonViolet,
            lineWidth: lw
        )
    }

    // Top-left cyan lightning bolt (active riding modes)
    if theme.mode == .sport || theme.mode == .boost || theme.mode == .regen {
        drawNeonLightning(
            canvas: canvas,
            cx: stage.minX + stage.width * 0.242,
            cy: stage.minY + stage.height * 0.105 - bob * 0.4,
            h: 44.0 * u,
            color: SpiderPopTokens.neonCyan,
            lineWidth: lw
        )
    } else if theme.mode == .eco {
        // Wavy cyan zigzag near top in ECO mode
        drawNeonWaveZigzag(
            canvas: canvas,
            cx: stage.minX + stage.width * 0.292,
            cy: stage.minY + stage.height * 0.048,
            w: 92.0 * u,
            h: 16.0 * u,
            color: SpiderPopTokens.neonCyan,
            lineWidth: lw
        )
    }

    // Center-right double exclamation !! + hollow pink triangle (hide when nav shifts hero speed over them)
    if theme.mode != .parked && ctx.fx.navMix < 0.15 {
        let exclColor = (theme.mode == .eco) ? SpiderPopTokens.neonYellow : SpiderPopTokens.neonPink
        drawNeonDoubleExclamation(
            canvas: canvas,
            cx: stage.minX + stage.width * 0.614,
            cy: stage.minY + stage.height * 0.49 + bob * 0.4,
            h: 48.0 * u,
            color: exclColor,
            lineWidth: lw
        )
        drawNeonTriangle(
            canvas: canvas,
            cx: stage.minX + stage.width * 0.552,
            cy: stage.minY + stage.height * 0.695 - bob * 0.4,
            r: 17.0 * u,
            color: SpiderPopTokens.neonPink,
            lineWidth: lw
        )
    } else if theme.mode == .parked {
        // PARKED: yellow asterisk & cyan X near lower center
        drawNeonAsterisk(
            canvas: canvas,
            cx: stage.minX + stage.width * 0.555,
            cy: stage.minY + stage.height * 0.70,
            r: 16.0 * u,
            color: SpiderPopTokens.neonYellow,
            lineWidth: lw
        )
        drawNeonCross(
            canvas: canvas,
            cx: stage.minX + stage.width * 0.662,
            cy: stage.minY + stage.height * 0.75,
            r: 12.0 * u,
            color: SpiderPopTokens.neonCyan,
            lineWidth: lw
        )
    }

    // Right edge graffiti icon (# in PARK/STD, tally in ECO, * in SPORT/BOOST)
    if theme.mode == .parked || theme.mode == .x {
        drawNeonHash(
            canvas: canvas,
            cx: stage.minX + stage.width * 0.955,
            cy: stage.minY + stage.height * 0.405,
            r: 16.0 * u,
            color: SpiderPopTokens.neonViolet,
            lineWidth: lw
        )
    } else if theme.mode == .eco {
        drawNeonTallyMarks(
            canvas: canvas,
            cx: stage.minX + stage.width * 0.956,
            cy: stage.minY + stage.height * 0.395,
            r: 18.0 * u,
            color: SpiderPopTokens.neonViolet,
            lineWidth: lw
        )
    } else {
        drawNeonAsterisk(
            canvas: canvas,
            cx: stage.minX + stage.width * 0.956,
            cy: stage.minY + stage.height * 0.415,
            r: 16.0 * u,
            color: SpiderPopTokens.neonCyan,
            lineWidth: lw
        )
    }

    // Lower-right neon crown M / zigzag wave
    if theme.mode == .parked || theme.mode == .x {
        drawNeonWaveZigzag(
            canvas: canvas,
            cx: stage.minX + stage.width * 0.756,
            cy: stage.minY + stage.height * 0.952,
            w: 84.0 * u,
            h: 15.0 * u,
            color: SpiderPopTokens.neonPink,
            lineWidth: lw
        )
    } else {
        let crownCol = (theme.mode == .eco) ? SpiderPopTokens.neonCyan : SpiderPopTokens.neonYellow
        drawNeonCrown(
            canvas: canvas,
            cx: stage.minX + stage.width * 0.698,
            cy: stage.minY + stage.height * 0.952,
            w: 76.0 * u,
            h: 24.0 * u,
            color: crownCol,
            lineWidth: lw
        )
    }
}

private func strokeNeon(_ canvas: DashCanvas, path: DashPath, color: DashColor, lineWidth: Double) {
    canvas.save()
    canvas.setShadow(blur: 8.0, color: withAlpha(color, 0.72))
    canvas.strokePath(path: path, color: withAlpha(color, 0.88), lineWidth: lineWidth, cap: DashLineCap.round, join: DashLineJoin.round, dash: nil)
    canvas.restore()
}

private func drawNeonAsterisk(canvas: DashCanvas, cx: Double, cy: Double, r: Double, color: DashColor, lineWidth: Double) {
    let p = DashPath()
    for i in 0..<3 {
        let a = Double(i) * DASH_PI / 3.0 + 0.15
        let dx = dCos(a) * r
        let dy = dSin(a) * r
        p.moveTo(cx - dx, cy - dy)
        p.lineTo(cx + dx, cy + dy)
    }
    strokeNeon(canvas, path: p, color: color, lineWidth: lineWidth)
}

private func drawNeonCross(canvas: DashCanvas, cx: Double, cy: Double, r: Double, color: DashColor, lineWidth: Double) {
    let p = DashPath()
    p.moveTo(cx - r, cy - r)
    p.lineTo(cx + r, cy + r)
    p.moveTo(cx + r, cy - r)
    p.lineTo(cx - r, cy + r)
    strokeNeon(canvas, path: p, color: color, lineWidth: lineWidth)
}

private func drawNeonTriangle(canvas: DashCanvas, cx: Double, cy: Double, r: Double, color: DashColor, lineWidth: Double) {
    let p = DashPath()
    p.moveTo(cx, cy - r)
    p.lineTo(cx + r * 0.92, cy + r * 0.78)
    p.lineTo(cx - r * 0.92, cy + r * 0.78)
    p.close()
    strokeNeon(canvas, path: p, color: color, lineWidth: lineWidth)
}

private func drawNeonCrown(canvas: DashCanvas, cx: Double, cy: Double, w: Double, h: Double, color: DashColor, lineWidth: Double) {
    let x0 = cx - w * 0.5
    let yBot = cy + h * 0.5
    let yTop = cy - h * 0.5
    let p = DashPath()
    p.moveTo(x0, yBot)
    p.lineTo(x0 + w * 0.16, yTop + h * 0.22)
    p.lineTo(x0 + w * 0.34, yBot - h * 0.25)
    p.lineTo(cx, yTop)
    p.lineTo(x0 + w * 0.66, yBot - h * 0.25)
    p.lineTo(x0 + w * 0.84, yTop + h * 0.22)
    p.lineTo(x0 + w, yBot)
    p.close()
    strokeNeon(canvas, path: p, color: color, lineWidth: lineWidth)
}

private func drawNeonWaveZigzag(canvas: DashCanvas, cx: Double, cy: Double, w: Double, h: Double, color: DashColor, lineWidth: Double) {
    let x0 = cx - w * 0.5
    let p = DashPath()
    let peaks = 6
    for i in 0...peaks {
        let px = x0 + w * (Double(i) / Double(peaks))
        let py = (i % 2 == 0) ? (cy + h * 0.5) : (cy - h * 0.5)
        if i == 0 { p.moveTo(px, py) } else { p.lineTo(px, py) }
    }
    strokeNeon(canvas, path: p, color: color, lineWidth: lineWidth)
}

private func drawNeonLightning(canvas: DashCanvas, cx: Double, cy: Double, h: Double, color: DashColor, lineWidth: Double) {
    let w = h * 0.42
    let p = DashPath()
    p.moveTo(cx + w * 0.38, cy - h * 0.5)
    p.lineTo(cx - w * 0.42, cy + h * 0.04)
    p.lineTo(cx + w * 0.06, cy + h * 0.04)
    p.lineTo(cx - w * 0.26, cy + h * 0.5)
    p.lineTo(cx + w * 0.46, cy - h * 0.08)
    p.lineTo(cx - w * 0.02, cy - h * 0.08)
    p.close()
    strokeNeon(canvas, path: p, color: color, lineWidth: lineWidth)
}

private func drawNeonDoubleExclamation(canvas: DashCanvas, cx: Double, cy: Double, h: Double, color: DashColor, lineWidth: Double) {
    let gap = h * 0.24
    let barW = h * 0.16
    let barH = h * 0.64
    let dotS = h * 0.17
    for sgn in [-1.0, 1.0] {
        let bx = cx + sgn * gap - barW * 0.5
        let topY = cy - h * 0.5
        let p = DashPath()
        p.addRect(DashRect(x: bx + 2.0, y: topY, width: barW, height: barH))
        p.addRect(DashRect(x: bx, y: topY + barH + h * 0.14, width: dotS, height: dotS))
        strokeNeon(canvas, path: p, color: color, lineWidth: lineWidth)
    }
}

private func drawNeonHash(canvas: DashCanvas, cx: Double, cy: Double, r: Double, color: DashColor, lineWidth: Double) {
    let p = DashPath()
    let s = r * 0.42
    p.moveTo(cx - s + 3.0, cy - r)
    p.lineTo(cx - s - 3.0, cy + r)
    p.moveTo(cx + s + 3.0, cy - r)
    p.lineTo(cx + s - 3.0, cy + r)
    p.moveTo(cx - r, cy - s)
    p.lineTo(cx + r, cy - s)
    p.moveTo(cx - r, cy + s)
    p.lineTo(cx + r, cy + s)
    strokeNeon(canvas, path: p, color: color, lineWidth: lineWidth)
}

private func drawNeonTallyMarks(canvas: DashCanvas, cx: Double, cy: Double, r: Double, color: DashColor, lineWidth: Double) {
    let p = DashPath()
    let step = r * 0.42
    for i in -1...2 {
        let x = cx + (Double(i) - 0.5) * step
        p.moveTo(x + 2.0, cy - r * 0.85)
        p.lineTo(x - 2.0, cy + r * 0.85)
    }
    p.moveTo(cx - r * 1.15, cy + r * 0.45)
    p.lineTo(cx + r * 1.15, cy - r * 0.45)
    strokeNeon(canvas, path: p, color: color, lineWidth: lineWidth)
}

private func drawComicArrow(
    canvas: DashCanvas,
    from: DashPoint,
    control: DashPoint,
    to: DashPoint,
    color: DashColor,
    scale: Double
) {
    let lw = dMax(1.6, 2.3 * scale)
    let curve = DashPath()
    curve.moveTo(from.x, from.y)
    curve.quadTo(control.x, control.y, to.x, to.y)
    strokeNeon(canvas, path: curve, color: color, lineWidth: lw)

    // Arrowhead tangent at t = 1 is (to - control)
    let dx = to.x - control.x
    let dy = to.y - control.y
    let len = dMax(0.001, (dx * dx + dy * dy).squareRoot())
    let ux = dx / len
    let uy = dy / len
    let px = -uy
    let py = ux
    let headLen = 10.5 * scale
    let headHalfW = 5.5 * scale

    let head = DashPath()
    head.moveTo(to.x - ux * headLen + px * headHalfW, to.y - uy * headLen + py * headHalfW)
    head.lineTo(to.x, to.y)
    head.lineTo(to.x - ux * headLen - px * headHalfW, to.y - uy * headLen - py * headHalfW)
    strokeNeon(canvas, path: head, color: color, lineWidth: lw)
}

private func drawGraffitiCallout(
    canvas: DashCanvas,
    number: String,
    title: String,
    x: Double,
    y: Double,
    align: DashTextAlign,
    scale: Double
) {
    let numSize = dMax(7.5, 9.5 * scale)
    let titleSize = dMax(10.5, 14.5 * scale)
    canvas.drawText(
        text: number,
        x: x,
        y: y - titleSize * 0.85,
        size: numSize,
        weight: DashFontWeight.bold,
        color: SpiderPopTokens.mutedLabel,
        align: align,
        monoDigits: true,
        skew: 0.18
    )
    canvas.drawText(
        text: title,
        x: x,
        y: y,
        size: titleSize,
        weight: DashFontWeight.heavy,
        color: SpiderPopTokens.annotationLime,
        align: align,
        glowColor: withAlpha(SpiderPopTokens.annotationLime, 0.55),
        skew: 0.20,
        strokeColor: SpiderPopTokens.inkBlack,
        strokeWidthPercent: -5.0
    )
}

// MARK: - 5. Ripped-Paper Status Badge

private func drawSpiderPopRippedBadge(
    canvas: DashCanvas,
    cx: Double,
    cy: Double,
    label: String,
    fill: DashColor,
    ink: DashColor,
    scale: Double
) {
    let charCount = dMax(4.0, Double(strLen(label)))
    let bw = dMax(74.0, (charCount * 11.2 + 34.0) * scale)
    let bh = dMax(20.0, 29.0 * scale)
    let x0 = cx - bw * 0.5
    let y0 = cy - bh * 0.5

    // Authentic jagged ripped-tape comic polygon
    let p = DashPath()
    p.moveTo(x0 + bw * 0.06, y0 + bh * 0.06)
    p.lineTo(x0 + bw * 0.28, y0)
    p.lineTo(x0 + bw * 0.56, y0 + bh * 0.08)
    p.lineTo(x0 + bw * 0.84, y0)
    p.lineTo(x0 + bw, y0 + bh * 0.46)
    p.lineTo(x0 + bw * 0.88, y0 + bh)
    p.lineTo(x0 + bw * 0.62, y0 + bh * 0.92)
    p.lineTo(x0 + bw * 0.34, y0 + bh)
    p.lineTo(x0 + bw * 0.08, y0 + bh * 0.90)
    p.lineTo(x0, y0 + bh * 0.50)
    p.close()

    // Offset comic ink shadow
    canvas.save()
    canvas.translate(dx: 3.0 * scale, dy: 3.0 * scale)
    canvas.fillPath(path: p, color: withAlpha(SpiderPopTokens.inkBlack, 0.85))
    canvas.restore()

    canvas.fillPath(path: p, color: fill)
    canvas.strokePath(path: p, color: SpiderPopTokens.inkBlack, lineWidth: dMax(1.4, 2.0 * scale), cap: DashLineCap.round, join: DashLineJoin.miter, dash: nil)

    canvas.drawText(
        text: label,
        x: cx,
        y: cy + 0.5 * scale,
        size: dMax(10.0, 14.5 * scale),
        weight: DashFontWeight.heavy,
        color: ink,
        align: DashTextAlign.center,
        skew: 0.16
    )
}

// MARK: - 6. Left 03 NITRO Vertical Slanted Bar

private func drawSpiderPopNitroColumn(
    canvas: DashCanvas,
    stage: DashRect,
    theme: SpiderPopModeTheme,
    ctx: DashThemeContext,
    alpha: Double
) {
    let u = dMin(stage.width / 1024.0, stage.height / 390.0)
    let x = stage.minX + stage.width * 0.036
    let topY = stage.minY + stage.height * 0.165
    let botY = stage.minY + stage.height * 0.725
    let segW = dClamp(stage.width * 0.032, 20.0, 38.0)
    let totalSegs = 12
    let slotH = (botY - topY) / Double(totalSegs)
    let segH = slotH * 0.68
    let slant = 5.5 * u

    // Resolve live NOS level: real Nitro reading when enabled, else speed/reserve visual meter
    let nosPct: Double
    if ctx.s.nitro.isEnabled || ctx.s.nitro.hasTank {
        nosPct = dClamp(ctx.s.nitro.levelPercent, 0.0, 100.0)
    } else if ctx.s.isSimulated {
        nosPct = dClamp(36.0 + ctx.fx.speedFrac * 64.0, 15.0, 100.0)
    } else {
        // When factory Nitro isn't enabled, reflect live reserve from battery/speed energy
        let reserve = ctx.battery.percent.map { Double($0) } ?? dClamp(30.0 + ctx.fx.speedFrac * 70.0, 20.0, 100.0)
        nosPct = dClamp(reserve, 0.0, 100.0)
    }

    let litCount = iClamp(roundInt((nosPct / 100.0) * Double(totalSegs)), 0, totalSegs)
    // Keep NOS segments crisp electric cyan even during BOOST for high-contrast cyan vs orange punch
    let activeColor = SpiderPopTokens.nitroCyan

    for idx in 0..<totalSegs {
        // Bottom-up index (0 = bottom segment, 11 = top segment)
        let rowFromTop = (totalSegs - 1) - idx
        let sy = topY + Double(rowFromTop) * slotH
        let isLit = idx < litCount

        let seg = DashPath()
        seg.moveTo(x + slant, sy)
        seg.lineTo(x + segW + slant, sy)
        seg.lineTo(x + segW, sy + segH)
        seg.lineTo(x, sy + segH)
        seg.close()

        if isLit {
            canvas.save()
            canvas.setShadow(blur: 7.0 * u, color: withAlpha(activeColor, 0.65 * alpha))
            canvas.fillPath(path: seg, color: withAlpha(activeColor, 0.96 * alpha))
            canvas.restore()
            canvas.strokePath(path: seg, color: withAlpha(SpiderPopTokens.inkBlack, 0.72 * alpha), lineWidth: 1.2 * u, cap: DashLineCap.butt, join: DashLineJoin.miter, dash: nil)
        } else {
            canvas.fillPath(path: seg, color: withAlpha(SpiderPopTokens.nitroEmpty, alpha))
        }
    }

    // 03 NITRO callout + curved arrow
    let labelX = x + segW + 24.0 * u
    let labelY = topY + (botY - topY) * 0.42
    drawGraffitiCallout(canvas: canvas, number: "03", title: "NITRO", x: labelX, y: labelY, align: DashTextAlign.left, scale: u * 0.96)
    drawComicArrow(
        canvas: canvas,
        from: DashPoint(x: labelX + 16.0 * u, y: labelY - 14.0 * u),
        control: DashPoint(x: labelX + 6.0 * u, y: labelY - 34.0 * u),
        to: DashPoint(x: x + segW + 10.0 * u, y: labelY - 40.0 * u),
        color: withAlpha(SpiderPopTokens.annotationLime, alpha),
        scale: u
    )

    // Bottom NOS + % readout
    let nosY = botY + 18.0 * u
    canvas.drawText(
        text: "NOS",
        x: x + segW * 0.5,
        y: nosY,
        size: dMax(8.5, 11.0 * u),
        weight: DashFontWeight.bold,
        color: withAlpha(SpiderPopTokens.mutedLabel, alpha),
        align: DashTextAlign.center,
        skew: 0.16
    )
    canvas.drawText(
        text: "\(roundInt(nosPct))%",
        x: x + segW * 0.5 + 4.0 * u,
        y: nosY + 21.0 * u,
        size: dMax(13.0, 21.0 * u),
        weight: DashFontWeight.heavy,
        color: withAlpha(SpiderPopTokens.paperWhite, alpha),
        align: DashTextAlign.center,
        monoDigits: true,
        skew: 0.18,
        strokeColor: withAlpha(SpiderPopTokens.inkBlack, alpha),
        strokeWidthPercent: -5.0
    )
}

// MARK: - 7. Center 01 SPEED Massive Halftone Pop-Art Display (+ PARKED Caution Tapes & LOCKED Stamp)

private func drawSpiderPopHeroSpeed(
    canvas: DashCanvas,
    cx: Double,
    cy: Double,
    stage: DashRect,
    scaleFactor: Double,
    theme: SpiderPopModeTheme,
    ctx: DashThemeContext
) {
    let u = dMin(stage.width / 1024.0, stage.height / 390.0) * scaleFactor

    // 1. Slanted Pop-Art Accent Ribbon Behind Speed Digits
    let ribW = stage.width * 0.465 * scaleFactor
    let ribH = stage.height * 0.255 * scaleFactor
    let tiltY = ribW * 0.068
    let rx0 = cx - ribW * 0.52
    let rx1 = cx + ribW * 0.48
    let ribbon = DashPath()
    ribbon.moveTo(rx0, cy - ribH * 0.44 + tiltY)
    ribbon.lineTo(rx1, cy - ribH * 0.44 - tiltY)
    ribbon.lineTo(rx1 + 12.0 * u, cy + ribH * 0.52 - tiltY)
    ribbon.lineTo(rx0 + 12.0 * u, cy + ribH * 0.52 + tiltY)
    ribbon.close()

    canvas.fillPath(path: ribbon, color: theme.bannerFill)

    // 2. Massive Pop-Art Speed Digits (Upper Cream White + Lower Halftone Dots + Offset Pop Shadow + Thick Black Outline)
    let speedText = dashboardSpeedText(ctx.s)
    let digitCount = strLen(speedText)
    let baseFontSize: Double
    if digitCount >= 3 {
        baseFontSize = 148.0 * u
    } else if digitCount == 2 {
        baseFontSize = 186.0 * u
    } else {
        baseFontSize = 192.0 * u
    }

    canvas.save()
    canvas.setFontDesign(design: DashFontDesign.standard)
    canvas.drawHalftoneText(
        text: speedText,
        x: cx,
        y: cy + 4.0 * u,
        size: baseFontSize,
        weight: DashFontWeight.heavy,
        fillColor: SpiderPopTokens.paperWhite,
        dotColor: SpiderPopTokens.halftoneInk,
        strokeColor: SpiderPopTokens.inkBlack,
        strokeWidth: dMax(4.0, 7.2 * u),
        shadowColor: theme.speedShadow,
        shadowOffsetX: 9.0 * u,
        shadowOffsetY: 7.5 * u,
        glowColor: withAlpha(theme.accent, 0.58),
        skew: 0.16,
        align: DashTextAlign.center,
        monoDigits: true,
        halftoneSplitFrac: 0.48,
        dotSpacing: dMax(5.8, 7.6 * u),
        dotRadius: dMax(1.6, 2.35 * u)
    )
    canvas.restore()

    // 3. KM/H unit directly beneath digits
    let kmhColor = (theme.mode == .parked) ? SpiderPopTokens.mutedLabel : theme.accent
    canvas.drawText(
        text: "KM/H",
        x: cx - 4.0 * u,
        y: cy + baseFontSize * 0.56 + 10.0 * u,
        size: dMax(12.0, 19.5 * u),
        weight: DashFontWeight.heavy,
        color: kmhColor,
        align: DashTextAlign.center,
        glowColor: withAlpha(kmhColor, 0.35),
        skew: 0.22,
        kern: 1.5 * u
    )

    // 4. 01 SPEED graffiti callout + curved arrow
    let callX = stage.minX + stage.width * 0.585
    let callY = stage.minY + stage.height * 0.088
    drawGraffitiCallout(canvas: canvas, number: "01", title: "SPEED", x: callX, y: callY, align: DashTextAlign.left, scale: u)
    drawComicArrow(
        canvas: canvas,
        from: DashPoint(x: callX + 26.0 * u, y: callY + 14.0 * u),
        control: DashPoint(x: callX + 22.0 * u, y: callY + 46.0 * u),
        to: DashPoint(x: callX - 18.0 * u, y: callY + 62.0 * u),
        color: SpiderPopTokens.annotationLime,
        scale: u
    )

    // 5. PARKED Mode Signature Overlay: Crossed Yellow & Crimson Caution Tapes + LOCKED Padlock Stamp!
    if theme.mode == .parked {
        drawParkedCautionTapesAndLock(
            canvas: canvas,
            cx: cx,
            cy: cy,
            stage: stage,
            u: u
        )
    }
}

private func drawParkedCautionTapesAndLock(
    canvas: DashCanvas,
    cx: Double,
    cy: Double,
    stage: DashRect,
    u: Double
) {
    let tapeW = stage.width * 0.525
    let tapeH = dMax(24.0, 36.0 * u)

    // Tape 1 (Behind): Yellow/Black diagonal warning ribbon tilting downward-right (+11.5 deg)
    drawHazardCautionTape(
        canvas: canvas,
        cx: cx + 10.0 * u,
        cy: cy - 16.0 * u,
        width: tapeW,
        height: tapeH,
        angleDeg: 11.5,
        tapeColor: SpiderPopTokens.cautionYellow,
        label: "PARKED",
        u: u
    )

    // Tape 2 (Front): Crimson/Black diagonal warning ribbon tilting upward-right (-10.5 deg)
    drawHazardCautionTape(
        canvas: canvas,
        cx: cx + 2.0 * u,
        cy: cy - 6.0 * u,
        width: tapeW * 1.12,
        height: tapeH * 1.04,
        angleDeg: -10.5,
        tapeColor: SpiderPopTokens.cautionRed,
        label: "PARKED",
        u: u
    )

    // Tilted LOCKED comic padlock stamp at bottom-right of speed digits
    drawLockedComicStamp(
        canvas: canvas,
        cx: cx + stage.width * 0.132,
        cy: cy + stage.height * 0.145,
        size: dMax(68.0, 108.0 * u),
        u: u
    )
}

private func drawHazardCautionTape(
    canvas: DashCanvas,
    cx: Double,
    cy: Double,
    width: Double,
    height: Double,
    angleDeg: Double,
    tapeColor: DashColor,
    label: String,
    u: Double
) {
    let rad = angleDeg * DASH_PI / 180.0
    let cosA = dCos(rad)
    let sinA = dSin(rad)

    func pt(_ lx: Double, _ ly: Double) -> DashPoint {
        DashPoint(
            x: cx + lx * cosA - ly * sinA,
            y: cy + lx * sinA + ly * cosA
        )
    }

    let hw = width * 0.5
    let hh = height * 0.5
    let notch = height * 0.34

    // Notched ribbon polygon
    let ribbon = DashPath()
    let p0 = pt(-hw, -hh)
    let p1 = pt(hw, -hh)
    let p2 = pt(hw - notch, 0.0)
    let p3 = pt(hw, hh)
    let p4 = pt(-hw, hh)
    let p5 = pt(-hw + notch, 0.0)
    ribbon.moveTo(p0.x, p0.y)
    ribbon.lineTo(p1.x, p1.y)
    ribbon.lineTo(p2.x, p2.y)
    ribbon.lineTo(p3.x, p3.y)
    ribbon.lineTo(p4.x, p4.y)
    ribbon.lineTo(p5.x, p5.y)
    ribbon.close()

    // Hard comic drop shadow
    canvas.save()
    canvas.translate(dx: 4.0 * u, dy: 5.0 * u)
    canvas.fillPath(path: ribbon, color: withAlpha(SpiderPopTokens.inkBlack, 0.65))
    canvas.restore()

    // Base tape fill + clipped diagonal black hazard stripes
    canvas.save()
    canvas.clipPath(path: ribbon, evenOdd: false)
    canvas.fillPath(path: ribbon, color: tapeColor)

    let stripeStep = height * 1.18
    let stripeW = height * 0.42
    var sx = -hw - height
    while sx < hw + height {
        let s0 = pt(sx, -hh - 4.0)
        let s1 = pt(sx + stripeW, -hh - 4.0)
        let s2 = pt(sx + stripeW - height * 0.55, hh + 4.0)
        let s3 = pt(sx - height * 0.55, hh + 4.0)
        let spath = DashPath()
        spath.moveTo(s0.x, s0.y)
        spath.lineTo(s1.x, s1.y)
        spath.lineTo(s2.x, s2.y)
        spath.lineTo(s3.x, s3.y)
        spath.close()
        canvas.fillPath(path: spath, color: SpiderPopTokens.inkBlack)
        sx += stripeStep
    }
    canvas.restore()

    // Crisp black outline
    canvas.strokePath(path: ribbon, color: SpiderPopTokens.inkBlack, lineWidth: dMax(1.6, 2.2 * u), cap: DashLineCap.butt, join: DashLineJoin.miter, dash: nil)

    // Repeated bold rotated "PARKED" text stamps along tape (two-pass outer black stroke + crisp white fill)
    let offsets = [-width * 0.30, 0.0, width * 0.30]
    let fontSize = dMax(11.0, height * 0.58)
    for ox in offsets {
        let lp = pt(ox, 0.0)
        canvas.drawRotatedText(
            text: label,
            x: lp.x,
            y: lp.y,
            size: fontSize,
            weight: DashFontWeight.heavy,
            color: SpiderPopTokens.paperWhite,
            strokeColor: SpiderPopTokens.inkBlack,
            strokeWidthPercent: 22.0,
            angleDeg: angleDeg,
            skew: 0.16
        )
    }
}

private func drawLockedComicStamp(
    canvas: DashCanvas,
    cx: Double,
    cy: Double,
    size: Double,
    u: Double
) {
    let rad = -7.5 * DASH_PI / 180.0
    let cosA = dCos(rad)
    let sinA = dSin(rad)
    let hs = size * 0.5

    func pt(_ lx: Double, _ ly: Double) -> DashPoint {
        DashPoint(
            x: cx + lx * cosA - ly * sinA,
            y: cy + lx * sinA + ly * cosA
        )
    }

    let card = DashPath()
    let c0 = pt(-hs, -hs)
    let c1 = pt(hs, -hs)
    let c2 = pt(hs, hs)
    let c3 = pt(-hs, hs)
    card.moveTo(c0.x, c0.y)
    card.lineTo(c1.x, c1.y)
    card.lineTo(c2.x, c2.y)
    card.lineTo(c3.x, c3.y)
    card.close()

    // Neon pink outer glow + solid card fill
    canvas.save()
    canvas.setShadow(blur: 14.0 * u, color: withAlpha(SpiderPopTokens.neonPink, 0.85))
    canvas.fillPath(path: card, color: SpiderPopTokens.paperWhite)
    canvas.restore()

    // Inner gray-violet halftone field
    let ins = hs * 0.86
    let inner = DashPath()
    let i0 = pt(-ins, -ins)
    let i1 = pt(ins, -ins)
    let i2 = pt(ins, ins)
    let i3 = pt(-ins, ins)
    inner.moveTo(i0.x, i0.y)
    inner.lineTo(i1.x, i1.y)
    inner.lineTo(i2.x, i2.y)
    inner.lineTo(i3.x, i3.y)
    inner.close()

    canvas.save()
    canvas.clipPath(path: inner, evenOdd: false)
    canvas.fillPath(path: inner, color: rgba(154.0, 148.0, 168.0))
    let step = dMax(6.0, 8.2 * u)
    let dotR = dMax(1.4, 2.2 * u)
    var gy = -ins
    var row = 0
    while gy <= ins {
        var gx = -ins + (row % 2 == 0 ? 0.0 : step * 0.5)
        while gx <= ins {
            let dp = pt(gx, gy)
            canvas.fillCircle(cx: dp.x, cy: dp.y, radius: dotR, color: rgba(94.0, 88.0, 110.0, 0.72))
            gx += step
        }
        gy += step
        row += 1
    }
    canvas.restore()

    // Padlock shackle + body (crisp black-outlined cream white)
    let bodyW = size * 0.44
    let bodyH = size * 0.34
    let bodyTop = -size * 0.08
    let shackleW = size * 0.28
    let shackleTop = -size * 0.31

    let shackle = DashPath()
    let sh0 = pt(-shackleW * 0.5, bodyTop + 2.0 * u)
    let sh1 = pt(-shackleW * 0.5, shackleTop)
    let sh2 = pt(shackleW * 0.5, shackleTop)
    let sh3 = pt(shackleW * 0.5, bodyTop + 2.0 * u)
    shackle.moveTo(sh0.x, sh0.y)
    shackle.lineTo(sh1.x, sh1.y)
    shackle.lineTo(sh2.x, sh2.y)
    shackle.lineTo(sh3.x, sh3.y)
    canvas.strokePath(path: shackle, color: SpiderPopTokens.inkBlack, lineWidth: dMax(4.0, 7.0 * u), cap: DashLineCap.round, join: DashLineJoin.round, dash: nil)
    canvas.strokePath(path: shackle, color: SpiderPopTokens.paperWhite, lineWidth: dMax(2.0, 3.2 * u), cap: DashLineCap.round, join: DashLineJoin.round, dash: nil)

    let lockBody = DashPath()
    let lb0 = pt(-bodyW * 0.5, bodyTop)
    let lb1 = pt(bodyW * 0.5, bodyTop)
    let lb2 = pt(bodyW * 0.5, bodyTop + bodyH)
    let lb3 = pt(-bodyW * 0.5, bodyTop + bodyH)
    lockBody.moveTo(lb0.x, lb0.y)
    lockBody.lineTo(lb1.x, lb1.y)
    lockBody.lineTo(lb2.x, lb2.y)
    lockBody.lineTo(lb3.x, lb3.y)
    lockBody.close()
    canvas.fillPath(path: lockBody, color: SpiderPopTokens.paperWhite)
    canvas.strokePath(path: lockBody, color: SpiderPopTokens.inkBlack, lineWidth: dMax(2.5, 4.0 * u), cap: DashLineCap.butt, join: DashLineJoin.miter, dash: nil)

    // Keyhole inside padlock
    let kh = pt(0.0, bodyTop + bodyH * 0.44)
    let khBot = pt(0.0, bodyTop + bodyH * 0.72)
    canvas.fillCircle(cx: kh.x, cy: kh.y, radius: dMax(2.4, 4.0 * u), color: SpiderPopTokens.inkBlack)
    canvas.drawLine(x1: kh.x, y1: kh.y, x2: khBot.x, y2: khBot.y, color: SpiderPopTokens.inkBlack, width: dMax(2.2, 3.6 * u), cap: DashLineCap.round)

    // "LOCKED" caption at bottom of stamp (bold two-pass comic outline)
    let lp = pt(0.0, size * 0.355)
    canvas.drawRotatedText(
        text: "LOCKED",
        x: lp.x,
        y: lp.y,
        size: dMax(10.0, 15.5 * u),
        weight: DashFontWeight.heavy,
        color: SpiderPopTokens.paperWhite,
        strokeColor: SpiderPopTokens.inkBlack,
        strokeWidthPercent: 24.0,
        angleDeg: -7.5,
        skew: 0.16
    )
}

// MARK: - 8. Right Panel: 02 GEAR Chamfered Comic Card + 05 OUTPUT Power Box

private func drawSpiderPopRightPanel(
    canvas: DashCanvas,
    stage: DashRect,
    theme: SpiderPopModeTheme,
    ctx: DashThemeContext
) {
    let u = dMin(stage.width / 1024.0, stage.height / 390.0)
    let cardSize = dClamp(stage.height * 0.420, 94.0, 190.0)
    let cardCx = stage.minX + stage.width * 0.812
    let cardCy = stage.minY + stage.height * 0.338
    let cardRect = DashRect(x: cardCx - cardSize * 0.5, y: cardCy - cardSize * 0.5, width: cardSize, height: cardSize)

    // 1. Spiky comic starburst behind gear card when PARKED or during gear shift burst!
    let shiftBurst = dMax(theme.mode == .parked ? 0.92 : 0.0, ctx.fx.gearShiftPulse)
    if shiftBurst > 0.05 {
        drawComicStarburst(
            canvas: canvas,
            cx: cardCx,
            cy: cardCy,
            outerR: cardSize * (0.76 + 0.10 * shiftBurst),
            innerR: cardSize * 0.50,
            spikes: 11,
            color: withAlpha(theme.mode == .parked ? SpiderPopTokens.neonViolet : theme.accent, 0.86 * shiftBurst)
        )
    }

    // 2. Four Purple/Neon Viewfinder Corner Brackets
    drawViewfinderBrackets(
        canvas: canvas,
        rect: cardRect.insetBy(dx: -16.0 * u, dy: -16.0 * u),
        armLen: 26.0 * u,
        color: SpiderPopTokens.neonViolet,
        lineWidth: dMax(2.0, 3.0 * u)
    )

    // 3. Chamfered Asymmetric Gear Card (cut top-left & bottom-right)
    let cut = cardSize * 0.125
    let cardPath = makeChamferedCardPath(rect: cardRect, cut: cut)

    // Hard offset black comic drop shadow
    canvas.save()
    canvas.translate(dx: 7.0 * u, dy: 7.0 * u)
    canvas.fillPath(path: cardPath, color: SpiderPopTokens.inkBlack)
    canvas.restore()

    // Outer thin glowing offset frame
    let framePath = makeChamferedCardPath(rect: cardRect.insetBy(dx: -4.5 * u, dy: -4.5 * u), cut: cut * 1.05)
    canvas.save()
    canvas.setShadow(blur: 10.0 * u, color: withAlpha(theme.accent, 0.72))
    canvas.strokePath(path: framePath, color: withAlpha(lightenColor(theme.accent, 0.35), 0.90), lineWidth: dMax(1.5, 2.0 * u), cap: DashLineCap.butt, join: DashLineJoin.miter, dash: nil)
    canvas.restore()

    // Card solid fill + crisp black border
    canvas.fillPath(path: cardPath, color: theme.accent)
    canvas.strokePath(path: cardPath, color: SpiderPopTokens.inkBlack, lineWidth: dMax(2.2, 3.0 * u), cap: DashLineCap.butt, join: DashLineJoin.miter, dash: nil)

    // Giant Italic Gear Letter (P / E / D / S) with warm orange micro-offset + crisp two-pass comic outline
    let gearFontSize = cardSize * (strLen(theme.gearLetter) > 1 ? 0.52 : 0.70)
    canvas.drawRotatedText(
        text: theme.gearLetter,
        x: cardCx - 3.5 * u,
        y: cardCy + 3.0 * u,
        size: gearFontSize,
        weight: DashFontWeight.heavy,
        color: SpiderPopTokens.boostOrange,
        strokeColor: nil,
        strokeWidthPercent: 0.0,
        angleDeg: 0.0,
        skew: 0.16
    )
    canvas.drawRotatedText(
        text: theme.gearLetter,
        x: cardCx,
        y: cardCy + 2.0 * u,
        size: gearFontSize,
        weight: DashFontWeight.heavy,
        color: SpiderPopTokens.paperWhite,
        strokeColor: SpiderPopTokens.inkBlack,
        strokeWidthPercent: 14.0,
        angleDeg: 0.0,
        skew: 0.16
    )

    // 4. 02 GEAR callout + curved arrow pointing into card top-right
    let gearCallX = cardRect.minX + cardSize * 0.16
    let gearCallY = stage.minY + stage.height * 0.088
    drawGraffitiCallout(canvas: canvas, number: "02", title: "GEAR", x: gearCallX, y: gearCallY, align: DashTextAlign.left, scale: u)
    drawComicArrow(
        canvas: canvas,
        from: DashPoint(x: gearCallX + 56.0 * u, y: gearCallY - 3.0 * u),
        control: DashPoint(x: cardRect.maxX - 18.0 * u, y: gearCallY - 6.0 * u),
        to: DashPoint(x: cardRect.maxX - 10.0 * u, y: cardRect.minY - 8.0 * u),
        color: SpiderPopTokens.annotationLime,
        scale: u
    )

    // Caption under gear card (PARK / ECO / STD / SPORT)
    let capY = cardRect.maxY + 23.0 * u
    canvas.drawText(
        text: theme.gearCaption,
        x: cardCx,
        y: capY,
        size: dMax(10.0, 13.5 * u),
        weight: DashFontWeight.bold,
        color: SpiderPopTokens.mutedLabel,
        align: DashTextAlign.center,
        skew: 0.16,
        kern: 2.0 * u
    )

    // 5. 05 OUTPUT Neon-Lime Box (clean clearance above 04 POWER bar)
    let outW = dClamp(stage.width * 0.156, 118.0, 178.0)
    let outH = dClamp(stage.height * 0.145, 46.0, 66.0)
    let outRect = DashRect(
        x: cardCx + cardSize * 0.02,
        y: capY + 10.0 * u,
        width: dMin(outW, stage.maxX - (cardCx + cardSize * 0.02) - 14.0 * u),
        height: outH
    )
    drawSpiderPopOutputBox(canvas: canvas, rect: outRect, theme: theme, ctx: ctx, u: u, showCallout: true)
}

private func drawSpiderPopCompactRightDock(
    canvas: DashCanvas,
    stage: DashRect,
    keepout: DashRect,
    theme: SpiderPopModeTheme,
    ctx: DashThemeContext
) {
    // Ninebot 5"/7"/4.3" screen with native top-right floating card keepout:
    // Place compact Gear Badge + Output Box cleanly BELOW the native keepout!
    let u = dMin(stage.width / 1024.0, stage.height / 390.0)
    let dockX = keepout.minX + 6.0 * u
    let dockY = keepout.maxY + 10.0 * u
    let availW = dMax(120.0, stage.maxX - dockX - 8.0 * u)
    let availH = dMax(54.0, stage.maxY - dockY - 76.0 * u)

    let gearSize = dMin(availH, availW * 0.34)
    let gearRect = DashRect(x: dockX, y: dockY, width: gearSize, height: gearSize)
    let gearPath = makeChamferedCardPath(rect: gearRect, cut: gearSize * 0.16)
    canvas.fillPath(path: gearPath, color: theme.accent)
    canvas.strokePath(path: gearPath, color: SpiderPopTokens.inkBlack, lineWidth: 2.0, cap: DashLineCap.butt, join: DashLineJoin.miter, dash: nil)
    canvas.drawText(
        text: theme.gearLetter,
        x: gearRect.midX,
        y: gearRect.midY + 1.0,
        size: gearSize * 0.64,
        weight: DashFontWeight.heavy,
        color: SpiderPopTokens.paperWhite,
        align: DashTextAlign.center,
        skew: 0.16,
        strokeColor: SpiderPopTokens.inkBlack,
        strokeWidthPercent: -6.5
    )

    let outRect = DashRect(
        x: gearRect.maxX + 8.0 * u,
        y: dockY,
        width: dMax(84.0, availW - gearSize - 8.0 * u),
        height: gearSize
    )
    drawSpiderPopOutputBox(canvas: canvas, rect: outRect, theme: theme, ctx: ctx, u: u * 0.9, showCallout: false)
}

private func drawSpiderPopOutputBox(
    canvas: DashCanvas,
    rect: DashRect,
    theme: SpiderPopModeTheme,
    ctx: DashThemeContext,
    u: Double,
    showCallout: Bool
) {
    let boxPath = makeChamferedCardPath(rect: rect, cut: 8.0 * u)
    canvas.fillPath(path: boxPath, color: rgba(14.0, 10.0, 24.0, 0.84))

    canvas.save()
    canvas.setShadow(blur: 8.0 * u, color: withAlpha(SpiderPopTokens.annotationLime, 0.65))
    canvas.strokePath(
        path: boxPath,
        color: SpiderPopTokens.annotationLime,
        lineWidth: dMax(1.6, 2.2 * u),
        cap: DashLineCap.butt,
        join: DashLineJoin.miter,
        dash: nil
    )
    canvas.restore()

    if showCallout {
        let lblX = rect.minX - 14.0 * u
        let lblY = rect.midY + 3.0 * u
        drawGraffitiCallout(canvas: canvas, number: "05", title: "OUTPUT", x: lblX, y: lblY, align: DashTextAlign.right, scale: u * 0.95)
        canvas.drawLine(
            x1: rect.minX - 10.0 * u, y1: rect.midY,
            x2: rect.minX, y2: rect.midY,
            color: SpiderPopTokens.annotationLime,
            width: dMax(1.6, 2.0 * u),
            cap: DashLineCap.round
        )
    }

    let valText: String
    let pctText: String
    let unitText: String
    let valColor: DashColor
    let pctColor: DashColor

    if let watts = ctx.power.watts {
        let kw = watts / 1000.0
        valText = fmt1(kw)
        unitText = "KW"
        if watts <= -120.0 {
            pctText = "REGEN"
            valColor = SpiderPopTokens.regenGreen
            pctColor = SpiderPopTokens.regenGreen
        } else {
            let maxScaleW = dMax(8000.0, ctx.power.outputScale)
            let pct = iClamp(roundInt((dMax(0.0, watts) / maxScaleW) * 100.0), 0, 100)
            pctText = "\(pct)%"
            valColor = SpiderPopTokens.paperWhite
            pctColor = (pct >= 90) ? theme.accent : lightenColor(theme.accent, 0.25)
        }
    } else {
        // Phone GPS-only fallback: clean Longitudinal G readout
        valText = fmtSigned2(ctx.s.longitudinalG)
        pctText = (ctx.s.longitudinalG < -0.05) ? "BRK" : "ACC"
        unitText = "G"
        valColor = (ctx.s.longitudinalG < -0.05) ? SpiderPopTokens.regenGreen : SpiderPopTokens.paperWhite
        pctColor = theme.accent
    }

    canvas.drawRotatedText(
        text: valText,
        x: rect.minX + rect.width * 0.37,
        y: rect.midY + 2.0 * u,
        size: dClamp(rect.height * 0.62, 18.0, 38.0),
        weight: DashFontWeight.heavy,
        color: valColor,
        strokeColor: SpiderPopTokens.inkBlack,
        strokeWidthPercent: 14.0,
        angleDeg: 0.0,
        skew: 0.16
    )

    canvas.drawText(
        text: pctText,
        x: rect.maxX - 10.0 * u,
        y: rect.minY + rect.height * 0.28,
        size: dClamp(rect.height * 0.24, 9.5, 14.5),
        weight: DashFontWeight.heavy,
        color: pctColor,
        align: DashTextAlign.right,
        monoDigits: true,
        skew: 0.14
    )

    canvas.drawText(
        text: unitText,
        x: rect.maxX - 10.0 * u,
        y: rect.maxY - rect.height * 0.26,
        size: dClamp(rect.height * 0.22, 9.0, 13.5),
        weight: DashFontWeight.bold,
        color: SpiderPopTokens.mutedLabel,
        align: DashTextAlign.right,
        skew: 0.16
    )
}

private func makeChamferedCardPath(rect: DashRect, cut: Double) -> DashPath {
    let c = dClamp(cut, 2.0, dMin(rect.width, rect.height) * 0.3)
    let p = DashPath()
    p.moveTo(rect.minX + c, rect.minY)
    p.lineTo(rect.maxX, rect.minY)
    p.lineTo(rect.maxX, rect.maxY - c)
    p.lineTo(rect.maxX - c, rect.maxY)
    p.lineTo(rect.minX, rect.maxY)
    p.lineTo(rect.minX, rect.minY + c)
    p.close()
    return p
}

private func drawViewfinderBrackets(
    canvas: DashCanvas,
    rect: DashRect,
    armLen: Double,
    color: DashColor,
    lineWidth: Double
) {
    let p = DashPath()
    // Top-left
    p.moveTo(rect.minX, rect.minY + armLen)
    p.lineTo(rect.minX, rect.minY)
    p.lineTo(rect.minX + armLen, rect.minY)
    // Top-right
    p.moveTo(rect.maxX - armLen, rect.minY)
    p.lineTo(rect.maxX, rect.minY)
    p.lineTo(rect.maxX, rect.minY + armLen)
    // Bottom-right
    p.moveTo(rect.maxX, rect.maxY - armLen)
    p.lineTo(rect.maxX, rect.maxY)
    p.lineTo(rect.maxX - armLen, rect.maxY)
    // Bottom-left
    p.moveTo(rect.minX + armLen, rect.maxY)
    p.lineTo(rect.minX, rect.maxY)
    p.lineTo(rect.minX, rect.maxY - armLen)
    strokeNeon(canvas, path: p, color: color, lineWidth: lineWidth)
}

private func drawComicStarburst(
    canvas: DashCanvas,
    cx: Double,
    cy: Double,
    outerR: Double,
    innerR: Double,
    spikes: Int,
    color: DashColor
) {
    let n = iMax(5, spikes) * 2
    let p = DashPath()
    for i in 0..<n {
        let a = (Double(i) / Double(n)) * DASH_PI * 2.0 - DASH_PI * 0.5
        let jitter = (i % 2 == 0) ? (0.90 + 0.20 * hashUnit(i, 19)) : (0.92 + 0.14 * hashUnit(i, 43))
        let r = ((i % 2 == 0) ? outerR : innerR) * jitter
        let x = cx + dCos(a) * r
        let y = cy + dSin(a) * r
        if i == 0 { p.moveTo(x, y) } else { p.lineTo(x, y) }
    }
    p.close()
    canvas.fillPath(path: p, color: color)
}

// MARK: - 9. Bottom-Center 04 POWER Bidirectional Organic Graffiti Power Bar

private func drawSpiderPopPowerBar(
    canvas: DashCanvas,
    stage: DashRect,
    theme: SpiderPopModeTheme,
    ctx: DashThemeContext
) {
    let u = dMin(stage.width / 1024.0, stage.height / 390.0)
    let barLeft = stage.minX + stage.width * 0.095
    let barRight = stage.minX + stage.width * 0.930
    let barY = stage.maxY - stage.height * 0.145
    let halfH = dMax(8.0, 12.0 * u)

    // Zero point sits at 20% from left (mirroring -2 kW .. 0 .. 8 kW)
    let zeroX = barLeft + (barRight - barLeft) * 0.206
    let posSpan = barRight - zeroX
    let negSpan = zeroX - barLeft

    // Organic hand-drawn dark track silhouette
    let track = makeOrganicBrushBar(x0: barLeft, x1: barRight, cy: barY, halfH: halfH, seed: 7)
    canvas.fillPath(path: track, color: SpiderPopTokens.trackDark)

    // Crimson high-power zone cap on far right (top ~12.5%)
    let capStart = barRight - posSpan * 0.125
    let capPath = makeOrganicBrushBar(x0: capStart, x1: barRight, cy: barY, halfH: halfH * 0.88, seed: 23)
    canvas.fillPath(path: capPath, color: SpiderPopTokens.redlineCap)

    // Compute signed load fraction (-1.0 regen ... +1.0 max output)
    let maxKW = dMax(8.0, ceilDouble(ctx.power.outputScale / 1000.0))
    let signedFrac: Double
    if let watts = ctx.power.watts {
        let kw = watts / 1000.0
        if kw >= 0.0 {
            signedFrac = dClamp(kw / maxKW, 0.0, 1.0)
        } else {
            signedFrac = -dClamp(dAbs(kw) / 2.0, 0.0, 1.0)
        }
    } else {
        signedFrac = dClamp(ctx.s.longitudinalG / 0.85, -1.0, 1.0)
    }

    // Active organic fill + crisp vertical white needle marker
    var markerX = zeroX
    if signedFrac > 0.015 {
        let fillEnd = zeroX + posSpan * signedFrac
        markerX = fillEnd
        let fillPath = makeOrganicBrushBar(x0: zeroX, x1: fillEnd, cy: barY, halfH: halfH * 0.96, seed: 41)
        canvas.save()
        canvas.setShadow(blur: 12.0 * u, color: withAlpha(theme.powerFill, 0.72))
        canvas.fillPath(path: fillPath, color: theme.powerFill)
        canvas.restore()
    } else if signedFrac < -0.015 {
        let fillStart = zeroX - negSpan * dAbs(signedFrac)
        markerX = fillStart
        let fillPath = makeOrganicBrushBar(x0: fillStart, x1: zeroX, cy: barY, halfH: halfH * 0.96, seed: 59)
        canvas.save()
        canvas.setShadow(blur: 12.0 * u, color: withAlpha(SpiderPopTokens.regenGreen, 0.78))
        canvas.fillPath(path: fillPath, color: SpiderPopTokens.regenGreen)
        canvas.restore()
    }

    // Crisp vertical white needle cap
    canvas.save()
    canvas.setShadow(blur: 6.0 * u, color: rgba(255.0, 255.0, 255.0, 0.85))
    canvas.drawLine(
        x1: markerX, y1: barY - halfH * 1.38,
        x2: markerX, y2: barY + halfH * 1.38,
        color: SpiderPopTokens.paperWhite,
        width: dMax(2.8, 3.8 * u),
        cap: DashLineCap.round
    )
    canvas.restore()

    // Scale labels (-2, 0, 8 KW)
    let tickY = barY + halfH + 17.0 * u
    let tickSize = dMax(9.0, 12.5 * u)
    canvas.drawText(text: "-2", x: barLeft + 8.0 * u, y: tickY, size: tickSize, weight: DashFontWeight.bold, color: SpiderPopTokens.mutedLabel, align: DashTextAlign.center, monoDigits: true, skew: 0.16)
    canvas.drawText(text: "0", x: zeroX, y: tickY, size: tickSize, weight: DashFontWeight.bold, color: SpiderPopTokens.mutedLabel, align: DashTextAlign.center, monoDigits: true, skew: 0.16)
    canvas.drawText(text: "\(roundInt(maxKW)) KW", x: barRight - 14.0 * u, y: tickY, size: tickSize, weight: DashFontWeight.bold, color: SpiderPopTokens.mutedLabel, align: DashTextAlign.right, monoDigits: true, skew: 0.16)

    // 04 POWER callout + curved lime arrow pointing up-right to bar
    let pCallX = zeroX + posSpan * 0.125
    let pCallY = tickY + 12.0 * u
    drawGraffitiCallout(canvas: canvas, number: "04", title: "POWER", x: pCallX, y: pCallY, align: DashTextAlign.left, scale: u * 0.96)
    drawComicArrow(
        canvas: canvas,
        from: DashPoint(x: pCallX + 62.0 * u, y: pCallY - 3.0 * u),
        control: DashPoint(x: pCallX + 86.0 * u, y: pCallY - 12.0 * u),
        to: DashPoint(x: pCallX + 100.0 * u, y: barY + halfH + 3.0 * u),
        color: SpiderPopTokens.annotationLime,
        scale: u
    )
}

private func makeOrganicBrushBar(x0: Double, x1: Double, cy: Double, halfH: Double, seed: Int) -> DashPath {
    let span = dMax(4.0, x1 - x0)
    let segs = iClamp(roundInt(span / 36.0), 4, 22)
    let p = DashPath()
    p.moveTo(x0, cy)

    // Upper organic edge
    for i in 1..<segs {
        let t = Double(i) / Double(segs)
        let taper = dMin(1.0, dMin(t * 6.0, (1.0 - t) * 6.0))
        let wobble = 0.84 + 0.24 * hashUnit(i, seed)
        p.lineTo(x0 + span * t, cy - halfH * taper * wobble)
    }
    p.lineTo(x1, cy)

    // Lower organic edge
    var j = segs - 1
    while j >= 1 {
        let t = Double(j) / Double(segs)
        let taper = dMin(1.0, dMin(t * 6.0, (1.0 - t) * 6.0))
        let wobble = 0.84 + 0.24 * hashUnit(j + 100, seed + 17)
        p.lineTo(x0 + span * t, cy + halfH * taper * wobble)
        j -= 1
    }
    p.close()
    return p
}

// MARK: - 10. Top Status Bar & Fixed Bottom Telemetry Strip

private func drawSpiderPopTopBar(
    canvas: DashCanvas,
    rect: DashRect,
    theme: SpiderPopModeTheme,
    ctx: DashThemeContext
) {
    let u = dMin(rect.width / 1024.0, rect.height / 45.0)
    canvas.fillRect(rect: rect, color: SpiderPopTokens.topBarBg)
    canvas.drawLine(
        x1: rect.minX, y1: rect.maxY - 1.0,
        x2: rect.maxX, y2: rect.maxY - 1.0,
        color: rgba(255.0, 255.0, 255.0, 0.08),
        width: 1.0, cap: DashLineCap.butt
    )

    let cy = rect.midY
    // Left: Bold 24h Clock
    canvas.drawText(
        text: snapshotClockText(ctx.s),
        x: rect.minX + 18.0 * u,
        y: cy + 1.0 * u,
        size: dMax(16.0, 26.0 * u),
        weight: DashFontWeight.heavy,
        color: SpiderPopTokens.paperWhite,
        align: DashTextAlign.left,
        monoDigits: true
    )

    // Signal strength bars (reflects BLE / live telemetry connection)
    let sigX = rect.minX + 160.0 * u
    let sigActive = ctx.s.bleConnected || ctx.s.hasGPSFix || ctx.s.isSimulated
    for i in 0..<4 {
        let bh = (7.0 + Double(i) * 4.2) * u
        let bx = sigX + Double(i) * 6.5 * u
        let col = sigActive ? rgba(210.0, 224.0, 240.0, 0.90) : rgba(110.0, 108.0, 124.0, 0.55)
        canvas.fillRect(rect: DashRect(x: bx, y: cy + 10.0 * u - bh, width: 3.4 * u, height: bh), color: col)
    }

    // GPS satellite indicator dot + source pill
    let src = sourceIndicator(s: ctx.s, darkStyle: true)
    let srcX = sigX + 46.0 * u
    canvas.fillCircle(cx: srcX, cy: cy, radius: 4.5 * u, color: src.color)
    canvas.drawText(
        text: src.label,
        x: srcX + 10.0 * u,
        y: cy + 0.5 * u,
        size: dMax(9.5, 12.5 * u),
        weight: DashFontWeight.bold,
        color: rgba(216.0, 224.0, 240.0, 0.88),
        align: DashTextAlign.left
    )

    // Headlight indicator emblem (blue high-beam / crisp status glyph)
    let beamX = rect.minX + rect.width * 0.31
    let beamCol = (theme.mode == .parked) ? rgba(90.0, 126.0, 210.0, 0.65) : rgba(82.0, 152.0, 255.0, 0.95)
    canvas.drawArc(cx: beamX + 6.0 * u, cy: cy, radius: 8.5 * u, startDeg: -90.0, endDeg: 90.0, color: beamCol, lineWidth: 2.2 * u, cap: DashLineCap.round)
    canvas.drawLine(x1: beamX + 6.0 * u, y1: cy - 8.5 * u, x2: beamX + 6.0 * u, y2: cy + 8.5 * u, color: beamCol, width: 2.0 * u, cap: DashLineCap.round)
    for dy in [-5.0, 0.0, 5.0] {
        canvas.drawLine(x1: beamX - 8.0 * u, y1: cy + dy * u, x2: beamX + 2.0 * u, y2: cy + dy * u, color: beamCol, width: 1.8 * u, cap: DashLineCap.round)
    }

    // Right side: Position lamp icon + Mode status badges + Weather temperature
    let rightEnd = rect.maxX - 18.0 * u
    let tempText: String
    if let tc = ctx.s.weather.temperatureC {
        tempText = "\(roundInt(tc))°C"
    } else {
        tempText = "--°C"
    }
    canvas.drawText(
        text: tempText,
        x: rightEnd,
        y: cy + 0.5 * u,
        size: dMax(13.0, 19.5 * u),
        weight: DashFontWeight.bold,
        color: SpiderPopTokens.paperWhite,
        align: DashTextAlign.right,
        monoDigits: true
    )

    // Small weather sun glyph left of temperature
    let sunX = rightEnd - 72.0 * u
    let sunCol = ctx.s.weather.temperatureC != nil ? SpiderPopTokens.neonYellow : rgba(140.0, 144.0, 160.0, 0.72)
    canvas.fillCircle(cx: sunX, cy: cy, radius: 5.5 * u, color: sunCol)
    for i in 0..<8 {
        let a = Double(i) * DASH_PI / 4.0
        canvas.drawLine(
            x1: sunX + dCos(a) * 8.0 * u, y1: cy + dSin(a) * 8.0 * u,
            x2: sunX + dCos(a) * 10.5 * u, y2: cy + dSin(a) * 10.5 * u,
            color: sunCol, width: 1.5 * u, cap: DashLineCap.round
        )
    }

    // ABS & TCS stylized amber badges (signature moto cluster touch)
    let absX = rect.minX + rect.width * 0.735
    let amber = rgba(235.0, 168.0, 44.0, theme.mode == .parked ? 0.85 : 0.42)
    canvas.drawArc(cx: absX, cy: cy, radius: 11.5 * u, startDeg: 0.0, endDeg: 360.0, color: amber, lineWidth: 1.8 * u, cap: DashLineCap.round)
    canvas.drawText(text: "ABS", x: absX, y: cy + 0.5 * u, size: dMax(7.5, 9.0 * u), weight: DashFontWeight.heavy, color: amber, align: DashTextAlign.center)

    let tcsX = absX - 42.0 * u
    canvas.drawText(text: "TCS", x: tcsX, y: cy - 3.5 * u, size: dMax(7.5, 9.0 * u), weight: DashFontWeight.heavy, color: amber, align: DashTextAlign.center)
    canvas.drawText(text: theme.mode == .sport || theme.mode == .boost ? "ON" : "STD", x: tcsX, y: cy + 6.5 * u, size: dMax(7.0, 8.2 * u), weight: DashFontWeight.bold, color: amber, align: DashTextAlign.center)

    // Green position lights glyph
    let posX = tcsX - 42.0 * u
    let posCol = SpiderPopTokens.readyGreen
    canvas.drawArc(cx: posX - 4.0 * u, cy: cy, radius: 5.5 * u, startDeg: 90.0, endDeg: 270.0, color: posCol, lineWidth: 2.0 * u, cap: DashLineCap.round)
    canvas.drawArc(cx: posX + 4.0 * u, cy: cy, radius: 5.5 * u, startDeg: -90.0, endDeg: 90.0, color: posCol, lineWidth: 2.0 * u, cap: DashLineCap.round)
}

private func drawSpiderPopBottomBar(
    canvas: DashCanvas,
    rect: DashRect,
    theme: SpiderPopModeTheme,
    ctx: DashThemeContext,
    m: DashScaleMetrics
) {
    let u = dMin(rect.width / 1024.0, rect.height / 44.0)
    canvas.fillRect(rect: rect, color: SpiderPopTokens.botBarBg)
    canvas.drawLine(
        x1: rect.minX, y1: rect.minY,
        x2: rect.maxX, y2: rect.minY,
        color: rgba(132.0, 102.0, 184.0, 0.34),
        width: 1.2, cap: DashLineCap.butt
    )

    let cy = rect.midY
    let lblSize = dMax(8.0, 10.5 * u)
    let valSize = dMax(11.0, 16.5 * u)

    // 1. Left: TIRE F/R BAR (or Battery Voltage fallback if no TPMS)
    let leftX = rect.minX + 18.0 * u
    let tp = ctx.effectiveTires
    if tp.hasSamples {
        canvas.drawText(text: "TIRE", x: leftX, y: cy + 0.5 * u, size: lblSize, weight: DashFontWeight.bold, color: SpiderPopTokens.mutedLabel, align: DashTextAlign.left, skew: 0.14)
        let fBar = tp.frontPressureBar.map { fmt1($0) } ?? "--"
        let rBar = tp.rearPressureBar.map { fmt1($0) } ?? "--"
        drawMiniTireIcon(canvas: canvas, cx: leftX + 42.0 * u, cy: cy, h: 16.0 * u, color: SpiderPopTokens.nitroCyan)
        canvas.drawText(text: "F", x: leftX + 54.0 * u, y: cy + 0.5 * u, size: lblSize, weight: DashFontWeight.bold, color: SpiderPopTokens.mutedLabel, align: DashTextAlign.left, skew: 0.12)
        canvas.drawText(text: fBar, x: leftX + 66.0 * u, y: cy + 0.5 * u, size: valSize, weight: DashFontWeight.heavy, color: SpiderPopTokens.paperWhite, align: DashTextAlign.left, monoDigits: true, skew: 0.14)
        drawMiniTireIcon(canvas: canvas, cx: leftX + 110.0 * u, cy: cy, h: 16.0 * u, color: SpiderPopTokens.nitroCyan)
        canvas.drawText(text: "R", x: leftX + 122.0 * u, y: cy + 0.5 * u, size: lblSize, weight: DashFontWeight.bold, color: SpiderPopTokens.mutedLabel, align: DashTextAlign.left, skew: 0.12)
        canvas.drawText(text: rBar, x: leftX + 134.0 * u, y: cy + 0.5 * u, size: valSize, weight: DashFontWeight.heavy, color: SpiderPopTokens.paperWhite, align: DashTextAlign.left, monoDigits: true, skew: 0.14)
        canvas.drawText(text: "BAR", x: leftX + 174.0 * u, y: cy + 1.0 * u, size: lblSize * 0.92, weight: DashFontWeight.bold, color: SpiderPopTokens.mutedLabel, align: DashTextAlign.left, skew: 0.14)
    } else if let voltText = ctx.battery.voltageText {
        canvas.drawText(text: "VOLT", x: leftX, y: cy + 0.5 * u, size: lblSize, weight: DashFontWeight.bold, color: SpiderPopTokens.mutedLabel, align: DashTextAlign.left, skew: 0.14)
        canvas.drawText(text: voltText, x: leftX + 46.0 * u, y: cy + 0.5 * u, size: valSize, weight: DashFontWeight.heavy, color: SpiderPopTokens.nitroCyan, align: DashTextAlign.left, monoDigits: true, skew: 0.14)
    } else {
        canvas.drawText(text: "TIRE", x: leftX, y: cy + 0.5 * u, size: lblSize, weight: DashFontWeight.bold, color: SpiderPopTokens.mutedLabel, align: DashTextAlign.left, skew: 0.14)
        canvas.drawText(text: "-- BAR", x: leftX + 42.0 * u, y: cy + 0.5 * u, size: valSize * 0.85, weight: DashFontWeight.bold, color: rgba(130.0, 126.0, 148.0, 0.75), align: DashTextAlign.left, skew: 0.14)
    }

    // 2. Mid-Left: BATT + 10 Slanted Battery Segments + % + RANGE
    let battX = rect.minX + rect.width * 0.245
    canvas.drawText(text: "BATT", x: battX, y: cy + 0.5 * u, size: lblSize, weight: DashFontWeight.bold, color: SpiderPopTokens.mutedLabel, align: DashTextAlign.left, skew: 0.14)

    let segStartX = battX + 42.0 * u
    let segCount = 10
    let segW = 6.5 * u
    let segGap = 3.2 * u
    let segH = 13.5 * u
    let soc = ctx.battery.percent ?? (ctx.s.batteryLevel >= 0.0 ? roundInt(ctx.s.batteryLevel * 100.0) : -1)
    let litSegs = soc >= 0 ? iClamp(roundInt((Double(soc) / 100.0) * Double(segCount)), 0, segCount) : 0
    let battColor: DashColor
    if soc >= 0 && soc <= 15 {
        battColor = SpiderPopTokens.cautionRed
    } else if soc >= 0 && soc <= 30 {
        battColor = SpiderPopTokens.cautionYellow
    } else {
        battColor = SpiderPopTokens.regenGreen
    }

    for i in 0..<segCount {
        let sx = segStartX + Double(i) * (segW + segGap)
        let seg = DashPath()
        seg.moveTo(sx + 2.5 * u, cy - segH * 0.5)
        seg.lineTo(sx + segW + 2.5 * u, cy - segH * 0.5)
        seg.lineTo(sx + segW, cy + segH * 0.5)
        seg.lineTo(sx, cy + segH * 0.5)
        seg.close()
        canvas.fillPath(path: seg, color: (i < litSegs) ? battColor : rgba(56.0, 50.0, 74.0, 0.72))
    }

    let pctX = segStartX + Double(segCount) * (segW + segGap) + 12.0 * u
    let pctStr = ctx.battery.hasData ? ctx.battery.percentText : (soc >= 0 ? "\(soc)%" : "--%")
    canvas.drawText(text: pctStr, x: pctX, y: cy + 0.5 * u, size: valSize, weight: DashFontWeight.heavy, color: SpiderPopTokens.paperWhite, align: DashTextAlign.left, monoDigits: true, skew: 0.14)

    // RANGE
    let rangeX = rect.minX + rect.width * 0.458
    canvas.drawText(text: "RANGE", x: rangeX, y: cy + 0.5 * u, size: lblSize, weight: DashFontWeight.bold, color: SpiderPopTokens.mutedLabel, align: DashTextAlign.left, skew: 0.14)
    let rangeStr = ctx.s.vehicleRangeKm.map { "\(roundInt($0))" } ?? "--"
    canvas.drawText(text: rangeStr, x: rangeX + 48.0 * u, y: cy + 0.5 * u, size: valSize, weight: DashFontWeight.heavy, color: SpiderPopTokens.paperWhite, align: DashTextAlign.left, monoDigits: true, skew: 0.14)
    canvas.drawText(text: "KM", x: rangeX + 76.0 * u, y: cy + 1.0 * u, size: lblSize * 0.92, weight: DashFontWeight.bold, color: SpiderPopTokens.mutedLabel, align: DashTextAlign.left, skew: 0.14)

    // 3. Center-Right: Page Indicator Pills (active pill in mode accent)
    let dotBaseX = rect.minX + rect.width * 0.605
    let activeDotIdx = ctx.signals.isNavActive ? 2 : 0
    for i in 0..<5 {
        let isCur = (i == activeDotIdx)
        let dw = isCur ? 18.0 * u : 6.0 * u
        let dh = 4.2 * u
        let dx = dotBaseX + Double(i) * 24.0 * u
        canvas.fillRect(
            rect: DashRect(x: dx, y: cy - dh * 0.5, width: dw, height: dh),
            color: isCur ? theme.accent : rgba(140.0, 134.0, 162.0, 0.45)
        )
    }

    // 4. Right: TRIP + MAX/AVG
    let tripX = rect.minX + rect.width * 0.762
    let tripVal = ctx.s.vehicleTripDistanceKm ?? ctx.s.tripDistanceKm
    canvas.drawText(text: "TRIP", x: tripX, y: cy + 0.5 * u, size: lblSize, weight: DashFontWeight.bold, color: SpiderPopTokens.mutedLabel, align: DashTextAlign.left, skew: 0.14)
    canvas.drawText(text: fmt1(tripVal), x: tripX + 34.0 * u, y: cy + 0.5 * u, size: valSize, weight: DashFontWeight.heavy, color: SpiderPopTokens.paperWhite, align: DashTextAlign.left, monoDigits: true, skew: 0.14)

    let maxX = rect.minX + rect.width * 0.875
    canvas.drawText(text: "MAX", x: maxX, y: cy + 0.5 * u, size: lblSize, weight: DashFontWeight.bold, color: SpiderPopTokens.mutedLabel, align: DashTextAlign.left, skew: 0.14)
    canvas.drawText(text: "\(roundInt(ctx.s.maxSpeedKmh))", x: maxX + 34.0 * u, y: cy + 0.5 * u, size: valSize, weight: DashFontWeight.heavy, color: SpiderPopTokens.paperWhite, align: DashTextAlign.left, monoDigits: true, skew: 0.14)
    canvas.drawText(text: "KM/H", x: rect.maxX - 14.0 * u, y: cy + 1.0 * u, size: lblSize * 0.86, weight: DashFontWeight.bold, color: SpiderPopTokens.mutedLabel, align: DashTextAlign.right, skew: 0.14)
}

private func drawMiniTireIcon(canvas: DashCanvas, cx: Double, cy: Double, h: Double, color: DashColor) {
    let w = h * 0.58
    let r = DashRect(x: cx - w * 0.5, y: cy - h * 0.5, width: w, height: h)
    canvas.drawPill(rect: r, fill: rgba(0.0, 0.0, 0.0, 0.0), stroke: color, radius: w * 0.42)
    canvas.drawLine(x1: r.minX + 2.0, y1: cy - h * 0.16, x2: r.maxX - 2.0, y2: cy - h * 0.16, color: color, width: 1.2, cap: DashLineCap.butt)
    canvas.drawLine(x1: r.minX + 2.0, y1: cy + h * 0.16, x2: r.maxX - 2.0, y2: cy + h * 0.16, color: color, width: 1.2, cap: DashLineCap.butt)
}

// MARK: - 11. SpiderPop Navigation Card Integration

private func makeSpiderPopNavPalette(theme: SpiderPopModeTheme) -> DashThemePalette {
    DashThemePalette(
        isDark: true,
        bgPrimary: SpiderPopTokens.bgInk,
        surfaceFill: rgba(18.0, 12.0, 30.0, 0.92),
        surfaceStroke: withAlpha(theme.accent, 0.55),
        trackFill: SpiderPopTokens.trackDark,
        textPrimary: SpiderPopTokens.paperWhite,
        textSecondary: rgba(196.0, 188.0, 214.0),
        textMuted: SpiderPopTokens.mutedLabel,
        accentPrimary: theme.accent,
        accentSecondary: SpiderPopTokens.nitroCyan,
        accentWarn: SpiderPopTokens.boostOrange,
        accentDanger: SpiderPopTokens.cautionRed,
        accentRegen: SpiderPopTokens.regenGreen
    )
}

private func drawSpiderPopNavCard(
    canvas: DashCanvas,
    slot: SlotPlacement,
    slideOffsetX: Double,
    ctx: DashThemeContext,
    pal: DashThemePalette,
    theme: SpiderPopModeTheme
) {
    let box = slot.rect
    let u = dMin(ctx.screen.width / 1024.0, ctx.screen.height / 480.0)
    // Comic black backing shadow
    canvas.fillRect(
        rect: DashRect(x: box.minX + 5.0 * u, y: box.minY + 5.0 * u, width: box.width, height: box.height),
        color: withAlpha(SpiderPopTokens.inkBlack, 0.85 * slot.alpha)
    )
    drawNavViewportWidget(
        canvas: canvas,
        slot: slot,
        slideOffsetX: slideOffsetX,
        ctx: ctx,
        pal: pal,
        frameStyle: NavFrameStyle.sportBezel
    )
    drawViewfinderBrackets(
        canvas: canvas,
        rect: box.insetBy(dx: -4.0 * u, dy: -4.0 * u),
        armLen: 18.0 * u,
        color: withAlpha(theme.accent, slot.alpha),
        lineWidth: dMax(1.8, 2.4 * u)
    )
}

// MARK: - 12. Custom Comic Nitro Effect (OVERDRIVE!! + Speed Blitz)

public func drawSpiderPopNitroEffect(canvas: DashCanvas, ctx: NitroEffectContext) {
    let mix = dClamp(ctx.fx.activeMix, 0.0, 1.0)
    guard mix > 0.01 else { return }

    let sp = ctx.screen
    let u = dMin(sp.width / 1024.0, sp.height / 480.0)

    canvas.save()
    canvas.clipOutKeepouts()

    // Electric cyan + orange edge vignette surge
    let edgeAlpha = 0.24 * mix
    canvas.fillLinearGradient(
        rect: DashRect(x: 0.0, y: 0.0, width: sp.width * 0.16, height: sp.height),
        x1: 0.0, y1: sp.height * 0.5, x2: sp.width * 0.16, y2: sp.height * 0.5,
        colors: [withAlpha(SpiderPopTokens.nitroCyan, edgeAlpha), withAlpha(SpiderPopTokens.nitroCyan, 0.0)]
    )
    canvas.fillLinearGradient(
        rect: DashRect(x: sp.width * 0.84, y: 0.0, width: sp.width * 0.16, height: sp.height),
        x1: sp.width, y1: sp.height * 0.5, x2: sp.width * 0.84, y2: sp.height * 0.5,
        colors: [withAlpha(SpiderPopTokens.boostOrange, edgeAlpha), withAlpha(SpiderPopTokens.boostOrange, 0.0)]
    )

    // High-energy comic speed blitz lines
    let phase = ctx.fx.effectTime * 4.8
    for i in 0..<12 {
        let h1 = hashUnit(i + 5, 97)
        let h2 = hashUnit(i + 41, 53)
        let y = sp.height * (0.10 + h1 * 0.78)
        let len = sp.width * (0.18 + h2 * 0.30)
        let travel = dRem(phase * (0.9 + h2 * 0.7) + h1 * 4.1, 1.5) - 0.25
        let x0 = travel * sp.width
        let col = (i % 3 == 0) ? SpiderPopTokens.boostOrange : ((i % 3 == 1) ? SpiderPopTokens.nitroCyan : SpiderPopTokens.neonPink)
        let streak = makeTaperedBrushStreak(x: x0, y: y, length: len, halfHeight: (3.2 + h1 * 4.0) * u)
        canvas.fillPath(path: streak, color: withAlpha(col, 0.42 * mix))
    }

    // Comic "OVERDRIVE!" wide starburst bubble in top-left open margin
    let bx = sp.width * 0.215
    let by = sp.height * 0.225
    let n = 20
    let burst = DashPath()
    for i in 0..<n {
        let a = (Double(i) / Double(n)) * DASH_PI * 2.0 - DASH_PI * 0.5
        let jitter = (i % 2 == 0) ? (0.90 + 0.18 * hashUnit(i, 29)) : (0.92 + 0.12 * hashUnit(i, 61))
        let rx = ((i % 2 == 0) ? 84.0 : 54.0) * u * jitter * (0.85 + 0.15 * mix)
        let ry = ((i % 2 == 0) ? 46.0 : 28.0) * u * jitter * (0.85 + 0.15 * mix)
        let px = bx + dCos(a) * rx
        let py = by + dSin(a) * ry
        if i == 0 { burst.moveTo(px, py) } else { burst.lineTo(px, py) }
    }
    burst.close()
    canvas.save()
    canvas.translate(dx: 4.0 * u, dy: 4.0 * u)
    canvas.fillPath(path: burst, color: withAlpha(SpiderPopTokens.inkBlack, 0.78 * mix))
    canvas.restore()
    canvas.fillPath(path: burst, color: withAlpha(SpiderPopTokens.boostOrange, 0.96 * mix))
    canvas.strokePath(path: burst, color: withAlpha(SpiderPopTokens.inkBlack, 0.95 * mix), lineWidth: dMax(2.0, 2.6 * u), cap: DashLineCap.round, join: DashLineJoin.miter, dash: nil)

    canvas.drawRotatedText(
        text: "OVERDRIVE!",
        x: bx,
        y: by,
        size: dMax(11.0, 16.5 * u),
        weight: DashFontWeight.heavy,
        color: SpiderPopTokens.paperWhite,
        strokeColor: SpiderPopTokens.inkBlack,
        strokeWidthPercent: 22.0,
        angleDeg: -8.0,
        skew: 0.16
    )

    canvas.restore()
}
