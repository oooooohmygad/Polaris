import SwiftUI

/// 保护板详情页：保护板 / zx 计量 / 蓝宝计量 三种设备共用同一套版式。
/// 数据由 `BatteryPanelData` 归一（见 BatteryPanelData.swift），页面只负责呈现。
/// 右上角菜单可打开设备设置和维护工具。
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
    @State private var showLogs = false
    @State private var showMeterDiagnostics = false
    @State private var showHistory = false

    private var panel: BatteryPanelData { BatteryPanelData.make(source: source) }
    private var connected: Bool { panel.connected }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 8) {
                // 蓝牙标题栏（设备名+已连接胶囊）已去掉（2026-12-04 用户指令）：
                // 导航栏标题 + 状态栏内的连接状态足够定位
                heroCard
                if connected { statusBar }
                if connected { chargeCard }
                metricsGrid
                diffPeakCard
                cellsSection
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 48)
        }
        .background(Theme.groupedBackground)
        .navigationTitle(source.title)
        .navigationBarTitleDisplayMode(.inline)
        .deviceDetailActions {
            Button { showSettings = true } label: {
                Label("设备设置", systemImage: "gearshape")
            }
            Section("设备维护") {
                if source == .bms, bmsStore.castKeepAlive {
                    Button {} label: {
                        Label("投屏期间持续刷新", systemImage: "display")
                    }
                    .disabled(true)
                } else {
                    DevicePollingAction(isPolling: isPolling) { togglePolling() }
                        .disabled(!connected)
                }
                if source == .bms {
                    Picker(selection: $bmsStore.pollInterval) {
                        Text("0.5 秒").tag(TimeInterval(0.5))
                        Text("1 秒").tag(TimeInterval(1))
                        Text("2 秒").tag(TimeInterval(2))
                        Text("3 秒").tag(TimeInterval(3))
                        Text("5 秒").tag(TimeInterval(5))
                    } label: {
                        Label("轮询间隔", systemImage: "timer")
                    }
                    .pickerStyle(.menu)
                    if bmsStore.brand == .jbd {
                        Button { showHistory = true } label: {
                            Label("运行履历", systemImage: "clock.arrow.circlepath")
                        }
                    }
                }
                if source == .dlMeter || source == .luXing {
                    Button { showMeterDiagnostics = true } label: {
                        Label("通信诊断", systemImage: "waveform.path.ecg")
                    }
                } else if debugMode.isEnabled {
                    Button { showLogs = true } label: {
                        Label("通信日志", systemImage: "doc.text.magnifyingglass")
                    }
                }
            }
        }
        .onAppear { activate() }
        .onDisappear { deactivate() }
        .onChange(of: panel.voltageDiff) { _, diff in
            if connected, diff > peakDiff { peakDiff = diff }
        }
        .sheet(isPresented: $showSettings) { settingsSheet }
        .sheet(isPresented: $showLogs) {
            DeviceCommunicationLogSheet(logs: logs)
        }
        .sheet(isPresented: $showMeterDiagnostics) {
            NavigationStack {
                meterDetailDestination
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { showMeterDiagnostics = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showHistory) {
            NavigationStack {
                ScrollView {
                    historySection.padding(Theme.page)
                }
                .background(Theme.groupedBackground)
                .navigationTitle("运行履历")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { showHistory = false }
                    }
                }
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
        case .luXing:
            luXingStore.attach(ble)
            luXingStore.startPolling()
        case .suniu:
            suniuStore.attach(ble)
            suniuStore.startPolling()
        }
    }

    private func deactivate() {
        switch source {
        case .bms:
            bmsStore.stopPolling()
            bmsStore.deactivate()
        case .zxMeter:
            zxStore.stopPolling()
            zxStore.deactivate()
        case .blueBabe:
            blueStore.stopPolling()
            blueStore.deactivate()
        case .dlMeter:
            dlStore.stopPolling()
            dlStore.deactivate()
        case .luXing:
            luXingStore.stopPolling()
            luXingStore.deactivate()
        case .suniu:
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
        case .luXing: return luXingStore.isPolling
        case .suniu: return suniuStore.isPolling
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
        case .luXing:
            if isPolling { luXingStore.stopPolling() } else { luXingStore.startPolling() }
        case .suniu:
            if isPolling { suniuStore.stopPolling() } else { suniuStore.startPolling() }
        }
    }

    private var logs: [String] {
        switch source {
        case .bms: return bmsStore.logs
        case .zxMeter: return zxStore.logs
        case .blueBabe: return blueStore.logs
        case .dlMeter: return dlStore.logs
        case .luXing: return luXingStore.logs
        case .suniu: return suniuStore.logs
        }
    }

    private var flowColor: Color {
        guard connected else { return Theme.secondary }
        switch panel.flowLabel {
        case "充电中": return Theme.green
        case "放电中": return Color(hex: 0x0EA5E9)
        case "均衡中": return Theme.orange
        default: return Theme.secondary
        }
    }

    // MARK: - Hero（居中 SOC 环 + 容量/规格）

    private var heroCard: some View {
        BatteryOverviewCard(
            soc: connected ? panel.soc : nil,
            status: statusText,
            capacity: connected ? String(format: "%.1f / %.1f", panel.remainCapacity, panel.fullCapacity) : nil,
            specification: connected ? (panel.cellCount > 0 ? "\(panel.typeLabel) / \(panel.cellCount)" : panel.typeLabel) : "--",
            specificationUnit: connected && panel.cellCount > 0 ? "串" : nil,
            tint: flowColor
        )
    }

    private var statusText: String { connected ? panel.flowLabel : "未连接" }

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
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(flowColor)
                    Spacer(minLength: 0)
                }
            }
        } else if entries.isEmpty {
            AppleCard(padding: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.green)
                    Text("电池状态正常")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.green)
                    Spacer()
                }
            }
        } else {
            AppleCard(padding: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("告警信息")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Theme.label)
                    ForEach(entries.indices, id: \.self) { index in
                        alarmBar(entries[index].text, critical: entries[index].critical)
                    }
                }
            }
        }
    }

    private func alarmBar(_ text: String, critical: Bool) -> some View {
        let color: Color = critical ? Theme.red : Theme.orange
        return HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 13, weight: .bold))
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

        return BatteryPowerCard(
            title: charging ? "预计充满" : "电池状态",
            status: charging ? estFull : statusText,
            powerTitle: charging ? "充电功率" : "实时功率",
            power: connected ? "\(power) W" : "--",
            tint: flowColor
        )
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
            MetricCard(icon: "bolt.fill", iconColor: Color(hex: 0x0EA5E9), title: "实时功率",
                       value: value(Double(abs(panel.power)), "%.0f"), unit: "W", valueColor: Color(hex: 0x0EA5E9))
            if (source != .luXing && source != .suniu) || panel.highestCell > 0 {
                MetricCard(icon: "arrow.up.circle.fill", iconColor: Theme.red, title: "最高电压",
                           value: value(panel.highestCell, "%.3f"), unit: "V", valueColor: Theme.red)
            }
            if (source != .luXing && source != .suniu) || panel.lowestCell > 0 {
                MetricCard(icon: "arrow.down.circle.fill", iconColor: Theme.teal, title: "最低电压",
                           value: value(panel.lowestCell, "%.3f"), unit: "V", valueColor: Theme.teal)
            }
            // 速牛真机不回逐串数据（[82..88] 全 0），压差有值才显示
            if (source != .luXing && source != .suniu) || panel.voltageDiff > 0 {
                MetricCard(icon: "waveform.path", iconColor: Theme.orange, title: "实时压差",
                           value: value(panel.voltageDiff, "%.3f"), unit: "V", valueColor: Theme.orange)
            }
            if source != .luXing || panel.mosTemperature != 0 {
                MetricCard(icon: "thermometer", iconColor: Theme.orange, title: "MOS 温度",
                           value: value(Double(panel.mosTemperature), "%.1f"), unit: "℃", valueColor: Theme.orange)
            }
            if source != .luXing || !panel.cellTemperatures.isEmpty {
                MetricCard(icon: "thermometer", iconColor: Color(hex: 0xF59E0B), title: "电芯温度",
                           value: connected
                               ? String(format: "%.1f", Double(panel.cellTemperatures.first ?? 0))
                               : "--",
                           unit: "℃", valueColor: Color(hex: 0xF59E0B))
            }
            if source != .luXing || panel.cycleCount > 0 {
                MetricCard(icon: "arrow.2.circlepath", iconColor: Theme.green, title: "循环次数",
                           value: cycleCountText, unit: "次", valueColor: Theme.green)
            }
        }
    }

    private var cycleCountText: String {
        guard connected else { return "--" }
        if source == .suniu { return suniuStore.table2.map { String($0.cycleCount) } ?? "--" }
        return String(panel.cycleCount)
    }

    /// 已连接时 0 就显示 0。横杠只留给还没连上的情况。
    private func value(_ number: Double, _ format: String) -> String {
        guard connected else { return "--" }
        return String(format: format, number)
    }

    // MARK: - 动态压差峰值

    private var diffPeakCard: some View {
        BatteryVoltagePeakCard(voltage: connected ? peakDiff : nil)
    }

    private var flowTint: Color {
        guard connected else { return Theme.secondary }
        switch panel.flowLabel {
        case "充电中": return Theme.green
        case "放电中": return Color(hex: 0x0EA5E9)
        case "均衡中": return Theme.orange
        default: return Theme.label
        }
    }

    private var batteryRows: [(String, String, Color)] {
        var rows: [(String, String, Color)] = [
            ("电池状态", connected ? panel.flowLabel : "未连接", flowTint),
            ("电池类型", panel.typeLabel, Theme.label),
            ("电芯串数", connected ? "\(panel.cellCount) 串" : "--", Theme.label),
        ]
        if source == .luXing || source == .suniu {
            // 陆行 EM02 / 速牛 SUNIU-Q 不上报 SOH / 运行时间 / MOS 开关 / 均衡：整行隐藏（没有的数据不显示）
            rows.append(("额定容量", connected && panel.fullCapacity > 0 ? String(format: "%.1f Ah", panel.fullCapacity) : "--", Theme.label))
            rows.append(("循环次数", source == .suniu || panel.cycleCount > 0 ? cycleCountText : "--", Theme.label))
            return rows
        }
        rows += [
            ("SOH", connected ? "\(panel.soh)%" : "--", !connected || panel.soh <= 0 ? Theme.label : (panel.soh >= 80 ? Theme.green : Theme.orange)),
            ("运行时间", connected ? runningTimeText(panel.runningTime) : "--", Theme.label),
            ("放电 MOS", panel.dischargeMOS ? "开" : "关", panel.dischargeMOS ? Theme.green : Theme.tertiary),
            ("充电 MOS", panel.chargeMOS ? "开" : "关", panel.chargeMOS ? Theme.green : Theme.tertiary),
            ("均衡", panel.balancing ? "均衡中" : "关闭", panel.balancing ? Theme.orange : Theme.tertiary),
        ]
        return rows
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
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Theme.label)
                    Spacer()
                    Text(connected ? "\(cells.count)串" : "—")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondary)
                }

                if connected, !cells.isEmpty {
                    HStack(spacing: 8) {
                        cellSummary("最高", String(format: "%.3f", hi), Theme.red)
                        cellSummary("最低", String(format: "%.3f", lo), Theme.teal)
                        cellSummary("平均", String(format: "%.3f", avg), Theme.brand)
                        cellSummary("压差", String(format: "%.3f", hi - lo), Theme.orange)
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
        if source.supportsCells { return "等待保护板单体数据…" }
        return "该计量模块不上报逐串电压，仅提供最高/最低/压差"
    }

    // MARK: - 嘉佰达运行履历（0x07/0x08，连接后自动采集）

    private var historySection: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("运行履历")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Theme.label)
                    Spacer()
                    Text(historyStatusText)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondary)
                }
                if bmsStore.jbdHistory.isEmpty {
                    Text(connected ? "正在采集，最多 20 条…" : "连接设备后采集运行履历")
                        .font(Theme.footnote)
                        .foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity, minHeight: 32)
                } else {
                    ForEach(Array(bmsStore.jbdHistory.enumerated()), id: \.offset) { entry in
                        if entry.offset > 0 { HairLine(inset: 0) }
                        historyRow(entry.element)
                    }
                }
            }
        }
    }

    private var historyStatusText: String {
        guard connected else { return "—" }
        if let total = bmsStore.jbdHistoryTotal, total > 0 {
            return "已读 \(min(bmsStore.jbdHistory.count, total))/\(total)"
        }
        return bmsStore.jbdHistory.isEmpty ? "采集中" : "\(bmsStore.jbdHistory.count) 条"
    }

    private func historyRow(_ record: JbdHistoryRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(record.typeName)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(record.type == 4 || record.type == 5 ? Theme.red : Theme.label)
                Spacer()
                Text(record.recordTime.isEmpty ? "时间未知" : record.recordTime)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondary)
            }
            HStack(spacing: 10) {
                Text(String(format: "%.2f V", record.totalVoltage))
                Text(String(format: "%.2f A", record.current))
                Text("高 #\(record.cellHighIndex) \(String(format: "%.3f", record.cellHigh))")
                Text("低 #\(record.cellLowIndex) \(String(format: "%.3f", record.cellLow))")
                Text("\(record.tempHigh)℃")
            }
            .font(.system(size: 11))
            .foregroundStyle(Theme.secondary)
            if !record.protectNames.isEmpty {
                Text(record.protectNames.joined(separator: "、"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.red)
            }
        }
        .padding(.vertical, 2)
    }

    private func cellSummary(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondary)
            Text(value)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity)
    }

    private func cellChip(number: Int, value: Double, hi: Double, lo: Double) -> some View {
        let isMax = hi != lo && abs(value - hi) < 0.0005
        let isMin = hi != lo && abs(value - lo) < 0.0005
        let accent: Color = isMax ? Theme.red : isMin ? Theme.teal : Theme.label
        return VStack(alignment: .leading, spacing: 6) {
            Text("#\(number)")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Theme.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(String(format: "%.3f", value))
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("V")
                    .font(.system(size: 10, weight: .semibold))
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
                .font(.system(size: 13, weight: .semibold))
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
                    .font(.system(size: 16))
                    .foregroundStyle(Theme.label)
                Spacer(minLength: 12)
                Text(value)
                    .font(.system(size: 16))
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

    private var meterSubPageTitle: String {
        switch source {
        case .suniu: return "匹配码与模块参数"
        default: return "校准与能量记录"
        }
    }

    @ViewBuilder
    private var meterDetailDestination: some View {
        switch source {
        case .zxMeter: ZxMeterDetailView(store: zxStore)
        case .blueBabe: BlueBabeMeterDetailView(store: blueStore)
        case .dlMeter: DLMeterDetailView(store: dlStore)
        case .luXing: LuXingMeterDetailView(store: luXingStore)
        case .suniu: SuniuMeterDetailView(store: suniuStore)
        case .bms: EmptyView()
        }
    }

    // MARK: - 设备设置

    private var settingsSheet: some View {
        let deviceName = ble.connectedDevice(for: source.kind)?.displayName ?? "未连接"
        let extras = panel.extras
        return NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    if source == .dlMeter {
                        DLMeterTokenEditor(store: dlStore)
                    }

                    settingsGroup("连接") {
                        settingsRow("设备", deviceName)
                        settingsRow("状态", connected ? "已连接" : "未连接", tint: connected ? Theme.green : Theme.secondary)
                        settingsRow("协议", source.isMeter ? source.cardTitle : bmsStore.brand.title)
                        settingsRow("轮询", isPolling ? "进行中" : "已暂停", tint: isPolling ? Theme.green : Theme.secondary, showsDivider: false)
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
                        if source != .dlMeter, source != .luXing {
                            NavigationLink {
                                meterDetailDestination
                            } label: {
                                HStack {
                                    Text(meterSubPageTitle)
                                        .font(.system(size: 16))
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
                    }

                    settingsGroup("电池") {
                        ForEach(batteryRows.indices, id: \.self) { index in
                            let row = batteryRows[index]
                            settingsRow(row.0, row.1, tint: row.2, showsDivider: index < batteryRows.count - 1)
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
        }
    }
}
