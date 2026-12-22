import Foundation
import UserNotifications
import WidgetKit

/// 小组件与 App 共用的云端刷新。
/// 常更新：车辆 / 电量 / 骑行 / 胎压 / 积分，写入 App Group。
/// 一天一次：签到、社区；未到盲盒日完全不打盲盒接口。
enum WidgetLiveSync {
    enum Mode {
        case timeline
        case reuse
    }

    struct Existing {
        var vehicle: Vehicle?
        var tire: TireReading?
        var ride: RideTrackService.RideExtra?
        /// 车辆页刚拉过的电池数据：reuse 模式直接复用，不再重复打 V2/batteryInfo（防请求翻倍）
        var battery: (soc: Int, socKnown: Bool, range: Int, charging: Bool, seat: SeatState?)?
        var signedToday: Bool?
        var communityDone: Bool?
        var continueDays: Int?
        var totalSignCount: Int?
        var todayScore: Int?
    }

    @discardableResult
    static func refresh(existing: Existing? = nil, mode: Mode = .timeline) async -> WidgetSnap {
        // 在途合流：开场多个触发点会先后各调一次 refresh，后到的共享同一份结果
        // （抓包实锤一次冷启动 totalIntegral/homeRideInfo 各打了 2 次）
        if let running = refreshInFlight {
            return await running.value
        }
        let task = Task {
            await performRefresh(existing: existing, mode: mode)
        }
        refreshInFlight = task
        let snap = await task.value
        refreshInFlight = nil
        return snap
    }

    private static var refreshInFlight: Task<WidgetSnap, Never>?

