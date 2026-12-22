import Foundation
import Combine

// MARK: - 充电机实时快照（协议 3.0.2：func 01 读 148 字节，ack 0x11）

/// 实时快照：全部寄存器解码进字典 + 位标志原样保存。
/// 兼容字段（voltage/chargerCurrent/power/soc…）供 DeviceTabView 摘要磁贴复用。
struct ChargerRealtime {
    /// key → 已缩放数值（raw ÷ range）
    var values: [String: Double] = [:]
    /// 保护表示位（uint64，offset 0x04）
    var protectFlags: UInt64 = 0
    /// 提示标识位（uint64，offset 0x0C）
    var promptFlags: UInt64 = 0
    /// 推送标识位（uint64，offset 0x14）
    var pushFlags: UInt64 = 0
    var parsed = false
    private(set) var rawData: [UInt8] = []
    var rawHex: String { rawData.map { String(format: "%02X", $0) }.joined() }
    var updatedAt = Date()

    func value(_ key: String) -> Double? { values[key] }

    // MARK: 便捷访问器（key 与 ChargerRealtimeTable.realtime 的 fieldName 一致）

    var currentAuth: Int { Int(values["currentAuthRead"] ?? 0) }
    var workingStatus: Int { Int(values["workingStatusRead"] ?? 0) }
    var inputVoltage: Double { values["inputVoltageRead"] ?? 0 }
    var inputCurrent: Double { values["inputCurrentRead"] ?? 0 }
    var inputPower: Double { values["inputPowerRead"] ?? 0 }
    var busVoltage: Double { values["busVoltageRead"] ?? 0 }
    var outputVoltage: Double { values["outputVoltageRead"] ?? 0 }
    var outputCurrent: Double { values["outputCurrentRead"] ?? 0 }
    var outputPower: Double { values["outputPowerRead"] ?? 0 }
    var portVoltage: Double { values["portVoltageRead"] ?? 0 }
    var chargingMode: Int { Int(values["chargingModeRead"] ?? 0) }
    var workStage: Int { Int(values["workStageRead"] ?? 0) }
    var setPower: Double { values["setPowerRead"] ?? 0 }
    var requestVoltage: Double { values["requestVoltageRead"] ?? 0 }
    var requestCurrent: Double { values["requestCurrentRead"] ?? 0 }
    var controlStatus: Int { Int(values["controlStatusRead"] ?? 0) }
    var setMode: Int { Int(values["setMode"] ?? 0) }
    var checkSelfFlag: Int { Int(values["checkSelfFlag"] ?? 0) }

    // MARK: 兼容旧 UI（DeviceTabView 摘要磁贴 / 旧字段）

    /// 电池电压（兼容旧字段名）
    var voltage: Double { values["batteryVoltageRead"] ?? 0 }
    /// 电池电流
    var current: Double { values["batteryCurrentRead"] ?? 0 }
    /// 实时输出功率（W）
    var power: Int { Int(values["outputPowerRead"] ?? 0) }
    var soc: Int { Int(values["batterySOCRead"] ?? 0) }
    /// 兼容旧字段：MOS 温度 → LLC MOS
    var mosTemperature: Int { Int(values["llcmosTemperatureRead"] ?? 0) }
    /// 兼容旧字段：电芯温度 → 电池温度
    var cellTemperature: Int { Int(values["batteryTemperatureRead"] ?? 0) }
    /// 兼容旧字段：充电机输出电压
    var chargerVoltage: Double { outputVoltage }
    /// 兼容旧字段：充电机输出电流
    var chargerCurrent: Double { outputCurrent }

    /// 是否在充电（输出电流 > 0.1A）
    var isCharging: Bool { outputCurrent > 0.1 }

    /// 3.0.2 的提示位 18、19 分别表示电源输出开关和充电开关。
    var powerOutputEnabled: Bool { promptFlags & (1 << 18) != 0 }
    var chargingEnabled: Bool { promptFlags & (1 << 19) != 0 }

    var batteryConnected: Bool {
        switch chargingMode {
        case 2...4: return promptFlags & (1 << 2) != 0
        case 5, 7: return promptFlags & 1 != 0
        case 6: return promptFlags & (1 << 1) != 0
        case 8: return promptFlags & (1 << 26) != 0
        default: return false
        }
    }

    var hasBMSData: Bool {
        (5...8).contains(chargingMode) && batteryConnected
    }

    var workingStatusText: String {
        if protectFlags != 0 || workingStatus == 3 { return "保护触发" }
        switch workingStatus {
        case 1:
            if chargingMode == 1, powerOutputEnabled { return "输出已开启" }
            return chargingMode != 1 && chargingEnabled ? "等待充电" : "待机"
        case 2: return chargingMode == 1 ? "输出中" : "充电中"
        case 4: return "上电"
        case 5: return "掉电"
        default: return "状态 \(workingStatus)"
        }
    }

    var stageText: String {
        switch workStage {
        case 1: return "预充"
        case 2: return "恒流 1"
        case 3: return "快充"
        case 4: return "恒流 2"
        case 5: return "恒流"
        case 6: return "恒压"
        case 0: return "—"
        default: return "阶段 \(workStage)"
        }
    }

    /// 从 ack 0x11 的 148 字节 payload 解码全部寄存器
    static func parse(_ data: [UInt8]) -> ChargerRealtime {
        var snapshot = ChargerRealtime()
        snapshot.rawData = data
        for def in ChargerRealtimeTable.realtime {
            // uint64 位标志位单独保存
            if def.key == "protectionFlagRead" || def.key == "promptFlagRead" || def.key == "pushFlagRead" {
                guard def.offset + def.length <= data.count else { continue }
                var raw: UInt64 = 0
                for i in 0..<def.length { raw |= UInt64(data[def.offset + i]) << (8 * UInt64(i)) }
                switch def.key {
                case "protectionFlagRead": snapshot.protectFlags = raw
                case "promptFlagRead": snapshot.promptFlags = raw
                case "pushFlagRead": snapshot.pushFlags = raw
                default: break
                }
                continue
            }
            if let value = ChargerProtocol.decodeField(def, in: data) {
                snapshot.values[def.key] = value
            }
        }
        snapshot.parsed = !snapshot.values.isEmpty
        snapshot.updatedAt = Date()
        return snapshot
    }

    /// 旧兼容入口：与 parse(_:) 等价
    static func from(data: [UInt8]) -> ChargerRealtime? { parse(data) }
}

// MARK: - 设置参数快照（func 02 批量读，ack 0x12）

/// 电源参数（相对块起点偏移解码）
struct ChargerPowerSettings {
    var values: [String: Double] = [:]
    var rawHex = ""
    var updatedAt = Date()

    func value(_ key: String) -> Double? { values[key] }

    static func parse(_ data: [UInt8]) -> ChargerPowerSettings {
        var result = ChargerPowerSettings()
        result.rawHex = data.map { String(format: "%02X", $0) }.joined()
        for def in ChargerRealtimeTable.powerParams {
            if let value = ChargerProtocol.decodeField(def, in: data) {
                result.values[def.key] = value
            }
        }
        result.updatedAt = Date()
        return result
    }
}

/// 系统参数快照（通讯协议选择寄存器，systemParam 块 0xAA 起）
struct ChargerSystemSettings {
    var values: [String: Double] = [:]
    var updatedAt = Date()

    func value(_ key: String) -> Double? { values[key] }

    static func parse(_ data: [UInt8]) -> ChargerSystemSettings {
        var result = ChargerSystemSettings()
        for def in ChargerRealtimeTable.systemParams {
            if let value = ChargerProtocol.decodeField(def, in: data, baseOffset: -Int(ChargerSettingsBlock.system.start)) {
                result.values[def.key] = value
            }
        }
        result.updatedAt = Date()
        return result
    }
}

/// 盲充参数组快照（组 1/2/3 + 单体组）
struct ChargerStageSettings {    /// groupId → [key: value]
    var groups: [Int: [String: Double]] = [:]
    var updatedAt = Date()

    func value(_ group: Int, _ key: String) -> Double? { groups[group]?[key] }

