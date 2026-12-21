import Foundation
import CoreBluetooth

// MARK: - BMS 帧

struct BMSFrame {
    let funcCode: UInt8
    let address: UInt16
    let data: [UInt8]
    let raw: [UInt8]
}

enum BMSProtocol {
    /// CRC16-Modbus：init 0xFFFF，poly 0xA001，结果高字节在前
    static func crc16(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte)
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

    /// 读帧 LEN=读取长度（0 表示读取全部）；写帧 LEN=数据长度
    static func frame(funcCode: UInt8, address: UInt16, data: [UInt8] = [], readLength: UInt8 = 0) -> Data {
        var body: [UInt8] = [
            0xA1,
            funcCode,
            UInt8(address & 0xFF),
            UInt8(address >> 8),
            data.isEmpty ? readLength : UInt8(min(data.count, 255))
        ]
        body.append(contentsOf: data)
        let crc = crc16(body)
        // 蚂蚁 BMS 帧虽然用标准 CRC16-Modbus 算法，但字节序是低字节在前
        // 实测帧 7EA1010000F55862AA55：标准 CRC=0x6258 → 写出 58 62
        let raw: [UInt8] = [0x7E] + body + [UInt8(crc & 0xFF), UInt8(crc >> 8), 0xAA, 0x55]
        return Data(raw)
    }

    static func ackMessage(_ data: [UInt8]) -> String {
        guard data.count >= 2 else { return "应答帧过短" }
        let code = Int(data[0]) | (Int(data[1]) << 8)
        switch code {
        case 0: return "无操作"
        case 1: return "设置成功"
        case 2: return "控制执行失败"
        case 3: return "权限校验失败"
        case 4: return "地址超过限制"
        case 5: return "电池类型错误"
        case 6: return "电流信息错误"
        case 7: return "固件不匹配"
        default: return "未知结果码 \(code)"
        }
    }

    static func flagNames(_ mask: UInt64, table: [String]) -> [String] {
        var result: [String] = []
        for index in 0..<min(table.count, 64) {
            if (mask & (UInt64(1) << UInt64(index))) != 0 { result.append(table[index]) }
        }
        return result
    }

    static let warningFlags: [String] = [
        "单体过压告警", "总压过压告警", "单体欠压告警", "总压欠压告警", "单体压差告警",
        "充电高温告警", "放电高温告警", "充电低温告警", "放电低温告警", "MOS 高温告警",
        "充电过流告警", "放电过流告警", "SOC 一级告警", "SOC 二级告警", "单体校验异常",
        "总压校验异常", "预充失败", "电池充满", "充电中", "放电中",
        "CAN 充电连接", "485 充电连接", "充电连接 CUR", "充电 MOS 开", "放电 MOS 开",
        "均衡开", "待机中", "均衡极限", "均衡压差", "均衡自动",
        "均衡过温", "电压保护", "温度保护", "系统错误", "GPS 通信丢失",
        "均衡检测", "电加热开启", "强制输出中", "蓝牙关闭", "继电器预充中",
        "MOS 预充中", "充电继电器开", "放电继电器开", "时钟异常", "强制开启充电",
        "调试模式", "可用时间到达", "可用即将到达", "防打火中", "即将低压关机",
        "蚂蚁充电连接", "均衡等待", "测试模式", "内部通信不稳定"
    ]

    /// 告警域 17 起多为「运行状态」位（MOS 开/待机/均衡是健康板常态，真机帧常置 23/24/26）：
    /// 不进告警列表，否则待机的健康板每帧都报假警。位集对照 maibms BitDict.stateBits
    /// （两版固件界面层逐位校对的结论）；保护域无状态位，不用过滤。
    static let warningStateBits: Set<Int> = [
        17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30,
        35, 36, 37, 39, 40, 41, 42, 45, 48, 50, 51, 52,
    ]

    /// 面板告警列表用：过滤状态位后的真实告警名
    static func displayWarningNames(_ mask: UInt64) -> [String] {
        var result: [String] = []
        for index in 0..<min(warningFlags.count, 64) where !warningStateBits.contains(index) {
            if (mask & (UInt64(1) << UInt64(index))) != 0 { result.append(warningFlags[index]) }
        }
        return result
    }

