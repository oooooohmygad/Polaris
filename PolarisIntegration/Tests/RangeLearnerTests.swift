import Foundation

@main
struct RangeLearnerTests {
    static func main() {
        testSoftWeights()
        testTwentyKmGraduationGateAndFullCapacity()
        testDualWindowAutomaticAdaptation()
        testSOCFallbackRequiresDistanceAndDrop()
        testPendingBufferPersistence()
        testResetPreservesBatterySpecAndClearsSamples()
        testMicroSegmentSOCDoesNotPoisonPackWh()
        testV3MigrationPurgesCloudContaminationAndPreservesPureLocal()
        testNominalVoltageAndBatterySettingsChemistry()
        testPowertrainFingerprintAutoRelearnAndArchiveRestore()
        print("POLARIS v3 range learner contracts passed")
    }

    private static func approx(_ a: Double, _ b: Double, tol: Double = 0.05) -> Bool {
        abs(a - b) <= tol
    }

    private static func testSoftWeights() {
        let mid = RangeLearner.softWeights(for: 25.0)
        precondition(mid.count == 2, "25 km/h should split between bucket 1 (20) and bucket 2 (30)")
        precondition(mid[0].0 == 1 && approx(mid[0].1, 0.5, tol: 0.001))
        precondition(mid[1].0 == 2 && approx(mid[1].1, 0.5, tol: 0.001))

        for speed in stride(from: 0.0, through: 80.0, by: 3.5) {
            let sum = RangeLearner.softWeights(for: speed).reduce(0.0) { $0 + $1.1 }
            precondition(approx(sum, 1.0, tol: 0.001), "Soft weights must sum to 1.0 at \(speed)")
        }
    }

    private static func testTwentyKmGraduationGateAndFullCapacity() {
        var learner = RangeLearner(vin: "VIN-GATE", defaults: nil)
        learner.setManualBatterySpec(voltageV: 72, capacityAh: 60) // 4320 Wh

        let p0 = learner.learningProgress()
        precondition(!p0.isReady && p0.progressPercent == 0 && p0.totalRangeKm == nil)
        precondition(learner.remainingRangeKm(socPercent: 100, speedKmh: nil) == nil)

        // 骑行 0.83 km：绝不能跳到 100%，应如实显示 4% 且暂不输出实测续航
        learner.observeEnergySegment(distanceKm: 0.83, energyWh: 41.5, avgSpeedKmh: 28, at: 1000)
        let pEarly = learner.learningProgress()
        precondition(!pEarly.isReady, "0.83 km must NOT be ready")
        precondition(pEarly.progressPercent == 4, "Expected 4% at 0.83/20 km, got \(pEarly.progressPercent)%")
        precondition(pEarly.totalRangeKm == nil)
        precondition(learner.remainingRangeKm(socPercent: 69, speedKmh: nil) == nil)

        // 累计到 19.9 km：向下取整最多 99%，仍未启用实测
        learner.observeEnergySegment(distanceKm: 19.07, energyWh: 19.07 * 36.0, avgSpeedKmh: 35, at: 2000)
        let pAlmost = learner.learningProgress()
        precondition(!pAlmost.isReady, "19.9 km must NOT be ready")
        precondition(pAlmost.progressPercent == 99, "Expected 99% at 19.9/20 km, got \(pAlmost.progressPercent)%")
        precondition(learner.remainingRangeKm(socPercent: 100, speedKmh: nil) == nil)

        // 再补 0.1 km 满 20.0 km：正式达 100% 并按完整 0%～100% 总容量（不扣低电余量）推算
        learner.observeEnergySegment(distanceKm: 0.10, energyWh: 3.6, avgSpeedKmh: 35, at: 3000)
        let pReady = learner.learningProgress()
        precondition(pReady.isReady && pReady.progressPercent == 100 && approx(pReady.remainingKmToReady, 0, tol: 0.01))
        let wh = pReady.effectiveWhPerKm ?? 0
        precondition(wh > 35 && wh < 45, "Expected blended consumption ~36-40 Wh/km, got \(wh)")

        // 校验 0%～100% 线性无底电扣除：50% 续航严格等于 100% 续航的一半
        let full = learner.remainingRangeKm(socPercent: 100, speedKmh: nil) ?? 0
        let half = learner.remainingRangeKm(socPercent: 50, speedKmh: nil) ?? 0
        precondition(approx(full, 4320.0 / wh, tol: 0.2), "Full range must use full 4320 Wh without reserve cut")
        precondition(approx(half, full * 0.5, tol: 0.2), "50% range must be exact half of full range (no reserve buffer)")
    }

