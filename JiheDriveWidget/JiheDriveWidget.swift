import AppIntents
import SwiftUI
import WidgetKit
import UIKit

struct WidgetEntry: TimelineEntry {
    let date: Date
    let snap: WidgetSnap

    static func from(_ snap: WidgetSnap) -> WidgetEntry {
        WidgetEntry(date: Date(), snap: snap)
    }
}

struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> WidgetEntry {
        .from(sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (WidgetEntry) -> Void) {
        if context.isPreview {
            completion(.from(sample))
            return
        }
        completion(.from(matchingSelected(WidgetSnapshot.read() ?? WidgetSnap())))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WidgetEntry>) -> Void) {
        Task {
            let disk = WidgetSnapshot.read() ?? WidgetSnap()
            let live = await WidgetLiveSync.refresh()
            var snap = Self.mergeVehicle(primary: live, fallback: disk)
            snap.pointsToday = max(snap.pointsToday, live.pointsToday, live.todaySignScore)
            let next = Calendar.current.date(byAdding: .minute, value: 5, to: Date()) ?? Date().addingTimeInterval(300)
            completion(Timeline(entries: [.from(matchingSelected(snap))], policy: .after(next)))
        }
    }

    private func matchingSelected(_ snap: WidgetSnap) -> WidgetSnap {
        guard let wanted = WidgetSnapshot.selectedVin(), !wanted.isEmpty else { return snap }
        if WidgetSnapshot.sameVin(snap.vin, wanted), Self.hasVehicle(snap) { return snap }
        if let per = WidgetSnapshot.readVin(wanted), Self.hasVehicle(per) {
            var next = per
            next.pointsTotal = max(next.pointsTotal, snap.pointsTotal)
            next.pointsToday = max(next.pointsToday, snap.pointsToday, snap.todaySignScore)
            next.signedToday = next.signedToday || snap.signedToday
            next.communityDone = next.communityDone || snap.communityDone
            next.continueDays = max(next.continueDays, snap.continueDays)
            return next
        }
        return snap
    }

    private static func hasVehicle(_ snap: WidgetSnap) -> Bool {
        snap.soc > 0 || snap.rangeKm > 0 || !snap.name.isEmpty
    }

    private static func mergeVehicle(primary: WidgetSnap, fallback: WidgetSnap) -> WidgetSnap {
        var snap = primary
        if snap.vin.isEmpty { snap.vin = fallback.vin }
        if WidgetSnapshot.sameVin(snap.vin, fallback.vin) {
            WidgetSnapshot.fillMissingVehicle(&snap, from: fallback)
        }
        if snap.pointsTotal <= 0 { snap.pointsTotal = fallback.pointsTotal }
        if snap.pointsToday <= 0 {
            snap.pointsToday = max(fallback.pointsToday, fallback.todaySignScore)
        }
        return snap
    }

    /// 预览用，对齐 Scriptable 参考图
    private var sample: WidgetSnap {
        var snap = WidgetSnap()
        snap.loggedIn = true
        snap.name = "未绑定"
        snap.soc = 57
        snap.rangeKm = 62
        snap.charging = false
        snap.todayKm = 0
        snap.todayMin = 0
        snap.accel = 0
        snap.brake = 0
        snap.maxSpeed = 0
        snap.pointsTotal = 7102
        snap.pointsToday = 1
        snap.continueDays = 8
        snap.signedToday = false
        snap.communityDone = false
        snap.locked = true
        snap.lotteryLeft = 22
        snap.lotteryText = "盲盒22天"
        snap.tireText = "2.0bar 6°C"
        snap.tireBound = true
        snap.updatedAt = Date().timeIntervalSince1970
        return snap
    }
}

struct JiheDriveWidgetEntryView: View {
    var entry: WidgetEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var systemScheme

    private var snap: WidgetSnap { entry.snap }

    /// App 选了浅色或深色就固定；选跟随系统时用手机当前外观。
    private var dark: Bool {
        switch UserDefaults(suiteName: WidgetSnapshot.suiteName)?.string(forKey: "jihe.appearance.mode") {
        case "dark": return true
        case "light": return false
        default: return systemScheme == .dark
        }
    }

    private func palette(_ hex: UInt32) -> Color {
        Color(hex: dark ? (Self.night[hex] ?? hex) : hex)
    }

