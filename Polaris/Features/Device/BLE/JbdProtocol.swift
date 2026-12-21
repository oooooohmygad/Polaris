import Foundation

/// 嘉佰达（JBD / 小象）保护板只读协议（经实录报文核对）。
///
/// 帧结构（经典 BLE 透传）：
/// - 读命令：DD A5 <cmd> 00 FF <(-cmd)&FF> 77
/// - 应答：DD <cmd> <status> <len> <data...> <CRC高> <CRC低> 77
///   （CRC = (-sum(bytes 2..4+len)) & 0xFFFF，高字节在前）
/// - 命令：0x03 基本信息 / 0x04 单体电压 / 0x05 型号
/// - 密码登录帧（FF AA 15）暂不接入：只读场景普通读取优先，
///   设置了密码的模块会回 status != 0，提示用户先系统蓝牙配对或用原厂 App。
///
/// GATT：FF00 服务（FF02 写 / FF01 收），串口透传模块回落 FFE1 收发。
final class JbdProtocol {
    private(set) var model = ""

    private var basicReceived = false
    private var cellsRequested = false
    private var modelRequested = false
    private var nextCommand: UInt8 = 0x03
    /// 缓存最近一帧 0x03 总览与 0x04 单体，避免 0x03/0x04 交替回包时互相冲成 0V / 0%
    private var lastBasic: BMSRealtime?
    private var lastCells: [Double] = []

    private var buffer: [UInt8] = []
    private let capacity = 1024

    static func readFrame(_ command: UInt8) -> Data {
        let neg = UInt8(0) &- command
        return Data([0xDD, 0xA5, command, 0x00, 0xFF, neg, 0x77])
    }

    func reset() {
        basicReceived = false
        cellsRequested = false
        modelRequested = false
        nextCommand = 0x03
        lastBasic = nil
        lastCells = []
        model = ""
        buffer.removeAll(keepingCapacity: true)
    }

    /// 轮询序列：03 基本信息 → 04 单体 → 05 型号 → 之后 03/04 交替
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
        let command = nextCommand
        nextCommand = nextCommand == 0x03 ? 0x04 : 0x03
        return Self.readFrame(command)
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
        guard buffer[total - 1] == 0x77, UInt16((0xFFFF &- sum) & 0xFFFF) == crc else {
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
            // 读取被拒（多为此模块设置了密码）
            return nil
        }
        switch command {
        case 0x03: return decodeBasic(data)
        case 0x04: return decodeCells(data)
        case 0x05:
            let name = String(decoding: data.prefix { (32...126).contains(Int($0)) }, as: UTF8.self)
                .trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { model = name }
            return nil
        default: return nil
        }
    }

    private func decodeBasic(_ data: [UInt8]) -> BMSRealtime? {
        guard data.count >= 23 else { return nil }
        let status = Int(data[20])
        let currentScale = (status & 0x80) != 0 ? 0.1 : 0.01
        let totalVoltage = Double(u16(data, 0)) / 100.0
        let current = Double(Int16(bitPattern: u16(data, 2))) * currentScale
        let remaining = Double(u16(data, 4)) * currentScale
        let nominal = Double(u16(data, 6)) * currentScale
        let cycles = Int(u16(data, 8))
        let soc = Int(data[19])
        let cellCount = Int(data[21])
        let ntcCount = Int(data[22])
        guard (1...32).contains(cellCount), ntcCount <= 16,
              data.count >= 23 + ntcCount * 2 else { return nil }

        var temps: [Int] = []
        for index in 0..<ntcCount {
            let raw = Int(u16(data, 23 + index * 2))
            guard raw != 0, raw != 0xFFFF else { continue }
            temps.append((raw - 2731) / 10)
        }

        var protectNames: [String] = []
        let protection = Int(u16(data, 16))
        for bit in 0..<13 where protection & (1 << bit) != 0 {
            protectNames.append(Self.protectionNames[bit] ?? "保护位 \(bit)")
        }
        let balanceBits = UInt64(u16(data, 12)) | (UInt64(u16(data, 14)) << 16)
        let charging = (status & 0x01) != 0
        let discharging = (status & 0x02) != 0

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
        // 嘉佰达 / 小象 0x03 帧多路 NTC：首路通常为板载 MOS 温度，其余为电芯探头温度
        if temps.count >= 2 {
            rt.mosTemperature = temps[0]
            rt.hasMosTemperature = true
            rt.temperatures = Array(temps.dropFirst())
        } else {
            rt.temperatures = temps
        }
        rt.temperatureCount = rt.temperatures.count
        rt.cellCount = cellCount
        rt.protectNames = protectNames
        let firmware = "\(Int(data[18]) >> 4).\(Int(data[18]) & 0x0F)"
        rt.batteryTypeLabel = "固件 \(firmware)"
        applyCells(lastCells, to: &rt)
        lastBasic = rt
        return rt
    }

    private func decodeCells(_ data: [UInt8]) -> BMSRealtime? {
        guard !data.isEmpty, data.count <= 64, data.count % 2 == 0 else { return nil }
        let cells = (0..<data.count / 2).map { index -> Double in
            let raw = Int(u16(data, index * 2))
            return (raw != 0 && raw != 0xFFFF) ? Double(raw) / 1000.0 : 0
        }
        lastCells = cells
        // 将单体电压合并进最近一次 0x03 总览（若尚无 0x03 总览则暂不发出 0V/0% 空壳帧）
        guard var rt = lastBasic else { return nil }
        applyCells(cells, to: &rt)
        lastBasic = rt
        return rt
    }

    private func applyCells(_ cells: [Double], to rt: inout BMSRealtime) {
        guard !cells.isEmpty else { return }
        rt.cellVoltages = cells
        let valid = cells.filter { $0 > 0 }
        if let hi = valid.max(), let lo = valid.min(), !valid.isEmpty {
            rt.highestCell = hi
            rt.lowestCell = lo
            rt.voltageDiff = hi - lo
            rt.averageCell = valid.reduce(0, +) / Double(valid.count)
        }
    }

    private func u16(_ data: [UInt8], _ index: Int) -> UInt16 {
        guard index >= 0, index + 1 < data.count else { return 0 }
        return UInt16(data[index]) | (UInt16(data[index + 1]) << 8)
    }

    static let protectionNames: [Int: String] = [
        0: "单体过压保护", 1: "单体欠压保护", 2: "总压过压保护", 3: "总压欠压保护",
        4: "充电过温保护", 5: "充电低温保护", 6: "放电过温保护", 7: "放电低温保护",
        8: "充电过流保护", 9: "放电过流保护", 10: "短路保护", 11: "前端芯片故障",
        12: "MOS 软件锁"
    ]
}