    private static func performRefresh(existing: Existing?, mode: Mode) async -> WidgetSnap {
        hydrateSession()
        guard ZeehoClient.shared.isLoggedIn else {
            if let cached = WidgetSnapshot.read(), cached.loggedIn {
                return cached
            }
            let empty = WidgetSnap()
            WidgetSnapshot.write(empty)
            reload()
            return empty
        }

        let cachedSnap = WidgetSnapshot.read()
        let wantedVin = WidgetSnapshot.selectedVin()
            ?? existing?.vehicle?.vinNo
            ?? cachedSnap?.vin
        var snap = cachedSnap ?? WidgetSnap()
        snap.loggedIn = true
        if let wantedVin, !wantedVin.isEmpty, !WidgetSnapshot.sameVin(snap.vin, wantedVin) {
            let sameExisting = WidgetSnapshot.sameVin(existing?.vehicle?.vinNo, wantedVin)
            let stored = WidgetSnapshot.readVin(wantedVin)
            snap.vin = wantedVin
            snap.name = stored?.name
                ?? (sameExisting ? existing?.vehicle?.name : nil)
                ?? ""
            snap.soc = stored?.soc
                ?? (sameExisting ? existing?.vehicle?.soc : nil)
                ?? 0
            snap.socKnown = (stored?.socKnown ?? false)
                || (sameExisting ? (existing?.vehicle?.socKnown ?? false) : false)
            snap.rangeKm = stored?.rangeKm
                ?? (sameExisting ? existing?.vehicle?.rangeKm : nil)
                ?? 0
            snap.charging = stored?.charging
                ?? (sameExisting ? existing?.vehicle?.isCharging : nil)
                ?? false
            snap.locked = stored?.locked
                ?? (sameExisting ? existing?.vehicle?.isLocked : nil)
                ?? true
            snap.online = stored?.online
                ?? (sameExisting ? existing?.vehicle?.isOnline : nil)
                ?? false
            if let stored, stored.seatClosed == 0 || stored.seatClosed == 1 {
                snap.seatClosed = stored.seatClosed
                // 没有单独时间戳就钉在旧快照的更新时间，切车后不会被当新鲜状态
                snap.seatAt = stored.seatAt > 0 ? stored.seatAt : stored.updatedAt
            } else if let seat = sameExisting ? existing?.vehicle?.seat : nil {
                snap.seatClosed = seat.isClosed ? 1 : 0
                snap.seatAt = seat.sampledAt?.timeIntervalSince1970 ?? 0
            } else {
                snap.seatClosed = -1
                snap.seatAt = 0
            }
            snap.imageURL = stored?.imageURL
                ?? (sameExisting ? existing?.vehicle?.imageURL?.absoluteString : nil)
                ?? ""
            snap.todayKm = stored?.todayKm ?? 0
            snap.todayMin = stored?.todayMin ?? 0
            snap.lastKm = stored?.lastKm ?? 0
            snap.lastMin = stored?.lastMin ?? 0
            snap.accel = stored?.accel ?? 0
            snap.brake = stored?.brake ?? 0
            snap.maxSpeed = stored?.maxSpeed ?? 0
            snap.tireText = stored?.tireText ?? ""
            snap.tireBound = stored?.tireBound ?? false
            snap.totalMile = stored?.totalMile ?? 0
            snap.monthMile = stored?.monthMile ?? "--"
        }

        var vehicle: Vehicle?
        let tire: TireReading?
        let ride: RideTrackService.RideExtra?
        let battery: (soc: Int, socKnown: Bool, range: Int, charging: Bool, seat: SeatState?)?
        if mode == .reuse, let existingVehicle = existing?.vehicle,
           wantedVin == nil || WidgetSnapshot.sameVin(existingVehicle.vinNo, wantedVin) {
            vehicle = existingVehicle
            tire = existing?.tire
            ride = existing?.ride
            // 电池优先复用车辆页刚拉的：没有才走云端（App 内节拍 + 小组件通道各打一遍 = 请求翻倍）
            if let hint = existing?.battery {
                battery = hint
            } else {
                battery = await fetchBattery(vin: existingVehicle.vinNo, offline: existingVehicle.knownOffline)
            }
        } else {
            vehicle = await fetchVehicle(hint: existing?.vehicle, wanted: wantedVin)
            if vehicle == nil,
               let hint = existing?.vehicle,
               wantedVin == nil || WidgetSnapshot.sameVin(hint.vinNo, wantedVin) {
                vehicle = hint
            }
            let vin = wantedVin ?? vehicle?.vinNo
            async let tireTask = fetchTire(vin: vin)
            async let rideTask = fetchRide(vin: vin)
            async let batteryTask = fetchBattery(vin: vin, offline: vehicle?.knownOffline ?? false)
            tire = await tireTask ?? existing?.tire
            ride = await rideTask ?? existing?.ride
            battery = await batteryTask
        }

        let cachedIsToday = Self.snapIsToday(cachedSnap)
        let uid = ZeehoClient.shared.userId

        var signedToday = existing?.signedToday == true
            || WidgetSnapshot.signedTodayGate()
            || (cachedIsToday && cachedSnap?.signedToday == true)
        var communityDone = existing?.communityDone == true
            || CommunityTask.isDoneToday(userId: uid)
            || (cachedIsToday && cachedSnap?.communityDone == true)
        var continueDays = existing?.continueDays
            ?? (cachedIsToday ? cachedSnap?.continueDays : nil)
            ?? 0
        var totalSignCount = existing?.totalSignCount
            ?? cachedSnap?.totalSignCount
            ?? 0
        var todayScore = existing?.todayScore
            ?? (cachedIsToday ? cachedSnap?.todaySignScore : nil)
            ?? 0

        // 签到：先查今日状态；已签则只记闸门，未签且自动任务开着才 POST（开关关掉后只查不签）
        if !signedToday {
            let status = await fetchSigninStatus()
            if status.continueDays > 0 { continueDays = status.continueDays }
            if status.totalSignCount > 0 { totalSignCount = status.totalSignCount }
            if status.todayScore > 0 { todayScore = status.todayScore }
            if status.signed {
                signedToday = true
            } else if CommunityTask.autoEnabled {
                let sign = await signInIfNeeded()
                if sign.signed { signedToday = true }
                if sign.continueDays > 0 { continueDays = sign.continueDays }
                if sign.todayScore > 0 { todayScore = sign.todayScore }
            }
        }
        if signedToday { WidgetSnapshot.markSignedToday() }

        // 社区只读状态，绝不在小组件/定时刷新里发帖（发帖有账号风险）。
        // App 内的自动执行统一走 SigninStore.runAutoTasksIfNeeded()，带二次确认开关。
        if !communityDone, let uid, !uid.isEmpty {
            communityDone = await CommunityTask.resolveDone(userId: uid)
        }

        snap.signedToday = signedToday
        snap.communityDone = communityDone
        snap.continueDays = continueDays
        snap.totalSignCount = totalSignCount
        snap.todaySignScore = todayScore
        snap.lotteryLeft = lotteryLeft(continueDays)

        let lotteryDue = continueDays > 0 && continueDays % 30 == 0
        var lottery = Lottery()
        lottery.left = snap.lotteryLeft
        // 盲盒领取也是自动操作账号，跟签到开关走。关掉后只显示剩余天数，不发领取请求。
        if lotteryDue, CommunityTask.autoEnabled, !WidgetSnapshot.lotteryClaimedToday() {
            lottery = await claimLottery()
            if lottery.claimed {
                WidgetSnapshot.markLotteryClaimed()
                if lottery.fresh {
                    let body: String
                    if lottery.score > 0 {
                        body = "获得 \(lottery.score) 积分"
                    } else if lottery.text.hasPrefix("盲盒 ") {
                        body = String(lottery.text.dropFirst(3))
                    } else {
                        body = "今日盲盒已领取"
                    }
                    await LocalNotice.post(
                        id: "lottery-\(CommunityTask.todayKey())",
                        title: "盲盒已领取",
                        body: body
                    )
                }
            }
        } else if lotteryDue, let cached = cachedSnap, cachedIsToday {
            lottery.text = cached.lotteryText.isEmpty ? "盲盒可抽" : cached.lotteryText
            lottery.claimed = cached.lotteryClaimed || WidgetSnapshot.lotteryClaimedToday()
            lottery.score = cached.lotteryScore
            lottery.left = 0
        } else if lotteryDue {
            lottery.text = "盲盒可抽"
            lottery.left = 0
        } else {
            lottery.text = continueDays == 0 ? "盲盒30天" : "盲盒\(snap.lotteryLeft)天"
            if let cached = cachedSnap, cachedIsToday, !cached.lotteryText.isEmpty, !lotteryDue {
                lottery.text = cached.lotteryText
            }
        }
        snap.lotteryText = lottery.text
        snap.lotteryClaimed = lottery.claimed
        snap.lotteryScore = lottery.score
        if lottery.left >= 0 {
            snap.lotteryLeft = lottery.left
        }

        let earnedToday = todayScore + (communityDone ? 3 : 0) + (lottery.claimed ? max(lottery.score, 0) : 0)
        let points = await fetchPoints(alreadyToday: earnedToday)
        if points.total > 0 {
            snap.pointsTotal = points.total
            snap.pointsToday = max(points.today, earnedToday)
        } else {
            snap.pointsTotal = cachedSnap?.pointsTotal ?? 0
            snap.pointsToday = max(cachedSnap?.pointsToday ?? 0, earnedToday)
        }

        applyVehicle(&snap, vehicle: vehicle, tire: tire, ride: ride)
        if let battery {
            if battery.soc > 0 || battery.socKnown {
                snap.soc = battery.soc
                snap.socKnown = true
            }
            if battery.range > 0 { snap.rangeKm = battery.range }
            snap.charging = battery.charging
            // V2 是坐垫状态的权威来源，覆盖首页接口可能带来的旧值
            if let seat = battery.seat {
                snap.seatClosed = seat.isClosed ? 1 : 0
                snap.seatAt = seat.sampledAt?.timeIntervalSince1970 ?? snap.updatedAt
            }
        }
        if let cached = cachedSnap, WidgetSnapshot.hasVehicleData(cached) {
            let sameCar = WidgetSnapshot.sameVin(cached.vin, wantedVin ?? snap.vin)
            if sameCar {
                if snap.soc <= 0, !snap.socKnown { snap.soc = cached.soc; snap.socKnown = true }
                if snap.rangeKm <= 0 { snap.rangeKm = cached.rangeKm }
                if snap.name.isEmpty { snap.name = cached.name }
                if snap.vin.isEmpty { snap.vin = cached.vin }
                if snap.imageURL.isEmpty { snap.imageURL = cached.imageURL }
                if snap.todayKm == 0 { snap.todayKm = cached.todayKm }
                if snap.todayMin == 0 { snap.todayMin = cached.todayMin }
            }
        }
        if let wantedVin, !wantedVin.isEmpty, snap.vin.isEmpty {
            snap.vin = wantedVin
        }
        _ = await resolveImage(
            vin: wantedVin ?? vehicle?.vinNo ?? snap.vin,
            url: vehicle?.imageURL ?? URL(string: snap.imageURL)
        )
        snap.imageData = nil

        WidgetSnapshot.write(snap)
        reload()
        return snap
    }

