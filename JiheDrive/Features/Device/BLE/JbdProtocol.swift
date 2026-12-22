import Foundation

/// 嘉佰达运行履历单条记录（0x08，官方 resolveDDA508 布局，data 段 = 帧偏移-4）
struct JbdHistoryRecord {
    var type = 0
    var typeName = ""
    /// 打包日期（data[5..9]：年*2|月>>3 → 月<<5|日 → 时/分/秒）
    var recordTime = ""
    var totalVoltage: Double = 0
    var current: Double = 0
    var remainingCapacity: Double = 0
    var nominalCapacity: Double = 0
    var tempHigh = 0
    var tempLow = 0
    var cellHigh: Double = 0
    var cellLow: Double = 0
    var cellHighIndex = 0
    var cellLowIndex = 0
    var protectNames: [String] = []
    var rawHex = ""
}

/// 嘉佰达（JBD / 小象）保护板只读协议（实录报文逐位校对）。
/// 读命令：DD A5 <cmd> 00 FF <(-cmd)&FF> 77；应答：DD <cmd> <status> <len> <data...> <CRC高><CRC低> 77，
/// CRC = (-sum(bytes 2..4+len)) & 0xFFFF 高字节在前。
/// 命令：0x03 基本信息 / 0x04 单体电压 / 0x05 型号 / 0x0F 聚合（大端全量）；
/// 0x03 温度后扩展段（全大端）：湿度/满充容量/均衡电流/加热电流/协议版本/状态字，
/// 容量单位 = fet bit7 或湿度 0x88 → ×0.1，否则 ×0.01。
/// 履历 0x07（总数）/0x08（页号恒 0 连读，单轮上限 20）与实时轮询隔 tick 交替，
/// 连发 6 次无应答或连续 3 次被拒放弃本轮。密码登录帧（FF AA 15）不接入：
/// 设密码的模块回 status != 0，提示先系统蓝牙配对或用原厂 App。
/// GATT：FF00 服务（FF02 写 / FF01 收），串口透传模块回落 FFE1。
final class JbdProtocol {
    private(set) var model = ""

    private var basicReceived = false
    private var cellsRequested = false
    private var modelRequested = false
    private var reportProbed = false
    private var reportSeen = false
    private var nextCommand: UInt8 = 0x03

    // 履历采集状态（官方行为：07 读总数 → 08 页号恒 0 连读，单轮上限 20 条）
    private(set) var historyTotal: Int?
    private(set) var history: [JbdHistoryRecord] = []
    /// 有新履历时置位，BMSStore 消费后清
    var historyDirty = false
    private var historyReads = 0
    private var historyFailures = 0
    private var historyUnanswered = 0
    private var historyExhausted = false
    private var historyTick = false
    private var lastHistoryKey = ""

    private var buffer: [UInt8] = []
    private let capacity = 1024

    // 诊断计数：CRC 不过 / 被 BMS 拒绝（status != 0，多为模块设了密码）
    private(set) var crcRejectCount = 0
    private(set) var rejectedCount = 0

    /// 日志摘要：无拒绝返回空串
    func rejectSummary() -> String {
        var parts: [String] = []
        if crcRejectCount > 0 { parts.append("CRC错\(crcRejectCount)") }
        if rejectedCount > 0 { parts.append("被拒\(rejectedCount)（疑设密码）") }
        return parts.isEmpty ? "" : "，解码拒绝:" + parts.joined(separator: "/")
    }

    func resetRejectStats() {
        crcRejectCount = 0
        rejectedCount = 0
    }

    static func readFrame(_ command: UInt8) -> Data {
        let neg = UInt8(0) &- command
        return Data([0xDD, 0xA5, command, 0x00, 0xFF, neg, 0x77])
    }

    func reset() {
        basicReceived = false
        cellsRequested = false
        modelRequested = false
        reportProbed = false
        reportSeen = false
        nextCommand = 0x03
        model = ""
        buffer.removeAll(keepingCapacity: true)
        historyTotal = nil
        history.removeAll(keepingCapacity: true)
        historyDirty = false
        historyReads = 0
        historyFailures = 0
        historyUnanswered = 0
        historyExhausted = false
        historyTick = false
        lastHistoryKey = ""
    }

