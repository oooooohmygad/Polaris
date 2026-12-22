import Foundation
#if canImport(Darwin)
import Darwin
#endif
#if canImport(Network)
import Network
#endif

/// 投屏三场景自动续投的纯策略、持久化意图与轻量 10930 端口探活。
///
/// 覆盖三大真实场景与两个退出边界：
/// - 场景 1（人没离开、热点常驻、车机关机→开机）：不依赖 Wi-Fi 断联或滞后云端状态，用纯 TCP 10930 轻探活判断开机就绪；
/// - 场景 2（人走远超 90 秒 / App 重启）：超 90 秒停保活省电并持久化续投意图（4 小时有效），回来进 App 自动续投；
/// - 场景 3（车没关机、人短走开 <90 秒买水回来）：保留 90 秒短保活窗，锁屏揣兜回来 2～3 秒直接自动续投；
/// - 边界（车机按 Back 退主页）：断开 3 秒后轻探 10930 仍通畅则确认人为退出不抢屏；手动点停止则清除全部续投意图。
enum ProjectionResumePolicy {
    enum Mode: String, Codable, Equatable {
        case carPlay
        case nativeDashboard
    }

    struct Intent: Codable, Equatable {
        let mode: Mode
        let subnet: String
        let dashboardIP: String
        let savedAt: TimeInterval
        /// 续投时是否继续投极核仪表（向后兼容旧持久化数据：nil 视为 true）
        let castToZeeho: Bool?
        /// 车机热点 SSID（供后台自动续投恢复正确 Wi-Fi 预设，不被家里 Wi-Fi 覆盖）
        let ssid: String?

        init(
            mode: Mode,
            subnet: String,
            dashboardIP: String,
            savedAt: TimeInterval,
            castToZeeho: Bool? = nil,
            ssid: String? = nil
        ) {
            self.mode = mode
            self.subnet = subnet
            self.dashboardIP = dashboardIP
            self.savedAt = savedAt
            self.castToZeeho = castToZeeho
            self.ssid = ssid
        }
    }

    // MARK: - 时序参数（纯常量，供单元测试与双端状态机共享）

    /// 车机侧异常断流后旧会话约 10s 超时回收：至少等满 11s 再发完整投屏握手，防止撞卡死
    static let oldSessionCooldownSec: TimeInterval = 11.0
    /// 离车短保活宽限期（秒）：90s 内走回来不掏手机直接自动续投；超过 90s 停保活省电并靠持久化续投
    static let awayKeepAliveGraceSec: TimeInterval = 90.0
    /// 处于投屏状态且等待投屏核心必要条件（Wi-Fi / 车机开机 / 10930）恢复的最长等待时长（10 分钟）：
    /// 10 分钟内任一核心条件恢复就绪即在后台无感重启重连；超过 10 分钟仍等不到必要条件，则自动关闭投屏并释放保活省电。
    static let waitConditionsTimeoutSec: TimeInterval = 10.0 * 60.0
    /// 处于投屏状态（有新鲜续投意图）且手机已离开车机网段时的放宽窗口（与 10 分钟等待超时对齐）。
    static let awayKeepAliveWithIntentSec: TimeInterval = 10.0 * 60.0
    /// 车辆「关机(0) → 开机(1)」沿触发后台无感重启的最小防抖间隔（秒）。
    static let powerOnRestartDebounceSec: TimeInterval = 6.0
    /// 收到对端断开（peerExited / dashboardExit）后等待 3s 再轻探 10930，精准区分「车机关机」与「按 Back 退主页」
    static let peerExitVerifyDelaySec: TimeInterval = 3.0
    /// 车机输出静默判定（秒）：车机是「纯拉帧」端，正常投屏时持续请求帧。
    /// 断电后 TCP 常是半开状态（不发 FIN），此时唯一的跨协议死信号就是「不再拉帧」；
    /// 静默超过该值即去轻探 10930 复核，端口也不通才判定车机已关机/失联。
    static let dashboardSilenceSec: TimeInterval = 12.0
    /// 车机链路刚拉起、首帧尚未送达前的宽限（秒）：解码/协商慢时不误判车机关机。
    static let dashboardFirstFrameGraceSec: TimeInterval = 25.0
    /// 本机 CarPlay 出帧静默判定（秒）：AirPlay 屏幕流按变化出帧，满 10s 无帧先发关键帧请求探测存活，
    /// 探测后再静默 6s 仍无帧才判定本地会话失效并重启，避免红灯/静止地图/锁屏静态画面被误杀。
    static let carPlaySilenceSec: TimeInterval = 10.0
    static let carPlayKeyFrameProbeGraceSec: TimeInterval = 6.0
    /// 云端锁车/关机确认窗口（秒）：推流期间即使车机处于浅休眠（热点/10930/拉帧尚未彻底断电），
    /// 连续确认关机达到该时长即实锤车机已关机，立即停推流、收起灵动岛并转入跨会话保活守候。
    static let poweredOffConfirmSec: TimeInterval = 4.0
    /// 持久化投屏意图有效期（24 小时）：意图由「手动开始投屏」锚定、「手动停止」清除，
    /// 覆盖「今天投过、明早靠近车机还要接着投」的常用场景；超过 24h 视为放弃，避免隔久误触发
    static let intentMaxAgeSec: TimeInterval = 24.0 * 3600.0
    /// 极核 PXC 投屏公告服务端口
    static let defaultDashboardPort: UInt16 = 10930

