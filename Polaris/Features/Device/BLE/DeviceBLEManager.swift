import Foundation
import CoreBluetooth
import UIKit
#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// 单条待下发写入（可分片）：串行队列的队列项
private final class PendingWrite {
    let data: Data
    let characteristic: CBCharacteristic
    let type: CBCharacteristicWriteType
    let maxChunkBytes: Int?
    let continuation: CheckedContinuation<Void, Error>
    var offset = 0
    var timeout: DispatchWorkItem?
    var finished = false

    init(data: Data, characteristic: CBCharacteristic,
         type: CBCharacteristicWriteType, maxChunkBytes: Int? = nil,
         continuation: CheckedContinuation<Void, Error>) {
        self.data = data
        self.characteristic = characteristic
        self.type = type
        self.maxChunkBytes = maxChunkBytes
        self.continuation = continuation
    }
}

/// 扫描发现列表（已识别设备 / 未识别广播）的落库器：独立 ObservableObject，
/// 只有扫描 sheet 观察它。此前两个数组直接挂在 manager 上，每条 RSSI 广播
/// 都要「原地改 + 排序」两次发布，而 manager 的观察者一大片（常驻设备页、
/// 所有详情页）——马路边一开扫描就是每秒 10-30 次整页重算，翻页时尤其卡。
/// 现在 didDiscover 只改私有工作副本，0.5 秒合并一拍、单次赋值发布；
/// 首台设备立即落库，扫描页第一行不用等，记忆设备自动重连也不延迟。
/// 未识别广播按 RSSI 截尾 30 台：人流密集区 15 秒能攒上百台，全量发布没有意义。
/// 仅在主线程调用（CoreBluetooth 回调在 main queue，与 manager 同纪律）。
final class BLEDiscoveryStore: ObservableObject {
    @Published private(set) var devices: [BLEDevice] = []
    @Published private(set) var unrecognized: [UnrecognizedDevice] = []

    /// 「其他蓝牙设备」区上限（按 RSSI 截尾）
    private static let unrecognizedCap = 30
    /// RSSI/改名合并落库窗口：信号格 2Hz 刷新绰绰有余
    private static let flushInterval: TimeInterval = 0.5

    private var workDevices: [UUID: BLEDevice] = [:]
    private var workUnrecognized: [UUID: UnrecognizedDevice] = [:]
    private var flushScheduled = false

    /// 开始新扫描：清空两层列表与工作副本
    func reset() {
        workDevices = [:]
        workUnrecognized = [:]
        flushScheduled = false
        devices = []
        unrecognized = []
    }

    /// 记录/更新一台已识别设备；返回 true 表示本次是首次发现
    @discardableResult
    func register(_ device: BLEDevice) -> Bool {
        let isNew = workDevices[device.id] == nil
        if var old = workDevices[device.id] {
            old.rssi = device.rssi
            if old.name.isEmpty, !device.name.isEmpty { old.name = device.name }
            workDevices[device.id] = old
        } else {
            workDevices[device.id] = device
        }
        if isNew, devices.isEmpty {
            flush()
        } else {
            scheduleFlush()
        }
        return isNew
    }

    /// 记录/更新一台白名单外广播；返回 true 表示首次见到（只对它落日志）
    @discardableResult
    func registerUnrecognized(id: UUID, name: String, rssi: Int) -> Bool {
        if var old = workUnrecognized[id] {
            old.rssi = rssi
            if old.name.isEmpty { old.name = name }
            workUnrecognized[id] = old
            scheduleFlush()
            return false
        }
        workUnrecognized[id] = UnrecognizedDevice(id: id, name: name, rssi: rssi)
        scheduleFlush()
        return true
    }

    /// 手动改归类（低频用户操作，直接落库）
    func setKind(_ kind: DeviceKind, for id: UUID) {
        guard var device = workDevices[id] else { return }
        device.kind = kind
        workDevices[id] = device
        flush()
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.flushInterval) { [weak self] in
            self?.flush()
        }
    }

    /// 单次赋值 = 单次发布；两层列表已在落库时排好序
    private func flush() {
        flushScheduled = false
        devices = workDevices.values.sorted { $0.rssi > $1.rssi }
        unrecognized = Array(
            workUnrecognized.values
                .sorted { $0.rssi > $1.rssi }
                .prefix(Self.unrecognizedCap)
        )
    }
}

/// 设备页统一蓝牙中心：扫描、连接、服务发现、特征读写、通知分发、断线重连。
/// 每类设备（DeviceKind）可同时各连一台；同类再连会替换旧的。
/// 所有 CoreBluetooth 回调都在 main queue 上，UI 可直接观察 @Published 状态。
final class DeviceBLEManager: NSObject, ObservableObject {
    static let shared = DeviceBLEManager()

    enum ConnectionState: String {
        case idle
        case scanning
        case connecting
        case discovering
        case connected
        case disconnected
    }

    /// 单路会话状态（一类设备一条）
    private final class Session {
        var device: BLEDevice
        var peripheral: CBPeripheral
        var characteristics: [String: CBCharacteristic] = [:]
        var activeNotify: CBCharacteristic?
        var notifyTarget: CBCharacteristic?
        var connectionState: ConnectionState = .idle
        var connectionToken = UUID()
        // Huangjin captured-session compatibility, scoped to this physical connection.
        var huangjinAux: CBCharacteristic?
        var huangjinAuxStage = 0
        var huangjinDiscoveryQueue: [CBService] = []
        var huangjinProbe: HuangjinProtocol?
        var pendingServices = 0
        var connectContinuation: CheckedContinuation<Void, Error>?
        var notifyContinuation: CheckedContinuation<Void, Error>?
        // 写入串行队列：上一条未完成前排队下发。旧实现直接覆盖 writeContinuation，
        // 被覆盖的续体只能等 3s 超时，期间后续指令排队被拒——「时而调节不了」的根因
        var writeQueue: [PendingWrite] = []
        var currentWrite: PendingWrite?
        var connectTimeout: DispatchWorkItem?
        var notifyTimeout: DispatchWorkItem?
        var autoReconnect = false
        var reconnectTask: Task<Void, Never>?

        init(device: BLEDevice, peripheral: CBPeripheral) {
            self.device = device
            self.peripheral = peripheral
        }
    }

    @Published private(set) var powerState: CBManagerState = .unknown
    @Published private(set) var isScanning = false
    /// 扫描发现列表走独立小对象（见 BLEDiscoveryStore）：RSSI 风暴只重算扫描 sheet，
    /// 不再连累本 manager 的所有观察者（设备页/详情页）
    let discovery = BLEDiscoveryStore()
    /// 每类已连接设备（同时多类）
    @Published private(set) var connectedDevices: [DeviceKind: BLEDevice] = [:]
    /// 每类连接状态
    @Published private(set) var connectionStates: [DeviceKind: ConnectionState] = [:]
    /// 正在原生挂起等待靠近的记忆设备类型（零扫描、零耗电）
    @Published private(set) var watchingKinds: Set<DeviceKind> = []
    /// 用户本次手动断开、暂不自动靠近回连的设备类型
    @Published private(set) var manuallyPausedKinds: Set<DeviceKind> = []
    @Published private(set) var lastError: String?
    @Published private(set) var logs: [String] = []
    @Published var bmsChannel: BMSChannel = {
        let raw = UserDefaults.standard.string(forKey: "device.bms.channel") ?? ""
        return BMSChannel(rawValue: raw) ?? .ffe1
    }() {
        didSet { UserDefaults.standard.set(bmsChannel.rawValue, forKey: "device.bms.channel") }
    }

    #if canImport(NinebotDashCore)
    // A separate logical slot, sharing this exact central and delegate. Not a DeviceKind:
    // no device-page card, saved connection, generic write or automatic reconnect.
    struct SuniuCandidate: Identifiable {
        let id: UUID
        let name: String
        let rssi: Int
        let observedAt: Date
    }
    @Published private(set) var suniuCandidates: [SuniuCandidate] = []
    @Published private(set) var suniuStatus = "未连接"
    @Published private(set) var suniuScanning = false
    @Published private(set) var suniuBusy = false
    @Published private(set) var suniuReading: DashboardControllerReading?
    private var suniuPeripheral: CBPeripheral?
    private var suniuNotify: CBCharacteristic?
    private var suniuWrite: CBCharacteristic?
    private var suniuTask: Task<Void, Never>?
    private var suniuScanTimeout: DispatchWorkItem?
    private var suniuStopping = false
    private var suniuStarted = false
    private var suniuGeneration = UUID()
    private var suniuLease: ProjectionSessionGate.Lease?
    private let suniuProtocol = DashboardSuniuReadSession()
    #endif

    /// 靠近自动回连守候项（CoreBluetooth 原生无超时 pending connect）
    private struct ProximityWatch {
        let device: BLEDevice
        let peripheral: CBPeripheral
    }

    private var central: CBCentralManager!
    private var cbPeripherals: [UUID: CBPeripheral] = [:]
    private var sessionsByID: [UUID: Session] = [:]
    private var sessionByKind: [DeviceKind: Session] = [:]
    private var proximityWatches: [DeviceKind: ProximityWatch] = [:]
    /// 黄金锂电若首次握手失败则暂停本次靠近守候，待用户手动重试后恢复
    private var huangjinWatchHalted: Set<UUID> = []
    private var scanTimeout: DispatchWorkItem?
    /// 占空比扫描（保护板/计量等无 Service UUID 过滤扫描）：2.5s 扫 / 0.9s 休，
    /// 给蓝牙耳机 A2DP 2.4GHz 音频帧留出无干扰窗口，避免扫描保护板时耳机高频卡顿。
    private var scanDutyWork: DispatchWorkItem?
    private var scanDutyActive = false
    /// 回前台静默短扫兜底（仅用于系统清缓存/地址变化场景，不污染扫描页 UI）
    private var isSilentReconnectScan = false
    private var silentScanDelayWork: DispatchWorkItem?
    private var silentScanTimeoutWork: DispatchWorkItem?
    private var lastSilentFallbackAt: Date = .distantPast
    /// handlerKey → (kind, charFilter?, handler)；通知按外设所属 kind（及可选短特征过滤）精确分发
    private var dataHandlers: [String: (kind: DeviceKind, charFilter: String?, handler: (String, Data) -> Void)] = [:]
    /// 定向读取等待者（外设 UUID → 短特征键 → 排队等待者，如本富充电器 FF12/FF14/FF19/FF25/FF29）
    private var charValueWaiters: [UUID: [String: [CharValueWaiter]]] = [:]

    private final class CharValueWaiter {
        let continuation: CheckedContinuation<Data, Error>
        var timer: DispatchWorkItem?
        private var finished = false
        init(continuation: CheckedContinuation<Data, Error>) { self.continuation = continuation }
        func finish(_ data: Data) {
            guard !finished else { return }
            finished = true
            timer?.cancel()
            timer = nil
            continuation.resume(returning: data)
        }
        func fail(_ error: Error) {
            guard !finished else { return }
            finished = true
            timer?.cancel()
            timer = nil
            continuation.resume(throwing: error)
        }
    }

    private func resumeCharWaiter(deviceID: UUID, charKey: String, data: Data) {
        guard var perChar = charValueWaiters[deviceID], var queue = perChar[charKey], !queue.isEmpty else { return }
        let waiter = queue.removeFirst()
        if queue.isEmpty { perChar.removeValue(forKey: charKey) } else { perChar[charKey] = queue }
        if perChar.isEmpty { charValueWaiters.removeValue(forKey: deviceID) } else { charValueWaiters[deviceID] = perChar }
        waiter.finish(data)
    }

    private func failCharWaiter(deviceID: UUID, charKey: String, waiter: CharValueWaiter, error: Error) {
        if var perChar = charValueWaiters[deviceID], var queue = perChar[charKey] {
            queue.removeAll { $0 === waiter }
            if queue.isEmpty { perChar.removeValue(forKey: charKey) } else { perChar[charKey] = queue }
            if perChar.isEmpty { charValueWaiters.removeValue(forKey: deviceID) } else { charValueWaiters[deviceID] = perChar }
        }
        waiter.fail(error)
    }

    private func failAllCharWaiters(deviceID: UUID, error: Error = DeviceBLEError.notConnected) {
        guard let perChar = charValueWaiters.removeValue(forKey: deviceID) else { return }
        for queue in perChar.values {
            for waiter in queue { waiter.fail(error) }
        }
    }
    private var scanKinds: Set<DeviceKind> = Set(DeviceKind.primaryKinds)
    /// 收包诊断日志限速：每 kind 最近一次落日志时间
    private var lastRXLogAt: [DeviceKind: Date] = [:]
    /// 水冷全特征原始日志观察者（连接后把广播、GATT 表和全部通知/读包原样落日志）
    private weak var waterCoolerObserver: WaterCoolerStore?
    /// 最近一次扫描到的广播摘要（peripheral.id → 文本），供水冷连接时一并落盘分析
    private var advertisementSummaries: [UUID: String] = [:]
    /// 最近一次扫描到的厂商广播原始数据（peripheral.id → Data，供本富充电器解析机型/额定功率）
    private var lastManufacturerData: [UUID: Data] = [:]

    func manufacturerData(for kind: DeviceKind) -> Data? {
        guard let session = sessionByKind[kind] else { return nil }
        return lastManufacturerData[session.device.id]
    }

    override init() {
        super.init()
    }

    private func ensureCentral() {
        guard central == nil else { return }
        central = CBCentralManager(
            delegate: self,
            queue: .main,
            options: ["CBCentralManagerOptionShowPowerPromptKey": false]
        )
    }

    // MARK: - 查询

    /// 任意一类已连接
    var isConnected: Bool { !connectedDevices.isEmpty }

    func isConnected(_ kind: DeviceKind) -> Bool {
        connectionStates[kind] == .connected
    }

    /// 该类型设备是否正在原生等待靠近自动回连
    func isWatching(_ kind: DeviceKind) -> Bool {
        watchingKinds.contains(kind)
    }

    /// 该类型设备是否因用户手动断开而暂停了靠近回连
    func isManuallyPaused(_ kind: DeviceKind) -> Bool {
        manuallyPausedKinds.contains(kind)
    }

    /// Identity of the actual connected session for a device kind, including reconnects to the same UUID.
    func connectionToken(for kind: DeviceKind) -> UUID? {
        guard let session = sessionByKind[kind], session.connectionState == .connected else { return nil }
        return session.connectionToken
    }

    /// Identity of the actual connected BMS session, including reconnects to the same UUID.
    var bmsConnectionToken: UUID? {
        connectionToken(for: .bms)
    }

    func connectedDevice(for kind: DeviceKind) -> BLEDevice? {
        if let published = connectedDevices[kind] { return published }
        if let session = sessionByKind[kind], session.connectionState == .connected {
            return session.device
        }
        return nil
    }

