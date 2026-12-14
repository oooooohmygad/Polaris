import Foundation

// MARK: - 潘驴科技水冷协议（实机 HCI 抓包确认：BLE FFE0 / FFE1 + Modbus RTU CRC16-LE）
//
// 实机抓包来源：PANLV_0140BB（iOS bluetoothd-hci-latest.pklg，240 条 ATT 报文全部 CRC16 通过）
// - 通道：Service 0xFFE0 / Characteristic 0xFFE1（Notify + Write With Response）
// - 读全部 24 个寄存器（0x0000~0x0017）：TX `01 04 00 00 00 18 F0 00` → RX 53B (`01 04 30 <48B> <CRC16-LE>`)
// - 读实时 2 个寄存器（0x0000~0x0001）：TX `01 04 00 00 00 02 71 CB` → RX  9B (`01 04 04 <4B> <CRC16-LE>`)
//   - reg[0] (0x0000): 温度 × 10（如 219 = 21.9 ℃）
//   - reg[1] (0x0001): 当前输出百分比（0~100%）
//   - reg[2] (0x0002): 工作模式（1=温控模式, 2=转把模式, 3=玩家模式, 0=定速模式）
//   - reg[3] (0x0003): 启动温度（℃）
//   - reg[4] (0x0004): 全速温度（℃）
//   - reg[5] (0x0005): 关闭温度（℃）
//   - reg[6] (0x0006): 定速模式目标输出百分比（0~100%）
//   - reg[7] (0x0007): 初始转速百分比（0~100%）
// - 写单个寄存器（潘驴自定义功能码 0x03）：TX `01 03 <regHi> <regLo> <valHi> <valLo> <CRC16-LE>` → RX `4F 4B` ("OK")

enum PanlvWaterCoolerMode: Int, CaseIterable, Identifiable, Equatable {
    case tempControl = 1
    case throttle = 2
    case player = 3
    case constantSpeed = 0

    var id: Int { rawValue }

    /// 展示顺序与「潘驴科技」小程序四宫格一致：温控 → 转把 → 玩家 → 定速
    static let displayOrder: [PanlvWaterCoolerMode] = [.tempControl, .throttle, .player, .constantSpeed]

    var title: String {
        switch self {
        case .tempControl: return "温控模式"
        case .throttle: return "转把模式"
        case .player: return "玩家模式"
        case .constantSpeed: return "定速模式"
        }
    }

    var shortTitle: String {
        switch self {
        case .tempControl: return "温控"
        case .throttle: return "转把"
        case .player: return "玩家"
        case .constantSpeed: return "定速"
        }
    }

    var symbol: String {
        switch self {
        case .tempControl: return "thermometer.medium"
        case .throttle: return "gauge.with.needle.fill"
        case .player: return "gamecontroller.fill"
        case .constantSpeed: return "checkmark.shield.fill"
        }
    }
}

struct PanlvWaterCoolerSnapshot: Equatable {
    let temperatureC: Double
    let outputPercent: Int
    let mode: PanlvWaterCoolerMode?
    let startTempC: Int?
    let fullSpeedTempC: Int?
    let stopTempC: Int?
    let fixedSpeedPercent: Int?
    let initialSpeedPercent: Int?
    /// 若硬件在 reg[22..23] 上报真实转速则保留；当前实机抓包实时轮询仅传温度与输出%，由满速额定 RPM 换算平均转速。
    let reportedRPM: Int?
    let isFullRegisterBlock: Bool
}

enum PanlvWaterCoolerEvent: Equatable {
    case snapshot(PanlvWaterCoolerSnapshot)
    case writeAck
}

enum PanlvWaterCoolerProtocol {
    static let slaveAddress: UInt8 = 0x01
    static let readFuncCode: UInt8 = 0x04
    static let writeFuncCode: UInt8 = 0x03

    static let regMode: UInt16 = 0x0002
    static let regFixedSpeed: UInt16 = 0x0006

    /// 潘驴科技实机 100% 输出对应的满速额定转速（17000 RPM）
    static let defaultRatedMaxRPM: Int = 17000

    /// 读全部 24 个寄存器（0x0000~0x0017）：`01 04 00 00 00 18 F0 00`
    static let fullReadFrame = buildReadFrame(startRegister: 0x0000, count: 24)

    /// 读实时 2 个寄存器（温度 + 当前输出%）：`01 04 00 00 00 02 71 CB`
    static let realtimeReadFrame = buildReadFrame(startRegister: 0x0000, count: 2)

    static func buildReadFrame(startRegister: UInt16, count: UInt16) -> Data {
        let body: [UInt8] = [
            slaveAddress,
            readFuncCode,
            UInt8(startRegister >> 8),
            UInt8(startRegister & 0xFF),
            UInt8(count >> 8),
            UInt8(count & 0xFF),
        ]
        return appendCRC(body)
    }

    static func buildWriteFrame(register: UInt16, value: UInt16) -> Data {
        let body: [UInt8] = [
            slaveAddress,
            writeFuncCode,
            UInt8(register >> 8),
            UInt8(register & 0xFF),
            UInt8(value >> 8),
            UInt8(value & 0xFF),
        ]
        return appendCRC(body)
    }

    static func setModeFrame(_ mode: PanlvWaterCoolerMode) -> Data {
        buildWriteFrame(register: regMode, value: UInt16(mode.rawValue))
    }