    private static func testDualWindowAutomaticAdaptation() {
        var learner = RangeLearner(vin: "VIN-ADAPT", defaults: nil)
        learner.setManualBatterySpec(voltageV: 72, capacityAh: 60) // 4320 Wh

        // 长期单人骑行：80 km @ 36 Wh/km（满电 120 km）
        for i in 0..<16 {
            learner.observeEnergySegment(
                distanceKm: 5.0,
                energyWh: 180.0,
                avgSpeedKmh: 38.0,
                at: TimeInterval(1000 + i * 600)
            )
        }
        precondition(learner.hasLearnedModel)
        let soloFull = learner.totalRangeKm ?? 0
        precondition(approx(soloFull, 120.0, tol: 0.5), "Solo baseline expected ~120 km, got \(soloFull)")

        // 临时载人或顶风激烈骑行：最近 10 km @ 48 Wh/km（无需手动切换载重开关）
        for i in 0..<5 {
            learner.observeEnergySegment(
                distanceKm: 2.0,
                energyWh: 96.0,
                avgSpeedKmh: 38.0,
                at: TimeInterval(20_000 + i * 300)
            )
        }
        let homeRangeAfterLoad = learner.remainingRangeKm(socPercent: 100, speedKmh: nil) ?? 0
        let ridingRangeAfterLoad = learner.remainingRangeKm(socPercent: 100, speedKmh: 38.0) ?? 0
        precondition(homeRangeAfterLoad < soloFull - 4.0, "Home range should adapt downward automatically, got \(homeRangeAfterLoad)")
        precondition(ridingRangeAfterLoad < homeRangeAfterLoad, "Riding range (45% recent) should react faster than home range (30% recent)")
    }

    private static func testSOCFallbackRequiresDistanceAndDrop() {
        var learner = RangeLearner(vin: "VIN-SOC", defaults: nil)
        // 无理噪声拒绝
        learner.observeSOCSegment(distanceKm: 0.05, socUsedPercent: 1.0, speedKmh: 30.0, at: 1000)
        precondition(!learner.hasLearnedModel)

        // 里程够 22 km 但总掉电仅 11%（<15%）：不能达标
        learner.observeSOCSegment(distanceKm: 22.0, socUsedPercent: 11.0, speedKmh: 30.0, at: 2000)
        precondition(!learner.hasLearnedModel, "SOC track must require >= 15% total drop even if km >= 20")
        precondition(learner.learningProgress().progressPercent < 100)

        // 再掉电 5% 跑 5 km（总 27 km，总掉电 16%）：正式达 100%
        learner.observeSOCSegment(distanceKm: 5.0, socUsedPercent: 5.0, speedKmh: 30.0, at: 3000)
        precondition(learner.hasLearnedModel)
        let p = learner.learningProgress()
        precondition(p.isReady && p.progressPercent == 100)
        precondition(learner.remainingRangeKm(socPercent: 50, speedKmh: nil) != nil)
    }

    private static func testPendingBufferPersistence() {
        let suite = "polaris.test.pending.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suite)!
        defer { ud.removePersistentDomain(forName: suite) }

        var learner = RangeLearner(vin: "VIN-PENDING", defaults: ud)
        learner.setManualBatterySpec(voltageV: 72, capacityAh: 60)
        learner.observeEnergySegment(distanceKm: 1.0, energyWh: 38.0, avgSpeedKmh: 30, at: 1000)
        learner.savePendingBuffers(
            energyKm: 0.7,
            energyWh: 26.6,
            energyMovingSec: 90,
            socKm: 0.7,
            socMovingSec: 90,
            socStart: 80,
            socAnchored: true
        )

        // 模拟杀进程重启后重新加载：1.0 + 0.7 = 1.7 km 一米不丢
        let reloaded = RangeLearner(vin: "VIN-PENDING", defaults: ud)
        let p = reloaded.learningProgress()
        precondition(approx(p.effectiveLearnedKm, 1.7, tol: 0.01), "Expected 1.7 km persisted, got \(p.effectiveLearnedKm)")
        precondition(approx(p.pendingKm, 0.7, tol: 0.01))
        precondition(!p.isReady && p.progressPercent == 8)
    }

