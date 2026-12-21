import SwiftUI
import UIKit
import CoreImage

/// 预览 / 全屏上的 BMS 叠画卡片（紧凑 HUD）。
///
/// 布局：状态+电量横排 → 细电量条 → 指标单行。电量不再占半张卡片，
/// 字号/间距按 cardWidth 等比推导，预览与烧录所见即所得。
struct BMSOverlayCard: View {
    let realtime: BMSRealtime?
    let connected: Bool
    /// 卡片逻辑宽度：字号/间距全部按它等比推导（预览 = 画布宽×占比；烧录 = 渲染基准宽）
    let cardWidth: CGFloat
    /// 显示字段开关（由配置驱动）
    var fields: Set<BMSOverlayConfig.Field> = BMSOverlayConfig.fields
    /// 设置页缩略预览时略收紧阴影
    var compactChrome: Bool = false
    /// 卡片背景透明度（预览与烧录共用，滑杆两边所见即所得）
    var backgroundOpacity: Double = BMSOverlayConfig.overlayOpacity

    var batterySample: DashboardBatterySample? = nil
    var controllerSample: DashboardControllerProjectionSample? = nil
    /// 有效剩余续航（km）：样本充足为自学习实测续航，不足时回落为车辆首页官方续航。
    var rangeKm: Double? = nil
    /// `rangeKm` 是否来自自学习实测模型（false 表示当前暂用官方续航）
    var rangeIsLearned: Bool = false

    private var soc: Int? {
        if let batterySample { return batterySample.socPercent.map { Int($0.rounded()) } }
        return realtime?.soc
    }
    private var flow: String {
        if let realtime { return realtime.flowLabel }
        return batterySample == nil ? "—" : "电池"
    }
    private var accent: Color {
        guard connected else { return Theme.secondary }
        guard let realtime else {
            switch batterySample?.flow {
            case .charging: return AppleProColors.charge
            case .discharging: return DomainColor.c38BDF8
            default: return Theme.brand
            }
        }
        switch realtime.flowLabel {
        case "充电中": return AppleProColors.charge
        case "放电中": return DomainColor.c38BDF8
        case "均衡中": return AppleProColors.warning
        default: return Theme.brand
        }
    }
    /// 电量条颜色：电池语义（<20% 红、<45% 橙、其余绿），与充放状态色解耦
    private var socBarColor: Color {
        let soc = connected ? (self.soc ?? 0) : 0
        if soc <= 20 { return DomainColor.cEF4444 }
        if soc <= 45 { return DomainColor.cF59E0B }
        return DomainColor.c22C55E
    }

    // MARK: 等比字号（相对卡片宽度）——2026-12-02 整体上调：投到仪表后字太小看不清

    private var flowSize: CGFloat { cardWidth * 0.090 }
    private var valueSize: CGFloat { cardWidth * 0.134 }
    private var unitSize: CGFloat { cardWidth * 0.078 }
    private var metricSize: CGFloat { cardWidth * 0.082 }
    private var hPadding: CGFloat { cardWidth * 0.070 }
    private var vPadding: CGFloat { cardWidth * 0.048 }
    private var barHeight: CGFloat { max(2.5, cardWidth * 0.014) }
    private var showSOC: Bool { fields.contains(.soc) }

    private var statusText: String {
        connected ? flow : (controllerSample?.hasAnyValue == true ? "控制器在线" : "未连接")
    }

    private var showRange: Bool {
        fields.contains(.range) && rangeKm != nil
    }

    /// Same formatted strings and SOC used by body; hidden fields cannot invalidate the bitmap.
    var contentIdentity: DashboardOverlayContentIdentity {
        DashboardOverlayContentIdentity(connected: connected, status: statusText,
            accent: connected ? (realtime?.flowLabel ?? batterySample?.flow.rawValue ?? "online") : "secondary",
            showsSOC: showSOC, soc: connected && showSOC ? soc : nil,
            metrics: metricsLineVisible ? metricsLine : nil,
            range: showRange ? rangeKm.map { rangeLine($0) } : nil,
            controller: fields.contains(.controllerSpeed) || fields.contains(.controllerPower) ? controllerLine : nil,
            footer: footerVisible ? footerLine : nil)
    }

    /// 续航行文案：整数公里，区分「实测续航」与「官方续航」兜底。
    private func rangeLine(_ km: Double) -> String {
        let prefix = rangeIsLearned ? "实测续航" : "官方续航"
        guard km.isFinite, km > 0 else { return "\(prefix) --" }
        return String(format: "%@ %.0f km", prefix, min(km, 999))
    }

