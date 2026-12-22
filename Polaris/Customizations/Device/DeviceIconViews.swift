import SwiftUI

/// POLARIS 极光蓝体系下的设备分类主题色：与 AppleProPalette 深浅对比度保持统一。
enum PolarisDeviceStyle {
    /// BMS：极光翡翠绿（与充电/电池健康态语义一致）
    static let bmsTint = AppleProColors.charge
    /// LED 大灯：极光主蓝（POLARIS 核心品牌色）
    static let headlightTint = AppleProColors.action
    /// 充电器：极光琥珀金（与极光蓝互补的能量色）
    static let chargerTint = AppleProColors.warning
    /// 点睛仪表：深海钴蓝（极光蓝深色阶延伸）
    static let dianjingTint = AppleProColors.adaptive(0x2B4ECF, 0x7DA8FF)
    /// 日行灯：冰川青蓝（冷白冰蓝光感）
    static let lampTint = AppleProColors.adaptive(0x0369A1, 0x38BDF8)
    /// 记录仪：钛钢蓝灰（硬件影像冷科技色）
    static let dashcamTint = AppleProColors.adaptive(0x33537D, 0x8FB4DF)
    /// 水冷：液冷深海青（与日行灯/计量模块区分的液冷科技蓝青）
    static let waterCoolerTint = AppleProColors.adaptive(0x0284C7, 0x38BDF8)
    /// 计量模块：极光青绿（与 BMS 清晰区分的冷青色阶）
    static let meterGroupTint = AppleProColors.adaptive(0x0D746D, 0x4ED4C8)
    /// 控制器：极速电光蓝（呼应 Kinetic P 渐变终色 #1D4ED8）
    static let controllerTint = AppleProColors.adaptive(0x1D4ED8, 0x6BB6FF)

    static func tint(for kind: DeviceKind) -> Color {
        switch kind {
        case .bms: return bmsTint
        case .shilanLight: return headlightTint
        case .charger, .chargerBenfu: return chargerTint
        case .dianjingMeter: return dianjingTint
        case .lamp: return lampTint
        case .dashcam: return dashcamTint
        case .waterCooler: return waterCoolerTint
        case .meterZX, .meterBlueBabe, .meterDL, .meterLuXing, .meterSuniu: return meterGroupTint
        }
    }
}

/// 统一的 POLARIS 极光玻璃质感设备图标徽章（设备列表、扫描页、控制器与电池入口共用）。
struct PolarisDeviceBadge: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 46
    var iconSize: CGFloat = 20
    var cornerRadius: CGFloat = BentoTokens.controlRadius
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let topOpacity = scheme == .dark ? 0.26 : 0.16
        let bottomOpacity = scheme == .dark ? 0.10 : 0.06
        let strokeOpacity = scheme == .dark ? 0.30 : 0.20

        Image(systemName: symbol)
            .font(.system(size: iconSize, weight: .semibold))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(
                LinearGradient(
                    colors: [tint.opacity(topOpacity), tint.opacity(bottomOpacity)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(tint.opacity(strokeOpacity), lineWidth: 0.75)
            }
            .accessibilityHidden(true)
    }
}

/// Unified native SF Symbols treatment; the existing device catalog owns icon identity.
struct PolarisDeviceCardIcon: View {
    let kind: DeviceKind
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let tint = PolarisDeviceStyle.tint(for: kind)
        let topOpacity = scheme == .dark ? 0.26 : 0.16
        let bottomOpacity = scheme == .dark ? 0.10 : 0.06
        let strokeOpacity = scheme == .dark ? 0.30 : 0.20

        Image(systemName: kind.icon)
            .font(.system(size: 20, weight: .semibold))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(tint)
            .frame(width: 46, height: 46)
            .background(
                LinearGradient(
                    colors: [tint.opacity(topOpacity), tint.opacity(bottomOpacity)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: BentoTokens.controlRadius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: BentoTokens.controlRadius, style: .continuous)
                    .strokeBorder(tint.opacity(strokeOpacity), lineWidth: 0.75)
            }
            .accessibilityHidden(true)
    }
}
