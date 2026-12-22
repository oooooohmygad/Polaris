import AVFoundation
import CoreLocation
import Foundation
import UIKit

#if !WIDGET_EXTENSION
private final class ChargeKeepAliveStateBox: @unchecked Sendable {
    static let shared = ChargeKeepAliveStateBox()
    private let lock = NSLock()
    private var playingAudio = false
    private var locationActive = false

    func getAudio() -> Bool { lock.withLock { playingAudio } }
    func setAudio(_ value: Bool) { lock.withLock { playingAudio = value } }
    func getLocation() -> Bool { lock.withLock { locationActive } }
    func setLocation(_ value: Bool) { lock.withLock { locationActive = value } }
}

/// 充电灵动岛后台保活：仅在「车辆充电中（未满 100%）」期间维持进程存活，
/// 使锁屏与灵动岛持续实时刷新至 100%。
///
/// 双层保活策略：
/// - **主方案（iOS 17+ `CLBackgroundActivitySession` + 3km 粗略低功耗定位）**：
///   与已验证后台稳定运行的 `RideLearningKeepAlive` 同源；不占用音频会话、零干扰蓝牙耳机/维麦通音乐、
///   且不会被 iOS 26/27 `mediaserverd` 静音检测挂起。仅在充电未满 100% 时激活，不读取/存储/上传任何坐标。
/// - **兜底方案（未授予位置权限时）**：自动回退为 48 kHz / -78 dBFS 非零静音（`.mixWithOthers`）。
///
/// 边界纪律：
/// - 未充电、充满 100%、拔枪或退出登录时立刻停止并释放全部保活资源，平时零耗电；
/// - 若 CarPlay 投屏保活（CPKeepAlive）正在运行，不抢占或关闭其音频会话；
/// - 使用独立 `DispatchSourceTimer`，彻底脱离 SwiftUI `.task` 生命周期，锁屏后仍按 20 秒节拍稳定拉电。
@MainActor
final class PolarisChargeBackgroundKeepAlive: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = PolarisChargeBackgroundKeepAlive()

    private static let enabledKey = "polaris.charge.backgroundKeepAlive"

    static var enabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: enabledKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: enabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            if !newValue {
                shared.setChargingActive(false)
            }
        }
    }

    /// 线程安全只读快照（供跨模块 AudioSessionCoordinator 查询，绝不阻塞主线程）
    nonisolated static var isAudioKeepAlivePlaying: Bool {
        ChargeKeepAliveStateBox.shared.getAudio()
    }

    /// 线程安全只读快照（供诊断日志导出确认当前是否启用低功耗定位后台保活）
    nonisolated static var isLocationKeepAliveRunning: Bool {
        ChargeKeepAliveStateBox.shared.getLocation()
    }

    private static func setPlayingAudioFlag(_ value: Bool) {
        ChargeKeepAliveStateBox.shared.setAudio(value)
    }

    private static func setLocationFlag(_ value: Bool) {
        ChargeKeepAliveStateBox.shared.setLocation(value)
    }

    @Published private(set) var isActive = false
    /// 后台定时保活心跳回调：由 `PolarisChargeRefreshModifier` 注册，由 `DispatchSourceTimer` 独立驱动，
    /// 防止锁屏后 SwiftUI 视图树 `.task` 挂起导致充电灵动岛停更。
    var onBackgroundTick: (() -> Void)?
    /// 静音保活播放器此刻是否正在占用音频会话（供 CPKeepAlive / 仪表保活协调释放）
    var isPlayingAudio: Bool { player?.isPlaying == true }
    private var player: AVAudioPlayer? {
        didSet { Self.setPlayingAudioFlag(player?.isPlaying == true) }
    }
    private var locationManager: CLLocationManager?
    private var backgroundSession: CLBackgroundActivitySession?
    private var locationKeepAliveActive = false {
        didSet { Self.setLocationFlag(locationKeepAliveActive) }
    }
    private var watchdogSource: DispatchSourceTimer?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var observing = false
    private var isInterrupted = false
    private var lastBackgroundTickUptime: TimeInterval = 0

    private override init() {
        super.init()
    }

    func setChargingActive(_ active: Bool) {
        let shouldRun = active && Self.enabled
        if shouldRun {
            guard !isActive else {
                ensureKeepAliveRunning()
                return
            }
            isActive = true
            isInterrupted = false
            observeIfNeeded()
            ensureKeepAliveRunning()
            startWatchdog()
        } else {
            guard isActive || player != nil || locationKeepAliveActive || backgroundSession != nil || bgTask != .invalid else { return }
            let hadAudio = player != nil
            isActive = false
            isInterrupted = false
            watchdogSource?.cancel()
            watchdogSource = nil
            stopLocationKeepAlive()
            stopAudioFallback()
            endBackgroundTask()
            PolarisDiagnosticLog.log("CHARGE", "充电后台保活已关闭（释放全部后台资源）")
            // 仅当本模块确实占过音频兜底且 CarPlay 未运行时才释放音频会话，绝不打断用户音乐
            if hadAudio && !CPKeepAlive.shared.isRunning {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    /// 锁屏 / 切后台瞬间同步确认后台保活运行中，并续期系统后台任务兜底。
    func activateForBackgroundTransition() {
        guard isActive else { return }
        renewBackgroundTaskIfNeeded()
        ensureKeepAliveRunning()
    }

    /// 退后台瞬间申请一份系统后台任务作为状态切换过渡期的兜底续命
    func renewBackgroundTaskIfNeeded() {
        guard isActive else { return }
        if bgTask != .invalid {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "polaris.charge.live") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endBackgroundTask()
            }
        }
    }

    private func endBackgroundTask() {
        guard bgTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(bgTask)
        bgTask = .invalid
    }

    private func ensureKeepAliveRunning() {
        guard isActive else { return }
        if ensureLocationKeepAliveIfAuthorized() {
            // 主方案（CLBackgroundActivitySession + 3km 低功耗定位）已生效：释放静音音频避免干扰蓝牙音乐
            stopAudioFallback()
            return
        }
        // 未授予位置权限时自动回退为 48 kHz 非零静音保活
        ensureAudioFallbackIfNeeded()
    }

    /// 返回 true 表示已成功持有 `CLBackgroundActivitySession` + 3km 粗略定位后台资格。
    @discardableResult
    private func ensureLocationKeepAliveIfAuthorized() -> Bool {
        let mgr = locationManager ?? makeLocationManager()
        locationManager = mgr
        let status = mgr.authorizationStatus
        guard status == .authorizedWhenInUse || status == .authorizedAlways else {
            return false
        }
        if !locationKeepAliveActive {
            backgroundSession = CLBackgroundActivitySession()
            mgr.allowsBackgroundLocationUpdates = true
            mgr.showsBackgroundLocationIndicator = true
            mgr.startUpdatingLocation()
            locationKeepAliveActive = true
            PolarisDiagnosticLog.log("CHARGE", "充电后台保活已激活（低功耗 CLBackgroundActivitySession · 3km 粗略定位 · 充满 100% 自动停止，state=\(UIApplication.shared.applicationState.rawValue)）")
        }
        return true
    }

    private func makeLocationManager() -> CLLocationManager {
        let mgr = CLLocationManager()
        mgr.delegate = self
        // 最低功耗粗略定位档位：仅用于保持充电后台进程存活，不拉起高精度 GPS 芯片，不保存/上传任何坐标
        mgr.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        mgr.distanceFilter = 5000
        mgr.activityType = .other
        mgr.pausesLocationUpdatesAutomatically = false
        return mgr
    }

    private func stopLocationKeepAlive() {
        guard locationKeepAliveActive || backgroundSession != nil else { return }
        locationManager?.stopUpdatingLocation()
        locationManager?.allowsBackgroundLocationUpdates = false
        backgroundSession?.invalidate()
        backgroundSession = nil
        locationKeepAliveActive = false
    }

    private func stopAudioFallback() {
        guard player != nil else { return }
        player?.stop()
        player = nil
    }

    private func ensureAudioFallbackIfNeeded() {
        guard isActive, !isInterrupted else { return }
        // CarPlay 投屏已持有后台音频资格，复用即可，不重复创建播放器
        if CPKeepAlive.shared.isRunning {
            stopAudioFallback()
            return
        }
        let session = AVAudioSession.sharedInstance()
        let categoryOK = (session.category == .playback || session.category == .playAndRecord)
            && session.categoryOptions.contains(.mixWithOthers)
        if player?.isPlaying == true, categoryOK {
            return
        }
        do {
            if session.category != .playback && session.category != .playAndRecord {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            } else if !session.categoryOptions.contains(.mixWithOthers) {
                try session.setCategory(session.category, mode: session.mode,
                                        options: session.categoryOptions.union(.mixWithOthers))
            }
            try session.setActive(true)
            let p = try player ?? Self.makeSilentPlayer()
            p.numberOfLoops = -1
            p.volume = 1.0
            if !p.isPlaying {
                p.prepareToPlay()
            }
            player = p
            if !(p.isPlaying || p.play()) {
                player = nil
                PolarisDiagnosticLog.log("AUDIO", "充电静音兜底启动失败（play 返回 false，state=\(UIApplication.shared.applicationState.rawValue)）")
            } else {
                Self.setPlayingAudioFlag(true)
                PolarisDiagnosticLog.log("AUDIO", "充电静音兜底已激活（未授权定位，回退 48kHz/-78dBFS 非零静音，state=\(UIApplication.shared.applicationState.rawValue)）")
            }
        } catch {
            player = nil
            PolarisDiagnosticLog.log("AUDIO", "充电静音兜底异常（state=\(UIApplication.shared.applicationState.rawValue)）：\(error.localizedDescription)")
        }
    }

    /// 独立 `DispatchSourceTimer`：锁屏后即便 SwiftUI `.task` 暂停仍按 20 秒节拍可靠触发拉电与灵动岛更新。
    private func startWatchdog() {
        watchdogSource?.cancel()
        lastBackgroundTickUptime = ProcessInfo.processInfo.systemUptime
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 5, repeating: .seconds(5), leeway: .seconds(2))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isActive else { return }
                self.ensureKeepAliveRunning()
                if UIApplication.shared.applicationState != .active {
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - self.lastBackgroundTickUptime >= 20.0 {
                        self.lastBackgroundTickUptime = now
                        self.onBackgroundTick?()
                    }
                }
            }
        }
        timer.resume()
        watchdogSource = timer
    }

    private func observeIfNeeded() {
        guard !observing else { return }
        observing = true
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let typeRaw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self, self.isActive, !self.locationKeepAliveActive, let typeRaw,
                      let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
                switch type {
                case .began:
                    self.isInterrupted = true
                    self.renewBackgroundTaskIfNeeded()
                case .ended:
                    self.isInterrupted = false
                    self.ensureAudioFallbackIfNeeded()
                @unknown default:
                    break
                }
            }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self, self.isActive, !self.locationKeepAliveActive, !self.isInterrupted, !CPKeepAlive.shared.isRunning else { return }
                guard let reasonRaw, let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else { return }
                if reason == .categoryChange {
                    let cat = AVAudioSession.sharedInstance().category
                    guard cat != .playback, cat != .playAndRecord else { return }
                    self.stopAudioFallback()
                    self.ensureAudioFallbackIfNeeded()
                } else if reason == .oldDeviceUnavailable, self.player?.isPlaying != true {
                    self.ensureAudioFallbackIfNeeded()
                }
            }
        }
        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActive, !self.locationKeepAliveActive else { return }
                self.player = nil
                self.ensureAudioFallbackIfNeeded()
            }
        }
        nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.activateForBackgroundTransition()
            }
        }
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isActive else { return }
                self.renewBackgroundTaskIfNeeded()
                self.ensureKeepAliveRunning()
            }
        }
        nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.endBackgroundTask()
                if self.isActive {
                    self.ensureKeepAliveRunning()
                }
            }
        }
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.endBackgroundTask()
                if self.isActive {
                    self.ensureKeepAliveRunning()
                }
            }
        }
    }

    // MARK: - CLLocationManagerDelegate（仅借后台保活资格，不读取/保存/上传任何位置坐标）

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            guard self.isActive else { return }
            let status = manager.authorizationStatus
            if status == .authorizedWhenInUse || status == .authorizedAlways {
                self.ensureKeepAliveRunning()
            } else if status == .denied || status == .restricted {
                self.stopLocationKeepAlive()
                self.ensureAudioFallbackIfNeeded()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // 故意丢弃坐标：仅借系统低功耗 CLBackgroundActivitySession 维持充电轮询存活
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // 忽略偶发粗略定位错误，不中断后台会话
    }

    /// 1 秒 48 kHz 单声道 20 Hz 极低幅正弦 PCM WAV（未授予位置权限时的兜底方案）
    private static func makeSilentPlayer() throws -> AVAudioPlayer {
        let sampleRate = 48000
        let count = sampleRate
        let dataBytes = count * 2
        var wav = Data(capacity: 44 + dataBytes)
        func appendLE32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        func appendLE16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        wav.append("RIFF".data(using: .ascii)!)
        appendLE32(UInt32(36 + dataBytes))
        wav.append("WAVEfmt ".data(using: .ascii)!)
        appendLE32(16)
        appendLE16(1)
        appendLE16(1)
        appendLE32(UInt32(sampleRate))
        appendLE32(UInt32(sampleRate * 2))
        appendLE16(2)
        appendLE16(16)
        wav.append("data".data(using: .ascii)!)
        appendLE32(UInt32(dataBytes))
        let omega = 2.0 * Double.pi * 20.0 / Double(sampleRate)
        for i in 0..<count {
            let sample = Int16((sin(Double(i) * omega) * 4.0).rounded())
            appendLE16(UInt16(bitPattern: sample))
        }
        return try AVAudioPlayer(data: wav, fileTypeHint: AVFileType.wav.rawValue)
    }
}
#endif
