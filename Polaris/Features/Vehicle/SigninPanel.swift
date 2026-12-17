import SwiftUI

/// 「我的」页今日签到简约卡（2026-12-01 重做）：
/// 只保留一行状态（状态胶囊 + 连签/积分摘要），整卡点击打开详情弹窗
/// （签到 / 社区任务 / 盲盒奖励全在 SigninDetailSheet 里操作），
/// 卡片高度从 ~190pt 压到 ~56pt，我的页尽量不再滚动。
struct SigninPanel: View {
    @ObservedObject var store: SigninStore
    var onMore: (() -> Void)?

    var body: some View {
        AppleCard(padding: EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 14)) {
            Button {
                onMore?()
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Theme.brand.opacity(0.12))
                        Image(systemName: "gift.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.brand)
                    }
                    .frame(width: 36, height: 36)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("今日签到")
                            .font(.headline)
                            .foregroundStyle(Theme.label)
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }

                    Spacer(minLength: 6)

                    statusBadge
                    communityBadge
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
            .accessibilityLabel(accessibilitySummary)
            .accessibilityHint("查看签到详情")
        }
    }

    /// VoiceOver 摘要：保留已签/未签、社区任务与连签积分，不能被静态 label 覆盖。
    private var accessibilitySummary: String {
        var parts = ["今日签到", store.signedToday ? "已签" : "未签"]
        parts.append(store.communityDone ? "社区完成" : "社区未完成")
        parts.append(subtitle)
        return parts.joined(separator: "，")
    }

    /// 一行摘要：状态 + 连签天数 + 今日积分变化；异常/未登录优雅降级
    private var subtitle: String {
        if store.loading && store.info == nil { return "加载中…" }
        if let error = store.error, !error.isEmpty { return error }
        guard let info = store.info else { return "登录后可签到领积分" }
        let today = info.todayEarnedScore + (store.communityDone ? 3 : 0)
        var text: String
        if store.signedToday {
            text = "连续 \(info.continueDays) 天 · 今日已得 +\(today) 分"
        } else {
            text = "连续 \(info.continueDays) 天 · 今日可 +\(info.todayRuleScore) 分"
        }
        if store.communityRunning { text += " · 社区任务中" }
        return text
    }

    private var statusBadge: some View {
        let signed = store.signedToday
        let tint = signed ? AppleProColors.charge : AppleProColors.warning
        return Text(signed ? "已签" : "未签")
            .scaledFont(11, weight: .bold)
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule().fill(tint.opacity(0.12))
            )
    }

    private var communityBadge: some View {
        let done = store.communityDone
        let tint = done ? AppleProColors.charge : AppleProColors.warning
        return Text(done ? "社区完成" : "社区未完成")
            .scaledFont(11, weight: .bold)
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule().fill(tint.opacity(0.12))
            )
    }
}

struct SigninDetailSheet: View {
    @EnvironmentObject private var store: SigninStore
    @Environment(\.dismiss) private var dismiss
    @State private var showSettings = false

    private var info: SigninInfo? { store.info }
    private var continueDays: Int { info?.continueDays ?? 0 }
    private var untilBox: Int { info?.daysUntilLottery ?? 30 }
    private var cycleDay: Int { info?.cycleDayInRound ?? 0 }
    private var cycleProgress: Double { Double(cycleDay) / 30 }
    private var todayCycleDay: Int {
        let days = info?.days ?? continueDays
        guard days > 0 else { return 0 }
        return days % 7 == 0 ? 7 : days % 7
    }
    private var todayScore: Int {
        (info?.todayEarnedScore ?? 0) + (store.communityDone ? 3 : 0)
    }

