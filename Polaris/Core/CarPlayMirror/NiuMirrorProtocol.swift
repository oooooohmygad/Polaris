import Foundation

/// 小牛电动（NIU）Wi-Fi 仪表 H.264 投屏线协议（TCP 11119）。
///
/// 协议事实整理自公开开源资料（`xmz28/CarWithin` PR #326 / #412 与 `LuoJuly/Carwithin_NIU`），
/// 在 Polaris 内以纯 Swift `Foundation` 独立实现，不包含任何第三方私有密钥、云端凭据或资源：
/// - 控制端口：TCP `11119`
/// - 控制帧：`05 09` 握手/心跳、`05 07` 开始、`05 08` 结束（仪表回 `06 xx`）
/// - 校验算法：CRC-16（init `0xFFFF`，reflected poly `0xE32A`，无最终异或）
/// - 三种视频分片方言（单片 payload ≤ 4096 字节）：
///   1. `.countdown`（标准）：`5A A5 | u16BE(chunk+16) | 03 05 | 6×00 | u24BE(len) | u16BE(rem) | chunk | CRC16/0000 | 96`
///   2. `.timestampCountdown`（U3 / NX 2025 / NXT Ultra / FXT Ultra）：`5A A5 | u16BE(chunk+16) | 03 05 | u8(idx%255) | u32BE(sec) | u32BE(len) | u16BE(rem) | chunk | CRC16 | 96`
///   3. `.timestampOffset`（NX 2025 实验）：`5A A5 | u16BE(chunk+16) | 03 05 | u32BE(ms) | 4C | u32BE(len) | u32BE(off) | chunk | 96`
public enum NiuFramingMode: String, CaseIterable, Codable, Sendable {
    case countdown = "countdown"
    case timestampCountdown = "timestamp_countdown"
    case timestampOffset = "timestamp_offset"

    public var title: String {
        switch self {
        case .countdown: return "标准倒计数"
        case .timestampCountdown: return "时间戳＋倒计数"
        case .timestampOffset: return "时间戳＋字节偏移"
        }
    }
}

public enum NiuStartupPolicy: String, Codable, Sendable {
    /// 等待仪表回 `06 07` 成功确认后再发首帧
    case strict
    /// 先发 `05 09`，约 350ms 后发 `05 07`，允许直接开始发送首帧
    case compatible
    /// 实车验证的 NX 风速 Pro 2026 双启动握手：`05 09` → 350ms → `05 07` → 等待 `06 07` → 220ms → `05 07` → 推流
    case doubleStart
}

public struct NiuPresetProfile: Equatable, Sendable {
    public let id: String
    public let name: String
    public let width: Int
    public let height: Int
    public let fps: Int
    public let framingMode: NiuFramingMode
    public let useCRC16: Bool
    public let startupPolicy: NiuStartupPolicy
    public let fragmentDelayMs: Int
    public let gateway: String
    public let verifiedNote: String
    /// 若指定，则修补 SPS NAL 的 `level_idc` 字节（如 NX 风速 Pro 2026 实测使用 level 2.2 = 22）
    public let patchSPSLevelIDC: UInt8?
    /// 是否在推流期间每 2s 主动发送 `05 09` 心跳（NX 风速 Pro 2026 实测无需周期发心跳）
    public let sendPeriodicHeartbeat: Bool

    public init(
        id: String,
        name: String,
        width: Int,
        height: Int,
        fps: Int,
        framingMode: NiuFramingMode,
        useCRC16: Bool,
        startupPolicy: NiuStartupPolicy,
        fragmentDelayMs: Int,
        gateway: String,
        verifiedNote: String,
        patchSPSLevelIDC: UInt8? = nil,
        sendPeriodicHeartbeat: Bool = true
    ) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
        self.fps = fps
        self.framingMode = framingMode
        self.useCRC16 = useCRC16
        self.startupPolicy = startupPolicy
        self.fragmentDelayMs = fragmentDelayMs
        self.gateway = gateway
        self.verifiedNote = verifiedNote
        self.patchSPSLevelIDC = patchSPSLevelIDC
        self.sendPeriodicHeartbeat = sendPeriodicHeartbeat
    }
}

