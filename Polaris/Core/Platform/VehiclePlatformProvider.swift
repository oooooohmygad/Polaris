import Foundation

/// 车辆云平台类型：为后续从「极核 Zeeho」平滑迁移至「小牛 NIU」或纯本地设备模式预留边界。
public enum VehiclePlatformKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case zeeho = "zeeho"
    case niu = "niu"
    case localOnly = "local_only"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .zeeho: return "极核 Zeeho"
        case .niu: return "小牛 NIU"
        case .localOnly: return "本地设备模式"
        }
    }

    public var statusSummary: String {
        switch self {
        case .zeeho: return "已接入云端接口"
        case .niu: return "预留适配（待接入账号与协议）"
        case .localOnly: return "无需登录 · 蓝牙 / 仪表 / 投屏 / 续航自学习"
        }
    }

    public var isImplemented: Bool {
        self == .zeeho || self == .localOnly
    }
}

/// 平台能力声明：UI 据此按能力显隐远控、官方主题、骑行轨迹等云端入口。
public struct VehiclePlatformCapabilities: Equatable, Sendable {
    public let supportsCloudAuth: Bool
    public let supportsRemotePower: Bool
    public let supportsRemoteSeat: Bool
    public let supportsFindVehicle: Bool
    public let supportsOfficialThemes: Bool
    public let supportsRideHistory: Bool

    public init(
        supportsCloudAuth: Bool,
        supportsRemotePower: Bool,
        supportsRemoteSeat: Bool,
        supportsFindVehicle: Bool,
        supportsOfficialThemes: Bool,
        supportsRideHistory: Bool
    ) {
        self.supportsCloudAuth = supportsCloudAuth
        self.supportsRemotePower = supportsRemotePower
        self.supportsRemoteSeat = supportsRemoteSeat
        self.supportsFindVehicle = supportsFindVehicle
        self.supportsOfficialThemes = supportsOfficialThemes
        self.supportsRideHistory = supportsRideHistory
    }

    public static let localOnly = VehiclePlatformCapabilities(
        supportsCloudAuth: false,
        supportsRemotePower: false,
        supportsRemoteSeat: false,
        supportsFindVehicle: false,
        supportsOfficialThemes: false,
        supportsRideHistory: false
    )

    public static let fullCloud = VehiclePlatformCapabilities(
        supportsCloudAuth: true,
        supportsRemotePower: true,
        supportsRemoteSeat: true,
        supportsFindVehicle: true,
        supportsOfficialThemes: true,
        supportsRideHistory: true
    )
}

/// 平台无关的车辆状态快照，隔离各家云端 JSON 字段差异。
public struct PlatformVehicleSnapshot: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let platform: VehiclePlatformKind
    public let name: String
    public let modelName: String
    public let vin: String
    public let socPercent: Int?
    public let estimatedRangeKm: Int?
    public let isOnline: Bool
    public let isLocked: Bool?
    public let isCharging: Bool
    public let seatOpen: Bool?
    public let batteryVoltageV: Double?
    public let totalMileageKm: Double?
    public let updatedAt: Date

    public init(
        id: String,
        platform: VehiclePlatformKind,
        name: String,
        modelName: String,
        vin: String,
        socPercent: Int? = nil,
        estimatedRangeKm: Int? = nil,
        isOnline: Bool = false,
        isLocked: Bool? = nil,
        isCharging: Bool = false,
        seatOpen: Bool? = nil,
        batteryVoltageV: Double? = nil,
        totalMileageKm: Double? = nil,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.platform = platform
        self.name = name
        self.modelName = modelName
        self.vin = vin
        self.socPercent = socPercent.flatMap { (0...100).contains($0) ? $0 : nil }
        self.estimatedRangeKm = estimatedRangeKm.flatMap { $0 >= 0 ? $0 : nil }
        self.isOnline = isOnline
        self.isLocked = isLocked
        self.isCharging = isCharging
        self.seatOpen = seatOpen
        self.batteryVoltageV = batteryVoltageV.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        self.totalMileageKm = totalMileageKm.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        self.updatedAt = updatedAt
    }
}

/// 平台会话状态（不依赖具体 Token 格式）。
public struct PlatformSessionState: Equatable, Sendable {
    public let platform: VehiclePlatformKind
    public let isAuthenticated: Bool
    public let isLocalOnly: Bool
    public let userIdentifier: String?

    public init(
        platform: VehiclePlatformKind,
        isAuthenticated: Bool,
        isLocalOnly: Bool,
        userIdentifier: String? = nil
    ) {
        self.platform = platform
        self.isAuthenticated = isAuthenticated
        self.isLocalOnly = isLocalOnly
        self.userIdentifier = userIdentifier
    }

    public var canEnterMainApp: Bool {
        isAuthenticated || isLocalOnly
    }
}

/// 统一平台层错误，避免上层视图直接耦合 `ZeehoError`。
public enum VehiclePlatformError: LocalizedError, Equatable, Sendable {
    case unsupported(platform: VehiclePlatformKind, feature: String)
    case notConfigured(platform: VehiclePlatformKind)
    case unauthorized
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .unsupported(let platform, let feature):
            return "\(platform.displayName)暂不支持「\(feature)」"
        case .notConfigured(let platform):
            return "\(platform.displayName)尚未接入，当前可先使用本地设备模式"
        case .unauthorized:
            return "登录已过期，请重新登录"
        case .network(let message):
            return message
        }
    }
}

/// 统一车辆云平台适配器协议。
/// 后续新增「小牛 NIU」或其它品牌云端时，只需实现此协议并接入注册表，无需改动蓝牙/仪表/投屏/续航自学习层。
@MainActor
public protocol VehiclePlatformProvider: AnyObject {
    var kind: VehiclePlatformKind { get }
    var capabilities: VehiclePlatformCapabilities { get }
    var sessionState: PlatformSessionState { get }

    func fetchVehicles() async throws -> [PlatformVehicleSnapshot]
    func fetchVehicleDetail(id: String) async throws -> PlatformVehicleSnapshot?
    func setPowerLocked(id: String, locked: Bool) async throws
    func openSeat(id: String) async throws
    func findVehicle(id: String) async throws
    func clearSession()
}
