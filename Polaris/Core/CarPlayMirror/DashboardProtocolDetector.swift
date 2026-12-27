import Foundation

/// 仪表协议自动探测。
///
/// 目标：用户选「自动适配」后，不依赖手选车型，App 自己判断这块车机说的是哪种协议，
/// 然后用对应族协商出真实面板尺寸并开始投屏。
///
/// 探测策略（按「先便宜后昂贵、先高频后低频」排序）：
/// 1. **PXC**：先向 10930 发 `0x70000010` 探测，收到 `0x70000011` 即判定。
///    极核、台铃 4.3、春风、本田部分、豪爵、无极、钱江、升仕、贝纳利、赛科龙、五羊本田都走这一族。
/// 2. **EYLink**：连 11111 读首包，`4F 4B`(OK) 或 `AA BB CC`/`TP` 即判定。
///    张雪、凯越 800X 硬汉 / 450RR 系。
/// 3. **Yunmo**：连 8200 发 `0xB0[1,0,1]` + `0xA0[6]`，收到 `FE FE FE FE` 帧头即判定。
///    凯越 625X、莫里尼 X-Cape。
/// 4. **Erya**：与 EYLink 同族帧头但端口不同，用 OK 包尺寸范围区分。
/// 5. **Kove24**：连端口发心跳 `02 01 00 00 00 00`，回 `EE FD` 即判定。
/// 6. **首驱**：控制帧 16 字节头，复用 PXC 探测体但走 10710/10920。
/// 7. **台铃 7 寸**：反向连接，只能被动监听 15456/15457/17818，无法主动探测。
///
/// 探测只做「识别 + 取尺寸」，真正的投屏由各族 session 负责。
struct DashboardProtocolDetector {
    /// 探测结果
    struct Detection {
        let family: InstrumentDisplayCatalog.ProtocolFamily
        let host: String
        let port: UInt16
        /// 仪表回报的真实面板尺寸（探测阶段拿到就填）
        let panelWidth: Int?
        let panelHeight: Int?
        /// 人类可读证据，写日志用
        let evidence: String
    }

    /// 候选网关：仪表热点常见的 `.1`
    static let candidateGateways = [
        "192.168.0.1", "192.168.1.1", "192.168.4.1",
        "192.168.13.1", "192.168.43.1", "192.168.49.1",
        "192.168.169.1", "192.168.137.1", "192.168.222.1",
    ]

    /// 各协议族的探测端口（按族顺序）
    private static let probes: [(family: InstrumentDisplayCatalog.ProtocolFamily, port: UInt16)] = [
        (.pxc, 10930),
        (.niuTCP, NiuMirrorProtocol.port),
        (.eyLink, 11111),
        (.yunmo, 8200),
        (.erya, 11111),
        (.kove24, 11111),
        (.shouqu, 10710),
        (.shouqu, 10920),
    ]

    /// 探测指定主机。按族顺序尝试，第一个握手成功的即为结果。
    static func detect(host: String, timeout: TimeInterval = 1.2) -> Detection? {
        for probe in probes {
            guard let detection = try? probeOnce(family: probe.family, host: host,
                                                 port: probe.port, timeout: timeout) else { continue }
            return detection
        }
        return nil
    }

    /// 在候选网关里扫描，返回第一个探测成功的。
    static func detectAnyGateway(timeout: TimeInterval = 1.2,
                                 shouldStop: () -> Bool = { false }) -> Detection? {
        for host in candidateGateways {
            if shouldStop() { return nil }
            if let hit = detect(host: host, timeout: timeout) { return hit }
        }
        return nil
    }

    // MARK: - 单族探测

    private static func probeOnce(family: InstrumentDisplayCatalog.ProtocolFamily,
                                 host: String, port: UInt16,
                                 timeout: TimeInterval) throws -> Detection {
        switch family {
        case .pxc, .easyConn:
            return try probePXC(host: host, port: port, timeout: timeout, family: family)
        case .niuTCP:
            return try probeNIU(host: host, port: port, timeout: timeout)
        case .eyLink, .erya:
            return try probeEYLinkFamily(host: host, port: port, timeout: timeout, family: family)
        case .yunmo:
            return try probeYunmo(host: host, port: port, timeout: timeout)
        case .kove24:
            return try probeKove24(host: host, port: port, timeout: timeout)
        case .shouqu:
            return try probeShouqu(host: host, port: port, timeout: timeout)
        case .tailingSeven, .thinkerRide, .ninebotUDP:
            // 反向连接 / 需蓝牙配对 / 走另一条投屏链路，无法在此主动探测
            throw DetectionError.unsupported
        }
    }

