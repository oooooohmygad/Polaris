import SwiftUI

/// 智控模块详情页的导航路由（不是蓝牙设备，不进 DeviceKind）
enum ZikongRoute: Hashable {
    case remote
}

/// 智控模块详情页：远程网关（4G 盒子）经 BLE 连 zx 计量模块，转发上来的蚂蚁 BMS 0x11 实时帧。
/// 版式与保护板详情页一致，数据源换成 `ZikongRemoteStore`（WebSocket）。
struct ZikongDetailView: View {
    @ObservedObject private var store = ZikongRemoteStore.shared
    @ObservedObject private var debugMode = DebugModeStore.shared
    /// 设备设置里填的设备名称，作为导航标题（空则回退「智控模块」）
    @AppStorage("device.zikong.deviceName") private var deviceName = ""

    @State private var peakDiff: Double = 0
    @State private var copyToast = false
    /// 右上角图标弹出的「链路与日志」面板
    @State private var showLinkSheet = false

    private var rt: BMSRealtime? { store.realtime }
    /// 有数据且未过期才算「在线」
    private var live: Bool { store.isConnected && rt != nil && !store.isStale }
    private var hasData: Bool { rt != nil }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 8) {
                heroCard
                if hasData { statusBar }
                if hasData { chargeCard }
                metricsGrid
                diffPeakCard
                cellsSection
                if debugMode.isEnabled { rawCard }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 48)
        }
        .background(Theme.groupedBackground)
        .navigationTitle(deviceName.trimmingCharacters(in: .whitespaces).isEmpty ? "智控模块" : deviceName)
        .navigationBarTitleDisplayMode(.inline)
        .deviceDetailActions {
            if store.isConnecting {
                Button { store.pause() } label: {
                    Label("取消连接", systemImage: "xmark")
                }
            } else if store.isConnected {
                Button { store.pause() } label: {
                    Label("断开连接", systemImage: "link.slash")
                }
            } else {
                Button { store.connect() } label: {
                    Label("连接设备", systemImage: "link")
                }
            }
            Section("设备维护") {
                Button { showLinkSheet = true } label: {
                    Label("链路与日志", systemImage: "antenna.radiowaves.left.and.right")
                }
            }
        }
        .sheet(isPresented: $showLinkSheet) { linkSheet }
        .onAppear { store.connect() }
        .onDisappear {
            // 不在这里断开：退详情页回到设备列表，第一行卡片还要继续显示实时数据。
            // 断开统一由设备页在离开「设备」Tab 时负责。
            store.resumeIfNeeded()
        }
        .onChange(of: rt?.voltageDiff ?? 0) { _, diff in
            if diff > peakDiff { peakDiff = diff }
        }
        .overlay(alignment: .bottom) {
            if copyToast {
                Text("已复制到剪贴板")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Theme.label.opacity(0.85), in: Capsule())
                    .padding(.bottom, 24)
            }
        }
        .animation(.easeOut(duration: 0.2), value: copyToast)
    }

    // MARK: - 颜色 / 文案

    private var flowLabel: String {
        guard let rt else { return "--" }
        return rt.flowLabel
    }

    private var flowColor: Color {
        guard live else { return Theme.secondary }
        switch flowLabel {
        case "充电中": return Theme.green
        case "放电中": return Color(hex: 0x0EA5E9)
        case "均衡中": return Theme.orange
        default: return Theme.secondary
        }
    }

    private var linkText: String {
        if store.isConnecting && !store.isConnected { return "连接中" }
        if !store.isConnected { return "未连接" }
        if rt == nil { return "等待数据" }
        return store.isStale ? "数据已过期" : "实时"
    }

    private var linkColor: Color {
        if !store.isConnected { return store.isConnecting ? Theme.orange : Theme.secondary }
        if rt == nil || store.isStale { return Theme.orange }
        return Theme.green
    }

    private func value(_ number: Double, _ format: String) -> String {
        guard hasData else { return "--" }
        return String(format: format, number)
    }

    // MARK: - Hero

    private var heroCard: some View {
        AppleCard(padding: 0) {
            VStack(spacing: 0) {
                ZStack {
                    Circle()
                        .stroke(Theme.surfaceAlt, lineWidth: 12)
                    Circle()
                        .trim(from: 0, to: hasData ? CGFloat(min(1, max(0, Double(rt?.soc ?? 0) / 100))) : 0)
                        .stroke(flowColor, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeInOut(duration: 0.45), value: rt?.soc ?? 0)

                    VStack(spacing: 6) {
                        if hasData {
                            HStack(alignment: .firstTextBaseline, spacing: 2) {
                                Text("\(rt?.soc ?? 0)")
                                    .font(.system(size: 46, weight: .bold, design: .rounded))
                                    .foregroundStyle(Theme.label)
                                Text("%")
                                    .font(.system(size: 22, weight: .bold))
                                    .foregroundStyle(Theme.label)
                            }
                        } else {
                            Text("--")
                                .font(.system(size: 44, weight: .bold, design: .rounded))
                                .foregroundStyle(Theme.label)
                        }
                        Text(hasData ? flowLabel : linkText)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.secondary)
                    }
                }
                .frame(width: 180, height: 180)
                .padding(.vertical, 22)

                Divider().opacity(0.6)

                HStack(spacing: 0) {
                    infoCell(
                        "容量概览",
                        hasData
                            ? String(format: "%.1f / %.1f", rt?.remainingCapacity ?? 0, rt?.physicalCapacity ?? 0)
                            : "--",
                        hasData ? "Ah" : nil
                    )
                    Rectangle()
                        .fill(Theme.separator.opacity(0.5))
                        .frame(width: 1, height: 34)
                    infoCell(
                        "电池规格",
                        hasData
                            ? ((rt?.cellCount ?? 0) > 0 ? "\(rt?.typeLabel ?? "--") / \(rt?.cellCount ?? 0)" : (rt?.typeLabel ?? "--"))
                            : "--",
                        hasData && (rt?.cellCount ?? 0) > 0 ? "串" : nil
                    )
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 8)
            }
        }
    }

    private func infoCell(_ label: String, _ value: String, _ unit: String?) -> some View {
        VStack(spacing: 4) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let unit {
                    Text(unit)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 链路与日志面板（右上角图标弹出）

    private var linkSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 8) {
                    linkCard
                    gatewayLogCard
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("链路与日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showLinkSheet = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - 链路卡（网关 / BLE / 数据时间）

    private var linkCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(linkColor)
                    Text("远程链路")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.label)
                    Spacer(minLength: 4)
                    StatusPill(text: linkText, color: linkColor, pulsing: live)
                }
                row("网关", store.status?.deviceId.isEmpty == false ? store.status?.deviceId : "--")
                row("网关蓝牙",
                    store.status == nil
                        ? "--"
                        : "\((store.status?.bleConnected ?? false) ? "已连接" : "未连接")"
                            + (store.status?.bleTarget.isEmpty == false ? " · \(store.status?.bleTarget ?? "")" : ""))
                row("BMS 模式", store.status?.bmsType.isEmpty == false ? store.status?.bmsType : "--")
                row("数据时间", store.lastFrameTimeText.isEmpty ? "--" : store.lastFrameTimeText)
                row("累计帧数", "\(store.frameCount)")
                if let error = store.lastError, !store.isConnected {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func row(_ label: String, _ value: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
            Spacer(minLength: 8)
            Text(value ?? "--")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.label)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    // MARK: - 状态条（告警）

    private var alarmEntries: [(text: String, critical: Bool)] {
        guard let rt else { return [] }
        let names = BMSProtocol.displayWarningNames(rt.warningFlags)
            + BMSProtocol.flagNames(rt.protectFlags, table: BMSProtocol.protectFlags)
        return names.map { (text: $0, critical: BatteryPanelData.isCriticalAlarm($0)) }
    }

    @ViewBuilder
    private var statusBar: some View {
        let entries = alarmEntries
        if entries.isEmpty {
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
        let charging = flowLabel == "充电中"
        let power = abs(rt?.power ?? 0)
        let full = rt?.physicalCapacity ?? 0
        let remain = rt?.remainingCapacity ?? 0
        let current = abs(rt?.current ?? 0)
        let estFull: String = {
            guard charging, full > 0, full > remain, current > 0.1 else { return "--" }
            return formatDuration((full - remain) / current)
        }()
        return AppleCard(padding: 14) {
            HStack(spacing: 12) {
                CircleIconBadge(icon: "bolt.fill", color: flowColor, size: 42)
                VStack(alignment: .leading, spacing: 4) {
                    Text(charging ? "预计充满" : "电池状态")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                    Text(charging ? estFull : flowLabel)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Theme.label)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(charging ? "充电功率" : "实时功率")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                    Text("\(power) W")
                        .font(.system(size: 18, weight: .bold))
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

    // MARK: - 指标网格

    private var metricsGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            MetricCard(icon: "battery.100", iconColor: Theme.brand, title: "总电压",
                       value: value(rt?.totalVoltage ?? 0, "%.2f"), unit: "V", valueColor: Theme.brand)
            MetricCard(icon: "gauge", iconColor: flowColor, title: "实时电流",
                       value: value(abs(rt?.current ?? 0), "%.1f"), unit: "A", valueColor: flowColor)
            MetricCard(icon: "bolt.fill", iconColor: Color(hex: 0x0EA5E9), title: "实时功率",
                       value: value(Double(abs(rt?.power ?? 0)), "%.0f"), unit: "W", valueColor: Color(hex: 0x0EA5E9))
            MetricCard(icon: "arrow.up.circle.fill", iconColor: Theme.red, title: "最高电压",
                       value: value(rt?.highestCell ?? 0, "%.3f"), unit: "V", valueColor: Theme.red)
            MetricCard(icon: "arrow.down.circle.fill", iconColor: Theme.teal, title: "最低电压",
                       value: value(rt?.lowestCell ?? 0, "%.3f"), unit: "V", valueColor: Theme.teal)
            MetricCard(icon: "waveform.path", iconColor: Theme.orange, title: "实时压差",
                       value: value(rt?.voltageDiff ?? 0, "%.3f"), unit: "V", valueColor: Theme.orange)
            MetricCard(icon: "thermometer", iconColor: Theme.orange, title: "MOS 温度",
                       value: value(Double(rt?.mosTemperature ?? 0), "%.1f"), unit: "℃", valueColor: Theme.orange)
            MetricCard(icon: "thermometer", iconColor: Color(hex: 0xF59E0B), title: "电芯温度",
                       value: hasData ? String(format: "%.1f", Double(rt?.temperatures.first ?? 0)) : "--",
                       unit: "℃", valueColor: Color(hex: 0xF59E0B))
            MetricCard(icon: "arrow.2.circlepath", iconColor: Theme.green, title: "循环次数",
                       value: value(Double(cycleCount), "%.0f"), unit: "次", valueColor: Theme.green)
        }
    }

    /// 官方公式：循环次数 = ceil(总循环容量Ah ÷ 物理容量Ah)
    private var cycleCount: Int {
        guard let rt else { return 0 }
        if rt.cycleCount > 0 { return rt.cycleCount }
        return rt.physicalCapacity > 0 ? Int(ceil(rt.cycleCapacity / rt.physicalCapacity)) : 0
    }

    // MARK: - 压差峰值

    private var diffPeakCard: some View {
        AppleCard(padding: 12) {
            HStack(spacing: 10) {
                CircleIconBadge(icon: "waveform.path.ecg", color: Theme.orange, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("动态压差峰值")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.label)
                    Text("本次会话历史最大单体压差")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                }
                Spacer()
                Text(hasData ? String(format: "%.3f V", peakDiff) : "--")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color(hex: 0xF5A623))
            }
        }
    }

    // MARK: - 单体电压

    private var cellsSection: some View {
        let cells = rt?.cellVoltages ?? []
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
                    Text(hasData ? "\(cells.count)串" : "—")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondary)
                }

                if hasData, !cells.isEmpty {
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
                    Text(hasData ? "等待保护板单体数据…" : "连接远程网关后显示单体电压")
                        .font(Theme.footnote)
                        .foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
        }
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

    // MARK: - 网关日志

    private var gatewayLogCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("网关日志")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.label)
                    Spacer()
                    Text(store.gatewayLogs.isEmpty ? "--" : "\(store.gatewayLogs.count) 条")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondary)
                }
                if store.gatewayLogs.isEmpty {
                    Text("连接远程网关后显示它的蓝牙连接与运行记录")
                        .font(Theme.footnote)
                        .foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity, minHeight: 32)
                } else {
                    ForEach(Array(store.gatewayLogs.suffix(12).enumerated()), id: \.offset) { _, item in
                        gatewayLogRow(item)
                    }
                }
            }
        }
    }

    private func gatewayLogRow(_ item: ZikongGatewayLog) -> some View {
        let color: Color = item.isError ? Theme.red : (item.isWarn ? Theme.orange : Theme.secondary)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(item.level.uppercased())
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(color)
                Text(item.time)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.tertiary)
                Spacer(minLength: 0)
            }
            Text(item.message)
                .font(.system(size: 11))
                .foregroundStyle(item.isError || item.isWarn ? color : Theme.label)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 原始帧（调试）

    private var rawCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("原始帧")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.label)
                    Spacer()
                    Button {
                        UIPasteboard.general.string = rt?.rawHex ?? ""
                        copyToast = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copyToast = false }
                    } label: {
                        Text("复制")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.brand)
                    }
                    .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                }
                Text(rt?.rawHex.isEmpty == false ? (rt?.rawHex ?? "") : "--")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                if !store.logs.isEmpty {
                    Divider().opacity(0.6)
                    ForEach(Array(store.logs.suffix(8).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Theme.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
}
