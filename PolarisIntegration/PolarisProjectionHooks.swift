// Polaris host boundary. No transport or vehicle protocol implementation.
#if os(iOS)
import CoreVideo
import Foundation

/// Called by the original MainActor controller, at its existing start/stop
/// boundaries. Each successful acquisition returns its own exact release action.
@MainActor
public struct PolarisProjectionHooks {
    public let acquire: () -> (() -> Void)?
    /// -1 = 未知（地库无网/未登录），0 = 车辆已关机（已锁车），1 = 车辆已开机（已解锁）
    public let vehiclePowerState: () -> Int
    /// 单调递增的「关机(0) → 开机(1)」沿计数器：仅在权威详情接口确认真正重新开机时递增，供投屏后台无感重启
    public let vehiclePowerEpoch: () -> UInt64
    public let refreshVehiclePowerState: () -> Void
    /// 纯 TCP 端口探活（例如 10930）：不发送协议握手包，仅判断仪表投屏服务是否已监听
    public let probeDashboardPort: (String, UInt16) async -> Bool
    /// 持久化原生仪表待续投意图（跨后台挂起/重启保留，4 小时有效）
    public let saveNativeResumeIntent: (String, String) -> Void
    public let loadNativeResumeIntent: () -> (subnet: String, dashboardIP: String)?
    public let clearNativeResumeIntent: () -> Void
    /// 宿主侧是否仍有活跃后台音频保活（CarPlay / 充电灵动岛），用于避免跨模块误调 setActive(false)
    public let isHostAudioActive: @Sendable () -> Bool
    /// 宿主侧全软件诊断元数据（车辆电源态、CarPlay、宿主蓝牙保护板、音频保活、会话锁），拼入导出的 Polaris-Log 报告头
    public let hostDiagnosticMetadata: () -> [(String, String)]
    /// 小牛 TCP 11119 原生仪表投屏直通钩子（复用宿主 NiuMirrorLink + NiuH264Encoder）
    public let niuStart: (_ targetID: String, _ targetIP: String, _ fps: Int, _ onLog: @escaping @Sendable (String) -> Void, _ onStatus: @escaping @Sendable (String) -> Void, _ onFailed: @escaping @Sendable (String) -> Void) -> Bool
    public let niuSubmitFrame: @Sendable (CVPixelBuffer) -> Void
    public let niuStop: () -> Void
    public let niuStatus: @Sendable () -> String
    public init(
        acquire: @escaping () -> (() -> Void)?,
        vehiclePowerState: @escaping () -> Int = { -1 },
        vehiclePowerEpoch: @escaping () -> UInt64 = { 0 },
        refreshVehiclePowerState: @escaping () -> Void = {},
        probeDashboardPort: @escaping (String, UInt16) async -> Bool = { _, _ in true },
        saveNativeResumeIntent: @escaping (String, String) -> Void = { _, _ in },
        loadNativeResumeIntent: @escaping () -> (subnet: String, dashboardIP: String)? = { nil },
        clearNativeResumeIntent: @escaping () -> Void = {},
        isHostAudioActive: @escaping @Sendable () -> Bool = { false },
        hostDiagnosticMetadata: @escaping () -> [(String, String)] = { [] },
        niuStart: @escaping (_ targetID: String, _ targetIP: String, _ fps: Int, _ onLog: @escaping @Sendable (String) -> Void, _ onStatus: @escaping @Sendable (String) -> Void, _ onFailed: @escaping @Sendable (String) -> Void) -> Bool = { _, _, _, _, _, _ in false },
        niuSubmitFrame: @escaping @Sendable (CVPixelBuffer) -> Void = { _ in },
        niuStop: @escaping () -> Void = {},
        niuStatus: @escaping @Sendable () -> String = { "" }
    ) {
        self.acquire = acquire
        self.vehiclePowerState = vehiclePowerState
        self.vehiclePowerEpoch = vehiclePowerEpoch
        self.refreshVehiclePowerState = refreshVehiclePowerState
        self.probeDashboardPort = probeDashboardPort
        self.saveNativeResumeIntent = saveNativeResumeIntent
        self.loadNativeResumeIntent = loadNativeResumeIntent
        self.clearNativeResumeIntent = clearNativeResumeIntent
        self.isHostAudioActive = isHostAudioActive
        self.hostDiagnosticMetadata = hostDiagnosticMetadata
        self.niuStart = niuStart
        self.niuSubmitFrame = niuSubmitFrame
        self.niuStop = niuStop
        self.niuStatus = niuStatus
    }
}
#endif

