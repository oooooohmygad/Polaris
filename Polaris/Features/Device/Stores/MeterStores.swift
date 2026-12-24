import Foundation

// MARK: - 计量模块统一快照（BMS 页叠加显示用）

struct MeterSnapshot: Identifiable {
    enum Source: String {
        case blueBabe = "蓝宝计量"
        case zx = "zx计量"
        case dl = "达锂计量"
        case luxing = "陆行计量"
        case suniu = "速牛计量"
    }

    let id: String
    let source: Source
    let soc: Double?
    let totalVoltage: Double?
    let current: Double?
    let power: Double?
    let temperature: Double?
    let cellCount: Int?
    let remainCapacity: Double?
    let remainMileage: Double?
    let statusText: String
    let updatedAt: Date
    /// 单体压差（V），蓝宝表1 直读；zx 由保护板帧补；陆行实时块直读
    var voltageDiff: Double? = nil
    /// 最高/最低单体电压（V），目前陆行直读
    var highestCell: Double? = nil
    var lowestCell: Double? = nil

    var isStale: Bool { Date().timeIntervalSince(updatedAt) > 8 }
}

extension MeterSnapshot {
    /// 换算成保护板口径的实时帧，供 CarPlay 叠画 / 保护板页复用同一套渲染。
    /// 计量模块只有整包数据，单体电压/MOS 状态等字段留空，由调用方按需补。
    var asRealtime: BMSRealtime {
        var rt = BMSRealtime()
        rt.soc = Int((soc ?? 0).rounded())
        rt.totalVoltage = totalVoltage ?? 0
        rt.current = current ?? 0
        rt.power = Int((power ?? 0).rounded())
        rt.cellCount = cellCount ?? 0
        rt.voltageDiff = voltageDiff ?? 0
        rt.highestCell = highestCell ?? 0
        rt.lowestCell = lowestCell ?? 0
        if let temperature { rt.temperatures = [Int(temperature.rounded())] }
        rt.remainingCapacity = remainCapacity ?? 0
        rt.flowOverride = statusText
        rt.rawHex = ""
        return rt
    }
}

// MARK: - 蓝宝计量模块 Store

@MainActor
final class BlueBabeMeterStore: ObservableObject {
    static let shared = BlueBabeMeterStore()

    @Published private(set) var snapshot: MeterSnapshot?
    @Published private(set) var table1: BlueBabeTable1?
    @Published private(set) var table2: BlueBabeTable2?
    @Published private(set) var lastError: String?
    @Published private(set) var isPolling = false
    @Published private(set) var logs: [String] = []
    /// 6 位匹配码（设备密码），持久化；错码时设备回 0x12（原版错误码表 18=匹配码错误）
    @Published var matchCodeText: String = {
        let stored = UserDefaults.standard.string(forKey: "device.bluebabe.matchCode") ?? ""
        return stored.isEmpty ? "666666" : stored
    }() {
        didSet {
            let clean = String(matchCodeText.filter { $0.isNumber }.prefix(6))
            UserDefaults.standard.set(clean, forKey: "device.bluebabe.matchCode")
        }
    }

    private weak var ble: DeviceBLEManager?
    private let pollLoop = DevicePollLoop()
    private var rxBuffer: Data = Data()
    private var dashboardSession = UUID()
    /// 写应答日志节流：轮询 400ms 一次，逐条记录会把 @Published logs 打成高频变更
    private var ackCount = 0
    private var lastAckLogAt = Date.distantPast
    private var attachedConnectionToken: UUID?
    private var isHandlerAttached = false

    private var matchCode: [UInt8] { BlueBabeMeterProtocol.matchCode(from: matchCodeText) }

    func attach(_ ble: DeviceBLEManager) {
        let token = ble.connectionToken(for: .meterBlueBabe)
        if let token, attachedConnectionToken == token, self.ble === ble, isHandlerAttached { return }
        self.ble = ble
        attachedConnectionToken = token
        isHandlerAttached = true
        dashboardSession = UUID()
        snapshot = nil
        table1 = nil
        table2 = nil
        rxBuffer = Data()
        let ticket = dashboardSession
        appendLog("蓝宝计量协议就绪（匹配码 \(matchCodeText)）")
        ble.registerDataHandler("bluebabeMeter", kind: .meterBlueBabe) { [weak self] data in
            Task { @MainActor in
                guard let self, self.dashboardSession == ticket else { return }
                self.feed(data)
            }
        }
    }

