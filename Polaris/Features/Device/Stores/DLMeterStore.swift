import Foundation

/// 达锂计量模块。连上后按固定顺序协商：取连接密钥 → 功能码 00 → 共享密钥 → 读原理图 → 设备地址 → 校验 UID，通过后每秒读功能码 05。
@MainActor
final class DLMeterStore: ObservableObject {
    static let shared = DLMeterStore()

    enum Phase: Equatable {
        case idle
        case handshaking
        case ready
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var snapshot: MeterSnapshot?
    @Published private(set) var schematicName = ""
    @Published private(set) var hardwareVersion = ""
    @Published private(set) var softwareVersion = ""
    @Published private(set) var params: [Int: DLParam] = [:]
    /// 保护板数据（功能码 0x17 / FC17）：含单体电压/最高最低/压差/MOS 开关/均衡/温度探针。
    @Published private(set) var protectionBoard: DLMeterProtocol.ProtectionBoard?
    @Published private(set) var lastError: String?
    @Published private(set) var isPolling = false
    @Published private(set) var logs: [String] = []

    /// 本机是否已保存登录 token。
    var hasToken: Bool { !DLMeterProtocol.token.isEmpty }

    private weak var ble: DeviceBLEManager?
    private let pollLoop = DevicePollLoop()
    private var rxBuffer = Data()
    private var aesKey: Data?
    private var kid = ""
    private var linkKey = ""
    private var sn: UInt16 = 0
    private var session = 0
    private var sawRealtime = false
    private var pollTick = 0
    private var boardDetectTask: Task<Void, Never>?
    private let boardDetectLimit = 5
    private var dashboardConnection = UUID()
    private var attachedConnectionToken: UUID?
    private var isHandlerAttached = false

    func attach(_ ble: DeviceBLEManager) {
        let token = ble.connectionToken(for: .meterDL)
        if let token, attachedConnectionToken == token, self.ble === ble, isHandlerAttached { return }
        self.ble = ble
        attachedConnectionToken = token
        isHandlerAttached = true
        resetLink()
        snapshot = nil
        params = [:]
        dashboardConnection = UUID()
        let connection = dashboardConnection
        appendLog("达锂计量协议就绪（FFE0 / dlkjmk）")
        ble.registerDataHandler("dlMeter", kind: .meterDL) { [weak self] data in
            Task { @MainActor in
                guard let self, self.dashboardConnection == connection else { return }
                self.feed(data)
            }
        }
    }

    func deactivate() {
        dashboardConnection = UUID()
        attachedConnectionToken = nil
        isHandlerAttached = false
        snapshot = nil
        ble?.unregisterDataHandler("dlMeter")
        stopPolling()
        session += 1
    }

    func ensureConnectedPolling(_ ble: DeviceBLEManager) {
        guard ble.isConnected(.meterDL) else { return }
        attach(ble)
        if !isPolling || !pollLoop.isRunning {
            startPolling()
        }
    }

    func startPolling() {
        isPolling = true
        if phase != .ready {
            let ticket = session
            Task { await self.beginHandshake(ticket: ticket) }
        }
        pollLoop.start(interval: { 0.35 }, tick: { [weak self] in
            await self?.pollOnce()
        })
    }

    func stopPolling() {
        pollLoop.stop()
        isPolling = false
    }

    func clearCache() {
        snapshot = nil
        schematicName = ""
        hardwareVersion = ""
        softwareVersion = ""
        params = [:]
        protectionBoard = nil
        lastError = nil
        logs = []
        resetLink()
    }

    /// 保存登录 token 并立即重新协商（换连接密钥时带上新 token）。
    func useToken(_ text: String) {
        DLMeterProtocol.token = text
        appendLog(DLMeterProtocol.token.isEmpty ? "已清除登录 token，重新协商" : "已保存登录 token，重新协商")
        resetLink()
        if ble?.isConnected(.meterDL) == true {
            startPolling()
        }
    }

    // MARK: 握手

    private func beginHandshake(ticket: Int) async {
        guard ticket == session, let ble, ble.isConnected(.meterDL) else { return }
        phase = .handshaking
        lastError = nil
        do {
            let link = try await DLMeterProtocol.fetchLinkKey()
            guard ticket == session else { return }
            kid = link.kid
            linkKey = link.key
            appendLog("已取到连接密钥，发送密钥交换")
            try await send(function: 0x00, content: DLMeterProtocol.hexData(link.key), encrypted: false)
            scheduleRetry(function: 0x00, ticket: ticket)
        } catch {
            fail(error.localizedDescription, ticket: ticket)
        }
    }

