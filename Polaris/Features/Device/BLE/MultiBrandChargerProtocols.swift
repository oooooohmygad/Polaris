import CryptoKit
import Foundation

// MARK: - 多品牌充电器协议（蚂蚁完整读写 + 富格快充实机协议 + 6 套只读遥测协议）
//
// 1. 本富（benfu）         : FF01 / FF11 被动通知，20~64B，大端 V/100、I/100、温度、Ah/100
// 2. 力芯源（lxy）         : FFF0 / FFF1 / FFF2，5E5E020406 轮询，XOR 校验，20B 0x84 帧 V/10、I/10、双温度
// 3. 脉力诚 B（mlcB）      : FFE0 / FFE2 / FFE1，5E5E020406 轮询，XOR 校验，27B 0x84 帧 V/100、I/100
// 4. 极冲 / 英盟（yingmeng）: Telink 1910/2b10/2b11，Modbus RTU CRC16-LE，先查版本 0x001A 再读 26/35/36 寄存器
// 5. HW 智能（hwSmart）    : FFE1 / FFE2 / FFE3，LEN+CMD+SUM8，先 CMD 0x02(MD5大写密码) 再 CMD 0x06 读 49B Float32LE
// 6. CAN_ / v133          : FFF0 / FFF1 被动通知，名称以 CAN_ 开头，25B 0xFA + 6×Float32LE(V/I/P)
// 7. 富格快充（fullglow）   : 实机 HCI 抓包确认（FULLGLOW）：FFE0 / FFE1 72B 0xFE 被动遥测 + FFE2 20B EF47 写入（0xF4 设定电流）

enum ChargerBrand: String, CaseIterable, Identifiable, Codable {
    case ant
    case fullglow
    case benfu
    case lxy
    case mlcB
    case yingmeng
    case hwSmart
    case canBluetooth

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ant: return "蚂蚁充电机"
        case .fullglow: return "富格快充"
        case .benfu: return "本富"
        case .lxy: return "力芯源"
        case .mlcB: return "脉力诚 B"
        case .yingmeng: return "极冲 / 英盟"
        case .hwSmart: return "HW 智能"
        case .canBluetooth: return "CAN_ / v133"
        }
    }

    var shortTitle: String {
        switch self {
        case .ant: return "蚂蚁"
        case .fullglow: return "富格"
        case .benfu: return "本富"
        case .lxy: return "力芯源"
        case .mlcB: return "脉力诚B"
        case .yingmeng: return "极冲/英盟"
        case .hwSmart: return "HW智能"
        case .canBluetooth: return "CAN_v133"
        }
    }

    var protocolSummary: String {
        switch self {
        case .ant: return "7E C1 协议 3.0.2 · 完整读写与控制"
        case .fullglow: return "FFE0 72B 实时遥测 · 密码校验 + 压流与开关控制"
        case .benfu: return "FF01/FF11 被动实时通知 · 只读"
        case .lxy: return "FFF0 5E5E XOR 轮询 · 只读"
        case .mlcB: return "FFE0 5E5E 0x84 XOR 轮询 · 只读"
        case .yingmeng: return "Modbus RTU 版本探测 + 实时寄存器 · 只读"
        case .hwSmart: return "FFE1 长度/Sum8 + 密码 MD5 鉴权 · 只读"
        case .canBluetooth: return "FFF0 0xFA 25B Float32 被动通知 · 只读"
        }
    }

    /// 蚂蚁充电机与富格快充开放已验证写入，其余 6 款严格只读遥测
    var isReadOnly: Bool { self != .ant && self != .fullglow }

    /// 被动通知型充电器（无需发轮询帧；富格快充遥测被动上报，仅在连接握手与调参时写入）
    var isPassive: Bool { self == .benfu || self == .canBluetooth || self == .fullglow }

    /// 是否需要设备密码鉴权（HW 智能充电器）
    var requiresCredential: Bool { self == .hwSmart }

    /// 写入模式：主动轮询与富格快充均要求带应答写入（writeWithResponse）
    var prefersWriteWithResponse: Bool {
        switch self {
        case .fullglow, .lxy, .mlcB, .yingmeng, .hwSmart: return true
        case .ant, .benfu, .canBluetooth: return false
        }
    }

    /// 目标 GATT Service 短码或完整大写 UUID（nil 表示不限定服务）
    var serviceID: String? {
        switch self {
        case .ant: return nil
        case .fullglow: return "FFE0"
        case .benfu: return "FF01"
        case .lxy: return "FFF0"
        case .mlcB: return "FFE0"
        case .yingmeng: return "00010203-0405-0607-0809-0A0B0C0D1910"
        case .hwSmart: return "FFE1"
        case .canBluetooth: return "FFF0"
        }
    }

    /// 优先通知特征 UUID（短码或完整大写 UUID）
    var notifyID: String {
        switch self {
        case .ant: return "FFE1"
        case .fullglow: return "FFE1"
        case .benfu: return "FF11"
        case .lxy: return "FFF1"
        case .mlcB: return "FFE2"
        case .yingmeng: return "00010203-0405-0607-0809-0A0B0C0D2B10"
        case .hwSmart: return "FFE2"
        case .canBluetooth: return "FFF1"
        }
    }

    /// 优先写入特征 UUID（纯被动只读协议为 nil）
    var writeID: String? {
        switch self {
        case .ant: return "FFE1"
        case .fullglow: return "FFE2"
        case .benfu: return nil
        case .lxy: return "FFF2"
        case .mlcB: return "FFE1"
        case .yingmeng: return "00010203-0405-0607-0809-0A0B0C0D2B11"
        case .hwSmart: return "FFE3"
        case .canBluetooth: return nil
        }
    }

    /// 分包写每片最大字节数（HW 智能为 20B / 20ms）
    var writeChunkBytes: Int? {
        self == .hwSmart ? 20 : nil
    }

    /// 推荐轮询间隔（秒）
    var recommendedPollInterval: TimeInterval {
        self == .yingmeng ? 2.0 : 1.0
    }

    /// 按广播名 / 广播服务 UUID / 厂商数据识别充电器品牌（仅高置信特征才命中，避免与 BMS 误判）
    static func detect(
        name: String,
        serviceUUIDs: [String] = [],
        manufacturerData: Data? = nil
    ) -> ChargerBrand? {
        if let mfr = manufacturerData, mfr.count >= 2 {
            let bytes = [UInt8](mfr)
            let offset = (bytes[0] == 0xFF && bytes[1] == 0xFF) ? 2 : 0
            if bytes.count >= offset + 2,
               String(format: "%02X%02X", bytes[offset + 1], bytes[offset]) == "1390" {
                return .ant
            }
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let upper = trimmed.uppercased()
        let services = Set(serviceUUIDs.map { $0.uppercased() })

        // 富格快充（FULLGLOW 大炮充电器）
        if upper.hasPrefix("FULLGLOW") || trimmed.contains("富格") {
            return .fullglow
        }
        // CAN_ / v133：严格区分大小写的 CAN_ 前缀
        if trimmed.hasPrefix("CAN_") { return .canBluetooth }
        // 本富：BF_Charger_ 或 FF01 服务
        if upper.hasPrefix("BF_CHARGER") || upper.contains("BENFU") || trimmed.contains("本富") {
            return .benfu
        }
        // 极冲 / 英盟：Telink 透传 UUID 或名称
        if services.contains("00010203-0405-0607-0809-0A0B0C0D1910")
            || upper.contains("YINGMENG") || upper.contains("JICHONG")
            || trimmed.contains("英盟") || trimmed.contains("极冲") {
            return .yingmeng
        }
        // 力芯源
        if upper.hasPrefix("LXY") || upper.contains("LIXINYUAN") || trimmed.contains("力芯源") {
            return .lxy
        }
        // 脉力诚
        if upper.hasPrefix("MLC") || trimmed.contains("脉力诚") {
            return .mlcB
        }
        // HW 智能（FFE1 服务或明确前缀）
        if services.contains("FFE1") || upper.hasPrefix("HW_CHARGER") || upper.hasPrefix("HW-CHARGER") {
            return .hwSmart
        }
        if upper.contains("CHARGER") || trimmed.contains("充电") {
            if services.contains("FF01") { return .benfu }
            return .ant
        }
        return nil
    }
}

