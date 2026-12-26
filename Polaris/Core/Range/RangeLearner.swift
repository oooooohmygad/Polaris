import Foundation

/// 锂电池双轨自学习续航引擎（按车辆 VIN 持久化）。
///
/// 核心算法（参考开源 VESC / OVMS / foxBMS 与车企 DTE 工程实践）：
/// 1. **真正 0% → 100% 学满门槛（默认 20 km 有效本地骑行）**：
///    - 未学满 100% 前绝不提前覆盖表显续航，统一回落极核云端官方续航；
///    - 物理能耗轨（Wh/km）需累计 ≥ 20 km 有效本地骑行且具备满电总能量（Wh）；
///    - 纯 SOC 兜底轨（km/%）需同时满足 ≥ 20 km 且累计真实耗电 ≥ 15%，彻底规避 1% 整数跨格误差。
/// 2. **长期习惯 + 近期滑动窗口（EWMA 双窗自适应）**：
///    - 长期窗口（衰减上限 80 km）忠实学出车主长期骑行习惯（无论温柔通勤还是满把激烈骑行）；
///    - 近期窗口（衰减上限 12 km）自动感知临时载人、逆风、坡度或气温变化，无需任何手动载重切换；
///    - 静止看首页按 70% 长期 + 30% 近期加权，骑行中按 55% 长期 + 45% 近期加权。
/// 3. **完整 0%～100% 满电总能量（不扣低电保护余量）**：
///    - 优先级：手动电池规格 > 蓝牙保护板/计量模块直读 > 电量源设置（三元锂/磷酸铁锂 + 电压 + 容量）> 兜底估算；
///    - 重置样本仅清空骑行能耗样本，完整保留已配置的电池规格与保护板容量。
/// 4. **极核云端旧数据严格仅作兜底**：
///    - 云端历史行程与今日用电绝不混入本地自学习模型，仅在未学满 100% 或本地无法推算时用于界面显示兜底。
struct RangeLearner {
    /// 每个 VIN 的持久化学习档案（向后兼容旧版 JSON 字段）
    struct Profile: Codable, Equatable {
        static let bucketCount = 5
        /// 物理能耗轨（Wh/km）学满 100% 门槛：20 km 真实本地骑行
        static let requiredEnergyKm = 20.0
        /// 纯 SOC 兜底轨（km/%）学满 100% 门槛：20 km 且累计真实耗电 ≥ 15%
        static let requiredSOCKm = 20.0
        static let requiredSOCDropPercent = 15.0
        /// 长期习惯衰减上限（km）：保留长期骑行风格，同时允许随季节与电池衰减平滑收敛
        static let longTermKmCap = 80.0
        /// 近期滑动窗口衰减上限（km）：自动响应近期载重/路况/骑行节奏变化
        static let recentKmCap = 12.0
        /// 兼容旧常量名
        static let effectiveKmCap = 60.0
        static let minimumEnergyBucketKm = 0.0
        static let minimumSOCBucketKm = 0.0
        static let minimumEnergyGlobalKm = requiredEnergyKm
        static let minimumSOCGlobalKm = requiredSOCKm

        // MARK: Track B — SOC 轨（km / %）
        var bucketKm: [Double] = Array(repeating: 0, count: Profile.bucketCount)
        var bucketKmPerPercent: [Double?] = Array(repeating: nil, count: Profile.bucketCount)
        var globalKmPerPercent: Double? = nil
        var recentKmPerPercent: Double? = nil
        var learnedKm: Double = 0
        var recentSOCKm: Double = 0
        var learnedSOCDropPercent: Double = 0

        // MARK: Track A — 物理能耗轨（Wh / km）
        var bucketEnergyKm: [Double] = Array(repeating: 0, count: Profile.bucketCount)
        var bucketWhPerKm: [Double?] = Array(repeating: nil, count: Profile.bucketCount)
        var globalWhPerKm: Double? = nil
        var recentWhPerKm: Double? = nil
        var learnedEnergyKm: Double = 0
        var recentEnergyKm: Double = 0

        // MARK: 未结算尾段持久化缓冲（停车/退后台/杀进程不丢里程）
        var pendingEnergyKm: Double = 0
        var pendingEnergyWh: Double = 0
        var pendingEnergyMovingSec: Double = 0
        var pendingSOCKm: Double = 0
        var pendingSOCMovingSec: Double = 0
        var pendingSOCStart: Double? = nil
        var pendingSOCAnchored: Bool = false

        /// 电池包可用总能量估计（Wh），兜底用
        var estimatedPackWh: Double? = nil
        /// 档案版本：
        /// - v2：清理旧版 0.1km/1% 反推污染的 estimatedPackWh
        /// - v3：禁止云端历史数据污染本地自学习，升级时若检测到旧云端样本自动净化并保留电池规格
        var packWhSchemaVersion: Int = 3
        /// 车主手动校准的电池规格（优先级最高，例如 72V × 60Ah = 4320 Wh）
        var manualPackVoltageV: Double? = nil
        var manualPackCapacityAh: Double? = nil
        /// 已连接蓝牙保护板 / 计量模块直接读出的电池物理满容量（Wh），断链后持久化保留
        var bmsPackWh: Double? = nil
        var bmsPackVoltageV: Double? = nil
        var bmsPackCapacityAh: Double? = nil
        /// 最近一次观测到的有效整包电压（V），用于「电量源设置」选为自动电压平台时辅助解析标称电压
        var lastObservedVoltageV: Double? = nil
        /// 当前档案对应的硬件配置指纹（电压平台 / 电池来源 / 容量档 / 控制器标识）
        var fingerprint: PowertrainFingerprint? = nil
        /// 最近一次因硬件配置变化而自动切换/重学档案的说明
        var lastSwitchSummary: String? = nil
        var lastSwitchAt: TimeInterval? = nil

        /// 保留旧字段用于 v2 → v3 迁移检测，v3 起不再写入云端行程
        var observedRideIDs: [String] = []
        /// 实时骑行已写入的有效样本段数（含 Wh/km 与 SOC 轨）
        var liveSampleCount: Int = 0
        var updatedAt: TimeInterval = 0

