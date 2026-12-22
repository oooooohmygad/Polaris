import Foundation
import CommonCrypto

/// 电岭计量模块（广播厂商标记 dlkjmk）——服务器协商通道（官方小程序 vendor.js 逆向实锤 + 真机日志实锤）。
/// 帧格式（wire 实测）：请求 A5 5A 00 40，应答 5A A5 00 40；≤4 字节字段字节翻转（LE），
/// content ≤4 字节也翻转（功能码 05/06 除外），校验和 = 全字节和 16 位 LE。
/// 功能码 00（密钥交换）明文，其余整帧 AES-128-CBC（key=共享密钥前16，iv=后16，零填充）。
/// 密钥协商必须走电岭服务器（get_link_key → fc00 → get_shared_key）：设备 fc00 应答的 64 字节
/// 是只有服务器能解的不透明数据（真机验证非 P-256 曲线点），本地无法算出共享密钥，token 不可省。
enum DLMeterProtocol {
    static let appID = "wx2cc6591df42a48a9"
    static let apiBase = "https://bmssoc2.p.hiiyun.com/api/"

    /// 服务器请求头登录 token（本机 UserDefaults 持久化，随密钥协商请求带上）。
    static var token: String {
        get { UserDefaults.standard.string(forKey: "dlMeter.token") ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: "dlMeter.token")
            } else {
                UserDefaults.standard.set(trimmed, forKey: "dlMeter.token")
            }
        }
    }

    struct Frame {
        var function: UInt8
        var content: Data
    }

    struct LinkMaterial {
        var kid: String
        var key: String
    }

    struct DeviceSecret {
        var addr: String
    }

    /// 组一帧。`key` 为 32 字节共享密钥（前 16 字节 AES key，后 16 字节 IV）；功能码 00 不加密。
    static func build(function: UInt8, content: Data, sn: UInt16, key: Data?) -> Data {
        let payload = (function == 0x0B || function == 0x0D || function == 0x17) ? Data() : content
        let fields: [[UInt8]] = [
            [0x5A, 0xA5],
            [0x00],
            [0x40],   // 真机实测 wire 版本字节为 0x40（设备对 0x40 版本帧实锤回话）
            [function],
            be16(sn),
            be16(1),
            be16(1),
            be16(UInt16(payload.count)),
            [UInt8](payload),
        ]
        var sum = 0
        for field in fields {
            for byte in field { sum = (sum + Int(byte)) & 0xFFFF }
        }
        var all = fields
        all.append(be16(UInt16(sum)))
        var wire = Data()
        for (index, field) in all.enumerated() {
            if index == 8 && field.count > 4 {
                wire.append(contentsOf: field)
            } else if field.count <= 4 {
                wire.append(contentsOf: field.reversed())
            } else {
                wire.append(contentsOf: field)
            }
        }
        guard function != 0x00, let key, key.count >= 32,
              let encrypted = aes(encrypt: true, data: wire, key: key.prefix(16), iv: key.dropFirst(16).prefix(16)) else {
            return wire
        }
        return encrypted
    }

    /// 从缓冲头部取出一帧。明文帧头请求方向 A5 5A、应答方向 5A A5；加密帧必须凑齐 16 字节倍数才能解。
    /// 返回 nil 表示还要等后续通知。统一按 [UInt8] 处理：Data 从头部 removeFirst 后会转成绝对索引的
    /// slice 表示，再按 buffer[0] 取就越界闪退（b493 实锤）。
    static func takeFrame(_ raw: Data, key: Data?) -> (frame: Frame, consumed: Int)? {
        let buffer = [UInt8](raw)
        if buffer.count >= 13, buffer[0] == 0xA5 && buffer[1] == 0x5A || buffer[0] == 0x5A && buffer[1] == 0xA5 {
            let size = Int(UInt16(buffer[11]) | (UInt16(buffer[12]) << 8))
            let total = 15 + size
            guard size > 0, size <= 2048, buffer.count >= total else { return nil }
            if let frame = parseWire(Data(buffer[..<total])) { return (frame, total) }
        }
        guard let key, key.count >= 32 else { return nil }
        let aligned = buffer.count - (buffer.count % 16)
        guard aligned >= 16 else { return nil }
        var length = 16
        while length <= min(aligned, 512) {
            if let plain = aes(encrypt: false, data: Data(buffer[..<length]), key: key.prefix(16), iv: key.dropFirst(16).prefix(16)),
               plain.count >= 13 {
                if let frame = parseWire(plain) { return (frame, length) }
            }
            length += 16
        }
        return nil
    }

    /// 功能码 05 的内容是一串 TLV：2 字节头（低 6 位长度，高 10 位参数号），后面是值。
    static func parseParameters(_ content: Data) -> [Int: DLParam] {
        var params: [Int: DLParam] = [:]
        var offset = 0
        let bytes = [UInt8](content)
        while offset + 2 <= bytes.count {
            let header = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
            let id = Int(header >> 6) & 0x3FF
            let len = Int(header & 0x3F)
            offset += 2
            guard offset + len <= bytes.count else { break }
            var value = Data(bytes[offset..<(offset + len)])
            offset += len
            if value.count <= 4 { value.reverse() }
            params[id] = interpret(id: id, value: value)
        }
        return params
    }

    static func hexData(_ text: String) -> Data {
        let cleaned = text.filter { $0.isHexDigit }
        var data = Data()
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2, limitedBy: cleaned.endIndex) ?? cleaned.endIndex
            if next == cleaned.index(after: index) { break }
            if let byte = UInt8(cleaned[index..<next], radix: 16) { data.append(byte) }
            index = next
        }
        return data
    }

    static func ascii(_ data: Data) -> String {
        let text = String(data.compactMap { byte -> Character? in
            guard byte >= 32, byte < 127 else { return nil }
            return Character(UnicodeScalar(byte))
        })
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isDLAdvertisement(_ data: Data?) -> Bool {
        guard let data, data.count >= 6 else { return false }
        let mark: [UInt8] = Array("dlkjmk".utf8)
        let bytes = [UInt8](data)
        if bytes.starts(with: mark) { return true }
        if bytes.count > 2, Array(bytes.dropFirst(2)).starts(with: mark) { return true }
        return bytes.windows(ofCount: 6).contains { Array($0) == mark }
    }

    // MARK: 服务器（密钥协商）

    static func fetchLinkKey() async throws -> LinkMaterial {
        let data = try await post("Device/get_link_key", fields: [:])
        guard let kid = data["kid"] as? String, let key = data["key"] as? String, !kid.isEmpty, !key.isEmpty else {
            throw DLMeterError.server("服务器没有返回连接密钥")
        }
        return LinkMaterial(kid: kid, key: key)
    }

    static func fetchSharedKey(kid: String, pubkey: String) async throws -> Data {
        let data = try await post("Device/get_shared_key", fields: ["kid": kid, "pubkey": pubkey])
        guard let shared = data["shared"] as? String else {
            throw DLMeterError.server("服务器没有返回共享密钥")
        }
        let raw = hexData(shared)
        guard raw.count >= 32 else { throw DLMeterError.server("共享密钥长度不对") }
        return raw.prefix(32)
    }

    static func fetchDeviceSecret(name: String) async throws -> DeviceSecret {
        let data = try await post("Device/get_device_secret", fields: ["name": name])
        guard let addr = data["addr"] as? String, !addr.isEmpty else {
            throw DLMeterError.server("服务器没有返回设备地址")
        }
        return DeviceSecret(addr: addr)
    }

    static func checkDeviceUID(_ uid: String) async throws {
        _ = try await post("Device/check_device_uid", fields: ["uid": uid])
    }

    // MARK: - 内部

    private static func parseWire(_ data: Data) -> Frame? {
        guard data.count >= 15 else { return nil }
        let bytes = [UInt8](data)
        let little = bytes[0] == 0xA5 && bytes[1] == 0x5A
        let big = bytes[0] == 0x5A && bytes[1] == 0xA5
        guard little || big else { return nil }
        let function = bytes[4]
        let size = Int(UInt16(bytes[11]) | (UInt16(bytes[12]) << 8))
        let total = 15 + size
        guard bytes.count >= total else { return nil }
        var content = Data(bytes[13 ..< (13 + size)])
        if function != 0x05 && function != 0x06 && content.count <= 4 {
            content.reverse()
        }
        return Frame(function: function, content: content)
    }

    private static func interpret(id: Int, value: Data) -> DLParam {
        switch id {
        case 0x00, 0x02, 0x03:
            return .text(ascii(value))
        case 0x12:
            return .number(Double(unsigned(value)) / 10)
        case 0x13:
            return .number(Double(unsigned(value)) / 1000)
        case 0x14:
            return .number(Double(signed(value)) / 10)
        case 0x15, 0x16:
            return .number(Double(unsigned(value)) / 10)
        case 0x17:
            let raw = Int(value.first ?? 0)
            return .number(Double(raw > 127 ? raw - 256 : raw))
        case 0x24:
            return .number(Double(unsigned(value)) / 100)
        default:
            return .number(Double(unsigned(value)))
        }
    }

    private static func unsigned(_ data: Data) -> Int {
        data.reduce(0) { ($0 << 8) | Int($1) }
    }

    private static func signed(_ data: Data) -> Int {
        let raw = unsigned(data)
        let bits = data.count * 8
        guard bits > 0, bits < 31 else { return raw }
        let sign = 1 << (bits - 1)
        return raw >= sign ? raw - (1 << bits) : raw
    }

    private static func be16(_ value: UInt16) -> [UInt8] {
        [UInt8(value >> 8), UInt8(value & 0xFF)]
    }

    private static func aes(encrypt: Bool, data: Data, key: Data, iv: Data) -> Data? {
        guard key.count == 16, iv.count == 16, !data.isEmpty else { return nil }
        var input = data
        if encrypt {
            let extra = (16 - (input.count % 16)) % 16
            if extra > 0 { input.append(Data(repeating: 0, count: extra)) }
        }
        guard input.count % 16 == 0 else { return nil }
        var output = Data(count: input.count + 16)
        var moved = 0
        // 先取快照再进闭包：mutable 访问期间读 output.count 会触发独占访问冲突
        let outCount = output.count
        let status = input.withUnsafeBytes { inputBuf in
            output.withUnsafeMutableBytes { outputBuf in
                key.withUnsafeBytes { keyBuf in
                    iv.withUnsafeBytes { ivBuf in
                        CCCrypt(
                            encrypt ? CCOperation(kCCEncrypt) : CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(0),
                            keyBuf.baseAddress, key.count,
                            ivBuf.baseAddress,
                            inputBuf.baseAddress, input.count,
                            outputBuf.baseAddress, outCount,
                            &moved
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return output.prefix(moved)
    }

    private static func post(_ path: String, fields: [String: String]) async throws -> [String: Any] {
        guard let url = URL(string: apiBase + path) else { throw DLMeterError.server("地址无效") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        let token = Self.token
        if !token.isEmpty { request.setValue(token, forHTTPHeaderField: "token") }
        var body = ["appid": appID]
        for (key, value) in fields { body[key] = value }
        request.httpBody = body
            .map { key, value in
                "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value)"
            }
            .sorted()
            .joined(separator: "&")
            .data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw DLMeterError.server("服务器 \(http.statusCode)")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DLMeterError.server("服务器返回无法识别")
        }
        let code = json["code"] as? Int ?? 0
        guard code == 200 else {
            let message = (json["message"] as? String) ?? "服务器拒绝（\(code)）"
            throw DLMeterError.server(message)
        }
        return json["data"] as? [String: Any] ?? [:]
    }
}

enum DLParam {
    case number(Double)
    case text(String)

    var number: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    var text: String? {
        if case .text(let value) = self { return value }
        return nil
    }
}

enum DLMeterError: LocalizedError {
    case server(String)

    var errorDescription: String? {
        switch self {
        case .server(let text): return text
        }
    }
}

private extension Array where Element == UInt8 {
    func windows(ofCount count: Int) -> AnySequence<ArraySlice<UInt8>> {
        guard count > 0, self.count >= count else { return AnySequence([]) }
        return AnySequence((0...(self.count - count)).map { self[$0..<($0 + count)] })
    }
}
