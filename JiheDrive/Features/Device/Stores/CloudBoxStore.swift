import Foundation
import Combine
import CoreBluetooth

// MARK: - 云盒远程（4G BLE 网关）配置

/// 云盒远程链路配置（UserDefaults 存储；密钥即服务端 HOST_TOKEN）
enum CloudBoxConfig {
    static let defaultEndpoint = "ws://iot.chenyulong.cn:8222"
    static let defaultToken = "dev-token"
    static let enabledKey = "cloudbox.enabled"
    static let endpointKey = "cloudbox.endpoint"
    static let tokenKey = "cloudbox.token"

    static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    static var endpoint: String {
        let raw = (UserDefaults.standard.string(forKey: endpointKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? defaultEndpoint : raw
    }

    static var token: String {
        let raw = (UserDefaults.standard.string(forKey: tokenKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? defaultToken : raw
    }

    /// ws 地址推 HTTP 基址（拉设备档案用）
    static var httpBase: String {
        var base = endpoint
        if base.lowercased().hasPrefix("wss://") {
            base = "https://" + String(base.dropFirst(6))
        } else if base.lowercased().hasPrefix("ws://") {
            base = "http://" + String(base.dropFirst(5))
        }
        while base.hasSuffix("/") { base.removeLast() }
        return base
    }

    /// 常见设备特征兜底（服务器档案缺失时 dev.connect 仍能带全连接参数）
    static func profile(forKind kind: String) -> (service: String, notify: String, write: String) {
        switch kind.lowercased() {
        case "charger":
            return (
                "0000FFE0-0000-1000-8000-00805F9B34FB",
                "0000FFE1-0000-1000-8000-00805F9B34FB",
                "0000FFE1-0000-1000-8000-00805F9B34FB"
            )
        case "chargerbenfu":
            return ("FF01", "FF11", "")
        case "meterzx", "meterbluebabe", "meterluxing":
            return ("FFE0", "FFE1", "FFE2")
        case "meterdl":
            return ("FFE0", "FFE2", "FFE1")
        case "metersuniu":
            // 速牛计量：与 zx 同族 FFE0 服务 / FFE1 通知 / FFE2 写入（DeviceBLEManager:842 实锤）
            return ("FFE0", "FFE1", "FFE2")
        default:
            return ("", "", "")
        }
    }

    /// 空格分隔 / 紧凑十六进制串 → 字节（非法字符整串拒绝）
    static func bytes(fromHex text: String) -> [UInt8] {
        let clean = text
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .uppercased()
        guard !clean.isEmpty, clean.count % 2 == 0 else { return [] }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(clean.count / 2)
        var index = clean.startIndex
        while index < clean.endIndex {
            let next = clean.index(index, offsetBy: 2)
            guard let value = UInt8(clean[index..<next], radix: 16) else { return [] }
            bytes.append(value)
            index = next
        }
        return bytes
    }
}

// MARK: - 云盒模型

/// 云盒网关状态（服务端 gateway_status / host_welcome.gateways 条目）
struct CloudBoxGateway: Identifiable, Equatable {
    let gwId: String
    var fwVer = ""
    var gattOps = false
    var scanWhileConnected = false
    var polls = false
    var sessionID: Int?
    var connectID: Int?
    var service: String?
    var notifyChar: String?
    var writeChar: String?
    var online = false
    var connectedDev = ""
    var bleState = ""
    var bleDevId = ""
    var bleKind = ""
    var bleMac = ""
    var bleName = ""
    var csq: Int?

    var id: String { gwId }

    init?(item: [String: Any]) {
        guard let gwId = item["gwId"] as? String, !gwId.isEmpty else { return nil }
        self.gwId = gwId
        fwVer = item["fwVer"] as? String ?? ""
        gattOps = item["gattOps"] as? Bool ?? false
        scanWhileConnected = item["scanWhileConnected"] as? Bool ?? false
        if let flag = item["online"] as? Bool {
            online = flag
        } else if let num = item["online"] as? NSNumber {
            online = num.boolValue
        }
        connectedDev = item["connectedDev"] as? String ?? ""
        if let ble = item["ble"] as? [String: Any] {
            bleState = ble["state"] as? String ?? ""
            polls = ble["poll"] as? Bool ?? false
            sessionID = ble["sessionId"] as? Int
            connectID = ble["connectId"] as? Int
            service = ble["service"] as? String
            notifyChar = ble["notifyChar"] as? String
            writeChar = ble["writeChar"] as? String
            bleDevId = ble["devId"] as? String ?? ""
            bleKind = ble["kind"] as? String ?? ""
            bleMac = ble["mac"] as? String ?? ""
            bleName = ble["name"] as? String ?? ""
        }
        if let dev = item["dev"] as? [String: Any] {
            if bleName.isEmpty { bleName = dev["name"] as? String ?? "" }
            if bleKind.isEmpty { bleKind = dev["kind"] as? String ?? "" }
            if bleMac.isEmpty { bleMac = dev["mac"] as? String ?? "" }
        }
        if let num = item["csq"] as? NSNumber { csq = num.intValue }
    }
}

/// 云盒可操作的远程设备（服务器档案或网关当前连接设备）
struct CloudBoxDevice: Identifiable, Equatable, Hashable, Codable {
    /// 固件侧 devId（档案为 DEV<id>，码表兜底为 MAC）
    let devId: String
    let name: String
    let mac: String
    /// 协议类型（DeviceKind.rawValue：charger / bms / meterZX …）
    let kind: String
    let service: String
    let notifyChar: String
    let writeChar: String

    var id: String { mac.isEmpty ? devId : mac.lowercased() }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return mac.isEmpty ? devId : mac
    }

    var deviceKind: DeviceKind? { DeviceKind.allCases.first { $0.rawValue.lowercased() == kind.lowercased() } }

    var title: String {
        if let deviceKind { return deviceKind.title }
        return kind.isEmpty ? "未知设备" : kind
    }
}

struct CloudBoxScanDevice: Identifiable {
    let mac: String
    let name: String
    let signal: Int?
    let kind: DeviceKind?
    /// 厂商广播数据类型码直接判出的类型（有它时最权威：1388=保护板 / 1390=充电机）
    let manufacturerKind: DeviceKind?

    var id: String { mac.lowercased() }
    var displayName: String { name.isEmpty ? "未命名设备" : name }

    init?(item: [String: Any]) {
        guard let mac = item["mac"] as? String, !mac.isEmpty else { return nil }
        self.mac = mac
        name = (item["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        signal = item["rssi"] as? Int
        let services = (item["svcUuids"] as? [String] ?? []).compactMap { value -> CBUUID? in
            if UUID(uuidString: value) != nil || ([4, 8].contains(value.count) && UInt32(value, radix: 16) != nil) {
                return CBUUID(string: value)
            }
            return nil
        }
        // 新固件在扫描结果里附带厂商广播数据（mfr hex）：蚂蚁系 1388=保护板 / 1390=充电机
        // 只有厂商数据才能准确区分 ANT 前缀的保护板与充电机，旧固件没有这个字段则退回名字启发式
        let mfrHex = (item["mfr"] as? String)
            ?? (item["mfrData"] as? String)
            ?? (item["manufacturerData"] as? String)
            ?? ""
        let mfrBytes: [UInt8] = mfrHex.isEmpty ? [] : CloudBoxConfig.bytes(fromHex: mfrHex)
        let manufacturerData: Data? = mfrBytes.isEmpty ? nil : Data(mfrBytes)
        manufacturerKind = DeviceKind.classify(manufacturerData: manufacturerData)
        let advertisedKind = (item["kind"] as? String).flatMap(DeviceKind.init(rawValue:))
        kind = advertisedKind ?? DeviceKind.classify(name: name, serviceUUIDs: services, manufacturerData: manufacturerData)
    }

    func device(as kind: DeviceKind) -> CloudBoxDevice {
        let profile = CloudBoxConfig.profile(forKind: kind.rawValue)
        return CloudBoxDevice(devId: mac, name: name, mac: mac, kind: kind.rawValue,
                              service: profile.service, notifyChar: profile.notify, writeChar: profile.write)
    }
}

// MARK: - 设置帧记忆规则

/// 只有「持久参数写入帧」才允许记忆、重连后自动重放。
/// 认证、控制（开关机/临时调压调流）、复位、校准等临时写帧一律不记——哪怕误走上报通道也会在这里被拦下。
/// 新协议接入：在 `isPersistentWrite` 里按帧格式登记该协议的写参数特征；未登记的设备类型默认不记。
enum SettingMemoryPolicy {
    static func isPersistentWrite(_ frame: Data, kind: DeviceKind?) -> Bool {
        let bytes = [UInt8](frame)
        switch kind {
        case .charger:
            // 充电机：7E <addr> 22 <regLE2> … CRC LE AA55；只有 func 22 写参数算持久设置
            // func 23 密码认证 / func 51 控制（含调压调流）是临时帧
            guard bytes.count >= 11, bytes[0] == 0x7E else { return false }
            return bytes[2] == ChargerCommandConfig.writeFunc
                && bytes[bytes.count - 2] == 0xAA && bytes[bytes.count - 1] == 0x55
        default:
            return false
        }
    }
}

// MARK: - 云盒远程 Store

/// 通过 WebSocket 登录 iot 服务端（信封协议 v1），经 4G 云盒远程连接 BLE 设备：
/// 登录远程服务后只维持一台选定设备的会话。网关转发原始设备帧，协议解析在 App 内完成。
@MainActor
final class CloudBoxStore: ObservableObject {
    static let shared = CloudBoxStore()

    // 链路状态
    @Published private(set) var isLoggedIn = false
    @Published private(set) var isConnecting = false
    @Published private(set) var gateways: [CloudBoxGateway] = []
    @Published private(set) var archiveDevices: [CloudBoxDevice] = []
    @Published private(set) var lastError: String?
    @Published private(set) var logs: [String] = []
    @Published private(set) var isScanning = false
    @Published private(set) var scannedDevices: [CloudBoxScanDevice] = []
    @Published private(set) var scanFeedback: String?
    private var scanID: Int?
    private var scanTimeout: Task<Void, Never>?
    private var scanGatewayID: String?
    private var preferredGatewayID: String?
    private struct ConnectionRequest {
        let id: Int
        let gatewayID: String
        let device: CloudBoxDevice
        let requiresAcknowledgement: Bool
        var wasInterrupted = false
    }
    private var connectionRequest: ConnectionRequest?
    var connectingDevice: CloudBoxDevice? { connectionRequest?.device }

    var recoveringDeviceConnection: Bool {
        guard let request = connectionRequest else { return false }
        return !isLoggedIn || !gateways.contains { $0.id == request.gatewayID && $0.online }
    }
    @Published private(set) var activeDevice: CloudBoxDevice?
    @Published private(set) var deviceConnected = false
    @Published private(set) var deviceConnecting = false
    @Published private(set) var chargerRealtime: ChargerRealtime?
    @Published private(set) var benfuRealtime: BenfuCharger.Realtime?
    @Published private(set) var zxRealtime: ZxMeterSnapshot?
    let remoteSuniuStore = SuniuMeterStore()
    // 表2 来得较慢。允许同一云盒、同一设备恢复配置，实时帧仍按 BLE 会话隔离。
    private var remoteSuniuIdentity: (gatewayID: String, deviceID: String)?
    private var lastSuniuSequence: Int?
    private var zxBuffer: [UInt8] = []
    private(set) var lastRealtimeAt: Date?
    private var activeGatewayID: String?
    private var connectTimeout: Task<Void, Never>?
    private(set) var activeSessionID: Int?
    /// 帧统计仅云盒详情页消费（实时区已包 TimelineView 1s 重绘）；保持普通字段避免每帧
    /// objectWillChange 打到全部观察者（发热治理，同 ScanMonitor 注释踩过的坑）
    private(set) var lastFrameAt: Date?
    private(set) var frameCount = 0
    private(set) var rawFrames: [String] = []
    @Published private(set) var lastStatus: String?
    @Published private(set) var lastCmdResult: String?

    typealias DeviceFrame = (deviceID: String, characteristic: String?, bytes: Data)
    private let frameSubject = PassthroughSubject<DeviceFrame, Never>()
    var deviceFrames: AnyPublisher<DeviceFrame, Never> {
        frameSubject.eraseToAnyPublisher()
    }
    private var detailDeviceID: String?
    private var pendingGatt: [String: CheckedContinuation<Data, Error>] = [:]
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var recvTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var loginTimeout: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    /// 网关固件已接管本地轮询（dev.connected 的 poll 字段）：App 不再重复下发轮询帧
    private var gatewayPolls = false
    private var chargerDecoder = ChargerFrameDecoder()
    private var wantConnected = false
    private var reconnectAttempt = 0
    var currentGateway: CloudBoxGateway? {
        if let id = preferredGatewayID ?? activeGatewayID,
           let active = gateways.first(where: { $0.id == id }), active.online {
            return active
        }
        return gateways.first(where: { $0.online })
            ?? activeGatewayID.flatMap { id in gateways.first { $0.id == id } }
            ?? gateways.first
    }

    var gatewayHasDevice: Bool {
        guard let gw = currentGateway, gw.online else { return false }
        return !gw.connectedDev.isEmpty || gw.bleState == "connected"
    }

    var gatewayConnectedDevice: CloudBoxDevice? {
        currentGateway.flatMap { connectedDevice(on: $0) }
    }

    var isStale: Bool {
        guard let lastRealtimeAt else { return true }
        return Date().timeIntervalSince(lastRealtimeAt) > 5
    }

    var deviceStatusText: String {
        if deviceConnecting {
            return recoveringDeviceConnection ? "正在恢复云盒连接" : "正在连接远程设备"
        }
        if !isLoggedIn {
            if isConnecting { return "正在连接远程服务" }
            return lastError ?? "远程服务未连接"
        }
        if deviceConnected {
            switch activeDevice?.deviceKind {
            case .charger, .chargerBenfu, .meterZX, .meterSuniu:
                if lastRealtimeAt == nil { return "远程已连接 · 等待数据" }
                return isStale ? "远程数据已过期" : "远程实时"
            default:
                return "远程已连接"
            }
        }
        return lastStatus ?? "远程设备未连接"
    }

    // MARK: - 连接管理

    /// 开关打开/回到设备页时调用：按需建连（不重复建）
    func ensureConnected() {
        guard CloudBoxConfig.enabled else { return }
        wantConnected = true
        guard task == nil else { return }
        openSocket()
    }

    /// 配置变更后强制重连
    func reconnect() {
        disconnect()
        guard CloudBoxConfig.enabled else { return }
        connect()
    }

    func connect() {
        guard CloudBoxConfig.enabled else { return }
        wantConnected = true
        reconnectAttempt = 0
        reconnectTask?.cancel()
        reconnectTask = nil
        guard task == nil else { return }
        openSocket()
    }

    func disconnect() {
        guard wantConnected || task != nil || activeDevice != nil else { return }
        wantConnected = false
        reconnectAttempt = 0
        reconnectTask?.cancel()
        reconnectTask = nil
        teardown()
        clearScan()
        resetDeviceLink()
        finishConnectionRequest()
        preferredGatewayID = nil
        clearRemoteSuniuConfiguration()
        gateways = []
        archiveDevices = []
        isLoggedIn = false
        isConnecting = false
        appendLog("已断开服务器")
    }

    private func openSocket() {
        guard let url = URL(string: CloudBoxConfig.endpoint) else {
            lastError = "服务器地址无效"
            return
        }
        isConnecting = true
        lastError = nil
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        let task = session.webSocketTask(with: url)
        self.session = session
        self.task = task
        task.resume()
        appendLog("连接 \(CloudBoxConfig.endpoint)")
        recvTask = Task { [weak self] in
            await self?.receiveLoop(task)
        }
        pingTask = Task { [weak self] in
            await self?.pingLoop(task)
        }
        sendObject(["type": "host.login", "data": ["token": CloudBoxConfig.token]])
        loginTimeout = Task { [weak self, weak task] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard let self, let task, !Task.isCancelled, self.task === task, !self.isLoggedIn else { return }
            self.teardown()
            self.isConnecting = false
            self.lastError = "连接网关超时，请重试。"
            if self.deviceConnecting { self.scheduleReconnect() }
        }
    }

    private func teardown() {
        loginTimeout?.cancel()
        loginTimeout = nil
        recvTask?.cancel()
        recvTask = nil
        pingTask?.cancel()
        pingTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
    }

    private func receiveLoop(_ task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                guard !Task.isCancelled, self.task === task else { return }
                handle(message)
            } catch {
                guard !Task.isCancelled, self.task === task else { return }
                handleDisconnect(error)
                return
            }
        }
    }

    private func pingLoop(_ task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard !Task.isCancelled, self.task === task else { return }
            let alive = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                task.sendPing { error in continuation.resume(returning: error == nil) }
            }
            if !alive {
                guard self.task === task else { return }
                handleDisconnect(URLError(.cannotConnectToHost))
                return
            }
        }
    }

    private func handleDisconnect(_ error: Error) {
        teardown()
        if connectionRequest != nil {
            connectionRequest?.wasInterrupted = true
        } else {
            clearScan()
        }
        isLoggedIn = false
        isConnecting = false
        resetDeviceLink()
        gateways = []
        lastError = "远程服务连接中断，正在重试"
        appendLog("连接断开：\(error.localizedDescription)")
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard wantConnected, CloudBoxConfig.enabled else { return }
        reconnectAttempt += 1
        let delay = min(16.0, pow(2.0, Double(min(reconnectAttempt, 4))))
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled, self.wantConnected, self.task == nil else { return }
            self.openSocket()
        }
    }

