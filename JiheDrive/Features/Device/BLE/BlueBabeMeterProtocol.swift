import Foundation

// MARK: - 蓝宝计量模块协议（BlueBabe 电量计，自定义 Modbus 变体）
// 帧: FA 50 [dst=0x28] [src=0xA0] [cmd] [plen] [matchCode×6] [payload...] [CRC16×2] E5
// 命令: 0x15 读参数 / 0x18 写数据 / 0x20 写系统数据 / 0x31 操作命令
// CRC16: 初值 0xFFFF，右移异或 0xC328
// 读响应数据域从第 16 字节开始（7 帧头域 + 6 匹配码 + 3 前导），到倒数第 3 字节。

enum BlueBabeCommand {
    static let readParameters: UInt8 = 0x15
    static let writeCommand: UInt8 = 0x18
    static let writeSystemData: UInt8 = 0x20
    static let operatingCommand: UInt8 = 0x31
}

enum BlueBabeError: LocalizedError {
    case matchCode
    case cs
    case deviceError(UInt8)

    var errorDescription: String? {
        switch self {
        case .matchCode: return "匹配码错误，请检查 6 位设备密码"
        case .cs: return "数据校验失败"
        case .deviceError(let code):
            switch code {
            case 0x40: return "地址错误"
            case 0x20: return "未定义命令"
            case 0x10: return "无数据"
            case 0x11, 0x1F: return "写入密码错误"
            case 0x12: return "匹配码错误，请检查 6 位设备密码"
            case 0x80: return "数据校验失败"
            default: return "设备返回错误码 0x\(String(format: "%02X", code))"
            }
        }
    }
}

struct BlueBabeTable1 {
    var totalVoltage: Double?        // 0-1    ×0.01 V
    var totalCurrent: Double?        // 2-5    ×0.01 A 有符号
    var socEstimate: Double?         // 6-7    ×0.1 %
    var batteryStatus: String?       // 8-11   1空载/2充电/4放电
    var currentTemperature: Double?  // 14     有符号 °C
    var remainCapacity: Double?      // 15-18  ×1e-5·Ah（实测帧 009BA3C0→102.0Ah；曾误当 mAh 又÷1000 显示 0.10Ah）
    var remainFullChargeTime: Double?// 12-13  /60 h
    var remainingMileage: Double?    // 37-38  km
    var recoveredEnergy: Double?     // 39-42  wh
    var realtimePower: Double?       // 19-22  有符号 W
    var vehicleCommStatus: String?   // 23
    var chargerSignal: String?       // 24
    var chargeEnergy: Double?        // 25-28  wh
    var dischargeEnergy: Double?     // 29-32  wh
    var totalEnergySaving: Double?   // 33-36  ×0.01 Wh
    var runStatus: String?           // 45
    var bindingStatus: String?       // 47
    var connectionStatus: String?    // 48
    var commStatus: String?          // 49
    var protectionBoard: String?     // 50
    var boundDeviceMac: String?      // 51-56
    var boundDeviceName: String?     // 57-81
    var highestCellVoltage: Double?  // 82-83  ×0.001 V
    var lowestCellVoltage: Double?   // 84-85  ×0.001 V
    var voltageDiff: Double?         // 86-87  ×0.001 V
    var mcuSoftwareVersion: String?  // 90-97
    var deviceMac: String?           // 105-110
    var batteryCalcMethod: String?   // 111
    var ocvSoc: Double?              // 112-113 ×0.1 %
    var boardSyncedSoc: Double?      // 114-115 ×0.1 %

    var meterSOC: Double? { socEstimate.flatMap { $0 > 0 ? $0 : nil } ?? boardSyncedSoc }
    var meterVoltage: Double? { totalVoltage.flatMap { $0 > 0 ? $0 : nil } }
    var meterCurrent: Double? { totalCurrent }
    var meterPower: Double? { realtimePower }
    var meterTemperature: Double? { currentTemperature.flatMap { $0 != 0 ? $0 : nil } }
}

struct BlueBabeTable2 {
    var serialNumber: String?        // 0-15
    var hardwareVersion: String?     // 16-23
    var softwareVersion: String?     // 24-31
    var deviceCode: String?          // 32-39
    var batteryType: String?         // 46
    var batteryCalcMethod: String?   // 218
    var batterySeriesCount: Int?     // 47
    var batteryCapacity: Double?     // 48-51 ×0.001 Ah
    var batteryCycleCount: Int?      // 57-58
    var batteryParallelCount: Int?   // 59
    var energyPer100km: Double?      // 60-61 ×0.01 kwh
    var batterySerial1: String?      // 62-85
    var batterySerial2: String?      // 86-109
    var batterySerial3: String?      // 110-133
}

