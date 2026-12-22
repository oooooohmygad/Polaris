import Foundation
import SwiftUI

@MainActor
final class SigninStore: ObservableObject {
    static let shared = SigninStore()
    @Published private(set) var info: SigninInfo?
    @Published private(set) var totalSignCount: Int?
    @Published private(set) var signedTodayByCount: Bool?
    @Published private(set) var loading = false
    @Published private(set) var signingIn = false
    @Published private(set) var communityRunning = false
    @Published private(set) var communityDone = false
    @Published var error: String?
    @Published private(set) var prizes: [SigninPrize] = []
    @Published private(set) var prizesLoading = false

    var signedToday: Bool {
        signedTodayByCount ?? info?.signedInToday ?? false
    }

    func applyWidgetSnap(_ snap: WidgetSnap) {
        signedTodayByCount = snap.signedToday
        communityDone = snap.communityDone
        if snap.totalSignCount > 0 {
            totalSignCount = snap.totalSignCount
        }
        if var current = info {
            if snap.continueDays > 0 { current.continueDays = snap.continueDays }
            info = current
        } else if snap.continueDays > 0 || snap.signedToday {
            info = SigninInfo(
                days: snap.totalSignCount,
                continueDays: snap.continueDays,
                lastTime: snap.signedToday ? CommunityTask.todayKey() : nil,
                scoreList: []
            )
        }
    }

    /// 小组件同步：复用车辆页已拉过的数据（含电池），不再打 list/homepage/胎压/今日骑行。
    func syncWidget(model: AppModel, ride: RideTrackService.RideExtra?) async {
        // 电池用车辆页刚拉的：没有（还没拉过/切车瞬间）才让 WidgetLiveSync 自己走云端
        let batteryHint = model.liveBatteryOfSelected.map { b in
            (soc: b.level, socKnown: b.levelKnown, range: b.rangeKm ?? 0, charging: b.isLiveCharging, seat: model.selectedVehicle?.seat)
        }
        let snap = await WidgetLiveSync.refresh(
            existing: .init(
                vehicle: model.selectedVehicle,
                tire: model.tire,
                ride: ride,
                battery: batteryHint,
                signedToday: signedToday,
                communityDone: communityDone,
                continueDays: info?.continueDays,
                totalSignCount: totalSignCount,
                todayScore: info?.todayRuleScore
            ),
            mode: .reuse
        )
        applyWidgetSnap(snap)
    }

    func reset() {
        info = nil
        totalSignCount = nil
        signedTodayByCount = nil
        communityDone = false
        error = nil
        prizes = []
    }

    func refresh(allowAutoRun: Bool = true, force: Bool = false) async {
        guard ZeehoClient.shared.isLoggedIn else {
            reset()
            return
        }
        loading = true
        error = nil
        defer { loading = false }

        let uid = ZeehoClient.shared.userId
        let cached = SigninDayCache.load()
        let cacheIsToday = cached?.date == CommunityTask.todayKey()

        if !force, cacheIsToday, let cached, cached.signed {
            applyCache(cached)
            communityDone = cached.communityDone || CommunityTask.isDoneToday(userId: uid)
            if communityDone, let uid, !uid.isEmpty {
                CommunityTask.markDone(userId: uid)
            }
            if allowAutoRun { await runAutoTasksIfNeeded() }
            return
        }

        if cacheIsToday, let cached {
            applyCache(cached)
            communityDone = cached.communityDone || CommunityTask.isDoneToday(userId: uid)
        }

        var parsed: SigninInfo?
        do {
            var res = try await H5Client.get("/cfmotoservermine/H5/signin/info")
            if ZeehoClient.codeString(res["code"]) != "10000" {
                res = try await H5Client.get("/cfmotoservermine/H5/signin")
            }
            if ZeehoClient.codeString(res["code"]) == "10000" {
                parsed = SigninInfo.parse(res["data"])
            } else {
                error = ZeehoClient.errorText(res) ?? "签到数据加载失败"
            }
        } catch {
            self.error = error.localizedDescription
        }

        info = parsed ?? info
        if let uid, !uid.isEmpty {
            if CommunityTask.isDoneToday(userId: uid) {
                communityDone = true
            } else if !communityDone {
                communityDone = await CommunityTask.resolveDone(userId: uid)
            }
        } else {
            communityDone = false
        }

        do {
            let countRes = try await ZeehoClient.shared.get(
                "/v1.0/mine/cfmotoservermine/signin/count"
            )
            if ZeehoClient.codeString(countRes["code"]) == "10000",
               let data = countRes["data"] as? [String: Any] {
                totalSignCount = Int("\(data["count"] ?? "")")
                signedTodayByCount = "\(data["signStatus"] ?? "")" == "1"
            }
        } catch {
            // count 失败不挡主面板
        }

        persistToday()
        if allowAutoRun { await runAutoTasksIfNeeded() }
    }