    static let protectFlags: [String] = [
        "设置电芯类型", "单体过压保护", "单体二级过压", "总压过压保护", "单体欠压保护",
        "单体二级欠压", "总压欠压保护", "单体压差保护", "充电高温保护", "放电高温保护",
        "MOS 高温保护", "充电低温保护", "放电低温保护", "充电过流保护", "放电过流保护",
        "二级过流保护", "短路保护", "放电开关 1", "放电开关 2", "放电开关 3",
        "放电开关 4", "充电开关 1", "充电开关 2", "充电开关 3", "充电开关 4",
        "均衡线掉串", "电流异常", "放电 MOS 异常", "充电 MOS 异常", "内部通信异常",
        "预充失败", "BMS 初始化", "自检 1", "自检 2",
        "充电通信检测", "GPS 丢失保护", "防打火工作", "自检 3", "请升级固件", "继电器预充关",
        "继电器粘连", "放电保险异常", "充电保险异常", "模组失联", "可用时间到达",
        "预放 MOS 异常", "预充 MOS 异常", "负载锁定开启", "采集接收模式", "采集保留",
        "采集 Boot 模式"
    ]

    /// 电池状态字（0x11 DATA[1]）。对齐 maibms docs/05：真机 state=3 与告警位 26
    /// （待机状态）互证锁定。旧映射 1=充电中/3=放电中整体错一位——静置的板子
    /// 会被显示成「充电中」（2026-12-03 用户帧实测 state=01，按旧表正是这个误报）。
    static func batteryStateText(_ value: UInt8) -> String {
        switch value {
        case 0: return "无状态"
        case 1: return "静止"
        case 2: return "充电中"
        case 3: return "待机中"
        case 4: return "放电中"
        case 5: return "异常"
        default: return "未知(\(value))"
        }
    }

    static func batteryTypeText(_ value: UInt16) -> String {
        switch value {
        // 蚂蚁新固件编码 = 0xFB00|类型（batteryType() 逐值实锤：64241=0xFB01 三元）
        case 64241: return "三元锂"
        case 64242: return "磷酸铁锂"
        case 64243: return "钛酸锂"
        case 64246: return "钠电"
        case 64247: return "磷酸锰铁锂"
        // 旧固件小值编码（彦阳等协议赋 1/2/3）
        case 1: return "三元锂"
        case 2: return "磷酸铁锂"
        case 3: return "钛酸锂"
        case 4: return "钠电"
        case 5: return "其他"
        case 6: return "磷酸锰铁锂"
        default: return "未知(\(value))"
        }
    }
}

/// 通知分片 → 完整帧。找到头后校验帧尾与 CRC，失败则逐字节后移继续扫描。
/// 2026-12-03 实机日志实锤：蚂蚁响应帧**不带 AA55 尾**（0x12 应答实测 10 字节
/// `7EA1 12 C202 02 A1 00 0881`，CRC=0x0881 精确命中，覆盖含 LEN 字节，
/// 与 CheckCrc16(u,1,5+o[5]) 公式一致；查表 CRC = byteswap(标准 CRC16-Modbus)，
/// 200/200 随机样本验证）。旧解码器强制要求 AA55 → 一条帧都切不出来 → watchdog 误判
/// 「无实时帧」→ 白白轮换通道 + 地址探测误报无应答。现改为双格式：先试带尾，再试无尾。
final class BMSFrameDecoder {
    private var buffer: [UInt8] = []
    private let capacity = 4096
    /// 解码拒绝计数（诊断用）：带尾失败 / 无尾失败
    private(set) var tailRejects = 0
    private(set) var crcRejects = 0

    /// 日志摘要：拒绝计数非 0 时才附加，如「解码拒绝:尾不匹配12/CRC错3」
    func rejectSummary() -> String {
        guard tailRejects > 0 || crcRejects > 0 else { return "" }
        return "，解码拒绝:尾不匹配\(tailRejects)/CRC错\(crcRejects)"
    }

    func resetStats() {
        tailRejects = 0
        crcRejects = 0
    }

    func reset() {
        buffer.removeAll(keepingCapacity: true)
        resetStats()
    }

