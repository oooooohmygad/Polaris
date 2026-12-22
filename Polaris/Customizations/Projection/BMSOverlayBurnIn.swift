import SwiftUI
import UIKit
import CoreImage

// MARK: - 投屏烧录（JPEG / 极核 / 画中画）

/// 把叠画卡片渲成位图，供转码器合成进输出帧。
/// 仅在叠画启用时按 0.5s 刷新共享数据，不依赖页面的 SwiftUI onChange——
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

    private struct RenderKey: Equatable {
        let content: DashboardOverlayContentIdentity
        let position: BMSOverlayConfig.Position
        let size: BMSOverlayConfig.Size
        let opacity: Double
        let point: CGPoint?
    }
    private var cachedKey: RenderKey?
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

    final class Snapshot: @unchecked Sendable {
        /// Changes with every published bitmap or placement; stable while reused.
        let revision = UUID()
        let image: CGImage
        let position: BMSOverlayConfig.Position
        let widthRatio: CGFloat
        let marginRatio: CGFloat
        /// 手动拖拽位置（画布比例，卡片中心）；nil 用四角预设
        let point: CGPoint?
        private let placementCache: PolarisOverlayPlacementCache

        init(image: CGImage, position: BMSOverlayConfig.Position, widthRatio: CGFloat,
             marginRatio: CGFloat, point: CGPoint?) {
            self.image = image
            self.position = position
            self.widthRatio = widthRatio
            self.marginRatio = marginRatio
            self.point = point
            let corner: PolarisOverlayCorner
            switch position {
            case .topLeading: corner = .topLeading
            case .topTrailing: corner = .topTrailing
            case .bottomLeading: corner = .bottomLeading
            case .bottomTrailing: corner = .bottomTrailing
            }
            placementCache = PolarisOverlayPlacementCache(image: image, corner: corner,
                widthRatio: widthRatio, marginRatio: marginRatio, point: point)
        }

        fileprivate func placedOverlay(canvasWidth: CGFloat, canvasHeight: CGFloat) -> CIImage {
            placementCache.placedOverlay(canvasWidth: canvasWidth, canvasHeight: canvasHeight)
        }
    }

    /// 烧录渲染基准宽：按这个逻辑宽度出图（scale 2 × 300 = 600px 源），
    /// 合成时再缩到画布宽×占比的目标宽。字号随 cardWidth 等比推导，
    /// 缩到目标宽后的相对字号与预览层完全一致（所见即所得）。
    private static let renderBaseWidth: CGFloat = 300

    private var refreshTimer: Timer?

    init() {
        // The shared singleton may first be touched from a decoder queue.
        // Install or remove the timer only on MainActor.
        Task { @MainActor [weak self] in self?.synchronizeEnabled() }
    }

    /// User preference is the only gate: while enabled, keep refreshing even if
    /// the page disappears or the device locks, so the external HUD remains live.
    @MainActor
    func synchronizeEnabled() {
        guard BMSOverlayConfig.enabled else {
            stopAutoRefresh()
            return
        }
        if refreshTimer == nil {
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                guard let card = self else { return }
                Task { @MainActor in card.autoRefresh() }
            }
            // Allow the system to coalesce timer wakeups without lowering the cadence.
            timer.tolerance = 0.03
            refreshTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        // Do not render a retained sample on re-enable; read the current source now.
        autoRefresh()
    }

    @MainActor
    private func stopAutoRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        previewKey = ""
        if previewRealtime != nil { previewRealtime = nil }
        if previewBattery != nil { previewBattery = nil }
        if previewController != nil { previewController = nil }
        if previewConnected { previewConnected = false }
        cachedKey = nil
        lock.lock()
        lockedSnapshot = nil
        lock.unlock()
    }

    @MainActor
    private func autoRefresh() {
        // A tick already enqueued before disabling must never recreate the HUD.
        guard BMSOverlayConfig.enabled else {
            stopAutoRefresh()
            return
        }
        // 确保已连接的保护板/计量模块持续轮询供数，避免切页或详情退出后 CarPlay 叠画拿不到电池数据。
        let ble = DeviceBLEManager.shared
        if ble.isConnected(.bms) { BMSStore.shared.ensureConnectedPolling(ble) }
        if ble.isConnected(.meterZX) { ZxMeterStore.shared.ensureConnectedPolling(ble) }
        if ble.isConnected(.meterBlueBabe) { BlueBabeMeterStore.shared.ensureConnectedPolling(ble) }
        if ble.isConnected(.meterDL) { DLMeterStore.shared.ensureConnectedPolling(ble) }

        let snapshot = DashboardTelemetryAdapter.projectionSnapshot()
        let battery = snapshot.battery
        let controller = snapshot.controller
        let realtime = snapshot.details
        let connected = battery != nil
        let key = readingsKey(battery, controller)
            + detailsKey(realtime)
            + rangeKey()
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
    private func rangeKey() -> String {
        let km = RangeLearningService.shared.displayRangeKm.map { String(format: "%.0f", $0) } ?? "-"
        let learned = RangeLearningService.shared.isDisplayRangeLearned ? "L" : "O"
        return "|\(learned):\(km)"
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
            cachedKey = nil
            lock.lock()
            lockedSnapshot = nil
            lock.unlock()
            return
        }

        let opacity = BMSOverlayConfig.overlayOpacity
        let point = BMSOverlayConfig.customPoint
        let card = BMSOverlayCard(
            realtime: realtime,
            connected: connected,
            cardWidth: Self.renderBaseWidth,
            fields: fields,
            compactChrome: true,
            backgroundOpacity: opacity,
            batterySample: batterySample,
            controllerSample: controllerSample,
            // 样本充足展示实测续航；样本不足自动回落车辆首页官方续航
            rangeKm: RangeLearningService.shared.displayRangeKm,
            rangeIsLearned: RangeLearningService.shared.isDisplayRangeLearned
        )
        let key = RenderKey(content: card.contentIdentity, position: position,
                            size: size, opacity: opacity, point: point)
        lock.lock()
        let hasCache = lockedSnapshot != nil
        lock.unlock()
        // Reuse a bitmap until its visible content or placement actually changes.
        // Raw sample timestamps, hidden fields and sub-display-precision noise are irrelevant.
        if key == cachedKey, hasCache { return }

        let renderView = card.frame(width: Self.renderBaseWidth)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: renderView)
        renderer.scale = 2
        guard let cg = renderer.cgImage else { return }
        cachedKey = key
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
        return snap.placedOverlay(canvasWidth: canvasWidth, canvasHeight: canvasHeight).composited(over: base)
    }
}
