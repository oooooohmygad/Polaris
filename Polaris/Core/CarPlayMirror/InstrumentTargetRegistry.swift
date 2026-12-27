import Foundation

/// 摩托车仪表目标注册表。
///
/// 说明：本表只描述「投到哪块屏、多大、多少帧」这类**规格**，
/// 不包含任何第三方项目的代码。协议实现仍由各自链路各自负责。
///
/// 现有可投目标分两类：
/// - `.pxc`：与极核同族的 PXC 会话（手机监听 10922/10921/10920，探测 10930）
/// - `.reverseTCP`：仪表反向连回手机（台铃 7 寸等）
/// - `.declared`：尚未实现协议，仅登记规格，待实车抓包后补协议
enum InstrumentTargetRegistry {
    enum Transport: String {
        case pxc
        case niuTCP
        case reverseTCP
        case declared

        var title: String {
            switch self {
            case .pxc: return "PXC"
            case .niuTCP: return "小牛 TCP"
            case .reverseTCP: return "反向 TCP"
            case .declared: return "待适配"
            }
        }
    }

    enum Codec: String {
        case h264
        case jpeg

        var title: String { self == .h264 ? "H.264" : "JPEG" }
    }

    struct Target: Identifiable {
        let id: String
        let brand: String
        let model: String
        let width: Int
        let height: Int
        let fps: Int
        let codec: Codec
        let transport: Transport
        let defaultIP: String
        /// 是否已具备可用协议实现；false 表示只登记规格
        let implemented: Bool
        let note: String

        var sizeText: String { "\(width)×\(height) @\(fps)fps" }
    }