    func connectionState(for kind: DeviceKind) -> ConnectionState {
        connectionStates[kind] ?? .idle
    }

    /// 兼容旧 UI：最近一次/任意一台已连接设备
    var connectedDevice: BLEDevice? {
        if let bms = connectedDevices[.bms] { return bms }
        return connectedDevices.values.first
    }

    /// 兼容旧 UI：优先显示「有连接」或扫描态
    var connectionState: ConnectionState {
        if isScanning { return .scanning }
        if connectedDevices.isEmpty {
            if connectionStates.values.contains(where: { $0 == .connecting || $0 == .discovering }) {
                return .connecting
            }
            return .idle
        }
        return .connected
    }

    func clearLogs() {
        mutatePublished { self.logs = [] }
    }

    func log(_ text: String) {
        // 关键蓝牙连接/断连/自愈事件始终写入全软件诊断日志（跳过高频原始报文与未识别广播）
        if !text.contains(" 收到 ") && !text.contains(" 发送 ") && !text.hasPrefix("广播未识别") {
            PolarisDiagnosticLog.log("BLE-HOST", text)
        }
        // 调试模式关闭时不产生页面内高频日志，并把关掉之前留下的记录清掉
        guard DebugModeStore.isLoggingEnabled else {
            if !logs.isEmpty { clearLogs() }
            return
        }
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        let line = "\(stamp) \(text)"
        // @Published 必须回主线程，否则与 SwiftUI AttributeGraph 交叉等锁会卡死
        // （CarPlay 后台 scene-update 10s → 0x8BADF00D）
        mutatePublished {
            self.logs.append(line)
            if self.logs.count > 80 { self.logs.removeFirst(self.logs.count - 80) }
        }
    }

    /// 所有 @Published 写入走这里：已在主线程则同步执行，否则 async，避免持 Combine 锁等主线程。
    private func mutatePublished(_ body: @escaping () -> Void) {
        if Thread.isMainThread {
            body()
        } else {
            DispatchQueue.main.async(execute: body)
        }
    }

    /// 错误提示：一律走主线程发布。
    ///
    /// 反例就是 2026-11-30 14:57:58 那次 0x8BADF00D 闪退的根因：
    /// `connect` / `connectCore` 是**非隔离 async 函数**，从 `@MainActor` 的 Task 里
    /// `await` 调用时并不会留在主线程——它们会切到协作线程池执行。于是这里对
    /// `@Published lastError` 的写就在后台线程触发了 `objectWillChange`；
    /// SwiftUI 在该后台线程冲 AttributeGraph 时需要主线程（syncMainIfReferences），
    /// 而主线程此刻正好在 didDisconnectPeripheral → failConnect 里抢同一把 Combine 锁
    /// → 双向死锁，10 秒 scene-update watchdog 直接 SIGKILL（表现：投屏中突然卡住然后闪退）。
    private func setLastError(_ message: String?) {
        mutatePublished { self.lastError = message }
    }

    func registerDataHandler(_ key: String, kind: DeviceKind, handler: @escaping (Data) -> Void) {
        dataHandlers[key] = (kind, nil, { _, data in handler(data) })
    }

    func registerDataHandlerWithCharacteristic(_ key: String, kind: DeviceKind, handler: @escaping (String, Data) -> Void) {
        dataHandlers[key] = (kind, nil, handler)
    }

    /// 按短特征 UUID 过滤通知（如本富充电器 FF11 实时 / FF13 校准）
    func registerDataHandler(_ key: String, kind: DeviceKind, charFilter: String, handler: @escaping (Data) -> Void) {
        dataHandlers[key] = (kind, charFilter.uppercased(), { _, data in handler(data) })
    }

    /// 兼容旧调用：按常见 key 推断 kind
    func registerDataHandler(_ key: String, handler: @escaping (Data) -> Void) {
        let kind: DeviceKind
        switch key {
        case "bms": kind = .bms
        case "headlight", "motor": kind = .shilanLight
        case "charger": kind = .charger
        case "dianjing": kind = .dianjingMeter
        case "lamp": kind = .lamp
        case "waterCooler": kind = .waterCooler
        default: kind = .bms
        }
        registerDataHandler(key, kind: kind, handler: handler)
    }

    func unregisterDataHandler(_ key: String) {
        dataHandlers.removeValue(forKey: key)
    }

    func registerWaterCoolerObserver(_ store: WaterCoolerStore) {
        waterCoolerObserver = store
    }

    /// 安全只读：重新读取已连水冷设备的全部可读特征值
    func readAllWaterCoolerCharacteristics() {
        guard let session = sessionByKind[.waterCooler], session.peripheral.state == .connected else { return }
        var count = 0
        for service in session.peripheral.services ?? [] {
            for ch in service.characteristics ?? [] where ch.properties.contains(.read) {
                session.peripheral.readValue(for: ch)
                count += 1
            }
        }
        let observer = waterCoolerObserver
        Task { @MainActor in
            observer?.recordEvent(tag: "READ-ALL", message: "已触发重读 \(count) 个可读特征")
        }
    }

    /// 切换已连充电器的协议品牌（若目标品牌的通知特征不同则自动重新订阅）
    func updateChargerBrand(_ brand: ChargerBrand) {
        guard let session = sessionByKind[.charger] else { return }
        session.device.chargerBrand = brand
        if session.peripheral.state == .connected {
            let canNotify: (CBCharacteristic) -> Bool = {
                $0.properties.contains(.notify) || $0.properties.contains(.indicate)
            }
            if let nextNotify = findCharacteristic(session, serviceID: brand.serviceID, charID: brand.notifyID, predicate: canNotify),
               nextNotify.uuid != session.activeNotify?.uuid {
                if let old = session.activeNotify {
                    session.peripheral.setNotifyValue(false, for: old)
                }
                session.activeNotify = nextNotify
                session.peripheral.setNotifyValue(true, for: nextNotify)
                log("充电器切换协议 \(brand.title)，改订阅 \(Self.shortUUIDKey(nextNotify.uuid))")
            }
        }
        publishState()
        saveConnectionArchive()
    }

    /// publishState 合并：BLE 回调密集时（记忆设备搜不到重连/断连风暴）
    /// 每次调用都各发 3 次 objectWillChange 会让主线程在 Combine 锁上排队
    /// 直至 watchdog SIGKILL（表现为卡骨架屏后闪退）。这里按主线程一拍合并：
    /// 快照存 pending，已在主线程排队的更新直接覆盖，一次 drain 只发一次。
    private let publishStateLock = NSLock()
    private var publishStatePending = false
    private var pendingConnectedDevices: [DeviceKind: BLEDevice] = [:]
    private var pendingConnectionStates: [DeviceKind: ConnectionState] = [:]

