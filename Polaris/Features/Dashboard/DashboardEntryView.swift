import SwiftUI
#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// Stage 2 routing host. No fake theme frames or enabled dashboard casting
/// before the authorized native renderer and projection coordinator are integrated.
@MainActor
struct DashboardEntryView: View {
    private enum Section: String, CaseIterable {
        case dashboard = "仪表"
        case themes = "主题"
    }

    @State private var section: Section = .dashboard
    @State private var showingCarPlay = false
    @State private var simulated = false
    @State private var logExpanded = false
    #if canImport(NinebotDashCore) && POLARIS_NATIVE_TRANSPORT && DEBUG
    @StateObject private var bench = NativeBenchProjectionController()
    #endif
    #if canImport(NinebotDashCore)
    @Environment(\.activeMainTab) private var activeTab
    @Environment(\.scenePhase) private var scenePhase
    #endif
    #if canImport(NinebotDashCore)
    @StateObject private var themeStore = NativeThemeStore()
    @ObservedObject private var tripStore = DashboardTripStore.shared
    @State private var confirmTripReset = false
    @State private var showingSettings = false
    #endif

    var body: some View {
        ZStack(alignment: .top) {
            dashboardPage
                .opacity(showingCarPlay ? 0 : 1)
                .allowsHitTesting(!showingCarPlay)
                .accessibilityHidden(showingCarPlay)

            // Never conditionally destroy the original controller merely because
            // the user switches to the dashboard or theme segment.
            VStack(spacing: 0) {
                HStack {
                    Button {
                        showingCarPlay = false
                    } label: {
                        Label("仪表", systemImage: "chevron.left")
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                .padding(.horizontal, BentoTokens.pageInset)
                MirrorView()
            }
            .background(BentoTokens.canvas)
            .opacity(showingCarPlay ? 1 : 0)
            .allowsHitTesting(showingCarPlay)
            .accessibilityHidden(!showingCarPlay)
        }
        .background(BentoTokens.canvas)
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("Polaris.host.openInstrumentThemes"))) { _ in
            showingCarPlay = false
            section = .themes
        }
        #if canImport(NinebotDashCore)
        .sheet(isPresented: $showingSettings) { NativeDashboardSettings(store: themeStore) }
        .onChange(of: scenePhase) { _, value in
            if value != .active { DeviceBLEManager.shared.stopSuniuScan(); DeviceBLEManager.shared.stopSuniu(reason: "离开前台") }
            if value == .background { DashboardSelectedRoute.shared.clear() }
        }
        .onChange(of: activeTab) { _, value in if value != .mirror { DeviceBLEManager.shared.stopSuniuScan(); DeviceBLEManager.shared.stopSuniu(reason: "离开仪表") } }
        .onChange(of: showingCarPlay) { _, value in if value { DeviceBLEManager.shared.stopSuniu(reason: "进入 CarPlay") } }
        .onDisappear { DeviceBLEManager.shared.stopSuniu(reason: "离开仪表") }
        .confirmationDialog("清零 App 行程统计？", isPresented: $confirmTripReset, titleVisibility: .visible) {
            Button("清零本机行程", role: .destructive) { tripStore.reset() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅重置仪表侧手机 GPS 累计里程、移动时间和速度统计，不影响车辆及云端记录。")
        }
        #endif
        #if canImport(NinebotDashCore) && POLARIS_NATIVE_TRANSPORT && DEBUG
        .onChange(of: activeTab) { _, value in if value != .mirror { bench.stop(reason: "离开仪表 Tab") } }
        .onChange(of: scenePhase) { _, value in if value != .active { bench.stop(reason: "离开前台") } }
        .onChange(of: section) { _, value in if value != .dashboard { bench.stop(reason: "切换主题页") } }
        .onChange(of: showingCarPlay) { _, value in if value { bench.stop(reason: "进入 CarPlay") } }
        .onChange(of: showingSettings) { _, value in if value { bench.stop(reason: "打开设置") } }
        .onDisappear { bench.stop(reason: "仪表页面离开") }
        #endif
    }

    private var dashboardPage: some View {
        VStack(spacing: 10) {
            header.padding(.horizontal, BentoTokens.pageInset)
            ScrollView {
                VStack(alignment: .leading, spacing: BentoTokens.spacing) {
                    if section == .dashboard {
                        dashboardHero
                        vehicleGroup
                        toolsGroup
                    } else {
                        #if canImport(NinebotDashCore)
                        if !showingCarPlay && !showingSettings { NativeThemeGallery(store: themeStore) }
                        #else
                        Text("主题引擎尚未启用").foregroundStyle(BentoTokens.secondary)
                        #endif
                    }
                }.padding(.horizontal, BentoTokens.pageInset).padding(.bottom, 8)
            }
            #if canImport(NinebotDashCore) && POLARIS_NATIVE_TRANSPORT && DEBUG
            if section == .dashboard {
                NativeBenchProjectionCard(controller: bench, store: themeStore, simulated: simulated)
                    .padding(.horizontal, BentoTokens.pageInset)
            }
            #endif
        }
        // Reserve the existing floating four-tab navigation, not another navigation bar.
        .padding(.bottom, 76)
    }

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(Section.allCases, id: \.self) { item in
                    Button { section = item } label: {
                        Label(item.rawValue, systemImage: item == .dashboard ? "gauge.with.dots.needle.50percent" : "paintpalette")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(section == item ? AppleProColors.selectionInk : Theme.secondary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(section == item ? AppleProColors.selectionFill : Color.clear, in: Capsule())
                    }.buttonStyle(.plain).accessibilityAddTraits(section == item ? .isSelected : [])
                }
            }.padding(4).background(AppleProColors.surface, in: Capsule())
            #if canImport(NinebotDashCore)
            Button { showingSettings = true } label: {
                Image(systemName: "gearshape").font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(BentoTokens.text).frame(width: 48, height: 48)
                    .background(BentoTokens.surface, in: RoundedRectangle(cornerRadius: 16))
            }.buttonStyle(.plain).accessibilityLabel("设置")
            #endif
        }
    }

    private var dashboardHero: some View {
        VStack(alignment: .leading, spacing: 10) {
            #if canImport(NinebotDashCore)
            if !showingCarPlay, !showingSettings, let theme = themeStore.activeTheme {
                ZStack(alignment: .topLeading) {
                    #if POLARIS_NATIVE_TRANSPORT && DEBUG
                    if bench.phase != .idle {
                        NativeThemeThumbnail(theme: theme, model: themeStore.model, scale: themeStore.maxScaleKmh)
                    } else {
                        NativeDashboardPreview(model: themeStore.model, theme: theme, guides: false,
                            displayMode: simulated ? .demo : .still, compact: true, maxScaleKmh: themeStore.maxScaleKmh)
                    }
                    #else
                    NativeDashboardPreview(model: themeStore.model, theme: theme, guides: false,
                        displayMode: simulated ? .demo : .still, compact: true, maxScaleKmh: themeStore.maxScaleKmh)
                    #endif
                    Text(simulated ? "模拟预览" : "主题预览 · 非实时画面")
                        .font(.caption2.weight(.medium)).foregroundStyle(.white)
                        .padding(6).background(.black.opacity(0.65), in: Capsule()).padding(6)
                }
                HStack(alignment: .top, spacing: 8) {
                    Circle().fill(connected ? BentoTokens.accentFill : BentoTokens.secondary)
                        .frame(width: 9, height: 9).padding(.top, 7)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(projectionStatus).font(.headline)
                        Text(projectionDetail).font(.caption).foregroundStyle(BentoTokens.secondary)
                    }
                    Spacer(minLength: 4)
                    Button { section = .themes } label: {
                        Label(theme.displayName, systemImage: "chevron.right")
                            .font(.caption2.weight(.semibold)).lineLimit(1)
                            .padding(8).background(BentoTokens.elevated, in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            } else {
                Text("未投屏").font(.headline)
            }
            #else
            Text("未投屏").font(.headline)
            Text("当前构建未启用原生仪表引擎").font(.caption).foregroundStyle(BentoTokens.secondary)
            #endif
        }.padding(BentoTokens.cardInset)
            .background(BentoTokens.surface, in: RoundedRectangle(cornerRadius: BentoTokens.heroRadius))
    }

    private var connected: Bool {
        #if canImport(NinebotDashCore) && POLARIS_NATIVE_TRANSPORT && DEBUG
        return bench.stats?.isConnected == true
        #else
        return false
        #endif
    }

    private var projectionStatus: String {
        #if canImport(NinebotDashCore) && POLARIS_NATIVE_TRANSPORT && DEBUG
        if bench.phase != .idle { return bench.status }
        #endif
        return "未投屏"
    }

    private var projectionDetail: String {
        #if canImport(NinebotDashCore) && POLARIS_NATIVE_TRANSPORT && DEBUG
        if let stats = bench.stats {
            return "\(bench.resolution ?? "等待尺寸") · \(String(format: "%.1f", stats.currentFps)) FPS · \(bench.dataMode.rawValue)"
        }
        #endif
        return "连接仪表 Wi-Fi 后开始投屏。当前仅支持静止台架开发验证。"
    }

    private var vehicleGroup: some View {
        DashboardReferenceGroup(title: "车辆与导航") {
            #if canImport(NinebotDashCore)
            DashboardNavigationReferenceRow()
                #if POLARIS_NATIVE_TRANSPORT && DEBUG
                .disabled(bench.phase != .idle)
                #endif
            #else
            DashboardReferenceRow(title: "高德骑行导航", subtitle: "原生导航引擎未启用", symbol: "location.north.line.fill", accent: .lime) {
                Text("不可用").font(.caption2).foregroundStyle(BentoTokens.secondary)
            }
            #endif
            DashboardRowDivider()
            Button { showingCarPlay = true } label: {
                DashboardReferenceRow(title: "CarPlay", subtitle: "本机 CarPlay · 原有投屏功能", symbol: "airplayvideo", accent: .lavender) {
                    Image(systemName: "chevron.right").foregroundStyle(BentoTokens.secondary)
                }
            }.buttonStyle(.plain)
            #if canImport(NinebotDashCore)
            if themeStore.model.brand != .zeeho {
                DashboardRowDivider()
                DashboardReferenceRow(title: "九号车辆蓝牙", subtitle: "车辆蓝牙连接待接入", symbol: "antenna.radiowaves.left.and.right", accent: .lavender) {
                    Text("待接入").font(.caption2).foregroundStyle(BentoTokens.secondary)
                }
            }
            #endif

        }
    }

    private var toolsGroup: some View {
        DashboardReferenceGroup(title: "工具") {
            DashboardReferenceRow(title: "模拟骑行（驱动投屏）", subtitle: "无车桌面测试时开启；非实际车速", symbol: "gauge.with.dots.needle.50percent", accent: .lavender) {
                Toggle("模拟骑行", isOn: $simulated).labelsHidden().tint(BentoTokens.accentFill)
                    #if canImport(NinebotDashCore) && POLARIS_NATIVE_TRANSPORT && DEBUG
                    .disabled(bench.phase != .idle)
                    #endif
            }
            DashboardRowDivider()
            #if canImport(NinebotDashCore)
            Button { confirmTripReset = true } label: {
                DashboardReferenceRow(title: "清零 App 行程统计",
                    subtitle: "本机 GPS · " + String(format: "%.1f km · 极速 %.1f km/h", tripStore.statistics.distanceKm, tripStore.statistics.maximumKmh),
                    symbol: "arrow.counterclockwise", accent: .amber) {
                    Image(systemName: "chevron.right").foregroundStyle(BentoTokens.secondary)
                }
            }.buttonStyle(.plain)
            #else
            DashboardReferenceRow(title: "清零 App 行程统计", subtitle: "原生仪表引擎未启用", symbol: "arrow.counterclockwise", accent: .amber) {
                Text("不可用").font(.caption2).foregroundStyle(BentoTokens.secondary)
            }
            #endif
            DashboardRowDivider()
            Button { logExpanded.toggle() } label: {
                DashboardReferenceRow(title: "诊断日志", subtitle: "本地投屏状态记录", symbol: "doc.text.magnifyingglass", accent: .lavender) {
                    Image(systemName: logExpanded ? "chevron.up" : "chevron.down").foregroundStyle(BentoTokens.secondary)
                }
            }.buttonStyle(.plain)
            if logExpanded {
                #if canImport(NinebotDashCore) && POLARIS_NATIVE_TRANSPORT && DEBUG
                Text(bench.log.isEmpty ? "暂无记录" : bench.log.joined(separator: "\n"))
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                #else
                Text("当前未启用原生投屏诊断").font(.caption).padding(14)
                #endif
            }
        }
    }
}