    private func applyCache(_ cached: SigninDayCache) {
        signedTodayByCount = cached.signed
        communityDone = cached.communityDone
        if cached.totalSignCount > 0 { totalSignCount = cached.totalSignCount }
        info = SigninInfo(
            days: cached.totalSignCount,
            continueDays: cached.continueDays,
            lastTime: cached.lastTime,
            scoreList: cached.scoreList
        )
    }

    private func persistToday() {
        SigninDayCache.save(
            SigninDayCache(
                date: CommunityTask.todayKey(),
                signed: signedToday,
                communityDone: communityDone,
                continueDays: info?.continueDays ?? 0,
                totalSignCount: totalSignCount ?? info?.days ?? 0,
                lastTime: info?.lastTime,
                todayScore: info?.todayRuleScore ?? 0,
                scoreList: info?.scoreList ?? []
            )
        )
        if signedToday { WidgetSnapshot.markSignedToday() }
        if communityDone, let uid = ZeehoClient.shared.userId, !uid.isEmpty {
            CommunityTask.markDone(userId: uid)
        }
    }

    /// 自动任务总入口：今日未签自动补签，社区未做自动执行。
    /// 所有前台刷新（车辆页 / 我的页 / 签到页）都会经过这里。
    /// 在途合流：并发触发（启动 deferred / 设置开关 / 面板刷新同时到）不再丢弃后到者，
    /// 改为共享同一份结果——旧行为 `guard !signingIn else { return }` 会静默扔掉调用，
    /// 被扔的那次没人补跑，当天自动签到就断了。
    private var autoRunInFlight: Task<Void, Never>?

    func runAutoTasksIfNeeded() async {
        guard CommunityTask.autoEnabled, ZeehoClient.shared.isLoggedIn else { return }
        if let running = autoRunInFlight {
            await running.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performAutoTasks()
        }
        autoRunInFlight = task
        await task.value
        autoRunInFlight = nil
    }

    private func performAutoTasks() async {
        if !signedToday {
            await signInToday()
        }
        guard !communityRunning else { return }
        if !communityDone, ZeehoClient.shared.userId?.isEmpty == false {
            await runCommunity(auto: true)
        }
    }

    func loadPrizes() async {
        prizesLoading = true
        defer { prizesLoading = false }
        var query = H5Client.mineQuery
        query["page"] = "1"
        query["pageSize"] = "20"
        guard let res = try? await H5Client.get("/cfmotoservermine/H5/signin/prizesDetail", query: query) else {
            return
        }
        let code = ZeehoClient.codeString(res["code"])
        guard code.isEmpty || code == "10000" else { return }
        prizes = SigninPrize.parse(res["data"])
    }