    private static func testResetPreservesBatterySpecAndClearsSamples() {
        let suite = "polaris.test.reset.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suite)!
        defer { ud.removePersistentDomain(forName: suite) }

        var learner = RangeLearner(vin: "VIN-RESET", defaults: ud)
        learner.setManualBatterySpec(voltageV: 72, capacityAh: 60)
        learner.updateBMSPackEnergyWh(voltageV: 72, capacityAh: 60, wh: 4320)
        learner.observeEnergySegment(distanceKm: 25.0, energyWh: 900.0, avgSpeedKmh: 35, at: 1000)
        precondition(learner.hasLearnedModel)

        learner.reset()
        let p = learner.learningProgress()
        precondition(!p.isReady && p.progressPercent == 0 && p.totalSampleCount == 0 && p.effectiveLearnedKm == 0)
        precondition(p.packEnergySource == .manual(voltageV: 72, capacityAh: 60), "Reset must preserve manual battery spec")
        precondition(approx(p.estimatedPackWh ?? 0, 4320.0, tol: 0.1))
        precondition(learner.profile.bmsPackWh == 4320.0, "Reset must preserve BMS pack spec")
    }

    private static func testMicroSegmentSOCDoesNotPoisonPackWh() {
        var learner = RangeLearner(vin: "VIN-MICRO-GUARD", defaults: nil)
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
        precondition(learner.profile.estimatedPackWh == nil)
        precondition(!learner.profile.hasReadySOCModel)
        precondition(!learner.hasLearnedModel, "Only 2.0 km must not be ready")
    }

    private static func testV3MigrationPurgesCloudContaminationAndPreservesPureLocal() {
        // 1) v2 档案含有旧版云端行程 ID：升级 v3 自动清理云端污染样本，但保留手动电池规格
        let cloudContaminatedJSON = """
        {
          "globalWhPerKm": 52.0,
          "learnedEnergyKm": 35.0,
          "manualPackVoltageV": 72.0,
          "manualPackCapacityAh": 60.0,
          "observedRideIDs": ["ride-1001", "cloud-day-2026-12-14-0"],
          "liveSampleCount": 3,
          "packWhSchemaVersion": 2
        }
        """.data(using: .utf8)!
        let cleaned = try! JSONDecoder().decode(RangeLearner.Profile.self, from: cloudContaminatedJSON)
        precondition(cleaned.packWhSchemaVersion == 3)
        precondition(cleaned.learnedEnergyKm == 0 && cleaned.globalWhPerKm == nil && cleaned.observedRideIDs.isEmpty)
        precondition(cleaned.manualPackVoltageV == 72.0 && cleaned.manualPackCapacityAh == 60.0)

        // 2) 纯本地 v2 档案（无云端 ID）：保留本地已学里程，按 20 km 门槛诚实计算进度
        let pureLocalJSON = """
        {
          "globalWhPerKm": 38.0,
          "learnedEnergyKm": 24.0,
          "manualPackVoltageV": 72.0,
          "manualPackCapacityAh": 60.0,
          "observedRideIDs": [],
          "liveSampleCount": 40,
          "packWhSchemaVersion": 2
        }
        """.data(using: .utf8)!
        let preserved = try! JSONDecoder().decode(RangeLearner.Profile.self, from: pureLocalJSON)
        precondition(preserved.packWhSchemaVersion == 3)
        precondition(approx(preserved.learnedEnergyKm, 24.0, tol: 0.01))
        precondition(approx(preserved.globalWhPerKm ?? 0, 38.0, tol: 0.01))
        precondition(approx(preserved.recentWhPerKm ?? 0, 38.0, tol: 0.01))
    }