    private func sendObject(_ object: [String: Any]) {
        guard let task else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { [weak self, weak task] error in
            guard error != nil else { return }
            Task { @MainActor [weak self, weak task] in
                guard let self, let task, self.task === task else { return }
                self.lastError = "远程指令发送失败"
            }
        }
    }

    // MARK: - 消息分发

    private func handle(_ message: URLSessionWebSocketTask.Message) {
        let data: Data
        switch message {
        case .string(let text): data = Data(text.utf8)
        case .data(let raw): data = raw
        @unknown default: return
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return }
        let payload = object["data"] as? [String: Any] ?? [:]

        switch type {
        case "host_welcome":
            loginTimeout?.cancel()
            loginTimeout = nil
            isLoggedIn = true
            isConnecting = false
            reconnectAttempt = 0
            lastError = nil
            let list = payload["gateways"] as? [[String: Any]] ?? []
            gateways = list.compactMap { CloudBoxGateway(item: $0) }
            appendLog("已登录服务器，网关 \(gateways.count) 台")
            syncActiveDeviceState()
            refreshArchive()
        case "host_error":
            let msg = payload["msg"] as? String ?? "令牌错误"
            teardown()
            clearScan()
            finishConnectionRequest()
            resetDeviceLink()
            clearRemoteSuniuConfiguration()
            gateways = []
            lastError = "登录失败，请检查访问令牌。"
            isLoggedIn = false
            isConnecting = false
            appendLog("登录失败：\(msg)")
        case "gateway_status":
            upsertGateway(payload)
        case "scan":
            handleScan(payload)
        case "dev_data":
            handleDevData(payload)
        case "dev_history":
            handleDevHistory(payload)
        case "gatt_result":
            handleGattResult(payload)
        case "cmd_result":
            let code = (payload["code"] as? NSNumber)?.intValue ?? 0
            let reqId = (payload["reqId"] as? NSNumber)?.intValue ?? 0
            lastCmdResult = code == 0 ? "指令已送达（reqId \(reqId)）" : "指令失败 code=\(code)"
        case "gw_error":
            let msg = payload["msg"] as? String ?? "网关错误"
            let gatewayID = payload["gwId"] as? String
            let code = payload["code"] as? Int ?? object["code"] as? Int
            if let scanID, gatewayID == scanGatewayID,
               payload["scanId"] as? Int == scanID || code == 2004 {
                finishScan(code == 2004 ? "此固件需先断开设备才能扫描。" : "扫描失败：\(msg)")
            }
            if let request = connectionRequest, gatewayID == request.gatewayID,
               payload["connectId"] as? Int == request.id ||
               (payload["connectId"] == nil && (payload["mac"] as? String)?.caseInsensitiveCompare(request.device.mac) == .orderedSame) {
                finishConnectionRequest("连接失败：\(msg)")
            }
            appendLog("网关错误：\(msg)")
        case "cmd_queued":
            lastStatus = "网关离线，指令已排队"
        default:
            break
        }
    }

