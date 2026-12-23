import Foundation

// MARK: - 速牛计量模块协议（SUNIU-Q 电量计，官方小程序 wxd850fbfbffc14db7 逆向）
// Modbus 变体帧：帧头 FA 50，目标地址 C7、源地址 25，帧尾 E5。
// CRC16 自定义多项式（初值 0xFFFF，逐字节异或后 8 位移位，移出 1 时异或 0xC328），
// CRC 两字节大端（高在前）放在 E5 之前，校验范围 = 全帧去掉末尾 3 字节（CRC+E5）。
// 读取命令 0x15：FA 50 C7 25 15 00 09 [匹配码×6] [数据号] [起始地址] [读长度] [CRC2] E5
//   表1（实时）：数据号 1 / 起始 0 / 长度 111；表2（设备信息）：数据号 2 / 起始 0 / 长度 134
// 应答与请求同构：数据区从第 16 字节开始（前 16 字节 = 8 字节头 + 匹配码 + 数据号/地址/长度回显）。
// 错误帧：[FA 50 C7 25 cmd 00 07 状态码 CRC2 E5]，状态码 18=匹配码错误 17/31=密码错 64=地址错 16=无数据 32=未定义命令 128=校验错。
// 匹配码 = 设备 6 位数字密码，按原始数值字节（0-9）下发（官方 Array.from(devPassword, Number)）。

enum SuniuMeterCommand {
    static let readParameters: UInt8 = 0x15
    static let writeCommand: UInt8 = 0x18
    static let writeSystemData: UInt8 = 0x20
    static let operatingCommand: UInt8 = 0x31
}

struct SuniuTable1 {
    var totalVoltage: Double = 0          // V，[0..<2] /100
    var totalCurrent: Double = 0          // A，[2..<6] i32 /100（有符号）
    var soc: Double = 0                   // %，[6..<8] /10
    var statusRaw: UInt32 = 0             // [8..<12] 位标志：1 空载 / 2 充电 / 4 放电
    var fullChargeHours: Int = 0          // [12..<14] 官方 unit "h" dp0，原始即小时
    var temperature: Int = 0              // [14] i8 ℃
    var remainCapacityAh: Double = 0      // [15..<19] 原始 /1e5 mAh，换算 Ah
    var realtimePower: Int = 0            // [19..<23] i32 W
    var vehicleCommStatus: Int = 0        // [23]
    var chargerConnected: Bool = false    // [24] 非 0 = 充电器已接入
    var chargeEnergy: Double = 0          // [25..<29] Wh
    var dischargeEnergy: Double = 0       // [29..<33] Wh
    var totalEnergy: Double = 0           // [33..<37] /100 Wh
    var remainMileage: Int = 0            // [37..<39] km
    var recoveredEnergy: Double = 0       // [39..<43] Wh
    var supportFlags: UInt16 = 0          // [43..<45] bit8=增强CRC bit7=可读MAC
    var runStatus: Int = 0                // [45] 0 静止 / 1 运动
    var bindingStatus: Int = 0            // [47]
    var connectionStatus: Int = 0         // [48] 3=已激活
    var commStatus: Int = 0               // [49] 1=通信成功
    var boardType: Int = 0                // [50] 1蚂蚁 2彦阳 3极空 4嘉佰达
    var boundMac: String = ""             // [51..<57]
    var boundName: String = ""            // [57..<82]
    var highestCell: Double = 0           // [82..<84] /1000 V
    var lowestCell: Double = 0            // [84..<86] /1000 V
    var voltageDiff: Double = 0           // [86..<88] /1000 V
    var mcuVersion: String = ""           // [90..<98] ASCII
    var wiredBindingStatus: Int = 0       // [98]
    var wiredCommStatus: Int = 0          // [99]
    var wiredBatteryType: Int = 0         // [100]
    var deviceMac: String = ""            // [105..<111]

    /// 电池状态文案（位测试，兼容多状态叠加）
    var batteryStatus: String {
        if statusRaw == 0 { return "--" }
        if statusRaw & 2 != 0 { return "充电" }
        if statusRaw & 4 != 0 { return "放电" }
        if statusRaw & 1 != 0 { return "空载" }
        return "状态\(statusRaw)"
    }
    var reportedVoltageDiff: Double? {
        voltageDiff > 0 || (highestCell > 0 && lowestCell > 0) ? voltageDiff : nil
    }
    var isCharging: Bool { statusRaw & 2 != 0 }
    var isDischarging: Bool { statusRaw & 4 != 0 }
}

