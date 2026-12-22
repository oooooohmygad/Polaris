import Foundation

/// 车辆开机/关机状态（基于极核云端 `vehicleHomePage` 的 `lockStatus` / `headLockState`）。
/// 供 CarPlay 与原生仪表在车机断电重启后判定「车子是否真的开机」，避免仅连上 Wi-Fi（或家里同网段路由器）
/// 时提前向关机/启动中的车机发起投屏握手导致车机卡死。
enum VehiclePowerState: Int {
    /// 未知（未登录、未选车或地库无网导致云端查询失败）：回落到冷却 + 开机稳定期兜底
    case unknown = -1
    /// 车辆已关机 / 已锁车（lockStatus == 0）
    case poweredOff = 0
    /// 车辆已开机 / 已解锁（lockStatus == 1）
    case poweredOn = 1
}

@MainActor
final class VehiclePowerMonitor {
    static let shared = VehiclePowerMonitor()

    private final class LockedPowerState: @unchecked Sendable {
        private let lock = NSLock()
        private var state: VehiclePowerState = .unknown
        private var updatedAtUptime: TimeInterval = 0
        private var powerOnEpoch: UInt64 = 0
        private var lastPowerOnUptime: TimeInterval = 0

        func write(_ value: VehiclePowerState, at uptime: TimeInterval) -> (previous: VehiclePowerState, transitionedToOn: Bool, epoch: UInt64) {
            lock.lock()
            let previous = state
            let transitionedToOn = (previous == .poweredOff && value == .poweredOn)
            state = value
            updatedAtUptime = uptime
            if transitionedToOn {
                powerOnEpoch &+= 1
                lastPowerOnUptime = uptime
            }
            let epoch = powerOnEpoch
            lock.unlock()
            return (previous, transitionedToOn, epoch)
        }

        func reset() {
            lock.lock()
            state = .unknown
            updatedAtUptime = 0
            powerOnEpoch = 0
            lastPowerOnUptime = 0
            lock.unlock()
        }

        func read(maxAge: TimeInterval) -> VehiclePowerState {
            lock.lock()
            let current = state
            let ts = updatedAtUptime
            lock.unlock()
            guard ts > 0, ProcessInfo.processInfo.systemUptime - ts <= maxAge else {
                return .unknown
            }
            return current
        }

        func snapshot(maxAge: TimeInterval) -> (state: VehiclePowerState, powerOnEpoch: UInt64, lastPowerOnUptime: TimeInterval) {
            lock.lock()
            let current = state
            let ts = updatedAtUptime
            let epoch = powerOnEpoch
            let onAt = lastPowerOnUptime
            lock.unlock()
            let fresh: VehiclePowerState = (ts > 0 && ProcessInfo.processInfo.systemUptime - ts <= maxAge) ? current : .unknown
            return (fresh, epoch, onAt)
        }
    }

    private let box = LockedPowerState()
    private(set) var currentVin: String = ""
    private var lastFetchAttemptUptime: TimeInterval = 0
    private var inFlightTask: Task<VehiclePowerState, Never>?

    private init() {}

    /// 仅绑定当前选中的 VIN（如来自不含 lockStatus 的 vehicle/list 概要接口），
    /// 不覆盖权威开关机状态，防止把缺失字段误判成「关机(0) → 开机(1)」伪跳变。
    func setCurrentVin(_ vin: String) {
        guard !vin.isEmpty else { return }
        if currentVin != vin {
            currentVin = vin
            box.reset()
        }
    }

    /// 由权威数据源（vehicleHomePage 详情 / 显式控车锁车指令）同步最新开关机状态。
    func sync(vin: String, isLocked: Bool) {
        guard !vin.isEmpty else { return }
        if currentVin != vin {
            currentVin = vin
            box.reset()
        }
        let next: VehiclePowerState = isLocked ? .poweredOff : .poweredOn
        let result = box.write(next, at: ProcessInfo.processInfo.systemUptime)
        if result.previous != next {
            let edgeTag = result.transitionedToOn ? " [开机沿 #\(result.epoch)]" : ""
            PolarisDiagnosticLog.log("POWER", "车辆开关机状态变更：\(Self.label(result.previous)) → \(Self.label(next))\(edgeTag) (VIN=\(vin))")
        }
    }

    private static func label(_ state: VehiclePowerState) -> String {
        switch state {
        case .poweredOn: return "已开机(1)"
        case .poweredOff: return "已锁车关机(0)"
        case .unknown: return "未知(-1)"
        }
    }

    func clear() {
        inFlightTask?.cancel()
        inFlightTask = nil
        currentVin = ""
        box.reset()
        lastFetchAttemptUptime = 0
    }

    /// 读取最近 `maxAge` 秒内确认过的车辆开关机状态；超期（如地库断网很久）返回 `.unknown` 以免误锁死。
    nonisolated func freshState(maxAge: TimeInterval = 20) -> VehiclePowerState {
        box.read(maxAge: maxAge)
    }

    /// 读取车辆开关机状态与单调递增的「关机(0) → 开机(1)」沿计数器（供投屏状态机无感后台重连）。
    nonisolated func powerSnapshot(maxAge: TimeInterval = 20) -> (state: VehiclePowerState, powerOnEpoch: UInt64, lastPowerOnUptime: TimeInterval) {
        box.snapshot(maxAge: maxAge)
    }

    /// 非阻塞触发一次节流刷新（用于同步轮询回调里顺带更新车辆开机态）。
    nonisolated func triggerRefreshIfNeeded(minInterval: TimeInterval = 4.0) {
        Task { @MainActor [weak self] in
            _ = await self?.refreshIfNeeded(minInterval: minInterval)
        }
    }

    /// 节流单飞刷新车辆开机状态（至少间隔 `minInterval` 秒请求一次云端 `vehicleHomePage`，不压垮接口）。
    @discardableResult
    func refreshIfNeeded(minInterval: TimeInterval = 4.0) async -> VehiclePowerState {
        let vin = currentVin
        guard !vin.isEmpty, ZeehoClient.shared.token != nil else {
            return freshState()
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let existing = inFlightTask {
            return await existing.value
        }
        if now - lastFetchAttemptUptime < minInterval {
            return freshState()
        }
        lastFetchAttemptUptime = now

        let task = Task<VehiclePowerState, Never> { @MainActor [weak self] in
            defer { self?.inFlightTask = nil }
            do {
                let response = try await ZeehoClient.shared.get(
                    "/v1.0/app/cfmotoserverapp/vehicleHomePage/\(vin)",
                    fresh: true
                )
                guard let self, self.currentVin == vin else { return .unknown }
                let code = ZeehoClient.codeString(response["code"])
                guard code.isEmpty || code == "10000" else { return self.freshState() }
                let raw = response["data"] ?? response
                let dict: [String: Any]? = (raw as? [String: Any]) ?? (raw as? [[String: Any]])?.first
                guard var json = dict else { return self.freshState() }
                json["vinNo"] = vin
                if let nested = json["vehicleInfo"] as? [String: Any] {
                    json.merge(nested) { current, _ in current }
                }
                guard let parsed = Vehicle(json: json) else { return self.freshState() }
                self.sync(vin: vin, isLocked: parsed.isLocked)
                return self.freshState()
            } catch {
                PolarisDiagnosticLog.log("POWER", "云端车辆开关机状态刷新失败：\(error.localizedDescription)")
                return self?.freshState() ?? .unknown
            }
        }
        inFlightTask = task
        return await task.value
    }
}