enum BlueBabeMeterProtocol {
    /// 默认匹配码 [6,6,6,6,6,6] —— 原始数值字节 0x06（非 ASCII 0x36！
    /// 官方校验每个字节 ≤ 9，ASCII 编码会直接被拒并回 0x12 匹配码错误。
    /// 依据：默认匹配码 p=[6,6,6,6,6,6] + 无偏移拼接（原版实现逐位校对实锤）；
    /// 安卓版 bluebabe_protocol.dart 第 31/59 行 charCodeAt-0x30 同口径）
    static let defaultMatchCode: [UInt8] = [0x06, 0x06, 0x06, 0x06, 0x06, 0x06]

    static func matchCode(from password: String) -> [UInt8] {
        let digits = password.compactMap { $0.isNumber ? UInt8(String($0)) : nil }
        return digits.count == 6 ? digits : defaultMatchCode
    }

    /// 设备首包：恰好 6 字节且每个字节 ≤ 9 → 匹配码（原始数值），自动捕获。
    /// 对齐 bluebabe_protocol.dart onNotify L156 / miniapp lanbao.js L276。
    static func capturedMatchCode(from data: Data) -> [UInt8]? {
        let bytes = [UInt8](data)
        guard bytes.count == 6, bytes.allSatisfy({ $0 <= 9 }) else { return nil }
        return bytes
    }

    /// CRC16 变体（poly 0xC328）
    static func crc(_ bytes: [UInt8]) -> UInt16 {
        var value: UInt16 = 0xFFFF
        for byte in bytes {
            value ^= UInt16(byte)
            for _ in 0..<8 {
                if value & 1 != 0 {
                    value >>= 1
                    value ^= 0xC328
                } else {
                    value >>= 1
                }
            }
        }
        return value
    }

    /// 读参数帧：FA 50 28 A0 15 00 09 [match] [dn] [start] [len] [crc] E5
    static func readFrame(dataNumber: UInt8, start: UInt8, length: UInt8, matchCode: [UInt8]) -> Data {
        var body: [UInt8] = [0xFA, 0x50, 0x28, 0xA0, BlueBabeCommand.readParameters, 0x00, 0x09]
        body += matchCode
        body += [dataNumber, start, length]
        let value = crc(body)
        return Data(body + [UInt8(value >> 8), UInt8(value & 0xFF), 0xE5])
    }

    /// 写系统数据帧（电压/电流校准）：FA 50 28 A0 20 00 [plen] [match] [dn] [value...] [crc] E5
    /// plen = 6 匹配码 + 1 dataNumber + len(valueArray)
    static func writeSystemFrame(dataNumber: UInt8, value: UInt32, byteCount: Int, matchCode: [UInt8]) -> Data {
        var valueArray: [UInt8] = []
        for shift in stride(from: (byteCount - 1) * 8, through: 0, by: -8) {
            valueArray.append(UInt8((value >> UInt8(shift)) & 0xFF))
        }
        var body: [UInt8] = [0xFA, 0x50, 0x28, 0xA0, BlueBabeCommand.writeSystemData,
                             0x00, UInt8(6 + 1 + valueArray.count)]
        body += matchCode
        body += [dataNumber]
        body += valueArray
        let checksum = crc(body)
        return Data(body + [UInt8(checksum >> 8), UInt8(checksum & 0xFF), 0xE5])
    }

    /// 操作命令帧（清记录/重启）：FA 50 28 A0 31 [plen2] [match] [dn] [start] [writeLen] [value] [crc] E5
    /// plen = 6+1+1+1+len(valueArray)，writeLen 原样下传
    static func operatingFrame(dataNumber: UInt8, start: UInt8, writeLength: UInt8, value: UInt8, matchCode: [UInt8]) -> Data {
        let payloadLength = 6 + 1 + 1 + 1 + 1
        var body: [UInt8] = [0xFA, 0x50, 0x28, 0xA0, BlueBabeCommand.operatingCommand,
                             UInt8(payloadLength >> 8), UInt8(payloadLength & 0xFF)]
        body += matchCode
        body += [dataNumber, start, writeLength, value]
        let checksum = crc(body)
        return Data(body + [UInt8(checksum >> 8), UInt8(checksum & 0xFF), 0xE5])
    }

    /// 固定匹配码读序列号（modebusRtu._executeWithFixedMatchCode）
    static func readSerialNumberFrame() -> Data {
        var body: [UInt8] = [0xFA, 0x50, 0x28, 0xA0, 0x31, 0x00, 0x09,
                             0x18, 0x15, 0xA3, 0x3B, 0x45, 0x56, 0x29, 0x00, 0x10]
        let checksum = crc(body)
        return Data(body + [UInt8(checksum >> 8), UInt8(checksum & 0xFF), 0xE5])
    }