    private static let intentStorageKey = "polaris.projection.resumeIntent.v1"

    /// 端口未就绪时的渐进探活间隔（只做纯 TCP SYN 连通检测，不发 PXC 协议包，绝不伤害启动中车机）
    static func probeIntervalSec(elapsedSinceDrop: TimeInterval) -> TimeInterval {
        if elapsedSinceDrop < 120 { return 5.0 }
        if elapsedSinceDrop < 600 { return 12.0 }
        return 20.0
    }

    /// 10930 端口就绪后等待的稳定期：刚从不通恢复（车机冷启动）等 3s；本就一直在线（人短走开回来）等 2s
    static func settleAfterPortReadySec(sawPortDown: Bool) -> TimeInterval {
        sawPortDown ? 3.0 : 2.0
    }

    /// 10930 已通但完整握手仍失败时的退避间隔（永不永久锁死，封顶 30s）
    static func handshakeRetryBackoffSec(attempt: Int) -> TimeInterval {
        let schedule: [TimeInterval] = [6.0, 10.0, 15.0, 20.0, 30.0]
        guard attempt >= 1 else { return 6.0 }
        return schedule[min(attempt - 1, schedule.count - 1)]
    }

    /// 判断是否已超过 90 秒短离车保活宽限期（仅当离网或后台车机持续不可达时停保活省电；前台守候车机开机不中断）
    static func shouldReleaseKeepAlive(
        awayElapsedSec: TimeInterval?,
        portDownElapsedSec: TimeInterval?,
        isAppActive: Bool,
        onDashboardSubnet: Bool = false,
        hasResumeIntent: Bool = false
    ) -> Bool {
        // 手机仍在车机 /24 网段 = 人还在车旁，只是车机关机了：必须继续守候、保持保活。
        // 过去这里在后台 90s 就释放保活，进程随即被 iOS 挂起，车机再开机时没有任何代码在跑，
        // 于是「关机→开机」永远不重连（真机反馈的核心现象）。
        if onDashboardSubnet {
            return false
        }
        let grace = hasResumeIntent
            ? max(awayKeepAliveGraceSec, awayKeepAliveWithIntentSec)
            : awayKeepAliveGraceSec
        if let away = awayElapsedSec, away >= grace {
            return true
        }
        if !isAppActive, let down = portDownElapsedSec, down >= grace {
            return true
        }
        return false
    }

    /// 车机输出是否已静默到需要复核（帧时间戳为 nil 表示本次链路还没送过帧，交给首帧宽限判断）。
    static func shouldProbeAfterSilence(
        secondsSinceLastFrame: TimeInterval?,
        sentAnyFrame: Bool
    ) -> Bool {
        guard let silence = secondsSinceLastFrame else { return false }
        return silence >= (sentAnyFrame ? dashboardSilenceSec : dashboardFirstFrameGraceSec)
    }

    /// 本机 CarPlay 是否已静默到需要重新拉起会话。
    static func shouldRestartCarPlay(
        secondsSinceLastFrame: TimeInterval?,
        hasVideo: Bool
    ) -> Bool {
        guard hasVideo, let silence = secondsSinceLastFrame else { return false }
        return silence >= carPlaySilenceSec
    }

    /// 静态画面防误杀两段式判定：
    /// 1) 静默 >= 10s 先请求一次关键帧探测存活；
    /// 2) 请求关键帧后再静默 >= 6s 仍无帧才判定本地会话僵死并重启。
    static func shouldProbeCarPlayKeyFrame(
        secondsSinceLastFrame: TimeInterval?,
        hasVideo: Bool,
        alreadyProbed: Bool
    ) -> Bool {
        guard hasVideo, !alreadyProbed, let silence = secondsSinceLastFrame else { return false }
        return silence >= carPlaySilenceSec
    }

