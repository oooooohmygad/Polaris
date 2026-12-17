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

    private var soc: Int? {
        if let batterySample { return batterySample.socPercent.map { Int($0.rounded()) } }
        return realtime?.soc
    }
    private var flow: String {
        if let realtime { return realtime.flowLabel }
        return batterySample == nil ? "—" : "电池"
    }
    private var accent: Color {
        guard connected, let realtime else { return Theme.secondary }
        switch realtime.flowLabel {
        case "充电中": return Theme.green
        case "放电中": return Color(hex: 0x38BDF8)
        case "均衡中": return Theme.orange
        default: return Theme.brand
        }
    }
    /// 电量条颜色：电池语义（<20% 红、<45% 橙、其余绿），与充放状态色解耦
    private var socBarColor: Color {
        let soc = connected ? (self.soc ?? 0) : 0
        if soc <= 20 { return Color(hex: 0xEF4444) }
        if soc <= 45 { return Color(hex: 0xF59E0B) }
        return Color(hex: 0x22C55E)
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

    var body: some View {
        VStack(alignment: .leading, spacing: cardWidth * 0.032) {
            // 顶行：状态灯+标签 ｜ 电量（横排，电量不再独霸竖向空间）
            HStack(alignment: .firstTextBaseline, spacing: cardWidth * 0.03) {
                HStack(spacing: cardWidth * 0.028) {
                    Circle()
                        .fill(accent)
                        .frame(width: flowSize * 0.52, height: flowSize * 0.52)
                        .shadow(color: accent.opacity(0.7), radius: flowSize * 0.28)
                    Text(connected ? flow : (controllerSample?.hasAnyValue == true ? "控制器在线" : "未连接"))
                        .font(.system(size: flowSize, weight: .semibold, design: .rounded))
                        .foregroundStyle(connected ? Color.white.opacity(0.88) : Color.white.opacity(0.42))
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
                            .foregroundStyle(.white.opacity(0.5))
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
                    .foregroundStyle(.white.opacity(0.5))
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
                    colors: [Color(red: 0.05, green: 0.09, blue: 0.14).opacity(backgroundOpacity),
                             Color(red: 0.02, green: 0.04, blue: 0.08).opacity(backgroundOpacity * 0.82)],
                    startPoint: .top, endPoint: .bottom))
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7)
                )
                .shadow(color: accent.opacity(compactChrome ? 0.16 : 0.22),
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
            let mos = realtime?.mosTemperature ?? 0
            let shown = !temps.isEmpty ? "\(temps.max() ?? 0)°" : (mos != 0 ? "\(mos)°" : "--°")
            parts.append(shown)
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 投屏烧录（JPEG / 极核 / 画中画）

/// 把叠画卡片渲成位图，供转码器合成进输出帧。
/// 自带 1s 定时刷新（直读 BMSStore / 配置），不依赖任何页面的 SwiftUI onChange——
/// 之前挂在 MirrorView onChange 上，投屏时切页/锁屏就停刷，仪表上的数据随之冻结。
final class BMSOverlayBurnIn: ObservableObject, @unchecked Sendable {
    static let shared = BMSOverlayBurnIn()

    /// 画面上预览用的数据源（保护板优先，未连保护板时退到计量模块），1Hz 去重后发布。
    /// MirrorView 只观察这一处：直接观察 BMSStore 会被每条 BLE 通知触发的整页重算拖死主线程。
    @Published private(set) var previewRealtime: BMSRealtime?
    @Published private(set) var previewConnected = false
    @Published private(set) var previewBattery: DashboardBatterySample?
    @Published private(set) var previewController: DashboardControllerProjectionSample?
    private var previewKey = ""

    private var cachedKey = ""
    private let lock = NSLock()
    private var lockedSnapshot: Snapshot?
    /// App 是否在后台（MirrorView 随 scenePhase 写入）。
    /// 后台时 SwiftUI 全树重算 + 系统快照都在抢主线程，渲染节流拉长到 3s 防卡顿。
    private static let bgLock = NSLock()
    private static var bgFlag = false
    static var isAppBackground: Bool {
        get { bgLock.withLock { bgFlag } }
        set { bgLock.withLock { bgFlag = newValue } }
    }

    struct Snapshot: @unchecked Sendable {
        let image: CGImage
        let position: BMSOverlayConfig.Position
        let widthRatio: CGFloat
        let marginRatio: CGFloat
        /// 手动拖拽位置（画布比例，卡片中心）；nil 用四角预设
        var point: CGPoint?
    }

    /// 烧录渲染基准宽：按这个逻辑宽度出图（scale 2 × 300 = 600px 源），
    /// 合成时再缩到画布宽×占比的目标宽。字号随 cardWidth 等比推导，
    /// 缩到目标宽后的相对字号与预览层完全一致（所见即所得）。
    private static let renderBaseWidth: CGFloat = 300

    init() {
        startAutoRefresh()
    }

    /// 主线程 0.5s 一拍：数据源直接读 BMSStore.shared（投屏保活下持续轮询），
    /// 渲染仍受节流 + key 去重，静止时零开销
    private func startAutoRefresh() {
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let card = self else { return }
            Task { @MainActor in card.autoRefresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    @MainActor
    private func autoRefresh() {
        let snapshot = DashboardTelemetryAdapter.projectionSnapshot()
        let battery = snapshot.battery
        let controller = snapshot.controller
        let realtime = snapshot.details
        let connected = battery != nil
        let key = readingsKey(battery, controller)
            + detailsKey(realtime)
        if key != previewKey {
            previewKey = key
            previewRealtime = realtime
            previewBattery = battery
            previewController = controller
            previewConnected = connected
        }
        refresh(realtime: realtime, connected: connected,
                enabled: BMSOverlayConfig.enabled, position: BMSOverlayConfig.position,
                size: BMSOverlayConfig.size, fields: BMSOverlayConfig.fields,
                batterySample: battery, controllerSample: controller)
    }

    private func readingsKey(_ battery: DashboardBatterySample?, _ controller: DashboardControllerProjectionSample?) -> String {
        func display(_ value: Double?) -> String {
            value.map { String(format: "%.2f", $0) } ?? "-"
        }
        return [battery?.source.rawValue ?? "-", display(battery?.socPercent),
                display(battery?.voltageV), display(battery?.currentA), display(battery?.powerW),
                display(controller?.speedKmh), display(controller?.powerW)].joined(separator: "|")
    }

    private func detailsKey(_ realtime: BMSRealtime?) -> String {
        guard let value = realtime else { return "|no-details" }
        return "|\(value.cellCount)|\(value.voltageDiff)|\(value.cellVoltages.isEmpty)|\(value.temperatures)|\(value.mosTemperature)|\(value.flowLabel)"
    }

    @MainActor
    func refresh(
        realtime: BMSRealtime?,
        connected: Bool,
        enabled: Bool = BMSOverlayConfig.enabled,
        position: BMSOverlayConfig.Position = BMSOverlayConfig.position,
        size: BMSOverlayConfig.Size = BMSOverlayConfig.size,
        fields: Set<BMSOverlayConfig.Field> = BMSOverlayConfig.fields,
        batterySample: DashboardBatterySample? = nil,
        controllerSample: DashboardControllerProjectionSample? = nil
    ) {
        guard enabled else {
            cachedKey = ""
            lock.lock()
            lockedSnapshot = nil
            lock.unlock()
            return
        }

        let soc = realtime?.soc ?? -1
        let voltage = Int((realtime?.totalVoltage ?? 0) * 10)
        let current = Int((realtime?.current ?? 0) * 10)
        let power = realtime?.power ?? 0
        let flow = realtime?.flowLabel ?? "-"
        let opacity = BMSOverlayConfig.overlayOpacity
        let point = BMSOverlayConfig.customPoint
        let key = "\(connected)|\(soc)|\(voltage)|\(current)|\(power)|\(flow)|\(size.rawValue)|\(fields.map(\.rawValue).sorted().joined())|\(position.rawValue)|\(opacity)|\(point.map { "\($0.x),\($0.y)" } ?? "-")"
        let combinedKey = key + "|" + readingsKey(batterySample, controllerSample) + detailsKey(realtime)
        lock.lock()
        let hasCache = lockedSnapshot != nil
        lock.unlock()
        // A static overlay can reuse the same bitmap indefinitely. Changed readings,
        // disconnects and configuration changes still render on the next existing tick.
        if combinedKey == cachedKey, hasCache { return }

        let card = BMSOverlayCard(
            realtime: realtime,
            connected: connected,
            cardWidth: Self.renderBaseWidth,
            fields: fields,
            compactChrome: true,
            backgroundOpacity: opacity,
            batterySample: batterySample,
            controllerSample: controllerSample
        )
        .frame(width: Self.renderBaseWidth)
        .environment(\.colorScheme, .dark)

        let renderer = ImageRenderer(content: card)
        renderer.scale = 2
        guard let cg = renderer.cgImage else { return }
        cachedKey = combinedKey
        let snap = Snapshot(
            image: cg,
            position: position,
            widthRatio: size.widthRatio,
            // 贴边距离 5%：卡片不顶画面边框
            marginRatio: 0.05,
            point: point
        )
        lock.lock()
        lockedSnapshot = snap
        lock.unlock()
    }

    /// 转码线程安全读取。
    func currentSnapshot() -> Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        return lockedSnapshot
    }
}

extension BMSOverlayBurnIn {
    /// 在画布坐标系合成叠画（原点左下，CI 惯例）。可在任意线程调用。
    nonisolated static func composite(
        base: CIImage,
        canvasWidth: CGFloat,
        canvasHeight: CGFloat,
        snapshot: Snapshot?
    ) -> CIImage {
        guard let snap = snapshot else { return base }
        let overlay = CIImage(cgImage: snap.image)
        let targetW = canvasWidth * snap.widthRatio
        let scale = targetW / max(overlay.extent.width, 1)
        let targetH = overlay.extent.height * scale

        // 手动拖拽位置：卡片中心对齐用户放置的比例点（夹在画布内）
        if let center = snap.point {
            let halfW = targetW / 2
            let halfH = targetH / 2
            let cx = min(max(center.x * canvasWidth, halfW + 4), canvasWidth - halfW - 4)
            let cy = min(max(center.y * canvasHeight, halfH + 4), canvasHeight - halfH - 4)
            let placed = overlay
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(by: CGAffineTransform(translationX: cx - halfW, y: cy - halfH))
            return placed.composited(over: base)
        }

        let marginX = canvasWidth * snap.marginRatio
        let marginY = canvasHeight * snap.marginRatio
        let x: CGFloat
        let y: CGFloat
        switch snap.position {
        case .topLeading:
            x = marginX
            y = canvasHeight - marginY - targetH
        case .topTrailing:
            x = canvasWidth - marginX - targetW
            y = canvasHeight - marginY - targetH
        case .bottomLeading:
            x = marginX
            y = marginY
        case .bottomTrailing:
            x = canvasWidth - marginX - targetW
            y = marginY
        }
        let placed = overlay
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: x, y: y))
        return placed.composited(over: base)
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
            controllerSample: controllerSample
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
