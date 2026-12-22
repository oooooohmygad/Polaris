/// Polaris-owned SF Symbol identities; no SwiftUI, BLE or classification logic.
enum PolarisDeviceIconCatalog {
    static let battery = "bolt.batteryblock.fill"
    static let controller = "cpu.fill"
    static let meterGroup = "gauge.medium"

    static func symbol(for kind: DeviceKind) -> String {
        switch kind {
        case .bms: return battery
        case .shilanLight: return "headlight.low.beam.fill"
        case .charger, .chargerBenfu: return "powerplug.fill"
        case .dianjingMeter: return "speedometer"
        case .lamp: return "headlight.daytime.fill"
        case .dashcam: return "video.fill"
        case .waterCooler: return "drop.fill"
        case .meterZX, .meterBlueBabe, .meterDL, .meterLuXing, .meterSuniu: return meterGroup
        }
    }
}
