#if canImport(NinebotDashCore)
import CoreLocation
import CoreMotion
import SwiftUI
import NinebotDashCore

/// Foreground-only, explicit opt-in GPS. Coordinates are neither retained nor uploaded.
/// Session tokens prevent a cancelled old render task from stopping a newer task.
@MainActor
final class DashboardGPSProvider: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private let motion = CMMotionManager()
    private let fusion = NativeSpeedFusion()
    private var useFusion = false
    private var motionTimer: Timer?
    private var token: UUID?
    private var tracksTrip = false
    private var capturesNavigation = false
    private(set) var navigationFix: DashboardNavigationFix?
    @Published private(set) var reading: DashboardGPSReading?
    @Published private(set) var status = "未启用手机测速"

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.activityType = .automotiveNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.allowsBackgroundLocationUpdates = false
    }

    func start(trackTrip: Bool = false, captureNavigation: Bool = false) -> UUID {
        if let token, tracksTrip { DashboardTripStore.shared.end(token) }
        stopMotion()
        let defaults = UserDefaults.standard
        useFusion = defaults.bool(forKey: "polaris.preview.imuFusion")
        let response = DashboardSpeedResponse(rawValue: defaults.double(forKey: "polaris.preview.speedResponse")) ?? .standard
        fusion.reset(enabled: useFusion, response: response)
        let id = UUID()
        token = id
        tracksTrip = trackTrip
        capturesNavigation = captureNavigation
        navigationFix = nil
        if trackTrip { DashboardTripStore.shared.begin(id) }
        reading = nil
        updateAuthorization()
        return id
    }

    func stop(_ id: UUID) {
        guard token == id else { return }
        if tracksTrip { DashboardTripStore.shared.end(id) }
        tracksTrip = false
        capturesNavigation = false
        navigationFix = nil
        token = nil
        manager.stopUpdatingLocation()
        stopMotion()
        reading = nil
        status = "未启用手机测速"
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard token != nil else { return }
        updateAuthorization()
    }

    private func updateAuthorization() {
        switch manager.authorizationStatus {
        case .notDetermined:
            status = "等待定位授权"
            manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            status = "等待有效 GPS 速度"
            manager.startUpdatingLocation()
            startMotion()
        case .denied, .restricted:
            manager.stopUpdatingLocation()
            stopMotion()
            reading = nil
            navigationFix = nil
            invalidateTripSample()
            status = "定位权限未开启"
        @unknown default:
            reading = nil
            invalidateTripSample()
            status = "定位状态未知"
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard token != nil, let latest = locations.last else { return }
        let now = Date()
        let value = DashboardGPSReading(observedAt: latest.timestamp,
            speedMetersPerSecond: latest.speed, horizontalAccuracy: latest.horizontalAccuracy,
            speedAccuracy: latest.speedAccuracy)
        let speedKmh = value.speed(at: now)
        reading = speedKmh == nil ? nil : value
        navigationFix = capturesNavigation && reading != nil ? DashboardNavigationFix(
            point: .init(latitude: latest.coordinate.latitude, longitude: latest.coordinate.longitude),
            reading: value, course: latest.courseAccuracy >= 0 && latest.courseAccuracy <= 45 ? latest.course : nil) : nil
        if let reading {
            fusion.ingestGPS(reading, now: now, uptime: ProcessInfo.processInfo.systemUptime,
                             course: latest.course >= 0 ? latest.course : nil, courseAccuracy: latest.courseAccuracy)
        }
        if tracksTrip, let token { DashboardTripStore.shared.ingest(reading, token: token) }
        if let speedKmh {
            let battery = DashboardTelemetryAdapter.projectionBattery(now: now)
            if let packSpec = DashboardTelemetryAdapter.authoritativePackSpec(now: now) {
                RangeLearningService.shared.syncAuthoritativeBMSPack(
                    voltageV: packSpec.voltageV,
                    capacityAh: packSpec.capacityAh,
                    wh: packSpec.wh,
                    batterySource: battery?.source.rawValue
                )
            }
            let packPower = DashboardTelemetryAdapter.rangeLearningDischargeWatts(for: battery, now: now)
            let controllerPower = DashboardTelemetryAdapter.projectionController(now: now)?.powerW.flatMap { ($0.isFinite && abs($0) < 25_000) ? $0 : nil }
            let dischargeWatts = packPower ?? controllerPower
            let learningSOC = DashboardTelemetryAdapter.preciseSOCPercent(for: battery, now: now)
            let isCharging = speedKmh < 1.5 && (battery?.flow == .charging || (packPower ?? 0) < -10)
            RangeLearningService.shared.ingestLiveFrame(
                speedKmh: speedKmh,
                socPercent: learningSOC,
                voltageV: battery?.voltageV,
                dischargeWatts: dischargeWatts,
                distanceKm: nil,
                isCharging: isCharging,
                batterySource: battery?.source.rawValue,
                now: now.timeIntervalSince1970
            )
        }
        status = reading == nil ? "GPS 速度暂不可用" : "手机 GPS 已就绪"
    }

    func estimate(now: Date = Date()) -> NativeSpeedFusion.Estimate? {
        guard let reading, reading.speed(at: now) != nil else { return nil }
        return fusion.estimate(now: now, uptime: ProcessInfo.processInfo.systemUptime)
    }

    private func startMotion() {
        guard useFusion, motion.isDeviceMotionAvailable, motionTimer == nil else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 50.0
        motion.startDeviceMotionUpdates(using: .xArbitraryZVertical)
        // Poll latest sample on the main run loop; serial GPS and IMU access.
        let timer = Timer(timeInterval: 1.0 / 50.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sampleMotion() }
        }
        motionTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopMotion() {
        motionTimer?.invalidate()
        motionTimer = nil
        motion.stopDeviceMotionUpdates()
    }

    private func sampleMotion() {
        guard token != nil, useFusion, let sample = motion.deviceMotion,
              let reading, reading.speed(at: Date()) != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= sample.timestamp, now - sample.timestamp <= 0.25 else { return }
        let a = sample.userAcceleration
        let m = sample.attitude.rotationMatrix
        let g = sample.gravity
        // Same horizontal frame and sign convention as pinned upstream LocationMotionProvider.
        let transpose = abs(m.m13*g.x + m.m23*g.y + m.m33*g.z + 1) <=
                        abs(m.m31*g.x + m.m32*g.y + m.m33*g.z + 1)
        let x = -9.80665 * (transpose ? m.m11*a.x + m.m21*a.y + m.m31*a.z : m.m11*a.x + m.m12*a.y + m.m13*a.z)
        let y = -9.80665 * (transpose ? m.m12*a.x + m.m22*a.y + m.m32*a.z : m.m21*a.x + m.m22*a.y + m.m23*a.z)
        let r = sample.rotationRate
        fusion.ingestMotion(x: x, y: y, rotation: sqrt(r.x*r.x+r.y*r.y+r.z*r.z), uptime: sample.timestamp)
    }

    private func invalidateTripSample() {
        if tracksTrip, let token { DashboardTripStore.shared.ingest(nil, token: token) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard token != nil else { return }
        reading = nil
        navigationFix = nil
        invalidateTripSample()
        status = "GPS 暂不可用"
    }
}
#endif
