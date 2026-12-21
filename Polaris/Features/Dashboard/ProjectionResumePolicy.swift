import Foundation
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
    /// 处于投屏状态（有新鲜续投意图）且手机已离开车机网段时的放宽窗口（秒）。
    /// 「车机关机 → 手机掉出热点 → 车机再开机」是用户的核心场景，间隔常超过 90s；
    /// 若 90s 就停保活，进程被 iOS 挂起，车机开机时没有任何代码在跑 → 不重连。
    /// 这里放宽到 15 分钟（约 0.3% 电量）覆盖该场景，超过窗口再按省电规则释放。
    static let awayKeepAliveWithIntentSec: TimeInterval = 15.0 * 60.0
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

    /// 推流期间是否已通过云端开关机状态实锤「车机已关机」：
    /// 仅当车辆静止（`isMoving == false`）且云端明确返回 poweredOff 持续达到 `poweredOffConfirmSec`（防单次脏数据），
    /// 或云端 poweredOff 且仪表已停帧 ≥ 3 秒时返回 true。
    /// 改装外接控制器车辆（如速牛）骑行中云端 `lockStatus` 可能滞后或常驻 0，只要车辆在移动就绝不误杀；
    /// 地库无网（unknown）恒为 false，绝不误杀。
    static func shouldStopForVehiclePowerOff(
        isPoweredOff: Bool,
        poweredOffElapsedSec: TimeInterval?,
        dashboardSilentSec: TimeInterval? = nil,
        isMoving: Bool = false
    ) -> Bool {
        guard isPoweredOff, !isMoving else { return false }
        if let silent = dashboardSilentSec, silent >= 3.0 { return true }
        guard let elapsed = poweredOffElapsedSec else { return false }
        return elapsed >= poweredOffConfirmSec
    }

    /// 车机重启自动续投前是否因「车辆明确仍处于关机/锁车态」而暂缓发握手：
    /// - 若车辆正在移动（`isMoving == true`）或 10930 已经历过「离线 → 重新上线」（`sawPortDown == true`，
    ///   说明车机刚完成冷启动），绝不让滞后/改装车常驻 0 的云端锁车态死锁重连；
    /// - 仅在 `vehiclePowerStateRaw == 0` 且从未见过 10930 下线（浅休眠残留）且静止时才暂缓；
    /// - 1（poweredOn）或 -1（unknown，地库无网兜底）：放行，由 10930 轻探活驱动重连。
    static func shouldDeferAutoResumeForPowerOff(
        vehiclePowerStateRaw: Int,
        sawPortDown: Bool = false,
        isMoving: Bool = false
    ) -> Bool {
        guard !isMoving, !sawPortDown else { return false }
        return vehiclePowerStateRaw == 0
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

    /// 是否允许把持久化投屏意图升级成本次自动续投。
    ///
    /// 意图的写入锚点是「用户手动开始投屏」（CPMirrorController.start 非自动恢复分支），
    /// 清除锚点是「用户手动停止」（stop(failed:false) → clearIntent）。因此「意图新鲜存在」
    /// 本身就等于「用户处于投屏状态且没有手动收手」——App 重启后允许自动续投：
    /// 手机靠近车机热点、车机开机、10930 就绪即自动连接并投屏（用户确认的使用方案 2/3）。
    /// 没有手动开始过投屏 → 没有意图 → 不会误投（原来的「没开自动投屏却自动投屏」问题仍被封住）。
    /// 不额外要求 `autoStartOnWiFi` 开关：那是「连上此 Wi-Fi 就主动发起」的独立路径，
    /// 与「我正在投屏、车机重启后要接着投」是两件事。
    static func shouldArmPersistedAutoResume(hasPersistedIntent: Bool) -> Bool {
        hasPersistedIntent
    }

    /// 灵动岛独立存活兜底的连续判定阈值（拍）：
    /// 探活连续 N 拍判定投屏已死才结束活动，Wi-Fi 短暂抖动不会误杀。
    static let islandDeadStreakThreshold = 2

    /// 灵动岛独立存活探活失败 N 拍后是否结束活动。
    static func shouldEndCastIsland(deadStreak: Int) -> Bool {
        deadStreak >= islandDeadStreakThreshold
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

    // MARK: - 轻量 TCP 端口探活（不发送任何应用层握手包，对启动中的车机零冲击）

    #if canImport(Network)
    private final class ProbeGate: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private let connection: NWConnection
        private let continuation: CheckedContinuation<Bool, Never>

        init(connection: NWConnection, continuation: CheckedContinuation<Bool, Never>) {
            self.connection = connection
            self.continuation = continuation
        }

        func resolve(_ reachable: Bool) {
            lock.lock()
            let already = finished
            finished = true
            lock.unlock()
            guard !already else { return }
            connection.stateUpdateHandler = nil
            connection.cancel()
            continuation.resume(returning: reachable)
        }
    }

    static func probeTCPPort(
        host: String,
        port: UInt16 = defaultDashboardPort,
        timeoutSec: TimeInterval = 1.5
    ) async -> Bool {
        let cleaned = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            // 车机热点无外网且手机同时在线 5G 蜂窝时，必须强制走 Wi-Fi 网卡，避免被系统路由到蜂窝或卡在 .waiting
            let params = NWParameters.tcp
            params.requiredInterfaceType = .wifi
            params.prohibitedInterfaceTypes = [.cellular]
            let connection = NWConnection(host: NWEndpoint.Host(cleaned), port: nwPort, using: params)
            let gate = ProbeGate(connection: connection, continuation: cont)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    gate.resolve(true)
                case .failed, .cancelled:
                    gate.resolve(false)
                default:
                    break
                }
            }
            let queue = DispatchQueue.global(qos: .userInitiated)
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + max(0.3, timeoutSec)) {
                gate.resolve(false)
            }
        }
    }
    #endif
}
