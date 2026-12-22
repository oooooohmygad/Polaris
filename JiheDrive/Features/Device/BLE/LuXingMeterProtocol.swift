import Foundation

/// 陆行计量模块（EM2APP / EM02 广播）：标准 Modbus RTU FC03 直读，
/// 全程免认证、免服务器。帧结构、轮询块布局与解码全部按 carwithin
/// BMSLuXing.swift 移植（原作 maibms LuXingProtocol，MIT），勿自行改布局。
/// 注意：电流保留原厂符号——正=充电，负=放电（与蚂蚁/电岭的约定相反）。
enum LuXingMeterProtocol {
    /// EM02 寄存器块（不是 CJ01/ECU02 的表）：地址 / 寄存器数 / 应答数据字节数
    static let blocks: [(address: Int, registers: Int, bytes: Int)] = [
        (4000, 89, 178), // 设备信息（不解码，仅校验通信）
        (4092, 54, 108), // 实时数据
        (4200, 45, 90),  // 中继板信息
        (4152, 48, 96),  // 循环次数
    ]

    // MARK: - 帧构造

    /// FC03 读寄存器请求：01 03 地址(2) 数量(2) + CRC16（低字节在前）
    static func readFrame(address: Int, registers: Int) -> Data {
        let bytes: [UInt8] = [0x01, 0x03,
                              UInt8(address >> 8), UInt8(address & 0xFF),
                              0x00, UInt8(registers)]
        return Data(withCRC(bytes))
    }

    static func withCRC(_ bytes: [UInt8]) -> [UInt8] {
        let crc = modbusCRC(bytes)
        return bytes + [UInt8(truncatingIfNeeded: crc), UInt8(crc >> 8)]
    }