    var body: some View {
        SheetShell(
            title: "签到与盲盒",
            subtitle: continueDays > 0 ? "连续 \(continueDays) 天" : "连续签到领盲盒",
            onClose: { dismiss() },
            trailing: {
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Theme.surfaceAlt))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.9, brightness: 0))
                .accessibilityLabel("签到设置")
            }
        ) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 14) {
                    if let error = store.error, !error.isEmpty {
                        SoftBanner(text: error, icon: "exclamationmark.triangle.fill", tone: AppleProColors.warning)
                    }
                    heroCard
                    actionRow
                    if weekRules.contains(where: { $0.score > 0 }) {
                        weekCard
                    }
                    prizeSection
                }
                .padding(.horizontal, Theme.page)
                .padding(.bottom, 32)
            }
            .refreshable {
                await store.refresh(force: true)
                await store.loadPrizes()
            }
        }
        .sheetChrome(detents: [.large])
        .sheet(isPresented: $showSettings) {
            SigninSettingsSheet()
        }
        .task {
            await store.refresh()
            if store.prizes.isEmpty { await store.loadPrizes() }
        }
    }

    // MARK: - Hero

    private var heroCard: some View {
        AppleCard {
            VStack(spacing: 16) {
                HStack(spacing: 16) {
                    ZStack {
                        RingProgress(
                            progress: cycleProgress,
                            color: untilBox == 0 ? AppleProColors.warning : AppleProColors.action,
                            track: Theme.surfaceAlt,
                            lineWidth: 8,
                            size: 86
                        )
                        VStack(spacing: 0) {
                            Text("\(untilBox)")
                                .scaledFont(26, weight: .bold, design: .rounded)
                                .foregroundStyle(untilBox == 0 ? AppleProColors.warning : Theme.label)
                                .monospacedDigit()
                            Text(untilBox == 0 ? "可抽" : "天")
                                .scaledFont(11, weight: .semibold)
                                .foregroundStyle(Theme.secondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text(untilBox == 0 ? "盲盒已就绪" : "距下一轮盲盒")
                            .scaledFont(15, weight: .semibold)
                            .foregroundStyle(Theme.label)
                        Text("连续签到 30 天一轮，本轮已走 \(cycleDay) 天")
                            .scaledFont(12)
                            .foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if store.signedToday {
                            StatusPill(text: "今日已签到", color: AppleProColors.charge)
                        } else {
                            StatusPill(text: "今日未签到", color: AppleProColors.warning)
                        }
                    }
                    Spacer(minLength: 0)
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.surfaceAlt)
                        Capsule()
                            .fill(untilBox == 0 ? AppleProColors.warning : AppleProColors.action)
                            .frame(width: cycleProgress <= 0 ? 0 : max(8, geo.size.width * cycleProgress))
                    }
                }
                .frame(height: 6)

                HStack {
                    Text("本轮进度")
                        .scaledFont(11, weight: .medium)
                        .foregroundStyle(Theme.tertiary)
                    Spacer()
                    Text("\(cycleDay) / 30")
                        .scaledFont(11, weight: .semibold, design: .rounded)
                        .foregroundStyle(Theme.secondary)
                        .monospacedDigit()
                }

                HairLine()

                HStack(spacing: 0) {
                    metric("\(store.totalSignCount ?? info?.days ?? 0)", "累计")
                    metric("\(continueDays)", "连签")
                    metric(todayScore > 0 ? "+\(todayScore)" : "--", "今日", accent: true)
                }

                if let last = info?.lastTime, !last.isEmpty {
                    Text("最近签到 \(last)")
                        .scaledFont(11)
                        .foregroundStyle(Theme.tertiary)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func metric(_ value: String, _ label: String, accent: Bool = false) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .scaledFont(20, weight: .bold, design: .rounded)
                .foregroundStyle(accent ? Theme.brand : Theme.label)
                .monospacedDigit()
            Text(label)
                .scaledFont(11, weight: .medium)
                .foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Actions

    private var actionRow: some View {
        HStack(spacing: 10) {
            Button {
                Task { await store.signInToday() }
            } label: {
                HStack(spacing: 6) {
                    if store.signingIn { ProgressView().tint(.white) }
                    Text(store.signedToday
                         ? "今日已签"
                         : (store.signingIn ? "签到中…" : "立即签到 +\(info?.todayRuleScore ?? 0)"))
                        .scaledFont(14, weight: .bold)
                }
                .foregroundStyle(AppleProColors.onAction)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(store.signedToday ? AppleProColors.charge : AppleProColors.action)
                )
            }
            .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
            .disabled(store.signedToday || store.signingIn)

            Button {
                Task { await store.runCommunity() }
            } label: {
                HStack(spacing: 6) {
                    if store.communityRunning { ProgressView().tint(AppleProColors.action) }
                    Text(store.communityDone ? "社区已完成" : (store.communityRunning ? "执行中…" : "社区 +3"))
                        .scaledFont(14, weight: .bold)
                }
                .foregroundStyle(store.communityDone ? AppleProColors.secondary : AppleProColors.action)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Theme.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(AppleProColors.action.opacity(store.communityDone ? 0.15 : 0.35), lineWidth: 1)
                        )
                )
            }
            .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
            .disabled(store.communityDone || store.communityRunning)
        }
    }

    // MARK: - 7-day rules

    private var weekCard: some View {
        AppleCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("7 天积分循环")
                        .scaledFont(15, weight: .semibold)
                        .foregroundStyle(Theme.label)
                    Spacer()
                    Text("当天高亮")
                        .scaledFont(11)
                        .foregroundStyle(Theme.tertiary)
                }

                HStack(spacing: 6) {
                    ForEach(weekRules) { rule in
                        let current = rule.days == todayCycleDay
                        VStack(spacing: 6) {
                            ZStack {
                                Circle()
                                    .fill(current ? Theme.brand : Theme.surfaceAlt)
                                    .frame(width: 40, height: 40)
                                if current && store.signedToday {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(AppleProColors.onAction)
                                } else {
                                    Text("+\(rule.score)")
                                        .scaledFont(12, weight: .bold)
                                        .foregroundStyle(current ? AppleProColors.onAction : Theme.label)
                                }
                            }
                            Text("D\(rule.days)")
                                .scaledFont(11, weight: .semibold)
                                .foregroundStyle(current ? AppleProColors.action : Theme.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    private var weekRules: [SigninScoreRule] {
        let list = info?.scoreList ?? []
        if list.count >= 7 { return Array(list.sorted { $0.days < $1.days }.prefix(7)) }
        return (1...7).map { day in
            list.first(where: { $0.days == day }) ?? SigninScoreRule(days: day, score: 0)
        }
    }

    // MARK: - Prizes

    private var prizeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("盲盒奖励")
                    .scaledFont(16, weight: .bold)
                    .foregroundStyle(Theme.label)
                Spacer()
                Text("连签 30 天可得 · \(store.prizes.count) 个")
                    .scaledFont(12)
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 4)

            if store.prizesLoading && store.prizes.isEmpty {
                AppleCard {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                }
            } else if store.prizes.isEmpty {
                AppleCard {
                    VStack(spacing: 8) {
                        Image(systemName: "gift")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(Theme.tertiary)
                        Text("暂无盲盒奖励")
                            .scaledFont(15, weight: .semibold)
                            .foregroundStyle(Theme.label)
                        Text("连续签到 30 天可获得盲盒奖品")
                            .scaledFont(13)
                            .foregroundStyle(Theme.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                }
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 104), spacing: 10)],
                    spacing: 10
                ) {
                    ForEach(store.prizes) { prize in
                        prizeCard(prize)
                    }
                }
                Text("以上是全部奖励")
                    .scaledFont(12)
                    .foregroundStyle(Theme.tertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
            }
        }
    }

    /// 盲盒网格卡片：图在上、名字在下，状态角标盖在图右上角
    private func prizeCard(_ prize: SigninPrize) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Theme.surfaceAlt)
                if let url = prize.imageURL {
                    CachedRemoteImage(url: url, contentMode: .fill)
                        .frame(maxWidth: .infinity)
                        .frame(height: 84)
                        .clipped()
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: "gift.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(Theme.brand.opacity(0.7))
                        Text("盲盒")
                            .scaledFont(11, weight: .semibold)
                            .foregroundStyle(Theme.tertiary)
                    }
                }
            }
            .frame(height: 84)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(alignment: .topTrailing) {
                prizeStatusBadge(prize)
                    .padding(6)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(prize.name)
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(Theme.label)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if !prize.createDate.isEmpty {
                    Text(prize.createDate)
                        .scaledFont(11)
                        .foregroundStyle(Theme.tertiary)
                }
            }
            .padding(.horizontal, 2)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Theme.surface)
                .shadow(color: Theme.cardShadow, radius: 14, x: 0, y: 3)
        )
    }

    private func prizeStatusBadge(_ prize: SigninPrize) -> some View {
        let tint = prize.distributed ? AppleProColors.charge : AppleProColors.warning
        return Text(prize.distributed ? "已发放" : "已获取")
            .scaledFont(11, weight: .bold)
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Capsule().fill(tint.opacity(0.12))
            )
    }
}

