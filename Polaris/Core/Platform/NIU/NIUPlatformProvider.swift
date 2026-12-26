import Foundation

/// 小牛电动（NIU）云平台占位适配器。
///
/// 迁移契约（接入前禁止硬编码伪造接口或凭据）：
/// 1. 认证层：接入官方/用户自备会话 Token 与过期续期（存入 Keychain，独立于 Zeeho 键名）。
/// 2. 车辆列表：返回 `[PlatformVehicleSnapshot]`（SN/VIN、车型、SOC、预估续航、锁态、充电态）。
/// 3. 实时遥测：拉取整包电压/SOC/在线态，并通过 `RangeLearningService` 以独立车辆标识分档。
/// 4. 远控指令：开关机 / 开坐垫 / 寻车；在真实协议联调前一律返回 `.notConfigured(.niu)`。
/// 5. 本地能力隔离：蓝牙 BMS / 计量模块 / 换电广播 / 仪表投屏 / 续航自学习无需依赖此云端适配器。
@MainActor
public final class NIUPlatformProvider: VehiclePlatformProvider {
    public static let shared = NIUPlatformProvider()

    public let kind: VehiclePlatformKind = .niu
    public let capabilities: VehiclePlatformCapabilities = .localOnly

    public init() {}

    public var sessionState: PlatformSessionState {
        PlatformSessionState(
            platform: .niu,
            isAuthenticated: false,
            isLocalOnly: false,
            userIdentifier: nil
        )
    }

    public func fetchVehicles() async throws -> [PlatformVehicleSnapshot] {
        throw VehiclePlatformError.notConfigured(platform: .niu)
    }

    public func fetchVehicleDetail(id: String) async throws -> PlatformVehicleSnapshot? {
        throw VehiclePlatformError.notConfigured(platform: .niu)
    }

    public func setPowerLocked(id: String, locked: Bool) async throws {
        throw VehiclePlatformError.notConfigured(platform: .niu)
    }

    public func openSeat(id: String) async throws {
        throw VehiclePlatformError.notConfigured(platform: .niu)
    }

    public func findVehicle(id: String) async throws {
        throw VehiclePlatformError.notConfigured(platform: .niu)
    }

    public func clearSession() {}
}