    private static func testNominalVoltageAndBatterySettingsChemistry() {
        // 1) 三元锂 20 串 = 72.0V；磷酸铁锂 24 串 = 76.8V
        precondition(approx(RangeLearner.nominalPackVoltage(cellCount: 20, chemistryHint: "三元锂", measuredV: 84.0) ?? 0, 72.0, tol: 0.1))
        precondition(approx(RangeLearner.nominalPackVoltage(cellCount: 24, chemistryHint: "磷酸铁锂", measuredV: 87.6) ?? 0, 76.8, tol: 0.1))

        // 2) 自动读取「电量源设置」(nd_battery_settings) 的三元锂/磷酸铁锂 + 电压 + 容量
        let suite = "polaris.test.settings.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suite)!
        defer { ud.removePersistentDomain(forName: suite) }

        let lfpJSON = """
        {"voltagePlatform":"72v","batteryChemistry":"lfp","batteryCapacityAh":60.0}
        """.data(using: .utf8)!
        ud.set(lfpJSON, forKey: RangeLearner.BatterySettingsSpec.defaultsKey)

        var learner = RangeLearner(vin: "VIN-LFP", defaults: ud)
        learner.observeEnergySegment(distanceKm: 20.0, energyWh: 720.0, avgSpeedKmh: 35.0, at: 1000) // 36 Wh/km
        let prog = learner.learningProgress(packNominalWh: 600)
        precondition(prog.isReady && prog.progressPercent == 100)
        precondition(prog.packEnergySource == .batterySettings(voltageV: 72, capacityAh: 60, chemistry: "磷酸铁锂"))
        precondition(prog.batteryChemistryLabel == "磷酸铁锂")
        precondition(approx(prog.estimatedPackWh ?? 0, 4320.0, tol: 0.1))
        precondition(approx(prog.totalRangeKm ?? 0, 120.0, tol: 0.5))

        // 3) auto_48_72 即使容量是 32Ah 也能结合观测电压正常解析满电容量
        let auto32JSON = """
        {"voltagePlatform":"auto_48_72","batteryChemistry":"ncm","batteryCapacityAh":32.0}
        """.data(using: .utf8)!
        ud.set(auto32JSON, forKey: RangeLearner.BatterySettingsSpec.defaultsKey)
        var autoLearner = RangeLearner(vin: "VIN-AUTO-32", defaults: ud)
        autoLearner.recordObservedVoltage(83.2)
        let pAuto = autoLearner.learningProgress()
        precondition(pAuto.packEnergySource == .batterySettings(voltageV: 72, capacityAh: 32, chemistry: "三元锂"))
        precondition(approx(pAuto.estimatedPackWh ?? 0, 2304.0, tol: 0.1))
    }

