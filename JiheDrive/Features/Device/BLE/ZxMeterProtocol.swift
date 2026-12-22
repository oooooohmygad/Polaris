import Foundation

// MARK: - zx 计量模块协议（XDWL 电量显示模块）
// 帧头 6A A6，校验 = 0xFFFF - 累加和，响应尾部 A6。
// 请求: 6A A6 01 01 10 [A0] [CMD] [DATA] [CRC2]
// 数据轮询: 6A A6 01 01 10 A0 01 28（每秒一次）
// MAC 查询: 6A A6 01 01 10 A0 03 06
// 主控版本(XBMSCAN>=10): 6A A6 01 01 10 A0 10 55
// 绑定查询: 6A A6 AA 66 15 00 09 00 00 00 00 00 00 01 00
// 数据帧字段按固定偏移解析。

enum ZxMeterCommand {
    static let realtime: UInt8 = 0x01
    static let mac: UInt8 = 0x03
    static let mcVersion: UInt8 = 0x10
    /// 保护板 BMS 数据帧（查询数据 0x55 与主控版本同型，命令号 0x0A + 电池组序号）
    static let bms: UInt8 = 0x0A
}

/// 保护板 BMS 深层数据（cmd 0x0A 响应）
struct ZxBmsData {
    var totalCapacity: Double = 0
    var chargeMosOn = false
    var dischargeMosOn = false
    var soc = 0
    var remainCapacity: Double = 0
    var totalVoltage: Double = 0
    var current: Double = 0
    var power: Int = 0
    var maxCellVoltage: Double = 0
    var minCellVoltage: Double = 0
    var avgCellVoltage: Double = 0
    var diffCellVoltage: Double = 0
    var cycles = 0
    var mosTemp = 0
    var balTemp = 0
    var cellTemps: [Int] = []
    /// 已采到的单体电压（V），序号 = 下标 + 1
    var cellVoltages: [Double] = []
}

struct ZxMeterSnapshot {
    var firmwareVersion: String = ""
    var softwareVersion: String = ""
    var carModel: String = ""
    var carCode: String = ""
    var soc: Int = 0
    var cellCount: Int = 0
    var totalCapacity: Int = 0
    var totalVoltage: Double = 0
    var chargeCurrent: Double = 0
    var dischargeCurrent: Double = 0
    var temperature: Int = 0
    var commOnline: Bool = false
    var avgCellVoltage: Double = 0
    var protectionBoard: String = ""
    var isCharging: Bool = false
    var remainCapacity: Double = 0
    var deviceMac: String = ""
    var mcHardware: String = ""
    var mcSoftware: String = ""
    var bmsMac: String = ""
    var bmsName: String = ""
    var updatedAt: Date = Date()

    /// 与 BMS 叠加卡共用的电量口径
    var meterSOC: Double? { soc > 0 ? Double(soc) : nil }
    var meterVoltage: Double? { totalVoltage > 0 ? totalVoltage : nil }
    var meterCurrent: Double? {
        if isCharging && chargeCurrent > 0 { return chargeCurrent }
        if dischargeCurrent > 0 { return -dischargeCurrent }
        return 0
    }
    var meterPower: Double? {
        guard let v = meterVoltage, let c = meterCurrent else { return nil }
        return v * c
    }
    var meterTemperature: Double? { temperature != 0 ? Double(temperature) : nil }
}

enum ZxMeterProtocol {
    /// 车型码 → 名称
    static let carModels: [String: String] = [
        "01": "九号-ENMQF铅酸", "02": "九号-机械师1代", "03": "九号-老E100-300P",
        "04": "九号-E125 MK2/M5125/E150 MK2", "05": "九号-e150mk2-19kw", "06": "九号-E300P MK2",
        "07": "九号-机械师2代", "08": "九号-M5 200", "09": "九号-NZ 90",
        "11": "极核-AE4/AE5铅酸", "12": "极核-AE2 pro/AE3 pro/AE6 pro",
        "13": "极核-老款AE8", "14": "极核-新款AE7/AE8",
        "16": "极核-新款AE7/AE8", "17": "极核-老款AE8",
        "18": "极核-26款AE6max", "19": "极核-26款AE6 Ultra",
        "22": "小牛-NX/NXt/Fx/FXT", "23": "小牛-老UNM", "26": "小牛-NGT双电",
        "28": "小牛-NX大师双电", "29": "小牛-NX赛道3电",
        "41": "爱玛A7", "42": "台铃", "44": "新大洲本田DM", "51": "首驱-铅酸改锂电",
    ]