// MARK: - 富格快充（FULLGLOW）72B 实时遥测模型

struct FullglowChargerTelemetry: Equatable {
    var batteryConnected: Bool
    var demandVoltage: Double
    var demandCurrent: Double
    /// 设备上报的 6 位 BCD 密码（bytes[7..9]，例如 90 43 58 -> "904358"）
    var devicePassword: String
    var outputStateCode: Int
    var outputVoltage: Double
    var outputCurrent: Double
    var workTempC: Double
    var inputStateCode: Int
    var inputVoltage: Double
    var inputCurrent: Double
    var pfcBusVoltage: Double
    var inputTempC: Double
    var internalVoltage: Double
    var minVoltage: Double
    var maxVoltage: Double
    var minCurrent: Double
    var maxCurrent: Double
    var chargedAh: Double
    var uptimeMinutes: Int
    /// 控制开关状态（均经实机抓包验证）
    var autoShutdownOnFull: Bool       // byte[44]，cmd 0xE1（充满关机）
    var nightMode: Bool                // byte[29]，cmd 0xF2（夜间模式）
    var forceOutput: Bool              // byte[35]，cmd 0xF7（强制输出）
    var chargingAnimationEnabled: Bool // byte[41]，cmd 0xFB（充电动图开关）
    var rawHex: String

    var outputPowerW: Double { outputVoltage * outputCurrent }

    var outputStateText: String {
        switch outputStateCode {
        case 2: return "待机"
        case 3: return "启动"
        case 4: return "软启动"
        case 5: return "充电中"
        default: return "状态 \(outputStateCode)"
        }
    }

    var inputStateText: String {
        switch inputStateCode {
        case 5: return "正常"
        case 1: return "断开"
        default: return "状态 \(inputStateCode)"
        }
    }

    var inputSourceText: String {
        inputStateCode == 5 ? "交流" : "--"
    }

    static let hardVoltageRange: ClosedRange<Double> = 66.0...101.0
    static let hardCurrentRange: ClosedRange<Double> = 2.0...60.0

