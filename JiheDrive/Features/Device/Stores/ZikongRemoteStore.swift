import Foundation
import Combine

// MARK: - 智控模块（远程 BMS）网关日志

/// 网关（ML307 4G 盒子）上报的运行日志：BLE 连接 / TCP 重连 / BMS 模式识别等。
struct ZikongGatewayLog: Identifiable, Equatable {
    let id: Int64
    let time: String
    let level: String
    let message: String
    let deviceId: String

    init?(item: [String: Any]) {
        guard let message = item["message"] as? String else { return nil }
        self.id = (item["id"] as? NSNumber)?.int64Value ?? Int64(Date().timeIntervalSince1970 * 1000)
        self.time = item["time"] as? String ?? ""
        self.level = item["level"] as? String ?? "info"
        self.message = message
        self.deviceId = item["deviceId"] as? String ?? ""
    }

    /// error 红色 / warn 橙色 / 其余次要色
    var isError: Bool { level == "error" }
    var isWarn: Bool { level == "warn" }
}

// MARK: - 网关状态（status 消息）

struct ZikongGatewayStatus: Equatable {
    var deviceId = ""
    var bleConnected = false
    var bleTarget = ""
    /// 网关自身电量；-1 = 未上报
    var batteryLevel = -1
    /// 网关识别到的 BMS 模式（实测 "ZX" = zx 计量模块）
    var bmsType = ""

    init(item: [String: Any]) {
        deviceId = item["deviceId"] as? String ?? ""
        bleConnected = (item["bleConnected"] as? NSNumber)?.boolValue ?? (item["bleConnected"] as? Bool ?? false)
        bleTarget = item["bleTarget"] as? String ?? ""
        batteryLevel = (item["batteryLevel"] as? NSNumber)?.intValue ?? -1
        bmsType = item["bmsType"] as? String ?? ""
    }
}

// MARK: - 远程 BMS Store

/// 智控模块：WebSocket 连远程网关，读它经 BLE（zx 计量模块）转发的蚂蚁 BMS 0x11 实时帧。
/// 连接无需订阅：连上即推 history(50帧)/log_history(50条)/status，随后每 1–2s 一条 data；
/// value 是空格分隔的十六进制整帧，走 BMSFrameDecoder → BMSProtocol.parseRealtime。
@MainActor
final class ZikongRemoteStore: ObservableObject {
    static let shared = ZikongRemoteStore()

    /// 远程网关地址（明文 ws，Info.plist 已开 NSAllowsArbitraryLoads）
    static let endpoint = "ws://iot.chenyulong.cn/"

    /// WebSocket 已连通（收到过任意一条服务端消息）
    @Published private(set) var isConnected = false
    /// 正在建连 / 重连中
    @Published private(set) var isConnecting = false
    /// 解析出的实时帧（蚂蚁 0x11 口径）
    @Published private(set) var realtime: BMSRealtime?
    /// 网关状态（BLE 是否连上、目标设备、BMS 模式）
    @Published private(set) var status: ZikongGatewayStatus?
    /// 网关运行日志（倒序：最新在最后）
    @Published private(set) var gatewayLogs: [ZikongGatewayLog] = []
    /// 本地链路日志
    @Published private(set) var logs: [String] = []
    @Published private(set) var lastError: String?
    /// 最近一帧到达时刻（本地时钟）
    @Published private(set) var lastFrameAt: Date?
    /// 服务端给的数据时间串（"2026-12-07 23:09:25"）
    @Published private(set) var lastFrameTimeText = ""
    /// 本次连接累计收到的实时帧数
    @Published private(set) var frameCount = 0

    private let decoder = BMSFrameDecoder()
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var loopTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var wantConnected = false
    /// 用户是否允许自动连接（详情页手动暂停后置 false，直到下次手动连接）
    private var autoResume = true
    private var reconnectAttempt = 0

    /// 数据静默多久判定链路假死并重连（秒）
    private static let staleThreshold: TimeInterval = 25
    private static let maxGatewayLogs = 60

