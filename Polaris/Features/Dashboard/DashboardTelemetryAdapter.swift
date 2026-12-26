import Foundation

/// Read existing stores only. Never registers BLE handlers or starts an extra poll loop.
@MainActor
enum DashboardTelemetryAdapter {
    // Match DashboardBatterySample / DashboardBatterySelection eight-second freshness window
    // so multi-step protocols (e.g. Huangjin DD03/DD04) and 2s-5s poll intervals do not drop out in CarPlay.
    private static let projectionMaxAge: TimeInterval = 8

    static func battery(now: Date = Date()) -> DashboardBatterySample? {
        let ble = DeviceBLEManager.shared
        let store = BMSStore.shared
        var bms: DashboardBatterySample?
        if ble.isConnected(.bms), let value = currentBMSRealtime(now: now), let time = store.dashboardRealtimeObservedAt,
           value.totalVoltage.isFinite, value.totalVoltage > 0 {
            bms = .validated(source: .bms, observedAt: time, soc: Double(value.soc),
                             voltage: value.totalVoltage, current: value.current, power: Double(value.power), flow: bmsFlow(value))
        }
        // A fresh valid BMS is authoritative. Do not read unrelated meter stores.
        if let bms, bms.isFresh(at: now, maxAge: projectionMaxAge), bms.hasAnyValue {
            return bms
        }
        var meters: [DashboardBatterySample] = []
        func append(_ connected: Bool, _ value: MeterSnapshot?, _ source: DashboardBatterySample.Source,
                    flow: DashboardBatterySample.Flow = .unknown) {
            guard connected, let value else { return }
            meters.append(.validated(source: source, observedAt: value.updatedAt, soc: value.soc,
                                     voltage: value.totalVoltage, current: value.current, power: value.power, flow: flow))
        }
        if ble.isConnected(.meterBlueBabe) {
            let blue = BlueBabeMeterStore.shared.snapshot
            let blueFlow: DashboardBatterySample.Flow
            switch blue?.statusText {
            case "充电": blueFlow = .charging
            case "放电": blueFlow = .discharging
            case "空载": blueFlow = .idle
            default: blueFlow = .unknown
            }
            append(true, blue, .blueBabe, flow: blueFlow)
        }
        if ble.isConnected(.meterZX) {
            let zx = ZxMeterStore.shared.meterSnapshot
            let zxFlow: DashboardBatterySample.Flow
            if let raw = ZxMeterStore.shared.snapshot, raw.commOnline,
               raw.chargeCurrent.isFinite, raw.dischargeCurrent.isFinite {
                if raw.isCharging && raw.chargeCurrent > 0.1 && raw.dischargeCurrent <= 0.1 { zxFlow = .charging }
                else if !raw.isCharging && raw.dischargeCurrent > 0.1 && raw.chargeCurrent <= 0.1 { zxFlow = .discharging }
                else if !raw.isCharging && raw.chargeCurrent <= 0.1 && raw.dischargeCurrent <= 0.1 { zxFlow = .idle }
                else { zxFlow = .unknown }
            } else { zxFlow = .unknown }
            append(true, zx, .zx, flow: zxFlow)
        }
        if ble.isConnected(.meterDL) {
            append(true, DLMeterStore.shared.snapshot, .dl)
        }
        if ble.isConnected(.meterLuXing) {
            append(true, LuXingMeterStore.shared.snapshot, .luXing)
        }
        if ble.isConnected(.meterSuniu) {
            append(true, SuniuMeterStore.shared.meterSnapshot, .suniu)
        }
        return DashboardBatterySelection.select(bms: bms, meters: meters, now: now, maxAge: projectionMaxAge)
    }

