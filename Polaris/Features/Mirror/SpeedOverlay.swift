import CoreLocation
import SwiftUI

/// 仪表投屏画面叠加速度卡（GPS 车速，烧进像素帧，锁屏照常更新）。
enum SpeedOverlayConfig {
    private static let enabledKey = "mirror.speedOverlay.enabled"
    private static let positionKey = "mirror.speedOverlay.position"
    private static let sizeKey = "mirror.speedOverlay.size"

    static var enabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: enabledKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: enabledKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var position: BMSOverlayConfig.Position {
        get { BMSOverlayConfig.Position(rawValue: UserDefaults.standard.string(forKey: positionKey) ?? "") ?? .bottomLeading }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: positionKey) }
    }

    static var size: BMSOverlayConfig.Size {
        get { BMSOverlayConfig.Size(rawValue: UserDefaults.standard.string(forKey: sizeKey) ?? "") ?? .regular }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: sizeKey) }
    }

    /// 速度卡相对画布宽度的比例（比 BMS 卡整体小一档）
    static var widthRatio: CGFloat {
        switch size {
        case .compact: return 0.11
        case .regular: return 0.14
        case .large: return 0.18
        }
    }
}

/// GPS 车速源：投屏期间常开（后台定位权限已有），1Hz 节流发布。
final class SpeedLocator: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = SpeedLocator()

    private let manager = CLLocationManager()
    @Published private(set) var speedKmh: Double = 0
    private var lastPublish: TimeInterval = 0
    private var running = false

    override init() {
        super.init()
        manager.delegate = self
        manager.activityType = .automotiveNavigation
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = 5
    }

    func start() {
        guard !running else { return }
        running = true
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
    }

    func stop() {
        guard running else { return }
        running = false
        manager.stopUpdatingLocation()
        speedKmh = 0
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last, location.speed >= 0 else { return }
        let kmh = min(location.speed * 3.6, 200)
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastPublish >= 0.9 else { return }
        lastPublish = now
        Task { @MainActor in speedKmh = kmh }
    }
}

/// 速度卡烧录快照：1Hz 渲染节流，静止时零开销；转码线程读 snapshot。
final class SpeedOverlayBurnIn: ObservableObject, @unchecked Sendable {
    static let shared = SpeedOverlayBurnIn()

    struct Snapshot: @unchecked Sendable {
        let image: CGImage
        let position: BMSOverlayConfig.Position
    }

    private var cachedKey = ""
    private var lastRender: TimeInterval = 0
    private var lockedSnapshot: Snapshot?
    private let lock = NSLock()
    private var timer: Timer?
    private var pipelineActive = false
    private static let renderBaseWidth: CGFloat = 140
    private static let sizeKey = "mirror.speedOverlay.size"

    init() {}

    /// 仅在投屏管线运行中且速度浮窗开启时创建 1s 刷新 Timer（零后台常驻开销）。
    @MainActor
    func setPipelineActive(_ active: Bool) {
        guard pipelineActive != active else { return }
        pipelineActive = active
        syncTimer()
    }

    /// 设置开关切换时同步 Timer 与快照。
    @MainActor
    func synchronizeEnabled() {
        syncTimer()
    }

    @MainActor
    private func syncTimer() {
        guard pipelineActive, SpeedOverlayConfig.enabled else {
            timer?.invalidate()
            timer = nil
            cachedKey = ""
            lock.lock()
            lockedSnapshot = nil
            lock.unlock()
            return
        }
        guard timer == nil else {
            refresh()
            return
        }
        let next = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        next.tolerance = 0.1
        RunLoop.main.add(next, forMode: .common)
        timer = next
        refresh()
    }

    @MainActor
    private func refresh() {
        guard pipelineActive, SpeedOverlayConfig.enabled else {
            syncTimer()
            return
        }
        let speed = Int(SpeedLocator.shared.speedKmh.rounded())
        let throttle = BMSOverlayBurnIn.isAppBackground ? 2.5 : 1
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let hasCache = lockedSnapshot != nil
        lock.unlock()
        if "\(speed)" == cachedKey, hasCache, now - lastRender < throttle { return }

        let card = SpeedOverlayCard(speed: speed)
            .frame(width: Self.renderBaseWidth)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 2
        guard let cg = renderer.cgImage else { return }
        cachedKey = "\(speed)"
        lastRender = now
        lock.lock()
        lockedSnapshot = Snapshot(image: cg, position: SpeedOverlayConfig.position)
        lock.unlock()
    }

    func currentSnapshot() -> Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        return lockedSnapshot
    }
}

private struct SpeedOverlayCard: View {
    let speed: Int

    var body: some View {
        VStack(spacing: 0) {
            Text("\(speed)")
                .scaledFont(46, weight: .bold, design: .rounded)
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1) // impeccable-disable line-limit-one: numeric speed HUD with minimumScaleFactor(0.6)
            Text("km/h")
                .scaledFont(13, weight: .semibold)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(BMSOverlayConfig.overlayOpacity)))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.14)))
        .foregroundStyle(.white)
    }
}

extension SpeedOverlayBurnIn {
    /// 在画布坐标系合成速度卡（原点左下，CI 惯例）。可在任意线程调用。
    nonisolated static func composite(base: CIImage, canvasWidth: CGFloat, canvasHeight: CGFloat) -> CIImage {
        guard let snap = shared.currentSnapshot() else { return base }
        let overlay = CIImage(cgImage: snap.image)
        let targetW = canvasWidth * SpeedOverlayConfig.widthRatio
        let scale = targetW / max(overlay.extent.width, 1)
        let targetH = overlay.extent.height * scale
        let marginX = canvasWidth * 0.05
        let marginY = canvasHeight * 0.05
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