    var validVoltageRange: ClosedRange<Double> {
        let lo = (minVoltage >= Self.hardVoltageRange.lowerBound && minVoltage < maxVoltage)
            ? minVoltage : Self.hardVoltageRange.lowerBound
        let hi = (maxVoltage > lo && maxVoltage <= Self.hardVoltageRange.upperBound)
            ? maxVoltage : Self.hardVoltageRange.upperBound
        return lo...hi
    }

    var validCurrentRange: ClosedRange<Double> {
        let lo = (minCurrent >= Self.hardCurrentRange.lowerBound && minCurrent < maxCurrent)
            ? minCurrent : Self.hardCurrentRange.lowerBound
        let hi = (maxCurrent > lo && maxCurrent <= Self.hardCurrentRange.upperBound)
            ? maxCurrent : Self.hardCurrentRange.upperBound
        return lo...hi
    }
}

// MARK: - 通用只读遥测快照

struct ChargerTelemetryReading: Equatable {
    let brand: ChargerBrand
    var voltage: Double
    var current: Double
    var power: Double?
    var temperatures: [Double] = []
    var chargedAh: Double?
    var stateCode: Int?
    var detail: String = ""
    var rawHex: String = ""
    var fullglow: FullglowChargerTelemetry? = nil

    var effectivePower: Double {
        if let power, power.isFinite { return power }
        return voltage * current
    }
}

// MARK: - 解析事件

enum MultiBrandChargerEvent: Equatable {
    case telemetry(ChargerTelemetryReading)
    case versionDetected(Int)
    case authenticated
    case authRejected
    case deviceError(String)
    case diagnostic(String)
}

// MARK: - 6 套只读充电器协议状态机（纯 Foundation + CryptoKit，支持离线单测）

final class MultiBrandChargerSession {
    let brand: ChargerBrand

    /// 极冲 / 英盟：已探测出的协议版本（1~4），0 表示尚未探测
    private(set) var yingmengVersion: Int = 0
    private var yingmengExpectedReg: UInt16?

    /// HW 智能：鉴权状态与 49B 接收缓冲
    private(set) var hwAuthenticated: Bool = false
    private var hwCredential: String = ""
    private var hwPendingCommand: UInt8?
    private var hwBuffer: [UInt8] = []

    /// 流式粘包缓冲（用于力芯源 / 脉力诚 B / 极冲英盟）
    private var streamBuffer: [UInt8] = []
    private var lastFeedAt: TimeInterval = 0
    private static let partialTimeoutSec: TimeInterval = 2.5

    init(brand: ChargerBrand, credential: String = "") {
        self.brand = brand
        self.hwCredential = credential
    }

    func setCredential(_ credential: String) {
        hwCredential = credential
        hwAuthenticated = false
        hwPendingCommand = nil
        hwBuffer.removeAll()
    }

    func reset() {
        yingmengVersion = 0
        yingmengExpectedReg = nil
        hwAuthenticated = false
        hwPendingCommand = nil
        hwBuffer.removeAll()
        streamBuffer.removeAll()
        lastFeedAt = 0
    }

    // MARK: - 下一次安全只读轮询帧（被动品牌返回 nil）

    func nextPollRequest() -> (tag: String, data: Data)? {
        switch brand {
        case .ant, .fullglow, .benfu, .canBluetooth:
            return nil
        case .lxy:
            return ("lxy:realtime", Self.lxyQueryFrame)
        case .mlcB:
            return ("mlc-b:realtime", Self.mlcQueryFrame)
        case .yingmeng:
            if yingmengVersion == 0 {
                yingmengExpectedReg = 0x001A
                streamBuffer.removeAll()
                return ("yingmeng:version", Self.yingmengVersionFrame)
            }
            yingmengExpectedReg = 0x0000
            streamBuffer.removeAll()
            let regCount: UInt16 = yingmengVersion <= 2 ? 26 : (yingmengVersion == 3 ? 35 : 36)
            return ("yingmeng:realtime-v\(yingmengVersion)", Self.modbusReadHoldingFrame(start: 0x0000, count: regCount))
        case .hwSmart:
            if !hwAuthenticated {
                guard !hwCredential.isEmpty, hwCredential.count <= 128,
                      let authFrame = Self.hwSmartAuthFrame(credential: hwCredential) else {
                    return nil
                }
                hwPendingCommand = 0x02
                hwBuffer.removeAll()
                return ("hw-smart:auth", authFrame)
            }
            hwPendingCommand = 0x06
            hwBuffer.removeAll()
            return ("hw-smart:values", Self.hwSmartQueryFrame)
        }
    }

    // MARK: - 喂入收到的 BLE 字节流

