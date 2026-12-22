import Foundation
#if canImport(Darwin)
import Darwin
#endif

@main
struct ProjectionResumePolicyTests {
    static func main() async {
        testProbeAndBackoffSchedules()
        testKeepAliveGraceWindowRules()
        testSilenceDetectionRules()
        testPersistedResumeIntentLifecycle()
        testSubnetPrefixParsing()
        testResolveDashboardIP()
        testAutoStartSubnetAndArmingGates()
        testPowerOnEdgeAndWaitTimeout()
        testCastIslandDeadStreak()
        await testPOSIXPortProbeDetailed()
        print("POLARIS 3-scenario projection resume policy contracts passed")
    }

    private static func testAutoStartSubnetAndArmingGates() {
        // 车机热点同 /24：允许自动续投
        precondition(ProjectionResumePolicy.shouldAutoStartOnCurrentWiFi(localIPv4: "192.168.49.12", dashboardIP: "192.168.49.1"))
        precondition(ProjectionResumePolicy.shouldAutoStartOnCurrentWiFi(localIPv4: "192.168.0.77", dashboardIP: "192.168.0.1"))
        // 不同网段（家里路由器）或空 IP：禁止
        precondition(!ProjectionResumePolicy.shouldAutoStartOnCurrentWiFi(localIPv4: "192.168.1.5", dashboardIP: "192.168.49.1"))
        precondition(!ProjectionResumePolicy.shouldAutoStartOnCurrentWiFi(localIPv4: "10.0.0.2", dashboardIP: "192.168.49.1"))
        precondition(!ProjectionResumePolicy.shouldAutoStartOnCurrentWiFi(localIPv4: "", dashboardIP: "192.168.49.1"))
        precondition(!ProjectionResumePolicy.shouldAutoStartOnCurrentWiFi(localIPv4: "not-an-ip", dashboardIP: "192.168.49.1"))
        // 冷启动防误投：未开启自动投屏开关时，绝不私自用上次残留意图在没点「开始投屏」时自动开投；
        // 仅在显式开启自动投屏开关且意图存在时才允许冷启动武装。
        precondition(!ProjectionResumePolicy.shouldArmPersistedAutoResume(hasPersistedIntent: true))
        precondition(!ProjectionResumePolicy.shouldArmPersistedAutoResume(hasPersistedIntent: true, autoStartEnabled: false))
        precondition(ProjectionResumePolicy.shouldArmPersistedAutoResume(hasPersistedIntent: true, autoStartEnabled: true))
        precondition(!ProjectionResumePolicy.shouldArmPersistedAutoResume(hasPersistedIntent: false, autoStartEnabled: true))

        // 冷却策略：已确认 10930 掉线（车机冷启动清空旧会话）时首跳无需死等 11s，端口未掉线时保留 11s 冷却
        precondition(ProjectionResumePolicy.effectiveReconnectCooldownSec(sawPortDown: true, attempt: 0) == 0.0)
        precondition(ProjectionResumePolicy.effectiveReconnectCooldownSec(sawPortDown: false, attempt: 0) == ProjectionResumePolicy.oldSessionCooldownSec)
        precondition(ProjectionResumePolicy.effectiveReconnectCooldownSec(sawPortDown: true, attempt: 1) == 6.0)
    }

