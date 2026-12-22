import Foundation
import ActivityKit

#if !WIDGET_EXTENSION
enum ChargeLiveActivityController {
    /// 去重：SOC/功率等关键字段没变就不推 ActivityKit，加快节拍后避免被系统限流
    private static var lastPushKey = ""
    /// APNs push token 监听（活动存续期间持续轮询该流直到 yield nil，
    /// token 变化（系统重置/签名环境变化）会再次 yield）
    private static var tokenTask: Task<Void, Never>?
    private static var lastTokenHex = ""
    /// 最近一帧同步结果：push token 到达时用它立即排一次远端计划
    private static var lastVin = ""
    private static var lastState: ChargeActivityAttributes.ContentState?
    private static var lastChargeMinutes: Int?

    static func sync(vehicle: Vehicle, battery: BatteryInfo?) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            NSLog("[ChargeIsland] 系统实时活动被禁用（设置开关/低电量模式），sync 跳过")
            return
        }

        let liveBattery = battery.flatMap { $0.id.hasPrefix("vehicle-") ? nil : $0 }
        let charging = liveBattery?.isLiveCharging == true
        let soc = min(max(liveBattery?.level ?? 0, 0), 100)
        let range = liveBattery?.rangeKm ?? vehicle.rangeKm
        let eta = etaText(battery: charging ? liveBattery : nil, charging: charging)
        let batteryName = {
            let name = liveBattery?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return name.isEmpty ? "动力电池" : name
        }()
        let powerWatts = liveBattery?.power ?? {
            guard let amps = liveBattery?.current, let volts = liveBattery?.voltage, volts > 0 else { return nil }
            return abs(amps) * volts
        }()
        // 充满时间点：chargeMinutes 可用时换算，灵动岛倒计时自走
        let chargeMinutes: Int? = charging ? liveBattery?.chargeMinutes : nil
        let chargeEndTime: Date? = {
            guard charging, let minutes = chargeMinutes, minutes > 0 else { return nil }
            return Date().addingTimeInterval(TimeInterval(minutes) * 60)
        }()
        let state = ChargeActivityAttributes.ContentState(
            soc: soc,
            rangeKm: range,
            charging: charging,
            etaText: eta,
            chargeEndTime: chargeEndTime,
            vehicleName: vehicle.name,
            batteryName: batteryName,
            currentAmps: liveBattery?.current,
            powerWatts: powerWatts,
            updatedAt: Date()
        )
        let stale = Date().addingTimeInterval(45 * 60)
        let content = ActivityContent(state: state, staleDate: stale)

        let vin = vehicle.vinNo
        for leftover in Activity<ChargeActivityAttributes>.activities where leftover.attributes.vin != vin {
            Task { await leftover.end(nil, dismissalPolicy: .immediate) }
        }
        let existing = Activity<ChargeActivityAttributes>.activities.filter { $0.attributes.vin == vin }
        if charging {
            // 远端计划上报放在本地去重之前：本地帧没变时 schedule 窗口也要持续前移，
            // 否则 App 静止前台放久了帧耗尽，一被杀灵动岛就断粮
            lastVin = vin
            lastState = state
            lastChargeMinutes = chargeMinutes
            ChargeIslandPush.uploadSchedule(vin: vin, state: state, chargeMinutes: chargeMinutes, charging: true)

            let ampsKey = Int((liveBattery?.current ?? 0) * 10)
            let powerKey = Int(powerWatts ?? 0)
            let pushKey = "\(vin)|\(soc)|\(range)|\(eta)|\(ampsKey)|\(powerKey)|\(charging)"
            let activity: Activity<ChargeActivityAttributes>
            if let existing = existing.first {
                guard pushKey != lastPushKey else { return }
                lastPushKey = pushKey
                activity = existing
                Task { await activity.update(content) }
            } else {
                lastPushKey = pushKey
                let attributes = ChargeActivityAttributes(vin: vin)
                // pushType: .token：开启远端 APNs 更新通道（系统随后经 pushToken 流吐 token）。
                // iOS 27.3 实测（用户 A/B：同包 27.2 出岛 / 27.3 不出）：疑似对无 push 权限的
                // 免费签名包不再静默降级而是 request 抛错。降级链：.token 失败 → 自动 nil 重试，
                // APNs 服务端 key:false 本就未激活，nil 无任何功能损失。
                do {
                    activity = try Activity.request(attributes: attributes, content: content, pushType: .token)
                } catch {
                    NSLog("[ChargeIsland] pushType:.token 被 27.3 拒绝: \(error)，降级 pushType:nil 重试")
                    do {
                        activity = try Activity.request(attributes: attributes, content: content, pushType: nil)
                    } catch {
                        NSLog("[ChargeIsland] Activity.request(nil) 也失败: \(error)")
                        return
                    }
                }
            }
            watchPushToken(activity)
        } else {
            lastPushKey = ""
            lastState = nil
            for activity in Activity<ChargeActivityAttributes>.activities {
                Task { await activity.end(nil, dismissalPolicy: .immediate) }
            }
            // 本地活动已结束：让服务器清掉排队中的帧，防止「已充满」之外的过期帧继续打岛
            ChargeIslandPush.cancelSchedule()
            tokenTask?.cancel()
            tokenTask = nil
        }
    }

    /// 持续读取活动的 push token 流；拿到（或变化）即写入 ChargeIslandPush 并立即排一次远端计划。
    /// token 到达通常需要 1~2 秒（系统按需生成）；拿不到也不影响本地更新。
    private static func watchPushToken(_ activity: Activity<ChargeActivityAttributes>) {
        guard tokenTask == nil || lastTokenHex.isEmpty else { return }
        tokenTask?.cancel()
        tokenTask = Task {
            // pushTokenUpdates 是 AsyncSequence（Element 为 Data）：
            // token 首次生成与后续变化都会吐一帧，活动结束流自动终止
            for await data in activity.pushTokenUpdates {
                guard !data.isEmpty else { break }
                let hex = data.map { String(format: "%02x", $0) }.joined()
                guard !hex.isEmpty, hex != lastTokenHex else { continue }
                lastTokenHex = hex
                ChargeIslandPush.pushTokenHex = hex
                // 新 token 意味着服务器还没有这个 token 的计划：立即排一次
                if let state = lastState {
                    ChargeIslandPush.uploadSchedule(vin: lastVin, state: state, chargeMinutes: lastChargeMinutes, charging: true)
                }
            }
        }
    }

    private static func etaText(battery: BatteryInfo?, charging: Bool) -> String {
        guard charging else { return "未充电" }
        if let text = battery?.etaFullText, !text.isEmpty { return text }
        if let text = battery?.chargeTimeString, !text.isEmpty { return text }
        if let text = battery?.fullChargeText, !text.isEmpty { return text }
        if let minutes = battery?.chargeMinutes {
            return "约 \(minutes) 分钟"
        }
        return "充电中"
    }
}
#endif
