import Foundation
import Combine

/// 速牛计量模块 Store（SUNIU-Q 广播，FA 50 Modbus 变体协议）。
/// 每 400ms 轮询表1（实时）+ 表2（设备信息），与官方小程序节奏一致。
/// 匹配码 = 设备 6 位数字密码，官方小程序由服务器下发；App 内手动输入，本地持久化。
@MainActor
final class SuniuMeterStore: ObservableObject {
    static let shared = SuniuMeterStore()

    @Published private(set) var table1: SuniuTable1?
    @Published private(set) var table2: SuniuTable2?
    private(set) var peakVoltageDiff: Double?
    @Published private(set) var meterSnapshot: MeterSnapshot?
    @Published private(set) var lastError: String?
    @Published private(set) var isPolling = false
    @Published private(set) var logs: [String] = []
    /// 6 位数字匹配码（设备密码）。官方 app.js 默认 [8,8,8,8,8,8] = 888888（app.js:36 实锤），
    /// 登录后服务器可下发覆盖；iOS 无微信登录态拿不到下发值，默认 888888 与官方一致。
    /// 错码设备回错误帧（状态码 18），到详情页改匹配码即可。
    @Published var matchCodeText: String = {
        let stored = UserDefaults.standard.string(forKey: "device.suniu.matchCode") ?? ""
        // 旧版本占位值 666666 迁移为官方默认 888888
        if stored == "666666" {
            UserDefaults.standard.set("888888", forKey: "device.suniu.matchCode")
            return "888888"
        }
        return stored.isEmpty ? "888888" : stored
    }() {
        didSet {
            let clean = String(matchCodeText.filter { $0.isNumber }.prefix(6))
            UserDefaults.standard.set(clean, forKey: "device.suniu.matchCode")
        }
    }

    private weak var ble: DeviceBLEManager?
    private let pollLoop = DevicePollLoop()
    private var rxBuffer: [UInt8] = []
    /// 匹配码错误只提示一次，别每 400ms 刷日志
    private var matchCodeErrorShown = false
    /// 轮询周期计数：表1 为主，每 10 个周期让出一个读表2（设备单请求串行，见 pollOnce）
    private var pollTick = 0
    /// 在途写入的名称（写应答回来时拼日志用）
    private var pendingWriteLabel: String?

    /// 写命令增强 CRC 偏移（速牛服务器 computeSnCrc 按设备序列号下发；微信登录态限制 App 无法自动获取）。
    /// 默认 0（与官方小程序获取失败时的行为一致：JS null → +0）。设备回 128（校验错）时需要手动填。
    @Published var snCRCText: String = {
        UserDefaults.standard.string(forKey: "device.suniu.snCRC") ?? ""
    }() {
        didSet {
            let clean = String(snCRCText.filter { $0.isNumber }.prefix(5))
            UserDefaults.standard.set(clean, forKey: "device.suniu.snCRC")
        }
    }
    var snCRCOffset: UInt16 { UInt16(snCRCText) ?? 0 }

    private var matchCode: [UInt8] { SuniuMeterProtocol.matchCode(from: matchCodeText) }

    func attach(_ ble: DeviceBLEManager) {
        self.ble = ble
        rxBuffer = []
        appendLog("速牛计量协议就绪（SUNIU-Q FA 50，匹配码 \(matchCodeText)）")
        ble.registerDataHandler("suniuMeter", kind: .meterSuniu) { [weak self] data in
            Task { @MainActor in _ = self?.feed(data) }
        }
    }

    /// 4G 上行需要发送多段 BLE 通知，间隔比直连轮询更长。
    func remotePollCmds(matchCodeText: String? = nil) -> [[String: Any]] {
        let matchCode = matchCodeText.map(SuniuMeterProtocol.matchCode(from:)) ?? self.matchCode
        var cmds: [[String: Any]] = []
        if let frame = SuniuMeterProtocol.table1Frame(matchCode: matchCode) {
            cmds.append(["hex": frame.map { String(format: "%02X", $0) }.joined(), "ms": 1250, "delay": 0])
        }
        if let frame = SuniuMeterProtocol.table2Frame(matchCode: matchCode) {
            cmds.append(["hex": frame.map { String(format: "%02X", $0) }.joined(), "ms": 10000, "delay": 625])
        }
        return cmds
    }

