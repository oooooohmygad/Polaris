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
        // 充电中：必须有 SOC / 实测电流 / 实测功率才上灵动岛（避免无数据误报）；非充电要求状态明确。
        if battery.isLiveCharging {
            guard battery.levelKnown || battery.current != nil || battery.power != nil else { return nil }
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
