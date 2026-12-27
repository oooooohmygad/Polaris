import Foundation
import Combine

/// 仪表与 CarPlay 共用的「投屏目标」选择。
///
/// 需求：两边必须是同一个选择——在仪表里选了极核 6.2 寸，
/// CarPlay 侧也要同步成同一项；「自动适配」也要在两边同样生效。
/// 因此不做两套偏好，只保留这一个持久化来源。
final class InstrumentTargetStore: ObservableObject {
    static let shared = InstrumentTargetStore()

    /// 选择的目标 id；`auto` 表示按仪表上报的尺寸自动适配。
    static let automaticID = "auto"

    @Published private(set) var targetID: String

    private static let key = "polaris.instrument.target"
    /// 旧键：仅用于一次性迁移，之后不再读写
    private static let legacyKey = "mirror.zeeho.model"

    private init() {
        let defaults = UserDefaults.standard
        if let saved = defaults.string(forKey: Self.key) {
            targetID = saved
        } else if let legacy = defaults.string(forKey: Self.legacyKey) {
            // 迁移旧选择，并映射到新 id 空间
            targetID = Self.migratedID(from: legacy)
            defaults.set(targetID, forKey: Self.key)
        } else {
            targetID = Self.automaticID
        }
    }

    var isAutomatic: Bool { targetID == Self.automaticID }

    /// 当前选择对应的显示规格；`auto` 时返回 nil，由调用方按上报尺寸解析。
    var profile: ZeehoMirrorLink.DisplayProfile? {
        guard !isAutomatic else { return nil }
        return Self.profile(for: targetID)
    }

    var displayName: String {
        if isAutomatic { return "自动适配" }
        return InstrumentTargetRegistry.target(id: targetID)?.model
            ?? Self.fallbackName(for: targetID)
    }

    func select(_ id: String) {
        guard id != targetID else { return }
        targetID = id
        UserDefaults.standard.set(id, forKey: Self.key)
    }

    /// 跨模块（如 Tab 3 仪表尺寸选择器通过 `@AppStorage` 直写共享键）后强制从 UserDefaults 同步。
    func reloadFromDefaults() {
        let saved = UserDefaults.standard.string(forKey: Self.key) ?? Self.automaticID
        if saved != targetID {
            targetID = saved
        }
    }

    /// 仪表侧尺寸设置发生变化时调用：把仪表型号映射成共享目标，CarPlay 立即跟随。
    /// 返回值表示是否成功映射（未收录的型号不覆盖用户既有选择）。
    @discardableResult
    func syncFromInstrument(modelID: String) -> Bool {
        guard let mapped = Self.targetID(forInstrumentModel: modelID) else { return false }
        select(mapped)
        return true
    }

    /// 实际生效的目标 id。
    /// 未实现/无自适应能力的一侧（如仪表只能选具体尺寸）由另一侧覆盖：
    /// 若共享选择是「自动适配」，则回退到仪表当前型号对应的目标。
    func effectiveTargetID(instrumentModelID: String?) -> String {
        guard isAutomatic else { return targetID }
        if let instrumentModelID,
           let mapped = Self.targetID(forInstrumentModel: instrumentModelID) {
            return mapped
        }
        return Self.automaticID
    }

    /// 仪表型号 ↔ 注册表目标 id 的映射表。
    static let instrumentModelMap: [String: String] = [
        "zeeho62": "zeeho62",
        "zeeho62New": "zeeho62New",
        "zeehoAE6": "zeehoAE6",
        "zeehoAE3": "zeehoAE3",
        "zeehoSEPlus": "zeehoSEPlus",
        "tailing43": "tailing43",
        "tailing7": "tailing7",
    ]

    static func targetID(forInstrumentModel id: String) -> String? {
        instrumentModelMap[id]
    }

    static func instrumentModelID(forTarget id: String) -> String? {
        instrumentModelMap.first { $0.value == id }?.key
    }

    // MARK: - id 解析

    /// 菜单项：自动适配 + 注册表里全部目标（未实现的也列出，但由界面标注状态）。
    static var menuItems: [(id: String, title: String, subtitle: String, implemented: Bool)] {
        InstrumentDisplayCatalog.allEntries.map {
            ($0.id, $0.title, $0.isAuto ? "按仪表上报尺寸自动适配" : $0.detailText, $0.implemented)
        }
    }

    static func profile(for id: String) -> ZeehoMirrorLink.DisplayProfile? {
        guard let spec = InstrumentDisplayCatalog.mirrorProfile(for: id) else { return nil }
        return ZeehoMirrorLink.DisplayProfile(
            width: spec.width, height: spec.height,
            name: spec.name, gateway: spec.gateway)
    }

    private static func fallbackName(for id: String) -> String {
        if let p = profile(for: id) { return p.name }
        return id
    }

    private static func migratedID(from legacy: String) -> String {
        if legacy == automaticID { return automaticID }
        if profile(for: legacy) != nil { return legacy }
        return automaticID
    }
}


extension Notification.Name {
    /// CarPlay 侧切换了投屏目标，携带 `modelID`，通知仪表尺寸设置同步。
    static let polarisInstrumentTargetSynced = Notification.Name("polaris.instrument.target.synced")
}
