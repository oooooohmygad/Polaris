#if POLARIS_FULL_RUNTIME
import SwiftUI
import PolarisInstrumentRuntime

/// One native controller/transport/pipeline per authenticated MainTabView.
@MainActor
final class SharedInstrumentDeviceRuntime: ObservableObject {
    @Published private(set) var session: PolarisInstrumentSession?
    private let hostBattery = PolarisHostBatteryFeed()
    private var batteryRelay = DashboardBatteryRelay()
    private var lastProbeDiagKey = ""
    private var lastProbeDiagAt: TimeInterval = 0
    static weak var active: SharedInstrumentDeviceRuntime?

    func ensureSession() {
        guard session == nil else { return }
        batteryRelay.reset()
        Self.active = self
        session = PolarisInstrumentSession(hostBattery: hostBattery, hostProjection: PolarisProjectionHooks(
            acquire: {
                guard let lease = ProjectionSessionGate.shared.acquire(.nativeDashboard) else {
                    PolarisDiagnosticLog.log("APP", "投屏会话锁获取失败：nativeDashboard 被 \(ProjectionSessionGate.shared.owner?.rawValue ?? "未知") 占用")
                    return nil
                }
                PolarisDiagnosticLog.log("APP", "投屏会话锁已获取：nativeDashboard")
                return {
                    ProjectionSessionGate.shared.release(lease)
                    PolarisDiagnosticLog.log("APP", "投屏会话锁已释放：nativeDashboard")
                }
            },
            vehiclePowerState: { VehiclePowerMonitor.shared.freshState().rawValue },
            vehiclePowerEpoch: { VehiclePowerMonitor.shared.powerSnapshot().powerOnEpoch },
            refreshVehiclePowerState: { VehiclePowerMonitor.shared.triggerRefreshIfNeeded(minInterval: 2.5) },
            probeDashboardPort: { [weak self] host, port in
                let res = await ProjectionResumePolicy.probeTCPPortDetailed(host: host, port: port, timeoutSec: 1.5)
                let now = ProcessInfo.processInfo.systemUptime
                let ifTag = res.interfaceName ?? "default"
                let key = "\(host):\(port)|\(res.reachable)|\(res.errnoCode)|\(ifTag)"
                if let self, (key != self.lastProbeDiagKey || now - self.lastProbeDiagAt >= 30.0) {
                    self.lastProbeDiagKey = key
                    self.lastProbeDiagAt = now
                    PolarisDiagnosticLog.log("NET", "10930 轻探活（\(host):\(port) via \(ifTag)）：\(res.detail)")
                }
                return res.reachable
            },
            saveNativeResumeIntent: { subnet, dashboardIP in
                ProjectionResumePolicy.saveIntent(mode: .nativeDashboard, subnet: subnet, dashboardIP: dashboardIP)
                PolarisDiagnosticLog.log("INTENT", "已保存原生仪表续投意图：网段=\(subnet) 目标=\(dashboardIP)")
            },
            loadNativeResumeIntent: {
                guard let intent = ProjectionResumePolicy.loadIntent(for: .nativeDashboard) else { return nil }
                return (subnet: intent.subnet, dashboardIP: intent.dashboardIP)
            },
            clearNativeResumeIntent: {
                ProjectionResumePolicy.clearIntent(onlyIfMode: .nativeDashboard)
                PolarisDiagnosticLog.log("INTENT", "已清除原生仪表续投意图")
            },
            isHostAudioActive: {
                CPKeepAlive.shared.isRunning || PolarisChargeBackgroundKeepAlive.isAudioKeepAlivePlaying
            },
            hostDiagnosticMetadata: {
                Self.buildHostDiagnosticMetadata()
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
        if let created = session {
            PolarisDiagnosticLog.shared.attachForwarder { [weak created] category, message in
                Task { @MainActor in
                    created?.appendHostLog(message, category: category)
                }
            }
        }
    }

    private static func buildHostDiagnosticMetadata() -> [(String, String)] {
        let powerMonitor = VehiclePowerMonitor.shared
        let powerLabel: String = {
            switch powerMonitor.freshState() {
            case .poweredOn: return "已开机(1)"
            case .poweredOff: return "已锁车关机(0)"
            case .unknown: return "未知/无网(-1)"
            }
        }()
        let vinHint = powerMonitor.currentVin.isEmpty ? "未选车" : powerMonitor.currentVin

        let cp = CPMirrorController.shared
        let cpSummary = "状态=\(cp.phase.label) | 极核联动=\(cp.castToZeeho ? "开" : "关") | 仪表=\(cp.zeehoStatus) | 画面=\(cp.hasVideo)"

        let ble = DeviceBLEManager.shared
        let connectedKinds = ble.connectedDevices.values.map { "\($0.kind.title)(\($0.name))" }.sorted()
        let bleSummary = connectedKinds.isEmpty
            ? "无已连外设 | 蓝牙状态=\(ble.powerState.rawValue)"
            : connectedKinds.joined(separator: ", ")

        let bmsStore = BMSStore.shared
        let bmsSummary: String
        if let rt = bmsStore.realtime {
            let mosText = rt.hasMosTemperature ? "\(rt.mosTemperature)℃" : "--"
            let cellTemps = rt.temperatures.isEmpty ? "--" : rt.temperatures.map { "\($0)℃" }.joined(separator: "/")
            bmsSummary = "品牌=\(rt.brand.title) | SOC=\(rt.soc)% | 总压=\(String(format: "%.2fV", rt.totalVoltage)) | 电流=\(String(format: "%+.1fA", rt.current)) | MOS=\(mosText) | 电芯温度=\(cellTemps) | 单体=\(rt.cellCount)串(压差\(String(format: "%.3fV", rt.voltageDiff)))"
        } else {
            bmsSummary = ble.isConnected(.bms) ? "已连接(\(bmsStore.brand.title))等待帧" : "未连接"
        }

        let audioSummary = "CarPlay保活=\(CPKeepAlive.shared.isRunning ? "开" : "关") | 充电定位保活=\(PolarisChargeBackgroundKeepAlive.isLocationKeepAliveRunning ? "开" : "关") | 充电音频兜底=\(PolarisChargeBackgroundKeepAlive.isAudioKeepAlivePlaying ? "开" : "关") | 骑行定位保活=\(RideLearningKeepAlive.shared.isRunning ? "开" : "关")"
        let gateOwner = ProjectionSessionGate.shared.owner?.rawValue ?? "空闲"
        let intentSummary: String
        if let intent = ProjectionResumePolicy.loadIntent() {
            intentSummary = "模式=\(intent.mode.rawValue) | 网段=\(intent.subnet) | 目标=\(intent.dashboardIP) | SSID=\(intent.ssid ?? "未记录")"
        } else {
            intentSummary = "无"
        }

        return [
            ("宿主车辆电源态", "\(powerLabel) | VIN=\(vinHint)"),
            ("宿主 CarPlay 投屏", cpSummary),
            ("宿主蓝牙外设", bleSummary),
            ("宿主保护板 BMS", bmsSummary),
            ("宿主后台保活", audioSummary),
            ("投屏会话锁", gateOwner),
            ("待续投意图", intentSummary),
        ]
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
                    wh: packSpec.wh,
                    batterySource: battery?.source.rawValue
                )
            }
            let controller = session?.controllerReadings(now: now)
            let controllerSignature: String? = {
                guard let session, session.controllerConnected else { return nil }
                let parts = [session.controllerProtocol, session.controllerName]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                return parts.isEmpty ? nil : parts.joined(separator: ":")
            }()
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
                    batterySource: battery?.source.rawValue,
                    controllerSignature: controllerSignature,
                    now: now.timeIntervalSince1970
                )
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    func shutdown() {
        PolarisDiagnosticLog.shared.detachForwarder()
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
                    hostSessionActive: { [weak model] in model?.canEnterMainApp == true },
                    hostVisible: hostVisible, onCarPlay: onCarPlay)
            } else {
                ProgressView().task { if model.canEnterMainApp { runtime.ensureSession() } }
            }
        }
    }
}
#endif
