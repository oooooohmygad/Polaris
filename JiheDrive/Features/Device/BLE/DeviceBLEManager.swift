import Foundation
import CoreBluetooth
import UIKit

/// 单条待下发写入（可分片）：串行队列的队列项
private final class PendingWrite {
    let data: Data
    let characteristic: CBCharacteristic
    let type: CBCharacteristicWriteType
    let continuation: CheckedContinuation<Void, Error>
    var offset = 0
    var timeout: DispatchWorkItem?
    var finished = false

    init(data: Data, characteristic: CBCharacteristic,
         type: CBCharacteristicWriteType, continuation: CheckedContinuation<Void, Error>) {
        self.data = data
        self.characteristic = characteristic
        self.type = type
        self.continuation = continuation
    }
}

/// 扫描发现列表的落库器，只有扫描 sheet 观察它：广播更新先攒私有副本，
/// 0.5s 合并发布一次，避免 manager 观察者整页重算；未识别广播按 RSSI 截尾 30 台。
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
        var connectionState: ConnectionState = .idle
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
        /// 速牛灯具：第一次连接的 MTU 交换会复位透传模块，需要等稳定后补订通知
        var linkStabilize: DispatchWorkItem?
        var mtuBaseline = 0
        var mtuChecks = 0
        var lampMtuWaitStarted = false
        var lampResubscribed = false
        /// 补订通知是否已被设备确认（didUpdateNotificationStateFor 成功回调置 true）。
        /// 前位置灯这类透传模块复位后会静默吞掉 setNotifyValue，若无成功回执就放行，
        /// 灯具收不到后续无响应写 →「调不了」，重连一次才正常。
        var lampResubscribeAcked = false
        /// 灯具认证状态推送（FFE2 上的 ASCII「GAUT」/「NAUT」）。
        /// 这条推送在连接建立、订阅完成的瞬间就到，先于详情页注册 data handler——
        /// 此前没 handler 时被静默丢弃，灯具页永远拿不到 GAUT 实锤（「指令无回报」只能猜）。
        /// 会话级代收，详情页 attach 时读取回放；每次 connect 新建 Session 自然清零。
        var lampAuthPush: String?
        /// 无应答写缓冲区满时停在当前片，等 peripheralIsReady 再发
        var holdWithoutResponse = false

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
    @Published private(set) var lastError: String?
    @Published private(set) var logs: [String] = []
    @Published var bmsChannel: BMSChannel = {
        let raw = UserDefaults.standard.string(forKey: "device.bms.channel") ?? ""
        return BMSChannel(rawValue: raw) ?? .ffe1
    }() {
        didSet { UserDefaults.standard.set(bmsChannel.rawValue, forKey: "device.bms.channel") }
    }

    private var central: CBCentralManager!
    private var cbPeripherals: [UUID: CBPeripheral] = [:]
    /// 发现阶段缓存的厂商广播原始数据（iOS 连接后拿不到 advertisementData，只能发现时存）
    private var mfrDataByID: [UUID: Data] = [:]
    private var sessionsByID: [UUID: Session] = [:]
    private var sessionByKind: [DeviceKind: Session] = [:]
    private var scanTimeout: DispatchWorkItem?
    /// handlerKey → (kind, 特征过滤, handler)；通知按外设所属 kind 分发，
    /// charFilter 非空时再按短特征键精确匹配（本富充电器多特征协议需要）
    private var dataHandlers: [String: (kind: DeviceKind, charFilter: String?, handler: (Data) -> Void)] = [:]
    /// 特征级读回等待（readValue(kind:characteristicID:)）：外设 UUID → 短特征键 → 等待队列
    private var charValueWaiters: [UUID: [String: [CharValueWaiter]]] = [:]

    /// 一次定向读的等待上下文：等到该特征下一个值更新（读应答/通知帧）或超时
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

    /// 唤醒某外设某特征上的读回等待者（didUpdateValueFor 主线程调用）
    private func resumeCharWaiter(deviceID: UUID, charKey: String, data: Data) {
        guard var perChar = charValueWaiters[deviceID], var queue = perChar[charKey], !queue.isEmpty else { return }
        let waiter = queue.removeFirst()
        if queue.isEmpty { perChar.removeValue(forKey: charKey) } else { perChar[charKey] = queue }
        if perChar.isEmpty { charValueWaiters.removeValue(forKey: deviceID) } else { charValueWaiters[deviceID] = perChar }
        waiter.finish(data)
    }

    /// 让指定等待者以失败收尾（超时/特征不支持），并从队列摘除
    private func failCharWaiter(deviceID: UUID, charKey: String, waiter: CharValueWaiter, error: Error) {
        if var perChar = charValueWaiters[deviceID], var queue = perChar[charKey] {
            queue.removeAll { $0 === waiter }
            if queue.isEmpty { perChar.removeValue(forKey: charKey) } else { perChar[charKey] = queue }
            if perChar.isEmpty { charValueWaiters.removeValue(forKey: deviceID) } else { charValueWaiters[deviceID] = perChar }
        }
        waiter.fail(error)
    }

    /// 断开时让该外设全部读回等待者失败收尾
    private func failAllCharWaiters(deviceID: UUID) {
        guard let perChar = charValueWaiters.removeValue(forKey: deviceID) else { return }
        for (_, queue) in perChar {
            for waiter in queue { waiter.fail(DeviceBLEError.notConnected) }
        }
    }
    /// 自动连接防重入：一次开机只尝试一次存档
    private var autoConnectAttempted = false
    private var scanKinds: Set<DeviceKind> = Set(DeviceKind.primaryKinds)
    /// 收包诊断日志限速：每 kind 最近一次落日志时间
    private var lastRXLogAt: [DeviceKind: Date] = [:]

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

    func connectedDevice(for kind: DeviceKind) -> BLEDevice? {
        connectedDevices[kind]
    }

    /// 该类设备当前连接实例的厂商广播原始数据（发现时缓存；未连接但会话还在也可查）
    func manufacturerData(for kind: DeviceKind) -> Data? {
        let id = connectedDevices[kind]?.id ?? sessionByKind[kind]?.peripheral.identifier
        guard let id else { return nil }
        return mfrDataByID[id]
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
        // 调试模式关闭时不产生任何日志，并把关掉之前留下的记录清掉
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

    /// 错误提示：一律主线程发布。反例：connect 是非隔离 async，从 MainActor Task 里 await
    /// 会切后台线程，@Published 写在后台触发 objectWillChange，与主线程 failConnect
    /// 抢 Combine 锁互等 → watchdog SIGKILL（0x8BADF00D，投屏中闪退）。
    private func setLastError(_ message: String?) {
        mutatePublished { self.lastError = message }
    }

    func registerDataHandler(_ key: String, kind: DeviceKind, handler: @escaping (Data) -> Void) {
        dataHandlers[key] = (kind, nil, handler)
    }

    /// 按短特征键过滤的注册（如 "FF11"）：只有该特征上的值更新会进 handler
    func registerDataHandler(_ key: String, kind: DeviceKind, charFilter: String, handler: @escaping (Data) -> Void) {
        dataHandlers[key] = (kind, charFilter.uppercased(), handler)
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
        default: kind = .bms
        }
        registerDataHandler(key, kind: kind, handler: handler)
    }

    func unregisterDataHandler(_ key: String) {
        dataHandlers.removeValue(forKey: key)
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

    /// 不落记忆的类型（2026-12-02 用户指令）：速牛灯具 / 点睛仪表
    /// 只连用，不记住、不回连，历史记忆在读写时顺手清掉
    static let memoryExcludedKinds: Set<DeviceKind> = [.lamp, .dianjingMeter]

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
            let lamp = device.lampTransport?.rawValue ?? ""
            all[kind.rawValue] = [
                "id": device.id.uuidString,
                "name": resolvedName,
                "kind": device.kind.rawValue,
                "brand": brand,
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

    /// 自动回连总开关（设备设置页可关）
    static var autoReconnectEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "device.autoReconnect.enabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "device.autoReconnect.enabled") }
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

    /// 忘记某类的记忆（已连接则同时断开），下次启动不再自动回连该类
    func removeSavedConnection(kind: DeviceKind) {
        if let session = sessionByKind[kind] {
            disconnectSession(session, keepArchive: false, announce: true)
        } else {
            clearConnectionArchive(kind: kind)
            // 未连接路径原本不动任何 @Published，SwiftUI 不重绘——
            // 表现为「点忘记没反应」，这里补一次状态发布让记忆列表立刻消失
            publishState()
        }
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

    /// 启动时回连上次各类设备
    func autoConnectSavedDevice() {
        guard Self.autoReconnectEnabled else { return }   // 设备设置里关了自动回连
        ensureCentral()
        guard central?.state == .poweredOn, !autoConnectAttempted else { return }
        autoConnectAttempted = true

        var archives: [[String: String]] = []
        if let all = UserDefaults.standard.dictionary(forKey: Self.archiveKey) as? [String: [String: String]] {
            archives = Array(all.values)
        } else if let one = UserDefaults.standard.dictionary(forKey: "device.last.connection") as? [String: String] {
            archives = [one]
        }
        guard !archives.isEmpty else { return }

        for archive in archives {
            guard let idString = archive["id"],
                  let id = UUID(uuidString: idString),
                  let kindRaw = archive["kind"],
                  let kind = DeviceKind(rawValue: kindRaw) else { continue }
            // 灯具/点睛不回连（2026-12-02 用户指令），历史残留档案也不认
            guard !Self.memoryExcludedKinds.contains(kind) else { continue }
            guard kind.autoReconnectByDefault else {
                log("\(kind.shortTitle) 默认不自动回连（记忆已保留）")
                continue
            }
            if isConnected(kind) { continue }
            // 保护板与计量模块互斥：记忆里两个都存时只回连先到的一条，
            // 不让后到的把先到的顶掉（connectCore 里的互斥只兜手动连接路径）
            if kind == .bms, DeviceKind.meterKinds.contains(where: { isConnected($0) }) { continue }
            if DeviceKind.meterKinds.contains(kind), isConnected(.bms) { continue }
            let name = archive["name"] ?? ""
            // 旧档可能 brand 为空（落档竞态 bug）：按名字再识别一次，避免彦阳被当成蚂蚁
            let brand = archive["brand"].flatMap { BMSBrand(rawValue: $0) }
                ?? (kind == .bms ? BMSBrand.detect(name: name) : nil)
            let lampTransport = archive["lampTransport"].flatMap { LampTransport(rawValue: $0) }
                ?? (kind == .lamp ? LampTransport.detect(name: name) : nil)
            let device = BLEDevice(id: id, name: name, rssi: 0, kind: kind, bmsBrand: brand, lampTransport: lampTransport)
            log("自动连接上次\(kind.shortTitle)：\(device.displayName)")
            Task { @MainActor [weak self] in
                guard let self else { return }
                // 每次启动每台设备最多尝试 2 次；已退后台就不再试，
                // 否则进程冻结期间计时停走，回前台后会突然补跑蓝牙连接
                for attempt in 1...2 {
                    guard UIApplication.shared.applicationState == .active else {
                        self.log("App 已退后台，停止自动回连\(kind.shortTitle)")
                        return
                    }
                    if attempt > 1 {
                        // 上一轮超时刚 cancelPeripheralConnection，CB 栈还在收尾；
                        // 立刻重连会在「取消中」的外设上再发 connect，主线程有卡死记录
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        guard UIApplication.shared.applicationState == .active else {
                            self.log("App 已退后台，停止自动回连\(kind.shortTitle)")
                            return
                        }
                    }
                    do {
                        try await self.connect(device)
                        self.log("自动连接\(kind.shortTitle)成功")
                        return
                    } catch {
                        self.log("自动连接\(kind.shortTitle)失败 \(attempt)/2：\(error.localizedDescription)")
                    }
                }
            }
        }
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
        discovery.reset()
        setLastError(nil)
        scanKinds = kinds ?? Set(DeviceKind.primaryKinds)
        isScanning = true
        central.scanForPeripherals(withServices: nil, options: nil)
        let labels = scanKinds.map(\.shortTitle).sorted().joined(separator: "/")
        log("开始扫描（仅 \(labels)，\(Int(timeout))s）")
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isScanning else { return }
            self.stopScan()
            self.log("扫描结束 · 发现 \(self.discovery.devices.count) 台")
        }
        scanTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
    }

    func stopScan() {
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

        // 同类已连同一台 → 直接返回
        if let existing = sessionByKind[device.kind],
           existing.device.id == device.id,
           existing.connectionState == .connected {
            return
        }
        // 同类已连另一台 → 先断旧的（不同类互不影响）
        if let existing = sessionByKind[device.kind], existing.device.id != device.id {
            disconnectSession(existing, keepArchive: false, announce: true)
        }
        // 保护板与计量模块互斥（2026-12-04 用户指令）：两套电量计同时在线会各自报
        // 一份容量/SOC，面板与叠画的数据源歧义。连任一方先断另一方。
        if device.kind == .bms {
            for meter in DeviceKind.meterKinds {
                if let existing = sessionByKind[meter] {
                    log("计量模块与保护板互斥：断开 \(existing.device.displayName)")
                    disconnectSession(existing, keepArchive: true, announce: true)
                }
            }
        } else if DeviceKind.meterKinds.contains(device.kind) {
            if let existing = sessionByKind[.bms] {
                log("计量模块与保护板互斥：断开 \(existing.device.displayName)")
                disconnectSession(existing, keepArchive: true, announce: true)
            }
        }

        let cb = cbPeripherals[device.id]
            ?? central.retrievePeripherals(withIdentifiers: [device.id]).first
        guard let cb else { throw DeviceBLEError.notConnected }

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
            self.failConnect(session, DeviceBLEError.timeout)
            // 连接超时属于主动放弃本次尝试：先关重连标记再 cancel，
            // 否则 didDisconnect 会把它送进 scheduleReconnect 的
            // 2 次 × 1 秒重连循环（启动回连失败时表现为后台反复连蓝牙）
            session.autoReconnect = false
            if session.peripheral.state != .disconnected {
                self.central.cancelPeripheralConnection(session.peripheral)
            }
        }
        session.connectTimeout = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: timer)

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                session.connectContinuation = continuation
                central.connect(cb, options: nil)
            }
        } catch {
            session.connectionState = .disconnected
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
        let kinds = Array(sessionByKind.keys)
        for kind in kinds { disconnect(kind) }
    }

    func disconnect(_ kind: DeviceKind) {
        guard let session = sessionByKind[kind] else { return }
        disconnectSession(session, keepArchive: true, announce: true)
        log("已断开\(kind.shortTitle)（保留记忆，下次启动自动回连）")
    }

    func disconnectAndClearAll() {
        let sessions = Array(sessionByKind.values)
        for session in sessions {
            disconnectSession(session, keepArchive: false, announce: false)
        }
        clearConnectionArchive()
        cbPeripherals.removeAll()
        discovery.reset()
        logs = []
        setLastError(nil)
        autoConnectAttempted = false
        publishState()
        log("已清除全部蓝牙缓存并断开")
    }

    private func disconnectSession(_ session: Session, keepArchive: Bool, announce: Bool) {
        session.autoReconnect = false
        session.reconnectTask?.cancel()
        session.reconnectTask = nil
        session.linkStabilize?.cancel()
        session.linkStabilize = nil
        session.holdWithoutResponse = false
        cancelPendingConnect(session)
        failPendingWrites(session)
        failAllCharWaiters(deviceID: session.device.id)
        let kind = session.device.kind
        if session.peripheral.state != .disconnected {
            central?.cancelPeripheralConnection(session.peripheral)
        }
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
        let continuation = session.connectContinuation
        session.connectContinuation = nil
        setLastError(error.localizedDescription)
        continuation?.resume(throwing: error)
    }

    private func cancelPendingConnect(_ session: Session) {
        session.connectTimeout?.cancel()
        session.connectTimeout = nil
        let continuation = session.connectContinuation
        session.connectContinuation = nil
        continuation?.resume(throwing: DeviceBLEError.cancelled)
    }

    private func finishDiscovery(_ session: Session) {
        let kind = session.device.kind
        let preferredNotify: String
        switch kind {
        case .bms:
            if let brand = session.device.bmsBrand {
                // 各品牌固定通道优先；蚂蚁仍走用户可选通道
                preferredNotify = brand == .ant ? bmsChannel.notifyID : brand.notifyID
            } else {
                preferredNotify = bmsChannel.notifyID
            }
        case .shilanLight: preferredNotify = "FFF1"
        case .charger: preferredNotify = "FFE1"
        case .chargerBenfu:
            // 本富充电器：FF01/FFF0 服务 FF11 实时数据通知
            preferredNotify = "FF11"
        case .dianjingMeter: preferredNotify = "FF02"
        case .lamp:
            switch lampTransport(session) {
            case .gattFFF0: preferredNotify = "FFF1"
            case .compact: preferredNotify = "FFE1"
            case .gatt2760: preferredNotify = "00002760-08C2-11E1-9073-0E8AC72E0002"
            default: preferredNotify = "FFE2"
            }
        case .meterZX:
            // zx 计量模块：动态发现，常见 FFE1 通知 / FFE2 写入，找不到走通用兜底
            preferredNotify = "FFE1"
        case .meterBlueBabe:
            // 蓝宝计量模块：FFE0 服务 / FFE1 通知 / FFE2 写入
            preferredNotify = "FFE1"
        case .meterDL:
            // 电岭计量：真机实锤只有 FFE1 写 / FFE2 通知有响应（AE01/AE02 同服务但设备不回话）。
            // 不能兜底随机挑：服务里 AE02 也是通知特征，字典无序遍历会随机选中 AE02 导致设备静默。
            preferredNotify = "FFE2"
        case .meterLuXing:
            // 陆行计量：与蓝宝同组 FFE0 服务 / FFE1 通知 / FFE2 写入（carwithin 实锤）
            preferredNotify = "FFE1"
        case .meterSuniu:
            // 速牛计量：FFE0 服务 / FFE1 通知 / FFE2 写入（官方小程序实锤）
            preferredNotify = "FFE1"
        case .dashcam:
            // 记录仪是 WiFi 设备，不会经蓝牙扫描连上；仅补穷举分支
            preferredNotify = "FFE1"
        }
        // 优先 UUID 必须真能通知。电岭的 FFE1 经常只可写，硬订阅会得到
        // “The request is not supported.”
        let canNotify: (CBCharacteristic) -> Bool = {
            $0.properties.contains(.notify) || $0.properties.contains(.indicate)
        }
        let preferredChar = session.characteristics[preferredNotify]
        guard let notify = (preferredChar.flatMap { canNotify($0) ? $0 : nil })
                ?? session.characteristics.values.first(where: canNotify) else {
            failConnect(session, DeviceBLEError.characteristicMissing)
            log("特征不匹配：需要可通知的特征（优先 \(preferredNotify)）")
            return
        }
        session.activeNotify = notify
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
            if session.connectContinuation != nil { self.failConnect(session, DeviceBLEError.timeout) }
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

    private func lampTransport(_ session: Session) -> LampTransport? {
        if let transport = session.device.lampTransport { return transport }
        return LampTransport.detect(name: session.device.name)
    }

    /// 灯具认证状态推送（GAUT/NAUT）代收取回：连接期 FFE2 的 ASCII 推送先于
    /// 详情页 handler 注册到达，此前被丢弃 → 灯具页只能显示「可能 GAUT」的猜测。
    /// 返回本会话内最近一次推送（nil=本连接未收到过认证状态推送）。
    @MainActor
    func lampAuthPush(for kind: DeviceKind) -> String? {
        sessionByKind[kind]?.lampAuthPush
    }

    /// 第一次连接：等 iOS 自动 MTU 交换结束，再补订通知。交换期间模块会复位。
    private func stabilizeLampLink(_ session: Session) {
        let baseline = session.peripheral.maximumWriteValueLength(for: .withoutResponse)
        session.mtuBaseline = baseline
        session.mtuChecks = 0
        log("速牛灯具 通知已订阅，可写 \(baseline) 字节，等待链路稳定")
        if baseline > 20 {
            // 重连：系统沿用上次 MTU，不会再交换，模块不会因此复位
            resubscribeLamp(session)
            return
        }
        scheduleLampMtuPoll(session)
    }

    private func scheduleLampMtuPoll(_ session: Session) {
        let item = DispatchWorkItem { [weak self, weak session] in
            guard let self, let session else { return }
            self.pollLampMtu(session)
        }
        session.linkStabilize = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    private func pollLampMtu(_ session: Session) {
        guard session.connectContinuation != nil,
              session.peripheral.state == .connected,
              !session.lampResubscribed else { return }
        let now = session.peripheral.maximumWriteValueLength(for: .withoutResponse)
        session.mtuChecks += 1
        if now != session.mtuBaseline && now > 0 {
            log("速牛灯具 MTU 可写 \(session.mtuBaseline) → \(now) 字节，补订通知")
            session.mtuBaseline = now
            let item = DispatchWorkItem { [weak self, weak session] in
                guard let self, let session else { return }
                guard session.connectContinuation != nil, !session.lampResubscribed else { return }
                let again = session.peripheral.maximumWriteValueLength(for: .withoutResponse)
                if again > 0 { session.mtuBaseline = again }
                self.resubscribeLamp(session)
            }
            session.linkStabilize = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: item)
            return
        }
        if session.mtuChecks >= 6 {
            log("速牛灯具 MTU 保持 \(now) 字节，补订通知")
            resubscribeLamp(session)
            return
        }
        scheduleLampMtuPoll(session)
    }

    private func resubscribeLamp(_ session: Session) {
        guard session.connectContinuation != nil, !session.lampResubscribed else { return }
        session.lampResubscribed = true
        session.lampResubscribeAcked = false
        session.linkStabilize?.cancel()
        session.linkStabilize = nil
        guard let notify = session.activeNotify, session.peripheral.state == .connected else { return }
        // 关键：MTU 交换复位模块后，远端 CCCD 已作废，但 iOS 本地 isNotifying 可能仍是 true，
        // 直接 setNotifyValue(true) 会被 iOS 判为「无变化」不重发 CCCD、也不回调 → 订阅实际未重建。
        // 先关再开，强制 iOS 重写 CCCD，拿到真实回执才算补订成功。
        if notify.isNotifying {
            session.peripheral.setNotifyValue(false, for: notify)
        }
        session.peripheral.setNotifyValue(true, for: notify)
        let item = DispatchWorkItem { [weak self, weak session] in
            guard let self, let session else { return }
            guard session.connectContinuation != nil else { return }
            // 已收到设备成功回执（didUpdateNotificationStateFor 置 acked）则正常放行，无需重连
            guard !session.lampResubscribeAcked else { return }
            // 补订通知在窗口内没收到设备成功回执：透传模块复位后可能静默吞掉 setNotifyValue，
            // 此时通知订阅已作废，灯具收不到后续无响应写 →「调不了」。
            // 不盲放行，主动断开并交给自动重连（重连走 MTU 缓存、模块不复位，订阅可靠建立）。
            self.log("速牛灯具 补订通知未获设备确认，主动重连以重建订阅")
            session.linkStabilize = nil
            let cont = session.connectContinuation
            session.connectContinuation = nil
            cont?.resume(throwing: DeviceBLEError.notConnected)
            self.publishState()
            if session.autoReconnect, session.peripheral.state != .disconnected {
                self.central?.cancelPeripheralConnection(session.peripheral)
            }
        }
        session.linkStabilize = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: item)
    }

    private func activeWriteCharacteristic(_ session: Session) -> CBCharacteristic? {
        let preferred: String
        switch session.device.kind {
        case .bms:
            if let brand = session.device.bmsBrand, brand != .ant {
                preferred = brand.writeID
            } else {
                preferred = bmsChannel.writeID
            }
        case .shilanLight: preferred = "FFF2"
        case .charger: preferred = "FFE1"
        case .chargerBenfu:
            // 本富充电器默认写 FF02 服务的 FF22（充电配置）；其余命令由 store 定向写各特征
            preferred = "FF22"
        case .dianjingMeter: preferred = "FF01"
        case .lamp:
            switch lampTransport(session) {
            case .gattFFF0: preferred = "FFF2"
            case .gatt2760: preferred = "00002760-08C2-11E1-9073-0E8AC72E0001"
            default: preferred = "FFE1"
            }
        case .meterZX:
            preferred = "FFE2"
        case .meterBlueBabe:
            preferred = "FFE2"
        case .meterDL:
            // 电岭计量：写 FFE1（真机实锤），不在场才退回第一个可写特征
            if let exact = session.characteristics["FFE1"], !exact.properties.isEmpty { return exact }
            if let notify = session.activeNotify, let chars = notify.service?.characteristics {
                let writable = chars.filter {
                    $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse)
                }
                if let first = writable.first { return first }
            }
            preferred = "FFE1"
        case .meterLuXing:
            // 陆行计量：与蓝宝同组，写 FFE2
            preferred = "FFE2"
        case .meterSuniu:
            // 速牛计量：官方小程序写 FFE2 / 订阅 FFE1
            preferred = "FFE2"
        case .dashcam:
            // 记录仪是 WiFi 设备，不会经蓝牙扫描连上；仅补穷举分支
            preferred = "FFE1"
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
        return tags.isEmpty ? "-" : tags
    }

    // MARK: - BMS 通道

    @MainActor
    func selectBMSChannel(_ channel: BMSChannel) async throws {
        guard let session = sessionByKind[.bms], session.peripheral.state == .connected else {
            throw DeviceBLEError.notConnected
        }
        if let old = session.activeNotify, old.uuid.uuidString.uppercased() != channel.notifyID {
            session.peripheral.setNotifyValue(false, for: old)
        }
        guard let notify = session.characteristics[channel.notifyID] else {
            throw DeviceBLEError.characteristicMissing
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

    // MARK: - 写入

    func write(_ data: Data, kind: DeviceKind, useResponse: Bool = false, includePayloadInLog: Bool = true) async throws {
        guard let session = sessionByKind[kind], session.peripheral.state == .connected else {
            throw DeviceBLEError.notConnected
        }
        guard let characteristic = activeWriteCharacteristic(session) else {
            throw DeviceBLEError.characteristicMissing
        }
        try await enqueueWrite(data, kind: kind, session: session, characteristic: characteristic,
                               useResponse: useResponse, includePayloadInLog: includePayloadInLog)
    }

    /// 定向写：本富充电器等多特征协议按命令字写不同特征（FF22/FF14/FF18/FF29/FF13/FF23/FF40）
    func write(_ data: Data, kind: DeviceKind, characteristicID: String, useResponse: Bool = false) async throws {
        guard let session = sessionByKind[kind], session.peripheral.state == .connected else {
            throw DeviceBLEError.notConnected
        }
        guard let characteristic = characteristic(session, id: characteristicID) else {
            throw DeviceBLEError.characteristicMissing
        }
        try await enqueueWrite(data, kind: kind, session: session, characteristic: characteristic, useResponse: useResponse)
    }

    /// 会话内按短特征键找特征
    private func characteristic(_ session: Session, id: String) -> CBCharacteristic? {
        let key = id.uppercased()
        return session.characteristics[key]
            ?? session.characteristics.values.first { Self.shortUUIDKey($0.uuid) == key }
    }

    /// 定向读：读特征（read 属性走 readValue，只通知的特征走订阅等下一帧）。
    /// 本富 FF12/FF14/FF25/FF29/FF19 应答都从各特征自身的值更新回来。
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
                // 已在通知中的特征：等下一帧自然到达
            } else {
                failCharWaiter(deviceID: deviceID, charKey: charKey, waiter: waiter, error: DeviceBLEError.characteristicMissing)
            }
        }
    }

    /// 补充订阅通知特征（FF11 之外，如本富 FF13 校准通知）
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
            session.peripheral.setNotifyValue(enabled, for: char)
        }
    }

    /// 写入公共尾部：组装写类型并入串行队列（旧 write 与定向 write 共用）
    private func enqueueWrite(_ data: Data, kind: DeviceKind, session: Session, characteristic: CBCharacteristic, useResponse: Bool, includePayloadInLog: Bool = true) async throws {
        // UQ/紧凑（含极核 AE4/5 前位置灯，广播名 KVNWC）只吃无应答写。
        // 第一次发现服务时 properties 可能是空的，若因此改成带应答写，
        // 栈会回成功但模块不转发，表现就是第一次连接怎么发都没反应。
        let lampTransparent: Bool = {
            guard kind == .lamp else { return false }
            switch lampTransport(session) {
            case .uq, .compact: return true
            default: return false
            }
        }()
        let useResponseFinal: Bool
        if lampTransparent && (characteristic.properties.isEmpty || characteristic.properties.contains(.writeWithoutResponse)) {
            useResponseFinal = false
        } else {
            useResponseFinal = useResponse || !characteristic.properties.contains(.writeWithoutResponse)
        }
        let type: CBCharacteristicWriteType = useResponseFinal ? .withResponse : .withoutResponse
        let description = "\(kind.shortTitle) \(Self.shortUUIDKey(characteristic.uuid)) 发送 \(data.count) 字节"
        if includePayloadInLog {
            log("\(description)：\(data.map { String(format: "%02X", $0) }.joined())")
        } else {
            log(description)
        }
        // 入队串行下发：任何时刻一条会话只有一个在途写入，didWriteValueFor 不会错配
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let item = PendingWrite(data: data, characteristic: characteristic,
                                    type: type, continuation: continuation)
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
        if item.type == .withoutResponse && !session.peripheral.canSendWriteWithoutResponse {
            session.holdWithoutResponse = true
            scheduleWriteTimeout(session, item)
            return
        }
        session.holdWithoutResponse = false
        // maximumWriteValueLength 已是单次可写字节数，不要再减 3。
        // 第一次连接在 MTU 交换前它可能偏大，但灯具帧都短于默认 20 字节，按回报值封顶即可。
        let reported = session.peripheral.maximumWriteValueLength(for: item.type)
        let maxLength = reported > 0 ? min(reported, 512) : 20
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
        session.holdWithoutResponse = false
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
            // 只自动重连 2 次；失败即停，不再后台反复试。
            // 记忆不删：下次启动仍会回连，设备页点「上次连接」名称也能手动重连。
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
            // 次数用尽：关掉重连标记，防止后续 didDisconnect 再拉起循环
            if let current = self.sessionByKind[device.kind] {
                current.autoReconnect = false
                current.reconnectTask?.cancel()
                current.reconnectTask = nil
            }
            self.log("\(device.kind.shortTitle) 自动重连 2 次失败，已停止（记忆保留）")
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
        if central.state != .poweredOn {
            setLastError(DeviceBLEError.bluetoothOff.localizedDescription)
            stopScan()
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
                    // 未识别设备也缓存外设：用户在扫描列表手动选类型后可直接连接
                    cbPeripherals[peripheral.identifier] = peripheral
                    if let mfrData { mfrDataByID[peripheral.identifier] = mfrData }
                    // 首次见到才落日志；后续 RSSI 更新合并进下一拍落库，不再逐条发布
                    if discovery.registerUnrecognized(id: peripheral.identifier, name: trimmed, rssi: RSSI.intValue) {
                        log("广播未识别（已过滤）：\(trimmed)（\(RSSI.intValue) dBm）")
                    }
                }
            }
            return
        }
        if kind == .meterDL, name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            name = "电岭计量"
        }
        guard scanKinds.contains(kind) else {
            log("\(kind.shortTitle) 不在当前筛选范围，已隐藏：\(name)")
            return
        }

        cbPeripherals[peripheral.identifier] = peripheral
        if let mfrData { mfrDataByID[peripheral.identifier] = mfrData }
        let device = BLEDevice(
            id: peripheral.identifier,
            name: name,
            rssi: RSSI.intValue,
            kind: kind,
            bmsBrand: kind == .bms ? BMSBrand.detect(name: name, manufacturerData: mfrData, serviceUUIDs: services) : nil,
            lampTransport: kind == .lamp ? LampTransport.detect(name: name) : nil
        )
        // 落库走 discovery（工作副本合并 0.5s 一拍、单次赋值发布）；首次发现才落日志
        if discovery.register(device) {
            log("发现 \(device.kind.shortTitle)：\(device.displayName)（\(device.rssi) dBm）")
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard let session = session(for: peripheral) else { return }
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
        guard let session = session(for: peripheral) else { return }
        failConnect(session, error ?? DeviceBLEError.notConnected)
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        guard let session = session(for: peripheral) else { return }
        let wasConnected = session.connectionState == .connected
        session.connectionState = .disconnected
        session.linkStabilize?.cancel()
        session.linkStabilize = nil
        session.holdWithoutResponse = false
        session.characteristics = [:]
        session.activeNotify = nil
        failConnect(session, DeviceBLEError.notConnected)
        publishState()
        if wasConnected {
            log("\(session.device.kind.shortTitle) 断开\(error.map { "：\($0.localizedDescription)" } ?? "")")
        }
        // scheduleReconnect 内部看 session.autoReconnect：连接超时主动放弃时
        // 已把该标记关掉（见 connectCore 的超时 WorkItem），不会进重连循环
        scheduleReconnect(session)
    }
}

