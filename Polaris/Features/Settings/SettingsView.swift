import SwiftUI
#if POLARIS_FULL_RUNTIME
import PolarisInstrumentRuntime
#endif

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var appearance: AppearanceStore
    @EnvironmentObject private var seatLinkage: SeatLinkageStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.activeMainTab) private var activeMainTab
    #if POLARIS_FULL_RUNTIME
    @EnvironmentObject private var instrumentRuntime: SharedInstrumentDeviceRuntime
    #endif

    /// 多个弹层收成一个。iOS 17 在滚动页上叠多个 sheet，点进去会把整页点死。
    private enum PageSheet: Identifiable {
        case signin, update, disclaimer, authorReward
        #if POLARIS_FULL_RUNTIME
        case diagnosticLogs
        #endif
        var id: Self { self }
    }
    @State private var pageSheet: PageSheet?
    @State private var logoutConfirm = false
    @StateObject private var signin = SigninStore()
    @StateObject private var profileStore = UserProfileStore()

    var body: some View {
        VStack(spacing: 0) {
            LargeTitle("我的") {
                appearanceMenu
            }
            .padding(.horizontal, Theme.page)
            .padding(.top, 8)

            ScrollView(showsIndicators: false) {
                VStack(spacing: AppleProPageLayout.sectionSpacing) {
                    accountCard
                    if model.isLoggedIn {
                        AppleProSectionLabel(title: "签到与积分")
                        SigninPanel(store: signin, onMore: { pageSheet = .signin })
                    }
                    settingsGroup
                    logoutButton
                        .padding(.top, 16)
                }
                .padding(.horizontal, Theme.page)
                .padding(.top, 8)
                .padding(.bottom, AppleProPageLayout.bottomClearance)
            }
        }
        .animation(nil, value: appearance.resolvedScheme)
        .task(id: activeMainTab) {
            guard activeMainTab == .settings, model.isLoggedIn else { return }
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled, activeMainTab == .settings else { return }
            async let sign: Void = signin.refresh()
            async let profile: Void = profileStore.refresh()
            _ = await (sign, profile)
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, activeMainTab == .settings, model.isLoggedIn else { return }
            Task { await signin.refresh() }
        }
        .sheet(item: $pageSheet) { item in
            switch item {
            case .signin:
                SigninDetailSheet()
                    .environmentObject(signin)
            case .update:
                UpdateSheet()
                    .environmentObject(AppUpdateService.shared)
            case .disclaimer:
                DisclaimerSheet()
            case .authorReward:
                AuthorRewardSheet()
            #if POLARIS_FULL_RUNTIME
            case .diagnosticLogs:
                PolarisDiagnosticLogsSheet { pageSheet = nil }
            #endif
            }
        }
    }

    // MARK: - 外观（右上角图标切换）

    /// 外观切换：右上角图标显示当前模式，点开菜单三选（跟随系统/浅色/深色）
    private var appearanceMenu: some View {
        Menu {
            ForEach(AppAppearance.allCases) { mode in
                Button {
                    appearance.mode = mode
                } label: {
                    if appearance.mode == mode {
                        Label(mode.title, systemImage: "checkmark")
                    } else {
                        Label(mode.title, systemImage: mode.icon)
                    }
                }
            }
        } label: {
            AppleProHeaderControl(symbol: appearance.mode.icon)
        }
        .accessibilityLabel("外观：\(appearance.mode.title)")
    }

    // MARK: - 3D 模型

    /// 当前选中车辆的坐垫联动开关（按 VIN 记忆，切车互不影响）
    private var seatLinkBinding: Binding<Bool> {
        Binding(
            get: { seatLinkage.isLinked(vin: model.selectedVehicle?.vinNo) },
            set: { seatLinkage.setLinked($0, vin: model.selectedVehicle?.vinNo) }
        )
    }

    private var modelSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            AppleProSettingsRow(title: "坐垫联动", subtitle: vehicleName, symbol: "cube.transparent.fill") {
                Toggle("", isOn: seatLinkBinding)
                    .labelsHidden()
                    .accessibilityLabel("坐垫联动")
                    .tint(AppleProColors.action)
            }

            Text(linkHint)
                .scaledFont(12)
                .foregroundStyle(Theme.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 14)
    }

    /// 功能行合并分组卡：坐垫联动 / 版本更新 / 免责声明，
    /// 行与行之间只放细分隔线，不再各自成卡、卡间留间隔
    private var settingsGroup: some View {
        VStack(spacing: AppleProPageLayout.sectionSpacing) {
            AppleProSettingsGroup(title: "车辆与诊断") {
                platformSection
                HairLine()
                modelSection
                #if POLARIS_FULL_RUNTIME
                HairLine()
                diagnosticLogsSection
                #endif
            }
            AppleProSettingsGroup(title: "应用与支持") {
                UpdateEntryCard { pageSheet = .update }
                HairLine()
                disclaimerSection
                HairLine()
                authorRewardSection
            }
        }
    }

    private var vehicleName: String {
        let linked = seatLinkage.isLinked(vin: model.selectedVehicle?.vinNo)
        let name = model.selectedVehicle?.name ?? "当前车辆"
        return "\(name) · 联动\(linked ? "开" : "关")"
    }

    private var linkHint: String {
        seatLinkage.isLinked(vin: model.selectedVehicle?.vinNo)
            ? "真实坐垫开合时，主页与 3D 看车的模型坐垫同步跟动。"
            : "已关闭：模型坐垫不跟随真实坐垫，仅 3D 看车内手动开关时才会动。"
    }

    // MARK: - 车辆平台（为极核 → 小牛迁移预留）

    private var platformSection: some View {
        Menu {
            ForEach(VehiclePlatformKind.allCases) { kind in
                Button {
                    model.selectPlatform(kind)
                    if kind == .localOnly && !model.isLoggedIn {
                        model.enterLocalOnlyMode()
                    }
                } label: {
                    if model.activePlatform == kind {
                        Label("\(kind.displayName) · \(kind.isImplemented ? "当前" : "待接入")", systemImage: "checkmark")
                    } else {
                        Label("\(kind.displayName) · \(kind.isImplemented ? "可用" : "预留")", systemImage: kind == .localOnly ? "antenna.radiowaves.left.and.right" : "cloud")
                    }
                }
            }
        } label: {
            AppleProSettingsRow(
                title: "云端平台",
                subtitle: "\(model.activePlatform.displayName) · \(model.activePlatform.statusSummary)",
                symbol: "arrow.left.arrow.right.circle.fill"
            ) {
                Image(systemName: "chevron.up.chevron.down")
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(Theme.tertiary)
            }
        }
        .buttonStyle(.plain)
        .padding(.vertical, 6)
    }

    // MARK: - 调试与日志
    #if POLARIS_FULL_RUNTIME
    private var diagnosticLogsSection: some View {
        PolarisDiagnosticLogsEntry {
            instrumentRuntime.ensureSession()
            pageSheet = .diagnosticLogs
        }
    }
    #endif

    // MARK: - 账号

    private var accountCard: some View {
        let profile = profileStore.profile
        return AppleCard {
            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    avatarView(profile)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.isLocalOnlyMode ? "本地设备模式" : (profile?.nickName.isEmpty == false ? profile!.nickName : "极核骑手"))
                            .font(Theme.headline)
                            .foregroundStyle(Theme.label)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(model.isLocalOnlyMode ? "无需云端登录 · 本地外设与投屏可用" : profileSubtitle(profile))
                            .font(Theme.footnote)
                            .foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 0)

                    StatusPill(
                        text: model.isLocalOnlyMode ? "本地模式" : "已登录",
                        color: model.isLocalOnlyMode ? AppleProColors.action : AppleProColors.charge
                    )
                }

                HairLine()

                HStack(spacing: 0) {
                    accountStat(title: "积分", value: profile.map { "\($0.score)" } ?? "--", unit: nil)
                    accountDivider
                    accountStat(title: "帖子", value: profile.map { "\($0.postsNum)" } ?? "--", unit: nil)
                    accountDivider
                    accountStat(title: "粉丝", value: profile.map { "\($0.fansNum)" } ?? "--", unit: nil)
                    accountDivider
                    accountStat(title: "获赞", value: profile.map { "\($0.likeTimes)" } ?? "--", unit: nil)
                }
            }
        }
    }

    private func avatarView(_ profile: UserProfileStore.Profile?) -> some View {
        ZStack {
            Circle()
                .fill(BentoAccent.lavender.fill.opacity(0.22))
            if let url = profile?.avatarURL {
                CachedRemoteImage(url: url, contentMode: .fill)
                    .clipShape(Circle())
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(BentoTokens.actionInk)
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(Circle())
    }

    private func profileSubtitle(_ profile: UserProfileStore.Profile?) -> String {
        if let profile {
            if !profile.signature.isEmpty { return profile.signature }
            if !profile.userShowId.isEmpty { return "ID \(profile.userShowId)" }
            if !profile.userId.isEmpty { return "UID \(profile.userId)" }
        }
        return ZeehoClient.shared.userId.map { "UID \($0)" } ?? "未获取到 UID"
    }

    private func accountStat(title: String, value: String, unit: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(Theme.caption)
                .foregroundStyle(Theme.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let unit {
                    Text(unit)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var accountDivider: some View {
        Rectangle()
            .fill(Theme.separator)
            .frame(width: 0.5, height: 28)
            .padding(.horizontal, 10)
    }

    private var logoutButton: some View {
        Group {
            if model.isLocalOnlyMode && !model.isLoggedIn {
                Button {
                    withAnimation(Motion.gated(Motion.spring)) {
                        model.exitLocalOnlyMode()
                    }
                } label: {
                    Text("登录云端账号")
                        .scaledFont(17, weight: .semibold)
                        .foregroundStyle(Theme.brand)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous)
                                .fill(Theme.surface)
                        )
                        .shadow(color: Theme.cardShadow, radius: 24, x: 0, y: 4)
                }
                .buttonStyle(PressableStyle(scale: 0.99, brightness: 0))
            } else {
                Button {
                    logoutConfirm = true
                } label: {
                    Text("退出登录")
                        .scaledFont(17, weight: .semibold)
                        .foregroundStyle(AppleProColors.danger)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous)
                                .fill(Theme.surface)
                        )
                        .shadow(color: Theme.cardShadow, radius: 24, x: 0, y: 4)
                }
                .confirmationDialog(
                    "退出登录？",
                    isPresented: $logoutConfirm,
                    titleVisibility: .visible
                ) {
                    Button("退出并返回登录", role: .destructive) {
                        withAnimation(Motion.gated(Motion.spring)) {
                            model.logout()
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("会退出当前账号并返回登录页；车辆投屏与后台任务会停止。")
                }
                .buttonStyle(PressableStyle(scale: 0.99, brightness: 0))
            }
        }
    }

    private var authorRewardSection: some View {
        PolarisAuthorRewardEntry { pageSheet = .authorReward }
    }

    // MARK: - 免责声明

    /// 免责声明入口行（并进 settingsGroup 分组卡；登录页也能打开全文）
    private var disclaimerSection: some View {
        AppleProSettingsLink(title: "免责声明", subtitle: "项目性质 · 账号风险与使用规范",
                             symbol: "doc.text.fill") {
            pageSheet = .disclaimer
        }
    }
}