    /// 履历是否仍在采集（每轮上限 20 条，对齐官方 autoReadComplete）
    private var historyActive: Bool {
        !historyExhausted && (historyTotal == nil || historyReads < min(historyTotal!, 20))
    }

    /// 轮询序列：03 基本信息 → 04 单体 → 05 型号 → 探一次 0x0F 聚合帧；
    /// 命中后固定轮 0F（一帧带全量），不支持则回落 03/04 交替；
    /// 履历采集期与实时轮询隔 tick 交替，不挤掉实时数据
    func pollRequest() -> Data {
        if !basicReceived { return Self.readFrame(0x03) }
        if !cellsRequested {
            cellsRequested = true
            return Self.readFrame(0x04)
        }
        if !modelRequested {
            modelRequested = true
            return Self.readFrame(0x05)
        }
        if !reportProbed {
            reportProbed = true
            return Self.readFrame(0x0F)
        }
        if historyActive {
            historyTick.toggle()
            if historyTick {
                // 连发 6 次履历请求都没有应答（固件不支持该命令）→ 放弃本轮
                historyUnanswered += 1
                if historyUnanswered >= 6 { historyExhausted = true }
                return historyTotal == nil ? Self.readFrame(0x07) : Self.historyPageFrame(0)
            }
        }
        if reportSeen { return Self.readFrame(0x0F) }
        let command = nextCommand
        nextCommand = nextCommand == 0x03 ? 0x04 : 0x03
        return Self.readFrame(command)
    }

    /// 0x08 履历读帧（官方 getDDA508Async：DD A5 08 <页BE2> <checkH> <checkL> 77，无 00 FF 填充）
    static func historyPageFrame(_ page: Int) -> Data {
        let hi = UInt8((page >> 8) & 0xFF), lo = UInt8(page & 0xFF)
        let neg = (0x10000 - (0x08 + Int(hi) + Int(lo))) & 0xFFFF
        return Data([0xDD, 0xA5, 0x08, hi, lo, UInt8(neg >> 8), UInt8(neg & 0xFF), 0x77])
    }

    /// 喂入通知分片；解析出完整一帧时返回 `BMSRealtime`。
    func onNotify(_ chunk: Data) -> BMSRealtime? {
        guard !chunk.isEmpty else { return nil }
        buffer.append(contentsOf: [UInt8](chunk))
        if buffer.count > capacity { buffer.removeFirst(buffer.count - capacity) }

        var latest: BMSRealtime?
        while !buffer.isEmpty {
            let first = buffer[0]
            if first == 0xDD {
                guard let (frame, ok) = drainBMSFrame() else { break }
                if ok, let rt = decode(frame) { latest = rt }
            } else if first == 0xFF {
                guard let consumed = drainAppFrame() else { break }
                buffer.removeFirst(consumed) // 密码登录应答：只读模式不处理
            } else {
                buffer.removeFirst()
            }
        }
        return latest
    }

    /// 尝试从缓冲取一帧 BMS 应答；返回 (frame, ok)。缓冲不足时返回 nil（继续等分片）。
    private func drainBMSFrame() -> ([UInt8], Bool)? {
        guard buffer.count >= 4 else { return nil }
        if buffer[1] == 0xA5 {
            // 被保护模块回显的读请求不是遥测应答
            buffer.removeFirst()
            return ([], false)
        }
        let length = Int(buffer[3])
        guard length <= 255, length >= 0 else {
            buffer.removeFirst()
            return ([], false)
        }
        let total = 4 + length + 3
        guard buffer.count >= total else { return nil }
        let crc = UInt16(buffer[total - 3]) << 8 | UInt16(buffer[total - 2])
        let sum = buffer[2..<(4 + length)].reduce(0) { $0 + Int($1) } & 0xFFFF
        // CRC = 两字节和的二补数（官方 $u：sum^0xFFFF+1）。旧代码 0xFFFF-sum 是
        // 一补数，恒差 1 → 所有合法应答帧被 CRC 误杀 → 「连上没数据」真凶
        let expect = UInt16(0) &- UInt16(sum & 0xFFFF)
        guard buffer[total - 1] == 0x77, expect == crc else {
            crcRejectCount += 1
            buffer.removeFirst()
            return ([], false)
        }
        let frame = Array(buffer.prefix(total))
        buffer.removeFirst(total)
        return (frame, true)
    }