    /// 目标网关设备号：设备设置里填的「设备名称」。
    /// 填的名字恰好是链路上的真实设备号时只收这台设备（多网关各看各的）；
    /// 填自定义显示名则不做过滤，数据照常收。过滤逻辑见 matchesTarget。
    private var targetDeviceId: String {
        let raw = UserDefaults.standard.string(forKey: "device.zikong.deviceName") ?? ""
        return raw.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - 连接控制

    func connect() {
        autoResume = true
        wantConnected = true
        guard task == nil else { return }
        openSocket()
    }

    /// 详情页手动暂停：断开且不再自动重连（回到前台 / 切回设备页都不重连）
    func pause() {
        autoResume = false
        disconnect()
    }

    /// 离开设备页等场景的断开：保留自动重连意图，下次 resumeIfNeeded 会重连
    func disconnect() {
        wantConnected = false
        reconnectAttempt = 0
        reconnectTask?.cancel()
        reconnectTask = nil
        teardown()
        isConnected = false
        isConnecting = false
        appendLog("已断开")
    }

    /// 回到前台 / 切回设备页 / 退出详情页时调用：socket 被系统挂起后可能已失效，按需重建
    func resumeIfNeeded() {
        guard autoResume, task == nil else { return }
        wantConnected = true
        openSocket()
    }

    func clearCache() {
        realtime = nil
        status = nil
        gatewayLogs = []
        logs = []
        lastError = nil
        lastFrameAt = nil
        lastFrameTimeText = ""
        frameCount = 0
    }

    /// 数据是否已过期（超过 8 秒没新帧）
    var isStale: Bool {
        guard let lastFrameAt else { return true }
        return Date().timeIntervalSince(lastFrameAt) > 8
    }

    private func openSocket() {
        guard let url = URL(string: Self.endpoint) else {
            lastError = "网关地址无效"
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
        appendLog("正在连接 \(Self.endpoint)")
        loopTask = Task { [weak self] in
            await self?.receiveLoop(task)
        }
        pingTask = Task { [weak self] in
            await self?.keepAliveLoop(task)
        }
    }

    private func teardown() {
        loopTask?.cancel()
        loopTask = nil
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
                handle(message)
            } catch {
                guard !Task.isCancelled else { return }
                // 自己主动 teardown 时会走到这里，此时 task 已被替换，交给新循环处理
                guard self.task === task else { return }
                handleDisconnect(error)
                return
            }
        }
    }

