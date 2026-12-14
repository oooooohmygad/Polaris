import Foundation

@main
struct RangeLearnerTests {
    static func main() {
        testSoftWeights()
        testEnergyTrackAndInterpolation()
        testSOCFallbackAndNoiseRejection()
        testCloudRideDeduplication()
        testSeasonalDecayAdaptation()
        testLegacyProfileDecoding()
        testLearningProgressAndReset()
        testMicroSegmentSOCDoesNotPoisonPackWh()
        testPoisonedV1ProfileAutoHealAndAuthoritativeSpec()
        testNominalVoltageAndBatterySettingsPriority()
        print("POLARIS dual-track range learner contracts passed")
    }

    private static func approx(_ a: Double, _ b: Double, tol: Double = 0.05) -> Bool {
        abs(a - b) <= tol
    }

    private static func testSoftWeights() {
        let mid = RangeLearner.softWeights(for: 25.0)
        precondition(mid.count == 2, "25 km/h should split between bucket 1 (20) and bucket 2 (30)")
        precondition(mid[0].0 == 1 && approx(mid[0].1, 0.5, tol: 0.001))
        precondition(mid[1].0 == 2 && approx(mid[1].1, 0.5, tol: 0.001))

        let low = RangeLearner.softWeights(for: 5.0)
        precondition(low.count == 1 && low[0].0 == 0 && approx(low[0].1, 1.0, tol: 0.001))

        let high = RangeLearner.softWeights(for: 70.0)
        precondition(high.count == 1 && high[0].0 == 4 && approx(high[0].1, 1.0, tol: 0.001))

        for speed in stride(from: 0.0, through: 80.0, by: 3.5) {
            let sum = RangeLearner.softWeights(for: speed).reduce(0.0) { $0 + $1.1 }
            precondition(approx(sum, 1.0, tol: 0.001), "Soft weights must sum to 1.0 at \(speed)")
        }
    }

    private static func testEnergyTrackAndInterpolation() {
        var learner = RangeLearner(vin: "VIN-ENERGY", defaults: nil)
        precondition(!learner.hasLearnedModel)

        // 30 km/h: 30 Wh/km on a 72V 32Ah (2304 Wh) pack
        learner.observeEnergySegment(
            distanceKm: 5.0,
            energyWh: 150.0,
            avgSpeedKmh: 30.0,
            packNominalWh: 2304.0,
            at: 1000
        )
        precondition(learner.hasLearnedModel)
        let at30 = learner.remainingRangeKm(socPercent: 50, speedKmh: 30.0)
        precondition(at30 != nil && approx(at30!, 1152.0 / 30.0, tol: 0.2), "Expected ~38.4 km, got \(String(describing: at30))")

        // 55 km/h: 50 Wh/km
        learner.observeEnergySegment(
            distanceKm: 5.0,
            energyWh: 250.0,
            avgSpeedKmh: 55.0,
            packNominalWh: 2304.0,
            at: 2000
        )
        // Midpoint speed (42.5 km/h) interpolates linearly between 30 Wh/km and 50 Wh/km -> 40 Wh/km
        let atMid = learner.remainingRangeKm(socPercent: 50, speedKmh: 42.5)
        precondition(atMid != nil && approx(atMid!, 1152.0 / 40.0, tol: 0.2), "Expected ~28.8 km, got \(String(describing: atMid))")

        // Stationary home estimate (speedKmh == nil) uses mileage-weighted average (5 km @ 30, 5 km @ 50 -> 40 Wh/km)
        let home = learner.remainingRangeKm(socPercent: 50, speedKmh: nil)
        precondition(home != nil && approx(home!, 1152.0 / 40.0, tol: 0.2), "Expected ~28.8 km home range, got \(String(describing: home))")
    }