// MARK: - CBPeripheralDelegate

extension DeviceBLEManager: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let session = session(for: peripheral) else { return }
        if let error {
            failConnect(session, error)
            return
        }
        let services = peripheral.services ?? []
        guard !services.isEmpty else {
            failConnect(session, DeviceBLEError.characteristicMissing)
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
        guard let session = session(for: peripheral) else { return }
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
        guard let session = session(for: peripheral) else { return }
        guard let active = session.activeNotify, characteristic.uuid == active.uuid else { return }
        session.notifyTimeout?.cancel()
        session.notifyTimeout = nil
        let continuation = session.notifyContinuation
        session.notifyContinuation = nil
        if let error {
            // 补订是在模块复位后的第二次订阅。失败说明通知订阅没能重新建立，
            // 灯具收不到后续无响应写 → 前位置灯会「调不了」。
            // 不盲放行：主动断开并交给自动重连（重连走 MTU 缓存、模块不复位，订阅可靠建立）。
            if session.lampResubscribed, session.connectContinuation != nil {
                log("速牛灯具 补订通知失败，主动重连：\(error.localizedDescription)")
                session.linkStabilize?.cancel()
                session.linkStabilize = nil
                let cont = session.connectContinuation
                session.connectContinuation = nil
                cont?.resume(throwing: error)
                publishState()
                if session.autoReconnect, session.peripheral.state != .disconnected {
                    central?.cancelPeripheralConnection(session.peripheral)
                }
                continuation?.resume(throwing: error)
                return
            }
            setLastError(error.localizedDescription)
            if session.connectContinuation != nil { failConnect(session, error) }
            continuation?.resume(throwing: error)
            return
        }
        // 订阅结果显式落日志：ACK 写入但收不到通知时，先看这行
        log("\(session.device.kind.shortTitle) 订阅\(characteristic.isNotifying ? "成功" : "已关闭") \(Self.shortUUIDKey(characteristic.uuid))")
        // 极核 AE4/5 前位置灯这类透传模块：iOS 第一次连接会在订阅通知之后才做 MTU 交换，
        // 交换时模块复位、刚写上的 CCCD 作废，之后的无应答写到不了灯控。
        // 重连时系统沿用缓存 MTU、不再交换，所以必须重连一次才正常。
        // 这里等可写长度稳定（或确认已经是缓存 MTU）后再补订一次通知，才算连接就绪。
        if session.device.kind == .lamp,
           characteristic.isNotifying,
           session.connectContinuation != nil,
           !session.lampResubscribed,
           !session.lampMtuWaitStarted {
            session.lampMtuWaitStarted = true
            continuation?.resume()
            stabilizeLampLink(session)
            return
        }
        if characteristic.isNotifying, session.connectContinuation != nil {
            // 补订成功回执：透传模块已确认订阅，前位置灯后续无响应写可正常送达
            if session.lampResubscribed { session.lampResubscribeAcked = true }
            session.linkStabilize?.cancel()
            session.linkStabilize = nil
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
        if let error {
            log("通知错误：\(error.localizedDescription)")
            return
        }
        guard let data = characteristic.value else { return }
        guard let session = session(for: peripheral) else { return }
        let kind = session.device.kind
        let charKey = Self.shortUUIDKey(characteristic.uuid)
        // 灯具认证状态推送代收：GAUT/NAUT 在订阅完成后立刻到达，此时详情页
        // handler 多半还没注册，必须在这里先落档，进详情页才能看到实锤
        if kind == .lamp, let text = String(data: data, encoding: .ascii) {
            if text.contains("GAUT") { session.lampAuthPush = "GAUT" }
            else if text.contains("NAUT") { session.lampAuthPush = "NAUT" }
        }
        // 收包诊断（每 kind 限 1 条/秒，防刷屏）：设备 ACK 写入却不回数据时，
        // 这行能区分「根本没通知」vs「通知到了但被解析层忽略」
        let now = Date()
        if now.timeIntervalSince(lastRXLogAt[kind] ?? .distantPast) > 1 {
            lastRXLogAt[kind] = now
            let description = "\(kind.shortTitle) \(charKey) 收到 \(data.count) 字节"
            // 充电机设置块与写入回显可能携带权限密码，通知可能分片。
            if kind == .charger {
                log(description)
            } else {
                log("\(description)：\(data.map { String(format: "%02X", $0) }.joined())")
            }
        }
        // 特征级读回等待者优先（readValue(kind:characteristicID:) 的续体）
        resumeCharWaiter(deviceID: session.device.id, charKey: charKey, data: data)
        for entry in dataHandlers.values where entry.kind == kind && (entry.charFilter == nil || entry.charFilter == charKey) {
            entry.handler(data)
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard let session = session(for: peripheral), session.holdWithoutResponse,
              let item = session.currentWrite, !item.finished else { return }
        session.holdWithoutResponse = false
        writeNextChunk(session, item)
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
