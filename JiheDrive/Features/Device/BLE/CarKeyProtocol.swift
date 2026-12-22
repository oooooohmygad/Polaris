import Foundation
import CommonCrypto

// MARK: - 蓝牙钥匙协议（AE5 / CFMOTO 车机 B354）
//
// 依据见 docs/蓝牙钥匙协议逆向.md：帧封装/UUID/命令码/五步流程来自
// Z-Link 0.8.16 砸壳二进制与 GEMINI_PACK_SW.1.01.15 固件双向印证。
// 0x5B/0x5C 挑战应答来自 Z-Link 0.8.23 主二进制反汇编（2026-12-19）。
// 本文件只放 100% 坐实的部分；identity 与认证物料由外部注入，不臆造固定值。

/// 车机 GATT 服务 / 特征（厂商私有 128 位 UUID）
enum CarKeyGATT {
    /// 车控服务：钥匙五步、实时流、控车
    static let controlService = "0000B354-D6D8-C7EC-BDF0-EAB1BFC6BCBC"
    /// 音效 / 壁纸通道（非钥匙）
    static let mediaService = "0000B555-D6D8-C7EC-BDF0-EAB1BFC6BCBC"
    /// 写特征（车控指令下发，官方 App 同款）
    static let writeChar = "0000B356-D6D8-C7EC-BDF0-EAB1BFC6BCBC"
    /// 通知特征（订阅回帧）
    static let notifyChar = "0000B357-D6D8-C7EC-BDF0-EAB1BFC6BCBC"
    static let serviceSuffix = "-D6D8-C7EC-BDF0-EAB1BFC6BCBC"

    /// 广播名过滤子串
    static let advertisePrefix = "ZEEHO"
}

/// 帧命令字（BikeFrame.cmd）
enum CarKeyCmd: UInt8 {
    case authRequest = 0x5A      // → 认证请求，ack 0x5D
    case authChallenge = 0x5B    // ← 认证密文挑战
    case authResponse = 0x5C     // → 认证密文应答
    case realtimeRequest = 0x7C  // → 请求实时数据，回 0xFD 流
    case bindKey = 0x77          // → 登记蓝牙钥匙，ack 0xF7
    case switchHID = 0x78        // → 切 HID 广播(broadcast_type=2)，ack 0xF8
    case pairStatus = 0x7F       // → 查配对状态，ack 0xFF
    case vehicleEcho = 0x8A      // ← 控车回声 / 4G 执行回读
    case authOK = 0x5D           // ← 认证通过（field1 != 0 为拒绝）
    case bindAck = 0xF7          // ← 0x77 的 ack
    case hidAck = 0xF8           // ← 0x78 的 ack（17 = 拒绝）
    case pairAck = 0xFF          // ← 0x7F 的 ack（result 0=已登记/1=未登记）
    case realtimeStream = 0xFD   // ← 高频实时流
    case highFreqOpen = 0xF2     // ← 高频流已开
    case speed = 0xF3            // ← 车速

    var isAck: Bool {
        switch self {
        case .authOK, .bindAck, .hidAck, .pairAck, .realtimeStream, .highFreqOpen, .speed, .authChallenge, .vehicleEcho:
            return true
        default: return false
        }
    }
}

/// 帧解析结果
struct CarKeyFrame {
    let cmd: UInt8
    let rawCmd: CarKeyCmd?
    let payload: Data
}

/// BikeFrame 编解码： AB CD | cmd | len(2,LE) | payload | checksum | CF
enum CarKeyProtocol {

    /// 校验和：从 cmd（下标 2）累加到 payload 末尾，取低 8 位。
    /// ⚠️ 不含 AB CD 帧头——Z-Link 0.8.23 BikeFrame.decode 反汇编实锤
    /// （0x1000f71b4/0x1000f71f0 两处起始下标均为 #2；旧结论「从 AB 累加」是
    /// 0.8.16 时期看错了循环起点，错 +0x78，所有车机帧会被误杀）。
    static func checksum(_ bytes: [UInt8]) -> UInt8 {
        var sum: UInt8 = 0
        for b in bytes.dropFirst(2) { sum = sum &+ b }
        return sum
    }

