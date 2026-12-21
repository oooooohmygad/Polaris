import Foundation

/// 水冷设备全特征抓包与日志数据源（潘驴科技水冷等蓝牙水冷设备）。
/// 连接后自动记录广播包、完整 GATT 服务与特征清单、全部可读特征初值及所有通知原始报文，
/// 支持导出为 `.txt` 文本文件供离线协议分析。
@MainActor
final class WaterCoolerStore: ObservableObject {
    static let shared = WaterCoolerStore()

    struct CharacteristicInfo: Identifiable, Equatable {
        let id: String
        let serviceUUID: String
        let characteristicUUID: String
        let properties: String
        var isNotifying: Bool
        var lastHex: String
        var lastCount: Int
        var updatedAt: Date?
    }

    struct LogEntry: Identifiable, Equatable {
        let id = UUID()
        let timestamp: Date
        let tag: String
        let serviceUUID: String
        let characteristicUUID: String
        let message: String
        let hex: String
        let ascii: String
        let byteCount: Int

        @MainActor
        var formattedLine: String {
            let ts = WaterCoolerStore.timeFormatter.string(from: timestamp)
            var parts = ["[\(ts)]", "[\(tag)]"]
            if !serviceUUID.isEmpty || !characteristicUUID.isEmpty {
                parts.append("SVC=\(serviceUUID.isEmpty ? "-" : serviceUUID) CHR=\(characteristicUUID.isEmpty ? "-" : characteristicUUID)")
            }
            if !message.isEmpty {
                parts.append(message)
            }
            if tag.hasPrefix("RX") || byteCount > 0 {
                parts.append("LEN=\(byteCount)")
            }
            if !hex.isEmpty {
                parts.append("HEX=\(hex)")
            }
            if !ascii.isEmpty {
                parts.append("ASCII=\"\(ascii)\"")
            }
            return parts.joined(separator: " ")
        }
    }

    @Published private(set) var deviceName = ""
    @Published private(set) var deviceID = ""
    @Published private(set) var advertisementSummary = ""
    @Published private(set) var services: [String] = []
    @Published private(set) var characteristics: [CharacteristicInfo] = []
    @Published private(set) var packetCount = 0
    @Published private(set) var lastPacketAt: Date?
    @Published private(set) var entries: [LogEntry] = []

    // MARK: - 潘驴科技水冷实时遥测与四模式状态（FFE0 / FFE1 Modbus RTU）

    @Published private(set) var temperatureC: Double?
    @Published private(set) var outputPercent: Int?
    @Published private(set) var reportedRPM: Int?
    @Published private(set) var currentMode: PanlvWaterCoolerMode?
    @Published private(set) var startTempC: Int?
    @Published private(set) var fullSpeedTempC: Int?
    @Published private(set) var stopTempC: Int?
    @Published private(set) var fixedSpeedPercent: Int = 100
    @Published private(set) var initialSpeedPercent: Int?
    @Published private(set) var isPolling = false
    @Published private(set) var isBusyCommand = false
    @Published private(set) var lastAckAt: Date?
    @Published var controlToast: String?

    /// 满速额定转速（RPM），用于将实时输出百分比换算为平均转速（默认 17500 RPM，对齐实机 100% 转速，可在设置页校准）
    @Published var ratedMaxRPM: Int = {
        let key = "device.waterCooler.ratedMaxRPM"
        let migKey = "device.waterCooler.ratedMaxRPM.migrated17500"
        let saved = UserDefaults.standard.integer(forKey: key)
        if !UserDefaults.standard.bool(forKey: migKey) {
            UserDefaults.standard.set(true, forKey: migKey)
            if saved == 17000 || saved == 5000 {
                UserDefaults.standard.set(PanlvWaterCoolerProtocol.defaultRatedMaxRPM, forKey: key)
                return PanlvWaterCoolerProtocol.defaultRatedMaxRPM
            }
        }
        return (1000...30000).contains(saved) ? saved : PanlvWaterCoolerProtocol.defaultRatedMaxRPM
    }() {
        didSet {
            let clamped = min(max(ratedMaxRPM, 1000), 30000)
            if clamped != ratedMaxRPM { ratedMaxRPM = clamped; return }
            UserDefaults.standard.set(clamped, forKey: "device.waterCooler.ratedMaxRPM")
        }
    }

    var hasLiveTelemetry: Bool { temperatureC != nil || outputPercent != nil }