    /// PXC：发 `0x70000010` 探测体，等 `0x70000011` 且 status == true。
    private static func probePXC(host: String, port: UInt16, timeout: TimeInterval,
                                 family: InstrumentDisplayCatalog.ProtocolFamily) throws -> Detection {
        let fd = try BSDSocket.connect(host: host, port: port, timeout: timeout)
        defer { Darwin.close(fd) }

        let body = try JSONSerialization.data(withJSONObject: [
            "phoneType": "iOS",
            "packageName": Bundle.main.bundleIdentifier ?? "com.polaris.app",
        ])
        var frame = Data()
        MotorcycleWire.appendLE(UInt32(0x7000_0010), to: &frame)
        MotorcycleWire.appendLE(UInt32(body.count), to: &frame)
        frame.append(body)
        try BSDSocket.write(fd: fd, data: frame)

        let header = try BSDSocket.read(fd: fd, count: 8, timeout: timeout)
        let command = MotorcycleWire.readLE(header, 0, UInt32.self)
        guard command == 0x7000_0011 else { throw DetectionError.noMatch }
        let length = Int(MotorcycleWire.readLE(header, 4, UInt32.self))
        guard length > 0, length <= 4096 else { throw DetectionError.noMatch }
        let payload = try BSDSocket.read(fd: fd, count: length, timeout: timeout)
        let status = String(data: payload, encoding: .utf8) ?? ""

        // 面板尺寸在后续媒体配置里才给，探测阶段只确认协议
        return Detection(family: family, host: host, port: port,
                         panelWidth: nil, panelHeight: nil,
                         evidence: "PXC 0x70000011 \(status.prefix(80))")
    }

    /// 小牛 TCP 11119：发送 `05 09` 握手帧，收到有效 `5A A5 ... 06 xx ... 96` 回包即判定。
    private static func probeNIU(host: String, port: UInt16, timeout: TimeInterval) throws -> Detection {
        let fd = try BSDSocket.connect(host: host, port: port, timeout: timeout)
        defer { Darwin.close(fd) }
        try BSDSocket.write(fd: fd, data: NiuMirrorProtocol.handshakeFrame)
        let header = try BSDSocket.read(fd: fd, count: 4, timeout: timeout)
        let h = [UInt8](header)
        guard h.count == 4, h[0] == 0x5A, h[1] == 0xA5 else { throw DetectionError.noMatch }
        let length = (Int(h[2]) << 8) | Int(h[3])
        guard length >= 3, length <= NiuMirrorProtocol.maxReplyLength else { throw DetectionError.noMatch }
        let payload = try BSDSocket.read(fd: fd, count: length, timeout: timeout)
        guard let reply = NiuMirrorProtocol.parseReply(header: header, payload: payload) else {
            throw DetectionError.noMatch
        }
        return Detection(family: .niuTCP, host: host, port: port,
                         panelWidth: nil, panelHeight: nil,
                         evidence: "小牛 TCP 11119 \(reply)")
    }

    /// EYLink / Erya：读首包判断 OK(4F 4B) 或 AA BB CC / TP。
    private static func probeEYLinkFamily(host: String, port: UInt16, timeout: TimeInterval,
                                          family: InstrumentDisplayCatalog.ProtocolFamily) throws -> Detection {
        let fd = try BSDSocket.connect(host: host, port: port, timeout: timeout)
        defer { Darwin.close(fd) }

        let head = try BSDSocket.read(fd: fd, count: 2, timeout: timeout)
        let bytes = [UInt8](head)
        guard bytes.count >= 2 else { throw DetectionError.noMatch }

        if bytes[0] == 0x4F, bytes[1] == 0x4B {
            // OK 包：后面跟参数；EYLink 与 Erya 的字段位置不同，按尺寸范围区分
            let body = try BSDSocket.read(fd: fd, count: 11, timeout: timeout)
            let erya = EryaSession.parameters(fromOKPayload: body)
            let ey = EYLinkProtocol.negotiated(fromOKPayload: body)
            // Erya 的宽度上限 2560 且为 (u16+1)&~1；EYLink 直接取 u16
            if let erya, erya.width >= 448, erya.height >= 272 {
                // 两者都能解析时，优先按端口族判断
                let chosen = family == .erya ? erya : nil
                if chosen != nil {
                    return Detection(family: .erya, host: host, port: port,
                                     panelWidth: erya.width, panelHeight: erya.height,
                                     evidence: "Erya OK \(erya.width)×\(erya.height)")
                }
            }
            if let ey {
                return Detection(family: .eyLink, host: host, port: port,
                                 panelWidth: ey.width, panelHeight: ey.height,
                                 evidence: "EYLink OK \(ey.width)×\(ey.height) @\(ey.fps)")
            }
            return Detection(family: family, host: host, port: port,
                             panelWidth: nil, panelHeight: nil, evidence: "OK 包（参数未解析）")
        }

        if bytes[0] == 0xAA, bytes[1] == 0xBB {
            return Detection(family: family, host: host, port: port,
                             panelWidth: nil, panelHeight: nil, evidence: "AA BB CC 帧头")
        }
        if bytes[0] == 0x54, bytes[1] == 0x50 {
            return Detection(family: family, host: host, port: port,
                             panelWidth: nil, panelHeight: nil, evidence: "TP 帧头")
        }
        throw DetectionError.noMatch
    }