    private static func testPowerOnEdgeAndWaitTimeout() {
        // 开机沿(0->1)触发后台无感重连：必须同时满足 想要投屏 + 在车机网段 + 本轮投屏确实见过关机(0) + epoch 递增 + 过防抖间隔
        precondition(ProjectionResumePolicy.shouldTriggerSilentRestartOnPowerOnEdge(
            previousEpoch: 0, currentEpoch: 1, isProjectionWanted: true, onDashboardSubnet: true,
            lastRestartAtUptime: 0, nowUptime: 100, sawPowerOffDuringSession: true))
        // 刚点投屏后云端旧 0 滞后补更新为 1（本轮投屏从未见过关机 0）：必须忽略，零闪断
        precondition(!ProjectionResumePolicy.shouldTriggerSilentRestartOnPowerOnEdge(
            previousEpoch: 0, currentEpoch: 1, isProjectionWanted: true, onDashboardSubnet: true,
            lastRestartAtUptime: 0, nowUptime: 100, sawPowerOffDuringSession: false))
        // 未点击开始投屏：绝不触发
        precondition(!ProjectionResumePolicy.shouldTriggerSilentRestartOnPowerOnEdge(
            previousEpoch: 0, currentEpoch: 1, isProjectionWanted: false, onDashboardSubnet: true,
            lastRestartAtUptime: 0, nowUptime: 100))
        // 不在车机网段：不触发
        precondition(!ProjectionResumePolicy.shouldTriggerSilentRestartOnPowerOnEdge(
            previousEpoch: 0, currentEpoch: 1, isProjectionWanted: true, onDashboardSubnet: false,
            lastRestartAtUptime: 0, nowUptime: 100))
        // epoch 未递增：不触发
        precondition(!ProjectionResumePolicy.shouldTriggerSilentRestartOnPowerOnEdge(
            previousEpoch: 2, currentEpoch: 2, isProjectionWanted: true, onDashboardSubnet: true,
            lastRestartAtUptime: 0, nowUptime: 100))
        // 防抖 6 秒内：不连续打断
        precondition(!ProjectionResumePolicy.shouldTriggerSilentRestartOnPowerOnEdge(
            previousEpoch: 1, currentEpoch: 2, isProjectionWanted: true, onDashboardSubnet: true,
            lastRestartAtUptime: 100, nowUptime: 105.9))
        precondition(ProjectionResumePolicy.shouldTriggerSilentRestartOnPowerOnEdge(
            previousEpoch: 1, currentEpoch: 2, isProjectionWanted: true, onDashboardSubnet: true,
            lastRestartAtUptime: 100, nowUptime: 106.0))

        // 10 分钟等待必要条件上限：条件健康清零，缺失时锚定起点并在满 600 秒时超时关闭投屏
        precondition(ProjectionResumePolicy.waitConditionsTimeoutSec == 600.0)
        precondition(ProjectionResumePolicy.awayKeepAliveWithIntentSec == 600.0)
        precondition(ProjectionResumePolicy.nextWaitStartedAt(currentWaitStartedAt: 50, conditionsHealthy: true, nowUptime: 60) == nil)
        precondition(ProjectionResumePolicy.nextWaitStartedAt(currentWaitStartedAt: nil, conditionsHealthy: false, nowUptime: 60) == 60)
        precondition(ProjectionResumePolicy.nextWaitStartedAt(currentWaitStartedAt: 60, conditionsHealthy: false, nowUptime: 120) == 60)
        precondition(!ProjectionResumePolicy.shouldTimeoutWaitingConditions(waitStartedAtUptime: nil, nowUptime: 9999))
        precondition(!ProjectionResumePolicy.shouldTimeoutWaitingConditions(waitStartedAtUptime: 100, nowUptime: 699.9))
        precondition(ProjectionResumePolicy.shouldTimeoutWaitingConditions(waitStartedAtUptime: 100, nowUptime: 700.0))
    }

    private static func testCastIslandDeadStreak() {
        // 灵动岛存活兜底：连续 2 拍（30s）判定投屏已死才结束，短抖动不误杀（问题 4）
        precondition(!ProjectionResumePolicy.shouldEndCastIsland(deadStreak: 0))
        precondition(!ProjectionResumePolicy.shouldEndCastIsland(deadStreak: 1))
        precondition(ProjectionResumePolicy.shouldEndCastIsland(deadStreak: 2))
        precondition(ProjectionResumePolicy.shouldEndCastIsland(deadStreak: 3))
        precondition(ProjectionResumePolicy.islandDeadStreakThreshold == 2)
    }