    /// FF AA 登录应答帧的字节数；缓冲不足返回 nil
    private func drainAppFrame() -> Int? {
        guard buffer.count >= 4 else { return nil }
        guard buffer[1] == 0xAA else {
            buffer.removeFirst()
            return 0
        }
        let length = Int(buffer[3])
        guard length <= 32 else {
            buffer.removeFirst()
            return 0
        }
        let total = 5 + length
        guard buffer.count >= total else { return nil }
        let sum = buffer[2..<(4 + length)].reduce(0) { $0 + Int($1) } & 0xFF
        guard Int(buffer[total - 1]) == sum else {
            buffer.removeFirst()
            return 0
        }
        return total
    }

    // MARK: - 解析

    private func decode(_ frame: [UInt8]) -> BMSRealtime? {
        let command = Int(frame[1])
        let status = Int(frame[2])
        let data = Array(frame[4..<(4 + Int(frame[3]))])
        if command == 0x80 || command == 0x83 || status != 0 {
            // 读取被拒（多为此模块设置了密码）；履历被拒连续 3 次放弃本轮
            rejectedCount += 1
            if command == 0x07 || command == 0x08 { markHistoryFailure() }
            return nil
        }
        switch command {
        case 0x03: return decodeBasic(data)
        case 0x04: return decodeCells(data)
        case 0x0F: return decodeReport(data)
        case 0x07:
            guard data.count >= 2 else { markHistoryFailure(); return nil }
            historyTotal = Int(u16be(data, 0))
            historyUnanswered = 0
            historyDirty = true
            return nil
        case 0x08:
            decodeHistoryRecord(data)
            return nil
        case 0x05:
            let name = String(decoding: data.prefix { (32...126).contains(Int($0)) }, as: UTF8.self)
                .trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { model = name }
            return nil
        default: return nil
        }
    }

    private func markHistoryFailure() {
        historyUnanswered = 0
        historyFailures += 1
        if historyFailures >= 3 { historyExhausted = true }
    }

    /// 0x08 记录解析（官方 resolveDDA508，data 段索引 = 帧偏移-4；小端为主）
    private func decodeHistoryRecord(_ data: [UInt8]) {
        guard data.count >= 37 else { markHistoryFailure(); return }
        let fet = Int(data[36])
        let scale: Double = (fet & 0x80) != 0 ? 0.1 : 0.01
        let type = Int(data[4])
        let record = JbdHistoryRecord(
            type: type,
            typeName: Self.historyTypeNames[type] ?? "类型 \(type)",
            recordTime: Self.packedDate(data),
            totalVoltage: Double(u16(data, 10)) / 100.0,
            // 官方对电流单独用大端习语（e[16]<<8|e[17]），其余测量字段小端
            current: Double(Int16(bitPattern: u16be(data, 12))) * scale,
            remainingCapacity: Double(u16(data, 14)) * scale,
            nominalCapacity: Double(u16(data, 16)) * scale,
            tempHigh: (Int(u16(data, 22)) - 2731) / 10,
            tempLow: (Int(u16(data, 24)) - 2731) / 10,
            cellHigh: Double(u16(data, 30)) / 1000.0,
            cellLow: Double(u16(data, 32)) / 1000.0,
            cellHighIndex: Int(data[34]),
            cellLowIndex: Int(data[35]),
            protectNames: Self.protectionNameList(value: Int(u16(data, 18))),
            rawHex: data.map { String(format: "%02X", $0) }.joined()
        )
        historyFailures = 0
        historyUnanswered = 0
        historyReads += 1
        // 页号恒 0 连读时固件可能重发同一条：连着重复即视为读尽
        let key = "\(record.recordTime)|\(record.type)|\(record.totalVoltage)"
        if key == lastHistoryKey {
            historyExhausted = true
            return
        }
        lastHistoryKey = key
        history.append(record)
        historyDirty = true
        if historyTotal != nil, historyReads >= min(historyTotal!, 20) {
            historyExhausted = true
        }
    }