    func deactivate() {
        dashboardSession = UUID()
        attachedConnectionToken = nil
        isHandlerAttached = false
        snapshot = nil
        ble?.unregisterDataHandler("bluebabeMeter")
        stopPolling()
    }

    func ensureConnectedPolling(_ ble: DeviceBLEManager) {
        guard ble.isConnected(.meterBlueBabe) else { return }
        attach(ble)
        if !isPolling || !pollLoop.isRunning {
            startPolling()
        }
    }

    func startPolling() {
        isPolling = true
        var tick = 0
        pollLoop.start(
            interval: { 0.25 },
            tick: { [weak self] in
                await self?.pollOnce(readTable2: tick % 10 == 0)
                tick += 1
            }
        )
    }

    func stopPolling() {
        pollLoop.stop()
        isPolling = false
    }

    func clearCache() {
        snapshot = nil
        table1 = nil
        table2 = nil
        lastError = nil
        logs = []
        rxBuffer = Data()
        ackCount = 0
        lastAckLogAt = Date.distantPast
    }

    private func pollOnce(readTable2: Bool) async {
        guard let ble, ble.isConnected(.meterBlueBabe) else { return }
        do {
            let frame1 = BlueBabeMeterProtocol.readFrame(dataNumber: 1, start: 0, length: 117, matchCode: matchCode)
            try await ble.write(frame1, kind: .meterBlueBabe)
            if readTable2 {
                try? await Task.sleep(nanoseconds: 80_000_000)
                let frame2 = BlueBabeMeterProtocol.readFrame(dataNumber: 2, start: 0, length: 134, matchCode: matchCode)
                try await ble.write(frame2, kind: .meterBlueBabe)
            }
        } catch {
            lastError = error.localizedDescription
            appendLog("读取失败：\(error.localizedDescription)")
        }
    }

    private func feed(_ data: Data) {
        // 设备首包自动捕获：连上后设备推 6 字节（每字节 ≤ 9）= 匹配码原始值。
        // 必须在进帧缓冲前处理——6 字节小包不含 FA 帧头，会被下方「对齐帧头」当杂散字节清掉。
        if let captured = BlueBabeMeterProtocol.capturedMatchCode(from: data) {
            let text = captured.map { String($0) }.joined()
            if text != matchCodeText {
                matchCodeText = text
                appendLog("已从设备首包捕获匹配码 \(text)，后续指令自动使用")
            }
            return
        }
        rxBuffer.append(data)
        var searchStart = rxBuffer.startIndex
        // 帧尾 E5 分帧：CRC 不符时 E5 可能是数据字节，继续向后找
        while let e5 = rxBuffer[searchStart...].firstIndex(of: 0xE5) {
            guard let fa = rxBuffer[searchStart...e5].firstIndex(of: 0xFA) else {
                searchStart = rxBuffer.index(after: e5)
                continue
            }
            let candidate = Data(rxBuffer[fa...e5])
            guard candidate.count >= 17 else {
                searchStart = rxBuffer.index(after: e5)
                continue
            }
            do {
                let response = try BlueBabeMeterProtocol.parse(candidate)
                rxBuffer.removeSubrange(fa...e5)
                searchStart = rxBuffer.startIndex
                handle(response)
            } catch BlueBabeError.cs {
                searchStart = rxBuffer.index(after: e5)
            } catch {
                rxBuffer.removeSubrange(fa...e5)
                searchStart = rxBuffer.startIndex
                lastError = error.localizedDescription
                appendLog("解析失败：\(error.localizedDescription)")
            }
        }
        // 对齐帧头：丢掉首个 FA 之前的杂散字节
        if let fa = rxBuffer.firstIndex(of: 0xFA), fa > rxBuffer.startIndex {
            rxBuffer.removeSubrange(rxBuffer.startIndex..<fa)
        }
        if rxBuffer.count > 512 { rxBuffer.removeAll() }
    }