    private static func testProbeAndBackoffSchedules() {
        // 1) 10930 轻探活节奏：前 2 分钟 5s，2~10 分钟 12s，10 分钟后 20s，永不永久停手
        precondition(ProjectionResumePolicy.probeIntervalSec(elapsedSinceDrop: 0) == 5.0)
        precondition(ProjectionResumePolicy.probeIntervalSec(elapsedSinceDrop: 119) == 5.0)
        precondition(ProjectionResumePolicy.probeIntervalSec(elapsedSinceDrop: 120) == 12.0)
        precondition(ProjectionResumePolicy.probeIntervalSec(elapsedSinceDrop: 599) == 12.0)
        precondition(ProjectionResumePolicy.probeIntervalSec(elapsedSinceDrop: 600) == 20.0)
        precondition(ProjectionResumePolicy.probeIntervalSec(elapsedSinceDrop: 7200) == 20.0)

        // 2) 端口就绪后稳定等待：冷启动刚恢复 3s，短离车一直在线 2s
        precondition(ProjectionResumePolicy.settleAfterPortReadySec(sawPortDown: true) == 3.0)
        precondition(ProjectionResumePolicy.settleAfterPortReadySec(sawPortDown: false) == 2.0)

        // 3) 握手失败退避：[6, 10, 15, 20, 30] 封顶 30s，绝不永久锁死
        precondition(ProjectionResumePolicy.handshakeRetryBackoffSec(attempt: 1) == 6.0)
        precondition(ProjectionResumePolicy.handshakeRetryBackoffSec(attempt: 2) == 10.0)
        precondition(ProjectionResumePolicy.handshakeRetryBackoffSec(attempt: 3) == 15.0)
        precondition(ProjectionResumePolicy.handshakeRetryBackoffSec(attempt: 4) == 20.0)
        precondition(ProjectionResumePolicy.handshakeRetryBackoffSec(attempt: 5) == 30.0)
        precondition(ProjectionResumePolicy.handshakeRetryBackoffSec(attempt: 20) == 30.0)
    }

    private static func testKeepAliveGraceWindowRules() {
        // 场景 3（短离车 <90s）：无论前后台都保持保活，允许锁屏走回来不掏手机直接秒连
        precondition(!ProjectionResumePolicy.shouldReleaseKeepAlive(awayElapsedSec: 0, portDownElapsedSec: nil, isAppActive: false))
        precondition(!ProjectionResumePolicy.shouldReleaseKeepAlive(awayElapsedSec: 89.9, portDownElapsedSec: nil, isAppActive: false))
        precondition(!ProjectionResumePolicy.shouldReleaseKeepAlive(awayElapsedSec: 45, portDownElapsedSec: nil, isAppActive: true))

        // 场景 2（长离车 ≥90s）：释放后台保活省电
        precondition(ProjectionResumePolicy.shouldReleaseKeepAlive(awayElapsedSec: 90.0, portDownElapsedSec: nil, isAppActive: false))
        precondition(ProjectionResumePolicy.shouldReleaseKeepAlive(awayElapsedSec: 120.0, portDownElapsedSec: nil, isAppActive: true))

        // 场景 1（人未离车、车机关机）：手机仍在车机 /24 网段 → 无论前后台都不释放保活，
        // 保持守候车机开机。过去后台 90s 就释放，进程被挂起后车机再开机没有任何代码在跑 → 永不重连。
        precondition(!ProjectionResumePolicy.shouldReleaseKeepAlive(awayElapsedSec: nil, portDownElapsedSec: 300.0, isAppActive: true))
        precondition(!ProjectionResumePolicy.shouldReleaseKeepAlive(awayElapsedSec: nil, portDownElapsedSec: 89.0, isAppActive: false))
        precondition(!ProjectionResumePolicy.shouldReleaseKeepAlive(
            awayElapsedSec: nil, portDownElapsedSec: 600.0, isAppActive: false, onDashboardSubnet: true))
        precondition(!ProjectionResumePolicy.shouldReleaseKeepAlive(
            awayElapsedSec: 900.0, portDownElapsedSec: nil, isAppActive: false, onDashboardSubnet: true))
        // 人已离开车机网段（onDashboardSubnet=false）才允许按原规则释放省电
        precondition(ProjectionResumePolicy.shouldReleaseKeepAlive(
            awayElapsedSec: nil, portDownElapsedSec: 90.0, isAppActive: false, onDashboardSubnet: false))
        // 处于投屏状态（有新鲜续投意图）且手机离开车机网段：宽限放宽到 15 分钟，
        // 覆盖「车机关机 → 掉出热点 → 再开机」的常见间隔，进程存活才能自动重连
        precondition(!ProjectionResumePolicy.shouldReleaseKeepAlive(
            awayElapsedSec: 300.0, portDownElapsedSec: nil, isAppActive: false,
            onDashboardSubnet: false, hasResumeIntent: true))
        precondition(ProjectionResumePolicy.shouldReleaseKeepAlive(
            awayElapsedSec: ProjectionResumePolicy.awayKeepAliveWithIntentSec + 1, portDownElapsedSec: nil,
            isAppActive: false, onDashboardSubnet: false, hasResumeIntent: true))
        // 没有投屏意图：仍按 90s 快速省电
        precondition(ProjectionResumePolicy.shouldReleaseKeepAlive(
            awayElapsedSec: 120.0, portDownElapsedSec: nil, isAppActive: true,
            onDashboardSubnet: false, hasResumeIntent: false))
    }