    var averageRPM: Int? {
        guard let outputPercent else { return nil }
        return PanlvWaterCoolerProtocol.effectiveRPM(
            outputPercent: outputPercent,
            ratedMaxRPM: ratedMaxRPM,
            reportedRPM: reportedRPM
        )
    }

    var runningStatusText: String {
        guard let temp = temperatureC else { return "等待数据" }
        if temp >= 85 { return "高温告警" }
        if (outputPercent ?? 0) > 0 { return "运转中" }
        return "正常"
    }

    private weak var ble: DeviceBLEManager?
    private let decoder = PanlvWaterCoolerDecoder()
    private let pollLoop = DevicePollLoop()
    private var pollTick = 0
    private var needsFullSync = true
    private var pendingAckContinuation: CheckedContinuation<Bool, Never>?
    private static let maxEntries = 3000

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private static let fileStampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    var subscribedCount: Int {
        characteristics.filter(\.isNotifying).count
    }

    func attach(_ ble: DeviceBLEManager) {
        self.ble = ble
        if let dev = ble.connectedDevice(for: .waterCooler) {
            deviceName = dev.displayName
            deviceID = dev.id.uuidString
        }
        ble.registerWaterCoolerObserver(self)
        if ble.isConnected(.waterCooler) {
            startPolling()
        }
    }

    func deactivate() {
        // 断开时停轮询；仍处于蓝牙连接态时保持观察者与轮询，切页不丢遥测
        if ble?.isConnected(.waterCooler) != true {
            stopPolling()
        }
    }

    func startPolling() {
        guard !pollLoop.isRunning else { isPolling = true; return }
        isPolling = true
        needsFullSync = true
        pollTick = 0
        pollLoop.start(
            interval: { 2.0 },
            bootstrap: { [weak self] in
                // 稍等 350ms 待 FFE1 Notify 订阅完成再发首条 24 寄存器全量查询
                try? await Task.sleep(nanoseconds: 350_000_000)
                await self?.pollFullRegisters()
            },
            tick: { [weak self] in
                await self?.pollOnce()
            }
        )
    }

    func stopPolling() {
        pollLoop.stop()
        isPolling = false
        resolvePendingAck(false)
    }

    func clearCache() {
        stopPolling()
        decoder.reset()
        deviceName = ""
        deviceID = ""
        advertisementSummary = ""
        services = []
        characteristics = []
        packetCount = 0
        lastPacketAt = nil
        entries = []
        temperatureC = nil
        outputPercent = nil
        reportedRPM = nil
        currentMode = nil
        startTempC = nil
        fullSpeedTempC = nil
        stopTempC = nil
        fixedSpeedPercent = 100
        initialSpeedPercent = nil
        lastAckAt = nil
        controlToast = nil
    }

    func clearLogsOnly() {
        entries = []
        packetCount = 0
        lastPacketAt = nil
    }

    /// 切换水冷四模式（温控=1 / 转把=2 / 玩家=3 / 定速=0）
    func switchMode(_ mode: PanlvWaterCoolerMode) async {
        guard let ble, ble.isConnected(.waterCooler) else {
            showToast("水冷未连接")
            return
        }
        guard !isBusyCommand else { return }
        isBusyCommand = true
        defer { isBusyCommand = false }

        let frame = PanlvWaterCoolerProtocol.setModeFrame(mode)
        let ok = await writeCommandAndAwaitAck(frame, ble: ble, label: "切换\(mode.title)")
        if ok {
            currentMode = mode
            showToast("已切换至\(mode.title)")
            try? await Task.sleep(nanoseconds: 300_000_000)
            await pollRealtimeRegisters()
        } else {
            showToast("切换\(mode.title)未收到回执")
        }
    }

    /// 定速模式下设置目标输出百分比（0~100%，写入寄存器 0x0006）
    func setFixedSpeed(_ percent: Int) async {
        guard let ble, ble.isConnected(.waterCooler) else {
            showToast("水冷未连接")
            return
        }
        guard !isBusyCommand else { return }
        isBusyCommand = true
        defer { isBusyCommand = false }

        let clamped = min(max(percent, 0), 100)
        let frame = PanlvWaterCoolerProtocol.setFixedSpeedFrame(clamped)
        let ok = await writeCommandAndAwaitAck(frame, ble: ble, label: "设置定速输出 \(clamped)%")
        if ok {
            fixedSpeedPercent = clamped
            showToast("定速输出已设为 \(clamped)%")
            try? await Task.sleep(nanoseconds: 300_000_000)
            await pollRealtimeRegisters()
        } else {
            showToast("定速输出写入未确认")
        }
    }

