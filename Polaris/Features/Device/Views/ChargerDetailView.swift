import SwiftUI

/// 蚂蚁充电机详情页（协议 3.0.2）：
/// Hero（输出电压/电流大数字 + 能量流 + SOC 电池）→ 控制台（权限门禁 + 控制指令）
/// → 电源模式 → 输入侧 → 温度 → 充电统计 → 提示消息（提示位/保护位）→ 历史日志
/// → 参数编辑（电源参数 + 盲充 1-3 + 单体组，func 22 逐项写入）→ 诊断/设置。
struct ChargerDetailView: View {
    @EnvironmentObject private var ble: DeviceBLEManager
    @ObservedObject var store: ChargerStore
    @State private var showDiagnostics = false
    @State private var showSettings = false
    @State private var showService = false
    @State private var showParams = false
    @State private var showPassword = false
    @State private var hwPasswordDraft = ""
    @State private var fullglowPasswordDraft = ""
    @State private var fullglowVoltageDraft = ""
    @State private var fullglowCurrentDraft = ""
    @State private var fullglowVoltageError: String? = nil
    @State private var fullglowCurrentError: String? = nil
    @State private var confirmFullglowForceOutput = false
    @State private var copyToast = false
    @State private var confirmAction: ChargerControlAction?

    private var rt: ChargerRealtime? { store.realtime }
    private var connected: Bool { ble.isConnected(.charger) }
    private var hasData: Bool { connected && (rt?.parsed ?? false) }
    private var charging: Bool { rt?.isCharging ?? false }
    private var auth: Int { store.currentAuth }
    private var isAnt: Bool { store.activeBrand == .ant }
    private var isFullglow: Bool { store.activeBrand == .fullglow }

    var body: some View {
        ScrollView(showsIndicators: false) {
            AppleProDeviceDetailStack(bottom: 48) {
                headerRow
                AppleProDeviceSection(title: "充电概览")
                heroCard
                if isAnt {
                    AppleProDeviceSection(title: "充电控制")
                    controlCard
                    powerModeCard
                    AppleProDeviceSection(title: "运行数据")
                    inputCard
                    temperatureCard
                    statsCard
                    statusCard
                    AppleProDeviceSection(title: "历史记录")
                    historyCard
                } else if isFullglow {
                    if connected, store.fullglow != nil, !store.isFullglowUnlocked {
                        AppleProDeviceSection(title: "设备密码验证")
                        fullglowPasswordCard
                    }
                    AppleProDeviceSection(title: "需求参数设置")
                    fullglowSettingsCard
                    AppleProDeviceSection(title: "充电控制")
                    fullglowControlCard
                    AppleProDeviceSection(title: "充电实时信息")
                    fullglowRealtimeCard
                    AppleProDeviceSection(title: "输入端状态")
                    fullglowInputCard
                } else {
                    if store.activeBrand.requiresCredential {
                        AppleProDeviceSection(title: "只读鉴权")
                        hwCredentialCard
                    }
                    AppleProDeviceSection(title: "协议与遥测")
                    multiBrandTelemetryCard
                }
            }
        }
        .background(Theme.groupedBackground)
        .navigationTitle(isAnt ? "充电机" : (isFullglow ? "富格快充" : "\(store.activeBrand.title)充电器"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !store.activeBrand.isPassive {
                    Button {
                        store.isPolling ? store.stopPolling() : store.startPolling()
                    } label: {
                        Image(systemName: store.isPolling ? "pause.circle" : "play.circle")
                    }
                    .accessibilityLabel(store.isPolling ? "暂停轮询" : "开始轮询")
                }
                if isAnt {
                    Button {
                        showParams = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("参数")
                }
                Button {
                    showDiagnostics = true
                } label: {
                    Image(systemName: "waveform.path.ecg")
                }
                .accessibilityLabel("诊断")
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("设置")
            }
        }
        .onAppear {
            hwPasswordDraft = store.hwCredential
            fullglowPasswordDraft = store.fullglowPassword
            if let fg = store.fullglow {
                fullglowVoltageDraft = Self.formatCompactDecimal(fg.demandVoltage)
                fullglowCurrentDraft = Self.formatCompactDecimal(fg.demandCurrent)
            }
            store.attach(ble)
            store.startPolling()
        }
        .onChange(of: store.fullglow?.demandVoltage) { _, newValue in
            if let newValue, fullglowVoltageDraft.isEmpty {
                fullglowVoltageDraft = Self.formatCompactDecimal(newValue)
            }
        }
        .onChange(of: store.fullglow?.demandCurrent) { _, newValue in
            if let newValue, fullglowCurrentDraft.isEmpty {
                fullglowCurrentDraft = Self.formatCompactDecimal(newValue)
            }
        }
        .confirmationDialog(
            "确认开启强制输出？",
            isPresented: $confirmFullglowForceOutput,
            titleVisibility: .visible
        ) {
            Button("确认开启强制输出", role: .destructive) {
                Task { await store.setFullglowForceOutput(true) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("强制输出会在未检测到电池连接时直接输出高压（当前设定 \(store.fullglow.map { String(format: "%.1fV", $0.demandVoltage) } ?? "--")），请确认接口安全无短路。")
        }
        .onDisappear {
            store.stopPolling()
            store.deactivate()
        }
        .sheet(isPresented: $showDiagnostics) { diagnosticsSheet }
        .sheet(isPresented: $showSettings) { settingsSheet }
        .sheet(isPresented: $showService) { ChargerServiceView(store: store) }
        .sheet(isPresented: $showParams) { paramsSheet }
        .sheet(isPresented: $showPassword) { passwordSheet }
        .confirmationDialog(
            confirmAction.map { "确认\($0.title)？" } ?? "",
            isPresented: Binding(get: { confirmAction != nil }, set: { if !$0 { confirmAction = nil } }),
            titleVisibility: .visible
        ) {
            Button("确认执行", role: .destructive) {
                if let action = confirmAction { Task { await store.performControl(action) } }
                confirmAction = nil
            }
            Button("取消", role: .cancel) { confirmAction = nil }
        } message: {
            Text(confirmAction.map { "\($0.title) 会立即下发到设备（func 0x51）。" } ?? "")
        }
        .overlay(alignment: .bottom) { toastOverlay }
    }

    // MARK: - Toast

    @ViewBuilder
    private var toastOverlay: some View {
        if let toast = store.controlToast {
            ToastView(text: toast)
                .padding(.bottom, 24)
                .transition(Motion.gatedTransition(.move(edge: .bottom).combined(with: .opacity)))
                .task(id: toast) {
                    try? await Task.sleep(nanoseconds: 2_200_000_000)
                    store.clearToast()
                }
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ble.connectedDevice(for: .charger)?.displayName ?? "充电机")
                    .scaledFont(24, weight: .bold)
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                Text(store.activeBrand.title + (isAnt ? "" : (isFullglow ? " · 实时遥测与压流控制" : " · 只读遥测")))
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 8)
            StatusPill(
                text: connected
                    ? (isAnt ? "已连接 · \(auth) 级权限" : (isFullglow ? (store.isFullglowUnlocked ? "已连接 · 已解锁" : "已连接 · 待输密码") : "已连接 · 只读"))
                    : "未连接",
                color: connected ? AppleProColors.charge : Theme.secondary,
                pulsing: connected
            )
        }
    }

    // MARK: - 富格快充（FULLGLOW）专属卡片

    private static func formatCompactDecimal(_ value: Double) -> String {
        abs(value - value.rounded()) < 0.05
            ? String(format: "%.0f", value)
            : String(format: "%.1f", value)
    }

    private static func parseDecimalInput(_ text: String) -> Double? {
        let cleaned = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "，", with: ".")
            .replacingOccurrences(of: ",", with: ".")
        return Double(cleaned)
    }