    /// 保护板类型（protection_board_list）
    static let protectionBoards: [UInt8: String] = [
        0x01: "蚂蚁保护板", 0x05: "蚂蚁保护板", 0x03: "极空保护板", 0x04: "嘉百达保护板",
        0x0D: "比亚迪电池", 0x06: "亿纬电池", 0x14: "国轩黄金锂电", 0x15: "天能-TN",
        0x34: "超威锂电", 0x24: "闪充智行-嘉百达", 0x16: "明唐保护板", 0x17: "弗铭BMS",
        0x18: "劲元BMS", 0x26: "闪充智行-明唐", 0x36: "新能安6058-M", 0x07: "达锂保护板",
        0x08: "佰铭诚保护板", 0x09: "百维保护板", 0x0A: "星恒电池", 0x0B: "锂神锂保安-华集源",
        0x0C: "小哈电池", 0x12: "彦阳BPU硬件板", 0x02: "彦阳BCU协议板", 0x19: "铁塔-天邦达",
        0x1A: "超力源", 0x1B: "厚能BMS", 0x1C: "新能安BMS", 0x1E: "锂动精灵",
        0x1F: "优旦", 0x20: "新途", 0x21: "澄芯", 0x22: "克林", 0x23: "乐充",
        0x25: "美顺", 0x27: "宁泰",
    ]

    /// 校验：0xFFFF - 累加和，返回低 16 位两字节
    static func crc(_ bytes: [UInt8]) -> [UInt8] {
        let sum = bytes.reduce(0) { $0 + Int($1) }
        let value = UInt16(0xFFFF) &- UInt16(sum & 0xFFFF)
        return [UInt8(value >> 8), UInt8(value & 0xFF)]
    }

    private static func frame(_ body: [UInt8]) -> Data {
        Data(body + crc(body))
    }

    static func realtimeFrame() -> Data {
        frame([0x6A, 0xA6, 0x01, 0x01, 0x10, 0xA0, ZxMeterCommand.realtime, 0x28])
    }

    static func macQueryFrame() -> Data {
        frame([0x6A, 0xA6, 0x01, 0x01, 0x10, 0xA0, ZxMeterCommand.mac, 0x06])
    }

    static func mcVersionFrame() -> Data {
        frame([0x6A, 0xA6, 0x01, 0x01, 0x10, 0xA0, ZxMeterCommand.mcVersion, 0x55])
    }

    /// BMS 数据查询帧：命令号 0x0A + 电池组序号（XBMS 单组固定 0）
    static func bmsQueryFrame(batteryIndex: Int = 0) -> Data {
        frame([0x6A, 0xA6, 0x01, 0x01, 0x10, 0xA0, ZxMeterCommand.bms + UInt8(batteryIndex), 0x55])
    }

    static func bindQueryFrame() -> Data {
        // 解绑用的固定查询帧
        frame([0x6A, 0xA6, 0xAA, 0x66, 0x15, 0x00, 0x0A,
               0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x26, 0x04, 0x32, 0x01])
    }

    // MARK: - 解析

    enum Event {
        case snapshot(ZxMeterSnapshot)
        case bindInfo(mac: String, name: String, bound: Bool)
        case other(cmd: UInt8)
    }