    func refreshAllNow() {
        Task { await pollFullRegisters() }
    }

    // MARK: - 轮询与写命令

    private func pollOnce() async {
        guard !isBusyCommand else { return }
        pollTick += 1
        if needsFullSync || currentMode == nil || pollTick % 15 == 0 {
            await pollFullRegisters()
        } else {
            await pollRealtimeRegisters()
        }
    }

    private func pollFullRegisters() async {
        guard let ble, ble.isConnected(.waterCooler) else { return }
        do {
            try await ble.write(PanlvWaterCoolerProtocol.fullReadFrame, kind: .waterCooler, useResponse: true)
            needsFullSync = false
        } catch {
            append(tag: "TX-ERR", serviceUUID: "FFE0", characteristicUUID: "FFE1", message: "全量查询失败：\(error.localizedDescription)")
        }
    }

    private func pollRealtimeRegisters() async {
        guard let ble, ble.isConnected(.waterCooler) else { return }
        do {
            try await ble.write(PanlvWaterCoolerProtocol.realtimeReadFrame, kind: .waterCooler, useResponse: true)
        } catch {
            append(tag: "TX-ERR", serviceUUID: "FFE0", characteristicUUID: "FFE1", message: "实时查询失败：\(error.localizedDescription)")
        }
    }