    private static func testSOCFallbackAndNoiseRejection() {
        var learner = RangeLearner(vin: "VIN-SOC", defaults: nil)
        // 无理噪声（过短 0.02 km 或极端失真 km/%）仍须拒绝
        learner.observeSOCSegment(distanceKm: 0.02, socUsedPercent: 1.0, speedKmh: 30.0, at: 1000)
        precondition(!learner.hasLearnedModel, "Sub-threshold distance noise must not train model")

        // 无 2.5 km 门槛：单次 1% SOC 且 ≥0.15 km 即可立刻写入学习并启用实测
        learner.observeSOCSegment(distanceKm: 0.8, socUsedPercent: 1.0, speedKmh: 30.0, at: 2000)
        precondition(learner.hasLearnedModel, "Short valid SOC ride should immediately train model without 2.5km gate")
        let km = learner.remainingRangeKm(socPercent: 50, speedKmh: 30.0)
        precondition(km != nil && approx(km!, 40.0, tol: 0.2), "Expected ~40.0 km from SOC track, got \(String(describing: km))")
    }

    private static func testCloudRideDeduplication() {
        var learner = RangeLearner(vin: "VIN-CLOUD", defaults: nil)
        let first = learner.observeCloudRide(
            id: "ride-1001",
            distanceKm: 10.0,
            durationMinutes: 20,
            socUsed: 12.0,
            energyWh: 320.0,
            packNominalWh: 2304.0,
            at: 1000
        )
        let second = learner.observeCloudRide(
            id: "ride-1001",
            distanceKm: 10.0,
            durationMinutes: 20,
            socUsed: 12.0,
            energyWh: 320.0,
            packNominalWh: 2304.0,
            at: 2000
        )
        precondition(first == true && second == false, "Cloud ride must be deduplicated by id")
        precondition(approx(learner.profile.learnedEnergyKm, 10.0, tol: 0.01))
    }

    private static func testSeasonalDecayAdaptation() {
        var learner = RangeLearner(vin: "VIN-SEASON", defaults: nil)
        // 200 km of summer riding at 25 Wh/km
        for i in 0..<20 {
            learner.observeEnergySegment(
                distanceKm: 10.0,
                energyWh: 250.0,
                avgSpeedKmh: 30.0,
                packNominalWh: 2304.0,
                at: TimeInterval(1000 + i * 600)
            )
        }
        let summerWh = learner.effectiveWhPerKm ?? 0
        precondition(approx(summerWh, 25.0, tol: 0.5))

        // Winter arrives: 3 rides of 15 km at 45 Wh/km
        for i in 0..<3 {
            learner.observeEnergySegment(
                distanceKm: 15.0,
                energyWh: 675.0,
                avgSpeedKmh: 30.0,
                packNominalWh: 2304.0,
                at: TimeInterval(50_000 + i * 600)
            )
        }
        let winterWh = learner.effectiveWhPerKm ?? 0
        precondition(winterWh > 33.0, "Effective km cap should allow fast winter adaptation, got \(winterWh)")
    }

    private static func testLegacyProfileDecoding() {
        let legacyJSON = """
        {
          "bucketKm": [0, 3.0, 12.0, 0, 0],
          "bucketKmPerPercent": [null, 0.9, 0.75, null, null],
          "globalKmPerPercent": 0.78,
          "learnedKm": 15.0,
          "updatedAt": 1700000000
        }
        """.data(using: .utf8)!
        let decoded = try! JSONDecoder().decode(RangeLearner.Profile.self, from: legacyJSON)
        precondition(approx(decoded.learnedKm, 15.0, tol: 0.001))
        precondition(decoded.bucketEnergyKm.count == RangeLearner.Profile.bucketCount)
        precondition(decoded.bucketEnergyKm.allSatisfy { $0 == 0 })
        precondition(decoded.hasReadySOCModel == true)
        precondition(decoded.hasReadyEnergyModel == false)
    }