    private static func snapIsToday(_ snap: WidgetSnap?) -> Bool {
        guard let snap, snap.updatedAt > 0 else { return false }
        return Calendar.current.isDateInToday(Date(timeIntervalSince1970: snap.updatedAt))
    }

    // MARK: - Session

    static func hydrateSession() {
        if ZeehoClient.shared.token?.isEmpty != false {
            if let token = WidgetSnapshot.sessionToken(), !token.isEmpty {
                ZeehoClient.shared.token = token
            }
        }
        if ZeehoClient.shared.userId?.isEmpty != false {
            if let uid = WidgetSnapshot.sessionUserId(), !uid.isEmpty {
                ZeehoClient.shared.userId = uid
            }
        }
    }

    private static func reload() {
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.kind)
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: - Vehicle

    private static func fetchBattery(vin: String?, offline: Bool = false) async -> (soc: Int, socKnown: Bool, range: Int, charging: Bool, seat: SeatState?)? {
        guard let vin, !vin.isEmpty else { return nil }
        // 先取 V2：它同时带智能服务状态（serviceRechargeStatus / isRefresh）。
        // 服务到期的车 batteryInfo 只吐冻结快照（实测 refreshTime 停在 8 个月前，
        // SOC 与 V2 不一致），所以必须先判状态再决定发不发 batteryInfo。
        // 小组件刷新不敏感，多一次往返可接受。
        let v2Res = try? await ZeehoClient.shared.get("/v1.0/app/cfmotoserverapp/vehicleHomePageV2/\(vin)")
        let v2Data = (v2Res?["data"] as? [String: Any]) ?? v2Res
        let serviceStatus = "\(v2Data?["serviceRechargeStatus"] ?? "")".trimmingCharacters(in: .whitespaces)
        let isRefresh = "\(v2Data?["isRefresh"] ?? "")".trimmingCharacters(in: .whitespaces).lowercased()
        let noService = serviceStatus == "1" || isRefresh == "false"

        var infoRes: [String: Any]?
        if !offline, !noService {
            infoRes = try? await ZeehoClient.shared.get("/v1.0/app/cfmotoserverapp/batteryInfo/\(vin)")
        }
        let seat = v2Res.flatMap { Vehicle.parseSeat(from: $0) }
        var items = noService ? [] : BatteryInfo.parse(infoRes ?? [:])
        let skeleton = BatteryInfo.parse(v2Res ?? [:])
        if let live = items.first, let frame = skeleton.first {
            items = [frame.merged(with: live)]
        } else if items.isEmpty {
            items = skeleton
        }
        guard let battery = items.first else { return nil }
        return (battery.level, battery.levelKnown, battery.rangeKm ?? 0, battery.isLiveCharging, seat)
    }