    func feed(_ data: Data, now: TimeInterval = Date().timeIntervalSince1970) -> [MultiBrandChargerEvent] {
        guard !data.isEmpty else { return [] }
        let bytes = [UInt8](data)
        if lastFeedAt > 0, now - lastFeedAt > Self.partialTimeoutSec {
            streamBuffer.removeAll()
            hwBuffer.removeAll()
        }
        lastFeedAt = now

        switch brand {
        case .ant:
            return []
        case .fullglow:
            return feedFullglow(bytes)
        case .benfu:
            return decodeBenfu(bytes)
        case .canBluetooth:
            return decodeCanBluetooth(bytes)
        case .lxy:
            return feed5E5E(bytes, maxBuffer: 512, maxFrameLen: 80, isMLC: false)
        case .mlcB:
            return feed5E5E(bytes, maxBuffer: 64, maxFrameLen: 64, isMLC: true)
        case .yingmeng:
            return feedYingmeng(bytes)
        case .hwSmart:
            return feedHWSmart(bytes)
        }
    }

    // MARK: - 1. 本富（被动通知，20~64B，大端）

    private func decodeBenfu(_ bytes: [UInt8]) -> [MultiBrandChargerEvent] {
        guard bytes.count >= 20, bytes.count <= 64, bytes[5] <= 2 else {
            return [.diagnostic("本富帧长度或状态无效（\(bytes.count)B）")]
        }
        let current = Double(Self.u16BE(bytes, 10)) / 100.0
        let voltage = Double(Self.u16BE(bytes, 12)) / 100.0
        let mosTemp = Double(Self.i16BE(bytes, 14))
        let radiatorTemp = Double(Self.i16BE(bytes, 16))
        let chargedAh = Double(Self.u16BE(bytes, 18)) / 100.0
        guard (0...300).contains(voltage),
              (0...1000).contains(current),
              (-60...150).contains(mosTemp),
              (-60...150).contains(radiatorTemp) else {
            return [.diagnostic("本富遥测超出合理范围")]
        }
        let state = Int(bytes[5])
        return [.telemetry(ChargerTelemetryReading(
            brand: .benfu,
            voltage: voltage,
            current: current,
            power: nil,
            temperatures: [mosTemp, radiatorTemp],
            chargedAh: chargedAh,
            stateCode: state,
            detail: "本富状态 \(state) · MOS \(Int(mosTemp))℃ / 散热 \(Int(radiatorTemp))℃",
            rawHex: Self.hex(bytes)
        ))]
    }

    // MARK: - 2 & 3. 力芯源 / 脉力诚 B（5E 5E LEN CMD ... XOR）

    static let lxyQueryFrame = Data([0x5E, 0x5E, 0x02, 0x04, 0x06])
    static let mlcQueryFrame = Data([0x5E, 0x5E, 0x02, 0x04, 0x06])

    private func feed5E5E(_ bytes: [UInt8], maxBuffer: Int, maxFrameLen: Int, isMLC: Bool) -> [MultiBrandChargerEvent] {
        var events: [MultiBrandChargerEvent] = []
        for b in bytes {
            streamBuffer.append(b)
            if streamBuffer.count > maxBuffer {
                streamBuffer.removeAll()
                events.append(.diagnostic("接收缓冲溢出已重置"))
                continue
            }
            while !streamBuffer.isEmpty {
                if streamBuffer[0] != 0x5E {
                    streamBuffer.removeFirst()
                    continue
                }
                if streamBuffer.count >= 2, streamBuffer[1] != 0x5E {
                    streamBuffer.removeFirst()
                    continue
                }
                if streamBuffer.count < 3 { break }
                let totalLen = Int(streamBuffer[2]) + 3
                if totalLen < 5 || totalLen > maxFrameLen {
                    streamBuffer.removeFirst()
                    events.append(.diagnostic("5E5E 帧长无效（\(totalLen)）"))
                    continue
                }
                if streamBuffer.count < totalLen { break }
                let frame = Array(streamBuffer.prefix(totalLen))
                streamBuffer.removeFirst(totalLen)
                events.append(decode5E5EFrame(frame, isMLC: isMLC))
            }
        }
        return events
    }

    private func decode5E5EFrame(_ frame: [UInt8], isMLC: Bool) -> MultiBrandChargerEvent {
        let len = frame.count
        let xor = frame.prefix(len - 1).reduce(UInt8(0)) { $0 ^ $1 }
        guard xor == frame[len - 1] else {
            return .diagnostic("XOR 校验失败（\(len)B）")
        }
        if isMLC {
            if len == 6, frame[3] == 0x42 || frame[3] == 0x44 {
                return .deviceError(String(format: "脉力诚设备错误帧 0x%02X", frame[3]))
            }
            if len == 27, frame[2] == 24, frame[3] == 0x84 {
                let voltage = Double(Self.u16BE(frame, 4)) / 100.0
                let current = Double(Self.u16BE(frame, 6)) / 100.0
                guard voltage <= 250, current <= 3000 else {
                    return .diagnostic("脉力诚 B 遥测越界")
                }
                return .telemetry(ChargerTelemetryReading(
                    brand: .mlcB,
                    voltage: voltage,
                    current: current,
                    power: nil,
                    temperatures: [],
                    chargedAh: nil,
                    stateCode: nil,
                    detail: "脉力诚 B 0x84 实时帧",
                    rawHex: Self.hex(frame)
                ))
            }
            return .diagnostic(String(format: "脉力诚未识别帧 CMD=0x%02X (%dB)", frame[3], len))
        } else {
            if (frame[3] & 0x40) != 0 {
                return .deviceError(String(format: "力芯源设备错误帧 0x%02X", frame[3]))
            }
            if frame[3] == 0x84, len == 20 {
                let voltage = Double(Self.u16BE(frame, 7)) / 10.0
                let current = Double(Self.u16BE(frame, 9)) / 10.0
                let t1 = Double(frame[14])
                let t2 = Double(frame[15])
                return .telemetry(ChargerTelemetryReading(
                    brand: .lxy,
                    voltage: voltage,
                    current: current,
                    power: nil,
                    temperatures: [t1, t2],
                    chargedAh: nil,
                    stateCode: nil,
                    detail: "力芯源 0x84 · 温度 \(Int(t1))℃ / \(Int(t2))℃",
                    rawHex: Self.hex(frame)
                ))
            }
            return .diagnostic(String(format: "力芯源未识别帧 CMD=0x%02X (%dB)", frame[3], len))
        }
    }