    /// 标准 Modbus CRC16（多项式 0xA001，初值 0xFFFF）
    static func modbusCRC(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                crc = (crc & 1) == 0 ? crc >> 1 : (crc >> 1) ^ 0xA001
            }
        }
        return crc
    }

    static func isValidFrame(_ frame: [UInt8]) -> Bool {
        guard frame.count >= 5 else { return false }
        return withCRC(Array(frame.dropLast(2))) == frame
    }

    /// 从字节流里切出所有完整应答帧（01 03 … / 01 83 异常帧），返回剩余未配对字节
    static func extractFrames(from buffer: inout [UInt8]) -> [(data: [UInt8], exception: Bool)] {
        var frames: [(data: [UInt8], exception: Bool)] = []
        var searchStart = 0
        while searchStart + 2 <= buffer.count {
            guard buffer[searchStart] == 0x01,
                  buffer[searchStart + 1] == 0x03 || buffer[searchStart + 1] == 0x83 else {
                searchStart += 1
                continue
            }
            let exception = buffer[searchStart + 1] == 0x83
            let byteCount = exception ? 1 : Int(buffer[searchStart + 2])
            let known = exception || blocks.contains { $0.bytes == byteCount }
            guard known else {
                searchStart += 1
                continue
            }
            let total = exception ? 5 : byteCount + 5
            guard searchStart + total <= buffer.count else { break } // 帧未收全，等下一包
            let frame = Array(buffer[searchStart..<(searchStart + total)])
            if isValidFrame(frame) {
                // 数据段 = 去掉 01 03 [count] 头与 2 字节 CRC；异常帧取异常码
                let payload = exception ? Array(frame[2..<3]) : Array(frame[3..<(total - 2)])
                frames.append((payload, exception))
                searchStart += total
            } else {
                searchStart += 1 // CRC 不过：可能是噪声里的假帧头，逐字节推进
            }
        }
        buffer.removeFirst(min(searchStart, buffer.count))
        return frames
    }

    // MARK: - 解码

    struct Realtime {
        var voltage: Double?
        var current: Double?
        var power: Double?
        var soc: Double?
        /// 额定容量 Ah（le16(102)/10）
        var capacity: Double?
        /// 剩余容量 = SOC × 额定容量（计算值，设备不直读）
        var remaining: Double?
        var cellVoltages: [Double] = []
        var mosTemperature: Double?
        var temperatures: [Double] = []
        var highestCell: Double?
        var lowestCell: Double?
        var voltageDiff: Double?
        var hasData: Bool { voltage != nil || current != nil || soc != nil || !cellVoltages.isEmpty }
    }

    struct RelayInfo: Equatable {
        var bound = false
        var connected = false
        var vendor = ""
        var name = ""
        var mac = ""
    }

    /// 108 字节实时块解码（d = 数据段）。布局守卫与取值范围与参考实现一致：
    /// 布局不兼容（串数>30 等）返回 nil 并让调用方报错，绝不用错位值顶数。
    static func decodeRealtime(_ d: [UInt8]) -> Realtime? {
        guard d.count >= 108 else { return nil }
        func u8(_ i: Int) -> Int { Int(d[i]) }
        func le16(_ i: Int) -> Int { u8(i) | u8(i + 1) << 8 }
        func le32(_ i: Int) -> UInt32 { UInt32(le16(i)) | UInt32(le16(i + 2)) << 16 }
        func li16(_ i: Int) -> Int { Int(Int16(bitPattern: UInt16(le16(i)))) }
        func li32(_ i: Int) -> Int { Int(Int32(bitPattern: le32(i))) }
        func temperature(_ offset: Int) -> Double? {
            let value = Int(Int8(bitPattern: d[offset])) - 40
            return value != -40 && (-50...150).contains(value) ? Double(value) : nil
        }
        // 布局守卫：串数/两个均衡标志/温度个数超出量程说明这不是 108 实时块
        guard u8(0) <= 30, u8(2) <= 1, u8(4) <= 1, u8(7) <= 8 else { return nil }

        var rt = Realtime()
        let rawVoltage = le32(22), rawCurrent = le32(26)
        if rawVoltage != 0xFFFF_FFFF {
            let voltage = Double(rawVoltage) / 1000
            if voltage > 0 && voltage <= 650 { rt.voltage = voltage }
        }
        if rawCurrent != 0x7FFF_FFFF {
            let current = Double(li32(26)) / 100
            if abs(current) <= 10_000 {
                rt.current = current // 原厂符号：正=充电，负=放电
            }
        }
        if li16(20) != 32_767 { rt.power = Double(li16(20)) }
        if u8(106) <= 100 { rt.soc = Double(u8(106)) }
        if le16(102) != 0xFFFF, le16(102) > 0 {
            rt.capacity = Double(le16(102)) / 10
            if let soc = rt.soc { rt.remaining = rt.capacity! * soc / 100 }
        }
        rt.cellVoltages = (0..<u8(0)).map { index -> Double? in
            let raw = le16(30 + index * 2)
            return (500...6000).contains(raw) ? Double(raw) / 1000 : nil
        }.compactMap { $0 }
        if u8(2) > 0 { rt.mosTemperature = temperature(3) }
        if u8(4) > 0, let t = temperature(5) { rt.temperatures.append(t) }
        rt.temperatures += (0..<u8(7)).compactMap { temperature(8 + $0) }
        let high = le16(92), low = le16(94)
        if (500...6000).contains(low), (low...6000).contains(high) {
            rt.highestCell = Double(high) / 1000
            rt.lowestCell = Double(low) / 1000
            rt.voltageDiff = Double(high - low) / 1000
        }
        return rt.hasData ? rt : nil
    }

    /// 90 字节中继板信息。注意：偏移 18 的中继电压绝不能当计量总压用（参考实现实锤）。
    static func decodeRelay(_ d: [UInt8]) -> RelayInfo? {
        guard d.count >= 90 else { return nil }
        var info = RelayInfo()
        info.bound = d[0] == 1
        info.connected = d[1] == 1
        info.vendor = vendorName(Int(d[50])) ?? "未知（\(d[50])）"
        let nameBytes = d[51..<min(d.count, 51 + 33)].prefix { $0 != 0 }
        info.name = String(bytes: nameBytes.filter { (32...126).contains($0) }, encoding: .ascii)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        let mac = Array(d[84..<90])
        if !mac.allSatisfy({ $0 == 0 }) && !mac.allSatisfy({ $0 == 255 }) {
            info.mac = mac.map { String(format: "%02X", $0) }.joined(separator: ":")
        }
        return info
    }

    /// 96 字节块：循环次数（0xFFFF = 无效）
    static func decodeCycles(_ d: [UInt8]) -> Int? {
        guard d.count >= 2 else { return nil }
        let cycles = Int(d[0]) | Int(d[1]) << 8
        return cycles == 0xFFFF ? nil : cycles
    }

    /// 中继板绑定保护板品牌表（carwithin luxingVendor 原表）
    static func vendorName(_ id: Int) -> String? {
        [1: "彦阳保护板", 2: "蚂蚁保护板", 3: "嘉佰达保护板", 4: "极空保护板",
         5: "超力源保护板", 6: "达理保护板", 7: "小哈个人", 8: "陆行电量计",
         9: "蓝宝电量计", 10: "蓝宝电量计（带天线）", 11: "黑蛇精灵", 12: "明唐",
         13: "小哈换电", 14: "电岭", 15: "锋锐", 16: "比亚迪", 17: "亿纬", 18: "超威",
         19: "天能", 20: "闪充", 21: "佰铭城", 22: "黄金锂电", 23: "华集源", 24: "弗铭",
         25: "星恒", 26: "新途", 28: "优旦", 29: "中船海为", 30: "克林", 31: "乐充",
         32: "澄芯", 33: "新能安", 34: "美顺"][id]
    }
}