    static func parse(_ data: [UInt8], blockStart: UInt16) -> ChargerStageSettings {
        var result = ChargerStageSettings()
        // 块起点（0x1A）相对寄存器 0 的偏移：解码时 baseOffset = -(blockStart)
        let base = -Int(blockStart)
        for group in ChargerStageParamGroup.all {
            var values: [String: Double] = [:]
            for def in group.defs {
                if let value = ChargerProtocol.decodeField(def, in: data, baseOffset: base) {
                    values[def.key] = value
                }
            }
            result.groups[group.index] = values
        }
        // 模式/设置/关机电流也在 charge 块里
        result.groups[-1] = [
            "chargingMode": ChargerProtocol.decodeField(ChargerRealtimeTable.chargingModeDef, in: data, baseOffset: base) ?? 0,
            "chargingSetting": ChargerProtocol.decodeField(ChargerRealtimeTable.chargingSettingDef, in: data, baseOffset: base) ?? 0,
            "closeCurrent": ChargerProtocol.decodeField(ChargerRealtimeTable.closeCurrentDef, in: data, baseOffset: base) ?? 0,
        ]
        result.updatedAt = Date()
        return result
    }
}

// MARK: - 数据源

/// 蚂蚁充电机数据源（协议 3.0.2）：
/// - 轮询 func 01（148B 实时块，ack 11）
/// - 设置块 func 02（电源/充电/校准/系统，ack 12）
/// - 写参数 func 22（ack 42）· 密码 func 23（ack 43）· 控制 func 51（ack 61）
/// - 历史日志 func 03（ack 13）· 保护次数 func 05（ack 15）· 错误应答 FF
/// 趋势采样点：每次实时帧轮询累积一帧，供详情页画功率/电流/电压趋势线。
struct ChargerTrendSample: Identifiable {
    let id: Int
    let timestamp: Date
    let power: Double      // 输出功率 W
    let current: Double    // 输出电流 A
    let voltage: Double    // 输出电压 V

    init(id: Int, timestamp: Date, power: Double, current: Double, voltage: Double) {
        self.id = id
        self.timestamp = timestamp
        self.power = power
        self.current = current
        self.voltage = voltage
    }
}

@MainActor
final class ChargerStore: ObservableObject {
    @Published private(set) var realtime: ChargerRealtime?
    @Published private(set) var lastRealtimeAt: Date?
    @Published private(set) var realtimeStale = false
    private var latestRealtimeAt: Date?
    private var liveWatchdog: Task<Void, Never>?
    private var receiveRealtimeUntil = Date.distantPast
    @Published private(set) var powerSettings: ChargerPowerSettings?
    @Published private(set) var stageSettings: ChargerStageSettings?
    @Published private(set) var systemSettings: ChargerSystemSettings?
    /// 盲充组别名（1-4 → 名称，aliasNameParam 块）
    @Published private(set) var aliasNames: [Int: String] = [:]
    @Published private(set) var protectCounts: [String: Double] = [:]
    @Published private(set) var serviceSettings: [String: Double] = [:]
    @Published private(set) var factoryInformation: [String: String] = [:]
    @Published private(set) var bluetoothSettings: ChargerBluetoothSettings?
    @Published private(set) var historyRecords: [ChargerHistoryRecord] = []
    /// 实时趋势采样（功率/电流/电压），节流发布：内部缓冲每帧累积，每 3 帧同步到本发布属性
    @Published private(set) var trendSamples: [ChargerTrendSample] = []
    /// 采样序号（趋势点 id 单调递增，清缓存时重置）
    private var trendSeq = 0
    /// 内部采样缓冲（每帧追加，不发通知）
    private var trendBuffer: [ChargerTrendSample] = []
    /// 趋势采样保留上限（约 2 分钟 @1s 轮询）
    private static let trendCapacity = 120
    /// 每 N 帧发布一次趋势（1s 轮询 → 每 3s 刷新图表）
    private static let trendPublishEvery = 3
    @Published private(set) var historyStatus = "尚未读取"
    @Published private(set) var isReadingHistory = false
    @Published private(set) var historyCanLoadMore = false
    @Published private(set) var historyNeedsRetry = false
    @Published private(set) var systemLogs: [ChargerSystemLog] = []
    @Published private(set) var isReadingSystemLogs = false
    @Published private(set) var systemLogsCanLoadMore = false
    @Published private(set) var systemLogStatus = "尚未读取"
    private var historyRange: Range<UInt16>?
    private var historyBlocks: [UInt16: [ChargerHistoryRecord]] = [:]
    private var savedHistoryBlocks: [UInt16: [ChargerHistoryRecord]] = [:]
    private var nextHistoryStart: UInt16 = 1
    private var nextSystemLog: Int = 0
    @Published private(set) var lastAck = ""
    @Published private(set) var isPolling = false
    @Published private(set) var logs: [String] = []
    /// 控制指令执行结果提示（成功/失败都更新）
    @Published private(set) var controlToast: String?
    @Published private(set) var lastControlFailure: String?
    @Published private(set) var controlUnlockLevel: Int?
    @Published private(set) var pendingCommandName: String?
    /// 正在等待设备应答的控制动作
    @Published private(set) var pendingControlAction: ChargerControlAction?
    /// 写参数受理事件（0x42 回显，未裁决）：编辑器/参数 sheet 监听显示中间态
    @Published private(set) var writeEchoNote: String?
    /// 密码校验结果
    @Published private(set) var authError: String?
    @Published private(set) var authenticating = false
    /// 当前权限等级（实时帧 reg 0x00，0~9）
    var currentAuth: Int { (pendingRealtime ?? realtime)?.currentAuth ?? 0 }
    /// 设置块读取中
    @Published private(set) var isReadingSettings = false
    @Published private(set) var settingsReadStatus: String?

    /// 轮询间隔（秒）
    @Published var pollInterval: TimeInterval = devicePollInterval(
        key: "device.charger.pollInterval", default: 1.0
    ) {
        didSet {
            let next = setDevicePollInterval(pollInterval, key: "device.charger.pollInterval")
            if next != pollInterval { pollInterval = next }
        }
    }
    /// 自定义通讯地址（帧头第二字节），空串 = 默认 0xC1
    @Published var customAddressHex = ""

    private var decoder = ChargerFrameDecoder()
    private weak var ble: DeviceBLEManager?
    private var sourceID: String?
    private var remoteDevice: CloudBoxDevice?
    private var remoteFrames: AnyCancellable?
    var isDirectBluetooth: Bool { remoteDevice == nil && ble != nil }
    var connected: Bool {
        if let remoteDevice { return CloudBoxStore.shared.isConnected(to: remoteDevice) }
        return ble?.isConnected(.charger) == true
    }

    private func send(_ frame: Data, includePayloadInLog: Bool = true) async throws {
        if let remoteDevice {
            try await CloudBoxStore.shared.write(frame, to: remoteDevice)
        } else if let ble {
            try await ble.write(frame, kind: .charger, includePayloadInLog: includePayloadInLog)
        } else {
            throw URLError(.notConnectedToInternet)
        }
    }
    private let pollLoop = DevicePollLoop()
    private var settingsSession = UUID()
    /// 读取忙时排队的批次（串行化：别名刷新与参数补拉并发互不覆盖挂起队列）
    private var pendingReadBatches: [[ChargerSettingsBlock]] = []
    private struct Command {
        let id: UUID
        let name: String
        let function: UInt8
        let register: UInt16
        let payload: [UInt8]
        let reportSuccess: Bool
        let sensitive: Bool
        var sent = false
        let completion: CheckedContinuation<Bool, Never>
    }
    private var pendingCommand: Command?
    private var pendingSettingsReplies: Set<UInt16> = []
    private var responseTimeout: Task<Void, Never>?
    private var echoTimeout: Task<Void, Never>?
    /// 待校验的密码等级（ack 0x43 时提示结果）
    private var pendingAuthLevel: Int?
    private var authTimeout: Task<Void, Never>?
    /// 芯片 ID（dtuId2：随机码 + 唯一码），云端 9 级授权用
    @Published private(set) var chipIdInfo: ChargerProtocol.ChipId?
    /// 云端授权进行中状态提示
    @Published private(set) var cloudAuthStatus: String?
    /// func 14 应答续体（读芯片 ID 等待中）
    private var chipIdContinuation: CheckedContinuation<[UInt8], Error>?
    private var chipIdTimeoutTask: Task<Void, Never>?