public enum NiuMirrorProtocol {
    public static let port: UInt16 = 11119
    public static let maxFragment = 4096
    public static let maxAccessUnit = 2 * 1024 * 1024
    public static let maxReplyLength = 4096

    /// 官方抓包控制帧（尾前 2 字节即为 CRC-16 `0xFFFF / 0xE32A`）
    public static let handshakeFrame = Data([
        0x5A, 0xA5, 0x00, 0x0A, 0x05, 0x09,
        0x00, 0x00, 0x00, 0x00, 0x01, 0x1C, 0xD3, 0x96,
    ])

    public static let startFrame = Data([
        0x5A, 0xA5, 0x00, 0x06, 0x05, 0x07,
        0x00, 0x34, 0x68, 0x96,
    ])

    public static let stopFrame = Data([
        0x5A, 0xA5, 0x00, 0x06, 0x05, 0x08,
        0x00, 0x60, 0xB2, 0x96,
    ])

    /// 已知小牛车型投屏预设参数（按实测与公开适配文档整理）
    public static let knownGateways: Set<String> = [
        "192.168.0.1", "192.168.1.1", "192.168.4.1",
        "192.168.13.1", "192.168.43.1", "192.168.49.1",
    ]

    public static let presets: [NiuPresetProfile] = [
        NiuPresetProfile(
            id: "niuNXTHyper2024",
            name: "小牛 NXT Hyper 2024（5 寸）",
            width: 800, height: 260, fps: 30,
            framingMode: .countdown, useCRC16: true, startupPolicy: .strict,
            fragmentDelayMs: 1, gateway: "192.168.1.1",
            verifiedNote: "iPhone 仪表 Wi-Fi 已验证出图"
        ),
        NiuPresetProfile(
            id: "niuNXWindPro2026",
            name: "小牛 NX 风速 Pro / ABS 2026（5 寸）",
            width: 800, height: 480, fps: 15,
            framingMode: .countdown, useCRC16: false, startupPolicy: .doubleStart,
            fragmentDelayMs: 1, gateway: "192.168.1.1",
            verifiedNote: "双启动握手、00 00 校验、15fps High@2.2 无 B 帧/无 AUD/GOP 1s（对齐 10 分钟零花屏实测）",
            patchSPSLevelIDC: 22,
            sendPeriodicHeartbeat: false
        ),
        NiuPresetProfile(
            id: "niuNXHyper2024",
            name: "小牛 NX Hyper 2024（5 寸）",
            width: 800, height: 480, fps: 30,
            framingMode: .countdown, useCRC16: true, startupPolicy: .strict,
            fragmentDelayMs: 1, gateway: "192.168.1.1",
            verifiedNote: "仪表 Wi-Fi 默认 CRC16，待实车复验"
        ),
        NiuPresetProfile(
            id: "niuNXPro2025",
            name: "小牛 NX Pro 2025（5 寸）",
            width: 800, height: 336, fps: 30,
            framingMode: .timestampCountdown, useCRC16: true, startupPolicy: .strict,
            fragmentDelayMs: 1, gateway: "192.168.1.1",
            verifiedNote: "时间戳＋倒计数＋CRC16，关闭主动心跳，待实车复验",
            sendPeriodicHeartbeat: false
        ),
        NiuPresetProfile(
            id: "niuFXPro2025",
            name: "小牛 FX Pro 2025（5 寸）",
            width: 800, height: 336, fps: 30,
            framingMode: .timestampCountdown, useCRC16: true, startupPolicy: .strict,
            fragmentDelayMs: 1, gateway: "192.168.1.1",
            verifiedNote: "时间戳＋倒计数＋CRC16，关闭主动心跳，待实车复验",
            sendPeriodicHeartbeat: false
        ),
        NiuPresetProfile(
            id: "niuNXTUltra2025",
            name: "小牛 NXT Ultra 2025（5 寸）",
            width: 800, height: 336, fps: 30,
            framingMode: .timestampCountdown, useCRC16: true, startupPolicy: .strict,
            fragmentDelayMs: 1, gateway: "192.168.1.1",
            verifiedNote: "时间戳＋倒计数＋CRC16，关闭主动心跳，待实车复验",
            sendPeriodicHeartbeat: false
        ),
        NiuPresetProfile(
            id: "niuFXTUltra2025",
            name: "小牛 FXT Ultra 2025（5 寸）",
            width: 800, height: 336, fps: 30,
            framingMode: .timestampCountdown, useCRC16: true, startupPolicy: .strict,
            fragmentDelayMs: 1, gateway: "192.168.1.1",
            verifiedNote: "时间戳＋倒计数＋CRC16，关闭主动心跳，待实车复验",
            sendPeriodicHeartbeat: false
        ),
        NiuPresetProfile(
            id: "niuU3Pro2026",
            name: "小牛 U3 Pro 2026（4.3 寸）",
            width: 480, height: 192, fps: 30,
            framingMode: .timestampCountdown, useCRC16: true, startupPolicy: .strict,
            fragmentDelayMs: 1, gateway: "192.168.1.1",
            verifiedNote: "4.3 寸仪表 Wi-Fi 预设，关闭主动心跳，待实车复验",
            sendPeriodicHeartbeat: false
        ),
    ]

