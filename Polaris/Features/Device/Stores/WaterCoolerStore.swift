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

    private weak var ble: DeviceBLEManager?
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
    }

    func deactivate() {
        // 保持观察者注册直到断开或清缓存，避免离页丢包；由 BLE 连接态驱动
    }

    func clearCache() {
        deviceName = ""
        deviceID = ""
        advertisementSummary = ""
        services = []
        characteristics = []
        packetCount = 0
        lastPacketAt = nil
        entries = []
    }

    func clearLogsOnly() {
        entries = []
        packetCount = 0
        lastPacketAt = nil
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
            .appendingPathComponent("polaris-watercooler-\(stamp).txt")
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
