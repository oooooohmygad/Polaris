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

    private static let foregroundStaleInterval: TimeInterval = 30 * 60
    private static let backgroundStaleInterval: TimeInterval = 45 * 60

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

    /// 每次轮询都续期 staleDate（前台 30 / 后台 45 分钟），灵动岛永远显示「充电中」而非「待刷新」。
    static func refreshStale(for vin: String? = nil) {
        for activity in Activity<ChargeActivityAttributes>.activities {
            if let vin, activity.attributes.vin != vin { continue }
            let state = activity.content.state
            guard state.charging, state.soc < 100 else { continue }
            let isBackground = UIApplication.shared.applicationState != .active
            let stale = Date().addingTimeInterval(isBackground ? backgroundStaleInterval : foregroundStaleInterval)
            let content = ActivityContent(state: state, staleDate: stale)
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
        // 前台 5 分钟 / 锁屏后台 15 分钟宽限（配合后台 20s 轮询与 45s 心跳续期，避免锁屏或短暂 4G 抖动即变待刷新）
        let isBackground = UIApplication.shared.applicationState != .active
        let stale = Date().addingTimeInterval(isBackground ? backgroundStaleInterval : foregroundStaleInterval)
        let content = ActivityContent(state: state, staleDate: stale)

        let vin = vehicle.vinNo
        for leftover in Activity<ChargeActivityAttributes>.activities where leftover.attributes.vin != vin {
            Task { await leftover.end(nil, dismissalPolicy: .immediate) }
        }
        let existing = Activity<ChargeActivityAttributes>.activities.filter { $0.attributes.vin == vin }

        // 达到 100% 充满（或充电中自动停充且电量 ≥99%）：展示「已充满 100%」5 分钟后自动收起，并立刻释放后台保活
        let reachedFull = (charging && soc >= 100) || (!charging && soc >= 99 && !existing.isEmpty)
        if reachedFull {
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
                // 只要本次收到云端真实充电中响应且距上次推送 ≥45s，即发心跳续期 staleDate；
                // 不再因为车机 4G refreshTime 暂时未跳而把灵动岛卡死成「待刷新」。
                lastPushKey = pushKey
                lastPushAt = Date()
                lastObservationMarker = observationMarker
                Task { await activity.update(content) }
            } else {
                lastPushKey = pushKey
                lastPushAt = Date()
                lastObservationMarker = observationMarker
                let attributes = ChargeActivityAttributes(vin: vin)
                _ = try? Activity.request(attributes: attributes, content: content, pushType: nil)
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
