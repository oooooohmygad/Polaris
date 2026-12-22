import Foundation
import Network
#if canImport(Darwin)
import Darwin
#endif

/// 路由消息常量：C 头文件里的宏在 Swift 未导出，按 route.h 数值定义。
private let cpRTMGet: UInt8 = 2
private let cpRTFGateway: Int32 = 0x2
private let cpRTADst: Int32 = 0x1
private let cpRTAGateway: Int32 = 0x2

/// rt_msghdr / rt_metrics 的 Swift 等价布局（64 位 Darwin，成员为 u_long）。
private struct CPRTMetricsStub {
    var locks: UInt64 = 0
    var mtu: UInt64 = 0
    var hopcount: UInt64 = 0
    var expire: UInt64 = 0
    var recvpipe: UInt64 = 0
    var sendpipe: UInt64 = 0
    var ssthresh: UInt64 = 0
    var rtt: UInt64 = 0
    var rttvar: UInt64 = 0
    var pksent: UInt64 = 0
    var state: UInt64 = 0
    var filler0: UInt64 = 0
    var filler1: UInt64 = 0
    var filler2: UInt64 = 0
}

private struct CPRTMsgHdrStub {
    var msglen: UInt16 = 0
    var version: UInt8 = 0
    var type: UInt8 = 0
    var index: UInt16 = 0
    var pad: UInt16 = 0
    var flags: Int32 = 0
    var addrs: Int32 = 0
    var pid: Int32 = 0
    var seq: Int32 = 0
    var errno: Int32 = 0
    var use: Int32 = 0
    var inits: UInt64 = 0
    var rmx: CPRTMetricsStub = CPRTMetricsStub()
}

/// 投屏预检与诊断：启动前逐项检查，失败给出行内原因；
/// 另提供 CoreAccessories 传输探针（不启动 CarPlay，仅验证私有桥可用）。
enum CPMirrorDiagnostics {

    struct CheckResult: Identifiable, Equatable {
        let id = UUID()
        let name: String
        let passed: Bool
        let detail: String
        /// 仅提示（不阻止启动），例如仪表未开投屏页
        let warning: Bool
    }

    // MARK: - 预检

    /// 逐项检查并等待全部完成（总超时约 5 秒）。
    static func preflight(dashboardIP: String, includeDashboard: Bool = true) async -> [CheckResult] {
        async let identity = checkIdentity()
        async let wifi = checkWiFi()
        async let local = checkLocalIP()
        if includeDashboard {
            async let dashboard = checkDashboard(dashboardIP)
            return await [identity, wifi, local, dashboard]
        }
        return await [identity, wifi, local]
    }

    /// 配件身份：直接走 load()——Keychain / 内置资源 / IdentityImport 暂存目录
    /// 都会被尝试导入，报错信息来自真实失败原因（缺失 / 不完整 / 不配对），
    /// 并附带构建号与各来源状态，便于区分「装的包没有内置身份」和「导入失败」。
    static func checkIdentity() async -> CheckResult {
        do {
            _ = try CPAccessoryIdentity.load()
            return CheckResult(name: "配件身份", passed: true, detail: "证书链与私钥配对自检通过", warning: false)
        } catch {
            return CheckResult(name: "配件身份", passed: false,
                               detail: error.localizedDescription + "\n" + CPAccessoryIdentity.diagnosticSummary(),
                               warning: false)
        }
    }

    /// Wi-Fi：真正决定投屏成败的是本机 IP（连上热点即可），SSID 读取在 iOS 13+ 需要
    /// 定位权限，拿不到只影响显示，不再作为失败项。
    static func checkWiFi() async -> CheckResult {
        if let address = localIPv4() {
            let ssid = MirrorStore.currentSSIDSnapshot()
            if let ssid, !ssid.isEmpty {
                return CheckResult(name: "Wi-Fi 连接", passed: true, detail: "已连接 \(ssid)", warning: false)
            }
            return CheckResult(name: "Wi-Fi 连接", passed: true,
                detail: "已连接 Wi-Fi（本机 \(address)）。SSID 需定位权限才可自动读取，未读到时请手填名称。",
                warning: false)
        }
        return CheckResult(name: "Wi-Fi 连接", passed: false,
            detail: CPUserFacing.wifiMissing,
            warning: false)
    }

