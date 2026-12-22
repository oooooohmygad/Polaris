import SwiftUI

/// 本富充电器详情页（ESP32 协议）：
/// 首屏以实时数据为主：Hero（状态 + 输出大数字）→ 实时明细（分段/温度/母线/帧长）
/// → 故障位 → 控制台（电源/锁定/按键）。配置类收进弹窗：
/// 参数设置（FF12 充电参数 + FF14 高级设置 + 主板 ID）、电压校准（FF13）、通信日志。
struct BenfuChargerDetailView: View {
    @EnvironmentObject private var ble: DeviceBLEManager
    @ObservedObject var store: BenfuChargerStore
    var remoteDevice: CloudBoxDevice? = nil
    var remoteConnected = false
    var remoteGattAvailable = false

    @State private var showLogs = false
    @State private var showConfig = false
    @State private var showCalib = false
    /// 充电参数编辑态（从 FF12 回读同步）
    @State private var editVoltage = ""
    @State private var editCurrent = ""
    @State private var editForceActive = false
    @State private var editEqualize = false
    @State private var editEqVoltage = ""
    @State private var editEqCurrent = ""
    /// 高级设置编辑态
    @State private var editFan = 40
    @State private var editTimer = false
    @State private var editStart = Calendar.current.date(bySettingHour: 7, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var editStop = Calendar.current.date(bySettingHour: 23, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var editConstantPower = false
    @State private var editPowerW = ""
    @State private var editLimitCurrent = ""
    @State private var editFullVoltage = ""
    @State private var mainboardEdit = ""
    @State private var confirmPowerOff = false
    /// 风扇滑条拖动中（拖动时徽章跟手显示 editFan，非拖动显示设备回读值）
    @State private var fanDragging = false
    /// 电源开关指令发送中（轮询读数不会置位 store.isBusy，主按钮用独立信号防连点）
    @State private var sendingPower = false

    private var rt: BenfuCharger.Realtime? { store.realtime }
    private var advertising: BenfuCharger.Advertisement? { store.advertising }
    private var connected: Bool { remoteDevice == nil ? ble.isConnected(.chargerBenfu) : remoteConnected && remoteGattAvailable }
    private var hasData: Bool { connected && rt != nil }

    /// 第三段参数（官方推导逻辑，snapshot.js 实锤）：
    /// 进入电压 = 设定电压 - 0.5V（下限 10V）；充电电流 = 锂电时设定电流 ÷ 2，铅酸时 = 设定电流。
    /// 仅手动导入配置（FF41）时才有设备侧显式值，此处展示推导值。
    private var thirdVoltageValue: Double? {
        store.config.map { max($0.targetVoltage - 0.5, 10) }
    }
    private var thirdCurrentValue: Double? {
        guard let cfg = store.config else { return nil }
        return rt?.batType == 1 ? cfg.targetCurrent / 2 : cfg.targetCurrent
    }
    private var thirdVoltageText: String {
        thirdVoltageValue.map { String(format: "%.2f V", $0) } ?? "--"
    }
    private var thirdCurrentText: String {
        thirdCurrentValue.map { String(format: "%.2f A", $0) } ?? "--"
    }

    /// 未接电池提示（「母线电压 376V，电源已上电…」提示条）：
    /// 母线电压 ≥30V 视为电源已上电；否则只提示未接电池
    private var noBatteryHint: String {
        if let bus = rt?.busVoltage, bus >= 30 {
            return String(format: "母线电压 %.0fV，电源已上电，暂未接入电池或负载，输出为零属正常状态", bus)
        }
        return "暂未接入电池或负载，输出为零属正常状态"
    }

    /// 电源是否处于开启态（FF29 回读优先；无回读时按实时状态码兜底：码1=充电中视为开机）
    private var powerActive: Bool {
        if let on = store.powerOn { return on }
        return rt?.statusCode == 1
    }

    /// 电源一键开关（带 600ms 应答窗口，发送中锁定主按钮）
    private func runPower(on: Bool) async {
        sendingPower = true
        defer { sendingPower = false }
        await store.setPower(on: on)
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                if remoteConnected && !remoteGattAvailable {
                    Text("更新网关固件后可远程读取参数和操作充电器。")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                heroCard
                    .staggerIn(0)
                configStatusCard
                    .staggerIn(1)
                fanCard
                    .staggerIn(2)
                realtimeCard
                    .staggerIn(3)
                if connected, let rt, rt.isFaulted {
                    faultCard
                        .staggerIn(4)
                }
                controlCard
                    .staggerIn(5)
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 48)
        }
        .background(Theme.groupedBackground)
        .navigationTitle(remoteDevice == nil ? "本富充电器" : "本富充电器 · 远程")
        .navigationBarTitleDisplayMode(.inline)
        .deviceDetailActions {
            Button { showConfig = true } label: {
                Label("参数设置", systemImage: "slider.horizontal.3")
            }
            .disabled(!connected)
            Section("设备维护") {
                DevicePollingAction(isPolling: store.isPolling) {
                    store.isPolling ? store.stopPolling() : store.startPolling()
                }
                .disabled(!connected)
                Button {
                    Task { await store.refreshAll() }
                } label: {
                    Label("重新读取全部参数", systemImage: "arrow.clockwise")
                }
                .disabled(!connected || store.isBusy)
                Button { showLogs = true } label: {
                    Label("通信日志", systemImage: "doc.text.magnifyingglass")
                }
            }
        }
        .onAppear {
            if let remoteDevice {
                store.attachRemote(remoteDevice)
            } else {
                store.attach(ble)
            }
            store.startPolling()
            Task {
                try? await Task.sleep(nanoseconds: 600_000_000)
                await store.refreshAll()
            }
        }
        .onDisappear {
            store.stopPolling()
            store.deactivate()
        }
        .onChange(of: remoteConnected) { _, connected in
            if remoteDevice != nil, !connected {
                confirmPowerOff = false
                store.clearCache()
            }
        }
        .onChange(of: remoteGattAvailable) { _, available in
            if available { Task { await store.refreshAll() } }
        }
        .onChange(of: store.config) { _, _ in
            syncEditFields()
        }
        .onChange(of: store.advanced) { _, _ in
            syncEditFields()
        }
        // 打开设置弹窗：先回填当前已读数据，再自动拉取最新配置（读完后 onChange 再同步一轮）
        .onChange(of: showConfig) { _, shown in
            guard shown else { return }
            syncEditFields()
            Task { await store.refreshAll() }
        }
        .onChange(of: showCalib) { _, shown in
            guard shown else { return }
            Task { await store.refreshAll() }
        }
        .sheet(isPresented: $showConfig) { configSheet }
        .sheet(isPresented: $showLogs) { logsSheet }
        .confirmationDialog("确认关闭充电器电源？", isPresented: $confirmPowerOff, titleVisibility: .visible) {
            Button("确认关机", role: .destructive) {
                Task { await runPower(on: false) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("关机后充电器停止输出，可通过本页重新开机。")
        }
        .overlay(alignment: .bottom) { toastOverlay }
    }

    // MARK: - Toast

    @ViewBuilder
    private var toastOverlay: some View {
        if let toast = store.toast {
            Text(toast)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Theme.label.opacity(0.9), in: Capsule())
                .padding(.bottom, 24)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: toast) {
                    try? await Task.sleep(nanoseconds: 2_200_000_000)
                    store.clearToast()
                }
        }
    }

    // MARK: - Hero（输出功率主角：氛围光斑 + 细边框徽章 + 滚动数字）

    private var heroCard: some View {
        let status = rt?.statusText ?? "等待数据"
        let charging = rt?.isCharging ?? false
        let done = rt?.statusCode == 2
        let statusColor = charging ? Theme.green : (done ? Theme.brand : Theme.secondary)
        let power = rt.map { Int(($0.realtimeVoltage * $0.realtimeCurrent).rounded()) }
        let targetPower = store.config.map { Int(($0.targetVoltage * $0.targetCurrent).rounded()) }
        let maxPower = store.config?.maxPower
        let thirdVoltage = thirdVoltageValue
        let thirdCurrent = thirdCurrentValue
        let progress: CGFloat? = {
            guard let power, let targetPower, targetPower > 0 else { return nil }
            return min(CGFloat(power) / CGFloat(targetPower), 1)
        }()
        return AppleCard(padding: 0) {
            VStack(spacing: 0) {
                // 行1：标题 + 电池类型/状态徽章（细边框描边，无色块填充）
                HStack(spacing: 8) {
                    Text("输出功率")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Theme.label)
                    Spacer()
                    if hasData {
                        heroBadge(rt?.batTypeText ?? "", icon: "battery.100", color: Theme.green)
                        heroBadge(status, dot: statusColor, dotPulse: charging, color: statusColor)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 6)

                // 行2：功率大数字（滚动动画）+ 硬件最大功率
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(power.map { "\($0)" } ?? "--")
                        .font(.system(size: 46, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.label)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .contentTransition(.numericText(value: Double(power ?? 0)))
                        .animation(Motion.spring, value: power)
                    Text("W")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Theme.secondary)
                    Spacer()
                    if let maxPower, maxPower > 0 {
                        Text("最大 \(maxPower)W")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .overlay(Capsule().stroke(Theme.separator, lineWidth: 1))
                    }
                }
                .padding(.horizontal, 16)

                // 行3：目标功率 + 进度条（gauge 动画 + 充电中光点跟随）
                // config 未回读时显示「读取中」占位，不再整段隐藏（目标功率是用户核心关注项）
                VStack(spacing: 6) {
                    let targetPowerText: String = {
                        if let targetPower, targetPower > 0 { return "目标功率约 \(targetPower)W" }
                        return connected ? "目标功率 读取中…" : "目标功率 --"
                    }()
                    let setCurrentText: String = {
                        if let c = store.config { return "设定电流 \(String(format: "%.2f", c.targetCurrent))A" }
                        return connected ? "设定电流 读取中…" : "设定电流 --"
                    }()
                    HStack {
                        Text(targetPowerText)
                            .font(.system(size: 11))
                            .foregroundStyle(targetPower == nil ? Theme.tertiary : Theme.secondary)
                            .contentTransition(.opacity)
                            .animation(Motion.quick, value: targetPower)
                        Spacer()
                        Text(setCurrentText)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(store.config == nil ? Theme.tertiary : Theme.secondary)
                            .contentTransition(.numericText())
                            .animation(Motion.quick, value: store.config?.targetCurrent)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.surfaceAlt).frame(height: 4)
                            if let progress {
                                Capsule()
                                    .fill(Theme.brand)
                                    .frame(width: max(geo.size.width * progress, 4), height: 4)
                                    .animation(Motion.gauge, value: progress)
                                if charging {
                                    Circle()
                                        .fill(Theme.brand)
                                        .frame(width: 9, height: 9)
                                        .shadow(color: Theme.brand.opacity(0.45), radius: 5)
                                        .offset(x: max(geo.size.width * progress, 4) - 4.5)
                                        .modifier(PulseWhenActive(active: true))
                                        .animation(Motion.gauge, value: progress)
                                }
                            }
                        }
                    }
                    .frame(height: 4)
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 10)

                // 行3.5：状态提示条（未接电池但母线已上电时，解释输出为零属正常）
                if hasData, let rt, rt.statusCode == 0 {
                    Text(noBatteryHint)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Theme.orange.opacity(0.10),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                }

                // 行4：充电容量 | 充电阶段 + 分段指示器（未接电池时显示状态文本，对齐官方语义）
                HStack(spacing: 6) {
                    Text("充电容量 ")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondary)
                    if rt?.statusCode == 0 {
                        Text("未接电池")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Theme.secondary)
                    } else {
                        Text(hasData ? String(format: "%.2f", rt!.chargeCapacity) + "Ah" : "--")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.label)
                            .contentTransition(.numericText())
                            .animation(Motion.spring, value: rt?.chargeCapacity)
                    }
                    Spacer()
                    Text("充电阶段 ")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondary)
                    if rt?.statusCode == 0 {
                        Text("未接电池")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Theme.secondary)
                    } else {
                        Text(rt.map { r in "\(min(Int(r.chargeStage), Int(r.chargeSegments)))/\(r.chargeSegments)" } ?? "--")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.brand)
                            .contentTransition(.numericText())
                            .animation(Motion.spring, value: rt?.chargeStage)
                        if let seg = rt?.chargeSegments, seg > 0, let stage = rt?.chargeStage {
                            stageIndicator(total: Int(seg), current: Int(stage), charging: charging)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)

                Divider().padding(.horizontal, 16)

                // 行5：三列 输出电压 / 输出电流 / 母线电压（细竖线分隔，设定值 + 第三段参数副行）
                HStack(spacing: 0) {
                    heroColumn(title: "输出电压",
                               value: hasData ? String(format: "%.2f", rt!.realtimeVoltage) : "--",
                               unit: "V",
                               subs: [setSub(store.config?.targetVoltage, unit: "V"),
                                      thirdVoltage.map { String(format: "三段进入 %.1fV", $0) }
                                          ?? (connected ? "三段进入 --V" : "")])
                    columnDivider
                    heroColumn(title: "输出电流",
                               value: hasData ? String(format: "%.2f", rt!.realtimeCurrent) : "--",
                               unit: "A",
                               subs: [setSub(store.config?.targetCurrent, unit: "A"),
                                      thirdCurrent.map { String(format: "三段电流 %.1fA", $0) }
                                          ?? (connected ? "三段电流 --A" : "")])
                    columnDivider
                    heroColumn(title: "母线直流电压",
                               value: rt?.busVoltage.map { String(format: "%.2f", $0) } ?? "--",
                               unit: "V",
                               subs: [advertising.map { "蓝牙协议 \($0.protocolVersion)" } ?? ""])
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 8)

                Divider().padding(.horizontal, 16)

                // 行6：主控胶囊（电源一键开关，对齐蚂蚁充电机页 chargingActionPill 设计）
                powerActionPill
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
            }
            .background {
                heroAmbience(charging: charging)
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        }
    }

    /// Hero 氛围背景：左上品牌蓝/右下青色光斑 + 右上闪电水印（垫在数据层之下）
    private func heroAmbience(charging: Bool) -> some View {
        GeometryReader { geo in
            ZStack {
                Circle()
                    .fill(Theme.brand.opacity(0.10))
                    .frame(width: 240, height: 240)
                    .blur(radius: 55)
                    .offset(x: -geo.size.width * 0.42, y: -80)
                Circle()
                    .fill(Theme.teal.opacity(0.08))
                    .frame(width: 200, height: 200)
                    .blur(radius: 55)
                    .offset(x: geo.size.width * 0.45, y: 70)
                Image(systemName: "bolt.fill")
                    .font(.system(size: 92, weight: .bold))
                    .foregroundStyle(Theme.brand.opacity(charging ? 0.08 : 0.03))
                    .rotationEffect(.degrees(-14))
                    .position(x: geo.size.width - 42, y: 66)
                    .animation(Motion.softSpring, value: charging)
            }
        }
        .allowsHitTesting(false)
    }

    /// 概览主控胶囊：电源一键开关。关机=绿色渐变「开启电源」，开机=橙红渐变「关闭电源」；
    /// 发送中锁定并显示转圈，关机走二次确认。未连接置灰禁用。
    private var powerActionPill: some View {
        let active = powerActive
        let enabled = connected
        let busy = sendingPower
        let startColors = [Color(hex: 0x34C759), Color(hex: 0x1C9B47)]
        let stopColors = [Color(hex: 0xFF9F43), Color(hex: 0xF25A2D)]
        let accentColors = active ? stopColors : startColors
        let watts = rt.map { Int(($0.realtimeVoltage * $0.realtimeCurrent).rounded()) } ?? 0
        let title = busy ? "正在发送…" : (active ? "关闭电源" : "开启电源")
        let subtitle: String = {
            if !enabled { return "设备未连接" }
            if busy { return "正在向设备发送指令，等待应答…" }
            if active {
                if rt?.statusCode == 0 { return "已开机 · 未接电池，输出为零" }
                if watts > 0 {
                    return String(format: "输出中 · %dW · %.1fV / %.2fA",
                                  watts, rt?.realtimeVoltage ?? 0, rt?.realtimeCurrent ?? 0)
                }
                return "已开机 · 点击关机停止输出"
            }
            return "已关机 · 点击开机开始充电"
        }()

        return Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            if active {
                confirmPowerOff = true
            } else {
                Task { await runPower(on: true) }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: active ? "stop.fill" : "play.fill")
                    .font(.system(size: 16, weight: .heavy))
                    .foregroundStyle(enabled ? Color.white : Theme.secondary)
                    .offset(x: active ? 0 : 1)
                    .frame(width: 42, height: 42)
                    .background(
                        enabled ? Color.white.opacity(0.22) : Theme.surfaceAlt,
                        in: Circle()
                    )
                    .modifier(PulseWhenActive(active: active && enabled && !busy, subtle: true))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(enabled ? Color.white : Theme.secondary)
                    Text(subtitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(enabled ? Color.white.opacity(0.82) : Theme.tertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                Spacer(minLength: 6)

                if busy {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                        .scaleEffect(0.85)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(enabled ? Color.white.opacity(0.72) : Theme.tertiary)
                }
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .frame(height: 68)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        enabled
                            ? AnyShapeStyle(LinearGradient(colors: accentColors,
                                                           startPoint: .topLeading,
                                                           endPoint: .bottomTrailing))
                            : AnyShapeStyle(Theme.surfaceAlt)
                    )
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(Color.white.opacity(enabled ? 0.18 : 0), lineWidth: 1)
            )
            .shadow(color: enabled ? accentColors[1].opacity(0.34) : .clear, radius: 14, x: 0, y: 7)
            .opacity(enabled ? 1 : 0.75)
        }
        .buttonStyle(PressableStyle(scale: 0.97, brightness: 0.04))
        .disabled(!enabled || busy)
        .animation(Motion.spring, value: active)
        .animation(Motion.quick, value: enabled)
        .animation(Motion.quick, value: busy)
        .accessibilityLabel(title)
        .accessibilityHint(subtitle)
    }

    /// 三列之间的细竖分隔线
    private var columnDivider: some View {
        Rectangle()
            .fill(Theme.separator)
            .frame(width: 0.5, height: 38)
    }

    /// 细边框描边徽章（无色块填充，纯描边 + 彩字）
    private func heroBadge(_ text: String, icon: String? = nil,
                           dot: Color? = nil, dotPulse: Bool = false,
                           color: Color) -> some View {
        HStack(spacing: 4) {
            if let dot {
                Circle()
                    .fill(dot)
                    .frame(width: 6, height: 6)
                    .modifier(PulseWhenActive(active: dotPulse))
            }
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10))
            }
            Text(text)
                .font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .overlay(Capsule().stroke(color.opacity(0.35), lineWidth: 1))
    }

    /// 分段指示器：完成段实心、当前段呼吸拉长、未来段灰
    private func stageIndicator(total: Int, current: Int, charging: Bool) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<max(total, 1), id: \.self) { i in
                Capsule()
                    .fill(i < current ? Theme.brand : Theme.surfaceAlt)
                    .frame(width: i == current - 1 ? 16 : 10, height: 5)
                    .modifier(PulseWhenActive(active: charging && i == current - 1, subtle: true))
            }
        }
        .animation(Motion.spring, value: current)
    }

    /// 三列「设定」副行：config 未回读时占位 --，未连接时留空
    private func setSub(_ value: Double?, unit: String) -> String {
        guard connected || store.config != nil else { return "" }
        return "设定 \(value.map { String(format: "%.2f", $0) } ?? "--")\(unit)"
    }

    private func heroColumn(title: String, value: String, unit: String, subs: [String]) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
                    .animation(Motion.spring, value: value)
                Text(unit)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
            }
            ForEach(0..<max(subs.count, 1), id: \.self) { i in
                let sub = i < subs.count ? subs[i] : ""
                Text(sub.isEmpty ? " " : sub)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func metricTile(value: String, unit: String, label: String, color: Color) -> some View {
        VStack(spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .contentTransition(.numericText())
                    .animation(Motion.spring, value: value)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                }
            }
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 实时明细（分段进度 + 温度/母线/帧长）

    private var realtimeCard: some View {
        AppleCard(padding: 14) {
            VStack(spacing: 10) {
                if let seg = rt?.chargeSegments, seg > 0, let stage = rt?.chargeStage,
                   stage > 0, rt?.statusCode != 0 {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("充电分段")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.secondary)
                            Spacer()
                            Text("第 \(stage)/\(seg) 段")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Theme.brand)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Theme.surfaceAlt)
                                    .frame(height: 6)
                                Capsule()
                                    .fill(Theme.brand)
                                    .frame(width: geo.size.width * min(CGFloat(stage) / CGFloat(seg), 1), height: 6)
                            }
                        }
                        .frame(height: 6)
                    }
                }

                HStack(spacing: 8) {
                    metricTile(value: hasData ? String(format: "%.2f", rt!.batVoltage) : "--",
                               unit: "V", label: "电池电压", color: Theme.green)
                    metricTile(value: hasData ? "\(rt!.chassisTemp)" : "--",
                               unit: "℃", label: "机身温度",
                               color: (rt?.chassisTemp ?? 0) >= 60 ? Theme.red : Theme.orange)
                    metricTile(value: hasData ? "\(rt!.heatsinkTemp)" : "--",
                               unit: "℃", label: "散热器温度",
                               color: (rt?.heatsinkTemp ?? 0) >= 70 ? Theme.red : Theme.orange)
                }
            }
        }
    }

    // MARK: - 故障位

    private var faultCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.red)
                    Text("故障提示")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.red)
                    Spacer()
                    Text(String(format: "标志位 0x%04X", rt?.faultStatus ?? 0))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.tertiary)
                }
                FlowFaultChips(names: rt?.faults ?? [])
            }
        }
    }

    // MARK: - 配置状态行（恒定功率/强制激活/均衡 + 定时充电，点击进参数弹窗）

    private var configStatusCard: some View {
        Button {
            showConfig = true
        } label: {
            AppleCard(padding: 12) {
                VStack(spacing: 10) {
                    HStack(spacing: 0) {
                        configStatusItem(icon: "waveform", title: "恒定功率", on: store.advanced?.constantPower ?? false)
                        configStatusItem(icon: "bolt.badge.fill", title: "强制激活", on: store.config?.forceActive ?? false)
                        configStatusItem(icon: "arrow.triangle.balance", title: "均衡模式", on: store.config?.equalize ?? false)
                    }
                    Divider()
                    HStack {
                        Image(systemName: "timer")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.brand)
                        Text("定时充电")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.label)
                        Spacer()
                        if store.advanced?.timerEnabled == true {
                            Text("\(Self.dateText(store.advanced?.startDelay)) – \(Self.dateText(store.advanced?.stopDelay))")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.green)
                        } else {
                            Text("已关闭")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.tertiary)
                        }
                    }
                    .animation(Motion.quick, value: store.advanced?.timerEnabled)
                }
            }
        }
        .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
        .disabled(!connected)
    }

    private func configStatusItem(icon: String, title: String, on: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundStyle(on ? Theme.green : Theme.secondary)
                .animation(Motion.quick, value: on)
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
            Text(on ? "开启" : "关闭")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(on ? Theme.green : Theme.tertiary)
                .contentTransition(.opacity)
                .animation(Motion.quick, value: on)
        }
        .frame(maxWidth: .infinity)
    }

    static func dateText(_ epoch: UInt32?) -> String {
        guard let epoch = epoch.flatMap(Self.date(fromEpoch:)) else { return "--:--" }
        return epoch.formatted(date: .omitted, time: .shortened)
    }

    // MARK: - 风扇独立栏（当前转速 + 滑条直调，对齐官方风扇卡）

    private var fanCard: some View {
        AppleCard(padding: 14) {
            VStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "fan.desk")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.orange)
                        .modifier(PulseWhenActive(active: rt?.isCharging == true && (store.advanced?.fanPercent ?? 0) > 0, subtle: true))
                    Text("风扇转速")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Theme.label)
                    Spacer()
                    if let adv = store.advanced {
                        Text("\(fanDragging ? editFan : adv.fanPercent)%")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.orange)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .overlay(Capsule().stroke(Theme.orange.opacity(0.35), lineWidth: 1))
                            .contentTransition(.numericText())
                            .animation(Motion.spring, value: fanDragging ? editFan : adv.fanPercent)
                    } else {
                        Text(connected ? "读取中…" : "--")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.tertiary)
                    }
                }

                if store.advanced != nil {
                    VStack(spacing: 4) {
                        Slider(value: Binding(
                            get: { Double(editFan) },
                            set: { editFan = Int($0.rounded()) }
                        ), in: 0...100, step: 5) { editing in
                            // 拖动结束才写入，避免连续写帧占满 BLE 串行队列
                            fanDragging = editing
                            guard !editing else { return }
                            Task { await store.setFan(editFan) }
                        }
                        .tint(Theme.orange)
                        HStack {
                            Text("0%")
                            Spacer()
                            Text("100%")
                        }
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.tertiary)
                    }
                    Text("松手后写入，自动保留定时充电 / 恒定功率配置")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: - 控制台（输出控制 / 配置与工具 两组，对齐蚂蚁充电机页分组行设计）

    private var controlCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader(icon: "power", title: "控制台", tint: Theme.brand)

                controlGroupLabel("输出控制")
                VStack(spacing: 0) {
                    controlRow(icon: "power", iconColor: Theme.red, title: "电源开关",
                               subtitle: "关机后停止输出，可在本页重新开机",
                               trailing: powerActive ? "当前状态：开机中" : "当前状态：已关机",
                               trailingColor: powerActive ? Theme.green : Theme.tertiary,
                               enabled: connected && !store.isBusy && !sendingPower) {
                        if powerActive {
                            confirmPowerOff = true
                        } else {
                            Task { await runPower(on: true) }
                        }
                    }
                    Divider()
                    controlRow(icon: rt?.isLocked == true ? "lock.open.fill" : "lock.fill",
                               iconColor: rt?.isLocked == true ? Theme.green : Theme.red,
                               title: "按键锁定",
                               subtitle: rt?.isLocked == true ? "设备当前已锁定，点击解锁"
                                                              : "设备当前未锁定，点击锁定",
                               trailing: rt?.isLocked == true ? "已锁定" : "未锁定",
                               trailingColor: rt?.isLocked == true ? Theme.orange : Theme.tertiary,
                               enabled: connected && !store.isBusy && rt != nil) {
                        Task { await store.setLock(rt?.isLocked != true) }
                    }
                    Divider()
                    keyDisableRow
                }

                controlGroupLabel("配置与工具")
                VStack(spacing: 0) {
                    controlRow(icon: "slider.horizontal.3", iconColor: Theme.indigo, title: "参数设置",
                               subtitle: "充电参数 / 高级设置 / 主板 ID", chevron: true,
                               enabled: connected) {
                        showConfig = true
                    }
                    Divider()
                    controlRow(icon: "scalemass", iconColor: Theme.teal, title: "电压校准",
                               subtitle: "以万用表实测输出微调显示电压", chevron: true,
                               enabled: connected) {
                        showCalib = true
                    }
                    Divider()
                    controlRow(icon: "arrow.clockwise", iconColor: Theme.brand, title: "读取全部参数",
                               subtitle: "重新回读 FF12 / FF14 / FF29 / FF19 / FF25",
                               trailing: store.isBusy ? "读取中…" : nil,
                               trailingColor: Theme.tertiary,
                               enabled: connected && !store.isBusy) {
                        Task { await store.refreshAll() }
                    }
                    Divider()
                    controlRow(icon: "doc.text.magnifyingglass", iconColor: Theme.secondary,
                               title: "通信日志", subtitle: "查看 BLE 指令收发记录", chevron: true,
                               enabled: true) {
                        showLogs = true
                    }
                    Divider()
                    pollingRow
                }
            }
        }
    }

    private var keyDisabled: Bool { store.keyDisabled ?? false }

    /// 控制台分组标签
    private func controlGroupLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.tertiary)
            .padding(.leading, 4)
            .padding(.top, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 控制台行：彩色圆底图标 + 标题/副标题 + 右侧状态/箭头（蚂蚁充电机页 quickControlRow 同构）
    private func controlRow(icon: String, iconColor: Color, title: String, subtitle: String,
                            trailing: String? = nil, trailingColor: Color = Theme.tertiary,
                            chevron: Bool = false, enabled: Bool,
                            action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(iconColor, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.label)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiary)
                }
                Spacer(minLength: 8)
                if let trailing {
                    Text(trailing)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(trailingColor)
                }
                if chevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.tertiary)
                }
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.5)
        }
        .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
        .disabled(!enabled)
    }

    /// 机身按键禁用（Toggle 行，样式与 controlRow 对齐）
    private var keyDisableRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "hand.raised")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(keyDisabled ? Theme.orange : Theme.secondary, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text("机身按键")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.label)
                Text(keyDisabled ? "已禁用，机身上按键无效" : "启用，机身按键正常响应")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiary)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(
                get: { keyDisabled },
                set: { disabled in Task { await store.setKeyDisabled(disabled) } }
            ))
            .labelsHidden()
            .tint(Theme.brand)
            .disabled(!connected || store.isBusy)
        }
        .padding(.vertical, 12)
    }

    /// 自动刷新（实时数据轮询开关，点击整行切换）
    private var pollingRow: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            store.isPolling ? store.stopPolling() : store.startPolling()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Theme.teal, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动刷新")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.label)
                    Text(store.isPolling ? "实时数据轮询中，点击暂停" : "轮询已暂停，点击开启")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiary)
                }
                Spacer(minLength: 8)
                Text(store.isPolling ? "轮询中" : "已暂停")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(store.isPolling ? Theme.green : Theme.tertiary)
                    .contentTransition(.opacity)
                    .animation(Motion.quick, value: store.isPolling)
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .opacity(connected ? 1 : 0.5)
        }
        .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
        .disabled(!connected)
    }

    /// 用设备当前回读值回填设置弹窗编辑态（FF12 / FF14 / 主板 ID）
    private func syncEditFields() {
        if let cfg = store.config {
            editVoltage = String(format: "%.2f", cfg.targetVoltage)
            editCurrent = String(format: "%.2f", cfg.targetCurrent)
            editForceActive = cfg.forceActive
            editEqualize = cfg.equalize
            editEqVoltage = String(format: "%.2f", cfg.equalizationVoltage)
            editEqCurrent = String(format: "%.2f", cfg.equalizationCurrent)
        }
        if let adv = store.advanced {
            editFan = adv.fanPercent
            editTimer = adv.timerEnabled
            editStart = Self.date(fromEpoch: adv.startDelay) ?? editStart
            editStop = Self.date(fromEpoch: adv.stopDelay) ?? editStop
            editConstantPower = adv.constantPower
            editPowerW = "\(adv.constantPowerW)"
            editLimitCurrent = String(format: "%.2f", adv.limitCurrent)
            editFullVoltage = adv.maxVoltage.map { String(format: "%.2f", $0) } ?? ""
        }
        if mainboardEdit.isEmpty, let id = store.mainboardID {
            mainboardEdit = id
        }
    }

    // MARK: - 参数设置弹窗（充电参数 / 高级设置 / 设备，无框行 + 细分隔线）

    private var configSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 28) {
                    // 充电参数
                    VStack(alignment: .leading, spacing: 0) {
                        sheetSectionHeader("充电参数")
                            .padding(.bottom, 6)
                        sheetFieldRow(label: "充电电压", text: $editVoltage, suffix: "V")
                        sheetDivider
                        sheetFieldRow(label: "充电电流", text: $editCurrent, suffix: "A")
                        sheetDivider
                        sheetToggleRow("常开模式", subtitle: "无电池常输出", isOn: $editForceActive)
                        sheetDivider
                        sheetToggleRow("均衡模式", subtitle: "小电流均衡", isOn: $editEqualize)
                        if editEqualize {
                            sheetDivider
                            HStack(spacing: 24) {
                                sheetFieldRow(label: "均衡电压", text: $editEqVoltage, suffix: "V")
                                sheetFieldRow(label: "均衡电流", text: $editEqCurrent, suffix: "A")
                            }
                        }
                        if let cfg = store.config {
                            sheetDivider
                            sheetInfoRow(label: "第三段进入电压", value: thirdVoltageText)
                            sheetDivider
                            sheetInfoRow(label: "第三段充电电流", value: thirdCurrentText)
                            sheetDivider
                            Text(hardwareLimitsText(cfg))
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.tertiary)
                                .padding(.vertical, 10)
                        }
                        writeButton(title: "写入充电参数", color: Theme.brand,
                                    disabled: !connected || store.isBusy || !configInputsValid) {
                            await store.applyConfig(
                                voltage: Double(editVoltage) ?? 0,
                                current: Double(editCurrent) ?? 0,
                                forceActive: editForceActive,
                                equalize: editEqualize,
                                eqVoltage: Double(editEqVoltage) ?? 0,
                                eqCurrent: Double(editEqCurrent) ?? 0
                            )
                        }
                        .padding(.top, 14)
                    }

                    // 高级设置
                    VStack(alignment: .leading, spacing: 0) {
                        sheetSectionHeader("高级设置")
                            .padding(.bottom, 6)
                        sheetSliderRow(label: "风扇转速",
                                       value: Binding(get: { Double(editFan) },
                                                      set: { editFan = Int($0.rounded()) }),
                                       text: "\(editFan)%", tint: Theme.orange)
                        sheetDivider
                        sheetToggleRow("定时充电", subtitle: "起充 / 停充时间", isOn: $editTimer)
                        if editTimer {
                            sheetDivider
                            sheetDateRow(label: "开始充电", selection: $editStart)
                            sheetDivider
                            sheetDateRow(label: "停止充电", selection: $editStop)
                        }
                        sheetDivider
                        sheetToggleRow("恒定功率", subtitle: "按设定功率恒充", isOn: $editConstantPower)
                        if editConstantPower {
                            sheetDivider
                            HStack(spacing: 24) {
                                sheetFieldRow(label: "功率", text: $editPowerW, suffix: "W")
                                sheetFieldRow(label: "限流", text: $editLimitCurrent, suffix: "A")
                            }
                            sheetDivider
                            sheetFieldRow(label: "满电电压", text: $editFullVoltage, suffix: "V")
                        }
                        writeButton(title: "写入高级设置", color: Theme.orange,
                                    disabled: !connected || store.isBusy) {
                            await store.applyAdvanced(
                                fanPercent: editFan,
                                timerEnabled: editTimer,
                                startEpoch: editTimer ? Self.epoch(from: editStart) : 0,
                                stopEpoch: editTimer ? Self.epoch(from: editStop) : 0,
                                constantPower: editConstantPower,
                                constantPowerW: Int(editPowerW) ?? 0,
                                limitCurrent: Double(editLimitCurrent) ?? 0,
                                fullVoltage: Double(editFullVoltage)
                            )
                        }
                        .padding(.top, 14)
                    }

                    // 设备
                    VStack(alignment: .leading, spacing: 0) {
                        sheetSectionHeader("设备")
                            .padding(.bottom, 6)
                        sheetInfoRow(label: "蓝牙协议", value: advertising.map { "v\($0.protocolVersion)" } ?? "--")
                        sheetDivider
                        sheetInfoRow(label: "固件", value: advertising?.fwBytesHex ?? "--", mono: true)
                        sheetDivider
                        sheetInfoRow(label: "主板 ID", value: store.mainboardID ?? advertising?.mainboardHex ?? "--", mono: true)
                        if let rt, rt.rawLength > 0 {
                            sheetDivider
                            sheetInfoRow(label: "FF11 帧长", value: "\(rt.rawLength) 字节")
                        }
                        sheetDivider
                        Button {
                            showCalib = true
                        } label: {
                            HStack {
                                Text("电压校准")
                                    .font(.system(size: 15))
                                    .foregroundStyle(Theme.secondary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Theme.tertiary)
                            }
                            .padding(.vertical, 10)
                        }
                        .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
                        sheetDivider
                        HStack(spacing: 14) {
                            TextField("新 ID（hex）", text: $mainboardEdit)
                                .font(.system(size: 14, design: .monospaced))
                                .foregroundStyle(Theme.label)
                            Button("读取") {
                                Task { await store.readMainboardID() }
                            }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.brand)
                            Button("写入") {
                                Task { await store.writeMainboardID(mainboardEdit) }
                            }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(mainboardEdit.isEmpty ? Theme.tertiary : Theme.red)
                            .disabled(mainboardEdit.isEmpty || !connected || store.isBusy)
                        }
                        .padding(.vertical, 10)
                    }
                    .sheet(isPresented: $showCalib) { calibSheet }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("参数设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showConfig = false } }
            }
        }
        .presentationDetents([.large])
    }

    private func hardwareLimitsText(_ cfg: BenfuCharger.Config) -> String {
        var parts: [String] = []
        if cfg.maxVoltage > 0 { parts.append(String(format: "%.1fV", cfg.maxVoltage)) }
        if cfg.maxCurrent > 0 { parts.append(String(format: "%.1fA", cfg.maxCurrent)) }
        if cfg.maxPower > 0 { parts.append("\(cfg.maxPower)W") }
        var text = "硬件上限 " + parts.joined(separator: " / ")
        if cfg.voltageCalib > 0 { text += " · 校验值 \(cfg.voltageCalib)" }
        return text
    }

    private var configInputsValid: Bool {
        let v = Double(editVoltage) ?? -1
        let c = Double(editCurrent) ?? -1
        if editVoltage.isEmpty || editCurrent.isEmpty { return false }
        if let maxV = store.config?.maxVoltage, maxV > 0, v > maxV || v < 10 { return false }
        if let maxC = store.config?.maxCurrent, maxC > 0, c > maxC || c < 3 { return false }
        return v > 0 && c > 0
    }

    // MARK: - 电压校准弹窗

    private var calibSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    Text("以万用表实测输出为准微调：显示电压偏高则下调，偏低则上调。每次调整固件返回校准系数（768–1280）。")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondary)
                        .padding(.top, 4)
                    HStack(spacing: 12) {
                        Button {
                            Task { await store.calibrate(direction: .decrease) }
                        } label: {
                            Label("下调", systemImage: "minus.circle.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Theme.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(PressableStyle(scale: 0.95, brightness: 0))
                        .disabled(!connected || store.isBusy)

                        Button {
                            Task { await store.calibrate(direction: .increase) }
                        } label: {
                            Label("上调", systemImage: "plus.circle.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Theme.brand, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(PressableStyle(scale: 0.95, brightness: 0))
                        .disabled(!connected || store.isBusy)
                    }
                    .padding(.top, 4)
                    if let calib = store.lastCalib {
                        VStack(alignment: .leading, spacing: 0) {
                            sheetSectionHeader("最近校准结果")
                                .padding(.bottom, 6)
                            sheetInfoRow(label: calib.statusText, value: "系数 \(calib.coefficient)", mono: true)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 24)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("电压校准")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showCalib = false } }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - 弹窗行组件（无框行 + 细分隔线，不用 Form 分块）

    private func sheetSectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.secondary)
            .padding(.leading, 2)
    }

    private var sheetDivider: some View {
        Rectangle()
            .fill(Theme.separator)
            .frame(height: 0.5)
    }

    /// 数值输入行：标签居左，输入框右对齐，无底框
    private func sheetFieldRow(label: String, text: Binding<String>, suffix: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 15))
                .foregroundStyle(Theme.secondary)
            Spacer(minLength: 12)
            TextField("0.00", text: text)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(Theme.label)
            Text(suffix)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.tertiary)
        }
        .padding(.vertical, 12)
    }

    private func sheetToggleRow(_ title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        ToggleRow(title: title, subtitle: subtitle, isOn: isOn)
            .padding(.vertical, 8)
    }

    private func sheetInfoRow(label: String, value: String, mono: Bool = false) -> some View {
        InfoRow(title: label, value: value, mono: mono)
            .font(.system(size: 15))
            .padding(.vertical, 10)
    }

    private func sheetSliderRow(label: String, value: Binding<Double>, text: String, tint: Color) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.system(size: 15))
                .foregroundStyle(Theme.secondary)
            Slider(value: value, in: 0...100, step: 5)
                .tint(tint)
            Text(text)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .frame(width: 46, alignment: .trailing)
                .contentTransition(.numericText())
        }
        .padding(.vertical, 8)
    }

    private func sheetDateRow(label: String, selection: Binding<Date>) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 15))
                .foregroundStyle(Theme.secondary)
            Spacer()
            DatePicker("", selection: selection, displayedComponents: .hourAndMinute)
                .labelsHidden()
        }
        .padding(.vertical, 6)
    }

    // MARK: - 日志

    private var logsSheet: some View {
        NavigationStack {
            ScrollView {
                if store.logs.isEmpty {
                    Text("暂无通信记录")
                        .font(Theme.footnote)
                        .foregroundStyle(Theme.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Theme.page)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            UIPasteboard.general.string = store.logs.joined(separator: "\n")
                        } label: {
                            Label("复制全部日志", systemImage: "doc.on.doc")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .padding(.bottom, 4)
                        ForEach(store.logs.indices, id: \.self) { index in
                            Text(store.logs[index])
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Theme.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(Theme.page)
                }
            }
            .background(Theme.groupedBackground)
            .navigationTitle("通信日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showLogs = false } }
            }
        }
    }

    // MARK: - 公共小组件

    private func sectionHeader(icon: String, title: String, tint: Color, @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Theme.label)
            Spacer()
            trailing()
        }
    }

    private func writeButton(title: String, color: Color, disabled: Bool, action: @escaping () async -> Void) -> some View {
        Button {
            Task { await action() }
        } label: {
            Text(store.isBusy ? "写入中…" : title)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(color, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
        .disabled(disabled)
    }

    // MARK: - 时间换算（定时充电：当天 HH:mm → unix 秒）

    static func epoch(from date: Date) -> UInt32 {
        UInt32(date.timeIntervalSince1970)
    }

    static func date(fromEpoch epoch: UInt32) -> Date? {
        guard epoch > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(epoch))
    }
}