    private func publishState() {
        var devices: [DeviceKind: BLEDevice] = [:]
        var states: [DeviceKind: ConnectionState] = [:]
        for (kind, session) in sessionByKind {
            states[kind] = session.connectionState
            if session.connectionState == .connected {
                devices[kind] = session.device
            }
        }
        publishStateLock.lock()
        pendingConnectedDevices = devices
        pendingConnectionStates = states
        let shouldSchedule = !publishStatePending
        publishStatePending = true
        publishStateLock.unlock()
        guard shouldSchedule else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.publishStateLock.lock()
            let devices = self.pendingConnectedDevices
            let states = self.pendingConnectionStates
            self.publishStatePending = false
            self.publishStateLock.unlock()
            // @Published setter 自带 objectWillChange；不再手动叠加 send
            // （手动 send 曾把每次发布放大成 3 次，锁竞争是卡死根因）
            self.connectedDevices = devices
            self.connectionStates = states
        }
    }

    // MARK: - 连接记忆（每类一台）

    private static let archiveKey = "device.last.connections"

    /// 所有设备类型都保留连接记忆并参与开机自动回连。
    /// 旧版本曾把速牛灯具与点睛仪表排除在外（只连用、不记忆），
    /// 现按用户要求统一，历史清空逻辑随空集合自然失效。
    static let memoryExcludedKinds: Set<DeviceKind> = []

    private func saveConnectionArchive() {
        // 合并而非重建：BMS 等设备掉线后，后续连任意一台设备都不能把它的记忆冲掉。
        // 只有显式「忘记」/「清除缓存」/同类换机才清对应档案。
        //
        // 必须从 sessionByKind 落档，不能读 connectedDevices：
        // publishState() 把 connectedDevices 更新排到下一拍主线程，
        // finishDiscovery / 订阅成功里立刻 save 时 connectedDevices 往往还是旧快照，
        // 刚连上的保护板（尤其彦阳）会「连过一次却记不住」。
        var all = UserDefaults.standard.dictionary(forKey: Self.archiveKey) as? [String: [String: String]] ?? [:]
        // 灯具/点睛不进记忆：历史上存过的也一并清掉
        for kind in Self.memoryExcludedKinds { all.removeValue(forKey: kind.rawValue) }
        var firstLegacy: (kind: DeviceKind, id: UUID, name: String, brand: String, lamp: String)?
        for (kind, session) in sessionByKind {
            guard !Self.memoryExcludedKinds.contains(kind) else { continue }
            switch session.connectionState {
            case .connected, .discovering, .connecting: break
            default: continue
            }
            var device = session.device
            // 广播名偶尔晚到/为空（按 UUID 直连的回连路径尤其常见）：
            // 空名落档会让设备卡的「上次连接」永远显示不出来，这里用 CB 缓存的系统名兜底
            let resolvedName: String = {
                let trimmed = device.name.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { return trimmed }
                return cbPeripherals[device.id]?.name
                    ?? session.peripheral.name
                    ?? ""
            }()
            if device.name.trimmingCharacters(in: .whitespaces).isEmpty, !resolvedName.isEmpty {
                device.name = resolvedName
                if kind == .bms, device.bmsBrand == nil {
                    device.bmsBrand = BMSBrand.detect(name: resolvedName)
                }
                session.device = device
            }
            let brand = device.bmsBrand?.rawValue
                ?? (kind == .bms ? BMSBrand.detect(name: resolvedName)?.rawValue : nil)
                ?? ""
            let chargerBrand = device.chargerBrand?.rawValue ?? ""
            let lamp = device.lampTransport?.rawValue ?? ""
            all[kind.rawValue] = [
                "id": device.id.uuidString,
                "name": resolvedName,
                "kind": device.kind.rawValue,
                "brand": brand,
                "chargerBrand": chargerBrand,
                "lampTransport": lamp,
            ]
            if firstLegacy == nil || kind == .bms {
                firstLegacy = (kind, device.id, resolvedName, brand, lamp)
            }
        }
        UserDefaults.standard.set(all, forKey: Self.archiveKey)
        // 兼容旧单档案
        if let first = firstLegacy {
            UserDefaults.standard.set([
                "id": first.id.uuidString,
                "name": first.name,
                "kind": first.kind.rawValue,
                "brand": first.brand,
                "lampTransport": first.lamp,
            ], forKey: "device.last.connection")
        }
    }

    private func clearConnectionArchive(kind: DeviceKind? = nil) {
        if let kind {
            var all = UserDefaults.standard.dictionary(forKey: Self.archiveKey) as? [String: [String: String]] ?? [:]
            all.removeValue(forKey: kind.rawValue)
            UserDefaults.standard.set(all, forKey: Self.archiveKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.archiveKey)
            UserDefaults.standard.removeObject(forKey: "device.last.connection")
        }
    }

    /// 自动回连总开关（设备设置页可关，切换立即生效无需重启）
    static var autoReconnectEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "device.autoReconnect.enabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "device.autoReconnect.enabled") }
    }

    /// 切换「靠近自动回连」总开关并立即联动所有记忆设备守候态
    func setAutoReconnectEnabled(_ enabled: Bool) {
        Self.autoReconnectEnabled = enabled
        if enabled {
            mutatePublished { self.manuallyPausedKinds.removeAll() }
            huangjinWatchHalted.removeAll()
            syncProximityAutoReconnect(triggerForegroundFallbackScan: true)
        } else {
            stopAllProximityWatching()
        }
    }

    /// App 切回前台时调用：确保所有「连接记忆」设备保持靠近守候（默认依赖系统原生 pending connect，
    /// 不盲目启动无过滤全信道 BLE 扫描以免干扰蓝牙耳机音频），同时体检已连接的 BMS 会话健康。
    func handleAppBecameActive() {
        syncProximityAutoReconnect(triggerForegroundFallbackScan: false)
        verifyBMSHealthOnForeground()
    }

    /// 回到前台时检查已连接 BMS 的底层状态：外设已掉线则立即转入重连；通知被系统静默关掉则自动重订。
    private func verifyBMSHealthOnForeground() {
        guard let session = sessionByKind[.bms], session.connectionState == .connected else { return }
        if session.peripheral.state != .connected {
            log("回前台发现保护板底层已断开（state=\(session.peripheral.state.rawValue)），触发自动重连")
            Task { @MainActor [weak self] in
                await self?.recoverBMSConnection()
            }
            return
        }
        if let active = session.activeNotify, !active.isNotifying {
            log("回前台发现保护板通知订阅已关闭，自动重新订阅 \(Self.shortUUIDKey(active.uuid))")
            session.peripheral.setNotifyValue(true, for: active)
        }
    }

    /// 已保存的连接记忆（设备设置页用）：kind → (id, name)
    /// 灯具/点睛不返回，且历史残留档案在此顺手清除
    static func savedConnections() -> [DeviceKind: (id: UUID, name: String)] {
        guard var all = UserDefaults.standard.dictionary(forKey: archiveKey) as? [String: [String: String]] else {
            return [:]
        }
        var purged = false
        for kind in memoryExcludedKinds where all.removeValue(forKey: kind.rawValue) != nil {
            purged = true
        }
        if purged {
            UserDefaults.standard.set(all, forKey: archiveKey)
        }
        var result: [DeviceKind: (id: UUID, name: String)] = [:]
        for (key, entry) in all {
            guard let kind = DeviceKind(rawValue: key),
                  let idString = entry["id"], let id = UUID(uuidString: idString) else { continue }
            result[kind] = (id, entry["name"] ?? "")
        }
        return result
    }

    /// 忘记某类的记忆（已连接则同时断开，并撤销靠近守候），下次不再自动回连该类
    func removeSavedConnection(kind: DeviceKind) {
        cancelProximityWatch(kind: kind, cancelPeripheral: true)
        mutatePublished { self.manuallyPausedKinds.remove(kind) }
        if let session = sessionByKind[kind] {
            disconnectSession(session, keepArchive: false, announce: true)
        } else {
            clearConnectionArchive(kind: kind)
            // 未连接路径原本不动任何 @Published，SwiftUI 不重绘——
            // 表现为「点忘记没反应」，这里补一次状态发布让记忆列表立刻消失
            publishState()
        }
        syncProximityAutoReconnect(triggerForegroundFallbackScan: false)
    }

    static func savedConnectionName() -> String? {
        if let all = UserDefaults.standard.dictionary(forKey: archiveKey) as? [String: [String: String]],
           let first = all.values.first,
           let name = first["name"], !name.isEmpty {
            return name
        }
        let archive = UserDefaults.standard.dictionary(forKey: "device.last.connection") as? [String: String]
        return archive?["name"].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// 读取「连接记忆」中所有开启自动回连的设备档案
    private func savedAutoReconnectDevices() -> [DeviceKind: BLEDevice] {
        var archives: [[String: String]] = []
        if let all = UserDefaults.standard.dictionary(forKey: Self.archiveKey) as? [String: [String: String]] {
            archives = Array(all.values)
        } else if let one = UserDefaults.standard.dictionary(forKey: "device.last.connection") as? [String: String] {
            archives = [one]
        }
        var result: [DeviceKind: BLEDevice] = [:]
        for archive in archives {
            guard let idString = archive["id"],
                  let id = UUID(uuidString: idString),
                  let kindRaw = archive["kind"],
                  let kind = DeviceKind(rawValue: kindRaw) else { continue }
            guard !Self.memoryExcludedKinds.contains(kind), kind.autoReconnectByDefault else { continue }
            let name = archive["name"] ?? ""
            let namedBrand = kind == .bms ? BMSBrand.detect(name: name) : nil
            let brand = namedBrand == .huangjin ? namedBrand :
                (archive["brand"].flatMap { BMSBrand(rawValue: $0) } ?? namedBrand)
            let chargerBrand = archive["chargerBrand"].flatMap { ChargerBrand(rawValue: $0) }
                ?? (kind == .charger ? ChargerBrand.detect(name: name) : nil)
            let lampTransport = archive["lampTransport"].flatMap { LampTransport(rawValue: $0) }
                ?? (kind == .lamp ? LampTransport.detect(name: name) : nil)
            result[kind] = BLEDevice(
                id: id,
                name: name,
                rssi: 0,
                kind: kind,
                bmsBrand: brand,
                chargerBrand: chargerBrand,
                lampTransport: lampTransport
            )
        }
        return result
    }

    /// 供连接记忆统一使用：对所有开启自动回连的记忆设备挂起 iOS 原生无超时 pending connect。
    /// 离开车机期间零轮询、零报错、零耗电；再次靠近车机收到广播时由 iOS 蓝牙栈直接触发 didConnect 秒连。
    func autoConnectSavedDevice() {
        syncProximityAutoReconnect(triggerForegroundFallbackScan: true)
    }

    func syncProximityAutoReconnect(triggerForegroundFallbackScan: Bool = false) {
        guard Self.autoReconnectEnabled else {
            stopAllProximityWatching()
            return
        }
        ensureCentral()
        guard central?.state == .poweredOn else { return }

        let saved = savedAutoReconnectDevices()
        let activeBatteryKinds = Set(sessionByKind.compactMap { kind, session -> DeviceKind? in
            switch session.connectionState {
            case .connected, .connecting, .discovering: return kind
            default: return nil
            }
        })
        let hasActiveMeter = DeviceKind.meterKinds.contains { activeBatteryKinds.contains($0) }
        let hasActiveBMS = activeBatteryKinds.contains(.bms)
        #if POLARIS_FULL_RUNTIME
        let foreignBattery = InstrumentPeripheralOwnership.shared.hasForeignBattery(owner: InstrumentPeripheralOwnership.hostOwner)
        #else
        let foreignBattery = false
        #endif

        // 筛选当前应当进入靠近守候的设备集合（遵守互斥、手动暂停与黄金锂电首读保护）
        var desired: [DeviceKind: BLEDevice] = [:]
        var chosenMeterKind: DeviceKind?
        for kind in DeviceKind.allCases {
            guard let device = saved[kind] else { continue }
            if activeBatteryKinds.contains(kind) { continue }
            if manuallyPausedKinds.contains(kind) { continue }
            if device.bmsBrand == .huangjin, huangjinWatchHalted.contains(device.id) { continue }
            let isBatteryKind = (kind == .bms || DeviceKind.meterKinds.contains(kind))
            if isBatteryKind && foreignBattery { continue }
            if kind == .bms && hasActiveMeter { continue }
            if DeviceKind.meterKinds.contains(kind) {
                if hasActiveBMS { continue }
                // 保护板与计量模块互斥：若记忆里同时存了保护板与计量模块且均未连接，优先守候保护板
                if saved[.bms] != nil && !manuallyPausedKinds.contains(.bms) { continue }
                if chosenMeterKind != nil { continue }
                chosenMeterKind = kind
            }
            desired[kind] = device
        }

        // 撤销不再需要守候的类型
        for (kind, watch) in Array(proximityWatches) {
            if desired[kind]?.id != watch.device.id {
                cancelProximityWatch(kind: kind, cancelPeripheral: true)
            }
        }

        var missingHandle = false
        for (kind, device) in desired {
            if let existing = proximityWatches[kind],
               existing.device.id == device.id,
               existing.peripheral.state == .connecting {
                continue
            }
            let cb = cbPeripherals[device.id] ?? central.retrievePeripherals(withIdentifiers: [device.id]).first
            guard let cb else {
                missingHandle = true
                continue
            }
            cb.delegate = self
            cbPeripherals[device.id] = cb
            proximityWatches[kind] = ProximityWatch(device: device, peripheral: cb)
            if cb.state == .connected {
                let promoted = takeProximityWatch(for: cb)
                if let promoted {
                    promoteProximityWatch(promoted)
                }
            } else {
                central.connect(cb, options: nil)
                log("靠近自动回连守候中（\(kind.shortTitle)）：\(device.displayName)")
            }
        }

        publishWatchingKinds()

        if desired.isEmpty {
            stopSilentFallbackScan()
        } else if missingHandle {
            // 仅在系统清缓存导致 retrievePeripherals 拿不到外设句柄时才补一次 3s 短扫兜底；
            // 已拿到句柄的设备完全由 CoreBluetooth 原生 pending connect 静默守候，
            // 绝不在切前台/靠近车机时主动全信道扫描，避免抢占 2.4 GHz 射频导致维麦通等蓝牙耳机音乐卡顿。
            scheduleSilentForegroundFallbackScan()
        } else {
            stopSilentFallbackScan()
        }
    }

    /// 停止全部靠近自动回连守候（关闭自动回连开关或清空缓存时调用）
    func stopAllProximityWatching() {
        stopSilentFallbackScan()
        for kind in Array(proximityWatches.keys) {
            cancelProximityWatch(kind: kind, cancelPeripheral: true)
        }
        publishWatchingKinds()
    }

    private func cancelProximityWatch(kind: DeviceKind, cancelPeripheral: Bool) {
        guard let watch = proximityWatches.removeValue(forKey: kind) else { return }
        if cancelPeripheral {
            let usedByActive = sessionByKind[kind]?.peripheral === watch.peripheral
            if !usedByActive, watch.peripheral.state != .disconnected {
                central?.cancelPeripheralConnection(watch.peripheral)
            }
        }
        publishWatchingKinds()
    }

    private func takeProximityWatch(for peripheral: CBPeripheral) -> ProximityWatch? {
        guard let pair = proximityWatches.first(where: { $0.value.peripheral === peripheral || $0.value.device.id == peripheral.identifier }) else {
            return nil
        }
        proximityWatches.removeValue(forKey: pair.key)
        publishWatchingKinds()
        return pair.value
    }

    private func publishWatchingKinds() {
        let next = Set(proximityWatches.keys)
        mutatePublished {
            if self.watchingKinds != next { self.watchingKinds = next }
        }
    }

    /// 靠近守候命中 didConnect：切入完整的服务发现与订阅握手（带 10s/15s 握手超时保护）
    private func promoteProximityWatch(_ watch: ProximityWatch) {
        let device = watch.device
        let kind = device.kind
        let peripheral = watch.peripheral
        guard Self.autoReconnectEnabled, !manuallyPausedKinds.contains(kind) else {
            central?.cancelPeripheralConnection(peripheral)
            return
        }
        if kind == .bms, DeviceKind.meterKinds.contains(where: { isConnected($0) }) {
            central?.cancelPeripheralConnection(peripheral)
            return
        }
        if DeviceKind.meterKinds.contains(kind), isConnected(.bms) {
            central?.cancelPeripheralConnection(peripheral)
            return
        }
        cbPeripherals[device.id] = peripheral
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.connectCore(device, enableReconnect: true)
                self.log("靠近自动回连\(kind.shortTitle)成功：\(device.displayName)")
            } catch {
                self.log("靠近自动回连\(kind.shortTitle)握手失败：\(error.localizedDescription)")
                // 若底层外设已被系统连上但握手失败，必须主动 cancel 掉僵尸连接并释放归属，
                // 否则 2 秒后 syncProximityAutoReconnect 看到 peripheral.state == .connected 会陷入死循环。
                if self.sessionByKind[kind]?.connectionState != .connected,
                   peripheral.state != .disconnected {
                    self.central?.cancelPeripheralConnection(peripheral)
                }
                #if POLARIS_FULL_RUNTIME
                if self.sessionByKind[kind]?.connectionState != .connected {
                    InstrumentPeripheralOwnership.shared.release(device.id, owner: InstrumentPeripheralOwnership.hostOwner)
                }
                #endif
                if device.bmsBrand == .huangjin {
                    self.huangjinWatchHalted.insert(device.id)
                    self.log("黄金锂电首读未确认，已暂停本次靠近守候（保留记忆）")
                } else if Self.autoReconnectEnabled, !self.manuallyPausedKinds.contains(kind) {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    guard !Task.isCancelled else { return }
                    self.syncProximityAutoReconnect(triggerForegroundFallbackScan: false)
                }
            }
        }
    }

    /// 必要时（句柄缺失或进入设备页）做一次 3 秒静默短扫兜底（120 秒节流，避免频繁扫描干扰蓝牙耳机音频）
    private func scheduleSilentForegroundFallbackScan() {
        guard UIApplication.shared.applicationState == .active else { return }
        guard !isScanning, !isSilentReconnectScan else { return }
        #if canImport(NinebotDashCore)
        guard !suniuScanning else { return }
        #endif
        guard Date().timeIntervalSince(lastSilentFallbackAt) >= 120 else { return }

        silentScanDelayWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.silentScanDelayWork = nil
            guard Self.autoReconnectEnabled,
                  self.central?.state == .poweredOn,
                  UIApplication.shared.applicationState == .active,
                  !self.isScanning, !self.isSilentReconnectScan else { return }
            #if canImport(NinebotDashCore)
            guard !self.suniuScanning else { return }
            #endif
            guard !self.unconnectedAutoReconnectTargets().isEmpty else { return }
            self.lastSilentFallbackAt = Date()
            self.isSilentReconnectScan = true
            self.central.scanForPeripherals(withServices: nil, options: nil)
            self.log("前台静默短扫兜底（3s）以匹配连接记忆设备")
            let stopWork = DispatchWorkItem { [weak self] in
                self?.stopSilentFallbackScan()
            }
            self.silentScanTimeoutWork = stopWork
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: stopWork)
        }
        silentScanDelayWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    private func stopSilentFallbackScan() {
        silentScanDelayWork?.cancel()
        silentScanDelayWork = nil
        silentScanTimeoutWork?.cancel()
        silentScanTimeoutWork = nil
        if isSilentReconnectScan {
            isSilentReconnectScan = false
            if !isScanning, central?.state == .poweredOn {
                central?.stopScan()
            }
        }
    }

    /// 当前尚未连接且允许自动回连的记忆设备（供静默短扫匹配使用）
    private func unconnectedAutoReconnectTargets() -> [DeviceKind: BLEDevice] {
        guard Self.autoReconnectEnabled else { return [:] }
        let saved = savedAutoReconnectDevices()
        let hasActiveMeter = DeviceKind.meterKinds.contains { isConnected($0) }
        let hasActiveBMS = isConnected(.bms)
        var out: [DeviceKind: BLEDevice] = [:]
        for (kind, device) in saved {
            if isConnected(kind) { continue }
            if let s = sessionByKind[kind], s.connectionState == .connecting || s.connectionState == .discovering { continue }
            if manuallyPausedKinds.contains(kind) { continue }
            if device.bmsBrand == .huangjin, huangjinWatchHalted.contains(device.id) { continue }
            if kind == .bms && hasActiveMeter { continue }
            if DeviceKind.meterKinds.contains(kind) && (hasActiveBMS || (saved[.bms] != nil && !manuallyPausedKinds.contains(.bms))) { continue }
            out[kind] = device
        }
        return out
    }

    // MARK: - 扫描

    func startScan(kinds: Set<DeviceKind>? = nil, timeout: TimeInterval = 15) {
        ensureCentral()
        guard central.state == .poweredOn else {
            let reason = DeviceBLEError.bluetoothOff.localizedDescription
            setLastError(reason)
            log("扫描失败：\(reason)")
            return
        }
        stopScan()
        stopSilentFallbackScan()
        discovery.reset()
        setLastError(nil)
        scanKinds = kinds ?? Set(DeviceKind.primaryKinds)
        isScanning = true
        beginDutyCycledScanPulse()
        let labels = scanKinds.map(\.shortTitle).sorted().joined(separator: "/")
        log("开始占空比扫描（仅 \(labels)，\(Int(timeout))s，降干扰保护蓝牙音频）")
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isScanning else { return }
            self.stopScan()
            self.log("扫描结束 · 发现 \(self.discovery.devices.count) 台")
        }
        scanTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
    }

    private func beginDutyCycledScanPulse() {
        scanDutyWork?.cancel()
        scanDutyWork = nil
        guard isScanning, central?.state == .poweredOn else { return }
        scanDutyActive = true
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        let pause = DispatchWorkItem { [weak self] in
            guard let self, self.isScanning else { return }
            self.scanDutyActive = false
            if self.central?.state == .poweredOn { self.central?.stopScan() }
            let resume = DispatchWorkItem { [weak self] in
                guard let self, self.isScanning else { return }
                self.beginDutyCycledScanPulse()
            }
            self.scanDutyWork = resume
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: resume)
        }
        scanDutyWork = pause
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: pause)
    }

    func stopScan() {
        #if canImport(NinebotDashCore)
        stopSuniuScan()
        #endif
        stopSilentFallbackScan()
        scanDutyWork?.cancel()
        scanDutyWork = nil
        scanDutyActive = false
        if central?.state == .poweredOn { central?.stopScan() }
        isScanning = false
        scanTimeout?.cancel()
        scanTimeout = nil
    }

    func setKind(_ kind: DeviceKind, for id: UUID) {
        discovery.setKind(kind, for: id)
    }

    // MARK: - 连接

    /// @MainActor：非隔离 async 函数不会继承调用方的 actor，会跑在协作线程池上，
    /// 函数体里的 @Published 写就成了「后台线程发布」（见 setLastError 注释的死锁链）。
    @MainActor
    func connect(_ device: BLEDevice) async throws {
        try await connectCore(device, enableReconnect: true)
    }

    @MainActor
    private func connectCore(_ device: BLEDevice, enableReconnect: Bool) async throws {
        ensureCentral()
        guard central.state == .poweredOn else { throw DeviceBLEError.bluetoothOff }
        #if canImport(NinebotDashCore)
        guard suniuPeripheral?.identifier != device.id else { throw DeviceBLEError.cancelled }
        #endif

        // 手动发起连接或守候提升时：解除该类型的手动暂停与黄金锂电熔断标记
        mutatePublished { self.manuallyPausedKinds.remove(device.kind) }
        if device.kind == .waterCooler {
            let adv = advertisementSummaries[device.id]
            let observer = waterCoolerObserver ?? WaterCoolerStore.shared
            waterCoolerObserver = observer
            observer.recordConnectionStart(device: device, advSummary: adv)
        }
        huangjinWatchHalted.remove(device.id)
        if let watch = proximityWatches[device.kind] {
            cancelProximityWatch(kind: device.kind, cancelPeripheral: watch.device.id != device.id)
        }
        // 保护板与计量模块互斥：先撤掉另一方的靠近守候，防止回连打架
        if device.kind == .bms {
            for meter in DeviceKind.meterKinds { cancelProximityWatch(kind: meter, cancelPeripheral: true) }
        } else if DeviceKind.meterKinds.contains(device.kind) {
            cancelProximityWatch(kind: .bms, cancelPeripheral: true)
        }

        // 同类已连同一台 → 直接返回
        if let existing = sessionByKind[device.kind],
           existing.device.id == device.id,
           existing.connectionState == .connected {
            return
        }
        if device.bmsBrand == .huangjin {
            if let existing = sessionByKind[device.kind], existing.device.id == device.id,
               existing.connectContinuation != nil {
                throw DeviceBLEError.connectionInProgress
            }
            if let peripheral = cbPeripherals[device.id] ?? central.retrievePeripherals(withIdentifiers: [device.id]).first,
               peripheral.state == .disconnecting || peripheral.state == .connecting {
                throw DeviceBLEError.connectionInProgress
            }
        }
        #if POLARIS_FULL_RUNTIME
        guard InstrumentPeripheralOwnership.shared.acquire(device.id, owner: InstrumentPeripheralOwnership.hostOwner,
            battery: device.kind == .bms || DeviceKind.meterKinds.contains(device.kind)) else {
            if (device.kind == .bms || DeviceKind.meterKinds.contains(device.kind)),
               InstrumentPeripheralOwnership.shared.hasForeignBattery(owner: InstrumentPeripheralOwnership.hostOwner) {
                throw DeviceBLEError.batterySourceConflict
            }
            throw DeviceBLEError.cancelled
        }
        #endif
        // 同类已连另一台 → 先断旧的（不同类互不影响）
        if let existing = sessionByKind[device.kind], existing.device.id != device.id {
            disconnectSession(existing, keepArchive: false, announce: true)
        }
        // 保护板与计量模块互斥（2026-12-04 用户指令）：两套电量计同时在线会各自报
        // 一份容量/SOC，面板与叠画的数据源歧义。连任一方先断另一方。
        if device.kind == .bms {
            for meter in DeviceKind.meterKinds {
                if let existing = sessionByKind[meter] {
                    log("计量模块与 BMS 互斥：断开 \(existing.device.displayName)")
                    disconnectSession(existing, keepArchive: true, announce: true)
                }
            }
        } else if DeviceKind.meterKinds.contains(device.kind) {
            if let existing = sessionByKind[.bms] {
                log("计量模块与 BMS 互斥：断开 \(existing.device.displayName)")
                disconnectSession(existing, keepArchive: true, announce: true)
            }
        }

        let cb = cbPeripherals[device.id]
            ?? central.retrievePeripherals(withIdentifiers: [device.id]).first
        guard let cb else {
            #if POLARIS_FULL_RUNTIME
            InstrumentPeripheralOwnership.shared.release(device.id, owner: InstrumentPeripheralOwnership.hostOwner)
            #endif
            throw DeviceBLEError.notConnected
        }

        cb.delegate = self
        cbPeripherals[device.id] = cb
        let session = Session(device: device, peripheral: cb)
        session.autoReconnect = enableReconnect
        session.connectionState = .connecting
        sessionsByID[device.id] = session
        sessionByKind[device.kind] = session
        setLastError(nil)
        publishState()
        log("连接 \(device.kind.shortTitle)：\(device.displayName)")

        let timer = DispatchWorkItem { [weak self, weak session] in
            guard let self, let session,
                  session.connectionState == .connecting || session.connectionState == .discovering else { return }
            if session.device.bmsBrand == .huangjin {
                self.failHuangjinHandshake(session, DeviceBLEError.timeout)
                return
            }
            self.failConnect(session, DeviceBLEError.timeout)
            // 连接超时属于主动放弃本次尝试：先关重连标记再 cancel，
            // 否则 didDisconnect 会把它送进 scheduleReconnect 的
            // 2 次 × 1 秒重连循环（启动回连失败时表现为后台反复连蓝牙）
            session.autoReconnect = false
            let wasConnected = session.peripheral.state == .connected
            if session.peripheral.state != .disconnected {
                self.central.cancelPeripheralConnection(session.peripheral)
            }
            // CoreBluetooth 对处于 .connecting 的外设调用 cancelPeripheralConnection 不会触发
            // didDisconnectPeripheral / didFailToConnect，必须在此显式释放归属，否则后续自动回连永久卡死。
            #if POLARIS_FULL_RUNTIME
            if !wasConnected {
                InstrumentPeripheralOwnership.shared.release(session.device.id, owner: InstrumentPeripheralOwnership.hostOwner)
            }
            #endif
        }
        session.connectTimeout = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + (device.bmsBrand == .huangjin ? 15 : 10), execute: timer)

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                session.connectContinuation = continuation
                if cb.state == .connected {
                    self.centralManager(central, didConnect: cb)
                } else {
                    central.connect(cb, options: nil)
                }
            }
        } catch {
            session.connectionState = .disconnected
            if session.peripheral.state != .disconnected {
                central.cancelPeripheralConnection(session.peripheral)
            }
            #if POLARIS_FULL_RUNTIME
            InstrumentPeripheralOwnership.shared.release(device.id, owner: InstrumentPeripheralOwnership.hostOwner)
            #endif
            publishState()
            throw error
        }
        session.connectTimeout?.cancel()
        session.connectTimeout = nil
    }

    @MainActor
    func reconnect(_ kind: DeviceKind) async throws {
        guard let device = connectedDevices[kind] ?? sessionByKind[kind]?.device else {
            throw DeviceBLEError.notConnected
        }
        try await connectCore(device, enableReconnect: true)
    }

    /// 兼容：断「任意一台」→ 断全部（旧详情页按钮）；优先用 disconnect(kind:)
    func disconnect() {
        #if canImport(NinebotDashCore)
        stopSuniu()
        #endif
        let kinds = Array(sessionByKind.keys)
        for kind in kinds { disconnect(kind) }
    }

    func disconnect(_ kind: DeviceKind) {
        mutatePublished { self.manuallyPausedKinds.insert(kind) }
        cancelProximityWatch(kind: kind, cancelPeripheral: true)
        guard let session = sessionByKind[kind] else {
            log("已暂停\(kind.shortTitle)靠近自动回连（保留记忆）")
            return
        }
        disconnectSession(session, keepArchive: true, announce: true)
        log("已断开\(kind.shortTitle)（保留记忆，已暂停本次自动回连）")
    }

    func disconnectAndClearAll() {
        #if canImport(NinebotDashCore)
        stopSuniuScan()
        stopSuniu()
        suniuCandidates = []
        #endif
        stopAllProximityWatching()
        let sessions = Array(sessionByKind.values)
        for session in sessions {
            disconnectSession(session, keepArchive: false, announce: false)
        }
        clearConnectionArchive()
        cbPeripherals.removeAll()
        discovery.reset()
        logs = []
        setLastError(nil)
        huangjinWatchHalted.removeAll()
        mutatePublished { self.manuallyPausedKinds.removeAll() }
        publishState()
        log("已清除全部蓝牙缓存并断开")
    }

    private func disconnectSession(_ session: Session, keepArchive: Bool, announce: Bool) {
        session.autoReconnect = false
        session.reconnectTask?.cancel()
        session.reconnectTask = nil
        cancelPendingConnect(session)
        if session.device.bmsBrand == .huangjin { clearHuangjinHandshake(session) }
        failPendingWrites(session)
        let kind = session.device.kind
        let wasConnected = session.peripheral.state == .connected
        if session.peripheral.state != .disconnected {
            central?.cancelPeripheralConnection(session.peripheral)
        }
        #if POLARIS_FULL_RUNTIME
        // CoreBluetooth 仅对已 .connected 的外设调用 cancelPeripheralConnection 才会触发 didDisconnectPeripheral；
        // 对 .disconnected / .connecting / .disconnecting 必须立即释放归属，避免后续自动回连被永久拦死。
        if !wasConnected {
            InstrumentPeripheralOwnership.shared.release(session.device.id, owner: InstrumentPeripheralOwnership.hostOwner)
        }
        #endif
        sessionsByID.removeValue(forKey: session.device.id)
        if sessionByKind[kind] === session {
            sessionByKind.removeValue(forKey: kind)
        }
        session.characteristics = [:]
        session.activeNotify = nil
        session.connectionState = .idle
        if !keepArchive { clearConnectionArchive(kind: kind) }
        publishState()
        if announce == false { /* silent */ }
    }

    private func failConnect(_ session: Session, _ error: Error) {
        session.connectTimeout?.cancel()
        session.connectTimeout = nil
        session.notifyTarget = nil
        failAllCharWaiters(deviceID: session.device.id, error: error)
        let continuation = session.connectContinuation
        session.connectContinuation = nil
        setLastError(error.localizedDescription)
        continuation?.resume(throwing: error)
    }

    private func cancelPendingConnect(_ session: Session) {
        session.connectTimeout?.cancel()
        session.connectTimeout = nil
        session.notifyTarget = nil
        failAllCharWaiters(deviceID: session.device.id, error: DeviceBLEError.cancelled)
        let continuation = session.connectContinuation
        session.connectContinuation = nil
        continuation?.resume(throwing: DeviceBLEError.cancelled)
    }

    private func finishDiscovery(_ session: Session) {
        let kind = session.device.kind
        // 水冷：全服务/全特征发现、读取全部可读特征初值，并订阅所有通知通道，原始报文全部落日志
        if kind == .waterCooler {
            finishWaterCoolerDiscovery(session)
            return
        }
        let preferredNotify: String
        let preferredService: String?
        switch kind {
        case .bms:
            preferredService = nil
            if let brand = session.device.bmsBrand {
                // 各品牌固定通道优先；蚂蚁仍走用户可选通道
                preferredNotify = brand == .ant ? bmsChannel.notifyID : brand.notifyID
            } else {
                preferredNotify = bmsChannel.notifyID
            }
        case .shilanLight:
            preferredService = nil
            preferredNotify = "FFF1"
        case .charger:
            let brand = resolvedChargerBrand(session)
            preferredService = brand.serviceID
            preferredNotify = brand.notifyID
        case .dianjingMeter:
            preferredService = nil
            preferredNotify = "FF02"
        case .lamp:
            preferredService = nil
            switch lampTransport(session) {
            case .gattFFF0: preferredNotify = "FFF1"
            case .compact: preferredNotify = "FFE1"
            case .gatt2760: preferredNotify = "00002760-08C2-11E1-9073-0E8AC72E0002"
            default: preferredNotify = "FFE2"
            }
        case .chargerBenfu:
            // 本富充电器（ESP32）：FF01 服务 / FF11 实时通知与读
            preferredService = "FF01"
            preferredNotify = "FF11"
        case .meterZX:
            // zx 计量模块：动态发现，常见 FFE1 通知 / FFE2 写入，找不到走通用兜底
            preferredService = nil
            preferredNotify = "FFE1"
        case .meterBlueBabe:
            // 蓝宝计量模块：FFE0 服务 / FFE1 通知 / FFE2 写入
            preferredService = nil
            preferredNotify = "FFE1"
        case .meterLuXing:
            // 陆行计量模块（EM2APP / EM02）：标准 Modbus FC03，FFE0 / FFE1 通知
            preferredService = nil
            preferredNotify = "FFE1"
        case .meterSuniu:
            // 速牛计量模块（SUNIU-Q）：FFE0 服务 / FFE1 通知 / FFE2 写入
            preferredService = nil
            preferredNotify = "FFE1"
        case .meterDL:
            // 达锂计量：FFE0 服务，通知特征按属性找，写入走带 write 的特征
            preferredService = nil
            preferredNotify = "FFE1"
        case .dashcam, .waterCooler:
            preferredService = nil
            preferredNotify = "FFE1"
        }
        // 优先 UUID 必须真能通知。达锂的 FFE1 经常只可写，硬订阅会得到
        // “The request is not supported.”
        let canNotify: (CBCharacteristic) -> Bool = {
            $0.properties.contains(.notify) || $0.properties.contains(.indicate)
        }
        let preferredChar = findCharacteristic(session, serviceID: preferredService, charID: preferredNotify, predicate: canNotify)
        let isHuangjin = kind == .bms && session.device.bmsBrand == .huangjin
        let candidate = isHuangjin ? huangjinCharacteristic(session, id: "FF01") :
            (preferredChar ?? session.characteristics.values.first(where: canNotify))
        guard let notify = candidate, canNotify(notify),
              !isHuangjin || activeWriteCharacteristic(session) != nil else {
            if isHuangjin { failHuangjinHandshake(session, DeviceBLEError.characteristicMissing) }
            else {
                failConnect(session, DeviceBLEError.characteristicMissing)
                if session.peripheral.state != .disconnected {
                    central?.cancelPeripheralConnection(session.peripheral)
                }
            }
            log("特征不匹配：需要可通知的特征（优先 \(preferredNotify)）")
            return
        }
        session.activeNotify = notify
        if isHuangjin {
            beginHuangjinSubscription(session)
            return
        }
        // 连接记忆提前落档：只要服务发现完成（连接已成立）就记下设备名，
        // 不再等订阅成功（订阅回调里那次保留为兜底）。
        // 订阅超时/失败时之前完全不落档，是「连过一次却不记忆名称」的根因。
        publishState()
        saveConnectionArchive()
        session.notifyTimeout?.cancel()
        let timer = DispatchWorkItem { [weak self, weak session] in
            guard let self, let session else { return }
            let cont = session.notifyContinuation
            session.notifyContinuation = nil
            session.notifyTimeout = nil
            if session.connectContinuation != nil {
                self.failConnect(session, DeviceBLEError.timeout)
                if session.peripheral.state != .disconnected {
                    self.central?.cancelPeripheralConnection(session.peripheral)
                }
            }
            cont?.resume(throwing: DeviceBLEError.timeout)
        }
        session.notifyTimeout = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: timer)

        session.peripheral.setNotifyValue(true, for: notify)
        log("\(kind.shortTitle) 订阅通知 \(Self.shortUUIDKey(notify.uuid))")

        let write = activeWriteCharacteristic(session)
        if let write {
            let mode = write.properties.contains(.writeWithoutResponse) ? "无应答" : "带应答"
            log("\(kind.shortTitle) 写入特征 \(Self.shortUUIDKey(write.uuid))（\(mode)）")
        } else {
            log("\(kind.shortTitle) 写入特征 未找到")
        }
        let summary = session.characteristics.values
            .sorted { Self.shortUUIDKey($0.uuid) < Self.shortUUIDKey($1.uuid) }
            .map { "\(Self.shortUUIDKey($0.uuid))[\(propTags($0))]" }
            .joined(separator: " ")
        log("\(kind.shortTitle) 服务特征：\(summary)")
    }

    static func uqLampLink(in service: CBService?) -> (write: CBCharacteristic, notify: CBCharacteristic)? {
        guard let service, shortUUIDKey(service.uuid) == "FFE0",
              let chars = service.characteristics,
              let write = chars.first(where: {
                  shortUUIDKey($0.uuid) == "FFE1" && $0.properties.contains(.writeWithoutResponse)
              }),
              let notify = chars.first(where: {
                  shortUUIDKey($0.uuid) == "FFE2" && ($0.properties.contains(.notify) || $0.properties.contains(.indicate))
              }) else { return nil }
        return (write, notify)
    }

    @MainActor
    func lampLinkSummary() -> String? {
        guard let session = sessionByKind[.lamp], session.connectionState == .connected,
              let notify = session.activeNotify, let write = activeWriteCharacteristic(session) else { return nil }
        let service = notify.service.map { Self.shortUUIDKey($0.uuid) } ?? "未知服务"
        let usesNoResponse = write.properties.contains(.writeWithoutResponse)
            && (lampTransport(session) == .uq || lampTransport(session) == .compact)
        let writeMode = usesNoResponse ? "无应答写" : "带应答写"
        let notifyState = notify.isNotifying ? "已订阅" : "未订阅"
        return "\(service) / \(Self.shortUUIDKey(write.uuid)) \(writeMode) / \(Self.shortUUIDKey(notify.uuid)) \(notifyState)"
    }

    private func lampTransport(_ session: Session) -> LampTransport? {
        if let transport = session.device.lampTransport { return transport }
        return LampTransport.detect(name: session.device.name)
    }

    private func resolvedChargerBrand(_ session: Session) -> ChargerBrand {
        if let brand = session.device.chargerBrand { return brand }
        let serviceIDs = (session.peripheral.services ?? []).map { Self.shortUUIDKey($0.uuid) }
        if let detected = ChargerBrand.detect(name: session.device.name, serviceUUIDs: serviceIDs) {
            session.device.chargerBrand = detected
            return detected
        }
        if let raw = UserDefaults.standard.string(forKey: "device.charger.selectedBrand"),
           let saved = ChargerBrand(rawValue: raw) {
            session.device.chargerBrand = saved
            return saved
        }
        return .ant
    }

    /// 优先在指定 Service UUID 下匹配特征，未指定或未命中时回退到全特征表
    private func findCharacteristic(
        _ session: Session,
        serviceID: String?,
        charID: String,
        predicate: (CBCharacteristic) -> Bool
    ) -> CBCharacteristic? {
        if let serviceID,
           let svc = session.peripheral.services?.first(where: { Self.shortUUIDKey($0.uuid) == serviceID }),
           let match = svc.characteristics?.first(where: { Self.shortUUIDKey($0.uuid) == charID && predicate($0) }) {
            return match
        }
        if let fallback = session.characteristics[charID], predicate(fallback) {
            return fallback
        }
        return nil
    }

    /// 水冷全特征发现：记录完整 GATT 表、订阅全部可通知特征，并只读一次全部可读特征
    private func finishWaterCoolerDiscovery(_ session: Session) {
        let services = session.peripheral.services ?? []
        var serviceIDs: [String] = []
        var charInfos: [WaterCoolerStore.CharacteristicInfo] = []
        var notifyTargets: [CBCharacteristic] = []
        var readTargets: [CBCharacteristic] = []

        for svc in services {
            let svcKey = Self.shortUUIDKey(svc.uuid)
            serviceIDs.append(svcKey)
            for ch in svc.characteristics ?? [] {
                let chKey = Self.shortUUIDKey(ch.uuid)
                let props = propTags(ch)
                charInfos.append(WaterCoolerStore.CharacteristicInfo(
                    id: "\(svcKey)|\(chKey)",
                    serviceUUID: svcKey,
                    characteristicUUID: chKey,
                    properties: props,
                    isNotifying: ch.isNotifying,
                    lastHex: "",
                    lastCount: 0,
                    updatedAt: nil
                ))
                if ch.properties.contains(.notify) || ch.properties.contains(.indicate) {
                    notifyTargets.append(ch)
                }
                if ch.properties.contains(.read) {
                    readTargets.append(ch)
                }
            }
        }

        // 优先把 FFE0/FFE1（潘驴水冷串口主通道）设为 activeNotify，避开 FF12/FF14 FOTA 通知通道
        let preferredNotify = notifyTargets.first {
            let svc = $0.service.map { Self.shortUUIDKey($0.uuid) } ?? ""
            return svc == "FFE0" && Self.shortUUIDKey($0.uuid) == "FFE1"
        } ?? notifyTargets.first
        session.activeNotify = preferredNotify
        session.notifyTimeout?.cancel()
        session.notifyTimeout = nil
        session.connectionState = .connected
        let cont = session.connectContinuation
        session.connectContinuation = nil
        publishState()
        saveConnectionArchive()
        cont?.resume()

        let observer = waterCoolerObserver ?? WaterCoolerStore.shared
        waterCoolerObserver = observer
        Task { @MainActor in
            observer.recordGATTTable(services: serviceIDs, characteristics: charInfos)
        }

        for ch in notifyTargets {
            session.peripheral.setNotifyValue(true, for: ch)
        }
        for ch in readTargets {
            session.peripheral.readValue(for: ch)
        }
        log("水冷连接就绪：\(serviceIDs.count) 服务 / \(charInfos.count) 特征（订阅 \(notifyTargets.count) · 初读 \(readTargets.count)）")
    }

    private static let huangjinAuxService = CBUUID(string: PolarisHuangjinDiscovery.auxiliaryService)
    private static let huangjinAuxNotify = CBUUID(string: PolarisHuangjinDiscovery.auxiliaryNotify)

    /// Port the successful Polaris-OLD FF04 handshake, not an unverified FF00 fallback.
    private func huangjinCharacteristic(_ session: Session, id: String) -> CBCharacteristic? {
        for serviceID in ["FF04"] {
            if let service = session.peripheral.services?.first(where: { Self.shortUUIDKey($0.uuid) == serviceID }),
               let notify = service.characteristics?.first(where: { Self.shortUUIDKey($0.uuid) == "FF01" && ($0.properties.contains(.notify) || $0.properties.contains(.indicate)) }),
               let write = service.characteristics?.first(where: { Self.shortUUIDKey($0.uuid) == "FF02" && $0.properties.contains(.writeWithoutResponse) }) {
                return id == "FF01" ? notify : write
            }
        }
        return nil
    }

    private func clearHuangjinHandshake(_ session: Session) {
        session.huangjinProbe = nil
        session.huangjinAuxStage = 0
        session.huangjinAux = nil
        session.huangjinDiscoveryQueue.removeAll()
        session.notifyTimeout?.cancel()
        session.notifyTimeout = nil
    }

    private func failHuangjinHandshake(_ session: Session, _ error: Error) {
        session.autoReconnect = false
        clearHuangjinHandshake(session)
        failConnect(session, error)
        if session.peripheral.state != .disconnected {
            central?.cancelPeripheralConnection(session.peripheral)
        }
    }

    private func discoverNextHuangjinService(_ session: Session) {
        guard !session.huangjinDiscoveryQueue.isEmpty else { return }
        let service = session.huangjinDiscoveryQueue.removeFirst()
        let ids = service.uuid == Self.huangjinAuxService
            ? [Self.huangjinAuxNotify] : [CBUUID(string: "FF01"), CBUUID(string: "FF02")]
        session.peripheral.discoverCharacteristics(ids, for: service)
    }

    private func beginHuangjinSubscription(_ session: Session) {
        guard let reader = session.activeNotify else { return }
        // One bounded handshake deadline covers the auxiliary sequence and first read.
        session.notifyTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self, weak session] in
            guard let self, let session, session.connectContinuation != nil else { return }
            self.failHuangjinHandshake(session, DeviceBLEError.timeout)
        }
        session.notifyTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: timeout)
        if let aux = session.huangjinAux {
            session.huangjinAuxStage = 1
            log("黄金锂电辅助通知：开启")
            session.peripheral.setNotifyValue(true, for: aux)
        } else {
            session.peripheral.setNotifyValue(true, for: reader)
        }
    }

    private func handleHuangjinSubscription(_ session: Session, characteristic: CBCharacteristic, error: Error?) {
        guard session.connectContinuation != nil, session.connectionState == .discovering else { return }
        if let aux = session.huangjinAux, characteristic === aux, session.huangjinAuxStage > 0 {
            let stage = session.huangjinAuxStage
            if error == nil, stage == 1, characteristic.isNotifying {
                session.huangjinAuxStage = 2
                session.peripheral.setNotifyValue(false, for: aux)
                return
            }
            if error == nil, stage == 2, !characteristic.isNotifying {
                session.huangjinAuxStage = 3
                session.peripheral.setNotifyValue(true, for: aux)
                return
            }
            session.huangjinAuxStage = 0
            if let reader = session.activeNotify { session.peripheral.setNotifyValue(true, for: reader) }
            return
        }
        guard characteristic === session.activeNotify, session.huangjinProbe == nil else { return }
        let compatible = PolarisHuangjinDiscovery.isCompatibleNotifyError(error)
        guard (error == nil && characteristic.isNotifying) || compatible,
              let writer = activeWriteCharacteristic(session),
              session.peripheral.canSendWriteWithoutResponse else {
            failHuangjinHandshake(session, error ?? DeviceBLEError.characteristicMissing)
            return
        }
        let probe = HuangjinProtocol()
        guard let request = probe.nextRequest(now: ProcessInfo.processInfo.systemUptime),
              request == HuangjinProtocol.basicRequest,
              HuangjinProtocol.permits(request) else {
            failHuangjinHandshake(session, DeviceBLEError.invalidFrame("黄金锂电首读请求异常"))
            return
        }
        session.huangjinProbe = probe
        log(compatible ? "黄金锂电 FF01 ATT 0x0A：验证实际 DD03 响应" : "黄金锂电 FF01 已订阅：验证 DD03 响应")
        // No second poller: exactly one validated read before publishing connected.
        session.peripheral.writeValue(request, for: writer, type: .withoutResponse)
        let timeout = DispatchWorkItem { [weak self, weak session] in
            guard let self, let session, session.huangjinProbe != nil,
                  session.connectContinuation != nil else { return }
            self.failHuangjinHandshake(session, DeviceBLEError.timeout)
        }
        session.notifyTimeout?.cancel()
        session.notifyTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: timeout)
    }

    private func activeWriteCharacteristic(_ session: Session) -> CBCharacteristic? {
        if session.device.kind == .bms, session.device.bmsBrand == .huangjin {
            return huangjinCharacteristic(session, id: "FF02")
        }
        let preferred: String
        switch session.device.kind {
        case .bms:
            if let brand = session.device.bmsBrand, brand != .ant {
                preferred = brand.writeID
            } else {
                preferred = bmsChannel.writeID
            }
        case .shilanLight: preferred = "FFF2"
        case .charger:
            let brand = resolvedChargerBrand(session)
            guard let writeID = brand.writeID else { return nil }
            let isWritable: (CBCharacteristic) -> Bool = {
                $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse)
            }
            if let exact = findCharacteristic(session, serviceID: brand.serviceID, charID: writeID, predicate: isWritable) {
                return exact
            }
            preferred = writeID
        case .dianjingMeter: preferred = "FF01"
        case .lamp:
            switch lampTransport(session) {
            case .gattFFF0: preferred = "FFF2"
            case .gatt2760: preferred = "00002760-08C2-11E1-9073-0E8AC72E0001"
            default: preferred = "FFE1"
            }
        case .chargerBenfu:
            preferred = "FF22"
        case .meterZX:
            preferred = "FFE2"
        case .meterBlueBabe:
            preferred = "FFE2"
        case .meterLuXing:
            preferred = "FFE2"
        case .meterSuniu:
            preferred = "FFE2"
        case .meterDL:
            // 达锂的写特征不固定，取服务里第一个可写特征
            if let notify = session.activeNotify, let chars = notify.service?.characteristics {
                let writable = chars.filter {
                    $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse)
                }
                if let first = writable.first { return first }
            }
            preferred = "FFE1"
        case .dashcam:
            preferred = "FFE1"
        case .waterCooler:
            // 潘驴水冷控制与查询走 FFE0 / FFE1（绝不误写 FF12 / FF15 FOTA 特征）
            let isWritable: (CBCharacteristic) -> Bool = {
                $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse)
            }
            if let exact = findCharacteristic(session, serviceID: "FFE0", charID: "FFE1", predicate: isWritable) {
                return exact
            }
            if let fallback = findCharacteristic(session, serviceID: "FFE0", charID: "FFE2", predicate: isWritable) {
                return fallback
            }
            return nil
        }
        if let exact = session.characteristics[preferred] { return exact }
        if let notify = session.activeNotify, let chars = notify.service?.characteristics {
            let writable = chars.filter {
                $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse)
            }
            if let sameService = writable.first(where: { Self.shortUUIDKey($0.uuid) == preferred }) { return sameService }
            if let ffe2 = writable.first(where: { Self.shortUUIDKey($0.uuid) == "FFE2" }) { return ffe2 }
            if let first = writable.first { return first }
        }
        return session.characteristics.values.first {
            $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse)
        }
    }

    static func shortUUIDKey(_ uuid: CBUUID) -> String {
        let raw = uuid.uuidString.uppercased()
        guard raw.count == 36 else { return raw }
        let parts = raw.split(separator: "-")
        if parts.count == 5,
           parts[1] == "0000", parts[2] == "1000", parts[3] == "8000",
           parts[4] == "00805F9B34FB", parts[0].hasPrefix("0000") {
            return String(parts[0].suffix(4))
        }
        return raw
    }

    private func propTags(_ c: CBCharacteristic) -> String {
        var tags = ""
        if c.properties.contains(.read) { tags += "读" }
        if c.properties.contains(.write) { tags += tags.isEmpty ? "写" : " 写" }
        if c.properties.contains(.writeWithoutResponse) { tags += " 写无应答" }
        if c.properties.contains(.notify) { tags += " 通知" }
        if c.properties.contains(.indicate) { tags += " 指示" }
        return tags.isEmpty ? "-" : tags
    }

    // MARK: - BMS 通道

    @MainActor
    func selectBMSChannel(_ channel: BMSChannel) async throws {
        guard let session = sessionByKind[.bms], session.peripheral.state == .connected else {
            throw DeviceBLEError.notConnected
        }
        guard session.device.bmsBrand != .huangjin else { throw DeviceBLEError.characteristicMissing }
        // 必须先校验目标通道存在且可通知，再去退订旧通道；
        // 否则尝试不存在的备通道（FFF4/FFF6）时会先把 FFE1 退订掉，导致保护板永久断流。
        guard let notify = session.characteristics[channel.notifyID],
              notify.properties.contains(.notify) || notify.properties.contains(.indicate) else {
            throw DeviceBLEError.characteristicMissing
        }
        if let old = session.activeNotify, Self.shortUUIDKey(old.uuid) != channel.notifyID {
            session.peripheral.setNotifyValue(false, for: old)
        }
        bmsChannel = channel
        session.activeNotify = notify
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            session.notifyContinuation = continuation
            let timer = DispatchWorkItem { [weak session] in
                guard let session else { return }
                let cont = session.notifyContinuation
                session.notifyContinuation = nil
                cont?.resume(throwing: DeviceBLEError.timeout)
            }
            session.notifyTimeout = timer
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: timer)
            session.peripheral.setNotifyValue(true, for: notify)
        }
        log("切换到 \(channel.title)")
    }

    /// 保护板软恢复：不拆蓝牙连接，重新打开当前特征的 CCCD 通知订阅（应对保护板 MCU 复位/通知静默失效）。
    @MainActor
    func resubscribeBMSNotify() {
        guard let session = sessionByKind[.bms],
              session.connectionState == .connected,
              session.peripheral.state == .connected,
              let notify = session.activeNotify else { return }
        log("保护板静默自愈：重新订阅通知 \(Self.shortUUIDKey(notify.uuid))")
        session.peripheral.setNotifyValue(true, for: notify)
    }

    /// 保护板硬恢复：保留连接记忆且不置手动暂停，优雅断开当前僵死链路并在 1.2 秒后自动重建连接；
    /// 若保护板此时已离车/休眠，自动转入 CoreBluetooth 原生靠近守候。
    @MainActor
    func recoverBMSConnection() async {
        guard let device = sessionByKind[.bms]?.device ?? connectedDevices[.bms] ?? savedAutoReconnectDevices()[.bms] else {
            return
        }
        guard !manuallyPausedKinds.contains(.bms) else { return }
        log("保护板读取中断自愈：断开僵死连接并自动重连 \(device.displayName)")
        if let existing = sessionByKind[.bms] {
            disconnectSession(existing, keepArchive: true, announce: false)
        }
        huangjinWatchHalted.remove(device.id)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        guard !Task.isCancelled, !manuallyPausedKinds.contains(.bms) else { return }
        guard connectionState(for: .bms) != .connected else { return }
        do {
            try await connectCore(device, enableReconnect: true)
            log("保护板自愈重连成功：\(device.displayName)")
        } catch {
            log("保护板自愈重连未命中（\(error.localizedDescription)），已转入靠近守候")
            syncProximityAutoReconnect(triggerForegroundFallbackScan: false)
        }
    }

    // MARK: - 写入

    func write(_ data: Data, kind: DeviceKind, characteristicID: String, useResponse: Bool = false) async throws {
        guard let session = sessionByKind[kind], session.peripheral.state == .connected else {
            throw DeviceBLEError.notConnected
        }
        guard let characteristic = characteristic(session, id: characteristicID) else {
            throw DeviceBLEError.characteristicMissing
        }
        let type: CBCharacteristicWriteType = (useResponse || !characteristic.properties.contains(.writeWithoutResponse)) ? .withResponse : .withoutResponse
        log("\(kind.shortTitle)[\(Self.shortUUIDKey(characteristic.uuid))] 发送 \(data.count) 字节：\(data.map { String(format: "%02X", $0) }.joined())")
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let item = PendingWrite(data: data, characteristic: characteristic,
                                    type: type, maxChunkBytes: nil,
                                    continuation: continuation)
            let enqueue = { [weak self] in
                guard let self else { return }
                session.writeQueue.append(item)
                self.drainWriteQueue(session)
            }
            if Thread.isMainThread { enqueue() } else { DispatchQueue.main.async(execute: enqueue) }
        }
    }

    private func characteristic(_ session: Session, id: String) -> CBCharacteristic? {
        let key = id.uppercased()
        return session.characteristics[key]
            ?? session.characteristics.values.first { Self.shortUUIDKey($0.uuid) == key }
    }

    @MainActor
    func readValue(kind: DeviceKind, characteristicID: String, timeout: TimeInterval = 5) async throws -> Data {
        guard let session = sessionByKind[kind], session.peripheral.state == .connected else {
            throw DeviceBLEError.notConnected
        }
        guard let char = characteristic(session, id: characteristicID) else {
            throw DeviceBLEError.characteristicMissing
        }
        let deviceID = session.device.id
        let charKey = Self.shortUUIDKey(char.uuid)
        let peripheral = session.peripheral
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            let waiter = CharValueWaiter(continuation: cont)
            var perChar = charValueWaiters[deviceID] ?? [:]
            perChar[charKey, default: []].append(waiter)
            charValueWaiters[deviceID] = perChar
            let timer = DispatchWorkItem { [weak self] in
                self?.failCharWaiter(deviceID: deviceID, charKey: charKey, waiter: waiter, error: DeviceBLEError.timeout)
            }
            waiter.timer = timer
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: timer)
            if char.properties.contains(.read) {
                peripheral.readValue(for: char)
            } else if char.properties.contains(.notify) || char.properties.contains(.indicate) {
                if !char.isNotifying { peripheral.setNotifyValue(true, for: char) }
            } else {
                failCharWaiter(deviceID: deviceID, charKey: charKey, waiter: waiter, error: DeviceBLEError.characteristicMissing)
            }
        }
    }

    @MainActor
    func subscribeNotify(kind: DeviceKind, characteristicID: String, enabled: Bool = true) async throws {
        guard let session = sessionByKind[kind], session.peripheral.state == .connected else {
            throw DeviceBLEError.notConnected
        }
        guard let char = characteristic(session, id: characteristicID) else {
            throw DeviceBLEError.characteristicMissing
        }
        guard char.properties.contains(.notify) || char.properties.contains(.indicate) else {
            throw DeviceBLEError.characteristicMissing
        }
        if char.isNotifying == enabled { return }
        session.notifyTarget = char
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            session.notifyContinuation = continuation
            let timer = DispatchWorkItem { [weak session] in
                guard let session else { return }
                let cont = session.notifyContinuation
                session.notifyContinuation = nil
                session.notifyTarget = nil
                cont?.resume(throwing: DeviceBLEError.timeout)
            }
            session.notifyTimeout = timer
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: timer)
            session.peripheral.setNotifyValue(enabled, for: char)
        }
    }

    func write(_ data: Data, kind: DeviceKind, useResponse: Bool = false, maxChunkBytes: Int? = nil) async throws {
        guard let session = sessionByKind[kind], session.peripheral.state == .connected else {
            throw DeviceBLEError.notConnected
        }
        guard let characteristic = activeWriteCharacteristic(session) else {
            throw DeviceBLEError.characteristicMissing
        }
        let isHuangjin = kind == .bms && session.device.bmsBrand == .huangjin
        if isHuangjin, !HuangjinProtocol.permits(data) {
            throw DeviceBLEError.invalidFrame("黄金锂电仅允许 DD03 / DD04 只读请求")
        }
        let useResponseFinal = !isHuangjin && (useResponse || !characteristic.properties.contains(.writeWithoutResponse))
        let type: CBCharacteristicWriteType = useResponseFinal ? .withResponse : .withoutResponse
        log("\(kind.shortTitle) 发送 \(data.count) 字节：\(data.map { String(format: "%02X", $0) }.joined())")
        // 入队串行下发：任何时刻一条会话只有一个在途写入，didWriteValueFor 不会错配
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let item = PendingWrite(data: data, characteristic: characteristic,
                                    type: type, maxChunkBytes: maxChunkBytes,
                                    continuation: continuation)
            let enqueue = { [weak self] in
                guard let self else { return }
                session.writeQueue.append(item)
                self.drainWriteQueue(session)
            }
            if Thread.isMainThread { enqueue() } else { DispatchQueue.main.async(execute: enqueue) }
        }
    }

    /// 兼容旧调用：仅一台已连接时可省略 kind
    func write(_ data: Data, useResponse: Bool = false) async throws {
        if connectedDevices.count == 1, let kind = connectedDevices.keys.first {
            try await write(data, kind: kind, useResponse: useResponse)
            return
        }
        throw DeviceBLEError.notConnected
    }

    // MARK: 写入队列驱动（主线程调用）

    /// 队列空闲时取下一条开始下发；带应答的每一片等 didWriteValueFor 后再发下一片
    private func drainWriteQueue(_ session: Session) {
        guard session.currentWrite == nil, !session.writeQueue.isEmpty else { return }
        let item = session.writeQueue.removeFirst()
        session.currentWrite = item
        writeNextChunk(session, item)
    }

    private func writeNextChunk(_ session: Session, _ item: PendingWrite) {
        if item.type == .withoutResponse, !session.peripheral.canSendWriteWithoutResponse {
            // CoreBluetooth 发送缓冲已满或链路拥塞：显式返回超时错误给上层看门狗计数，
            // 避免静默吞掉写入失败导致保护板看起来「已连接但永远无回包」。
            finishWrite(session, item, DeviceBLEError.timeout)
            return
        }
        var maxLength = max(20, min(512, session.peripheral.maximumWriteValueLength(for: item.type) - 3))
        if let cap = item.maxChunkBytes, cap > 0 { maxLength = min(maxLength, cap) }
        let end = min(item.offset + maxLength, item.data.count)
        let chunk = item.data.subdata(in: item.offset..<end)
        item.offset = end
        scheduleWriteTimeout(session, item)
        session.peripheral.writeValue(chunk, for: item.characteristic, type: item.type)
        if item.type == .withoutResponse {
            // 无应答写没有回调，直接推进（分片由系统队列缓冲）
            advanceWrite(session, item, error: nil)
        }
    }

    private func scheduleWriteTimeout(_ session: Session, _ item: PendingWrite) {
        item.timeout?.cancel()
        let timer = DispatchWorkItem { [weak self, weak item] in
            guard let self, let item else { return }
            self.finishWrite(session, item, DeviceBLEError.timeout)
        }
        item.timeout = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: timer)
    }

    private func advanceWrite(_ session: Session, _ item: PendingWrite, error: Error?) {
        if let error {
            finishWrite(session, item, error)
        } else if item.offset >= item.data.count {
            finishWrite(session, item, nil)
        } else {
            writeNextChunk(session, item)
        }
    }

    private func finishWrite(_ session: Session, _ item: PendingWrite, _ error: Error?) {
        guard !item.finished else { return }
        item.finished = true
        item.timeout?.cancel()
        item.timeout = nil
        if session.currentWrite === item { session.currentWrite = nil }
        if let error {
            // 写失败也要落到共享日志（此前只有 UI status 能看到，排障盲区）
            log("\(session.device.kind.shortTitle) 写入失败：\(error.localizedDescription)")
            item.continuation.resume(throwing: error)
        } else {
            item.continuation.resume()
        }
        drainWriteQueue(session)
    }

    /// 断开时把在途/排队中的写入全部以失败收尾，避免挂到 3s 超时
    private func failPendingWrites(_ session: Session) {
        for item in session.writeQueue {
            item.finished = true
            item.continuation.resume(throwing: DeviceBLEError.notConnected)
        }
        session.writeQueue.removeAll()
        if let item = session.currentWrite {
            finishWrite(session, item, DeviceBLEError.notConnected)
        }
    }

    // MARK: - 断线重连

    private func scheduleReconnect(_ session: Session) {
        guard session.autoReconnect else { return }
        let device = session.device
        session.reconnectTask?.cancel()
        session.reconnectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // 黄金锂电不走重复超时试探，等待 2s 后直接交给系统原生靠近守候（真正靠近 didConnect 后再做单次严格握手）
            if device.bmsBrand == .huangjin {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                if let current = self.sessionByKind[device.kind] {
                    current.autoReconnect = false
                    current.reconnectTask?.cancel()
                    current.reconnectTask = nil
                }
                if Self.autoReconnectEnabled, !self.manuallyPausedKinds.contains(device.kind) {
                    self.log("黄金锂电断开，已转入靠近自动回连守候")
                    self.syncProximityAutoReconnect(triggerForegroundFallbackScan: false)
                }
                return
            }
            // 快速重连 2 次，应对短暂干扰；失败后转入零耗电原生靠近守候。
            for attempt in 1...2 {
                // 2s 间隔：上一轮超时刚 cancel，立刻重连会在「取消中」的外设上
                // 再发 connect，有主线程卡死记录
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                guard self.connectionStates[device.kind] != .connected else { return }
                do {
                    try await self.connectCore(device, enableReconnect: true)
                    self.log("\(device.kind.shortTitle) 自动重连成功")
                    return
                } catch {
                    self.log("\(device.kind.shortTitle) 自动重连 \(attempt)/2 失败")
                }
            }
            // 快速重连 2 次未成功：转入 CoreBluetooth 原生静默靠近守候（零轮询、零耗电）
            if let current = self.sessionByKind[device.kind] {
                current.autoReconnect = false
                current.reconnectTask?.cancel()
                current.reconnectTask = nil
            }
            if Self.autoReconnectEnabled, !self.manuallyPausedKinds.contains(device.kind) {
                self.log("\(device.kind.shortTitle) 快速重连未命中，已转入靠近自动回连守候")
                self.syncProximityAutoReconnect(triggerForegroundFallbackScan: false)
            } else {
                self.log("\(device.kind.shortTitle) 自动重连 2 次失败，已停止（记忆保留）")
            }
        }
    }

    private func session(for peripheral: CBPeripheral) -> Session? {
        sessionsByID[peripheral.identifier] ?? sessionByKind.values.first { $0.peripheral === peripheral }
    }
}

