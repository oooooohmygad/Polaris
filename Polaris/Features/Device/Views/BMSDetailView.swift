import SwiftUI

/// 保护板详情页：保护板 / zx 计量 / 蓝宝计量 三种设备共用同一套版式。
/// 数据由 `BatteryPanelData` 归一（见 BatteryPanelData.swift），页面只负责呈现。
/// 连接、电池状态、轮询和日志在右上角设置里。
struct BMSDetailView: View {
    @EnvironmentObject private var ble: DeviceBLEManager
    var source: BatterySource = .bms

    @ObservedObject private var bmsStore = BMSStore.shared
    @ObservedObject private var zxStore = ZxMeterStore.shared
    @ObservedObject private var blueStore = BlueBabeMeterStore.shared
    @ObservedObject private var dlStore = DLMeterStore.shared
    @ObservedObject private var luXingStore = LuXingMeterStore.shared
    @ObservedObject private var suniuStore = SuniuMeterStore.shared

    @State private var showSettings = false
    @ObservedObject private var debugMode = DebugModeStore.shared
    @State private var peakDiff: Double = 0
    @State private var copyToast = false

    private var panel: BatteryPanelData { BatteryPanelData.make(source: source) }
    private var connected: Bool { panel.connected }
    private var dataReady: Bool { connected && panel.hasLiveData }

    var body: some View {
        Group {
            if panel.isHuangjin {
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in detailScroll }
            } else {
                detailScroll
            }
        }
        .background(Theme.groupedBackground)
        .navigationTitle(source.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .onAppear { activate() }
        .onDisappear { deactivate() }
        .onChange(of: panel.voltageDiff) { _, diff in
            if dataReady, diff > peakDiff { peakDiff = diff }
        }
        .sheet(isPresented: $showSettings) { settingsSheet }
    }

    private var detailScroll: some View {
        ScrollView(showsIndicators: false) {
            AppleProDeviceDetailStack(bottom: 48) {
                // 蓝牙标题栏（设备名+已连接胶囊）已去掉（2026-12-04 用户指令）：
                // 导航栏标题 + 状态栏内的连接状态足够定位
                AppleProDeviceSection(title: "电池概览")
                heroCard
                if dataReady { statusBar }
                if dataReady { chargeCard }
                AppleProDeviceSection(title: "实时指标")
                metricsGrid
                diffPeakCard
                AppleProDeviceSection(title: "电芯数据")
                cellsSection
            }
        }
    }

    // MARK: - 生命周期（按数据源挂对应 Store）

    private func activate() {
        switch source {
        case .bms:
            bmsStore.attach(ble)
            bmsStore.startPolling()
        case .zxMeter:
            zxStore.attach(ble)
            zxStore.startPolling()
        case .blueBabe:
            blueStore.attach(ble)
            blueStore.startPolling()
        case .dlMeter:
            dlStore.attach(ble)
            dlStore.startPolling()
        case .luxingMeter:
            luXingStore.attach(ble)
            luXingStore.startPolling()
        case .suniuMeter:
            suniuStore.attach(ble)
            suniuStore.startPolling()
        }
    }

    private func deactivate() {
        // 共享单例 Store 同时为设备页、仪表和 CarPlay 叠画供数：
        // 只要蓝牙仍处于已连接状态，退出详情页绝不能注销回调或停轮询（否则 CarPlay 电池数据会立刻断流）。
        switch source {
        case .bms:
            if ble.isConnected(.bms) { return }
            bmsStore.stopPolling()
            bmsStore.deactivate()
        case .zxMeter:
            if ble.isConnected(.meterZX) { return }
            zxStore.stopPolling()
            zxStore.deactivate()
        case .blueBabe:
            if ble.isConnected(.meterBlueBabe) { return }
            blueStore.stopPolling()
            blueStore.deactivate()
        case .dlMeter:
            if ble.isConnected(.meterDL) { return }
            dlStore.stopPolling()
            dlStore.deactivate()
        case .luxingMeter:
            if ble.isConnected(.meterLuXing) { return }
            luXingStore.stopPolling()
            luXingStore.deactivate()
        case .suniuMeter:
            if ble.isConnected(.meterSuniu) { return }
            suniuStore.stopPolling()
            suniuStore.deactivate()
        }
    }

