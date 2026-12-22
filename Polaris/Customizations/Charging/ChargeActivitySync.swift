import Foundation
import ActivityKit
import UIKit

#if !WIDGET_EXTENSION
@MainActor
enum PolarisChargeLiveActivityController {
    /// 去重：SOC/功率等关键字段没变就不频繁推 ActivityKit，同时按 45s 心跳续期 staleDate
    private static var lastPushKey = ""
    private static var lastPushAt = Date.distantPast
    private static var lastObservationMarker: String?

    // 宽限必须与轮询节拍同量级（前台 10s / 后台 20s）：云端断流/保活失效后
    // 灵动岛应在几分钟内翻「待刷新」而不是继续挂着旧 soc 半小时以上（真机反馈：
    // 车已充到 100% 灵动岛仍显示 64%）。旧值 30/45 分钟会掩盖「没在更新」的事实。
    private static let foregroundStaleInterval: TimeInterval = 3 * 60
    private static let backgroundStaleInterval: TimeInterval = 5 * 60

    static func hasActiveActivity(for vin: String) -> Bool {
        Activity<ChargeActivityAttributes>.activities.contains { $0.attributes.vin == vin }
    }

    /// 锁屏/切后台瞬间立刻把现有充电活动的 staleDate 续长至后台宽限（15 分钟），
    /// 避免前台刚推送的 5 分钟过期时间在切后台后过早翻黄。
    static func extendStaleForBackground() {
        let extended = Date().addingTimeInterval(backgroundStaleInterval)
        for activity in Activity<ChargeActivityAttributes>.activities {
            let state = activity.content.state
            guard state.charging, state.soc < 100 else { continue }
            let content = ActivityContent(state: state, staleDate: extended)
            Task { await activity.update(content) }
        }
    }

    /// 每次轮询在需要续期时刷新 staleDate（距上次真实推送 ≥60s 才发，避免高频重复刷耗尽 ActivityKit 预算）。
    static func refreshStale(for vin: String? = nil) {
        let now = Date()
        guard now.timeIntervalSince(lastPushAt) >= 60 else { return }
        for activity in Activity<ChargeActivityAttributes>.activities {
            if let vin, activity.attributes.vin != vin { continue }
            let state = activity.content.state
            guard state.charging, state.soc < 100 else { continue }
            let isBackground = UIApplication.shared.applicationState != .active
            let stale = now.addingTimeInterval(isBackground ? backgroundStaleInterval : foregroundStaleInterval)
            let content = ActivityContent(state: state, staleDate: stale)
            lastPushAt = now
            Task { await activity.update(content) }
        }
    }

    static func endAll() {
        lastPushKey = ""
        lastPushAt = .distantPast
        lastObservationMarker = nil
        PolarisChargeBackgroundKeepAlive.shared.setChargingActive(false)
        for activity in Activity<ChargeActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    static func sync(vehicle: Vehicle, battery: BatteryInfo?) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            PolarisChargeBackgroundKeepAlive.shared.setChargingActive(false)
            return
        }

        let liveBattery = battery.flatMap { $0.id.hasPrefix("vehicle-") ? nil : $0 }
        let charging = liveBattery?.isLiveCharging == true
        let vin = vehicle.vinNo
        // SOC 缺失时回退到灵动岛当前值：云端 `batteryInfo` 可能只回 chargeState=1 而省略
        // soc（`levelKnown` 为假）。此时不能把 soc 冲成 0%，否则「充电中 0%」比冻结更糟；
        // 也没有必要因为「这拍没 soc」就把整个 sync 挡掉（那正是冻结 64% 的根因）。
        let soc: Int = {
            if liveBattery?.levelKnown == true { return min(max(liveBattery?.level ?? 0, 0), 100) }
            let last = Activity<ChargeActivityAttributes>.activities
                .first(where: { $0.attributes.vin == vin })?.content.state.soc
            return last ?? min(max(liveBattery?.level ?? 0, 0), 100)
        }()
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
        let chargeEndTime: Date? = {
            guard charging, soc < 100, let minutes = liveBattery?.chargeMinutes, minutes > 0 else { return nil }
            return Date().addingTimeInterval(TimeInterval(minutes) * 60)
        }()
        let state = ChargeActivityAttributes.ContentState(
            soc: soc,
            rangeKm: range,
            charging: charging && soc < 100,
            etaText: (soc >= 100) ? "已充满" : eta,
            chargeEndTime: chargeEndTime,
            vehicleName: vehicle.name,
            batteryName: batteryName,
            currentAmps: (soc >= 100) ? nil : liveBattery?.current,
            powerWatts: (soc >= 100) ? nil : powerWatts,
            updatedAt: Date()
        )
        // 前台 3 分钟 / 锁屏后台 5 分钟宽限（匹配轮询节拍，云端断流很快翻「待刷新」，不掩盖冻结）
        let isBackground = UIApplication.shared.applicationState != .active
        let stale = Date().addingTimeInterval(isBackground ? backgroundStaleInterval : foregroundStaleInterval)
        let content = ActivityContent(state: state, staleDate: stale)