    private static func testPowertrainFingerprintAutoRelearnAndArchiveRestore() {
        let suite = "polaris.test.fingerprint.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suite)!
        defer { ud.removePersistentDomain(forName: suite) }

        // 1) 初始学习 72V 60Ah (4320Wh) + 保护板 + Fardriver 控制器，学满 25 km
        var learner = RangeLearner(vin: "VIN-FP", defaults: ud)
        learner.observeEnergySegment(distanceKm: 25.0, energyWh: 900.0, avgSpeedKmh: 35.0, at: 1000)
        // 旧档案无指纹时静默采纳，绝不丢弃已有学习里程
        let adopted = learner.applyPowertrainFingerprint(
            .init(voltagePlatformV: 72, batterySource: "保护板", packWh: 4320, controllerSignature: "Fardriver:ND72450"),
            at: 1100
        )
        precondition(adopted == nil, "Legacy profile must silently adopt first fingerprint")
        precondition(approx(learner.profile.learnedEnergyKm, 25.0, tol: 0.01))

        // 2) 瞬时断链（全部 nil / unknown）绝不误触发切换
        let nilCheck = learner.applyPowertrainFingerprint(
            .init(voltagePlatformV: nil, batterySource: "unknown", packWh: nil, controllerSignature: nil),
            at: 1200
        )
        precondition(nilCheck == nil)
        precondition(approx(learner.profile.learnedEnergyKm, 25.0, tol: 0.01))

        // 3) 容量微调 ≤10%（4320Wh → 4600Wh，+6.5%）不重置
        let smallDrift = learner.applyPowertrainFingerprint(
            .init(voltagePlatformV: 72, batterySource: "保护板", packWh: 4600, controllerSignature: "Fardriver:ND72450"),
            at: 1300
        )
        precondition(smallDrift == nil, "Capacity drift <=10% must NOT reset")
        precondition(approx(learner.profile.learnedEnergyKm, 25.0, tol: 0.01))

        // 4) 更换电压平台（72V → 60V）+ 容量 >10%（4320Wh → 1920Wh）：归档旧档案并从 0% 开始新学习
        let voltageSwitch = learner.applyPowertrainFingerprint(
            .init(voltagePlatformV: 60, batterySource: "保护板", packWh: 1920, controllerSignature: "Fardriver:ND72450"),
            at: 2000
        )
        precondition(voltageSwitch != nil && voltageSwitch?.restoredFromArchive == false)
        precondition(learner.profile.learnedEnergyKm == 0, "New voltage platform must start from 0 km")
        precondition(learner.learningProgress().archivedProfileCount == 1)
        learner.observeEnergySegment(distanceKm: 22.0, energyWh: 660.0, avgSpeedKmh: 30.0, at: 2100)
        precondition(approx(learner.profile.learnedEnergyKm, 22.0, tol: 0.01))

        // 5) 切换电池来源（保护板 → 小哈换电）：独立建档
        let sourceSwitch = learner.applyPowertrainFingerprint(
            .init(voltagePlatformV: 60, batterySource: "小哈换电", packWh: 1920, controllerSignature: "Fardriver:ND72450"),
            at: 3000
        )
        precondition(sourceSwitch != nil && sourceSwitch?.restoredFromArchive == false)
        precondition(learner.profile.learnedEnergyKm == 0)
        precondition(learner.learningProgress().archivedProfileCount == 2)

        // 6) 更换控制器（Fardriver → Votol）：独立建档
        let ctrlSwitch = learner.applyPowertrainFingerprint(
            .init(voltagePlatformV: 60, batterySource: "小哈换电", packWh: 1920, controllerSignature: "Votol:EM150"),
            at: 4000
        )
        precondition(ctrlSwitch != nil && ctrlSwitch?.restoredFromArchive == false)
        precondition(learner.profile.learnedEnergyKm == 0)

        // 7) 换回原来的 72V 60Ah + 保护板 + Fardriver 控制器：无损恢复历史 25 km 学习档案！
        let restored = learner.applyPowertrainFingerprint(
            .init(voltagePlatformV: 72, batterySource: "保护板", packWh: 4320, controllerSignature: "Fardriver:ND72450"),
            at: 5000
        )
        precondition(restored != nil && restored?.restoredFromArchive == true, "Returning to original setup must restore archived profile")
        precondition(approx(learner.profile.learnedEnergyKm, 25.0, tol: 0.01), "Restored profile must preserve 25 km")

        // 8) 手动修改电池规格从 72V 60Ah 改为 84V 40Ah：自动归档并切到新档案
        let manualSwitch = learner.setManualBatterySpec(voltageV: 84, capacityAh: 40, at: 6000)
        precondition(manualSwitch != nil && manualSwitch?.restoredFromArchive == false)
        precondition(learner.profile.learnedEnergyKm == 0)
        precondition(learner.profile.manualPackVoltageV == 84 && learner.profile.manualPackCapacityAh == 40)

        // 9) 24S 铁锂 76.8V 与 20S 三元 72.0V 归入同一 72V 平台档，避免误切
        precondition(RangeLearner.voltagePlatformBucket(for: 76.8) == 72)
        precondition(RangeLearner.voltagePlatformBucket(for: 72.0) == 72)
        precondition(RangeLearner.voltagePlatformBucket(for: 86.4) == 84)
        precondition(RangeLearner.voltagePlatformBucket(for: 64.0) == 60)
    }
}
