import Foundation

@main
struct VehiclePlatformTests {
    static func main() async {
        testSessionStatesAndCapabilities()
        testSnapshotValidationAndCodable()
        testPlatformErrorDescriptions()
        print("POLARIS vehicle platform contracts passed")
    }

    private static func testSessionStatesAndCapabilities() {
        let authed = PlatformSessionState(platform: .zeeho, isAuthenticated: true, isLocalOnly: false, userIdentifier: "u1")
        precondition(authed.canEnterMainApp)

        let local = PlatformSessionState(platform: .localOnly, isAuthenticated: false, isLocalOnly: true)
        precondition(local.canEnterMainApp)

        let loggedOut = PlatformSessionState(platform: .zeeho, isAuthenticated: false, isLocalOnly: false)
        precondition(!loggedOut.canEnterMainApp)

        precondition(VehiclePlatformKind.zeeho.isImplemented)
        precondition(VehiclePlatformKind.localOnly.isImplemented)
        precondition(!VehiclePlatformKind.niu.isImplemented)

        precondition(VehiclePlatformCapabilities.fullCloud.supportsCloudAuth)
        precondition(!VehiclePlatformCapabilities.localOnly.supportsCloudAuth)
        precondition(!VehiclePlatformCapabilities.localOnly.supportsRemotePower)
    }

    private static func testSnapshotValidationAndCodable() {
        let snap = PlatformVehicleSnapshot(
            id: "VIN-123",
            platform: .zeeho,
            name: "AE8",
            modelName: "ZEEHO AE8",
            vin: "VIN-123",
            socPercent: 86,
            estimatedRangeKm: 92,
            isOnline: true,
            isLocked: false,
            isCharging: false,
            seatOpen: false,
            batteryVoltageV: 76.2,
            totalMileageKm: 1234.5,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let data = try! JSONEncoder().encode(snap)
        let decoded = try! JSONDecoder().decode(PlatformVehicleSnapshot.self, from: data)
        precondition(decoded == snap)

        // 越界值安全置空
        let invalid = PlatformVehicleSnapshot(
            id: "VIN-BAD",
            platform: .niu,
            name: "NQi",
            modelName: "NIU NQi",
            vin: "VIN-BAD",
            socPercent: 140,
            estimatedRangeKm: -5,
            batteryVoltageV: -1,
            totalMileageKm: .nan
        )
        precondition(invalid.socPercent == nil)
        precondition(invalid.estimatedRangeKm == nil)
        precondition(invalid.batteryVoltageV == nil)
        precondition(invalid.totalMileageKm == nil)
    }

    private static func testPlatformErrorDescriptions() {
        let notCfg = VehiclePlatformError.notConfigured(platform: .niu)
        precondition((notCfg.errorDescription ?? "").contains("小牛 NIU"))
        let unsup = VehiclePlatformError.unsupported(platform: .localOnly, feature: "远程关机")
        precondition((unsup.errorDescription ?? "").contains("远程关机"))
    }
}