    // MARK: - 4. 极冲 / 英盟（Modbus RTU，CRC16 小端）

    static let yingmengVersionFrame = modbusReadHoldingFrame(start: 0x001A, count: 3)

    static func modbusReadHoldingFrame(start: UInt16, count: UInt16, slave: UInt8 = 0x01) -> Data {
        var bytes: [UInt8] = [
            slave, 0x03,
            UInt8((start >> 8) & 0xFF), UInt8(start & 0xFF),
            UInt8((count >> 8) & 0xFF), UInt8(count & 0xFF)
        ]
        let crc = crc16Modbus(bytes)
        bytes.append(UInt8(crc & 0xFF))
        bytes.append(UInt8((crc >> 8) & 0xFF))
        return Data(bytes)
    }

    private func feedYingmeng(_ bytes: [UInt8]) -> [MultiBrandChargerEvent] {
        var events: [MultiBrandChargerEvent] = []
        for b in bytes {
            streamBuffer.append(b)
            if streamBuffer.count > 96 {
                streamBuffer.removeAll()
                events.append(.diagnostic("Modbus 缓冲溢出已重置"))
                continue
            }
            while !streamBuffer.isEmpty {
                if streamBuffer[0] != 0x01 {
                    streamBuffer.removeFirst()
                    continue
                }
                if streamBuffer.count < 2 { break }
                let fn = streamBuffer[1]
                if fn != 0x03 && fn != 0x83 {
                    streamBuffer.removeFirst()
                    continue
                }
                let frameLen: Int
                if fn == 0x83 {
                    frameLen = 5
                } else {
                    if streamBuffer.count < 3 { break }
                    frameLen = Int(streamBuffer[2]) + 5
                }
                if frameLen > 96 {
                    streamBuffer.removeFirst()
                    events.append(.diagnostic("Modbus 帧长无效（\(frameLen)）"))
                    continue
                }
                if streamBuffer.count < frameLen { break }
                let frame = Array(streamBuffer.prefix(frameLen))
                streamBuffer.removeFirst(frameLen)
                events.append(decodeYingmengFrame(frame))
            }
        }
        return events
    }

    private func decodeYingmengFrame(_ frame: [UInt8]) -> MultiBrandChargerEvent {
        let len = frame.count
        let expectedCRC = Self.crc16Modbus(Array(frame.prefix(len - 2)))
        let actualCRC = UInt16(frame[len - 2]) | (UInt16(frame[len - 1]) << 8)
        guard expectedCRC == actualCRC else {
            return .diagnostic("极冲/英盟 CRC16 校验失败（\(len)B）")
        }
        if frame[1] == 0x83 {
            return .deviceError(String(format: "Modbus 异常码 0x%02X", frame[2]))
        }
        if yingmengExpectedReg == 0x001A, frame[2] == 6 {
            let marker = Self.u16BE(frame, 3)
            let versionMap: [UInt16: Int] = [0x0000: 1, 0x0101: 2, 0x0202: 3, 0x0303: 4]
            guard let ver = versionMap[marker] else {
                yingmengExpectedReg = nil
                return .deviceError(String(format: "未知协议版本标记 0x%04X", marker))
            }
            yingmengVersion = ver
            yingmengExpectedReg = nil
            return .versionDetected(ver)
        }
        let expectedByteCount: UInt8 = yingmengVersion <= 2 ? 52 : (yingmengVersion == 3 ? 70 : 72)
        guard yingmengExpectedReg == 0x0000, yingmengVersion > 0, frame[2] == expectedByteCount else {
            return .diagnostic("极冲/英盟非预期应答（byteCount=\(frame[2]), ver=\(yingmengVersion)）")
        }
        let voltage = Double(Self.u16BE(frame, 3)) / 10.0
        let current = Double(Self.i16BE(frame, 5)) / 100.0
        yingmengExpectedReg = nil
        return .telemetry(ChargerTelemetryReading(
            brand: .yingmeng,
            voltage: voltage,
            current: current,
            power: nil,
            temperatures: [],
            chargedAh: nil,
            stateCode: nil,
            detail: "极冲/英盟 Modbus v\(yingmengVersion)",
            rawHex: Self.hex(frame)
        ))
    }

    // MARK: - 5. HW 智能充电器（LEN + CMD + PAYLOAD + SUM8，MD5 大写鉴权）

