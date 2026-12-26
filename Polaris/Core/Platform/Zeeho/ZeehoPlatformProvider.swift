import Foundation

/// 极核（Zeeho）云平台适配器：封装现有 `ZeehoClient`，复用与 `AppModel` 完全一致的已验证接口。
/// 后续切换至「小牛 NIU」或纯本地设备模式时，只需切换活跃 `VehiclePlatformProvider` 实现即可。
@MainActor
final class ZeehoPlatformProvider: VehiclePlatformProvider {
    static let shared = ZeehoPlatformProvider()

    let kind: VehiclePlatformKind = .zeeho
    let capabilities: VehiclePlatformCapabilities = .fullCloud

    private let client: ZeehoClient

    init(client: ZeehoClient = .shared) {
        self.client = client
    }

    var sessionState: PlatformSessionState {
        PlatformSessionState(
            platform: .zeeho,
            isAuthenticated: client.isLoggedIn,
            isLocalOnly: false,
            userIdentifier: client.userId
        )
    }

    func fetchVehicles() async throws -> [PlatformVehicleSnapshot] {
        guard client.isLoggedIn else { throw VehiclePlatformError.unauthorized }
        let response = try await client.get("/v1.0/app/cfmotoserverapp/vehicle/list")
        try ZeehoClient.requireOK(response, fallback: "读取车辆列表失败")
        return Vehicle.list(from: response).map { Self.snapshot(from: $0) }
    }

    func fetchVehicleDetail(id: String) async throws -> PlatformVehicleSnapshot? {
        guard client.isLoggedIn else { throw VehiclePlatformError.unauthorized }
        let response = try await client.get("/v1.0/app/cfmotoserverapp/vehicleHomePage/\(id)")
        try ZeehoClient.requireOK(response, fallback: "读取车辆详情失败")
        let raw = response["data"] ?? response
        var json: [String: Any]?
        if let dict = raw as? [String: Any] {
            json = dict
        } else if let first = (raw as? [[String: Any]])?.first {
            json = first
        }
        guard var payload = json else { return nil }
        payload["vinNo"] = id
        if let nested = payload["vehicleInfo"] as? [String: Any] {
            payload.merge(nested) { current, _ in current }
        }
        guard let vehicle = Vehicle(json: payload) else { return nil }
        return Self.snapshot(from: vehicle)
    }

    func setPowerLocked(id: String, locked: Bool) async throws {
        guard client.isLoggedIn else { throw VehiclePlatformError.unauthorized }
        let response = try await client.post(
            "/v1.0/app/cfmotoserverapp/vehicleSet/network/unlock",
            body: ["vinNo": id, "lockFlag": locked ? 0 : 1]
        )
        try ZeehoClient.requireOK(response, fallback: locked ? "关机失败" : "开机失败")
    }

    func openSeat(id: String) async throws {
        guard client.isLoggedIn else { throw VehiclePlatformError.unauthorized }
        let response = try await client.put(
            "/v1.0/app/cfmotoserverapp/vehicleSet/propertyTwo/one",
            body: [
                "commond": "28",
                "commondParam": "1",
                "vcu": id,
                "version": "v2",
            ]
        )
        try ZeehoClient.requireOK(response, fallback: "坐垫解锁失败")
    }

    func findVehicle(id: String) async throws {
        guard client.isLoggedIn else { throw VehiclePlatformError.unauthorized }
        let response = try await client.put(
            "/v1.0/app/cfmotoserverapp/vehicleInfo/control/\(id)"
        )
        try ZeehoClient.requireOK(response, fallback: "寻车失败")
    }

    func clearSession() {
        client.clearSession()
    }

    static func snapshot(from vehicle: Vehicle, updatedAt: Date = Date()) -> PlatformVehicleSnapshot {
        PlatformVehicleSnapshot(
            id: vehicle.vinNo,
            platform: .zeeho,
            name: vehicle.name,
            modelName: vehicle.modelName ?? vehicle.name,
            vin: vehicle.vinNo,
            socPercent: vehicle.socKnown ? vehicle.soc : nil,
            estimatedRangeKm: vehicle.rangeKm,
            isOnline: vehicle.isOnline,
            isLocked: vehicle.isLocked,
            isCharging: vehicle.isCharging,
            seatOpen: vehicle.seat?.isOpen(),
            batteryVoltageV: vehicle.voltage,
            totalMileageKm: vehicle.totalMileKm,
            updatedAt: updatedAt
        )
    }
}
