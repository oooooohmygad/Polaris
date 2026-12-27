import Foundation

/// 统一投屏目标目录：仪表「仪表尺寸」与 CarPlay「输出设置 → 车型」共用这一份。
///
/// 目录 = 「自动适配」+ 基础仪表型号（运行时库的 5 种真实面板）+ 扩展目标
/// （台铃、以及从 CarWithin 车型表整理出的摩托车车机规格）。
///
/// 只登记**规格事实**（分辨率、协议族、端口、默认网关），不含任何第三方代码。
/// `implemented` 表示本项目是否已具备可用的协议实现：未实现的如实标注，
/// 界面上可以选到，但不会假装能出画面。
enum InstrumentDisplayCatalog {
    /// 协议族：决定走哪条会话链路
    enum ProtocolFamily: String {
        case pxc          // 手机监听 10922/10921/10920，探测仪表 10930
        case tailingSeven // 仪表反向 TCP 17818/15457/15456
        case ninebotUDP   // UDP 5012/5013（7 寸走 KCP）
        case niuTCP       // 小牛 Wi-Fi 仪表 H.264 推流 TCP 11119
        case eyLink       // TCP 11111/11113
        case yunmo        // TCP 8200
        case shouqu       // TCP 10710 / 10920
        case thinkerRide  // 蓝牙配对 + Wi-Fi
        case erya
        case kove24
        case easyConn     // EasyConn / Legacy PXC

        var title: String {
            switch self {
            case .pxc: return "PXC"
            case .tailingSeven: return "反向 TCP"
            case .ninebotUDP: return "九号 UDP/KCP"
            case .niuTCP: return "小牛 TCP"
            case .eyLink: return "EYLink"
            case .yunmo: return "Yunmo"
            case .shouqu: return "首驱 TCP"
            case .thinkerRide: return "ThinkerRide"
            case .erya: return "Erya"
            case .kove24: return "Kove24"
            case .easyConn: return "EasyConn"
            }
        }

        var portsText: String {
            switch self {
            case .pxc: return "10922/10921/10920 → 10930"
            case .tailingSeven: return "17818/15457/15456"
            case .ninebotUDP: return "5012/5013"
            case .niuTCP: return "11119"
            case .eyLink: return "11111/11113"
            case .yunmo: return "8200"
            case .shouqu: return "10710 / 10920"
            case .thinkerRide: return "BLE + Wi-Fi"
            case .erya, .kove24, .easyConn: return "—"
            }
        }

        /// 是否可复用本项目已有的 PXC 会话链路
        var reusesExistingPXC: Bool {
            switch self {
            case .pxc, .easyConn: return true
            default: return false
            }
        }
    }

    struct Entry: Identifiable, Hashable {
        let id: String
        let title: String
        let group: String
        let width: Int
        let height: Int
        let fps: Int
        let family: ProtocolFamily
        let gateway: String
        let implemented: Bool
        /// 仪表渲染借用哪个真实面板型号（运行时库只有 5 种）
        let baseModelRawValue: String

        var sizeText: String { "\(width)×\(height) @\(fps)fps" }
        var detailText: String { "\(sizeText) · \(family.title) · \(family.portsText)" }
        var isAuto: Bool { id == Self.automaticID }

        static let automaticID = "auto"
    }

    // MARK: - 自动适配

    private static let autoEntry = Entry(
        id: Entry.automaticID, title: "自动适配", group: "自动",
        width: 0, height: 0, fps: 30, family: .pxc, gateway: "",
        implemented: true, baseModelRawValue: ""
    )

    // MARK: - 基础仪表型号（运行时库真实面板）