    /// 当前通讯地址：自定义优先，回落默认
    var address: UInt8 {
        UInt8(customAddressHex.filter { !$0.isWhitespace }, radix: 16) ?? ChargerCommandConfig.defaultAddress
    }

    func attach(_ ble: DeviceBLEManager) {
        if let id = ble.connectedDevice(for: .charger)?.id { setSource("ble-\(id)") }
        self.ble = ble
        ble.registerDataHandler("charger") { [weak self] data in
            Task { @MainActor in
                guard let self, self.connected else { return }
                self.feed(data)
            }
        }
        appendLog("充电机协议：蚂蚁 3.0.2（帧头 7E\(String(format: "%02X", address)) / CRC 小端）")
    }

    private func setSource(_ newID: String) {
        if let sourceID, sourceID != newID {
            resetTransactions()
            clearCache()
        }
        sourceID = newID
    }

    func resetConnection() {
        resetTransactions()
        clearCache(keepDiagnostics: true)
        appendLog("充电机连接已断开")
    }

    private func resetTransactions() {
        decoder = ChargerFrameDecoder()
        settingsSession = UUID()
        latestRealtimeAt = nil
        lastRealtimeAt = nil
        realtimeStale = false
        receiveRealtimeUntil = .distantPast
        isReadingSettings = false
        pendingReadBatches.removeAll()
        pendingSettingsReplies.removeAll()
        isReadingHistory = false
        isReadingSystemLogs = false
        historyRange = nil
        historyBlocks.removeAll()
        finishCommand(false, message: "连接已重置")
        clearPendingAuth()
        resumeChipId(throwing: AntChargerCloudAuthError.badResponse("连接已重置"))
        chipIdInfo = nil
        cloudAuthStatus = nil
    }

    func attachRemote(_ device: CloudBoxDevice) {
        setSource("remote-\(device.id)")
        remoteDevice = device
        let cloud = CloudBoxStore.shared
        cloud.setDetailVisible(true, device: device)
        remoteFrames = cloud.deviceFrames.sink { [weak self] frame in
            guard frame.deviceID == device.id else { return }
            self?.feed(frame.bytes)
        }
    }

    func deactivate() {
        if let remoteDevice {
            CloudBoxStore.shared.setDetailVisible(false, device: remoteDevice)
            remoteFrames = nil
            self.remoteDevice = nil
        } else {
            ble?.unregisterDataHandler("charger")
            ble = nil
        }
        pollLoop.stop()
        isPolling = false
        liveWatchdog?.cancel()
        liveWatchdog = nil
        resetTransactions()
    }