    /// Only CarPlay falls back to the native BMS client or Xiaoha swap-battery broadcast.
    /// The dashboard's host battery feed stays acyclic and never reads back its own native client.
    static func projectionBattery(now: Date = Date()) -> DashboardBatterySample? {
        if let sample = battery(now: now) { return sample }
        #if POLARIS_FULL_RUNTIME
        if let session = SharedInstrumentDeviceRuntime.active?.session {
            if let value = session.nativeBatteryReadings(now: now) {
                let sample = DashboardBatterySample.validated(source: .nativeBMS, observedAt: value.observedAt,
                    soc: value.soc.map(Double.init), voltage: value.voltage, current: value.current,
                    power: value.power)
                if sample.hasAnyValue { return sample }
            }
            if let xh = session.xiaohaReading(now: now) {
                let sample = DashboardBatterySample.validated(source: .xiaoha, observedAt: xh.observedAt,
                    soc: Double(xh.soc), voltage: nil, current: nil, power: nil)
                if sample.hasAnyValue { return sample }
            }
        }
        #endif
        return nil
    }

    static func projectionController(now: Date = Date()) -> DashboardControllerProjectionSample? {
        #if POLARIS_FULL_RUNTIME
        if let value = SharedInstrumentDeviceRuntime.active?.session?.controllerReadings(now: now) {
            let sample = DashboardControllerProjectionSample(speedKmh: value.speed, powerW: value.power)
            if sample.hasAnyValue { return sample }
        }
        #endif
        return nil
    }

    /// Read both independent sources in the same MainActor turn with one clock.
    static func projectionSnapshot(now: Date = Date()) -> (battery: DashboardBatterySample?, controller: DashboardControllerProjectionSample?, details: BMSRealtime?) {
        let battery = projectionBattery(now: now)
        return (battery: battery, controller: projectionController(now: now),
                details: projectionBatteryDetails(for: battery, now: now))
    }

    /// 从当前已连接的蓝牙保护板 / 计量模块（含仪表内置 BMS）直接读取电池物理满容量（Ah × 串数/类型标称电压 = Wh）。
    /// 改装大锂电（如 72V 60Ah）可据此自动校准续航自学习总能量，避免被满电 84V 误判成 84V 或被短段 SOC 跳变误算。
    static func authoritativePackSpec(now: Date = Date()) -> (voltageV: Double, capacityAh: Double, wh: Double)? {
        let ble = DeviceBLEManager.shared
        let settingsChem = RangeLearner.BatterySettingsSpec.load(from: .standard)?.batteryChemistry
        func resolve(capacityAh: Double?, cellCount: Int?, chemistryHint: String?, measuredV: Double?) -> (Double, Double, Double)? {
            guard let ah = capacityAh, ah.isFinite, ah >= 8, ah <= 400 else { return nil }
            let hint = (chemistryHint?.isEmpty == false) ? chemistryHint : settingsChem
            guard let nominalV = RangeLearner.nominalPackVoltage(
                cellCount: cellCount,
                chemistryHint: hint,
                measuredV: measuredV
            ), nominalV >= 24 else { return nil }
            let wh = nominalV * ah
            guard RangeLearner.plausiblePackWh.contains(wh) else { return nil }
            return (nominalV, ah, wh)
        }
        if ble.isConnected(.bms), let rt = currentBMSRealtime(now: now) {
            if let spec = resolve(
                capacityAh: rt.physicalCapacity,
                cellCount: rt.cellCount > 0 ? rt.cellCount : nil,
                chemistryHint: rt.typeLabel,
                measuredV: rt.totalVoltage
            ) {
                return spec
            }
        }
        if ble.isConnected(.meterZX), let snap = ZxMeterStore.shared.snapshot {
            if let spec = resolve(
                capacityAh: Double(snap.totalCapacity),
                cellCount: snap.cellCount > 0 ? snap.cellCount : nil,
                chemistryHint: nil,
                measuredV: snap.totalVoltage
            ) {
                return spec
            }
        }
        if ble.isConnected(.meterBlueBabe), let t1 = BlueBabeMeterStore.shared.table1 {
            let t2 = BlueBabeMeterStore.shared.table2
            if let spec = resolve(
                capacityAh: t2?.batteryCapacity,
                cellCount: t2?.batterySeriesCount,
                chemistryHint: t2?.batteryType,
                measuredV: t1.totalVoltage
            ) {
                return spec
            }
        }
        if ble.isConnected(.meterDL), let snap = DLMeterStore.shared.snapshot {
            if let spec = resolve(
                capacityAh: DLMeterStore.shared.params[0x0A]?.number,
                cellCount: snap.cellCount.flatMap { $0 > 0 ? $0 : nil },
                chemistryHint: nil,
                measuredV: snap.totalVoltage
            ) {
                return spec
            }
        }
        #if POLARIS_FULL_RUNTIME
        if let native = SharedInstrumentDeviceRuntime.active?.session?.nativeBatteryPackSpec(now: now) {
            if let spec = resolve(
                capacityAh: native.designCapacityAh,
                cellCount: native.cellCount,
                chemistryHint: nil,
                measuredV: native.voltage
            ) {
                return spec
            }
        }
        #endif
        return nil
    }