/// 签到设置（签到页右上角齿轮）：自动任务开关 + 社区帖子内容自定义。
/// 开启自动任务必须二次确认：非官方接口操作账号，封号风险由使用者自行承担。
struct SigninSettingsSheet: View {
    @EnvironmentObject private var store: SigninStore
    @Environment(\.dismiss) private var dismiss

    @State private var autoOn = CommunityTask.autoEnabled
    @State private var showAutoConfirm = false
    @State private var draft = CommunityTask.postContent
    @State private var toast: String?

    var body: some View {
        SheetShell(
            title: "签到设置",
            subtitle: "自动任务与社区文案",
            onClose: { dismiss() }
        ) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    autoCard
                    contentCard
                    Text("开启后，打开 App 或刷新页面时若今日未完成，会自动补签并执行社区任务（发帖 → 点赞 → 分享 → 删帖）；小组件刷新也会自动补签。以上均通过非官方接口完成。")
                        .scaledFont(12)
                        .foregroundStyle(Theme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
                .padding(.horizontal, Theme.page)
                .padding(.top, 4)
                .padding(.bottom, 32)
            }
        }
        .sheetChrome(detents: [.large])
        .alert("确认开启自动任务？", isPresented: $showAutoConfirm) {
            Button("仍要开启", role: .destructive) {
                autoOn = true
                CommunityTask.autoEnabled = true
                showToast("自动任务已开启")
                Task { await store.runAutoTasksIfNeeded() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("自动签到与社区任务会通过非官方接口操作你的账号，存在被平台风控、限制功能或封禁账号的风险。\n是否开启由你自行决定，由此产生的一切后果由使用者本人承担，与开发者无关。")
        }
        .overlay(alignment: .bottom) {
            if let toast {
                ToastView(text: toast)
                    .padding(.bottom, 30)
                    .transition(Motion.gatedTransition(.move(edge: .bottom).combined(with: .opacity)))
            }
        }
    }

    /// 开 = 先弹二次确认，确认后才写入；关 = 直接生效
    private var autoBinding: Binding<Bool> {
        Binding(
            get: { autoOn },
            set: { newValue in
                if newValue {
                    showAutoConfirm = true
                } else {
                    autoOn = false
                    CommunityTask.autoEnabled = false
                    showToast("自动任务已关闭")
                }
            }
        )
    }

    private var autoCard: some View {
        AppleCard {
            HStack(spacing: 12) {
                Image(systemName: autoOn ? "bolt.badge.checkmark.fill" : "bolt.slash")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.brand)
                    .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text("自动签到与社区任务")
                        .scaledFont(17)
                        .foregroundStyle(Theme.label)
                    Text(autoOn ? "已开启：补签 + 社区全自动" : "已关闭：全部手动操作")
                        .scaledFont(12)
                        .foregroundStyle(Theme.secondary)
                }

                Spacer(minLength: 6)

                Toggle("自动签到与社区任务", isOn: autoBinding)
                    .labelsHidden()
                    .tint(Theme.brand)
            }
        }
    }

    private var contentCard: some View {
        AppleCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "pencil.line")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.brand)
                        .frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("社区帖子内容")
                            .scaledFont(17)
                            .foregroundStyle(Theme.label)
                        Text("社区任务用这条内容发帖，发完即删，只拿积分")
                            .scaledFont(12)
                            .foregroundStyle(Theme.secondary)
                    }
                }

                TextEditor(text: $draft)
                    .scaledFont(15)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 96)
                    .padding(10)
                    .background(
                        Theme.surfaceAlt,
                        in: RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous)
                    )

                HStack(spacing: 12) {
                    Button {
                        saveContent()
                    } label: {
                        Text("保存")
                            .scaledFont(15, weight: .semibold)
                            .foregroundStyle(AppleProColors.onAction)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(
                                Theme.brand,
                                in: RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous)
                            )
                    }
                    .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))

                    Button {
                        CommunityTask.resetPostContent()
                        draft = CommunityTask.defaultPostContent
                        showToast("已恢复默认文案")
                    } label: {
                        Text("恢复默认")
                            .scaledFont(15, weight: .semibold)
                            .foregroundStyle(Theme.secondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(
                                Theme.surfaceAlt,
                                in: RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous)
                            )
                    }
                    .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                }

                Text("默认：\(CommunityTask.defaultPostContent)")
                    .scaledFont(11)
                    .foregroundStyle(Theme.tertiary)
            }
        }
    }

    private func saveContent() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            CommunityTask.resetPostContent()
            draft = CommunityTask.defaultPostContent
            showToast("内容为空，已恢复默认文案")
        } else {
            CommunityTask.setPostContent(trimmed)
            draft = trimmed
            showToast("帖子内容已保存")
        }
    }

    private func showToast(_ text: String) {
        withAnimation(Motion.gated(Motion.spring)) { toast = text }
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            withAnimation(Motion.gated(Motion.quick)) { toast = nil }
        }
    }
}
