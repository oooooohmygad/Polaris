import Foundation
import SwiftUI

/// CarPlay 预览 / 投屏 BMS 叠画配置（开关 · 四角 · 尺寸 · 字段）。
enum BMSOverlayConfig {

    enum Position: String, CaseIterable, Identifiable {
        case topLeading, topTrailing, bottomLeading, bottomTrailing

        var id: String { rawValue }
        var title: String {
            switch self {
            case .topLeading: return "左上"
            case .topTrailing: return "右上"
            case .bottomLeading: return "左下"
            case .bottomTrailing: return "右下"
            }
        }
        var alignment: Alignment {
            switch self {
            case .topLeading: return .topLeading
            case .topTrailing: return .topTrailing
            case .bottomLeading: return .bottomLeading
            case .bottomTrailing: return .bottomTrailing
            }
        }
        /// scaleEffect 锚点用（UnitPoint，Alignment 不能直接转）
        var unitPoint: UnitPoint {
            switch self {
            case .topLeading: return .topLeading
            case .topTrailing: return .topTrailing
            case .bottomLeading: return .bottomLeading
            case .bottomTrailing: return .bottomTrailing
            }
        }
        var icon: String {
            switch self {
            case .topLeading: return "arrow.up.left"
            case .topTrailing: return "arrow.up.right"
            case .bottomLeading: return "arrow.down.left"
            case .bottomTrailing: return "arrow.down.right"
            }
        }
    }

    enum Size: String, CaseIterable, Identifiable {
        case compact, regular, large

        var id: String { rawValue }
        var title: String {
            switch self {
            case .compact: return "紧凑"
            case .regular: return "标准"
            case .large: return "放大"
            }
        }
        /// 叠画卡片相对画布宽度的比例（2026-12-02 放大一档：字号上调后不再挤）
        var widthRatio: CGFloat {
            switch self {
            case .compact: return 0.20
            case .regular: return 0.24
            case .large: return 0.31
            }
        }
    }

    enum Field: String, CaseIterable, Identifiable {
        case soc, range, voltage, current, power, diff, cells, temperature, controllerSpeed, controllerPower

        var id: String { rawValue }
        var title: String {
            switch self {
            case .soc: return "电量"
            case .range: return "续航"
            case .voltage: return "总压"
            case .current: return "电流"
            case .power: return "功率"
            case .diff: return "压差"
            case .cells: return "单体"
            case .temperature: return "温度"
            case .controllerSpeed: return "控制器车速"
            case .controllerPower: return "控制器功率"
            }
        }
        var icon: String {
            switch self {
            case .soc: return "battery.100"
            case .range: return "road.lanes"
            case .voltage: return "bolt.fill"
            case .current: return "wave.3.right"
            case .power: return "flame.fill"
            case .diff: return "arrow.up.and.down"
            case .cells: return "square.grid.3x3.fill"
            case .temperature: return "thermometer.medium"
            case .controllerSpeed: return "speedometer"
            case .controllerPower: return "cpu"
            }
        }
    }

    private static let enabledKey = "mirror.bmsOverlay.enabled"
    private static let positionKey = "mirror.bmsOverlay.position"
    private static let sizeKey = "mirror.bmsOverlay.size"
    private static let fieldsKey = "mirror.bmsOverlay.fields"
    private static let diffMigratedKey = "mirror.bmsOverlay.diffMigrated"
    private static let rangeMigratedKey = "mirror.bmsOverlay.rangeMigrated"
    private static let opacityKey = "mirror.bmsOverlay.opacity"

    // MARK: 叠画卡片背景透明度（0.80…0.95，越大越实）

    /// 下限 0.80：白色正文在亮画面上的对比度 ≥4.5:1（0.82 白字实测 4.99:1）。
    static let opacityRange: ClosedRange<Double> = 0.80...0.95
    static let defaultOpacity: Double = 0.80

