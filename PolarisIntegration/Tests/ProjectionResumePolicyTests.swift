import Foundation

@main
struct ProjectionResumePolicyTests {
    static func main() {
        testProbeAndBackoffSchedules()
        testKeepAliveGraceWindowRules()
        testPersistedResumeIntentLifecycle()
        testSubnetPrefixParsing()
        testResolveDashboardIP()
        testAutoStartSubnetAndArmingGates()
        testCastIslandDeadStreak()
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
        // 用户未开启自动投屏：即使有持久化续投意图也不自动升级（问题 1）
        precondition(!ProjectionResumePolicy.shouldArmPersistedAutoResume(autoStartOnWiFi: false, hasPersistedIntent: true))
        precondition(!ProjectionResumePolicy.shouldArmPersistedAutoResume(autoStartOnWiFi: false, hasPersistedIntent: false))
        precondition(ProjectionResumePolicy.shouldArmPersistedAutoResume(autoStartOnWiFi: true, hasPersistedIntent: true))
        precondition(!ProjectionResumePolicy.shouldArmPersistedAutoResume(autoStartOnWiFi: true, hasPersistedIntent: false))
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

        // 场景 1（人未离车、车机关机）：前台持续守候不释放保活；后台车机关机超过 90s 才释放省电
        precondition(!ProjectionResumePolicy.shouldReleaseKeepAlive(awayElapsedSec: nil, portDownElapsedSec: 300.0, isAppActive: true))
        precondition(!ProjectionResumePolicy.shouldReleaseKeepAlive(awayElapsedSec: nil, portDownElapsedSec: 89.0, isAppActive: false))
        precondition(ProjectionResumePolicy.shouldReleaseKeepAlive(awayElapsedSec: nil, portDownElapsedSec: 90.0, isAppActive: false))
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

        // 超过 4 小时自动过期，防隔天在家同网段路由器误触发
        precondition(ProjectionResumePolicy.loadIntent(for: .nativeDashboard, now: t0 + 4 * 3600 + 1, defaults: ud) == nil)

        // 手动停止立即清除
        ProjectionResumePolicy.saveIntent(mode: .carPlay, subnet: "", dashboardIP: "192.168.43.1", now: t0, defaults: ud)
        let cp = ProjectionResumePolicy.loadIntent(for: .carPlay, now: t0 + 10, defaults: ud)
        precondition(cp?.subnet == "192.168.43.")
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
}