    /// 构造一帧。cmd 与 payload 由调用方给（identity / 认证物料外部注入）
    static func encode(cmd: UInt8, payload: Data = Data()) -> Data {
        let len = payload.count
        var body = [UInt8]()
        body.reserveCapacity(5 + len + 2)
        body.append(0xAB)
        body.append(0xCD)
        body.append(cmd)
        body.append(UInt8(len & 0xFF))        // len 低字节
        body.append(UInt8((len >> 8) & 0xFF)) // len 高字节
        body.append(contentsOf: payload)
        body.append(checksum(body))
        body.append(0xCF)
        return Data(body)
    }

    /// 解析一帧；校验头/尾/长度/校验和，失败返回 nil
    static func decode(_ data: Data) -> CarKeyFrame? {
        let b = [UInt8](data)
        guard b.count >= 7, b[0] == 0xAB, b[1] == 0xCD, b[b.count - 1] == 0xCF else { return nil }
        let len = Int(b[3]) | (Int(b[4]) << 8)
        guard b.count == len + 7 else { return nil }
        let payloadStart = 5
        let payloadEnd = 5 + len
        let expected = checksum(Array(b[0..<payloadEnd]))
        guard b[payloadEnd] == expected else { return nil }
        let cmd = b[2]
        return CarKeyFrame(cmd: cmd, rawCmd: CarKeyCmd(rawValue: cmd), payload: Data(b[payloadStart..<payloadEnd]))
    }

    /// 拼接多段 payload（Z-Link sendBind/sendBroadcastHID 里 identity + 常量字段拼接）
    static func payload(_ parts: [Data]) -> Data {
        var out = Data()
        for p in parts { out.append(p) }
        return out
    }

    /// 小端 UInt32 字段
    static func le32(_ value: UInt32) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)])
    }

    /// 广播切换 payload：broadcast_type = 2（Unaligned，Z-Link sendBroadcastHID 实证）
    static func hidBroadcastPayload() -> Data {
        Data([0x02])
    }

    /// 标准小端 hex 解码（非法字符返回 nil）
    static func hexDecode(_ string: String) -> Data? {
        let chars = Array(string.uppercased().utf8)
        guard chars.count % 2 == 0 else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let hi = hexValue(chars[i]), let lo = hexValue(chars[i + 1]) else { return nil }
            out.append(UInt8(hi << 4 | lo))
            i += 2
        }
        return Data(out)
    }

    private static func hexValue(_ c: UInt8) -> Int? {
        switch c {
        case 0x30...0x39: return Int(c - 0x30)
        case 0x41...0x46: return Int(c - 0x37)
        default: return nil
        }
    }

    /// protobuf 长度分隔字段封装：key = (field << 3) | 2，len = varint。
    /// 0x5A 认证请求用 field 1（key = 0x0A，Z-Link 0.8.23 BikeHandshake.snapshotFrame
    /// 内嵌常量 `0A 40 || 64B` 结构实锤）。
    static func pbBytesField(field: UInt8, content: Data) -> Data {
        var out = Data([(field << 3) | 0x02])
        var len = content.count
        while true {
            var byte = UInt8(len & 0x7F)
            len >>= 7
            if len != 0 { byte |= 0x80 }
            out.append(byte)
            if len == 0 { break }
        }
        out.append(content)
        return out
    }

    /// protobuf field1 内容提取（0x5A/0x5B 两侧的 protobuf 封装共用）。
    /// 2026-12-21 真机实锤：车机 0x5B 挑战 payload = 34B（≠16 的倍数），AES 原语
    /// 长度校验必挂——官方 handle(frame:)@0x10010cb48 先 BikePB 解码取 field1 再进 reply。
    static func pbExtractFirstField(_ data: Data) -> Data? {
        let b = [UInt8](data)
        guard b.count >= 2, b[0] == 0x0A else { return nil } // field1, wire type 2
        var len = 0
        var shift = 0
        var i = 1
        while i < b.count {
            let byte = b[i]
            i += 1
            len |= Int(byte & 0x7F) << shift
            shift += 7
            if byte & 0x80 == 0 { break }
            if shift > 21 { return nil }
        }
        guard len > 0, i + len <= b.count else { return nil }
        return Data(b[i..<i + len])
    }

    /// 0xFD 实时流字段解析（BikeRealtime.parse@0x1000f6774 反汇编实锤：
    /// 官方取 protobuf 字段 1/2/4 = 字符串，5/6/8 = varint 整数；字段 8 映射「状态名」）。
    /// 字段语义待真机采样比对（锁车 vs 解锁各采一次），此处全量解出供日志比对。
    static func parseRealtimeFields(_ payload: Data) -> String {
        let b = [UInt8](payload)
        var out: [String] = []
        var i = 0
        while i < b.count {
            // key: varint
            var key: UInt64 = 0
            var shift: UInt64 = 0
            var overflow = false
            while i < b.count {
                let byte = b[i]
                i += 1
                key |= UInt64(byte & 0x7F) << shift
                shift += 7
                if byte & 0x80 == 0 { break }
                if shift > 63 { overflow = true; break }
            }
            guard !overflow else { break }
            let field = Int(key >> 3)
            let wire = Int(key & 0x07)
            switch wire {
            case 0: // varint
                var v: UInt64 = 0
                shift = 0
                while i < b.count {
                    let byte = b[i]
                    i += 1
                    v |= UInt64(byte & 0x7F) << shift
                    shift += 7
                    if byte & 0x80 == 0 { break }
                    if shift > 63 { overflow = true; break }
                }
                if overflow { return out.joined(separator: " ") }
                out.append("f\(field)=\(v)")
            case 2: // length-delimited
                var len: UInt64 = 0
                shift = 0
                while i < b.count {
                    let byte = b[i]
                    i += 1
                    len |= UInt64(byte & 0x7F) << shift
                    shift += 7
                    if byte & 0x80 == 0 { break }
                    if shift > 63 { overflow = true; break }
                }
                guard !overflow, len <= UInt64(b.count - i) else { return out.joined(separator: " ") }
                let chunk = Data(b[i..<i + Int(len)])
                i += Int(len)
                let text = String(data: chunk, encoding: .utf8)
                let isPrintable = text?.allSatisfy { $0.asciiValue.map { $0 >= 0x20 && $0 < 0x7F } ?? false } ?? false
                if let text, isPrintable {
                    out.append("f\(field)=\"\(text)\"")
                } else {
                    out.append("f\(field)=hex:\(chunk.hexString)")
                }
            default: // 定长/嵌套等，直接停（官方 parse 只用 0/2 两种）
                return out.joined(separator: " ")
            }
        }
        return out.joined(separator: " ")
    }
}