// 上游把方向控制放在被排除的应用入口 `NinebotDashApp.swift` 里。
// 宿主用自己的入口替代该文件后，运行时会引用到 `OrientationController`，
// 因此在这里提供等价实现，保持上游全屏仪表的方向行为不变。
#if os(iOS)
import UIKit

/// 与上游入口内同名类型保持一致的接口方向枚举（上游使用 UIInterfaceOrientationMask）。
@MainActor
public enum OrientationController {
    /// 上游入口的 AppDelegate 暴露的可变掩码；宿主入口在 supportedInterfaceOrientations 里读取它。
    public static var orientationMask: UIInterfaceOrientationMask = .allButUpsideDown

    public static func lockLandscape() {
        orientationMask = .landscape
        apply(request: .landscapeRight, needsLandscape: true)
    }

    public static func unlockToDefault() {
        orientationMask = .allButUpsideDown
        apply(request: .portrait, needsLandscape: false)
    }

    private static func apply(
        request: UIInterfaceOrientationMask,
        needsLandscape: Bool
    ) {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            // 已经处于目标朝向时不再请求，避免旋转动画抖动
            if windowScene.interfaceOrientation.isLandscape == needsLandscape { continue }
            let prefs = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: request)
            windowScene.requestGeometryUpdate(prefs) { _ in }
        }
    }
}
#endif


#if canImport(NinebotDashCore)
import SwiftUI
import NinebotDashCore

/// 仪表「仪表尺寸」菜单：包内自足实现。
///
/// 运行时库的 `NinebotDashboardModel` 是 enum，只有 5 个 case，无法扩展；
/// 但菜单需要展示自动适配、台铃与摩托车等目标。因此这里内置一份扩展表，
/// 每项记录「显示名称 + 规格说明 + 对应的真实面板型号 + 共享选择 id」。
///
/// 选择结果同时写入 UserDefaults 的共享键（与 CarPlay 侧同一份），
/// 并把渲染面板切到该目标对应的真实型号。
@MainActor
enum PolarisInstrumentMenu {
    /// 共享选择键（与宿主 CarPlay 侧一致）
    static let sharedKey = "polaris.instrument.target"

    struct Item: Identifiable, Hashable {
        let id: String
        let title: String
        let subtitle: String
        /// 对应的真实面板型号 rawValue；空字符串表示「自动适配」
        let baseModelRawValue: String

        var isAuto: Bool { baseModelRawValue.isEmpty }
    }

    struct Group: Identifiable {
        let id: String
        let title: String
        let items: [Item]
    }

    /// 当前选择（读取共享键）
    static var selectedID: String {
        UserDefaults.standard.string(forKey: sharedKey) ?? "auto"
    }

    static func item(for id: String) -> Item? {
        for group in groups {
            if let match = group.items.first(where: { $0.id == id }) {
                return match
            }
        }
        return nil
    }

    static func displayTitle(for id: String, fallback: String) -> String {
        item(for: id)?.title ?? fallback
    }

    static func displaySubtitle(for id: String, fallback: String) -> String {
        item(for: id)?.subtitle ?? fallback
    }

    static func apply(_ item: Item, controller: DashboardController) {
        UserDefaults.standard.set(item.id, forKey: sharedKey)
        guard !item.isAuto,
              let model = NinebotDashboardModel(rawValue: item.baseModelRawValue)
        else { return }
        controller.dashboardModel = model
    }

    static func isSelected(_ item: Item, controller: DashboardController) -> Bool {
        selectedID == item.id
    }

    static func isNiuTarget(_ id: String) -> Bool {
        groups.first(where: { $0.id == "niu" })?.items.contains(where: { $0.id == id }) == true
    }

