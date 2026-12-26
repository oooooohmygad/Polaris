import Foundation

/// 换电 / 租电电池统一协议抽象：
/// 当前已接入「小哈换电」（无连接广播 `HBB...SOCxxx`），
/// 预留铁塔 / 智租 / 宇谷 / e换电等商业换电协议扩展槽位（多为私有加密广播或云鉴权 GATT）。
public enum SwapBatteryProtocolKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case xiaoha = "xiaoha"
    case chinaTower = "china_tower"
    case zhizu = "zhizu"
    case yugu = "yugu"
    case immotor = "immotor"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .xiaoha: return "小哈换电"
        case .chinaTower: return "铁塔换电"
        case .zhizu: return "智租换电"
        case .yugu: return "宇谷换电"
        case .immotor: return "e换电"
        }
    }

    public var isImplemented: Bool {
        self == .xiaoha
    }

    public var transportSummary: String {
        switch self {
        case .xiaoha: return "BLE 广播只读（HBB/SOC）"
        case .chinaTower: return "预留 · 私有加密/云端鉴权"
        case .zhizu: return "预留 · 私有加密/云端鉴权"
        case .yugu: return "预留 · 私有加密/云端鉴权"
        case .immotor: return "预留 · 私有加密/云端鉴权"
        }
    }
}

/// 换电模块统一只读遥测快照
public struct SwapBatterySnapshot: Equatable, Sendable {
    public let protocolKind: SwapBatteryProtocolKind
    public let deviceLabel: String
    public let socPercent: Int?
    public let voltageV: Double?
    public let rssi: Int?
    public let observedAt: Date

    public init(
        protocolKind: SwapBatteryProtocolKind,
        deviceLabel: String,
        socPercent: Int?,
        voltageV: Double? = nil,
        rssi: Int? = nil,
        observedAt: Date
    ) {
        self.protocolKind = protocolKind
        self.deviceLabel = deviceLabel
        self.socPercent = socPercent.flatMap { (0...100).contains($0) ? $0 : nil }
        self.voltageV = voltageV.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        self.rssi = rssi
        self.observedAt = observedAt
    }

    public func isFresh(at now: Date, maxAge: TimeInterval = 180) -> Bool {
        let age = now.timeIntervalSince(observedAt)
        return age >= 0 && age <= maxAge
    }
}

/// 换电协议注册表：UI 卡片通过注册表展示已支持与可扩展协议，无需改写页面结构。
public enum SwapBatteryRegistry {
    public static var implementedProtocols: [SwapBatteryProtocolKind] {
        SwapBatteryProtocolKind.allCases.filter(\.isImplemented)
    }

    public static var plannedProtocols: [SwapBatteryProtocolKind] {
        SwapBatteryProtocolKind.allCases.filter { !$0.isImplemented }
    }

    public static var deviceCardSubtitle: String {
        let names = implementedProtocols.map(\.title).joined(separator: " / ")
        return "\(names) · 预留更多换电/租电协议"
    }
}