// MARK: - 0x5B 挑战应答（Z-Link 0.8.23 reply(toChallenge:key:iv:)@0x1000f80e0 全反汇编实锤）
//
// 2026-12-21 逐句对齐官方算法（此前三处错漏均由反汇编修正）：
// ① handle(frame:)@0x10010cb48 收 0x5B 先 BikePB 解码取 field1 = 挑战字符串；
// ② 密文候选 = field1 原文（%16==0）与 hexDecode(field1)（%16==0），官方不试 key 的 hex 解码；
// ③ key/iv = 字符串 UTF8 原文字节，key 长度 16/24/32（AES 原语白名单），iv 恰好 16B → CBC 否则 ECB；
// ④ 每路密文试 CBC→ECB；明文剥离填充后必须全字节可打印 ASCII [0x20,0x7F)
//    （官方 printable@0x1000f7e70 逐 Unicode 标量校验，防垃圾解；stripTrailingZeros@0x1000f8010 同样要过 printable）；
// ⑤ 0x5C payload = pbBytesField(1, 明文)——官方两个成功路径（f8e18/f8ee8）都先把明文
//    封装进 protobuf field1 再作为 0x5C payload（旧结论「明文原样回发」是错的）。
enum CarKeyAuth {

    /// 0x5B 载荷 → 密文候选序列（官方顺序：field1 原文 → field1 hex 解码 → 原始载荷兜底）。
    static func challengeCandidates(from payload: Data) -> [(data: Data, note: String)] {
        var out: [(data: Data, note: String)] = []
        if let f1 = CarKeyProtocol.pbExtractFirstField(payload) {
            if f1.count % 16 == 0 { out.append((f1, "field1 原文 \(f1.count)B")) }
            if let text = String(data: f1, encoding: .ascii),
               let hexed = CarKeyProtocol.hexDecode(text), hexed.count % 16 == 0 {
                out.append((hexed, "field1 hex→\(hexed.count)B"))
            }
        }
        if payload.count % 16 == 0 { out.append((payload, "原始载荷 \(payload.count)B")) }
        return out
    }

