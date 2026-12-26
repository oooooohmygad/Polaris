import Foundation
import Combine
#if canImport(UIKit)
import UIKit
#endif

/// 锂电池双轨自学习续航服务：连接实时遥测（控制器 / GPS / BMS / 计量模块）。
///
/// 核心原则：
/// - **真正学满 100%（20 km）才启用实测推算**：未达 100% 前仅展示真实学习进度，统一回落极核云端官方续航；
/// - **持久化尾段缓冲不丢里程**：未凑满单段的里程与 Wh 定期与切后台落盘，停车/重开 App 后无缝续接；
/// - **极核云端旧数据严格仅作兜底**：绝不把云端历史行程或今日用电灌进本地自学习样本；
/// - **完整 0%～100% 电池能量 + 长期/近期双窗自适应**：自动适配个人骑行风格（含激烈满把）与当下载重，无需手动切换。
@MainActor
final class RangeLearningService: ObservableObject {
    static let shared = RangeLearningService()

    /// 骑行中实时预估剩余续航（km）；未学满 100% 或无法推算时为 nil
    @Published private(set) var remainingRangeKm: Double?
    /// 供仪表 / CarPlay / BMS 叠画统一展示的有效剩余续航（km）：
    /// 自学习学满 100% 且可推算时使用实测续航；否则回落极核云端官方续航。
    @Published private(set) var displayRangeKm: Double?
    /// `displayRangeKm` 是否来自自学习实测模型（false 表示当前回落使用云端官方续航）
    @Published private(set) var isDisplayRangeLearned: Bool = false
    /// 当前车辆首页官方表显续航（km），仅在未学满 100% 或本地无法推算时兜底使用
    @Published private(set) var officialRangeKm: Int = 0
    /// 满电综合预估总续航（km）；未学满 100% 前为 nil
    @Published private(set) var totalRangeKm: Double?
    /// 当前综合电耗（Wh/km，长期 + 近期双窗融合）
    @Published private(set) var effectiveWhPerKm: Double?
    /// 累计学习里程（km，取整供展示）
    @Published private(set) var sampleCount: Int = 0
    /// 是否已真正学满 100% 并具备可用于上屏的自学习模型
    @Published private(set) var hasLearnedModel: Bool = false
    /// 完整学习进度快照（真实 0% → 100% 进度、已学里程、长期/近期电耗与满电预估）
    @Published private(set) var progress: RangeLearner.LearningProgress

    private static let movingThresholdKmh = 1.5
    /// 前台 250ms 一帧；后台定位保活时系统可能节流到数秒一帧，10 秒内均用梯形积分照常累计
    private static let maximumFrameGapSec: TimeInterval = 10
    /// 每满 300m 结算一段物理能耗（加速/巡航/滑行/动能回收充分抵消，同时减少未结算尾段滞留）
    private static let energyFlushMinKm = 0.30
    private static let energyTailFlushMinKm = 0.15
    private static let energyMaxCarryKm = 5.0
    private static let socFlushMinDrop = 1.0
    private static let socFlushMinKm = 0.25
    private static let pendingPersistIntervalSec: TimeInterval = 5.0
    private static let rollingSpeedWindowSec: TimeInterval = 180

    private var learner: RangeLearner
    private var vin: String = ""
    private var lastKnownPackWh: Double?
    private var officialRangeSOC: Int = 0

    // 实时帧状态
    private var lastFrameAt: TimeInterval?
    private var lastFrameSpeedKmh: Double?
    private var lastExternalDistanceKm: Double?
    private var lastPendingPersistAt: TimeInterval = 0

    // 轨 A（Wh/km）微段累计（含放电、滑行 0W 与 EABS 动能回收 <0W），同步持久化到 learner.profile
    private var energySegKm: Double = 0
    private var energySegWh: Double = 0
    private var energySegMovingSec: Double = 0
    private var energySegStartSOC: Double?

    // 轨 B（SOC km/%）边界对齐累计
    private var socSegKm: Double = 0
    private var socSegMovingSec: Double = 0
    private var socSegStartSOC: Double?
    private var socSegAnchored: Bool = false