    private var isPolling: Bool {
        switch source {
        case .bms: return bmsStore.isPolling
        case .zxMeter: return zxStore.isPolling
        case .blueBabe: return blueStore.isPolling
        case .dlMeter: return dlStore.isPolling
        case .luxingMeter: return luXingStore.isPolling
        case .suniuMeter: return suniuStore.isPolling
        }
    }

    private func togglePolling() {
        switch source {
        case .bms:
            if isPolling { bmsStore.stopPolling() } else { bmsStore.startPolling() }
        case .zxMeter:
            if isPolling { zxStore.stopPolling() } else { zxStore.startPolling() }
        case .blueBabe:
            if isPolling { blueStore.stopPolling() } else { blueStore.startPolling() }
        case .dlMeter:
            if isPolling { dlStore.stopPolling() } else { dlStore.startPolling() }
        case .luxingMeter:
            if isPolling { luXingStore.stopPolling() } else { luXingStore.startPolling() }
        case .suniuMeter:
            if isPolling { suniuStore.stopPolling() } else { suniuStore.startPolling() }
        }
    }

    private var logs: [String] {
        switch source {
        case .bms: return bmsStore.logs
        case .zxMeter: return zxStore.logs
        case .blueBabe: return blueStore.logs
        case .dlMeter: return dlStore.logs
        case .luxingMeter: return luXingStore.logs
        case .suniuMeter: return suniuStore.logs
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { togglePolling() } label: {
                Image(systemName: isPolling ? "pause.circle" : "play.circle")
            }
            .accessibilityLabel(isPolling ? "暂停轮询" : "开始轮询")
            Button { showSettings = true } label: {
                Image(systemName: "gearshape")
            }
            .accessibilityLabel("设置")
        }
    }

    private var flowColor: Color {
        guard connected else { return Theme.secondary }
        switch panel.flowLabel {
        case "充电中": return AppleProColors.charge
        case "放电中": return AppleProColors.action
        case "均衡中": return AppleProColors.warning
        default: return Theme.secondary
        }
    }

    // MARK: - Hero（居中 SOC 环 + 容量/规格）