    /// 从字节流中提取完整帧（帧头 6A A6 + 校验通过），返回剩余未消费数据
    static func extractFrames(from buffer: inout [UInt8]) -> [[UInt8]] {
        var frames: [[UInt8]] = []
        while true {
            guard let head = buffer.firstIndex(of: 0x6A),
                  head + 1 < buffer.count, buffer[head + 1] == 0xA6 else {
                if let last = buffer.lastIndex(of: 0x6A), last > 0 { buffer.removeFirst(last) }
                else if !buffer.contains(0x6A) { buffer.removeAll() }
                else if buffer.first != 0x6A { buffer.removeFirst(max(0, buffer.firstIndex(of: 0x6A) ?? 0)) }
                break
            }
            if head > 0 { buffer.removeFirst(head) }
            // 最短帧 8 字节（头6 + crc2）；数据帧最长 ~100 字节
            guard buffer.count >= 8 else { break }
            var parsed: [UInt8]? = nil
            for length in stride(from: 8, through: min(buffer.count, 120), by: 1) {
                let candidate = Array(buffer[0..<length])
                let expect = crc(Array(candidate[0..<(length - 2)]))
                let exact = candidate[length - 2] == expect[0] && candidate[length - 1] == expect[1]
                // 部分固件 BMS 帧校验和的高字节差 1（r - ((r>>8)-1) 容错）
                let r = UInt16(expect[0]) << 8 | UInt16(expect[1])
                let variant = r &- ((r >> 8) &- 1)
                let loose = candidate[length - 2] == UInt8(variant >> 8) && candidate[length - 1] == UInt8(variant & 0xFF)
                if exact || loose {
                    parsed = candidate
                    break
                }
            }
            guard let frame = parsed else {
                buffer.removeFirst(min(2, buffer.count))
                continue
            }
            frames.append(frame)
            buffer.removeFirst(frame.count)
        }
        return frames
    }

    /// 解析一帧
    static func parse(frame bytes: [UInt8]) -> Event? {
        guard bytes.count >= 8, bytes[0] == 0x6A, bytes[1] == 0xA6 else { return nil }
        // 绑定查询响应：6A A6 AA 66 15 ...
        if bytes.count >= 75, bytes[2] == 0xAA, bytes[3] == 0x66, bytes[4] == 0x15 {
            let boundByte = bytes[66]
            let bound = boundByte != 0 && boundByte != 0xFF
            var mac = ""
            var name = ""
            if bound, bytes.count >= 98 {
                mac = bytes[67..<73].map { String(format: "%02X", $0) }.joined(separator: ":")
                for byte in bytes[73..<98] where byte != 0x00 {
                    name += String(UnicodeScalar(byte))
                }
            }
            return .bindInfo(mac: mac, name: name, bound: bound)
        }
        guard bytes.count >= 7, bytes[5] == 0xA0 else { return .other(cmd: bytes.count > 6 ? bytes[6] : 0) }
        let cmd = bytes[6]
        switch cmd {
        case ZxMeterCommand.realtime:
            guard bytes.count >= 48 else { return nil }
            return .snapshot(parseRealtime(bytes))
        case ZxMeterCommand.bms:
            guard bytes.count >= 60 else { return nil }
            return .other(cmd: cmd) // BMS 帧字段依赖 snapshot 上下文，在 store 内解析
        case ZxMeterCommand.mac:
            guard bytes.count >= 14 else { return nil }
            return .other(cmd: cmd) // MAC 由 snapshot 路径处理；单独 MAC 帧在 store 内处理
        default:
            return .other(cmd: cmd)
        }
    }

