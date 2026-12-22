import SwiftUI
import UIKit

enum MainTab: String, CaseIterable, Identifiable {
    case vehicle
    case device
    case mirror
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .vehicle: return "车辆"
        case .device: return "设备"
        case .mirror: return "CarPlay"
        case .settings: return "我的"
        }
    }

    /// 仅使用系统确认存在的 SF Symbol；`bluetooth` / `carplay.fill` 无效会导致空白图标。
    /// mirror 用投屏图标（airplayvideo，SF Symbols 1 起存在，无 fill 变体）
    var icon: String {
        switch self {
        case .vehicle: return "bolt.car"
        case .device: return "antenna.radiowaves.left.and.right"
        case .mirror: return "airplayvideo"
        case .settings: return "person"
        }
    }
}

/// 主标签栏：车辆 / 设备 / CarPlay / 我的四页横滑容器，二级详情页推入时隐藏 Tab 栏。
struct MainTabView: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(CloudBoxConfig.enabledKey) private var cloudBoxEnabled = false
    @State private var tab: MainTab = .vehicle
    /// 设备详情页已推入：隐藏 Tab 栏，把边缘手势还给系统返回
    @State private var detailActive = false
    @State private var vehicleMapDetailActive = false
    @State private var settingsMounted = false

    private var needsRemoteLink: Bool {
        cloudBoxEnabled && (tab == .device || tab == .settings)
    }

    var body: some View {
        root
            .environment(\.activeMainTab, tab)
            .environment(\.selectMainTab, SelectMainTabAction { tab = $0 })
            .onPreferenceChange(DeviceDetailActiveKey.self) { detailActive = $0 }
            .onPreferenceChange(VehicleMapDetailActiveKey.self) {
                vehicleMapDetailActive = $0
                applyStatusBar()
            }
            .sensoryFeedback(.selection, trigger: tab)
            .onAppear(perform: applyStatusBar)
            .onChange(of: tab) { _, newTab in
                applyStatusBar()
                if newTab == .settings { settingsMounted = true }
            }
            .task(id: needsRemoteLink) {
                if needsRemoteLink {
                    try? await Task.sleep(nanoseconds: 280_000_000)
                    guard !Task.isCancelled else { return }
                    CloudBoxStore.shared.ensureConnected()
                } else {
                    CloudBoxStore.shared.disconnect()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, needsRemoteLink { CloudBoxStore.shared.ensureConnected() }
            }
    }

    /// 双轨：iOS 26+ 走系统 TabView（Liquid Glass 液态滑动玻璃）；
    /// iOS 17~25 走自绘玻璃胶囊 LiquidTabBar（滑动拉伸效果，系统在老版本没有玻璃能力）。
    @ViewBuilder
    private var root: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            tabView.tabBarMinimizeBehavior(.never)
        } else {
            legacyRoot
        }
        #else
        legacyRoot
        #endif
    }

    /// 老系统（iOS 17~25）：四页常驻 + 自绘悬浮玻璃胶囊。
    /// detailActive 只在「当前 tab 是设备页」时才隐藏自绘 tab 栏——
    /// preference 是全局的，若不限定 tab 会把设备详情态连坐到其他页（b361 实机教训）。
    private var legacyRoot: some View {
        ZStack(alignment: .bottom) {
            Theme.groupedBackground.ignoresSafeArea()

            ZStack {
                ForEach(MainTab.allCases) { item in
                    pageHost(item)
                        .accessibilityHidden(item != tab)
                }
            }
            .animation(nil, value: tab)

            if !(detailActive && tab == .device) && !(vehicleMapDetailActive && tab == .vehicle) {
                LiquidTabBar(tab: tab) { tab = $0 }
            }
        }
    }

    private var tabView: some View {
        TabView(selection: $tab) {
            pageHost(.vehicle)
                .tabItem { Label(MainTab.vehicle.title, systemImage: MainTab.vehicle.icon) }
                .tag(MainTab.vehicle)
            // 设备详情推入时隐藏系统 tab 栏，把边缘手势还给系统返回。
            // 只挂设备 tab（detailActive 的唯一来源）：其他三页不声明，
            // 避免「详情页直接切 tab → preference 卡 true → 全部页 tab 栏消失」。
            pageHost(.device)
                .toolbar(detailActive ? .hidden : .visible, for: .tabBar)
                .tabItem { Label(MainTab.device.title, systemImage: MainTab.device.icon) }
                .tag(MainTab.device)
            pageHost(.mirror)
                .tabItem { Label(MainTab.mirror.title, systemImage: MainTab.mirror.icon) }
                .tag(MainTab.mirror)
            pageHost(.settings)
                .tabItem { Label(MainTab.settings.title, systemImage: MainTab.settings.icon) }
                .tag(MainTab.settings)
        }
    }

    @ViewBuilder
    private func pageHost(_ item: MainTab) -> some View {
        Group {
            switch item {
            case .vehicle: VehicleView()
            case .device: DeviceTabView()
            case .mirror: MirrorView()
            case .settings:
                if settingsMounted || tab == .settings {
                    SettingsView()
                } else {
                    Color.clear
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.groupedBackground)
        // 残影根治（b361 实机教训）：iOS 26 TabView 缓存离屏 tab 时，页面里的外部 CALayer
        // （LoopingVideoView 的 AVPlayerLayer、CPPreviewView 的 AVSampleBufferDisplayLayer）
        // 不跟随 UIKit 容器隐藏，帧内容会叠到其他页上。SwiftUI opacity 写进宿主 layer 的
        // opacity，CALayer 合成对整棵子树生效（含外部 layer）→ 非当前页整体透明。
        .opacity(tab == item ? 1 : 0)
        .allowsHitTesting(tab == item)
    }

    /// 车辆页顶部是深色主视觉铺到状态栏，图标文字要白色才看得清；
    /// 其余页是浅色底，用系统默认（浅色模式黑字 / 深色模式白字）。
    private func applyStatusBar() {
        UIApplication.shared.statusBarStyle = (tab == .vehicle && !vehicleMapDetailActive) ? .lightContent : .default
    }
}

/// 设备详情推入时由 DeviceTabView 上抛 true：主界面隐藏 Tab 栏
struct DeviceDetailActiveKey: PreferenceKey {
    static var defaultValue: Bool = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

struct VehicleMapDetailActiveKey: PreferenceKey {
    static var defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

/// 老系统（iOS 17~25）底部 Tab：悬浮玻璃胶囊，高亮块在项与项之间滑动。
/// 只用 iOS 17 可用 API（材质/阴影），玻璃效果非液态融合（那是 iOS 26 系统能力）。
private struct LiquidTabBar: View {
    let tab: MainTab
    let onSelect: (MainTab) -> Void

    private var selectedIndex: Int {
        MainTab.allCases.firstIndex(of: tab) ?? 0
    }

    var body: some View {
        tabRow
            .padding(4)
            .background(Capsule(style: .continuous).fill(.ultraThinMaterial))
            .padding(.bottom, 8)
    }

    private var tabRow: some View {
        HStack(spacing: 0) {
            ForEach(MainTab.allCases) { item in
                itemButton(item)
            }
        }
        .background(alignment: .leading) {
            selectionLens
                .frame(width: Self.slot - 8, height: Self.rowHeight - 4)
                .offset(x: CGFloat(selectedIndex) * Self.slot + 4)
                .animation(.easeOut(duration: 0.18), value: selectedIndex)
        }
    }

    /// 高亮块上下左右各留缝：宽度 slot-8、高 rowHeight-4。
    /// 注意 .background(alignment: .leading) 已含垂直居中，offset 不需要再补 y。
    private static let slot: CGFloat = 82
    private static let rowHeight: CGFloat = 50

    private var selectionLens: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color.primary.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.85), lineWidth: 0.8)
            )
            .shadow(color: Color.black.opacity(0.08), radius: 6, y: 2)
    }

    private func itemButton(_ item: MainTab) -> some View {
        let selected = tab == item
        return Button {
            onSelect(item)
        } label: {
            tabLabel(item, selected: selected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? AccessibilityTraits.isSelected : AccessibilityTraits())
        .accessibilityLabel(item.title)
    }

    private func tabLabel(_ item: MainTab, selected: Bool) -> some View {
        VStack(spacing: 2) {
            Image(systemName: item.icon)
                .font(.system(size: 17, weight: .semibold))
                .symbolRenderingMode(.monochrome)
            Text(item.title)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(selected ? Color.primary : Color.secondary)
        .frame(width: Self.slot, height: Self.rowHeight)
        .contentShape(Rectangle())
    }
}

struct SelectMainTabAction {
    let handler: (MainTab) -> Void
    func callAsFunction(_ tab: MainTab) { handler(tab) }
}

private struct SelectMainTabKey: EnvironmentKey {
    static let defaultValue = SelectMainTabAction { _ in }
}

private struct ActiveMainTabKey: EnvironmentKey {
    static let defaultValue: MainTab = .vehicle
}

extension EnvironmentValues {
    var activeMainTab: MainTab {
        get { self[ActiveMainTabKey.self] }
        set { self[ActiveMainTabKey.self] = newValue }
    }

    var selectMainTab: SelectMainTabAction {
        get { self[SelectMainTabKey.self] }
        set { self[SelectMainTabKey.self] = newValue }
    }
}