    static func setFixedSpeedFrame(_ percent: Int) -> Data {
        let clamped = min(max(percent, 0), 100)
        return buildWriteFrame(register: regFixedSpeed, value: UInt16(clamped))
    }

    /// 根据当前输出百分比与满速额定 RPM 计算平均转速（或优先返回硬件上报转速）。
    static func effectiveRPM(outputPercent: Int, ratedMaxRPM: Int, reportedRPM: Int? = nil) -> Int {
        if let reportedRPM, reportedRPM > 0 { return reportedRPM }
        let clampedPct = min(max(outputPercent, 0), 100)
        guard clampedPct > 0, ratedMaxRPM > 0 else { return 0 }
        return Int((Double(clampedPct) / 100.0 * Double(ratedMaxRPM)).rounded())
    }

    static func crc16Modbus(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for b in bytes {
            crc ^= UInt16(b)
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ 0xA001
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }

    private static func appendCRC(_ body: [UInt8]) -> Data {
        let crc = crc16Modbus(body[...])
        var frame = body
        frame.append(UInt8(crc & 0xFF))
        frame.append(UInt8(crc >> 8))
        return Data(frame)
    }
}

/// 流式分包解码器：支持 BLE 20B 分片重组，严格校验 CRC16-Modbus（小端）并识别 "OK" 写入回执。
final class PanlvWaterCoolerDecoder {
    private var buffer: [UInt8] = []

    func reset() {
        buffer.removeAll(keepingCapacity: false)
    }

    func feed(_ data: Data) -> [PanlvWaterCoolerEvent] {
        guard !data.isEmpty else { return [] }
        buffer.append(contentsOf: data)
        if buffer.count > 512 {
            buffer.removeFirst(buffer.count - 256)
        }

        var events: [PanlvWaterCoolerEvent] = []
        while !buffer.isEmpty {
            // 1) ASCII "OK" 写入应答（4F 4B）
            if buffer.count >= 2, buffer[0] == 0x4F, buffer[1] == 0x4B {
                buffer.removeFirst(2)
                events.append(.writeAck)
                continue
            }

            // 2) 跳过设备偶发的 AT+NAME?\r\n 等开机串口杂讯
            if buffer[0] != PanlvWaterCoolerProtocol.slaveAddress {
                buffer.removeFirst()
                continue
            }

            guard buffer.count >= 3 else { break }
            guard buffer[1] == PanlvWaterCoolerProtocol.readFuncCode else {
                buffer.removeFirst()
                continue
            }

            let byteCount = Int(buffer[2])
            // 已知有效返回：4 字节（2 寄存器实时）或 48 字节（24 寄存器全量），也兼容其他偶数寄存器块（4...96）
            guard byteCount >= 4, byteCount <= 96, byteCount % 2 == 0 else {
                buffer.removeFirst()
                continue
            }

            let totalLength = 3 + byteCount + 2
            guard buffer.count >= totalLength else { break }

            let payloadSlice = buffer[0..<(3 + byteCount)]
            let expectedCRC = PanlvWaterCoolerProtocol.crc16Modbus(payloadSlice)
            let actualCRC = UInt16(buffer[3 + byteCount]) | (UInt16(buffer[4 + byteCount]) << 8)
            guard expectedCRC == actualCRC else {
                buffer.removeFirst()
                continue
            }

            let regCount = byteCount / 2
            var regs: [UInt16] = []
            regs.reserveCapacity(regCount)
            for i in 0..<regCount {
                let offset = 3 + i * 2
                regs.append((UInt16(buffer[offset]) << 8) | UInt16(buffer[offset + 1]))
            }
            buffer.removeFirst(totalLength)

            let rawTemp = Int16(bitPattern: regs[0])
            let tempC = Double(rawTemp) / 10.0
            guard tempC >= -40, tempC <= 180 else { continue }
            let outputPct = min(max(Int(regs[1]), 0), 100)

            if regCount >= 8 {
                let mode = PanlvWaterCoolerMode(rawValue: Int(regs[2]))
                let rpm22 = regCount > 22 ? Int(regs[22]) : 0
                let rpm23 = regCount > 23 ? Int(regs[23]) : 0
                let reportedRPM: Int? = {
                    if rpm22 > 0 && rpm23 > 0 { return (rpm22 + rpm23) / 2 }
                    if rpm22 > 0 { return rpm22 }
                    if rpm23 > 0 { return rpm23 }
                    return nil
                }()
                events.append(.snapshot(PanlvWaterCoolerSnapshot(
                    temperatureC: tempC,
                    outputPercent: outputPct,
                    mode: mode,
                    startTempC: Int(regs[3]),
                    fullSpeedTempC: Int(regs[4]),
                    stopTempC: Int(regs[5]),
                    fixedSpeedPercent: min(max(Int(regs[6]), 0), 100),
                    initialSpeedPercent: min(max(Int(regs[7]), 0), 100),
                    reportedRPM: reportedRPM,
                    isFullRegisterBlock: true
                )))
            } else {
                events.append(.snapshot(PanlvWaterCoolerSnapshot(
                    temperatureC: tempC,
                    outputPercent: outputPct,
                    mode: nil,
                    startTempC: nil,
                    fullSpeedTempC: nil,
                    stopTempC: nil,
                    fixedSpeedPercent: nil,
                    initialSpeedPercent: nil,
                    reportedRPM: nil,
                    isFullRegisterBlock: false
                )))
            }
        }
        return events
    }
}