    private static func testLearningProgressAndReset() {
        var learner = RangeLearner(vin: "", defaults: nil)
        let p0 = learner.learningProgress()
        precondition(!p0.isReady && p0.progressPercent == 0 && p0.totalSampleCount == 0)
        precondition(p0.buckets.count == 5 && p0.readyBucketCount == 0)

        // 无最低门槛：注入 0.2 km 物理能耗样本即刻就绪（跑多少学多少）
        learner.updatePackEnergyWh(2400)
        learner.observeEnergySegment(distanceKm: 0.2, energyWh: 6.0, avgSpeedKmh: 30)
        let p1 = learner.learningProgress()
        precondition(p1.isReady && p1.progressPercent == 100 && p1.remainingKmToReady == 0)
        precondition(p1.liveSampleCount == 1 && p1.totalSampleCount == 1 && p1.readyBucketCount >= 1)

        // 再注入 1.0 km 样本，累计 1.2 km
        learner.observeEnergySegment(distanceKm: 1.0, energyWh: 30.0, avgSpeedKmh: 30)
        let p2 = learner.learningProgress()
        precondition(p2.isReady && p2.progressPercent == 100 && approx(p2.learnedEnergyKm, 1.2, tol: 0.01))
        precondition(p2.liveSampleCount == 2 && p2.readyBucketCount >= 1)

        // 云端行程不重复增加 liveSampleCount，只增加 cloudRideCount
        let added = learner.observeCloudRide(
            id: "ride-progress-1",
            distanceKm: 5.0,
            durationMinutes: 10,
            socUsed: 6.0,
            energyWh: 150.0,
            packNominalWh: 2400
        )
        precondition(added)
        let p3 = learner.learningProgress()
        precondition(p3.liveSampleCount == 2 && p3.cloudRideCount == 1 && p3.totalSampleCount == 3)

        // 重置后清零回归 0%
        learner.reset()
        let p4 = learner.learningProgress()
        precondition(!p4.isReady && p4.progressPercent == 0 && p4.totalSampleCount == 0)
    }

    private static func testMicroSegmentSOCDoesNotPoisonPackWh() {
        var learner = RangeLearner(vin: "VIN-MICRO-GUARD", defaults: nil)
        // 模拟 100m 短段（5.5 Wh）刚好遇到 1% 整数 SOC 跳变：
        // 绝不能反推出 5.5 / 0.01 = 550 Wh 的假电池包容量，也不应污染 SOC 轨
        for i in 0..<20 {
            learner.observeEnergySegment(
                distanceKm: 0.1,
                energyWh: 5.5,
                avgSpeedKmh: 35.0,
                socUsedPercent: 1.0,
                packNominalWh: nil,
                at: TimeInterval(1000 + i * 20)
            )
        }
        precondition(learner.profile.estimatedPackWh == nil,
                     "Micro-segment 1% SOC tick must never infer a bogus ~550Wh pack, got \(String(describing: learner.profile.estimatedPackWh))")
        precondition(!learner.profile.hasReadySOCModel,
                     "Micro-segment <0.8km 1% SOC tick must not pollute SOC track")
        precondition(approx(learner.effectiveWhPerKm ?? 0, 55.0, tol: 0.5))

        // 一旦接入 72V 60Ah (4320 Wh) 蓝牙保护板或手动规格，立即得出合理满电续航 (~78.5 km) 与 72% 剩余 (~56.5 km)
        learner.updateBMSPackEnergyWh(voltageV: 72, capacityAh: 60, wh: 4320)
        let fullKm = learner.totalRangeKm ?? 0
        let at72 = learner.remainingRangeKm(socPercent: 72, speedKmh: nil) ?? 0
        precondition(approx(fullKm, 4320.0 / 55.0, tol: 1.0), "Expected ~78.5 km full range, got \(fullKm)")
        precondition(approx(at72, 4320.0 * 0.72 / 55.0, tol: 1.0), "Expected ~56.5 km at 72% SOC, got \(at72)")
    }