    func deactivate() {
        ble?.unregisterDataHandler("suniuMeter")
        stopPolling()
    }

    func startPolling() {
        isPolling = true
        matchCodeErrorShown = false
        pollTick = 0
        pollLoop.start(
            interval: { 0.4 },
            tick: { [weak self] in await self?.pollOnce() }
        )
    }

    func stopPolling() {
        pollLoop.stop()
        isPolling = false
    }

    func clearCache(preservingConfiguration: Bool = false) {
        peakVoltageDiff = nil
        table1 = nil
        if !preservingConfiguration { table2 = nil }
        meterSnapshot = nil
        lastError = nil
        logs = []
        rxBuffer = []
        matchCodeErrorShown = false
    }

    private func pollOnce() async {
        guard let ble, ble.isConnected(.meterSuniu) else { return }
        // b475 真机实锤：设备一次只处理一个请求，同周期连发表1+表2 时表2 全部被吞（官方 modBusHandle
        // 是 isProcessing 串行队列，一次一帧等应答）。改为每周期单发：表1 为主（实时性），
        // 每 10 个周期（约 4s）让出一个周期读表2（设备信息，低频足够）。
        pollTick += 1
        let readTable2 = pollTick % 10 == 3
        let frame: Data?
        if readTable2 {
            frame = SuniuMeterProtocol.table2Frame(matchCode: matchCode)
        } else {
            frame = SuniuMeterProtocol.table1Frame(matchCode: matchCode)
        }
        guard let frame else {
            if lastError != "请先在详情页设置 6 位数字匹配码" {
                lastError = "请先在详情页设置 6 位数字匹配码"
                appendLog("匹配码未设置或格式不对，暂停读取")
            }
            return
        }
        do {
            try await ble.write(frame, kind: .meterSuniu)
        } catch {
            lastError = error.localizedDescription
            appendLog("读取失败：\(error.localizedDescription)")
        }
    }

    func discardPartialResponse() {
        rxBuffer.removeAll(keepingCapacity: true)
    }

    @discardableResult
    func feed(_ data: Data) -> Bool {
        rxBuffer.append(contentsOf: data)
        var hasRealtime = false
        for frame in SuniuMeterProtocol.extractFrames(from: &rxBuffer) {
            let event = SuniuMeterProtocol.parse(frame)
            if case .table1? = event { hasRealtime = true }
            handle(event)
        }
        return hasRealtime
    }

    private func handle(_ event: SuniuMeterProtocol.Event?) {
        switch event {
        case .table1(let t1):
            if let diff = t1.reportedVoltageDiff {
                peakVoltageDiff = max(peakVoltageDiff ?? diff, diff)
            }
            table1 = t1
            publishMeter()
            if lastError != nil { lastError = nil }
        case .table2(let t2):
            table2 = t2
        case .writeOK:
            if let label = pendingWriteLabel {
                pendingWriteLabel = nil
                appendLog("\(label)：写入成功")
            }
        case .error(let code):
            if code == .matchCode {
                if !matchCodeErrorShown {
                    matchCodeErrorShown = true
                    lastError = "匹配码错误（\(code.rawValue)）：请到详情页「匹配码」填入设备 6 位数字密码"
                    appendLog(lastError!)
                }
            } else {
                lastError = "设备返回错误：\(code.message)（\(code.rawValue)）"
                appendLog(lastError!)
            }
        default:
            break
        }
    }