    // 对比度契约：背景透明度下限 0.80（BMSOverlayConfig.opacityRange）时，
    // 亮画面最差情况下 0.82 白字仍约 4.99:1；辅助文字不再用 0.42 / 0.5 这类低透明度。
    var body: some View {
        VStack(alignment: .leading, spacing: cardWidth * 0.032) {
            // 顶行：状态灯+标签 ｜ 电量（横排，电量不再独霸竖向空间）
            HStack(alignment: .firstTextBaseline, spacing: cardWidth * 0.03) {
                HStack(spacing: cardWidth * 0.028) {
                    Circle()
                        .fill(accent)
                        .frame(width: flowSize * 0.52, height: flowSize * 0.52)
                        .shadow(color: Color.black.opacity(0.12), radius: flowSize * 0.28)
                    Text(statusText)
                        .font(.system(size: flowSize, weight: .semibold, design: .rounded))
                        .foregroundStyle(connected ? Color.white.opacity(0.92) : Color.white.opacity(0.82))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                if showSOC {
                    HStack(alignment: .firstTextBaseline, spacing: cardWidth * 0.01) {
                        Text(connected ? (soc.map { String($0) } ?? "--") : "--")
                            .font(.system(size: valueSize, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                        Text("%")
                            .font(.system(size: unitSize, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.82))
                    }
                }
            }

            if showSOC {
                Capsule()
                    .fill(Color.white.opacity(0.12))
                    .overlay(alignment: .leading) {
                        GeometryReader { geo in
                            Capsule()
                                .fill(LinearGradient(
                                    colors: [socBarColor.opacity(0.9), socBarColor.opacity(0.5)],
                                    startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(0, geo.size.width * min(max(Double(connected ? (soc ?? 0) : 0), 0), 100) / 100))
                                .animation(Motion.gated(.easeOut(duration: 0.3)), value: connected ? (soc ?? 0) : 0)
                        }
                    }
                    .frame(height: barHeight)
            }

            if metricsLineVisible {
                Text(metricsLine)
                    .font(.system(size: metricSize, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            if showRange, let rangeKm {
                Text(rangeLine(rangeKm))
                    .font(.system(size: metricSize, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(rangeIsLearned ? DomainColor.cBAE6FD : .white.opacity(0.82))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            if fields.contains(.controllerSpeed) || fields.contains(.controllerPower) {
                Text(controllerLine)
                    .font(.system(size: metricSize, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            if footerVisible {
                Text(footerLine)
                    .font(.system(size: metricSize * 0.9, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .padding(.horizontal, hPadding)
        .padding(.vertical, vPadding)
        .background {
            let radius: CGFloat = compactChrome ? 11 : 13
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                // 预览与烧录统一用同一套实色渐变，透明度滑杆两边所见即所得：
                // 之前预览路径是固定 0.72 的 ultraThinMaterial，调透明度几乎看不到变化。
                // （ImageRenderer 对 material 常渲成灰块，实色渐变是烧录的唯一可靠路径）
                .fill(LinearGradient(
                    colors: [DomainColor.color(red: 0.05, green: 0.09, blue: 0.14).opacity(backgroundOpacity),
                             DomainColor.color(red: 0.02, green: 0.04, blue: 0.08).opacity(backgroundOpacity * 0.82)],
                    startPoint: .top, endPoint: .bottom))
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7)
                )
                .shadow(color: Color.black.opacity(0.12),
                        radius: compactChrome ? 5 : 8, y: 2)
        }
    }

    private var controllerLine: String {
        var values: [String] = []
        if fields.contains(.controllerSpeed) {
            values.append(controllerSample?.speedKmh.map { String(format: "%.1f km/h", $0) } ?? "-- km/h")
        }
        if fields.contains(.controllerPower) {
            values.append(controllerSample?.powerW.map { String(format: "%.0f W", $0) } ?? "-- W")
        }
        return "控制器 " + values.joined(separator: " · ")
    }

    /// 中排指标（总压/电流/功率/压差，按显示字段开关拼接）
    private var metricsLineVisible: Bool {
        fields.contains(.voltage) || fields.contains(.current) || fields.contains(.power) || fields.contains(.diff)
    }

    private var metricsLine: String {
        var parts: [String] = []
        if fields.contains(.voltage) {
            let value = batterySample != nil ? batterySample?.voltageV : realtime?.totalVoltage
            parts.append(connected ? (value.map { String(format: "%.1fV", $0) } ?? "--V") : "--V")
        }
        if fields.contains(.current) {
            let value = batterySample != nil ? batterySample?.currentA : realtime?.current
            parts.append(connected ? (value.map { String(format: "%.1fA", abs($0)) } ?? "--A") : "--A")
        }
        if fields.contains(.power) {
            let value = batterySample != nil ? batterySample?.powerW : realtime.map { Double($0.power) }
            parts.append(connected ? (value.map { String(format: "%.0fW", abs($0)) } ?? "--W") : "--W")
        }
        if fields.contains(.diff) {
            let mv = Int((realtime?.voltageDiff ?? 0) * 1000)
            let hasDiff = realtime != nil && (realtime?.brand != .huangjin || !(realtime?.cellVoltages.isEmpty ?? true))
            parts.append(connected && hasDiff ? "Δ\(mv)mV" : "--mV")
        }
        return parts.joined(separator: " · ")
    }

    private var footerVisible: Bool {
        (fields.contains(.cells) || fields.contains(.temperature)) && connected
    }

    private var footerLine: String {
        var parts: [String] = []
        if fields.contains(.cells) {
            let count = realtime?.cellCount ?? 0
            parts.append(count > 0 ? "\(count)串" : "无单体")
        }
        if fields.contains(.temperature) {
            let temps = realtime?.temperatures ?? []
            let hasMos = realtime?.hasMosTemperature == true
            let mos = realtime?.mosTemperature ?? 0
            if let maxCell = temps.max(), hasMos {
                parts.append("\(maxCell)°/M\(mos)°")
            } else if let maxCell = temps.max() {
                parts.append("\(maxCell)°")
            } else if hasMos {
                parts.append("M\(mos)°")
            } else {
                parts.append("--°")
            }
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 可拖拽预览叠画（手动放置位置）

/// 预览层叠画：位置 = 画布比例点（卡片中心），拖动实时跟手、松手持久化。
/// 烧录合成按同一比例点放置（见 BMSOverlayBurnIn.composite 的 point 分支）。
struct BMSDraggableOverlay: View {
    let size: BMSOverlayConfig.Size
    let fields: Set<BMSOverlayConfig.Field>
    let realtime: BMSRealtime?
    let connected: Bool
    let canvas: CGSize
    var batterySample: DashboardBatterySample? = nil
    var controllerSample: DashboardControllerProjectionSample? = nil
    /// 设置页 mock 预览用：实色底（ImageRenderer 不支持 material）
    var compactChrome: Bool = false
    var backgroundOpacity: Double = BMSOverlayConfig.overlayOpacity
    /// 松手写入自定义位置后回调（设置页据此把四角预设切成「自定义」态）
    var onCustomPlace: (() -> Void)? = nil

    @ObservedObject private var rangeLearning = RangeLearningService.shared
    @State private var dragOffset: CGSize = .zero
    @State private var dragging = false

    var body: some View {
        // 拆分子表达式：嵌套 min/max 会把类型检查拖爆（compiler unable to type-check）
        let center = BMSOverlayConfig.overlayCenter(in: canvas)
        let cardWidth = canvas.width * size.widthRatio
        let halfW = cardWidth / 2
        let rawX = center.x * canvas.width + dragOffset.width
        let rawY = center.y * canvas.height + dragOffset.height
        let x = min(max(rawX, halfW), canvas.width - halfW)
        // 纵向估高：紧凑横排布局约 0.48 倍宽，留一点余量防拖出黑框
        let halfH = (cardWidth * 0.52) / 2
        let y = min(max(rawY, halfH), canvas.height - halfH)
        return BMSOverlayCard(
            realtime: realtime,
            connected: connected,
            cardWidth: cardWidth,
            fields: fields,
            compactChrome: compactChrome,
            backgroundOpacity: backgroundOpacity,
            batterySample: batterySample,
            controllerSample: controllerSample,
            rangeKm: rangeLearning.displayRangeKm,
            rangeIsLearned: rangeLearning.isDisplayRangeLearned
        )
        .frame(width: cardWidth)
        .scaleEffect(dragging ? 1.04 : 1)
        .opacity(dragging ? 0.92 : 1)
        .position(x: x, y: y)
        .animation(Motion.gated(.spring(response: 0.28, dampingFraction: 0.8)), value: dragging)
        // highPriorityGesture：设置弹窗里 mock 预览嵌在 ScrollView 内，
        // 普通 gesture 会被滚动手势抢走（拖两下页面先滚），高优先级保证卡片拖拽优先。
        .highPriorityGesture(
            DragGesture()
                .onChanged { value in
                    dragging = true
                    dragOffset = value.translation
                }
                .onEnded { value in
                    let nx = min(max((center.x * canvas.width + value.translation.width) / canvas.width, 0.05), 0.95)
                    let ny = min(max((center.y * canvas.height + value.translation.height) / canvas.height, 0.05), 0.95)
                    BMSOverlayConfig.customPoint = CGPoint(x: nx, y: ny)
                    dragOffset = .zero
                    dragging = false
                    onCustomPlace?()
                }
        )
    }
}
