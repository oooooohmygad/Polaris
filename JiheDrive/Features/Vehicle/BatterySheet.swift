import SwiftUI

/// 电池详情：状态色渐变主卡（充电呼吸、低电红橙）做主视觉，白色大数字 SOC 仪表
/// + 续航 + 玻璃质感四格实时工况；充电中追加进度扫光条卡片；下方一张合并的「用电·健康」卡。
/// 数据能力保持：今日实测电耗本地估算续航、电池已拔出状态、云端/本地两级兜底。
/// 约定：没充电不显示充电信息卡；云端没给续航时用
/// 「今日实测电耗 × 剩余能量」本地估算（电耗 = 今日用电 kWh×1000 ÷ 今日里程 km，
/// rideDayInfo 已被网关单独拒绝；剩余能量 = 额定容量 Ah × 实时电压 V × SOC），不设拍脑袋系数。
struct BatterySheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let vehicle: Vehicle

    @State private var refreshing = false
    @State private var fetchedAt: Date?
    @State private var todayKm: Double?
    @State private var heroPulse = false

    var body: some View {
        SheetShell(
            title: "电池",
            subtitle: "\(vehicle.name) · 电量与充电",
            onClose: { dismiss() }
        ) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    if model.batteryLoading && !hasData {
                        skeleton
                    } else if !hasData {
                        empty
                    } else {
                        hero
                        if charging { chargeCard }
                        if !healthChips.isEmpty || hasUsage { statsCard }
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

    // 只认属于当前选中车的电池：切车瞬间不能把上一台车的电压/充电态显示过来
    private var battery: BatteryInfo? { model.batteriesBelongToSelected ? model.batteries.first : nil }

    private var hasData: Bool {
        battery != nil || vehicle.socKnown || vehicle.soc > 0
    }

    private var soc: Int {
        min(max(battery?.level ?? vehicle.soc, 0), 100)
    }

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

    /// hero 右列续航：云端优先，缺失回落本地估算
    private var displayRange: (value: Int, estimated: Bool) {
        if cloudRangeKm > 0 { return (cloudRangeKm, false) }
        if let est = estimatedRangeKm { return (est, true) }
        return (0, false)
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

    // MARK: - 主视觉（状态色渐变卡）

    private var heroAccent: Color {
        if charging { return Theme.green }
        if soc <= 15 { return Theme.red }
        if soc <= 30 { return Theme.orange }
        return Theme.brand
    }

    private var hero: some View {
        VStack(spacing: 18) {
            // 状态行：状态胶囊 + 充满倒计时 + 温度
            HStack(spacing: 10) {
                heroStatusPill
                if !etaShort.isEmpty {
                    Text("充满还需 \(etaShort)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.85))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if let tempText {
                    HStack(spacing: 4) {
                        Image(systemName: "thermometer.medium")
                            .font(.system(size: 11, weight: .semibold))
                        Text(tempText)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.8))
                }
            }

            // 白色环形仪表 + 续航：左右两半各居中，整卡对称不留空档
            HStack(spacing: 12) {
                ZStack {
                    RingProgress(
                        progress: Double(soc) / 100,
                        color: .white,
                        track: Color.white.opacity(0.28),
                        lineWidth: 14,
                        size: 132,
                        charging: charging
                    )
                    VStack(spacing: 0) {
                        if charging {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(Color.white)
                                .scaleEffect(heroPulse ? 1.2 : 0.9)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 1) {
                            Text("\(soc)")
                                .font(.system(size: 44, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .monospacedDigit()
                            Text("%")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.8))
                        }
                    }
                }
                .frame(width: 132, height: 132)
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 6) {
                    Text(displayRange.estimated ? "估算可骑" : "预计可骑")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.78))
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(displayRange.value > 0 ? "\(displayRange.value)" : "—")
                            .font(.system(size: 36, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Text("km")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.8))
                    }
                    if displayRange.estimated {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10, weight: .semibold))
                            Text("按今日实测电耗估算")
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.9))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.white.opacity(0.18))
                        )
                    }
                }
                .frame(maxWidth: .infinity)
            }

            // 四格实时工况：玻璃质感
            HStack(spacing: 8) {
                heroLive("电压", volts > 0 ? String(format: "%.1f", volts) : "—", "V")
                heroLive("电流", amps.flatMap { abs($0) > 0.001 ? String(format: "%.1f", $0) : nil } ?? "—", "A")
                heroLive("功率", watts.flatMap { abs($0) > 0.5 ? "\(Int($0.rounded()))" : nil } ?? "—", "W")
                heroLive("温度", temp != 0 ? "\(Int(temp))" : "—", "°C")
            }
        }
        .padding(20)
        .background(heroBackground)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: heroAccent.opacity(0.35), radius: 18, y: 8)
        .onAppear { startHeroMotion() }
        .onChange(of: charging) { _, value in
            if value { startHeroMotion() } else { heroPulse = false }
        }
    }

    /// 状态色渐变底：主色 → 半透明斜向渐变 + 两团高光营造层次
    private var heroBackground: some View {
        ZStack {
            LinearGradient(
                colors: [heroAccent, heroAccent.opacity(0.72)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Circle()
                .fill(Color.white.opacity(0.12))
                .frame(width: 170, height: 170)
                .blur(radius: 6)
                .offset(x: 110, y: -90)
            Circle()
                .fill(Color.white.opacity(0.08))
                .frame(width: 130, height: 130)
                .blur(radius: 6)
                .offset(x: -120, y: 110)
        }
    }

    /// 深底状态胶囊：白点呼吸 + 白字
    private var heroStatusPill: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.white)
                .frame(width: 7, height: 7)
                .scaleEffect(charging && heroPulse ? 1.35 : 1)
            Text(statusLabel)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Capsule(style: .continuous)
                .fill(Color.white.opacity(0.22))
        )
    }

    private func startHeroMotion() {
        guard charging else { return }
        heroPulse = true
        withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
            heroPulse = false
        }
    }

    private func heroLive(_ label: String, _ value: String, _ unit: String) -> some View {
        VStack(spacing: 4) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.78))
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(value)
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(unit)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.7))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.14))
        )
    }

    // MARK: - 充电（进度扫光条 + 时长/预计）

    private var chargeCard: some View {
        AppleCard {
            VStack(alignment: .leading, spacing: 14) {
                CardTitle(text: "充电信息", icon: "bolt.fill", tint: Theme.green)
                VStack(alignment: .leading, spacing: 8) {
                    GeometryReader { geo in
                        ChargingBar(
                            progress: CGFloat(soc) / 100,
                            charging: true,
                            width: geo.size.width,
                            height: 8,
                            track: Theme.surfaceAlt,
                            fill: Theme.green
                        )
                    }
                    .frame(height: 8)
                    Text("当前 \(soc)% · 充到 100%")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.tertiary)
                }
                HStack(spacing: 10) {
                    chargeTile(
                        title: "已充电时长",
                        value: battery?.chargeTimeString ?? "",
                        icon: "clock.fill"
                    )
                    chargeTile(
                        title: "预计充满",
                        value: etaText,
                        icon: "flag.checkered"
                    )
                }
            }
        }
    }

    private func chargeTile(title: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.green)
                Text(title)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondary)
            }
            Text(value.isEmpty ? "—" : value)
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.label)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous)
                .fill(Theme.surfaceAlt)
        )
    }

    // MARK: - 用电 / 健康（合并卡，行式排版：标题居左、数值居右）

    private var statsCard: some View {
        AppleCard {
            VStack(alignment: .leading, spacing: 0) {
                if hasUsage {
                    CardTitle(text: "用电统计", icon: "chart.bar.fill", tint: Theme.indigo)
                        .padding(.bottom, 2)
                    statRow("今日用电", value: battery?.powerUseToday.map { String(format: "%.1f", $0) } ?? "--", unit: "度", icon: "sun.max", color: Theme.orange)
                    HairLine()
                    statRow("本月用电", value: battery?.powerUseMonth.map { String(format: "%.1f", $0) } ?? "--", unit: "度", icon: "calendar", color: Theme.brand)
                    HairLine()
                    statRow("本月充电量", value: battery?.powerChargeMonth.map { String(format: "%.1f", $0) } ?? "--", unit: "度", icon: "bolt.circle", color: Theme.green)
                    HairLine()
                    statRow("本月充电次数", value: battery?.chargeCount.map { "\($0)" } ?? "--", unit: "次", icon: "repeat", color: Theme.indigo)
                }

                if !healthChips.isEmpty {
                    if hasUsage { HairLine() }
                    CardTitle(text: "健康状态", icon: "heart.fill", tint: Theme.green)
                        .padding(.top, hasUsage ? 12 : 0)
                        .padding(.bottom, 2)
                    ForEach(Array(healthChips.enumerated()), id: \.offset) { index, chip in
                        if index > 0 { HairLine() }
                        statRow(chip.title, value: chip.value, unit: chip.unit, icon: chip.icon, color: chip.color)
                    }
                }

                if hasUsage, let consumption = todayConsumption {
                    HairLine()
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
        }
    }

    /// 统计行：左侧彩色小图标 + 标题，右侧数值 + 单位，整行铺满不留左边空
    private func statRow(_ title: String, value: String, unit: String?, icon: String?, color: Color) -> some View {
        HStack(spacing: 10) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 18)
            }
            Text(title)
                .font(.system(size: 15))
                .foregroundStyle(Theme.secondary)
            Spacer(minLength: 8)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.label)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let unit {
                    Text(unit)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.tertiary)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 11)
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

    private var listCard: some View {
        AppleCard {
            VStack(spacing: 12) {
                CardTitle(text: "电池列表", trailing: "共 \(model.batteries.count) 组")
                ForEach(Array(model.batteries.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { HairLine() }
                    HStack {
                        Text(item.name)
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.label)
                        Spacer()
                        Text("\(item.level)%")
                            .font(.system(size: 15, weight: .medium, design: .rounded))
                            .foregroundStyle(Theme.secondary)
                            .monospacedDigit()
                    }
                }
            }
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
            AppleCard(padding: 20) {
                VStack(spacing: 18) {
                    HStack {
                        SkeletonBar(width: 72, height: 26, radius: 13)
                        Spacer()
                        SkeletonBar(width: 64, height: 14, radius: 7)
                    }
                    HStack(spacing: 12) {
                        SkeletonBar(width: 132, height: 132, radius: 66)
                            .frame(maxWidth: .infinity)
                        VStack(alignment: .leading, spacing: 10) {
                            SkeletonBar(width: 64, height: 12, radius: 6)
                            SkeletonBar(width: 118, height: 36, radius: 10)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    HStack(spacing: 8) {
                        ForEach(0..<4, id: \.self) { _ in
                            SkeletonBar(height: 48, radius: 12)
                        }
                    }
                }
            }
            AppleCard {
                VStack(spacing: 12) {
                    SkeletonBar(width: 80, height: 14)
                    SkeletonBar(height: 96, radius: 10)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private var empty: some View {
        AppleCard {
            VStack(spacing: 10) {
                Image(systemName: "battery.0percent")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(Theme.tertiary)
                    .padding(.top, 8)
                Text(model.batteryError ?? "暂无电池数据")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Theme.label)
                Text("车辆上报后这里会展示电量、电压电流与充电信息")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
                Button {
                    Task { await load(manual: true) }
                } label: {
                    Text(refreshing ? "读取中…" : "重新加载")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 132, height: 42)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Theme.brand)
                        )
                }
                .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                .disabled(refreshing)
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
    }

    // MARK: - 加载（电池 + 今日里程并行，20 秒轮询）

    private func load(manual: Bool) async {
        if manual { refreshing = true }
        async let batteryTask: Void = model.loadBattery(vin: vehicle.vinNo, quiet: !manual && hasData)
        async let rideTask: Void = loadTodayKm()
        _ = await (batteryTask, rideTask)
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