    private func publishMeter() {
        guard let t1 = table1 else { return }
        let status: String
        if t1.isCharging { status = "充电中" }
        else if t1.isDischarging { status = "放电中" }
        else if t1.statusRaw & 1 != 0 { status = "空载" }
        else if t1.statusRaw == 0 { status = "--" }
        else { status = "状态\(t1.statusRaw)" }
        meterSnapshot = MeterSnapshot(
            id: "suniu",
            source: .suniu,
            soc: t1.soc > 0 ? t1.soc : nil,
            totalVoltage: t1.totalVoltage > 0 ? t1.totalVoltage : nil,
            current: t1.totalCurrent,
            power: t1.realtimePower != 0 ? Double(t1.realtimePower) : (t1.totalVoltage * t1.totalCurrent),
            temperature: Double(t1.temperature),
            cellCount: (table2?.batterySeriesCount ?? 0) > 0 ? table2?.batterySeriesCount : nil,
            remainCapacity: t1.remainCapacityAh > 0 ? t1.remainCapacityAh : nil,
            remainMileage: t1.remainMileage > 0 ? Double(t1.remainMileage) : nil,
            statusText: status,
            updatedAt: Date(),
            voltageDiff: t1.voltageDiff > 0 ? t1.voltageDiff : nil,
            highestCell: t1.highestCell > 0 ? t1.highestCell : nil,
            lowestCell: t1.lowestCell > 0 ? t1.lowestCell : nil
        )
    }

    // MARK: - 参数写入（设置）

    /// 发送写帧。写应答由 handle(.writeOK) 记日志；设备错误码（如 128 校验错）走 lastError。
    func sendWriteFrame(_ frame: Data?, label: String) {
        guard let frame else {
            appendLog("\(label)：匹配码未就绪，无法写入")
            return
        }
        guard let ble, ble.isConnected(.meterSuniu) else {
            appendLog("\(label)：设备未连接")
            return
        }
        pendingWriteLabel = label
        appendLog("\(label)：写入中…")
        Task { [weak self] in
            do {
                try await ble.write(frame, kind: .meterSuniu)
            } catch {
                await MainActor.run {
                    self?.pendingWriteLabel = nil
                    self?.appendLog("\(label)：写入失败 \(error.localizedDescription)")
                }
            }
        }
    }

    /// 0x18 普通参数写。valueArray 由调用方按官方编码给（见 SuniuMeterProtocol.bytes*Big）
    func writeParameter(label: String, dataNumber: UInt8, startAddress: UInt8, readLength: UInt8, writeLength: UInt8, valueArray: [UInt8]) {
        sendWriteFrame(
            SuniuMeterProtocol.writeFrame(
                dataNumber: dataNumber, startAddress: startAddress, readLength: readLength,
                writeLength: writeLength, valueArray: valueArray, matchCode: matchCode, snCRC: snCRCOffset
            ), label: label
        )
    }

    /// 0x20 校准写
    func writeSystem(label: String, dataNumber: UInt8, startAddress: UInt8?, writeLength: UInt8, valueArray: [UInt8]) {
        sendWriteFrame(
            SuniuMeterProtocol.writeSystemFrame(
                dataNumber: dataNumber, startAddress: startAddress,
                writeLength: writeLength, valueArray: valueArray, matchCode: matchCode, snCRC: snCRCOffset
            ), label: label
        )
    }

    /// 0x31 操作命令（清零/重启）
    func writeOperating(label: String, dataNumber: UInt8, startAddress: UInt8, writeLength: UInt8) {
        sendWriteFrame(
            SuniuMeterProtocol.operatingFrame(
                dataNumber: dataNumber, startAddress: startAddress,
                writeLength: writeLength, valueArray: [0], matchCode: matchCode, snCRC: snCRCOffset
            ), label: label
        )
    }

    /// 详情页保存匹配码等用户操作补充一条日志（appendLog 仅供内部使用）
    func appendUserNote(_ text: String) {
        appendLog(text)
    }

    /// 匹配码更正后清除错误横幅（lastError 是 private(set)，外部走这里）
    func clearError() {
        lastError = nil
        matchCodeErrorShown = false
    }

    private func appendLog(_ text: String) {
        // 调试模式关闭时直接丢弃：高频日志的字符串格式化开销平时不发生
        guard DebugModeStore.isLoggingEnabled else { return }
        logs.append("\(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)) \(text)")
        if logs.count > 40 { logs.removeFirst(logs.count - 40) }
    }
}