    static let hwSmartQueryFrame = Data([0x02, 0x06, 0x06])

    /// 36 字节鉴权帧：[0x23, 0x02, MD5_UPPERCASE_HEX_ASCII(32B), 0x00, SUM8]
    static func hwSmartAuthFrame(credential: String) -> Data? {
        guard !credential.isEmpty, credential.count <= 128 else { return nil }
        // 按原协议对 UTF-16 code units 低字节求 MD5，与常见 ASCII 密码字节完全一致
        let rawBytes = credential.utf16.map { UInt8($0 & 0xFF) }
        let digest = Insecure.MD5.hash(data: Data(rawBytes))
        let hexUpper = digest.map { String(format: "%02X", $0) }.joined()
        var frame: [UInt8] = [0x23, 0x02]
        frame.append(contentsOf: hexUpper.utf8)
        frame.append(0x00) // w[34] = 0，保持总长 36B（长度头 0x23 = 35）
        guard frame.count == 35 else { return nil }
        let sum8 = frame[1..<35].reduce(UInt8(0)) { $0 &+ $1 }
        frame.append(sum8)
        return Data(frame)
    }

    private func feedHWSmart(_ bytes: [UInt8]) -> [MultiBrandChargerEvent] {
        guard let cmd = hwPendingCommand else {
            return [.diagnostic("HW 智能收到非预期应答（\(bytes.count)B）")]
        }
        let expectedLen = (cmd == 0x02) ? 4 : 49
        if hwBuffer.count + bytes.count > expectedLen {
            hwBuffer.removeAll()
            return [.diagnostic("HW 智能应答长度超限")]
        }
        for b in bytes {
            hwBuffer.append(b)
            if hwBuffer.count == 1, b != UInt8(expectedLen - 1) {
                hwBuffer.removeAll()
                return [.diagnostic("HW 智能帧长头不匹配（0x\(String(format: "%02X", b))）")]
            }
            if hwBuffer.count == 2, b != cmd {
                hwBuffer.removeAll()
                return [.diagnostic("HW 智能命令回显不匹配（0x\(String(format: "%02X", b))）")]
            }
        }
        guard hwBuffer.count == expectedLen else { return [] }
        let frame = hwBuffer
        hwBuffer.removeAll()
        hwPendingCommand = nil

        let sum8 = frame[1..<(expectedLen - 1)].reduce(UInt8(0)) { $0 &+ $1 }
        guard sum8 == frame[expectedLen - 1] else {
            return [.diagnostic("HW 智能 Sum8 校验失败")]
        }
        if cmd == 0x02 {
            if frame[2] == 0x01 {
                hwAuthenticated = true
                return [.authenticated]
            } else {
                hwAuthenticated = false
                return [.authRejected]
            }
        }
        // 49 字节实时遥测：payload 从 frame[2] 起（46B）
        let payload = Array(frame[2..<48])
        let floatOffsets = [0, 4, 8, 12, 16, 20, 24, 28, 32, 37, 41]
        var floats: [Double] = []
        for off in floatOffsets {
            guard let f = Self.f32LE(payload, off), f.isFinite else {
                return [.diagnostic("HW 智能 Float32 遥测无效")]
            }
            floats.append(Double(f))
        }
        var temps: [Double] = [floats[3]]
        if floats[4] != -999 { temps.append(floats[4]) }
        let rawState = payload[36]
        let state: Int? = (rawState == 0 || rawState == 1) ? Int(rawState) : nil
        return [.telemetry(ChargerTelemetryReading(
            brand: .hwSmart,
            voltage: floats[5],
            current: floats[6],
            power: nil,
            temperatures: temps,
            chargedAh: floats[9],
            stateCode: state,
            detail: "HW 智能 · 已充 \(String(format: "%.2f", floats[9])) Ah",
            rawHex: Self.hex(frame)
        ))]
    }

    // MARK: - 6. CAN_ / v133（被动 25B 0xFA + 6×Float32LE）

    private func decodeCanBluetooth(_ bytes: [UInt8]) -> [MultiBrandChargerEvent] {
        guard bytes.first == 0xFA else {
            return [.diagnostic("CAN_v133 帧头非 0xFA")]
        }
        guard bytes.count == 25 else {
            return [.diagnostic("CAN_v133 帧长非 25B（\(bytes.count)B）")]
        }
        let offsets = [1, 5, 9, 13, 17, 21]
        var floats: [Double] = []
        for off in offsets {
            guard let f = Self.f32LE(bytes, off), f.isFinite else {
                return [.diagnostic("CAN_v133 Float32 遥测无效")]
            }
            floats.append(Double(f))
        }
        return [.telemetry(ChargerTelemetryReading(
            brand: .canBluetooth,
            voltage: floats[0],
            current: floats[1],
            power: floats[2],
            temperatures: [],
            chargedAh: nil,
            stateCode: nil,
            detail: "CAN_ v133 被动通知",
            rawHex: Self.hex(bytes)
        ))]
    }

    // MARK: - 7. 富格快充（FULLGLOW：FFE1 72B 0xFE 通知 + FFE2 20B EF47 写入）