    static func shouldRestartCarPlayAfterProbe(
        secondsSinceLastFrame: TimeInterval?,
        secondsSinceProbe: TimeInterval?,
        hasVideo: Bool
    ) -> Bool {
        guard hasVideo, let silence = secondsSinceLastFrame, let probeElapsed = secondsSinceProbe else { return false }
        return silence >= carPlaySilenceSec && probeElapsed >= carPlayKeyFrameProbeGraceSec
    }

    /// 推流期间是否结合云端开关机状态加速确认「车机已关机」：
    /// **铁律**：极核 PXC 为双向 TCP + 车机主动拉帧，只要车机仍在正常拉帧（`dashboardSilentSec < 3s`），
    /// 即使极核云端因同步延迟推来旧的 `lockStatus == 0`，也**绝不断开正在进行的投屏**！
    /// 仅当车辆静止（`isMoving == false`）且**真实链路已停帧 ≥ 3 秒**且云端同步为关机时，才提前确认关机。
    static func shouldStopForVehiclePowerOff(
        isPoweredOff: Bool,
        poweredOffElapsedSec: TimeInterval?,
        dashboardSilentSec: TimeInterval? = nil,
        isMoving: Bool = false
    ) -> Bool {
        guard isPoweredOff, !isMoving else { return false }
        guard let silent = dashboardSilentSec, silent >= 3.0 else { return false }
        return true
    }

    /// 车机重启自动续投前是否因云端锁车态暂缓发握手：
    /// 极核云端 `lockStatus` 在车机关机→再开机期间普遍存在几十秒级延迟，若以云端 `0` 阻断已经通过
    /// 本地 TCP `10930` 轻探活确认上线的车机，会导致「再开机不继续投屏」。
    /// 只要本次会话由用户手动开启了投屏、且本地 `10930` 端口已就绪（并走过稳定等待），即直接放行重连。
    static func shouldDeferAutoResumeForPowerOff(
        vehiclePowerStateRaw: Int,
        sawPortDown: Bool = false,
        isMoving: Bool = false
    ) -> Bool {
        false
    }

    /// 断连后的冷却时间：
    /// - 若已确认 10930 端口掉线（车机已关机/冷启动），车机旧会话已随断电清空，无需死等 11s，
    ///   端口恢复上线后走 3s 稳定等待即可直接重连；
    /// - 仅在端口从未掉线（仅流卡死/半开）时等 11s 旧会话超时回收。
    static func effectiveReconnectCooldownSec(sawPortDown: Bool, attempt: Int) -> TimeInterval {
        if attempt > 0 { return handshakeRetryBackoffSec(attempt: attempt) }
        return sawPortDown ? 0.0 : oldSessionCooldownSec
    }

    /// 提取 IPv4 的 /24 网段前缀（如 `"192.168.0."`），非合法点分 IPv4 返回空串
    static func subnetPrefix(_ ip: String) -> String {
        let parts = ip.split(separator: ".")
        guard parts.count == 4, parts.allSatisfy({ UInt8($0) != nil }) else { return "" }
        return "\(parts[0]).\(parts[1]).\(parts[2])."
    }

