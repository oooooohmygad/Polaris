#if POLARIS_FULL_RUNTIME
import SwiftUI
import PolarisInstrumentRuntime

/// One native controller/transport/pipeline per authenticated MainTabView.
@MainActor
final class SharedInstrumentDeviceRuntime: ObservableObject {
    @Published private(set) var session: PolarisInstrumentSession?
    private let hostBattery = PolarisHostBatteryFeed()
    private var batteryRelay = DashboardBatteryRelay()
    static weak var active: SharedInstrumentDeviceRuntime?

    func ensureSession() {
        guard session == nil else { return }
        batteryRelay.reset()
        Self.active = self
        session = PolarisInstrumentSession(hostBattery: hostBattery, hostProjection: PolarisProjectionHooks(
            acquire: {
                guard let lease = ProjectionSessionGate.shared.acquire(.nativeDashboard) else { return nil }
                return { ProjectionSessionGate.shared.release(lease) }
            },
            vehiclePowerState: { VehiclePowerMonitor.shared.freshState().rawValue },
            refreshVehiclePowerState: { VehiclePowerMonitor.shared.triggerRefreshIfNeeded(minInterval: 2.5) },
            probeDashboardPort: { host, port in
                await ProjectionResumePolicy.probeTCPPort(host: host, port: port, timeoutSec: 1.5)
            },
            saveNativeResumeIntent: { subnet, dashboardIP in
                ProjectionResumePolicy.saveIntent(mode: .nativeDashboard, subnet: subnet, dashboardIP: dashboardIP)
            },
            loadNativeResumeIntent: {
                guard let intent = ProjectionResumePolicy.loadIntent(for: .nativeDashboard) else { return nil }
                return (subnet: intent.subnet, dashboardIP: intent.dashboardIP)
            },
            clearNativeResumeIntent: {
                ProjectionResumePolicy.clearIntent(onlyIfMode: .nativeDashboard)
            },
            isHostAudioActive: {
                CPKeepAlive.shared.isRunning || PolarisChargeBackgroundKeepAlive.isAudioKeepAlivePlaying
            }
        ), hostBLE: PolarisBLEHooks(acquire: { id, owner in
            InstrumentPeripheralOwnership.shared.acquire(id, owner: owner)
        }, acquireBattery: { id, owner in
            InstrumentPeripheralOwnership.shared.acquire(id, owner: owner, battery: true)
        }, release: { id, owner in
            InstrumentPeripheralOwnership.shared.release(id, owner: owner)
        }, releaseAll: { owner in
            InstrumentPeripheralOwnership.shared.releaseAll(owner: owner)
        }))
    }

    func forgetControllerConnection() {
        if let session {
            session.forgetController()
        } else {
            PolarisInstrumentSession.forgetStoredController()
        }
    }

    func pump() async {
        defer { shutdown() }
        // 开机自动回连上次控制器，与保护板等设备保持一致。
        // 扫描页里「选中设备即连接」仍然保留，两条路径互不冲突：
        // 这里只负责恢复已配置过的控制器，扫描页负责首次或换机连接。
        if (DeviceBLEManager.autoReconnectEnabled && PolarisInstrumentSession.canReconnectSavedController)
            || ProjectionResumePolicy.loadIntent(for: .nativeDashboard) != nil {
            ensureSession()
            if DeviceBLEManager.autoReconnectEnabled, PolarisInstrumentSession.canReconnectSavedController {
                session?.reconnectSavedController()
            }
        }
        while !Task.isCancelled {
            let now = Date()
            var hostSample: DashboardBatterySample?
            if session != nil {
                let sample = DashboardTelemetryAdapter.battery(now: now)
                hostSample = sample
                // Preserve the 250ms freshness check, but do not replace identical
                // readings or extend their original monotonic observation time.
                if batteryRelay.shouldRelay(sample) {
                    if let sample {
                        hostBattery.update(source: "POLARIS · " + sample.source.rawValue,
                            observedAt: sample.observedAt,
                            soc: sample.socPercent.map { Int($0.rounded()) },
                            voltage: sample.voltageV,
                            dischargeWatts: sample.normalizedPackPower(at: now), now: now)
                    } else {
                        hostBattery.clear()
                    }
                }
            }
            // 双轨自学习续航实时采集：复用当前 250ms 主循环，不另起定时器或额外 BLE 轮询。
            let battery = hostSample ?? DashboardTelemetryAdapter.projectionBattery(now: now)
            if let packSpec = DashboardTelemetryAdapter.authoritativePackSpec(now: now) {
                RangeLearningService.shared.syncAuthoritativeBMSPack(
                    voltageV: packSpec.voltageV,
                    capacityAh: packSpec.capacityAh,
                    wh: packSpec.wh
                )
            }
            let controller = session?.controllerReadings(now: now)
            let packPower = DashboardTelemetryAdapter.rangeLearningDischargeWatts(for: battery, now: now)
            // 保留 0W（松油门滑行）与负功率（动能回收），仅过滤明显越界异常值
            let controllerPower = controller?.power.flatMap { ($0.isFinite && abs($0) < 25_000) ? $0 : nil }
            let dischargeWatts = packPower ?? controllerPower
            let learningSOC = DashboardTelemetryAdapter.preciseSOCPercent(for: battery, now: now)
            // 后台自学习：骑行中切后台 / 锁屏时由定位后台模式维持本循环；
            // 未连控制器时用手机 GPS 车速兜底（只取速度、不存坐标；由服务端梯形积分算 Δkm，避免 4Hz/1Hz 重复计距）。
            let keepAlive = RideLearningKeepAlive.shared
            let gpsSpeed = controller?.speed == nil ? keepAlive.freshGPSSpeedKmh(now: now) : nil
            let learningSpeed = controller?.speed ?? gpsSpeed
            let isMoving = (learningSpeed ?? 0) >= 1.5
            // 仅驻车时把负功率/充电态判为插枪充电；行驶中负功率属于 EABS 动能回收
            let isCharging = !isMoving && (battery?.flow == .charging || (packPower ?? 0) < -10)
            keepAlive.observe(speedKmh: learningSpeed, dischargeWatts: isCharging ? nil : dischargeWatts,
                              hasLiveDevice: controller?.speed != nil || battery != nil, now: now)
            if learningSpeed != nil || learningSOC != nil || dischargeWatts != nil {
                RangeLearningService.shared.ingestLiveFrame(
                    speedKmh: learningSpeed,
                    socPercent: learningSOC,
                    voltageV: battery?.voltageV ?? controller?.voltage,
                    dischargeWatts: dischargeWatts,
                    distanceKm: nil,
                    isCharging: isCharging,
                    now: now.timeIntervalSince1970
                )
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    func shutdown() {
        RideLearningKeepAlive.shared.stop()
        session?.shutdown()
        session = nil
        hostBattery.clear()
        batteryRelay.reset()
        if Self.active === self { Self.active = nil }
    }
}

@MainActor
struct FullInstrumentRuntimeLink: View {
    let hostVisible: Bool
    let onCarPlay: () -> Void
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var runtime: SharedInstrumentDeviceRuntime

    var body: some View {
        Group {
            if let session = runtime.session {
                PolarisInstrumentRoot(session: session,
                    hostSessionActive: { [weak model] in model?.isLoggedIn == true },
                    hostVisible: hostVisible, onCarPlay: onCarPlay)
            } else {
                ProgressView().task { if model.isLoggedIn { runtime.ensureSession() } }
            }
        }
    }
}
#endif