        for leftover in Activity<ChargeActivityAttributes>.activities where leftover.attributes.vin != vin {
            Task { await leftover.end(nil, dismissalPolicy: .immediate) }
        }
        let existing = Activity<ChargeActivityAttributes>.activities.filter { $0.attributes.vin == vin }

        // 达到 100% 充满（或充电中自动停充且电量 ≥99%）：展示「已充满 100%」5 分钟后自动收起，并立刻释放后台保活
        let reachedFull = (charging && soc >= 100) || (!charging && soc >= 99 && !existing.isEmpty)
        if reachedFull {
            PolarisDiagnosticLog.log("ISLAND", "充电灵动岛已充满 100%，5 分钟后自动收起并释放后台保活")
            PolarisChargeBackgroundKeepAlive.shared.setChargingActive(false)
            lastPushKey = ""
            lastPushAt = .distantPast
            lastObservationMarker = nil
            let fullState = ChargeActivityAttributes.ContentState(
                soc: 100,
                rangeKm: range,
                charging: false,
                etaText: "已充满",
                chargeEndTime: nil,
                vehicleName: vehicle.name,
                batteryName: batteryName,
                currentAmps: nil,
                powerWatts: nil,
                updatedAt: Date()
            )
            let fullContent = ActivityContent(state: fullState, staleDate: Date().addingTimeInterval(300))
            if let activity = existing.first {
                Task { await activity.end(fullContent, dismissalPolicy: .after(Date().addingTimeInterval(300))) }
            }
            return
        }

        if charging {
            PolarisChargeBackgroundKeepAlive.shared.setChargingActive(true)
            let ampsKey = liveBattery?.current.map { String(format: "%.1f", $0) } ?? "--"
            let powerKey = powerWatts.map { String(format: "%.0f", $0) } ?? "--"
            let pushKey = "\(vin)|\(soc)|\(range)|\(eta)|\(ampsKey)|\(powerKey)|\(charging)"
            let marker = liveBattery?.refreshTime?.trimmingCharacters(in: .whitespacesAndNewlines)
            let observationMarker = marker.flatMap { $0.isEmpty ? nil : $0 }
            if let activity = existing.first {
                let changed = pushKey != lastPushKey
                let heartbeatDue = Date().timeIntervalSince(lastPushAt) >= 60
                if changed || heartbeatDue {
                    if changed {
                        PolarisDiagnosticLog.log("ISLAND", "充电灵动岛更新：SOC=\(soc)% 功率=\(powerKey)W 电流=\(ampsKey)A 续航=\(range)km 后台=\(isBackground)")
                    } else if isBackground {
                        PolarisDiagnosticLog.log("ISLAND", "充电灵动岛后台心跳续期：SOC=\(soc)% 功率=\(powerKey)W 电流=\(ampsKey)A")
                    }
                    lastPushKey = pushKey
                    lastPushAt = Date()
                    lastObservationMarker = observationMarker
                    Task { await activity.update(content) }
                }
            } else {
                // iOS 禁止在非前台状态下新建 Live Activity（冷启动尚未进入 active 时会报 Target is not foreground）；
                // 直接跳过本次创建，等 0.3s 后进入前台再启动即可，避免产生无害报错日志。
                guard !isBackground else { return }
                lastPushKey = pushKey
                lastPushAt = Date()
                lastObservationMarker = observationMarker
                let attributes = ChargeActivityAttributes(vin: vin)
                do {
                    _ = try Activity.request(attributes: attributes, content: content, pushType: nil)
                    PolarisDiagnosticLog.log("ISLAND", "充电灵动岛已启动：SOC=\(soc)% 功率=\(powerKey)W 电流=\(ampsKey)A")
                } catch {
                    PolarisDiagnosticLog.log("ISLAND", "充电灵动岛启动失败：\(error.localizedDescription)")
                }
            }
        } else {
            endAll()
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