    func feed(_ chunk: Data) -> [BMSFrame] {
        buffer.append(contentsOf: chunk)
        if buffer.count > capacity { buffer.removeFirst(buffer.count - capacity) }

        var frames: [BMSFrame] = []
        var index = 0
        while index + 6 <= buffer.count {
            guard buffer[index] == 0x7E, buffer[index + 1] == 0xA1 else {
                index += 1
                continue
            }
            let length = Int(buffer[index + 5])

            // 格式一（带尾）：[7EA1][func][addr2][LEN][data LEN][crc2][AA55]
            // 格式二（无尾，蚂蚁响应实测）：[7EA1][func][addr2][LEN][data LEN][crc2]
            // 两种格式的 CRC 位置与覆盖完全相同（覆盖含 LEN 字节），带尾帧在无尾分支同样命中。
            let tailTotal = 10 + length
            let bareTotal = 8 + length
            let tailAvail = index + tailTotal <= buffer.count
            let bareAvail = index + bareTotal <= buffer.count
            if !tailAvail {
                if !bareAvail {
                    // 两种格式长度都不够 → 数据没到齐，保住帧头等下一包（不能滑丢）
                    break
                }
                // 无尾已够而带尾不够：先按无尾试 CRC，命中则直接出帧
                let expected = Int(buffer[index + 6 + length]) | (Int(buffer[index + 7 + length]) << 8)
                let crcRange = Array(buffer[index + 1...index + 5 + length])
                if Int(BMSProtocol.crc16(crcRange)) == expected {
                    frames.append(makeFrame(index: index, length: length, rawCount: bareTotal))
                    index += bareTotal
                    continue
                }
                crcRejects += 1
                break
            }

            if buffer[index + 8 + length] == 0xAA, buffer[index + 9 + length] == 0x55 {
                let expected = Int(buffer[index + 6 + length]) | (Int(buffer[index + 7 + length]) << 8)
                let crcRange = Array(buffer[index + 1...index + 5 + length])
                if Int(BMSProtocol.crc16(crcRange)) == expected {
                    frames.append(makeFrame(index: index, length: length, rawCount: tailTotal))
                    index += tailTotal
                    continue
                }
                crcRejects += 1
            } else {
                tailRejects += 1
            }

            // 无尾尝试（不要求 AA55）
            let expected = Int(buffer[index + 6 + length]) | (Int(buffer[index + 7 + length]) << 8)
            let crcRange = Array(buffer[index + 1...index + 5 + length])
            if Int(BMSProtocol.crc16(crcRange)) == expected {
                frames.append(makeFrame(index: index, length: length, rawCount: bareTotal))
                index += bareTotal
                continue
            }
            crcRejects += 1
            index += 1
        }
        if index > 0 { buffer.removeFirst(index) }
        return frames
    }

    private func makeFrame(index: Int, length: Int, rawCount: Int) -> BMSFrame {
        BMSFrame(
            funcCode: buffer[index + 2],
            address: UInt16(buffer[index + 3]) | (UInt16(buffer[index + 4]) << 8),
            data: Array(buffer[index + 6..<(index + 6 + length)]),
            raw: Array(buffer[index..<(index + rawCount)])
        )
    }
}

// MARK: - 0x11 实时数据

