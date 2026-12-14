import Foundation
import Combine

/// 双轨自学习续航服务：连接实时遥测（控制器 / GPS / BMS / 计量模块）与极核云端先验数据。
///
/// 核心机制：
/// - **行驶中实时积分**：车速 > 1.5 km/h 且未充电时累加真实里程与净放电能量（Wh），
///   每满 0.5 km 以「段均速」写入 Wh/km 速度桶；同时按 ≥3% SOC 大窗口以「段均速」写入 SOC 轨；
/// - **3 分钟滑动均速防抖**：预测骑行剩余续航时用近 3 分钟滑动巡航均速查桶，避免拧油门续航剧烈跳动；
/// - **云端先验热身**：结合车辆标称电池包 Wh、今日用电及近期云端骑行记录，缩短冷启动周期；
/// - **首页静置续航**：无实时车速时按历史各速度桶里程加权估算，拿到样本后自动替代官方表显续航。
@MainActor
final class RangeLearningService: ObservableObject {
    static let shared = RangeLearningService()

    /// 骑行中实时预估剩余续航（km）；为 nil 表示当前无有效电量或样本不足
    @Published private(set) var remainingRangeKm: Double?
    /// 供仪表 / CarPlay / BMS 叠画统一展示的有效剩余续航（km）：
    /// 样本充足时使用自学习实测续航；样本不足时自动回落为车辆首页官方续航（按实时 SOC 等比修正）。
    @Published private(set) var displayRangeKm: Double?
    /// `displayRangeKm` 是否来自自学习实测模型（false 表示当前回落使用官方续航）
    @Published private(set) var isDisplayRangeLearned: Bool = false
    /// 当前车辆首页官方表显续航（km），样本不足时作为仪表/CarPlay 叠画兜底值
    @Published private(set) var officialRangeKm: Int = 0
    /// 满电综合预估总续航（km）
    @Published private(set) var totalRangeKm: Double?
    /// 当前综合电耗（Wh/km）
    @Published private(set) var effectiveWhPerKm: Double?
    /// 累计学习里程（km，取整供展示）
    @Published private(set) var sampleCount: Int = 0
    /// 是否已具备可用于上屏的自学习模型
    @Published private(set) var hasLearnedModel: Bool = false
    /// 完整学习进度快照（进度%、样本数、已学里程、分速度桶状态），供 UI 直接展示
    @Published private(set) var progress: RangeLearner.LearningProgress

    private static let movingThresholdKmh = 1.5
    /// 前台 250ms 一帧；后台（定位保活）时系统可能把循环节流到数秒一帧，
    /// 10 秒内的跨度用梯形积分照常累计，更长的跨度（进程被挂起后恢复）才丢弃。
    private static let maximumFrameGapSec: TimeInterval = 10
    /// 冷启动首段 150m 即刻生效，常规骑行按 500m 结算，让加速/巡航/滑行/动能回收自然成对抵消
    private static let energyColdStartFlushMinKm = 0.15
    private static let energyFlushMinKm = 0.50
    private static let energyMaxCarryKm = 3.0
    private static let socFlushMinDrop = 1.0
    private static let socFlushMinKm = 0.25
    private static let rollingSpeedWindowSec: TimeInterval = 180

    private var learner: RangeLearner
    private var vin: String = ""
    private var lastKnownPackWh: Double?
    private var officialRangeSOC: Int = 0

    // 实时帧状态
    private var lastFrameAt: TimeInterval?
    private var lastFrameSpeedKmh: Double?
    private var lastExternalDistanceKm: Double?

    // 轨 A（Wh/km）微段累计（含放电、滑行 0W 与 EABS 动能回收 <0W）
    private var energySegKm: Double = 0
    private var energySegWh: Double = 0
    private var energySegMovingSec: Double = 0
    private var energySegStartSOC: Double?

    // 轨 B（SOC km/%）边界对齐累计
    private var socSegKm: Double = 0
    private var socSegMovingSec: Double = 0
    private var socSegStartSOC: Double?
    private var socSegAnchored: Bool = false

    // 近 3 分钟滑动巡航均速窗口（防拧油门续航抖动）
    private var speedWindow: [(time: TimeInterval, speedKmh: Double)] = []
    private var lastObservedSOC: Double?

    private init() {
        let initial = RangeLearner(vin: "")
        self.learner = initial
        self.progress = initial.learningProgress()
    }

