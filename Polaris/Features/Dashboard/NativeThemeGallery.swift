#if canImport(NinebotDashCore)
import SwiftUI
import NinebotDashCore

/// Figure 10: native artwork and original control hierarchy; Bento phone chrome only.
@MainActor
struct NativeThemeGallery: View {
    private enum DataMode: String, CaseIterable { case power = "实车功率", gps = "手机测速", navigation = "高德导航" }
    @ObservedObject var store: NativeThemeStore
    @ObservedObject private var selectedRoute = DashboardSelectedRoute.shared
    @State private var showingNavigation = false
    @State private var category: NativeThemeSelection.Category = .all
    @State private var style: ThemeStyleTag?
    @State private var inspected: DashboardTheme?
    @State private var fullScreen = false
    @State private var info = false
    @State private var simulated = false
    @State private var mode: DataMode = .power
    @State private var powerRequested = false

    private var visible: [DashboardTheme] {
        NativeThemeSelection.filtered(category: category, style: style, favorites: store.favorites)
    }
    private var focused: DashboardTheme? {
        if let inspected, visible.contains(inspected) { return inspected }
        if let active = store.activeTheme, visible.contains(active) { return active }
        return visible.first
    }
    private var previewMode: NativeDashboardPreview.Mode {
        simulated ? .demo : mode == .gps ? .gps : mode == .navigation ? .navigation : powerRequested ? .packPower : .still
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppleProPageLayout.sectionSpacing) {
            AppleProSectionLabel(title: "主题预览")
            if let theme = focused { hero(theme) }
            AppleProSectionLabel(title: "主题选择")
            HStack(spacing: 14) {
                ForEach(NativeThemeSelection.Category.allCases, id: \.self) { value in
                    Button { category = value } label: {
                        VStack(spacing: 5) {
                            Text(value.rawValue).font(.subheadline.weight(category == value ? .semibold : .regular))
                            Capsule().fill(category == value ? AppleProColors.action : Color.clear).frame(height: 3)
                        }.fixedSize(horizontal: true, vertical: false).foregroundStyle(category == value ? AppleProColors.action : Theme.secondary)
                            .frame(minHeight: 44)
                    }.buttonStyle(.plain).accessibilityAddTraits(category == value ? .isSelected : [])
                }
                Spacer(minLength: 2)
                Text("\(visible.count) 款").font(.caption).foregroundStyle(BentoTokens.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    filterButton("全部风格", value: nil)
                    ForEach(ThemeStyleTag.allCases) { tag in filterButton(tag.displayName, value: tag) }
                }
            }
            if visible.isEmpty { Text("当前筛选暂无主题").font(.footnote) }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(visible) { theme in thumbnail(theme) }
            }
            if let active = store.activeTheme {
                Label("当前已使用「\(active.displayName)」", systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.medium)).foregroundStyle(BentoTokens.secondary)
                    .frame(maxWidth: .infinity).padding(12)
                    .background(BentoTokens.surface, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .fullScreenCover(isPresented: $fullScreen) {
            VStack(spacing: 16) {
                HStack {
                    Text("全屏主题预览").font(.headline)
                    Spacer()
                    Button("完成") { fullScreen = false }
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                Spacer()
                if let theme = focused, NativeThemeSelection.canRender(theme, model: store.model) {
                    NativeDashboardPreview(model: store.model, theme: theme, guides: store.guides,
                        displayMode: previewMode, compact: true, maxScaleKmh: store.maxScaleKmh)
                    Text(modeDescription).font(.caption).foregroundStyle(BentoTokens.secondary)
                }
                Spacer()
            }.padding(16).background(BentoTokens.canvas.ignoresSafeArea())
        }
        .sheet(isPresented: $info) {
            NavigationStack {
                if let theme = focused {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(theme.displayName).font(.title2.weight(.semibold))
                        Text(theme.author + " · " + theme.tier.displayName)
                        Text(theme.styleTags.map(\.displayName).joined(separator: " / "))
                        Text(NativeThemeSelection.canRender(theme, model: store.model) ? "当前型号可预览" : "当前型号不兼容或资源待核查")
                        Spacer()
                    }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                    .navigationTitle("主题信息").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { info = false } } }
                }
            }
        }
        .sheet(isPresented: $showingNavigation) { DashboardNavigationSheet() }
        .onAppear { inspected = store.activeTheme }
    }

    private var modeDescription: String {
        if simulated { return "模拟骑行 · 非实时数据" }
        switch mode {
        case .power: return powerRequested ? "电池端放电功率 · 手机 GPS · 非电机输出，待真机校验" : "点击实车功率启用真实电池及手机 GPS 预览"
        case .gps: return "手机 GPS / IMU · 非车机测速"
        case .navigation: return selectedRoute.route == nil ? "点击高德导航选择路线" : "高德导航 · 手机实时匹配预览 · 非正式导航"
        }
    }

    private func hero(_ theme: DashboardTheme) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            ZStack {
                if NativeThemeSelection.canRender(theme, model: store.model), !fullScreen, !showingNavigation, !info {
                    NativeDashboardPreview(model: store.model, theme: theme, guides: store.guides,
                        displayMode: previewMode, compact: true, maxScaleKmh: store.maxScaleKmh)
                } else {
                    Text(showingNavigation || info || fullScreen ? "预览已暂停" : "主题资源待核查或当前仪表不兼容")
                        .font(.caption).foregroundStyle(.white.opacity(0.8))
                        .frame(maxWidth: .infinity)
                }
                HStack {
                    overlayButton("chevron.left", label: "上一个主题") { step(-1) }.disabled(visible.count < 2)
                    Spacer()
                    overlayButton("chevron.right", label: "下一个主题") { step(1) }.disabled(visible.count < 2)
                }.padding(5)
                VStack {
                    HStack {
                        Spacer()
                        Button { store.guides.toggle() } label: {
                            Label("避让框", systemImage: store.guides ? "checkmark.circle.fill" : "circle")
                                .font(.caption2.weight(.medium)).padding(6)
                                .foregroundStyle(.white).background(.black.opacity(0.65), in: Capsule())
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityAddTraits(store.guides ? .isSelected : [])
                    }
                    Spacer()
                    HStack {
                        Spacer()
                        overlayButton("arrow.up.left.and.arrow.down.right", label: "全屏预览") { fullScreen = true }
                            .disabled(!NativeThemeSelection.canRender(theme, model: store.model))
                    }
                }.padding(6)
            }
            .aspectRatio(CGFloat(store.model.width) / CGFloat(store.model.height), contentMode: .fit)
            .background(Color.black).clipShape(RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 6) {
                Text(theme.displayName).font(.subheadline.weight(.semibold)).lineLimit(1)
                if store.activeTheme == theme {
                    Text("使用中").font(.caption2.weight(.medium)).foregroundStyle(BentoTokens.coloredInk)
                        .padding(5).background(BentoTokens.accentFill, in: Capsule())
                } else if NativeThemeSelection.canRender(theme, model: store.model) {
                    Button("应用") { store.apply(theme) }.font(.caption2.weight(.semibold))
                        .padding(5).foregroundStyle(BentoTokens.coloredInk)
                        .background(BentoAccent.lavender.fill, in: Capsule()).buttonStyle(.plain)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                Button { store.toggleFavorite(theme) } label: {
                    Image(systemName: store.favorites.contains(theme) ? "star.fill" : "star")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(store.favorites.contains(theme)
                        ? "取消收藏 \(theme.displayName)" : "收藏 \(theme.displayName)")
                Button { info = true } label: {
                    Image(systemName: "info.circle")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain).accessibilityLabel("主题信息")
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                Text(store.model.displayName + " · " + theme.tier.displayName + " · " + theme.author)
                    .font(.caption2).foregroundStyle(BentoTokens.secondary).lineLimit(2)
                Spacer(minLength: 2)
                Toggle("模拟骑行", isOn: $simulated).font(.caption2).fixedSize()
                    .tint(AppleProColors.action)
            }
            HStack(spacing: 6) {
                HStack(spacing: 2) {
                    ForEach(DataMode.allCases, id: \.self) { value in
                        Button {
                            mode = value
                            powerRequested = value == .power
                            if value == .power { simulated = false }
                            if value == .navigation { simulated = false; if selectedRoute.route == nil { showingNavigation = true } }
                        } label: {
                            Text(value.rawValue).font(.caption2.weight(.medium)).lineLimit(1)
                                .minimumScaleFactor(0.75).frame(maxWidth: .infinity, minHeight: 44)
                                .foregroundStyle(mode == value ? AppleProColors.selectionInk : Theme.secondary)
                                .background(mode == value ? AppleProColors.selectionFill : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain)
                            .accessibilityAddTraits(mode == value ? .isSelected : [])
                    }
                }.padding(3).background(BentoTokens.elevated, in: RoundedRectangle(cornerRadius: 12))
                Picker("仪表型号", selection: Binding(get: { store.model }, set: store.selectModel)) {
                    ForEach(NinebotDashboardModel.allCases) { model in Text(model.displayName).tag(model) }
                }.pickerStyle(.menu).font(.caption2).tint(BentoTokens.text)
            }
            Text(modeDescription).font(.caption2).foregroundStyle(BentoTokens.secondary)
                .onTapGesture { if mode == .navigation && !simulated { showingNavigation = true } }
                .accessibilityAddTraits(mode == .navigation ? .isButton : [])
        }.padding(12).appleProCardSurface(radius: BentoTokens.cardRadius)
    }

    private func overlayButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                .frame(width: 32, height: 32).background(.black.opacity(0.6), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }

    private func thumbnail(_ theme: DashboardTheme) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topTrailing) {
                Button { inspected = theme } label: {
                    NativeThemeThumbnail(theme: theme, model: store.model, scale: store.maxScaleKmh)
                        .aspectRatio(CGFloat(store.model.width) / CGFloat(store.model.height), contentMode: .fit)
                        .frame(maxWidth: .infinity)
                }.buttonStyle(.plain)
                    .accessibilityLabel("查看主题 \(theme.displayName)")
                    .accessibilityAddTraits(focused == theme ? .isSelected : [])
                Button { store.toggleFavorite(theme) } label: {
                    Image(systemName: store.favorites.contains(theme) ? "star.fill" : "star")
                        .font(.caption.weight(.semibold)).foregroundStyle(.white)
                        .frame(width: 28, height: 28).background(.black.opacity(0.65), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel((store.favorites.contains(theme) ? "取消收藏 " : "收藏 ") + theme.displayName)
                    .padding(4)
            }
            Button { inspected = theme } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(theme.displayName).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Spacer(minLength: 2)
                        if store.activeTheme == theme {
                            Text("使用中").font(.caption2).foregroundStyle(BentoTokens.secondary)
                        }
                    }
                    Text(theme.styleTags.map(\.displayName).joined(separator: " / ") + " · " + theme.author)
                        .font(.caption2).foregroundStyle(BentoTokens.secondary).lineLimit(1)
                }.foregroundStyle(BentoTokens.text)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityAddTraits(focused == theme ? .isSelected : [])
        }.padding(8).appleProCardSurface(radius: 16)
            .overlay(RoundedRectangle(cornerRadius: 16)
                .strokeBorder(store.activeTheme == theme ? AppleProColors.action : focused == theme ? AppleProColors.selectionInk : .clear, lineWidth: 2))
    }

    private func filterButton(_ label: String, value: ThemeStyleTag?) -> some View {
        Button { style = value } label: {
            Text(label).font(.footnote.weight(.medium))
                .appleProSelection(style == value)
        }.buttonStyle(.plain).accessibilityAddTraits(style == value ? .isSelected : [])
    }

    private func step(_ direction: Int) {
        guard !visible.isEmpty else { return }
        let index = focused.flatMap { visible.firstIndex(of: $0) } ?? 0
        inspected = visible[(index + direction + visible.count) % visible.count]
    }
}
#endif
