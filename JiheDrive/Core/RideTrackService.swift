import Foundation

/// 骑行数据接口
/// - 按次明细（逐趟列表主数据源）：GET /ridetrack_v2，参数必须保持 1.6.8(build384)
///   原味 5 个：vinNo/page/pageSize/startTime/endTime（yyyy-MM，按天升序翻页）。
///   2026-12-12 起网关对 startDate/endDate/startDateTime/endDateTime 参数级 40000
///   拉黑（这组是 384 之后才加的，384 里根本没有），不要再往查询里放任何日期参数。
///   每趟记录自带 trackThumbnails 预览图与 startAddr/endAddr 地址，parse() 直接解析。
/// - 月历：GET /rideMonthInfo?vinNo=&month=yyyy.MM（点分隔），给「某天有里程但明细还没翻到」兜底
enum RideTrackService {

    private static let dashedDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let dashedMonth: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM"
        return formatter
    }()

    // MARK: - 按次明细

    static func tracks(
        vin: String,
        days: Int = 30,
        page: Int = 1,
        pageSize: Int = 50
    ) async -> [RideTrack]? {
        let calendar = Calendar.current
        let today = Date()
        guard let from = calendar.date(byAdding: .day, value: -(max(days, 1) - 1), to: today) else {
            return nil
        }
        return await tracks(vin: vin, from: from, to: today, page: page, pageSize: pageSize)
    }

    /// 整月按次行程（分页拼齐）
    static func monthTracks(vin: String, month: Date) async -> [RideTrack]? {
        let calendar = Calendar.current
        var components = calendar.dateComponents([.year, .month], from: month)
        components.day = 1
        guard let start = calendar.date(from: components),
              let next = calendar.date(byAdding: .month, value: 1, to: start),
              let last = calendar.date(byAdding: .day, value: -1, to: next) else {
            return nil
        }
        let end = min(last, Date())
        var all: [RideTrack] = []
        var seen = Set<String>()
        // 接口按天分组翻页：第一页常常只有 1 号几天行程（< pageSize），不能当「已经拉完」
        for page in 1...16 {
            guard let batch = await tracks(vin: vin, from: start, to: end, page: page, pageSize: 50) else {
                return all.isEmpty ? nil : all
            }
            if batch.isEmpty { break }
            var added = 0
            for track in batch where seen.insert(track.id).inserted {
                all.append(track)
                added += 1
            }
            if added == 0 { break }
        }
        return all
    }

    static func durationText(_ minutes: Int) -> String {
        guard minutes > 0 else { return "--" }
        if minutes < 60 { return "\(minutes)min" }
        let hours = minutes / 60
        let rest = minutes % 60
        if rest == 0 { return "\(hours)h" }
        return "\(hours)h\(rest)min"
    }

    /// 按次拉取结果（带服务端状态，供 UI 显示真实错误码而非笼统"暂无记录"）
    struct TrackFetch {
        var tracks: [RideTrack]
        var code: String?
        var message: String?
        var failed: Bool {
            guard let code, !code.isEmpty else { return false }
            return code != "10000"
        }
    }

    /// 按日期区间拉按次行程，返回带服务端 code/message。
    /// 参数必须保持 1.6.8(build384) 原味 5 个：vinNo/page/pageSize/startTime/endTime
    /// （yyyy-MM，接口按天升序翻页）。后来加的 startDate/endDate/startDateTime/endDateTime
    /// 自 2026-12-12 起被网关参数级 40000 拉黑（带一个字都拒），别再往查询里放日期参数。
    static func fetchTracks(
        vin: String,
        from: Date,
        to: Date,
        page: Int = 1,
        pageSize: Int = 50
    ) async -> TrackFetch {
        let query = [
            "vinNo": vin,
            "startTime": dashedMonth.string(from: from),
            "endTime": dashedMonth.string(from: to),
            "page": "\(page)",
            "pageSize": "\(pageSize)"
        ]

        let response: [String: Any]
        do {
            response = try await ZeehoClient.shared.get(
                "/v1.0/app/cfmotoserverapp/ridetrack_v2",
                query: query
            )
        } catch is CancellationError {
            return TrackFetch(tracks: [], code: nil, message: nil)
        } catch {
            return TrackFetch(tracks: [], code: "NET", message: error.localizedDescription)
        }

        let code = ZeehoClient.codeString(response["code"])
        guard code.isEmpty || code == "10000" else {
            return TrackFetch(tracks: [], code: code, message: ZeehoClient.errorText(response))
        }
        return TrackFetch(tracks: parse(response["data"]), code: code.isEmpty ? "10000" : code, message: nil)
    }

    /// 按日期区间拉按次行程（旧签名，内部走 fetchTracks）
    static func tracks(
        vin: String,
        from: Date,
        to: Date,
        page: Int = 1,
        pageSize: Int = 50
    ) async -> [RideTrack]? {
        await fetchTracks(vin: vin, from: from, to: to, page: page, pageSize: pageSize).tracks
    }

    private static let dottedDayStamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy.MM.dd"
        return formatter
    }()

    /// 今日按趟明细：整月翻页（384 同款 5 参数，按天升序）翻到今天为止，取今天的趟。
    /// ridetrack_v2 不支持按天精度（startTime=yyyy-MM-dd 回空），按天只能从整月翻页里过滤。
    static func todayTracks(vin: String) async -> [RideTrack] {
        let stamp = dottedDayStamp.string(from: Date())
        var collected: [RideTrack] = []
        var seen = Set<String>()
        var page = 1
        while page <= 16 {
            let fetch = await fetchTracks(vin: vin, from: Date(), to: Date(), page: page, pageSize: 50)
            if Task.isCancelled || fetch.failed || fetch.tracks.isEmpty { break }
            for track in fetch.tracks where seen.insert(track.id).inserted {
                if track.dayKey == stamp { collected.append(track) }
            }
            let lastDay = fetch.tracks.compactMap(\.dayKey).max() ?? ""
            if lastDay >= stamp { break }
            page += 1
        }
        return collected
    }

    /// data 可能是 [{ dayTime, historyList: [...] }]，也可能是单日对象或 { list: [...] }
    static func parse(_ data: Any?) -> [RideTrack] {
        let groups: [[String: Any]] = {
            if let array = data as? [[String: Any]] { return array }
            if let mixed = data as? [Any] {
                return mixed.compactMap { $0 as? [String: Any] }
            }
            guard let dict = data as? [String: Any] else { return [] }
            if let list = dict["list"] as? [[String: Any]]
                ?? dict["records"] as? [[String: Any]]
                ?? dict["dayList"] as? [[String: Any]] {
                return list
            }
            if dict["historyList"] != nil || dict["rideId"] != nil || dict["trajectory"] != nil {
                return [dict]
            }
            let numbered = dict.keys.compactMap(Int.init).sorted().compactMap { dict["\($0)"] as? [String: Any] }
            return numbered
        }()

        var items: [[String: Any]] = []
        for group in groups {
            let day = text(group["dayTime"] ?? group["date"])
            let history = (group["historyList"]
                ?? group["rideRocordList"]
                ?? group["rideList"]
                ?? group["recordList"]) as? [[String: Any]]
            if let history {
                for row in history {
                    var copy = row
                    if let day { copy["_groupDay"] = day }
                    items.append(copy)
                }
            } else if group["rideId"] != nil || group["trajectory"] != nil {
                items.append(group)
            }
        }

        let pairs = items.enumerated().compactMap { index, item -> (String, RideTrack)? in
            let samples = trajectory(item["trajectory"])
            let points = samples.map { $0.coordinate }
            let mileage = Vehicle.doubleValue(item["rideMileage"] ?? item["mileage"] ?? item["distance"]) ?? 0
            let minutes = Int(Vehicle.doubleValue(item["ridingTimeUnitMinute"] ?? item["ridingTimeDayUnitMinute"]) ?? 0)
            // 列表可无轨迹（只显示里程/时长）；回放页再筛 points.count > 1
            guard points.count > 1 || mileage > 0 || minutes > 0 else { return nil }

            let start = text(item["startTime"] ?? item["beginTime"] ?? item["rideBeginTime"])
            let end = text(item["endTime"] ?? item["finishTime"] ?? item["rideEndTime"])
            let energy = parseEnergy(item)
            let sampleSpeeds = samples.map(\.speed)
            let peak = Vehicle.doubleValue(item["maxSpeed"])
                ?? Vehicle.doubleValue(item["highestSpeed"])
                ?? sampleSpeeds.max()
            let track = RideTrack(
                id: text(item["rideId"] ?? item["id"]) ?? "ride-\(index)",
                startTime: display(start),
                mileage: mileage,
                durationMinutes: max(minutes, points.count > 1 ? 1 : 0),
                points: points,
                endTime: display(end),
                maxSpeed: peak.flatMap { $0 > 0 ? $0 : nil },
                startAddress: address(item["startAddr"] ?? item["startAddress"]),
                endAddress: address(item["endAddr"] ?? item["endAddress"]),
                speedSamples: sampleSpeeds,
                accelTimes: Int(Vehicle.doubleValue(
                    item["accelerationTimes"] ?? item["accelerationTimesDay"]
                ) ?? 0),
                brakeTimes: Int(Vehicle.doubleValue(
                    item["brakesTimes"] ?? item["brakesTimesDay"] ?? item["brakeTimes"]
                ) ?? 0),
                bendTimes: Int(Vehicle.doubleValue(
                    item["bendingTimes"] ?? item["bendingTimesDay"] ?? item["bendTimes"]
                ) ?? 0),
                thumbnailURL: remoteURL(
                    item["trackThumbnails"]
                        ?? item["trackThumbnail"]
                        ?? item["thumbnail"]
                        ?? item["thumbUrl"]
                        ?? item["rideThumbnail"]
                ),
                dayKey: dayKey(start)
                    ?? dayKey(item["dayTime"] ?? item["date"] ?? item["_groupDay"]),
                socUsed: energy.soc,
                energyWh: energy.wh,
                timestamps: samples.map(\.time),
                startedAt: unixDate(start),
                endedAt: unixDate(end)
            )
            return (start ?? "", track)
        }

        return pairs.sorted { $0.0 > $1.0 }.map { $0.1 }
    }

    // MARK: - 单日汇总

    struct DaySummary {
        var mileage: Double
        var minutes: Int
        var maxSpeed: Double
        var accelTimes: Int
        var brakeTimes: Int
        var bendTimes: Int
    }

    /// 车辆页双卡：最近骑行 + 今日
    struct RideExtra {
        var lastKm: Double?
        var lastMin: Int?
        var todayKm: Double?
        var todayMin: Int?
        var todayMaxSpeed: Double?
        var todayAccel: Int?
        var todayBrake: Int?
        var todayBend: Int?
        var recentKm: [Double] = []
        var recentMin: [Int] = []
    }

    /// 今日骑行汇总。2026-12-09 起 rideDayInfo 被网关单独 30121 permit error（UA 回退后
    /// ridetrack_v2 已恢复、它仍拒——抓包实锤），换官方 App 在用的 rideInfo（脱壳文档 #145，
    /// 只带 vinNo，返回当日统计，字段名与 rideDayInfo 完全一致且是其超集）。
    /// 所有调用方都只查今天，date 参数不再下发。
    static func daySummary(vin: String) async -> DaySummary? {
        let query = ["vinNo": vin]
        let response: [String: Any]
        do {
            response = try await ZeehoClient.shared.get(
                "/v1.0/app/cfmotoserverapp/rideInfo",
                query: query
            )
        } catch is CancellationError {
            return nil
        } catch {
            return nil
        }

        let code = ZeehoClient.codeString(response["code"])
        guard code.isEmpty || code == "10000" else { return nil }
        guard let data = unwrapMap(response["data"]) else { return nil }

        let maxSpeed = Vehicle.doubleValue(data["maxSpeed"])
            ?? Vehicle.doubleValue(data["maxSpeedDay"])
            ?? Vehicle.doubleValue(data["highestSpeed"])
            ?? Vehicle.doubleValue(data["rideMaxSpeed"])
            ?? 0
        return DaySummary(
            mileage: Vehicle.doubleValue(data["rideMileageDay"] ?? data["rideMileage"]) ?? 0,
            minutes: Int(Vehicle.doubleValue(
                data["ridingTimeDayUnitMinute"]
                    ?? data["ridingTimeUnitMinute"]
                    ?? data["ridingTimeDay"]
                    ?? data["rideTimeDay"]
                    ?? data["ridingTime"]
            ) ?? 0),
            maxSpeed: maxSpeed,
            accelTimes: Int(Vehicle.doubleValue(
                data["accelerationTimesDay"] ?? data["accelerationTimes"]
            ) ?? 0),
            brakeTimes: Int(Vehicle.doubleValue(
                data["brakesTimesDay"] ?? data["brakesTimes"] ?? data["brakeTimes"]
            ) ?? 0),
            bendTimes: Int(Vehicle.doubleValue(
                data["bendingTimesDay"] ?? data["bendingTimes"] ?? data["bendTimes"]
            ) ?? 0)
        )
    }

    /// 月历里程：rideMonthInfo，month 用 yyyy.MM
    struct MonthDay: Identifiable {
        var id: String { date }
        let date: String
        let mileage: Double
        let minutes: Int
    }

    /// 失败/取消返回 nil，调用方应保留旧数据；空月返回 []
    static func monthInfo(vin: String, month: Date = Date()) async -> [MonthDay]? {
        let query = [
            "vinNo": vin,
            "month": dottedMonth.string(from: month)
        ]
        let response: [String: Any]
        do {
            response = try await ZeehoClient.shared.get(
                "/v1.0/app/cfmotoserverapp/rideMonthInfo",
                query: query
            )
        } catch is CancellationError {
            return nil
        } catch {
            return await monthFromTracks(vin: vin, month: month)
        }
        let code = ZeehoClient.codeString(response["code"])
        guard code.isEmpty || code == "10000" else {
            return await monthFromTracks(vin: vin, month: month)
        }

        let raw = response["data"]
        let list: [[String: Any]]
        if let array = raw as? [[String: Any]] {
            list = array
        } else if let dict = raw as? [String: Any] {
            list = (dict["rideRecordList"] as? [[String: Any]])
                ?? (dict["list"] as? [[String: Any]])
                ?? (dict["records"] as? [[String: Any]])
                ?? (dict["dayList"] as? [[String: Any]])
                ?? []
        } else {
            list = []
        }

        let parsed = list.compactMap { item -> MonthDay? in
            let rawDate = text(item["date"] ?? item["dayTime"] ?? item["rideDate"]) ?? ""
            let date = dottedDate(rawDate)
            let mileage = Vehicle.doubleValue(item["rideMileage"] ?? item["rideMileageDay"] ?? item["mileage"]) ?? 0
            let minutes = Int(Vehicle.doubleValue(item["ridingTimeUnitMinute"] ?? item["ridingTimeDayUnitMinute"]) ?? 0)
            guard !date.isEmpty else { return nil }
            return MonthDay(date: date, mileage: mileage, minutes: minutes)
        }
        if !parsed.isEmpty { return parsed }
        // 共享车月汇总常为空，改用当月 ridetrack_v2 按天汇总（同样走轨迹接口）
        return await monthFromTracks(vin: vin, month: month)
    }

    private static func monthFromTracks(vin: String, month: Date) async -> [MonthDay]? {
        let calendar = Calendar.current
        guard let start = calendar.date(from: calendar.dateComponents([.year, .month], from: month)),
              let monthEnd = calendar.date(byAdding: DateComponents(month: 1, day: -1), to: start) else {
            return []
        }
        let end = min(monthEnd, Date())
        guard let tracks = await tracks(vin: vin, from: start, to: end, pageSize: 80) else {
            return Task.isCancelled ? nil : []
        }

        var buckets: [String: (km: Double, min: Int)] = [:]
        let display = DateFormatter()
        display.locale = Locale(identifier: "en_US_POSIX")
        display.dateFormat = "yyyy.MM.dd"
        let parse = DateFormatter()
        parse.locale = Locale(identifier: "en_US_POSIX")
        parse.dateFormat = "yyyy-MM-dd HH:mm:ss"

        let year = calendar.component(.year, from: month)
        for track in tracks {
            let raw = track.startTime ?? ""
            let day: String
            if let date = parse.date(from: raw) ?? parse.date(from: String(raw.prefix(19))) {
                day = display.string(from: date)
            } else {
                let head = raw.split(separator: " ").first.map(String.init) ?? raw
                let bits = head.split(separator: ".").map(String.init)
                if bits.count >= 3, bits[0].count == 4 {
                    day = bits.prefix(3).joined(separator: ".")
                } else if bits.count >= 2, let monthNum = Int(bits[0]), let dayNum = Int(bits[1]) {
                    day = String(format: "%04d.%02d.%02d", year, monthNum, dayNum)
                } else {
                    continue
                }
            }
            var bucket = buckets[day] ?? (0, 0)
            bucket.km += track.mileage
            bucket.min += track.durationMinutes
            buckets[day] = bucket
        }
        return buckets.map { MonthDay(date: $0.key, mileage: $0.value.km, minutes: $0.value.min) }
            .sorted { $0.date < $1.date }
    }

    private static let dottedMonth: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy.MM"
        return formatter
    }()

    /// 新鲜度守卫 + 在途合流：冷启动一次会话里 loadRideSummary（.task 生命周期）/
    /// 回前台刷新 / WidgetLiveSync.fetchRide 三路并发触发（HAR 实锤 2 秒内
    /// rideInfo/homeRideInfo 各打 3 次），8 秒内拉过直接复用缓存。
    private static var rideExtraCache: [String: RideExtra] = [:]
    private static var rideExtraLoadedAt: [String: Date] = [:]
    private static var rideExtraInFlight: [String: Task<RideExtra?, Never>] = [:]

    /// 面板骑行卡权威数据源：homeRideInfo（最近）+ rideDayInfo（今日时长/极速/行为）
    /// 取消时返回 nil，调用方不要覆盖旧数据
    static func rideExtra(vin: String) async -> RideExtra? {
        if Task.isCancelled { return nil }
        if let last = rideExtraLoadedAt[vin], Date().timeIntervalSince(last) < 8,
           let cached = rideExtraCache[vin] {
            return cached
        }
        if let running = rideExtraInFlight[vin] {
            return await running.value
        }
        let task = Task<RideExtra?, Never> { await rideExtraFresh(vin: vin) }
        rideExtraInFlight[vin] = task
        let result = await task.value
        rideExtraInFlight[vin] = nil
        return result
    }

    private static func rideExtraFresh(vin: String) async -> RideExtra? {
        if Task.isCancelled { return nil }
        var extra = RideExtra()

        do {
            let response = try await ZeehoClient.shared.get(
                "/v1.0/app/cfmotoserverapp/homeRideInfo",
                query: ["vinNo": vin]
            )
            let code = ZeehoClient.codeString(response["code"])
            if code.isEmpty || code == "10000",
               let data = unwrapMap(response["data"]) {
                let mileages = (data["mileages"] as? [Any])?
                    .compactMap { Vehicle.doubleValue($0) }
                    .filter { $0 > 0 } ?? []
                let times = (data["ridingTimes"] as? [Any])?
                    .compactMap { Vehicle.doubleValue($0).map { Int($0) } }
                    .filter { $0 > 0 } ?? []

                extra.lastKm = positive(Vehicle.doubleValue(data["lastRideMileage"]))
                    ?? mileages.last
                extra.lastMin = positiveInt(
                    Vehicle.doubleValue(data["lastRidingTimeUnitMinute"])
                        ?? Vehicle.doubleValue(data["lastRidingTime"])
                ) ?? times.last
                extra.todayKm = positive(Vehicle.doubleValue(data["rideMileageDay"]))
                extra.todayMin = positiveInt(
                    Vehicle.doubleValue(data["ridingTimeDayUnitMinute"])
                        ?? Vehicle.doubleValue(data["ridingTimeUnitMinute"])
                        ?? Vehicle.doubleValue(data["ridingTimeDay"])
                )
                extra.todayMaxSpeed = positive(
                    Vehicle.doubleValue(data["maxSpeed"])
                        ?? Vehicle.doubleValue(data["maxSpeedDay"])
                        ?? Vehicle.doubleValue(data["highestSpeed"])
                )
                extra.recentKm = mileages
                extra.recentMin = times
            }
        } catch is CancellationError {
            return nil
        } catch {
            // 主接口失败仍继续拉当日汇总
        }

        if Task.isCancelled { return nil }
        if let day = await daySummary(vin: vin) {
            if day.mileage > 0 { extra.todayKm = day.mileage }
            extra.todayMin = day.minutes > 0 ? day.minutes : extra.todayMin
            extra.todayMaxSpeed = day.maxSpeed > 0 ? day.maxSpeed : extra.todayMaxSpeed
            extra.todayAccel = day.accelTimes
            extra.todayBrake = day.brakeTimes
            extra.todayBend = day.bendTimes
        } else if Task.isCancelled {
            return nil
        }

        // 今日里程有了但时长/极速仍缺时，再用今日按趟明细补齐（整月翻页过滤今天）
        let needTracks = extra.todayMin == nil || extra.todayMaxSpeed == nil
        if needTracks {
            let dayTracks = await todayTracks(vin: vin)
            if !dayTracks.isEmpty {
                let mins = dayTracks.reduce(0) { $0 + $1.durationMinutes }
                if mins > 0, extra.todayMin == nil || extra.todayMin == 0 {
                    extra.todayMin = mins
                }
                if extra.todayKm == nil {
                    let km = dayTracks.reduce(0.0) { $0 + $1.mileage }
                    if km > 0 { extra.todayKm = km }
                }
                if extra.todayMaxSpeed == nil {
                    let peak = dayTracks.compactMap { track -> Double? in
                        if let max = track.maxSpeed, max > 0 { return max }
                        return track.speedSamples.max()
                    }.max() ?? 0
                    if peak > 0 { extra.todayMaxSpeed = peak }
                }
                let accel = dayTracks.reduce(0) { $0 + $1.accelTimes }
                let brake = dayTracks.reduce(0) { $0 + $1.brakeTimes }
                let bend = dayTracks.reduce(0) { $0 + $1.bendTimes }
                if accel > 0 { extra.todayAccel = accel }
                if brake > 0 { extra.todayBrake = brake }
                if bend > 0 { extra.todayBend = bend }
            } else if Task.isCancelled {
                return nil
            }
        }

        rideExtraCache[vin] = extra
        rideExtraLoadedAt[vin] = Date()
        return extra
    }

    private static func positive(_ value: Double?) -> Double? {
        guard let value, value > 0 else { return nil }
        return value
    }

    private static func positiveInt(_ value: Double?) -> Int? {
        guard let value, value > 0 else { return nil }
        return Int(value)
    }

    // MARK: - 解析工具

    /// trajectory = "lng,lat,speed,ts,x" 用 & 连接
    private struct Sample {
        let coordinate: Coordinate
        let speed: Double
        let time: TimeInterval
    }

    private static func trajectory(_ raw: Any?) -> [Sample] {
        guard let text = raw as? String, !text.isEmpty else { return [] }
        return text.split(separator: "&").compactMap { segment in
            let parts = segment.split(separator: ",")
            guard parts.count >= 2,
                  let lng = Double(String(parts[0]).trimmingCharacters(in: .whitespaces)),
                  let lat = Double(String(parts[1]).trimmingCharacters(in: .whitespaces)),
                  abs(lat) > 0.0001,
                  abs(lng) > 0.0001 else { return nil }
            let speed = parts.count >= 3
                ? (Double(String(parts[2]).trimmingCharacters(in: .whitespaces)) ?? 0)
                : 0
            let stamp = parts.count >= 4
                ? (Double(String(parts[3]).trimmingCharacters(in: .whitespaces)) ?? 0)
                : 0
            let unix: TimeInterval = {
                if stamp > 1e12 { return stamp / 1000 }
                if stamp > 1e9 { return stamp }
                return 0
            }()
            return Sample(
                coordinate: Coordinate(latitude: lat, longitude: lng),
                speed: speed,
                time: unix
            )
        }
    }

    /// "2026.11.13 08:12:33" / "2026-11-13 08:12" → Unix 秒
    private static func unixDate(_ raw: String?) -> TimeInterval? {
        guard let raw, !raw.isEmpty else { return nil }
        let normalized = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ".", with: "-")
            .replacingOccurrences(of: "T", with: " ")
        let formats = ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: String(normalized.prefix(19))) {
                return date.timeIntervalSince1970
            }
        }
        return nil
    }

    private static func unwrapMap(_ raw: Any?) -> [String: Any]? {
        if let dict = raw as? [String: Any] {
            if let nested = dict["rideDayInfo"] as? [String: Any] { return nested }
            if let nested = dict["day"] as? [String: Any] { return nested }
            if let nested = dict["data"] as? [String: Any] { return nested }
            return dict
        }
        if let list = raw as? [[String: Any]] { return list.first }
        return nil
    }

    private static func text(_ raw: Any?) -> String? {
        guard let raw else { return nil }
        if let number = raw as? NSNumber { return number.stringValue }
        let value = "\(raw)".trimmingCharacters(in: .whitespaces)
        return value.isEmpty || value == "<null>" ? nil : value
    }

    /// startAddr 是 JSON 串（{"name":"..."}）或纯文本
    private static func address(_ raw: Any?) -> String? {
        if let text = raw as? String {
            if let data = text.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let name = json["name"] as? String,
               !name.isEmpty {
                return name
            }
            return text.isEmpty ? nil : text
        }
        if let dict = raw as? [String: Any],
           let name = dict["name"] as? String,
           !name.isEmpty {
            return name
        }
        return nil
    }

    /// 耗电：≤100 当 SOC%；更大当 Wh。也支持 startSoc - endSoc。
    private static func parseEnergy(_ item: [String: Any]) -> (soc: Double?, wh: Double?) {
        let raw = Vehicle.doubleValue(
            item["socConsumption"] ?? item["consumeSoc"] ?? item["usedSoc"]
                ?? item["socUsed"] ?? item["rideSoc"] ?? item["electricityConsumption"]
                ?? item["powerConsumption"]
        )
        let startSoc = Vehicle.doubleValue(item["startSoc"] ?? item["beginSoc"] ?? item["startBMSSOC"])
        let endSoc = Vehicle.doubleValue(item["endSoc"] ?? item["finishSoc"] ?? item["endBMSSOC"])
        var soc: Double?
        var wh: Double?
        if let raw {
            if raw > 0, raw <= 100 {
                soc = raw
            } else if raw > 100 {
                wh = raw
            }
        }
        if soc == nil, let startSoc, let endSoc, startSoc >= endSoc, startSoc - endSoc <= 100 {
            soc = startSoc - endSoc
        }
        return (soc, wh)
    }

    private static func dottedDate(_ raw: String) -> String {
        let normalized = raw
            .replacingOccurrences(of: "/", with: ".")
            .replacingOccurrences(of: "-", with: ".")
        let parts = normalized.split { $0 == "." || $0 == " " || $0 == "T" }
            .prefix(3)
            .compactMap { Int($0) }
        guard parts.count >= 3, parts[0] >= 2000, parts[0] < 2100 else { return "" }
        return String(format: "%04d.%02d.%02d", parts[0], parts[1], parts[2])
    }

    private static func dayKey(_ raw: Any?) -> String? {
        guard let text = text(raw), !text.isEmpty else { return nil }
        let value = dottedDate(text)
        return value.isEmpty ? nil : value
    }

    /// "2026.11.13 08:12:33" / ISO8601 → "08:12"（列表按日分组，条目不再重复日期）
    private static func display(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return raw }
        if let match = raw.range(of: #"\d{1,2}:\d{2}"#, options: .regularExpression) {
            let hm = String(raw[match]).split(separator: ":")
            if hm.count == 2, let hour = Int(hm[0]) {
                return String(format: "%02d:%@", hour, String(hm[1]))
            }
            return String(raw[match])
        }
        let segments = raw.replacingOccurrences(of: "-", with: ".").split(separator: " ")
        if segments.count > 1 {
            return String(segments[1].prefix(5))
        }
        return nil
    }

    private static func remoteURL(_ raw: Any?) -> URL? {
        if let url = raw as? URL { return url }
        if let dict = raw as? [String: Any] {
            return remoteURL(dict["url"] ?? dict["thumbUrl"] ?? dict["thumbnail"] ?? dict["ossUrl"])
        }
        if let list = raw as? [Any] {
            return remoteURL(list.first)
        }
        guard var text = text(raw), !text.isEmpty else { return nil }
        text = text.replacingOccurrences(of: "\\/", with: "/")
        if let url = URL(string: text) { return url }
        return text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed)
            .flatMap(URL.init(string:))
    }
}