    /// 已接入或已登记的目标。
    static let targets: [Target] = [
        // —— 极核（已实现）——
        Target(id: "zeeho62", brand: "极核", model: "6.2 寸", width: 1024, height: 480,
               fps: 30, codec: .h264, transport: .pxc, defaultIP: "192.168.0.1",
               implemented: true, note: "原厂 6.2 寸面板"),
        Target(id: "zeehoAE6", brand: "极核", model: "AE6", width: 1024, height: 484,
               fps: 30, codec: .h264, transport: .pxc, defaultIP: "192.168.0.1",
               implemented: true, note: "AE6 原生高度"),
        Target(id: "zeehoAE3", brand: "极核", model: "AE3 5 寸", width: 1600, height: 770,
               fps: 30, codec: .h264, transport: .pxc, defaultIP: "192.168.49.1",
               implemented: true, note: "AE3 / SE+ 同规格"),

        // —— 小牛（TCP 11119 H.264 推流，已接入协议与预设）——
        Target(id: "niuNXTHyper2024", brand: "小牛", model: "NXT Hyper 2024 5 寸", width: 800, height: 260,
               fps: 60, codec: .h264, transport: .niuTCP, defaultIP: "192.168.1.1",
               implemented: true, note: "标准倒计数 + CRC16（iPhone 仪表 Wi-Fi 已验证出图）"),
        Target(id: "niuNXWindPro2026", brand: "小牛", model: "NX 风速 Pro 2026 5 寸", width: 800, height: 480,
               fps: 60, codec: .h264, transport: .niuTCP, defaultIP: "192.168.1.1",
               implemented: true, note: "兼容启动 05/09→05/07 + 00 00 校验"),
        Target(id: "niuNXHyper2024", brand: "小牛", model: "NX Hyper 2024 5 寸", width: 800, height: 480,
               fps: 60, codec: .h264, transport: .niuTCP, defaultIP: "192.168.1.1",
               implemented: true, note: "标准倒计数 + CRC16"),
        Target(id: "niuNXPro2025", brand: "小牛", model: "NX Pro 2025 5 寸", width: 800, height: 336,
               fps: 60, codec: .h264, transport: .niuTCP, defaultIP: "192.168.1.1",
               implemented: true, note: "时间戳＋倒计数 + CRC16"),
        Target(id: "niuFXPro2025", brand: "小牛", model: "FX Pro 2025 5 寸", width: 800, height: 336,
               fps: 60, codec: .h264, transport: .niuTCP, defaultIP: "192.168.1.1",
               implemented: true, note: "时间戳＋倒计数 + CRC16"),
        Target(id: "niuNXTUltra2025", brand: "小牛", model: "NXT Ultra 2025 5 寸", width: 800, height: 336,
               fps: 60, codec: .h264, transport: .niuTCP, defaultIP: "192.168.1.1",
               implemented: true, note: "时间戳＋倒计数 + CRC16"),
        Target(id: "niuFXTUltra2025", brand: "小牛", model: "FXT Ultra 2025 5 寸", width: 800, height: 336,
               fps: 60, codec: .h264, transport: .niuTCP, defaultIP: "192.168.1.1",
               implemented: true, note: "时间戳＋倒计数 + CRC16"),
        Target(id: "niuU3Pro2026", brand: "小牛", model: "U3 Pro 2026 4.3 寸", width: 480, height: 192,
               fps: 60, codec: .h264, transport: .niuTCP, defaultIP: "192.168.1.1",
               implemented: true, note: "时间戳＋倒计数 + CRC16"),

        // —— 台铃 ——
        Target(id: "tailing43", brand: "台铃", model: "4.3 寸 TL-DASH-V2", width: 480, height: 272,
               fps: 20, codec: .jpeg, transport: .pxc, defaultIP: "192.168.4.1",
               implemented: false, note: "PXC 会话已通，JPEG 出帧待接"),
        Target(id: "tailing7", brand: "台铃", model: "7 寸", width: 1024, height: 600,
               fps: 25, codec: .h264, transport: .reverseTCP, defaultIP: "192.168.4.1",
               implemented: false, note: "仪表反向 TCP 17818/15457/15456，待接"),

        // —— 摩托车（仅登记规格，待实车抓包补协议）——
        Target(id: "cfmoto800MTX", brand: "春风", model: "800MT-X", width: 1024, height: 515,
               fps: 30, codec: .h264, transport: .declared, defaultIP: "192.168.4.1",
               implemented: false, note: "手机监听 10920/10921/10922，仪表回连"),
        Target(id: "cfmoto5", brand: "春风", model: "5 寸", width: 800, height: 386,
               fps: 25, codec: .h264, transport: .declared, defaultIP: "192.168.4.1",
               implemented: false, note: "同上"),
        Target(id: "kove800X", brand: "凯越", model: "800X 硬汉", width: 1280, height: 640,
               fps: 30, codec: .h264, transport: .declared, defaultIP: "192.168.4.1",
               implemented: false, note: "EYLink TCP 11111/11113"),
        Target(id: "hondaNS150GX", brand: "本田", model: "NS150GX", width: 1600, height: 700,
               fps: 24, codec: .h264, transport: .declared, defaultIP: "192.168.4.1",
               implemented: false, note: "热点 DIRECT-* 前缀"),
        Target(id: "zontesRT150E", brand: "赛科龙", model: "RT150E 5 寸竖屏", width: 480, height: 720,
               fps: 24, codec: .h264, transport: .declared, defaultIP: "192.168.4.1",
               implemented: false, note: "竖屏面板"),
        Target(id: "zontes150D", brand: "升仕", model: "150D", width: 800, height: 480,
               fps: 30, codec: .h264, transport: .declared, defaultIP: "192.168.4.1",
               implemented: false, note: "待抓包"),
    ]

    static func target(id: String) -> Target? {
        targets.first { $0.id == id }
    }

    /// 已实现的目标才允许真正发起投屏。
    static var implementedTargets: [Target] {
        targets.filter(\.implemented)
    }

    /// 「我的 → 仪表」里展示的分组：按品牌聚合，未实现的目标也会列出并标注状态。
    static var groupedByBrand: [(brand: String, items: [Target])] {
        var order: [String] = []
        var buckets: [String: [Target]] = [:]
        for t in targets {
            if buckets[t.brand] == nil { order.append(t.brand) }
            buckets[t.brand, default: []].append(t)
        }
        return order.map { ($0, buckets[$0] ?? []) }
    }
}