enum BMSBrand: String, CaseIterable, Identifiable {
    case ant
    case yanyang
    case jikong
    case jbd
    case daly
    case huangjin

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ant: return "蚂蚁"
        case .yanyang: return "彦阳"
        case .jikong: return "极空"
        case .jbd: return "嘉佰达"
        case .daly: return "达锂"
        case .huangjin: return "黄金锂电"
        }
    }

    var hint: String {
        switch self {
        case .ant: return "ANT"
        case .yanyang: return "YY"
        case .jikong: return "JK"
        case .jbd: return "JBD"
        case .daly: return "DL"
        case .huangjin: return "HJ"
        }
    }

    /// 写特征优先短 UUID
    var writeID: String {
        switch self {
        case .ant: return "FFE1"
        case .yanyang: return "FFE2"
        case .jikong: return "FFE1"
        case .jbd: return "FF02"
        case .daly: return "FFF2"
        case .huangjin: return "FF02"
        }
    }

    /// 通知特征优先短 UUID（嘉佰达串口透传模块回落 FFE1）
    var notifyID: String {
        switch self {
        case .ant: return "FFE1"
        case .yanyang: return "FFE1"
        case .jikong: return "FFE1"
        case .jbd: return "FF01"
        case .daly: return "FFF1"
        case .huangjin: return "FF01"
        }
    }

    /// 嘉佰达短前缀（SP/DB 后须跟数字，避免误伤普通名字）
    private static let jbdPattern: [String] = ["XIAOXIANG", "DP04S", "GJ-"]

    static func detect(name: String) -> BMSBrand? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let upper = trimmed.uppercased()
        if PolarisHuangjinDiscovery.matchesName(name) { return .huangjin }
        // 彦阳名称别名：yy / yanyang / 彦阳 / yy-bms / yybms
        if upper.hasPrefix("YY")
            || upper.contains("YANYANG")
            || upper.contains("YY-BMS")
            || upper.contains("YYBMS")
            || trimmed.contains("彦阳") {
            return .yanyang
        }
        if upper.hasPrefix("ANT") || upper.contains("ANT-BMS") || trimmed.contains("蚂蚁") {
            return .ant
        }
        if upper.hasPrefix("DL-") || upper.hasPrefix("DL_") || upper.contains("DALY")
            || trimmed.contains("达锂") || trimmed.contains("百衡") {
            return .daly
        }
        if looksLikeJikong(name: trimmed) {
            return .jikong
        }
        // 嘉佰达：JBD / 小象 / 常见型号前缀
        if upper.hasPrefix("JBD") || trimmed.contains("嘉佰达") || trimmed.contains("嘉百达") {
            return .jbd
        }
        if jbdPattern.contains(where: { upper.hasPrefix($0) }) {
            return .jbd
        }
        // AP2xS / SPxS / DBxS（后跟数字串），AP2[0-9]S 是嘉佰达 AP 系列命名
        if let range = upper.range(of: #"^(AP2\dS|SP\d+|DB\d+)"#, options: .regularExpression) {
            if range.lowerBound == upper.startIndex { return .jbd }
        }
        return nil
    }

    /// 广播名 / 厂商 ID / 服务 UUID 一起认极空。
    /// 不能再用「JK 开头就算」：会把 JBL、JKL 之类扫进来；空名字的 JK 模块又会漏掉。
    static func looksLikeJikong(name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let upper = trimmed.uppercased()
        if trimmed.contains("极空") || upper.contains("JIKONG") || upper.contains("JKBMS") {
            return true
        }
        if upper.hasPrefix("JK-") || upper.hasPrefix("JK_") { return true }
        guard upper.hasPrefix("JK"), upper.count >= 3 else { return false }
        let third = upper[upper.index(upper.startIndex, offsetBy: 2)]
        return third.isNumber || third == "B"
    }

    static func looksLikeJikong(manufacturerData: Data?) -> Bool {
        guard let data = manufacturerData, data.count >= 2 else { return false }
        let bytes = [UInt8](data)
        let company = UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
        return company == 0x4B4A || company == 0x0B65
    }

    static func detect(name: String, manufacturerData: Data?, serviceUUIDs: [CBUUID]?) -> BMSBrand? {
        if detect(name: name) == .huangjin { return .huangjin }
        if serviceUUIDs?.contains(where: { PolarisHuangjinDiscovery.matchesService($0.uuidString) }) == true { return .huangjin }
        if looksLikeJikong(manufacturerData: manufacturerData) { return .jikong }
        if let named = detect(name: name) { return named }
        let hasFFE0 = serviceUUIDs?.contains(where: {
            $0.uuidString.uppercased().hasSuffix("FFE0") || $0.uuidString == "FFE0"
        }) == true
        if hasFFE0, looksLikeJikong(name: name) { return .jikong }
        return nil
    }
}