    /// 计算 0x5B 应答（自动剥壳 + 解密矩阵 + field1 封装）。
    /// 返回 (framePayload: 0x5C payload, plain: 解出明文, note: 命中候选)；全败返回 nil。
    static func reply(toPayload payload: Data, key: String, iv: String) -> (framePayload: Data, plain: Data, note: String)? {
        for candidate in challengeCandidates(from: payload) {
            if let plain = reply(toChallenge: candidate.data, key: key, iv: iv) {
                return (CarKeyProtocol.pbBytesField(field: 1, content: plain), plain, candidate.note)
            }
        }
        return nil
    }

    /// 计算挑战应答。返回解出的明文（可打印校验通过）。
    static func reply(toChallenge challenge: Data, key: String, iv: String) -> Data? {
        guard !challenge.isEmpty, challenge.count % 16 == 0 else { return nil }

        var attempts: [(key: Data, iv: Data?, ecb: Bool)] = []
        let keyRaw = Data(key.utf8)
        if [16, 24, 32].contains(keyRaw.count) {
            let ivRaw = Data(iv.utf8)
            if ivRaw.count == 16 { attempts.append((keyRaw, ivRaw, false)) }
            attempts.append((keyRaw, nil, true))
        }
        // 官方无 key hex 解码候选（reply 内 hexBytes 仅用于挑战）；此路仅作兜底，
        // 且需过可打印守卫，不会引入误判。
        if let keyHex = hexDecode(key), [16, 24, 32].contains(keyHex.count) {
            let ivHex = hexDecode(iv)
            if let iv16 = ivHex, iv16.count == 16 { attempts.append((keyHex, iv16, false)) }
            attempts.append((keyHex, nil, true))
        }

        for a in attempts {
            // PKCS7：CommonCrypto 校验失败会直接报错，不产生垃圾输出
            if let out = aesDecrypt(challenge, key: a.key, iv: a.iv, options: a.ecb ? 3 : 1),
               isPrintable(out) {
                return out
            }
            // 无填充：手动校验 PKCS7 尾字节或去尾 0
            if let out = aesDecrypt(challenge, key: a.key, iv: a.iv, options: a.ecb ? 2 : 0),
               let plain = stripPadding(out), isPrintable(plain) {
                return plain
            }
        }
        return nil
    }

    /// 官方 printable@0x1000f7e70 语义：所有字节 ∈ [0x20, 0x7F)（可打印 ASCII），空串拒绝。
    private static func isPrintable(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        return data.allSatisfy { $0 >= 0x20 && $0 < 0x7F }
    }

    /// CommonCrypto AES 解密。op=kCCDecrypt(1)、alg=kCCAlgorithmAES128(0)。
    /// options 位：1=PKCS7 填充，2=ECB 模式（与 kCCOption* 数值一致）。
    /// 项目铁律：CommonCrypto Swift 无参数标签，常量用字面量显式转类型。
    private static func aesDecrypt(_ data: Data, key: Data, iv: Data?, options: Int) -> Data? {
        let keyBytes = [UInt8](key)
        let dataBytes = [UInt8](data)
        let ivBytes: [UInt8] = (iv?.count == 16) ? [UInt8](iv!) : []
        let outLength = dataBytes.count + 16
        var out = [UInt8](repeating: 0, count: outLength)
        var moved = 0
        let status: CCCryptorStatus = out.withUnsafeMutableBytes { outPtr in
            dataBytes.withUnsafeBytes { dataPtr in
                keyBytes.withUnsafeBytes { keyPtr in
                    ivBytes.withUnsafeBytes { ivPtr in
                        CCCrypt(
                            CCOperation(1),              // kCCDecrypt
                            CCAlgorithm(0),              // kCCAlgorithmAES128（key 16/24/32 自动适配）
                            CCOptions(options),
                            keyPtr.baseAddress, keyBytes.count,
                            ivPtr.baseAddress,
                            dataPtr.baseAddress, dataBytes.count,
                            outPtr.baseAddress, outLength,
                            &moved
                        )
                    }
                }
            }
        }
        guard status == CCCryptorStatus(0), moved > 0 else { return nil }  // 0 = kCCSuccess
        return Data(out.prefix(moved))
    }

    /// PKCS7 校验（尾字节 n ∈ 1...16 且尾部 n 字节全为 n）→ 剥离；
    /// 否则按官方「零」路径去尾 0x00；都不满足返回原样。
    private static func stripPadding(_ data: Data) -> Data? {
        let b = [UInt8](data)
        guard let last = b.last else { return nil }
        if last >= 1, last <= 16, b.count > last,
           b.suffix(Int(last)).allSatisfy({ $0 == last }) {
            return Data(b.dropLast(Int(last)))
        }
        var trimmed = b
        while trimmed.last == 0, trimmed.count > 1 { trimmed.removeLast() }
        return Data(trimmed)
    }