    private static func fetchVehicle(hint: Vehicle?, wanted: String?) async -> Vehicle? {
        let wanted = wanted ?? WidgetSnapshot.selectedVin() ?? hint?.vinNo
        if wanted == nil || wanted?.isEmpty == true {
            if let hint { return hint }
            return nil
        }
        guard let vin = wanted, !vin.isEmpty else { return nil }
        var picked: Vehicle? = WidgetSnapshot.sameVin(hint?.vinNo, vin) ? hint : nil
        if let res = try? await ZeehoClient.shared.get("/v1.0/app/cfmotoserverapp/vehicleHomePageV2/\(vin)") {
            let code = ZeehoClient.codeString(res["code"])
            if code.isEmpty || code == "10000",
               var json = detailPayload(res) {
                json["vinNo"] = vin
                if let nested = json["vehicleInfo"] as? [String: Any] {
                    json.merge(nested) { current, _ in current }
                }
                if let parsed = Vehicle(json: json) {
                    picked = (picked ?? parsed).merged(with: parsed)
                }
            }
        }
        if let picked, WidgetSnapshot.sameVin(picked.vinNo, vin) { return picked }
        if let res = try? await ZeehoClient.shared.get("/v1.0/app/cfmotoserverapp/vehicle/list") {
            let list = Vehicle.list(from: res)
            if let hit = list.first(where: { WidgetSnapshot.sameVin($0.vinNo, vin) }) {
                return (picked ?? hit).merged(with: hit)
            }
        }
        return WidgetSnapshot.sameVin(hint?.vinNo, vin) ? hint : nil
    }