    /// 本机 IP：en0 是否拿到 IPv4（CarPlay StartSession 与 PXC 回连都需要）。
    static func checkLocalIP() async -> CheckResult {
        if let address = localIPv4() {
            return CheckResult(name: "本机地址", passed: true, detail: "en0 = \(address)", warning: false)
        }
        return CheckResult(name: "本机地址", passed: false,
                           detail: CPUserFacing.noLocalIP, warning: false)
    }

    /// 仪表可达性：尝试连 10930 公告端口（仪表须已打开投屏页）。
    /// 失败仅提示不阻断——可以先启动投屏再开仪表。
    static func checkDashboard(_ ip: String) async -> CheckResult {
        guard !ip.isEmpty else {
            return CheckResult(name: "仪表可达", passed: false, detail: "未填写仪表 IP", warning: false)
        }
        let reachable = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let connection = NWConnection(host: NWEndpoint.Host(ip),
                                          port: NWEndpoint.Port(rawValue: 10930)!,
                                          using: .tcp)
            let box = NSLock()
            var finished = false
            func finish(_ value: Bool) {
                box.lock()
                let already = finished
                finished = true
                box.unlock()
                if !already { cont.resume(returning: value) }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true); connection.cancel()
                case .failed, .cancelled: finish(false)
                default: break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                finish(false)
                connection.cancel()
            }
        }
        if reachable {
            return CheckResult(name: "仪表可达", passed: true, detail: "\(ip):10930 可连接（投屏页已开启）", warning: false)
        }
        return CheckResult(name: "仪表可达", passed: false,
            detail: CPUserFacing.dashboardNotReady(ip),
            warning: true)
    }

    // MARK: - CoreAccessories 传输探针

    /// 当前默认 IPv4 网关：直接读内核路由表（NET_RT_DUMP），不需要定位/本地网络权限。
    /// 连上仪表热点时网关就是仪表本体，「网关即车机」作为地址候选；失败回 nil。
    static func defaultGatewayIPv4() -> String? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_DUMP, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 6, &buffer, &length, nil, 0) == 0 else { return nil }

        let headerSize = MemoryLayout<CPRTMsgHdrStub>.size
        let wifiIndex = if_nametoindex("en0")
        guard wifiIndex != 0 else { return nil }
        var gateway: String?
        buffer.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var offset = 0
            while offset + headerSize <= length {
                let msgLen = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard msgLen >= headerSize, offset + msgLen <= length else { break }
                let msgType = raw.load(fromByteOffset: offset + 3, as: UInt8.self)
                let base = offset
                offset += msgLen
                let index = raw.loadUnaligned(fromByteOffset: base + 4, as: UInt16.self)
                guard msgType == cpRTMGet, UInt32(index) == wifiIndex else { continue }
                let rtmFlags = raw.loadUnaligned(fromByteOffset: base + 8, as: Int32.self)
                let rtmAddrs = raw.loadUnaligned(fromByteOffset: base + 12, as: Int32.self)
                // 只认「默认路由 + 网关型路由」：dst=0.0.0.0 且带网关标志
                guard rtmFlags & cpRTFGateway != 0,
                      rtmAddrs & cpRTADst != 0, rtmAddrs & cpRTAGateway != 0 else { continue }
                // sockaddr 区按 rtm_addrs 位序排列（DST→GATEWAY→NETMASK→…），每项 4 字节对齐
                var dst = ""
                var gw = ""
                var saOffset = base + headerSize
                for bit in 0..<8 {
                    guard saOffset + 2 <= base + msgLen else { break }
                    let mask = Int32(1) << bit
                    if rtmAddrs & mask != 0 {
                        let saLen = Int(raw[saOffset])
                        let family = Int(raw[saOffset + 1])
                        let text: String?
                        if saLen >= 8, family == AF_INET, saOffset + saLen <= base + msgLen {
                            text = "\(raw[saOffset + 4]).\(raw[saOffset + 5]).\(raw[saOffset + 6]).\(raw[saOffset + 7])"
                        } else {
                            text = ""
                        }
                        if mask == cpRTADst { dst = text ?? "" }
                        if mask == cpRTAGateway { gw = text ?? "" }
                        saOffset += max(4, (saLen + 3) & ~3)
                    }
                }
                if dst == "0.0.0.0", gw.contains(".") {
                    gateway = gw
                    break
                }
            }
        }
        return gateway
    }

    /// 先使用 Wi-Fi 的默认网关。无网关时，以当前子网的第一个可用地址作为候选。
    static func liveDashboardHost() -> String? {
        guard let wifi = wifiIPv4Configuration() else { return nil }
        if let gw = defaultGatewayIPv4(),
           wifi.canReach(gw) {
            return gw
        }
        return wifi.firstUsableHost
    }

    /// 只发布/销毁 iAP2 endpoint，验证私有桥在本机签名与系统版本下是否可用。
    static func transportProbe() async -> String {
        let transport = CPDirectAccessoryTransport()
        do {
            try transport.start(withIdentifier: CPDeviceID.persistent() + "-probe", transportType: 2)
            // 短暂保活，观察是否有异常（框架在主 run loop 上回调）
            try await Task.sleep(nanoseconds: 1_200_000_000)
            transport.stop()
            MirrorLogStore.append("传输探针：成功创建并销毁 protocol-4 iAP2 endpoint")
            return "探针通过：CoreAccessories 已成功发布 iAP2 endpoint（私有桥可用）"
        } catch {
            transport.stop()
            let reason = error.localizedDescription
            MirrorLogStore.append("传输探针失败：\(reason)")
            return "探针失败：\(reason)"
        }
    }

    // MARK: - 工具

    static func localIPv4() -> String? { wifiIPv4Configuration()?.address }

    struct WiFiIPv4Configuration {
        let address: String
        let netmask: UInt32

        private var network: UInt32? { CPMirrorDiagnostics.ipv4Number(address).map { $0 & netmask } }

        func canReach(_ host: String) -> Bool {
            guard let ip = CPMirrorDiagnostics.ipv4Number(host), let network else { return false }
            return host != address && ip != network && ip != (network | ~netmask) && (ip & netmask) == network
        }

        var firstUsableHost: String? {
            guard let network, netmask != .max else { return nil }
            let host = network &+ 1
            let candidate = [24, 16, 8, 0].map { String((host >> $0) & 255) }.joined(separator: ".")
            return canReach(candidate) ? candidate : nil
        }
    }

    static func ipv4Number(_ address: String) -> UInt32? {
        let parts = address.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { UInt8($0) }
        guard parts.count == 4, numbers.count == 4 else { return nil }
        return numbers.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    static func wifiIPv4Configuration() -> WiFiIPv4Configuration? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ptr = cursor {
            let interface = ptr.pointee
            if let sa = interface.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if name == "en0", let mask = interface.ifa_netmask {
                    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count),
                                   nil, 0, NI_NUMERICHOST) == 0 {
                        let ip = String(cString: host)
                        // 链路本地地址不能给 iOS 回连；瞬时无 IPv4 时不要用它冒充「换网」
                        if !ip.hasPrefix("169.254."), ip != "0.0.0.0" {
                            let netmask = UnsafeRawPointer(mask).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr.s_addr
                            return WiFiIPv4Configuration(address: ip, netmask: UInt32(bigEndian: netmask))
                        }
                    }
                }
            }
            cursor = interface.ifa_next != nil ? ptr.pointee.ifa_next : nil
        }
        return nil
    }
}