    /// 绑定当前车辆。换车后立即加载该车的学习档案并刷新发布态。
    func bind(vin: String) {
        guard vin != self.vin else { return }
        self.vin = vin
        learner = RangeLearner(vin: vin)
        lastKnownPackWh = learner.profile.bestPackWh
        officialRangeKm = 0
        officialRangeSOC = 0
        lastObservedSOC = nil
        resetActiveSegments()
        refreshPublished(socPercent: nil)
    }

    /// 同步当前车辆的官方首页续航与对应电量，作为样本不足时仪表 / CarPlay 叠画的兜底值。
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

    /// 清空当前车辆的自学习数据（换电池或重新校准时使用）
    func resetCurrentVehicleLearning() {
        learner.reset()
        lastKnownPackWh = nil
        resetActiveSegments()
        refreshPublished(socPercent: lastObservedSOC)
    }

    /// 同步蓝牙保护板 / 计量模块直接读取的权威物理满容量（Wh），断链后持久化记忆，不会被云端原厂规格覆盖。
    func syncAuthoritativeBMSPack(voltageV: Double?, capacityAh: Double?, wh: Double) {
        guard !vin.isEmpty, wh.isFinite, RangeLearner.plausiblePackWh.contains(wh) else { return }
        // 避免高频 250ms 循环里重复落盘同一规格
        if let existing = learner.profile.bmsPackWh, abs(existing - wh) < 5 {
            if lastKnownPackWh == nil {
                lastKnownPackWh = learner.profile.bestPackWh
                refreshPublished(socPercent: lastObservedSOC)
            }
            return
        }
        learner.updateBMSPackEnergyWh(voltageV: voltageV, capacityAh: capacityAh, wh: wh)
        lastKnownPackWh = learner.profile.bestPackWh
        refreshPublished(socPercent: lastObservedSOC)
    }

    /// 车主手动校准电池规格（例如 72V · 60Ah），优先级最高并即时刷新续航预估。
    func setManualBatterySpec(voltageV: Double?, capacityAh: Double?) {
        guard !vin.isEmpty else { return }
        learner.setManualBatterySpec(voltageV: voltageV, capacityAh: capacityAh)
        lastKnownPackWh = learner.profile.bestPackWh
        refreshPublished(socPercent: lastObservedSOC)
    }

