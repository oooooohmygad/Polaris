import Foundation

/// 全软件统一诊断日志总线（线程安全、始终低开销常驻内存环形缓冲）：
/// - 收拢 Polaris 全模块运行日志：APP / CLOUD / POWER / CARPLAY / BLE-HOST / BMS / AUDIO / ISLAND / DEVICE / INTENT；
/// - 当 `PolarisInstrumentSession`（原生仪表运行时）就绪后自动回放启动期缓冲并实时转发到统一日志库，
///   使用户在「我的 → 诊断日志」里看到并导出的 `Polaris-Log-*.txt` 是一份真正的全软件排查日志；
/// - 写入前做敏感词脱敏，配合 `DiagnosticLogStore` 的隐私脱敏规则，默认安全可分享。
final class PolarisDiagnosticLog: @unchecked Sendable {
    static let shared = PolarisDiagnosticLog()

    struct Entry: Sendable {
        let timestamp: Date
        let category: String
        let message: String
    }

    private let lock = NSLock()
    private var buffer: [Entry] = []
    private let maxBufferedEntries = 2000
    private var forwarder: ((_ category: String, _ message: String) -> Void)?
    private let timeFormatter: DateFormatter

    private static let sensitiveMarkers = [
        "passphrase", "password", "encryptedHUID", "privateKey", "refreshToken", "accessToken"
    ]

    private init() {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        self.timeFormatter = df
    }

    /// 任意线程调用：记录全软件诊断日志。
    static func log(_ category: String, _ message: String) {
        shared.append(category: category, message: message)
    }

    func append(category: String, message: String) {
        let cleaned = Self.sanitize(message)
        let entry = Entry(timestamp: Date(), category: category, message: cleaned)
        let sink: ((String, String) -> Void)?
        lock.lock()
        buffer.append(entry)
        if buffer.count > maxBufferedEntries {
            buffer.removeFirst(buffer.count - maxBufferedEntries)
        }
        sink = forwarder
        lock.unlock()
        sink?(category, cleaned)
    }

    /// 挂载统一日志后端（如 `DashboardController.logStore`）：
    /// 先按时间顺序回放启动期尚未转发的历史日志，再接收后续实时日志。
    func attachForwarder(_ sink: @escaping (_ category: String, _ message: String) -> Void) {
        let pending: [(String, String)]
        lock.lock()
        forwarder = sink
        pending = buffer.map { entry in
            let stamp = timeFormatter.string(from: entry.timestamp)
            return (entry.category, "[\(stamp)] \(entry.message)")
        }
        lock.unlock()
        for (category, message) in pending {
            sink(category, message)
        }
    }

    func detachForwarder() {
        lock.lock()
        forwarder = nil
        lock.unlock()
    }

    /// 供未挂载原生运行时（或独立导出）时的全量快照文本。
    func snapshotLines() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return buffer.map { entry in
            "\(timeFormatter.string(from: entry.timestamp)) [\(entry.category)] \(entry.message)"
        }
    }

    func clear() {
        lock.lock()
        buffer.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    private static func sanitize(_ message: String) -> String {
        var text = message
        for marker in sensitiveMarkers where text.localizedCaseInsensitiveContains(marker) {
            text = text.replacingOccurrences(of: marker, with: "[REDACTED]", options: .caseInsensitive)
        }
        return text
    }
}