    private var fullglowPasswordCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield.fill")
                        .foregroundStyle(AppleProColors.warning)
                    Text("请输入设备密码以解锁压流与开关控制")
                        .scaledFont(13.5, weight: .semibold)
                        .foregroundStyle(Theme.label)
                }
                HStack(spacing: 8) {
                    SecureField("请输入 6 位设备密码", text: $fullglowPasswordDraft)
                        .keyboardType(.numberPad)
                        .scaledFont(15, weight: .semibold, design: .monospaced)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    Button("确认") {
                        _ = store.verifyFullglowPassword(fullglowPasswordDraft)
                    }
                    .scaledFont(13.5, weight: .bold)
                    .foregroundStyle(AppleProColors.onAction)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(Theme.brand, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .disabled(fullglowPasswordDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let err = store.fullglowPasswordError {
                    Text(err)
                        .scaledFont(12, weight: .medium)
                        .foregroundStyle(AppleProColors.danger)
                }
                Text("验证通过后本机自动记住密码，下次连接免输；实时监控数据无需密码即可查看。")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
            }
        }
    }

    private var fullglowSettingsCard: some View {
        let fg = store.fullglow
        let canWrite = connected && store.isFullglowUnlocked
        let vRange = fg?.validVoltageRange ?? (66.0...101.0)
        let iRange = fg?.validCurrentRange ?? (2.0...60.0)
        let voltagePresets: [Double] = [67.2, 72, 84, 87.6, 96].filter { vRange.contains($0) }
        let currentPresets: [Double] = [8, 10, 12, 15, 20, 30].filter { iRange.contains($0) }

        return AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 14) {
                // 需求电压（cmd 0xF3，严格限制 66~101V）
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("需求电压")
                            .scaledFont(13.5, weight: .semibold)
                            .foregroundStyle(Theme.label)
                        Text(String(format: "%.0f~%.0fV", vRange.lowerBound, vRange.upperBound))
                            .scaledFont(11, weight: .semibold, design: .rounded)
                            .foregroundStyle(Theme.tertiary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.surfaceAlt, in: Capsule())
                        Spacer()
                        Text(fg.map { String(format: "%.1f V", $0.demandVoltage) } ?? "--")
                            .scaledFont(16, weight: .bold, design: .rounded)
                            .monospacedDigit()
                            .foregroundStyle(Theme.brand)
                    }
                    HStack(spacing: 8) {
                        TextField(
                            String(format: "%.0f~%.0f V", vRange.lowerBound, vRange.upperBound),
                            text: $fullglowVoltageDraft
                        )
                        .keyboardType(.decimalPad)
                        .scaledFont(15, weight: .semibold, design: .rounded)
                        .monospacedDigit()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .onChange(of: fullglowVoltageDraft) { _, _ in
                            fullglowVoltageError = nil
                        }

                        Button("设定") {
                            guard let val = Self.parseDecimalInput(fullglowVoltageDraft), vRange.contains(val) else {
                                fullglowVoltageError = String(format: "需求电压必须限制在 %.0f ~ %.0f V 之间", vRange.lowerBound, vRange.upperBound)
                                return
                            }
                            fullglowVoltageError = nil
                            Task { await store.setFullglowVoltage(val) }
                        }
                        .scaledFont(13.5, weight: .bold)
                        .foregroundStyle(AppleProColors.onAction)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(canWrite ? Theme.brand : Theme.secondary.opacity(0.4), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .disabled(!canWrite || fullglowVoltageDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if let fullglowVoltageError {
                        Text(fullglowVoltageError)
                            .scaledFont(11.5, weight: .semibold)
                            .foregroundStyle(AppleProColors.danger)
                    }
                    if !voltagePresets.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(voltagePresets, id: \.self) { volts in
                                let active = fg.map { abs($0.demandVoltage - volts) < 0.15 } ?? false
                                Button {
                                    fullglowVoltageDraft = Self.formatCompactDecimal(volts)
                                    fullglowVoltageError = nil
                                    Task { await store.setFullglowVoltage(volts) }
                                } label: {
                                    Text("\(Self.formatCompactDecimal(volts))V")
                                        .scaledFont(12, weight: .semibold, design: .rounded)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 30)
                                        .foregroundStyle(active ? AppleProColors.onAction : Theme.label)
                                        .background(
                                            active ? Theme.brand : Theme.surfaceAlt,
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        )
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                                .disabled(!canWrite)
                            }
                        }
                    }
                }

                Divider().opacity(0.5)

                // 需求电流（cmd 0xF4，严格限制 2~60A）
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("需求电流")
                            .scaledFont(13.5, weight: .semibold)
                            .foregroundStyle(Theme.label)
                        Text(String(format: "%.0f~%.0fA", iRange.lowerBound, iRange.upperBound))
                            .scaledFont(11, weight: .semibold, design: .rounded)
                            .foregroundStyle(Theme.tertiary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.surfaceAlt, in: Capsule())
                        Spacer()
                        Text(fg.map { String(format: "%.1f A", $0.demandCurrent) } ?? "--")
                            .scaledFont(16, weight: .bold, design: .rounded)
                            .monospacedDigit()
                            .foregroundStyle(Theme.brand)
                    }
                    HStack(spacing: 8) {
                        TextField(
                            String(format: "%.0f~%.0f A", iRange.lowerBound, iRange.upperBound),
                            text: $fullglowCurrentDraft
                        )
                        .keyboardType(.decimalPad)
                        .scaledFont(15, weight: .semibold, design: .rounded)
                        .monospacedDigit()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .onChange(of: fullglowCurrentDraft) { _, _ in
                            fullglowCurrentError = nil
                        }

                        Button("设定") {
                            guard let val = Self.parseDecimalInput(fullglowCurrentDraft), iRange.contains(val) else {
                                fullglowCurrentError = String(format: "需求电流必须限制在 %.0f ~ %.0f A 之间", iRange.lowerBound, iRange.upperBound)
                                return
                            }
                            fullglowCurrentError = nil
                            Task { await store.setFullglowCurrent(val) }
                        }
                        .scaledFont(13.5, weight: .bold)
                        .foregroundStyle(AppleProColors.onAction)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(canWrite ? Theme.brand : Theme.secondary.opacity(0.4), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .disabled(!canWrite || fullglowCurrentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if let fullglowCurrentError {
                        Text(fullglowCurrentError)
                            .scaledFont(11.5, weight: .semibold)
                            .foregroundStyle(AppleProColors.danger)
                    }
                    if !currentPresets.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(currentPresets, id: \.self) { amps in
                                let active = fg.map { abs($0.demandCurrent - amps) < 0.2 } ?? false
                                Button {
                                    fullglowCurrentDraft = Self.formatCompactDecimal(amps)
                                    fullglowCurrentError = nil
                                    Task { await store.setFullglowCurrent(amps) }
                                } label: {
                                    Text("\(Self.formatCompactDecimal(amps))A")
                                        .scaledFont(12, weight: .semibold, design: .rounded)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 30)
                                        .foregroundStyle(active ? AppleProColors.onAction : Theme.label)
                                        .background(
                                            active ? Theme.brand : Theme.surfaceAlt,
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        )
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                                .disabled(!canWrite)
                            }
                        }
                    }
                }
            }
        }
    }

    private var fullglowControlCard: some View {
        let fg = store.fullglow
        let canWrite = connected && store.isFullglowUnlocked
        return AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: Binding(
                    get: { fg?.autoShutdownOnFull ?? false },
                    set: { newVal in Task { await store.setFullglowAutoShutdown(newVal) } }
                )) {
                    Text("充满关机")
                        .scaledFont(14, weight: .medium)
                        .foregroundStyle(Theme.label)
                }
                .tint(AppleProColors.charge)
                .disabled(!canWrite)

                Toggle(isOn: Binding(
                    get: { fg?.nightMode ?? false },
                    set: { newVal in Task { await store.setFullglowNightMode(newVal) } }
                )) {
                    Text("夜间模式")
                        .scaledFont(14, weight: .medium)
                        .foregroundStyle(Theme.label)
                }
                .tint(Theme.brand)
                .disabled(!canWrite)

                Toggle(isOn: Binding(
                    get: { fg?.forceOutput ?? false },
                    set: { newVal in
                        if newVal {
                            confirmFullglowForceOutput = true
                        } else {
                            Task { await store.setFullglowForceOutput(false) }
                        }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("强制输出")
                            .scaledFont(14, weight: .medium)
                            .foregroundStyle(Theme.label)
                        Text("未接电池时强制建压输出，开启需确认")
                            .scaledFont(11)
                            .foregroundStyle(Theme.tertiary)
                    }
                }
                .tint(AppleProColors.warning)
                .disabled(!canWrite)

                Toggle(isOn: Binding(
                    get: { fg?.chargingAnimationEnabled ?? false },
                    set: { newVal in Task { await store.setFullglowChargingAnimation(newVal) } }
                )) {
                    Text("充电动图")
                        .scaledFont(14, weight: .medium)
                        .foregroundStyle(Theme.label)
                }
                .tint(Theme.brand)
                .disabled(!canWrite)
            }
        }
    }

    private var fullglowRealtimeCard: some View {
        let fg = store.fullglow
        return AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                metricLine("电池连接状态", fg.map { $0.batteryConnected ? "已连接" : "电池未连接" } ?? "--")
                metricLine("输出状态", fg?.outputStateText ?? "--")
                metricLine("输出电压", fg.map { String(format: "%.2f V", $0.outputVoltage) } ?? "--")
                metricLine("输出电流", fg.map { String(format: "%.2f A", $0.outputCurrent) } ?? "--")
                metricLine("内部电压", fg.map { String(format: "%.2f V", $0.internalVoltage) } ?? "--")
                metricLine("充电功率", fg.map { String(format: "%.0f W", $0.outputPowerW) } ?? "--")
                metricLine("充入电量", fg.map { String(format: "%.2f Ah", $0.chargedAh) } ?? "--")
                metricLine("工作温度", fg.map { String(format: "%.0f ℃", $0.workTempC) } ?? "--")
            }
        }
    }

    private var fullglowInputCard: some View {
        let fg = store.fullglow
        return AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                metricLine("输入状态", fg?.inputStateText ?? "--")
                metricLine("输入电源", fg?.inputSourceText ?? "--")
                metricLine("输入电压", fg.map { String(format: "%.1f V", $0.inputVoltage) } ?? "--")
                metricLine("输入电流", fg.map { String(format: "%.1f A", $0.inputCurrent) } ?? "--")
                metricLine("输入端温度", fg.map { String(format: "%.0f ℃", $0.inputTempC) } ?? "--")
                metricLine("PFC 母线电压", fg.map { String(format: "%.0f V", $0.pfcBusVoltage) } ?? "--")
            }
        }
    }

    // MARK: - 多品牌只读遥测卡片（本富 / 力芯源 / 脉力诚 B / 极冲·英盟 / HW 智能 / CAN_v133）

    private var hwCredentialCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("HW 智能设备密码")
                    .font(Theme.headline)
                    .foregroundStyle(Theme.label)
                HStack(spacing: 8) {
                    SecureField("输入设备密码（MD5 大写鉴权）", text: $hwPasswordDraft)
                        .scaledFont(14, design: .monospaced)
                        .padding(10)
                        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Button("鉴权") {
                        Task { await store.submitHWCredential(hwPasswordDraft) }
                    }
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(AppleProColors.onAction)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Theme.brand, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .disabled(!connected || hwPasswordDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Text("仅用于本机计算 CMD 0x02 鉴权帧以读取电压、电流与温度，不会发送写控制命令。")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
            }
        }
    }

    private var multiBrandTelemetryCard: some View {
        let reading = store.multiReading
        return AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(store.activeBrand.title)
                        .font(Theme.headline)
                        .foregroundStyle(Theme.label)
                    Spacer()
                    Text(store.activeBrand.isPassive ? "被动监听" : "只读轮询")
                        .scaledFont(11, weight: .bold)
                        .foregroundStyle(Theme.brand)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Theme.brand.opacity(0.12), in: Capsule())
                }

                Text(store.activeBrand.protocolSummary)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondary)

                if !store.brandStatusText.isEmpty {
                    Text(store.brandStatusText)
                        .scaledFont(12, weight: .medium)
                        .foregroundStyle(Theme.brand)
                }

                Divider().opacity(0.5)

                VStack(spacing: 7) {
                    metricLine("输出电压", reading.map { String(format: "%.2f V", $0.voltage) } ?? "--")
                    metricLine("输出电流", reading.map { String(format: "%.2f A", $0.current) } ?? "--")
                    metricLine("实时功率", reading.map { String(format: "%.1f W", $0.effectivePower) } ?? "--")
                    if let temps = reading?.temperatures, !temps.isEmpty {
                        metricLine("设备温度", temps.map { String(format: "%.1f ℃", $0) }.joined(separator: " / "))
                    }
                    if let ah = reading?.chargedAh {
                        metricLine("累计充入", String(format: "%.2f Ah", ah))
                    }
                    if let st = reading?.stateCode {
                        metricLine("状态码", "\(st)")
                    }
                }

                if let hex = reading?.rawHex, !hex.isEmpty {
                    Divider().opacity(0.5)
                    Text("最近原始帧：\(hex)")
                        .scaledFont(11, design: .monospaced)
                        .foregroundStyle(Theme.tertiary)
                        .lineLimit(3)
                }

                Text("安全策略：该品牌协议当前保持严格只读，不发送任何充电启停或压流写入指令；可在右上角设置切换充电器品牌。")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func metricLine(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .scaledFont(13)
                .foregroundStyle(Theme.secondary)
            Spacer()
            Text(value)
                .scaledFont(13.5, weight: .semibold, design: .rounded)
                .monospacedDigit()
                .foregroundStyle(Theme.label)
        }
    }

    // MARK: - Hero（充电状态 + 输出大数字 + 能量流）

    private var heroCard: some View {
        AppleCard(padding: 0) {
            VStack(spacing: 0) {
                // 状态徽章
                HStack(spacing: 8) {
                    Circle()
                        .fill(charging ? AppleProColors.charge : Theme.secondary)
                        .frame(width: 7, height: 7)
                    Text(charging ? "充电中" : (connected ? (hasData ? "待机" : "等待数据") : "未连接"))
                        .scaledFont(13, weight: .bold)
                        .foregroundStyle(charging ? AppleProColors.charge : Theme.secondary)
                    if hasData {
                        Text("输出功率 \(Int(rt?.outputPower ?? 0)) W")
                            .scaledFont(12)
                            .foregroundStyle(Theme.tertiary)
                    }
                    Spacer()
                    if hasData {
                        Text(modeTitle)
                            .scaledFont(12, weight: .semibold)
                            .foregroundStyle(Theme.brand)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Theme.brand.opacity(0.10), in: Capsule())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)

                // 大数字行
                HStack(alignment: .center, spacing: 0) {
                    bigMetric(value: hasData ? String(format: "%.1f", rt?.outputVoltage ?? 0) : "--",
                              unit: "V", label: "输出电压", color: Theme.brand)
                    Rectangle()
                        .fill(Theme.separator.opacity(0.4))
                        .frame(width: 1, height: 52)
                    bigMetric(value: hasData ? String(format: "%.2f", rt?.outputCurrent ?? 0) : "--",
                              unit: "A", label: "输出电流", color: AppleProColors.action)
                }
                .padding(.top, 10)

                // 能量流
                flowGraphic
                    .padding(.vertical, 10)

                Divider().opacity(0.6)

                // 信息条
                HStack(spacing: 0) {
                    infoCell("电池电量",
                             hasData && (rt?.soc ?? 0) > 0 ? "\(rt?.soc ?? 0)" : "--",
                             hasData && (rt?.soc ?? 0) > 0 ? "%" : nil)
                    verticalDivider
                    infoCell("电池电压", hasData ? String(format: "%.1f", rt?.voltage ?? 0) : "--",
                             hasData ? "V" : nil)
                    verticalDivider
                    infoCell("剩余充满", hasData && (rt?.value("chargeTimeRead") ?? 0) > 0
                             ? formatRemain(rt?.value("chargeTimeRead") ?? 0) : "--", nil)
                }
                .padding(.vertical, 13)
                .padding(.horizontal, 8)
            }
        }
    }

    private var verticalDivider: some View {
        Rectangle()
            .fill(Theme.separator.opacity(0.5))
            .frame(width: 1, height: 34)
    }

    private var modeTitle: String {
        if !isAnt { return store.activeBrand.shortTitle }
        // 充电模式枚举值与文案的对应关系未验证，展示原始值 + 充电/电源区分
        let setMode = rt?.setMode ?? 0
        if setMode != 0 { return "电源模式" }
        return "充电模式 · \(rt?.chargingMode ?? 0)"
    }

    private func bigMetric(value: String, unit: String, label: String, color: Color) -> some View {
        VStack(spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .scaledFont(40, weight: .bold, design: .rounded)
                    .foregroundStyle(color)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(unit)
                    .scaledFont(15, weight: .semibold)
                    .foregroundStyle(Theme.tertiary)
            }
            Text(label)
                .scaledFont(12)
                .foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    /// 充电机 → 电池能量流示意（充电时闪电流动）
    private var flowGraphic: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(spacing: 5) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Theme.surfaceAlt)
                        .frame(width: 62, height: 62)
                    Image(systemName: "fanblades.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(charging ? Theme.brand : Theme.secondary)
                }
                Text("充电机")
                    .scaledFont(11, weight: .semibold)
                    .foregroundStyle(Theme.secondary)
            }
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { index in
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(AppleProColors.charge.opacity(charging ? (index == 1 ? 1 : 0.5) : 0.25))
                }
            }
            .offset(y: -16)
            VStack(spacing: 5) {
                batteryGraphic
                Text("电池")
                    .scaledFont(11, weight: .semibold)
                    .foregroundStyle(Theme.secondary)
            }
        }
    }

    /// 电池外壳 + 按 SOC 动态填充（正极帽在上）
    private var batteryGraphic: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Theme.separator.opacity(0.6))
                .frame(width: 16, height: 5)
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.surfaceAlt)
                let soc = hasData ? Double(rt?.soc ?? 0) : 0
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        Rectangle()
                            .fill(charging ? AppleProColors.charge : Theme.secondary.opacity(0.6))
                            .frame(height: max(0, geo.size.height * min(1, soc / 100)))
                            .animation(Motion.gated(.easeInOut(duration: 0.4)), value: soc)
                    }
                }
                .padding(4)
            }
            .frame(width: 44, height: 70)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Theme.separator.opacity(0.6), lineWidth: 1)
            )
            .overlay(alignment: .center) {
                if hasData && (rt?.soc ?? 0) > 0 {
                    Text("\(rt?.soc ?? 0)%")
                        .scaledFont(11, weight: .bold, design: .rounded)
                        .foregroundStyle(AppleProColors.onAction)
                }
            }
        }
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

    // MARK: - 控制台（func 51 + 权限门禁）

    private var controlCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("控制台")
                        .scaledFont(15, weight: .bold)
                        .foregroundStyle(Theme.label)
                    Spacer()
                    Button {
                        showPassword = true
                    } label: {
                        Label("权限 \(auth) 级", systemImage: auth >= 5 ? "lock.open.fill" : "lock.fill")
                            .scaledFont(12, weight: .semibold)
                            .foregroundStyle(auth >= 5 ? AppleProColors.charge : Theme.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background((auth >= 5 ? AppleProColors.charge : Theme.secondary).opacity(0.10), in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    controlButton(.openCharging, icon: "play.fill", color: AppleProColors.charge)
                    controlButton(.closeCharging, icon: "stop.fill", color: AppleProColors.warning)
                    controlButton(.activeBs, icon: "battery.100.bolt", color: Theme.brand)
                    controlButton(.faultClear, icon: "wand.and.stars", color: AppleProColors.action)
                    controlButton(.saveApplication, icon: "tray.and.arrow.down.fill", color: Theme.indigo)
                    controlButton(.checkSelf, icon: "stethoscope", color: Theme.brand)
                    controlButton(.openOutput, icon: "bolt.horizontal.fill", color: AppleProColors.charge)
                    controlButton(.closeOutput, icon: "bolt.horizontal", color: AppleProColors.warning)
                    controlButton(.restartPower, icon: "arrow.clockwise", color: AppleProColors.danger)
                    controlButton(.restoreFactorySettings, icon: "arrow.uturn.backward", color: AppleProColors.danger)
                }

                Text("按钮上的锁形图标表示当前权限不足（打开/关闭输出需 9 级，保存应用/自检需 5 级，重启/恢复出厂需 3 级），点「权限」卡先校验密码。恢复出厂设置会清空全部参数，慎重。")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func controlButton(_ action: ChargerControlAction, icon: String, color: Color) -> some View {
        let unlocked = auth >= action.requiredLevel
        return Button {
            if action.destructive {
                confirmAction = action
            } else {
                Task { await store.performControl(action) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: unlocked ? icon : "lock.fill")
                    .font(.system(size: 12, weight: .bold))
                Text(action.title)
                    .scaledFont(13, weight: .semibold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 44)
            .foregroundStyle(unlocked ? color : Theme.tertiary)
            .background((unlocked ? color : Theme.secondary).opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
        .disabled(!connected || !unlocked)
    }

    // MARK: - 电源模式（setVoltage / setCurrent，func 51 level 5）

    private var powerModeCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("电源模式")
                        .scaledFont(15, weight: .bold)
                        .foregroundStyle(Theme.label)
                    Spacer()
                    if hasData {
                        Text("当前设定 \(String(format: "%.1f", rt?.value("currentSetVol") ?? 0))V / \(String(format: "%.2f", rt?.value("currentSetCurrent") ?? 0))A")
                            .scaledFont(12)
                            .foregroundStyle(Theme.secondary)
                    }
                }
                Text("「充电模式」走充电参数/协议充；「电源模式」直接设定输出电压/电流（func 51 setVoltage/setCurrent，需 5 级权限）。当前模式见 Hero 卡右上角。")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button {
                        Task { await store.setPowerOutput(voltage: rt?.requestVoltage, current: nil) }
                    } label: {
                        Label("应用请求电压", systemImage: "arrow.down.circle")
                            .scaledFont(13, weight: .semibold)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                    .disabled(!connected || auth < 5)

                    Button {
                        Task { await store.setPowerOutput(voltage: nil, current: rt?.requestCurrent) }
                    } label: {
                        Label("应用请求电流", systemImage: "arrow.down.circle")
                            .scaledFont(13, weight: .semibold)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                    .disabled(!connected || auth < 5)
                }
                if hasData {
                    HStack(spacing: 0) {
                        infoCell("请求电压", String(format: "%.1f", rt?.requestVoltage ?? 0), "V")
                        verticalDivider
                        infoCell("请求电流", String(format: "%.2f", rt?.requestCurrent ?? 0), "A")
                        verticalDivider
                        infoCell("设定功率", "\(Int(rt?.setPower ?? 0))", "W")
                    }
                }
            }
        }
    }

    // MARK: - 输入侧

    /// 输入侧小磁贴：图标 + 标题 + 数值/单位
    private func metricTile(_ title: String, _ value: String, _ unit: String,
                            icon: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(color.opacity(0.85))
                Text(title)
                    .scaledFont(11, weight: .medium)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .scaledFont(15, weight: .semibold, design: .rounded)
                    .foregroundStyle(Theme.label)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if !unit.isEmpty {
                    Text(unit)
                        .scaledFont(11)
                        .foregroundStyle(Theme.tertiary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private var inputCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("输入侧")
                    .scaledFont(15, weight: .bold)
                    .foregroundStyle(Theme.label)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    metricTile("输入电压", hasData ? String(format: "%.1f", rt?.inputVoltage ?? 0) : "--", "V", icon: "bolt.fill", color: Theme.brand)
                    metricTile("输入电流", hasData ? String(format: "%.2f", rt?.inputCurrent ?? 0) : "--", "A", icon: "arrow.triangle.swap", color: AppleProColors.action)
                    metricTile("输入功率", hasData ? "\(Int(rt?.inputPower ?? 0))" : "--", "W", icon: "gauge", color: AppleProColors.warning)
                    metricTile("输入频率", hasData ? String(format: "%.1f", rt?.value("inputFrequencyRead") ?? 0) : "--", "Hz", icon: "waveform", color: Theme.indigo)
                    metricTile("功率因素", hasData ? String(format: "%.2f", rt?.value("powerFactorRead") ?? 0) : "--", "PF", icon: "percent", color: AppleProColors.action)
                    metricTile("母线电压", hasData ? String(format: "%.1f", rt?.busVoltage ?? 0) : "--", "V", icon: "cable.connector", color: Theme.brand)
                    metricTile("工作效率", hasData ? "\(Int(rt?.value("workingEfficiencyRead") ?? 0))" : "--", "%", icon: "chart.line.uptrend.xyaxis", color: AppleProColors.charge)
                    metricTile("风扇转速", hasData ? "\(Int(rt?.value("fanSpeedRead") ?? 0))" : "--", "RPM", icon: "fanblades", color: Theme.secondary)
                    metricTile("LLC频率", hasData ? String(format: "%.1f", rt?.value("llcFrequencyRead") ?? 0) : "--", "KHz", icon: "waveform.path.ecg", color: Theme.indigo)
                }
            }
        }
    }

    // MARK: - 温度

    private var temperatureCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("温度")
                    .scaledFont(15, weight: .bold)
                    .foregroundStyle(Theme.label)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 10) {
                    tempCell("环境", hasData ? rt?.value("ambientTemperatureRead") : nil)
                    tempCell("外壳", hasData ? rt?.value("shellTemperatureRead") : nil)
                    tempCell("变压器", hasData ? rt?.value("transformerTemperatureRead") : nil)
                    tempCell("LLC MOS", hasData ? rt?.value("llcmosTemperatureRead") : nil)
                    tempCell("PFC MOS", hasData ? rt?.value("pfcmosTemperatureRead") : nil)
                    tempCell("整流桥", hasData ? rt?.value("rectifierBridgeTemperatureRead") : nil)
                    tempCell("电池", hasData ? rt?.value("batteryTemperatureRead") : nil)
                }
            }
        }
    }

    private func tempCell(_ label: String, _ value: Double?) -> some View {
        let warm = (value ?? 0) > 60
        return VStack(spacing: 4) {
            Image(systemName: "thermometer.medium")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(warm ? AppleProColors.danger : AppleProColors.warning)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value.map { String(format: "%.0f", $0) } ?? "--")
                    .scaledFont(17, weight: .bold, design: .rounded)
                    .foregroundStyle(Theme.label)
                    .monospacedDigit()
                if value != nil {
                    Text("℃")
                        .scaledFont(11)
                        .foregroundStyle(Theme.tertiary)
                }
            }
            Text(label)
                .scaledFont(11)
                .foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 充电统计

    private var statsCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("充电统计")
                    .scaledFont(15, weight: .bold)
                    .foregroundStyle(Theme.label)
                HStack(spacing: 0) {
                    statCell("本次充电", hasData ? formatMinutes(rt?.value("thisChargingTimeRead") ?? 0) : "--",
                             hasData ? String(format: "%.2f", rt?.value("thisChargingCapacityRead") ?? 0) : "--", "Ah")
                    verticalDivider
                    statCell("累计充电", hasData ? formatMinutes(rt?.value("cumulativeChargingTimeRead") ?? 0) : "--",
                             hasData ? String(format: "%.1f", rt?.value("cumulativeChargingCapacityRead") ?? 0) : "--", "Ah")
                    verticalDivider
                    statCell("累计工作", hasData ? formatMinutes(rt?.value("cumulativeWorkingTimeRead") ?? 0) : "--", nil, nil)
                }
                if hasData {
                    let highest = rt?.value("batteryHighestCellRead") ?? 0
                    let lowest = rt?.value("batteryLowestCellRead") ?? 0
                    HStack(spacing: 6) {
                        Image(systemName: "battery.100")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.secondary)
                        Text("电池串数 \(Int(rt?.value("baterryNumRead") ?? 0)) · 单体 \(String(format: "%.3f", rt?.value("maxVoltageRead") ?? 0))/\(String(format: "%.3f", rt?.value("minVoltageRead") ?? 0))V · 最高/最低单体 \(Int(highest))/\(Int(lowest))")
                            .scaledFont(12)
                            .foregroundStyle(Theme.secondary)
                        Spacer()
                    }
                }
            }
        }
    }

    private func statCell(_ label: String, _ time: String, _ capacity: String?, _ unit: String?) -> some View {
        VStack(spacing: 4) {
            Text(label)
                .scaledFont(12)
                .foregroundStyle(Theme.secondary)
            Text(time)
                .scaledFont(15, weight: .bold, design: .rounded)
                .foregroundStyle(Theme.label)
                .monospacedDigit()
            if let capacity {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(capacity)
                        .scaledFont(13, weight: .semibold, design: .rounded)
                        .foregroundStyle(Theme.secondary)
                    if let unit {
                        Text(unit)
                            .scaledFont(11)
                            .foregroundStyle(Theme.tertiary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// 秒 → "1h 23m" / "45m"
    private func formatMinutes(_ seconds: Double) -> String {
        let total = Int(seconds)
        if total <= 0 { return "--" }
        if total < 60 { return "\(total)s" }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }

    /// 分钟（协议表 chargeTimeRead 单位 = min）→ "1h 23m" / "45m"
    private func formatRemain(_ minutes: Double) -> String {
        let total = Int(minutes)
        if total <= 0 { return "--" }
        let hours = total / 60
        let mins = total % 60
        if hours > 0 { return "\(hours)h \(mins)m" }
        return "\(mins)m"
    }

    // MARK: - 提示消息（提示位 + 保护位）

    private var statusChips: [(String, Color)] {
        [
            (connected ? "已连接" : "未连接", connected ? AppleProColors.charge : Theme.secondary),
            (charging ? "充电中" : (hasData ? "待机" : "等待数据"), charging ? AppleProColors.charge : Theme.secondary),
            (hasData ? "解析正常" : "仅原始帧", hasData ? Theme.brand : AppleProColors.warning),
        ]
    }

    private var statusCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("提示消息")
                    .scaledFont(15, weight: .bold)
                    .foregroundStyle(Theme.label)

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(statusChips, id: \.0) { chip in
                        Text(chip.0)
                            .scaledFont(12, weight: .semibold)
                            .foregroundStyle(chip.1)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity)
                            .background(chip.1.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                }

                // 提示标识位（充电过程提示：复充中/小于停止电流/充电线断开…）
                let prompts = rt?.promptNames ?? []
                ForEach(prompts, id: \.self) { name in
                    flagRow(name, icon: "info.circle.fill", color: AppleProColors.warning)
                }

                // 保护表示位
                let entries = rt?.protectionNames ?? []
                ForEach(entries, id: \.self) { name in
                    flagRow(name, icon: "exclamationmark.triangle.fill", color: AppleProColors.danger)
                }

                if (rt?.protectFlags ?? 0) == 0 && connected && hasData {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(AppleProColors.charge)
                        Text("无保护触发")
                            .scaledFont(13, weight: .bold)
                            .foregroundStyle(AppleProColors.charge)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(AppleProColors.charge.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
    }

    private func flagRow(_ name: String, icon: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color)
            Text(name)
                .scaledFont(13, weight: .bold)
                .foregroundStyle(color)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - 历史日志

    private var historyCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("历史日志")
                        .scaledFont(15, weight: .bold)
                        .foregroundStyle(Theme.label)
                    Spacer()
                    Text(store.historyStatus)
                        .scaledFont(12)
                        .foregroundStyle(Theme.secondary)
                    Button {
                        Task { await store.fetchHistory() }
                    } label: {
                        Label("读取", systemImage: "arrow.down.circle")
                            .scaledFont(13, weight: .semibold)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                    .disabled(!connected)
                }

                if store.historyRecords.isEmpty {
                    Text(connected
                         ? "读取充电机历史监控数据（输入/输出电压电流、保护记录、阶段变化，func 03）"
                         : "连接充电机后读取历史日志")
                        .font(Theme.footnote)
                        .foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                } else {
                    LazyVStack(spacing: 6) {
                        ForEach(store.historyRecords.prefix(30)) { record in
                            historyRow(record)
                        }
                    }
                    if store.historyRecords.count > 30 {
                        Text("仅显示最近 30 条，共 \(store.historyRecords.count) 条")
                            .scaledFont(11)
                            .foregroundStyle(Theme.tertiary)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func historyRow(_ record: ChargerHistoryRecord) -> some View {
        switch record {
        case .measure(let inputCurrent, let inputVoltage, let outputVoltage, let outputCurrent):
            HStack(spacing: 10) {
                CircleIconBadge(icon: "waveform.path.ecg", color: Theme.brand, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("测量记录")
                        .scaledFont(12, weight: .semibold)
                        .foregroundStyle(Theme.label)
                    Text(String(format: "输入 %.1fV / %.1fA · 输出 %.1fV / %.1fA", inputVoltage, inputCurrent, outputVoltage, outputCurrent))
                        .scaledFont(11, design: .monospaced)
                        .foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        case .protection(let flags):
            let names = record.protectionNames
            HStack(spacing: 10) {
                CircleIconBadge(icon: names.isEmpty ? "checkmark.shield.fill" : "exclamationmark.triangle.fill",
                                color: names.isEmpty ? AppleProColors.charge : AppleProColors.danger, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(names.isEmpty ? "保护记录（无触发位）" : "保护记录")
                        .scaledFont(12, weight: .semibold)
                        .foregroundStyle(names.isEmpty ? Theme.label : AppleProColors.danger)
                    Text(names.isEmpty
                         ? String(format: "标志位 0x%016llX", flags)
                         : names.joined(separator: " / "))
                        .scaledFont(11)
                        .foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        case .stageChange(let chargeStage, let workStatus):
            HStack(spacing: 10) {
                CircleIconBadge(icon: "arrow.triangle.swap", color: AppleProColors.warning, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("阶段变化")
                        .scaledFont(12, weight: .semibold)
                        .foregroundStyle(Theme.label)
                    Text("充电阶段 \(chargeStage) · 工作状态 \(workStatus)")
                        .scaledFont(11, design: .monospaced)
                        .foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }

    // MARK: - 参数编辑弹窗（电源参数 + 盲充组，func 22 写入）

    @State private var draftPower: [String: String] = [:]
    @State private var draftStages: [Int: [String: String]] = [:]
    @State private var draftMode = ""
    @State private var draftSetting = ""
    @State private var activeStage = 1

    private var paramsSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    readParamsCard
                    powerParamsCard
                    modeCard
                    stageParamsCard
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("充电参数")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showParams = false } }
            }
        }
    }

    private var readParamsCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("读取")
                        .font(Theme.headline)
                        .foregroundStyle(Theme.label)
                    Spacer()
                    if store.isReadingSettings {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                Button {
                    Task { await store.readSettings() }
                } label: {
                    Label("读取电源参数 + 充电参数", systemImage: "arrow.down.circle")
                        .scaledFont(14, weight: .semibold)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
                        .foregroundStyle(Theme.brand)
                        .background(Theme.brand.opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous))
                }
                .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                .disabled(!connected || store.isReadingSettings)
                Text("写入走 func 22（写后自动回读刷新）；数值超范围设备会回错误码（02/03）。输出电压/限流等寄存器需要 9 级权限，模式/三段五段需要 5 级。")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var powerParamsCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("电源参数")
                    .font(Theme.headline)
                    .foregroundStyle(Theme.label)
                if let settings = store.powerSettings {
                    ForEach(ChargerRealtimeTable.powerParams, id: \.key) { def in
                        paramRow(def: def,
                                 storeValue: settings.values[def.key],
                                 text: bindingFor(key: def.key, in: $draftPower, initial: settings.values[def.key]),
                                 onWrite: { value in
                                     Task { await store.writeParameter(def, value: value, name: def.name) }
                                 })
                    }
                } else {
                    emptyHint("点上方「读取」拉取电源参数（func 02，26 字节）")
                }
            }
        }
    }

    private var modeCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("工作模式 / 充电设置")
                    .font(Theme.headline)
                    .foregroundStyle(Theme.label)
                if store.stageSettings != nil {
                    paramRow(label: "充电模式（原始值）", unit: "", storeValue: store.stageSettings?.groups[-1]?["chargingMode"],
                             text: $draftMode, onWrite: { value in
                                 Task {
                                     await store.writeParameter(ChargerRealtimeTable.chargingModeDef, value: value, name: "充电模式")
                                 }
                             })
                    paramRow(label: "充电设置（三段/五段原始值）", unit: "", storeValue: store.stageSettings?.groups[-1]?["chargingSetting"],
                             text: $draftSetting, onWrite: { value in
                                 Task {
                                     await store.writeParameter(ChargerRealtimeTable.chargingSettingDef, value: value, name: "充电设置")
                                 }
                             })
                    Text("充电模式/充电设置的枚举值与文案对应关系未验证（官方文案含：盲充 1-3、通讯、蓝牙单体、CAN、485；五段式/快速充电三段式），先按原始值读写，联调确认后出选项。")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    emptyHint("读取充电参数后可修改充电模式 / 充电设置（func 22，需 5 级权限）")
                }
            }
        }
    }

    private var stageParamsCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("充电阶段参数")
                    .font(Theme.headline)
                    .foregroundStyle(Theme.label)
                Picker("参数组", selection: $activeStage) {
                    Text("盲充 1").tag(1)
                    Text("盲充 2").tag(2)
                    Text("盲充 3").tag(3)
                    Text("单体").tag(4)
                }
                .pickerStyle(.segmented)

                let group = ChargerStageParamGroup.all.first { $0.index == activeStage }
                if let group, let values = store.stageSettings?.groups[activeStage] {
                    ForEach(group.defs, id: \.key) { def in
                        paramRow(def: def,
                                 storeValue: values[def.key],
                                 text: bindingForStage(group: activeStage, key: def.key, initial: values[def.key]),
                                 onWrite: { value in
                                     Task { await store.writeParameter(def, value: value, name: def.name) }
                                 })
                    }
                } else if group != nil {
                    emptyHint("点上方「读取」拉取充电参数（func 02，112 字节）")
                }
            }
        }
    }

    private func emptyHint(_ text: String) -> some View {
        Text(text)
            .font(Theme.caption)
            .foregroundStyle(Theme.tertiary)
            .frame(maxWidth: .infinity, minHeight: 40)
    }

    /// 电源参数草稿绑定（首次进入时以设备当前值占位）
    private func bindingFor(key: String, in dict: Binding<[String: String]>, initial: Double?) -> Binding<String> {
        Binding(
            get: {
                if let existing = dict.wrappedValue[key] { return existing }
                return initial.map { trimNumber($0) } ?? ""
            },
            set: { dict.wrappedValue[key] = $0 }
        )
    }

    private func bindingForStage(group: Int, key: String, initial: Double?) -> Binding<String> {
        Binding(
            get: {
                if let existing = draftStages[group]?[key] { return existing }
                return initial.map { trimNumber($0) } ?? ""
            },
            set: {
                var dict = draftStages[group] ?? [:]
                dict[key] = $0
                draftStages[group] = dict
            }
        )
    }

    private func trimNumber(_ value: Double) -> String {
        if abs(value.rounded()) - abs(value) < 0.0001 { return String(Int(value)) }
        return String(format: "%.2f", value)
    }

    /// 参数行：名称 + 当前值占位 + 输入框 + 写入按钮
    @ViewBuilder
    private func paramRow(def: ChargerRegDef, storeValue: Double?, text: Binding<String>, onWrite: @escaping (Double) -> Void) -> some View {
        paramRow(label: def.name, unit: def.unit, storeValue: storeValue, text: text, onWrite: onWrite)
    }

    @ViewBuilder
    private func paramRow(label: String, unit: String, storeValue: Double?, text: Binding<String>, onWrite: @escaping (Double) -> Void) -> some View {
        let parsedValue = Double(text.wrappedValue.replacingOccurrences(of: " ", with: ""))
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .scaledFont(13, weight: .medium)
                    .foregroundStyle(Theme.label)
                if let storeValue {
                    Text("当前 \(trimNumber(storeValue))\(unit.isEmpty ? "" : " \(unit)")")
                        .scaledFont(11)
                        .foregroundStyle(Theme.tertiary)
                }
            }
            Spacer(minLength: 4)
            TextField("--", text: text)
                .scaledFont(14, design: .rounded)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 84)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Button {
                if let value = parsedValue { onWrite(value) }
            } label: {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppleProColors.onAction)
                    .frame(width: 44, height: 44)
                    .background(parsedValue != nil ? Theme.brand : Theme.secondary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(PressableStyle(scale: 0.92, brightness: 0))
            .accessibilityLabel("写入参数")
            .disabled(parsedValue == nil || !connected)
        }
        .padding(.vertical, 2)
    }

    // MARK: - 密码校验弹窗（func 23）

    @State private var passwordLevel = 1
    @State private var passwordText = ""

    private var passwordSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                AppleCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("密码权限校验")
                            .font(Theme.headline)
                            .foregroundStyle(Theme.label)
                        Text("等级越高可操作的项目越多：控制类 1 级、重启/恢复出厂 3 级、模式与电源设定 5 级、输出开关/输出电压等 9 级。1~4 级密码 8 位，5/9 级密码 12 位。")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                        Picker("等级", selection: $passwordLevel) {
                            Text("1").tag(1)
                            Text("2").tag(2)
                            Text("3").tag(3)
                            Text("4").tag(4)
                            Text("5").tag(5)
                            Text("9").tag(9)
                        }
                        .pickerStyle(.segmented)
                        SecureField(passwordLevel >= 5 ? "12 位密码" : "8 位密码", text: $passwordText)
                            .scaledFont(16, design: .monospaced)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .padding(12)
                            .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        if let error = store.authError {
                            Text(error)
                                .scaledFont(13, weight: .semibold)
                                .foregroundStyle(AppleProColors.danger)
                        }
                        Button {
                            Task {
                                await store.authenticate(level: passwordLevel, password: passwordText)
                            }
                        } label: {
                            Label("校验密码", systemImage: "checkmark.seal.fill")
                                .scaledFont(15, weight: .semibold)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .foregroundStyle(AppleProColors.onAction)
                                .background(Theme.brand, in: RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous))
                        }
                        .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                        .disabled(passwordText.isEmpty || !connected)
                        Text("密码仅本次会话使用，不会保存到设备外。校验通过后当前权限等级随实时帧刷新。")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.tertiary)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .background(Theme.groupedBackground)
            .navigationTitle("权限")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showPassword = false } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - 诊断弹窗（含自定义帧调试）

    private var diagnosticsSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            ConnectionBannerTile(
                                connected: connected,
                                deviceName: ble.connectedDevice(for: .charger)?.displayName ?? ""
                            )
                            LazyVGrid(
                                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                                spacing: 8
                            ) {
                                StatusTile(icon: "cpu", title: "协议", value: "蚂蚁 3.0.2")
                                StatusTile(icon: "number", title: "通讯地址",
                                           value: String(format: "0x%02X", store.address))
                                StatusTile(icon: "timer", title: "轮询间隔",
                                           value: String(format: "%.1f 秒", store.pollInterval))
                                StatusTile(icon: "arrow.clockwise.circle.fill", title: "轮询",
                                           value: store.isPolling ? "进行中" : "已暂停",
                                           valueColor: store.isPolling ? AppleProColors.charge : Theme.secondary)
                                StatusTile(icon: "lock.shield", title: "权限", value: "\(store.currentAuth) 级")
                                StatusTile(icon: "arrow.triangle.branch", title: "最近应答", value: store.lastAck.isEmpty ? "--" : store.lastAck)
                            }
                        }
                    }

                    LogPanel(title: "通信日志", logs: store.logs)

                    Button {
                        copyToPasteboard(store.logs.joined(separator: "\n"), fallback: "暂无日志")
                    } label: {
                        Label("复制通信日志", systemImage: "doc.on.doc")
                            .scaledFont(14, weight: .semibold)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 44)
                            .foregroundStyle(Theme.brand)
                            .background(Theme.brand.opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous))
                    }
                    .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))

                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("原始数据（0x11 实时块）")
                                .font(Theme.headline)
                                .foregroundStyle(Theme.label)
                            Text(rt?.rawHex.isEmpty == false ? (rt?.rawHex ?? "") : "暂无数据")
                                .scaledFont(11, design: .monospaced)
                                .foregroundStyle(Theme.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    if isAnt {
                        customCommandCard
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showDiagnostics = false } }
            }
            .overlay(alignment: .bottom) {
                if copyToast {
                    ToastView(text: "已复制到剪贴板")
                        .padding(.bottom, 24)
                        .transition(Motion.gatedTransition(.move(edge: .bottom).combined(with: .opacity)))
                }
            }
            .animation(Motion.gated(.easeOut(duration: 0.2)), value: copyToast)
        }
    }

    /// 自定义帧调试：FUNC / 寄存器 / 数据
    private var customCommandCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("自定义指令")
                    .font(Theme.headline)
                    .foregroundStyle(Theme.label)
                HStack(spacing: 8) {
                    hexField("FUNC", $store.customFuncHex)
                    hexField("寄存器", $store.customRegisterHex)
                    hexField("数据", $store.customDataHex)
                }
                Button {
                    Task { await store.sendCustomCommand() }
                } label: {
                    Label("发送", systemImage: "paperplane.fill")
                        .scaledFont(14, weight: .semibold)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
                        .foregroundStyle(AppleProColors.onAction)
                        .background(Theme.brand, in: RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous))
                }
                .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                .disabled(!connected)
                Text("帧格式自动按协议 3.0.2 组包（CRC 小端 / 寄存器小端 / 帧头 7E+\(String(format: "%02X", store.address)) / 帧尾 AA55）。读帧数据留空时 LEN=0x94。")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func hexField(_ label: String, _ binding: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .scaledFont(11)
                .foregroundStyle(Theme.secondary)
            TextField("", text: binding)
                .scaledFont(13, design: .monospaced)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.characters)
                .padding(8)
                .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func copyToPasteboard(_ text: String, fallback: String) {
        UIPasteboard.general.string = text.isEmpty ? fallback : text
        copyToast = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            copyToast = false
        }
    }

    // MARK: - 设置弹窗

    private var settingsSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("充电器协议品牌")
                                .font(Theme.headline)
                                .foregroundStyle(Theme.label)
                            Picker("充电器协议品牌", selection: Binding(
                                get: { store.activeBrand },
                                set: { store.selectBrand($0) }
                            )) {
                                ForEach(ChargerBrand.allCases) { brand in
                                    Text(brand.title).tag(brand)
                                }
                            }
                            .pickerStyle(.menu)
                            Text(store.activeBrand.protocolSummary)
                                .font(Theme.caption)
                                .foregroundStyle(Theme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if !store.activeBrand.isPassive {
                        AppleCard(padding: 14) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("轮询间隔")
                                    .font(Theme.headline)
                                    .foregroundStyle(Theme.label)
                                Picker("轮询间隔", selection: $store.pollInterval) {
                                    Text("0.3 秒").tag(TimeInterval(0.3))
                                    Text("0.5 秒").tag(TimeInterval(0.5))
                                    Text("1 秒").tag(TimeInterval(1))
                                    Text("2 秒").tag(TimeInterval(2))
                                    Text("5 秒").tag(TimeInterval(5))
                                }
                                .pickerStyle(.segmented)
                                Text("间隔越小数据越实时，耗电也越快。改完立即生效。")
                                    .font(Theme.caption)
                                    .foregroundStyle(Theme.tertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    if isAnt {
                        AppleCard(padding: 14) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("通讯地址")
                                    .font(Theme.headline)
                                    .foregroundStyle(Theme.label)
                                TextField("默认 0xC1，可填自定义地址", text: $store.customAddressHex)
                                    .scaledFont(14, design: .monospaced)
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.characters)
                                    .padding(10)
                                    .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                Text("帧头第二字节：协议表 packetConfig 为 7EC1，默认 C1（7E C1 …）。设备设置过自定义通讯地址时填新地址。")
                                    .font(Theme.caption)
                                    .foregroundStyle(Theme.tertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        AppleCard(padding: 14) {
                            Button {
                                showSettings = false
                                Task {
                                    try? await Task.sleep(nanoseconds: 250_000_000)
                                    showService = true
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "wrench.and.screwdriver.fill")
                                        .scaledFont(15, weight: .semibold)
                                        .foregroundStyle(Theme.brand)
                                        .frame(width: 28, height: 28)
                                        .background(Theme.brand.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("工程维护与云授权")
                                            .font(Theme.headline)
                                            .foregroundStyle(Theme.label)
                                        Text("激活/校准/厂家参数、盲充组别名、云端 9 级授权")
                                            .font(Theme.caption)
                                            .foregroundStyle(Theme.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .scaledFont(12, weight: .semibold)
                                        .foregroundStyle(Theme.tertiary)
                                }
                                .frame(minHeight: 44)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("充电机设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showSettings = false } }
            }
        }
    }
}