    private func scheduleRetry(function: UInt8, ticket: Int) {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, ticket == self.session, self.phase == .handshaking else { return }
            switch function {
            case 0x00 where self.aesKey == nil && !self.linkKey.isEmpty:
                self.appendLog("密钥交换无回应，重发")
                try? await self.send(function: 0x00, content: DLMeterProtocol.hexData(self.linkKey), encrypted: false)
            case 0x01 where self.schematicName.isEmpty && self.aesKey != nil:
                self.appendLog("原理图无回应，重发")
                try? await self.send(function: 0x01, content: Data(), encrypted: true)
            default:
                break
            }
        }
    }

    private func feed(_ data: Data) {
        rxBuffer.append(data)
        while let taken = DLMeterProtocol.takeFrame(rxBuffer, key: aesKey) {
            rxBuffer.removeFirst(taken.consumed)
            handle(taken.frame)
        }
        if rxBuffer.count > 1024 { rxBuffer.removeAll() }
    }

    private func handle(_ frame: DLMeterProtocol.Frame) {
        switch frame.function {
        case 0x00:
            let pubkey = frame.content.hexString
            appendLog("设备公钥 \(pubkey.prefix(16))…")
            let ticket = session
            Task { await self.finishSharedKey(pubkey: pubkey, ticket: ticket) }
        case 0x01:
            let name = DLMeterProtocol.ascii(frame.content)
            guard !name.isEmpty else { return }
            schematicName = name
            appendLog("原理图 \(name)")
            let ticket = session
            Task { await self.finishSecret(name: name, ticket: ticket) }
        case 0x02:
            hardwareVersion = DLMeterProtocol.ascii(frame.content)
            appendLog("硬件 \(hardwareVersion)")
        case 0x03:
            softwareVersion = DLMeterProtocol.ascii(frame.content)
            appendLog("软件 \(softwareVersion)")
        case 0x04:
            let uid = frame.content.hexString
            appendLog("设备 UID \(uid.prefix(16))…")
            let ticket = session
            Task { await self.finishUID(uid, ticket: ticket) }
        case 0x05:
            params = DLMeterProtocol.parseParameters(frame.content)
            publish()
            if !sawRealtime {
                sawRealtime = true
                appendLog("实时数据已开始")
            }
            lastError = nil
        case 0x17:
            handleProtectionBoard(frame.content)
        default:
            break
        }
    }

    private func finishSharedKey(pubkey: String, ticket: Int) async {
        guard ticket == session, phase == .handshaking else { return }
        do {
            let shared = try await DLMeterProtocol.fetchSharedKey(kid: kid, pubkey: pubkey)
            guard ticket == session else { return }
            aesKey = shared
            appendLog("共享密钥已就绪，读取原理图")
            try await send(function: 0x01, content: Data(), encrypted: true)
            scheduleRetry(function: 0x01, ticket: ticket)
        } catch {
            fail(error.localizedDescription, ticket: ticket)
        }
    }

    private func finishSecret(name: String, ticket: Int) async {
        guard ticket == session, phase == .handshaking else { return }
        do {
            let secret = try await DLMeterProtocol.fetchDeviceSecret(name: name)
            guard ticket == session else { return }
            appendLog("下发设备地址")
            try await send(function: 0x04, content: DLMeterProtocol.hexData(secret.addr), encrypted: true)
        } catch {
            fail(error.localizedDescription, ticket: ticket)
        }
    }

    private func finishUID(_ uid: String, ticket: Int) async {
        guard ticket == session, phase == .handshaking else { return }
        do {
            try await DLMeterProtocol.checkDeviceUID(uid)
            guard ticket == session else { return }
            phase = .ready
            appendLog("设备校验通过，开始读实时数据")
            try? await send(function: 0x02, content: Data(), encrypted: true)
            try? await send(function: 0x03, content: Data(), encrypted: true)
            startBoardDetection(ticket: ticket)
        } catch {
            fail(error.localizedDescription.isEmpty ? "当前非正版设备" : error.localizedDescription, ticket: ticket)
        }
    }

