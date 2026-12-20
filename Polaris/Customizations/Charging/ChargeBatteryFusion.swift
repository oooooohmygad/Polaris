import Foundation

/// Cloud samples, not estimates: the live endpoint wins over the skeleton;
/// detail responses can enrich UI metadata but never drive the charging island.
enum PolarisChargeBatteryFusion {
    static func observed(live: [BatteryInfo], skeleton: [BatteryInfo]) -> BatteryInfo? {
        if let reading = live.first, let frame = skeleton.first {
            return frame.merged(with: reading)
        }
        return live.first ?? skeleton.first
    }

    static func activitySample(_ battery: BatteryInfo?) -> BatteryInfo? {
        guard let battery, !battery.id.hasPrefix("vehicle-") else { return nil }
        // 充电中：总是返回样本。是否缺 SOC/电流/功率由 sync 内部兜底（SOC 回退到上一次值，
        // 电流/功率缺就显示空），不能用「数据质量」当「能不能更新」的开关——
        // 过去云端只回 chargeState=1 而省略 soc/current/power 时此门控恒 false，
        // 把 sync 永久挡死，灵动岛冻结在最后一次成功值（真机反馈：64% 永不更新）。
        if battery.isLiveCharging {
            return battery
        }
        let statusKnown = battery.isPulledOut || battery.chargeState != nil
            || battery.current != nil || battery.power != nil
            || battery.stateText == "未充电" || battery.stateText == "放电中"
        guard statusKnown else { return nil }
        return battery
    }

    static func acceptedPayload(_ response: [String: Any]?) -> [String: Any] {
        guard let response else { return [:] }
        let code = response["code"].map { String(describing: $0) } ?? ""
        return code.isEmpty || code == "10000" ? response : [:]
    }
}