struct SuniuTable2 {
    var serialNumber: String = ""         // [0..<16] ASCII
    var hardwareVersion: String = ""      // [16..<24]
    var softwareVersion: String = ""      // [24..<32]
    var deviceCode: String = ""           // [32..<40]
    var batteryType: String = "--"        // [46] 1三元锂 2磷酸铁锂 3铅酸
    var batterySeriesCount: Int = 0       // [47]
    var batteryCapacityAh: Double = 0     // [48..<52] /1000 Ah
    var manufacturerA: Int = 0            // [52]
    var manufacturerB: Int = 0            // [53]
    var modelA: Int = 0                   // [54]
    var modelB: Int = 0                   // [55]
    var loopPosition: Int = 0             // [56] 0无 1充电回路 2充放电回路
    var cycleCount: Int = 0               // [57..<59]
    var parallelCount: Int = 0            // [59]
    var consumptionPer100km: Double = 0   // [60..<62] /100 kWh
    var batterySN1: String = ""           // [62..<86]
    var batterySN2: String = ""           // [86..<110]
    var batterySN3: String = ""           // [110..<134]
}

enum SuniuMeterError: Int {
    case crc = 128
    case address = 64
    case unknownCommand = 32
    case noData = 16
    case writePassword = 17
    case matchCode = 18
    case writePassword31 = 31

    var message: String {
        switch self {
        case .crc: return "校验错误"
        case .address: return "地址错误"
        case .unknownCommand: return "未定义命令"
        case .noData: return "无数据"
        case .writePassword, .writePassword31: return "写入密码错误"
        case .matchCode: return "匹配码错误"
        }
    }
}

enum SuniuMeterProtocol {
    static let deviceNamePrefix = "SUNIU-Q"
    static let table1DataNumber: UInt8 = 1
    static let table2DataNumber: UInt8 = 2
    static let table1Length: UInt8 = 111
    static let table2Length: UInt8 = 134

    /// 官方 crcCheck：初值 0xFFFF，先异或字节再 8 位移位，移出 1 异或 0xC328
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

    /// 匹配码：6 位数字 → 原始数值字节（官方 Array.from(devPassword, Number)，非 ASCII）
    static func matchCode(from text: String) -> [UInt8] {
        let digits = text.filter { $0.isNumber }
        guard digits.count == 6 else { return [] }
        return digits.compactMap { UInt8($0.wholeNumberValue ?? 0) }
    }

    private static func frame(_ body: [UInt8]) -> Data {
        let value = crc(body)
        return Data(body + [UInt8(value >> 8), UInt8(value & 0xFF), 0xE5])
    }

    /// 写类帧组装：官方 f() 对非读命令 CRC += snCRC（服务器 computeSnCrc 下发，拿不到时 +0）
    private static func frame(_ body: [UInt8], crcOffset: UInt16) -> Data {
        let value = crc(body) &+ crcOffset
        return Data(body + [UInt8(value >> 8), UInt8(value & 0xFF), 0xE5])
    }

    // MARK: - 写帧（设置参数，官方 modebusRtu._execute 组帧实锤）