    private func handleProtectionBoard(_ content: Data) {
        if content.isEmpty {
            if protectionBoard == nil {
                protectionBoard = DLMeterProtocol.ProtectionBoard()
                appendLog("保护板未绑定（FC17 空应答）")
            }
            return
        }
        guard let board = DLMeterProtocol.parseProtectionBoard(content) else {
            appendLog("FC17 长度异常（\(content.count)B），忽略")
            return
        }
        let firstBind = protectionBoard?.isBound != true && board.isBound
        protectionBoard = board
        if firstBind {
            appendLog("已识别保护板：\(board.seriesCount) 串，单体 \(board.cellVoltages.count) 节")
        }
        publish()
    }

    private func startBoardDetection(ticket: Int) {
        boardDetectTask?.cancel()
        boardDetectTask = Task { [weak self] in
            var attempts = 0
            while let owner = self, !Task.isCancelled,
                  owner.session == ticket, owner.phase == .ready,
                  owner.protectionBoard == nil, attempts < owner.boardDetectLimit {
                attempts += 1
                try? await owner.send(function: 0x17, content: Data(), encrypted: true)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            if let owner = self, owner.session == ticket, owner.protectionBoard == nil {
                owner.protectionBoard = DLMeterProtocol.ProtectionBoard()
            }
        }
    }

    private func pollOnce() async {
        guard phase == .ready, ble?.isConnected(.meterDL) == true else { return }
        pollTick += 1
        do {
            try await send(function: 0x05, content: Data(), encrypted: true)
            if protectionBoard?.isBound == true, pollTick % 2 == 0 {
                try await send(function: 0x17, content: Data(), encrypted: true)
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func publish() {
        let voltage = value(0x12)
        let discharge = value(0x15) ?? 0
        let charge = value(0x16) ?? 0
        let liveCurrent = value(0x14) ?? (discharge > 0 ? -discharge : charge)
        let total = value(0x0A) ?? 0
        let remain = value(0x24)
        let soc = value(0x23) ?? {
            guard total > 0, let remain else { return nil }
            return min(100, max(0, remain / total * 100))
        }()
        let charging = (value(0x1F) ?? 65535) < 65535 || charge > 0.05
        let talking = (value(0x18) ?? 1) == 0
        let status: String
        if charging { status = "充电中" }
        else if abs(liveCurrent) > 0.05 { status = "放电中" }
        else if talking { status = "正在通信" }
        else { status = "未通信" }
        let board = protectionBoard?.isBound == true ? protectionBoard : nil
        snapshot = MeterSnapshot(
            id: "dl",
            source: .dl,
            soc: soc ?? board?.soc,
            totalVoltage: voltage ?? board?.totalVoltage,
            current: liveCurrent,
            power: (voltage != nil) ? (voltage! * liveCurrent) : board?.power,
            temperature: value(0x17) ?? board?.temperatures.first.map(Double.init),
            cellCount: value(0x09).map { Int($0) } ?? board?.seriesCount,
            remainCapacity: remain ?? board?.remainCapacity,
            remainMileage: nil,
            statusText: status,
            updatedAt: Date(),
            voltageDiff: board?.voltageDiff,
            highestCell: board?.maxCellVoltage,
            lowestCell: board?.minCellVoltage
        )
    }

    private func value(_ id: Int) -> Double? {
        guard let param = params[id] else { return nil }
        return param.number
    }

    private func send(function: UInt8, content: Data, encrypted: Bool) async throws {
        guard let ble, ble.isConnected(.meterDL) else { throw DeviceBLEError.notConnected }
        sn = sn &+ 1
        let frame = DLMeterProtocol.build(function: function, content: content, sn: sn, key: encrypted ? aesKey : nil)
        try await ble.write(frame, kind: .meterDL)
    }

    private func fail(_ text: String, ticket: Int) {
        guard ticket == session else { return }
        phase = .failed(text)
        lastError = text
        appendLog(text)
    }

    private func resetLink() {
        session += 1
        phase = .idle
        aesKey = nil
        kid = ""
        linkKey = ""
        sn = 0
        rxBuffer.removeAll()
        sawRealtime = false
        pollTick = 0
        boardDetectTask?.cancel()
        boardDetectTask = nil
        protectionBoard = nil
        snapshot = nil
    }

    private func appendLog(_ text: String) {
        guard DebugModeStore.isLoggingEnabled else { return }
        logs.append("\(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)) \(text)")
        if logs.count > 40 { logs.removeFirst(logs.count - 40) }
    }
}