    /// 自动投屏 / 自动续投是否允许在「当前手机 Wi-Fi」上触发。
    ///
    /// 只有「手机正处在车机热点所在的 `/24` 网段」才算触发条件。
    /// 钥匙串里记过密码的任意网络（包括家里路由器）都不算车机热点——
    /// 过去把 `isOnSavedWiFi` 也计入，家里 Wi-Fi 若恰好与车机同网段就会误投。
    static func shouldAutoStartOnCurrentWiFi(localIPv4: String, dashboardIP: String) -> Bool {
        guard !localIPv4.isEmpty else { return false }
        let localPrefix = subnetPrefix(localIPv4)
        guard !localPrefix.isEmpty else { return false }
        return localPrefix == subnetPrefix(dashboardIP.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 是否允许把上次进程遗留的持久化投屏意图升级为本次冷启动自动续投。
    ///
    /// **铁律**：新打开 App 时，用户尚未点击「开始投屏」，绝不能私自用历史残留意图自动向车机投屏；
    /// 只有当用户显式打开了「连上车机 Wi-Fi 自动开始投屏」开关（`autoStartEnabled == true`）时，
    /// 才允许冷启动自动恢复。本次 App 运行期间手动点过「开始投屏」后的车机关机→再开机续投，
    /// 由内存态续投主管接管，不依赖跨重启意图。
    static func shouldArmPersistedAutoResume(
        hasPersistedIntent: Bool,
        autoStartEnabled: Bool = false
    ) -> Bool {
        hasPersistedIntent && autoStartEnabled
    }

    /// 灵动岛独立存活兜底的连续判定阈值（拍）：
    /// 探活连续 N 拍判定投屏已死才结束活动，Wi-Fi 短暂抖动不会误杀。
    static let islandDeadStreakThreshold = 2

    /// 灵动岛独立存活探活失败 N 拍后是否结束活动。
    static func shouldEndCastIsland(deadStreak: Int) -> Bool {
        deadStreak >= islandDeadStreakThreshold
    }

    /// 车辆从关机(0)切换回开机(1)沿时，若用户已点击开始投屏、本轮投屏期间确实先观测过关机(0)
    /// 且手机在车机网段内，触发「后台无感关闭再开启」的干净重连（防抖 6 秒，避免状态抖动连续打断）。
    /// - Parameter sawPowerOffDuringSession: 若为 false，说明该 `0 → 1` 沿是开投前遗留的旧 `0` 滞后补更新，必须忽略以防开投后闪断。
    static func shouldTriggerSilentRestartOnPowerOnEdge(
        previousEpoch: UInt64,
        currentEpoch: UInt64,
        isProjectionWanted: Bool,
        onDashboardSubnet: Bool,
        lastRestartAtUptime: TimeInterval,
        nowUptime: TimeInterval,
        sawPowerOffDuringSession: Bool = true,
        minIntervalSec: TimeInterval = powerOnRestartDebounceSec
    ) -> Bool {
        guard isProjectionWanted, onDashboardSubnet, sawPowerOffDuringSession, currentEpoch > previousEpoch else {
            return false
        }
        if lastRestartAtUptime > 0, nowUptime - lastRestartAtUptime < minIntervalSec {
            return false
        }
        return true
    }

    /// 维护「等待投屏必要条件恢复」的 10 分钟计时起点：
    /// 一旦真正出帧/健康推流则清零；条件缺失/断连时锚定首次进入等待的时刻。
    static func nextWaitStartedAt(
        currentWaitStartedAt: TimeInterval?,
        conditionsHealthy: Bool,
        nowUptime: TimeInterval
    ) -> TimeInterval? {
        if conditionsHealthy { return nil }
        return currentWaitStartedAt ?? nowUptime
    }

    /// 判断等待投屏必要条件（Wi-Fi / 车机开机 / 10930）是否已超过 10 分钟上限。
    static func shouldTimeoutWaitingConditions(
        waitStartedAtUptime: TimeInterval?,
        nowUptime: TimeInterval,
        timeoutSec: TimeInterval = waitConditionsTimeoutSec
    ) -> Bool {
        guard let started = waitStartedAtUptime else { return false }
        return nowUptime - started >= timeoutSec
    }

    /// 结合当前手机 Wi-Fi 地址与已配置目标地址，推导同网段有效车机 IP。
    /// - 若配置地址本身已在当前 Wi-Fi `/24` 网段内，保留配置地址（兼容非 `.1` 自定义车机 IP）；
    /// - 若配置地址在别的网段（如默认 `192.168.0.1` 而实际极核热点为 `192.168.49.x`），
    ///   绝不跨网段空探旧地址，自动回落为当前网段网关（如 `192.168.49.1`）。
    static func resolveDashboardIP(configuredIP: String, localIP: String, fallbackSubnet: String = "") -> String {
        let cleanedConfigured = configuredIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let configuredSubnet = subnetPrefix(cleanedConfigured)
        let liveSubnet = subnetPrefix(localIP)
        if !liveSubnet.isEmpty {
            if !configuredSubnet.isEmpty && configuredSubnet == liveSubnet {
                return cleanedConfigured
            }
            return liveSubnet + "1"
        }
        if !fallbackSubnet.isEmpty {
            if !configuredSubnet.isEmpty && configuredSubnet == fallbackSubnet {
                return cleanedConfigured
            }
            return fallbackSubnet + "1"
        }
        return cleanedConfigured
    }

    // MARK: - 持久化续投意图（场景 2：App 挂起/被杀重开仍记得上次投屏模式）

    static func saveIntent(
        mode: Mode,
        subnet: String,
        dashboardIP: String,
        castToZeeho: Bool? = nil,
        ssid: String? = nil,
        now: TimeInterval = Date().timeIntervalSince1970,
        defaults: UserDefaults = .standard
    ) {
        let cleanedIP = dashboardIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSubnet = subnet.isEmpty ? subnetPrefix(cleanedIP) : subnet
        guard !resolvedSubnet.isEmpty || !cleanedIP.isEmpty else { return }
        let cleanedSSID = ssid?.trimmingCharacters(in: .whitespacesAndNewlines)
        let intent = Intent(
            mode: mode,
            subnet: resolvedSubnet,
            dashboardIP: cleanedIP,
            savedAt: now,
            castToZeeho: castToZeeho,
            ssid: cleanedSSID?.isEmpty == true ? nil : cleanedSSID
        )
        if let data = try? JSONEncoder().encode(intent) {
            defaults.set(data, forKey: intentStorageKey)
        }
    }

    static func loadIntent(
        for mode: Mode? = nil,
        now: TimeInterval = Date().timeIntervalSince1970,
        defaults: UserDefaults = .standard
    ) -> Intent? {
        guard let data = defaults.data(forKey: intentStorageKey),
              let intent = try? JSONDecoder().decode(Intent.self, from: data) else {
            return nil
        }
        let age = now - intent.savedAt
        guard age >= -60, age <= intentMaxAgeSec else {
            defaults.removeObject(forKey: intentStorageKey)
            return nil
        }
        if let mode, intent.mode != mode {
            return nil
        }
        return intent
    }

    static func clearIntent(
        onlyIfMode mode: Mode? = nil,
        defaults: UserDefaults = .standard
    ) {
        if let mode,
           let data = defaults.data(forKey: intentStorageKey),
           let existing = try? JSONDecoder().decode(Intent.self, from: data),
           existing.mode != mode {
            return
        }
        defaults.removeObject(forKey: intentStorageKey)
    }

    // MARK: - 轻量 TCP 端口探活（POSIX IP_BOUND_IF 强绑 Wi-Fi en0，彻底绕过 VPN/蜂窝路由，不发送任何应用层握手包）

    struct PortProbeResult: Equatable, Sendable {
        let reachable: Bool
        let errnoCode: Int32
        let interfaceName: String?
        let detail: String
    }

    static func probeTCPPort(
        host: String,
        port: UInt16 = defaultDashboardPort,
        timeoutSec: TimeInterval = 1.5
    ) async -> Bool {
        await probeTCPPortDetailed(host: host, port: port, timeoutSec: timeoutSec).reachable
    }

    static func probeTCPPortDetailed(
        host: String,
        port: UInt16 = defaultDashboardPort,
        timeoutSec: TimeInterval = 1.5
    ) async -> PortProbeResult {
        let cleaned = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, port > 0 else {
            return PortProbeResult(reachable: false, errnoCode: EINVAL, interfaceName: nil, detail: "目标地址无效")
        }
        #if canImport(Darwin)
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = probeTCPPortPOSIXSync(host: cleaned, port: port, timeoutSec: max(0.3, timeoutSec))
                cont.resume(returning: result)
            }
        }
        #else
        return PortProbeResult(reachable: false, errnoCode: ENOTSUP, interfaceName: nil, detail: "当前平台不支持 POSIX 探活")
        #endif
    }

