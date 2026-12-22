import Foundation

/// 本机 CarPlay 会话参数及仪表显示设置。
enum CPDisplayConfig {
    /// 在仪表协商的编码画布内约束可视区域。
    enum AspectRatio: String, CaseIterable, Identifiable {
        case dash3215 = "仪表 32:15"
        case r16_9 = "16:9"
        case r16_10 = "16:10"
        case r21_9 = "21:9"
        case r32_9 = "32:9"

        var id: String { rawValue }
        var title: String { self == .dash3215 ? "仪表原比例" : rawValue }
        var ratio: Double {
            switch self {
            case .dash3215: return 32.0 / 15.0
            case .r16_9: return 16.0 / 9.0
            case .r16_10: return 16.0 / 10.0
            case .r21_9: return 21.0 / 9.0
            case .r32_9: return 32.0 / 9.0
            }
        }
    }

    enum FPS: Int, CaseIterable, Identifiable {
        case fps30 = 30
        case fps60 = 60

        var id: Int { rawValue }
        var title: String { "\(rawValue) FPS" }
    }

    /// CarPlay 白天/夜间外观：
    /// 跟随系统 = 识别信息里声明自动模式；白天/夜间 = 会话就绪后发 setNightMode 命令
    enum Appearance: Int, CaseIterable, Identifiable {
        case system = 0
        case light = 1
        case dark = 2

        var id: Int { rawValue }
        var title: String {
            switch self {
            case .system: return "跟随系统"
            case .light: return "白天"
            case .dark: return "夜间"
            }
        }
    }

    /// CarPlay 主屏图标大小 = 声明的屏幕物理宽度（mm 越大图标越小）
    enum IconSize: Int, CaseIterable, Identifiable {
        case large = 125
        case normal = 200
        case small = 250
        case tiny = 300

        var id: Int { rawValue }
        /// 注意：rawValue 是毫米数（125/200/250/300），绝不能当数组下标用
        var title: String {
            switch self {
            case .large: return "大"
            case .normal: return "默认"
            case .small: return "较小"
            case .tiny: return "最小"
            }
        }
    }

    private static func string(_ key: String) -> String? {
        UserDefaults.standard.string(forKey: key)
    }
    private static func setString(_ key: String, _ value: String) {
        UserDefaults.standard.set(value, forKey: key)
    }

    // MARK: 分辨率 / 帧率

    private static let fpsKey = "carplay.fps"
    private static let aspectKey = "carplay.aspect"

    /// 默认使用仪表协商出的宽高比。
    static var aspect: AspectRatio {
        get { AspectRatio(rawValue: string(aspectKey) ?? "") ?? .dash3215 }
        set { setString(aspectKey, newValue.rawValue) }
    }