// MARK: - CBCentralManagerDelegate

extension DeviceBLEManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        powerState = central.state
        #if POLARIS_FULL_RUNTIME
        if central.state == .poweredOff || central.state == .unauthorized || central.state == .unsupported {
            InstrumentPeripheralOwnership.shared.releaseAll(owner: InstrumentPeripheralOwnership.hostOwner)
        }
        #endif
        if central.state != .poweredOn {
            #if canImport(NinebotDashCore)
            stopSuniuScan()
            stopSuniu(reason: "蓝牙不可用")
            if central.state == .poweredOff || central.state == .unauthorized || central.state == .unsupported {
                if suniuPeripheral != nil { finishSuniu("蓝牙不可用") }
            }
            #endif
            stopAllProximityWatching()
            setLastError(DeviceBLEError.bluetoothOff.localizedDescription)
            stopScan()
        } else {
            syncProximityAutoReconnect(triggerForegroundFallbackScan: false)
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        var name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? peripheral.name
            ?? ""
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]
        let mfrData: Data?
        if let mfrTuple = advertisementData[CBAdvertisementDataManufacturerDataKey] as? (NSNumber, Data) {
            mfrData = mfrTuple.1
        } else {
            mfrData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        }
        let serviceData = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data]
        var advParts: [String] = []
        if !name.isEmpty { advParts.append("NAME=\(name)") }
        if let services, !services.isEmpty {
            advParts.append("SVC=\(services.map { Self.shortUUIDKey($0) }.joined(separator: ","))")
        }
        if let mfrData, !mfrData.isEmpty {
            advParts.append("MFR=\(mfrData.hexString)")
            lastManufacturerData[peripheral.identifier] = mfrData
        }
        if let serviceData, !serviceData.isEmpty {
            let sd = serviceData.map { "\(Self.shortUUIDKey($0.key)):\($0.value.hexString)" }.sorted().joined(separator: ",")
            advParts.append("SVCDATA=\(sd)")
        }
        if !advParts.isEmpty {
            advertisementSummaries[peripheral.identifier] = advParts.joined(separator: " ")
        }
        #if canImport(NinebotDashCore)
        if suniuScanning {
            collectSuniu(peripheral, name: name, services: services, rssi: RSSI.intValue)
            return
        }
        if suniuPeripheral?.identifier == peripheral.identifier { return }
        #endif
        // 回前台静默短扫兜底：只匹配「连接记忆」里尚未连上的设备，不干扰扫描页列表
        if isSilentReconnectScan && !isScanning {
            let targets = unconnectedAutoReconnectTargets()
            let trimmedName = name.trimmingCharacters(in: .whitespaces)
            for (targetKind, saved) in targets {
                let idMatched = peripheral.identifier == saved.id
                let nameMatched: Bool = {
                    guard saved.bmsBrand != .huangjin else { return false }
                    let remembered = saved.name.trimmingCharacters(in: .whitespaces)
                    guard remembered.count >= 3, !trimmedName.isEmpty else { return false }
                    guard let detectedKind = DeviceKind.classify(name: trimmedName, serviceUUIDs: services, manufacturerData: mfrData),
                          detectedKind == targetKind else { return false }
                    return remembered == trimmedName
                        || trimmedName.hasPrefix(remembered)
                        || (trimmedName.count >= 3 && remembered.hasPrefix(trimmedName))
                }()
                if idMatched || nameMatched {
                    cbPeripherals[peripheral.identifier] = peripheral
                    cancelProximityWatch(kind: targetKind, cancelPeripheral: false)
                    let matchedDevice = BLEDevice(
                        id: peripheral.identifier,
                        name: trimmedName.isEmpty ? saved.name : trimmedName,
                        rssi: RSSI.intValue,
                        kind: targetKind,
                        bmsBrand: targetKind == .bms ? (saved.bmsBrand ?? BMSBrand.detect(name: trimmedName, manufacturerData: mfrData, serviceUUIDs: services)) : nil,
                        chargerBrand: targetKind == .charger ? (saved.chargerBrand ?? ChargerBrand.detect(name: trimmedName, serviceUUIDs: (services ?? []).map { Self.shortUUIDKey($0) }, manufacturerData: mfrData)) : nil,
                        lampTransport: saved.lampTransport
                    )
                    log("静默短扫命中记忆\(targetKind.shortTitle)：\(matchedDevice.displayName)")
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        do {
                            try await self.connectCore(matchedDevice, enableReconnect: true)
                            self.log("静默短扫回连\(targetKind.shortTitle)成功")
                        } catch {
                            self.log("静默短扫回连\(targetKind.shortTitle)失败：\(error.localizedDescription)")
                            if matchedDevice.bmsBrand == .huangjin {
                                self.huangjinWatchHalted.insert(matchedDevice.id)
                            } else {
                                self.syncProximityAutoReconnect(triggerForegroundFallbackScan: false)
                            }
                        }
                    }
                    if targets.count <= 1 { stopSilentFallbackScan() }
                    return
                }
            }
            return
        }
        // 白名单外设备静默丢弃会让人误以为「扫描不到/被信号挡了」：
        // 有广播名且不是手机手表类杂设备的，落蓝牙日志 + 进「其他蓝牙设备」区展示。
        // 设备改过名时，用户能在这里直接看到真实广播名。
        guard let kind = DeviceKind.classify(name: name, serviceUUIDs: services, manufacturerData: mfrData) else {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let lower = trimmed.lowercased()
                let junk = ["iphone", "ipad", "macbook", "imac", "airpod", "android", "galaxy",
                            "xiaomi", "redmi", "honor", "huawei", "oppo", "vivo", "oneplus",
                            "realme", "pixel", "sm-g", "sm-a", "watch", "buds", "band",
                            "手环", "手机", "耳机", "平板", "电视", "音箱"]
                if !junk.contains(where: { lower.contains($0) }) {
                    // 缓存未识别外设句柄：方便在水冷 / 多品牌充电器扫描页直接点选连接
                    cbPeripherals[peripheral.identifier] = peripheral
                    // 首次见到才落日志；后续 RSSI 更新合并进下一拍落库，不再逐条发布
                    if discovery.registerUnrecognized(id: peripheral.identifier, name: trimmed, rssi: RSSI.intValue) {
                        log("广播未识别（已过滤）：\(trimmed)（\(RSSI.intValue) dBm）")
                    }
                }
            }
            return
        }
        if kind == .bms, name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           BMSBrand.detect(name: name, manufacturerData: mfrData, serviceUUIDs: services) == .huangjin {
            name = "黄金锂电"
        }
        if kind == .meterDL, name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            name = "达锂计量"
        }
        guard scanKinds.contains(kind) else {
            log("\(kind.shortTitle) 不在当前筛选范围，已隐藏：\(name)")
            return
        }

        cbPeripherals[peripheral.identifier] = peripheral
        let serviceIDStrings = (services ?? []).map { Self.shortUUIDKey($0) }
        let device = BLEDevice(
            id: peripheral.identifier,
            name: name,
            rssi: RSSI.intValue,
            kind: kind,
            bmsBrand: kind == .bms ? BMSBrand.detect(name: name, manufacturerData: mfrData, serviceUUIDs: services) : nil,
            chargerBrand: kind == .charger ? ChargerBrand.detect(name: name, serviceUUIDs: serviceIDStrings, manufacturerData: mfrData) : nil,
            lampTransport: kind == .lamp ? LampTransport.detect(name: name) : nil
        )
        // 落库走 discovery（工作副本合并 0.5s 一拍、单次赋值发布）；首次发现才落日志
        if discovery.register(device) {
            log("发现 \(device.kind.shortTitle)：\(device.displayName)（\(device.rssi) dBm）")
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        #if canImport(NinebotDashCore)
        if ownsSuniu(peripheral) {
            if !suniuStopping { peripheral.discoverServices([CBUUID(string: SuniuBLEConstants.primaryServiceUUID)]) }
            else { central.cancelPeripheralConnection(peripheral) }
            return
        }
        #endif
        // 靠近自动回连守候命中：提升为完整连接并走标准服务发现与握手超时保护
        if let watch = takeProximityWatch(for: peripheral) {
            promoteProximityWatch(watch)
            return
        }
        guard let session = session(for: peripheral) else { central.cancelPeripheralConnection(peripheral); return }
        session.connectionToken = UUID()
        session.huangjinProbe = nil
        session.huangjinAux = nil
        session.huangjinAuxStage = 0
        session.huangjinDiscoveryQueue = []
        session.connectionState = .discovering
        session.characteristics = [:]
        publishState()
        peripheral.delegate = self
        peripheral.discoverServices(nil)
    }

    func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        #if POLARIS_FULL_RUNTIME
        InstrumentPeripheralOwnership.shared.release(peripheral.identifier, owner: InstrumentPeripheralOwnership.hostOwner)
        #endif
        #if canImport(NinebotDashCore)
        if ownsSuniu(peripheral) { finishSuniu("连接失败"); return }
        #endif
        if let watch = takeProximityWatch(for: peripheral) {
            log("靠近守候连接失败（\(watch.device.kind.shortTitle)）：\(error?.localizedDescription ?? "未知错误")")
            if Self.autoReconnectEnabled, !manuallyPausedKinds.contains(watch.device.kind) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    self?.syncProximityAutoReconnect(triggerForegroundFallbackScan: false)
                }
            }
            return
        }
        guard let session = session(for: peripheral) else { return }
        failConnect(session, error ?? DeviceBLEError.notConnected)
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        #if POLARIS_FULL_RUNTIME
        InstrumentPeripheralOwnership.shared.release(peripheral.identifier, owner: InstrumentPeripheralOwnership.hostOwner)
        #endif
        #if canImport(NinebotDashCore)
        if ownsSuniu(peripheral) { finishSuniu(suniuStopping ? suniuStatus : "控制器已断开"); return }
        #endif
        guard let session = session(for: peripheral) else { return }
        let wasConnected = session.connectionState == .connected
        failPendingWrites(session)
        if session.device.bmsBrand == .huangjin {
            clearHuangjinHandshake(session)
            if !wasConnected { session.autoReconnect = false }
        }
        session.connectionState = .disconnected
        session.characteristics = [:]
        session.activeNotify = nil
        failConnect(session, DeviceBLEError.notConnected)
        publishState()
        if wasConnected {
            log("\(session.device.kind.shortTitle) 断开\(error.map { "：\($0.localizedDescription)" } ?? "")")
        }
        if session.device.kind == .waterCooler {
            let observer = waterCoolerObserver
            let reason = error?.localizedDescription ?? "正常断开"
            Task { @MainActor in
                observer?.recordEvent(tag: "DISC", message: "设备已断开（\(reason)）")
            }
        }
        // scheduleReconnect 内部看 session.autoReconnect：连接超时主动放弃时
        // 已把该标记关掉（见 connectCore 的超时 WorkItem），不会进重连循环
        scheduleReconnect(session)
    }
}