    private static let fullglowTxPrefix: [UInt8] = [0xEF, 0x47, 0x0F, 0x0F, 0x06, 0x0F, 0x19, 0x19]
    private static let fullglowTxTrailer: [UInt8] = [0x74, 0x34, 0x59, 0x57, 0x21, 0x5C, 0xDD, 0x3A, 0x16]

    /// 构造富格快充 20 字节写入帧（经实机 HCI 抓包确认，通过 FFE2 带应答写入）
    static func fullglowCommandFrame(command: UInt8, rawValue: UInt16) -> Data {
        var bytes = fullglowTxPrefix
        bytes.append(command)
        bytes.append(UInt8((rawValue >> 8) & 0xFF))
        bytes.append(UInt8(rawValue & 0xFF))
        bytes.append(contentsOf: fullglowTxTrailer)
        return Data(bytes)
    }

    /// 连接后自动初始化握手帧（实机抓包：cmd 0xEB, val 0x0000）
    static func fullglowHandshakeFrame() -> Data {
        fullglowCommandFrame(command: 0xEB, rawValue: 0x0000)
    }

    /// 鉴权/解锁确认帧（实机抓包：cmd 0x02, val 0x0001）
    static func fullglowUnlockFrame() -> Data {
        fullglowCommandFrame(command: 0x02, rawValue: 0x0001)
    }

    /// 设定需求电压（实机 3 次抓包验证：cmd 0xF3, val = round(V × 100)，硬限制 66~101V）
    static func fullglowSetVoltageFrame(
        volts: Double,
        allowedRange: ClosedRange<Double> = FullglowChargerTelemetry.hardVoltageRange
    ) -> Data? {
        guard volts.isFinite,
              FullglowChargerTelemetry.hardVoltageRange.contains(volts),
              allowedRange.contains(volts) else { return nil }
        let raw = UInt16(max(0, min(65535, Int((volts * 100.0).rounded()))))
        return fullglowCommandFrame(command: 0xF3, rawValue: raw)
    }

    /// 设定需求电流（实机 4 次抓包验证：cmd 0xF4, val = round(A × 100)，硬限制 2~60A）
    static func fullglowSetCurrentFrame(
        amps: Double,
        allowedRange: ClosedRange<Double> = FullglowChargerTelemetry.hardCurrentRange
    ) -> Data? {
        guard amps.isFinite,
              FullglowChargerTelemetry.hardCurrentRange.contains(amps),
              allowedRange.contains(amps) else { return nil }
        let raw = UInt16(max(0, min(65535, Int((amps * 100.0).rounded()))))
        return fullglowCommandFrame(command: 0xF4, rawValue: raw)
    }

    /// 充满关机开关（实机抓包验证：cmd 0xE1, 0=关 / 1=开，回显 byte[44]）
    static func fullglowSetAutoShutdownFrame(_ enabled: Bool) -> Data {
        fullglowCommandFrame(command: 0xE1, rawValue: enabled ? 1 : 0)
    }

    /// 夜间模式开关（实机抓包验证：cmd 0xF2, 0=关 / 1=开，回显 byte[29]）
    static func fullglowSetNightModeFrame(_ enabled: Bool) -> Data {
        fullglowCommandFrame(command: 0xF2, rawValue: enabled ? 1 : 0)
    }

    /// 强制输出开关（实机抓包验证：cmd 0xF7, 0=关 / 1=开，回显 byte[35]）
    static func fullglowSetForceOutputFrame(_ enabled: Bool) -> Data {
        fullglowCommandFrame(command: 0xF7, rawValue: enabled ? 1 : 0)
    }

    /// 充电动图开关（实机抓包验证：cmd 0xFB, 0=关 / 1=开，回显 byte[41]）
    static func fullglowSetChargingAnimationFrame(_ enabled: Bool) -> Data {
        fullglowCommandFrame(command: 0xFB, rawValue: enabled ? 1 : 0)
    }

    private func feedFullglow(_ bytes: [UInt8]) -> [MultiBrandChargerEvent] {
        // 忽略设备周期穿插的 9 字节名称心跳帧 "FULLGLOW\0"
        if bytes.count == 9, bytes.prefix(8).elementsEqual(Array("FULLGLOW".utf8)) {
            return []
        }
        // 完整单包 72B 0xFE 帧直接解码，避免缓冲残留干扰
        if bytes.count == 72, bytes[0] == 0xFE {
            streamBuffer.removeAll()
            return decodeFullglowFrame(bytes)
        }
        // 兼容低 MTU 分片重组
        var events: [MultiBrandChargerEvent] = []
        streamBuffer.append(contentsOf: bytes)
        if streamBuffer.count > 256 {
            streamBuffer.removeAll()
            return [.diagnostic("富格快充接收缓冲溢出已重置")]
        }
        while !streamBuffer.isEmpty {
            if streamBuffer[0] != 0xFE {
                streamBuffer.removeFirst()
                continue
            }
            guard streamBuffer.count >= 72 else { break }
            let frame = Array(streamBuffer.prefix(72))
            streamBuffer.removeFirst(72)
            events.append(contentsOf: decodeFullglowFrame(frame))
        }
        return events
    }

