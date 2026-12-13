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
}