    /// 打包日期 → "yyyy-MM-dd HH:mm:ss"；无效返回空串
    private static func packedDate(_ data: [UInt8]) -> String {
        guard data[5] != 0 else { return "" }
        let year = 2000 + (Int(data[5]) >> 1)
        let month = ((Int(data[5]) & 1) << 3) | ((Int(data[6]) & 0xE0) >> 5)
        let day = Int(data[6]) & 0x1F
        guard (1...12).contains(month), (1...31).contains(day), year <= 2078 else { return "" }
        return String(format: "%04d-%02d-%02d %02d:%02d:%02d",
                      year, month, day, Int(data[7]), Int(data[8]), Int(data[9]))
    }

    private static func protectionNameList(value: Int) -> [String] {
        (0..<16).compactMap { bit in
            value & (1 << bit) != 0 ? (protectionNames[bit] ?? "保护位 \(bit)") : nil
        }
    }

    /// 履历类型表（官方 hl 映射）
    static let historyTypeNames: [Int: String] = [
        1: "放电开始", 2: "充电开始", 3: "充放电停止", 4: "保护", 5: "告警",
        6: "定时记录", 7: "充电停止", 8: "放电停止", 13: "进入储运", 14: "复位",
        15: "烧保险丝", 16: "指令关闭放电", 17: "低电量告警", 18: "低电量保护",
        19: "防打火", 20: "热失控", 21: "按键关闭放电", 22: "长时间关闭放电",
        23: "压差过大保护", 32: "指令关闭充电", 37: "按键关闭充电", 40: "低电压禁止充电",
        48: "均衡监视失败", 49: "均衡完成", 50: "均衡过压停止", 51: "均衡欠压停止",
        52: "均衡过流停止", 53: "均衡过温停止", 54: "均衡低温停止", 55: "均衡指令停止",
        60: "更新时间", 61: "更新时间完成",
        64: "进充电加热", 65: "出充电加热", 66: "充电保温进", 67: "充电保温出",
        68: "进放电加热", 69: "出放电加热", 70: "放电保温进", 71: "放电保温出",
        72: "充电保温激活", 73: "加热指令启动", 74: "加热指令停止"
    ]