    /// 车机关机识别：车机是纯拉帧端，断电后不再请求帧 = 唯一跨协议死信号；
    /// 本机 CarPlay 静默则说明本地会话失效，需要重新拉起。
    private static func testSilenceDetectionRules() {
        // 车机输出静默：投过帧后 12s 判静默；从未送过帧时给 25s 首帧宽限
        precondition(!ProjectionResumePolicy.shouldProbeAfterSilence(secondsSinceLastFrame: nil, sentAnyFrame: false))
        precondition(!ProjectionResumePolicy.shouldProbeAfterSilence(secondsSinceLastFrame: 11.9, sentAnyFrame: true))
        precondition(ProjectionResumePolicy.shouldProbeAfterSilence(secondsSinceLastFrame: 12.0, sentAnyFrame: true))
        precondition(!ProjectionResumePolicy.shouldProbeAfterSilence(secondsSinceLastFrame: 20.0, sentAnyFrame: false))
        precondition(ProjectionResumePolicy.shouldProbeAfterSilence(secondsSinceLastFrame: 25.0, sentAnyFrame: false))

        // 本机 CarPlay 静默：出过画面且 10s 无帧先发关键帧探测，探测后再静默 6s 仍无帧才判定失效（防静态画面误杀）
        precondition(!ProjectionResumePolicy.shouldRestartCarPlay(secondsSinceLastFrame: nil, hasVideo: true))
        precondition(!ProjectionResumePolicy.shouldRestartCarPlay(secondsSinceLastFrame: 30.0, hasVideo: false))
        precondition(!ProjectionResumePolicy.shouldRestartCarPlay(secondsSinceLastFrame: 9.9, hasVideo: true))
        precondition(ProjectionResumePolicy.shouldRestartCarPlay(secondsSinceLastFrame: 10.0, hasVideo: true))
        precondition(!ProjectionResumePolicy.shouldProbeCarPlayKeyFrame(secondsSinceLastFrame: 9.9, hasVideo: true, alreadyProbed: false))
        precondition(ProjectionResumePolicy.shouldProbeCarPlayKeyFrame(secondsSinceLastFrame: 10.0, hasVideo: true, alreadyProbed: false))
        precondition(!ProjectionResumePolicy.shouldProbeCarPlayKeyFrame(secondsSinceLastFrame: 12.0, hasVideo: true, alreadyProbed: true))
        precondition(!ProjectionResumePolicy.shouldRestartCarPlayAfterProbe(secondsSinceLastFrame: 15.0, secondsSinceProbe: 5.9, hasVideo: true))
        precondition(ProjectionResumePolicy.shouldRestartCarPlayAfterProbe(secondsSinceLastFrame: 16.0, secondsSinceProbe: 6.0, hasVideo: true))
        precondition(!ProjectionResumePolicy.shouldRestartCarPlayAfterProbe(secondsSinceLastFrame: 20.0, secondsSinceProbe: 8.0, hasVideo: false))

        // 滞后云端保护：推流仍在正常拉帧（dashboardSilentSec == nil 或 < 3s）时，即使云端滞后推来 lockStatus == 0，
        // 也绝不断开正常投屏；仅在真实停帧 >= 3s 且静止且云端关机时加速停流；
        // 车机重启 10930 上线后，绝不被滞后云端 lockStatus == 0 阻断重连。
        precondition(!ProjectionResumePolicy.shouldStopForVehiclePowerOff(isPoweredOff: false, poweredOffElapsedSec: 10.0))
        precondition(!ProjectionResumePolicy.shouldStopForVehiclePowerOff(isPoweredOff: true, poweredOffElapsedSec: 3.9))
        precondition(!ProjectionResumePolicy.shouldStopForVehiclePowerOff(isPoweredOff: true, poweredOffElapsedSec: 4.0))
        precondition(!ProjectionResumePolicy.shouldStopForVehiclePowerOff(isPoweredOff: true, poweredOffElapsedSec: 30.0, dashboardSilentSec: 1.0))
        precondition(!ProjectionResumePolicy.shouldStopForVehiclePowerOff(isPoweredOff: true, poweredOffElapsedSec: 10.0, isMoving: true))
        precondition(ProjectionResumePolicy.shouldStopForVehiclePowerOff(isPoweredOff: true, poweredOffElapsedSec: 0.5, dashboardSilentSec: 3.0))
        precondition(!ProjectionResumePolicy.shouldStopForVehiclePowerOff(isPoweredOff: true, poweredOffElapsedSec: 0.5, dashboardSilentSec: 3.0, isMoving: true))
        precondition(!ProjectionResumePolicy.shouldDeferAutoResumeForPowerOff(vehiclePowerStateRaw: 0, sawPortDown: false, isMoving: false))
        precondition(!ProjectionResumePolicy.shouldDeferAutoResumeForPowerOff(vehiclePowerStateRaw: 0, sawPortDown: true, isMoving: false))
        precondition(!ProjectionResumePolicy.shouldDeferAutoResumeForPowerOff(vehiclePowerStateRaw: 0, sawPortDown: false, isMoving: true))
        precondition(!ProjectionResumePolicy.shouldDeferAutoResumeForPowerOff(vehiclePowerStateRaw: 1))
        precondition(!ProjectionResumePolicy.shouldDeferAutoResumeForPowerOff(vehiclePowerStateRaw: -1))
    }