    /// 值编码 helper：官方 hexStringToTwoBytes/FourBytes 全大端
    static func bytes16Big(_ v: Int) -> [UInt8] { [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
    static func bytes32Big(_ v: Int) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }
    /// 小数缩放 → 大端 2 字节（官方 decimalStringToHex + hexStringToTwoBytes，如百公里耗能 ×100）
    static func scaledBytes16(_ value: Double, decimals: Int) -> [UInt8] {
        bytes16Big(Int((value * pow(10, Double(decimals))).rounded()))
    }

    /// 0x18 写参数：FA 50 C7 25 18 00 WL + 匹配码×6 + dn + sa + rl + valueArray
    /// 官方实锤：电池类型 dn2 sa46 wl10 / 串数 dn2 sa47 wl10 / 容量 dn2 sa48 wl13(×1000, 4字节)
    /// / 回路位置 dn2 sa56 wl10 / 并联数 dn2 sa59 wl10 / 百公里耗能 dn2 sa60 wl11(×100, 2字节)
    static func writeFrame(dataNumber: UInt8, startAddress: UInt8, readLength: UInt8, writeLength: UInt8,
                           valueArray: [UInt8], matchCode: [UInt8], snCRC: UInt16 = 0) -> Data? {
        guard matchCode.count == 6 else { return nil }
        let body: [UInt8] = [0xFA, 0x50, 0xC7, 0x25, SuniuMeterCommand.writeCommand, 0x00, writeLength]
            + matchCode + [dataNumber, startAddress, readLength] + valueArray
        return frame(body, crcOffset: snCRC)
    }

    /// 0x20 写系统数据：FA 50 C7 25 20 00 WL + 匹配码×6 + dn [+ sa] [+ valueArray]
    /// 官方实锤：空载电流自动校准 dn16 wl9 [0,0] / 充电电流校准 dn17 wl11(×1000, 4字节) / 空载电流校准 dn18 wl11
    static func writeSystemFrame(dataNumber: UInt8, startAddress: UInt8?, writeLength: UInt8,
                                 valueArray: [UInt8], matchCode: [UInt8], snCRC: UInt16 = 0) -> Data? {
        guard matchCode.count == 6 else { return nil }
        var body: [UInt8] = [0xFA, 0x50, 0xC7, 0x25, SuniuMeterCommand.writeSystemData, 0x00, writeLength]
            + matchCode + [dataNumber]
        if let startAddress { body.append(startAddress) }
        body += valueArray
        return frame(body, crcOffset: snCRC)
    }

    /// 0x31 操作命令：FA 50 C7 25 31 00 LEN + 匹配码×6 + dn + sa + WL + valueArray
    /// LEN = 匹配码6 + dn/sa 2 + valueArray + 1 的十进制值大端 2 字节
    /// 官方实锤：清充电能量 dn9 sa20 wl65 / 清放电能量 dn8 sa18 wl33 / 设备重启 dn3 sa48 wl49，valueArray 均 [0]
    static func operatingFrame(dataNumber: UInt8, startAddress: UInt8, writeLength: UInt8,
                               valueArray: [UInt8], matchCode: [UInt8], snCRC: UInt16 = 0) -> Data? {
        guard matchCode.count == 6 else { return nil }
        let dataDomainLength = matchCode.count + 2 + valueArray.count + 1
        let body: [UInt8] = [0xFA, 0x50, 0xC7, 0x25, SuniuMeterCommand.operatingCommand]
            + bytes16Big(dataDomainLength) + matchCode + [dataNumber, startAddress, writeLength] + valueArray
        return frame(body, crcOffset: snCRC)
    }

    /// 读取帧（命令 0x15）
    static func readFrame(dataNumber: UInt8, start: UInt8, length: UInt8, matchCode: [UInt8]) -> Data? {
        guard matchCode.count == 6 else { return nil }
        let body: [UInt8] = [0xFA, 0x50, 0xC7, 0x25, SuniuMeterCommand.readParameters, 0x00, 0x09]
            + matchCode + [dataNumber, start, length]
        return frame(body)
    }

    static func table1Frame(matchCode: [UInt8]) -> Data? {
        readFrame(dataNumber: table1DataNumber, start: 0, length: table1Length, matchCode: matchCode)
    }

    static func table2Frame(matchCode: [UInt8]) -> Data? {
        readFrame(dataNumber: table2DataNumber, start: 0, length: table2Length, matchCode: matchCode)
    }

    // MARK: - 解析

    enum Event {
        case table1(SuniuTable1)
        case table2(SuniuTable2)
        case error(SuniuMeterError)
        /// 写入应答（0x18/0x20/0x31 echo，CRC 通过且非错误帧）
        case writeOK
        case other
    }

    /// 长度字段覆盖数据域；BLE 通知可以在帧中间切分，数据域内也可能出现 E5。
    static func extractFrames(from buffer: inout [UInt8]) -> [[UInt8]] {
        var frames: [[UInt8]] = []
        while let head = buffer.firstIndex(of: 0xFA) {
            if head > 0 { buffer.removeFirst(head) }
            guard buffer.count >= 2 else { return frames }
            guard buffer[1] == 0x50 else {
                buffer.removeFirst()
                continue
            }
            guard buffer.count >= 7 else { return frames }
            let size = (Int(buffer[5]) << 8 | Int(buffer[6])) + 10
            guard (11...256).contains(size) else {
                buffer.removeFirst()
                continue
            }
            guard buffer.count >= size else { return frames }
            let frame = Array(buffer.prefix(size))
            if verify(frame) {
                frames.append(frame)
                buffer.removeFirst(size)
            } else {
                buffer.removeFirst()
            }
        }
        buffer.removeAll()
        return frames
    }

    /// 校验：长度 ≥11、E5 结尾、CRC 覆盖 [0, count-3)，两字节大端
    static func verify(_ frame: [UInt8]) -> Bool {
        guard frame.count >= 11, frame[0] == 0xFA, frame[1] == 0x50, frame[frame.count - 1] == 0xE5 else { return false }
        let expect = crc(Array(frame[0..<(frame.count - 3)]))
        return frame[frame.count - 3] == UInt8(expect >> 8) && frame[frame.count - 2] == UInt8(expect & 0xFF)
    }

    /// 解析一帧应答
    static func parse(_ frame: [UInt8]) -> Event? {
        guard verify(frame) else { return nil }
        // 错误帧：plen1 = 0x07，状态码在 CRC 前一拍（frame[count-4]）。
        // b475 真机实锤：错误帧实际为 17 字节 FA50 25C7 15 0007 FF×5 01 12 CRC2 E5，
        // 旧判定取 frame[7]（=0xFF 伪装匹配码回显）识别不出，被下方守卫吞成 .other，
        // 界面「没有数据」也无提示；真身状态码 0x12=18=匹配码错误。
        if frame.count >= 11, frame[5] == 0x00, frame[6] == 0x07,
           let status = SuniuMeterError(rawValue: Int(frame[frame.count - 4])) {
            return .error(status)
        }
        // 写入应答：命令码 echo（0x18/0x20/0x31），CRC 通过且非错误帧即视为写入成功
        if frame.count >= 5,
           frame[4] == SuniuMeterCommand.writeCommand
            || frame[4] == SuniuMeterCommand.writeSystemData
            || frame[4] == SuniuMeterCommand.operatingCommand {
            return .writeOK
        }
        // b474 崩溃实锤（EXC_BREAKPOINT parse+388）：设备会回 CRC 通过但长度 17/18 的非标准短帧，
        // 旧守卫 count > 16 放行后 frame[16..<(count-3)] 变 16..<14 反向 Range 直接 trap。
        // 数据区 [16, count-3) 至少要合法，必须 count >= 19。
        guard frame.count >= 19, frame[4] == SuniuMeterCommand.readParameters else { return .other }
        let data = Array(frame[16..<(frame.count - 3)])
        let dataNumber = frame.count > 13 ? frame[13] : 0
        // 数据号优先；长度兜底（部分固件回显字段缺失）
        if dataNumber == table1DataNumber || data.count == Int(table1Length) {
            return data.count >= Int(table1Length) ? .table1(parseTable1(data)) : .other
        }
        if dataNumber == table2DataNumber || data.count == Int(table2Length) {
            return data.count >= Int(table2Length) ? .table2(parseTable2(data)) : .other
        }
        return .other
    }

    private static func ascii(_ data: [UInt8], _ range: Range<Int>) -> String {
        guard range.upperBound <= data.count else { return "" }
        return data[range].compactMap {
            $0 >= 0x20 && $0 < 0x7F ? String(UnicodeScalar($0)) : nil
        }.joined().trimmingCharacters(in: .whitespaces)
    }

    private static func u16(_ data: [UInt8], _ i: Int) -> Int {
        guard i + 1 < data.count else { return 0 }
        return Int(data[i]) << 8 | Int(data[i + 1])
    }

    private static func u32(_ data: [UInt8], _ i: Int) -> UInt32 {
        guard i + 3 < data.count else { return 0 }
        return UInt32(data[i]) << 24 | UInt32(data[i + 1]) << 16 | UInt32(data[i + 2]) << 8 | UInt32(data[i + 3])
    }

    private static func i32(_ data: [UInt8], _ i: Int) -> Int {
        let v = u32(data, i)
        return v > 2147483647 ? Int(Int64(v) - 4294967296) : Int(v)
    }

    private static func i8(_ data: [UInt8], _ i: Int) -> Int {
        guard i < data.count else { return 0 }
        return data[i] > 127 ? Int(data[i]) - 256 : Int(data[i])
    }

    private static func mac(_ data: [UInt8], _ range: Range<Int>) -> String {
        guard range.upperBound <= data.count else { return "" }
        return data[range].map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    /// 表1（实时数据，111 字节）：字节偏移 = 官方 startAddress（DispersalData 2×startAddress 为 hex 串偏移）
    static func parseTable1(_ d: [UInt8]) -> SuniuTable1 {
        var t = SuniuTable1()
        t.totalVoltage = Double(u16(d, 0)) * 0.01
        t.totalCurrent = Double(i32(d, 2)) * 0.01
        t.soc = Double(u16(d, 6)) * 0.1
        t.statusRaw = u32(d, 8)
        t.fullChargeHours = u16(d, 12)
        t.temperature = i8(d, 14)
        // 官方 decimalPlaces:5（BigInt 大端直转 /1e5，unit "mAh" 是官方标注错误，量纲为 Ah）。
        // 真机 10260000 → 102.6Ah：对 90% SOC 即额定 ~114Ah（72V100Ah 级老年代步车），
        // 且 102.6Ah×80.61V=8.27kWh 与累计充电能量 824Wh 量级吻合；/1e6 的 10.26Ah 需额定 11.4Ah 不成立。
        t.remainCapacityAh = Double(u32(d, 15)) / 100_000
        t.realtimePower = i32(d, 19)
        t.vehicleCommStatus = i8(d, 23)
        t.chargerConnected = d.count > 24 ? d[24] != 0 : false
        t.chargeEnergy = Double(u32(d, 25))
        t.dischargeEnergy = Double(u32(d, 29))
        t.totalEnergy = Double(u32(d, 33)) * 0.01
        t.remainMileage = u16(d, 37)
        t.recoveredEnergy = Double(u32(d, 39))
        t.supportFlags = UInt16(u16(d, 43) & 0xFFFF)
        t.runStatus = d.count > 45 ? Int(d[45]) : 0
        t.bindingStatus = d.count > 47 ? Int(d[47]) : 0
        t.connectionStatus = d.count > 48 ? Int(d[48]) : 0
        t.commStatus = d.count > 49 ? Int(d[49]) : 0
        t.boardType = d.count > 50 ? Int(d[50]) : 0
        t.boundMac = mac(d, 51..<57)
        t.boundName = ascii(d, 57..<82)
        t.highestCell = Double(u16(d, 82)) * 0.001
        t.lowestCell = Double(u16(d, 84)) * 0.001
        t.voltageDiff = Double(u16(d, 86)) * 0.001
        t.mcuVersion = ascii(d, 90..<98)
        t.wiredBindingStatus = d.count > 98 ? Int(d[98]) : 0
        t.wiredCommStatus = d.count > 99 ? Int(d[99]) : 0
        t.wiredBatteryType = d.count > 100 ? Int(d[100]) : 0
        t.deviceMac = mac(d, 105..<111)
        return t
    }

    /// 表2（设备信息，134 字节）
    static func parseTable2(_ d: [UInt8]) -> SuniuTable2 {
        var t = SuniuTable2()
        t.serialNumber = ascii(d, 0..<16)
        t.hardwareVersion = ascii(d, 16..<24)
        t.softwareVersion = ascii(d, 24..<32)
        t.deviceCode = ascii(d, 32..<40)
        switch d.count > 46 ? Int(d[46]) : 0 {
        case 1: t.batteryType = "三元锂"
        case 2: t.batteryType = "磷酸铁锂"
        case 3: t.batteryType = "铅酸"
        default: t.batteryType = "--"
        }
        t.batterySeriesCount = d.count > 47 ? Int(d[47]) : 0
        t.batteryCapacityAh = Double(u32(d, 48)) * 0.001
        t.manufacturerA = d.count > 52 ? Int(d[52]) : 0
        t.manufacturerB = d.count > 53 ? Int(d[53]) : 0
        t.modelA = d.count > 54 ? Int(d[54]) : 0
        t.modelB = d.count > 55 ? Int(d[55]) : 0
        t.loopPosition = d.count > 56 ? Int(d[56]) : 0
        t.cycleCount = u16(d, 57)
        t.parallelCount = d.count > 59 ? Int(d[59]) : 0
        t.consumptionPer100km = Double(u16(d, 60)) * 0.01
        t.batterySN1 = ascii(d, 62..<86)
        t.batterySN2 = ascii(d, 86..<110)
        t.batterySN3 = ascii(d, 110..<134)
        return t
    }
}
