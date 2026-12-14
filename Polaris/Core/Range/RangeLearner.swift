import Foundation

/// 双轨自学习续航引擎：按车辆（VIN）与速度分桶学习真实能耗。
///
/// 相比单轨「每 1% 电量跑几公里」的优化：
/// 1. **双轨制（Wh/km 优先，SOC km/% 兜底）**：
///    - 物理能耗轨（Wh/km）：连了 BMS / 计量模块 / 控制器或有云端用电数据时，直接学习真实电耗，
///      彻底规避 1% 整数跳变与急加速压降虚电；
///    - 通用 SOC 轨（km/%）：无电流数据时用大窗口（≥2% SOC）+ 段均速学习，避免红灯瞬时速度归错桶。
/// 2. **真实软边界权重**：按实际速度在相邻桶中心之间的比例分摊，修复旧版中心减中心恒为 0 的缺陷。
/// 3. **冷启动零浪费 + 近期衰减自适应**：
///    - 首公里起即参与累积加权，满阈值即平滑输出；
///    - 每桶有效样本上限 60 km（等效指数衰减），入冬/换胎后骑 2–3 次自动收敛到新工况。
/// 4. **双场景预测**：
///    - 骑行中（传入 3 分钟滑动均速）：桶间线性插值，既贴合当前巡航速度又不随拧油门剧烈抖动；
///    - 车辆首页静置（speedKmh == nil）：按各速度桶历史里程加权综合预测，反映车主日常真实习惯。
struct RangeLearner {
    /// 每个 VIN 的持久化学习档案（向后兼容旧版 JSON 字段）
    struct Profile: Codable, Equatable {
        static let bucketCount = 5
        /// 取消最低门槛：只要跑出有效样本即刻参与学习与预测（跑多少学多少）
        static let minimumEnergyBucketKm = 0.0
        static let minimumSOCBucketKm = 0.0
        static let minimumEnergyGlobalKm = 0.0
        static let minimumSOCGlobalKm = 0.0
        /// 有效里程上限：超过后按近似指数衰减，使近期 ~60 km 始终占主导（自适应冬夏温差与电池衰减）
        static let effectiveKmCap = 60.0

        // MARK: Track B — SOC 轨（km / %）
        var bucketKm: [Double] = Array(repeating: 0, count: Profile.bucketCount)
        var bucketKmPerPercent: [Double?] = Array(repeating: nil, count: Profile.bucketCount)
        var globalKmPerPercent: Double? = nil
        var learnedKm: Double = 0

        // MARK: Track A — 物理能耗轨（Wh / km）
        var bucketEnergyKm: [Double] = Array(repeating: 0, count: Profile.bucketCount)
        var bucketWhPerKm: [Double?] = Array(repeating: nil, count: Profile.bucketCount)
        var globalWhPerKm: Double? = nil
        var learnedEnergyKm: Double = 0
        /// 电池包可用总能量估计（Wh），用于把 Wh/km 换算为剩余续航 km
        var estimatedPackWh: Double? = nil
        /// 电池包容量算法版本（v2 起禁止用短段 1% 跳变反推总能量，加载旧版自动清理污染值）
        var packWhSchemaVersion: Int = 2
        /// 车主手动校准的电池规格（优先级最高，例如 72V × 60Ah = 4320 Wh）
        var manualPackVoltageV: Double? = nil
        var manualPackCapacityAh: Double? = nil
        /// 已连接蓝牙保护板 / 计量模块直接读出的电池物理满容量（Wh），断链后持久化保留
        var bmsPackWh: Double? = nil
        var bmsPackVoltageV: Double? = nil
        var bmsPackCapacityAh: Double? = nil
        /// 最近一次观测到的有效整包电压（V），用于「电量源设置」选为自动电压平台时辅助解析标称电压
        var lastObservedVoltageV: Double? = nil

        /// 已吸收的云端行程/单日去重 ID（保留最近 80 条）
        var observedRideIDs: [String] = []
        /// 实时骑行已写入的有效样本段数（含 Wh/km 与 SOC 轨）
        var liveSampleCount: Int = 0
        var updatedAt: TimeInterval = 0

        var manualPackWh: Double? {
            guard let v = manualPackVoltageV, let ah = manualPackCapacityAh,
                  v >= 24, v <= 150, ah >= 5, ah <= 400 else { return nil }
            let wh = v * ah
            return RangeLearner.plausiblePackWh.contains(wh) ? wh : nil
        }

        var authoritativePackWh: Double? {
            if let manual = manualPackWh { return manual }
            if let bms = bmsPackWh, RangeLearner.plausiblePackWh.contains(bms) { return bms }
            return nil
        }

        var bestPackWh: Double? {
            if let auth = authoritativePackWh { return auth }
            if let est = estimatedPackWh, RangeLearner.plausiblePackWh.contains(est) { return est }
            return nil
        }

        var hasAnyBucket: Bool {
            hasReadyEnergyModel || hasReadySOCModel
        }

        var hasGlobal: Bool {
            globalWhPerKm != nil || globalKmPerPercent != nil
        }

        var hasReadyEnergyModel: Bool {
            guard bestPackWh != nil else { return false }
            if learnedEnergyKm > Self.minimumEnergyGlobalKm, globalWhPerKm != nil {
                return true
            }
            for i in 0..<Self.bucketCount {
                if bucketWhPerKm[i] != nil, bucketEnergyKm[i] > Self.minimumEnergyBucketKm {
                    return true
                }
            }
            return false
        }