    private func decodeFullglowFrame(_ bytes: [UInt8]) -> [MultiBrandChargerEvent] {
        guard bytes.count == 72, bytes[0] == 0xFE else {
            return [.diagnostic("富格快充帧头或长度无效（\(bytes.count)B）")]
        }
        let batteryConnected = bytes[1] != 0
        let demandVoltage = Double(Self.u16BE(bytes, 3)) / 100.0
        let demandCurrent = Double(Self.u16BE(bytes, 5)) / 100.0
        let devicePassword = String(format: "%02X%02X%02X", bytes[7], bytes[8], bytes[9])
        let outputStateCode = Int(bytes[10])
        let outputVoltage = Double(Self.u16BE(bytes, 11)) / 100.0
        let outputCurrent = Double(Self.u16BE(bytes, 13)) / 100.0
        let workTempC = Double(Int(bytes[15]) - 40)
        let inputStateCode = Int(bytes[16])
        let inputVoltage = Double(Self.u16BE(bytes, 17)) / 10.0
        let inputCurrent = Double(Self.u16BE(bytes, 19)) / 10.0
        let pfcBusVoltage = Double(Self.u16BE(bytes, 21))
        let inputTempC = Double(Int(bytes[23]) - 40)
        let uptimeMinutes = Int(Self.u16BE(bytes, 27))
        let nightMode = bytes[29] != 0
        let internalVoltage = Double(Self.u16BE(bytes, 31)) / 100.0
        let forceOutput = bytes[35] != 0
        let chargingAnimationEnabled = bytes[41] != 0
        let autoShutdownOnFull = bytes[44] != 0
        let minVoltage = Double(Self.u16BE(bytes, 47)) / 100.0
        let maxVoltage = Double(Self.u16BE(bytes, 49)) / 100.0
        let minCurrent = Double(Self.u16BE(bytes, 51)) / 100.0
        let maxCurrent = Double(Self.u16BE(bytes, 53)) / 100.0
        let chargedAh = Double(Self.u32BE(bytes, 60)) / 100.0

        guard (0...250).contains(outputVoltage),
              (0...300).contains(outputCurrent),
              (0...400).contains(inputVoltage),
              (-40...150).contains(workTempC),
              (-40...150).contains(inputTempC) else {
            return [.diagnostic("富格快充遥测超出合理范围")]
        }

        let fg = FullglowChargerTelemetry(
            batteryConnected: batteryConnected,
            demandVoltage: demandVoltage,
            demandCurrent: demandCurrent,
            devicePassword: devicePassword,
            outputStateCode: outputStateCode,
            outputVoltage: outputVoltage,
            outputCurrent: outputCurrent,
            workTempC: workTempC,
            inputStateCode: inputStateCode,
            inputVoltage: inputVoltage,
            inputCurrent: inputCurrent,
            pfcBusVoltage: pfcBusVoltage,
            inputTempC: inputTempC,
            internalVoltage: internalVoltage,
            minVoltage: minVoltage,
            maxVoltage: maxVoltage,
            minCurrent: minCurrent,
            maxCurrent: maxCurrent,
            chargedAh: chargedAh,
            uptimeMinutes: uptimeMinutes,
            autoShutdownOnFull: autoShutdownOnFull,
            nightMode: nightMode,
            forceOutput: forceOutput,
            chargingAnimationEnabled: chargingAnimationEnabled,
            rawHex: Self.hex(bytes)
        )
        let detail = "\(fg.outputStateText) · 设定 \(String(format: "%.1fV / %.1fA", demandVoltage, demandCurrent)) · 输入 \(String(format: "%.1fV", inputVoltage))"
        return [.telemetry(ChargerTelemetryReading(
            brand: .fullglow,
            voltage: outputVoltage,
            current: outputCurrent,
            power: fg.outputPowerW,
            temperatures: [workTempC, inputTempC],
            chargedAh: chargedAh,
            stateCode: outputStateCode,
            detail: detail,
            rawHex: fg.rawHex,
            fullglow: fg
        ))]
    }

    // MARK: - 字节工具

    static func u16BE(_ b: [UInt8], _ offset: Int) -> UInt16 {
        (UInt16(b[offset]) << 8) | UInt16(b[offset + 1])
    }

    static func u32BE(_ b: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(b[offset]) << 24)
            | (UInt32(b[offset + 1]) << 16)
            | (UInt32(b[offset + 2]) << 8)
            | UInt32(b[offset + 3])
    }

    static func i16BE(_ b: [UInt8], _ offset: Int) -> Int16 {
        Int16(bitPattern: u16BE(b, offset))
    }

    static func f32LE(_ b: [UInt8], _ offset: Int) -> Float? {
        guard offset >= 0, offset + 4 <= b.count else { return nil }
        let bits = UInt32(b[offset])
            | (UInt32(b[offset + 1]) << 8)
            | (UInt32(b[offset + 2]) << 16)
            | (UInt32(b[offset + 3]) << 24)
        return Float(bitPattern: bits)
    }

    static func crc16Modbus(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if (crc & 0x0001) != 0 {
                    crc = (crc >> 1) ^ 0xA001
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined()
    }
}