// MARK: - CBPeripheralDelegate

extension DeviceBLEManager: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        #if canImport(NinebotDashCore)
        if ownsSuniu(peripheral) { discoverSuniuServices(peripheral, error: error); return }
        #endif
        guard let session = session(for: peripheral) else { return }
        if let error {
            if session.device.bmsBrand == .huangjin { failHuangjinHandshake(session, error) }
            else { failConnect(session, error) }
            return
        }
        let services = peripheral.services ?? []
        guard !services.isEmpty else {
            if session.device.bmsBrand == .huangjin { failHuangjinHandshake(session, DeviceBLEError.characteristicMissing) }
            else { failConnect(session, DeviceBLEError.characteristicMissing) }
            return
        }
        if session.device.bmsBrand == .huangjin {
            let selected = services.filter { Self.shortUUIDKey($0.uuid) == "FF04" || $0.uuid == Self.huangjinAuxService }
            guard selected.contains(where: { Self.shortUUIDKey($0.uuid) == "FF04" }) else {
                failHuangjinHandshake(session, DeviceBLEError.characteristicMissing)
                return
            }
            session.pendingServices = selected.count
            session.huangjinDiscoveryQueue = selected.sorted { ($0.uuid == Self.huangjinAuxService ? 0 : 1) < ($1.uuid == Self.huangjinAuxService ? 0 : 1) }
            discoverNextHuangjinService(session)
            return
        }
        session.pendingServices = services.count
        for service in services {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        #if canImport(NinebotDashCore)
        if ownsSuniu(peripheral) { discoverSuniuCharacteristics(peripheral, service: service, error: error); return }
        #endif
        guard let session = session(for: peripheral) else { return }
        if session.device.bmsBrand == .huangjin {
            guard session.connectionState == .discovering, session.connectContinuation != nil else { return }
            if service.uuid == Self.huangjinAuxService {
                if error == nil {
                    session.huangjinAux = service.characteristics?.first { $0.uuid == Self.huangjinAuxNotify && $0.properties.contains(.notify) }
                }
            } else if let error {
                failHuangjinHandshake(session, error)
                return
            }
            session.pendingServices -= 1
            if session.pendingServices <= 0 { finishDiscovery(session) }
            else { discoverNextHuangjinService(session) }
            return
        }
        if let error {
            failConnect(session, error)
            return
        }
        for characteristic in service.characteristics ?? [] {
            session.characteristics[Self.shortUUIDKey(characteristic.uuid)] = characteristic
        }
        session.pendingServices -= 1
        if session.pendingServices <= 0 { finishDiscovery(session) }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        #if canImport(NinebotDashCore)
        if ownsSuniu(peripheral) { readySuniu(characteristic, error: error); return }
        #endif
        guard let session = session(for: peripheral) else { return }
        if session.device.bmsBrand == .huangjin {
            handleHuangjinSubscription(session, characteristic: characteristic, error: error)
            return
        }
        if session.device.kind == .waterCooler {
            let svcKey = characteristic.service.map { Self.shortUUIDKey($0.uuid) } ?? "-"
            let chKey = Self.shortUUIDKey(characteristic.uuid)
            let observer = waterCoolerObserver
            let errText = error?.localizedDescription
            let notifying = characteristic.isNotifying
            Task { @MainActor in
                observer?.recordNotificationState(
                    serviceUUID: svcKey,
                    characteristicUUID: chKey,
                    isNotifying: notifying,
                    error: errText
                )
            }
            return
        }
        let expectedNotify = session.notifyTarget ?? session.activeNotify
        guard let active = expectedNotify, characteristic.uuid == active.uuid else { return }
        let isCustomNotifyTarget = (session.notifyTarget != nil && characteristic.uuid == session.notifyTarget?.uuid && characteristic.uuid != session.activeNotify?.uuid)
        if let error {
            session.notifyTimeout?.cancel()
            session.notifyTimeout = nil
            session.notifyTarget = nil
            let continuation = session.notifyContinuation
            session.notifyContinuation = nil
            setLastError(error.localizedDescription)
            if !isCustomNotifyTarget && session.connectContinuation != nil {
                failConnect(session, error)
                if session.peripheral.state != .disconnected {
                    central?.cancelPeripheralConnection(session.peripheral)
                }
            }
            continuation?.resume(throwing: error)
            return
        }
        // 订阅结果显式落日志：ACK 写入但收不到通知时，先看这行
        log("\(session.device.kind.shortTitle) 订阅\(characteristic.isNotifying ? "成功" : "已关闭") \(Self.shortUUIDKey(characteristic.uuid))")
        // 忽略退订旧通道遗留的 isNotifying == false 回调，避免提前唤醒等待新订阅的 continuation
        if !isCustomNotifyTarget && !characteristic.isNotifying {
            if session.connectionState == .connected,
               session.device.kind == .bms,
               session.peripheral.state == .connected,
               session.notifyContinuation == nil {
                log("保护板运行中通知意外关闭，自动重新订阅 \(Self.shortUUIDKey(characteristic.uuid))")
                session.peripheral.setNotifyValue(true, for: active)
            }
            return
        }
        session.notifyTimeout?.cancel()
        session.notifyTimeout = nil
        session.notifyTarget = nil
        let continuation = session.notifyContinuation
        session.notifyContinuation = nil
        if !isCustomNotifyTarget && session.connectContinuation != nil {
            session.connectionState = .connected
            let cont = session.connectContinuation
            session.connectContinuation = nil
            cont?.resume()
            publishState()
            saveConnectionArchive()
            log("\(session.device.kind.shortTitle) 连接就绪")
        }
        continuation?.resume()
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        #if canImport(NinebotDashCore)
        if ownsSuniu(peripheral) {
            if !suniuStopping, suniuStarted, error == nil, characteristic === suniuNotify, let data = characteristic.value {
                suniuProtocol.ingest(data, now: Date(), uptime: ProcessInfo.processInfo.systemUptime)
            }
            return
        }
        #endif
        if let error {
            log("通知错误：\(error.localizedDescription)")
            if let session = session(for: peripheral) {
                let chKey = Self.shortUUIDKey(characteristic.uuid)
                if var perChar = charValueWaiters[session.device.id], let queue = perChar.removeValue(forKey: chKey) {
                    if perChar.isEmpty { charValueWaiters.removeValue(forKey: session.device.id) } else { charValueWaiters[session.device.id] = perChar }
                    for waiter in queue { waiter.fail(error) }
                }
                if session.device.kind == .waterCooler {
                    let svcKey = characteristic.service.map { Self.shortUUIDKey($0.uuid) } ?? "-"
                    let observer = waterCoolerObserver
                    let msg = "读取/通知错误：\(error.localizedDescription)"
                    Task { @MainActor in
                        observer?.recordEvent(tag: "ERR", message: "SVC=\(svcKey) CHR=\(chKey) \(msg)")
                    }
                }
            }
            return
        }
        guard let data = characteristic.value else { return }
        guard let session = session(for: peripheral) else { return }
        let kind = session.device.kind
        if kind == .waterCooler {
            let svcKey = characteristic.service.map { Self.shortUUIDKey($0.uuid) } ?? "-"
            let chKey = Self.shortUUIDKey(characteristic.uuid)
            let observer = waterCoolerObserver ?? WaterCoolerStore.shared
            waterCoolerObserver = observer
            let notifying = characteristic.isNotifying
            Task { @MainActor in
                observer.recordPacket(
                    serviceUUID: svcKey,
                    characteristicUUID: chKey,
                    isNotifying: notifying,
                    data: data
                )
            }
        }
        if kind == .bms, session.device.bmsBrand == .huangjin {
            guard characteristic === session.activeNotify else { return }
            if session.connectionState == .discovering {
                guard let probe = session.huangjinProbe, session.connectContinuation != nil else { return }
                guard probe.append(data, now: ProcessInfo.processInfo.systemUptime) != nil else { return }
                session.huangjinProbe = nil
                session.notifyTimeout?.cancel()
                session.notifyTimeout = nil
                session.connectionState = .connected
                let cont = session.connectContinuation
                session.connectContinuation = nil
                publishState()
                saveConnectionArchive()
                cont?.resume()
                log("黄金锂电 DD03 首帧校验通过，连接就绪")
                return
            }
            guard session.connectionState == .connected else { return }
        }
        // 收包诊断（每 kind 限 1 条/秒，防刷屏）：设备 ACK 写入却不回数据时，
        // 这行能区分「根本没通知」vs「通知到了但被解析层忽略」
        let now = Date()
        if now.timeIntervalSince(lastRXLogAt[kind] ?? .distantPast) > 1 {
            lastRXLogAt[kind] = now
            log("\(kind.shortTitle) 收到 \(data.count) 字节：\(data.map { String(format: "%02X", $0) }.joined())")
        }
        let charKey = Self.shortUUIDKey(characteristic.uuid)
        resumeCharWaiter(deviceID: session.device.id, charKey: charKey, data: data)
        for entry in dataHandlers.values where entry.kind == kind {
            if let filter = entry.charFilter, filter != charKey { continue }
            entry.handler(charKey, data)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard let session = session(for: peripheral), let item = session.currentWrite else { return }
        advanceWrite(session, item, error: error)
    }
}

