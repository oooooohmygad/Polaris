import Foundation

// MARK: - 本富充电器协议（ESP32，实测帧结构）
//
// 广播名前缀 BF_Charger_。GATT：
//   服务 FF01/FFF0（device）：FF11 实时数据(通知+读) / FF13 电压校准(写+通知)
//                            FF14 高级设置(写+读回) / FF18 锁定命令 / FF19 按键禁用
//   服务 FF02（dataSend）：  FF22 充电配置写 / FF23 主板ID写 / FF29 电源开关
//   服务 FF03（firmware）：  FF30/31/32/33 OTA（本版未接）
//   服务 FF04/FFD0：        FF40 全量配置导入 / FF41 原始备份读（本版未接）
//
// CRC：crc16_8005——初值 0xFFFF、多项式 0x8005、MSB 先行、结果掩 0xFFFF，
//      追加大端（高字节在前）。与 BleCrcLayer/crc.js 逐位一致。
// 数值：电压/电流/容量均 ×100 定点（/100 显示）；故障位小端，其余多字节字段大端。

enum BenfuCharger {

    // MARK: CRC

    /// CRC16/8005（crc.js crc16_8005 原样移植）
    static func crc16(_ bytes: [UInt8], seed: UInt16 = 0xFFFF) -> UInt16 {
        var crc = seed
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 {
                crc = (crc & 0x8000) != 0 ? (crc << 1) ^ 0x8005 : (crc << 1)
            }
        }
        return crc & 0xFFFF
    }

    /// 载荷 + CRC16 大端追加
    static func appendCRC(_ payload: [UInt8]) -> Data {
        var out = payload
        let crc = crc16(payload)
        out.append(UInt8(crc >> 8))
        out.append(UInt8(crc & 0xFF))
        return Data(out)
    }

    /// 校验并剥离尾部 CRC（高/低字节序都试，兼容固件差异）
    static func verifyCRC(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 3 else { return false }
        let body = Array(bytes[0..<(bytes.count - 2)])
        let calc = crc16(body)
        let be = UInt16(bytes[bytes.count - 2]) << 8 | UInt16(bytes[bytes.count - 1])
        let le = UInt16(bytes[bytes.count - 1]) << 8 | UInt16(bytes[bytes.count - 2])
        return calc == be || calc == le
    }

    // MARK: 帧构造

    /// FF22 充电配置写：V u16 / I u16 / aux u8 / 均衡V u16 / 均衡I u16 / stage u8 / batType u8 + CRC
    /// 数值均为 ×100 定点 raw。
    static func writeConfigFrame(voltageRaw: UInt16, currentRaw: UInt16,
                                 auxMode: UInt8, eqVoltageRaw: UInt16, eqCurrentRaw: UInt16,
                                 stage: UInt8 = 0, batType: UInt8 = 0) -> Data {
        var p: [UInt8] = [
            UInt8(voltageRaw >> 8), UInt8(voltageRaw & 0xFF),
            UInt8(currentRaw >> 8), UInt8(currentRaw & 0xFF),
            auxMode & 0xFF,
            UInt8(eqVoltageRaw >> 8), UInt8(eqVoltageRaw & 0xFF),
            UInt8(eqCurrentRaw >> 8), UInt8(eqCurrentRaw & 0xFF),
            stage & 0xFF, batType & 0xFF,
        ]
        return appendCRC(p)
    }

    /// FF14 高级设置写（data_process_manager.encodeAdvancedSettings 原样）：
    /// 风扇(100-%) / 定时开关 / 时间戳 / 起充 / 停充 / 恒功率 / 恒功率值 / 限流 (+ v1.2 满电电压) + CRC
    static func advancedFrame(fanPercent: Int, timerEnabled: Bool,
                              timestamp: UInt32, startDelay: UInt32, stopDelay: UInt32,
                              constantPower: Bool, constantPowerW: UInt16,
                              limitCurrentRaw: UInt16, maxVoltageRaw: UInt16?, isV12: Bool) -> Data {
        var p: [UInt8] = [
            UInt8(max(0, min(100, 100 - fanPercent))),
            timerEnabled ? 1 : 0,
            UInt8((timestamp >> 24) & 0xFF), UInt8((timestamp >> 16) & 0xFF),
            UInt8((timestamp >> 8) & 0xFF), UInt8(timestamp & 0xFF),
            UInt8((startDelay >> 24) & 0xFF), UInt8((startDelay >> 16) & 0xFF),
            UInt8((startDelay >> 8) & 0xFF), UInt8(startDelay & 0xFF),
            UInt8((stopDelay >> 24) & 0xFF), UInt8((stopDelay >> 16) & 0xFF),
            UInt8((stopDelay >> 8) & 0xFF), UInt8(stopDelay & 0xFF),
            constantPower ? 1 : 0,
            UInt8(constantPowerW >> 8), UInt8(constantPowerW & 0xFF),
            UInt8(limitCurrentRaw >> 8), UInt8(limitCurrentRaw & 0xFF),
        ]
        if isV12, let maxVoltageRaw {
            p.append(UInt8(maxVoltageRaw >> 8))
            p.append(UInt8(maxVoltageRaw & 0xFF))
        }
        return appendCRC(p)
    }

    /// FF29 电源开关 / FF18 锁定：单字节操作码 + CRC。
    /// 开机/解锁 = 0xA8(168)，关机/锁定 = 0xA1(161)。
    static func opcodeFrame(on: Bool) -> Data {
        appendCRC([on ? 0xA8 : 0xA1])
    }

    /// FF19 按键禁用写：0=禁用 / 1=允许（encodeDeviceKeyState：enabled→1）
    static func keyFrame(disabled: Bool) -> Data {
        appendCRC([disabled ? 0x00 : 0x01])
    }

    /// FF13 电压校准：0=升 / 1=降 + CRC
    static func calibFrame(direction: CalibrationDirection) -> Data {
        appendCRC([direction == .increase ? 0x00 : 0x01])
    }

    /// FF23 主板 ID 写：hex 字节 + CRC（奇数位补 0 前缀）
    static func mainboardFrame(hexID: String) -> Data? {
        var clean = hexID.replacingOccurrences(of: " ", with: "").uppercased()
        guard !clean.isEmpty, !clean.contains(where: { !$0.isHexDigit }) else { return nil }
        if clean.count % 2 != 0 { clean = "0" + clean }
        var bytes: [UInt8] = []
        var i = clean.startIndex
        while i < clean.endIndex {
            let next = clean.index(i, offsetBy: 2)
            guard let b = UInt8(clean[i..<next], radix: 16) else { return nil }
            bytes.append(b)
            i = next
        }
        return appendCRC(bytes)
    }

    enum CalibrationDirection { case increase, decrease }

    // MARK: FF11 实时数据（≥20 字节；≥21 带电量/总线电压/锁定，固件 1.1+）

    struct Realtime: Equatable {
        var batType: UInt8          // 0铅酸 1锂电 17常开 240开环 241老化
        var batVoltage: Double      // V
        var batCurrent: Double      // A
        var statusCode: UInt8       // 0未接电池 1充电中 2充电完成
        var chargeSegments: UInt8   // 总段数 1-8
        var chargeStage: UInt8      // 当前段
        var faultStatus: UInt16     // 小端位标志
        var realtimeCurrent: Double // A（输出电流）
        var realtimeVoltage: Double // V（输出电压）
        var chassisTemp: Int16      // 机身温度 ℃
        var heatsinkTemp: Int16     // 散热器温度 ℃
        var chargeCapacity: Double  // 已充容量
        var batLevel: UInt8?        // 电量档
        var busVoltage: Double?     // 母线电压 V
        var isLocked: Bool?         // 锁定状态
        var rawLength: Int = 0

        static func parse(_ data: Data) -> Realtime? {
            let b = [UInt8](data)
            guard b.count >= 20 else { return nil }
            func be(_ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
            var rt = Realtime(
                batType: b[0],
                batVoltage: Double(be(1)) / 100,
                batCurrent: Double(be(3)) / 100,
                statusCode: b[5],
                chargeSegments: b[6],
                chargeStage: b[7],
                faultStatus: UInt16(b[8]) | UInt16(b[9]) << 8,   // 故障位小端（parseCurrentParams getUint16(8, true)）
                realtimeCurrent: Double(be(10)) / 100,
                realtimeVoltage: Double(be(12)) / 100,
                chassisTemp: Int16(bitPattern: UInt16(be(14))),
                heatsinkTemp: Int16(bitPattern: UInt16(be(16))),
                chargeCapacity: Double(be(18)) / 100
            )
            rt.rawLength = b.count
            if b.count >= 21 {
                rt.batLevel = b[20]
            }
            if b.count >= 23 {
                rt.busVoltage = Double(be(21)) / 100
            }
            if b.count >= 24 {
                rt.isLocked = b[23] == 1
            }
            return rt
        }

        var statusText: String {
            switch statusCode {
            case 0: return "未接电池"
            case 1: return "充电中"
            case 2: return "充电完成"
            default: return "未知(\(statusCode))"
            }
        }

        var batTypeText: String {
            switch batType {
            case 0: return "铅酸模式"
            case 1: return "锂电模式"
            case 17: return "常开模式"
            case 240: return "开环模式"
            case 241: return "老化模式"
            default: return "未知(\(batType))"
            }
        }

        /// 故障位名称（ble_constants.C 故障表：1 用户关机 / 8..14 输入输出与温度过流）
        var faults: [String] {
            var result: [String] = []
            let table: [(UInt16, String)] = [
                (1 << 0, "用户关机"), (1 << 8, "输入欠压"), (1 << 9, "输入过压"),
                (1 << 10, "过温保护"), (1 << 11, "超时保护"), (1 << 12, "输出欠压"),
                (1 << 13, "软件过流"), (1 << 14, "硬件过流"),
            ]
            for (bit, name) in table where faultStatus & bit != 0 { result.append(name) }
            return result.isEmpty ? ["正常"] : result
        }

        var isFaulted: Bool { !faults.isEmpty && faults != ["正常"] }
        var isCharging: Bool { statusCode == 1 }
    }

    // MARK: FF12 充电配置（官方 parseConfigParams 双帧长：21 字节标准 / 19 字节 v1.0）

    struct Config: Equatable {
        var auxMode: UInt8          // bit0 常开 bit1 均衡
        var targetVoltage: Double   // V
        var targetCurrent: Double   // A
        var voltageCalib: Int       // 校验值 0-9999
        var equalizationVoltage: Double
        var equalizationCurrent: Double
        var maxVoltage: Double      // 硬件上限
        var maxCurrent: Double
        var maxPower: Int           // W

        static func parse(_ data: Data) -> Config? {
            let b = [UInt8](data)
            // 官方接受两种帧长（data_process_manager.parseConfigParams 实锤）：
            //   ≥21 字节：CRC 覆盖前 19 字节，maxPower = u32@15
            //   19/20 字节 v1.0 旧帧：CRC 只覆盖前 17 字节，maxPower = u16@15
            // >21 只取前 21。旧实现写死 count==21，19 字节帧被拒 → 配置永远读不出。
            guard b.count >= 19 else { return nil }
            let frame = Array(b.prefix(min(b.count, 21)))
            let bodyLen = frame.count >= 21 ? 19 : 17
            let calc = crc16(Array(frame[0..<bodyLen]))
            let crcBE = UInt16(frame[bodyLen]) << 8 | UInt16(frame[bodyLen + 1])
            let crcLE = UInt16(frame[bodyLen + 1]) << 8 | UInt16(frame[bodyLen])
            guard calc == crcBE || calc == crcLE else { return nil }
            func be(_ i: Int) -> Int { Int(frame[i]) << 8 | Int(frame[i + 1]) }
            let maxPower: Int
            if frame.count >= 21 {
                maxPower = Int(frame[15]) << 24 | Int(frame[16]) << 16 | Int(frame[17]) << 8 | Int(frame[18])
            } else {
                maxPower = be(15)
            }
            return Config(
                auxMode: frame[0],
                targetVoltage: Double(be(1)) / 100,
                targetCurrent: Double(be(3)) / 100,
                voltageCalib: be(5),
                equalizationVoltage: Double(be(7)) / 100,
                equalizationCurrent: Double(be(9)) / 100,
                maxVoltage: Double(be(11)) / 100,
                maxCurrent: Double(be(13)) / 100,
                maxPower: maxPower
            )
        }

        var forceActive: Bool { auxMode & 0x01 != 0 }
        var equalize: Bool { auxMode & 0x02 != 0 }
    }

    // MARK: FF14 高级设置（21 字节 v1.0 / 23 字节 v1.2，CRC 大端，低字节序兜底）

    struct Advanced: Equatable {
        var fanPercent: Int         // 0-100
        var timerEnabled: Bool
        var timestamp: UInt32
        var startDelay: UInt32      // unix 秒
        var stopDelay: UInt32
        var constantPower: Bool
        var constantPowerW: Int
        var limitCurrent: Double    // A
        var maxVoltage: Double?     // v1.2 满电电压
        var isV12: Bool { maxVoltage != nil }

        static func parse(_ data: Data) -> Advanced? {
            let b = [UInt8](data)
            guard b.count == 21 || b.count == 23, verifyCRC(b) else { return nil }
            func be(_ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
            func be32(_ i: Int) -> UInt32 {
                UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
            }
            return Advanced(
                fanPercent: max(0, min(100, 100 - Int(b[0]))),
                timerEnabled: b[1] == 1,
                timestamp: be32(2),
                startDelay: be32(6),
                stopDelay: be32(10),
                constantPower: b[14] == 1,
                constantPowerW: be(15),
                limitCurrent: Double(be(17)) / 100,
                maxVoltage: b.count == 23 ? Double(be(19)) / 100 : nil
            )
        }
    }

    // MARK: FF13 校准应答（5 字节：系数 u16 / 状态 / CRC）

    struct CalibResponse: Equatable {
        enum Status: UInt8 { case success = 0, upperLimit = 1, lowerLimit = 2 }
        var coefficient: Int        // 合法区间 768-1280
        var status: Status

        static func parse(_ data: Data) -> CalibResponse? {
            let b = [UInt8](data)
            guard b.count >= 5 else { return nil }
            let prefix = Array(b[0..<3])
            let calc = crc16(prefix)
            let be = UInt16(b[3]) << 8 | UInt16(b[4])
            let le = UInt16(b[4]) << 8 | UInt16(b[3])
            guard calc == be || calc == le else { return nil }
            let statusRaw = b[2]
            guard let status = Status(rawValue: statusRaw) else { return nil }
            return CalibResponse(coefficient: Int(b[0]) << 8 | Int(b[1]), status: status)
        }

        var statusText: String {
            switch status {
            case .success: return "校准成功"
            case .upperLimit: return "已达上限"
            case .lowerLimit: return "已达下限"
            }
        }
    }

    // MARK: FF19 / FF29 单字节应答（[值] + CRC）

    static func parseOpcodeResponse(_ data: Data, validOn: UInt8 = 0xA8, validOff: UInt8 = 0xA1) -> Bool? {
        let b = [UInt8](data)
        guard b.count == 3, verifyCRC(b) else { return nil }
        let value = b[0] & 0xFF
        if value == validOn { return true }
        if value == validOff { return false }
        return nil
    }

    static func parseKeyState(_ data: Data) -> Bool? {
        let b = [UInt8](data)
        guard b.count == 3, verifyCRC(b) else { return nil }
        return (b[0] & 0xFF) == 0    // 0=禁用
    }

    // MARK: FF25 主板 ID 应答（hex 字节 + CRC）

    static func parseMainboardID(_ data: Data) -> String? {
        let b = [UInt8](data)
        guard b.count >= 3 else { return nil }
        let body = Array(b[0..<(b.count - 2)])
        return body.map { String(format: "%02X", $0) }.joined()
    }

    // MARK: 广播数据解析（厂商段：AA 55 魔数 + 协议版本 + 固件 + 主板ID + 锁定态 + CRC）
    // iOS 的 manufacturerData 前 2 字节是厂商 ID，载荷从 offset 2 开始。

    struct Advertisement: Equatable {
        var protocolVersion: String  // "x.y"
        var mainboardHex: String     // 8 字节 hex
        var lockState: String        // "locked" / "unlocked" / "unknown"
        var fwBytesHex: String       // 固件编译时间串（BCD 或 ASCII）
        var crcMatched: Bool
    }

    static func parseAdvertisement(_ data: Data) -> Advertisement? {
        let b = [UInt8](data)
        // 载荷定位：厂商 ID 后的 AA 55（或原始数据直接以 AA 55 开头）
        var off = -1
        for candidate in [2, 0] where b.count >= candidate + 20 {
            if b[candidate] == 0xAA && b[candidate + 1] == 0x55 { off = candidate; break }
        }
        guard off >= 0 else { return nil }
        let payload = Array(b[off...])
        let body = Array(payload[0..<(payload.count - 2)])
        let calc = crc16(body)
        let crcBE = UInt16(payload[payload.count - 2]) << 8 | UInt16(payload[payload.count - 1])
        let crcMatched = calc == crcBE
        // 布局：[0-1] AA55 / [2] 主 / [3] 次 / [4..4+fw) 固件 / [4+fw..+8) 主板ID / [锁] / [屏] / [产品 u16] / CRC
        // 固件段长度按总长推：payload = 18 + fwLen → fwLen = count-18（12=ASCII / 6=BCD 常见）
        guard payload.count >= 20 else { return nil }
        let fwLen = payload.count - 18
        guard fwLen == 12 || fwLen == 6 else { return nil }
        let fwStart = 4, idStart = fwStart + fwLen
        guard payload.count >= idStart + 11 else { return nil }
        let mainboardHex = payload[idStart..<(idStart + 8)].map { String(format: "%02X", $0) }.joined()
        let lockByte = payload[idStart + 8]
        let lockState = lockByte == 168 ? "unlocked" : lockByte == 161 ? "locked" : "unknown"
        let fwHex = payload[fwStart..<(fwStart + fwLen)].map { String(format: "%02X", $0) }.joined()
        return Advertisement(
            protocolVersion: "\(payload[2]).\(payload[3])",
            mainboardHex: mainboardHex,
            lockState: lockState,
            fwBytesHex: fwHex,
            crcMatched: crcMatched
        )
    }
}