    private static let baseEntries: [Entry] = [
        Entry(id: "5inch", title: "九号 5 寸", group: "九号",
              width: 848, height: 480, fps: 30, family: .ninebotUDP,
              gateway: "192.168.1.1", implemented: true, baseModelRawValue: "5inch"),
        Entry(id: "4.3inch", title: "九号 4.3 寸（实验）", group: "九号",
              width: 480, height: 272, fps: 10, family: .ninebotUDP,
              gateway: "192.168.169.1", implemented: true, baseModelRawValue: "4.3inch"),
        Entry(id: "7inch", title: "九号 7 寸（实验）", group: "九号",
              width: 1024, height: 600, fps: 25, family: .ninebotUDP,
              gateway: "192.168.1.1", implemented: true, baseModelRawValue: "7inch"),
        Entry(id: "zeeho6.2inch", title: "极核 6.2 寸（实验）", group: "极核",
              width: 1024, height: 480, fps: 30, family: .pxc,
              gateway: "192.168.0.1", implemented: true, baseModelRawValue: "zeeho6.2inch"),
        Entry(id: "zeehoae3", title: "极核 AE3 5 寸（实验）", group: "极核",
              width: 1600, height: 770, fps: 30, family: .pxc,
              gateway: "192.168.49.1", implemented: true, baseModelRawValue: "zeehoae3"),
        Entry(id: "zeehoAE6", title: "极核 AE6", group: "极核",
              width: 1024, height: 484, fps: 30, family: .pxc,
              gateway: "192.168.0.1", implemented: true, baseModelRawValue: "zeeho6.2inch"),
        Entry(id: "zeehoAE5i", title: "极核 AE5i / AE5i Pro", group: "极核",
              width: 2048, height: 968, fps: 30, family: .pxc,
              gateway: "192.168.0.1", implemented: true, baseModelRawValue: "zeeho6.2inch"),
        Entry(id: "zeehoAE2Pro", title: "极核 AE2 Pro 5 寸", group: "极核",
              width: 1600, height: 770, fps: 30, family: .pxc,
              gateway: "192.168.0.1", implemented: true, baseModelRawValue: "zeehoae3"),
    ]

    // MARK: - 小牛（TCP 11119 H.264 推流，参考 CarWithin #326/#412 与 Carwithin_NIU）

    private static let niuEntries: [Entry] = NiuMirrorProtocol.presets.map { preset in
        Entry(id: preset.id, title: preset.name, group: "小牛",
              width: preset.width, height: preset.height, fps: preset.fps,
              family: .niuTCP, gateway: preset.gateway, implemented: true,
              baseModelRawValue: preset.width <= 480 ? "4.3inch" : "5inch")
    }

    // MARK: - 台铃

    private static let tailingEntries: [Entry] = [
        Entry(id: "tailing43", title: "台铃 4.3 寸 TL-DASH-V2", group: "台铃",
              width: 480, height: 272, fps: 20, family: .pxc,
              gateway: "192.168.1.1", implemented: false, baseModelRawValue: "4.3inch"),
        Entry(id: "tailing7", title: "台铃 7 寸", group: "台铃",
              width: 1024, height: 600, fps: 25, family: .tailingSeven,
              gateway: "192.168.1.1", implemented: false, baseModelRawValue: "7inch"),
    ]

    // MARK: - 摩托车（按 CarWithin 车型表登记的规格事实）