    /// 表1 数据域 117 字节、表2 134 字节，按长度区分
    private func handle(_ response: BlueBabeMeterProtocol.Response) {
        switch response.command {
        case BlueBabeCommand.readParameters:
            if response.dataBytes.count >= 130 {
                applyTable2(BlueBabeMeterProtocol.parseTable2(response.dataHex))
            } else if response.dataBytes.count >= 110 {
                applyTable1(BlueBabeMeterProtocol.parseTable1(response.dataHex))
            }
        default:
            ackCount += 1
            let now = Date()
            if now.timeIntervalSince(lastAckLogAt) >= 5 {
                lastAckLogAt = now
                appendLog("写应答 ×\(ackCount)：\(response.dataHex.prefix(24))…")
                ackCount = 0
            }
        }
        lastError = nil
    }

    private func applyTable1(_ t: BlueBabeTable1) {
        table1 = t
        let snap = MeterSnapshot(
            id: "bluebabe",
            source: .blueBabe,
            soc: t.meterSOC,
            totalVoltage: t.meterVoltage,
            current: t.meterCurrent,
            power: t.meterPower,
            temperature: t.meterTemperature,
            cellCount: table2?.batterySeriesCount,
            remainCapacity: t.remainCapacity,
            remainMileage: t.remainingMileage,
            statusText: t.batteryStatus ?? "--",
            updatedAt: Date(),
            voltageDiff: t.voltageDiff
        )
        snapshot = snap
    }

    private func applyTable2(_ t: BlueBabeTable2) {
        table2 = t
    }

    // MARK: - 设备操作（校准 / 清记录 / 重启）

    func calibrateVoltage(_ volts: Double) async -> String {
        guard volts > 0 else { return "请输入有效电压" }
        return await sendSystem(dataNumber: 18, value: UInt32(volts * 1000), byteCount: 4, label: "电压校准")
    }

    func calibrateChargeCurrent(_ amps: Double) async -> String {
        guard amps > 0 else { return "请输入有效电流" }
        return await sendSystem(dataNumber: 17, value: UInt32(amps * 1000), byteCount: 4, label: "充电电流校准")
    }

    func calibrateNoLoadCurrent() async -> String {
        await sendSystem(dataNumber: 16, value: 0, byteCount: 2, label: "空载电流校准")
    }

    private func sendSystem(dataNumber: UInt8, value: UInt32, byteCount: Int, label: String) async -> String {
        guard let ble, ble.isConnected(.meterBlueBabe) else { return "请先连接设备" }
        let frame = BlueBabeMeterProtocol.writeSystemFrame(dataNumber: dataNumber, value: value,
                                                           byteCount: byteCount, matchCode: matchCode)
        do {
            try await ble.write(frame, kind: .meterBlueBabe, useResponse: true)
            appendLog("\(label) 已发送")
            return "\(label) 写入成功"
        } catch {
            appendLog("\(label) 失败：\(error.localizedDescription)")
            return "\(label) 失败：\(error.localizedDescription)"
        }
    }

    func clearEnergyRecord(charge: Bool) async -> String {
        guard let ble, ble.isConnected(.meterBlueBabe) else { return "请先连接设备" }
        let frame = charge
            ? BlueBabeMeterProtocol.operatingFrame(dataNumber: 9, start: 20, writeLength: 65, value: 0, matchCode: matchCode)
            : BlueBabeMeterProtocol.operatingFrame(dataNumber: 8, start: 18, writeLength: 33, value: 0, matchCode: matchCode)
        do {
            try await ble.write(frame, kind: .meterBlueBabe, useResponse: true)
            appendLog(charge ? "已清除充电能量记录" : "已清除放电能量记录")
            return charge ? "已清除充电能量记录" : "已清除放电能量记录"
        } catch {
            return "操作失败：\(error.localizedDescription)"
        }
    }