    // MARK: - 响应解析

    struct Response {
        let command: UInt8
        let dataHex: String       // 数据域 hex（读响应：寄存器字节流）
        let dataBytes: [UInt8]
    }

    /// 校验 + 提取数据域；抛 BlueBabeError
    static func parse(_ data: Data) throws -> Response {
        let bytes = [UInt8](data)
        guard bytes.count >= 17, bytes[0] == 0xFA, bytes[1] == 0x50 else {
            throw DeviceBLEError.invalidFrame("帧头不匹配")
        }
        guard bytes.last == 0xE5 else {
            throw DeviceBLEError.invalidFrame("帧尾缺失")
        }
        let checksum = crc(Array(bytes[0..<(bytes.count - 3)]))
        let remote = UInt16(bytes[bytes.count - 3]) << 8 | UInt16(bytes[bytes.count - 2])
        guard remote == checksum else {
            throw BlueBabeError.cs
        }
        let command = bytes[4]
        // 错误响应：e[6]==7 时倒数第 4 字节为错误码（0x12 匹配码错误等）
        if bytes[6] == 0x07 {
            let errCode = bytes[bytes.count - 4]
            if errCode == 0x12 { throw BlueBabeError.matchCode }
            throw BlueBabeError.deviceError(errCode)
        }
        guard command == BlueBabeCommand.readParameters || command == BlueBabeCommand.writeCommand
                || command == BlueBabeCommand.writeSystemData || command == BlueBabeCommand.operatingCommand else {
            throw DeviceBLEError.invalidFrame("未知命令 0x\(String(command, radix: 16))")
        }
        let payload = Array(bytes[16..<(bytes.count - 3)])
        let hex = payload.map { String(format: "%02X", $0) }.joined()
        return Response(command: command, dataHex: hex, dataBytes: payload)
    }

    // MARK: - 寄存器切片（DispersalData.parseObj 逻辑：按字节偏移）

    private static func slice(_ hex: String, start: Int, length: Int) -> String {
        let chars = Array(hex)
        let begin = start * 2
        guard begin < chars.count else { return "" }
        let end = min(begin + length * 2, chars.count)
        return String(chars[begin..<end])
    }

    private static func uint(_ hex: String) -> UInt64 {
        UInt64(hex, radix: 16) ?? 0
    }

    private static func value(_ hex: String, places: Int, signed: Bool) -> Double {
        let raw = uint(hex)
        if signed {
            // 按位宽做补码有符号换算（8/16/32/64 位十六进制字段）
            let width = Int(hex.count * 4)
            let adjusted: Int64
            if width >= 64 {
                adjusted = Int64(bitPattern: raw)
            } else if raw >= (UInt64(1) << (width - 1)) {
                adjusted = Int64(bitPattern: raw) - (Int64(1) << width)
            } else {
                adjusted = Int64(raw)
            }
            return Double(adjusted) / pow(10, Double(places))
        }
        return Double(raw) / pow(10, Double(places))
    }