    #if canImport(Darwin)
    private struct LocalIPv4Interface {
        let name: String
        let index: UInt32
        let ip: String
        let addr: in_addr
    }

    /// 查找应绑定的局域网 Wi-Fi 网卡：优先与目标同 `/24` 的 `en0`，其次同 `/24` 的非 VPN/非蜂窝物理网卡，最后兜底 `en0`。
    private static func resolveProbeInterface(for targetIP: String) -> LocalIPv4Interface? {
        guard !targetIP.hasPrefix("127.") else { return nil }
        let targetSubnet = subnetPrefix(targetIP)
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let head = first else { return nil }
        defer { freeifaddrs(head) }

        var candidates: [LocalIPv4Interface] = []
        var cur: UnsafeMutablePointer<ifaddrs>? = head
        while let entry = cur {
            defer { cur = entry.pointee.ifa_next }
            let flags = entry.pointee.ifa_flags
            guard (flags & UInt32(IFF_UP)) != 0,
                  (flags & UInt32(IFF_LOOPBACK)) == 0,
                  let sa = entry.pointee.ifa_addr,
                  sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            // 排除 VPN 隧道 (utun/ipsec/ppp) 与蜂窝网卡 (pdp_ip)
            if name.hasPrefix("utun") || name.hasPrefix("pdp_ip") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") {
                continue
            }
            let addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var copy = addr
            guard inet_ntop(AF_INET, &copy, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let ipStr = String(cString: buf)
            let idx = if_nametoindex(name)
            guard idx != 0 else { continue }
            candidates.append(LocalIPv4Interface(name: name, index: idx, ip: ipStr, addr: addr))
        }
        if !targetSubnet.isEmpty {
            if let exactEn0 = candidates.first(where: { $0.name == "en0" && subnetPrefix($0.ip) == targetSubnet }) {
                return exactEn0
            }
            if let sameSubnet = candidates.first(where: { subnetPrefix($0.ip) == targetSubnet }) {
                return sameSubnet
            }
        }
        return candidates.first(where: { $0.name == "en0" })
    }

