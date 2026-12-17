import SwiftUI
import UIKit

/// Domain-specific colors for ride data-viz, instrument overlays, 3D stage and lamp presets.
/// These are NOT app chrome tokens (use AppleProColors / AppleProPalette for those). They are
/// pinned to existing visuals and grouped here so views never embed raw color literals.
/// Naming follows the literal hex value to make the migration mechanical and reviewable;
/// future visual work may replace individual entries with semantic names.
enum DomainColor {
    static let c060B10 = AppleProColors.rgb(0x060B10)
    static let c080E18 = AppleProColors.rgb(0x080E18)
    static let c081018 = AppleProColors.rgb(0x081018)
    static let c0A0A0C = AppleProColors.rgb(0x0A0A0C)
    static let c0B1220 = AppleProColors.rgb(0x0B1220)
    static let c0B1A16 = AppleProColors.rgb(0x0B1A16)
    static let c0B84FF = AppleProColors.rgb(0x0B84FF)
    static let c0EA5E9 = AppleProColors.rgb(0x0EA5E9)
    static let c0F9D77 = AppleProColors.rgb(0x0F9D77)
    static let c102A38 = AppleProColors.rgb(0x102A38)
    static let c121826 = AppleProColors.rgb(0x121826)
    static let c122236 = AppleProColors.rgb(0x122236)
    static let c1B1F27 = AppleProColors.rgb(0x1B1F27)
    static let c1C1C1E = AppleProColors.rgb(0x1C1C1E)
    static let c1C2740 = AppleProColors.rgb(0x1C2740)
    static let c1E4A5A = AppleProColors.rgb(0x1E4A5A)
    static let c22C55E = AppleProColors.rgb(0x22C55E)
    static let c2563EB = AppleProColors.rgb(0x2563EB)
    static let c2C6E63 = AppleProColors.rgb(0x2C6E63)
    static let c2DD4BF = AppleProColors.rgb(0x2DD4BF)
    static let c2F6FD0 = AppleProColors.rgb(0x2F6FD0)
    static let c34D399 = AppleProColors.rgb(0x34D399)
    static let c38BDF8 = AppleProColors.rgb(0x38BDF8)
    static let c3B82F6 = AppleProColors.rgb(0x3B82F6)
    static let c3B9BFF = AppleProColors.rgb(0x3B9BFF)
    static let c3D7DFF = AppleProColors.rgb(0x3D7DFF)
    static let c4D9BFF = AppleProColors.rgb(0x4D9BFF)
    static let c5B8CFF = AppleProColors.rgb(0x5B8CFF)
    static let c6FA8FF = AppleProColors.rgb(0x6FA8FF)
    static let c86EFAC = AppleProColors.rgb(0x86EFAC)
    static let c8FA8C4 = AppleProColors.rgb(0x8FA8C4)
    static let c8FC4FF = AppleProColors.rgb(0x8FC4FF)
    static let cB8B8C0 = AppleProColors.rgb(0xB8B8C0)
    static let cBAE6FD = AppleProColors.rgb(0xBAE6FD)
    static let cBFD4F2 = AppleProColors.rgb(0xBFD4F2)
    static let cD5DFEA = AppleProColors.rgb(0xD5DFEA)
    static let cDCE3EC = AppleProColors.rgb(0xDCE3EC)
    static let cE8EEF5 = AppleProColors.rgb(0xE8EEF5)
    static let cE9EDF3 = AppleProColors.rgb(0xE9EDF3)
    static let cEEF2F6 = AppleProColors.rgb(0xEEF2F6)
    static let cEF4444 = AppleProColors.rgb(0xEF4444)
    static let cF2730C = AppleProColors.rgb(0xF2730C)
    static let cF2F3F5 = AppleProColors.rgb(0xF2F3F5)
    static let cF3F5F8 = AppleProColors.rgb(0xF3F5F8)
    static let cF4F6F9 = AppleProColors.rgb(0xF4F6F9)
    static let cF59E0B = AppleProColors.rgb(0xF59E0B)
    static let cF97316 = AppleProColors.rgb(0xF97316)
    static let cFB923C = AppleProColors.rgb(0xFB923C)
    static let cFDBA74 = AppleProColors.rgb(0xFDBA74)
    static let cFF3B64 = AppleProColors.rgb(0xFF3B64)
    static let cFF5A5A = AppleProColors.rgb(0xFF5A5A)
    static let cFFE7C8 = AppleProColors.rgb(0xFFE7C8)

    // Dynamic / device-derived colors (RGB triples returned by hardware or computed HSV presets).
    /// Dynamic hex values supplied by vehicle/theme services (not design tokens).
    static func dynamicHex(_ value: UInt32) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 0xFF) / 255,
              green: Double((value >> 8) & 0xFF) / 255,
              blue: Double(value & 0xFF) / 255, opacity: 1)
    }

    static func color(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1) -> Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    static func uiColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1) -> UIColor {
        UIColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    static func uiColor(white: CGFloat, alpha: CGFloat = 1) -> UIColor {
        UIColor(white: white, alpha: alpha)
    }
}