    private static func ascii(_ hex: String) -> String {
        var text = ""
        var iterator = hex.makeIterator()
        while let high = iterator.next(), let low = iterator.next() {
            guard let byte = UInt8("\(high)\(low)", radix: 16), byte != 0x00, byte >= 0x20 else { break }
            text.append(Character(UnicodeScalar(byte)))
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    static func parseTable1(_ hex: String) -> BlueBabeTable1 {
        var t = BlueBabeTable1()
        // 表内寄存器地址以字节计（parseObj: substring(2*startAddress)）
        t.totalVoltage = value(slice(hex, start: 0, length: 2), places: 2, signed: false)
        t.totalCurrent = value(slice(hex, start: 2, length: 4), places: 2, signed: true)
        t.socEstimate = value(slice(hex, start: 6, length: 2), places: 1, signed: false)
        t.remainFullChargeTime = value(slice(hex, start: 12, length: 2), places: 0, signed: false) / 60
        let statusRaw = uint(slice(hex, start: 8, length: 4))
        t.batteryStatus = statusRaw == 2 ? "充电" : statusRaw == 4 ? "放电" : statusRaw == 1 ? "空载" : "--"
        t.currentTemperature = value(slice(hex, start: 14, length: 1), places: 0, signed: true)
        // 字段本身已是安时（×1e-5）：102Ah 的包实测 009BA3C0 → 102.0，再 ÷1000 会变 0.10
        t.remainCapacity = value(slice(hex, start: 15, length: 4), places: 5, signed: false)
        t.realtimePower = value(slice(hex, start: 19, length: 4), places: 0, signed: true)
        t.vehicleCommStatus = uint(slice(hex, start: 23, length: 1)) == 1 ? "已连接" : "未连接"
        let chargerRaw = uint(slice(hex, start: 24, length: 1))
        t.chargerSignal = ["开漏输出", "高电平", "低电平"][min(Int(chargerRaw), 2)]
        t.chargeEnergy = value(slice(hex, start: 25, length: 4), places: 0, signed: false)
        t.dischargeEnergy = value(slice(hex, start: 29, length: 4), places: 0, signed: false)
        t.totalEnergySaving = value(slice(hex, start: 33, length: 4), places: 2, signed: false)
        t.remainingMileage = value(slice(hex, start: 37, length: 2), places: 0, signed: false)
        t.recoveredEnergy = value(slice(hex, start: 39, length: 4), places: 0, signed: false)
        t.runStatus = uint(slice(hex, start: 45, length: 1)) == 1 ? "运动" : "静止"
        t.bindingStatus = uint(slice(hex, start: 47, length: 1)) == 1 ? "已绑定" : "未绑定"
        let connRaw = uint(slice(hex, start: 48, length: 1))
        t.connectionStatus = ["未连接", "连接中", "未激活", "已激活"][min(Int(connRaw), 3)]
        t.commStatus = uint(slice(hex, start: 49, length: 1)) == 1 ? "通信成功" : "未通信成功"
        let boardRaw = uint(slice(hex, start: 50, length: 1))
        t.protectionBoard = ["蚂蚁保护板", "彦阳保护板", "极空保护板", "嘉佰达保护板"][min(Int(boardRaw), 3)]
        let macHex = slice(hex, start: 51, length: 6)
        if !macHex.isEmpty, uint(macHex) != 0 {
            t.boundDeviceMac = (0..<macHex.count / 2).map { i in
                let idx = macHex.index(macHex.startIndex, offsetBy: i * 2)
                return String(macHex[idx..<(macHex.index(idx, offsetBy: 2))])
            }.joined(separator: ":")
        }
        t.boundDeviceName = ascii(slice(hex, start: 57, length: 25))
        t.highestCellVoltage = value(slice(hex, start: 82, length: 2), places: 3, signed: false)
        t.lowestCellVoltage = value(slice(hex, start: 84, length: 2), places: 3, signed: false)
        t.voltageDiff = value(slice(hex, start: 86, length: 2), places: 3, signed: false)
        t.mcuSoftwareVersion = ascii(slice(hex, start: 90, length: 8))
        let devMac = slice(hex, start: 105, length: 6)
        if !devMac.isEmpty, uint(devMac) != 0 { t.deviceMac = devMac }
        let calcRaw = uint(slice(hex, start: 111, length: 1))
        t.batteryCalcMethod = ["同步保护板", "电量计OCV计算", "智能计算"][min(Int(calcRaw), 2)]
        t.ocvSoc = value(slice(hex, start: 112, length: 2), places: 1, signed: false)
        t.boardSyncedSoc = value(slice(hex, start: 114, length: 2), places: 1, signed: false)
        return t
    }

    static func parseTable2(_ hex: String) -> BlueBabeTable2 {
        var t = BlueBabeTable2()
        t.serialNumber = ascii(slice(hex, start: 0, length: 16))
        t.hardwareVersion = ascii(slice(hex, start: 16, length: 8))
        t.softwareVersion = ascii(slice(hex, start: 24, length: 8))
        t.deviceCode = ascii(slice(hex, start: 32, length: 8))
        let typeRaw = uint(slice(hex, start: 46, length: 1))
        t.batteryType = typeRaw == 0 ? nil : ["", "三元锂", "磷酸铁锂", "铅酸电池", "三元高压电芯", "星恒锰酸锂电池"][min(Int(typeRaw), 5)]
        t.batterySeriesCount = Int(uint(slice(hex, start: 47, length: 1)))
        t.batteryCapacity = value(slice(hex, start: 48, length: 4), places: 3, signed: false)
        t.batteryCycleCount = Int(uint(slice(hex, start: 57, length: 2)))
        t.batteryParallelCount = Int(uint(slice(hex, start: 59, length: 1)))
        t.energyPer100km = value(slice(hex, start: 60, length: 2), places: 2, signed: false)
        t.batterySerial1 = ascii(slice(hex, start: 62, length: 24))
        t.batterySerial2 = ascii(slice(hex, start: 86, length: 24))
        t.batterySerial3 = ascii(slice(hex, start: 110, length: 24))
        let calcRaw = uint(slice(hex, start: 218, length: 1))
        t.batteryCalcMethod = calcRaw == 0 ? nil : ["同步保护板", "电量计OCV计算", "智能计算"][min(Int(calcRaw), 2)]
        return t
    }
}