    private func decodeBasic(_ data: [UInt8]) -> BMSRealtime? {
        guard data.count >= 23 else { return nil }
        let fet = Int(data[20])
        let cellCount = Int(data[21])
        let ntcCount = Int(data[22])
        guard (1...32).contains(cellCount), ntcCount <= 32,
              data.count >= 23 + ntcCount * 2 else { return nil }

        // 容量单位：fet 最高位或湿度位 0x88 → ×0.1（官方 App 同款判定）
        // ⚠️ 0x03 应答负载全大端（e[4]<<8|e[5] + maibms 实录向量双重实锤，
        // 旧实现用小端解出 61.5V/619Ah 垃圾值 = 「连上没数据」根因）
        let afterTemps = 23 + ntcCount * 2
        let humidity = data.count > afterTemps ? Int(data[afterTemps]) : -1
        let currentScale = (fet & 0x80) != 0 || humidity == 0x88 ? 0.1 : 0.01
        let totalVoltage = Double(u16be(data, 0)) / 100.0
        guard totalVoltage > 0.1, totalVoltage < 300 else { return nil }
        let current = Double(Int16(bitPattern: u16be(data, 2))) * currentScale
        let remaining = Double(u16be(data, 4)) * currentScale
        let nominal = Double(u16be(data, 6)) * currentScale
        let cycles = Int(u16be(data, 8))
        let soc = Int(data[19])

        var temps: [Int] = []
        for index in 0..<ntcCount {
            let raw = Int(u16be(data, 23 + index * 2))
            guard raw != 0, raw != 0xFFFF else { continue }
            temps.append((raw - 2731) / 10)
        }

        var protectNames: [String] = []
        let protection = Int(u16be(data, 16))
        for bit in 0..<16 where protection & (1 << bit) != 0 {
            protectNames.append(Self.protectionNames[bit] ?? "保护位 \(bit)")
        }
        let balanceBits = UInt64(u16be(data, 12)) | (UInt64(u16be(data, 14)) << 16)
        let charging = (fet & 0x01) != 0
        let discharging = (fet & 0x02) != 0
        let heating = (fet & 0x08) != 0 || (fet & 0x10) != 0

        basicReceived = true
        var rt = BMSRealtime()
        rt.brand = .jbd
        rt.totalVoltage = totalVoltage
        rt.current = current
        rt.power = Int((totalVoltage * current).rounded())
        rt.soc = soc <= 100 ? soc : 0
        rt.physicalCapacity = nominal
        rt.remainingCapacity = remaining
        rt.cycleCount = cycles
        rt.cycleCapacity = Double(cycles)
        rt.flowOverride = current > 0.01 ? "充电" : (current < -0.01 ? "放电" : "静置")
        rt.chargeMOS = charging ? 1 : 0
        rt.dischargeMOS = discharging ? 1 : 0
        rt.balanceState = balanceBits != 0 ? 1 : 0
        rt.temperatures = temps
        rt.temperatureCount = temps.count
        rt.cellCount = cellCount
        rt.protectNames = protectNames
        let firmware = "\(Int(data[18]) >> 4).\(Int(data[18]) & 0x0F)"
        rt.batteryTypeLabel = heating ? "固件 \(firmware) · 加热中" : "固件 \(firmware)"
        // 满充容量 → SOH（官方公式：循环 ≤100 按 100）
        if data.count >= afterTemps + 5 {
            let full = Double(u16be(data, afterTemps + 3)) * currentScale
            if full > 0 {
                rt.soh = cycles <= 100 ? 100
                    : Int((min(100, full / max(nominal, 0.01) * 100)).rounded())
            }
        }
        return rt
    }