/// 投屏/CarPlay 错误改成用户能看懂的一句，原始日志仍写文件。
enum CPUserFacing {
    static let wifiMissing = "手机还没连上 Wi-Fi。家里路由器或仪表热点都可以，连上后在本页填写该网络的名称和密码。"
    static let noLocalIP = "还没拿到本机 Wi-Fi 地址。请确认已加入家里 Wi-Fi 或仪表热点，并允许本 App 使用本地网络。"

    static func onDashboardSubnet(_ dashboardIP: String) -> Bool {
        CPMirrorDiagnostics.wifiIPv4Configuration()?.canReach(dashboardIP) == true
    }
    static func dashboardNotReady(_ ip: String) -> String {
        "仪表 \(ip) 还没进入投屏等待页。请在车机打开「手机互联/投屏」，并把官方「极核」App 从后台划掉。"
    }

    static func explain(_ raw: String) -> String {
        let text = raw
        if text.contains("10930") || text.contains("未响应投屏探测") || text.contains("投屏页")
            || text.contains("仪表还没") {
            return dashboardNotReady("网关")
        }
        if text.localizedCaseInsensitiveContains("already in use")
            || text.contains("占用") || text.contains("抢屏") {
            return "投屏端口被占用。请划掉「极核」官方 App 和其他投屏软件后再启动。"
        }
        if text.contains("Wi-Fi 已断开") || text.contains("网段不可达") {
            return "已离开仪表网段，仪表投屏已停止。本机 CarPlay 可继续。回到车机热点后再打开「投到极核仪表」。"
        }
        if text.contains("未连接 Wi-Fi") || (text.contains("未获取到") && text.contains("IP"))
            || text.contains("没有 Wi-Fi IP") {
            return noLocalIP
        }
        if text.contains("配件身份") || text.contains("证书") || text.contains("私钥")
            || text.contains("IdentityImport") {
            return "缺少 CarPlay 配件身份。把身份三件套放到「文件」App 的 JiheDrive/IdentityImport/。"
        }
        if text.contains("0x4301") || text.contains("控制连接") || text.contains("引导未成功")
            || text.contains("本地网络") {
            return "本机 CarPlay 还没回连成功。请核对 Wi-Fi 名称和密码与当前网络完全一致，并允许本 App 使用本地网络。"
        }
        if text.contains("后台没有保活") || text.contains("系统会挂起") {
            return "系统把 App 挂起了，已停止 CarPlay 和仪表投屏。可打开后台画中画或保持屏幕常亮后再启动。"
        }
        if text.contains("Wi-Fi 已断开") {
            return "Wi-Fi 已断开，已自动停止 CarPlay。连上网络后可再点启动。"
        }
        if text.contains("Wi-Fi 已切换") {
            return "Wi-Fi 已切换，原来的 CarPlay 会话失效，已自动停止。连上要用的网络后可再点启动。"
        }
        if text.contains("连接异常，已自动停止") {
            return "CarPlay 没有恢复画面，已自动停止。可再点启动。"
        }
        if text.contains("自动重连未恢复") {
            return "CarPlay 被系统中断（常见于锁屏收回），自动重连没有恢复，已停止投屏和本机 CarPlay。请再点启动。"
        }
        if text.contains("会话已中断") || text.contains("正在自动重连") {
            return "CarPlay 被系统收回（常见于锁屏），正在自动重连。两次仍无画面会停止投屏和本机 CarPlay。"
        }
        if text.contains("媒体会话未就绪") {
            return "仪表媒体通道没就绪。请退出官方投屏再重新打开，或重启仪表后重试。"
        }
        if text.contains("接收端失败") || text.contains("本地接收端") {
            return "本机 CarPlay 接收失败，已停止投屏。请划掉官方 App 后重试；仍失败可打开调试日志导出。"
        }
        return text
    }
}