    private func writeCommandAndAwaitAck(_ frame: Data, ble: DeviceBLEManager, label: String) async -> Bool {
        let hex = frame.map { String(format: "%02X", $0) }.joined(separator: " ")
        append(tag: "TX-CMD", serviceUUID: "FFE0", characteristicUUID: "FFE1", message: label, hex: hex, byteCount: frame.count)
        do {
            try await ble.write(frame, kind: .waterCooler, useResponse: true)
        } catch {
            append(tag: "TX-ERR", serviceUUID: "FFE0", characteristicUUID: "FFE1", message: "\(label)失败：\(error.localizedDescription)")
            return false
        }
        return await withCheckedContinuation { continuation in
            resolvePendingAck(false)
            pendingAckContinuation = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                self?.resolvePendingAck(false)
            }
        }
    }

    private func resolvePendingAck(_ ok: Bool) {
        guard let cont = pendingAckContinuation else { return }
        pendingAckContinuation = nil
        cont.resume(returning: ok)
    }

    private func showToast(_ text: String) {
        controlToast = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if self?.controlToast == text { self?.controlToast = nil }
        }
    }

    /// 安全只读：重新读取水冷设备全部带 `.read` 属性的特征值，方便观察状态变化
    func readAllReadableCharacteristics() {
        ble?.readAllWaterCoolerCharacteristics()
    }

    // MARK: - 来自 DeviceBLEManager 的采集事件

    func recordConnectionStart(device: BLEDevice, advSummary: String?) {
        deviceName = device.displayName
        deviceID = device.id.uuidString
        if let advSummary, !advSummary.isEmpty {
            advertisementSummary = advSummary
            append(tag: "ADV", message: advSummary)
        }
        append(tag: "CONN", message: "设备=\(device.displayName) ID=\(device.id.uuidString) RSSI=\(device.rssi)")
    }

    func recordGATTTable(services: [String], characteristics: [CharacteristicInfo]) {
        self.services = services
        self.characteristics = characteristics
        append(tag: "GATT", message: "发现 \(services.count) 个服务 / \(characteristics.count) 个特征：\(services.joined(separator: ", "))")
        for c in characteristics {
            append(
                tag: "CHAR",
                serviceUUID: c.serviceUUID,
                characteristicUUID: c.characteristicUUID,
                message: "PROPS=[\(c.properties)]"
            )
        }
    }

    func recordNotificationState(serviceUUID: String, characteristicUUID: String, isNotifying: Bool, error: String?) {
        let key = "\(serviceUUID)|\(characteristicUUID)"
        if let idx = characteristics.firstIndex(where: { $0.id == key }) {
            characteristics[idx].isNotifying = isNotifying
        }
        if let error {
            append(tag: "SUB-ERR", serviceUUID: serviceUUID, characteristicUUID: characteristicUUID, message: error)
        } else {
            append(tag: "SUB", serviceUUID: serviceUUID, characteristicUUID: characteristicUUID, message: isNotifying ? "订阅成功" : "订阅关闭")
        }
    }

    func recordPacket(serviceUUID: String, characteristicUUID: String, isNotifying: Bool, data: Data) {
        let now = Date()
        let spacedHex = data.map { String(format: "%02X", $0) }.joined(separator: " ")
        let ascii = Self.printableASCII(data)
        packetCount += 1
        lastPacketAt = now

        let key = "\(serviceUUID)|\(characteristicUUID)"
        if let idx = characteristics.firstIndex(where: { $0.id == key }) {
            characteristics[idx].lastHex = spacedHex
            characteristics[idx].lastCount += 1
            characteristics[idx].updatedAt = now
        }
        append(
            tag: isNotifying ? "RX-NOTIFY" : "RX-READ",
            serviceUUID: serviceUUID,
            characteristicUUID: characteristicUUID,
            hex: spacedHex,
            ascii: ascii,
            byteCount: data.count
        )

        // 解码潘驴水冷 FFE0/FFE1 实时遥测与 "OK" 写入回执
        if (serviceUUID == "FFE0" || characteristicUUID == "FFE1"), !data.isEmpty {
            for event in decoder.feed(data) {
                switch event {
                case .writeAck:
                    lastAckAt = now
                    resolvePendingAck(true)
                case .snapshot(let snap):
                    temperatureC = snap.temperatureC
                    outputPercent = snap.outputPercent
                    if let mode = snap.mode { currentMode = mode }
                    if let v = snap.startTempC { startTempC = v }
                    if let v = snap.fullSpeedTempC { fullSpeedTempC = v }
                    if let v = snap.stopTempC { stopTempC = v }
                    if let v = snap.fixedSpeedPercent { fixedSpeedPercent = v }
                    if let v = snap.initialSpeedPercent { initialSpeedPercent = v }
                    if let rpm = snap.reportedRPM { reportedRPM = rpm }
                }
            }
        }
    }

    func recordEvent(tag: String, message: String) {
        append(tag: tag, message: message)
    }

    // MARK: - 导出日志文本与文件

    func buildExportText() -> String {
        var header: [String] = [
            "=== POLARIS 水冷 BLE 原始采集日志 ===",
            "导出时间: \(ISO8601DateFormatter().string(from: Date()))",
            "设备名称: \(deviceName.isEmpty ? "未知" : deviceName)",
            "设备标识: \(deviceID.isEmpty ? "未知" : deviceID)",
            "广播信息: \(advertisementSummary.isEmpty ? "无（可能为记忆直连）" : advertisementSummary)",
            "服务清单 (\(services.count)): \(services.joined(separator: ", "))",
            "特征清单 (\(characteristics.count)):"
        ]
        for c in characteristics {
            header.append("  - SVC=\(c.serviceUUID) CHR=\(c.characteristicUUID) PROPS=[\(c.properties)] NOTIFY=\(c.isNotifying) COUNT=\(c.lastCount) LAST=\(c.lastHex)")
        }
        header.append("累计原始报文: \(packetCount) 条 · 日志条数: \(entries.count)")
        header.append("=== RAW LOG BEGIN ===")
        let body = entries.map(\.formattedLine)
        return (header + body + ["=== RAW LOG END ==="]).joined(separator: "\n")
    }

    /// 写入临时文件供系统分享面板导出（AirDrop / 文件 / 微信）
    func writeExportFile() -> URL? {
        let stamp = Self.fileStampFormatter.string(from: Date())
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Polaris-WaterCooler-Log-\(stamp).txt")
        do {
            try buildExportText().write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    // MARK: - 内部工具

    private func append(
        tag: String,
        serviceUUID: String = "",
        characteristicUUID: String = "",
        message: String = "",
        hex: String = "",
        ascii: String = "",
        byteCount: Int = 0
    ) {
        entries.append(LogEntry(
            timestamp: Date(),
            tag: tag,
            serviceUUID: serviceUUID,
            characteristicUUID: characteristicUUID,
            message: message,
            hex: hex,
            ascii: ascii,
            byteCount: byteCount
        ))
        if entries.count > Self.maxEntries {
            entries.removeFirst(entries.count - Self.maxEntries)
        }
    }

    private static func printableASCII(_ data: Data) -> String {
        let chars = data.map { byte -> Character in
            (byte >= 0x20 && byte <= 0x7E) ? Character(UnicodeScalar(byte)) : "."
        }
        let s = String(chars)
        return s.contains(where: { $0 != "." }) ? s : ""
    }
}