struct BMSRealtime {
    var brand: BMSBrand = .ant
    var auth: UInt8 = 0
    var state: UInt8 = 0
    var cellCount: Int = 0
    var temperatureCount: Int = 0
    var protectFlags: UInt64 = 0
    var warningFlags: UInt64 = 0
    var pushFlags: UInt64 = 0
    var cellVoltages: [Double] = []
    var cellBalance: [Int] = []
    var temperatures: [Int] = []
    var mosTemperature: Int = 0
    var hasMosTemperature: Bool = false
    var balanceTemperature: Int = 0
    var totalVoltage: Double = 0
    var current: Double = 0
    var soc: Int = 0
    var soh: Int = 0
    var dischargeMOS: UInt8 = 0
    var chargeMOS: UInt8 = 0
    var balanceState: UInt8 = 0
    var bmsType: UInt8 = 0
    var physicalCapacity: Double = 0
    var remainingCapacity: Double = 0
    var cycleCapacity: Double = 0
    var power: Int = 0
    var runningTime: UInt32 = 0
    var highestCell: Double = 0
    var highestCellIndex: UInt16 = 0
    var lowestCell: Double = 0
    var lowestCellIndex: UInt16 = 0
    var voltageDiff: Double = 0
    var averageCell: Double = 0
    var chargeRemainingMinutes: UInt16 = 0
    var dischargeRemainingMinutes: UInt16 = 0
    var highSpeedCurrent: Double = 0
    var chargerVoltage: Double = 0
    var chargerCurrent: Double = 0
    var chargerState: UInt16 = 0
    var batteryType: UInt16 = 0
    /// 彦阳等协议直接给出的类型名 / 告警名 / 循环次数
    var batteryTypeLabel = ""
    var protectNames: [String] = []
    var cycleCount: Int = 0
    var rawHex = ""
    /// 非保护板数据源（zx / 蓝宝计量）直接给状态文案，绕开 brand/state 判据
    var flowOverride = ""

    var flowLabel: String {
        if !flowOverride.isEmpty { return flowOverride }
        switch brand {
        case .yanyang, .daly:
            switch state {
            case 1: return "充电中"
            case 2: return "放电中"
            default: return balanceState > 0 ? "均衡中" : "静置"
            }
        case .ant:
            return BMSProtocol.batteryStateText(state)
        case .jikong, .jbd:
            return balanceState > 0 ? "均衡中" : "静置"
        case .huangjin:
            return "方向待确认"
        }
    }

    var typeLabel: String {
        if !batteryTypeLabel.isEmpty { return batteryTypeLabel }
        return BMSProtocol.batteryTypeText(batteryType)
    }
}

private struct ByteReader {
    let bytes: [UInt8]
    var offset = 0
    var failed = false

    /// 剩余未读字节数：0x11 扩展段固件可选（14B/24B 两种都有实机），越界前先看它
    var remaining: Int { bytes.count - offset }

    mutating func u8() -> UInt8 {
        guard offset < bytes.count else { failed = true; return 0 }
        let value = bytes[offset]
        offset += 1
        return value
    }

    mutating func u16() -> UInt16 {
        let low = u8(), high = u8()
        return UInt16(low) | (UInt16(high) << 8)
    }

    mutating func i16() -> Int16 {
        let low = u8(), high = u8()
        return Int16(bitPattern: UInt16(low) | (UInt16(high) << 8))
    }

    mutating func u32() -> UInt32 {
        let b0 = u8(), b1 = u8(), b2 = u8(), b3 = u8()
        return UInt32(b0) | (UInt32(b1) << 8) | (UInt32(b2) << 16) | (UInt32(b3) << 24)
    }

    mutating func i32() -> Int32 {
        Int32(bitPattern: u32())
    }

    mutating func u64() -> UInt64 {
        let b0 = u8(), b1 = u8(), b2 = u8(), b3 = u8()
        let b4 = u8(), b5 = u8(), b6 = u8(), b7 = u8()
        return UInt64(b0) | (UInt64(b1) << 8) | (UInt64(b2) << 16) | (UInt64(b3) << 24)
            | (UInt64(b4) << 32) | (UInt64(b5) << 40) | (UInt64(b6) << 48) | (UInt64(b7) << 56)
    }

    /// 可选字段读取：剩余不足时不动游标、不置 failed，字段保持默认 0
    mutating func skipU32IfAvailable() {
        if remaining >= 4 { offset += 4 }
    }

    mutating func u16IfAvailable() -> UInt16 {
        remaining >= 2 ? u16() : 0
    }