    // 近 3 分钟滑动巡航均速窗口
    private var speedWindow: [(time: TimeInterval, speedKmh: Double)] = []
    private var lastObservedSOC: Double?
    /// 显示续航轻量防抖状态（避免拧油门瞬间数字剧烈跳动）
    private var smoothedLiveRangeKm: Double?
    private var lastSmoothedSOC: Double?

    private init() {
        let initial = RangeLearner(vin: "")
        self.learner = initial
        self.progress = initial.learningProgress()
        #if canImport(UIKit)
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.persistPendingBuffersIfNeeded(force: true, now: Date().timeIntervalSince1970)
            }
        }
        #endif
    }

    /// 绑定当前车辆。换车后立即加载该车的学习档案与未结算缓冲并刷新发布态。
    func bind(vin: String) {
        guard vin != self.vin else { return }
        if !self.vin.isEmpty {
            persistPendingBuffersIfNeeded(force: true, now: Date().timeIntervalSince1970)
        }
        self.vin = vin
        learner = RangeLearner(vin: vin)
        lastKnownPackWh = learner.profile.bestPackWh
        officialRangeKm = 0
        officialRangeSOC = 0
        lastObservedSOC = nil
        resetVolatileRuntimeState()
        restorePendingBuffersFromProfile()
        refreshPublished(socPercent: nil)
    }

    /// 同步当前车辆的官方首页续航与对应电量，仅在未学满 100% 或本地无法推算时兜底使用。
    func updateOfficialVehicle(vin: String, rangeKm: Int, socPercent: Int) {
        guard !vin.isEmpty else { return }
        if vin != self.vin { bind(vin: vin) }
        if rangeKm > 0 {
            officialRangeKm = rangeKm
        }
        if socPercent > 0 {
            officialRangeSOC = socPercent
            if lastObservedSOC == nil {
                lastObservedSOC = Double(socPercent)
            }
        }
        refreshPublished(socPercent: lastObservedSOC)
    }

    /// 清空当前车辆的骑行能耗学习样本（保留已配置的电池规格与保护板容量，从 0% 重新学习）
    func resetCurrentVehicleLearning() {
        learner.reset()
        lastKnownPackWh = learner.profile.bestPackWh
        resetActiveSegments(clearPersistedPending: true)
        smoothedLiveRangeKm = nil
        lastSmoothedSOC = nil
        refreshPublished(socPercent: lastObservedSOC)
    }

    /// 同步蓝牙保护板 / 计量模块直接读取的权威物理满容量（Wh），断链后持久化记忆。
    /// 若检测到底层硬件配置变更（电压平台变化 / 容量变化 >10% / 电池来源变更），自动归档并切换学习档案。
    func syncAuthoritativeBMSPack(
        voltageV: Double?,
        capacityAh: Double?,
        wh: Double,
        batterySource: String? = nil
    ) {
        guard !vin.isEmpty, wh.isFinite, RangeLearner.plausiblePackWh.contains(wh) else { return }
        if let existing = learner.profile.bmsPackWh, abs(existing - wh) < 5,
           batterySource == nil || learner.profile.fingerprint?.batterySource == batterySource {
            if lastKnownPackWh == nil {
                lastKnownPackWh = learner.profile.bestPackWh
                refreshPublished(socPercent: lastObservedSOC)
            }
            return
        }
        let switched = learner.updateBMSPackEnergyWh(
            voltageV: voltageV,
            capacityAh: capacityAh,
            wh: wh,
            batterySource: batterySource
        )
        if switched != nil {
            resetVolatileRuntimeState()
            restorePendingBuffersFromProfile()
        }
        lastKnownPackWh = learner.profile.bestPackWh
        smoothedLiveRangeKm = nil
        refreshPublished(socPercent: lastObservedSOC)
    }

    /// 车主手动校准电池规格（例如 72V · 60Ah），优先级最高并即时刷新续航预估。
    func setManualBatterySpec(voltageV: Double?, capacityAh: Double?) {
        guard !vin.isEmpty else { return }
        let switched = learner.setManualBatterySpec(voltageV: voltageV, capacityAh: capacityAh)
        if switched != nil {
            resetVolatileRuntimeState()
            restorePendingBuffersFromProfile()
        }
        lastKnownPackWh = learner.profile.bestPackWh
        smoothedLiveRangeKm = nil
        refreshPublished(socPercent: lastObservedSOC)
    }

    /// 重新读取「电量源与 BMS / 计量模块」设置（`nd_battery_settings`）并刷新发布态。
    func reloadBatterySettings() {
        smoothedLiveRangeKm = nil
        refreshPublished(socPercent: lastObservedSOC)
    }

    // MARK: - 实时遥测采集（由仪表 / 控制器 / GPS 链路调用，不另起定时器）

    /// 兼容旧签名的简化入口
    func ingest(socPercent: Double?, distanceKm: Double, speedKmh: Double, now: TimeInterval) {
        ingestLiveFrame(
            speedKmh: speedKmh,
            socPercent: socPercent,
            voltageV: nil,
            dischargeWatts: nil,
            distanceKm: distanceKm,
            isCharging: false,
            now: now
        )
    }

    /// 统一实时遥测帧入口：支持控制器/GPS 车速、BMS/计量模块实时功率与 SOC、硬件配置指纹自动切档。
    func ingestLiveFrame(
        speedKmh: Double?,
        socPercent: Double?,
        voltageV: Double?,
        dischargeWatts: Double?,
        distanceKm: Double?,
        isCharging: Bool,
        batterySource: String? = nil,
        controllerSignature: String? = nil,
        now: TimeInterval = Date().timeIntervalSince1970
    ) {
        guard !vin.isEmpty else { return }

        if batterySource != nil || controllerSignature != nil {
            let platformV: Int? = {
                if let manualV = learner.profile.manualPackVoltageV {
                    return RangeLearner.voltagePlatformBucket(for: manualV)
                }
                if let bmsV = learner.profile.bmsPackVoltageV {
                    return RangeLearner.voltagePlatformBucket(for: bmsV)
                }
                if let v = voltageV,
                   let nominal = RangeLearner.nominalPackVoltage(cellCount: nil, chemistryHint: nil, measuredV: v) {
                    return RangeLearner.voltagePlatformBucket(for: nominal)
                }
                return nil
            }()
            let fp = RangeLearner.PowertrainFingerprint(
                voltagePlatformV: platformV,
                batterySource: batterySource ?? "unknown",
                packWh: learner.profile.authoritativePackWh,
                controllerSignature: controllerSignature
            )
            if learner.applyPowertrainFingerprint(fp, at: now) != nil {
                resetVolatileRuntimeState()
                restorePendingBuffersFromProfile()
                lastKnownPackWh = learner.profile.bestPackWh
                refreshPublished(socPercent: socPercent)
            }
        }

        if let socPercent, socPercent.isFinite, socPercent > 0 {
            lastObservedSOC = socPercent
        }
        if let voltageV, voltageV.isFinite, voltageV > 30, voltageV < 130 {
            learner.recordObservedVoltage(voltageV)
        }

        let speedIsMoving = (speedKmh ?? 0) >= Self.movingThresholdKmh
        // 仅在驻车（非行驶中）时将充电态视为插枪充电：结算有效尾段并清零 SOC 起点，放开显示防抖；
        // 行驶中出现负功率是 EABS 动能回收，必须纳入物理能耗净积分！
        if isCharging && !speedIsMoving {
            flushPendingEnergyTail(socPercent: socPercent, now: now, minKm: Self.energyTailFlushMinKm)
            // 充电后重置 SOC 追踪段起点，但保留尚未结算的小尾段能量缓冲或已结算部分
            socSegKm = 0
            socSegMovingSec = 0
            socSegStartSOC = nil
            socSegAnchored = false
            lastFrameAt = nil
            lastFrameSpeedKmh = nil
            lastExternalDistanceKm = nil
            speedWindow.removeAll()
            smoothedLiveRangeKm = nil
            lastSmoothedSOC = nil
            persistPendingBuffersIfNeeded(force: true, now: now)
            refreshPublished(socPercent: lastObservedSOC)
            return
        }

        // 无有效车速来源时，不覆盖 lastFrameAt，防止打断另一条速度链路的 Δt 积分
        guard let rawSpeed = speedKmh, rawSpeed.isFinite else {
            refreshPublished(socPercent: lastObservedSOC)
            return
        }

        let dt: TimeInterval
        if let prev = lastFrameAt, now > prev {
            dt = now - prev
        } else {
            dt = 0
        }
        lastFrameAt = now

        let speed = max(0, rawSpeed)
        let previousSpeed = lastFrameSpeedKmh
        lastFrameSpeedKmh = speed
        let integrationSpeed = previousSpeed.map { ($0 + speed) / 2 } ?? speed
        let moving = speed >= Self.movingThresholdKmh

        // 停车/静止：先尝试结算有效物理能耗尾段；未能结算的短尾段或滑行段持久化保留，绝不丢弃
        guard moving else {
            flushPendingEnergyTail(socPercent: socPercent, now: now, minKm: Self.energyTailFlushMinKm)
            persistPendingBuffersIfNeeded(force: true, now: now)
            if let distanceKm, distanceKm.isFinite, distanceKm >= 0 {
                lastExternalDistanceKm = distanceKm
            }
            refreshPublished(socPercent: lastObservedSOC)
            return
        }

        // 帧间隔过大（切后台/重连）时丢弃该跨度，但保留段内已累计值
        guard dt > 0, dt <= Self.maximumFrameGapSec else {
            if let distanceKm, distanceKm.isFinite, distanceKm >= 0 {
                lastExternalDistanceKm = distanceKm
            }
            recordRollingSpeed(speed, at: now)
            refreshPublished(socPercent: lastObservedSOC)
            return
        }

        // 计算本帧真实行驶增量 Δkm：优先受 dt 约束的外部里程增量，否则按梯形车速积分
        let speedDeltaKm = integrationSpeed * dt / 3600.0
        var deltaKm = speedDeltaKm
        if let distanceKm, distanceKm.isFinite, distanceKm >= 0 {
            if let prevDist = lastExternalDistanceKm {
                if distanceKm < prevDist {
                    lastExternalDistanceKm = distanceKm
                } else {
                    let extDelta = distanceKm - prevDist
                    lastExternalDistanceKm = distanceKm
                    let maxPlausible = max(speedDeltaKm * 1.5, 0.005)
                    if extDelta > 0 && extDelta <= maxPlausible && extDelta < 0.5 {
                        deltaKm = extDelta
                    }
                }
            } else {
                lastExternalDistanceKm = distanceKm
            }
        } else {
            lastExternalDistanceKm = nil
        }

        recordRollingSpeed(speed, at: now)

        // 1) 轨 A：实时物理能耗净积分（放电 >0W、滑行 0W、EABS 动能回收 <0W 全部纳入）
        if let watts = dischargeWatts, watts.isFinite, watts >= -15_000, watts < 25_000 {
            if energySegStartSOC == nil { energySegStartSOC = socPercent }
            energySegKm += deltaKm
            energySegWh += watts * dt / 3600.0
            energySegMovingSec += dt

            if energySegKm >= Self.energyFlushMinKm, energySegMovingSec >= 5 {
                let currentWhPerKm = energySegWh / energySegKm
                if currentWhPerKm >= 10.0 && currentWhPerKm <= 120.0 {
                    flushPendingEnergyTail(socPercent: socPercent, now: now, minKm: Self.energyFlushMinKm)
                } else if energySegKm >= Self.energyMaxCarryKm {
                    // 连续长下坡或异常传感超 5 km 仍越界时清空缓冲，避免无限累积
                    energySegKm = 0
                    energySegWh = 0
                    energySegMovingSec = 0
                    energySegStartSOC = socPercent
                }
            }
        }

        // 2) 轨 B：边界对齐 SOC 掉电累计（仅真实本地骑行掉电）
        if let socPercent, socPercent.isFinite, socPercent > 0 {
            if socSegStartSOC == nil {
                socSegStartSOC = socPercent
                socSegKm = 0
                socSegMovingSec = 0
                socSegAnchored = false
            }
            socSegKm += deltaKm
            socSegMovingSec += dt

            if let startSOC = socSegStartSOC {
                let drop = startSOC - socPercent
                if drop < -2.0 {
                    // 电量明显回升（刚充过电或换电池），重开一段
                    socSegStartSOC = socPercent
                    socSegKm = 0
                    socSegMovingSec = 0
                    socSegAnchored = false
                } else if drop >= Self.socFlushMinDrop {
                    if !socSegAnchored && socSegKm < 0.8 {
                        // 首跳仅跨过不确定的小数残余，以此刻为真实 1% 起点边界重计
                        socSegStartSOC = socPercent
                        socSegKm = 0
                        socSegMovingSec = 0
                        socSegAnchored = true
                    } else if socSegKm >= Self.socFlushMinKm, socSegMovingSec >= 5 {
                        let avgSpeed = socSegKm / (socSegMovingSec / 3600.0)
                        learner.observeSOCSegment(
                            distanceKm: socSegKm,
                            socUsedPercent: drop,
                            speedKmh: avgSpeed,
                            at: now
                        )
                        socSegStartSOC = socPercent
                        socSegKm = 0
                        socSegMovingSec = 0
                        socSegAnchored = true
                    }
                }
            }
        }

        persistPendingBuffersIfNeeded(force: false, now: now)
        refreshPublished(socPercent: lastObservedSOC)
    }

    // MARK: - 云端数据同步（严格隔离：绝不把极核云端旧数据灌进本地自学习样本）

    /// 仅同步观测电压与（在无手动/保护板/电量源设置时的）兜底总容量参考；绝不把云端用电灌进自学习样本。
    func ingestCloudBattery(vin: String, battery: BatteryInfo?, todayKm: Double?) {
        guard !vin.isEmpty else { return }
        if vin != self.vin { bind(vin: vin) }

        if let v = battery?.voltage, v > 30, v < 130 {
            learner.recordObservedVoltage(v)
        }
        if let packWh = Self.inferredPackWh(from: battery) {
            learner.updatePackEnergyWh(packWh)
            if learner.profile.authoritativePackWh == nil {
                lastKnownPackWh = packWh
            } else {
                lastKnownPackWh = learner.profile.bestPackWh
            }
        }
        _ = todayKm
        refreshPublished(socPercent: lastObservedSOC)
    }

    /// 保留接口兼容，但 v3 起严禁将极核云端历史行程灌入本地自学习模型；
    /// 云端数据只在未学满 100% 或本地无法推算时用于显示兜底。
    func ingestCloudTracks(vin: String, tracks: [RideTrack]) {
        guard !vin.isEmpty else { return }
        if vin != self.vin { bind(vin: vin) }
        _ = tracks
    }

    // MARK: - 车辆首页 / 电池详情静置预测

    /// 车辆首页与电池详情专用：仅在自学习真正学满 100% 且可有效推算时返回实测续航，
    /// 否则回落极核云端官方续航。
    func homeRange(
        forVin vin: String,
        socPercent: Int,
        officialRangeKm: Int,
        packNominalWh: Double? = nil
    ) -> (value: Int, isLearned: Bool) {
        guard socPercent > 0 else { return (officialRangeKm, false) }
        let activeLearner = (vin == self.vin && !vin.isEmpty) ? learner : RangeLearner(vin: vin)
        let pack = packNominalWh ?? (vin == self.vin ? lastKnownPackWh : nil)
        guard activeLearner.isReady(packNominalWh: pack),
              let km = activeLearner.remainingRangeKm(
                socPercent: Double(socPercent),
                speedKmh: nil,
                packNominalWh: pack
              ) else {
            return (officialRangeKm, false)
        }
        let rounded = Int(km.rounded())
        guard rounded > 0, rounded <= 600 else { return (officialRangeKm, false) }
        return (rounded, true)
    }

    // MARK: - 内部辅助

    private func recordRollingSpeed(_ speedKmh: Double, at now: TimeInterval) {
        speedWindow.append((time: now, speedKmh: speedKmh))
        let cutoff = now - Self.rollingSpeedWindowSec
        if let firstValid = speedWindow.firstIndex(where: { $0.time >= cutoff }), firstValid > 0 {
            speedWindow.removeFirst(firstValid)
        }
        if speedWindow.count > 900 {
            speedWindow.removeFirst(speedWindow.count - 900)
        }
    }

    private var rollingCruiseSpeedKmh: Double? {
        guard !speedWindow.isEmpty else { return nil }
        let sum = speedWindow.reduce(0.0) { $0 + $1.speedKmh }
        return sum / Double(speedWindow.count)
    }

    private func applyLiveRangeSmoothing(raw: Double, soc: Double) -> Double {
        guard let prev = smoothedLiveRangeKm else {
            smoothedLiveRangeKm = raw
            lastSmoothedSOC = soc
            return raw
        }
        // 电量明显回升（充过电）或大幅跳变时直接刷新，不拖泥带水
        if let prevSOC = lastSmoothedSOC, soc - prevSOC >= 2.0 {
            smoothedLiveRangeKm = raw
            lastSmoothedSOC = soc
            return raw
        }
        // 非对称轻量防抖：允许更快反映高耗电下修，抑制瞬时滑行/回收引起的上跳
        let delta = raw - prev
        let clamped: Double
        if delta < 0 {
            clamped = max(delta, -1.5)
        } else {
            clamped = min(delta, 0.4)
        }
        let next = max(0.5, prev + clamped)
        smoothedLiveRangeKm = next
        lastSmoothedSOC = soc
        return next
    }

    private func refreshPublished(socPercent: Double?) {
        let snap = learner.learningProgress(packNominalWh: lastKnownPackWh)
        progress = snap
        hasLearnedModel = snap.isReady
        totalRangeKm = snap.totalRangeKm
        effectiveWhPerKm = snap.effectiveWhPerKm
        sampleCount = Int(snap.effectiveLearnedKm.rounded())

        let effectiveSOC: Double? = {
            if let socPercent, socPercent.isFinite, socPercent > 0 { return socPercent }
            if officialRangeSOC > 0 { return Double(officialRangeSOC) }
            return nil
        }()

        if snap.isReady,
           let soc = effectiveSOC,
           let rawLearned = learner.remainingRangeKm(
               socPercent: soc,
               speedKmh: rollingCruiseSpeedKmh,
               packNominalWh: lastKnownPackWh
           ) {
            let output = rollingCruiseSpeedKmh != nil
                ? applyLiveRangeSmoothing(raw: rawLearned, soc: soc)
                : rawLearned
            remainingRangeKm = output
            displayRangeKm = output
            isDisplayRangeLearned = true
        } else {
            remainingRangeKm = nil
            smoothedLiveRangeKm = nil
            lastSmoothedSOC = nil
            // 自学习未满 100% 或无法推算时，回落极核云端官方续航
            if officialRangeKm > 0 {
                if let liveSOC = socPercent, liveSOC.isFinite, liveSOC > 0,
                   officialRangeSOC > 0, abs(liveSOC - Double(officialRangeSOC)) >= 2 {
                    let scaled = Double(officialRangeKm) * (liveSOC / Double(officialRangeSOC))
                    displayRangeKm = min(300, max(1, scaled))
                } else {
                    displayRangeKm = Double(officialRangeKm)
                }
            } else {
                displayRangeKm = nil
            }
            isDisplayRangeLearned = false
        }
    }

    private func flushPendingEnergyTail(socPercent: Double?, now: TimeInterval, minKm: Double) {
        guard energySegKm >= minKm, energySegWh > 0.5, energySegMovingSec >= 5 else { return }
        let whPerKm = energySegWh / energySegKm
        // 若刚经历滑行/回收暂低于 10 Wh/km，保留缓冲与下段加速合并，不丢失里程
        guard whPerKm >= 10.0, whPerKm <= 120.0 else { return }
        let avgSpeed = energySegKm / (energySegMovingSec / 3600.0)
        let socDrop: Double? = {
            guard let start = energySegStartSOC, let cur = socPercent, start > cur else { return nil }
            return start - cur
        }()
        learner.observeEnergySegment(
            distanceKm: energySegKm,
            energyWh: energySegWh,
            avgSpeedKmh: avgSpeed,
            socUsedPercent: socDrop,
            packNominalWh: lastKnownPackWh,
            at: now
        )
        energySegKm = 0
        energySegWh = 0
        energySegMovingSec = 0
        energySegStartSOC = socPercent
        learner.savePendingBuffers(
            energyKm: 0,
            energyWh: 0,
            energyMovingSec: 0,
            socKm: socSegKm,
            socMovingSec: socSegMovingSec,
            socStart: socSegStartSOC,
            socAnchored: socSegAnchored
        )
        lastPendingPersistAt = now
    }

    private func persistPendingBuffersIfNeeded(force: Bool, now: TimeInterval) {
        guard !vin.isEmpty else { return }
        if !force, now - lastPendingPersistAt < Self.pendingPersistIntervalSec { return }
        lastPendingPersistAt = now
        learner.savePendingBuffers(
            energyKm: energySegKm,
            energyWh: energySegWh,
            energyMovingSec: energySegMovingSec,
            socKm: socSegKm,
            socMovingSec: socSegMovingSec,
            socStart: socSegStartSOC,
            socAnchored: socSegAnchored
        )
    }

    private func restorePendingBuffersFromProfile() {
        let p = learner.profile
        energySegKm = p.pendingEnergyKm
        energySegWh = p.pendingEnergyWh
        energySegMovingSec = p.pendingEnergyMovingSec
        energySegStartSOC = nil
        socSegKm = p.pendingSOCKm
        socSegMovingSec = p.pendingSOCMovingSec
        socSegStartSOC = p.pendingSOCStart
        socSegAnchored = p.pendingSOCAnchored
    }

    private func resetVolatileRuntimeState() {
        lastFrameAt = nil
        lastFrameSpeedKmh = nil
        lastExternalDistanceKm = nil
        lastPendingPersistAt = 0
        speedWindow.removeAll()
        smoothedLiveRangeKm = nil
        lastSmoothedSOC = nil
    }

    private func resetActiveSegments(clearPersistedPending: Bool) {
        resetVolatileRuntimeState()
        energySegKm = 0
        energySegWh = 0
        energySegMovingSec = 0
        energySegStartSOC = nil
        socSegKm = 0
        socSegMovingSec = 0
        socSegStartSOC = nil
        socSegAnchored = false
        if clearPersistedPending && !vin.isEmpty {
            learner.savePendingBuffers(
                energyKm: 0,
                energyWh: 0,
                energyMovingSec: 0,
                socKm: 0,
                socMovingSec: 0,
                socStart: nil,
                socAnchored: false
            )
        }
    }

    /// 从云端电池详情推导兜底标称电池包总能量（仅当无手动/保护板/电量源设置时作为兜底参考）
    static func inferredPackWh(from battery: BatteryInfo?) -> Double? {
        guard let cap = battery?.capacity, cap > 5, cap < 300 else { return nil }
        let nominalV = RangeLearner.nominalPackVoltage(
            cellCount: nil,
            chemistryHint: battery?.type,
            measuredV: battery?.voltage
        ) ?? 0
        guard nominalV > 0 else { return nil }
        return cap * nominalV
    }

    static func inferredNominalVoltage(from measuredV: Double) -> Double {
        RangeLearner.nominalPackVoltage(cellCount: nil, chemistryHint: nil, measuredV: measuredV) ?? 0
    }

    /// 当前车辆的学习档案（供设置页与详情页展示）
    var profile: RangeLearner.Profile { learner.profile }
}