    public static func presetProfile(forTargetID id: String) -> NiuPresetProfile? {
        presets.first { $0.id == id }
    }

    /// 根据实际输出分辨率与帧率计算合规的 H.264 `level_idc`（防止 800×480@30/60fps 误标 Level 2.2）。
    /// H.264 Level 2.2 的 MaxMBPS = 40,500（800×480 = 1500 宏块 → 最高 27 FPS）。
    public static func effectiveSPSLevelIDC(width: Int, height: Int, fps: Int, preferredLevel: UInt8?) -> UInt8? {
        guard let preferredLevel else { return nil }
        let mbW = (max(16, width) + 15) / 16
        let mbH = (max(16, height) + 15) / 16
        let mbRate = mbW * mbH * max(1, fps)
        if preferredLevel <= 22 && mbRate > 40_500 {
            return mbRate > 108_000 ? 31 : 30
        }
        if preferredLevel <= 30 && mbRate > 108_000 {
            return 31
        }
        return preferredLevel
    }

    /// 按 0.40 bit/pixel（对齐小牛 NX 风速 Pro 1.5.31 实车去马赛克基准）估算目标码率，限幅 1.0–6.0 Mbps。
    public static func recommendedBitrate(width: Int, height: Int, fps: Int) -> Int {
        let bits = Double(max(16, width) * max(16, height) * max(10, fps)) * 0.40
        return max(1_000_000, min(6_000_000, Int(bits.rounded())))
    }

    /// 解析小牛目标 IPv4：
    /// - 手机开个人热点（`172.20.10.x`）时 `.1` 是手机自身，未手填仪表 IP 时返回 `needsManualIP = true`；
    /// - 其他 Wi-Fi 网段同 `/24` 时优先保留手填地址，否则自动回退为当前网段网关 `.1`。
    public static func resolveTargetIP(configured: String, localIP: String, fallbackGateway: String = "192.168.1.1") -> (ip: String, needsManualIP: Bool) {
        let cleaned = configured.trimmingCharacters(in: .whitespacesAndNewlines)
        let local = localIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let liveSubnet = ipv4SubnetPrefix(local)
        let configuredSubnet = ipv4SubnetPrefix(cleaned)
        if !liveSubnet.isEmpty {
            let isPhoneHotspot = liveSubnet == "172.20.10."
            if !cleaned.isEmpty && configuredSubnet == liveSubnet {
                if isPhoneHotspot && cleaned == liveSubnet + "1" {
                    return ("", true)
                }
                return (cleaned, false)
            }
            if isPhoneHotspot {
                return ("", true)
            }
            return (liveSubnet + "1", false)
        }
        return (cleaned.isEmpty ? fallbackGateway : cleaned, false)
    }

    private static func ipv4SubnetPrefix(_ ip: String) -> String {
        let parts = ip.split(separator: ".")
        guard parts.count == 4, parts.allSatisfy({ Int($0) != nil }) else { return "" }
        return "\(parts[0]).\(parts[1]).\(parts[2])."
    }

