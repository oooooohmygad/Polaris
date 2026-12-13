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
        return DashboardBatterySelection.select(bms: bms, meters: meters, now: now, maxAge: projectionMaxAge)
    }

    /// Only CarPlay falls back to the native BMS client. The dashboard's host
    /// battery feed stays acyclic and never reads back its own native client.
    static func projectionBattery(now: Date = Date()) -> DashboardBatterySample? {
        if let sample = battery(now: now) { return sample }
        #if POLARIS_FULL_RUNTIME
        if let value = SharedInstrumentDeviceRuntime.active?.session?.nativeBatteryReadings(now: now) {
            let sample = DashboardBatterySample.validated(source: .nativeBMS, observedAt: value.observedAt,
                soc: value.soc.map(Double.init), voltage: value.voltage, current: value.current,
                power: value.power)
            if sample.hasAnyValue { return sample }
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
        case .nativeBMS: return nil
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