    static var overlayOpacity: Double {
        get {
            let stored = UserDefaults.standard.double(forKey: opacityKey)
            return stored > 0 ? min(opacityRange.upperBound, max(opacityRange.lowerBound, stored)) : defaultOpacity
        }
        set {
            UserDefaults.standard.set(min(opacityRange.upperBound, max(opacityRange.lowerBound, newValue)), forKey: opacityKey)
        }
    }

    static var enabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: enabledKey) == nil { return false }
            return UserDefaults.standard.bool(forKey: enabledKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var position: Position {
        get { Position(rawValue: UserDefaults.standard.string(forKey: positionKey) ?? "") ?? .topLeading }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: positionKey)
            // 角预设与手动拖拽互斥：选角 = 清除手动位置
            customPoint = nil
        }
    }

    private static let customPointKey = "mirror.bmsOverlay.customPoint"

    /// 手动拖拽位置（画布比例，卡片中心）；nil 时用四角预设。
    /// 预览层拖动卡片即写入；选回四角预设会清除。
    static var customPoint: CGPoint? {
        get {
            guard let raw = UserDefaults.standard.string(forKey: customPointKey) else { return nil }
            let parts = raw.split(separator: ",").compactMap { Double($0) }
            guard parts.count == 2 else { return nil }
            return CGPoint(x: parts[0], y: parts[1])
        }
        set {
            if let newValue {
                UserDefaults.standard.set("\(newValue.x),\(newValue.y)", forKey: customPointKey)
            } else {
                UserDefaults.standard.removeObject(forKey: customPointKey)
            }
        }
    }

    /// 叠画中心点（画布比例）：优先手动拖拽位置，否则四角预设的近似中心
    static func overlayCenter(in canvas: CGSize) -> CGPoint {
        if let point = customPoint { return point }
        let x: CGFloat
        let y: CGFloat
        switch position {
        case .topLeading: x = 0.14; y = 0.10
        case .topTrailing: x = 0.86; y = 0.10
        case .bottomLeading: x = 0.14; y = 0.90
        case .bottomTrailing: x = 0.86; y = 0.90
        }
        return CGPoint(x: x, y: y)
    }

    static var size: Size {
        get { Size(rawValue: UserDefaults.standard.string(forKey: sizeKey) ?? "") ?? .regular }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: sizeKey) }
    }

    static var fields: Set<Field> {
        get {
            guard let raw = UserDefaults.standard.array(forKey: fieldsKey) as? [String], !raw.isEmpty else {
                return [.soc, .range, .voltage, .current, .power]
            }
            var result = Set(raw.compactMap(Field.init(rawValue:)))
            var migrated = false
            // 一次性迁移：压差字段上线后自动并入已有配置（老用户不用手动勾选）
            if !raw.contains(Field.diff.rawValue),
               !UserDefaults.standard.bool(forKey: diffMigratedKey) {
                result.insert(.diff)
                UserDefaults.standard.set(true, forKey: diffMigratedKey)
                migrated = true
            }
            // 一次性迁移：续航字段上线后自动并入已有配置（样本不足自动回落官方续航）
            if !raw.contains(Field.range.rawValue),
               !UserDefaults.standard.bool(forKey: rangeMigratedKey) {
                result.insert(.range)
                UserDefaults.standard.set(true, forKey: rangeMigratedKey)
                migrated = true
            }
            if migrated {
                UserDefaults.standard.set(result.map(\.rawValue).sorted(), forKey: fieldsKey)
            }
            return result
        }
        set {
            UserDefaults.standard.set(newValue.map(\.rawValue).sorted(), forKey: fieldsKey)
        }
    }

    static func isOn(_ field: Field) -> Bool { fields.contains(field) }

    static func toggle(_ field: Field) {
        var next = fields
        if next.contains(field) {
            guard next.count > 1 else { return }
            next.remove(field)
        } else {
            next.insert(field)
        }
        fields = next
    }
}