    private static let night: [UInt32: UInt32] = [
        0x0F172A: 0xF4F8FF,
        0x334155: 0xD7E6F5,
        0x64748B: 0xA9C0D4,
        0x6B7280: 0xA8B6C6,
        0x94A3B8: 0x9BB3C9,
        0x9AA4B2: 0x93A8BC,
        0x166534: 0x86EFAC,
        0x16A34A: 0x4ADE80,
        0xB45309: 0xFDBA74,
        0xEA580C: 0xFB923C,
        0xDCFCE7: 0x14532D,
        0xFEF3C7: 0x7C2D12,
        0xE5E7EB: 0x243B55
    ]

    var body: some View {
        Group {
            switch family {
            case .systemSmall: small
            case .systemLarge: large
            default: medium
            }
        }
        .environment(\.colorScheme, dark ? .dark : .light)
        .containerBackground(for: .widget) { widgetBackground }
    }

    // MARK: - Medium：对齐参考图，左骑行电量行为，右积分车图胎压

    private var medium: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(snap.name.isEmpty ? "今日骑行" : snap.name)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(palette(0x0F172A))
                        .lineLimit(1)
                    Text("\(fmtKm(snap.todayKm)) km · \(snap.todayMin) min")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette(0x94A3B8))
                        .monospacedDigit()
                }
                Spacer(minLength: 8)
                pointsCorner
            }

            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("\(snap.soc)%")
                            .font(.system(size: 28, weight: .heavy, design: .rounded))
                            .foregroundStyle(palette(0x0F172A))
                            .monospacedDigit()
                        Text("\(snap.rangeKm) km")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette(0x64748B))
                            .monospacedDigit()
                    }
                    progress
                        .frame(maxWidth: 128)
                    if snap.charging {
                        // 充电时显示「充电中 + 电流/功率」单行胶囊（替代旧折线，不再挤爆高度）
                        chargingStatusRow(showBadge: true)
                    }
                    Spacer(minLength: 4)
                    controlBar
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(spacing: 4) {
                    vehicleImage
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if !snap.tireFrontText.isEmpty || !snap.tireRearText.isEmpty {
                        // 胎压：车图正下方，前/后左右分布（不带前后字样）
                        HStack(spacing: 0) {
                            Text(snap.tireFrontText.isEmpty ? "--" : snap.tireFrontText)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(palette(0x94A3B8))
                                .monospacedDigit()
                            Spacer(minLength: 8)
                            Text(snap.tireRearText.isEmpty ? "--" : snap.tireRearText)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(palette(0x94A3B8))
                                .monospacedDigit()
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(width: 168)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    // MARK: - Small

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            headerRow(titleSize: 12, compact: true)
            Text(todayRideLine)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(palette(0x6B7280))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(snap.soc)%")
                    .font(.system(size: 26, weight: .heavy, design: .rounded))
                    .foregroundStyle(palette(0x0F172A))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Text("\(snap.rangeKm) km")
                    .font(.system(size: 11))
                    .foregroundStyle(palette(0x6B7280))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            progress
            controlBar
                .padding(.top, 6)
            Spacer(minLength: 0)
            HStack {
                Text("今日 +\(snap.displayTodayPoints)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(palette(0x16A34A))
                Spacer(minLength: 0)
                Text(lotteryPillText)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette(0xB45309))
            }
        }
        .padding(12)
    }

    // MARK: - Large

    private var large: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow(titleSize: 15)

            HStack(alignment: .firstTextBaseline) {
                Text(todayRideLine)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette(0x0F172A))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                pointsInline
            }

            Divider()

            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    // 电量数字必须单个 Text（"100%" 合成一个），分开写会被窄列
                    // 换行成「10 / 0」两行（soc=100 时的排版错乱根因）
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(snap.soc)%")
                            .font(.system(size: 40, weight: .heavy, design: .rounded))
                            .foregroundStyle(palette(0x0F172A))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        if snap.charging {
                            Text("充电中")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(palette(0x166534))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(palette(0xDCFCE7)))
                        }
                    }
                    progress
                    HStack(spacing: 6) {
                        Text("续航 \(snap.rangeKm) km")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette(0x6B7280))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        if snap.charging {
                            // large 头部 SOC 行已有「充电中」胶囊，这里只补电流/功率数据
                            chargingStatusRow(showBadge: false)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 5) {
                    vehicleImage
                        .frame(maxWidth: .infinity, maxHeight: 128)
                    if !snap.tireFrontText.isEmpty || !snap.tireRearText.isEmpty {
                        HStack(spacing: 0) {
                            Text(snap.tireFrontText.isEmpty ? "--" : snap.tireFrontText)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette(0x9AA4B2))
                                .monospacedDigit()
                            Spacer(minLength: 8)
                            Text(snap.tireRearText.isEmpty ? "--" : snap.tireRearText)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette(0x9AA4B2))
                                .monospacedDigit()
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(width: 172)
            }
            .frame(maxHeight: .infinity)

            controlBar

            Divider()

            HStack {
                Text(snap.locked ? "已关锁" : "未关锁")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(snap.locked ? palette(0x166534) : palette(0xB45309))
                Text(seatStatusText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(snap.seatOpen == true ? palette(0xEA580C) : palette(0x64748B))
                Spacer()
                Text(snap.online ? "在线" : "离线")
                    .font(.system(size: 11))
                    .foregroundStyle(palette(0x94A3B8))
            }
        }
        .padding(16)
    }

    // MARK: - Pieces

    private var todayRideLine: String {
        if snap.todayKm > 0.01 || snap.todayMin > 0 || snap.maxSpeed > 0 {
            return "今日骑行 \(todayRideData)"
        }
        return "今日暂无骑行"
    }

    private var todayRideData: String {
        if snap.todayKm > 0.01 || snap.todayMin > 0 || snap.maxSpeed > 0 {
            return "\(fmtKm(snap.todayKm)) km · \(durationLabel(snap.todayMin)) · \(snap.maxSpeed) km/h"
        }
        return "暂无骑行"
    }

    private func fmtKm(_ value: Double) -> String {
        if value >= 100 { return String(Int(value.rounded())) }
        return String(format: "%.1f", value)
    }

    /// 右上角：时间 + 积分数据（签到/社区字样已去掉）
    private var pointsCorner: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(timeText)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(palette(0x94A3B8))
                .monospacedDigit()
            HStack(spacing: 5) {
                Text("积分 \(snap.pointsTotal > 0 ? "\(snap.pointsTotal)" : "--")")
                    .foregroundStyle(palette(0x0F172A))
                Text("今日 +\(snap.displayTodayPoints)")
                    .foregroundStyle(palette(0x16A34A))
            }
            .font(.system(size: 10, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
    }

    private func durationLabel(_ minutes: Int) -> String {
        if minutes >= 60 {
            let hours = minutes / 60
            let rest = minutes % 60
            return rest == 0 ? "\(hours)h" : "\(hours)h\(rest)m"
        }
        return "\(minutes) min"
    }

    /// 头部：极核 + 车辆名 + 盲盒 + 时间（签到/社区字样已去掉）
    private func headerRow(titleSize: CGFloat, compact: Bool = false) -> some View {
        HStack(spacing: compact ? 4 : 5) {
            Text("极核")
                .font(.system(size: titleSize, weight: .heavy))
                .foregroundStyle(palette(0x0F172A))
            if !compact, !snap.name.isEmpty {
                Text(snap.name)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette(0x64748B))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            pill(
                lotteryPillText,
                bg: palette(0xFEF3C7),
                fg: palette(0xB45309)
            )
            if !compact {
                Text(timeText)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(palette(0x9AA4B2))
                    .monospacedDigit()
            }
        }
        .minimumScaleFactor(0.75)
    }

    private var pointsInline: some View {
        HStack(spacing: 0) {
            Text("总积分 \(snap.pointsTotal > 0 ? "\(snap.pointsTotal)" : "--")")
                .foregroundStyle(palette(0x0F172A))
            Text(" · 今日积分 +\(snap.displayTodayPoints)")
                .foregroundStyle(palette(0x10B981))
        }
        .font(.system(size: 9, weight: .semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    private var lotteryPillText: String {
        if snap.lotteryLeft == 0 || snap.lotteryClaimed {
            if snap.lotteryText.contains("盲盒") { return snap.lotteryText }
            return snap.lotteryClaimed ? "盲盒已领" : "盲盒可抽"
        }
        if !snap.lotteryText.isEmpty { return snap.lotteryText }
        return "盲盒\(snap.lotteryLeft)天"
    }

    /// 真实坐垫状态：nil 代表云端没给或已过期，不拿按钮当状态
    private var seatStatusText: String {
        guard let open = snap.seatOpen else { return "坐垫未知" }
        return open ? "坐垫已开" : "坐垫已关"
    }

    private var progress: some View {
        GeometryReader { geo in
            let width = snap.soc <= 0
                ? 0
                : geo.size.width * CGFloat(min(100, snap.soc)) / 100
            ZStack(alignment: .leading) {
                Capsule().fill(palette(0xE5E7EB))
                if width > 0 {
                    Capsule()
                        .fill(socColor)
                        .frame(width: width)
                }
            }
        }
        .frame(height: 7)
    }

    /// 电池进度颜色与车辆首页一致：充电绿 / ≤15 红 / ≤30 橙 / 其余蓝
    private var socColor: Color {
        if snap.charging { return palette(0x22C55E) }
        if snap.soc <= 15 { return palette(0xEF4444) }
        if snap.soc <= 30 { return palette(0xF59E0B) }
        return Color(uiColor: .systemBlue)
    }

    /// 充电状态行：「⚡充电中」徽标 + 「电流 · 功率」单行文本。
    /// 旧版两个胶囊（彩色圆点+标签+数值）在 medium 左列宽度不够，
    /// 标签和数值全被截成省略号——用户看到的字就没了。单行文本 + 自动缩字解决。
    /// - showBadge: medium 用 true（行内带充电中徽标）；large 头部已有充电中胶囊，传 false
    private func chargingStatusRow(showBadge: Bool) -> some View {
        HStack(spacing: 5) {
            if showBadge {
                Text("充电中")
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(palette(0x166534))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(palette(0xDCFCE7)))
            }
            Text(chargingMetricsText)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(palette(0x334155))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.top, 2)
    }

    /// 「12.3A · 487W」样式；两个都空时只显示占位
    private var chargingMetricsText: String {
        let parts = [snap.chargeCurrentText, snap.chargePowerText]
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? "--" : parts.joined(separator: " · ")
    }

    private var controlBar: some View {
        HStack(alignment: .bottom, spacing: 16) {
            controlButton(
                intent: WidgetFindIntent(),
                symbol: "light.beacon.max.fill",
                tint: palette(0x334155),
                label: "寻车"
            )
            controlButton(
                intent: WidgetLockIntent(),
                symbol: snap.locked ? "lock.fill" : "lock.open.fill",
                tint: snap.locked ? palette(0x0F172A) : palette(0xEA580C),
                label: snap.locked ? "已锁车" : "已开锁"
            )
            controlButton(
                intent: WidgetCushionIntent(),
                tint: snap.seatOpen == true ? palette(0xEA580C) : palette(0x334155),
                label: "\(seatStatusText)，点击解锁坐垫"
            ) {
                // 用户提供的官方图标（Assets 里的模板图，随 tint 变色）
                Image(snap.seatOpen == true ? "SeatIconOpen" : "SeatIconClosed")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(snap.seatOpen == true ? palette(0xEA580C) : palette(0x334155))
                    .frame(width: 23, height: 16)
                    // 与 SF 图标视觉底部对齐：图标整体压到 28pt 槽位底部
                    .padding(.top, 6)
            }
        }
    }

    private func controlButton<I: AppIntent>(
        intent: I,
        symbol: String,
        tint: Color,
        label: String,
        badge: Color? = nil
    ) -> some View {
        controlButton(intent: intent, tint: tint, label: label, badge: badge) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tint)
        }
    }

    private func controlButton<I: AppIntent>(
        intent: I,
        tint: Color,
        label: String,
        badge: Color? = nil,
        @ViewBuilder icon: () -> some View
    ) -> some View {
        Button(intent: intent) {
            icon()
                .frame(width: 28, height: 28)
                .overlay(alignment: .bottomTrailing) {
                    if let badge {
                        Circle()
                            .fill(badge)
                            .frame(width: 6, height: 6)
                            .offset(x: 1, y: 1)
                    }
                }
                .contentShape(Rectangle())
                .accessibilityLabel(label)
        }
        .buttonStyle(.plain)
    }

    private var vehicleImage: some View {
        Group {
            if let image = WidgetSnapshot.displayImage(vin: snap.vin.isEmpty ? nil : snap.vin) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "scooter")
                    .font(.system(size: 42, weight: .light))
                    .foregroundStyle(palette(0x94A3B8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .id(snap.vin)
    }

    private func pill(_ text: String, bg: Color, fg: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(fg)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(bg))
            .lineLimit(1)
    }

    private var timeText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: Date())
    }

    private var widgetBackground: some View {
        LinearGradient(
            colors: dark
                ? [Color(hex: 0x0C1C30), Color(hex: 0x143352), Color(hex: 0x1B4E78)]
                : [Color(hex: 0xC9E4FF), Color(hex: 0xE7F3FF), Color(hex: 0xF7FBFF)],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

private extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

@main
struct JiheDriveWidgetBundle: WidgetBundle {
    var body: some Widget {
        JiheDriveHomeWidget()
        ChargeLiveActivity()
        CastLiveActivity()
    }
}

struct JiheDriveHomeWidget: Widget {
    let kind = "JiheDriveWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: SnapshotProvider()) { entry in
            JiheDriveWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Ride智行")
        .description("今日骑行、电量与快捷控制")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