    private static func testPersistedResumeIntentLifecycle() {
        let suite = "polaris.test.resume.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suite)!
        defer { ud.removePersistentDomain(forName: suite) }

        let t0: TimeInterval = 1_765_800_000
        ProjectionResumePolicy.saveIntent(
            mode: .nativeDashboard,
            subnet: "192.168.0.",
            dashboardIP: "192.168.0.1",
            now: t0,
            defaults: ud
        )
        // 模式严格隔离：CarPlay 不会误读原生仪表的续投意图
        precondition(ProjectionResumePolicy.loadIntent(for: .carPlay, now: t0 + 60, defaults: ud) == nil)
        let loaded = ProjectionResumePolicy.loadIntent(for: .nativeDashboard, now: t0 + 3600, defaults: ud)
        precondition(loaded != nil && loaded?.subnet == "192.168.0." && loaded?.dashboardIP == "192.168.0.1")

        // 按模式清理不会误清另一模式
        ProjectionResumePolicy.clearIntent(onlyIfMode: .carPlay, defaults: ud)
        precondition(ProjectionResumePolicy.loadIntent(for: .nativeDashboard, now: t0 + 3600, defaults: ud) != nil)

        // 覆盖「今天投过、明早靠近车机还要接着投」：24 小时内有效（意图锚定手动开始投屏）
        precondition(ProjectionResumePolicy.loadIntent(for: .nativeDashboard, now: t0 + 8 * 3600, defaults: ud) != nil)
        // 超过 24 小时自动过期，防隔很久在别处同网段误触发
        precondition(ProjectionResumePolicy.loadIntent(for: .nativeDashboard, now: t0 + 24 * 3600 + 1, defaults: ud) == nil)

        // 手动停止立即清除；同时验证 castToZeeho 与车机热点 SSID 持久化往返
        ProjectionResumePolicy.saveIntent(
            mode: .carPlay,
            subnet: "",
            dashboardIP: "192.168.43.1",
            castToZeeho: true,
            ssid: "ZEEHO-DASH",
            now: t0,
            defaults: ud
        )
        let cp = ProjectionResumePolicy.loadIntent(for: .carPlay, now: t0 + 10, defaults: ud)
        precondition(cp?.subnet == "192.168.43." && cp?.castToZeeho == true && cp?.ssid == "ZEEHO-DASH")
        ProjectionResumePolicy.clearIntent(onlyIfMode: .carPlay, defaults: ud)
        precondition(ProjectionResumePolicy.loadIntent(for: .carPlay, now: t0 + 10, defaults: ud) == nil)
    }