#if canImport(NinebotDashCore)
// All methods are called on the main queue (SwiftUI actions, central delegate,
// or the single foreground task). Deliberately support only FF00/FF01/FF02
// for the first bench integration; never probe unknown services or peripherals.
extension DeviceBLEManager {
    private func ownsSuniu(_ peripheral: CBPeripheral) -> Bool {
        suniuPeripheral === peripheral
    }

    func startSuniuScan() {
        guard !suniuBusy, !suniuScanning, !isScanning,
              UIApplication.shared.applicationState == .active else { return }
        guard ProjectionSessionGate.shared.owner == nil else { suniuStatus = "请先停止投屏"; return }
        ensureCentral()
        guard central.state == .poweredOn else { suniuStatus = "蓝牙尚未就绪，请重试"; return }
        suniuCandidates = []
        suniuScanning = true
        suniuStatus = "扫描速牛控制器"
        central.scanForPeripherals(withServices: [CBUUID(string: SuniuBLEConstants.primaryServiceUUID)], options: nil)
        let timeout = DispatchWorkItem { [weak self] in self?.stopSuniuScan() }
        suniuScanTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timeout)
    }

    func stopSuniuScan() {
        guard suniuScanning else { return }
        suniuScanning = false
        suniuScanTimeout?.cancel(); suniuScanTimeout = nil
        if central?.state == .poweredOn { central.stopScan() }
        suniuStatus = suniuCandidates.isEmpty ? "未发现匹配控制器" : "请选择控制器"
    }

    private func collectSuniu(_ peripheral: CBPeripheral, name: String, services: [CBUUID]?, rssi: Int) {
        guard SuniuControllerDriver.looksLikeSuniuBrand(deviceName: name),
              LampCatalog.match(for: name) == nil,
              services?.contains(where: { Self.shortUUIDKey($0) == "FF00" }) == true,
              sessionsByID[peripheral.identifier] == nil,
              peripheral.state == .disconnected else { return }
        let item = SuniuCandidate(id: peripheral.identifier, name: name, rssi: rssi, observedAt: Date())
        cbPeripherals[item.id] = peripheral
        if let index = suniuCandidates.firstIndex(where: { $0.id == item.id }) { suniuCandidates[index] = item }
        else if suniuCandidates.count < 30 { suniuCandidates.append(item) }
    }

    func connectSuniu(_ id: UUID) {
        guard !suniuBusy, suniuPeripheral == nil, !isScanning,
              UIApplication.shared.applicationState == .active, central?.state == .poweredOn,
              let candidate = suniuCandidates.first(where: { $0.id == id }),
              (0...30).contains(Date().timeIntervalSince(candidate.observedAt)),
              sessionsByID[id] == nil, let peripheral = cbPeripherals[id],
              peripheral.state == .disconnected else { suniuStatus = "设备不可用，请重新扫描"; return }
        guard let lease = ProjectionSessionGate.shared.acquire(.controllerDiagnostic) else {
            suniuStatus = "请先停止投屏"; return
        }
        suniuLease = lease
        stopSuniuScan()
        suniuPeripheral = peripheral
        suniuBusy = true
        suniuStopping = false
        suniuStarted = false
        suniuGeneration = UUID()
        let token = suniuGeneration
        suniuStatus = "连接及发现服务"
        peripheral.delegate = self
        central.connect(peripheral, options: nil)
        suniuTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled, let self, self.suniuGeneration == token, !self.suniuStarted else { return }
            self.stopSuniu(reason: "连接或订阅超时")
        }
    }

    func stopSuniu(reason: String = "已断开") {
        stopSuniuScan()
        guard let peripheral = suniuPeripheral else { return }
        guard !suniuStopping else { return }
        suniuStopping = true
        suniuGeneration = UUID()
        suniuTask?.cancel(); suniuTask = nil
        suniuProtocol.stop()
        suniuReading = nil
        suniuStatus = reason
        // Hold the reservation until CoreBluetooth acknowledges disconnect.
        // A pending delegate callback may still be queued even if state already
        // reads disconnected. Do not reuse the slot until its terminal callback.
        central?.cancelPeripheralConnection(peripheral)
    }

    private func finishSuniu(_ reason: String) {
        suniuGeneration = UUID()
        suniuTask?.cancel(); suniuTask = nil
        suniuProtocol.stop()
        suniuPeripheral = nil; suniuNotify = nil; suniuWrite = nil
        suniuReading = nil; suniuStarted = false; suniuStopping = false
        if let lease = suniuLease { ProjectionSessionGate.shared.release(lease) }
        suniuLease = nil
        suniuBusy = false; suniuStatus = reason
    }

    private func discoverSuniuServices(_ peripheral: CBPeripheral, error: Error?) {
        guard !suniuStopping else { return }
        guard error == nil, let service = peripheral.services?.first(where: { Self.shortUUIDKey($0.uuid) == "FF00" }) else {
            stopSuniu(reason: "控制器服务不匹配"); return
        }
        peripheral.discoverCharacteristics([CBUUID(string: "FF01"), CBUUID(string: "FF02")], for: service)
    }

    private func discoverSuniuCharacteristics(_ peripheral: CBPeripheral, service: CBService, error: Error?) {
        guard !suniuStopping else { return }
        guard error == nil, Self.shortUUIDKey(service.uuid) == "FF00",
              let notify = service.characteristics?.first(where: {
                  Self.shortUUIDKey($0.uuid) == "FF01" && ($0.properties.contains(.notify) || $0.properties.contains(.indicate))
              }),
              let write = service.characteristics?.first(where: {
                  Self.shortUUIDKey($0.uuid) == "FF02" && $0.properties.contains(.writeWithoutResponse)
              }) else { stopSuniu(reason: "控制器特征不匹配（仅支持 FF00 标准通道）"); return }
        suniuNotify = notify; suniuWrite = write
        peripheral.setNotifyValue(true, for: notify)
    }

    private func readySuniu(_ characteristic: CBCharacteristic, error: Error?) {
        guard !suniuStopping, !suniuStarted, characteristic === suniuNotify else { return }
        guard error == nil, characteristic.isNotifying,
              let initial = suniuProtocol.start(at: ProcessInfo.processInfo.systemUptime) else {
            stopSuniu(reason: "订阅或只读协议初始化失败"); return
        }
        suniuStarted = true
        suniuTask?.cancel()
        suniuStatus = "已连接，等待实时帧"
        let token = suniuGeneration
        suniuTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let started = ProcessInfo.processInfo.systemUptime
            var lastValid = started
            var lastPublish = 0.0
            var frames = initial
            while !Task.isCancelled, self.suniuGeneration == token, !self.suniuStopping {
                guard UIApplication.shared.applicationState == .active else { self.stopSuniu(reason: "离开前台"); return }
                for frame in frames {
                    guard !Task.isCancelled, self.suniuGeneration == token else { return }
                    guard let peripheral = self.suniuPeripheral, let write = self.suniuWrite,
                          peripheral.state == .connected,
                          DashboardSuniuReadPolicy.permits(frame.data) else { self.stopSuniu(reason: "只读发送校验失败"); return }
                    if !peripheral.canSendWriteWithoutResponse { break } // no queue or backlog
                    guard frame.data.count <= peripheral.maximumWriteValueLength(for: .withoutResponse),
                          self.suniuProtocol.noteDispatched(frame.data, uptime: ProcessInfo.processInfo.systemUptime) else {
                        self.stopSuniu(reason: "只读发送校验失败"); return
                    }
                    peripheral.writeValue(frame.data, for: write, type: .withoutResponse)
                    if frame.delayAfterMs > 0 { try? await Task.sleep(nanoseconds: UInt64(frame.delayAfterMs) * 1_000_000) }
                }
                guard !Task.isCancelled, self.suniuGeneration == token else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let reading = self.suniuProtocol.current(now: Date(), uptime: now)
                if reading != nil { lastValid = now }
                if now - lastPublish >= 0.25 {
                    self.suniuReading = reading
                    self.suniuStatus = reading == nil ? "等待新鲜实时帧" : "速牛控制器 · 只读遥测"
                    lastPublish = now
                }
                if now - lastValid > 5 { self.stopSuniu(reason: "实时数据超时"); return }
                try? await Task.sleep(nanoseconds: 20_000_000)
                guard !Task.isCancelled, self.suniuGeneration == token else { return }
                guard let next = self.suniuProtocol.next(at: ProcessInfo.processInfo.systemUptime) else {
                    self.stopSuniu(reason: "只读轮询校验失败"); return
                }
                frames = next
            }
        }
    }

    func currentSuniuReading(now: Date = Date()) -> DashboardControllerReading? {
        guard suniuStarted, !suniuStopping, suniuPeripheral?.state == .connected,
              UIApplication.shared.applicationState == .active else { return nil }
        return suniuProtocol.current(now: now, uptime: ProcessInfo.processInfo.systemUptime)
    }
}
#endif
