import Foundation

// Lightweight stand-ins exercise the real coordinator on Linux/macOS without radio access.
enum DeviceKind: CaseIterable {
    case bms, shilanLight, charger, chargerBenfu, dianjingMeter, lamp, waterCooler, meterBlueBabe, meterZX, meterDL, meterLuXing, meterSuniu, dashcam
}

@MainActor
final class Calls {
    var values: [String] = []
    func add(_ value: String) { values.append(value) }
    func expect(_ expected: [String], _ scenario: String) {
        precondition(values == expected, "\(scenario): \(values) != \(expected)")
        values.removeAll()
    }
}

@MainActor
final class DeviceBLEManager {
    let calls: Calls
    var connectedDevices: [DeviceKind: Int] = [:]
    init(_ calls: Calls) { self.calls = calls }
    func autoConnectSavedDevice() { calls.add("ble.reconnect") }
    func stopScan() { calls.add("ble.stopScan") }
    func disconnectAndClearAll() {
        calls.add("ble.clear")
        connectedDevices.removeAll()
    }
}

@MainActor
final class TestStore {
    let name: String
    let calls: Calls
    var paramsLoaded = false
    init(_ name: String, _ calls: Calls) { self.name = name; self.calls = calls }
    func attach(_ ble: DeviceBLEManager) { calls.add(name + ".attach") }
    func attach(_ ble: DeviceBLEManager, handlerKey: String) {
        precondition(handlerKey == "headlight")
        attach(ble)
    }
    func startPolling() { calls.add(name + ".start") }
    func stopPolling() { calls.add(name + ".stop") }
    func deactivate() { calls.add(name + ".deactivate") }
    func loadParams() { calls.add(name + ".load"); paramsLoaded = true }
    func clearCache() { calls.add(name + ".clear") }
    func stopLive() { calls.add(name + ".stopLive") }
}

typealias BMSStore = TestStore
typealias MotorStore = TestStore
typealias ChargerStore = TestStore
typealias BenfuChargerStore = TestStore
typealias DianjingStore = TestStore
typealias LampStore = TestStore
typealias BlueBabeMeterStore = TestStore
typealias ZxMeterStore = TestStore
typealias DLMeterStore = TestStore
typealias LuXingMeterStore = TestStore
typealias SuniuMeterStore = TestStore
typealias WaterCoolerStore = TestStore
typealias DashcamStore = TestStore

@main
struct DeviceConnectionLifecycleTests {
    @MainActor
    static func main() {
        // Assert the unified POLARIS automotive SF Symbol mapping.
        let symbols: [DeviceKind: String] = [
            .bms: "bolt.batteryblock.fill", .shilanLight: "headlight.low.beam.fill",
            .charger: "powerplug.fill", .chargerBenfu: "powerplug.fill",
            .dianjingMeter: "speedometer", .lamp: "headlight.daytime.fill",
            .dashcam: "video.fill", .waterCooler: "drop.fill",
            .meterBlueBabe: "gauge.medium", .meterZX: "gauge.medium", .meterDL: "gauge.medium",
            .meterLuXing: "gauge.medium", .meterSuniu: "gauge.medium"
        ]
        precondition(symbols.count == DeviceKind.allCases.count)
        for kind in DeviceKind.allCases {
            precondition(PolarisDeviceIconCatalog.symbol(for: kind) == symbols[kind])
        }
        precondition(PolarisDeviceIconCatalog.controller == "cpu.fill")
        precondition(PolarisDeviceIconCatalog.meterGroup == "gauge.medium")
        precondition(PolarisDeviceIconCatalog.battery == symbols[.bms])

        let calls = Calls()
        let ble = DeviceBLEManager(calls)
        let headlight = TestStore("headlight", calls)
        let lifecycle = PolarisDeviceConnectionLifecycle(
            ble: ble, bmsStore: TestStore("bms", calls), headlightStore: headlight,
            chargerStore: TestStore("charger", calls), benfuChargerStore: TestStore("benfu", calls),
            dianjingStore: TestStore("dianjing", calls),
            lampStore: TestStore("lamp", calls), blueBabeStore: TestStore("blue", calls),
            zxStore: TestStore("zx", calls), dlStore: TestStore("dl", calls),
            luXingStore: TestStore("luxing", calls), suniuStore: TestStore("suniu", calls),
            waterCoolerStore: TestStore("waterCooler", calls),
            dashcamStore: TestStore("dashcam", calls)
        )
        let paused = ["bms.stop", "headlight.deactivate", "charger.deactivate", "benfu.deactivate",
                      "dianjing.deactivate", "lamp.deactivate", "blue.stop", "zx.stop", "dl.stop",
                      "luxing.stop", "suniu.stop", "waterCooler.deactivate"]
        lifecycle.reconnectSavedDevices()
        calls.expect(["ble.reconnect"], "saved reconnect")
        lifecycle.syncListPolling()
        calls.expect(paused, "no connected devices")

        ble.connectedDevices = Dictionary(uniqueKeysWithValues: DeviceKind.allCases.map { ($0, 1) })
        let all = ["bms.attach", "bms.start", "headlight.attach", "headlight.load",
                   "charger.attach", "charger.start", "benfu.attach", "benfu.start",
                   "dianjing.attach", "dianjing.start",
                   "lamp.attach", "blue.attach", "blue.start", "zx.attach", "zx.start", "dl.attach", "dl.start",
                   "luxing.attach", "luxing.start", "suniu.attach", "suniu.start",
                   "waterCooler.attach"]
        lifecycle.syncListPolling()
        calls.expect(all, "all devices coexist")
        lifecycle.syncListPolling()
        calls.expect(all.filter { $0 != "headlight.load" }, "loaded parameters not reloaded")
        lifecycle.leaveDeviceTab()
        calls.expect(["ble.stopScan", "dashcam.stopLive"], "tab exit retains device polling")
        precondition(ble.connectedDevices.count == DeviceKind.allCases.count)

        ble.connectedDevices = [.meterDL: 1, .bms: 1]
        lifecycle.syncListPolling()
        calls.expect(["bms.attach", "bms.start", "headlight.deactivate", "charger.deactivate", "benfu.deactivate",
                      "dianjing.deactivate", "lamp.deactivate", "blue.deactivate", "zx.deactivate",
                      "dl.attach", "dl.start", "luxing.deactivate", "suniu.deactivate",
                      "waterCooler.deactivate"], "partial disconnection")
        lifecycle.clearAllBleCaches {
            calls.add("native.forgetController")
            calls.add("native.forgetBattery")
        }
        calls.expect(["native.forgetController", "native.forgetBattery", "ble.clear",
                      "bms.clear", "headlight.clear", "charger.clear", "benfu.clear", "dianjing.clear", "lamp.clear",
                      "blue.clear", "zx.clear", "dl.clear", "luxing.clear", "suniu.clear", "waterCooler.clear"] + paused, "clear all ordering")
        precondition(ble.connectedDevices.isEmpty)
        print("Polaris device connection lifecycle contracts passed.")
    }
}
