import CoreLocation
import Foundation
import UIKit

/// 续航自学习后台保活：骑行期间 App 切后台 / 锁屏时，借系统定位后台模式维持进程，
/// 让共享 250ms 采集循环继续积分；同时提供手机 GPS 车速，作为未连控制器时的车速兜底。
///
/// 边界纪律：
/// - 只在「已连上控制器或电池 / 计量模块」时介入：切后台那一刻有实时设备才启动，
///   骑行中（有车速或放电功率）在前台也会启动，确保随后锁屏不断档；
/// - 下拉控制中心 / 弹窗等短暂失活回到前台且未骑行时立即释放；
/// - 连续 10 分钟没有骑行迹象自动释放，平时零额外耗电；
/// - 只读取即时速度，不保留坐标、不落盘、不上传；系统状态栏如实显示后台定位指示；
/// - 不主动弹「始终允许」，只用「使用 App 期间」授权 + iOS 17 后台活动会话。
@MainActor
final class RideLearningKeepAlive: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = RideLearningKeepAlive()

    private static let enabledKey = "polaris.range.backgroundLearning"
    private static let idleTimeout: TimeInterval = 600
    private static let movingThresholdKmh = 1.5
    private static let activeDischargeWatts = 15.0
    private static let gpsFreshness: TimeInterval = 3

    /// 后台继续自学习开关（默认开启，可由续航自学习卡片切换）。
    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled {
                stop()
            } else if authorizationStatus == .notDetermined,
                      UIApplication.shared.applicationState == .active {
                manager.requestWhenInUseAuthorization()
            }
        }
    }

    @Published private(set) var isRunning = false
    @Published private(set) var authorizationStatus: CLAuthorizationStatus

    var isAuthorizationDenied: Bool {
        authorizationStatus == .denied || authorizationStatus == .restricted
    }

    private let manager = CLLocationManager()
    private var backgroundSession: CLBackgroundActivitySession?
    private var hasLiveDevice = false
    private var startedByBackgroundTransition = false
    private var sawRidingDuringSession = false
    private var pendingStartAfterAuthorization = false
    private var lastActivityAt = Date.distantPast
    private var lastFix: (speedKmh: Double, at: Date)?

    private override init() {
        let initialEnabled: Bool = {
            if UserDefaults.standard.object(forKey: Self.enabledKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: Self.enabledKey)
        }()
        self.isEnabled = initialEnabled
        self.authorizationStatus = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.activityType = .otherNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleWillResignActive() }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleDidBecomeActive() }
        }
    }

    /// 由共享采集循环每帧调用：判断骑行状态并按需启停保活。
    /// 当仅连上 BMS/计量模块且未连控制器时，只要前台已授权或监测到放电（>15W）即预热 GPS 车速，避免起步头几百米漏记。
    func observe(speedKmh: Double?, dischargeWatts: Double?, hasLiveDevice: Bool, now: Date = Date()) {
        self.hasLiveDevice = hasLiveDevice
        guard isEnabled else {
            if isRunning { stop() }
            return
        }
        let speed = speedKmh ?? freshGPSSpeedKmh(now: now) ?? 0
        let riding = speed >= Self.movingThresholdKmh || (dischargeWatts ?? 0) > Self.activeDischargeWatts
        let needsGPSWarmup = hasLiveDevice
            && speedKmh == nil
            && UIApplication.shared.applicationState == .active
            && (authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways)
        if riding {
            lastActivityAt = now
            sawRidingDuringSession = true
            startedByBackgroundTransition = false
            if !isRunning { start(allowPrompt: true) }
        } else if needsGPSWarmup && !isRunning {
            lastActivityAt = now
            startedByBackgroundTransition = false
            start(allowPrompt: false)
        } else if isRunning, now.timeIntervalSince(lastActivityAt) > Self.idleTimeout {
            stop()
        }
    }

    /// 最近 3 秒内的有效手机 GPS 车速（km/h）。
    func freshGPSSpeedKmh(now: Date = Date()) -> Double? {
        guard isRunning, let fix = lastFix, now.timeIntervalSince(fix.at) <= Self.gpsFreshness else { return nil }
        return fix.speedKmh
    }

    // MARK: - 启停

    private func handleWillResignActive() {
        // 仍处于前台过渡态：此刻启动后台活动会话，随后锁屏 / 切后台骑行可持续采集。
        // 此处不弹首次授权窗，避免锁屏瞬间弹出系统权限提示打断用户。
        guard isEnabled, hasLiveDevice, !isRunning else { return }
        lastActivityAt = Date()
        startedByBackgroundTransition = true
        sawRidingDuringSession = false
        start(allowPrompt: false)
    }

    private func handleDidBecomeActive() {
        authorizationStatus = manager.authorizationStatus
        // 仅因控制中心 / 通知栏 / 弹窗等短暂失活触发、且期间未骑行时立即释放
        if isRunning, startedByBackgroundTransition, !sawRidingDuringSession {
            stop()
        }
    }

    private func start(allowPrompt: Bool) {
        guard !isRunning else { return }
        authorizationStatus = manager.authorizationStatus
        switch authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            break
        case .notDetermined:
            if allowPrompt, UIApplication.shared.applicationState == .active {
                pendingStartAfterAuthorization = true
                manager.requestWhenInUseAuthorization()
            }
            return
        default:
            return
        }
        backgroundSession = CLBackgroundActivitySession()
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        lastFix = nil
        manager.startUpdatingLocation()
        isRunning = true
    }

    func stop() {
        pendingStartAfterAuthorization = false
        startedByBackgroundTransition = false
        sawRidingDuringSession = false
        guard isRunning || backgroundSession != nil else { return }
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        backgroundSession?.invalidate()
        backgroundSession = nil
        lastFix = nil
        isRunning = false
    }

    // MARK: - CLLocationManagerDelegate（回调在创建管理器的主线程上）

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            let status = manager.authorizationStatus
            authorizationStatus = status
            if status == .authorizedWhenInUse || status == .authorizedAlways {
                if pendingStartAfterAuthorization {
                    pendingStartAfterAuthorization = false
                    lastActivityAt = Date()
                    start(allowPrompt: false)
                }
            } else if status != .notDetermined {
                stop()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            for location in locations { ingest(location) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { lastFix = nil }
    }

    private func ingest(_ location: CLLocation) {
        let now = Date()
        guard isRunning,
              location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 50,
              abs(now.timeIntervalSince(location.timestamp)) <= 5 else { return }
        if location.speed >= 0, location.speedAccuracy < 0 || location.speedAccuracy <= 5 {
            lastFix = (location.speed * 3.6, now)
        }
    }
}