    /// CRC-16：初值 `0xFFFF`，反射多项式 `0xE32A`，无最终异或。
    public static func crc16(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in data {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ 0xE32A
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }

    /// 仪表回包解析结果
    public enum Reply: Equatable, Sendable {
        case startAck(status: UInt8)
        case stopAck(status: UInt8)
        case heartbeat
        case other(command: UInt16, payload: Data)

        public var isStartSuccess: Bool {
            if case .startAck = self { return true }
            return false
        }
    }

    /// 校验并解析单个 `5A A5 | u16BE length | body... | 96` 仪表回包。
    /// `payload` 必须恰好等于 `length` 字节（包含末尾 `0x96`）。
    public static func parseReply(header: Data, payload: Data) -> Reply? {
        let h = [UInt8](header)
        guard h.count == 4, h[0] == 0x5A, h[1] == 0xA5 else { return nil }
        let length = (Int(h[2]) << 8) | Int(h[3])
        guard length >= 3, length <= maxReplyLength, payload.count == length else { return nil }
        let b = [UInt8](payload)
        guard b.last == 0x96 else { return nil }
        let command = (UInt16(b[0]) << 8) | UInt16(b[1])
        switch command {
        case 0x0607:
            return .startAck(status: b[2])
        case 0x0608:
            return .stopAck(status: b[2])
        case 0x0609:
            return .heartbeat
        default:
            return .other(command: command, payload: Data(b.dropLast()))
        }
    }

    /// 将单个 H.264 Annex-B 访问单元拆分为 ≤ 4096 字节的小牛 TCP 视频分片。
    public static func videoPackets(
        accessUnit: Data,
        mode: NiuFramingMode = .countdown,
        useCRC16: Bool = true,
        timestamp: UInt64 = 0
    ) -> [Data] {
        guard !accessUnit.isEmpty else { return [] }
        switch mode {
        case .countdown:
            return countdownPackets(accessUnit: accessUnit, useCRC16: useCRC16)
        case .timestampCountdown:
            return timestampCountdownPackets(accessUnit: accessUnit, unixSeconds: timestamp)
        case .timestampOffset:
            return timestampOffsetPackets(accessUnit: accessUnit, unixMillis: timestamp)
        }
    }

    /// 标准倒计数格式（兼容 CRC-16 与 `00 00` 校验）
    public static func countdownPackets(accessUnit: Data, useCRC16: Bool = true) -> [Data] {
        let total = accessUnit.count
        guard total > 0, total <= 0xFFFFFF else { return [] }
        let bytes = [UInt8](accessUnit)
        let count = (total + maxFragment - 1) / maxFragment
        var packets: [Data] = []
        packets.reserveCapacity(count)

        for index in 0..<count {
            let start = index * maxFragment
            let end = min(start + maxFragment, total)
            let chunk = end - start
            let payloadLength = 13 + chunk + 3 // 13B 头 + chunk + 2B CRC + 1B 0x96
            let remaining = count - 1 - index

            var body = Data()
            body.reserveCapacity(4 + 13 + chunk + 3)
            body.append(0x5A)
            body.append(0xA5)
            appendBE16(UInt16(payloadLength), to: &body)
            body.append(0x03)
            body.append(0x05)
            body.append(contentsOf: [0, 0, 0, 0, 0, 0])
            body.append(UInt8((total >> 16) & 0xFF))
            body.append(UInt8((total >> 8) & 0xFF))
            body.append(UInt8(total & 0xFF))
            appendBE16(UInt16(remaining), to: &body)
            body.append(contentsOf: bytes[start..<end])

            let crc: UInt16 = useCRC16 ? crc16(body) : 0
            appendBE16(crc, to: &body)
            body.append(0x96)
            packets.append(body)
        }
        return packets
    }

    /// 时间戳＋倒计数格式（U3 Pro / NX Pro 2025 / FX Pro 2025 / NXT Ultra / FXT Ultra），固定 CRC-16
    public static func timestampCountdownPackets(accessUnit: Data, unixSeconds: UInt64) -> [Data] {
        let total = accessUnit.count
        guard total > 0, total <= maxAccessUnit else { return [] }
        let bytes = [UInt8](accessUnit)
        let count = (total + maxFragment - 1) / maxFragment
        let ts = UInt32(truncatingIfNeeded: unixSeconds)
        var packets: [Data] = []
        packets.reserveCapacity(count)

        for index in 0..<count {
            let start = index * maxFragment
            let end = min(start + maxFragment, total)
            let chunk = end - start
            let payloadLength = chunk + 16 // 13B 头尾字段 + 2B CRC + 1B 0x96 = 16
            let remaining = count - 1 - index

            var body = Data()
            body.reserveCapacity(4 + 17 + chunk + 3)
            body.append(0x5A)
            body.append(0xA5)
            appendBE16(UInt16(payloadLength), to: &body)
            body.append(0x03)
            body.append(0x05)
            body.append(UInt8(index % 255))
            appendBE32(ts, to: &body)
            appendBE32(UInt32(total), to: &body)
            appendBE16(UInt16(remaining), to: &body)
            body.append(contentsOf: bytes[start..<end])

            let crc = crc16(body)
            appendBE16(crc, to: &body)
            body.append(0x96)
            packets.append(body)
        }
        return packets
    }

    /// NX 2025 实验时间戳＋字节偏移格式（无 CRC、无倒计数）
    public static func timestampOffsetPackets(accessUnit: Data, unixMillis: UInt64) -> [Data] {
        let total = accessUnit.count
        guard total > 0, total <= maxAccessUnit else { return [] }
        let bytes = [UInt8](accessUnit)
        let count = (total + maxFragment - 1) / maxFragment
        let ts = UInt32(truncatingIfNeeded: unixMillis)
        var packets: [Data] = []
        packets.reserveCapacity(count)

        for index in 0..<count {
            let offset = index * maxFragment
            let end = min(offset + maxFragment, total)
            let chunk = end - offset
            let payloadLength = 16 + chunk

            var body = Data()
            body.reserveCapacity(4 + payloadLength)
            body.append(0x5A)
            body.append(0xA5)
            appendBE16(UInt16(payloadLength), to: &body)
            body.append(0x03)
            body.append(0x05)
            appendBE32(ts, to: &body)
            body.append(0x4C)
            appendBE32(UInt32(total), to: &body)
            appendBE32(UInt32(offset), to: &body)
            body.append(contentsOf: bytes[offset..<end])
            body.append(0x96)
            packets.append(body)
        }
        return packets
    }

    /// 将包含 SPS/PPS + IDR 的 Annex-B 访问单元拆分为 `[SPS+PPS, IDR]`；
    /// 供小牛 `.timestampCountdown` 方言（U3/NX2025/FX2025/Ultra）分开封装独立倒计数序号。
    /// 若输入不同时包含 SPS(7)、PPS(8) 与 IDR(5)，原样返回 `[accessUnit]`。
    public static func splitParameterSets(_ accessUnit: Data) -> [Data] {
        let bytes = [UInt8](accessUnit)
        guard startCodeLength(bytes, at: 0) != 0 else { return [accessUnit] }
        var hasSPS = false
        var hasPPS = false
        var hasIDR = false
        var config = Data()
        var picture = Data()
        var cursor = 0
        while cursor < bytes.count {
            let prefix = startCodeLength(bytes, at: cursor)
            guard prefix > 0 else { return [accessUnit] }
            let nalStart = cursor + prefix
            guard nalStart < bytes.count else { return [accessUnit] }
            var next = nalStart + 1
            while next + 2 < bytes.count && startCodeLength(bytes, at: next) == 0 {
                next += 1
            }
            if next + 2 >= bytes.count || startCodeLength(bytes, at: next) == 0 {
                next = bytes.count
            }
            let nalType = bytes[nalStart] & 0x1F
            if nalType == 7 { hasSPS = true }
            if nalType == 8 { hasPPS = true }
            if nalType == 5 { hasIDR = true }
            if nalType == 7 || nalType == 8 {
                config.append(contentsOf: bytes[cursor..<next])
            } else {
                picture.append(contentsOf: bytes[cursor..<next])
            }
            cursor = next
        }
        guard hasSPS, hasPPS, hasIDR, !config.isEmpty, !picture.isEmpty else {
            return [accessUnit]
        }
        return [config, picture]
    }

    /// 仅修改 SPS NAL（type 7）中的 `level_idc` 字节，保留原 3/4 字节 Annex-B 起始码与其余全部载荷。
    public static func patchSPSLevel(_ accessUnit: Data, levelIDC: UInt8) -> Data {
        guard accessUnit.count >= 5 else { return accessUnit }
        var bytes = [UInt8](accessUnit)
        var changed = false
        var cursor = 0
        while cursor + 4 < bytes.count {
            let prefix = startCodeLength(bytes, at: cursor)
            guard prefix > 0 else {
                cursor += 1
                continue
            }
            let nalStart = cursor + prefix
            var next = nalStart + 1
            while next + 2 < bytes.count && startCodeLength(bytes, at: next) == 0 {
                next += 1
            }
            if next + 2 >= bytes.count || startCodeLength(bytes, at: next) == 0 {
                next = bytes.count
            }
            if nalStart + 4 <= next, (bytes[nalStart] & 0x1F) == 7, bytes[nalStart + 3] != levelIDC {
                bytes[nalStart + 3] = levelIDC
                changed = true
            }
            cursor = next
        }
        return changed ? Data(bytes) : accessUnit
    }

    /// 检测 Annex-B 访问单元中是否包含指定 NAL 类型（5=IDR, 7=SPS, 8=PPS, 9=AUD）。
    public static func containsNAL(type targetType: UInt8, in accessUnit: Data) -> Bool {
        let bytes = [UInt8](accessUnit)
        var cursor = 0
        while cursor + 3 < bytes.count {
            let prefix = startCodeLength(bytes, at: cursor)
            guard prefix > 0 else {
                cursor += 1
                continue
            }
            let nalStart = cursor + prefix
            if nalStart < bytes.count && (bytes[nalStart] & 0x1F) == targetType {
                return true
            }
            cursor = nalStart + 1
        }
        return false
    }

    /// 剥离 Annex-B 中的 AUD（NAL type 9，小牛 5 寸仪表解码器严格要求无 AUD）。
    public static func stripAUD(_ accessUnit: Data) -> Data {
        stripNALTypes([9], in: accessUnit)
    }

    /// 剥离 Annex-B 中的 AUD（9）与厂商 SEI（6），保持与官方抓包一致的纯净 SPS/PPS/IDR/P 码流。
    public static func stripAUDAndSEI(_ accessUnit: Data) -> Data {
        stripNALTypes([6, 9], in: accessUnit)
    }

    private static func stripNALTypes(_ excluded: Set<UInt8>, in accessUnit: Data) -> Data {
        let bytes = [UInt8](accessUnit)
        guard startCodeLength(bytes, at: 0) != 0 else { return accessUnit }
        var removedAny = false
        var output = Data()
        output.reserveCapacity(bytes.count)
        var cursor = 0
        while cursor < bytes.count {
            let prefix = startCodeLength(bytes, at: cursor)
            guard prefix > 0 else { return accessUnit }
            let nalStart = cursor + prefix
            guard nalStart < bytes.count else { break }
            var next = nalStart + 1
            while next + 2 < bytes.count && startCodeLength(bytes, at: next) == 0 {
                next += 1
            }
            if next + 2 >= bytes.count || startCodeLength(bytes, at: next) == 0 {
                next = bytes.count
            }
            if excluded.contains(bytes[nalStart] & 0x1F) {
                removedAny = true
            } else {
                output.append(contentsOf: bytes[cursor..<next])
            }
            cursor = next
        }
        return removedAny ? output : accessUnit
    }

    /// 独立 SPS/PPS 参数包不足 30 字节时补零（对齐 Carwithin_NIU `NiuPhoneHotspotStartSequence.parameterPacket`）。
    public static func padParameterSet(_ data: Data, minimumBytes: Int = 30) -> Data {
        guard !data.isEmpty, data.count < minimumBytes else { return data }
        return data + Data(repeating: 0, count: minimumBytes - data.count)
    }

    private static func startCodeLength(_ bytes: [UInt8], at index: Int) -> Int {
        guard index + 2 < bytes.count else { return 0 }
        if bytes[index] == 0 && bytes[index + 1] == 0 {
            if bytes[index + 2] == 1 { return 3 }
            if index + 3 < bytes.count && bytes[index + 2] == 0 && bytes[index + 3] == 1 {
                return 4
            }
        }
        return 0
    }

    private static func appendBE16(_ value: UInt16, to data: inout Data) {
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private static func appendBE32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }
}