    private func upsertGateway(_ item: [String: Any]) {
        guard var gw = CloudBoxGateway(item: item) else { return }
        guard isLoggedIn else { return }
        let existing = gateways.first(where: { $0.id == gw.id })
        // 心跳可能省略 online / connectedDev：保留上一次的已知状态，不把在线网关误判成离线
        let onlineMissing = item["online"] == nil || item["online"] is NSNull
        if onlineMissing, let existing { gw.online = existing.online }
        if item["connectedDev"] == nil, let existing {
            gw.connectedDev = existing.connectedDev
        }
        if let index = gateways.firstIndex(where: { $0.gwId == gw.gwId }) {
            gateways[index] = gw
        } else {
            gateways.append(gw)
        }
        if isScanning, gw.id == scanGatewayID, !gw.online {
            finishScan("网关已离线，请等它上线再扫描。")
        }
        if connectionRequest?.gatewayID == gw.id, !gw.online {
            connectionRequest?.wasInterrupted = true
        }
        syncActiveDeviceState()
    }

    // MARK: - 网关蓝牙扫描

    func startScan() {
        guard !isScanning, !deviceConnecting, isLoggedIn, let gw = currentGateway, gw.online else { return }
        guard !gatewayHasDevice || gw.scanWhileConnected else {
            scanFeedback = "该云盒固件需先断开设备才能扫描。"
            return
        }
        let id = Int.random(in: 1...Int(Int32.max))
        scanID = id
        if scanGatewayID != gw.id { scannedDevices = [] }
        scanGatewayID = gw.id
        isScanning = true
        scanFeedback = nil
        sendObject(["type": "scan.start", "data": [
            "gwId": gw.id, "scanId": id, "durationMs": 5000
        ]])
        scanTimeout?.cancel()
        scanTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard let self, !Task.isCancelled, self.scanID == id else { return }
            self.finishScan("扫描超时，请重试。")
        }
    }

    private func handleScan(_ data: [String: Any]) {
        guard let scanID, data["scanId"] as? Int == scanID,
              (data["gwId"] as? String).map({ $0 == scanGatewayID }) ?? true else { return }
        var seen = Set<String>()
        let result = (data["devs"] as? [[String: Any]] ?? [])
            .compactMap(CloudBoxScanDevice.init(item:))
            .filter { seen.insert($0.id).inserted }
            .sorted { ($0.signal ?? Int.min) > ($1.signal ?? Int.min) }
        scannedDevices = result
        finishScan(result.isEmpty ? "没扫到设备。请确认设备已开机并靠近网关。" : nil)
    }

    private func finishScan(_ feedback: String?) {
        scanTimeout?.cancel()
        scanTimeout = nil
        scanID = nil
        isScanning = false
        scanFeedback = feedback
    }

    /// 本机取消扫描：不发停止指令（服务端 scan 自带 durationMs 到点结束），
    /// 只清本地扫描态并作废当前 scanId，后续迟到的 scan.result 会被忽略。
    func cancelScan() {
        guard isScanning else { return }
        finishScan(nil)
    }

    private func clearScan() {
        finishScan(nil)
        scanGatewayID = nil
        scannedDevices = []
    }

    /// 分类完全在 App 侧完成（与本地扫描同一套规则）：
    /// 厂商广播数据类型码 > 扫描结果分类（名字/服务 UUID/厂商数据）> 服务端档案兜底
    func scanKind(for result: CloudBoxScanDevice) -> DeviceKind? {
        if let manufacturerKind = result.manufacturerKind { return manufacturerKind }
        if let kind = result.kind { return kind }
        return archiveDevices.first { $0.id == result.id }?.deviceKind
    }

    func connectScannedDevice(_ result: CloudBoxScanDevice, as kind: DeviceKind) {
        guard !isScanning, !deviceConnecting, let gatewayID = scanGatewayID,
              gateways.contains(where: { $0.id == gatewayID && $0.online }) else { return }
        let archived = archiveDevices.first { $0.id == result.id && $0.deviceKind == kind }
        let target = archived ?? result.device(as: kind)
        connectDevice(target, gatewayID: gatewayID)
    }

    func disconnectGatewayDevice() {
        guard isLoggedIn, !deviceConnecting, let gw = currentGateway, gw.online, gatewayHasDevice else { return }
        var fields: [String: Any] = ["gwId": gw.id, "reason": "app"]
        let mac = connectedDevice(on: gw)?.mac ?? gw.bleMac
        if !mac.isEmpty { fields["targetMac"] = mac }
        fields["sessionId"] = gw.sessionID
        sendObject(["type": "dev.disconnect", "data": fields])
    }

    // MARK: - 设备列表（档案 + 网关心跳合并）

    func refreshArchive() {
        guard isLoggedIn, let socket = task,
              let url = URL(string: CloudBoxConfig.httpBase + "/api/ble/devices") else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        URLSession.shared.dataTask(with: request) { [weak self] data, _, error in
            guard error == nil, let data,
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = object["data"] as? [[String: Any]] else { return }
            var devices: [CloudBoxDevice] = []
            for item in items {
                let mac = (item["mac"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                guard !mac.isEmpty else { continue }
                let id = (item["id"] as? NSNumber)?.intValue ?? 0
                let name = item["name"] as? String ?? ""
                let declaredKind = item["kind"] as? String ?? ""
                let kind = declaredKind.isEmpty
                    ? DeviceKind.classify(name: name, serviceUUIDs: nil)?.rawValue ?? ""
                    : declaredKind
                let fallback = CloudBoxConfig.profile(forKind: kind)
                let rawService = item["service"] as? String ?? ""
                let rawNotify = item["notifyChar"] as? String ?? ""
                let rawWrite = item["writeChar"] as? String ?? ""
                let service = rawService.isEmpty ? fallback.service : rawService
                let notify = rawNotify.isEmpty ? fallback.notify : rawNotify
                let write = rawWrite.isEmpty ? fallback.write : rawWrite
                let devId = id > 0 ? "DEV\(id)" : mac
                devices.append(CloudBoxDevice(devId: devId, name: name, mac: mac, kind: kind,
                                              service: service, notifyChar: notify, writeChar: write))
            }
            let loadedDevices = devices
            Task { @MainActor [weak self] in
                guard let self, self.task === socket, self.isLoggedIn else { return }
                self.archiveDevices = loadedDevices
                self.syncActiveDeviceState()
            }
        }.resume()
    }

    private func connectedDevice(on gw: CloudBoxGateway) -> CloudBoxDevice? {
        guard gw.online, gw.bleState == "connected" || !gw.connectedDev.isEmpty else { return nil }
        let devID = gw.bleDevId.isEmpty ? gw.connectedDev : gw.bleDevId
        let mac = !gw.bleMac.isEmpty ? gw.bleMac : (devID.contains(":") ? devID : "")
        guard !mac.isEmpty || !devID.isEmpty else { return nil }
        let archived = archiveDevices.first { matchesDevice(devId: devID, mac: mac, device: $0) }
        let pending = connectionRequest?.device
        let requested = pending.flatMap { matchesDevice(devId: devID, mac: mac, device: $0) ? $0 : nil }
        let name = gw.bleName.isEmpty ? (requested?.name ?? archived?.name ?? "") : gw.bleName
        let kind = gw.bleKind.isEmpty
            ? (requested?.kind ?? archived?.kind ?? DeviceKind.classify(name: name, serviceUUIDs: nil)?.rawValue ?? "")
            : gw.bleKind
        let known = [requested, archived].compactMap { $0 }.first {
            $0.kind.caseInsensitiveCompare(kind) == .orderedSame
        }
        let profile = CloudBoxConfig.profile(forKind: kind)
        return CloudBoxDevice(devId: devID.isEmpty ? mac : devID, name: name,
                              mac: mac.isEmpty ? (known?.mac ?? "") : mac, kind: kind,
                              service: gw.service ?? known?.service ?? profile.service,
                              notifyChar: gw.notifyChar ?? known?.notifyChar ?? profile.notify,
                              writeChar: gw.writeChar ?? known?.writeChar ?? profile.write)
    }

    private func resetDeviceLink(nextDevice: CloudBoxDevice? = nil) {
        stopPolling()
        activeGatewayID = nil
        activeSessionID = nil
        for continuation in pendingGatt.values {
            continuation.resume(throwing: DeviceBLEError.notConnected)
        }
        pendingGatt.removeAll()
        deviceConnected = false
        chargerRealtime = nil
        benfuRealtime = nil
        zxRealtime = nil
        zxBuffer = []
        if activeDevice?.deviceKind == .meterSuniu {
            remoteSuniuStore.clearCache(preservingConfiguration: true)
        }
        lastSuniuSequence = nil
        lastRealtimeAt = nil
        lastFrameAt = nil
        frameCount = 0
        rawFrames = []
        lastCmdResult = nil
        gatewayPolls = false
        chargerDecoder = ChargerFrameDecoder()
        if activeDevice != nextDevice { activeDevice = nextDevice }
    }

    private func clearRemoteSuniuConfiguration() {
        guard remoteSuniuIdentity != nil else { return }
        remoteSuniuIdentity = nil
        remoteSuniuStore.clearCache()
    }

    private func finishConnectionRequest(_ feedback: String? = nil) {
        connectTimeout?.cancel()
        connectTimeout = nil
        connectionRequest = nil
        deviceConnecting = false
        lastStatus = feedback
        if let feedback { scanFeedback = feedback }
    }

    /// 远程轮询指令组 id：指令表本体由服务端 `data/poll-groups.json` 按组动态维护，
    /// 连接时由服务端解析成 `pollCmds + pollVersion` 随 dev.connect 下发，云盒按组存 NVS；
    /// 组版本升级后服务端再用 poll.update 热更新。App 只声明设备属于哪一组，不再内置指令帧。
    static func pollGroup(for device: CloudBoxDevice) -> String? {
        switch device.deviceKind {
        case .charger:
            return "charger"
        case .meterZX:
            return "meter.zx"
        case .bms:
            let name = device.name.isEmpty ? device.displayName : device.name
            guard let brand = BMSBrand.detect(name: name) else { return nil }
            switch brand {
            case .ant: return "bms.ant"
            case .yanyang: return "bms.yanyang"
            case .jikong: return "bms.jikong"
            case .jbd: return "bms.jbd"
            case .daly: return "bms.daly"
            }
        default:
            return nil
        }
    }

    /// 固件是否已接管轮询（新固件 dev.connected 带 poll=true）
    var gatewayPolling: Bool { gatewayPolls }

    func updateSuniuMatchCode(_ code: String, for device: CloudBoxDevice) {
        guard device.deviceKind == .meterSuniu, isConnected(to: device), let activeDevice,
              let gatewayID = activeGatewayID, let sessionID = activeSessionID else { return }
        connectDevice(activeDevice, gatewayID: gatewayID, matchCode: code, expectedSessionID: sessionID)
    }

    private func connectDevice(_ device: CloudBoxDevice, gatewayID: String,
                               matchCode: String? = nil, expectedSessionID: Int? = nil) {
        guard CloudBoxConfig.enabled, isLoggedIn, !deviceConnecting, !isScanning,
              let gw = gateways.first(where: { $0.id == gatewayID && $0.online }) else { return }
        let id = Int.random(in: 1...Int(Int32.max))
        preferredGatewayID = gw.id
        connectionRequest = ConnectionRequest(id: id, gatewayID: gw.id, device: device,
                                              requiresAcknowledgement: expectedSessionID != nil)
        deviceConnecting = true
        lastStatus = nil
        scanFeedback = nil
        lastError = nil
        var payload: [String: Any] = [
            "gwId": gw.gwId,
            "connectId": id,
            "devId": device.devId.isEmpty ? device.mac : device.devId,
            "mac": device.mac,
            "name": device.name,
            "kind": device.kind,
            "timeoutMs": 8000,
            "retry": 2
        ]
        payload["service"] = device.service
        payload["notifyChar"] = device.notifyChar
        payload["writeChar"] = device.writeChar
        // 只声明指令组；指令表由服务端按组解析下发给云盒（按组存 NVS + 版本热更新）
        if let group = Self.pollGroup(for: device) {
            payload["pollGroup"] = group
        }
        // 速牛：轮询帧内嵌匹配码（设备密码，每台不同），不能进服务端指令组库；
        // App 按当前匹配码内联 pollCmds 透传（服务端无组时原样下发，固件按 MAC 存 NVS）
        if device.deviceKind == .meterSuniu {
            let cmds = SuniuMeterStore.shared.remotePollCmds(matchCodeText: matchCode)
            if !cmds.isEmpty { payload["pollCmds"] = cmds }
            if let expectedSessionID {
                payload["updatePoll"] = true
                payload["expectedSessionId"] = expectedSessionID
            }
        }
        sendObject(["type": "dev.connect", "data": payload])
        appendLog("dev.connect \(device.displayName) \(device.mac)")
        connectTimeout?.cancel()
        connectTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 25_000_000_000)
            guard let self, !Task.isCancelled, self.connectionRequest?.id == id else { return }
            self.finishConnectionRequest(self.recoveringDeviceConnection
                                         ? "云盒连接恢复超时，请重试"
                                         : "等待设备确认超时，请重试")
        }
    }

    private func updatePolling(for device: CloudBoxDevice, gateway: CloudBoxGateway) {
        gatewayPolls = gateway.polls
        switch device.deviceKind {
        case .charger, .meterZX:
            if gatewayPolls { stopPolling() } else { startPolling() }
        case .chargerBenfu where gateway.gattOps:
            startPolling()
        default:
            stopPolling()
        }
    }

    /// 向服务端要该设备最近的数据帧：进详情页/重连后立即上屏，不用干等下一轮轮询。
    /// 只在还没有实时数据时发一次，避免每帧重复请求。
    private func requestFrameHistory() {
        guard lastRealtimeAt == nil, rawFrames.isEmpty,
              let active = activeDevice, let gwID = activeGatewayID else { return }
        var fields: [String: Any] = ["gwId": gwID, "devId": active.devId, "mac": active.mac]
        fields["sessionId"] = activeSessionID
        let object: [String: Any] = ["type": "dev.history", "data": fields]
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        Task { try? await task?.send(.string(String(decoding: data, as: UTF8.self))) }
    }

    private func acceptsDeviceEvent(_ data: [String: Any]) -> Bool {
        guard isLoggedIn, deviceConnected, let activeGatewayID,
              data["gwId"] as? String == activeGatewayID else { return false }
        return activeSessionID == nil || data["sessionId"] as? Int == activeSessionID
    }

    private func handleDevData(_ data: [String: Any]) {
        guard acceptsDeviceEvent(data), let active = activeDevice else { return }
        let devId = data["devId"] as? String ?? ""
        guard matchesDevice(devId: devId, mac: data["mac"] as? String, device: active),
              let hex = data["hex"] as? String, !hex.isEmpty else { return }
        if active.deviceKind == .meterSuniu, let sequence = data["seq"] as? Int {
            if lastSuniuSequence.map({ sequence != $0 + 1 }) ?? true {
                remoteSuniuStore.discardPartialResponse()
            }
            lastSuniuSequence = sequence
        }
        recordFrame(hex)
        ingestDevFrame(hex, characteristic: data["char"] as? String, date: Date(), device: active)
    }

    /// 服务端回放的最近数据帧（进详情页/重连后立即上屏，不用等下一轮轮询）。
    /// 只解析不标记连接成功；lastRealtimeAt 用帧自身时间，旧帧不至于把实时状态顶成假「在线」。
    private func handleDevHistory(_ data: [String: Any]) {
        guard acceptsDeviceEvent(data), let active = activeDevice else { return }
        guard matchesDevice(devId: data["devId"] as? String ?? "", mac: data["mac"] as? String, device: active) else { return }
        guard rawFrames.isEmpty, let frames = data["frames"] as? [[String: Any]], !frames.isEmpty else { return }
        appendLog("回放最近 \(frames.count) 帧数据")
        for frame in frames {
            guard let hex = frame["hex"] as? String, !hex.isEmpty else { continue }
            let date = (frame["ts"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } ?? Date()
            if rawFrames.count > 12 { rawFrames.removeFirst(rawFrames.count - 12) }
            rawFrames.append(hex)
            ingestDevFrame(hex, characteristic: frame["char"] as? String, date: date, device: active)
        }
    }

    private func ingestDevFrame(_ hex: String, characteristic rawCharacteristic: String?, date: Date, device: CloudBoxDevice) {
        let bytes = Data(CloudBoxConfig.bytes(fromHex: hex))
        guard !bytes.isEmpty else { return }
        let characteristic = Self.shortCharacteristic(rawCharacteristic)
        frameSubject.send((deviceID: device.id, characteristic: characteristic, bytes: bytes))
        switch device.deviceKind {
        case .charger:
            for frame in chargerDecoder.feed(bytes) where frame.funcCode == ChargerCommandConfig.realtimeAckFunc {
                let realtime = ChargerRealtime.parse(frame.data)
                guard realtime.parsed else { continue }
                lastRealtimeAt = date
                chargerRealtime = realtime
            }
        case .chargerBenfu:
            if characteristic == "FF11" || (characteristic == nil && currentGateway?.gattOps != true) {
                updateBenfuRealtime(bytes, at: date)
            }
        case .meterZX:
            zxBuffer.append(contentsOf: bytes)
            for frame in ZxMeterProtocol.extractFrames(from: &zxBuffer) {
                if case let .snapshot(snapshot)? = ZxMeterProtocol.parse(frame: frame) {
                    lastRealtimeAt = date
                    zxRealtime = snapshot
                }
            }
        case .meterSuniu where characteristic == nil || characteristic == "FFE1" ||
            characteristic == Self.shortCharacteristic(device.notifyChar):
            if remoteSuniuStore.feed(bytes) { lastRealtimeAt = date }
        default:
            break
        }
    }

    private func matchesDevice(devId: String, mac: String?, device: CloudBoxDevice) -> Bool {
        if let mac, !mac.isEmpty, !device.mac.isEmpty {
            return mac.caseInsensitiveCompare(device.mac) == .orderedSame
        }
        guard !devId.isEmpty else { return false }
        return devId == device.devId || devId.caseInsensitiveCompare(device.mac) == .orderedSame
    }

    private func syncActiveDeviceState() {
        guard let gateway = currentGateway, let device = connectedDevice(on: gateway) else {
            if activeDevice != nil { resetDeviceLink() }
            return
        }
        if let request = connectionRequest, request.gatewayID == gateway.id,
           matchesDevice(devId: device.devId, mac: device.mac, device: request.device),
           device.kind.caseInsensitiveCompare(request.device.kind) == .orderedSame {
            let acknowledged = gateway.connectID == request.id || !gateway.scanWhileConnected
            // 服务重连后心跳仍能确认当前设备，但可能拿不到之前的请求编号。
            let recovered = request.wasInterrupted && !request.requiresAcknowledgement
                && (gateway.connectID == nil || gateway.connectID == 0)
            if acknowledged || recovered { finishConnectionRequest() }
        }
        let changed = activeGatewayID != gateway.id || activeSessionID != gateway.sessionID
            || activeDevice?.id != device.id || activeDevice?.kind != device.kind
        if changed {
            if device.deviceKind != .meterSuniu || remoteSuniuIdentity?.gatewayID != gateway.id
                || remoteSuniuIdentity?.deviceID != device.id {
                clearRemoteSuniuConfiguration()
            }
            if device.deviceKind == .meterSuniu {
                remoteSuniuIdentity = (gateway.id, device.id)
            }
            resetDeviceLink(nextDevice: device)
        }
        activeGatewayID = gateway.id
        activeSessionID = gateway.sessionID
        if activeDevice != device { activeDevice = device }
        if !deviceConnected { deviceConnected = true }
        updatePolling(for: device, gateway: gateway)
        if changed {
            requestFrameHistory()
            appendLog("已同步云盒连接：\(device.displayName)")
        }
    }

    func isConnected(to device: CloudBoxDevice) -> Bool {
        isLoggedIn && deviceConnected && activeDevice?.id == device.id && activeDevice?.kind == device.kind
    }

    func setDetailVisible(_ visible: Bool, device: CloudBoxDevice) {
        if visible {
            detailDeviceID = device.id
        } else if detailDeviceID == device.id {
            detailDeviceID = nil
        }
    }

    func supportsGatt(for device: CloudBoxDevice) -> Bool {
        isConnected(to: device) && currentGateway?.gattOps == true
    }

    private static func shortCharacteristic(_ uuid: String?) -> String? {
        guard let uuid = uuid?.uppercased() else { return nil }
        if uuid.count == 4 { return uuid }
        if uuid.count == 36, uuid.hasPrefix("0000"), uuid.hasSuffix("-0000-1000-8000-00805F9B34FB") {
            return String(uuid.dropFirst(4).prefix(4))
        }
        return nil
    }

    private func updateBenfuRealtime(_ bytes: Data, at date: Date = Date()) {
        if let realtime = BenfuCharger.Realtime.parse(bytes) {
            lastRealtimeAt = date
            benfuRealtime = realtime
        }
    }

    func write(_ bytes: Data, to device: CloudBoxDevice, characteristic: String? = nil,
               useResponse: Bool = true) async throws {
        if characteristic != nil || supportsGatt(for: device) {
            var fields: [String: Any] = ["raw": bytes.hexString, "response": useResponse ? 1 : 0]
            if let characteristic { fields["char"] = characteristic }
            _ = try await requestGatt("dev.write", device: device, fields: fields)
            return
        }
        guard isConnected(to: device), let task, let gw = currentGateway, gw.online else {
            throw DeviceBLEError.notConnected
        }
        var payload: [String: Any] = [
            "gwId": gw.id, "targetMac": device.mac, "raw": bytes.hexString, "requireOnline": true
        ]
        payload["sessionId"] = activeSessionID
        let object: [String: Any] = ["type": "dev.write", "data": payload]
        let data = try JSONSerialization.data(withJSONObject: object)
        try await task.send(.string(String(decoding: data, as: UTF8.self)))
    }

    /// 上报「这条数据帧已在设备上执行成功，且属于持久设置」：服务端按设备档案存档 + 云盒存 NVS（不重复写设备）。
    /// 只接受 SettingMemoryPolicy 判定为持久写参数的帧；认证/控制/临时调压调流等即使误报也会被丢弃。
    /// 云盒在设备重连、切回、云盒重启后自动按序重放，App 不用再发也不需保持在线。
    func rememberSetting(_ bytes: Data, for device: CloudBoxDevice) {
        guard SettingMemoryPolicy.isPersistentWrite(bytes, kind: device.deviceKind) else {
            appendLog("忽略设置记忆：非持久参数帧（\(device.kind)）")
            return
        }
        guard isConnected(to: device), let task, let gw = currentGateway, gw.online else { return }
        var payload: [String: Any] = ["gwId": gw.id, "targetMac": device.mac, "raw": bytes.hexString]
        payload["sessionId"] = activeSessionID
        let object: [String: Any] = ["type": "dev.setting", "data": payload]
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        Task { try? await task.send(.string(String(decoding: data, as: UTF8.self))) }
    }

    func read(_ characteristic: String, from device: CloudBoxDevice) async throws -> Data {
        let sessionID = activeSessionID
        let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let subscription = deviceFrames.sink { frame in
            if frame.deviceID == device.id, frame.characteristic == characteristic {
                continuation.yield(frame.bytes)
            }
        }
        defer {
            subscription.cancel()
            continuation.finish()
        }
        do {
            return try await requestGatt("dev.read", device: device, fields: ["char": characteristic])
        } catch RemoteGattError.notificationRead {
            return try await withThrowingTaskGroup(of: Data.self) { group in
                group.addTask {
                    for await frame in stream { return frame }
                    throw CancellationError()
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: 3_000_000_000)
                    throw DeviceBLEError.timeout
                }
                defer { group.cancelAll() }
                guard let frame = try await group.next(), isConnected(to: device), activeSessionID == sessionID else {
                    throw DeviceBLEError.notConnected
                }
                return frame
            }
        }
    }

    func subscribe(_ characteristic: String, on device: CloudBoxDevice) async throws {
        _ = try await requestGatt("dev.subscribe", device: device, fields: ["char": characteristic])
    }

    private func requestGatt(_ type: String, device: CloudBoxDevice,
                             fields: [String: Any]) async throws -> Data {
        guard isConnected(to: device), let task, let gw = currentGateway, gw.online else {
            throw DeviceBLEError.notConnected
        }
        guard gw.gattOps else { throw RemoteGattError.failure("网关固件需要更新") }
        let id = UUID().uuidString
        var payload = fields
        payload["gwId"] = gw.id
        payload["targetMac"] = device.mac
        payload["requestId"] = id
        payload["sessionId"] = activeSessionID
        let body = try JSONSerialization.data(withJSONObject: ["type": type, "data": payload])
        let message = URLSessionWebSocketTask.Message.string(String(decoding: body, as: UTF8.self))
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                pendingGatt[id] = continuation
                task.send(message) { [weak self] error in
                    if let error {
                        Task { @MainActor [weak self] in
                            self?.pendingGatt.removeValue(forKey: id)?.resume(throwing: error)
                        }
                    }
                }
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    self?.pendingGatt.removeValue(forKey: id)?.resume(throwing: DeviceBLEError.timeout)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.pendingGatt.removeValue(forKey: id)?.resume(throwing: CancellationError())
            }
        }
    }

    private func handleGattResult(_ data: [String: Any]) {
        // 不能走 acceptsDeviceEvent：云盒固件 sendGattResult 的 dev.result 不带 sessionId
        //（服务器转发 gatt_result 只补 requestId/gwId），若按 sessionId 过滤会把所有回执丢弃，
        // 导致 dev.write/dev.read 永远等满 5 秒抛「蓝牙操作超时」。requestId 是本次请求的 UUID，
        // 且 resetDeviceLink 已清空 pendingGatt，按网关 + requestId 匹配即可。
        guard isLoggedIn, deviceConnected, let activeGatewayID,
              data["gwId"] as? String == activeGatewayID,
              let id = data["requestId"] as? String,
              let continuation = pendingGatt.removeValue(forKey: id) else { return }
        switch data["code"] as? Int {
        case 0:
            continuation.resume(returning: Data(CloudBoxConfig.bytes(fromHex: data["hex"] as? String ?? "")))
        case 3003, 4003:
            continuation.resume(throwing: DeviceBLEError.notConnected)
        case 3004:
            continuation.resume(throwing: RemoteGattError.failure("远程设备不支持该特征操作"))
        case 3005:
            continuation.resume(throwing: RemoteGattError.notificationRead)
        default:
            continuation.resume(throwing: RemoteGattError.failure(data["message"] as? String ?? "远程特征操作失败"))
        }
    }

    private enum RemoteGattError: LocalizedError {
        case notificationRead
        case failure(String)

        var errorDescription: String? {
            switch self {
            case .notificationRead: return "等待远程设备通知"
            case .failure(let message): return message
            }
        }
    }

    // MARK: - 实时轮询

    private func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollTick()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func pollTick() async {
        guard let device = activeDevice, isConnected(to: device),
              detailDeviceID != device.id else { return }
        switch device.deviceKind {
        case .charger:
            try? await write(ChargerProtocol.realtimeFrame(), to: device)
        case .meterZX:
            try? await write(ZxMeterProtocol.realtimeFrame(), to: device)
        case .chargerBenfu:
            if let bytes = try? await read("FF11", from: device), isConnected(to: device) {
                updateBenfuRealtime(bytes)
            }
        default:
            break
        }
    }

    // MARK: - 帧记录

    private func recordFrame(_ hex: String) {
        lastFrameAt = Date()
        frameCount += 1
        rawFrames.append(hex)
        if rawFrames.count > 12 { rawFrames.removeFirst(rawFrames.count - 12) }
    }

    private func appendLog(_ text: String) {
        logs.append("\(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)) \(text)")
        if logs.count > 40 { logs.removeFirst(logs.count - 40) }
    }
}
