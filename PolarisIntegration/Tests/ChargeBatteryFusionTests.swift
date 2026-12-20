import Foundation

// BatteryInfo.fallback depends on Vehicle; only the data shape is needed here.
struct Vehicle {
    var vinNo = "test"
    var soc = 0
    var socKnown = false
    var voltage: Double? = nil
    var temperature: Double? = nil
    var isCharging = false
    var cycleCount: Int? = nil
    var rangeKm = 0
    var isOnline = true
}

@main
struct ChargeBatteryFusionTests {
    static func parse(_ fields: [String: Any]) -> [BatteryInfo] {
        BatteryInfo.parse(["data": fields])
    }

    static func main() {
        let old = parse(["soc": 33, "chargeState": 1, "voltage": 72.0, "refreshTime": "old"])
        let live = parse(["soc": 37, "chargeState": 1, "voltage": 73.0, "refreshTime": "new"])
        let sample = PolarisChargeBatteryFusion.observed(live: live, skeleton: old)!
        precondition(sample.level == 37 && sample.levelKnown && sample.isLiveCharging)
        precondition(sample.refreshTime == "new")
        let enriched = old[0].merged(with: sample)
        precondition(enriched.level == 37 && enriched.isLiveCharging)
        precondition(PolarisChargeBatteryFusion.activitySample(sample)?.level == 37)
        let zero = PolarisChargeBatteryFusion.observed(live: parse(["soc": 0, "chargeState": 1]), skeleton: old)!
        precondition(zero.level == 0 && zero.levelKnown)
        let stopped = PolarisChargeBatteryFusion.observed(live: parse(["soc": 37, "chargeState": 0]), skeleton: old)!
        precondition(PolarisChargeBatteryFusion.activitySample(stopped)?.isLiveCharging == false)
        // 充电中缺 soc/current/power 也**必须**返回样本（sync 内部回退到上一次 soc）：
        // 过去这里返回 nil，把 sync 门控永久挡死，灵动岛冻结在最后一次成功值（真机 64% 冻结）。
        let noSOC = parse(["chargeState": 1, "voltage": 72.0]).first
        precondition(PolarisChargeBatteryFusion.activitySample(noSOC)?.isLiveCharging == true)
        precondition(PolarisChargeBatteryFusion.activitySample(noSOC)?.levelKnown == false)
        let chargingWatts = parse(["soc": 40, "chargeState": 1, "power": 120.0]).first
        precondition(PolarisChargeBatteryFusion.activitySample(chargingWatts)?.level == 40)
        let unknown = parse(["soc": 37, "voltage": 72.0]).first
        precondition(PolarisChargeBatteryFusion.activitySample(unknown) == nil)
        precondition(PolarisChargeBatteryFusion.activitySample(nil) == nil)
        precondition(PolarisChargeBatteryFusion.acceptedPayload(["code": "500", "data": ["soc": 37]]).isEmpty)
        precondition(!PolarisChargeBatteryFusion.acceptedPayload(["code": 10000, "data": ["soc": 37]]).isEmpty)
        print("Charging SOC 33 to 37, zero, stop, missing and error response fixtures passed")
    }
}