    private static func testPoisonedV1ProfileAutoHealAndAuthoritativeSpec() {
        // 模拟升级前已被旧版 0.1km/1% bug 污染成 606 Wh 的持久化档案（实测 55.1 Wh/km，16.9 km）
        let poisonedV1JSON = """
        {
          "bucketKm": [0, 0, 0, 0, 0],
          "bucketKmPerPercent": [null, null, null, null, null],
          "globalKmPerPercent": null,
          "learnedKm": 0,
          "bucketEnergyKm": [2.0, 3.0, 4.0, 4.0, 3.9],
          "bucketWhPerKm": [40.0, 45.0, 55.0, 60.0, 68.0],
          "globalWhPerKm": 55.1,
          "learnedEnergyKm": 16.9,
          "estimatedPackWh": 606.0,
          "observedRideIDs": [],
          "liveSampleCount": 182,
          "updatedAt": 1765710000
        }
        """.data(using: .utf8)!
        let decoded = try! JSONDecoder().decode(RangeLearner.Profile.self, from: poisonedV1JSON)
        precondition(decoded.estimatedPackWh == nil, "Legacy v1 poisoned estimatedPackWh must be cleared on decode")
        precondition(decoded.packWhSchemaVersion == 2)
        precondition(approx(decoded.learnedEnergyKm, 16.9, tol: 0.01), "Learned energy km must be preserved")
        precondition(approx(decoded.globalWhPerKm ?? 0, 55.1, tol: 0.01), "Learned Wh/km must be preserved")
        precondition(!decoded.hasReadyEnergyModel, "Without pack Wh, must not display bogus 8km range")

        // 手动校准 72V 60Ah 优先级高于云端与估算，且立即生效
        var learner = RangeLearner(vin: "VIN-MANUAL", defaults: nil)
        learner.updatePackEnergyWh(600) // 假设云端误报小电池
        learner.observeEnergySegment(distanceKm: 5.0, energyWh: 160.0, avgSpeedKmh: 35.0, at: 1000) // 32 Wh/km
        learner.setManualBatterySpec(voltageV: 72, capacityAh: 60) // 4320 Wh
        let at72 = learner.remainingRangeKm(socPercent: 72, speedKmh: nil, packNominalWh: 600) ?? 0
        precondition(approx(at72, 4320.0 * 0.72 / 32.0, tol: 1.0), "Manual 72V60Ah must override cloud 600Wh -> ~97.2 km, got \(at72)")
        let prog = learner.learningProgress(packNominalWh: 600)
        precondition(prog.packEnergySource == .manual(voltageV: 72, capacityAh: 60))
        precondition(approx(prog.estimatedPackWh ?? 0, 4320.0, tol: 0.1))
    }

