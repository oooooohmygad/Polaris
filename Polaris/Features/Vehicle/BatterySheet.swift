import SwiftUI

/// 电池详情（双列布局）：
/// Apple Pro 自适应实色 hero双列 + 动力电池卡（电量条+刻度+电压电流功率）
/// + 充电信息卡。
/// 用户约定：
/// - 电量曲线不显示（已按需求整体移除）；
/// - 没充电时「充电信息」卡不显示；
/// - 云端没给续航时，用「今日实测电耗 × 剩余能量」本地估算兜底：
///   电耗 = 今日用电(kWh)×1000 ÷ 今日里程(km)（rideDayInfo 实测），
///   剩余能量 = 额定容量(Ah) × 实时电压(V) × SOC，不拍脑袋设系数。
struct BatterySheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    let vehicle: Vehicle

    @State private var refreshing = false
    @State private var fetchedAt: Date?
    @State private var todayKm: Double?
    @State private var backgroundChargeLive = PolarisChargeBackgroundKeepAlive.enabled
    @ObservedObject private var rangeLearning = RangeLearningService.shared

    var body: some View {
        SheetShell(
            title: "电池",
            subtitle: vehicle.name,
            onClose: { dismiss() }
        ) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: AppleProPageLayout.sectionSpacing) {
                    if model.batteryLoading && !hasData {
                        skeleton
                    } else if !hasData {
                        empty
                    } else {
                        AppleProSectionLabel(title: "电池概览")
                        hero
                        AppleProSectionLabel(title: "动力电池")
                        powerCard
                        if charging { chargeCard }
                        AppleProSectionLabel(title: "续航自学习")
                        RangeLearningStatusCard(officialRangeKmOverride: cloudRangeKm)
                        if !healthChips.isEmpty { healthCard }
                        if hasUsage { usageCard }
                        if model.batteries.count > 1 { listCard }
                        if let error = model.batteryError, hasData {
                            SoftBanner(text: error, icon: "exclamationmark.triangle", tone: Theme.orange)
                        }
                        footer
                    }
                }
                .padding(.horizontal, Theme.page)
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
            .refreshable { await load(manual: true) }
        }
        .sheetChrome(detents: [.medium, .large])
        .task {
            await load(manual: true)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard !Task.isCancelled else { break }
                await load(manual: false)
            }
        }
    }

    // MARK: - 数据

    private var battery: BatteryInfo? { model.batteriesBelongToSelected ? model.batteries.first : nil }

    private var hasData: Bool {
        battery != nil || vehicle.socKnown || vehicle.soc > 0
    }

    private var soc: Int {
        min(max(battery?.level ?? vehicle.soc, 0), 100)
    }

    private var socPct: CGFloat { CGFloat(soc) }

    private var charging: Bool {
        battery?.isCharging ?? vehicle.isCharging
    }

    private var cloudRangeKm: Int {
        battery?.rangeKm ?? vehicle.rangeKm
    }

    private var volts: Double {
        let v = battery?.voltage ?? 0
        return v > 0 ? v : (vehicle.voltage ?? 0)
    }

    private var amps: Double? { battery?.current }

    private var watts: Double? {
        if let p = battery?.power { return p }
        if let a = amps, volts > 0 { return abs(a) * volts }
        return nil
    }

    private var temp: Double {
        let t = battery?.temperature ?? 0
        return t != 0 ? t : (vehicle.temperature ?? 0)
    }

    private var isOnline: Bool { battery?.isOnline ?? true }

    private var hasUsage: Bool {
        let today = battery?.powerUseToday ?? 0
        let month = battery?.powerUseMonth ?? 0
        let charge = battery?.powerChargeMonth ?? 0
        let count = battery?.chargeCount ?? 0
        return today > 0.05 || month > 0.05 || charge > 0.05 || count > 0
    }

    /// 今日实测电耗 Wh/km：今日用电(kWh)×1000 ÷ 今日里程(km)。
    /// 电耗越界（<10 / >80 Wh/km，极核电摩典型 20~45）视为数据不可信，返回 nil。
    private var todayConsumption: Double? {
        guard let km = todayKm, km >= 1,
              let usedKWh = battery?.powerUseToday, usedKWh >= 0.05 else { return nil }
        let consumption = usedKWh * 1000 / km
        return consumption >= 10 && consumption <= 80 ? consumption : nil
    }

    /// 本地估算续航：剩余能量(Ah×V×SOC) ÷ 今日实测电耗。数据不全或电耗越界返回 nil。
    private var estimatedRangeKm: Int? {
        guard !charging,
              let cap = battery?.capacity, cap > 0,
              volts > 0, soc > 0,
              let consumption = todayConsumption else { return nil }
        let remainWh = cap * volts * Double(soc) / 100
        let km = remainWh / consumption
        guard km > 0 else { return nil }
        return min(Int(km.rounded()), 300)
    }

    private enum RangeKind { case learned, official, estimated, none }

    private var learnedHomeRange: (value: Int, isLearned: Bool) {
        rangeLearning.homeRange(
            forVin: vehicle.vinNo,
            socPercent: soc,
            officialRangeKm: cloudRangeKm,
            packNominalWh: RangeLearningService.inferredPackWh(from: battery)
        )
    }

    /// hero 右列续航：自学习实测优先 → 官方表显 → 今日实测电耗估算兜底
    private var displayRange: (value: Int, kind: RangeKind) {
        if learnedHomeRange.isLearned, learnedHomeRange.value > 0 {
            return (learnedHomeRange.value, .learned)
        }
        if cloudRangeKm > 0 { return (cloudRangeKm, .official) }
        if let est = estimatedRangeKm { return (est, .estimated) }
        return (0, .none)
    }

    private var rangeTitle: String {
        switch displayRange.kind {
        case .learned: return "剩余可骑 · 实测"
        case .estimated: return "剩余可骑 · 估算"
        case .official, .none: return "剩余可骑"
        }
    }

    /// 充满时间两级兜底：云端文案 → chargeMinutes
    private var etaText: String {
        if let raw = battery?.etaFullText, !raw.isEmpty { return raw }
        if let m = battery?.chargeMinutes, m > 0 {
            return "约 " + minutesText(m)
        }
        return ""
    }

    /// hero 摘要行用的短文案：去掉「约」前缀控制长度，仅充电中有意义
    private var etaShort: String {
        guard charging, !etaText.isEmpty else { return "" }
        var t = etaText
        if t.hasPrefix("约 ") { t.removeFirst(2) }
        return t
    }

    private var tempText: String? {
        temp != 0 ? "\(Int(temp))°C" : nil
    }

    private var statusLabel: String {
        if charging { return "充电中" }
        if battery?.isPulledOut == true { return "电池已拔出" }
        if let text = battery?.stateText, !text.isEmpty { return text }
        return "待机"
    }

    private var updatedText: String? {
        if let remote = battery?.refreshTime, !remote.isEmpty {
            return "更新于 \(remote)"
        }
        guard let fetchedAt else { return nil }
        let s = Int(Date().timeIntervalSince(fetchedAt))
        if s < 60 { return "更新于刚刚 · 停留时每 20 秒同步" }
        let m = s / 60
        if m < 60 { return "更新于 \(m) 分钟前" }
        return "更新于 \(m / 60) 小时前"
    }

    // MARK: - Hero（Apple Pro 自适应实色；当前电量 / 剩余可骑 双列）

    private var hero: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Text("当前电量")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.secondary)
                        if charging {
                            chargePill
                        } else if statusLabel != "待机" {
                            Text(statusLabel)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.secondary)
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text("\(soc)")
                            .font(.system(size: 44, weight: .bold))
                            .foregroundStyle(AppleProBatteryStyle.metricColor(charging: charging))
                            .monospacedDigit()
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)
                        Text("%")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Theme.secondary)
                    }
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 7) {
                    Text(rangeTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(displayRange.value > 0 ? "\(displayRange.value)" : "—")
                            .font(.system(size: 44, weight: .bold))
                            .foregroundStyle(AppleProBatteryStyle.metricColor(charging: charging))
                            .monospacedDigit()
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)
                        if displayRange.value > 0 {
                            Text("km")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(Theme.secondary)
                        }
                    }
                }
            }

            heroSummary
        }
        .padding(EdgeInsets(top: 18, leading: 18, bottom: 0, trailing: 18))
        .appleProCardSurface(radius: BentoTokens.heroRadius)
    }

    /// 充电中状态徽标
    private var chargePill: some View {
        HStack(spacing: 3) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 10, weight: .bold))
            Text("充电中")
                .font(.system(size: 11, weight: .bold))
        }
        .foregroundStyle(AppleProBatteryStyle.metricColor(charging: charging))
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(AppleProColors.charge.opacity(0.12), in: Capsule())

    }

    /// 摘要行：在线状态 · 电池温度 · 充满还需（顶部细分隔线）
    private var heroSummary: some View {
        HStack(spacing: 6) {
            onlineDot
            Text(isOnline ? "车辆在线" : "车辆离线")
            if let tempText {
                heroSep
                Text("电池温度 \(tempText)")
            }
            if !etaShort.isEmpty {
                heroSep
                Text("充满还需 \(etaShort)")
            }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(Theme.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 11)
        .padding(.top, 12)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.separator).frame(height: 1)
        }
    }

    private var heroSep: some View {
        Text("·").foregroundStyle(Theme.secondary)
    }

    private var onlineDot: some View {
        Circle()
            .fill(isOnline ? AppleProColors.charge : AppleProColors.warning)
            .frame(width: 7, height: 7)
            .background(
                Circle()
                    .fill((isOnline ? AppleProColors.charge : AppleProColors.warning).opacity(0.28))
                    .frame(width: 12, height: 12)
            )
    }

    // MARK: - 动力电池卡（电量条 + 刻度 + 电压/电流/功率 + 今日电耗）

    private var barGradient: LinearGradient {
        AppleProBatteryStyle.barGradient(charging: charging)
    }

    private var powerCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("动力电池")
                    .font(.system(size: 15, weight: .bold))
                Spacer()
                Text(tempText != nil ? "温度 \(tempText!)" : "实时工况")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.tertiary)
            }

            // 电量条 + 液位端小三角
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Theme.surfaceAlt)
                        .frame(height: 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(barGradient)
                        .frame(width: max(10, geo.size.width * socPct / 100), height: 10)
                    DownTriangle()
                        .fill(Theme.tertiary)
                        .frame(width: 10, height: 6)
                        .offset(
                            x: min(max(0, geo.size.width * socPct / 100 - 5), max(0, geo.size.width - 10)),
                            y: 12
                        )
                }
            }
            .frame(height: 18)
            .padding(.top, 14)

            // 刻度
            HStack {
                Text("0"); Text("25").frame(maxWidth: .infinity); Text("50").frame(maxWidth: .infinity)
                Text("75").frame(maxWidth: .infinity); Text("100")
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(Theme.tertiary)
            .padding(.top, 7)

            // 电压 / 电流 / 功率
            HStack(spacing: 0) {
                meterCell("电压", volts > 0 ? String(format: "%.1f V", volts) : "—")
                Rectangle().fill(Theme.separator.opacity(0.6)).frame(width: 1, height: 26)
                meterCell("电流", amps.flatMap { abs($0) > 0.001 ? String(format: "%.1f A", $0) : nil } ?? "—")
                Rectangle().fill(Theme.separator.opacity(0.6)).frame(width: 1, height: 26)
                meterCell("功率", watts.flatMap { abs($0) > 0.5 ? "\(Int($0.rounded())) W" : nil } ?? "—")
            }
            .padding(.top, 13)

            if displayRange.kind == .learned {
                HStack(spacing: 4) {
                    Image(systemName: "gauge.medium")
                        .font(.system(size: 10, weight: .semibold))
                    if let whPerKm = rangeLearning.effectiveWhPerKm {
                        Text("自学习电耗 \(String(format: "%.1f", whPerKm)) Wh/km")
                    } else {
                        Text("已学习 \(max(rangeLearning.sampleCount, 1)) km")
                    }
                    if cloudRangeKm > 0 {
                        Text("· 官方表显 \(cloudRangeKm) km")
                    }
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 10)
            } else if let consumption = todayConsumption {
                HStack(spacing: 4) {
                    Image(systemName: "gauge.medium")
                        .font(.system(size: 10, weight: .semibold))
                    Text("今日电耗 \(String(format: "%.1f", consumption)) Wh/km")
                    if let est = estimatedRangeKm {
                        Text("· 剩余能量估算续航 \(est) km")
                    }
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 10)
            }
        }
        .padding(EdgeInsets(top: 15, leading: 16, bottom: 14, trailing: 16))
        .appleProCardSurface(radius: Theme.cardRadius)
    }

    private func meterCell(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.tertiary)
            Text(value)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Theme.label)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 充电信息卡（仅充电时显示）

    private var chargeCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0x4ADE80), Color(hex: 0x30D158)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 30, height: 30)
                    .overlay {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                    }
                Text("充电信息")
                    .font(.system(size: 15, weight: .bold))
                Spacer()
                HStack(spacing: 4) {
                    Circle().fill(Theme.green).frame(width: 6, height: 6)
                    Text("充电中")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.green)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Theme.green.opacity(0.12), in: Capsule())
            }
            HStack(spacing: 0) {
                chargeStat(battery?.chargeTimeString.flatMap { $0.isEmpty ? nil : $0 } ?? "—", "已充电时长")
                Rectangle().fill(Theme.separator).frame(width: 1, height: 26)
                chargeStat(etaText.isEmpty ? "—" : etaText, "预计充满")
            }
            .padding(.top, 13)

            Rectangle()
                .fill(Theme.separator)
                .frame(height: 0.5)
                .padding(.top, 12)

            Toggle(isOn: Binding(
                get: { backgroundChargeLive },
                set: { value in
                    backgroundChargeLive = value
                    PolarisChargeBackgroundKeepAlive.enabled = value
                    if value && charging && soc < 100 {
                        PolarisChargeBackgroundKeepAlive.shared.setChargingActive(true)
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("锁屏实时刷新至 100%")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.label)
                    Text("锁屏/切后台时持续更新灵动岛，充满 100% 自动停止")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiary)
                }
            }
            .tint(Theme.green)
            .padding(.top, 10)
        }
        .padding(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
        .appleProCardSurface(radius: Theme.cardRadius)
    }

    private func chargeStat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(size: 16, weight: .heavy))
                .foregroundStyle(Theme.label)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.tertiary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 健康 / 用电 / 电池组

    private var healthCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("健康")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.tertiary)
                .padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(Array(healthChips.enumerated()), id: \.element.title) { index, chip in
                    if index > 0 { HairLine() }
                    HStack {
                        Image(systemName: chip.icon)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(chip.color)
                            .frame(width: 20)
                        Text(chip.title)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Theme.label)
                        Spacer()
                        Text(chip.unit.map { "\(chip.value) \($0)" } ?? chip.value)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.secondary)
                            .monospacedDigit()
                    }
                    .padding(.vertical, 10)
                }
            }
            .padding(.horizontal, 14)
            .appleProCardSurface(radius: Theme.cardRadius)
        }
    }

    private var healthChips: [(title: String, value: String, unit: String?, icon: String, color: Color)] {
        var rows: [(String, String, String?, String, Color)] = []
        if let soh = battery?.soh, soh > 0 {
            rows.append(("健康度", String(format: "%.0f", soh), "%", "heart.fill", Theme.green))
        }
        if let score = battery?.score {
            let trimmed = score.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty, trimmed != "0", Int(trimmed) == nil {
                rows.append(("状态评分", trimmed, nil, "star.fill", Theme.orange))
            }
        }
        if let cycles = battery?.cycleCount ?? vehicle.cycleCount, cycles > 0 {
            rows.append(("循环次数", "\(cycles)", "次", "arrow.triangle.2.circlepath", Theme.indigo))
        }
        if let cap = battery?.capacity, cap > 0 {
            rows.append(("额定容量", String(format: "%.1f", cap), "Ah", "battery.100percent", Theme.teal))
        }
        return rows
    }

    private var usageCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("用电")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.tertiary)
                .padding(.horizontal, 4)
            VStack(spacing: 0) {
                if let v = battery?.powerUseToday, v > 0.05 {
                    usageRow("今日用电", String(format: "%.1f 度", v))
                }
                if let v = battery?.powerUseMonth, v > 0.05 {
                    HairLine()
                    usageRow("本月用电", String(format: "%.1f 度", v))
                }
                if let v = battery?.powerChargeMonth, v > 0.05 {
                    HairLine()
                    usageRow("本月充电量", String(format: "%.1f 度", v))
                }
                if let n = battery?.chargeCount, n > 0 {
                    HairLine()
                    usageRow("本月充电次数", "\(n) 次")
                }
            }
            .padding(.horizontal, 14)
            .appleProCardSurface(radius: Theme.cardRadius)
        }
    }

    private func usageRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.label)
            Spacer()
            Text(value)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.secondary)
                .monospacedDigit()
        }
        .padding(.vertical, 10)
    }

    private var listCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("电池组")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.tertiary)
                Spacer()
                Text("共 \(model.batteries.count) 组")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(Array(model.batteries.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { HairLine() }
                    HStack {
                        Text(item.name)
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.label)
                        Spacer()
                        Text("\(item.level)%")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.secondary)
                            .monospacedDigit()
                    }
                    .padding(.vertical, 10)
                }
            }
            .padding(.horizontal, 14)
            .appleProCardSurface(radius: Theme.cardRadius)
        }
    }

    @ViewBuilder
    private var footer: some View {
        if refreshing || model.batteryLoading {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("正在同步云端数据…")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
        } else if let stamp = updatedText {
            Text(stamp)
                .font(.system(size: 12))
                .foregroundStyle(Theme.tertiary)
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
        }
    }

    // MARK: - 空 / 骨架

    private var skeleton: some View {
        VStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: 0x0F3D74), Color(hex: 0x0B6BCB)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(height: 170)
            SkeletonBar(height: 96, radius: 4)
        }
        .allowsHitTesting(false)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "battery.0percent")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(Theme.tertiary)
                .padding(.top, 8)
            Text(model.batteryError ?? "暂无电池数据")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Theme.label)
            Text("车辆上报后这里会展示电量、续航与电压电流")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
            Button {
                Task { await load(manual: true) }
            } label: {
                Text(refreshing ? "读取中…" : "重新加载")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 124, height: 40)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Theme.brand)
                    )
            }
            .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
            .disabled(refreshing)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .appleProCardSurface(radius: Theme.cardRadius)
    }

    // MARK: - 加载（电池 + 今日里程并行，20 秒轮询）

    private func load(manual: Bool) async {
        if manual { refreshing = true }
        let quietLoad = !manual && hasData
        async let batteryTask: Void = model.loadBattery(vin: vehicle.vinNo, quiet: quietLoad)
        async let rideTask: Void = loadTodayKm()
        _ = await (batteryTask, rideTask)
        RangeLearningService.shared.updateOfficialVehicle(
            vin: vehicle.vinNo,
            rangeKm: cloudRangeKm,
            socPercent: soc
        )
        RangeLearningService.shared.ingestCloudBattery(
            vin: vehicle.vinNo,
            battery: battery,
            todayKm: todayKm
        )
        fetchedAt = Date()
        if manual { refreshing = false }
    }

    /// 今日骑行里程（rideDayInfo 单接口）：本地续航估算的分母
    private func loadTodayKm() async {
        guard !vehicle.vinNo.isEmpty else { return }
        todayKm = await RideTrackService.daySummary(vin: vehicle.vinNo)?.mileage
    }

    private func minutesText(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) 分钟" }
        let h = minutes / 60
        let m = minutes % 60
        return m == 0 ? "\(h) 小时" : "\(h) 小时 \(m) 分"
    }
}

/// 倒三角（电量条液位端标记）
private struct DownTriangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