    private static func fetchTire(vin: String?) async -> TireReading? {
        guard let vin, !vin.isEmpty else { return nil }
        return await TireService.fetch(vin: vin)
    }

    private static func fetchRide(vin: String?) async -> RideTrackService.RideExtra? {
        guard let vin, !vin.isEmpty else { return nil }
        return await RideTrackService.rideExtra(vin: vin)
    }

    private static func detailPayload(_ response: [String: Any]) -> [String: Any]? {
        let raw = response["data"] ?? response
        if let dict = raw as? [String: Any] { return dict }
        if let first = (raw as? [[String: Any]])?.first { return first }
        return nil
    }

    private static func applyVehicle(
        _ snap: inout WidgetSnap,
        vehicle: Vehicle?,
        tire: TireReading?,
        ride: RideTrackService.RideExtra?
    ) {
        guard let vehicle else { return }
        if let wanted = WidgetSnapshot.selectedVin(), !wanted.isEmpty,
           !WidgetSnapshot.sameVin(vehicle.vinNo, wanted) {
            return
        }
        if !vehicle.name.isEmpty { snap.name = vehicle.name }
        if !vehicle.vinNo.isEmpty { snap.vin = vehicle.vinNo }
        if vehicle.soc > 0 || vehicle.socKnown {
            snap.soc = vehicle.soc
            snap.socKnown = true
        }
        if vehicle.rangeKm > 0 { snap.rangeKm = vehicle.rangeKm }
        snap.charging = vehicle.isCharging
        snap.locked = vehicle.isLocked
        snap.online = vehicle.isOnline
        if let seat = vehicle.seat {
            snap.seatClosed = seat.isClosed ? 1 : 0
            snap.seatAt = seat.sampledAt?.timeIntervalSince1970 ?? snap.updatedAt
        }
        if vehicle.totalMileKm > 0 { snap.totalMile = vehicle.totalMileKm }
        snap.monthMile = vehicle.monthMileage ?? snap.monthMile
        if let url = vehicle.imageURL?.absoluteString, !url.isEmpty {
            snap.imageURL = url
        }
        if let km = ride?.todayKm { snap.todayKm = km }
        if let minutes = ride?.todayMin { snap.todayMin = minutes }
        if let km = ride?.lastKm { snap.lastKm = km }
        if let minutes = ride?.lastMin { snap.lastMin = minutes }
        if let accel = ride?.todayAccel { snap.accel = accel }
        if let brake = ride?.todayBrake { snap.brake = brake }
        if let peak = ride?.todayMaxSpeed { snap.maxSpeed = Int(peak.rounded()) }
        let formatted = WidgetSnapshot.tireCaption(tire)
        if formatted.bound {
            snap.tireText = formatted.text
            snap.tireBound = true
        } else if vehicle.hasTirePressure, let kpa = vehicle.tireRearKpa ?? vehicle.tireFrontKpa {
            snap.tireText = String(format: "%.1fbar", kpa / 100)
            snap.tireBound = true
        }
    }

    // MARK: - Sign in / community

    private struct TaskStatus {
        var signed = false
        var community = false
        var continueDays = 0
        var totalSignCount = 0
        var todayScore = 0
    }