        var hasReadySOCModel: Bool {
            if learnedKm > Self.minimumSOCGlobalKm, globalKmPerPercent != nil {
                return true
            }
            for i in 0..<Self.bucketCount {
                if bucketKmPerPercent[i] != nil, bucketKm[i] > Self.minimumSOCBucketKm {
                    return true
                }
            }
            return false
        }

        init() {}

        enum CodingKeys: String, CodingKey {
            case bucketKm, bucketKmPerPercent, globalKmPerPercent, learnedKm
            case bucketEnergyKm, bucketWhPerKm, globalWhPerKm, learnedEnergyKm, estimatedPackWh
            case packWhSchemaVersion, manualPackVoltageV, manualPackCapacityAh
            case bmsPackWh, bmsPackVoltageV, bmsPackCapacityAh, lastObservedVoltageV
            case observedRideIDs, liveSampleCount, updatedAt
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            bucketKm = Self.padded(try c.decodeIfPresent([Double].self, forKey: .bucketKm), fill: 0)
            bucketKmPerPercent = Self.padded(try c.decodeIfPresent([Double?].self, forKey: .bucketKmPerPercent), fill: nil)
            globalKmPerPercent = try c.decodeIfPresent(Double.self, forKey: .globalKmPerPercent)
            learnedKm = try c.decodeIfPresent(Double.self, forKey: .learnedKm) ?? 0

            bucketEnergyKm = Self.padded(try c.decodeIfPresent([Double].self, forKey: .bucketEnergyKm), fill: 0)
            bucketWhPerKm = Self.padded(try c.decodeIfPresent([Double?].self, forKey: .bucketWhPerKm), fill: nil)
            globalWhPerKm = try c.decodeIfPresent(Double.self, forKey: .globalWhPerKm)
            learnedEnergyKm = try c.decodeIfPresent(Double.self, forKey: .learnedEnergyKm) ?? 0
            estimatedPackWh = try c.decodeIfPresent(Double.self, forKey: .estimatedPackWh)
            packWhSchemaVersion = try c.decodeIfPresent(Int.self, forKey: .packWhSchemaVersion) ?? 0
            manualPackVoltageV = try c.decodeIfPresent(Double.self, forKey: .manualPackVoltageV)
            manualPackCapacityAh = try c.decodeIfPresent(Double.self, forKey: .manualPackCapacityAh)
            bmsPackWh = try c.decodeIfPresent(Double.self, forKey: .bmsPackWh)
            bmsPackVoltageV = try c.decodeIfPresent(Double.self, forKey: .bmsPackVoltageV)
            bmsPackCapacityAh = try c.decodeIfPresent(Double.self, forKey: .bmsPackCapacityAh)
            lastObservedVoltageV = try c.decodeIfPresent(Double.self, forKey: .lastObservedVoltageV)

            if packWhSchemaVersion < 2 {
                // 旧版（v1.0.8–v1.1.0）在 0.1km 短段遇到 1% 整数 SOC 跳变时会把 estimatedPackWh 拉低到 ~600Wh，
                // 升级后自动清理旧版不可信估计值（保留已学电耗样本），等待保护板/手动规格/大窗口重新校准。
                estimatedPackWh = nil
                packWhSchemaVersion = 2
            }

            observedRideIDs = try c.decodeIfPresent([String].self, forKey: .observedRideIDs) ?? []
            liveSampleCount = try c.decodeIfPresent(Int.self, forKey: .liveSampleCount) ?? 0
            updatedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .updatedAt) ?? 0
        }