    static var selectedNiuItem: Item? {
        let current = selectedID
        return groups.first(where: { $0.id == "niu" })?.items.first(where: { $0.id == current })
    }

    // MARK: - 菜单内容（与宿主 InstrumentDisplayCatalog 保持 1:1 分组与 ID 对齐）

    static let groups: [Group] = [
        Group(id: "auto", title: "自动", items: [
            Item(id: "auto", title: "自动适配", subtitle: "按仪表上报尺寸自动适配", baseModelRawValue: "")
        ]),
        Group(id: "ninebot", title: "九号", items: [
            Item(id: "5inch", title: "九号 5 寸", subtitle: "848×480 · 主力推荐", baseModelRawValue: "5inch"),
            Item(id: "4.3inch", title: "九号 4.3 寸（实验）", subtitle: "480×272 · 紧凑小屏", baseModelRawValue: "4.3inch"),
            Item(id: "7inch", title: "九号 7 寸（实验）", subtitle: "1024×600 · 宽幅大屏", baseModelRawValue: "7inch"),
        ]),
        Group(id: "zeeho", title: "极核", items: [
            Item(id: "zeeho6.2inch", title: "极核 6.2 寸（实验）", subtitle: "1024×480 · PXC", baseModelRawValue: "zeeho6.2inch"),
            Item(id: "zeehoae3", title: "极核 AE3 5 寸（实验）", subtitle: "1600×770 · PXC", baseModelRawValue: "zeehoae3"),
            Item(id: "zeehoAE6", title: "极核 AE6", subtitle: "1024×484 · PXC", baseModelRawValue: "zeeho6.2inch"),
            Item(id: "zeehoAE5i", title: "极核 AE5i / AE5i Pro", subtitle: "2048×968 · PXC", baseModelRawValue: "zeeho6.2inch"),
            Item(id: "zeehoAE2Pro", title: "极核 AE2 Pro 5 寸", subtitle: "1600×770 · PXC", baseModelRawValue: "zeehoae3"),
        ]),
        Group(id: "niu", title: "小牛", items: [
            Item(id: "niuNXTHyper2024", title: "小牛 NXT Hyper 2024（5 寸）", subtitle: "800×260 · 小牛 TCP 11119", baseModelRawValue: "5inch"),
            Item(id: "niuNXWindPro2026", title: "小牛 NX 风速 Pro / ABS 2026（5 寸）", subtitle: "800×480 · 小牛 TCP 11119", baseModelRawValue: "5inch"),
            Item(id: "niuNXHyper2024", title: "小牛 NX Hyper 2024（5 寸）", subtitle: "800×480 · 小牛 TCP 11119", baseModelRawValue: "5inch"),
            Item(id: "niuNXPro2025", title: "小牛 NX Pro 2025（5 寸）", subtitle: "800×336 · 小牛 TCP 11119", baseModelRawValue: "5inch"),
            Item(id: "niuFXPro2025", title: "小牛 FX Pro 2025（5 寸）", subtitle: "800×336 · 小牛 TCP 11119", baseModelRawValue: "5inch"),
            Item(id: "niuNXTUltra2025", title: "小牛 NXT Ultra 2025（5 寸）", subtitle: "800×336 · 小牛 TCP 11119", baseModelRawValue: "5inch"),
            Item(id: "niuFXTUltra2025", title: "小牛 FXT Ultra 2025（5 寸）", subtitle: "800×336 · 小牛 TCP 11119", baseModelRawValue: "5inch"),
            Item(id: "niuU3Pro2026", title: "小牛 U3 Pro 2026（4.3 寸）", subtitle: "480×192 · 小牛 TCP 11119", baseModelRawValue: "4.3inch"),
        ]),
        Group(id: "tailing", title: "台铃", items: [
            Item(id: "tailing43", title: "台铃 4.3 寸 TL-DASH-V2", subtitle: "480×272 · PXC", baseModelRawValue: "4.3inch"),
            Item(id: "tailing7", title: "台铃 7 寸", subtitle: "1024×600 · 反向 TCP", baseModelRawValue: "7inch"),
        ]),
        Group(id: "cfmoto", title: "春风", items: [
            Item(id: "cfmoto5", title: "春风 5 寸", subtitle: "800×386 · PXC", baseModelRawValue: "5inch"),
            Item(id: "cfmoto62", title: "春风 6.2 寸", subtitle: "1024×515 · PXC", baseModelRawValue: "zeeho6.2inch"),
            Item(id: "cfmoto800MTX", title: "春风 800MT-X（竖屏）", subtitle: "1024×515 · EasyConn", baseModelRawValue: "zeeho6.2inch"),
            Item(id: "cfmoto700MT", title: "春风 700MT-ADV", subtitle: "1024×515 · EasyConn", baseModelRawValue: "zeeho6.2inch"),
            Item(id: "cfmoto500SR", title: "春风 500SR", subtitle: "800×386 · EasyConn", baseModelRawValue: "5inch"),
        ]),
        Group(id: "kove", title: "凯越", items: [
            Item(id: "kove800XHard", title: "凯越 800X 硬汉", subtitle: "1280×640 · EYLink", baseModelRawValue: "7inch"),
            Item(id: "kove625X", title: "凯越 625X", subtitle: "640×480 · Yunmo", baseModelRawValue: "5inch"),
            Item(id: "kove450RR", title: "凯越 450RR / 450R", subtitle: "640×352 · EYLink", baseModelRawValue: "5inch"),
            Item(id: "kove450RRHighPerf", title: "凯越 450RR 高性能版", subtitle: "800×480 · Erya", baseModelRawValue: "5inch"),
            Item(id: "kove450Rally", title: "凯越 450 Rally", subtitle: "1280×640 · ThinkerRide", baseModelRawValue: "7inch"),
            Item(id: "kove800XTravel24", title: "凯越 800X 旅行版 24 款", subtitle: "600×1024 · Kove24", baseModelRawValue: "7inch"),
            Item(id: "kove650", title: "凯越 650", subtitle: "640×480 · Erya", baseModelRawValue: "5inch"),
            Item(id: "kove800XEasyConn", title: "凯越 800X（EasyConn 档）", subtitle: "448×832 · EasyConn", baseModelRawValue: "7inch"),
        ]),
        Group(id: "honda", title: "本田", items: [
            Item(id: "hondaNS150LA", title: "本田 NS150LA", subtitle: "896×768 · EasyConn", baseModelRawValue: "7inch"),
            Item(id: "hondaNS150GX", title: "本田 NS150GX 25 款", subtitle: "1600×700 · EasyConn", baseModelRawValue: "zeehoae3"),
            Item(id: "hondaNS125LA", title: "本田 NS125LA ABS 5 寸", subtitle: "800×480 · EasyConn", baseModelRawValue: "5inch"),
            Item(id: "hondaNWG150", title: "五羊本田 NWG150", subtitle: "800×480 · PXC", baseModelRawValue: "5inch"),
            Item(id: "hondaNWZ150", title: "五羊本田 NWZ150", subtitle: "1024×600 · EasyConn", baseModelRawValue: "7inch"),
        ]),
        Group(id: "zongshen", title: "赛科龙", items: [
            Item(id: "zongshenRT150E", title: "赛科龙 RT150E 5 寸竖屏", subtitle: "480×720 · PXC", baseModelRawValue: "5inch"),
        ]),
        Group(id: "zxmoto", title: "张雪", items: [
            Item(id: "zxmoto820R", title: "张雪 820R", subtitle: "800×400 · EYLink", baseModelRawValue: "5inch"),
            Item(id: "zxmoto500RR", title: "张雪 500RR 25/26 款", subtitle: "800×400 · EYLink", baseModelRawValue: "5inch"),
        ]),
        Group(id: "qjiang", title: "钱江", items: [
            Item(id: "qjSaisai600RS", title: "钱江 赛 600RS", subtitle: "800×480 · EasyConn", baseModelRawValue: "5inch"),
            Item(id: "qjSRT550", title: "钱江 SRT550", subtitle: "800×480 · EasyConn", baseModelRawValue: "5inch"),
        ]),
        Group(id: "haojue", title: "豪爵", items: [
            Item(id: "sundiroUFR150", title: "豪爵 UFR150 VVL", subtitle: "800×384 · PXC", baseModelRawValue: "5inch"),
        ]),
        Group(id: "voge", title: "无极", items: [
            Item(id: "voge250RR", title: "无极 250RR", subtitle: "800×480 · EasyConn", baseModelRawValue: "5inch"),
            Item(id: "vogeSR150C", title: "无极 SR150C", subtitle: "480×800 · EasyConn", baseModelRawValue: "5inch"),
            Item(id: "vogeDS800X", title: "无极 DS800X", subtitle: "800×480 · EasyConn", baseModelRawValue: "5inch"),
        ]),
        Group(id: "benelli", title: "贝纳利", items: [
            Item(id: "benelli552X", title: "贝纳利 552X", subtitle: "800×480 · EasyConn", baseModelRawValue: "5inch"),
            Item(id: "benelliTRK702", title: "贝纳利 TRK 702 / 702X", subtitle: "800×480 · EasyConn", baseModelRawValue: "5inch"),
        ]),
        Group(id: "zontes", title: "升仕", items: [
            Item(id: "zontes150D", title: "升仕 150D", subtitle: "1280×720 · EasyConn", baseModelRawValue: "7inch"),
            Item(id: "zontes368G", title: "升仕 368E / 368G", subtitle: "1280×720 · EasyConn", baseModelRawValue: "7inch"),
            Item(id: "zontes703RR", title: "升仕 703RR", subtitle: "1280×720 · EasyConn", baseModelRawValue: "7inch"),
            Item(id: "moriniXCape1200", title: "莫里尼 X-Cape 1200", subtitle: "1024×464 · Yunmo", baseModelRawValue: "zeeho6.2inch"),
        ]),
        Group(id: "shouqu", title: "首驱", items: [
            Item(id: "shouqu43", title: "首驱 4.3 寸", subtitle: "960×416 · 首驱 TCP", baseModelRawValue: "4.3inch"),
            Item(id: "shouqu5", title: "首驱 5 寸", subtitle: "800×432 · 首驱 TCP", baseModelRawValue: "5inch"),
            Item(id: "shouqu62", title: "首驱 6.2 寸", subtitle: "1024×512 · 首驱 TCP", baseModelRawValue: "zeeho6.2inch"),
        ]),
    ]
}