    /// 0x0F 聚合上报帧（官方 App 布局，全大端）：一帧含总压/电流/单体/温度/保护/循环
    private func decodeReport(_ data: [UInt8]) -> BMSRealtime? {
        guard data.count >= 24 else { return nil }
        let ntcCount = Int(data[23])
        guard ntcCount <= 32, data.count >= 24 + ntcCount * 2 + 1 else { return nil }
        let cellBase = 24 + ntcCount * 2
        let cellCount = Int(data[cellBase])
        guard (1...32).contains(cellCount), data.count >= cellBase + 1 + cellCount * 2 else { return nil }

        let totalVoltage = Double(u16be(data, 1)) / 100.0
        let current = Double(Int16(bitPattern: u16be(data, 3))) / 10.0
        let soc = Int(data[5])
        let remaining = Double(u16be(data, 6)) / 100.0
        let full = Double(u16be(data, 8)) / 100.0
        let protection = Int(u16be(data, 10))
        let cycles = Int(u16be(data, 20))
        let fet = Int(data[22])
        let balanceBits = UInt64(u16be(data, 16)) | (UInt64(u16be(data, 18)) << 16)

        var temps: [Int] = []
        for index in 0..<ntcCount {
            let raw = Int(u16be(data, 24 + index * 2))
            guard raw != 0, raw != 0xFFFF else { continue }
            temps.append((raw - 2731) / 10)
        }
        let voltBase = cellBase + 1
        let cells = (0..<cellCount).map { index -> Double in
            let raw = Int(u16be(data, voltBase + index * 2))
            return (raw != 0 && raw != 0xFFFF) ? Double(raw) / 1000.0 : 0
        }

        var rt = BMSRealtime()
        rt.brand = .jbd
        rt.totalVoltage = totalVoltage
        rt.current = current
        rt.power = Int((totalVoltage * current).rounded())
        rt.soc = soc <= 100 ? soc : 0
        rt.remainingCapacity = remaining
        rt.cycleCount = cycles
        rt.cycleCapacity = Double(cycles)
        rt.flowOverride = current > 0.01 ? "充电" : (current < -0.01 ? "放电" : "静置")
        rt.chargeMOS = (fet & 0x01) != 0 ? 1 : 0
        rt.dischargeMOS = (fet & 0x02) != 0 ? 1 : 0
        rt.balanceState = balanceBits != 0 ? 1 : 0
        rt.temperatures = temps
        rt.temperatureCount = temps.count
        rt.cellCount = cellCount
        rt.cellVoltages = cells
        let valid = cells.filter { $0 > 0 }
        if let hi = valid.max(), let lo = valid.min(), !valid.isEmpty {
            rt.highestCell = hi
            rt.lowestCell = lo
            rt.voltageDiff = hi - lo
            rt.averageCell = valid.reduce(0, +) / Double(valid.count)
        }
        var protectNames: [String] = []
        for bit in 0..<16 where protection & (1 << bit) != 0 {
            protectNames.append(Self.protectionNames[bit] ?? "保护位 \(bit)")
        }
        rt.protectNames = protectNames

        let ext = voltBase + cellCount * 2
        if data.count >= ext + 19 {
            let norm = Double(u16be(data, ext + 17)) / 100.0
            rt.physicalCapacity = norm
            if full > 0 {
                rt.soh = cycles <= 100 ? 100
                    : Int((min(100, full / max(norm, 0.01) * 100)).rounded())
            }
        }
        if data.count >= ext + 5 { rt.runningTime = UInt32(u16be(data, ext + 3)) }
        if data.count >= ext + 22 {
            let byte = Int(data[ext + 21])
            rt.batteryTypeLabel = "固件 \(byte >> 4).\(byte & 0x0F)"
        }
        reportSeen = true
        return rt
    }

    private func decodeCells(_ data: [UInt8]) -> BMSRealtime? {
        guard !data.isEmpty, data.count <= 64, data.count % 2 == 0 else { return nil }
        var rt = BMSRealtime()
        rt.brand = .jbd
        // 单体电压大端 mV（官方 getDDA504 解析 + maibms 实录 0D66→3.430V）
        let cells = (0..<data.count / 2).map { index -> Double in
            let raw = Int(u16be(data, index * 2))
            return (raw != 0 && raw != 0xFFFF) ? Double(raw) / 1000.0 : 0
        }
        rt.cellVoltages = cells
        let valid = cells.filter { $0 > 0 }
        if let hi = valid.max(), let lo = valid.min(), !valid.isEmpty {
            rt.highestCell = hi
            rt.lowestCell = lo
            rt.voltageDiff = hi - lo
            rt.averageCell = valid.reduce(0, +) / Double(valid.count)
        }
        return rt
    }

    private func u16(_ data: [UInt8], _ index: Int) -> UInt16 {
        guard index >= 0, index + 1 < data.count else { return 0 }
        return UInt16(data[index]) | (UInt16(data[index + 1]) << 8)
    }

    private func u16be(_ data: [UInt8], _ index: Int) -> UInt16 {
        guard index >= 0, index + 1 < data.count else { return 0 }
        return UInt16(data[index]) << 8 | UInt16(data[index + 1])
    }

    static let protectionNames: [Int: String] = [
        0: "单体过压保护", 1: "单体欠压保护", 2: "总压过压保护", 3: "总压欠压保护",
        4: "充电过温保护", 5: "充电低温保护", 6: "放电过温保护", 7: "放电低温保护",
        8: "充电过流保护", 9: "放电过流保护", 10: "短路保护", 11: "前端芯片故障",
        12: "MOS 软件锁", 13: "充电 MOS 击穿", 14: "放电 MOS 击穿", 15: "PCB 高温"
    ]
}