    /// 数据帧（命令 01）
    static func parseRealtime(_ t: [UInt8]) -> ZxMeterSnapshot {
        var snap = ZxMeterSnapshot()
        func ascii(_ range: Range<Int>) -> String {
            range.compactMap { $0 < t.count ? String(UnicodeScalar(t[$0])) : nil }.joined()
        }
        snap.firmwareVersion = ascii(8..<18).replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespaces)
        snap.softwareVersion = ascii(18..<28).replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespaces)
        let code = t.count > 28 ? String(format: "%02X", t[28]) : ""
        snap.carCode = code
        snap.carModel = carModels[code] ?? ("未知车型(\(code))")
        snap.soc = t.count > 29 ? Int(t[29]) : 0
        snap.cellCount = t.count > 30 ? Int(t[30]) : 0
        snap.totalCapacity = t.count > 31 ? Int(t[31]) : 0
        if t.count > 33 {
            snap.totalVoltage = Double(UInt16(t[32]) << 8 | UInt16(t[33])) * 0.01
        }
        if t.count > 35 {
            snap.chargeCurrent = Double(UInt16(t[34]) << 8 | UInt16(t[35])) * 0.1
        }
        if t.count > 37 {
            snap.dischargeCurrent = Double(UInt16(t[36]) << 8 | UInt16(t[37])) * 0.1
        }
        if t.count > 38 {
            var temp = Int(t[38])
            if temp > 127 { temp -= 256 }
            snap.temperature = temp
        }
        snap.commOnline = t.count > 39 ? t[39] != 0 : false
        if t.count > 41 {
            snap.avgCellVoltage = Double(UInt16(t[40]) << 8 | UInt16(t[41])) * 0.001
        }
        if t.count > 42 {
            snap.protectionBoard = protectionBoards[t[42]] ?? "未绑定保护板"
        }
        snap.isCharging = t.count > 43 ? t[43] == 1 : false
        if t.count > 47 {
            let raw = UInt16(t[46]) << 8 | UInt16(t[47])
            if raw != 0xFFFF, raw != 0, snap.totalCapacity > 0 {
                let value = Double(raw) * 0.01
                if value <= Double(snap.totalCapacity) {
                    snap.remainCapacity = value
                } else {
                    snap.remainCapacity = Double(snap.totalCapacity) * Double(snap.soc) * 0.01
                }
            } else {
                snap.remainCapacity = Double(snap.totalCapacity) * Double(snap.soc) * 0.01
            }
        }
        snap.updatedAt = Date()
        return snap
    }

    /// MAC 帧：[8..<14] 六字节
    static func parseMac(_ t: [UInt8]) -> String? {
        guard t.count >= 14 else { return nil }
        let slice = t[8..<14]
        guard !slice.contains(0x00) else { return nil }
        return slice.map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    /// BMS 数据帧（命令 0x0A）；
    /// 剩余容量字段（[98..<100]）仅 XBMS485 新固件存在（XB4826 版本 >=910 才启用）。
    static func parseBMS(_ t: [UInt8], firmware: String, software: String, boardBound: Bool) -> ZxBmsData? {
        guard t.count >= 60 else { return nil }
        func u16(_ i: Int) -> Int { Int(t[i]) << 8 | Int(t[i + 1]) }
        func u32(_ i: Int) -> Int { (u16(i) << 16) | u16(i + 2) }
        func i32(_ i: Int) -> Int { let v = u32(i); return v > 2147483647 ? v - 4294967296 : v }
        // 温度：i16，超界归 0
        func temp(_ i: Int) -> Int {
            var v = u16(i)
            if v > 32767 { v -= 65536 }
            return (v < -40 || v > 100) ? 0 : v
        }
        var d = ZxBmsData()
        d.totalCapacity = Double(u32(8)) * 0.001
        d.chargeMosOn = t[12] == 1
        d.dischargeMosOn = t[13] == 1
        d.soc = Int(t[14])
        let hwNum = firmware.hasPrefix("XBMS485") ? (Int(firmware.dropFirst(7)) ?? 0) : 0
        let swNum = software.hasPrefix("XB4826") ? (Int(software.dropFirst(6)) ?? 0) : 0
        let hasRemainField = firmware.hasPrefix("XBMS485") && ((swNum >= 910 && hwNum < 20) || (hwNum >= 20 && boardBound))
        if hasRemainField, t.count >= 100 {
            let raw = u16(98)
            let value = Double(raw) * 0.01
            if raw != 0xFFFF, raw != 0, d.totalCapacity > 0, value <= d.totalCapacity {
                d.remainCapacity = value
            }
        }
        if d.remainCapacity == 0 {
            d.remainCapacity = d.totalCapacity * Double(d.soc) * 0.01
        }
        d.totalVoltage = Double(u16(15)) * 0.01
        d.current = Double(i32(17)) * 0.001
        d.power = i32(21)
        d.maxCellVoltage = Double(u16(25)) * 0.001
        d.minCellVoltage = Double(u16(28)) * 0.001
        d.avgCellVoltage = Double(u16(31)) * 0.001
        d.diffCellVoltage = Double(u16(33)) * 0.001
        d.cycles = u16(35)
        d.balTemp = temp(37)
        d.mosTemp = temp(39)
        d.cellTemps = (0..<4).map { temp(41 + $0 * 2) }
        if t.count >= 100 {
            d.cellVoltages = (0..<24).compactMap { i -> Double? in
                let raw = u16(50 + i * 2)
                return raw > 0 ? Double(raw) * 0.001 : nil
            }
        }
        return d
    }

    /// 主控版本帧（命令 10）：[8..<18] 硬件 [18..<28] 软件
    static func parseMCVersion(_ t: [UInt8]) -> (hw: String, sw: String)? {
        guard t.count >= 28 else { return nil }
        func ascii(_ range: Range<Int>) -> String {
            range.map { String(UnicodeScalar(t[$0])) }.joined()
                .replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespaces)
        }
        return (ascii(8..<18), ascii(18..<28))
    }
}