    private var heroCard: some View {
        AppleCard(padding: 0) {
            VStack(spacing: 0) {
                ZStack {
                    Circle()
                        .stroke(Theme.surfaceAlt, lineWidth: 12)
                    Circle()
                        .trim(from: 0, to: dataReady ? CGFloat(min(1, max(0, panel.soc / 100))) : 0)
                        .stroke(flowColor, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(Motion.gated(.easeInOut(duration: 0.45)), value: panel.soc)

                    VStack(spacing: 6) {
                        if dataReady {
                            HStack(alignment: .firstTextBaseline, spacing: 2) {
                                Text("\(Int(panel.soc))")
                                    .scaledFont(46, weight: .bold, design: .rounded)
                                    .foregroundStyle(Theme.label)
                                Text("%")
                                    .scaledFont(22, weight: .bold)
                                    .foregroundStyle(Theme.label)
                            }
                        } else {
                            Text("--")
                                .scaledFont(44, weight: .bold, design: .rounded)
                                .foregroundStyle(Theme.label)
                        }
                        Text(statusText)
                            .scaledFont(13, weight: .semibold)
                            .foregroundStyle(Theme.secondary)
                    }
                }
                .frame(width: 180, height: 180)
                .padding(.top, 22)
                .padding(.bottom, 22)

                Divider().opacity(0.6)

                HStack(spacing: 0) {
                    infoCell(
                        "容量概览",
                        dataReady
                            ? String(format: "%.1f / %.1f", panel.remainCapacity, panel.fullCapacity)
                            : "--",
                        dataReady ? "Ah" : nil
                    )
                    Rectangle()
                        .fill(Theme.separator.opacity(0.5))
                        .frame(width: 1, height: 34)
                    infoCell(
                        "电池规格",
                        dataReady ? (panel.cellCount > 0 ? "\(panel.typeLabel) / \(panel.cellCount)" : panel.typeLabel) : "--",
                        dataReady && panel.cellCount > 0 ? "串" : nil
                    )
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 8)
            }
        }
    }

    /// 未连接 → 「未连接」；计量模块的 flowLabel 直接就是状态文案
    private var statusText: String {
        if !connected { return "未连接" }
        return panel.flowLabel
    }

    private func infoCell(_ label: String, _ value: String, _ unit: String?) -> some View {
        VStack(spacing: 4) {
            Text(label)
                .scaledFont(12)
                .foregroundStyle(Theme.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .scaledFont(16, weight: .semibold, design: .rounded)
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let unit {
                    Text(unit)
                        .scaledFont(12)
                        .foregroundStyle(Theme.tertiary)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 状态条（保护板 = 告警信息；计量 = 运行状态）

    private var alarmEntries: [(text: String, critical: Bool)] {
        panel.alarms.map { ($0, BatteryPanelData.isCriticalAlarm($0)) }
    }

    @ViewBuilder
    private var statusBar: some View {
        // 数组先取一次当快照：panel 是计算属性，ForEach 里再用下标取会拿到另一份数据
        let entries = alarmEntries
        if source.isMeter {
            AppleCard(padding: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(flowColor)
                    Text(panel.flowLabel)
                        .scaledFont(13, weight: .bold)
                        .foregroundStyle(flowColor)
                    Spacer(minLength: 0)
                }
            }
        } else if entries.isEmpty {
            AppleCard(padding: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AppleProColors.charge)
                    Text(panel.isHuangjin ? "未报告保护位" : "电池状态正常")
                        .scaledFont(13, weight: .bold)
                        .foregroundStyle(AppleProColors.charge)
                    Spacer()
                }
            }
        } else {
            AppleCard(padding: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("告警信息")
                        .scaledFont(15, weight: .bold)
                        .foregroundStyle(Theme.label)
                    ForEach(entries.indices, id: \.self) { index in
                        alarmBar(entries[index].text, critical: entries[index].critical)
                    }
                }
            }
        }
    }

    private func alarmBar(_ text: String, critical: Bool) -> some View {
        let color: Color = critical ? AppleProColors.danger : AppleProColors.warning
        return HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color)
            Text(text)
                .scaledFont(13, weight: .bold)
                .foregroundStyle(color)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - 充电状态卡

    private var chargeCard: some View {
        let charging = panel.flowLabel == "充电中"
        let power = abs(panel.power)
        let estFull: String = {
            guard charging, panel.fullCapacity > 0, panel.fullCapacity > panel.remainCapacity,
                  abs(panel.current) > 0.1 else { return "--" }
            return formatDuration((panel.fullCapacity - panel.remainCapacity) / abs(panel.current))
        }()

        return AppleCard(padding: 14) {
            HStack(spacing: 12) {
                CircleIconBadge(icon: "bolt.fill", color: flowColor, size: 42)
                VStack(alignment: .leading, spacing: 4) {
                    Text(charging ? "预计充满" : "电池状态")
                        .scaledFont(12, weight: .semibold)
                        .foregroundStyle(Theme.secondary)
                    Text(charging ? estFull : statusText)
                        .scaledFont(18, weight: .bold)
                        .foregroundStyle(Theme.label)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(charging ? "充电功率" : "实时功率")
                        .scaledFont(12, weight: .semibold)
                        .foregroundStyle(Theme.secondary)
                    Text(connected ? "\(power) W" : "--")
                        .scaledFont(18, weight: .bold)
                        .foregroundStyle(flowColor)
                }
            }
        }
    }

    private func formatDuration(_ hours: Double) -> String {
        guard hours.isFinite, hours > 0 else { return "--" }
        let totalMinutes = Int((hours * 60).rounded())
        guard totalMinutes > 0 else { return "--" }
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        if h == 0 { return "\(m) 分" }
        if m == 0 { return "\(h) 小时" }
        return "\(h) 小时 \(m) 分"
    }

    // MARK: - 图标指标网格

    private var metricsGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            MetricCard(icon: "battery.100", iconColor: Theme.brand, title: "总电压",
                       value: value(panel.totalVoltage, "%.2f"), unit: "V", valueColor: Theme.brand)
            MetricCard(icon: "gauge", iconColor: flowColor, title: "实时电流",
                       value: value(abs(panel.current), "%.1f"), unit: "A", valueColor: flowColor)
            MetricCard(icon: "bolt.fill", iconColor: AppleProColors.action, title: "实时功率",
                       value: value(Double(abs(panel.power)), "%.0f"), unit: "W", valueColor: AppleProColors.action)
            MetricCard(icon: "arrow.up.circle.fill", iconColor: AppleProColors.danger, title: "最高电压",
                       value: panel.isHuangjin && panel.cellVoltages.isEmpty ? "--" : value(panel.highestCell, "%.3f"), unit: "V", valueColor: AppleProColors.danger)
            MetricCard(icon: "arrow.down.circle.fill", iconColor: AppleProColors.action, title: "最低电压",
                       value: panel.isHuangjin && panel.cellVoltages.isEmpty ? "--" : value(panel.lowestCell, "%.3f"), unit: "V", valueColor: AppleProColors.action)
            MetricCard(icon: "waveform.path", iconColor: AppleProColors.warning, title: "实时压差",
                       value: panel.isHuangjin && panel.cellVoltages.isEmpty ? "--" : value(panel.voltageDiff, "%.3f"), unit: "V", valueColor: AppleProColors.warning)
            MetricCard(icon: "thermometer", iconColor: AppleProColors.warning, title: "MOS 温度",
                       value: panel.hasMosTemperature ? value(Double(panel.mosTemperature), "%.1f") : "--", unit: "℃", valueColor: AppleProColors.warning)
            MetricCard(icon: "thermometer", iconColor: AppleProColors.warning, title: "电芯温度",
                       value: dataReady && !panel.cellTemperatures.isEmpty
                           ? String(format: "%.1f", Double(panel.cellTemperatures.max() ?? 0))
                           : "--",
                       unit: "℃", valueColor: AppleProColors.warning)
            MetricCard(icon: "arrow.2.circlepath", iconColor: AppleProColors.charge, title: "循环次数",
                       value: value(Double(panel.cycleCount), "%.0f"), unit: "次", valueColor: AppleProColors.charge)
        }
    }

    /// 已连接时 0 就显示 0。横杠只留给还没连上的情况。
    private func value(_ number: Double, _ format: String) -> String {
        guard dataReady else { return "--" }
        return String(format: format, number)
    }

    // MARK: - 动态压差峰值

    private var diffPeakCard: some View {
        AppleCard(padding: 12) {
            HStack(spacing: 10) {
                CircleIconBadge(icon: "waveform.path.ecg", color: AppleProColors.warning, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("动态压差峰值")
                        .scaledFont(14, weight: .bold)
                        .foregroundStyle(Theme.label)
                    Text("本次会话历史最大单体压差")
                        .scaledFont(11)
                        .foregroundStyle(Theme.secondary)
                }
                Spacer()
                Text(dataReady && (!panel.isHuangjin || !panel.cellVoltages.isEmpty) ? String(format: "%.3f V", peakDiff) : "--")
                    .scaledFont(16, weight: .bold)
                    .foregroundStyle(AppleProColors.warning)
            }
        }
    }

    private var flowTint: Color {
        guard connected else { return Theme.secondary }
        switch panel.flowLabel {
        case "充电中": return AppleProColors.charge
        case "放电中": return AppleProColors.action
        case "均衡中": return AppleProColors.warning
        default: return Theme.label
        }
    }

    private var batteryRows: [(String, String, Color)] {
        [
            ("电池状态", connected ? panel.flowLabel : "未连接", flowTint),
            ("电池类型", panel.typeLabel, Theme.label),
            ("电芯串数", dataReady ? "\(panel.cellCount) 串" : "--", Theme.label),
            ("SOH", dataReady && !panel.isHuangjin ? "\(panel.soh)%" : "--", !connected || panel.soh <= 0 ? Theme.label : (panel.soh >= 80 ? AppleProColors.charge : AppleProColors.warning)),
            ("运行时间", dataReady && !panel.isHuangjin ? runningTimeText(panel.runningTime) : "--", Theme.label),
            ("放电 MOS", panel.isHuangjin && !dataReady ? "--" : (panel.dischargeMOS ? "开" : "关"), panel.dischargeMOS ? AppleProColors.charge : Theme.tertiary),
            ("充电 MOS", panel.isHuangjin && !dataReady ? "--" : (panel.chargeMOS ? "开" : "关"), panel.chargeMOS ? AppleProColors.charge : Theme.tertiary),
            ("MOS 温度", dataReady && panel.hasMosTemperature ? String(format: "%.1f ℃", Double(panel.mosTemperature)) : "--", AppleProColors.warning),
            ("电芯探头", dataReady && !panel.cellTemperatures.isEmpty ? panel.cellTemperatures.map { "\($0)℃" }.joined(separator: " / ") : "--", Theme.label),
            ("均衡", panel.isHuangjin && !dataReady ? "--" : (panel.balancing ? "均衡中" : "关闭"), panel.balancing ? AppleProColors.warning : Theme.tertiary),
        ]
    }

    private func runningTimeText(_ seconds: UInt32) -> String {
        let minutes = Int(seconds) / 60
        if seconds == 0 { return "0 分钟" }
        if minutes < 1 { return "<1 分钟" }
        if minutes < 60 { return "\(minutes) 分钟" }
        let hours = minutes / 60
        if hours < 24 {
            let rest = minutes % 60
            return rest > 0 ? "\(hours) 小时 \(rest) 分" : "\(hours) 小时"
        }
        return "\(hours / 24) 天 \(hours % 24) 小时"
    }

    // MARK: - 单体电压（摘要 + 4 列网格）

    private var cellsSection: some View {
        let cells = panel.cellVoltages
        let hi = cells.max() ?? 0
        let lo = cells.min() ?? 0
        let avg = cells.isEmpty ? 0 : cells.reduce(0, +) / Double(cells.count)
        return AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("单体电压")
                        .scaledFont(15, weight: .bold)
                        .foregroundStyle(Theme.label)
                    Spacer()
                    Text(connected && (!panel.isHuangjin || !cells.isEmpty) ? "\(cells.count)串" : "—")
                        .scaledFont(12)
                        .foregroundStyle(Theme.secondary)
                }

                if connected, !cells.isEmpty {
                    HStack(spacing: 8) {
                        cellSummary("最高", String(format: "%.3f", hi), AppleProColors.danger)
                        cellSummary("最低", String(format: "%.3f", lo), AppleProColors.action)
                        cellSummary("平均", String(format: "%.3f", avg), Theme.brand)
                        cellSummary("压差", String(format: "%.3f", hi - lo), AppleProColors.warning)
                    }

                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                        ForEach(cells.indices, id: \.self) { index in
                            cellChip(number: index + 1, value: cells[index], hi: hi, lo: lo)
                        }
                    }
                } else {
                    Text(cellsPlaceholder)
                        .font(Theme.footnote)
                        .foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
        }
    }

    private var cellsPlaceholder: String {
        if !connected { return "连接设备后显示单体电压" }
        if source.supportsCells { return "等待 BMS 单体数据…" }
        return "该计量模块不上报逐串电压，仅提供最高/最低/压差"
    }

    private func cellSummary(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .scaledFont(11)
                .foregroundStyle(Theme.secondary)
            Text(value)
                .scaledFont(13, weight: .bold)
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity)
    }

    private func cellChip(number: Int, value: Double, hi: Double, lo: Double) -> some View {
        let isMax = hi != lo && abs(value - hi) < 0.0005
        let isMin = hi != lo && abs(value - lo) < 0.0005
        let accent: Color = isMax ? AppleProColors.danger : isMin ? AppleProColors.action : Theme.label
        return VStack(alignment: .leading, spacing: 6) {
            Text("#\(number)")
                .scaledFont(12, weight: .bold)
                .foregroundStyle(Theme.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(String(format: "%.3f", value))
                    .scaledFont(15, weight: .bold, design: .rounded)
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("V")
                    .scaledFont(11, weight: .semibold)
                    .foregroundStyle(Theme.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    (isMax || isMin) ? accent.opacity(0.5) : Theme.separator.opacity(0.6),
                    lineWidth: 1
                )
        )
    }

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .scaledFont(13, weight: .semibold)
                .foregroundStyle(Theme.secondary)
                .padding(.leading, 4)
            VStack(spacing: 0) {
                content()
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        }
    }

    private func settingsRow(_ title: String, _ value: String, tint: Color = Theme.label, showsDivider: Bool = true) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(title)
                    .scaledFont(16)
                    .foregroundStyle(Theme.label)
                Spacer(minLength: 12)
                Text(value)
                    .scaledFont(16)
                    .foregroundStyle(tint)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            if showsDivider {
                HairLine(inset: 16)
            }
        }
    }

    private func copyToPasteboard(_ text: String, fallback: String) {
        UIPasteboard.general.string = text.isEmpty ? fallback : text
        copyToast = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            copyToast = false
        }
    }

    @ViewBuilder
    private var meterDetailDestination: some View {
        switch source {
        case .zxMeter: ZxMeterDetailView(store: zxStore)
        case .blueBabe: BlueBabeMeterDetailView(store: blueStore)
        case .dlMeter: DLMeterDetailView(store: dlStore)
        case .luxingMeter: LuXingMeterDetailView(store: luXingStore)
        case .suniuMeter: SuniuMeterDetailView(store: suniuStore)
        case .bms: EmptyView()
        }
    }

    // MARK: - 设置（连接、电池状态、轮询、日志）

    private var settingsSheet: some View {
        let deviceName = ble.connectedDevice(for: source.kind)?.displayName ?? "未连接"
        let extras = panel.extras
        return NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    if !source.isMeter {
                        settingsGroup("轮询") {
                            VStack(alignment: .leading, spacing: 10) {
                                Picker("轮询间隔", selection: $bmsStore.pollInterval) {
                                    Text("0.2 秒").tag(TimeInterval(0.2))
                                    Text("0.3 秒").tag(TimeInterval(0.3))
                                    Text("0.5 秒").tag(TimeInterval(0.5))
                                    Text("1 秒").tag(TimeInterval(1))
                                    Text("2 秒").tag(TimeInterval(2))
                                }
                                .pickerStyle(.segmented)
                                Text("间隔越小数据越实时，耗电也越快。改完立即生效。")
                                    .font(Theme.caption)
                                    .foregroundStyle(Theme.tertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(16)
                        }
                    }

                    if source == .dlMeter {
                        DLMeterTokenEditor(store: dlStore)
                    }

                    settingsGroup("连接") {
                        settingsRow("设备", deviceName)
                        settingsRow("状态", connected ? "已连接" : "未连接", tint: connected ? AppleProColors.charge : Theme.secondary)
                        settingsRow("协议", source.isMeter ? source.cardTitle : bmsStore.brand.title)
                        settingsRow("轮询", isPolling ? "进行中" : "已暂停", tint: isPolling ? AppleProColors.charge : Theme.secondary, showsDivider: false)
                    }

                    if source.isMeter {
                        settingsGroup("模块参数") {
                            if extras.isEmpty {
                                Text(connected ? "等待模块上报参数…" : "连接模块后显示参数")
                                    .font(Theme.caption)
                                    .foregroundStyle(Theme.tertiary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(16)
                            } else {
                                ForEach(extras.indices, id: \.self) { index in
                                    settingsRow(extras[index].0, extras[index].1, showsDivider: index < extras.count - 1)
                                }
                            }
                        }
                        NavigationLink {
                            meterDetailDestination
                        } label: {
                            HStack {
                                Text(source == .dlMeter ? "握手与通信记录" : "校准与能量记录")
                                    .scaledFont(16)
                                    .foregroundStyle(Theme.label)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Theme.tertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                        }
                        .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
                    }

                    settingsGroup("电池") {
                        ForEach(batteryRows.indices, id: \.self) { index in
                            let row = batteryRows[index]
                            settingsRow(row.0, row.1, tint: row.2, showsDivider: index < batteryRows.count - 1)
                        }
                    }

                    settingsGroup("续航自学习") {
                        RangeLearningSummaryRow()
                            .padding(12)
                    }

                    if debugMode.isEnabled {
                        settingsGroup("通信日志") {
                            VStack(alignment: .leading, spacing: 10) {
                                if logs.isEmpty {
                                    Text("暂无记录")
                                        .font(Theme.caption)
                                        .foregroundStyle(Theme.tertiary)
                                } else {
                                    ForEach(logs.suffix(20).indices, id: \.self) { index in
                                        Text(logs[index])
                                            .scaledFont(11, design: .monospaced)
                                            .foregroundStyle(Theme.secondary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                                Button {
                                    copyToPasteboard(logs.joined(separator: "\n"), fallback: "暂无日志")
                                } label: {
                                    Text("复制日志")
                                        .scaledFont(15, weight: .semibold)
                                        .foregroundStyle(Theme.brand)
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                            }
                            .padding(16)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Theme.groupedBackground)
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { activate() }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showSettings = false } }
            }
            .overlay(alignment: .bottom) {
                if copyToast {
                    ToastView(text: "已复制到剪贴板")
                        .padding(.bottom, 24)
                }
            }
            .animation(Motion.gated(.easeOut(duration: 0.2)), value: copyToast)
        }
    }
}
