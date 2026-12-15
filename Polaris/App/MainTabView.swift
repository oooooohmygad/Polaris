import SwiftUI
import UIKit

// A plain host-only XcodeGen project is not the integrated application.
#if !POLARIS_FULL_RUNTIME && !POLARIS_REGRESSION_BUILD
#error("Generate the full Polaris runtime with PolarisIntegration/prepare_full_runtime.py. Legacy host/preview builds require explicit regression mode.")
#endif
#if POLARIS_FULL_RUNTIME && POLARIS_REGRESSION_BUILD
#error("Full runtime and legacy regression modes must not be combined.")
#endif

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
        case .mirror: return "仪表"
        case .settings: return "我的"
        }
    }

    /// 仅使用系统确认存在的 SF Symbol；`bluetooth` / `carplay.fill` 无效会导致空白图标。
    /// Keep mirror's raw value for existing lifecycle observers; UI label is 仪表.
    var icon: String { PolarisMainTabIconCatalog.normal(for: self) }

    var selectedIcon: String { PolarisMainTabIconCatalog.selected(for: self) }
}

struct MainTabView: View {
    @State private var tab: MainTab = .vehicle
    #if POLARIS_FULL_RUNTIME
    // The standalone runtime used to initialize on app launch. Keep that
    // behavior for an already-paired vehicle with explicitly enabled auto-cast,
    // without starting a new unconfigured user's BLE/GPS runtime on login.
    @StateObject private var sharedInstrumentRuntime = SharedInstrumentDeviceRuntime()
    @State private var instrumentMounted = UserDefaults.standard.bool(forKey: "polaris.instrument.hasUsed")
        || ProjectionResumePolicy.loadIntent(for: .nativeDashboard) != nil
        || (UserDefaults.standard.bool(forKey: "nd_has_ever_connected_ble")
            && UserDefaults.standard.bool(forKey: "nd_auto_cast_on_dash_wifi"))
    #endif
    /// 设备详情页已推入：隐藏 Tab 栏，把边缘手势还给系统返回
    @State private var detailActive = false
    /// 「我的」页挂载开关：车辆/设备/CarPlay 三页由 TabView 缓存（首次进入构建、之后不卸不重载），
    /// 「我的」切走后延迟卸载、切回时重新挂载（积分/资料每次进入都是新的）
    @State private var settingsMounted = false
    @State private var settingsUnloadTask: Task<Void, Never>?

    var body: some View {
        root
            #if POLARIS_FULL_RUNTIME
            .environmentObject(sharedInstrumentRuntime)
            .task { await sharedInstrumentRuntime.pump() }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("Polaris.host.didLogout"))) { _ in
                sharedInstrumentRuntime.shutdown()
            }
            #endif
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("Polaris.host.openInstrumentThemes"))) { _ in
                #if POLARIS_FULL_RUNTIME
                instrumentMounted = true
                #endif
                tab = .mirror
            }
            .environment(\.activeMainTab, tab)
            .onPreferenceChange(DeviceDetailActiveKey.self) { detailActive = $0 }
            .sensoryFeedback(.selection, trigger: tab)
            .onAppear(perform: applyStatusBar)
            .onChange(of: tab) { _, newTab in
                applyStatusBar()
                #if POLARIS_FULL_RUNTIME
                if newTab == .mirror { instrumentMounted = true }
                #endif
                if newTab == .settings {
                    settingsUnloadTask?.cancel()
                    settingsUnloadTask = nil
                    settingsMounted = true
                } else if settingsMounted {
                    settingsUnloadTask?.cancel()
                    settingsUnloadTask = Task {
                        try? await Task.sleep(nanoseconds: 700_000_000)
                        guard !Task.isCancelled else { return }
                        settingsMounted = false
                    }
                }
            }
    }

    // Use a consistent Bento navigation across supported iOS versions.
    // Keep the original cached page hosts, visibility and device detail behavior.
    private var root: some View { legacyRoot }

    /// 四页常驻 + Color Bento 悬浮胶囊。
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

            if !(detailActive && tab == .device) {
                BentoMainTabBar(tab: tab) { tab = $0 }
            }
        }
    }

    @ViewBuilder
    private func pageHost(_ item: MainTab) -> some View {
        Group {
            switch item {
            case .vehicle: VehicleView()
            case .device: DeviceTabView()
            case .mirror:
                #if POLARIS_FULL_RUNTIME
                FullInstrumentTabHost(
                    instrumentMounted: instrumentMounted || tab == .mirror,
                    onRevealCarPlay: { tab = .mirror }
                )
                #else
                DashboardEntryView()
                #endif
            case .settings:
                // 「我的」切走才卸掉（卸载时机见 onChange(of: tab)），其余三页 TabView 缓存常驻
                if settingsMounted {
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
        UIApplication.shared.statusBarStyle = (tab == .vehicle) ? .lightContent : .default
    }
}

/// 设备详情推入时由 DeviceTabView 上抛 true：主界面隐藏 Tab 栏
struct DeviceDetailActiveKey: PreferenceKey {
    static var defaultValue: Bool = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

private struct ActiveMainTabKey: EnvironmentKey {
    static let defaultValue: MainTab = .vehicle
}

extension EnvironmentValues {
    var activeMainTab: MainTab {
        get { self[ActiveMainTabKey.self] }
        set { self[ActiveMainTabKey.self] = newValue }
    }
}

