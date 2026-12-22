import Foundation

#if !WIDGET_EXTENSION
/// 充电灵动岛 APNs 兜底（App 失联后继续喂岛）：App 每次 sync 把未来约 15 分钟的
/// 预计 SOC 曲线按 60s 一帧交自建服务器，服务器到点推 Live Activity update；
/// chargeEndTime 到点推 end 帧。App 活着计划不断前移，死了冻结继续 60s 一帧。
/// content-state JSON 键必须与 ChargeActivityAttributes.ContentState 成员名一致；
/// Date 字段走 epoch 秒（ActivityKit 推送对 Date 的解码就是 epoch 秒）。
enum ChargeIslandPush {
    static let endpoint = URL(string: "https://chenyulong.cn/jihe-api/schedule")!
    static let cancelEndpoint = URL(string: "https://chenyulong.cn/jihe-api/cancel")!
    /// 与服务器 /opt/jihe-island-push/config.json 的 secret 一致
    static let secret = "" // redacted in Polaris upstream snapshot

    /// 当前活动的 APNs push token（ChargeLiveActivityController 监听 pushToken 流写入）
    static var pushTokenHex = ""

    private static var lastUploadAt: Date = .distantPast
    private static var lastKey = ""
    private static var inFlight = false

    // MARK: - 上报

    /// 充电计划上报（滚动窗口）。节流：55s 一拍或关键字段变化时才发。
    static func uploadSchedule(vin: String, state: ChargeActivityAttributes.ContentState, chargeMinutes: Int?, charging: Bool) {
        guard !pushTokenHex.isEmpty else { return }
        guard charging else {
            cancelSchedule()
            return
        }
        let powerKey = Int((state.powerWatts ?? 0))
        let ampsKey = Int((state.currentAmps ?? 0) * 10)
        let key = "\(state.soc)|\(state.rangeKm)|\(powerKey)|\(ampsKey)|\(chargeMinutes ?? -1)"
        let now = Date()
        guard key != lastKey || now.timeIntervalSince(lastUploadAt) >= 55 else { return }
        lastKey = key
        lastUploadAt = now

        let items = scheduleItems(state: state, chargeMinutes: chargeMinutes)
        guard !items.isEmpty else { return }
        let payload: [String: Any] = [
            "secret": secret,
            "token": pushTokenHex,
            "vin": vin,
            "items": items
        ]
        post(payload: payload, url: endpoint)
    }

    /// 充电结束/活动结束：让服务器清掉计划，防止已排好的帧继续打岛
    static func cancelSchedule() {
        guard !pushTokenHex.isEmpty, lastKey != "cancelled" else { return }
        lastKey = "cancelled"
        let payload: [String: Any] = ["secret": secret, "token": pushTokenHex]
        post(payload: payload, url: cancelEndpoint)
    }

    /// 生成未来帧：首帧 120s 后（本地帧覆盖窗口），60s 一帧，最多 15 帧；
    /// chargeEndTime 已知时排一帧 end（charging=false + dismissal-date）
    private static func scheduleItems(state: ChargeActivityAttributes.ContentState, chargeMinutes: Int?) -> [[String: Any]] {
        let now = Date()
        var items: [[String: Any]] = []

        let endEpoch: Double? = chargeMinutes.flatMap { minutes in
            minutes > 0 ? now.addingTimeInterval(TimeInterval(minutes) * 60).timeIntervalSince1970 : nil
        }

        func frame(at date: Date, soc: Int, charging: Bool, eta: String, end: Date?) -> [String: Any] {
            let item: [String: Any] = [
                "at": Int(date.timeIntervalSince1970),
                "event": charging ? "update" : "end",
                "staleAt": Int(date.addingTimeInterval(180).timeIntervalSince1970),
                "dismissAt": end.map { Int($0.addingTimeInterval(600).timeIntervalSince1970) } ?? NSNull(),
                "state": contentStateJSON(soc: soc, rangeKm: state.rangeKm, charging: charging,
                                          etaText: eta, chargeEndTime: end,
                                          vehicleName: state.vehicleName, batteryName: state.batteryName,
                                          currentAmps: charging ? state.currentAmps : nil,
                                          powerWatts: charging ? state.powerWatts : nil,
                                          updatedAt: date)
            ]
            return item
        }

        if let minutes = chargeMinutes, minutes > 0 {
            let baseSoc = Double(state.soc)
            // 恒功率近似：剩余 SOC 按剩余时间比例线性爬升
            for offset in stride(from: 120, through: min(minutes, 900), by: 60) {
                let date = now.addingTimeInterval(TimeInterval(offset))
                let fraction = Double(offset) / Double(minutes)
                let soc = min(100, max(0, Int((baseSoc + (100 - baseSoc) * fraction).rounded())))
                let eta = "剩余 \(max(0, minutes - offset)) 分钟"
                items.append(frame(at: date, soc: soc, charging: true, eta: eta, end: nil))
            }
            if let end = endEpoch {
                let endDate = Date(timeIntervalSince1970: end).addingTimeInterval(60)
                let etaDate = state.chargeEndTime ?? endDate
                items.append(frame(at: endDate, soc: 100, charging: false, eta: "已充满", end: etaDate))
            }
        } else {
            // 没有 chargeMinutes（极核没给预计充满时长）：只排两帧保活，
            // 电流/功率沿用当前值，SOC 不外推（无依据）
            let far = now.addingTimeInterval(600)
            items.append(frame(at: far, soc: state.soc, charging: true, eta: state.etaText, end: nil))
        }
        return items
    }

    private static func contentStateJSON(soc: Int, rangeKm: Int, charging: Bool, etaText: String,
                                         chargeEndTime: Date?, vehicleName: String, batteryName: String,
                                         currentAmps: Double?, powerWatts: Double?, updatedAt: Date) -> [String: Any] {
        var json: [String: Any] = [
            "soc": soc,
            "rangeKm": rangeKm,
            "charging": charging,
            "etaText": etaText,
            "vehicleName": vehicleName,
            "batteryName": batteryName,
            "updatedAt": updatedAt.timeIntervalSince1970
        ]
        json["chargeEndTime"] = chargeEndTime.map { $0.timeIntervalSince1970 } ?? NSNull()
        json["currentAmps"] = currentAmps ?? NSNull()
        json["powerWatts"] = powerWatts ?? NSNull()
        return json
    }

    private static func post(payload: [String: Any], url: URL) {
        guard !inFlight else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        inFlight = true
        URLSession.shared.dataTask(with: request) { _, _, error in
            inFlight = false
            if let error {
                NSLog("[ChargeIslandPush] 上报失败: \(error.localizedDescription)")
            }
        }.resume()
    }
}
#endif