        private static func padded<T>(_ array: [T]?, fill: T) -> [T] {
            var out = array ?? []
            if out.count > bucketCount { out = Array(out.prefix(bucketCount)) }
            while out.count < bucketCount { out.append(fill) }
            return out
        }
    }

    /// 速度桶边界（km/h）：[0–15, 15–25, 25–35, 35–45, 45+]
    static let bucketEdges: [Double] = [0, 15, 25, 35, 45, 200]
    /// 各桶代表中心速度（km/h）：用于软边界分摊与预测插值
    static let bucketCenters: [Double] = [10, 20, 30, 40, 55]
    /// 各速度桶展示标签
    static let bucketLabels: [String] = ["0–15", "15–25", "25–35", "35–45", "45+"]

    /// 单个速度桶的当前学习状态（供 UI 展示各速度区间样本与实测电耗）
    struct BucketStatus: Equatable, Identifiable {
        let index: Int
        let label: String
        let energyKm: Double
        let whPerKm: Double?
        let socKm: Double
        let kmPerPercent: Double?
        let isReady: Bool

        var id: Int { index }
    }

    /// 镜像读取仪表「电量源与 BMS / 计量模块」设置（`nd_battery_settings`），无需用户重复录入电压/类型曲线/容量。
    struct BatterySettingsSpec: Codable, Equatable {
        static let defaultsKey = "nd_battery_settings"
        let voltagePlatform: String
        let batteryChemistry: String
        let batteryCapacityAh: Double

        enum CodingKeys: String, CodingKey {
            case voltagePlatform, batteryChemistry, batteryCapacityAh
        }

        init(voltagePlatform: String, batteryChemistry: String, batteryCapacityAh: Double) {
            self.voltagePlatform = voltagePlatform
            self.batteryChemistry = batteryChemistry
            self.batteryCapacityAh = batteryCapacityAh
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            voltagePlatform = try c.decodeIfPresent(String.self, forKey: .voltagePlatform) ?? "auto_48_72"
            batteryChemistry = try c.decodeIfPresent(String.self, forKey: .batteryChemistry) ?? "ncm"
            batteryCapacityAh = try c.decodeIfPresent(Double.self, forKey: .batteryCapacityAh) ?? 32.0
        }

        var fixedNominalVoltageV: Double? {
            switch voltagePlatform {
            case "48v": return 48
            case "60v": return 60
            case "72v": return 72
            case "84v": return 84
            case "96v": return 96
            default: return nil
            }
        }

        static func load(from defaults: UserDefaults?) -> BatterySettingsSpec? {
            guard let data = defaults?.data(forKey: Self.defaultsKey),
                  let spec = try? JSONDecoder().decode(BatterySettingsSpec.self, from: data),
                  spec.batteryCapacityAh.isFinite,
                  spec.batteryCapacityAh >= 5,
                  spec.batteryCapacityAh <= 400 else { return nil }
            return spec
        }

        /// 将「电量源设置」解析为可用总能量（Wh）。
        /// 若电压平台已显式选定（如 72V）直接采用；若为自动电压平台且用户已改过容量（≠默认32Ah）则结合实测电压推导标称电压。
        func resolvedPack(measuredVoltageV: Double?) -> (voltageV: Double, capacityAh: Double, wh: Double)? {
            let ah = batteryCapacityAh
            guard ah >= 5, ah <= 400 else { return nil }
            if let fixedV = fixedNominalVoltageV {
                let wh = fixedV * ah
                return RangeLearner.plausiblePackWh.contains(wh) ? (fixedV, ah, wh) : nil
            }
            // auto_48_72 模式下：若用户修改了容量（如 60Ah）且有观测电压，则结合真实电压区段推导标称平台
            guard abs(ah - 32.0) >= 0.5,
                  let v = RangeLearner.nominalPackVoltage(
                    cellCount: nil,
                    chemistryHint: batteryChemistry,
                    measuredV: measuredVoltageV
                  ) else { return nil }
            let wh = v * ah
            return RangeLearner.plausiblePackWh.contains(wh) ? (v, ah, wh) : nil
        }
    }

    /// 电池包总能量来源（供 UI 直观展示是手动设置、保护板直读、电量源设置还是自动估算）
    enum PackEnergySource: Equatable {
        case manual(voltageV: Double, capacityAh: Double)
        case bms(voltageV: Double?, capacityAh: Double?)
        case batterySettings(voltageV: Double, capacityAh: Double)
        case cloudOrInferred
        case unknown
    }

    /// 面向 UI 展示的自学习进度快照（进度百分比、样本数、学习里程与分速度桶明细）
    struct LearningProgress: Equatable {
        let isReady: Bool
        let activeTrackTitle: String
        let progressRatio: Double
        let progressPercent: Int
        let learnedEnergyKm: Double
        let learnedSOCKm: Double
        let effectiveLearnedKm: Double
        let requiredKm: Double
        let remainingKmToReady: Double
        let liveSampleCount: Int
        let cloudRideCount: Int
        let totalSampleCount: Int
        let readyBucketCount: Int
        let totalBucketCount: Int
        let estimatedPackWh: Double?
        let packEnergySource: PackEnergySource
        let effectiveWhPerKm: Double?
        let effectiveKmPerPercent: Double?
        let totalRangeKm: Double?
        let buckets: [BucketStatus]
        let updatedAt: TimeInterval
    }

    /// 物理电耗合理区间（Wh/km）：两轮电动车实测约 12–90 Wh/km，放宽至 10–120 兜底极端工况
    private static let plausibleWhPerKm = 10.0...120.0
    /// 每 1% 电量可行驶公里数合理区间（对应满电 15–400 km）
    private static let plausibleKmPerPercent = 0.15...4.0
    /// 电池包可用能量合理区间（Wh）：覆盖 48V12Ah (~576Wh) 到 96V150Ah (~14400Wh) 改装大锂电
    static let plausiblePackWh = 300.0...15000.0
    private static let keyPrefix = "polaris.range.profile."

    private(set) var profile: Profile
    private let vin: String
    private let defaults: UserDefaults?

    init(vin: String, defaults: UserDefaults? = .standard) {
        self.vin = vin
        self.defaults = defaults
        if !vin.isEmpty,
           let data = defaults?.data(forKey: Self.keyPrefix + vin),
           let saved = try? JSONDecoder().decode(Profile.self, from: data) {
            profile = saved
        } else {
            profile = Profile()
        }
    }

    // MARK: - 电池总能量校准

    /// 更新电池包标称/可用能量（Wh，云端或大窗口估算），供 Wh/km 轨道换算剩余续航。
    mutating func updatePackEnergyWh(_ wh: Double, at now: TimeInterval = Date().timeIntervalSince1970) {
        guard wh.isFinite, Self.plausiblePackWh.contains(wh) else { return }
        if let existing = profile.estimatedPackWh {
            profile.estimatedPackWh = existing + (wh - existing) * 0.25
        } else {
            profile.estimatedPackWh = wh
        }
        profile.packWhSchemaVersion = 2
        profile.updatedAt = now
        save()
    }

    /// 写入已连接蓝牙保护板 / 计量模块的权威物理容量（Wh）：立即生效并持久化，不受旧估计值或云端原厂容量污染。
    mutating func updateBMSPackEnergyWh(
        voltageV: Double?,
        capacityAh: Double?,
        wh: Double,
        at now: TimeInterval = Date().timeIntervalSince1970
    ) {
        guard wh.isFinite, Self.plausiblePackWh.contains(wh) else { return }
        profile.bmsPackWh = wh
        if let voltageV, voltageV >= 24, voltageV <= 150 { profile.bmsPackVoltageV = voltageV }
        if let capacityAh, capacityAh >= 5, capacityAh <= 400 { profile.bmsPackCapacityAh = capacityAh }
        profile.packWhSchemaVersion = 2
        profile.updatedAt = now
        save()
    }

    /// 车主手动设置（或清空）电池规格（例如 72V · 60Ah），优先级最高，即时生效。
    mutating func setManualBatterySpec(
        voltageV: Double?,
        capacityAh: Double?,
        at now: TimeInterval = Date().timeIntervalSince1970
    ) {
        if let v = voltageV, let ah = capacityAh,
           v >= 24, v <= 150, ah >= 5, ah <= 400,
           Self.plausiblePackWh.contains(v * ah) {
            profile.manualPackVoltageV = v
            profile.manualPackCapacityAh = ah
        } else {
            profile.manualPackVoltageV = nil
            profile.manualPackCapacityAh = nil
        }
        profile.packWhSchemaVersion = 2
        profile.updatedAt = now
        save()
    }

    /// 统一推导电池包标称电压（V）：
    /// 1) 优先按「电芯串数 × 电芯标称压」计算（三元 3.6V / 铁锂 3.2V / 钛酸锂 2.3V），不受满电虚高或加速压降影响；
    /// 2) 有串数但无电芯类型时按常见电动车串数段映射（如 20–24 串 = 72V，24 串且电压 > 89V 判为 84V）；
    /// 3) 无串数仅剩实时电压时采用非对称满电区间（71.5~88.0V 全部归为 72V，彻底杜绝 72V 满电 84V 被误判成 84V）。
    static func nominalPackVoltage(
        cellCount: Int?,
        chemistryHint: String?,
        measuredV: Double?
    ) -> Double? {
        if let n = cellCount, (8...36).contains(n) {
            let hint = (chemistryHint ?? "").lowercased()
            if hint.contains("lfp") || hint.contains("铁锂") || hint.contains("磷酸") {
                return Double(n) * 3.2
            }
            if hint.contains("lto") || hint.contains("钛酸") {
                return Double(n) * 2.3
            }
            if hint.contains("ncm") || hint.contains("三元") || hint.contains("ternary") {
                return Double(n) * 3.6
            }
            switch n {
            case ...16: return 48
            case 17...19: return 60
            case 20...23: return 72
            case 24:
                // 24 串铁锂满电 87.6V（72V 档）；24 串三元满电 100.8V（84V 档）
                if let mv = measuredV, mv > 89.0 { return 84 }
                return 72
            case 25...28: return 84
            default: return 96
            }
        }
        guard let mv = measuredV, mv.isFinite, mv > 30, mv < 130 else { return nil }
        if mv < 59.0 { return 48 }
        if mv < 71.5 { return 60 }
        if mv <= 88.0 { return 72 }
        if mv < 102.0 { return 84 }
        return 96
    }

    /// 记录最近一次有效整包电压（V），用于「电量源设置」自动电压平台辅助解析。
    mutating func recordObservedVoltage(_ voltageV: Double) {
        guard voltageV.isFinite, voltageV > 30, voltageV < 130 else { return }
        if let prev = profile.lastObservedVoltageV, abs(prev - voltageV) < 1.5 { return }
        profile.lastObservedVoltageV = voltageV
        save()
    }

    /// 解析当前生效的电池总能量（优先级：手动规格 > 蓝牙 BMS/计量模块 > 电量源设置(nd_battery_settings) > 传入云端容量 > 大窗口反推）。
    private func resolvedPackEnergy(externalPackWh: Double?) -> (wh: Double, source: PackEnergySource)? {
        if let manualWh = profile.manualPackWh,
           let v = profile.manualPackVoltageV,
           let ah = profile.manualPackCapacityAh {
            return (manualWh, .manual(voltageV: v, capacityAh: ah))
        }
        if let bmsWh = profile.bmsPackWh, Self.plausiblePackWh.contains(bmsWh) {
            return (bmsWh, .bms(voltageV: profile.bmsPackVoltageV, capacityAh: profile.bmsPackCapacityAh))
        }
        if let settingsSpec = BatterySettingsSpec.load(from: defaults),
           let resolved = settingsSpec.resolvedPack(measuredVoltageV: profile.lastObservedVoltageV) {
            return (resolved.wh, .batterySettings(voltageV: resolved.voltageV, capacityAh: resolved.capacityAh))
        }
        if let ext = externalPackWh, Self.plausiblePackWh.contains(ext) {
            return (ext, .cloudOrInferred)
        }
        if let est = profile.estimatedPackWh, Self.plausiblePackWh.contains(est) {
            return (est, .cloudOrInferred)
        }
        return nil
    }

    // MARK: - 轨 A：物理能耗学习（Wh/km）

    /// 记录一段真实耗电行驶样本（优先轨道，不受 SOC 整数跳变与压降虚电干扰）。
    /// - Parameters:
    ///   - distanceKm: 本段行驶里程（km）
    ///   - energyWh: 本段净消耗能量（Wh）
    ///   - avgSpeedKmh: 本段**平均车速**（km/h）；nil 表示未知，仅更新全局电耗
    ///   - socUsedPercent: 可选同步记录的电量降幅（≥2% 时同时更新 SOC 轨与总包容量估计）
    ///   - packNominalWh: 可选已知电池包能量（Wh）
    mutating func observeEnergySegment(
        distanceKm: Double,
        energyWh: Double,
        avgSpeedKmh: Double?,
        socUsedPercent: Double? = nil,
        packNominalWh: Double? = nil,
        at now: TimeInterval = Date().timeIntervalSince1970
    ) {
        guard distanceKm >= 0.05, distanceKm <= 150, energyWh > 0.5 else { return }
        let whPerKm = energyWh / distanceKm
        guard whPerKm.isFinite, Self.plausibleWhPerKm.contains(whPerKm) else { return }

        if let packNominalWh, Self.plausiblePackWh.contains(packNominalWh) {
            updatePackEnergyWh(packNominalWh, at: now)
        } else if profile.authoritativePackWh == nil,
                  let socUsedPercent, socUsedPercent >= 8.0, socUsedPercent <= 80,
                  distanceKm >= 3.0 {
            // 仅在大窗口（≥8% SOC 且 ≥3 km）才反推总包能量，严禁在 0.1km/1% 短段因整数 SOC 跳变污染 estimatedPackWh
            let inferredPack = energyWh / (socUsedPercent / 100.0)
            if Self.plausiblePackWh.contains(inferredPack) {
                updatePackEnergyWh(inferredPack, at: now)
            }
        }

        // 更新全局 Wh/km（里程加权 + 近期衰减上限）
        profile.globalWhPerKm = Self.blend(
            current: profile.globalWhPerKm,
            currentKm: profile.learnedEnergyKm,
            sample: whPerKm,
            sampleKm: distanceKm,
            capKm: Profile.effectiveKmCap * 2.0
        )
        profile.learnedEnergyKm += distanceKm

        // 按本段均速做软边界双桶分摊
        if let avgSpeedKmh, avgSpeedKmh.isFinite, avgSpeedKmh >= 1 {
            for (idx, weight) in Self.softWeights(for: avgSpeedKmh) {
                let wKm = distanceKm * weight
                profile.bucketWhPerKm[idx] = Self.blend(
                    current: profile.bucketWhPerKm[idx],
                    currentKm: profile.bucketEnergyKm[idx],
                    sample: whPerKm,
                    sampleKm: wKm,
                    capKm: Profile.effectiveKmCap
                )
                profile.bucketEnergyKm[idx] += wKm
            }
        }

        // 仅当段长 ≥ 0.8 km 且电量降幅 ≥ 2% 时才同步写入 SOC 轨，防止 100m 微段偶遇 1% 整数跳变污染 km/%
        if let socUsedPercent, socUsedPercent >= 2.0, distanceKm >= 0.8 {
            observeSOCSegmentInternal(distanceKm: distanceKm, socUsedPercent: socUsedPercent, avgSpeedKmh: avgSpeedKmh)
        }

        profile.liveSampleCount += 1
        profile.updatedAt = now
        save()
    }

    // MARK: - 轨 B：通用 SOC 学习（km/%）

    /// 记录一段 SOC 掉电行驶样本（无 BMS/电流数据时的通用轨道）。
    /// 取消最低 2.5 km 门槛：电量变化 ≥1% 且里程 ≥0.15 km 即可按段均速写入学习。
    mutating func observeSOCSegment(
        distanceKm: Double,
        socUsedPercent: Double,
        speedKmh: Double,
        at now: TimeInterval = Date().timeIntervalSince1970
    ) {
        let speed: Double? = (speedKmh.isFinite && speedKmh >= 1) ? speedKmh : nil
        guard observeSOCSegmentInternal(distanceKm: distanceKm, socUsedPercent: socUsedPercent, avgSpeedKmh: speed) else {
            return
        }
        profile.liveSampleCount += 1
        profile.updatedAt = now
        save()
    }

    @discardableResult
    private mutating func observeSOCSegmentInternal(
        distanceKm: Double,
        socUsedPercent: Double,
        avgSpeedKmh: Double?
    ) -> Bool {
        guard distanceKm >= 0.15, distanceKm <= 200,
              socUsedPercent >= 1.0, socUsedPercent <= 80 else { return false }
        let perPercent = distanceKm / socUsedPercent
        guard perPercent.isFinite, Self.plausibleKmPerPercent.contains(perPercent) else { return false }

        profile.globalKmPerPercent = Self.blend(
            current: profile.globalKmPerPercent,
            currentKm: profile.learnedKm,
            sample: perPercent,
            sampleKm: distanceKm,
            capKm: Profile.effectiveKmCap * 2.0
        )
        profile.learnedKm += distanceKm

        if let avgSpeedKmh, avgSpeedKmh.isFinite, avgSpeedKmh >= 1 {
            for (idx, weight) in Self.softWeights(for: avgSpeedKmh) {
                let wKm = distanceKm * weight
                profile.bucketKmPerPercent[idx] = Self.blend(
                    current: profile.bucketKmPerPercent[idx],
                    currentKm: profile.bucketKm[idx],
                    sample: perPercent,
                    sampleKm: wKm,
                    capKm: Profile.effectiveKmCap
                )
                profile.bucketKm[idx] += wKm
            }
        }
        return true
    }

    // MARK: - 云端历史行程 / 单日用电先验热身（幂等去重）

    /// 从极核云端历史骑行或单日汇总吸收先验样本，按 `id` 去重，解决冷启动等待问题。
    @discardableResult
    mutating func observeCloudRide(
        id: String,
        distanceKm: Double,
        durationMinutes: Int,
        socUsed: Double?,
        energyWh: Double?,
        packNominalWh: Double? = nil,
        at now: TimeInterval = Date().timeIntervalSince1970
    ) -> Bool {
        guard !id.isEmpty, !profile.observedRideIDs.contains(id) else { return false }
        guard distanceKm >= 0.2, distanceKm <= 200 else { return false }

        let avgSpeed: Double? = {
            guard durationMinutes > 0 else { return nil }
            let v = distanceKm / (Double(durationMinutes) / 60.0)
            return (v >= 4 && v <= 95) ? v : nil
        }()

        var absorbed = false
        if let energyWh, energyWh > 1 {
            let whPerKm = energyWh / distanceKm
            if Self.plausibleWhPerKm.contains(whPerKm) {
                observeEnergySegment(
                    distanceKm: distanceKm,
                    energyWh: energyWh,
                    avgSpeedKmh: avgSpeed,
                    socUsedPercent: socUsed,
                    packNominalWh: packNominalWh,
                    at: now
                )
                // 云端行程单独计入 observedRideIDs，不重复累加 liveSampleCount
                profile.liveSampleCount = max(0, profile.liveSampleCount - 1)
                absorbed = true
            }
        }
        if !absorbed, let socUsed, socUsed >= 1.0 {
            if observeSOCSegmentInternal(distanceKm: distanceKm, socUsedPercent: socUsed, avgSpeedKmh: avgSpeed) {
                absorbed = true
            }
        }
        guard absorbed else { return false }

        profile.observedRideIDs.append(id)
        if profile.observedRideIDs.count > 80 {
            profile.observedRideIDs.removeFirst(profile.observedRideIDs.count - 80)
        }
        profile.updatedAt = now
        save()
        return true
    }

    /// 清空当前车辆的自学习档案（换电池或需要重新校准时使用）
    mutating func reset() {
        profile = Profile()
        guard !vin.isEmpty else { return }
        defaults?.removeObject(forKey: Self.keyPrefix + vin)
    }

    /// 面向 UI 与测试的自学习进度快照：透明展示进度%、样本数、各速度桶覆盖情况。
    func learningProgress(packNominalWh: Double? = nil) -> LearningProgress {
        let resolvedPack = resolvedPackEnergy(externalPackWh: packNominalWh)
        let usablePackWh = resolvedPack?.wh
        let packSource = resolvedPack?.source ?? .unknown
        let energyReady = (usablePackWh != nil) && (
            (profile.learnedEnergyKm > Profile.minimumEnergyGlobalKm && profile.globalWhPerKm != nil)
            || (0..<Profile.bucketCount).contains {
                profile.bucketWhPerKm[$0] != nil && profile.bucketEnergyKm[$0] > Profile.minimumEnergyBucketKm
            }
        )
        let socReady = profile.hasReadySOCModel
        let ready = energyReady || socReady

        let activeTrackTitle: String
        if energyReady {
            activeTrackTitle = "物理能耗 (Wh/km)"
        } else if socReady {
            activeTrackTitle = "电量窗口 (km/%)"
        } else if profile.learnedEnergyKm > 0, usablePackWh == nil {
            activeTrackTitle = "已采电耗 · 待校准电池容量"
        } else {
            activeTrackTitle = "等待首段骑行"
        }

        // 无最低里程门槛：只要产生任意有效样本立即进入 100% 实测状态，跑多少学多少
        let requiredKm = 0.0
        let effectiveLearnedKm = max(profile.learnedEnergyKm, profile.learnedKm)
        let rawRatio = ready ? 1.0 : 0.0
        let percent = ready ? 100 : 0
        let remainingKm = 0.0

        let buckets: [BucketStatus] = (0..<Profile.bucketCount).map { i in
            let bEnergyReady = usablePackWh != nil
                && profile.bucketWhPerKm[i] != nil
                && profile.bucketEnergyKm[i] > Profile.minimumEnergyBucketKm
            let bSOCReady = profile.bucketKmPerPercent[i] != nil
                && profile.bucketKm[i] > Profile.minimumSOCBucketKm
            return BucketStatus(
                index: i,
                label: Self.bucketLabels[i],
                energyKm: profile.bucketEnergyKm[i],
                whPerKm: profile.bucketWhPerKm[i],
                socKm: profile.bucketKm[i],
                kmPerPercent: profile.bucketKmPerPercent[i],
                isReady: bEnergyReady || bSOCReady
            )
        }

        let liveCount = profile.liveSampleCount
        let cloudCount = profile.observedRideIDs.count
        let inferredTotalSamples: Int = {
            let explicit = liveCount + cloudCount
            if explicit > 0 { return explicit }
            // 兼容旧版未记录 liveSampleCount 的历史档案
            return totalLearnedKm >= 0.5 ? max(1, Int((totalLearnedKm / 1.5).rounded(.up))) : 0
        }()

        return LearningProgress(
            isReady: ready,
            activeTrackTitle: activeTrackTitle,
            progressRatio: rawRatio,
            progressPercent: percent,
            learnedEnergyKm: profile.learnedEnergyKm,
            learnedSOCKm: profile.learnedKm,
            effectiveLearnedKm: effectiveLearnedKm,
            requiredKm: requiredKm,
            remainingKmToReady: remainingKm,
            liveSampleCount: liveCount,
            cloudRideCount: cloudCount,
            totalSampleCount: inferredTotalSamples,
            readyBucketCount: buckets.filter(\.isReady).count,
            totalBucketCount: Profile.bucketCount,
            estimatedPackWh: usablePackWh,
            packEnergySource: packSource,
            effectiveWhPerKm: effectiveWhPerKm,
            effectiveKmPerPercent: Self.kmPerPercent(at: nil, profile: profile),
            totalRangeKm: remainingRangeKm(socPercent: 100, speedKmh: nil, packNominalWh: usablePackWh),
            buckets: buckets,
            updatedAt: profile.updatedAt
        )
    }

    // MARK: - 预测

    /// 是否已具备可用于上屏的稳定自学习模型（含「电量源设置」解析出的电池容量）
    var hasLearnedModel: Bool {
        if resolvedPackEnergy(externalPackWh: nil) != nil {
            if (profile.learnedEnergyKm > Profile.minimumEnergyGlobalKm && profile.globalWhPerKm != nil)
                || (0..<Profile.bucketCount).contains(where: {
                    profile.bucketWhPerKm[$0] != nil && profile.bucketEnergyKm[$0] > Profile.minimumEnergyBucketKm
                }) {
                return true
            }
        }
        return profile.hasReadyEnergyModel || profile.hasReadySOCModel
    }

    /// 累计学习有效里程（双轨取大，供设置与电池详情展示置信度）
    var totalLearnedKm: Double {
        max(profile.learnedEnergyKm, profile.learnedKm)
    }

    /// 当前综合电耗（Wh/km），优先返回各速度桶按里程加权后的日常综合电耗
    var effectiveWhPerKm: Double? {
        Self.whPerKm(at: nil, profile: profile)
    }

    /// 由当前电量与巡航速度推算剩余续航（km）。
    /// - Parameters:
    ///   - socPercent: 当前电量百分比（0...100）
    ///   - speedKmh: 骑行中传入 3 分钟滑动均速；首页静置传 nil（按历史速度桶里程加权）
    ///   - packNominalWh: 可选实时电池包标称总能量（Wh），优先于缓存估计值
    func remainingRangeKm(
        socPercent: Double,
        speedKmh: Double?,
        packNominalWh: Double? = nil
    ) -> Double? {
        let clampedSOC = min(max(socPercent, 0), 100)
        guard clampedSOC > 0 else { return nil }

        // 优先轨道 A：物理能耗（Wh/km）+ 可用总能量（Wh）
        // 电池总能量优先级：手动设置规格 > 蓝牙 BMS/计量模块读取 > 外部传入云端容量 > 大窗口反推估计
        let usablePackWh = resolvedPackEnergy(externalPackWh: packNominalWh)?.wh
        if let packWh = usablePackWh,
           let whPerKm = Self.whPerKm(at: speedKmh, profile: profile),
           whPerKm > 0 {
            let remainWh = packWh * (clampedSOC / 100.0)
            let km = remainWh / whPerKm
            if km.isFinite, km > 0.5, km <= 400 {
                return km
            }
        }

        // 兜底轨道 B：通用 SOC 轨（km/%）
        if let kmPerPct = Self.kmPerPercent(at: speedKmh, profile: profile) {
            let km = kmPerPct * clampedSOC
            if km.isFinite, km > 0.5, km <= 400 {
                return km
            }
        }
        return nil
    }

    /// 满电总续航（km）
    var totalRangeKm: Double? {
        remainingRangeKm(socPercent: 100, speedKmh: nil)
    }

    // MARK: - 数学工具（软边界分摊、加权衰减、双桶插值）

    /// 速度 → 主桶下标
    static func bucketIndex(for speedKmh: Double) -> Int {
        for i in 0..<Profile.bucketCount {
            if speedKmh < bucketEdges[i + 1] { return i }
        }
        return Profile.bucketCount - 1
    }

    /// 真实软边界权重：根据实际速度在相邻两桶中心间的距离做线性分摊，权重之和恒为 1.0。
    static func softWeights(for speedKmh: Double) -> [(Int, Double)] {
        if speedKmh <= bucketCenters[0] {
            return [(0, 1.0)]
        }
        let last = Profile.bucketCount - 1
        if speedKmh >= bucketCenters[last] {
            return [(last, 1.0)]
        }
        for i in 0..<last {
            let lo = bucketCenters[i]
            let hi = bucketCenters[i + 1]
            if speedKmh >= lo && speedKmh <= hi {
                let ratio = (speedKmh - lo) / max(hi - lo, 0.001)
                let wHi = min(max(ratio, 0), 1)
                let wLo = 1.0 - wHi
                if wLo < 0.02 { return [(i + 1, 1.0)] }
                if wHi < 0.02 { return [(i, 1.0)] }
                return [(i, wLo), (i + 1, wHi)]
            }
        }
        return [(last, 1.0)]
    }

    /// 里程加权 + 近期衰减平滑：早期快速收敛，长期按上限 `capKm` 衰减以适应冬夏温差与电池老化。
    private static func blend(
        current: Double?,
        currentKm: Double,
        sample: Double,
        sampleKm: Double,
        capKm: Double
    ) -> Double {
        guard let current, currentKm > 0 else { return sample }
        let effectiveExisting = min(currentKm, capKm)
        let weight = min(0.45, sampleKm / (effectiveExisting + sampleKm))
        return current + (sample - current) * weight
    }

    private static func whPerKm(at speedKmh: Double?, profile: Profile) -> Double? {
        interpolateMetric(
            speedKmh: speedKmh,
            values: profile.bucketWhPerKm,
            kms: profile.bucketEnergyKm,
            minBucketKm: Profile.minimumEnergyBucketKm,
            globalValue: profile.globalWhPerKm,
            globalKm: profile.learnedEnergyKm,
            minGlobalKm: Profile.minimumEnergyGlobalKm
        )
    }

    private static func kmPerPercent(at speedKmh: Double?, profile: Profile) -> Double? {
        interpolateMetric(
            speedKmh: speedKmh,
            values: profile.bucketKmPerPercent,
            kms: profile.bucketKm,
            minBucketKm: Profile.minimumSOCBucketKm,
            globalValue: profile.globalKmPerPercent,
            globalKm: profile.learnedKm,
            minGlobalKm: Profile.minimumSOCGlobalKm
        )
    }

    /// 统一双场景查表：
    /// - `speedKmh == nil`（首页静置）：返回所有就绪速度桶的「里程加权均值」（无就绪桶时回落全局值）；
    /// - `speedKmh != nil`（骑行中）：按实际速度在就绪桶之间做软边界线性插值，缺桶时找最近就绪桶或全局值。
    private static func interpolateMetric(
        speedKmh: Double?,
        values: [Double?],
        kms: [Double],
        minBucketKm: Double,
        globalValue: Double?,
        globalKm: Double,
        minGlobalKm: Double
    ) -> Double? {
        var readyIndices: [Int] = []
        for i in 0..<Profile.bucketCount {
            if values[i] != nil, kms[i] > minBucketKm {
                readyIndices.append(i)
            }
        }

        // 场景 1：首页静置 / 速度未知 → 按历史里程加权综合各速度桶
        guard let speedKmh else {
            if !readyIndices.isEmpty {
                var weightedSum = 0.0
                var weightTotal = 0.0
                for i in readyIndices {
                    let w = min(kms[i], Profile.effectiveKmCap)
                    weightedSum += values[i]! * w
                    weightTotal += w
                }
                if weightTotal > 0 { return weightedSum / weightTotal }
            }
            if globalKm > minGlobalKm, let globalValue { return globalValue }
            return nil
        }

        // 场景 2：骑行中 → 在就绪桶之间做中心速度线性插值
        if !readyIndices.isEmpty {
            // 找到包裹 speedKmh 的左右最近就绪桶
            var leftIdx: Int?
            var rightIdx: Int?
            for i in readyIndices {
                if bucketCenters[i] <= speedKmh { leftIdx = i }
                if rightIdx == nil, bucketCenters[i] >= speedKmh { rightIdx = i }
            }
            if let l = leftIdx, let r = rightIdx {
                if l == r { return values[l] }
                let lo = bucketCenters[l]
                let hi = bucketCenters[r]
                let ratio = min(max((speedKmh - lo) / max(hi - lo, 0.001), 0), 1)
                return values[l]! * (1.0 - ratio) + values[r]! * ratio
            }
            if let l = leftIdx { return values[l] }
            if let r = rightIdx { return values[r] }
        }

        if globalKm > minGlobalKm, let globalValue { return globalValue }
        return nil
    }

    private func save() {
        guard !vin.isEmpty,
              let data = try? JSONEncoder().encode(profile) else { return }
        defaults?.set(data, forKey: Self.keyPrefix + vin)
    }
}

/// 骑行途中的能耗与里程累积，产出「本次实测单位能耗」。
struct RideEnergyAccumulator {
    /// 累计里程（km）
    private(set) var distanceKm: Double = 0
    /// 累计能耗（Wh）
    private(set) var energyWh: Double = 0
    private var lastSampleAt: TimeInterval?

    static let minimumKm = 2.0

    mutating func addDistance(_ km: Double) {
        guard km > 0, km < 5 else { return }
        distanceKm += km
    }

    mutating func addPowerSample(voltage: Double, current: Double, at time: TimeInterval) {
        defer { lastSampleAt = time }
        guard voltage > 1, current > 0, let lastSampleAt else { return }
        let dt = time - lastSampleAt
        guard dt > 0, dt < 5 else { return }
        energyWh += voltage * current * dt / 3600
    }

    mutating func reset() {
        distanceKm = 0
        energyWh = 0
        lastSampleAt = nil
    }
}
