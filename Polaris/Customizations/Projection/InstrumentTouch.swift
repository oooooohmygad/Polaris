import Foundation

/// 仪表触屏回传：PXC 媒体通道 cmdType 32 的触控帧解析、越界钳制与多点槽位跟踪。
/// Ported from xmz28/CarWithin (`Sources/TDSCarKitCore/InstrumentTouch.swift`, commit `71c9060`).
public struct InstrumentTouchPoint: Equatable, Sendable {
    /// 稳定的手指标识（同一 pointerId 从按下到抬起保持一致）。
    public let id: Int
    /// 归一化到 0…1 的画布坐标。
    public let x: Double
    public let y: Double
    /// true=按下/移动，false=抬起。
    public let down: Bool

    public init(id: Int, x: Double, y: Double, down: Bool) {
        self.id = id
        self.x = x
        self.y = y
        self.down = down
    }
}

/// 纯值类型触控解码器（无 UI/网络依赖，便于单测与断线统一释放）。
public struct InstrumentTouchDecoder {
    public enum Action: Equatable, Sendable {
        case down, move, up, unknown(UInt16)
    }

    private struct Held {
        let x: Double
        let y: Double
    }

    public let canvasWidth: Int
    public let canvasHeight: Int
    private var held: [Int: Held] = [:]

    public init(canvasWidth: Int, canvasHeight: Int) {
        self.canvasWidth = max(1, canvasWidth)
        self.canvasHeight = max(1, canvasHeight)
    }

    /// 归一化并钳制坐标到 0…1；非有限数（NaN/Inf）返回 nil。
    public static func clampNormalized(_ value: Double) -> Double? {
        guard value.isFinite else { return nil }
        return min(max(value, 0), 1)
    }

    /// 解析 cmdType 32 的 body；短于 8 字节视为无效。
    public static func decodeAction(_ body: Data) -> (action: Action, x: Int, y: Int, pointerId: Int)? {
        guard body.count >= 8 else { return nil }
        let b = Array(body.prefix(8))
        func u16(_ i: Int) -> Int { Int(b[i]) | (Int(b[i + 1]) << 8) }
        let raw = UInt16(u16(0))
        let action: Action
        switch raw {
        case 2: action = .down
        case 3: action = .move
        case 1: action = .up
        default: action = .unknown(raw)
        }
        return (action, u16(2), u16(4), u16(6))
    }

    /// 消费一帧，返回应当发给 CarPlay 的归一化触点（最多保留 2 个并发触点，忽略断线残留的孤立 move）。
    @discardableResult
    public mutating func consume(_ body: Data) -> [InstrumentTouchPoint] {
        guard let frame = Self.decodeAction(body) else { return [] }
        let x = min(max(Double(frame.x) / Double(canvasWidth), 0), 1)
        let y = min(max(Double(frame.y) / Double(canvasHeight), 0), 1)
        switch frame.action {
        case .down, .move:
            if held[frame.pointerId] == nil && (frame.action == .move || held.count >= 2) { return [] }
            held[frame.pointerId] = Held(x: x, y: y)
            return [InstrumentTouchPoint(id: frame.pointerId, x: x, y: y, down: true)]
        case .up:
            guard let last = held.removeValue(forKey: frame.pointerId) else { return [] }
            return [InstrumentTouchPoint(id: frame.pointerId, x: last.x, y: last.y, down: false)]
        case .unknown:
            return []
        }
    }

    /// 断线时释放所有仍按住的触点并返回抬起事件列表。
    public mutating func releaseAll() -> [InstrumentTouchPoint] {
        let releases = held.map { InstrumentTouchPoint(id: $0.key, x: $0.value.x, y: $0.value.y, down: false) }
            .sorted { $0.id < $1.id }
        held.removeAll()
        return releases
    }

    public var heldPoints: [InstrumentTouchPoint] {
        held.map { InstrumentTouchPoint(id: $0.key, x: $0.value.x, y: $0.value.y, down: true) }
            .sorted { $0.id < $1.id }
    }

    public mutating func reset() { held.removeAll() }
}
