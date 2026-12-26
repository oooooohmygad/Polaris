import SwiftUI

/// 续航自学习完整状态卡片（用于电池详情页与独立详情弹窗）。
/// 真实呈现：0% → 100% 学习进度、已学里程、综合电耗（长期习惯 + 近期动态）、满电电池规格与重置入口。
struct RangeLearningStatusCard: View {
    @ObservedObject private var service = RangeLearningService.shared
    @ObservedObject private var keepAlive = RideLearningKeepAlive.shared
    /// 可选传入当前页的官方表显续航（km），未传时读取服务内缓存的车辆首页官方续航
    var officialRangeKmOverride: Int? = nil

    @State private var showDetails = false
    @State private var confirmReset = false
    @State private var showBatterySpecSheet = false
    @State private var draftVoltageV: Double = 72
    @State private var draftCapacityAh: Double = 60
    @State private var draftCapacityText: String = "60"
    @State private var capacityInputError: String? = nil

    private var progress: RangeLearner.LearningProgress { service.progress }
    private var officialKm: Int { officialRangeKmOverride ?? service.officialRangeKm }
    private var hasAnySample: Bool {
        progress.totalSampleCount > 0 || progress.effectiveLearnedKm > 0.05
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow
            if let switchSummary = progress.lastSwitchSummary, !switchSummary.isEmpty {
                switchNoticeBanner(switchSummary)
            }
            progressBlock
            statsRow
            batterySpecRow
            backgroundLearningRow
            detailsDisclosure
            if hasAnySample {
                resetRow
            }
        }
        .padding(EdgeInsets(top: 15, leading: 16, bottom: 14, trailing: 16))
        .appleProCardSurface(radius: Theme.cardRadius)
        .onAppear {
            service.reloadBatterySettings()
        }
        .sheet(isPresented: $showBatterySpecSheet) {
            batterySpecSheet
        }
        .confirmationDialog("重置当前车辆续航学习记录？", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("清空并重新学习", role: .destructive) {
                service.resetCurrentVehicleLearning()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清空骑行能耗样本并从 0% 重新学习（保留已设置的电池电压与容量），学满 100% 前暂用极核云端续航。")
        }
    }

    // MARK: - 顶栏状态