    static var fps: FPS {
        get { FPS(rawValue: UserDefaults.standard.integer(forKey: fpsKey)) ?? .fps30 }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: fpsKey) }
    }

    /// 本机 CarPlay 会话和手机预览固定用这一档。
    /// 仪表输出尺寸由镜像链路协商。
    static let sessionWidth = 1024
    static let sessionHeight = 480

    /// 声明给 iOS、以及预览触控坐标系。始终是本机会话尺寸。
    static var width: Int { sessionWidth }
    static var height: Int { sessionHeight }

    /// 帧率规整（CarPlay 要求 30–60 步进 5，四舍五入）
    static var sanitizedFPS: Int {
        let clamped = min(60, max(30, fps.rawValue))
        return ((clamped - 30) + 2) / 5 * 5 + 30
    }

    // MARK: 外观

    private static let appearanceKey = "carplay.appearance"
    static var appearance: Appearance {
        get { Appearance(rawValue: UserDefaults.standard.integer(forKey: appearanceKey)) ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: appearanceKey) }
    }

    // MARK: 图标大小（屏幕物理宽度 mm）

    private static let iconSizeKey = "carplay.iconSizeMM"
    static var iconSize: IconSize {
        get { IconSize(rawValue: UserDefaults.standard.integer(forKey: iconSizeKey)) ?? .normal }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: iconSizeKey) }
    }
    static var widthPhysicalMM: Int { iconSize.rawValue }

    // MARK: 后台自动画中画

    private static let autoPiPKey = "carplay.autoPiP.background"
    /// 投屏中离开 App（回桌面/切后台）时自动弹画中画悬浮窗。默认关。
    static var autoPiPOnBackground: Bool {
        get { UserDefaults.standard.bool(forKey: autoPiPKey) }
        set { UserDefaults.standard.set(newValue, forKey: autoPiPKey) }
    }

    // MARK: 极核仪表投屏参数

    /// 帧率档位与自动码率：
    /// 25/30/45/50/60 → 2.5/3/4.5/5/6 Mbps
    enum ZeehoFPS: Int, CaseIterable, Identifiable {
        case fps25 = 25
        case fps30 = 30
        case fps45 = 45
        case fps50 = 50
        case fps60 = 60

        var id: Int { rawValue }
        var title: String { "\(rawValue) FPS" }
        /// 自动码率 = 2.5Mbps × fps/25
        var autoBitrate: Int { 2_500_000 * rawValue / 25 }
    }

    enum ZeehoBitrate: Int, CaseIterable, Identifiable {
        case auto = 0
        case m6 = 6
        case m8 = 8
        case m12 = 12
        case m15 = 15
        case m18 = 18
        case m24 = 24
        case m30 = 30

        var id: Int { rawValue }
        var title: String { self == .auto ? "自动（随帧率）" : "\(rawValue) Mbit/s" }
        var bitsPerSecond: Int? { self == .auto ? nil : rawValue * 1_000_000 }
    }

    enum ZeehoProfile: Int, CaseIterable, Identifiable {
        case baseline = 0
        case main = 1

        var id: Int { rawValue }
        var title: String { self == .baseline ? "Baseline（兼容）" : "Main（更清晰）" }
    }

    private static let zeehoFPSKey = "zeeho.fps"
    private static let zeehoBitrateKey = "zeeho.bitrate"
    private static let zeehoProfileKey = "zeeho.encodeProfile"

    static var zeehoFPS: ZeehoFPS {
        get { ZeehoFPS(rawValue: UserDefaults.standard.integer(forKey: zeehoFPSKey)) ?? .fps25 }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: zeehoFPSKey) }
    }
    static var zeehoBitrate: ZeehoBitrate {
        get {
            // 默认自动（2.5Mbps × 帧率/25），手动档供拉高
            if UserDefaults.standard.object(forKey: zeehoBitrateKey) == nil { return .auto }
            return ZeehoBitrate(rawValue: UserDefaults.standard.integer(forKey: zeehoBitrateKey)) ?? .auto
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: zeehoBitrateKey) }
    }
    static var zeehoProfile: ZeehoProfile {
        get { ZeehoProfile(rawValue: UserDefaults.standard.integer(forKey: zeehoProfileKey)) ?? .baseline }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: zeehoProfileKey) }
    }

    /// 极核转码器实际使用的码率（bit/s）：固定档优先，否则随帧率自动（默认 1024×480 尺寸口径）
    static var zeehoEffectiveBitrate: Int {
        zeehoBitrate.bitsPerSecond ?? zeehoFPS.autoBitrate
    }

    /// 自动码率：像素量 × 帧率 × 0.2bpp，下限 1.5M、上限 15M（与分辨率挂钩；
    /// 老公式按帧率定值，1600×770 高分仪表画质被卡死）。手动档不走这里。
    static func zeehoAutoBitrate(width: Int, height: Int, fps: Int) -> Int {
        let pixels = max(1, width) * max(1, height)
        let target = pixels * max(1, fps) / 5   // 0.2bpp
        return min(max(target, 1_500_000), 15_000_000)
    }
}