    private static let motorcycleEntries: [Entry] = [
        // 春风
        Entry(id: "cfmoto5", title: "春风 5 寸", group: "春风",
              width: 800, height: 386, fps: 25, family: .pxc,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "5inch"),
        Entry(id: "cfmoto62", title: "春风 6.2 寸", group: "春风",
              width: 1024, height: 515, fps: 30, family: .pxc,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "zeeho6.2inch"),
        Entry(id: "cfmoto800MTX", title: "春风 800MT-X（竖屏）", group: "春风",
              width: 1024, height: 515, fps: 30, family: .easyConn,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "zeeho6.2inch"),
        Entry(id: "cfmoto700MT", title: "春风 700MT-ADV", group: "春风",
              width: 1024, height: 515, fps: 30, family: .easyConn,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "zeeho6.2inch"),
        Entry(id: "cfmoto500SR", title: "春风 500SR", group: "春风",
              width: 800, height: 386, fps: 25, family: .easyConn,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "5inch"),

        // 凯越
        Entry(id: "kove800XHard", title: "凯越 800X 硬汉", group: "凯越",
              width: 1280, height: 640, fps: 30, family: .eyLink,
              gateway: "192.168.13.1", implemented: false, baseModelRawValue: "7inch"),
        Entry(id: "kove625X", title: "凯越 625X", group: "凯越",
              width: 640, height: 480, fps: 10, family: .yunmo,
              gateway: "192.168.4.1", implemented: false, baseModelRawValue: "5inch"),
        Entry(id: "kove450RR", title: "凯越 450RR / 450R", group: "凯越",
              width: 640, height: 352, fps: 30, family: .eyLink,
              gateway: "192.168.13.1", implemented: false, baseModelRawValue: "5inch"),
        Entry(id: "kove450RRHighPerf", title: "凯越 450RR 高性能版", group: "凯越",
              width: 800, height: 480, fps: 30, family: .erya,
              gateway: "192.168.13.1", implemented: false, baseModelRawValue: "5inch"),
        Entry(id: "kove450Rally", title: "凯越 450 Rally", group: "凯越",
              width: 1280, height: 640, fps: 30, family: .thinkerRide,
              gateway: "192.168.13.1", implemented: false, baseModelRawValue: "7inch"),
        Entry(id: "kove800XTravel24", title: "凯越 800X 旅行版 24 款", group: "凯越",
              width: 600, height: 1024, fps: 30, family: .kove24,
              gateway: "192.168.13.1", implemented: false, baseModelRawValue: "7inch"),
        Entry(id: "kove650", title: "凯越 650", group: "凯越",
              width: 640, height: 480, fps: 30, family: .erya,
              gateway: "192.168.13.1", implemented: false, baseModelRawValue: "5inch"),
        Entry(id: "kove800XEasyConn", title: "凯越 800X（EasyConn 档）", group: "凯越",
              width: 448, height: 832, fps: 30, family: .easyConn,
              gateway: "192.168.13.1", implemented: false, baseModelRawValue: "7inch"),

        // 本田 / 五羊本田
        Entry(id: "hondaNS150LA", title: "本田 NS150LA", group: "本田",
              width: 896, height: 768, fps: 30, family: .easyConn,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "7inch"),
        Entry(id: "hondaNS150GX", title: "本田 NS150GX 25 款", group: "本田",
              width: 1600, height: 700, fps: 24, family: .easyConn,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "zeehoae3"),
        Entry(id: "hondaNS125LA", title: "本田 NS125LA ABS 5 寸", group: "本田",
              width: 800, height: 480, fps: 24, family: .easyConn,
              gateway: "192.168.13.1", implemented: false, baseModelRawValue: "5inch"),
        Entry(id: "hondaNWG150", title: "五羊本田 NWG150", group: "本田",
              width: 800, height: 480, fps: 24, family: .pxc,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "5inch"),
        Entry(id: "hondaNWZ150", title: "五羊本田 NWZ150", group: "本田",
              width: 1024, height: 600, fps: 30, family: .easyConn,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "7inch"),

        // 赛科龙（宗申）
        Entry(id: "zongshenRT150E", title: "赛科龙 RT150E 5 寸竖屏", group: "赛科龙",
              width: 480, height: 720, fps: 24, family: .pxc,
              gateway: "192.168.0.1", implemented: false, baseModelRawValue: "5inch"),

        // 张雪
        Entry(id: "zxmoto820R", title: "张雪 820R", group: "张雪",
              width: 800, height: 400, fps: 30, family: .eyLink,
              gateway: "192.168.43.1", implemented: false, baseModelRawValue: "5inch"),
        Entry(id: "zxmoto500RR", title: "张雪 500RR 25/26 款", group: "张雪",
              width: 800, height: 400, fps: 30, family: .eyLink,
              gateway: "192.168.13.1", implemented: false, baseModelRawValue: "5inch"),

        // 钱江
        Entry(id: "qjSaisai600RS", title: "钱江 赛 600RS", group: "钱江",
              width: 800, height: 480, fps: 30, family: .easyConn,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "5inch"),
        Entry(id: "qjSRT550", title: "钱江 SRT550", group: "钱江",
              width: 800, height: 480, fps: 30, family: .easyConn,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "5inch"),

        // 豪爵
        Entry(id: "sundiroUFR150", title: "豪爵 UFR150 VVL", group: "豪爵",
              width: 800, height: 384, fps: 30, family: .pxc,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "5inch"),

        // 无极
        Entry(id: "voge250RR", title: "无极 250RR", group: "无极",
              width: 800, height: 480, fps: 30, family: .easyConn,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "5inch"),
        Entry(id: "vogeSR150C", title: "无极 SR150C", group: "无极",
              width: 480, height: 800, fps: 30, family: .easyConn,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "5inch"),
        Entry(id: "vogeDS800X", title: "无极 DS800X", group: "无极",
              width: 800, height: 480, fps: 30, family: .easyConn,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "5inch"),

        // 贝纳利
        Entry(id: "benelli552X", title: "贝纳利 552X", group: "贝纳利",
              width: 800, height: 480, fps: 30, family: .easyConn,
              gateway: "192.168.0.1", implemented: false, baseModelRawValue: "5inch"),
        Entry(id: "benelliTRK702", title: "贝纳利 TRK 702 / 702X", group: "贝纳利",
              width: 800, height: 480, fps: 30, family: .easyConn,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "5inch"),

        // 升仕 / 莫里尼
        Entry(id: "zontes150D", title: "升仕 150D", group: "升仕",
              width: 1280, height: 720, fps: 30, family: .easyConn,
              gateway: "192.168.13.1", implemented: false, baseModelRawValue: "7inch"),
        Entry(id: "zontes368G", title: "升仕 368E / 368G", group: "升仕",
              width: 1280, height: 720, fps: 30, family: .easyConn,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "7inch"),
        Entry(id: "zontes703RR", title: "升仕 703RR", group: "升仕",
              width: 1280, height: 720, fps: 30, family: .easyConn,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "7inch"),
        Entry(id: "moriniXCape1200", title: "莫里尼 X-Cape 1200", group: "升仕",
              width: 1024, height: 464, fps: 30, family: .yunmo,
              gateway: "192.168.4.1", implemented: false, baseModelRawValue: "zeeho6.2inch"),

        // 首驱
        Entry(id: "shouqu43", title: "首驱 4.3 寸", group: "首驱",
              width: 960, height: 416, fps: 5, family: .shouqu,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "4.3inch"),
        Entry(id: "shouqu5", title: "首驱 5 寸", group: "首驱",
              width: 800, height: 432, fps: 20, family: .shouqu,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "5inch"),
        Entry(id: "shouqu62", title: "首驱 6.2 寸", group: "首驱",
              width: 1024, height: 512, fps: 20, family: .shouqu,
              gateway: "192.168.49.1", implemented: false, baseModelRawValue: "zeeho6.2inch"),
    ]