        var manualPackWh: Double? {
            guard let v = manualPackVoltageV, let ah = manualPackCapacityAh,
                  v >= 24, v <= 150, ah >= 5, ah <= 500 else { return nil }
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
            return globalWhPerKm != nil && learnedEnergyKm >= Self.requiredEnergyKm
        }

        var hasReadySOCModel: Bool {
            guard globalKmPerPercent != nil else { return false }
            return learnedKm >= Self.requiredSOCKm && learnedSOCDropPercent >= Self.requiredSOCDropPercent
        }

        init() {}

        enum CodingKeys: String, CodingKey {
            case bucketKm, bucketKmPerPercent, globalKmPerPercent, recentKmPerPercent
            case learnedKm, recentSOCKm, learnedSOCDropPercent
            case bucketEnergyKm, bucketWhPerKm, globalWhPerKm, recentWhPerKm
            case learnedEnergyKm, recentEnergyKm, estimatedPackWh
            case pendingEnergyKm, pendingEnergyWh, pendingEnergyMovingSec
            case pendingSOCKm, pendingSOCMovingSec, pendingSOCStart, pendingSOCAnchored
            case packWhSchemaVersion, manualPackVoltageV, manualPackCapacityAh
            case bmsPackWh, bmsPackVoltageV, bmsPackCapacityAh, lastObservedVoltageV
            case fingerprint, lastSwitchSummary, lastSwitchAt
            case observedRideIDs, liveSampleCount, updatedAt
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            bucketKm = Self.padded(try c.decodeIfPresent([Double].self, forKey: .bucketKm), fill: 0)
            bucketKmPerPercent = Self.padded(try c.decodeIfPresent([Double?].self, forKey: .bucketKmPerPercent), fill: nil)
            globalKmPerPercent = try c.decodeIfPresent(Double.self, forKey: .globalKmPerPercent)
            recentKmPerPercent = try c.decodeIfPresent(Double.self, forKey: .recentKmPerPercent)
            learnedKm = try c.decodeIfPresent(Double.self, forKey: .learnedKm) ?? 0
            recentSOCKm = try c.decodeIfPresent(Double.self, forKey: .recentSOCKm) ?? 0
            learnedSOCDropPercent = try c.decodeIfPresent(Double.self, forKey: .learnedSOCDropPercent) ?? 0

            bucketEnergyKm = Self.padded(try c.decodeIfPresent([Double].self, forKey: .bucketEnergyKm), fill: 0)
            bucketWhPerKm = Self.padded(try c.decodeIfPresent([Double?].self, forKey: .bucketWhPerKm), fill: nil)
            globalWhPerKm = try c.decodeIfPresent(Double.self, forKey: .globalWhPerKm)
            recentWhPerKm = try c.decodeIfPresent(Double.self, forKey: .recentWhPerKm)
            learnedEnergyKm = try c.decodeIfPresent(Double.self, forKey: .learnedEnergyKm) ?? 0
            recentEnergyKm = try c.decodeIfPresent(Double.self, forKey: .recentEnergyKm) ?? 0

            pendingEnergyKm = max(0, try c.decodeIfPresent(Double.self, forKey: .pendingEnergyKm) ?? 0)
            pendingEnergyWh = try c.decodeIfPresent(Double.self, forKey: .pendingEnergyWh) ?? 0
            pendingEnergyMovingSec = max(0, try c.decodeIfPresent(Double.self, forKey: .pendingEnergyMovingSec) ?? 0)
            pendingSOCKm = max(0, try c.decodeIfPresent(Double.self, forKey: .pendingSOCKm) ?? 0)
            pendingSOCMovingSec = max(0, try c.decodeIfPresent(Double.self, forKey: .pendingSOCMovingSec) ?? 0)
            pendingSOCStart = try c.decodeIfPresent(Double.self, forKey: .pendingSOCStart)
            pendingSOCAnchored = try c.decodeIfPresent(Bool.self, forKey: .pendingSOCAnchored) ?? false

            estimatedPackWh = try c.decodeIfPresent(Double.self, forKey: .estimatedPackWh)
            packWhSchemaVersion = try c.decodeIfPresent(Int.self, forKey: .packWhSchemaVersion) ?? 0
            manualPackVoltageV = try c.decodeIfPresent(Double.self, forKey: .manualPackVoltageV)
            manualPackCapacityAh = try c.decodeIfPresent(Double.self, forKey: .manualPackCapacityAh)
            bmsPackWh = try c.decodeIfPresent(Double.self, forKey: .bmsPackWh)
            bmsPackVoltageV = try c.decodeIfPresent(Double.self, forKey: .bmsPackVoltageV)
            bmsPackCapacityAh = try c.decodeIfPresent(Double.self, forKey: .bmsPackCapacityAh)
            lastObservedVoltageV = try c.decodeIfPresent(Double.self, forKey: .lastObservedVoltageV)
            fingerprint = try c.decodeIfPresent(PowertrainFingerprint.self, forKey: .fingerprint)
            lastSwitchSummary = try c.decodeIfPresent(String.self, forKey: .lastSwitchSummary)
            lastSwitchAt = try c.decodeIfPresent(TimeInterval.self, forKey: .lastSwitchAt)

            observedRideIDs = try c.decodeIfPresent([String].self, forKey: .observedRideIDs) ?? []
            liveSampleCount = try c.decodeIfPresent(Int.self, forKey: .liveSampleCount) ?? 0
            updatedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .updatedAt) ?? 0

            if packWhSchemaVersion < 2 {
                estimatedPackWh = nil
            }
            if packWhSchemaVersion < 3 {
                // v3 起彻底隔离极核云端旧数据：若旧档案混入过云端历史样本，自动清理被污染的电耗样本，
                // 完整保留手动规格与保护板直读容量；纯本地实测样本则平滑升级保留。
                if !observedRideIDs.isEmpty {
                    clearLearnedSamplesPreservingBatterySpec()
                } else {
                    if recentWhPerKm == nil, let g = globalWhPerKm {
                        recentWhPerKm = g
                        recentEnergyKm = min(learnedEnergyKm, Self.recentKmCap)
                    }
                    if recentKmPerPercent == nil, let g = globalKmPerPercent {
                        recentKmPerPercent = g
                        recentSOCKm = min(learnedKm, Self.recentKmCap)
                    }
                    if learnedSOCDropPercent <= 0, learnedKm > 0, let kpp = globalKmPerPercent, kpp > 0 {
                        learnedSOCDropPercent = learnedKm / kpp
                    }
                }
                packWhSchemaVersion = 3
            }
        }