    /// 重新读取「电量源与 BMS / 计量模块」设置（`nd_battery_settings`）并刷新发布态。
    func reloadBatterySettings() {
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

    /// 统一实时遥测帧入口：支持控制器/GPS 车速、BMS/计量模块实时功率与 SOC。
    func ingestLiveFrame(
        speedKmh: Double?,
        socPercent: Double?,
        voltageV: Double?,
        dischargeWatts: Double?,
        distanceKm: Double?,
        isCharging: Bool,
        now: TimeInterval = Date().timeIntervalSince1970
    ) {
        guard !vin.isEmpty else { return }

        if let socPercent, socPercent.isFinite, socPercent > 0 {
            lastObservedSOC = socPercent
        }
        if let voltageV, voltageV.isFinite, voltageV > 30, voltageV < 130 {
            learner.recordObservedVoltage(voltageV)
        }

        let speedIsMoving = (speedKmh ?? 0) >= Self.movingThresholdKmh
        // 仅在驻车（非行驶中）时将充电态视为插枪充电并重置活跃段；
        // 行驶中出现负功率是 EABS 动能回收，必须纳入物理能耗净积分而不能当成插枪充电！
        if isCharging && !speedIsMoving {
            flushPendingEnergyTail(socPercent: socPercent, now: now)
            resetActiveSegments()
            refreshPublished(socPercent: lastObservedSOC)
            return
        }

        // 无有效车速来源（如仅连 BMS 未连控制器，此时可能由 GPS 回调独立喂速度）：
        // 不覆盖 lastFrameAt，防止打断另一条速度链路的 Δt 积分。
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
        // 梯形积分：用前后两帧均速，后台节流导致帧间隔变长时里程依然准确
        let integrationSpeed = previousSpeed.map { ($0 + speed) / 2 } ?? speed
        let moving = speed >= Self.movingThresholdKmh

        // 停车/静止：结算已达到 50 米的有效物理能耗尾段（跑多少学多少），保留未满窗的 SOC 累计
        guard moving else {
            flushPendingEnergyTail(socPercent: socPercent, now: now)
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

        // 计算本帧真实行驶增量 Δkm：优先受 dt 约束的外部里程增量，缺失或跨源混喂时统一按梯形车速积分，杜绝重复计距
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
            // 当前帧无外部里程基准时清零旧基准，防止下次外部帧把中间多帧的距离重复扣算一次
            lastExternalDistanceKm = nil
        }

        recordRollingSpeed(speed, at: now)

        // 1) 轨 A：实时物理能耗净积分（包含放电 >0W、松油门滑行 0W、EABS 动能回收 <0W）
        //    过去丢弃 ≤15W 会丢失滑行距离与回收能量，导致 Wh/km 虚高 30%~60%
        if let watts = dischargeWatts, watts.isFinite, watts >= -15_000, watts < 25_000 {
            if energySegStartSOC == nil { energySegStartSOC = socPercent }
            energySegKm += deltaKm
            energySegWh += watts * dt / 3600.0
            energySegMovingSec += dt

            let targetKm = hasLearnedModel ? Self.energyFlushMinKm : Self.energyColdStartFlushMinKm
            if energySegKm >= targetKm, energySegMovingSec >= 5 {
                let currentWhPerKm = energySegWh / energySegKm
                if currentWhPerKm >= 10.0 && currentWhPerKm <= 120.0 {
                    flushPendingEnergyTail(socPercent: socPercent, now: now, minKm: targetKm)
                } else if energySegKm >= Self.energyMaxCarryKm {
                    // 连续长下坡/异常传感超 3 km 仍越界时清空缓冲，避免无限累积
                    energySegKm = 0
                    energySegWh = 0
                    energySegMovingSec = 0
                    energySegStartSOC = socPercent
                }
                // 若因滑行/动能回收/短下坡暂低于 10 Wh/km，保留缓冲与下一段加速合并，不丢弃滑行里程
            }
        }

        // 2) 轨 B：边界对齐 SOC 掉电累计（首次跳变用于对齐真实整数边缘，避免 0.1km 跨边误判为 1%）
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
                        // 首跳仅跨过不确定的小数残余（例如 73.1%→72.9%），以此刻为真实 1% 起点边界重计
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

        refreshPublished(socPercent: lastObservedSOC)
    }

    // MARK: - 云端数据先验热身（电池包容量 + 今日用电 + 历史骑行）

    /// 从极核云端电池详情与今日骑行里程同步电池包总能量并吸收单日用电先验。
    func ingestCloudBattery(vin: String, battery: BatteryInfo?, todayKm: Double?) {
        guard !vin.isEmpty else { return }
        if vin != self.vin { bind(vin: vin) }

        if let v = battery?.voltage, v > 30, v < 130 {
            learner.recordObservedVoltage(v)
        }
        // 估算电池包标称总能量（Wh = Ah × 标称电压）；
        // 若已有手动规格或蓝牙保护板直读的权威容量，云端数据不再覆盖 lastKnownPackWh
        if let packWh = Self.inferredPackWh(from: battery) {
            learner.updatePackEnergyWh(packWh)
            if learner.profile.authoritativePackWh == nil {
                lastKnownPackWh = packWh
            } else {
                lastKnownPackWh = learner.profile.bestPackWh
            }
        }

        // 今日用电（kWh）+ 今日里程（km）作为单日级物理能耗先验（跑多少学多少，不设 2km 门槛）
        if let km = todayKm, km >= 0.2,
           let usedKWh = battery?.powerUseToday, usedKWh >= 0.01 {
            let dayStr = Self.dayKeyFormatter.string(from: Date())
            // 按里程每增加 5 km 形成一个新桶 key，避免同一天重复叠加同一份累计值
            let stepBucket = Int((km / 5.0).rounded(.down))
            let id = "cloud-day-\(dayStr)-\(stepBucket)"
            _ = learner.observeCloudRide(
                id: id,
                distanceKm: km,
                durationMinutes: 0,
                socUsed: nil,
                energyWh: usedKWh * 1000.0,
                packNominalWh: lastKnownPackWh
            )
        }

        refreshPublished(socPercent: lastObservedSOC)
    }

    /// 从极核云端历史骑行记录吸收先验样本（幂等按 rideId 去重，冷启动当天即可生效）。
    func ingestCloudTracks(vin: String, tracks: [RideTrack]) {
        guard !vin.isEmpty, !tracks.isEmpty else { return }
        if vin != self.vin { bind(vin: vin) }

        var changed = false
        for track in tracks.prefix(40) {
            if learner.observeCloudRide(
                id: "ride-\(track.id)",
                distanceKm: track.mileage,
                durationMinutes: track.durationMinutes,
                socUsed: track.socUsed,
                energyWh: track.energyWh,
                packNominalWh: lastKnownPackWh
            ) {
                changed = true
            }
        }
        if changed {
            refreshPublished(socPercent: lastObservedSOC)
        }
    }

    // MARK: - 车辆首页 / 电池详情静置预测

    /// 车辆首页与电池详情专用：拿到有效样本后返回自学习剩余续航（km），样本不足时回落官方续航。
    func homeRange(
        forVin vin: String,
        socPercent: Int,
        officialRangeKm: Int,
        packNominalWh: Double? = nil
    ) -> (value: Int, isLearned: Bool) {
        guard socPercent > 0 else { return (officialRangeKm, false) }
        let activeLearner = (vin == self.vin && !vin.isEmpty) ? learner : RangeLearner(vin: vin)
        guard activeLearner.hasLearnedModel else { return (officialRangeKm, false) }
        let pack = packNominalWh ?? (vin == self.vin ? lastKnownPackWh : nil)
        guard let km = activeLearner.remainingRangeKm(
            socPercent: Double(socPercent),
            speedKmh: nil,
            packNominalWh: pack
        ) else {
            return (officialRangeKm, false)
        }
        let rounded = Int(km.rounded())
        guard rounded > 0, rounded <= 400 else { return (officialRangeKm, false) }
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

    /// 近 3 分钟滑动巡航均速（用于骑行中查桶预测，平滑不随油门抖动）
    private var rollingCruiseSpeedKmh: Double? {
        guard !speedWindow.isEmpty else { return nil }
        let sum = speedWindow.reduce(0.0) { $0 + $1.speedKmh }
        return sum / Double(speedWindow.count)
    }

    private func refreshPublished(socPercent: Double?) {
        let snap = learner.learningProgress(packNominalWh: lastKnownPackWh)
        progress = snap
        hasLearnedModel = snap.isReady
        totalRangeKm = snap.totalRangeKm
        effectiveWhPerKm = snap.effectiveWhPerKm
        sampleCount = Int(learner.totalLearnedKm.rounded())

        let effectiveSOC: Double? = {
            if let socPercent, socPercent.isFinite, socPercent > 0 { return socPercent }
            if officialRangeSOC > 0 { return Double(officialRangeSOC) }
            return nil
        }()

        if let soc = effectiveSOC,
           let learned = learner.remainingRangeKm(
               socPercent: soc,
               speedKmh: rollingCruiseSpeedKmh,
               packNominalWh: lastKnownPackWh
           ) {
            remainingRangeKm = learned
            displayRangeKm = learned
            isDisplayRangeLearned = true
        } else {
            remainingRangeKm = nil
            // 样本不足时回落为车辆首页官方续航；若实时 BMS 电量已变化，按比例平滑修正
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

    private func flushPendingEnergyTail(socPercent: Double?, now: TimeInterval, minKm: Double = 0.15) {
        guard energySegKm >= minKm, energySegWh > 0.5, energySegMovingSec >= 5 else { return }
        let whPerKm = energySegWh / energySegKm
        // 红灯刹停尾段若刚经历滑行/回收导致 <10 Wh/km，留着与下次绿灯起步自然合并，不要白白丢弃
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
    }

    private func resetActiveSegments() {
        lastFrameAt = nil
        lastFrameSpeedKmh = nil
        lastExternalDistanceKm = nil
        energySegKm = 0
        energySegWh = 0
        energySegMovingSec = 0
        energySegStartSOC = nil
        socSegKm = 0
        socSegMovingSec = 0
        socSegStartSOC = nil
        socSegAnchored = false
        speedWindow.removeAll()
    }

    /// 从云端电池详情推导标称电池包总能量（Wh = Ah × 标称电压平台）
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

    /// 根据实测电压推导常见两轮电动车电池标称电压平台（非对称满电区间，72V 满电 84V~87.6V 恒归 72V）
    static func inferredNominalVoltage(from measuredV: Double) -> Double {
        RangeLearner.nominalPackVoltage(cellCount: nil, chemistryHint: nil, measuredV: measuredV) ?? 0
    }

    private static let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// 当前车辆的学习档案（供设置页与详情页展示）
    var profile: RangeLearner.Profile { learner.profile }
}
