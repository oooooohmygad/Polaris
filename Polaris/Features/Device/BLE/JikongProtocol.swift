import Foundation

/// 极空（JK）保护板只读协议（经实录报文核对）。
///
/// 帧结构：
/// - 命令：AA 55 90 EB <cmd> 00×14 <校验>（20 字节，校验 = 前 19 字节累加 & 0xFF）
/// - 应答：55 AA EB 90 <reg> ...（固定 300 字节，最后一字节同校验）
/// - reg=3 设备信息（先发 0x97）、reg=2 实时数据（0x96）、reg=1 JK04 设置帧
/// - 布局自适应：JK02（major<11 为 24S，偏移 -32；否则 32S）/ JK04（浮点单体）
///
/// GATT：FFE1 收发。
final class JikongProtocol {
    /// 解析结果（BMSRealtime 之外的设备信息）
    struct Identity {
        var model = ""
        var hwVersion = ""
        var swVersion = ""
        var deviceName = ""
        var serialNo = ""
        var protocolLabel = "JK（等待实时报文确认布局）"
    }

    private(set) var identity = Identity()

    private enum Layout { case unknown, jk02, jk04 }
    private var layout: Layout = .unknown
    private var major: Int?
    private var jk04CellCount: Int?
    private var infoReceived = false

    private var buffer: [UInt8] = []
    private let capacity = 1024

    /// 0x97 设备信息 / 0x96 实时数据
    static func readFrame(_ command: UInt8) -> Data {
        var frame = [UInt8](repeating: 0, count: 20)
        frame[0] = 0xAA; frame[1] = 0x55; frame[2] = 0x90; frame[3] = 0xEB
        frame[4] = command
        var sum = 0
        for i in 0..<19 { sum += Int(frame[i]) }
        frame[19] = UInt8(sum & 0xFF)
        return Data(frame)
    }

    private var pollTick = 0

    /// 轮询：信息未锁定时 0x97 / 0x96 交替。有的固件不答 0x97，直接推 0x02。
    func pollRequest() -> Data {
        if infoReceived { return Self.readFrame(0x96) }
        pollTick += 1
        return Self.readFrame(pollTick % 2 == 1 ? 0x97 : 0x96)
    }

    func reset() {
        layout = .unknown
        major = nil
        jk04CellCount = nil
        infoReceived = false
        pollTick = 0
        identity = Identity()
        buffer.removeAll(keepingCapacity: true)
    }

    /// 喂入通知分片；解析出完整一帧时返回 `BMSRealtime`。
    func onNotify(_ chunk: Data) -> BMSRealtime? {
        guard !chunk.isEmpty else { return nil }
        buffer.append(contentsOf: chunk)
        if buffer.count > capacity { buffer.removeFirst(buffer.count - capacity) }

        var latest: BMSRealtime?
        while buffer.count >= 4 {
            let isResponse = buffer[0] == 0x55 && buffer[1] == 0xAA && buffer[2] == 0xEB && buffer[3] == 0x90
            let isCommand = buffer[0] == 0xAA && buffer[1] == 0x55 && buffer[2] == 0x90 && buffer[3] == 0xEB
            guard isResponse || isCommand else {
                buffer.removeFirst()
                continue
            }
            guard buffer.count >= 5 else { break }
            let length = isCommand ? 20 : 300
            guard buffer.count >= length else { break }
            let sum = buffer.prefix(length - 1).reduce(0) { $0 + Int($1) } & 0xFF
            guard sum == Int(buffer[length - 1]) else {
                buffer.removeFirst()
                continue
            }
            let frame = Array(buffer.prefix(length))
            buffer.removeFirst(length)
            guard !isCommand else { continue } // 命令回显（0xC8 就绪标志）忽略

            switch frame[4] {
            case 3:
                decodeInfo(frame)
            case 2:
                if let rt = decodeLive(frame) { latest = rt }
            case 1:
                // JK04 设置帧：浮点首值 1.0 + 字节 34 串数
                if major != nil, float32(frame, 6) == 1.0,
                   (1...24).contains(Int(frame[34])), frame[35] == 0, frame[36] == 0, frame[37] == 0 {
                    jk04CellCount = Int(frame[34])
                }
            default:
                break
            }
        }
        return latest
    }

    // MARK: - 解析