    /// Yunmo：发 0xB0 + 0xA0[6]，等 FE FE FE FE 帧头，尝试解析尺寸。
    private static func probeYunmo(host: String, port: UInt16, timeout: TimeInterval) throws -> Detection {
        let fd = try BSDSocket.connect(host: host, port: port, timeout: timeout)
        defer { Darwin.close(fd) }

        try BSDSocket.write(fd: fd, data: YunmoSession.simple(0xB0, Data([1, 0, 1])))
        try BSDSocket.write(fd: fd, data: YunmoSession.simple(0xA0, Data([6])))

        // 滑窗找 FE×4
        var window = [UInt8](try BSDSocket.read(fd: fd, count: 8, timeout: timeout))
        var slips = 0
        while !(window.prefix(4).allSatisfy { $0 == 254 } && window[4] != 254) {
            guard slips < 256 else { throw DetectionError.noMatch }
            window.removeFirst()
            window.append(try BSDSocket.read(fd: fd, count: 1, timeout: timeout)[0])
            slips += 1
        }
        let h = Array(window[4..<8])
        let length = Int(h[1]) << 8 | Int(h[2])
        guard length <= 10_240 else { throw DetectionError.noMatch }
        let body = try BSDSocket.read(fd: fd, count: length, timeout: timeout)
        let size = YunmoSession.dimensions(body)
        return Detection(family: .yunmo, host: host, port: port,
                         panelWidth: size?.width, panelHeight: size?.height,
                         evidence: "Yunmo 0x\(String(format: "%02x", h[0])) \(size.map { "\($0.width)×\($0.height)" } ?? "尺寸未知")")
    }

    /// Kove24：发心跳，等 EE FD。
    private static func probeKove24(host: String, port: UInt16, timeout: TimeInterval) throws -> Detection {
        let fd = try BSDSocket.connect(host: host, port: port, timeout: timeout)
        defer { Darwin.close(fd) }
        try BSDSocket.write(fd: fd, data: Kove24Session.heartbeat)
        let head = try BSDSocket.read(fd: fd, count: 2, timeout: timeout)
        let bytes = [UInt8](head)
        guard bytes.count >= 2, bytes[0] == 0xEE, bytes[1] == 0xFD else { throw DetectionError.noMatch }
        return Detection(family: .kove24, host: host, port: port,
                         panelWidth: nil, panelHeight: nil, evidence: "Kove24 EE FD")
    }

    /// 首驱：16 字节控制头，命令 0x70000010。
    private static func probeShouqu(host: String, port: UInt16, timeout: TimeInterval) throws -> Detection {
        let fd = try BSDSocket.connect(host: host, port: port, timeout: timeout)
        defer { Darwin.close(fd) }
        let body = try JSONSerialization.data(withJSONObject: [
            "phoneType": "iOS",
            "packageName": Bundle.main.bundleIdentifier ?? "com.polaris.app",
        ])
        try BSDSocket.write(fd: fd, data: ShouquWire.control(0x7000_0010, payload: body))
        let header = try BSDSocket.read(fd: fd, count: 16, timeout: timeout)
        let command = MotorcycleWire.readLE(header, 0, UInt32.self)
        guard command == 0x7000_0011 else { throw DetectionError.noMatch }
        return Detection(family: .shouqu, host: host, port: port,
                         panelWidth: nil, panelHeight: nil, evidence: "首驱 0x70000011")
    }

    enum DetectionError: Error {
        case noMatch
        case unsupported
    }
}