    private func keepAliveLoop(_ task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled, self.task === task else { return }
            let alive = await sendPing(task)
            if !alive {
                guard self.task === task else { return }
                appendLog("心跳失败，重连")
                restartSocket()
                return
            }
            // 数据静默检测：链路没断但网关不再推帧（网关侧 BLE 掉线等），主动重连
            if isConnected, let last = lastFrameAt, Date().timeIntervalSince(last) > Self.staleThreshold {
                appendLog("超过 \(Int(Self.staleThreshold)) 秒无新帧，重连")
                restartSocket()
                return
            }
        }
    }

    private func sendPing(_ task: URLSessionWebSocketTask) async -> Bool {
        await withCheckedContinuation { continuation in
            task.sendPing { error in
                continuation.resume(returning: error == nil)
            }
        }
    }

    private func restartSocket() {
        teardown()
        isConnected = false
        scheduleReconnect()
    }

    private func handleDisconnect(_ error: Error) {
        teardown()
        isConnected = false
        isConnecting = false
        lastError = error.localizedDescription
        appendLog("连接断开：\(error.localizedDescription)")
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard wantConnected else { return }
        reconnectAttempt += 1
        // 指数退避：2 / 4 / 8 / 16 / 32 秒封顶
        let delay = min(32.0, pow(2.0, Double(min(reconnectAttempt, 5))))
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled, self.wantConnected, self.task == nil else { return }
            self.openSocket()
        }
    }

    // MARK: - 消息处理

    private func handle(_ message: URLSessionWebSocketTask.Message) {
        let data: Data
        switch message {
        case .string(let text): data = Data(text.utf8)
        case .data(let raw): data = raw
        @unknown default: return
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return }
        if !isConnected {
            isConnected = true
            isConnecting = false
            reconnectAttempt = 0
            lastError = nil
            appendLog("已连接远程网关")
        }
        switch type {
        case "data":
            if let item = object["data"] as? [String: Any], matchesTarget(item) { applyFrame(item) }
        case "history":
            // 历史 50 条只取最新一条上屏：逐条解析会把 @Published 打成 50 次高频变更
            if let items = object["data"] as? [[String: Any]] {
                let newest = items
                    .filter { matchesTarget($0) }
                    .max { lhs, rhs in
                        let left = (lhs["id"] as? NSNumber)?.int64Value ?? 0
                        let right = (rhs["id"] as? NSNumber)?.int64Value ?? 0
                        return left < right
                    }
                if let newest { applyFrame(newest) }
            }
        case "status":
            if let item = object["data"] as? [String: Any], matchesTarget(item) {
                status = ZikongGatewayStatus(item: item)
            }
        case "log_history":
            if let items = object["data"] as? [[String: Any]] {
                gatewayLogs = items
                    .filter { matchesTarget($0) }
                    .compactMap { ZikongGatewayLog(item: $0) }
                    .sorted { $0.id < $1.id }
                trimGatewayLogs()
            }
        case "log":
            if let item = object["data"] as? [String: Any], matchesTarget(item),
               let log = ZikongGatewayLog(item: item) {
                gatewayLogs.append(log)
                trimGatewayLogs()
            }
        default:
            break
        }
    }

    /// 链路上真实出现过的网关设备号（status / 日志帧的 deviceId 现场收集）。
    /// 用来区分「填的是设备号」还是「填的是显示名」：只有前者才做过滤。
    private var knownDeviceIds: Set<String> = []

    /// 设备号过滤（自适应）：
    /// - 设置名与某条消息的 deviceId 精确相等 → 只放行这台设备（多网关各看各的）；
    /// - 设置名不是任何真实设备号（纯显示名）→ 全放行，数据照常收；
    /// - 消息不带 deviceId（data 实测只有 {id, time, value}）→ 无法区分，放行。
    private func matchesTarget(_ item: [String: Any]) -> Bool {
        guard let deviceId = item["deviceId"] as? String, !deviceId.isEmpty else { return true }
        knownDeviceIds.insert(deviceId)
        let target = targetDeviceId
        guard !target.isEmpty else { return true }
        if deviceId == target { return true }
        // 名字不是链路上见过的任何设备号 → 只是显示名，不过滤
        return !knownDeviceIds.contains(target)
    }

    private func applyFrame(_ item: [String: Any]) {
        guard let hex = item["value"] as? String else { return }
        let bytes = Self.bytes(fromHex: hex)
        guard !bytes.isEmpty else { return }
        let frames = decoder.feed(Data(bytes))
        for frame in frames where frame.funcCode == 0x11 {
            guard let parsed = BMSProtocol.parseRealtime(frame.data) else { continue }
            realtime = parsed
            lastFrameAt = Date()
            frameCount += 1
            lastFrameTimeText = item["time"] as? String ?? ""
        }
    }

    private func trimGatewayLogs() {
        if gatewayLogs.count > Self.maxGatewayLogs {
            gatewayLogs.removeFirst(gatewayLogs.count - Self.maxGatewayLogs)
        }
    }

    /// 空格分隔 / 紧凑十六进制串 → 字节数组（非法字符整串拒绝）
    static func bytes(fromHex text: String) -> [UInt8] {
        let clean = text.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\n", with: "")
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

    private func appendLog(_ text: String) {
        guard DebugModeStore.isLoggingEnabled else { return }
        logs.append("\(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)) \(text)")
        if logs.count > 40 { logs.removeFirst(logs.count - 40) }
    }
}