    private var headerRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(AppleProColors.onAction)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(progress.isReady ? AppleProColors.charge : AppleProColors.action)
                )
            VStack(alignment: .leading, spacing: 1) {
                Text("续航自学习")
                    .scaledFont(15, weight: .bold)
                    .foregroundStyle(Theme.label)
                Text(progress.activeTrackTitle)
                    .scaledFont(11, weight: .medium)
                    .foregroundStyle(Theme.tertiary)
            }
            Spacer(minLength: 6)
            Text(progress.isReady ? "已启用实测" : "学习中 · 暂用云端")
                .scaledFont(11, weight: .bold)
                .foregroundStyle(progress.isReady ? AppleProColors.charge : AppleProColors.action)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    (progress.isReady ? AppleProColors.charge : AppleProColors.action).opacity(0.12),
                    in: Capsule()
                )
        }
    }

    // MARK: - 配置变更自动切档提示

    private func switchNoticeBanner(_ text: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .scaledFont(11.5, weight: .bold)
                .foregroundStyle(AppleProColors.action)
            Text(text)
                .scaledFont(11, weight: .medium)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(AppleProColors.action.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: - 进度条与百分比（真实 0% → 100%）

    private var progressBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(progress.isReady ? "学习完成" : "学习进度")
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(Theme.secondary)
                Spacer()
                Text("\(progress.progressPercent)%")
                    .scaledFont(13, weight: .bold, design: .rounded)
                    .monospacedDigit()
                    .foregroundStyle(progress.isReady ? AppleProColors.charge : AppleProColors.action)
                Text(progressDetailText)
                    .scaledFont(11.5, weight: .medium)
                    .monospacedDigit()
                    .foregroundStyle(Theme.tertiary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Theme.surfaceAlt)
                    Capsule()
                        .fill(progress.isReady ? AppleProColors.charge : AppleProColors.action)
                        .frame(width: max(progress.progressRatio > 0 ? 6 : 0, geo.size.width * min(1, max(0, progress.progressRatio))))
                        .animation(Motion.gated(.easeOut(duration: 0.25)), value: progress.progressRatio)
                }
            }
            .frame(height: 6)
        }
    }

    private var progressDetailText: String {
        let learned = progress.effectiveLearnedKm
        let kmStr = learned < 10 ? String(format: "%.2f", learned) : String(format: "%.1f", learned)
        if progress.isReady {
            return "· 已累计 \(kmStr) km"
        }
        return String(format: "· %@ / %.0f km", kmStr, progress.requiredKm)
    }

    // MARK: - 三列核心指标

    private var statsRow: some View {
        HStack(spacing: 0) {
            statCell(
                title: "已学里程",
                value: {
                    let km = progress.effectiveLearnedKm
                    return km > 0 && km < 10 ? String(format: "%.2f km", km) : String(format: "%.1f km", km)
                }(),
                sub: progress.isReady
                    ? "已采 \(progress.liveSampleCount) 段"
                    : String(format: "还差 %.1f km 达标", progress.remainingKmToReady)
            )
            Rectangle().fill(Theme.separator).frame(width: 1, height: 28)
            statCell(
                title: "综合电耗",
                value: middleMetricValue,
                sub: middleMetricSub
            )
            Rectangle().fill(Theme.separator).frame(width: 1, height: 28)
            statCell(
                title: progress.isReady ? "满电预估" : "当前兜底",
                value: rightMetricValue,
                sub: rightMetricSub
            )
        }
        .padding(.vertical, 8)
        .background(Theme.surfaceAlt.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var middleMetricValue: String {
        if let wh = progress.effectiveWhPerKm {
            return String(format: "%.1f Wh", wh)
        }
        if let kpp = progress.effectiveKmPerPercent {
            return String(format: "%.2f km/%%", kpp)
        }
        return "--"
    }

    private var middleMetricSub: String {
        if let kpp = progress.effectiveKmPerPercent {
            return String(format: "1%% 约 %.2f km", kpp)
        }
        return "骑行中自动采集"
    }

    private var rightMetricValue: String {
        if progress.isReady, let full = progress.totalRangeKm, full > 0 {
            return String(format: "%.0f km", full)
        }
        if let km = service.displayRangeKm, km > 0 {
            return String(format: "%.0f km", km)
        }
        if officialKm > 0 {
            return "\(officialKm) km"
        }
        return "--"
    }

    private var rightMetricSub: String {
        if progress.isReady {
            return "100% 满电实测"
        }
        if officialKm > 0 || (service.displayRangeKm ?? 0) > 0 {
            return "极核云端兜底"
        }
        return "等待数据"
    }

    private func statCell(title: String, value: String, sub: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .scaledFont(11, weight: .medium)
                .foregroundStyle(Theme.tertiary)
            Text(value)
                .scaledFont(14, weight: .bold, design: .rounded)
                .monospacedDigit()
                .foregroundStyle(Theme.label)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(sub)
                .scaledFont(11, weight: .medium)
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 电池总容量规格（自动同步设置里的三元/铁锂 + 电压 + 容量，也支持手动覆盖）

    private var batterySpecRow: some View {
        Button {
            prepareBatterySpecDraft()
            showBatterySpecSheet = true
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("电池满电总容量")
                            .scaledFont(12.5, weight: .semibold)
                            .foregroundStyle(Theme.label)
                        Text(packSourceBadgeText)
                            .scaledFont(11, weight: .bold)
                            .foregroundStyle(packSourceBadgeColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(packSourceBadgeColor.opacity(0.12), in: Capsule())
                    }
                    Text(packSpecSubtitle)
                        .scaledFont(11, weight: .medium)
                        .monospacedDigit()
                        .foregroundStyle(progress.estimatedPackWh == nil ? AppleProColors.warning : Theme.tertiary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(Theme.surfaceAlt.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
    }

    private var packSourceBadgeText: String {
        switch progress.packEnergySource {
        case .manual: return "手动校准"
        case .bms: return "保护板直读"
        case .batterySettings: return "电量源设置"
        case .cloudOrInferred: return "云端参考"
        case .unknown: return "待确认"
        }
    }

    private var packSourceBadgeColor: Color {
        switch progress.packEnergySource {
        case .manual, .bms, .batterySettings: return AppleProColors.charge
        case .cloudOrInferred: return AppleProColors.action
        case .unknown: return AppleProColors.warning
        }
    }

    private static func formatCapacityAh(_ ah: Double) -> String {
        let rounded = (ah * 100).rounded() / 100
        if abs(rounded - rounded.rounded()) < 0.005 {
            return String(format: "%.0f", rounded)
        }
        if abs(rounded * 10 - (rounded * 10).rounded()) < 0.05 {
            return String(format: "%.1f", rounded)
        }
        return String(format: "%.2f", rounded)
    }

    private static func formatVoltageV(_ v: Double) -> String {
        abs(v - v.rounded()) < 0.05 ? String(format: "%.0f", v) : String(format: "%.1f", v)
    }

    private var packSpecSubtitle: String {
        let whText = progress.estimatedPackWh.map { String(format: "%.0f Wh", $0) }
        let chemPart = progress.batteryChemistryLabel.map { " · \($0)" } ?? ""
        switch progress.packEnergySource {
        case .manual(let v, let ah):
            return "\(Self.formatVoltageV(v))V · \(Self.formatCapacityAh(ah))Ah\(chemPart)（\(whText ?? "--")）· 已手动覆盖"
        case .bms(let v, let ah):
            if let v, let ah {
                return "\(Self.formatVoltageV(v))V · \(Self.formatCapacityAh(ah))Ah\(chemPart)（\(whText ?? "--")）· 来自蓝牙保护板/计量模块"
            }
            return "\(whText ?? "--")\(chemPart) · 来自蓝牙保护板/计量模块"
        case .batterySettings(let v, let ah, let chem):
            let c = chem.map { " · \($0)" } ?? chemPart
            return "\(Self.formatVoltageV(v))V · \(Self.formatCapacityAh(ah))Ah\(c)（\(whText ?? "--")）· 自动同步自电量源设置"
        case .cloudOrInferred:
            return "\(whText ?? "--") · 如改装锂电请在电池设置或点此确认电压与安时"
        case .unknown:
            return "未识别到电池容量 · 请在电量源设置或点此设定电压与安时"
        }
    }

    private func prepareBatterySpecDraft() {
        switch progress.packEnergySource {
        case .manual(let v, let ah):
            draftVoltageV = v
            draftCapacityAh = ah
        case .bms(let v, let ah):
            draftVoltageV = v ?? 72
            draftCapacityAh = ah ?? 60
        case .batterySettings(let v, let ah, _):
            draftVoltageV = v
            draftCapacityAh = ah
        case .cloudOrInferred, .unknown:
            if let v = service.profile.manualPackVoltageV ?? service.profile.bmsPackVoltageV {
                draftVoltageV = v
            } else {
                draftVoltageV = 72
            }
            if let ah = service.profile.manualPackCapacityAh ?? service.profile.bmsPackCapacityAh {
                draftCapacityAh = ah
            } else if let wh = progress.estimatedPackWh, wh >= 500 {
                draftCapacityAh = max(5, min(500, (wh / draftVoltageV * 10).rounded() / 10))
            } else {
                draftCapacityAh = 60
            }
        }
        draftCapacityText = Self.formatCapacityAh(draftCapacityAh)
        capacityInputError = nil
    }

    private func parseDraftCapacityAh() -> Double? {
        let normalized = draftCapacityText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "，", with: ".")
            .replacingOccurrences(of: ",", with: ".")
        guard let value = Double(normalized), value.isFinite, (5.0...500.0).contains(value) else {
            return nil
        }
        return (value * 100).rounded() / 100
    }

    private var batterySpecSheet: some View {
        let effectiveAh = parseDraftCapacityAh() ?? draftCapacityAh
        let totalWh = draftVoltageV * effectiveAh
        let previewFullKm: Double? = {
            guard progress.isReady, let whPerKm = progress.effectiveWhPerKm, whPerKm > 0 else { return nil }
            return totalWh / whPerKm
        }()
        let sliderBinding = Binding<Double>(
            get: { min(max(effectiveAh, 10), 250) },
            set: { newVal in
                let rounded = newVal.rounded()
                draftCapacityAh = rounded
                draftCapacityText = Self.formatCapacityAh(rounded)
                capacityInputError = nil
            }
        )
        let capacityPresets: [Double] = [20, 32, 45, 60, 80, 100, 120, 140]

        return NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("标称电压平台")
                                .font(Theme.headline)
                                .foregroundStyle(Theme.label)
                            HStack(spacing: 8) {
                                ForEach([48.0, 60.0, 72.0, 84.0, 96.0], id: \.self) { v in
                                    let selected = abs(draftVoltageV - v) < 1
                                    Button {
                                        draftVoltageV = v
                                    } label: {
                                        Text("\(Int(v))V")
                                            .scaledFont(13, weight: .bold, design: .rounded)
                                            .frame(maxWidth: .infinity)
                                            .frame(minHeight: 44)
                                            .foregroundStyle(selected ? AppleProColors.onAction : Theme.label)
                                            .background(
                                                selected ? Theme.brand : Theme.surfaceAlt,
                                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            )
                                    }
                                    .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                                }
                            }
                        }
                    }

                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                Text("电池容量")
                                    .font(Theme.headline)
                                    .foregroundStyle(Theme.label)
                                Spacer()
                                HStack(spacing: 6) {
                                    TextField("如 116.9", text: $draftCapacityText)
                                        .keyboardType(.decimalPad)
                                        .multilineTextAlignment(.trailing)
                                        .scaledFont(17, weight: .bold, design: .rounded)
                                        .monospacedDigit()
                                        .foregroundStyle(Theme.brand)
                                        .frame(width: 96)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .onChange(of: draftCapacityText) { _, newValue in
                                            let normalized = newValue
                                                .trimmingCharacters(in: .whitespacesAndNewlines)
                                                .replacingOccurrences(of: "，", with: ".")
                                                .replacingOccurrences(of: ",", with: ".")
                                            if let parsed = Double(normalized), parsed.isFinite, (5.0...500.0).contains(parsed) {
                                                draftCapacityAh = (parsed * 100).rounded() / 100
                                                capacityInputError = nil
                                            }
                                        }
                                    Text("Ah")
                                        .scaledFont(14, weight: .bold, design: .rounded)
                                        .foregroundStyle(Theme.secondary)
                                }
                            }
                            Text("支持自定义输入任意整数或小数（5 ~ 500 Ah，如 116.9、117、120、140）")
                                .scaledFont(11)
                                .foregroundStyle(Theme.tertiary)
                            if let capacityInputError {
                                Text(capacityInputError)
                                    .scaledFont(11.5, weight: .semibold)
                                    .foregroundStyle(AppleProColors.danger)
                            }
                            Slider(value: sliderBinding, in: 10...250, step: 1)
                                .tint(Theme.brand)
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                                ForEach(capacityPresets, id: \.self) { ah in
                                    let selected = abs(effectiveAh - ah) < 0.05
                                    Button {
                                        draftCapacityAh = ah
                                        draftCapacityText = Self.formatCapacityAh(ah)
                                        capacityInputError = nil
                                    } label: {
                                        Text("\(Int(ah))Ah")
                                            .scaledFont(12, weight: .semibold, design: .rounded)
                                            .frame(maxWidth: .infinity)
                                            .frame(minHeight: 44)
                                            .foregroundStyle(selected ? AppleProColors.onAction : Theme.label)
                                            .background(
                                                selected ? Theme.brand : Theme.surfaceAlt,
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            )
                                    }
                                    .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                                }
                            }
                        }
                    }

                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("满电总能量（0%～100%）")
                                    .scaledFont(13, weight: .semibold)
                                    .foregroundStyle(Theme.secondary)
                                Spacer()
                                Text(String(format: "%.0f Wh", totalWh))
                                    .scaledFont(16, weight: .bold, design: .rounded)
                                    .monospacedDigit()
                                    .foregroundStyle(Theme.label)
                            }
                            if let previewFullKm, let whPerKm = progress.effectiveWhPerKm {
                                HStack {
                                    Text(String(format: "按实测综合电耗 %.1f Wh/km", whPerKm))
                                        .scaledFont(12)
                                        .foregroundStyle(Theme.tertiary)
                                    Spacer()
                                    Text(String(format: "满电约 %.0f km", previewFullKm))
                                        .scaledFont(13, weight: .bold, design: .rounded)
                                        .monospacedDigit()
                                        .foregroundStyle(AppleProColors.charge)
                                }
                            }
                        }
                    }

                    Button {
                        guard let parsedAh = parseDraftCapacityAh() else {
                            capacityInputError = "请输入 5 ~ 500 之间的有效数字（支持小数，如 116.9）"
                            return
                        }
                        draftCapacityAh = parsedAh
                        service.setManualBatterySpec(
                            voltageV: draftVoltageV,
                            capacityAh: parsedAh
                        )
                        showBatterySpecSheet = false
                    } label: {
                        Text("保存电池规格")
                            .scaledFont(15, weight: .bold)
                            .foregroundStyle(AppleProColors.onAction)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 46)
                            .background(Theme.brand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))

                    if case .manual = progress.packEnergySource {
                        Button(role: .destructive) {
                            service.setManualBatterySpec(voltageV: nil, capacityAh: nil)
                            showBatterySpecSheet = false
                        } label: {
                            Text("恢复自动同步（保护板 / 电量源设置）")
                                .scaledFont(13.5, weight: .semibold)
                                .foregroundStyle(AppleProColors.danger)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .padding(.horizontal, Theme.page)
                .padding(.vertical, 12)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("电池满电总容量")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { showBatterySpecSheet = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - 后台持续学习开关

    private var backgroundLearningRow: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("后台持续学习")
                        .scaledFont(12.5, weight: .semibold)
                        .foregroundStyle(Theme.label)
                    if keepAlive.isRunning {
                        Text("采集中")
                            .scaledFont(11, weight: .bold)
                            .foregroundStyle(AppleProColors.charge)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(AppleProColors.charge.opacity(0.12), in: Capsule())
                    }
                }
                Text(backgroundLearningSubtitle)
                    .scaledFont(11, weight: .medium)
                    .foregroundStyle(keepAlive.isEnabled && keepAlive.isAuthorizationDenied ? AppleProColors.warning : Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("后台持续学习", isOn: $keepAlive.isEnabled)
                .labelsHidden()
                .tint(Theme.brand)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(Theme.surfaceAlt.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var backgroundLearningSubtitle: String {
        if !keepAlive.isEnabled {
            return "仅前台采集，切后台后暂停实时积分"
        }
        if keepAlive.isAuthorizationDenied {
            return "需在系统设置允许「使用 App 期间」定位权限以维持后台采集"
        }
        if keepAlive.isRunning {
            return "后台保活运行中 · 切后台或锁屏将继续积分，静置 10 分钟自动释放"
        }
        return "连上控制器或 BMS/计量模块后，切后台或锁屏继续采集，静置 10 分钟释放"
    }

    // MARK: - 能耗学习明细（长期习惯 + 近期动态窗口）

    private var detailsDisclosure: some View {
        DisclosureGroup(isExpanded: $showDetails) {
            VStack(spacing: 7) {
                detailRow(
                    title: "长期习惯电耗",
                    value: progress.longTermWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "待采集"
                )
                detailRow(
                    title: "近期动态电耗（近 12 km）",
                    value: progress.recentWhPerKm.map { String(format: "%.1f Wh/km", $0) } ?? "待采集"
                )
                detailRow(
                    title: "每 1% 电量实测里程",
                    value: progress.effectiveKmPerPercent.map { String(format: "%.2f km", $0) } ?? "待采集"
                )
                if progress.pendingKm >= 0.02 {
                    detailRow(
                        title: "进行中尾段缓冲",
                        value: String(format: "%.2f km（自动续接不丢）", progress.pendingKm)
                    )
                }
                if let packWh = progress.estimatedPackWh {
                    detailRow(
                        title: "满电总能量（0%～100%）",
                        value: String(format: "%.0f Wh", packWh)
                    )
                }
                if let fp = progress.fingerprint, fp.hasAnyIdentity {
                    detailRow(
                        title: "当前配置指纹",
                        value: fp.displayLabel
                    )
                }
                if progress.archivedProfileCount > 0 {
                    detailRow(
                        title: "已归档历史配置",
                        value: "\(progress.archivedProfileCount) 组（切回自动恢复）"
                    )
                }
                Text("学满 20 km（100%）后正式启用实测续航；长期窗口记住你的日常风格，近期窗口自动适应临时载重与路况变化，无需手动切换。")
                    .scaledFont(11)
                    .foregroundStyle(Theme.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 2)
            }
            .padding(.top, 8)
        } label: {
            Text("能耗模型明细（长期习惯 + 近期动态）")
                .scaledFont(12, weight: .semibold)
                .foregroundStyle(Theme.secondary)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .tint(Theme.secondary)
    }

    private func detailRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
                .scaledFont(11.5, weight: .medium)
                .foregroundStyle(Theme.secondary)
            Spacer(minLength: 6)
            Text(value)
                .scaledFont(11.5, weight: .semibold, design: .monospaced)
                .monospacedDigit()
                .foregroundStyle(Theme.label)
        }
        .padding(.vertical, 1)
    }

    private var resetRow: some View {
        HStack {
            Text("重置仅清空骑行样本，保留已设电池规格")
                .scaledFont(11)
                .foregroundStyle(Theme.tertiary)
            Spacer()
            Button("重置样本") {
                confirmReset = true
            }
            .scaledFont(11.5, weight: .semibold)
            .foregroundStyle(AppleProColors.danger)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .padding(.top, 2)
    }
}

/// 紧凑型续航自学习状态入口行（用于 CarPlay 叠画设置、BMS 设置、仪表电池设置）。
/// 一眼可见 0%→100% 学习进度与当前续航来源（实测 / 暂用云端），点击弹出完整明细页。
struct RangeLearningSummaryRow: View {
    @ObservedObject private var service = RangeLearningService.shared
    @State private var showDetail = false

    private var progress: RangeLearner.LearningProgress { service.progress }

    var body: some View {
        Button {
            showDetail = true
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(progress.isReady ? AppleProColors.charge : AppleProColors.action)
                    Text("续航自学习")
                        .scaledFont(13, weight: .bold)
                        .foregroundStyle(Theme.label)
                    Spacer(minLength: 4)
                    Text(badgeText)
                        .scaledFont(11, weight: .bold, design: .rounded)
                        .monospacedDigit()
                        .foregroundStyle(progress.isReady ? AppleProColors.charge : AppleProColors.action)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            (progress.isReady ? AppleProColors.charge : AppleProColors.action).opacity(0.12),
                            in: Capsule()
                        )
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.tertiary)
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.surfaceAlt)
                        Capsule()
                            .fill(progress.isReady ? AppleProColors.charge : AppleProColors.action)
                            .frame(width: max(progress.progressRatio > 0 ? 5 : 0, geo.size.width * min(1, max(0, progress.progressRatio))))
                    }
                }
                .frame(height: 4)

                Text(summaryText)
                    .scaledFont(11, weight: .medium)
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(11)
            .background(Theme.surfaceAlt.opacity(0.6), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
        .sheet(isPresented: $showDetail) {
            RangeLearningDetailSheet()
        }
    }

    private var badgeText: String {
        progress.isReady ? "已启用实测" : "学习中 \(progress.progressPercent)%"
    }

    private var summaryText: String {
        let learnedKm = progress.effectiveLearnedKm
        let kmStr = learnedKm < 10 ? String(format: "%.2f", learnedKm) : String(format: "%.1f", learnedKm)
        if progress.isReady {
            let rangePart = service.displayRangeKm.map { String(format: "当前实测 %.0f km", $0) } ?? "已启用实测续航"
            return "已学 \(kmStr) km · \(progress.liveSampleCount) 段实测 · \(rangePart)"
        }
        let fallbackPart: String = {
            if let km = service.displayRangeKm, km > 0 {
                return String(format: "暂用云端 %.0f km", km)
            }
            if service.officialRangeKm > 0 {
                return "暂用云端 \(service.officialRangeKm) km"
            }
            return "学满前暂用极核云端续航"
        }()
        return String(format: "已学 %@ / %.0f km（%d%%）· %@", kmStr, progress.requiredKm, progress.progressPercent, fallbackPart)
    }
}

/// 续航自学习详情弹窗（从各设置页点入，查看完整学习进度与长期/近期电耗）
struct RangeLearningDetailSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    RangeLearningStatusCard()

                    VStack(alignment: .leading, spacing: 6) {
                        Text("学习与回落说明")
                            .scaledFont(13, weight: .bold)
                            .foregroundStyle(Theme.label)
                        Text("• 需累计真实有效骑行满 20 km（学习进度达 100%）后正式启用实测续航；未满 100% 或无法推算时自动回落极核云端续航；")
                        Text("• 满电总能量直接同步自电池设置（三元锂/磷酸铁锂 + 电压 + 容量）与蓝牙保护板，按完整 0%～100% 计算，不扣低电余量；")
                        Text("• 采用「长期习惯 + 近期动态窗口」双窗自学习，自动适应激烈满把、临时载重与季节变化，绝不混入极核云端旧数据。")
                    }
                    .scaledFont(12)
                    .foregroundStyle(Theme.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .appleProCardSurface(radius: Theme.cardRadius)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("续航自学习")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