    private static func hexDecode(_ string: String) -> Data? {
        let chars = Array(string.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let hi = hexValue(chars[i]), let lo = hexValue(chars[i + 1]) else { return nil }
            out.append(UInt8(hi << 4 | lo))
            i += 2
        }
        return Data(out)
    }

    private static func hexValue(_ c: UInt8) -> Int? {
        switch c {
        case 0x30...0x39: return Int(c - 0x30)
        case 0x61...0x66: return Int(c - 0x57)
        case 0x41...0x46: return Int(c - 0x37)
        default: return nil
        }
    }
}

/// 将连续的 BLE 通知还原成完整帧，每一帧仍由协议解码器校验。
struct CarKeyFrameStream {
    private var pending = Data()
    private static let header = Data([0xAB, 0xCD])

    var bufferedBytes: Int { pending.count }
    private(set) var discardedBytes = 0
    private(set) var invalidFrames = 0
    /// 最近一帧「有 AB CD 头、长度自洽但校验不过」的原始 hex，用于日志定位。
    private(set) var lastInvalidFrameHex: String?

    mutating func append(_ value: Data) -> [CarKeyFrame] {
        pending.append(value)
        var frames: [CarKeyFrame] = []
        var cursor = pending.startIndex

        while cursor < pending.endIndex {
            guard let header = pending.range(of: Self.header, in: cursor..<pending.endIndex) else {
                // 帧头的两个字节也可能跨通知到达。
                let keep = pending.last == Self.header.first ? 1 : 0
                discardedBytes += pending.endIndex - cursor - keep
                cursor = pending.endIndex - keep
                break
            }
            discardedBytes += header.lowerBound - cursor
            cursor = header.lowerBound
            guard pending.endIndex - cursor >= 5 else { break }
            let length = Int(pending[cursor + 3]) | (Int(pending[cursor + 4]) << 8)
            let end = cursor + length + 7
            guard end <= pending.endIndex else { break }
            if let frame = CarKeyProtocol.decode(pending.subdata(in: cursor..<end)) {
                frames.append(frame)
                cursor = end
            } else {
                invalidFrames += 1
                if lastInvalidFrameHex == nil {
                    lastInvalidFrameHex = pending.subdata(in: cursor..<end).hexString
                }
                discardedBytes += 1
                cursor += 1
            }
        }

        pending.removeSubrange(pending.startIndex..<cursor)
        return frames
    }
}

// MARK: - 本机 identity（Keychain 持久化）
//
// Z-Link 0.8.16 sendBind 反汇编实锤：0x77 payload = 32 个 hex 字符的 ASCII 字符串
// （缓冲上限 0x21=33 字节，32 字符 + NUL 形态），不是原始随机字节。
extension CarKeyProtocol {
    static let identityKey = "ble.keyIdentity.v1"

    /// 32 字符小写 hex 随机标识（16 字节熵），以 ASCII 字节形式进 0x77 payload。
    static func loadOrCreateIdentity() -> Data {
        let defaults = UserDefaults.standard
        // 本机钥匙标识只需 App 本地持久化，不进 widget 共享区。
        // Z-Link 用 Keychain `ble.keyIdentity.v1`；这里存同一键名的 Data，
        // 密钥串语义一致、实现用 UserDefaults，避免改公共 KeychainStore 枚举。
        if let saved = defaults.data(forKey: identityKey) {
            // 旧版曾存 16 字节原始随机数；官方 sendBind 发的是 32 字符 hex ASCII，
            // 旧格式与新格式都视为可用（16 字节历史值保留，避免已登记钥匙失效）。
            if saved.count == 32, saved.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) {
                return saved
            }
            if saved.count == 16 { return saved }
        }
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<16 { bytes[i] = UInt8.random(in: 0...255) }
        let hex = bytes.map { String(format: "%02x", $0) }.joined().utf8
        let data = Data(hex)
        defaults.set(data, forKey: identityKey)
        return data
    }

    /// 重置本机钥匙标识（车机上删钥匙后调用，重新登记会生成新 identity）
    static func resetIdentity() {
        UserDefaults.standard.removeObject(forKey: identityKey)
    }
}