    private static func fetchSigninStatus() async -> TaskStatus {
        var status = TaskStatus()
        if let res = try? await H5Client.get("/cfmotoservermine/H5/signin/info") {
            var raw = res
            if ZeehoClient.codeString(raw["code"]) != "10000" {
                raw = (try? await H5Client.get("/cfmotoservermine/H5/signin")) ?? raw
            }
            if ZeehoClient.codeString(raw["code"]) == "10000",
               let info = SigninInfo.parse(raw["data"]) {
                status.continueDays = info.continueDays
                status.todayScore = info.todayRuleScore
                status.signed = info.signedInToday
                if status.totalSignCount == 0 { status.totalSignCount = info.days }
            }
        }
        return status
    }

    private static func signInIfNeeded() async -> (signed: Bool, continueDays: Int, todayScore: Int) {
        guard let res = try? await H5Client.post("/cfmotoservermine/H5/signin") else {
            return (false, 0, 0)
        }
        let code = ZeehoClient.codeString(res["code"])
        let message = "\(res["message"] ?? res["msg"] ?? "")"
        let already = code == "repeatedly_operation"
            || message.contains("已签")
            || message.contains("重复")
        let ok = code == "10000" || already
        let data = res["data"] as? [String: Any]
        let continueDays = Int("\(data?["continueDays"] ?? data?["days"] ?? 0)") ?? 0
        let todayScore = Int("\(data?["integralScore"] ?? data?["integral"] ?? 0)") ?? 0
        return (ok, continueDays, todayScore)
    }

    // MARK: - 30 天盲盒

    private struct Lottery {
        var text = ""
        var claimed = false
        /// 这次请求真正领到了，不是服务端回复「已经领过」
        var fresh = false
        var score = 0
        var left = -1
    }

    private static func lotteryLeft(_ continueDays: Int) -> Int {
        if continueDays <= 0 { return 30 }
        if continueDays % 30 == 0 { return 0 }
        return 30 - (continueDays % 30)
    }

    /// 仅盲盒日且今天还没领过才调用。
    private static func claimLottery() async -> Lottery {
        var result = Lottery()
        result.left = 0
        var lotteryQuery = H5Client.mineQuery
        lotteryQuery["boxType"] = "0"
        lotteryQuery["version"] = "v2"
        if let parsed = parseLottery(
            try? await H5Client.get("/cfmotoservermine/H5/signin/lottery", query: lotteryQuery)
        ) {
            return parsed
        }

        var query = H5Client.mineQuery
        query["supplementDate"] = CommunityTask.todayKey()
        for path in [
            "/cfmotoservermine/H5/signin/supplementPrize",
            "/cfmotoservermine/signin/supplementPrize"
        ] {
            if let parsed = parseLottery(try? await H5Client.get(path, query: query)) {
                return parsed
            }
        }
        result.text = "盲盒可抽"
        return result
    }

    private static func parseLottery(_ res: [String: Any]?) -> Lottery? {
        guard let res else { return nil }
        let code = ZeehoClient.codeString(res["code"])
        let message = "\(res["message"] ?? res["msg"] ?? "")"
        let already = message.contains("已领") || message.contains("已抽") || message.contains("重复")
        let ok = code == "10000" || already
        guard ok else { return nil }
        var result = Lottery()
        result.left = 0
        result.claimed = true
        let data = res["data"] as? [String: Any]
        result.score = Int("\(data?["integral"] ?? data?["integralScore"] ?? data?["score"] ?? 0)") ?? 0
        let name = "\(data?["prizesName"] ?? data?["prizeName"] ?? "")"
        if already {
            result.text = "盲盒已领"
        } else if result.score > 0 {
            result.fresh = true
            result.text = "盲盒+\(result.score)"
        } else if !name.isEmpty {
            result.fresh = true
            result.text = "盲盒 \(name)"
        } else {
            result.fresh = true
            result.text = "盲盒已领"
        }
        return result
    }

    // MARK: - Points