// MARK: - 小组件

/// 呼吸动效：充电中的状态点 / 进度光点 / 分段指示器用（active=false 时静止不耗动画）
private struct PulseWhenActive: ViewModifier {
    let active: Bool
    var subtle: Bool = false
    @State private var on = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(active && on ? (subtle ? 1.06 : 1.25) : 1)
            .opacity(active && on ? (subtle ? 0.6 : 0.75) : 1)
            .onAppear { on = true }
            .animation(
                active ? Animation.easeInOut(duration: subtle ? 1.6 : 1.3).repeatForever(autoreverses: true) : nil,
                value: on
            )
    }
}

/// 故障位 chips 简易流式布局
private struct FlowFaultChips: View {
    let names: [String]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(names, id: \.self) { name in
                Text(name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(name == "正常" ? Theme.green : Theme.red)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background((name == "正常" ? Theme.green : Theme.red).opacity(0.10), in: Capsule())
            }
        }
    }
}

private struct ToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.label)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondary)
            }
            Spacer()
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .tint(Theme.brand)
        }
    }
}

struct RemoteBenfuChargerDetailView: View {
    let device: CloudBoxDevice
    @ObservedObject private var cloudBox = CloudBoxStore.shared
    @StateObject private var store = BenfuChargerStore()

    var body: some View {
        BenfuChargerDetailView(
            store: store,
            remoteDevice: device,
            remoteConnected: cloudBox.isConnected(to: device),
            remoteGattAvailable: cloudBox.supportsGatt(for: device)
        )
    }
}
