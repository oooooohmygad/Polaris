import Foundation

/// 达锂 / 百衡经典三代只读帧。
///
/// 请求 13 字节：`A5 40 <命令> 08` + 8 字节 0 + 校验（前面各字节之和的低 8 位）。
/// 应答：`A5 01 <命令> 08` + 8 字节数据 + 同样的校验。
/// `0x90` 总览（电压 0.1V、电流以 30000 为静置点、SOC），`0x91` 单体（毫伏），`0x93` 充放电 MOS。
/// GATT 常见 FFF0 服务，FFF2 写、FFF1 收。
final class DalyProtocol {
    private var buffer: [UInt8] = []
    private var step = 0
    private var cells: [Double] = []
    private var chargeMOS: UInt8 = 0
    private var dischargeMOS: UInt8 = 0
    private var voltage = 0.0
    private var current = 0.0
    private var soc = 0
    private var temperatures: [Int] = []
    private var hasOverview = false
    private let capacity = 512

    func reset() {
        buffer.removeAll(keepingCapacity: true)
        step = 0
        cells.removeAll(keepingCapacity: true)
        chargeMOS = 0
        dischargeMOS = 0
        voltage = 0
        current = 0
        soc = 0
        temperatures.removeAll(keepingCapacity: true)
        hasOverview = false
    }

    func pollRequest() -> Data {
        let command: UInt8
        switch step % 4 {
        case 0: command = 0x90
        case 1: command = 0x91
        case 2: command = 0x93
        default: command = 0x92
        }
        step += 1
        return Self.request(command)
    }

    static func request(_ command: UInt8) -> Data {
        var bytes: [UInt8] = [0xA5, 0x40, command, 0x08, 0, 0, 0, 0, 0, 0, 0, 0]
        let sum = bytes.reduce(0) { ($0 + Int($1)) & 0xFF }
        bytes.append(UInt8(sum))
        return Data(bytes)
    }

    func onNotify(_ chunk: Data) -> BMSRealtime? {
        guard !chunk.isEmpty else { return nil }
        buffer.append(contentsOf: [UInt8](chunk))
        if buffer.count > capacity { buffer.removeFirst(buffer.count - capacity) }
        var latest: BMSRealtime?
        while let frame = drain() {
            if let snap = decode(frame) { latest = snap }
        }
        return latest
    }

    private func drain() -> [UInt8]? {
        while let start = buffer.firstIndex(of: 0xA5) {
            if start > 0 { buffer.removeFirst(start) }
            guard buffer.count >= 5 else { return nil }
            let length = Int(buffer[3])
            // 伪帧头（length > 64）：必须丢弃该 0xA5 继续往后找，否则整条缓冲会卡死 ~40 秒直到溢出
            guard length <= 64 else {
                buffer.removeFirst()
                continue
            }
            let total = 4 + length + 1
            guard buffer.count >= total else { return nil }
            let frame = Array(buffer.prefix(total))
            let body = frame.dropLast()
            let sum = body.reduce(0) { ($0 + Int($1)) & 0xFF }
            guard sum == Int(frame.last ?? 0) else {
                // 校验未过只滑掉当前 0xA5，保留后续可能紧邻的合法帧头
                buffer.removeFirst()
                continue
            }
            buffer.removeFirst(total)
            return frame
        }
        buffer.removeAll(keepingCapacity: true)
        return nil
    }

    private func decode(_ frame: [UInt8]) -> BMSRealtime? {
        guard frame.count >= 13, frame[0] == 0xA5, frame[3] == 0x08 else { return nil }
        let command = frame[2]
        let data = Array(frame[4..<12])
        switch command {
        case 0x91:
            let index = Int(data[0])
            guard index > 0 else { return nil }
            let base = (index - 1) * 3
            if cells.count < base { cells.append(contentsOf: Array(repeating: 0, count: base - cells.count)) }
            for slot in 0..<3 {
                let raw = (UInt16(data[1 + slot * 2]) << 8) | UInt16(data[2 + slot * 2])
                guard raw > 0 else { continue }
                let volts = Double(raw) / 1000
                let at = base + slot
                if at < cells.count { cells[at] = volts } else { cells.append(volts) }
            }
            return hasOverview ? snapshot() : nil
        case 0x92:
            let maxTemp = Int(data[0]) - 40
            let minTemp = Int(data[2]) - 40
            var parsed: [Int] = []
            if (-40...150).contains(maxTemp) { parsed.append(maxTemp) }
            if (-40...150).contains(minTemp), minTemp != maxTemp { parsed.append(minTemp) }
            if !parsed.isEmpty { temperatures = parsed }
            return hasOverview ? snapshot() : nil
        case 0x93:
            chargeMOS = data[0] == 0 ? 0 : 1
            dischargeMOS = data[1] == 0 ? 0 : 1
            return hasOverview ? snapshot() : nil
        case 0x90:
            voltage = Double((UInt16(data[0]) << 8) | UInt16(data[1])) * 0.1
            let rawCurrent = Int((UInt16(data[4]) << 8) | UInt16(data[5]))
            current = (Double(rawCurrent) - 30000) * 0.1
            soc = Int(data[6])
            hasOverview = true
            return snapshot()
        default:
            return nil
        }
    }

    private func snapshot() -> BMSRealtime {
        var snap = BMSRealtime()
        snap.brand = .daly
        snap.cellVoltages = cells.filter { $0 > 0 }
        snap.cellCount = snap.cellVoltages.count
        if let high = snap.cellVoltages.max(), let low = snap.cellVoltages.min(), !snap.cellVoltages.isEmpty {
            snap.highestCell = high
            snap.lowestCell = low
            snap.voltageDiff = high - low
            snap.averageCell = snap.cellVoltages.reduce(0, +) / Double(snap.cellVoltages.count)
        }
        snap.chargeMOS = chargeMOS
        snap.dischargeMOS = dischargeMOS
        snap.temperatures = temperatures
        snap.temperatureCount = temperatures.count
        snap.totalVoltage = voltage
        snap.current = current
        snap.soc = min(100, max(0, soc))
        snap.power = Int((voltage * current).rounded())
        if current > 0.3 { snap.state = 1 }
        else if current < -0.3 { snap.state = 2 }
        return snap
    }
}