    private static func describeProbeErrno(_ code: Int32, port: UInt16) -> String {
        let sys = String(cString: strerror(code))
        switch code {
        case ECONNREFUSED:
            return "ECONNREFUSED(\(code)) 车机在线但 \(port) 投屏服务未监听"
        case ETIMEDOUT:
            return "ETIMEDOUT(\(code)) 超时无响应（车机关机或丢包）"
        case EHOSTUNREACH, ENETUNREACH, EHOSTDOWN:
            return "errno=\(code)(\(sys)) 热点路由/ARP 暂未就绪"
        case EPERM, EACCES:
            return "errno=\(code)(\(sys)) 本地网络权限受限"
        default:
            return "errno=\(code)(\(sys))"
        }
    }

    private static func probeTCPPortPOSIXSync(
        host: String,
        port: UInt16,
        timeoutSec: TimeInterval
    ) -> PortProbeResult {
        var remote = sockaddr_in()
        remote.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        remote.sin_family = sa_family_t(AF_INET)
        remote.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &remote.sin_addr) == 1 else {
            return PortProbeResult(reachable: false, errnoCode: EINVAL, interfaceName: nil, detail: "非合法 IPv4: \(host)")
        }

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            let err = errno
            return PortProbeResult(reachable: false, errnoCode: err, interfaceName: nil, detail: describeProbeErrno(err, port: port))
        }
        defer { Darwin.close(fd) }

        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        let boundIf = resolveProbeInterface(for: host)
        if let boundIf {
            var idx = boundIf.index
            _ = setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &idx, socklen_t(MemoryLayout<UInt32>.size))
            var local = sockaddr_in()
            local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            local.sin_family = sa_family_t(AF_INET)
            local.sin_port = 0
            local.sin_addr = boundIf.addr
            _ = withUnsafePointer(to: &local) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        let rc = withUnsafePointer(to: &remote) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc == 0 {
            return PortProbeResult(reachable: true, errnoCode: 0, interfaceName: boundIf?.name, detail: "已连通")
        }
        let initialErr = errno
        guard initialErr == EINPROGRESS else {
            return PortProbeResult(
                reachable: false,
                errnoCode: initialErr,
                interfaceName: boundIf?.name,
                detail: describeProbeErrno(initialErr, port: port)
            )
        }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let deadline = ProcessInfo.processInfo.systemUptime + timeoutSec
        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 {
                return PortProbeResult(
                    reachable: false,
                    errnoCode: ETIMEDOUT,
                    interfaceName: boundIf?.name,
                    detail: describeProbeErrno(ETIMEDOUT, port: port)
                )
            }
            let waitMs = Int32(max(1, min(200, (remaining * 1000.0).rounded())))
            let prc = Darwin.poll(&pfd, 1, waitMs)
            if prc > 0 {
                var soErr: Int32 = 0
                var errLen = socklen_t(MemoryLayout<Int32>.size)
                if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &errLen) != 0 {
                    let err = errno
                    return PortProbeResult(reachable: false, errnoCode: err, interfaceName: boundIf?.name, detail: describeProbeErrno(err, port: port))
                }
                if soErr == 0 {
                    return PortProbeResult(reachable: true, errnoCode: 0, interfaceName: boundIf?.name, detail: "已连通")
                }
                return PortProbeResult(reachable: false, errnoCode: soErr, interfaceName: boundIf?.name, detail: describeProbeErrno(soErr, port: port))
            } else if prc < 0 && errno != EINTR {
                let err = errno
                return PortProbeResult(reachable: false, errnoCode: err, interfaceName: boundIf?.name, detail: describeProbeErrno(err, port: port))
            }
        }
    }
    #endif
}