    func restartDevice() async -> String {
        guard let ble, ble.isConnected(.meterBlueBabe) else { return "请先连接设备" }
        let frame = BlueBabeMeterProtocol.operatingFrame(dataNumber: 3, start: 48, writeLength: 49, value: 0, matchCode: matchCode)
        do {
            try await ble.write(frame, kind: .meterBlueBabe, useResponse: true)
            appendLog("设备重启指令已发送")
            return "设备复位成功，请重新连接"
        } catch {
            return "操作失败：\(error.localizedDescription)"
        }
    }

    private func appendLog(_ text: String) {
        // 调试模式关闭时直接丢弃：高频日志的字符串格式化开销平时不发生
        guard DebugModeStore.isLoggingEnabled else { return }
        logs.append("\(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)) \(text)")
        if logs.count > 40 { logs.removeFirst(logs.count - 40) }
    }
}

// MARK: - zx 计量模块 Store

@MainActor
final class ZxMeterStore: ObservableObject {
    static let shared = ZxMeterStore()

    @Published private(set) var snapshot: ZxMeterSnapshot?
    @Published private(set) var meterSnapshot: MeterSnapshot?
    /// 保护板 BMS 深层数据（单体电压/MOS/温度/循环次数）
    @Published private(set) var bms: ZxBmsData?
    @Published private(set) var lastError: String?
    @Published private(set) var isPolling = false
    @Published private(set) var logs: [String] = []

    private weak var ble: DeviceBLEManager?
    private let pollLoop = DevicePollLoop()
    private var rxBuffer: [UInt8] = []
    private var dashboardSession = UUID()
    private var mcVersionChecked = false
    /// 未知命令日志节流（每秒轮询，逐条记录会让 @Published logs 高频变更）
    private var unknownCount = 0
    private var lastUnknownLogAt = Date.distantPast
    private var attachedConnectionToken: UUID?
    private var isHandlerAttached = false

    func attach(_ ble: DeviceBLEManager) {
        let token = ble.connectionToken(for: .meterZX)
        if let token, attachedConnectionToken == token, self.ble === ble, isHandlerAttached { return }
        self.ble = ble
        attachedConnectionToken = token
        isHandlerAttached = true
        dashboardSession = UUID()
        snapshot = nil
        meterSnapshot = nil
        bms = nil
        rxBuffer = []
        mcVersionChecked = false
        let ticket = dashboardSession
        appendLog("zx计量协议就绪（XDWL 6A A6）")
        ble.registerDataHandler("zxMeter", kind: .meterZX) { [weak self] data in
            Task { @MainActor in
                guard let self, self.dashboardSession == ticket else { return }
                self.feed(data)
            }
        }
    }

    func deactivate() {
        dashboardSession = UUID()
        attachedConnectionToken = nil
        isHandlerAttached = false
        meterSnapshot = nil
        ble?.unregisterDataHandler("zxMeter")
        stopPolling()
    }

    func ensureConnectedPolling(_ ble: DeviceBLEManager) {
        guard ble.isConnected(.meterZX) else { return }
        attach(ble)
        if !isPolling || !pollLoop.isRunning {
            startPolling()
        }
    }

    func startPolling() {
        isPolling = true
        pollLoop.start(
            interval: { 0.35 },
            tick: { [weak self] in await self?.pollOnce() }
        )
    }

    func stopPolling() {
        pollLoop.stop()
        isPolling = false
    }

    func clearCache() {
        snapshot = nil
        meterSnapshot = nil
        bms = nil
        lastError = nil
        logs = []
        rxBuffer = []
        unknownCount = 0
        lastUnknownLogAt = Date.distantPast
    }

    /// 固件是否支持 BMS 数据帧（XBMS/TBMS 前缀判据）
    private var bmsSupported: Bool {
        let fw = snapshot?.firmwareVersion ?? ""
        return fw.hasPrefix("XBMS") || fw.hasPrefix("TBMS")
    }