    mutating func i16IfAvailable() -> Int16 {
        remaining >= 2 ? i16() : 0
    }
}

extension BMSProtocol {
    /// 解析 0x11 的 DATA 段，字段顺序按协议游标依次读取
    static func parseRealtime(_ data: [UInt8]) -> BMSRealtime? {
        guard data.count >= 28 else { return nil }
        var reader = ByteReader(bytes: data)
        var value = BMSRealtime()

        value.auth = reader.u8()
        value.state = reader.u8()
        value.temperatureCount = Int(reader.u8())
        value.cellCount = Int(reader.u8())
        value.protectFlags = reader.u64()
        value.warningFlags = reader.u64()
        value.pushFlags = reader.u64()

        guard value.cellCount <= 64, value.temperatureCount <= 32 else { return nil }

        for _ in 0..<value.cellCount {
            let low = reader.u8()
            let high = reader.u8()
            value.cellBalance.append(Int(high >> 5) & 0x07)
            let raw = UInt16(low) | ((UInt16(high) & 0x1F) << 8)
            value.cellVoltages.append(Double(raw) / 1000.0)
        }
        for _ in 0..<value.temperatureCount {
            value.temperatures.append(Int(reader.i16()))
        }

        value.mosTemperature = Int(reader.i16())
        value.hasMosTemperature = true
        value.balanceTemperature = Int(reader.i16())
        value.totalVoltage = Double(reader.u16()) / 100.0
        value.current = Double(reader.i16()) / 10.0
        value.soc = Int(reader.u16())
        value.soh = Int(reader.u16())
        value.dischargeMOS = reader.u8()
        value.chargeMOS = reader.u8()
        value.balanceState = reader.u8()
        value.bmsType = reader.u8()
        value.physicalCapacity = Double(reader.u32()) / 1_000_000.0
        value.remainingCapacity = Double(reader.u32()) / 1_000_000.0
        value.cycleCapacity = Double(reader.u32()) / 1_000.0
        value.power = Int(reader.i32())
        value.runningTime = reader.u32()
        _ = reader.u32() // 均衡标志位（主动均衡详情暂不展开）
        value.highestCell = Double(reader.u16()) / 1000.0
        value.highestCellIndex = reader.u16()
        value.lowestCell = Double(reader.u16()) / 1000.0
        value.lowestCellIndex = reader.u16()
        value.voltageDiff = Double(reader.u16()) / 1000.0
        value.averageCell = Double(reader.u16()) / 1000.0
        _ = reader.i16() // DSV
        _ = reader.u16() // DV
        _ = reader.u16() // CV
        _ = reader.u16() // COM
        value.batteryType = reader.u16()
        _ = reader.u32() // 累计放电容量
        _ = reader.u32() // 累计充电容量
        // ↓ t0+70 起为可选扩展区（对齐 maibms RealtimeDecoder）：实机固件扩展段有
        // 14B / 24B 两种，2026-12-03 蚂蚁 20 串板实测 LEN=0xA8=168（14B 段）。旧代码
        // 按 24B 全量无条件读，「有效期」处游标越界 → failed → 整帧 return nil →
        // 「通知一直在收、数据永远上不了屏」的根因。现按剩余长度逐字段取，缺的按 0；
        // 核心段（到累计充电容量）不足仍整体拒绝。
        reader.skipU32IfAvailable() // 累计放电时间
        reader.skipU32IfAvailable() // 累计充电时间
        reader.skipU32IfAvailable() // 本次充电时长
        reader.skipU32IfAvailable() // 上次充电间隔
        value.chargeRemainingMinutes = reader.u16IfAvailable()
        value.dischargeRemainingMinutes = reader.u16IfAvailable()
        value.highSpeedCurrent = Double(reader.i16IfAvailable()) / 10.0
        _ = reader.u16IfAvailable() // 有效期
        _ = reader.u16IfAvailable() // 采集故障
        value.chargerVoltage = Double(reader.u16IfAvailable()) / 10.0
        value.chargerCurrent = Double(reader.u16IfAvailable()) / 10.0
        value.chargerState = reader.u16IfAvailable()

        guard !reader.failed else { return nil }
        value.rawHex = data.map { String(format: "%02X", $0) }.joined()
        return value
    }
}