        /// 清空所有学习样本与未结算缓冲，但完整保留手动电池规格、保护板直读容量与电压记录。
        mutating func clearLearnedSamplesPreservingBatterySpec() {
            bucketKm = Array(repeating: 0, count: Self.bucketCount)
            bucketKmPerPercent = Array(repeating: nil, count: Self.bucketCount)
            globalKmPerPercent = nil
            recentKmPerPercent = nil
            learnedKm = 0
            recentSOCKm = 0
            learnedSOCDropPercent = 0

            bucketEnergyKm = Array(repeating: 0, count: Self.bucketCount)
            bucketWhPerKm = Array(repeating: nil, count: Self.bucketCount)
            globalWhPerKm = nil
            recentWhPerKm = nil
            learnedEnergyKm = 0
            recentEnergyKm = 0

            pendingEnergyKm = 0
            pendingEnergyWh = 0
            pendingEnergyMovingSec = 0
            pendingSOCKm = 0
            pendingSOCMovingSec = 0
            pendingSOCStart = nil
            pendingSOCAnchored = false

            estimatedPackWh = nil
            observedRideIDs = []
            liveSampleCount = 0
            packWhSchemaVersion = 3
        }

        private static func padded<T>(_ array: [T]?, fill: T) -> [T] {
            var out = array ?? []
            if out.count > bucketCount { out = Array(out.prefix(bucketCount)) }
            while out.count < bucketCount { out.append(fill) }
            return out
        }
    }

    /// 速度桶边界（km/h）：保留用于兼容与底层统计
    static let bucketEdges: [Double] = [0, 15, 25, 35, 45, 200]
    static let bucketCenters: [Double] = [10, 20, 30, 40, 55]
    static let bucketLabels: [String] = ["0–15", "15–25", "25–35", "35–45", "45+"]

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

    /// 镜像读取仪表「电量源与 BMS / 计量模块」设置（`nd_battery_settings`），
    /// 自动同步用户已区分好的三元锂/磷酸铁锂类型、电压平台与电池容量（Ah），直接算出满电总能量（Wh）。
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
            switch voltagePlatform.lowercased() {
            case "48v": return 48
            case "60v": return 60
            case "72v": return 72
            case "84v": return 84
            case "96v": return 96
            default: return nil
            }
        }

        var chemistryDisplayName: String {
            let hint = batteryChemistry.lowercased()
            if hint.contains("lfp") || hint.contains("铁锂") || hint.contains("磷酸") {
                return "磷酸铁锂"
            }
            if hint.contains("lto") || hint.contains("钛酸") {
                return "钛酸锂"
            }
            return "三元锂"
        }

        static func load(from defaults: UserDefaults?) -> BatterySettingsSpec? {
            guard let data = defaults?.data(forKey: Self.defaultsKey),
                  let spec = try? JSONDecoder().decode(BatterySettingsSpec.self, from: data),
                  spec.batteryCapacityAh.isFinite,
                  spec.batteryCapacityAh >= 5,
                  spec.batteryCapacityAh <= 500 else { return nil }
            return spec
        }

        /// 将「电量源设置」解析为完整满电总能量（Wh = 标称电压 × 容量 Ah），不扣低电保护余量。
        func resolvedPack(measuredVoltageV: Double?) -> (voltageV: Double, capacityAh: Double, wh: Double, chemistry: String)? {
            let ah = batteryCapacityAh
            guard ah >= 5, ah <= 500 else { return nil }
            if let fixedV = fixedNominalVoltageV {
                let wh = fixedV * ah
                return RangeLearner.plausiblePackWh.contains(wh) ? (fixedV, ah, wh, chemistryDisplayName) : nil
            }
            // auto_48_72 模式下：有实时观测电压即可结合化学类型推导标称电压平台（兼容 32Ah 及任意自定义容量）
            guard let v = RangeLearner.nominalPackVoltage(
                cellCount: nil,
                chemistryHint: batteryChemistry,
                measuredV: measuredVoltageV
            ) else { return nil }
            let wh = v * ah
            return RangeLearner.plausiblePackWh.contains(wh) ? (v, ah, wh, chemistryDisplayName) : nil
        }
    }

    /// 硬件配置指纹：当电压平台、电池来源、容量（>10%）或控制器标识发生变化时，
    /// 自动归档旧档案并切换/创建新档案重新学习；切回原配置时无损恢复原学习成果。
    struct PowertrainFingerprint: Codable, Equatable, Sendable {
        var voltagePlatformV: Int?
        var batterySource: String
        var packWh: Double?
        var controllerSignature: String?

        init(
            voltagePlatformV: Int? = nil,
            batterySource: String = "unknown",
            packWh: Double? = nil,
            controllerSignature: String? = nil
        ) {
            self.voltagePlatformV = voltagePlatformV
            let trimmedSource = batterySource.trimmingCharacters(in: .whitespacesAndNewlines)
            self.batterySource = trimmedSource.isEmpty ? "unknown" : trimmedSource
            self.packWh = (packWh.map { $0.isFinite && RangeLearner.plausiblePackWh.contains($0) } == true) ? packWh : nil
            let trimmedCtrl = controllerSignature?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.controllerSignature = (trimmedCtrl?.isEmpty == false) ? trimmedCtrl : nil
        }

        var hasSpecificBatterySource: Bool {
            !batterySource.isEmpty && batterySource != "unknown"
        }

        var hasAnyIdentity: Bool {
            voltagePlatformV != nil || hasSpecificBatterySource || packWh != nil || controllerSignature != nil
        }

        var displayLabel: String {
            var parts: [String] = []
            if let v = voltagePlatformV { parts.append("\(v)V") }
            if let wh = packWh { parts.append("\(Int(wh.rounded()))Wh") }
            if hasSpecificBatterySource { parts.append(batterySource) }
            if let ctrl = controllerSignature { parts.append(ctrl) }
            return parts.isEmpty ? "未识别配置" : parts.joined(separator: " · ")
        }

        func archiveSlotID() -> String {
            let vPart = voltagePlatformV.map { "\($0)v" } ?? "vx"
            let sPart = Self.sanitize(hasSpecificBatterySource ? batterySource : "unknown")
            let whPart = packWh.map { "\((Int(($0 / 50.0).rounded()) * 50))wh" } ?? "whx"
            let cPart = controllerSignature.map(Self.sanitize) ?? "ctrlx"
            return "\(vPart)_\(sPart)_\(whPart)_\(cPart)"
        }

        private static func sanitize(_ raw: String) -> String {
            let scalars = raw.lowercased().unicodeScalars.map { s -> Character in
                if (s.value >= 97 && s.value <= 122) || (s.value >= 48 && s.value <= 57) {
                    return Character(s)
                }
                return "-"
            }
            let collapsed = String(scalars).split(separator: "-").joined(separator: "-")
            return collapsed.isEmpty ? "na" : String(collapsed.prefix(32))
        }
    }

    /// 指纹切换原因（供 UI 提示与测试断言）
    enum FingerprintChangeReason: Equatable, Sendable {
        case voltagePlatform(from: Int, to: Int)
        case batterySource(from: String, to: String)
        case packCapacity(fromWh: Int, toWh: Int)
        case controllerSignature(from: String, to: String)

        var displayText: String {
            switch self {
            case .voltagePlatform(let from, let to):
                return "电压平台变更（\(from)V → \(to)V）"
            case .batterySource(let from, let to):
                return "电池来源变更（\(from) → \(to)）"
            case .packCapacity(let fromWh, let toWh):
                return "电池容量变更（\(fromWh)Wh → \(toWh)Wh）"
            case .controllerSignature(let from, let to):
                return "控制器变更（\(from) → \(to)）"
            }
        }
    }

    /// 硬件配置切换结果
    struct FingerprintSwitchResult: Equatable, Sendable {
        let reasons: [FingerprintChangeReason]
        let restoredFromArchive: Bool
        let summary: String
    }

    /// 将标称电压或压差估算值规整到标准电压平台档位（避免 24S 铁锂 76.8V 与 20S 三元 72V 误判）
    static func voltagePlatformBucket(for voltageV: Double?) -> Int? {
        guard let v = voltageV, v.isFinite, v >= 24, v <= 150 else { return nil }
        if v < 54 { return 48 }
        if v < 66 { return 60 }
        if v < 79 { return 72 }
        if v < 91 { return 84 }
        if v < 108 { return 96 }
        return Int(v.rounded())
    }

    /// 电池包总能量来源（供 UI 直观展示）
    enum PackEnergySource: Equatable {
        case manual(voltageV: Double, capacityAh: Double)
        case bms(voltageV: Double?, capacityAh: Double?)
        case batterySettings(voltageV: Double, capacityAh: Double, chemistry: String?)
        case cloudOrInferred
        case unknown
    }

    /// 面向 UI 展示的自学习进度快照（真实 0% → 100% 进度、已学里程、长期/近期电耗、满电预估）
    struct LearningProgress: Equatable {
        let isReady: Bool
        let activeTrackTitle: String
        let progressRatio: Double
        let progressPercent: Int
        let learnedEnergyKm: Double
        let learnedSOCKm: Double
        let pendingKm: Double
        let learnedSOCDropPercent: Double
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
        let batteryChemistryLabel: String?
        let effectiveWhPerKm: Double?
        let longTermWhPerKm: Double?
        let recentWhPerKm: Double?
        let effectiveKmPerPercent: Double?
        let totalRangeKm: Double?
        let buckets: [BucketStatus]
        let updatedAt: TimeInterval
        let fingerprint: PowertrainFingerprint?
        let lastSwitchSummary: String?
        let archivedProfileCount: Int
    }

    /// 物理电耗合理区间（Wh/km）：覆盖轻载慢骑到激烈满把大功率电摩
    private static let plausibleWhPerKm = 10.0...120.0
    /// 每 1% 电量可行驶公里数合理区间（对应满电 15–800 km）
    private static let plausibleKmPerPercent = 0.15...8.0
    /// 电池包可用能量合理区间（Wh）：覆盖 48V12Ah (~576Wh) 到 96V500Ah 改装大锂电
    static let plausiblePackWh = 300.0...50000.0
    /// 电池容量变更触发重新自学习的阈值（>10%）
    static let packCapacityChangeThreshold = 0.10
    private static let keyPrefix = "polaris.range.profile."
    private static let archivePrefix = "polaris.range.archive."
    private static let archiveIndexKeyPrefix = "polaris.range.archiveIndex."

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

    /// 更新兜底电池包标称/可用能量（Wh，仅当无手动规格、保护板直读和电量源设置时生效）。
    mutating func updatePackEnergyWh(_ wh: Double, at now: TimeInterval = Date().timeIntervalSince1970) {
        guard wh.isFinite, Self.plausiblePackWh.contains(wh) else { return }
        if let existing = profile.estimatedPackWh {
            profile.estimatedPackWh = existing + (wh - existing) * 0.25
        } else {
            profile.estimatedPackWh = wh
        }
        profile.packWhSchemaVersion = 3
        profile.updatedAt = now
        save()
    }

    /// 写入已连接蓝牙保护板 / 计量模块的权威物理容量（Wh）：立即生效并持久化。
    /// 若与已建档的硬件配置冲突（电压平台变化或容量变更 >10%），自动归档旧档案并切换新档案。
    @discardableResult
    mutating func updateBMSPackEnergyWh(
        voltageV: Double?,
        capacityAh: Double?,
        wh: Double,
        batterySource: String? = nil,
        at now: TimeInterval = Date().timeIntervalSince1970
    ) -> FingerprintSwitchResult? {
        guard wh.isFinite, Self.plausiblePackWh.contains(wh) else { return nil }
        let switchResult = applyPowertrainFingerprint(
            PowertrainFingerprint(
                voltagePlatformV: Self.voltagePlatformBucket(for: voltageV),
                batterySource: batterySource ?? "unknown",
                packWh: wh,
                controllerSignature: nil
            ),
            at: now
        )
        profile.bmsPackWh = wh
        if let voltageV, voltageV >= 24, voltageV <= 150 { profile.bmsPackVoltageV = voltageV }
        if let capacityAh, capacityAh >= 5, capacityAh <= 500 { profile.bmsPackCapacityAh = capacityAh }
        profile.packWhSchemaVersion = 3
        profile.updatedAt = now
        save()
        return switchResult
    }

    /// 车主手动设置（或清空）电池规格（例如 72V · 60Ah），优先级最高，即时生效。
    /// 若更换到不同电压平台或容量变更 >10%，自动归档旧档案并切换/创建新档案。
    @discardableResult
    mutating func setManualBatterySpec(
        voltageV: Double?,
        capacityAh: Double?,
        at now: TimeInterval = Date().timeIntervalSince1970
    ) -> FingerprintSwitchResult? {
        var switchResult: FingerprintSwitchResult? = nil
        if let v = voltageV, let ah = capacityAh,
           v >= 24, v <= 150, ah >= 5, ah <= 500,
           Self.plausiblePackWh.contains(v * ah) {
            let wh = v * ah
            switchResult = applyPowertrainFingerprint(
                PowertrainFingerprint(
                    voltagePlatformV: Self.voltagePlatformBucket(for: v),
                    batterySource: "unknown",
                    packWh: wh,
                    controllerSignature: nil
                ),
                at: now
            )
            profile.manualPackVoltageV = v
            profile.manualPackCapacityAh = ah
        } else {
            profile.manualPackVoltageV = nil
            profile.manualPackCapacityAh = nil
        }
        profile.packWhSchemaVersion = 3
        profile.updatedAt = now
        save()
        return switchResult
    }

    // MARK: - 硬件配置指纹比对与自动归档切换

    /// 将当前观测到的硬件配置指纹与激活档案比对：
    /// - 未知/暂缺字段绝不触发误重置；
    /// - 旧档案无指纹时静默采纳，保留已有学习数据；
    /// - 发生不兼容变更时归档旧档案；若历史归档中存在匹配配置则无损恢复，否则新建干净档案从 0% 学习。
    @discardableResult
    mutating func applyPowertrainFingerprint(
        _ incoming: PowertrainFingerprint,
        at now: TimeInterval = Date().timeIntervalSince1970
    ) -> FingerprintSwitchResult? {
        guard incoming.hasAnyIdentity else { return nil }
        guard let current = profile.fingerprint else {
            profile.fingerprint = incoming
            save()
            return nil
        }

        let reasons = Self.detectIncompatibleChanges(from: current, to: incoming)
        if reasons.isEmpty {
            let merged = Self.mergeFingerprint(current, with: incoming)
            if merged != current {
                profile.fingerprint = merged
                save()
            }
            return nil
        }

        // 构建切换后的目标指纹（保留未变化且本次未上报的已知维度）
        var target = incoming
        if target.voltagePlatformV == nil { target.voltagePlatformV = current.voltagePlatformV }
        if !target.hasSpecificBatterySource && current.hasSpecificBatterySource {
            target.batterySource = current.batterySource
        }
        if target.packWh == nil { target.packWh = current.packWh }
        if target.controllerSignature == nil { target.controllerSignature = current.controllerSignature }

        // 先将旧档案完整归档（仅在它确实有学习数据或规格时保留，避免空档案污染索引）
        let reasonText = reasons.map(\.displayText).joined(separator: "、")
        if hasArchivableState(profile) {
            archiveCurrentProfile(current)
        }

        // 查找历史归档里是否存在兼容的目标配置
        if let restored = restoreCompatibleArchivedProfile(for: target) {
            profile = restored
            profile.fingerprint = Self.mergeFingerprint(restored.fingerprint ?? target, with: target)
            let summary = "检测到\(reasonText)，已恢复该配置历史学习档案"
            profile.lastSwitchSummary = summary
            profile.lastSwitchAt = now
            profile.updatedAt = now
            save()
            return FingerprintSwitchResult(reasons: reasons, restoredFromArchive: true, summary: summary)
        }

        // 未找到匹配历史配置：新建干净档案并从 0% 重新学习（旧档案已安全归档）
        var fresh = Profile()
        fresh.fingerprint = target
        let summary = "检测到\(reasonText)，已归档旧配置并开始重新学习"
        fresh.lastSwitchSummary = summary
        fresh.lastSwitchAt = now
        fresh.updatedAt = now
        profile = fresh
        save()
        return FingerprintSwitchResult(reasons: reasons, restoredFromArchive: false, summary: summary)
    }

    private static func detectIncompatibleChanges(
        from old: PowertrainFingerprint,
        to new: PowertrainFingerprint
    ) -> [FingerprintChangeReason] {
        var reasons: [FingerprintChangeReason] = []
        if let ov = old.voltagePlatformV, let nv = new.voltagePlatformV, ov != nv {
            reasons.append(.voltagePlatform(from: ov, to: nv))
        }
        if old.hasSpecificBatterySource, new.hasSpecificBatterySource, old.batterySource != new.batterySource {
            reasons.append(.batterySource(from: old.batterySource, to: new.batterySource))
        }
        if let oWh = old.packWh, let nWh = new.packWh {
            let ratio = abs(nWh - oWh) / max(oWh, 1.0)
            if ratio > packCapacityChangeThreshold {
                reasons.append(.packCapacity(fromWh: Int(oWh.rounded()), toWh: Int(nWh.rounded())))
            }
        }
        if let oc = old.controllerSignature, let nc = new.controllerSignature, oc != nc {
            reasons.append(.controllerSignature(from: oc, to: nc))
        }
        return reasons
    }

    private static func mergeFingerprint(
        _ base: PowertrainFingerprint,
        with incoming: PowertrainFingerprint
    ) -> PowertrainFingerprint {
        PowertrainFingerprint(
            voltagePlatformV: incoming.voltagePlatformV ?? base.voltagePlatformV,
            batterySource: incoming.hasSpecificBatterySource ? incoming.batterySource : base.batterySource,
            packWh: incoming.packWh ?? base.packWh,
            controllerSignature: incoming.controllerSignature ?? base.controllerSignature
        )
    }

    private func hasArchivableState(_ p: Profile) -> Bool {
        p.learnedEnergyKm > 0 || p.learnedKm > 0 || p.liveSampleCount > 0
            || p.pendingEnergyKm > 0 || p.pendingSOCKm > 0
            || p.manualPackWh != nil || p.bmsPackWh != nil
    }

    private func archiveSlotKey(slotID: String) -> String {
        Self.archivePrefix + vin + "." + slotID
    }

    private func archiveIndexKey() -> String {
        Self.archiveIndexKeyPrefix + vin
    }

    private func loadArchiveIndex() -> [String] {
        guard !vin.isEmpty else { return [] }
        return defaults?.stringArray(forKey: archiveIndexKey()) ?? []
    }

    private func archiveCurrentProfile(_ fp: PowertrainFingerprint) {
        guard !vin.isEmpty, let defaults,
              let data = try? JSONEncoder().encode(profile) else { return }
        let slotID = fp.archiveSlotID()
        defaults.set(data, forKey: archiveSlotKey(slotID: slotID))
        var index = loadArchiveIndex()
        if !index.contains(slotID) {
            index.append(slotID)
            defaults.set(index, forKey: archiveIndexKey())
        }
    }

    private func restoreCompatibleArchivedProfile(for target: PowertrainFingerprint) -> Profile? {
        guard !vin.isEmpty, let defaults else { return nil }
        let index = loadArchiveIndex()
        var bestMatch: (slotID: String, profile: Profile)? = nil
        for slotID in index {
            guard let data = defaults.data(forKey: archiveSlotKey(slotID: slotID)),
                  let candidate = try? JSONDecoder().decode(Profile.self, from: data),
                  let candidateFP = candidate.fingerprint else { continue }
            guard Self.detectIncompatibleChanges(from: candidateFP, to: target).isEmpty else { continue }
            if let existing = bestMatch {
                if candidate.updatedAt > existing.profile.updatedAt {
                    bestMatch = (slotID, candidate)
                }
            } else {
                bestMatch = (slotID, candidate)
            }
        }
        guard let found = bestMatch else { return nil }
        // 从归档移至当前激活槽，避免同一槽重复堆积
        defaults.removeObject(forKey: archiveSlotKey(slotID: found.slotID))
        let remaining = index.filter { $0 != found.slotID }
        defaults.set(remaining, forKey: archiveIndexKey())
        return found.profile
    }

    /// 统一推导电池包标称电压（V）：
    /// 1) 优先按「电芯串数 × 电芯标称压」计算（三元 3.6V / 铁锂 3.2V / 钛酸锂 2.3V）；
    /// 2) 有串数但无电芯类型时按常见电动车串数段映射（如 24 串铁锂 72V 档、24 串三元 84V 档）；
    /// 3) 无串数仅剩实时电压时采用非对称满电区间（71.5~88.0V 全部归为 72V，避免 72V 满电 84V/87.6V 误判成 84V）。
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

    /// 持久化未结算的进行中骑行缓冲（停车/切后台/定时落盘，杜绝关 App 丢里程）。
    mutating func savePendingBuffers(
        energyKm: Double,
        energyWh: Double,
        energyMovingSec: Double,
        socKm: Double,
        socMovingSec: Double,
        socStart: Double?,
        socAnchored: Bool
    ) {
        profile.pendingEnergyKm = max(0, energyKm)
        profile.pendingEnergyWh = energyWh.isFinite ? energyWh : 0
        profile.pendingEnergyMovingSec = max(0, energyMovingSec)
        profile.pendingSOCKm = max(0, socKm)
        profile.pendingSOCMovingSec = max(0, socMovingSec)
        profile.pendingSOCStart = socStart
        profile.pendingSOCAnchored = socAnchored
        save()
    }

    /// 解析当前生效的完整满电总能量（Wh，不扣低电保护余量）。
    /// 优先级：手动规格 > 蓝牙 BMS/计量模块 > 电量源设置（含三元/铁锂 + 电压 + 容量）> 外部兜底 > 大窗口反推。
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
            return (
                resolved.wh,
                .batterySettings(voltageV: resolved.voltageV, capacityAh: resolved.capacityAh, chemistry: resolved.chemistry)
            )
        }
        if let ext = externalPackWh, Self.plausiblePackWh.contains(ext) {
            return (ext, .cloudOrInferred)
        }
        if let est = profile.estimatedPackWh, Self.plausiblePackWh.contains(est) {
            return (est, .cloudOrInferred)
        }
        return nil
    }

    // MARK: - 轨 A：物理能耗学习（Wh/km，长期习惯 + 近期滑窗双轨融合）

    /// 记录一段真实耗电行驶样本（优先轨道，不受 SOC 整数跳变与压降虚电干扰）。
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
                  BatterySettingsSpec.load(from: defaults)?.resolvedPack(measuredVoltageV: profile.lastObservedVoltageV) == nil,
                  let socUsedPercent, socUsedPercent >= 8.0, socUsedPercent <= 80,
                  distanceKm >= 3.0 {
            let inferredPack = energyWh / (socUsedPercent / 100.0)
            if Self.plausiblePackWh.contains(inferredPack) {
                updatePackEnergyWh(inferredPack, at: now)
            }
        }

        // 1) 更新长期习惯电耗（衰减上限 80 km）
        profile.globalWhPerKm = Self.blend(
            current: profile.globalWhPerKm,
            currentKm: profile.learnedEnergyKm,
            sample: whPerKm,
            sampleKm: distanceKm,
            capKm: Profile.longTermKmCap
        )
        profile.learnedEnergyKm += distanceKm

        // 2) 更新近期滑动窗口电耗（衰减上限 12 km，自动响应临时带人、逆风或骑行节奏变化）
        profile.recentWhPerKm = Self.blend(
            current: profile.recentWhPerKm,
            currentKm: profile.recentEnergyKm,
            sample: whPerKm,
            sampleKm: distanceKm,
            capKm: Profile.recentKmCap
        )
        profile.recentEnergyKm += distanceKm

        // 3) 兼容保留速度分桶统计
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

        // 4) 仅当段长 ≥ 1.0 km 且电量降幅 ≥ 2% 时才同步写入 SOC 轨，防止微段 1% 跳变污染 km/%
        if let socUsedPercent, socUsedPercent >= 2.0, distanceKm >= 1.0 {
            observeSOCSegmentInternal(distanceKm: distanceKm, socUsedPercent: socUsedPercent, avgSpeedKmh: avgSpeedKmh)
        }

        profile.liveSampleCount += 1
        profile.updatedAt = now
        save()
    }

    // MARK: - 轨 B：通用 SOC 学习（km/%，无实时功率时的兜底轨道）

    /// 记录一段真实 SOC 掉电行驶样本（无 BMS/控制器功率数据时的兜底轨道）。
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
        guard distanceKm >= 0.25, distanceKm <= 200,
              socUsedPercent >= 1.0, socUsedPercent <= 80 else { return false }
        let perPercent = distanceKm / socUsedPercent
        guard perPercent.isFinite, Self.plausibleKmPerPercent.contains(perPercent) else { return false }

        profile.globalKmPerPercent = Self.blend(
            current: profile.globalKmPerPercent,
            currentKm: profile.learnedKm,
            sample: perPercent,
            sampleKm: distanceKm,
            capKm: Profile.longTermKmCap
        )
        profile.learnedKm += distanceKm
        profile.learnedSOCDropPercent += socUsedPercent

        profile.recentKmPerPercent = Self.blend(
            current: profile.recentKmPerPercent,
            currentKm: profile.recentSOCKm,
            sample: perPercent,
            sampleKm: distanceKm,
            capKm: Profile.recentKmCap
        )
        profile.recentSOCKm += distanceKm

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

    // MARK: - 重置（保留电池容量/电压规格，只清学习样本）

    /// 清空当前车辆的骑行能耗学习样本，完整保留已配置的电池规格与保护板容量。
    mutating func reset() {
        profile.clearLearnedSamplesPreservingBatterySpec()
        profile.lastSwitchSummary = nil
        profile.lastSwitchAt = nil
        profile.updatedAt = Date().timeIntervalSince1970
        save()
    }

    // MARK: - 进度与就绪态（真正 0% → 100% 才启用实测）

    /// 检查在当前电池总能量条件下，自学习是否已真正学满 100%。
    func isReady(packNominalWh: Double? = nil) -> Bool {
        let usablePackWh = resolvedPackEnergy(externalPackWh: packNominalWh)?.wh
        let energyReady = (usablePackWh != nil)
            && profile.globalWhPerKm != nil
            && profile.learnedEnergyKm >= Profile.requiredEnergyKm
        return energyReady || profile.hasReadySOCModel
    }

    /// 面向 UI 与测试的自学习进度快照：真实 0% → 100%，未学满绝不误报 100%。
    func learningProgress(packNominalWh: Double? = nil) -> LearningProgress {
        let resolvedPack = resolvedPackEnergy(externalPackWh: packNominalWh)
        let usablePackWh = resolvedPack?.wh
        let packSource = resolvedPack?.source ?? .unknown
        let chemistryLabel = BatterySettingsSpec.load(from: defaults)?.chemistryDisplayName

        let energyReady = (usablePackWh != nil)
            && profile.globalWhPerKm != nil
            && profile.learnedEnergyKm >= Profile.requiredEnergyKm
        let socReady = profile.hasReadySOCModel
        let ready = energyReady || socReady

        // 展示用已学里程包含已落盘 + 进行中未满段缓冲，骑了多少就如实显示多少；
        // 但 100% 达标判定严格要求已结算有效里程 ≥ 20 km，确保数字扎实无水分。
        let displayedEnergyKm = profile.learnedEnergyKm + profile.pendingEnergyKm
        let displayedSOCKm = profile.learnedKm + profile.pendingSOCKm
        let effectiveLearnedKm = max(displayedEnergyKm, displayedSOCKm)
        let settledLearnedKm = max(profile.learnedEnergyKm, profile.learnedKm)
        let pendingKm = max(profile.pendingEnergyKm, profile.pendingSOCKm)

        let energyProgress = min(1.0, displayedEnergyKm / Profile.requiredEnergyKm)
        let socKmProgress = min(1.0, displayedSOCKm / Profile.requiredSOCKm)
        let socDropProgress = min(1.0, profile.learnedSOCDropPercent / Profile.requiredSOCDropPercent)
        let socProgress = min(socKmProgress, socDropProgress)

        let rawRatio: Double = {
            if ready { return 1.0 }
            if usablePackWh != nil {
                return max(energyProgress, socProgress)
            }
            // 无电池总容量时，仅 SOC 轨可独立达标；若正在采集物理能耗也展示采集进度但不达 100%
            return min(0.99, max(energyProgress, socProgress))
        }()

        let percent: Int = ready ? 100 : min(99, max(0, Int((rawRatio * 100.0).rounded(.down))))
        let requiredKm = Profile.requiredEnergyKm
        let remainingKm = ready ? 0.0 : max(0.0, requiredKm - settledLearnedKm)

        let activeTrackTitle: String
        if energyReady {
            activeTrackTitle = "物理能耗自学习（长期+近期动态）"
        } else if socReady {
            activeTrackTitle = "电量效率自学习（长期+近期动态）"
        } else if displayedEnergyKm > 0, usablePackWh == nil {
            activeTrackTitle = "已采能耗 · 请确认电池电压与容量"
        } else if effectiveLearnedKm > 0.05 {
            activeTrackTitle = "正在学习骑行习惯 · 满 \(Int(requiredKm)) km 后启用"
        } else {
            activeTrackTitle = "骑行满 \(Int(requiredKm)) km 达 100% 后启用实测"
        }

        let buckets: [BucketStatus] = (0..<Profile.bucketCount).map { i in
            let bEnergyReady = usablePackWh != nil && profile.bucketWhPerKm[i] != nil && profile.bucketEnergyKm[i] >= 1.0
            let bSOCReady = profile.bucketKmPerPercent[i] != nil && profile.bucketKm[i] >= 1.0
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

        let blendedWh = Self.blendedWhPerKm(riding: false, profile: profile)
        let blendedKmPerPct: Double? = {
            if let packWh = usablePackWh, let wh = blendedWh, wh > 0 {
                return (packWh / 100.0) / wh
            }
            return Self.blendedKmPerPercent(riding: false, profile: profile)
        }()

        return LearningProgress(
            isReady: ready,
            activeTrackTitle: activeTrackTitle,
            progressRatio: rawRatio,
            progressPercent: percent,
            learnedEnergyKm: profile.learnedEnergyKm,
            learnedSOCKm: profile.learnedKm,
            pendingKm: pendingKm,
            learnedSOCDropPercent: profile.learnedSOCDropPercent,
            effectiveLearnedKm: effectiveLearnedKm,
            requiredKm: requiredKm,
            remainingKmToReady: remainingKm,
            liveSampleCount: profile.liveSampleCount,
            cloudRideCount: 0,
            totalSampleCount: profile.liveSampleCount,
            readyBucketCount: buckets.filter(\.isReady).count,
            totalBucketCount: Profile.bucketCount,
            estimatedPackWh: usablePackWh,
            packEnergySource: packSource,
            batteryChemistryLabel: chemistryLabel,
            effectiveWhPerKm: blendedWh,
            longTermWhPerKm: profile.globalWhPerKm,
            recentWhPerKm: profile.recentWhPerKm,
            effectiveKmPerPercent: blendedKmPerPct,
            totalRangeKm: ready ? remainingRangeKm(socPercent: 100, speedKmh: nil, packNominalWh: usablePackWh) : nil,
            buckets: buckets,
            updatedAt: profile.updatedAt,
            fingerprint: profile.fingerprint,
            lastSwitchSummary: profile.lastSwitchSummary,
            archivedProfileCount: loadArchiveIndex().count
        )
    }

    // MARK: - 预测（严格在学满 100% 后启用，使用完整 0%～100% 电量，不扣低电余量）

    /// 是否已真正学满 100% 并具备可用于上屏的自学习模型
    var hasLearnedModel: Bool {
        isReady(packNominalWh: nil)
    }

    /// 累计学习有效里程（含未结算缓冲）
    var totalLearnedKm: Double {
        max(profile.learnedEnergyKm + profile.pendingEnergyKm, profile.learnedKm + profile.pendingSOCKm)
    }

    /// 当前综合电耗（Wh/km，长期习惯 70% + 近期窗口 30%）
    var effectiveWhPerKm: Double? {
        Self.blendedWhPerKm(riding: false, profile: profile)
    }

    /// 由当前电量推算剩余续航（km）。
    /// - 未学满 100% 前恒返回 nil（由调用方回落极核云端官方续航）；
    /// - 完整使用 0%～100% 满电总容量，不扣低电保护余量；
    /// - 静止时（speedKmh == nil）用 70% 长期 + 30% 近期；骑行中用 55% 长期 + 45% 近期自动适配当下载重与工况。
    func remainingRangeKm(
        socPercent: Double,
        speedKmh: Double?,
        packNominalWh: Double? = nil
    ) -> Double? {
        let clampedSOC = min(max(socPercent, 0), 100)
        guard clampedSOC > 0 else { return nil }

        let riding = (speedKmh ?? 0) >= 1.5
        let usablePackWh = resolvedPackEnergy(externalPackWh: packNominalWh)?.wh

        // 优先轨道 A：物理能耗（Wh/km）+ 满电总能量（Wh），须已学满 100%（≥20 km）
        if let packWh = usablePackWh,
           profile.learnedEnergyKm >= Profile.requiredEnergyKm,
           let whPerKm = Self.blendedWhPerKm(riding: riding, profile: profile),
           whPerKm > 0 {
            let remainWh = packWh * (clampedSOC / 100.0)
            let km = remainWh / whPerKm
            if km.isFinite, km > 0.5, km <= 800 {
                return km
            }
        }

        // 兜底轨道 B：通用 SOC 轨（km/%），须同时满足 ≥20 km 且累计耗电 ≥15%
        if profile.hasReadySOCModel,
           let kmPerPct = Self.blendedKmPerPercent(riding: riding, profile: profile) {
            let km = kmPerPct * clampedSOC
            if km.isFinite, km > 0.5, km <= 800 {
                return km
            }
        }

        return nil
    }

    /// 满电总续航（km）；未学满 100% 前返回 nil
    var totalRangeKm: Double? {
        remainingRangeKm(socPercent: 100, speedKmh: nil)
    }

    // MARK: - 数学工具（长期+近期双窗 EWMA、软边界分摊）

    static func bucketIndex(for speedKmh: Double) -> Int {
        for i in 0..<Profile.bucketCount {
            if speedKmh < bucketEdges[i + 1] { return i }
        }
        return Profile.bucketCount - 1
    }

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

    /// 里程加权 + 指数衰减平滑：早期快速收敛，长期按上限 `capKm` 衰减以适应骑行习惯、载重与冬夏变化。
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

    /// 长期习惯 + 近期滑动窗口融合（Wh/km）
    private static func blendedWhPerKm(riding: Bool, profile: Profile) -> Double? {
        guard let longTerm = profile.globalWhPerKm else { return nil }
        let minRecentKm = riding ? 2.0 : 3.0
        guard let recent = profile.recentWhPerKm, profile.recentEnergyKm >= minRecentKm else {
            return longTerm
        }
        let recentWeight = riding ? 0.45 : 0.30
        return longTerm * (1.0 - recentWeight) + recent * recentWeight
    }

    /// 长期习惯 + 近期滑动窗口融合（km/%）
    private static func blendedKmPerPercent(riding: Bool, profile: Profile) -> Double? {
        guard let longTerm = profile.globalKmPerPercent else { return nil }
        let minRecentKm = riding ? 2.0 : 3.0
        guard let recent = profile.recentKmPerPercent, profile.recentSOCKm >= minRecentKm else {
            return longTerm
        }
        let recentWeight = riding ? 0.45 : 0.30
        return longTerm * (1.0 - recentWeight) + recent * recentWeight
    }

    private func save() {
        guard !vin.isEmpty,
              let data = try? JSONEncoder().encode(profile) else { return }
        defaults?.set(data, forKey: Self.keyPrefix + vin)
    }
}

/// 骑行途中的能耗与里程累积，产出「本次实测单位能耗」。
struct RideEnergyAccumulator {
    private(set) var distanceKm: Double = 0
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