    static let allEntries: [Entry] = [autoEntry] + baseEntries + niuEntries + tailingEntries + motorcycleEntries

    static func entry(id: String) -> Entry? { allEntries.first { $0.id == id } }

    /// 两个菜单共用：分组顺序与条目顺序一致。
    static var grouped: [(group: String, entries: [Entry])] {
        var order: [String] = []
        var buckets: [String: [Entry]] = [:]
        for e in allEntries {
            if buckets[e.group] == nil { order.append(e.group) }
            buckets[e.group, default: []].append(e)
        }
        // “自动”永远排第一
        order.sort { $0 == "自动" && $1 != "自动" }
        return order.map { ($0, buckets[$0] ?? []) }
    }

    static var baseModelEntries: [Entry] { baseEntries }

    static func baseModelRawValue(for id: String) -> String? {
        guard let e = entry(id: id), !e.isAuto, !e.baseModelRawValue.isEmpty else { return nil }
        return e.baseModelRawValue
    }

    /// 镜像输出规格；自动适配返回 nil（由仪表上报尺寸协商）。
    static func mirrorProfile(for id: String) -> (width: Int, height: Int, fps: Int, name: String, gateway: String)? {
        guard let e = entry(id: id), !e.isAuto, e.width > 0, e.height > 0 else { return nil }
        return (e.width, e.height, e.fps, e.title, e.gateway)
    }

    static var implementedEntries: [Entry] { allEntries.filter(\.implemented) }
}