    /// 自动补签 + 手动签到共用。失败自动重试一次（3 秒后）：H5 网关偶发抖动时
    /// 旧逻辑一次失败就结束，error 又会被下次 refresh 的 error=nil 清掉，
    /// 表现成「自动签到静默没执行」。
    func signInToday(retryOnFailure: Bool = true) async {
        guard !signingIn, !signedToday else { return }
        signingIn = true
        defer { signingIn = false }
        do {
            let res = try await H5Client.post("/cfmotoservermine/H5/signin")
            let code = ZeehoClient.codeString(res["code"])
            let message = "\(res["message"] ?? res["msg"] ?? "")"
            // 自动路径可能和小组件补签撞车：服务端说"已签/重复"也算成功，不弹错误
            let already = code == "repeatedly_operation"
                || message.contains("已签")
                || message.contains("重复")
            guard code == "10000" || already else {
                error = ZeehoClient.errorText(res) ?? "签到失败"
                await retrySignInAfterFailure(enabled: retryOnFailure)
                return
            }
            signedTodayByCount = true
            if var current = info {
                current.lastTime = CommunityTask.todayKey()
                if current.continueDays <= 0 { current.continueDays = 1 }
                info = current
            } else {
                info = SigninInfo(
                    days: (totalSignCount ?? 0) + 1,
                    continueDays: 1,
                    lastTime: CommunityTask.todayKey(),
                    scoreList: []
                )
            }
            persistToday()
            await loadPrizes()
        } catch {
            self.error = error.localizedDescription
            await retrySignInAfterFailure(enabled: retryOnFailure)
        }
    }

    /// 签到失败后的单次补偿重试。只重试一次，避免失败时被刷新链无限补打触发风控。
    private func retrySignInAfterFailure(enabled: Bool) async {
        guard enabled, !signedToday, CommunityTask.autoEnabled else { return }
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        await signInToday(retryOnFailure: false)
    }

    /// auto=true 走 CommunityTask 的自动节流（失败退避 10 分钟、今日失败 3 次封顶），
    /// 防止任务链持续失败时被前台刷新无限补跑触发账号风控；手动按钮不带节流。
    func runCommunity(auto: Bool = false) async {
        guard !communityRunning, !communityDone else { return }
        guard let uid = ZeehoClient.shared.userId, !uid.isEmpty else {
            error = "缺少账号 ID，无法做社区任务"
            return
        }
        if auto, !CommunityTask.autoRunAllowed(userId: uid) { return }
        communityRunning = true
        defer { communityRunning = false }
        if CommunityTask.isDoneToday(userId: uid) {
            communityDone = true
            persistToday()
            return
        }
        let result = await CommunityTask.run(userId: uid, auto: auto)
        communityDone = result.success || CommunityTask.isDoneToday(userId: uid)
        persistToday()
        if !result.success {
            error = result.summary
        }
    }
}

/// 今日签到/社区状态本地闸。当天已签过就不再打 info/count。
struct SigninDayCache: Codable {
    var date: String
    var signed: Bool
    var communityDone: Bool
    var continueDays: Int
    var totalSignCount: Int
    var lastTime: String?
    var todayScore: Int
    var scoreList: [SigninScoreRule]

    private static let key = "signin.day.cache"

    static func load() -> SigninDayCache? {
        let defaults = UserDefaults.standard
        let data = defaults.data(forKey: key)
            ?? UserDefaults(suiteName: WidgetSnapshot.suiteName)?.data(forKey: key)
        guard let data else { return nil }
        return try? JSONDecoder().decode(SigninDayCache.self, from: data)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
        UserDefaults(suiteName: WidgetSnapshot.suiteName)?.removeObject(forKey: key)
    }

    static func save(_ cache: SigninDayCache) {
        guard let data = try? JSONEncoder().encode(cache) else { return }
        UserDefaults.standard.set(data, forKey: key)
        let group = UserDefaults(suiteName: WidgetSnapshot.suiteName)
        group?.set(data, forKey: key)
        if cache.signed { WidgetSnapshot.markSignedToday() }
    }
}