/// 独立可滚动的仪表尺寸选择器：遵循 Apple HIG insetGrouped 分组列表与 POLARIS 极光蓝视觉。
@MainActor
struct PolarisInstrumentSizePickerSheet: View {
    let selectedID: String
    let onSelect: (PolarisInstrumentMenu.Item) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var filteredGroups: [PolarisInstrumentMenu.Group] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return PolarisInstrumentMenu.groups }
        return PolarisInstrumentMenu.groups.compactMap { group in
            if group.title.localizedCaseInsensitiveContains(query) {
                return group
            }
            let matched = group.items.filter {
                $0.title.localizedCaseInsensitiveContains(query)
            }
            return matched.isEmpty ? nil : PolarisInstrumentMenu.Group(id: group.id, title: group.title, items: matched)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if filteredGroups.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    List {
                        ForEach(filteredGroups) { group in
                            Section {
                                ForEach(group.items) { item in
                                    let selected = item.id == selectedID
                                    Button {
                                        onSelect(item)
                                        dismiss()
                                    } label: {
                                        HStack(spacing: 12) {
                                            Text(item.title)
                                                .font(.body.weight(selected ? .semibold : .regular))
                                                .foregroundStyle(selected ? DS.accentText : DS.textPrimary)
                                            Spacer(minLength: 8)
                                            if selected {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .font(.system(size: 18, weight: .semibold))
                                                    .foregroundStyle(DS.accent)
                                            }
                                        }
                                        .padding(.vertical, 4)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .listRowBackground(selected ? DS.accent.opacity(0.10) : DS.surface)
                                }
                            } header: {
                                Text(group.title)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(DS.textSecondary)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(DS.bg)
            .navigationTitle("仪表尺寸")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "搜索品牌或车型"
            )
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                        .foregroundStyle(DS.accentText)
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}
#endif