    private static func testNominalVoltageAndBatterySettingsPriority() {
        // 1) 72V 满电 84.0V（20串三元）与 87.6V（24串铁锂）绝不能误判成 84V 电池
        precondition(approx(RangeLearner.nominalPackVoltage(cellCount: 20, chemistryHint: "三元锂", measuredV: 84.0) ?? 0, 72.0, tol: 0.1))
        precondition(approx(RangeLearner.nominalPackVoltage(cellCount: 24, chemistryHint: "磷酸铁锂", measuredV: 87.6) ?? 0, 76.8, tol: 0.1))
        precondition(approx(RangeLearner.nominalPackVoltage(cellCount: 24, chemistryHint: nil, measuredV: 87.6) ?? 0, 72.0, tol: 0.1))
        precondition(approx(RangeLearner.nominalPackVoltage(cellCount: 24, chemistryHint: nil, measuredV: 95.0) ?? 0, 84.0, tol: 0.1))
        precondition(approx(RangeLearner.nominalPackVoltage(cellCount: nil, chemistryHint: nil, measuredV: 83.8) ?? 0, 72.0, tol: 0.1))
        precondition(approx(RangeLearner.nominalPackVoltage(cellCount: nil, chemistryHint: nil, measuredV: 67.2) ?? 0, 60.0, tol: 0.1))
        precondition(approx(RangeLearner.nominalPackVoltage(cellCount: nil, chemistryHint: nil, measuredV: 54.6) ?? 0, 48.0, tol: 0.1))

        // 2) 自动读取「电量源与 BMS / 计量模块」设置 (nd_battery_settings)
        let suite = "polaris.test.range.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suite)!
        defer { ud.removePersistentDomain(forName: suite) }

        let settingsJSON = """
        {"voltagePlatform":"72v","batteryChemistry":"ncm","batteryCapacityAh":60.0}
        """.data(using: .utf8)!
        ud.set(settingsJSON, forKey: RangeLearner.BatterySettingsSpec.defaultsKey)

        var learner = RangeLearner(vin: "VIN-SETTINGS", defaults: ud)
        learner.observeEnergySegment(distanceKm: 5.0, energyWh: 160.0, avgSpeedKmh: 35.0, at: 1000) // 32 Wh/km
        precondition(learner.hasLearnedModel, "Battery settings 72V 60Ah should make energy model ready immediately")
        let pSettings = learner.learningProgress(packNominalWh: 600)
        precondition(pSettings.packEnergySource == .batterySettings(voltageV: 72, capacityAh: 60))
        precondition(approx(pSettings.estimatedPackWh ?? 0, 4320.0, tol: 0.1))
        let at72FromSettings = learner.remainingRangeKm(socPercent: 72, speedKmh: nil, packNominalWh: 600) ?? 0
        precondition(approx(at72FromSettings, 97.2, tol: 0.5), "Expected ~97.2 km from nd_battery_settings 72V60Ah, got \(at72FromSettings)")

        // 3) 保护板直读优先级 > 电量源设置；手动校准优先级 > 保护板直读
        learner.updateBMSPackEnergyWh(voltageV: 76.8, capacityAh: 60, wh: 4608)
        let pBMS = learner.learningProgress(packNominalWh: 600)
        precondition(pBMS.packEnergySource == .bms(voltageV: 76.8, capacityAh: 60))
        precondition(approx(pBMS.estimatedPackWh ?? 0, 4608.0, tol: 0.1))

        learner.setManualBatterySpec(voltageV: 72, capacityAh: 116.9)
        let pManual = learner.learningProgress(packNominalWh: 600)
        precondition(pManual.packEnergySource == .manual(voltageV: 72, capacityAh: 116.9))
        precondition(approx(pManual.estimatedPackWh ?? 0, 72.0 * 116.9, tol: 0.1))

        learner.setManualBatterySpec(voltageV: 72, capacityAh: 140)
        let pLarge = learner.learningProgress(packNominalWh: 600)
        precondition(pLarge.packEnergySource == .manual(voltageV: 72, capacityAh: 140))
        precondition(approx(pLarge.estimatedPackWh ?? 0, 10080.0, tol: 0.1))
        let largeRange = learner.remainingRangeKm(socPercent: 100, speedKmh: nil) ?? 0
        precondition(approx(largeRange, 10080.0 / 32.0, tol: 1.0), "72V 140Ah at 32 Wh/km must yield ~315 km, got \(largeRange)")

        // 4) auto_48_72 + 改过容量 60Ah + 观测到 83.2V（72V满电）也能正确识别 72V 60Ah
        let autoJSON = """
        {"voltagePlatform":"auto_48_72","batteryChemistry":"ncm","batteryCapacityAh":60.0}
        """.data(using: .utf8)!
        ud.set(autoJSON, forKey: RangeLearner.BatterySettingsSpec.defaultsKey)
        var autoLearner = RangeLearner(vin: "VIN-AUTO-SETTINGS", defaults: ud)
        autoLearner.recordObservedVoltage(83.2)
        autoLearner.observeEnergySegment(distanceKm: 5.0, energyWh: 160.0, avgSpeedKmh: 35.0, at: 2000)
        let pAuto = autoLearner.learningProgress()
        precondition(pAuto.packEnergySource == .batterySettings(voltageV: 72, capacityAh: 60))
        precondition(approx(pAuto.estimatedPackWh ?? 0, 4320.0, tol: 0.1))
    }
}