    /// 供续航自学习使用的高精度浮点 SOC（优先使用保护板/计量模块直接上报的 剩余Ah ÷ 满容Ah × 100%，规避 1% 整数阶梯误差）。
    static func preciseSOCPercent(for sample: DashboardBatterySample?, now: Date = Date()) -> Double? {
        guard let sample else { return nil }
        let ble = DeviceBLEManager.shared
        func ratioSOC(remain: Double?, full: Double?) -> Double? {
            guard let r = remain, let f = full, r.isFinite, f.isFinite,
                  f >= 5, r > 0, r <= f * 1.05 else { return nil }
            return min(100.0, max(0.0, (r / f) * 100.0))
        }
        switch sample.source {
        case .bms:
            if ble.isConnected(.bms), let rt = currentBMSRealtime(now: now),
               let soc = ratioSOC(remain: rt.remainingCapacity, full: rt.physicalCapacity) {
                return soc
            }
        case .zx:
            if ble.isConnected(.meterZX), let snap = ZxMeterStore.shared.snapshot,
               let soc = ratioSOC(remain: snap.remainCapacity, full: Double(snap.totalCapacity)) {
                return soc
            }
        case .blueBabe:
            if ble.isConnected(.meterBlueBabe), let t1 = BlueBabeMeterStore.shared.table1,
               let soc = ratioSOC(remain: t1.remainCapacity, full: BlueBabeMeterStore.shared.table2?.batteryCapacity) {
                return soc
            }
        case .dl:
            if ble.isConnected(.meterDL), let snap = DLMeterStore.shared.snapshot,
               let soc = ratioSOC(remain: snap.remainCapacity, full: DLMeterStore.shared.params[0x0A]?.number) {
                return soc
            }
        case .luXing:
            if ble.isConnected(.meterLuXing), let soc = LuXingMeterStore.shared.snapshot?.soc {
                return soc
            }
        case .suniu:
            if ble.isConnected(.meterSuniu), let soc = SuniuMeterStore.shared.meterSnapshot?.soc {
                return soc
            }
        case .xiaoha:
            return sample.socPercent
        case .nativeBMS:
            #if POLARIS_FULL_RUNTIME
            if let native = SharedInstrumentDeviceRuntime.active?.session?.nativeBatteryPackSpec(now: now),
               let soc = ratioSOC(remain: native.remainingCapacityAh, full: native.designCapacityAh) {
                return soc
            }
            #endif
        }
        return sample.socPercent
    }

