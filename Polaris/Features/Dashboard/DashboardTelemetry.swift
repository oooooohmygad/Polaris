import Foundation

/// Independent integration contract. All values retain their source and observation time.
/// Current/power retain upstream sign convention until hardware normalization is validated.
struct DashboardBatterySample: Equatable {
    enum Source: String, Equatable {
        case bms, blueBabe, zx, dl, luXing, suniu, nativeBMS, xiaoha
    }
    enum Flow: String, Equatable { case unknown, idle, charging, discharging }
    let source: Source
    let observedAt: Date
    let socPercent: Double?
    let voltageV: Double?
    let currentA: Double?
    let powerW: Double?
    let flow: Flow

    func isFresh(at now: Date, maxAge: TimeInterval = 8) -> Bool {
        let age = now.timeIntervalSince(observedAt)
        return age >= 0 && age <= maxAge
    }

    static func validated(source: Source, observedAt: Date, soc: Double?, voltage: Double?,
                          current: Double?, power: Double?, flow: Flow = .unknown) -> Self {
        func finite(_ value: Double?) -> Double? {
            guard let value, value.isFinite else { return nil }
            return value
        }
        let s = finite(soc).flatMap { (0...100).contains($0) ? $0 : nil }
        let v = finite(voltage).flatMap { $0 > 0 ? $0 : nil }
        return Self(source: source, observedAt: observedAt, socPercent: s,
                    voltageV: v, currentA: finite(current), powerW: finite(power), flow: flow)
    }

    var hasAnyValue: Bool {
        socPercent != nil || voltageV != nil || currentA != nil || powerW != nil
    }
}

/// A fresh timestamp alone cannot authenticate a sample after a physical reconnect.
enum DashboardBatterySessionFreshness {
    static func accepts(attached: UUID?, connected: UUID?, observedAt: Date?,
                        now: Date, maxAge: TimeInterval = 8) -> Bool {
        guard let attached, attached == connected, let observedAt else { return false }
        return (0...maxAge).contains(now.timeIntervalSince(observedAt))
    }
}

/// BMS first, then newest connected and fresh meter. No cross-device field mixing.
enum DashboardBatterySelection {
    static func select(bms: DashboardBatterySample?, meters: [DashboardBatterySample],
                       now: Date = Date(), maxAge: TimeInterval = 8) -> DashboardBatterySample? {
        if let bms, bms.source == .bms, bms.isFresh(at: now, maxAge: maxAge), bms.hasAnyValue { return bms }
        var best: DashboardBatterySample?
        for meter in meters where meter.source != .bms && meter.isFresh(at: now, maxAge: maxAge) && meter.hasAnyValue {
            if let current = best {
                if meter.observedAt < current.observedAt { continue }
                if meter.observedAt == current.observedAt && meter.source.rawValue >= current.source.rawValue { continue }
            }
            best = meter
        }
        return best
    }
}

extension DashboardBatterySample {
    /// Battery terminal power, not measured motor output or regenerative braking.
    /// Explicit state plus a coherent same-frame V/I/P required. No cross-device
    /// interpolation. Keep raw values independent from this derived convention.
    func normalizedPackPower(at now: Date, maxAge: TimeInterval = 3) -> Double? {
        guard isFresh(at: now, maxAge: maxAge),
              let v = voltageV, (10...320).contains(v),
              let i = currentA, abs(i) <= 1500,
              let p = powerW, abs(p) <= 480_000 else { return nil }
        let product = v * i
        guard abs(abs(product) - abs(p)) <= max(20, abs(product) * 0.15),
              abs(product) <= 20 || abs(p) <= 20 || (product > 0) == (p > 0) else { return nil }
        switch flow {
        case .unknown: return nil
        case .idle: return abs(i) <= 0.1 && abs(p) <= 20 ? 0 : nil
        case .charging: return abs(i) > 0.1 && abs(p) > 0 ? -abs(p) : nil
        case .discharging: return abs(i) > 0.1 && abs(p) > 0 ? abs(p) : nil
        }
    }
}


/// Controller readings are distinct from battery terminal power.
struct DashboardControllerProjectionSample: Equatable {
    let speedKmh: Double?
    let powerW: Double?
    var hasAnyValue: Bool { speedKmh != nil || powerW != nil }
}