    private func pollOnce() async {
        guard let ble, ble.isConnected(.meterZX) else { return }
        do {
            try await ble.write(ZxMeterProtocol.realtimeFrame(), kind: .meterZX)
            if bmsSupported {
                try? await Task.sleep(nanoseconds: 120_000_000)
                try await ble.write(ZxMeterProtocol.bmsQueryFrame(), kind: .meterZX)
            }
        } catch {
            lastError = error.localizedDescription
            appendLog("读取失败：\(error.localizedDescription)")
        }
    }

    private func feed(_ data: Data) {
        rxBuffer += [UInt8](data)
        for frame in ZxMeterProtocol.extractFrames(from: &rxBuffer) {
            guard frame.count >= 7 else { continue }
            let cmd = frame[6]
            switch cmd {
            case ZxMeterCommand.realtime:
                guard frame.count >= 48, frame[5] == 0xA0 else { continue }
                var snap = ZxMeterProtocol.parseRealtime(frame)
                if snap.deviceMac.isEmpty { snap.deviceMac = snapshot?.deviceMac ?? "" }
                snapshot = snap
                publishMeter(snap)
                lastError = nil
                if !mcVersionChecked {
                    mcVersionChecked = true
                    Task { [weak self] in
                        guard let self, let ble = self.ble, ble.isConnected(.meterZX) else { return }
                        try? await ble.write(ZxMeterProtocol.macQueryFrame(), kind: .meterZX)
                        try? await ble.write(ZxMeterProtocol.mcVersionFrame(), kind: .meterZX)
                    }
                }
            case ZxMeterCommand.bms:
                // 响应头按 [2]==01 [4]==10 [6]==0A 校验，不依赖 [5]==0xA0
                guard frame[2] == 0x01, frame[4] == 0x10, let snap = snapshot else { continue }
                let boardBound = !snap.protectionBoard.isEmpty && snap.protectionBoard != "未绑定 BMS"
                if let parsed = ZxMeterProtocol.parseBMS(frame,
                                                         firmware: snap.firmwareVersion,
                                                         software: snap.softwareVersion,
                                                         boardBound: boardBound) {
                    bms = parsed
                }
            case ZxMeterCommand.mac:
                guard frame[5] == 0xA0 else { continue }
                if let mac = ZxMeterProtocol.parseMac(frame), var snap = snapshot {
                    snap.deviceMac = mac
                    snapshot = snap
                    publishMeter(snap)
                }
            case ZxMeterCommand.mcVersion:
                guard frame[5] == 0xA0 else { continue }
                if let version = ZxMeterProtocol.parseMCVersion(frame), var snap = snapshot {
                    snap.mcHardware = version.hw
                    snap.mcSoftware = version.sw
                    snapshot = snap
                }
            default:
                unknownCount += 1
                let now = Date()
                if now.timeIntervalSince(lastUnknownLogAt) >= 5 {
                    lastUnknownLogAt = now
                    appendLog("未知命令 ×\(unknownCount)：0x\(String(cmd, radix: 16))，\(frame.count) 字节")
                    unknownCount = 0
                }
            }
        }
    }

    private func publishMeter(_ snap: ZxMeterSnapshot) {
        meterSnapshot = MeterSnapshot(
            id: "zx",
            source: .zx,
            soc: snap.meterSOC,
            totalVoltage: snap.meterVoltage,
            current: snap.meterCurrent,
            power: snap.meterPower,
            temperature: snap.meterTemperature,
            cellCount: snap.cellCount > 0 ? snap.cellCount : nil,
            remainCapacity: snap.remainCapacity > 0 ? snap.remainCapacity : nil,
            remainMileage: nil,
            statusText: snap.isCharging ? "充电中" : (snap.commOnline ? "通讯中" : "未通讯"),
            updatedAt: snap.updatedAt,
            voltageDiff: bms.map { $0.diffCellVoltage }
        )
    }

    private func appendLog(_ text: String) {
        // 调试模式关闭时直接丢弃：高频日志的字符串格式化开销平时不发生
        guard DebugModeStore.isLoggingEnabled else { return }
        logs.append("\(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)) \(text)")
        if logs.count > 40 { logs.removeFirst(logs.count - 40) }
    }
}