    private static func testSubnetPrefixParsing() {
        precondition(ProjectionResumePolicy.subnetPrefix("192.168.0.1") == "192.168.0.")
        precondition(ProjectionResumePolicy.subnetPrefix("10.0.1.99") == "10.0.1.")
        precondition(ProjectionResumePolicy.subnetPrefix("bad-ip") == "")
        precondition(ProjectionResumePolicy.subnetPrefix("999.1.1.1") == "")
    }

    private static func testResolveDashboardIP() {
        // 真实 26 AE4i Pro+ 场景：默认配置 192.168.0.1，实际热点 192.168.49.x -> 必须探 192.168.49.1
        precondition(
            ProjectionResumePolicy.resolveDashboardIP(configuredIP: "192.168.0.1", localIP: "192.168.49.12") == "192.168.49.1"
        )
        // 同网段自定义车机 IP（如 .2）应保留
        precondition(
            ProjectionResumePolicy.resolveDashboardIP(configuredIP: "192.168.49.2", localIP: "192.168.49.12") == "192.168.49.2"
        )
        // 无实时 Wi-Fi IP 时按历史网段推导，绝不回退到跨网段旧配置
        precondition(
            ProjectionResumePolicy.resolveDashboardIP(configuredIP: "192.168.0.1", localIP: "", fallbackSubnet: "192.168.49.") == "192.168.49.1"
        )
        // 无任何网段信息时保留已配置地址
        precondition(
            ProjectionResumePolicy.resolveDashboardIP(configuredIP: "192.168.49.1", localIP: "", fallbackSubnet: "") == "192.168.49.1"
        )
    }

    /// 验证 POSIX 轻探活既能连通真实监听端口，也能在端口关闭时精确返回 ECONNREFUSED（不卡死、不误报）。
    private static func testPOSIXPortProbeDetailed() async {
        #if canImport(Darwin)
        let server = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        precondition(server >= 0)
        var reuse: Int32 = 1
        _ = setsockopt(server, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindRc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(server, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        precondition(bindRc == 0 && Darwin.listen(server, 2) == 0)
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRc = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(server, $0, &len)
            }
        }
        precondition(nameRc == 0)
        let port = UInt16(bigEndian: bound.sin_port)
        precondition(port > 0)

        let openResult = await ProjectionResumePolicy.probeTCPPortDetailed(host: "127.0.0.1", port: port, timeoutSec: 1.0)
        precondition(openResult.reachable && openResult.errnoCode == 0, "Expected reachable listener on 127.0.0.1:\(port)")

        Darwin.close(server)
        let closedResult = await ProjectionResumePolicy.probeTCPPortDetailed(host: "127.0.0.1", port: port, timeoutSec: 1.0)
        precondition(!closedResult.reachable && closedResult.errnoCode == ECONNREFUSED, "Expected ECONNREFUSED on closed port, got \(closedResult)")
        #endif
    }
}