    func startPolling() {
        guard !isPolling else { return }
        isPolling = true
        if liveWatchdog == nil {
            liveWatchdog = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                    guard let self else { return }
                    self.updateRealtimeFreshness()
                }
            }
        }
        // 新固件已接管轮询（App 只收 dev.data），不再经 dev.write 重复发帧
        if remoteDevice != nil, CloudBoxStore.shared.gatewayPolling { return }
        pollLoop.start(
            interval: { [weak self] in self?.pollInterval ?? 1.0 },
            tick: { [weak self] in await self?.pollOnce() }
        )
    }

    func stopPolling() {
        pollLoop.stop()
        isPolling = false
        receiveRealtimeUntil = .distantPast
    }

    /// 清空缓存数据（实时帧/设置/历史记录/日志），不动轮询间隔等用户设置
    func clearCache(keepDiagnostics: Bool = false) {
        realtime = nil
        pendingRealtime = nil
        lastRealtimeAt = nil
        latestRealtimeAt = nil
        realtimeStale = false
        powerSettings = nil
        stageSettings = nil
        systemSettings = nil
        aliasNames = [:]
        pendingReadBatches.removeAll()
        autoReadSettingsDone = false
        protectCounts = [:]
        serviceSettings = [:]
        factoryInformation = [:]
        bluetoothSettings = nil
        lastAck = ""
        settingsReadStatus = nil
        guard !keepDiagnostics else { return }
        historyRecords = []
        savedHistoryBlocks = [:]
        systemLogs = []
        nextHistoryStart = 1
        nextSystemLog = 0
        systemLogStatus = "尚未读取"
        historyCanLoadMore = false
        historyNeedsRetry = false
        systemLogsCanLoadMore = false
        trendSamples = []
        trendBuffer = []
        trendSeq = 0
        historyStatus = "尚未读取"
        logs = []
    }

    /// 实时帧发布闸：重 sheet（充电参数）打开期间暂停 realtime @Published 逐秒发布，
    /// 否则每帧 objectWillChange 会把整个详情页 + sheet（约 50 行参数框）全量重渲染，
    /// 滚动/分段切换被逐秒打断（与 CloudBoxStore.recordFrame 同类坑）。最新帧缓冲在
    /// pendingRealtime，关闭 sheet 时一次性套用，仪表盘立刻追平。
    private var realtimeSuspended = false
    private var pendingRealtime: ChargerRealtime?
    func setRealtimeSuspended(_ suspended: Bool) {
        realtimeSuspended = suspended
        if !suspended {
            if let pending = pendingRealtime {
                pendingRealtime = nil
                if pending.rawData != realtime?.rawData { realtime = pending }
            }
            trendSamples = trendBuffer
            if let latestRealtimeAt { lastRealtimeAt = latestRealtimeAt }
        }
    }

    private func updateRealtimeFreshness() {
        guard let updated = latestRealtimeAt else { return }
        let minimum: TimeInterval = remoteDevice == nil ? 4 : 10
        let stale = Date().timeIntervalSince(updated) > max(minimum, pollInterval * 3)
        if stale != realtimeStale { realtimeStale = stale }
    }

    func refreshRealtime() async -> Bool {
        await execute(ChargerProtocol.realtimeFrame(address: address), name: "读取实时数据",
                      function: ChargerCommandConfig.realtimeAckFunc, reportSuccess: false)
    }

    private func pollOnce(force: Bool = false) async {
        guard connected, pendingCommand == nil else { return }
        if force { receiveRealtimeUntil = Date().addingTimeInterval(4) }
        if remoteDevice != nil, CloudBoxStore.shared.gatewayPolling { return }
        do {
            try await send(ChargerProtocol.realtimeFrame(address: address))
        } catch {
            appendLog("实时读取失败：\(error.localizedDescription)")
        }
    }

    /// 每个有效回包都保留真实采样时间，包括数值保持不变的回包。
    private func appendTrendSample(_ snapshot: ChargerRealtime) {
        guard let power = snapshot.value("outputPowerRead"),
              let current = snapshot.value("outputCurrentRead"),
              let voltage = snapshot.value("outputVoltageRead") else { return }
        trendSeq += 1
        trendBuffer.append(ChargerTrendSample(id: trendSeq, timestamp: snapshot.updatedAt,
                                             power: power, current: current, voltage: voltage))
        if trendBuffer.count > Self.trendCapacity {
            trendBuffer.removeFirst(trendBuffer.count - Self.trendCapacity)
        }
        if !realtimeSuspended, trendSeq <= 2 || trendSeq % Self.trendPublishEvery == 0 {
            trendSamples = trendBuffer
        }
    }

    // MARK: - 帧分发

    private var autoReadSettingsDone = false

    private func feed(_ data: Data) {
        for frame in decoder.feed(data) {
            switch frame.funcCode {
            case ChargerCommandConfig.realtimeAckFunc:
                handleRealtimeAck(frame)
            case ChargerCommandConfig.settingsAckFunc:
                handleSettingsAck(frame)
            case ChargerCommandConfig.logAckFunc:
                handleSystemLogAck(frame)
            case ChargerCommandConfig.protectNumAckFunc:
                handleProtectNumAck(frame)
            case ChargerProtocol.bluetoothReply:
                handleBluetoothAck(frame)
            case 0x14:
                handleChipIdAck(frame)
            case ChargerCommandConfig.writeAckFunc:
                handleWriteAck(frame)
            case ChargerCommandConfig.authAckFunc:
                handleAuthAck(frame)
            case ChargerCommandConfig.controlAckFunc:
                handleControlAck(frame)
            case ChargerCommandConfig.errorFunc:
                handleErrorAck(frame)
            default:
                appendLog("收到功能码 0x\(String(format: "%02X", frame.funcCode))，寄存器 \(frame.register)，\(frame.data.count) 字节")
            }
            let acknowledgement = String(format: "0x%02X · %d 字节", frame.funcCode, frame.data.count)
            // 挂起期间 lastAck 也不发布（实时帧逐秒变化会连带逐秒 objectWillChange）
            if !realtimeSuspended, lastAck != acknowledgement { lastAck = acknowledgement }
        }
    }

    private func handleRealtimeAck(_ frame: ChargerFrame) {
        let manual = pendingCommand?.function == ChargerCommandConfig.realtimeAckFunc && pendingCommand?.sent == true
        guard manual || isPolling || Date() <= receiveRealtimeUntil,
              frame.register == ChargerCommandConfig.realtimeRegister,
              frame.data.count >= ChargerCommandConfig.minimumRealtimeLength else { return }

        let snapshot = ChargerRealtime.parse(frame.data)
        let previous = pendingRealtime ?? realtime
        latestRealtimeAt = snapshot.updatedAt
        if realtimeStale { realtimeStale = false }
        if previous?.rawData != frame.data {
            if realtimeSuspended { pendingRealtime = snapshot }
            else { realtime = snapshot }
        }
        appendTrendSample(snapshot)
        if manual || lastRealtimeAt == nil || (!realtimeSuspended && trendSeq % Self.trendPublishEvery == 0) {
            lastRealtimeAt = snapshot.updatedAt
        }
        if manual {
            finishCommand(true, message: nil)
        }
        if !autoReadSettingsDone {
            autoReadSettingsDone = true
            Task { await readSettings(blocks: [.power, .alias]) }
        }
    }

    /// 按回包起始寄存器归位，避免丢包或乱序时串读。
    private func handleSettingsAck(_ frame: ChargerFrame) {
        let blocks = ChargerSettingsBlock.all
        guard let block = blocks.first(where: { $0.start == frame.register }),
              frame.data.count == block.length || (block.key == ChargerSettingsBlock.alias.key && frame.data.count == 64) else {
            appendLog(String(format: "忽略设置应答：寄存器 0x%04X，%d 字节", frame.register, frame.data.count))
            return
        }
        switch block.key {
        case ChargerSettingsBlock.power.key:
            powerSettings = ChargerPowerSettings.parse(frame.data)
        case ChargerSettingsBlock.charge.key:
            stageSettings = ChargerStageSettings.parse(frame.data, blockStart: block.start)
        case ChargerSettingsBlock.system.key:
            systemSettings = ChargerSystemSettings.parse(frame.data)
        case ChargerSettingsBlock.alias.key:
            aliasNames = Self.parseAliasNames(frame.data)
        default:
            let offset = Int(block.start)
            var decoded: [String: Double] = [:]
            for parameter in ChargerRealtimeTable.serviceParameters(block) {
                if let value = ChargerProtocol.decodeField(parameter.def, in: frame.data, baseOffset: -offset) {
                    decoded[parameter.id] = value
                }
            }
            serviceSettings.merge(decoded) { _, new in new }
            if block.key == ChargerSettingsBlock.factory.key {
                let fields = [
                    ("BOOT 版本", 0x0210, 16), ("硬件版本", 0x026C, 16), ("软件版本", 0x027C, 16),
                    ("设备编号", 0x028C, 16), ("生产日期", 0x029C, 8), ("销售日期", 0x02A4, 8),
                    ("出厂蓝牙名称", 0x02AC, 16),
                ]
                factoryInformation = Dictionary(uniqueKeysWithValues: fields.compactMap { label, index, length in
                    ChargerProtocol.settingText(frame.data, offset: index - offset, length: length).map { (label, $0) }
                })
            }
        }
        pendingSettingsReplies.remove(block.start)
        if let command = pendingCommand, command.sent, command.function == ChargerCommandConfig.settingsAckFunc,
           command.register == frame.register {
            finishCommand(true, message: nil)
        }
        appendLog("设置块 \(block.title) 已更新（\(frame.data.count) 字节）")
    }

    /// ack 0x15：保护次数（10 × uint16）
    private func handleProtectNumAck(_ frame: ChargerFrame) {
        let defs: [(Int, String, String)] = [
            (0, "powerOnTimes", "上电次数"),
            (2, "loadMutationTimes", "负载突变次数"),
            (4, "chargingTimes", "充电次数"),
            (6, "overTemperatureProtectionTimes", "过温保护次数"),
            (8, "resonantChamberOvercurrentTimes", "谐振腔过流次数"),
            (10, "internalCommunicationErrorTimes", "内部通信错误次数"),
            (12, "shortCircuitProtectionTimes", "短路保护次数"),
            (14, "manualRestartTimes", "手动重启次数"),
            (16, "watchdogResetTimes", "看门狗复位次数"),
            (18, "abnormalRestartTimes", "异常重启次数"),
        ]
        var result: [String: Double] = [:]
        for (offset, key, _) in defs {
            if let value = ChargerProtocol.decodeValue(frame.data, offset: offset, length: 2, signed: false) {
                result[key] = value
            }
        }
        protectCounts = result
        if let command = pendingCommand, command.sent, command.function == ChargerCommandConfig.protectNumAckFunc,
           command.register == frame.register, result.count == defs.count {
            finishCommand(true, message: nil)
        }
        appendLog("保护次数已更新（\(result.count) 项）")
    }

    /// 先核对寄存器和值，再兼容仅返回 0x42 回显的固件。
    private func handleWriteAck(_ frame: ChargerFrame) {
        guard let command = pendingCommand, command.sent, command.function == ChargerCommandConfig.writeAckFunc,
              command.register == frame.register, command.payload == frame.data else {
            appendLog(String(format: "忽略不匹配的写回显：寄存器 0x%04X", frame.register))
            return
        }
        if !command.sensitive { writeEchoNote = "设备已回显写入值" }
        guard echoTimeout == nil else { return }
        let id = command.id
        echoTimeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 1_500_000_000) } catch { return }
            guard let self, let command = self.pendingCommand, command.id == id else { return }
            self.finishCommand(true, message: "\(command.name) 写入成功（设备回显）")
        }
    }

    private func finishCommand(_ success: Bool, message: String?) {
        guard let command = pendingCommand else { return }
        pendingCommand = nil
        pendingControlAction = nil
        pendingCommandName = nil
        responseTimeout?.cancel()
        responseTimeout = nil
        echoTimeout?.cancel()
        echoTimeout = nil
        writeEchoNote = nil
        if let message, !success || command.reportSuccess {
            controlToast = message
            if !success, command.function == ChargerCommandConfig.controlAckFunc {
                lastControlFailure = message
            }
            appendLog(message)
        }
        command.completion.resume(returning: success)
    }

    private func execute(_ frame: Data, name: String, function: UInt8,
                         action: ChargerControlAction? = nil, reportSuccess: Bool = true, sensitive: Bool = false) async -> Bool {
        guard connected else {
            controlToast = "请先连接设备"
            return false
        }
        guard pendingCommand == nil, pendingAuthLevel == nil else {
            controlToast = "设备正在处理上一条指令"
            return false
        }
        guard !Task.isCancelled else { return false }
        controlToast = nil
        let id = UUID()
        let bytes = Array(frame)
        return await withCheckedContinuation { completion in
            pendingCommand = Command(id: id, name: name, function: function, register: ChargerProtocol.u16(bytes, 3),
                                     payload: Array(bytes.dropFirst(6).dropLast(4)), reportSuccess: reportSuccess, sensitive: sensitive, completion: completion)
            pendingControlAction = action
            pendingCommandName = name
            if action != nil {
                lastControlFailure = nil
                controlUnlockLevel = nil
            }
            Task {
                while pendingCommand?.id == id, !pendingSettingsReplies.isEmpty {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                guard pendingCommand?.id == id else { return }
                guard connected else {
                    finishCommand(false, message: "设备已断开")
                    return
                }
                pendingCommand?.sent = true
                do {
                    appendLog(sensitive ? "发送 \(name)" : "发送 \(name)：\(frame.hexString)")
                    try await send(frame, includePayloadInLog: !sensitive)
                    guard pendingCommand?.id == id else { return }
                    responseTimeout = Task { [weak self] in
                        do { try await Task.sleep(nanoseconds: 3_500_000_000) } catch { return }
                        guard let self, self.pendingCommand?.id == id else { return }
                        self.finishCommand(false, message: "\(name) 超时：设备未确认执行")
                    }
                } catch {
                    guard pendingCommand?.id == id else { return }
                    finishCommand(false, message: "\(name) 发送失败：\(error.localizedDescription)")
                }
            }
        }
    }

    /// 云端模式：把成功的写参数数据帧上报给云盒/服务端记忆（统一过 SettingMemoryPolicy：非持久参数帧会被拒绝）
    private func rememberRemoteSetting(_ frame: Data) {
        guard let remoteDevice else { return }
        CloudBoxStore.shared.rememberSetting(frame, for: remoteDevice)
    }

    /// ack 0x14：芯片 ID（随机码 + 唯一码）。云端 9 级授权等待中则唤起续体。
    private func handleChipIdAck(_ frame: ChargerFrame) {
        if let continuation = chipIdContinuation {
            chipIdContinuation = nil
            chipIdTimeoutTask?.cancel()
            chipIdTimeoutTask = nil
            if ChargerProtocol.parseChipId(frame.data) != nil {
                continuation.resume(returning: frame.data)
            } else {
                continuation.resume(throwing: AntChargerCloudAuthError.badResponse(
                    "芯片 ID 解析失败（payload \(frame.data.count) 字节）"))
            }
        } else {
            appendLog("芯片 ID 应答：\(frame.data.count) 字节")
        }
    }

    /// 唤醒（或以错误结束）芯片 ID 等待
    private func resumeChipId(throwing error: Error? = nil) {
        chipIdTimeoutTask?.cancel()
        chipIdTimeoutTask = nil
        guard let continuation = chipIdContinuation else { return }
        chipIdContinuation = nil
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume(returning: [])
        }
    }

    /// 读芯片 ID（func 04 reg 0012，读 20 字节含加密方式；应答 func 14）
    private func readChipId() async throws -> ChargerProtocol.ChipId {
        guard connected else {
            throw AntChargerCloudAuthError.badResponse("设备未连接")
        }
        let raw: [UInt8] = try await withCheckedThrowingContinuation { continuation in
            chipIdContinuation = continuation
            chipIdTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                guard !Task.isCancelled, let self else { return }
                self.resumeChipId(throwing: AntChargerCloudAuthError.badResponse("芯片 ID 应答超时（3.5s 无 func 14）"))
            }
            let target = address
            Task { [weak self] in
                do {
                    try await self?.send(ChargerProtocol.chipIdFrame(readLength: 0x14, address: target))
                } catch {
                    self?.resumeChipId(throwing: error)
                }
            }
        }
        guard let info = ChargerProtocol.parseChipId(raw) else {
            throw AntChargerCloudAuthError.badResponse("芯片 ID 解析失败")
        }
        chipIdInfo = info
        return info
    }

    /// 一键获取 9 级权限（官方小程序链路）：读唯一码 → 云端 randomAuth9 拿授权码 → 写 func 23 reg 7601
    func requestAuth9Code() async {
        guard connected else {
            authError = "请先连接设备"
            return
        }
        guard let account = AntBMSAccountStore.shared.account, !account.accessToken.isEmpty else {
            authError = "未登录蚂蚁账号：请在下方「蚂蚁账号」登录，或手动粘贴 accessToken"
            return
        }
        guard cloudAuthStatus == nil else { return }
        let session = settingsSession
        authError = nil
        do {
            cloudAuthStatus = "正在读取设备唯一码…"
            let info = try await readChipId()
            appendLog("已读取充电机设备标识")
            cloudAuthStatus = "正在向蚂蚁服务端申请授权码…"
            let codeBytes = try await AntChargerCloudAuth.fetchAuth9Code(
                uniqueCode: info.uniqueCode,
                randomCode: info.randomCode,
                pwdType: info.pwdType,
                account: account
            )
            guard settingsSession == session, connected else { return }
            cloudAuthStatus = "已取得授权码，正在写入设备…"
            guard beginAuth(level: 9) else {
                cloudAuthStatus = nil
                return
            }
            let frame = ChargerProtocol.authFrame(level: 9, bytes: codeBytes, address: address)
            try await send(frame, includePayloadInLog: false)
            appendLog("云端 9 级授权码已发送")
        } catch is CancellationError {
            if settingsSession == session { cloudAuthStatus = nil }
        } catch {
            guard settingsSession == session else { return }
            clearPendingAuth()
            authError = "云端授权失败：\(error.localizedDescription)"
            appendLog("云端 9 级授权失败：\(error.localizedDescription)")
        }
        if settingsSession == session { cloudAuthStatus = nil }
    }

    /// ack 0x43：密码校验结果。reportDefine[43] 按寄存器归位（4A01/5201/…/7601），
    /// data = uint16 结果值，0=通过，非 0=错误码（密码错误等）。
    private func handleAuthAck(_ frame: ChargerFrame) {
        guard let level = pendingAuthLevel else { return }
        clearPendingAuth()
        let value: Int
        if frame.data.count >= 2 {
            value = Int(UInt16(frame.data[0]) | (UInt16(frame.data[1]) << 8))
        } else {
            value = Int(frame.data.first ?? 1)
        }
        if value == 0 {
            authError = nil
            controlToast = "权限校验通过（\(level) 级）"
            appendLog("密码校验通过（\(level) 级）")
            Task { await pollOnce(force: true) }
        } else {
            let reason = ChargerErrorCode.table[UInt8(truncatingIfNeeded: value)] ?? "密码错误"
            authError = reason
            appendLog("密码校验失败：\(reason)")
        }
    }

    /// 0x61 控制结果码与 0xFF 通用状态码分别解释。
    private func handleControlAck(_ frame: ChargerFrame) {
        guard let command = pendingCommand, command.sent, command.function == ChargerCommandConfig.controlAckFunc,
              command.register == frame.register else {
            appendLog(String(format: "忽略不匹配的控制应答：寄存器 0x%04X", frame.register))
            return
        }
        guard let result = frame.data.first else { return }
        if result == 0 {
            finishCommand(true, message: "\(command.name) 已执行")
        } else {
            if result == 3 { recordControlPermissionFailure() }
            let reasons: [UInt8: String] = [1: "设备执行失败", 2: "固件不匹配", 3: "权限不足", 4: "地址超限"]
            let reason = reasons[result] ?? String(format: "结果码 0x%02X", result)
            finishCommand(false, message: "\(command.name) 失败：\(reason)")
        }
    }

    private func handleErrorAck(_ frame: ChargerFrame) {
        let code = frame.register == 0 ? (frame.data.first ?? 0) : UInt8(truncatingIfNeeded: frame.register)
        let reason = ChargerErrorCode.table[code] ?? String(format: "状态码 0x%02X", code)
        if ChargerErrorCode.successCodes.contains(code) {
            if let command = pendingCommand, command.sent {
                switch (command.function, code) {
                case (ChargerCommandConfig.writeAckFunc, let status)
                    where status == 0x0A || (status == 0x00 && echoTimeout != nil):
                    finishCommand(true, message: "\(command.name) 写入成功")
                case (ChargerCommandConfig.controlAckFunc, 0x00):
                    finishCommand(true, message: "\(command.name) 已执行")
                default:
                    break
                }
            }
            appendLog("设备状态：\(reason)")
        } else if pendingAuthLevel != nil {
            clearPendingAuth()
            authError = reason
            appendLog("权限校验失败：\(reason)")
        } else if let command = pendingCommand, command.sent {
            if code == 0x01 { recordControlPermissionFailure() }
            finishCommand(false, message: "\(command.name) 失败：\(reason)")
        } else {
            appendLog("设备拒绝：\(reason)")
        }
    }

    private func recordControlPermissionFailure() {
        guard let action = pendingControlAction else { return }
        if (action == .openOutput || action == .closeOutput), currentAuth >= 5, currentAuth < 9 {
            controlUnlockLevel = 9
        } else if currentAuth < action.requiredLevel {
            controlUnlockLevel = action.requiredLevel
        }
    }

    // MARK: - 设置参数读取

    /// 设置块按批次串行发送，回包按寄存器独立归位。
    func readSettings(blocks: [ChargerSettingsBlock] = [.power, .charge, .system, .alias]) async {
        guard connected else {
            controlToast = "请先连接设备"
            return
        }
        if isReadingSettings {
            pendingReadBatches.append(blocks)
            return
        }
        isReadingSettings = true
        settingsReadStatus = "正在读取设置…"
        var failed: Set<String> = []
        let session = settingsSession
        defer {
            if settingsSession == session {
                pendingSettingsReplies.removeAll()
                isReadingSettings = false
            }
        }
        var nextBatch: [ChargerSettingsBlock]? = blocks
        while let current = nextBatch {
            for block in current {
                while settingsSession == session, pendingCommand != nil {
                    do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
                }
                guard settingsSession == session, connected, !Task.isCancelled else { return }
                pendingSettingsReplies.insert(block.start)
                do {
                    try await send(ChargerProtocol.settingsFrame(block: block, address: address))
                } catch {
                    pendingSettingsReplies.remove(block.start)
                    failed.insert(block.title)
                    appendLog("读取\(block.title)失败：\(error.localizedDescription)")
                }
                // 等待当前块回包，再发送下一块。慢链路可用完整 2 秒窗口。
                for _ in 0..<20 where pendingSettingsReplies.contains(block.start) {
                    do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
                    guard settingsSession == session else { return }
                }
                if pendingSettingsReplies.remove(block.start) != nil {
                    failed.insert(block.title)
                    appendLog("读取\(block.title)超时")
                }
            }
            guard settingsSession == session else { return }
            nextBatch = pendingReadBatches.isEmpty ? nil : pendingReadBatches.removeFirst()
        }
        settingsReadStatus = failed.isEmpty ? "设置读取完成" : "未收到：\(failed.sorted().joined(separator: "、"))"
    }

    /// 单独刷新盲充组别名块（模式名称来自设备寄存器 aliasName1-4；小程序改完名称后重新拉取）
    func refreshAlias() async {
        guard connected else { return }
        await readSettings(blocks: [.alias])
    }

    // MARK: - 写参数（func 22）

    /// 写单个寄存器。value 为已缩放显示值（内部 × range 转回 raw）。
    /// 不做本地权限拦截：直接下发，设备侧自行校验，拒绝时回 FF 错误码（权限不够等）。
    /// - Parameters:
    ///   - def: 寄存器定义（offset 即寄存器地址）
    ///   - value: 用户输入的显示值
    ///   - name: 提示用名称
    @discardableResult
    func writeParameter(_ def: ChargerRegDef, value: Double, name: String, refresh: Bool = true) async -> Bool {
        guard let encoded = def.encode(value) else {
            controlToast = "\(name)：数值超出设备允许的编码范围"
            return false
        }
        let frame = ChargerProtocol.writeFrame(register: UInt16(def.offset), rawValue: encoded.raw,
                                               length: def.length, address: address)
        guard await execute(frame, name: name, function: ChargerCommandConfig.writeAckFunc, reportSuccess: !refresh) else { return false }
        rememberRemoteSetting(frame)
        guard refresh, let block = ChargerSettingsBlock.all.first(where: {
            (Int($0.start)..<(Int($0.start) + $0.length)).contains(def.offset)
        }) else { return true }
        guard await execute(ChargerProtocol.settingsFrame(block: block, address: address),
                            name: "回读\(name)", function: ChargerCommandConfig.settingsAckFunc) else { return false }
        let actual: Double?
        switch block.key {
        case ChargerSettingsBlock.power.key:
            actual = powerSettings?.value(def.key)
        case ChargerSettingsBlock.charge.key:
            actual = stageSettings?.groups.values.compactMap { $0[def.key] }.first
        case ChargerSettingsBlock.system.key:
            actual = systemSettings?.value(def.key)
        default:
            actual = serviceSettings[def.key]
        }
        guard let actual, abs(actual - encoded.quantized) < 0.0001 else {
            controlToast = "\(name) 未确认：设备回读值与设定值不一致"
            return false
        }
        controlToast = "\(name) 已写入并核对"
        return true
    }

    /// 模式和协议均确认后保存，再单独读取系统块校验设备保存的值。
    func setWorkingMode(_ mode: Int, protocolSetting: (ChargerRegDef, Int)? = nil) async -> Bool {
        guard await writeParameter(ChargerRealtimeTable.workingModeDef, value: Double(mode),
                                   name: "充电模式", refresh: false) else { return false }
        if let (def, value) = protocolSetting {
            guard await writeParameter(def, value: Double(value), name: def.name, refresh: false) else {
                Task { await readSettings(blocks: [.system]) }
                return false
            }
        }
        guard await performControl(.saveApplication, reportSuccess: false) else {
            Task { await readSettings(blocks: [.system]) }
            return false
        }
        let read = ChargerProtocol.settingsFrame(block: .system, address: address)
        guard await execute(read, name: "回读充电模式", function: ChargerCommandConfig.settingsAckFunc) else { return false }
        guard systemSettings?.value("workingMode") == Double(mode) else {
            controlToast = "设备回读的工作模式与所选模式不一致"
            return false
        }
        if let (def, value) = protocolSetting, systemSettings?.value(def.key) != Double(value) {
            controlToast = "设备回读的通道协议与所选协议不一致"
            return false
        }
        controlToast = "充电模式已保存并回读"
        Task { await pollOnce(force: true) }
        return true
    }

    /// 充电配置位和复充次数写在同一帧。保存后以对应组的实际回读值为准。
    @discardableResult
    func setChargeConfiguration(group: Int, flags: UInt8, rechargeCount: UInt8) async -> Bool {
        guard let parameters = ChargerStageParamGroup.all.first(where: { $0.index == group }),
              let def = parameters.defs.first(where: { $0.key == "chargeConfig\(group)" }) else { return false }
        let frame = ChargerProtocol.writeBytesFrame(register: UInt16(def.offset), bytes: [flags, rechargeCount], address: address)
        guard await execute(frame, name: def.name, function: ChargerCommandConfig.writeAckFunc,
                            reportSuccess: false) else { return false }
        guard await performControl(.saveApplication, reportSuccess: false) else { return false }
        let read = ChargerProtocol.settingsFrame(block: .charge, address: address)
        guard await execute(read, name: "回读充电配置", function: ChargerCommandConfig.settingsAckFunc) else { return false }
        guard stageSettings?.value(group, def.key) == Double(flags),
              stageSettings?.value(group, "constantVoltage\(group)") == Double(rechargeCount) else {
            controlToast = "第 \(group) 组充电配置回读不一致"
            return false
        }
        rememberRemoteSetting(frame)
        controlToast = "第 \(group) 组充电配置已保存并回读"
        return true
    }

    // MARK: - 密码权限（func 23）

    private func beginAuth(level: Int) -> Bool {
        guard pendingCommand == nil, pendingAuthLevel == nil else {
            authError = "设备正在处理上一条指令"
            return false
        }
        pendingAuthLevel = level
        authenticating = true
        authTimeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 4_000_000_000) } catch { return }
            guard let self else { return }
            self.clearPendingAuth()
            self.authError = "权限校验超时：设备未应答"
        }
        return true
    }

    private func clearPendingAuth() {
        pendingAuthLevel = nil
        authenticating = false
        authTimeout?.cancel()
        authTimeout = nil
    }

    /// 校验密码（1~4 级 8 字节，5/9 级 12 字节）
    func authenticate(level: Int, password: String) async {
        guard connected else {
            authError = "请先连接设备"
            return
        }
        let trimmed = password.trimmingCharacters(in: .whitespacesAndNewlines)
        let required = level >= 5 ? 12 : 8
        let code = level >= 5 ? ChargerProtocol.authCodeBytes(from: trimmed) : nil
        let bytes = code ?? Array(trimmed.utf8)
        guard !bytes.isEmpty, bytes.count <= required else {
            authError = level >= 5 ? "请输入最多 12 字节的密码或完整授权码" : "密码长度需 1～8 字节"
            return
        }
        guard beginAuth(level: level) else { return }
        authError = nil
        let frame = ChargerProtocol.authFrame(level: level, bytes: bytes, address: address)
        do {
            try await send(frame, includePayloadInLog: false)
            appendLog("密码校验（\(level) 级）已发送")
        } catch {
            clearPendingAuth()
            authError = error.localizedDescription
        }
    }

    // MARK: - 控制（func 51）

    @discardableResult
    func performControl(_ action: ChargerControlAction, rawValue: UInt64? = nil, reportSuccess: Bool = true) async -> Bool {
        var extra: [UInt8] = []
        if action.valueScale != nil {
            guard let rawValue, rawValue <= UInt64(UInt16.max) else {
                controlToast = "\(action.title)：数值非法或超范围"
                return false
            }
            extra = [UInt8(truncatingIfNeeded: rawValue), UInt8(rawValue >> 8)]
        }
        guard let frame = ChargerProtocol.controlFrame(template: action.template, extra: extra, address: address) else {
            controlToast = "指令模板错误"
            return false
        }
        let success = await execute(frame, name: action.title, function: ChargerCommandConfig.controlAckFunc,
                                    action: action, reportSuccess: reportSuccess)
        if success {
            switch action {
            case .openCharging, .closeCharging, .openOutput, .closeOutput, .setDelayChargerTime:
                Task { await pollOnce(force: true) }
            case .clearSystemLog:
                systemLogs.removeAll()
                nextSystemLog = 0
                systemLogStatus = "系统日志已清除"
                systemLogsCanLoadMore = false
            default:
                break
            }
        }
        return success
    }

    /// 电源模式设置电压/电流，分别以 0.1 V 和 0.01 A 编码。
    @discardableResult
    func setPowerOutput(voltage: Double?, current: Double?) async -> Bool {
        guard voltage != nil || current != nil else {
            controlToast = "请输入有效的电压或电流"
            return false
        }
        let values: [(ChargerControlAction, Double?)] = [
            (.setVoltage, voltage.map { ($0 * 10).rounded() }),
            (.setCurrent, current.map { ($0 * 100).rounded() }),
        ]
        guard values.allSatisfy({ pair in
            pair.1.map { (0...Double(UInt16.max)).contains($0) } ?? true
        }) else {
            controlToast = "电压或电流数值超范围"
            return false
        }
        for (action, value) in values {
            if let value {
                guard await performControl(action, rawValue: UInt64(value)) else { return false }
            }
        }
        return true
    }

    // MARK: - 别名（aliasNameParam 块，4 × 16 字节 gbk-char，实为官方自定义 16 位码表）

    /// 解析别名块：4 组，每组 16 字节 = 最多 8 个 16-bit 小端字符码（官方 gbk-char 编码，见 ChargerAliasCodec）
    private static func parseAliasNames(_ data: [UInt8]) -> [Int: String] {
        var result: [Int: String] = [:]
        for i in 0..<4 {
            let start = i * 16
            guard start + 16 <= data.count else { break }
            let bytes = Array(data[start..<(start + 16)])
            guard let name = ChargerAliasCodec.decode(bytes) else { continue }
            result[i + 1] = name
        }
        return result
    }

    /// 写入别名后保存应用，只有读回的设备别名一致才报告成功。
    func writeAlias(index: Int, name: String) async -> Bool {
        guard connected else {
            controlToast = "请先连接设备"
            return false
        }
        guard (1...4).contains(index) else {
            controlToast = "参数组无效"
            return false
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            controlToast = "别名不能为空"
            return false
        }
        guard let bytes = ChargerAliasCodec.encode(trimmed), !bytes.isEmpty else {
            controlToast = "名称含设备不支持的字符（支持英文、数字和常用汉字）"
            return false
        }
        guard bytes.count <= 16 else {
            controlToast = "别名过长（最多 8 个字符）"
            return false
        }
        let payload = bytes + Array(repeating: UInt8(0), count: 16 - bytes.count)
        let register = ChargerSettingsBlock.alias.start + UInt16(index - 1) * 16
        let frame = ChargerProtocol.writeBytesFrame(register: register, bytes: payload, address: address)
        guard await execute(frame, name: "写入第 \(index) 组名称", function: ChargerCommandConfig.writeAckFunc,
                            reportSuccess: false) else { return false }
        guard await performControl(.saveApplication, reportSuccess: false) else {
            controlToast = "名称已写入，设备未确认保存：\(controlToast ?? "无保存应答")"
            return false
        }
        let read = ChargerProtocol.settingsFrame(block: .alias, address: address)
        guard await execute(read, name: "回读参数组名称", function: ChargerCommandConfig.settingsAckFunc) else { return false }
        guard aliasNames[index] == trimmed else {
            controlToast = "第 \(index) 组名称回读不一致：\(aliasNames[index] ?? "设备未设置别名")"
            return false
        }
        rememberRemoteSetting(frame)
        controlToast = "第 \(index) 组名称「\(trimmed)」已保存并回读"
        return true
    }

    // MARK: - 设备维护

    func changePassword(level: Int, newPassword: String) async -> Bool {
        guard currentAuth >= 5, (1...5).contains(level), remoteDevice == nil else {
            controlToast = "修改密码需蓝牙直连和 5 级权限"
            return false
        }
        let length = level == 5 ? 12 : 8
        let bytes = Array(newPassword.utf8)
        guard bytes.count == length, bytes.allSatisfy({ (0x21...0x7E).contains($0) }) else {
            controlToast = "请输入 \(length) 个英文、数字或可打印符号"
            return false
        }
        let register = UInt16(0xBA + (level - 1) * 8)
        let frame = ChargerProtocol.writeBytesFrame(register: register, bytes: bytes, address: address)
        guard await execute(frame, name: "修改 \(level) 级密码", function: ChargerCommandConfig.writeAckFunc,
                            reportSuccess: false, sensitive: true) else { return false }
        return await performControl(.saveApplication)
    }

    func readServiceBlock(_ block: ChargerSettingsBlock) async -> Bool {
        await execute(ChargerProtocol.settingsFrame(block: block, address: address),
                      name: "读取\(block.title)", function: ChargerCommandConfig.settingsAckFunc)
    }

    func refreshProtectionCounts() async -> Bool {
        await execute(ChargerProtocol.protectNumFrame(address: address),
                      name: "读取保护次数", function: ChargerCommandConfig.protectNumAckFunc)
    }

    func refreshBluetoothSettings() async -> Bool {
        let register = ChargerProtocol.bluetoothParametersRegister
        let length = UInt8(ChargerProtocol.bluetoothParametersLength)
        return await bluetoothCommand(register, data: [length], name: "读取蓝牙参数")
    }

    func setBluetoothName(_ name: String) async -> Bool {
        let bytes = Array(name.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard !bytes.isEmpty, bytes.count <= 20, !bytes.contains(where: { $0 < 0x20 || $0 == 0x7F }) else {
            controlToast = "蓝牙名称需为 1～20 字节，且不能含控制字符"
            return false
        }
        let payload = bytes + Array(repeating: UInt8(0), count: 20 - bytes.count)
        guard await bluetoothCommand(ChargerProtocol.bluetoothNameRegister, data: payload, name: "修改蓝牙名称"),
              await bluetoothCommand(ChargerProtocol.bluetoothSaveRegister, name: "保存蓝牙参数"),
              await refreshBluetoothSettings() else { return false }
        let matches = bluetoothSettings?.name == String(decoding: bytes, as: UTF8.self)
        controlToast = matches ? "蓝牙名称已保存" : "蓝牙名称回读不一致"
        return matches
    }

    func setBluetoothPairingCode(_ code: UInt16) async -> Bool {
        let payload = [UInt8(truncatingIfNeeded: code), UInt8(code >> 8)]
        guard await bluetoothCommand(ChargerProtocol.bluetoothPairingCodeRegister, data: payload, name: "修改充电器配对码"),
              await bluetoothCommand(ChargerProtocol.bluetoothSaveRegister, name: "保存蓝牙参数"),
              await refreshBluetoothSettings() else { return false }
        let matches = bluetoothSettings?.pairingCode == code
        controlToast = matches ? "配对码已保存" : "配对码回读不一致"
        return matches
    }

    func setBluetoothPeer(_ addressText: String) async -> Bool {
        let pieces = addressText.replacingOccurrences(of: "-", with: ":")
            .split(separator: ":", omittingEmptySubsequences: false)
        let bytes = pieces.compactMap { $0.count == 2 ? UInt8($0, radix: 16) : nil }
        guard pieces.count == 6, bytes.count == 6, bytes.contains(where: { $0 != 0xFF }) else {
            controlToast = "请输入 6 组十六进制蓝牙地址"
            return false
        }
        guard await bluetoothCommand(ChargerProtocol.bluetoothPeerRegister, data: bytes, name: "设置保护板地址"),
              await bluetoothCommand(ChargerProtocol.bluetoothSaveRegister, name: "保存蓝牙参数"),
              await refreshBluetoothSettings() else { return false }
        let expected = bytes.contains(where: { $0 != 0 })
            ? bytes.map { String(format: "%02X", $0) }.joined(separator: ":") : nil
        let matches = bluetoothSettings?.pairedBMS == expected
        controlToast = matches ? "保护板地址已保存" : "保护板地址回读不一致"
        return matches
    }

    func resetBluetoothLink() async -> Bool {
        await bluetoothCommand(ChargerProtocol.bluetoothResetLinkRegister, name: "重置蓝牙连接")
    }

    func restartBluetooth() async -> Bool {
        await bluetoothCommand(ChargerProtocol.bluetoothRestartRegister, name: "重启蓝牙模块")
    }

    private func bluetoothCommand(_ register: UInt16, data: [UInt8] = [], name: String) async -> Bool {
        let frame = ChargerProtocol.bluetoothFrame(register: register, data: data, address: address)
        return await execute(frame, name: name, function: ChargerProtocol.bluetoothReply)
    }

    private func handleBluetoothAck(_ frame: ChargerFrame) {
        if frame.data.count == 128, historyRange?.contains(frame.register) == true {
            historyBlocks[frame.register] = ChargerProtocol.parseHistoryRecords(frame.data)
            return
        }
        if frame.register == ChargerProtocol.bluetoothParametersRegister,
           let settings = ChargerBluetoothSettings.parse(frame.data) {
            bluetoothSettings = settings
        }
        guard let command = pendingCommand, command.sent, command.function == ChargerProtocol.bluetoothReply,
              command.register == frame.register else { return }
        switch frame.register {
        case ChargerProtocol.bluetoothParametersRegister:
            guard ChargerBluetoothSettings.parse(frame.data) != nil else { return }
        case ChargerProtocol.bluetoothNameRegister, ChargerProtocol.bluetoothPairingCodeRegister, ChargerProtocol.bluetoothPeerRegister:
            guard frame.data == command.payload else { return }
        default:
            guard frame.data.isEmpty || frame.data == [0] else {
                finishCommand(false, message: "\(command.name)失败：设备返回 \(frame.data[0])")
                return
            }
        }
        finishCommand(true, message: nil)
    }

    // MARK: - 历史数据

    /// 读取一批监控采样分包，按包号归位，补包后按原顺序发布。
    func fetchHistory(append: Bool = false) async {
        guard connected, !isReadingHistory, pendingCommand == nil else { return }
        if !append {
            historyRecords.removeAll()
            savedHistoryBlocks.removeAll()
            nextHistoryStart = 1
            historyCanLoadMore = false
            historyNeedsRetry = false
        }
        let count = UInt16(ChargerCommandConfig.historyPageSize)
        let start = nextHistoryStart
        guard start <= UInt16.max - count else { return }
        let range = start..<(start + count)
        let session = settingsSession
        historyRange = range
        historyBlocks = savedHistoryBlocks.filter { range.contains($0.key) }
        isReadingHistory = true
        historyStatus = "读取中…"
        defer {
            if settingsSession == session {
                historyRange = nil
                historyBlocks.removeAll()
                isReadingHistory = false
            }
        }
        do {
            try await send(ChargerProtocol.monitorHistoryFrame(start: start, count: UInt8(count), address: address))
            for _ in 0..<30 where historyBlocks.count < Int(count) {
                try await Task.sleep(nanoseconds: 100_000_000)
                guard settingsSession == session, connected else { return }
            }
            if !historyBlocks.isEmpty, historyBlocks.count < Int(count), pendingCommand == nil {
                var received: UInt16 = 0
                for seq in historyBlocks.keys { received |= 1 << (seq - start) }
                try await send(ChargerProtocol.monitorHistoryRetryFrame(received: received, address: address))
                for _ in 0..<20 where historyBlocks.count < Int(count) {
                    try await Task.sleep(nanoseconds: 100_000_000)
                    guard settingsSession == session, connected else { return }
                }
            }
        } catch {
            guard settingsSession == session else { return }
            historyStatus = "读取历史采样失败：\(error.localizedDescription)"
            return
        }
        let received = historyBlocks.count
        guard received > 0 else {
            historyStatus = "设备未返回历史采样"
            historyCanLoadMore = append
            historyNeedsRetry = append
            return
        }
        savedHistoryBlocks.merge(historyBlocks) { _, newer in newer }
        historyRecords = savedHistoryBlocks.keys.sorted().flatMap { savedHistoryBlocks[$0] ?? [] }
        let hasSamples = historyBlocks.values.contains { !$0.isEmpty }
        historyNeedsRetry = received < Int(count)
        historyCanLoadMore = historyNeedsRetry || hasSamples
        if historyNeedsRetry {
            historyStatus = "已读取 \(historyRecords.count) 条，\(Int(count) - received) 个分包未返回"
        } else {
            nextHistoryStart = range.upperBound
            historyStatus = hasSamples ? "已读取 \(historyRecords.count) 条" : "已读到历史采样末尾"
        }
    }

    func fetchSystemLogs(append: Bool = false) async {
        guard connected, !isReadingSystemLogs, pendingCommand == nil else { return }
        if !append {
            nextSystemLog = 0
            systemLogs.removeAll()
            systemLogsCanLoadMore = false
        }
        let session = settingsSession
        isReadingSystemLogs = true
        systemLogStatus = "读取中…"
        defer {
            if settingsSession == session { isReadingSystemLogs = false }
        }
        var reachedEnd = false
        for _ in 0..<10 {
            guard settingsSession == session, connected else { return }
            guard nextSystemLog < 700 else {
                reachedEnd = true
                break
            }
            let before = systemLogs.count
            let frame = ChargerProtocol.historyFrame(page: nextSystemLog, address: address)
            guard await execute(frame, name: "读取系统日志", function: ChargerCommandConfig.logAckFunc) else {
                if settingsSession == session {
                    systemLogStatus = controlToast ?? "读取失败"
                    systemLogsCanLoadMore = !systemLogs.isEmpty
                }
                return
            }
            guard systemLogs.count > before else {
                reachedEnd = true
                break
            }
            nextSystemLog += 1
        }
        if settingsSession == session {
            systemLogsCanLoadMore = !reachedEnd
            systemLogStatus = systemLogs.isEmpty ? "暂无系统日志" : "已读取 \(systemLogs.count) 条\(reachedEnd ? " · 已到末尾" : "")"
        }
    }

    private func handleSystemLogAck(_ frame: ChargerFrame) {
        guard let command = pendingCommand, command.sent,
              command.function == ChargerCommandConfig.logAckFunc, command.register == frame.register else { return }
        if let record = ChargerSystemLog.parse(register: frame.register, data: frame.data) {
            systemLogs.append(record)
        } else if !frame.data.isEmpty {
            finishCommand(false, message: "系统日志回包格式异常")
            return
        }
        finishCommand(true, message: nil)
    }

    /// 最近一条保护标志位（历史记录或实时帧）
    var latestProtectionFlags: UInt64? {
        if case .protection(let flags)? = historyRecords.last(where: {
            if case .protection = $0 { return true }
            return false
        }) { return flags }
        if let rt = realtime, rt.protectFlags != 0 { return rt.protectFlags }
        return nil
    }

    private func appendLog(_ text: String) {
        let entry = "\(Date().formatted(.dateTime.hour().minute().second()))  \(text)"
        logs.append(entry)
        if logs.count > 60 { logs.removeFirst(logs.count - 60) }
    }

    func clearControlFailure() {
        lastControlFailure = nil
        controlUnlockLevel = nil
    }

    /// UI toast 用完后清除
    func clearToast() {
        controlToast = nil
    }
}