    private static func fetchPoints(alreadyToday: Int) async -> (total: Int, today: Int) {
        var total = await fetchIntegralTotal()
        if total == 0 {
            total = await fetchSettingScore()
        }
        guard total > 0 else { return (0, max(0, alreadyToday)) }

        let todayKey = CommunityTask.todayKey()
        let defaults = WidgetSnapshot.suiteDefaults()
        let versionKey = "widget_points_baseline_v3"
        let baselineDate = defaults?.string(forKey: "widget_points_baseline_date") ?? ""
        var baseline = defaults?.integer(forKey: "widget_points_baseline") ?? 0
        let needReset = defaults?.bool(forKey: versionKey) != true || baselineDate != todayKey
        if needReset {
            baseline = max(0, total - max(0, alreadyToday))
            defaults?.set(true, forKey: versionKey)
            defaults?.set(todayKey, forKey: "widget_points_baseline_date")
            defaults?.set(baseline, forKey: "widget_points_baseline")
            defaults?.synchronize()
        }
        return (total, max(0, total - baseline, alreadyToday))
    }

    /// 新鲜度守卫 + 在途合流：signin.refresh / signin.syncWidget / WidgetSnapshot.publish
    /// 多路触发 refresh（HAR 实锤冷启动 2 秒内 totalIntegral 打 3 次），30 秒内复用缓存。
    private static var integralCache: (value: Int, at: Date)?
    private static var integralInFlight: Task<Int, Never>?

    private static func fetchIntegralTotal() async -> Int {
        if let hit = integralCache, Date().timeIntervalSince(hit.at) < 30 {
            return hit.value
        }
        if let running = integralInFlight {
            return await running.value
        }
        let task = Task<Int, Never> {
            guard let res = try? await ZeehoClient.shared.get("/v1.0/mine/cfmotoservermine/integral/totalIntegral") else {
                return 0
            }
            return parseIntegral(res)
        }
        integralInFlight = task
        let result = await task.value
        integralInFlight = nil
        if result > 0 {
            integralCache = (result, Date())
        }
        return result
    }

    private static func fetchSettingScore() async -> Int {
        guard let uid = ZeehoClient.shared.userId, !uid.isEmpty else { return 0 }
        let encoded = uid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? uid
        guard let res = try? await ZeehoClient.shared.get("/v1.0/mine/cfmotoservermine/setting/\(encoded)") else {
            return 0
        }
        return parseIntegral(res)
    }

    private static func parseIntegral(_ res: [String: Any]) -> Int {
        let data = res["data"]
        if let number = data as? NSNumber { return number.intValue }
        if let number = data as? Int { return number }
        if let number = data as? Double { return Int(number) }
        if let text = data as? String { return firstInt(text) }
        let map = data as? [String: Any]
        return firstInt(
            map?["score"],
            map?["integralTotal"],
            map?["totalIntegral"],
            map?["integral"],
            map?["point"],
            map?["points"],
            map?["totalScore"],
            map?["userScore"],
            res["score"],
            res["integralTotal"],
            res["totalIntegral"]
        )
    }

    private static func firstInt(_ values: Any?...) -> Int {
        for value in values {
            guard let value, !(value is NSNull) else { continue }
            if let number = value as? NSNumber { return number.intValue }
            if let number = value as? Int { return number }
            let text = "\(value)".trimmingCharacters(in: .whitespaces)
            if text.isEmpty || text == "<null>" { continue }
            if let number = Int(text) { return number }
            if let number = Double(text) { return Int(number) }
        }
        return 0
    }

    private static func resolveImage(vin: String?, url: URL?) async -> Data? {
        if let cached = WidgetSnapshot.loadImage(vin), !cached.isEmpty {
            return cached
        }
        guard let url else { return WidgetSnapshot.loadImage(vin) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.cachePolicy = .returnCacheDataElseLoad
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              !data.isEmpty else {
            return WidgetSnapshot.loadImage(vin)
        }
        WidgetSnapshot.saveImage(data, vin: vin)
        return WidgetSnapshot.loadImage(vin) ?? data
    }
}

/// App 与小组件共用的本地通知。没授权就静默跳过，不改角标。
enum LocalNotice {
    static func post(id: String, title: String, body: String) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized
                || settings.authorizationStatus == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        try? await center.add(request)
    }
}