    private func decodeInfo(_ frame: [UInt8]) {
        let model = text(frame, 6, 16)
        let software = text(frame, 30, 8)
        let digits = software.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "V", with: "")
            .replacingOccurrences(of: "v", with: "")
            .prefix { $0.isNumber }
        let versionMajor = Int(digits)
        guard let major = versionMajor, (1...99).contains(major) else { return }
        self.major = major
        infoReceived = true
        identity.model = model
        identity.hwVersion = text(frame, 22, 8)
        identity.swVersion = software
        identity.deviceName = text(frame, 46, 16)
        identity.serialNo = text(frame, 86, 11)
    }

    private func decodeLive(_ frame: [UInt8]) -> BMSRealtime? {
        if major == nil {
            let v32 = Double(u32(frame, 150)) / 1000.0
            let soc32 = Int(frame[173])
            let v24 = Double(u32(frame, 150 - 32)) / 1000.0
            let soc24 = Int(frame[173 - 32])
            let ok32 = v32 >= 8 && v32 <= 130 && soc32 <= 100
            let ok24 = v24 >= 8 && v24 <= 130 && soc24 <= 100
            if ok24 && !ok32 { major = 10 } else { major = 11 }
        }
        let major = self.major ?? 11
        if layout == .unknown {
            let floatCells = (0..<24).map { float32(frame, 6 + $0 * 4) }
            let floatLayout = floatCells.filter { $0 >= 0.5 && $0 <= 6.0 }.count >= 2
                && floatCells.allSatisfy { $0 == 0.0 || ($0 >= 0.5 && $0 <= 6.0) }
            let offset = major < 11 ? -32 : 0
            let enabled = u32(frame, 70 + offset / 2)
            let slots = major < 11 ? 24 : 32
            let integerLayout = enabled != 0 && (0..<slots)
                .filter { enabled & (1 << UInt64($0)) != 0 }
                .allSatisfy { (500...6000).contains(Int(u16(frame, 6 + $0 * 2))) }
            if floatLayout && !integerLayout {
                layout = .jk04
            } else if integerLayout && !floatLayout {
                layout = .jk02
            } else {
                return nil // 无法确认 JK02 / JK04 布局
            }
            identity.protocolLabel = layout == .jk04
                ? "JK04"
                : (major < 11 ? "JK02 24S" : "JK02 32S")
        }

        if layout == .jk04 { return decodeJk04(frame) }

        let offset = major < 11 ? -32 : 0
        let cellMask = u32(frame, 70 + offset / 2)
        let slots = major < 11 ? 24 : 32
        guard let lastSet = (0..<slots).last(where: { cellMask & (1 << UInt64($0)) != 0 }) else {
            return nil // 没有有效的电芯串数
        }
        let count = lastSet + 1
        let voltage = Double(u32(frame, 150 + offset)) / 1000.0
        let current = Double(Int32(bitPattern: u32(frame, 158 + offset))) / 1000.0
        guard voltage > 0, voltage <= 200 else { return nil }

        let nominal = Double(u32(frame, 178 + offset)) / 1000.0
        let remaining = Double(u32(frame, 174 + offset)) / 1000.0
        let mask = Int(frame[214 + offset])

        var temps: [Int] = []
        var mosTemp: Int?
        let tempSlots: [(String, Int)] = major < 11
            ? [("T1", 130), ("T2", 132), ("MOS", 134)]
            : [("MOS", 144), ("T1", 162), ("T2", 164), ("MOS2", 254)]
                + (major >= 14 ? [("T3", 256), ("T4", 258)] : [])
        for (index, slot) in tempSlots.enumerated() {
            let raw = Int(Int16(bitPattern: UInt16(u16(frame, slot.1) & 0xFFFF)))
            guard mask & (1 << index) != 0, raw != -2000 else { continue }
            let value = raw / 10
            if slot.0.hasPrefix("MOS") {
                mosTemp = mosTemp.map { max($0, value) } ?? value
            } else {
                temps.append(value)
            }
        }

        var faults = u32(frame, 166 + offset)
        if offset != 0 { faults >>= 16 }
        var protectNames: [String] = []
        for bit in 0..<32 where faults & (1 << UInt64(bit)) != 0 {
            guard bit != 4, bit != 19, let name = Self.protectionNames[bit] else { continue }
            protectNames.append(name)
        }

        let charging = frame[198 + offset] != 0
        let discharging = frame[199 + offset] != 0
        let balancing = frame[172 + offset] != 0

        var rt = BMSRealtime()
        rt.brand = .jikong
        rt.totalVoltage = voltage
        rt.current = current
        rt.power = Int((voltage * current).rounded())
        let soc = Int(frame[173 + offset])
        rt.soc = (0...100).contains(soc) ? soc : 0
        let soh = Int(frame[190 + offset])
        rt.soh = (0...100).contains(soh) ? soh : 0
        if nominal > 0 { rt.physicalCapacity = nominal }
        rt.remainingCapacity = remaining
        let cycles = u32(frame, 182 + offset)
        if cycles <= UInt32(Int32.max) { rt.cycleCount = Int(cycles) }
        rt.flowOverride = current > 0.05 ? "充电" : (current < -0.05 ? "放电" : "静置")
        rt.chargeMOS = charging ? 1 : 0
        rt.dischargeMOS = discharging ? 1 : 0
        rt.balanceState = balancing ? 1 : 0
        rt.temperatures = temps
        rt.temperatureCount = temps.count
        if let mosTemp {
            rt.mosTemperature = mosTemp
            rt.hasMosTemperature = true
        }
        rt.protectNames = protectNames
        rt.cellCount = count
        var cells: [Double] = []
        for index in 0..<count {
            guard cellMask & (1 << UInt64(index)) != 0 else { continue }
            let raw = Int(u16(frame, 6 + index * 2))
            cells.append((1...5000).contains(raw) ? Double(raw) / 1000.0 : 0)
        }
        rt.cellVoltages = cells
        if !cells.isEmpty {
            let valid = cells.filter { $0 > 0 }
            if let hi = valid.max(), let lo = valid.min(), !valid.isEmpty {
                rt.highestCell = hi
                rt.lowestCell = lo
                rt.voltageDiff = hi - lo
                rt.averageCell = valid.reduce(0, +) / Double(valid.count)
            }
        }
        return rt
    }

    private func decodeJk04(_ frame: [UInt8]) -> BMSRealtime? {
        let slots: [Double?] = (0..<24).map { index in
            let raw = float32(frame, 6 + index * 4)
            return raw.isFinite && raw >= 0.5 && raw <= 6.0 ? raw : nil
        }
        let count = jk04CellCount ?? ((slots.lastIndex { $0 != nil } ?? -1) + 1)
        guard (1...24).contains(count),
              slots.prefix(count).filter({ $0 != nil }).count >= 2 else {
            return nil // JK04 没有足够的有效单体电压
        }
        let balance = Int(frame[220])
        guard (0...2).contains(balance) else { return nil }

        var rt = BMSRealtime()
        rt.brand = .jikong
        rt.cellCount = count
        rt.cellVoltages = (0..<count).map { slots[$0] ?? 0 }
        let valid = slots.prefix(count).compactMap { $0 }
        rt.totalVoltage = valid.reduce(0, +)
        if let hi = valid.max(), let lo = valid.min() {
            rt.highestCell = hi
            rt.lowestCell = lo
            rt.voltageDiff = hi - lo
            rt.averageCell = valid.reduce(0, +) / Double(valid.count)
        }
        rt.balanceState = balance != 0 ? 1 : 0
        rt.flowOverride = balance == 0 ? "均衡待机" : "均衡中"
        rt.runningTime = u32(frame, 286)
        return rt
    }

    // MARK: - 工具

    private func float32(_ data: [UInt8], _ index: Int) -> Double {
        guard index + 3 < data.count else { return 0 }
        let bits = UInt32(data[index])
            | (UInt32(data[index + 1]) << 8)
            | (UInt32(data[index + 2]) << 16)
            | (UInt32(data[index + 3]) << 24)
        return Double(Float(bitPattern: bits))
    }

    private func u16(_ data: [UInt8], _ index: Int) -> UInt16 {
        guard index >= 0, index + 1 < data.count else { return 0 }
        return UInt16(data[index]) | (UInt16(data[index + 1]) << 8)
    }

    private func u32(_ data: [UInt8], _ index: Int) -> UInt32 {
        guard index >= 0, index + 3 < data.count else { return 0 }
        return UInt32(data[index])
            | (UInt32(data[index + 1]) << 8)
            | (UInt32(data[index + 2]) << 16)
            | (UInt32(data[index + 3]) << 24)
    }

    private func text(_ data: [UInt8], _ index: Int, _ size: Int) -> String {
        guard index >= 0, index + size <= data.count else { return "" }
        let bytes = data[index..<(index + size)].prefix { $0 != 0 }
            .filter { (32...126).contains(Int($0)) }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    static let protectionNames: [Int: String] = [
        0: "采样线阻异常", 1: "MOS 过温保护", 2: "串数与设置不符",
        5: "总压过压保护", 6: "充电过流保护", 7: "充电短路保护",
        8: "充电过温保护", 9: "充电低温保护", 10: "通信异常",
        11: "单体欠压保护", 12: "总压欠压保护", 13: "放电过流保护", 14: "放电短路保护",
        15: "放电过温保护", 16: "充电 MOS 异常", 17: "放电 MOS 异常",
        18: "GPS 连接异常", 20: "放电开启失败", 21: "电池过温保护", 22: "温度采样异常",
        23: "PL 模块异常", 24: "短路保护解除失败", 25: "二级放电过流保护", 26: "三级放电过流保护",
        27: "放电低温保护", 28: "GPS 远程锁定"
    ]
}