    /// 供续航自学习使用的整包净放电功率（放电 >0W，滑行 0W，回收/充电 <0W）；兼容全品牌 BMS（含达锂与仪表内置 BMS）。
    static func rangeLearningDischargeWatts(for sample: DashboardBatterySample?, now: Date = Date()) -> Double? {
        guard let sample else { return nil }
        if let normalized = sample.normalizedPackPower(at: now) {
            return normalized
        }
        guard sample.isFresh(at: now, maxAge: 5) else { return nil }
        let ble = DeviceBLEManager.shared
        switch sample.source {
        case .bms:
            guard ble.isConnected(.bms), let rt = currentBMSRealtime(now: now),
                  rt.totalVoltage > 10, rt.totalVoltage < 320 else { return nil }
            switch rt.brand {
            case .daly:
                let p = abs(rt.totalVoltage * rt.current)
                guard p.isFinite, p < 25_000 else { return nil }
                switch rt.state {
                case 1: return -p // 充电 / 回充
                case 2: return p  // 放电
                default: return abs(rt.current) <= 0.15 ? 0 : nil
                }
            case .jbd, .jikong:
                // JBD / 极空协议已实锤：电流 >0 为充电/回充，电流 <0 为放电
                if abs(rt.current) <= 0.05 { return 0 }
                let discharge = -(rt.totalVoltage * rt.current)
                return (discharge.isFinite && abs(discharge) < 25_000) ? discharge : nil
            default:
                return nil
            }
        case .nativeBMS:
            #if POLARIS_FULL_RUNTIME
            if let p = SharedInstrumentDeviceRuntime.active?.session?.nativeBatteryPackSpec(now: now)?.dischargePowerWatts,
               p.isFinite, abs(p) < 25_000 {
                return p
            }
            #endif
            return nil
        default:
            return nil
        }
    }

    /// Details must come from the same connected device and observation, never a newer or older frame.
    static func projectionBatteryDetails(for sample: DashboardBatterySample?, now: Date = Date()) -> BMSRealtime? {
        guard let sample, sample.isFresh(at: now, maxAge: projectionMaxAge) else { return nil }
        let ble = DeviceBLEManager.shared
        switch sample.source {
        case .bms:
            guard sample.observedAt == BMSStore.shared.dashboardRealtimeObservedAt else { return nil }
            return currentBMSRealtime(now: now)
        case .zx:
            guard ble.isConnected(.meterZX), let value = ZxMeterStore.shared.meterSnapshot,
                  value.updatedAt == sample.observedAt else { return nil }
            return value.asRealtime
        case .blueBabe:
            guard ble.isConnected(.meterBlueBabe), let value = BlueBabeMeterStore.shared.snapshot,
                  value.updatedAt == sample.observedAt else { return nil }
            return value.asRealtime
        case .dl:
            guard ble.isConnected(.meterDL), let value = DLMeterStore.shared.snapshot,
                  value.updatedAt == sample.observedAt else { return nil }
            return value.asRealtime
        case .luXing:
            guard ble.isConnected(.meterLuXing), let value = LuXingMeterStore.shared.snapshot,
                  value.updatedAt == sample.observedAt else { return nil }
            return value.asRealtime
        case .suniu:
            guard ble.isConnected(.meterSuniu), let value = SuniuMeterStore.shared.meterSnapshot,
                  value.updatedAt == sample.observedAt else { return nil }
            return value.asRealtime
        case .nativeBMS, .xiaoha: return nil
        }
    }

    private static func currentBMSRealtime(now: Date) -> BMSRealtime? {
        let store = BMSStore.shared
        let ble = DeviceBLEManager.shared
        guard ble.isConnected(.bms) else { return nil }
        // Check both sides of a brand transition: neither a previous Huangjin
        // sample nor a previous generic BMS sample may leak into a new HJ session.
        if store.brand == .huangjin || ble.connectedDevice(for: .bms)?.bmsBrand == .huangjin {
            return store.freshHuangjinRealtime(at: now)
        }
        return store.realtime
    }

    private static func bmsFlow(_ value: BMSRealtime) -> DashboardBatterySample.Flow {
        // Only explicit protocol state fields. Daly derives state from current sign;
        // JBD/JK do not expose a reliable direction label in this base parser.
        switch value.brand {
        case .ant:
            switch value.state { case 2: return .charging; case 4: return .discharging; default: return .unknown }
        case .yanyang:
            switch value.state { case 1: return .charging; case 2: return .discharging; default: return .unknown }
        default: return .unknown
        }
    }
}
