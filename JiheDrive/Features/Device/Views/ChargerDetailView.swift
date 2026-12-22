import SwiftUI
import UIKit

/// 蚂蚁充电机详情页：概览/控制/数据三段。控制页按上位机范式分「输出控制/定时与服务/工具」三组，
/// 顶部主控=开始/停止充电大按钮；参数页=读写卡（一键读取+应用全部修改）+官方分组。
/// 模式切换 sheet=官方弹窗结构；更多操作按常用/危险两级分组。数据链路全走 ChargerStore，本文件只做视图。
struct ChargerDetailView: View {
    @EnvironmentObject private var ble: DeviceBLEManager
    @ObservedObject var store: ChargerStore
    var remoteDevice: CloudBoxDevice? = nil
    var remoteConnected = false

    private var deviceName: String? {
        remoteDevice?.displayName ?? ble.connectedDevice(for: .charger)?.displayName
    }
    @State private var showDiagnostics = false
    @State private var showSettings = false
    @State private var showParams = false
    @State private var showPassword = false
    @State private var showAntBMSAccount = false
    @State private var showMoreControls = false
    /// 顶部分段页：0 概览 / 1 控制 / 2 数据
    @State private var pageSection = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showModeSwitch = false
    @State private var modeSheetDetent: PresentationDetent = .medium
    @State private var modeSubmitting = false
    @State private var modeError: String?
    @State private var returnToModeAfterUnlock = false
    @State private var unlockFromMode = false
    @State private var delaySubmitting = false
    @State private var delayError: String?
    @State private var confirmStartWithDelay = false
    /// 模式切换待选：1=电源，2=盲充，4=通讯。单体是通道协议。
    @State private var pendingModeKind: Int?
    /// 盲充待选组（1-3）
    @State private var pendingBlindGroup: Int?
    /// 通讯待选通道（0=蓝牙 1=CAN 2=485）
    @State private var pendingCommChannel: Int?
    /// 通讯待选协议（1=蚂蚁 2=蚂蚁单体 3=Samet(仅CAN) 10=定制）
    @State private var pendingProtocol: Int?
    @State private var showDelayCharge = false
    @State private var delayChargeText = ""
    @State private var copyToast = false
    @State private var confirmAction: ChargerControlAction?
    @State private var confirmSheetAction: ChargerControlAction?
    /// 点击仪表数值弹出的编辑目标
    @State private var valueEditor: ValueEditTarget?
    @State private var editorText = ""
    /// 编辑器写入反馈（等待设备 ack / 结果），成功后自动关 sheet
    @State private var editorStatus: String?
    @State private var editorWaiting = false
    /// 参数 sheet 内的最近写入反馈（主页 toast 被 sheet 遮挡，同步显示在 sheet 内）
    @State private var paramsToast: String?
    @State private var showParamsUnlock = false
    @State private var showService = false
    @State private var showSystemLogs = false
    @State private var showLiveData = false
    @State private var trendMetric: TrendMetric = .power
    @State private var showServiceUnlock = false
    /// 电源模式输入（直接下发 func 51）
    @State private var powerModeVoltage = ""
    @State private var powerModeCurrent = ""
    @State private var powerModeInputError: String?
    @ObservedObject private var antbmsAccount = AntBMSAccountStore.shared

    private var rt: ChargerRealtime? { store.realtime }
    private var connected: Bool { remoteDevice == nil ? ble.isConnected(.charger) : remoteConnected }
    private var hasData: Bool { connected && store.lastRealtimeAt != nil && (rt?.parsed ?? false) }
    private var isCHZNA0CB: Bool { deviceName?.localizedCaseInsensitiveContains("CHZNA0CB") == true }
    private var charging: Bool { rt?.workingStatus == 2 || (rt?.isCharging ?? false) }
    private var hasBMSData: Bool { hasData && (rt?.hasBMSData ?? false) }
    private var auth: Int { connected ? store.currentAuth : 0 }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                // 顶部分段：概览 / 控制 / 数据（官方底部 主页/控制 分离同构）
                Picker("页面", selection: $pageSection) {
                    Text("概览").tag(0)
                    Text("控制").tag(1)
                    Text("数据").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(.top, 2)

                if pageSection == 0, let failure = store.lastControlFailure {
                    controlFailureBanner(failure)
                }

                switch pageSection {
                case 0:
                    dashboardCard
                    if hasBMSData {
                        batteryCard
                    } else {
                        chargingStatsCard
                    }
                    if hasData && (!(rt?.protectionNames.isEmpty ?? true) || !(rt?.promptNames.isEmpty ?? true)) {
                        statusCard
                    }
                case 1:
                    controlCard
                default:
                    trendCard
                    monitorCard
                    liveDataEntry
                    historyCard
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 48)
            .animation(.easeOut(duration: 0.18), value: pageSection)
        }
        .background(Theme.groupedBackground)
        .navigationTitle("蚂蚁充电机")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // 导航栏主标题：上行功能名 + 下行设备名（概览/控制/数据三页统一常显）
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text("蚂蚁充电机")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.label)
                    if let name = deviceName {
                        Text(remoteDevice == nil ? name : "远程 · \(name)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                .frame(maxWidth: 190)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(deviceName.map { "蚂蚁充电机，\($0)" } ?? "蚂蚁充电机")
            }
        }
        .onAppear {
            if let remoteDevice {
                store.attachRemote(remoteDevice)
            } else {
                store.attach(ble)
            }
            // 防残留：上次会话若在参数 sheet 打开时退出，挂起闸会一直卡在 true
            store.setRealtimeSuspended(false)
            store.startPolling()
            // 每次进入详情页刷新一次盲充组别名（小程序改过模式名称后这里拿最新值）
            Task { await store.refreshAlias() }
        }
        .onDisappear {
            store.stopPolling()
            store.deactivate()
        }
        .onChange(of: connected) { _, connected in
            if !connected {
                confirmAction = nil
                confirmSheetAction = nil
                confirmStartWithDelay = false
                store.resetConnection()
            } else if remoteDevice == nil {
                store.attach(ble)
                Task { await store.refreshRealtime() }
            }
        }
        .onChange(of: showParams) { _, open in
            // 参数 sheet 打开期间挂起实时帧发布（滚动/输入不被逐秒全页重绘打断），关闭时追平
            store.setRealtimeSuspended(open)
        }
        .sheet(isPresented: $showDiagnostics) { diagnosticsSheet }
        .sheet(isPresented: $showSettings) { settingsSheet }
        .sheet(isPresented: $showSystemLogs) { systemLogSheet }
        .sheet(isPresented: $showLiveData) {
            NavigationStack {
                ChargerLiveDataView(store: store)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) { Button("完成") { showLiveData = false } }
                    }
            }
        }
        .sheet(isPresented: $showParams) { paramsSheet }
        .sheet(isPresented: $showPassword, onDismiss: {
            if returnToModeAfterUnlock {
                returnToModeAfterUnlock = false
                if connected { showModeSwitch = true }
            }
        }) { passwordSheet { showPassword = false } }
        .sheet(isPresented: $showMoreControls) { moreControlsSheet }
        .sheet(isPresented: $showModeSwitch, onDismiss: {
            if unlockFromMode {
                unlockFromMode = false
                returnToModeAfterUnlock = true
                showPassword = true
            }
        }) { modeSwitchSheet }
        .sheet(isPresented: $showDelayCharge) { delayChargeSheet }
        .sheet(item: $valueEditor) { target in valueEditorSheet(target) }
        .alert(
            "确认执行",
            isPresented: Binding(get: { confirmAction != nil }, set: { if !$0 { confirmAction = nil } }),
            presenting: confirmAction
        ) { action in
            Button("执行「\(action.title)」", role: .destructive) {
                Task { await store.performControl(action) }
                confirmAction = nil
            }
            Button("取消", role: .cancel) { confirmAction = nil }
        } message: { action in
            Text("确认后立即执行\(action.title)。")
        }
        .alert("立即开始充电？", isPresented: $confirmStartWithDelay) {
            Button("取消", role: .cancel) {}
            Button("立即开始") { Task { await store.performControl(.openCharging) } }
        } message: {
            Text("充电机已有定时。确认后将发送立即开始充电指令。")
        }
        .overlay(alignment: .bottom) { toastOverlay }
        .onChange(of: store.controlToast) { _, text in
            guard let text else { return }
            AccessibilityNotification.Announcement(text).post()
            if text.contains("失败") || text.contains("拒绝") || text.contains("超时") {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            } else if text.contains("成功") || text.contains("已执行") || text.contains("通过") || text.contains("已保存") || text.contains("已写入并核对") {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: store.controlToast)
    }

    private func controlFailureBanner(_ message: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Label(message, systemImage: "exclamationmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(Theme.label)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let level = store.controlUnlockLevel, auth < level, connected {
                Button("解锁") {
                    passwordLevel = level
                    passwordText = ""
                    showPassword = true
                }
                .frame(minWidth: 44, minHeight: 44)
            }
            Button("关闭") { store.clearControlFailure() }
                .frame(minWidth: 44, minHeight: 44)
                .foregroundStyle(Theme.brand)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Toast

    /// 按提示语义自动配色：成功绿色对勾 / 失败红色叉 / 中性蓝色信息
    private func toastTone(_ text: String) -> (icon: String, color: Color) {
        if text.contains("失败") || text.contains("拒绝") || text.contains("超时") || text.contains("不足") {
            return ("xmark.circle.fill", Theme.red)
        }
        if text.contains("成功") || text.contains("已执行") || text.contains("通过") || text.contains("已保存") || text.contains("已写入并核对") {
            return ("checkmark.circle.fill", Theme.green)
        }
        return ("info.circle.fill", Theme.brand)
    }

    @ViewBuilder
    private var toastOverlay: some View {
        if let toast = store.controlToast, toast != store.lastControlFailure {
            let tone = toastTone(toast)
            HStack(spacing: 9) {
                Image(systemName: tone.icon)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(tone.color)
                Text(toast)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Theme.label.opacity(0.92))
            )
            .shadow(color: Color.black.opacity(0.25), radius: 14, y: 6)
            .padding(.horizontal, 32)
            .padding(.bottom, 28)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: toast) {
                do { try await Task.sleep(nanoseconds: 2_200_000_000) } catch { return }
                if store.controlToast == toast { store.clearToast() }
            }
        }
    }

    // MARK: - 公共小组件

    /// 卡片标题行：13pt 图标 + 15pt 粗标题 + 右侧操作区
    private func sectionHeader(icon: String, title: String, tint: Color,
                               @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Theme.label)
            Spacer(minLength: 6)
            trailing()
        }
    }

    /// 细边框描边徽章（无色块填充，2px 直角）
    private func outlineBadge(_ text: String, icon: String? = nil, color: Color) -> some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).stroke(color.opacity(0.35), lineWidth: 1))
    }

    private var columnDivider: some View {
        Rectangle()
            .fill(Theme.separator)
            .frame(width: 0.5, height: 34)
    }

    private var statusText: String {
        if !connected { return "未连接" }
        if store.realtimeStale { return store.isPolling ? "实时数据未更新" : "已暂停刷新" }
        if let snapshot = rt, snapshot.parsed { return snapshot.workingStatusText }
        return store.isPolling ? "等待读数" : "已暂停刷新"
    }

    private var statusColor: Color {
        if hasData, !store.realtimeStale, rt?.workingStatusText == "保护触发" { return Theme.red }
        return hasData && !store.realtimeStale && charging ? Theme.green : Theme.secondary
    }

    /// 表盘外环的比例（相对设定功率；无设定功率时按输入功率归一）
    private var powerProgress: Double {
        guard hasData else { return 0 }
        let set = rt?.setPower ?? 0
        let current = rt?.power ?? 0
        if set > 0 { return max(0, min(1, Double(current) / set)) }
        // 无设定功率时按输入侧归一，避免空表盘
        let input = rt?.inputPower ?? 0
        return input > 0 ? max(0, min(1, Double(current) / input)) : 0
    }

    // MARK: - 主仪表盘（功率环形 + 状态 + 核心电量）

    private var dashboardCard: some View {
        AppleCard(padding: 18) {
            VStack(spacing: 16) {
                // 顶栏：状态胶囊 + 当前模式（盲充图标常显）；设备名收进导航栏副标题，不再挤占右上角
                HStack(spacing: 8) {
                    StatusPill(text: statusText, color: statusColor)
                    // 模式徽章常显：无数据显示「--」，点击直达模式切换（重构时曾整块隐藏，真机反馈恢复）
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        openModePicker()
                    } label: {
                        outlineBadge(currentChargeMode.map { chargeModeName($0) } ?? "--",
                                     icon: "flowchart.fill",
                                     color: currentChargeMode == nil ? Theme.tertiary : Theme.indigo)
                    }
                    .buttonStyle(PressableStyle(scale: 0.94, brightness: 0))
                    .disabled(!connected)
                    .accessibilityLabel("充电模式，点击切换")
                    Spacer(minLength: 0)
                }

                // 表盘：居中视觉重心
                gaugeView
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)

                // 第一页主控：开始 / 停止充电胶囊（随充电状态切换主色与动作）
                chargingActionPill

                // SOC 充电进度条（有电量数据才显示，充电时附剩余时间；盲充模式无 BMS 数据不显示）
                if hasBMSData, let soc = rt?.value("batterySOCRead"), (0...100).contains(soc) {
                    VStack(spacing: 8) {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 2, style: .continuous).fill(Theme.surfaceAlt)
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(charging ? Theme.green : Theme.brand)
                                    .frame(width: geo.size.width * socProgress)
                            }
                        }
                        .frame(height: 6)
                        HStack {
                            Text("电量 \(Int(soc))%")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.secondary)
                            Spacer(minLength: 8)
                            if let minutes = rt?.value("chargeTimeRead"), minutes > 0, charging {
                                Text("预计剩余 \(formatRemain(minutes))")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Theme.green)
                            }
                        }
                    }
                }

                // 核心数据两行：上行实时只读（实时值≠设定值），下行设定项可点击写入
                HStack(spacing: 0) {
                    plainMetric("输出电压", hasData ? String(format: "%.1f", rt?.outputVoltage ?? 0) : "--", "V")
                    columnDivider
                    plainMetric("输出电流", hasData ? String(format: "%.2f", rt?.outputCurrent ?? 0) : "--", "A")
                    columnDivider
                    plainMetric("输出功率", hasData ? "\(Int(rt?.power ?? 0))" : "--", "W")
                }
                HStack(spacing: 0) {
                    editableMetric("限流设定",
                                   store.powerSettings.map { trimNumber($0.values["outputCurrentLimit"] ?? 0) } ?? "--",
                                   "A", target: .currentLimit)
                    columnDivider
                    editableMetric("电压设定",
                                   store.powerSettings.map { trimNumber($0.values["outputVoltage"] ?? 0) } ?? "--",
                                   "V", target: .voltage)
                    columnDivider
                    editableMetric("功率设定",
                                   store.powerSettings.map { trimNumber($0.values["outputPowerLimit"] ?? 0) }
                                    ?? (hasData ? "\(Int(rt?.setPower ?? 0))" : "--"),
                                   "W", target: .powerLimit)
                }

                Divider()

                // 诊断 / 权限入口：从顶栏右上角移到卡片底部（顶栏不再拥挤，常显可达）
                HStack(spacing: 10) {
                    cardFooterButton(icon: "waveform.path.ecg", title: "刷新与诊断", tint: Theme.brand) {
                        showDiagnostics = true
                    }
                    cardFooterButton(icon: "lock.shield.fill",
                                     title: "权限 \(auth) 级",
                                     tint: auth >= 5 ? Theme.green : Theme.orange) {
                        showPassword = true
                    }
                }
            }
        }
    }

    /// 卡片底部轻量入口：软底圆角按钮（图标 + 文字），用于诊断/权限等次级入口
    private func cardFooterButton(icon: String, title: String, tint: Color,
                                  action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
        .accessibilityLabel(title)
    }

    /// 无底纹数据列：标签在上、数值在下，配 columnDivider 横排使用
    private func plainMetric(_ title: String, _ value: String, _ unit: String) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.label)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(unit)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    /// 可点击设置的数据列：标签带铅笔角标，点击弹出编辑器写入对应寄存器
    private func editableMetric(_ title: String, _ value: String, _ unit: String, target: ValueEditTarget) -> some View {
        Button {
            editorText = ""
            valueEditor = target
        } label: {
            VStack(spacing: 4) {
                HStack(spacing: 3) {
                    Text(title)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiary)
                    Image(systemName: "pencil")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(Theme.tertiary)
                }
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(value)
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.label)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(unit)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.95, brightness: 0))
        .disabled(!connected)
        .accessibilityElement(children: .combine)
        .accessibilityHint("点击设置\(title)")
    }

    /// SOC 进度（0~1），无数据时 0
    private var socProgress: CGFloat {
        guard hasData else { return 0 }
        return CGFloat(max(0, min(1, Double(rt?.soc ?? 0) / 100)))
    }

    /// 环形功率表盘：中央功率数值，外环进度，充电中呼吸发光
    private var gaugeView: some View {
        ZStack {
            RingProgress(
                progress: powerProgress,
                color: charging ? Theme.green : Theme.brand,
                lineWidth: 10,
                size: 148,
                charging: charging
            )
            VStack(spacing: 2) {
                Text("输出功率")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(hasData ? String(rt?.power ?? 0) : "—")
                        .font(.system(size: 40, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    if hasData {
                        Text("W")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.secondary)
                    }
                }
                if hasData {
                    Text("设定 \(Int(rt?.setPower ?? 0))W")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiary)
                }
            }
        }
        .frame(width: 148, height: 148)
        .accessibilityElement(children: .combine)
    }

    // MARK: - 电池与统计（合并卡）

    private var batteryCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader(icon: "battery.100.bolt", title: "电池", tint: Theme.green) {
                    if let count = rt?.value("baterryNumRead"), count > 0 {
                        Text("\(Int(count)) 串")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.secondary)
                    }
                }

                // 电池 SOC 进度（官方首页实锤字段；无值隐藏）
                if let soc = rt?.value("batterySOCRead"), (0...100).contains(soc) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("电池 SOC")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.secondary)
                            Spacer(minLength: 8)
                            Text("\(Int(soc))%")
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(Theme.green)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Theme.surfaceAlt)
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(Theme.green)
                                    .frame(width: geo.size.width * (soc / 100))
                            }
                        }
                        .frame(height: 6)
                    }
                }

                // 电池读数：轻量列两行
                HStack(spacing: 0) {
                    plainMetric("电池电压", realtimeNumber("batteryVoltageRead", format: "%.1f"), "V")
                    columnDivider
                    plainMetric("电池电流", realtimeNumber("batteryCurrentRead", format: "%.2f"), "A")
                    columnDivider
                    plainMetric("电池温度", tempValue("batteryTemperatureRead"), "℃")
                }
                HStack(spacing: 0) {
                    plainMetric("单体最高", realtimeNumber("maxVoltageRead", format: "%.3f"), "V")
                    columnDivider
                    plainMetric("单体最低", realtimeNumber("minVoltageRead", format: "%.3f"), "V")
                    columnDivider
                    plainMetric("单体压差", cellDeltaMillivolt.map { String(format: "%.0f", $0) } ?? "—", "mV")
                }

                Divider()

                // 充电统计
                chargingStatsRow
            }
        }
    }

    /// 盲充模式（无 BMS 通讯）概览卡：不显示电池 SOC/单体内容，只保留充电机自身的充电统计
    private var chargingStatsCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader(icon: "chart.bar.fill", title: "充电统计", tint: Theme.brand)
                chargingStatsRow
            }
        }
    }

    /// 充电统计三列（电池卡 / 盲充统计卡共用）
    private var chargingStatsRow: some View {
        HStack(spacing: 0) {
            statCell("本次充电", hasData ? ((rt?.value("thisChargingTimeRead")).map(formatMinutes) ?? "—") : "—",
                     realtimeNumber("thisChargingCapacityRead", format: "%.2f"), "Ah")
            columnDivider
            statCell("累计充电", hasData ? ((rt?.value("cumulativeChargingTimeRead")).map(formatMinutes) ?? "—") : "—",
                     realtimeNumber("cumulativeChargingCapacityRead", format: "%.1f"), "Ah")
            columnDivider
            statCell("累计工作", hasData ? ((rt?.value("cumulativeWorkingTimeRead")).map(formatMinutes) ?? "—") : "—", nil, nil)
        }
    }

    /// 单体压差（mV）：最高 - 最低
    private var cellDeltaMillivolt: Double? {
        guard let maxV = rt?.value("maxVoltageRead"), let minV = rt?.value("minVoltageRead"),
              minV > 0, maxV >= minV else { return nil }
        return (maxV - minV) * 1000
    }

    /// 统计列：标题 + 时长 + 容量小字（电池卡统计区用）
    private func statCell(_ label: String, _ time: String, _ capacity: String?, _ unit: String?) -> some View {
        VStack(spacing: 4) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiary)
            Text(time)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.label)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let capacity {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(capacity)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.secondary)
                        .monospacedDigit()
                    if let unit {
                        Text(unit)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.tertiary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 控制台（func 51 + 权限门禁）

    private var controlCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader(icon: "switch.2", title: "快捷控制", tint: Theme.brand) {
                    Button {
                        showPassword = true
                    } label: {
                        Text("权限 \(auth) 级")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(auth >= 5 ? Theme.green : Theme.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background((auth >= 5 ? Theme.green : Theme.secondary).opacity(0.10),
                                        in: RoundedRectangle(cornerRadius: 2, style: .continuous))
                    }
                    .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                }

                if let failure = store.lastControlFailure {
                    controlFailureBanner(failure)
                }

                // 快捷控制列表（上位机同构：输出控制 / 定时与服务 / 工具 三组）
                controlGroupLabel("输出控制")
                VStack(spacing: 0) {
                    quickControlRow(icon: "bolt.circle.fill", iconColor: Theme.green, title: "充电开关",
                                    subtitle: "软件控制充电器电流输出启停，无需断开物理电源",
                                    trailing: !hasKnownMode || store.realtimeStale ? "等待读数" : (isPowerMode ? "当前为电源模式" : (outputActive ? (charging ? "充电中" : "已开启 · 等待充电") : "已关闭")),
                                    trailingColor: !isPowerMode && outputActive ? Theme.green : Theme.tertiary,
                                    enabled: canChangeOutput && !isPowerMode) {
                        trigger(outputActive ? .closeCharging : .openCharging)
                    }
                    Divider()
                    quickControlRow(icon: "power", iconColor: Theme.red, title: "电源开关",
                                    subtitle: "控制电源模式的直流输出",
                                    trailing: !hasKnownMode || store.realtimeStale ? "等待读数" : (isPowerMode ? (outputActive ? (charging ? "输出中" : "输出开关已开启") : "已关闭") : "切至电源模式后可用"),
                                    trailingColor: isPowerMode && outputActive ? Theme.green : Theme.tertiary,
                                    enabled: canChangeOutput && isPowerMode) {
                        trigger(outputActive ? .closeOutput : .openOutput)
                    }
                    Divider()
                    chargingModeRow
                }

                controlGroupLabel("定时与服务")
                VStack(spacing: 0) {
                    quickControlRow(icon: "timer", iconColor: Theme.orange, title: "定时充电",
                                    subtitle: "延时指定分钟后自动开始充电",
                                    trailing: delayChargeTrailing,
                                    trailingColor: delayChargeActive ? Theme.green : Theme.tertiary,
                                    enabled: connected) {
                        delayChargeText = delayChargeActive
                            ? String(Int(rt?.value("delayChargerTime") ?? 0)) : ""
                        showDelayCharge = true
                    }
                    Divider()
                    quickControlRow(icon: "battery.100.bolt", iconColor: Theme.green, title: "激活电池",
                                    subtitle: "点击可激活 BMS 电池，使通讯正常", enabled: connected) {
                        trigger(.activeBs)
                    }
                    Divider()
                    quickControlRow(icon: "wand.and.stars", iconColor: Theme.teal, title: "故障清除",
                                    subtitle: "点击清除故障", enabled: connected) {
                        trigger(.faultClear)
                    }
                }

                controlGroupLabel("工具")
                VStack(spacing: 0) {
                    quickControlRow(icon: "slider.horizontal.3", iconColor: Theme.indigo, title: "充电参数",
                                    subtitle: "电源 / 充电配置 / 阶段 / 协议参数", chevron: true, enabled: true) {
                        showParams = true
                    }
                    Divider()
                    quickControlRow(icon: "doc.text", iconColor: Theme.brand, title: "设备日志",
                                    subtitle: "读取、查看和导出系统事件", chevron: true, enabled: true) {
                        showSystemLogs = true
                    }
                    Divider()
                    quickControlRow(icon: "ellipsis.circle", iconColor: Theme.brand, title: "更多操作",
                                    subtitle: "保存应用 / 自检 / 重启 / 设备维护", chevron: true, enabled: true) {
                        showMoreControls = true
                    }
                    Divider()
                    quickControlRow(icon: "gearshape", iconColor: Theme.secondary, title: "充电机设置",
                                    subtitle: "权限 / 通讯地址 / 缓存", chevron: true, enabled: true) {
                        showSettings = true
                    }
                }

                powerModeRow
            }
        }
    }

    private var canChangeOutput: Bool {
        hasKnownMode && !store.realtimeStale && store.pendingCommandName == nil
    }

    /// 控制页功能组标签（上位机分区同构）
    private func controlGroupLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.tertiary)
            .padding(.leading, 4)
            .padding(.top, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 快捷控制列表行：图标+标题+副标题+右侧状态/箭头（官方快捷控制同构）
    private func quickControlRow(icon: String, iconColor: Color, title: String, subtitle: String,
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

    /// 充电模式 = 系统参数 workingMode（官方显示枚举实锤）：1=电源 2/3/4=盲充组1-3 5=蓝牙单体 6=CAN 7=蓝牙 8=485
    private func chargeModeName(_ v: Int) -> String {
        switch v {
        case 0: return "未知"
        case 1: return "电源模式"
        case 2, 3, 4: return blindModeName(v - 1)
        case 5: return "蓝牙单体模式"
        case 6: return "CAN模式"
        case 7: return "蓝牙模式"
        case 8: return "485模式"
        default: return "模式\(v)"
        }
    }

    /// 盲充组显示名：设备寄存器别名 aliasName1-4 优先（小程序「充电模式名称」写的就是它），
    /// 未配置时回落官方静态枚举「盲充模式N」。
    private func blindModeName(_ group: Int) -> String {
        let alias = (store.aliasNames[group] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return alias.isEmpty ? "盲充模式\(group)" : alias
    }

    /// 当前模式（实时帧 chargingModeRead）
    private var currentChargeMode: Int? {
        hasData ? rt?.values["chargingModeRead"].map(Int.init) : nil
    }

    /// 电源模式（工作模式 1）：官方开/关输出走 openOutput/closeOutput（9 级），
    /// 充电/盲充/通讯模式走 openCharging/closeCharging（1 级）。
    private var isPowerMode: Bool { currentChargeMode == 1 }
    private var hasKnownMode: Bool { currentChargeMode.map { (1...8).contains($0) } ?? false }

    /// 开关已经开启时，即便等待 BMS 或还没有输出电流，也应允许关闭。
    private var outputActive: Bool {
        guard hasData, let rt else { return false }
        return isPowerMode ? (rt.powerOutputEnabled || charging) : (rt.chargingEnabled || charging)
    }

    private var mainStartAction: ChargerControlAction { isPowerMode ? .openOutput : .openCharging }
    private var mainStopAction: ChargerControlAction { isPowerMode ? .closeOutput : .closeCharging }

    // MARK: 定时充电（func51 setDelayChargerTime，寄存器 0x24，分钟）

    /// 定时剩余分钟（实时帧 delayChargerTime）
    private var delayChargeMinutes: Int? {
        hasData ? rt?.value("delayChargerTime").map { Int($0) } : nil
    }
    private var delayChargeActive: Bool { (delayChargeMinutes ?? 0) > 0 }
    private var delayChargeTrailing: String {
        if let m = delayChargeMinutes, m > 0 { return "剩余 \(m) 分钟" }
        return "未设置"
    }

    /// 定时充电 sheet：输入分钟数（0=取消定时），官方同款 gate=待机态设置
    private var delayChargeSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("设置延时分钟后自动开始充电；0 或点「取消定时」清除当前定时。")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondary)
                HStack(spacing: 8) {
                    TextField("分钟", text: $delayChargeText)
                        .keyboardType(.numberPad)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .multilineTextAlignment(.center)
                        .frame(height: 52)
                        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    Text("分钟")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                }
                HStack(spacing: 8) {
                    ForEach([30, 60, 120, 240], id: \.self) { m in
                        Button("\(m) 分钟") {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            delayChargeText = String(m)
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .foregroundStyle(Theme.brand)
                        .background(Theme.brand.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(PressableStyle(scale: 0.94, brightness: 0))
                }
                if let m = delayChargeMinutes, m > 0 {
                    Text("当前定时：\(m) 分钟后开始")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.green)
                }
                Button {
                    submitDelayCharge(Int(delayChargeText) ?? -1)
                } label: {
                    Text(delaySubmitting ? "正在应用…" : "应用")
                        .font(.system(size: 15, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .foregroundStyle(.white)
                        .background(Theme.brand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                .disabled(delaySubmitting || !connected || (Int(delayChargeText) ?? -1) <= 0 || (Int(delayChargeText) ?? 0) > 65535)
            }
            .padding(16)
            .safeAreaInset(edge: .bottom) {
                if let delayError {
                    Text(delayError)
                        .font(.subheadline)
                        .foregroundStyle(Theme.red)
                        .padding()
                }
            }
            .navigationTitle("定时充电")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("关闭") { showDelayCharge = false }.disabled(delaySubmitting) }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("取消定时", role: .destructive) { submitDelayCharge(0) }
                        .disabled(!connected || delaySubmitting)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(delaySubmitting)
        .onAppear { delayError = nil }
    }

    private func submitDelayCharge(_ minutes: Int) {
        guard connected, minutes >= 0 else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        guard !delaySubmitting else { return }
        delaySubmitting = true
        delayError = nil
        Task {
            let success = await store.performControl(.setDelayChargerTime, rawValue: UInt64(minutes))
            delaySubmitting = false
            if success {
                showDelayCharge = false
            } else {
                delayError = store.controlToast ?? "无法确认定时设置，请重试"
            }
        }
    }

    /// 充电模式入口行（快捷控制列表内）：显示当前模式，点击弹「模式切换」sheet（仿官方）
    private func openModePicker() {
        pendingBlindGroup = nil
        pendingCommChannel = nil
        pendingProtocol = nil
        modeError = nil
        modeSheetDetent = .medium
        switch currentChargeMode ?? 0 {
        case 1: pendingModeKind = 1
        case 2, 3, 4:
            pendingModeKind = 2
            pendingBlindGroup = (currentChargeMode ?? 2) - 1
        case 5:
            pendingModeKind = 3
        case 6:
            pendingModeKind = 4
            pendingCommChannel = 1
            pendingProtocol = selectedCommProtocol(1)
        case 7:
            let protocolValue = selectedCommProtocol(0)
            pendingModeKind = protocolValue == 2 ? 3 : 4
            pendingCommChannel = 0
            pendingProtocol = protocolValue
        case 8:
            pendingModeKind = 4
            pendingCommChannel = 2
            pendingProtocol = selectedCommProtocol(2)
        default: pendingModeKind = nil
        }
        showModeSwitch = true
    }

    private var chargingModeRow: some View {
        Button {
            openModePicker()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "flowchart.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Theme.indigo, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("充电模式")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.label)
                    Text("切换工作模式，成功后自动回读")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiary)
                }
                Spacer(minLength: 8)
                if let mode = currentChargeMode {
                    Text(chargeModeName(mode))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.indigo)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .opacity(connected ? 1 : 0.5)
        }
        .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
        .disabled(!connected)
        .accessibilityLabel("充电模式 \(currentChargeMode.map { chargeModeName($0) } ?? "未读取")")
    }

    /// 工作模式：电源、盲充、通讯。
    private var modeSwitchSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
                        modeKindCard(1, title: "电源模式", icon: "bolt.fill",
                                     subtitle: "电源参数生效")
                        modeKindCard(2, title: "盲充模式", icon: "battery.100.bolt",
                                     subtitle: "对应盲充组参数生效")
                        modeKindCard(3, title: "蓝牙单体", icon: "ant.fill",
                                     subtitle: "连接 BMS 保护板充电")
                        modeKindCard(4, title: "通讯模式", icon: "antenna.radiowaves.left.and.right",
                                     subtitle: "选协议充电")
                    }

                    if pendingModeKind == 2 {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("选择盲充组")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.label)
                            HStack(spacing: 8) {
                                ForEach(1..<4, id: \.self) { group in
                                    subOptionCard(label: blindGroupLabel(group),
                                                  selected: pendingBlindGroup == group,
                                                  isCurrent: currentChargeMode == group + 1) {
                                        pendingBlindGroup = group
                                    }
                                }
                            }
                        }
                        .transition(.opacity)
                    }

                    if pendingModeKind == 4 {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("选择通讯通道")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.label)
                            HStack(spacing: 8) {
                                ForEach(commChannels, id: \.1) { item in
                                    subOptionCard(label: item.0,
                                                  selected: pendingCommChannel == item.1,
                                                  isCurrent: currentChargeMode == [7, 6, 8][item.1]) {
                                        pendingCommChannel = item.1
                                        pendingProtocol = selectedCommProtocol(item.1)
                                    }
                                }
                            }
                            if let channel = pendingCommChannel {
                                Text("选择协议")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Theme.label)
                                    .padding(.top, 4)
                                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
                                    ForEach(commProtocolOptions(channel), id: \.value) { option in
                                        subOptionCard(label: option.label,
                                                      selected: pendingProtocol == option.value,
                                                      isCurrent: commProtocolValue(channel) == option.value) {
                                            pendingProtocol = option.value
                                        }
                                    }
                                }
                            }
                        }
                        .transition(.opacity)
                    }

                    if let mode = currentChargeMode {
                        Text("当前运行：\(chargeModeName(mode))")
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondary)
                    }
                    if let configured = store.systemSettings?.value("workingMode"), Int(configured) != currentChargeMode {
                        Text("设备设定：\(chargeModeName(Int(configured)))")
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondary)
                    }
                    if !connected {
                        Label("充电机未连接", systemImage: "bolt.slash")
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondary)
                    }
                    if connected, auth < 5 {
                        Label("切换模式需要 5 级权限", systemImage: "lock.shield")
                            .font(.subheadline)
                            .foregroundStyle(Theme.label)
                    }
                    if let modeError {
                        Label(modeError, systemImage: "exclamationmark.circle")
                            .font(.subheadline)
                            .foregroundStyle(Theme.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if modeSubmitting {
                        ProgressView(store.pendingCommandName ?? "正在确认工作模式…")
                    }
                    Text(modeSheetHint)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
                .disabled(modeSubmitting)
            }
            .onAppear {
                // 打开模式切换时刷新盲充组别名 + 系统参数（workingMode 回读）
                Task {
                    await store.refreshAlias()
                    await store.readSettings(blocks: [.system])
                }
            }
            .onChange(of: store.systemSettings?.updatedAt) { _, _ in
                if let channel = pendingCommChannel, pendingProtocol == nil, !modeSubmitting {
                    pendingProtocol = selectedCommProtocol(channel)
                }
            }
            .navigationTitle("模式切换")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { showModeSwitch = false }
                        .disabled(modeSubmitting)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if auth < 5 {
                        Button("解锁") {
                            passwordLevel = 5
                            passwordText = ""
                            unlockFromMode = true
                            showModeSwitch = false
                        }
                        .disabled(!connected || modeSubmitting)
                    } else {
                        Button("确定") { confirmModeSwitch() }
                            .fontWeight(.semibold)
                            .disabled(!connected || modeSubmitting || !modeSelectionReady)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large], selection: $modeSheetDetent)
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(modeSubmitting)
    }

    /// 工作模式选项
    private func modeKindCard(_ kind: Int, title: String, icon: String, subtitle: String) -> some View {
        let selected = pendingModeKind == kind
        let isCurrent = currentChargeMode.map { m in
            switch kind {
            case 1: return m == 1
            case 2: return m >= 2 && m <= 4
            case 3: return m == 5 || (m == 7 && commProtocolValue(0) == 2)
            case 4: return (6...8).contains(m) && !(m == 7 && commProtocolValue(0) == 2)
            default: return false
            }
        } ?? false
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.easeOut(duration: 0.18)) { pendingModeKind = kind }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(selected ? Theme.indigo : Theme.secondary)
                    Spacer(minLength: 0)
                    if isCurrent {
                        Text("当前")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                }
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(selected ? Theme.indigo : Theme.label)
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Theme.indigo.opacity(0.08) : Theme.surfaceAlt,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(selected ? Theme.indigo : .clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
        .accessibilityLabel("工作模式 \(title)")
    }

    /// 子选项卡（盲充组 / 通讯通道 / 协议）
    private func subOptionCard(label: String, selected: Bool, isCurrent: Bool,
                               action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            VStack(spacing: 2) {
                Text(label)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if isCurrent {
                    Text("当前")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.green)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: isCurrent ? 48 : 42)
            .foregroundStyle(selected ? Theme.indigo : Theme.label)
            .background(selected ? Theme.indigo.opacity(0.08) : Theme.surfaceAlt,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(selected ? Theme.indigo : .clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.95, brightness: 0))
        .accessibilityLabel(label)
    }

    /// 盲充组显示名（设备别名优先，官方 aliasName1-3）
    private func blindGroupLabel(_ group: Int) -> String {
        blindModeName(group)
    }

    private var commChannels: [(String, Int)] {
        if isCHZNA0CB, currentChargeMode != 8 { return [("蓝牙", 0), ("CAN", 1)] }
        return [("蓝牙", 0), ("CAN", 1), ("485", 2)]
    }

    /// 当前通道协议值（0=蓝牙 debugParameter / 1=CAN reserved20 / 2=485 reserved21）
    private func commProtocolValue(_ channel: Int) -> Int? {
        guard let settings = store.systemSettings else { return nil }
        let key = ["debugParameter", "reserved20", "reserved21"][channel]
        return settings.value(key).map(Int.init)
    }

    private func selectedCommProtocol(_ channel: Int) -> Int? {
        guard let value = commProtocolValue(channel),
              commProtocolOptions(channel).contains(where: { $0.value == value }) else { return nil }
        return value
    }

    /// 通讯协议选项（官方 protocolList 实锤）：1=蚂蚁 2=蚂蚁单体 3=Samet(仅CAN) 10=定制协议
    private func commProtocolOptions(_ channel: Int) -> [(value: Int, label: String)] {
        var list: [(value: Int, label: String)] = [(1, "蚂蚁"), (2, "蚂蚁（单体）")]
        if channel == 1 { list.append((3, "Samet")) }
        list.append((10, "定制协议"))
        return list
    }

    /// sheet 内动态说明
    private var modeSheetHint: String {
        switch pendingModeKind {
        case 3: return "蓝牙单体：连接支持蚂蚁单体协议的保护板。"
        case 1: return "电源模式：电源参数内参数生效，按电源模式设定的电压/电流工作。"
        case 2:
            if let group = pendingBlindGroup {
                return "盲充模式：充电时「\(blindGroupLabel(group))」组参数生效，无协议按设定参数充电。"
            }
            return "盲充模式：选择充电时生效的盲充参数组。"
        case 4:
            if let channel = pendingCommChannel, let proto = pendingProtocol {
                let channelName = ["蓝牙", "CAN", "485"][channel]
                let protoName = commProtocolOptions(channel).first { $0.value == proto }?.label ?? "协议\(proto)"
                return "通讯模式：经\(channelName)连接，按「\(protoName)」协议充电。"
            }
            return "通讯模式：选择通讯通道与协议，设备按协议与电池通讯充电。"
        default: return "请选择工作模式。"
        }
    }

    /// 确定按钮可用性
    private var modeSelectionReady: Bool {
        switch pendingModeKind {
        case 1, 3: return true
        case 2: return pendingBlindGroup != nil
        case 4: return pendingCommChannel != nil && pendingProtocol != nil
        default: return false
        }
    }

    private func confirmModeSwitch() {
        guard connected, auth >= 5, !modeSubmitting else { return }
        let mode: Int
        var protocolSetting: (ChargerRegDef, Int)?
        switch pendingModeKind {
        case 1: mode = 1
        case 2:
            guard let group = pendingBlindGroup else { return }
            mode = group + 1
        case 3:
            // 蓝牙单体卡片是蓝牙通讯＋蚂蚁单体协议的快捷选项。
            mode = 7
            protocolSetting = (ChargerRealtimeTable.debugParameterDef, 2)
        case 4:
            guard let channel = pendingCommChannel, let value = pendingProtocol,
                  commProtocolOptions(channel).contains(where: { $0.value == value }) else { return }
            mode = [7, 6, 8][channel]
            let def = [ChargerRealtimeTable.debugParameterDef,
                       ChargerRealtimeTable.reserved20Def,
                       ChargerRealtimeTable.reserved21Def][channel]
            protocolSetting = (def, value)
        default:
            return
        }
        modeSubmitting = true
        modeError = nil
        Task {
            let success = await store.setWorkingMode(mode, protocolSetting: protocolSetting)
            modeSubmitting = false
            if success {
                showModeSwitch = false
            } else {
                modeError = store.controlToast ?? "无法确认模式切换，请重试"
            }
        }
    }

    /// 次级控制磁贴：图标底座 + 名称，直接下发由设备裁决
    private func compactControlTile(_ action: ChargerControlAction, icon: String, color: Color,
                                    trigger handler: ((ChargerControlAction) -> Void)? = nil) -> some View {
        return Button {
            if let handler { handler(action) } else { trigger(action) }
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(color.opacity(0.13))
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(color)
                }
                .frame(width: 36, height: 36)
                Text(action.title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .opacity(connected ? 1 : 0.5)
        }
        .buttonStyle(PressableStyle(scale: 0.95, brightness: 0))
        .disabled(!connected)
    }

    /// 电源模式：直接输入电压/电流下发（func 51 22/23）。设备侧自行校验权限，拒绝回错误码 toast。
    private var powerModeRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "bolt.horizontal.circle")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.indigo)
                Text("电源模式")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.label)
                Spacer(minLength: 6)
            }
            HStack(spacing: 8) {
                TextField("电压 V", text: $powerModeVoltage)
                    .keyboardType(.decimalPad)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .multilineTextAlignment(.center)
                    .frame(height: 40)
                    .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                TextField("电流 A", text: $powerModeCurrent)
                    .keyboardType(.decimalPad)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .multilineTextAlignment(.center)
                    .frame(height: 40)
                    .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Button {
                    applyPowerMode()
                } label: {
                    Label("应用", systemImage: "paperplane.fill")
                        .font(.system(size: 13, weight: .bold))
                        .padding(.horizontal, 14)
                        .frame(height: 40)
                        .foregroundStyle(.white)
                        .background(
                            (!connected || (powerModeVoltage.isEmpty && powerModeCurrent.isEmpty))
                                ? Theme.secondary.opacity(0.5) : Theme.indigo,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                }
                .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                .disabled(!connected || store.pendingCommandName != nil || (powerModeVoltage.isEmpty && powerModeCurrent.isEmpty))
            }
            if let powerModeInputError {
                Text(powerModeInputError)
                    .font(.footnote)
                    .foregroundStyle(Theme.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("电压和电流可单独调整。")
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiary)
        }
        .padding(.top, 4)
        .onAppear {
            if powerModeVoltage.isEmpty, let v = rt?.value("currentSetVol"), v > 0 {
                powerModeVoltage = trimNumber(v)
            }
            if powerModeCurrent.isEmpty, let c = rt?.value("currentSetCurrent"), c > 0 {
                powerModeCurrent = trimNumber(c)
            }
        }
    }

    private func applyPowerMode() {
        guard connected, store.pendingCommandName == nil else { return }
        guard auth >= ChargerControlAction.setVoltage.requiredLevel else {
            passwordLevel = ChargerControlAction.setVoltage.requiredLevel
            passwordText = ""
            showPassword = true
            return
        }
        dismissKeyboard()
        let voltageText = powerModeVoltage.trimmingCharacters(in: .whitespaces)
        let currentText = powerModeCurrent.trimmingCharacters(in: .whitespaces)
        let voltage = Double(voltageText)
        let current = Double(currentText)
        guard voltageText.isEmpty || voltage?.isFinite == true,
              currentText.isEmpty || current?.isFinite == true else {
            powerModeInputError = "请输入有效的电压或电流数值"
            return
        }
        powerModeInputError = nil
        Task {
            let success = await store.setPowerOutput(voltage: voltage, current: current)
            if !success {
                powerModeInputError = store.controlToast
            }
        }
    }

    /// 概览页主控胶囊：一个按钮随状态切换「开始/停止」（电源模式 = 开始/停止输出，其余 = 开始/停止充电）。
    private var chargingActionPill: some View {
        let active = outputActive
        let needsRefresh = connected && (!hasKnownMode || store.realtimeStale)
        let enabled = connected
        let busy = store.pendingCommandName != nil
        let power = isPowerMode
        let isStopAction = active && !needsRefresh
        let accentColors: [Color] = isStopAction
            ? [Color(hex: 0xFF9F43), Color(hex: 0xF25A2D)]
            : [Color(hex: 0x34C759), Color(hex: 0x1C9B47)]
        let action = active ? mainStopAction : mainStartAction
        let title: String = {
            if busy { return "正在处理…" }
            if needsRefresh { return "刷新设备状态" }
            if active { return power ? "停止输出" : "停止充电" }
            return power ? "开始输出" : "开始充电"
        }()
        let subtitle: String = {
            if !connected { return "设备未连接" }
            if needsRefresh && !busy { return "读取当前模式和充电开关状态" }
            if busy { return store.pendingCommandName ?? "等待设备应答…" }
            if auth < action.requiredLevel { return "需 \(action.requiredLevel) 级权限 · 解锁" }
            if active {
                if power {
                    return String(format: "电源模式 · 输出 %.1f V / %.2f A",
                                  rt?.outputVoltage ?? 0, rt?.outputCurrent ?? 0)
                }
                if !charging { return "充电开关已开启，等待充电" }
                let watts = Int(rt?.power ?? 0)
                if let minutes = rt?.value("chargeTimeRead"), minutes > 0 {
                    return "充电中 · \(watts) W · 剩余 \(formatRemain(minutes))"
                }
                return "充电中 · 当前输出 \(watts) W"
            }
            if power {
                return "电源模式 · 点击开启直流输出"
            }
            return hasData ? "待机中 · 点击启动电流输出" : "等待设备读数"
        }()

        return Button {
            if needsRefresh {
                Task { await store.refreshRealtime() }
            } else {
                trigger(action)
            }
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    if charging && isStopAction && enabled && !busy && !reduceMotion {
                        ChargingPulseRing()
                    }
                    Image(systemName: needsRefresh ? "arrow.clockwise" : (active ? "stop.fill" : "play.fill"))
                        .font(.system(size: 16, weight: .heavy))
                        .foregroundStyle(enabled ? Color.white : Theme.secondary)
                        .offset(x: !active && !needsRefresh ? 1 : 0)
                        .frame(width: 42, height: 42)
                        .background(enabled ? Color.white.opacity(0.22) : Theme.surfaceAlt, in: Circle())
                }
                .frame(width: 42, height: 42)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(enabled ? Color.white : Theme.secondary)
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(enabled ? Color.white.opacity(0.92) : Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 6)

                if busy {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(enabled ? Color.white : Theme.secondary)
                        .scaleEffect(0.85)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(enabled ? Color.white : Theme.secondary)
                }
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .frame(minHeight: 68)
            .background {
                Capsule()
                    .fill(enabled
                          ? AnyShapeStyle(LinearGradient(colors: accentColors, startPoint: .topLeading, endPoint: .bottomTrailing))
                          : AnyShapeStyle(Theme.surfaceAlt))
            }
            .overlay {
                Capsule().strokeBorder(Color.white.opacity(enabled ? 0.18 : 0), lineWidth: 1)
            }
            .shadow(color: enabled ? accentColors[1].opacity(0.34) : .clear, radius: 14, y: 7)
        }
        .buttonStyle(PressableStyle(scale: 0.97, brightness: 0.04))
        .disabled(!enabled || busy)
        .animation(reduceMotion ? nil : Motion.spring, value: isStopAction)
        .animation(reduceMotion ? nil : Motion.quick, value: enabled)
        .animation(reduceMotion ? nil : Motion.quick, value: busy)
        .accessibilityLabel(title)
        .accessibilityHint(subtitle)
    }

    private struct ChargingPulseRing: View {
        @State private var expanded = false

        var body: some View {
            Circle()
                .strokeBorder(.white.opacity(expanded ? 0 : 0.55), lineWidth: 2)
                .frame(width: 42, height: 42)
                .scaleEffect(expanded ? 1.35 : 1)
                .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: expanded)
                .onAppear { expanded = true }
                .accessibilityHidden(true)
        }
    }

    // MARK: - 数值编辑器（点仪表数值 → 写对应寄存器）

    /// 仪表可编辑目标：func 22 写 powerParams 寄存器；电压/电流另有 func 51 电源模式指令（5 级）
    private enum ValueEditTarget: String, Identifiable {
        case voltage
        case currentLimit
        case powerLimit

        var id: String { rawValue }

        var title: String {
            switch self {
            case .voltage: return "输出电压"
            case .currentLimit: return "输出限流"
            case .powerLimit: return "输出限功率"
            }
        }

        var unit: String {
            switch self {
            case .voltage: return "V"
            case .currentLimit: return "A"
            case .powerLimit: return "W"
            }
        }

        var icon: String {
            switch self {
            case .voltage: return "bolt.fill"
            case .currentLimit: return "arrow.up.circle"
            case .powerLimit: return "gauge.medium"
            }
        }

        /// powerParams 里的寄存器 key
        var defKey: String {
            switch self {
            case .voltage: return "outputVoltage"
            case .currentLimit: return "outputCurrentLimit"
            case .powerLimit: return "outputPowerLimit"
            }
        }

        /// 电压/电流可改走 func 51 电源模式指令（5 级权限），功率只能写参数（9 级）
        var supportsFunc51: Bool { self == .voltage || self == .currentLimit }
    }

    /// 参数写入：本地不再拦截权限，设备侧校验并回错误码
    private var canWriteParams: Bool { connected }
    private var canUseFunc51: Bool { connected }

    private func valueEditorSheet(_ target: ValueEditTarget) -> some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                AppleCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 10) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Theme.brand.opacity(0.12))
                                Image(systemName: target.icon)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Theme.brand)
                            }
                            .frame(width: 36, height: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(target.title)
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(Theme.label)
                                Text("func 22 寄存器写入 · 设备侧校验权限")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.tertiary)
                            }
                            Spacer(minLength: 0)
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("当前")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.tertiary)
                                Text(currentEditorValue(target))
                                    .font(.system(size: 15, weight: .bold, design: .rounded))
                                    .foregroundStyle(Theme.label)
                                    .monospacedDigit()
                            }
                        }

                        HStack(spacing: 8) {
                            TextField("0.0", text: $editorText)
                                .font(.system(size: 22, weight: .semibold, design: .rounded))
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.center)
                                .padding(.vertical, 10)
                                .background(
                                    Theme.surfaceAlt,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                            Text(target.unit)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Theme.secondary)
                        }

                        Button {
                            writeEditorValue(target, viaFunc51: false)
                        } label: {
                            Label("写入\(target.title)", systemImage: "paperplane.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .foregroundStyle(.white)
                                .background(
                                    Theme.brand,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                        }
                        .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                        .disabled(!canWriteParams || editorText.isEmpty)

                        if target.supportsFunc51 {
                            Button {
                                writeEditorValue(target, viaFunc51: true)
                            } label: {
                                Label(target == .voltage ? "改用电源模式应用电压" : "改用电源模式应用电流",
                                      systemImage: "bolt.horizontal.circle")
                                    .font(.system(size: 14, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .foregroundStyle(Theme.indigo)
                                    .background(
                                        Theme.indigo.opacity(0.12),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                            }
                            .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                            .disabled(!canUseFunc51 || editorText.isEmpty)
                        }

                        if let status = editorStatus {
                            Text(status)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(editorWaiting
                                                 ? Theme.secondary
                                                 : (status.contains("成功") || status.contains("已执行") || status.contains("已写入并核对") ? Theme.green : Theme.red))
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Text("写成功后自动关闭并回读；超范围或权限不足会被设备拒绝。")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.tertiary)
                    }
                }

                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .background(Theme.groupedBackground)
            .navigationTitle("设置\(target.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { valueEditor = nil }.disabled(editorWaiting)
                }
            }
        }
        .presentationDetents([.medium])
        .onAppear {
            // 预填当前参数值；参数块没读过时自动拉一次
            if editorText.isEmpty {
                if let v = store.powerSettings?.values[target.defKey] {
                    editorText = trimNumber(v)
                } else if target == .powerLimit, let set = rt?.setPower, set > 0 {
                    editorText = "\(Int(set))"
                }
            }
            if store.powerSettings == nil {
                Task { await store.readSettings(blocks: [.power]) }
            }
        }
        .onReceive(store.$writeEchoNote) { note in
            // 0x42 回显=设备已受理，先于状态帧到达时更新等待文案
            guard editorWaiting, let note else { return }
            editorStatus = "\(note)，等待状态帧…"
        }
        .interactiveDismissDisabled(editorWaiting)
    }

    /// 编辑器右上角显示的当前设备值：参数块优先，功率回落实时设定功率
    private func currentEditorValue(_ target: ValueEditTarget) -> String {
        if let v = store.powerSettings?.values[target.defKey] {
            return trimNumber(v) + " \(target.unit)"
        }
        if target == .powerLimit, let set = rt?.setPower, set > 0 {
            return "\(Int(set)) W"
        }
        return "--"
    }

    /// 编辑器写入：func 22 写寄存器，或电压/电流改走 func 51 电源模式指令。
    /// 不立即关 sheet：等待设备 ack（store.controlToast）回填状态，成功后自动关闭。
    private func writeEditorValue(_ target: ValueEditTarget, viaFunc51: Bool) {
        guard !editorWaiting else { return }
        dismissKeyboard()
        let trimmed = editorText.trimmingCharacters(in: .whitespaces)
        guard let value = Double(trimmed) else { return }
        editorWaiting = true
        editorStatus = "已下发，等待设备应答…"
        Task {
            let success: Bool
            if viaFunc51 {
                switch target {
                case .voltage:
                    success = await store.setPowerOutput(voltage: value, current: nil)
                case .currentLimit:
                    success = await store.setPowerOutput(voltage: nil, current: value)
                case .powerLimit:
                    success = false
                }
            } else if let def = ChargerRealtimeTable.powerParams.first(where: { $0.key == target.defKey }) {
                success = await store.writeParameter(def, value: value, name: target.title)
            } else {
                success = false
            }
            editorWaiting = false
            editorStatus = store.controlToast ?? "设备未确认设置"
            if success {
                valueEditor = nil
                editorStatus = nil
            }
        }
    }

    /// 收起键盘（写入后键盘常驻问题）
    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    // MARK: - 更多操作弹窗

    private var moreControlsSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    AppleCard(padding: 14) {
                        quickControlRow(icon: "wrench.and.screwdriver", iconColor: Theme.indigo, title: "设备维护",
                                        subtitle: "设备信息、保护计数、蓝牙、校准与备份", chevron: true, enabled: true) {
                            showService = true
                        }
                    }
                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 12) {
                            sectionHeader(icon: "slider.horizontal.3", title: "常用操作", tint: Theme.brand)
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 10) {
                                compactControlTile(.activeBs, icon: "battery.100.bolt", color: Theme.brand, trigger: sheetTrigger)
                                compactControlTile(.faultClear, icon: "wand.and.stars", color: Theme.teal, trigger: sheetTrigger)
                                compactControlTile(.saveApplication, icon: "tray.and.arrow.down.fill", color: Theme.indigo, trigger: sheetTrigger)
                                compactControlTile(.checkSelf, icon: "stethoscope", color: Theme.brand, trigger: sheetTrigger)
                                compactControlTile(.backupManufacturerParameters, icon: "externaldrive.badge.timemachine", color: Theme.indigo, trigger: sheetTrigger)
                            }
                        }
                    }
                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 12) {
                            sectionHeader(icon: "exclamationmark.shield", title: "危险操作", tint: Theme.red)
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 10) {
                                compactControlTile(.restartPower, icon: "arrow.clockwise", color: Theme.red, trigger: sheetTrigger)
                                compactControlTile(.restoreFactorySettings, icon: "arrow.uturn.backward", color: Theme.red, trigger: sheetTrigger)
                                compactControlTile(.restoreManufacturerParameters, icon: "factory", color: Theme.red, trigger: sheetTrigger)
                                compactControlTile(.clearSystemLog, icon: "doc.badge.clock", color: Theme.orange, trigger: sheetTrigger)
                            }
                            Text("危险操作（重启/恢复出厂/恢复厂家参数/清日志）会先二次确认。")
                                .font(Theme.caption)
                                .foregroundStyle(Theme.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("更多操作")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showMoreControls = false } }
            }
            .alert(
                "确认执行",
                isPresented: Binding(get: { confirmSheetAction != nil }, set: { if !$0 { confirmSheetAction = nil } }),
                presenting: confirmSheetAction
            ) { action in
                Button(action.title, role: .destructive) {
                    Task { await store.performControl(action) }
                    confirmSheetAction = nil
                    showMoreControls = false
                }
                Button("取消", role: .cancel) { confirmSheetAction = nil }
            } message: { action in
                Text("确认后立即执行\(action.title)。")
            }
        }
        .presentationDetents([.medium, .large])
        .sheet(isPresented: $showService) {
            ChargerServiceView(store: store) { level in
                passwordLevel = level
                passwordText = ""
                showServiceUnlock = true
            }
            .sheet(isPresented: $showServiceUnlock) {
                passwordSheet { showServiceUnlock = false }
            }
        }
    }

    /// sheet 内触发：危险操作走 sheet 内确认弹窗，普通操作直接执行
    private func sheetTrigger(_ action: ChargerControlAction) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if action.destructive {
            confirmSheetAction = action
        } else {
            Task { await store.performControl(action) }
        }
    }

    private func trigger(_ action: ChargerControlAction) {
        guard connected, store.pendingCommandName == nil else { return }
        if auth < action.requiredLevel {
            passwordLevel = action.requiredLevel
            passwordText = ""
            showPassword = true
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if action == .openCharging, delayChargeActive {
            confirmStartWithDelay = true
        } else if action.destructive {
            confirmAction = action
        } else {
            Task { await store.performControl(action) }
        }
    }

    // MARK: - 运行监控（温度 + 输入侧合并卡）

    private var monitorCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                // 温度组
                sectionHeader(icon: "thermometer.medium", title: "温度", tint: Theme.orange) {
                    if let hottest = hottestTemperature {
                        outlineBadge("最高 \(String(format: "%.0f", hottest))℃",
                                     color: hottest > 60 ? Theme.red : Theme.orange)
                    }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 10) {
                    microStat(tempValue("ambientTemperatureRead"), "环境", tint: tempTint("ambientTemperatureRead"))
                    microStat(tempValue("shellTemperatureRead"), "外壳", tint: tempTint("shellTemperatureRead"))
                    microStat(tempValue("transformerTemperatureRead"), "变压器", tint: tempTint("transformerTemperatureRead"))
                    microStat(tempValue("llcmosTemperatureRead"), "LLC MOS", tint: tempTint("llcmosTemperatureRead"))
                    microStat(tempValue("pfcmosTemperatureRead"), "PFC MOS", tint: tempTint("pfcmosTemperatureRead"))
                    microStat(tempValue("rectifierBridgeTemperatureRead"), "整流桥", tint: tempTint("rectifierBridgeTemperatureRead"))
                    if hasBMSData {
                        microStat(tempValue("batteryTemperatureRead"), "电池", tint: tempTint("batteryTemperatureRead"))
                    }
                }

                Divider()

                // 输入侧组（3 列整齐排满）
                sectionHeader(icon: "powerplug", title: "输入侧", tint: Theme.orange)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 10) {
                    microStat(realtimeNumber("inputVoltageRead", format: "%.1f"), "输入电压 V")
                    microStat(realtimeNumber("inputCurrentRead", format: "%.2f"), "输入电流 A")
                    microStat(realtimeNumber("inputPowerRead", format: "%.0f"), "输入功率 W")
                    microStat(realtimeNumber("inputFrequencyRead", format: "%.1f"), "频率 Hz")
                    microStat(realtimeNumber("powerFactorRead", format: "%.2f"), "功率因素")
                    microStat(realtimeNumber("busVoltageRead", format: "%.1f"), "母线电压 V")
                    microStat(realtimeNumber("workingEfficiencyRead", format: "%.0f"), "效率 %")
                    microStat(realtimeNumber("fanSpeedRead", format: "%.0f"), "风扇 RPM")
                    microStat(realtimeNumber("llcFrequencyRead", format: "%.1f"), "LLC kHz")
                }
            }
        }
    }

    private func realtimeNumber(_ key: String, format: String) -> String {
        guard hasData, let value = rt?.value(key) else { return "—" }
        return String(format: format, value)
    }

    /// 温度值文本（含 ℃；-40 = 官方无效哨兵（传感器未接），显示 "--"）
    private func tempValue(_ key: String) -> String {
        guard hasData, let v = rt?.value(key), v > -40 else { return "--" }
        return String(format: "%.0f", v)
    }

    /// 温度色：>60 红、>45 橙、否则正文色
    private func tempTint(_ key: String) -> Color {
        guard hasData, let v = rt?.value(key), v > -40 else { return Theme.tertiary }
        if v > 60 { return Theme.red }
        if v > 45 { return Theme.orange }
        return Theme.label
    }

    /// 微数据格：数值上、标签下，无底纹无图标（紧凑监控数据统一用）
    private func microStat(_ value: String, _ label: String, tint: Color = Theme.label) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(tint)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(Theme.tertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }

    /// 已解析温度中的最大值（无效哨兵 -40 不参与，用于标题右侧徽章）
    private var hottestTemperature: Double? {
        guard hasData else { return nil }
        var keys = ["ambientTemperatureRead", "shellTemperatureRead", "transformerTemperatureRead",
                    "llcmosTemperatureRead", "pfcmosTemperatureRead", "rectifierBridgeTemperatureRead",
                    "batteryTemperatureRead"]
        if !hasBMSData { keys.removeAll { $0 == "batteryTemperatureRead" } }
        let values = keys.compactMap { rt?.value($0) }.filter { $0 > -40 }
        return values.max()
    }

    private var liveDataEntry: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(icon: "list.bullet.rectangle", title: "实时数据", tint: Theme.brand) {
                    Button("全部数据") { showLiveData = true }
                }
                if let updatedAt = store.lastRealtimeAt, connected {
                    Text("最近回包 \(updatedAt.formatted(date: .omitted, time: .standard))")
                        .font(.caption)
                        .foregroundStyle(Theme.secondary)
                }
                if store.realtimeStale {
                    Text("数据显示的是上次读数")
                        .font(.caption)
                        .foregroundStyle(Theme.orange)
                }
            }
        }
    }

    // MARK: - 实时趋势

    private enum TrendMetric: String, CaseIterable, Identifiable {
        case power = "功率"
        case current = "电流"
        case voltage = "电压"

        var id: Self { self }

        var unit: String {
            switch self {
            case .power: return "W"
            case .current: return "A"
            case .voltage: return "V"
            }
        }

        func read(_ sample: ChargerTrendSample) -> Double {
            switch self {
            case .power: return sample.power
            case .current: return sample.current
            case .voltage: return sample.voltage
            }
        }
    }

    private var trendCard: some View {
        let samples = store.trendSamples
        return AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader(icon: "waveform.path.ecg", title: "输出趋势", tint: Theme.brand) {
                    if !samples.isEmpty {
                        ShareLink(item: trendExport(samples), subject: Text("蚂蚁充电机输出趋势")) {
                            Image(systemName: "square.and.arrow.up")
                                .accessibilityLabel("导出输出趋势")
                        }
                    }
                }
                Picker("曲线指标", selection: $trendMetric) {
                    ForEach(TrendMetric.allCases) { metric in
                        Text(metric.rawValue).tag(metric)
                    }
                }
                .pickerStyle(.segmented)
                if samples.count > 1 {
                    trendChart(samples, metric: trendMetric)
                } else {
                    Text(!connected ? "连接充电机后采集数据" :
                        (store.isPolling ? "等待更多采样" : "实时刷新已暂停"))
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity, minHeight: 70)
                }
            }
        }
    }

    private func trendChart(_ samples: [ChargerTrendSample], metric: TrendMetric) -> some View {
        let values = samples.map { metric.read($0) }
        let minimum = values.min() ?? 0
        let maximum = values.max() ?? 0
        let padding = max((maximum - minimum) * 0.1, metric == .power ? 1 : 0.1)
        let lower = minimum - padding
        let upper = maximum + padding
        let start = samples.first?.timestamp ?? Date()
        let end = samples.last?.timestamp ?? start
        let duration = max(end.timeIntervalSince(start), 0.001)
        let gapLimit = max(4, store.pollInterval * 3)

        return VStack(alignment: .leading, spacing: 6) {
            Text("最新 \(trimNumber(values.last ?? 0)) \(metric.unit) · 最低 \(trimNumber(minimum)) · 最高 \(trimNumber(maximum))")
                .font(.caption)
                .foregroundStyle(Theme.secondary)
            Canvas { context, size in
                var path = Path()
                var previous: Date?
                for sample in samples {
                    let x = size.width * CGFloat(sample.timestamp.timeIntervalSince(start) / duration)
                    let y = size.height * CGFloat((upper - metric.read(sample)) / (upper - lower))
                    let point = CGPoint(x: x, y: y)
                    if let previous, sample.timestamp.timeIntervalSince(previous) <= gapLimit {
                        path.addLine(to: point)
                    } else {
                        path.move(to: point)
                    }
                    previous = sample.timestamp
                }
                context.stroke(path, with: .color(Theme.brand),
                               style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            .padding(.horizontal, 4)
            .frame(height: 120)
            .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel("\(metric.rawValue)随时间变化")
            HStack {
                Text(start.formatted(date: .omitted, time: .standard))
                Spacer()
                Text(end.formatted(date: .omitted, time: .standard))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(Theme.secondary)
        }
    }

    private func trendExport(_ samples: [ChargerTrendSample]) -> String {
        let rows = samples.map { "\($0.timestamp.formatted(.iso8601))\t\($0.power)\t\($0.current)\t\($0.voltage)" }
        return (["时间\t输出功率（W）\t输出电流（A）\t输出电压（V）"] + rows).joined(separator: "\n")
    }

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

    // MARK: - 设备提示

    private var statusCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                sectionHeader(icon: "exclamationmark.circle", title: "充电机提示", tint: Theme.orange)
                let protections = rt?.protectionNames ?? []
                ForEach(protections, id: \.self) { name in
                    flagRow(name, icon: "exclamationmark.triangle", color: Theme.red)
                }
                let prompts = rt?.promptNames ?? []
                ForEach(prompts, id: \.self) { name in
                    flagRow(name, icon: "info.circle", color: Theme.orange)
                }
                if protections.isEmpty, (rt?.protectFlags ?? 0) != 0 {
                    flagRow("检测到保护状态", icon: "exclamationmark.triangle", color: Theme.red)
                }

            }
        }
    }

    private func flagRow(_ name: String, icon: String, color: Color) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(color.opacity(0.16))
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(color)
            }
            .frame(width: 28, height: 28)
            Text(name)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 历史日志

    private var systemLogSheet: some View {
        NavigationStack {
            List {
                Section {
                    Text(store.systemLogStatus).foregroundStyle(Theme.secondary)
                    Button("重新读取") { Task { await store.fetchSystemLogs() } }
                        .disabled(!connected || store.isReadingSystemLogs || store.pendingCommandName != nil)
                    if store.systemLogsCanLoadMore {
                        Button("继续读取") { Task { await store.fetchSystemLogs(append: true) } }
                            .disabled(!connected || store.isReadingSystemLogs || store.pendingCommandName != nil)
                    }
                    if !store.systemLogs.isEmpty {
                        ShareLink(item: systemLogExport, subject: Text("蚂蚁充电机系统日志")) {
                            Label("导出日志", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                Section("系统事件") {
                    ForEach(store.systemLogs) { record in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(record.event).font(.headline)
                            Text("第 \(Int(record.id) + 1) 条 · 运行 \(formatMinutes(Double(record.uptime)))")
                                .font(.caption).foregroundStyle(Theme.secondary)
                            ForEach(Array(record.metrics.enumerated()), id: \.offset) { _, metric in
                                LabeledContent(metric.name, value: "\(trimNumber(metric.value)) \(metric.unit)")
                                    .font(.caption)
                            }
                        }
                    }
                }
            }
            .navigationTitle("系统日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showSystemLogs = false } }
            }
        }
    }

    private var systemLogExport: String {
        let rows = store.systemLogs.map { record in
            let details = record.metrics.map { "\($0.name) \(trimNumber($0.value)) \($0.unit)" }.joined(separator: " / ")
            return "\(Int(record.id) + 1)\t\(record.uptime)\t\(record.event)\t\(details)"
        }
        return (["序号\t运行时间（秒）\t事件\t数据"] + rows).joined(separator: "\n")
    }

    private var historyCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(icon: "clock.arrow.circlepath", title: "历史采样", tint: Theme.indigo) {
                    if store.isReadingHistory { ProgressView().controlSize(.small) }
                }
                Text(store.historyStatus).font(.caption).foregroundStyle(Theme.secondary)
                HStack {
                    Button("重新读取") { Task { await store.fetchHistory() } }
                    if store.historyCanLoadMore {
                        Button(store.historyNeedsRetry ? "重试缺失分包" : "下一页") { Task { await store.fetchHistory(append: true) } }
                    }
                }
                .buttonStyle(.bordered)
                .disabled(!connected || store.isReadingHistory || store.pendingCommandName != nil)
                if !store.historyRecords.isEmpty {
                    ShareLink(item: historyExport, subject: Text("蚂蚁充电机历史采样")) {
                        Label("导出采样", systemImage: "square.and.arrow.up")
                    }
                    LazyVStack(spacing: 6) {
                        ForEach(Array(store.historyRecords.suffix(30).enumerated()), id: \.offset) { _, record in
                            historyRow(record)
                        }
                    }
                    if store.historyRecords.count > 30 {
                        Text("当前显示末尾 30 条，导出包括已读取的全部 \(store.historyRecords.count) 条。")
                            .font(.caption)
                            .foregroundStyle(Theme.secondary)
                    }
                }
            }
        }
    }

    private var historyExport: String {
        let rows = store.historyRecords.map { record in
            switch record {
            case .measure(let inputCurrent, let inputVoltage, let outputVoltage, let outputCurrent):
                return "采样\t\(inputVoltage)\t\(inputCurrent)\t\(outputVoltage)\t\(outputCurrent)\t"
            case .protection(let flags):
                return "保护\t\t\t\t\t\(String(flags, radix: 16)) \(record.protectionNames.joined(separator: "、"))"
            case .stageChange(let chargeStage, let workStatus):
                return "阶段\t\t\t\t\t充电阶段 \(chargeStage)，工作状态 \(workStatus)"
            }
        }
        return (["类型\t输入电压（V）\t输入电流（A）\t输出电压（V）\t输出电流（A）\t状态"] + rows).joined(separator: "\n")
    }

    @ViewBuilder
    private func historyRow(_ record: ChargerHistoryRecord) -> some View {
        switch record {
        case .measure(let inputCurrent, let inputVoltage, let outputVoltage, let outputCurrent):
            HStack(spacing: 10) {
                CircleIconBadge(icon: "waveform.path.ecg", color: Theme.brand, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("测量记录")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.label)
                    Text(String(format: "输入 %.1fV / %.1fA · 输出 %.1fV / %.1fA", inputVoltage, inputCurrent, outputVoltage, outputCurrent))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        case .protection(let flags):
            let names = record.protectionNames
            HStack(spacing: 10) {
                CircleIconBadge(icon: names.isEmpty ? "checkmark.shield.fill" : "exclamationmark.triangle.fill",
                                color: names.isEmpty ? Theme.green : Theme.red, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(names.isEmpty ? "保护记录（无触发位）" : "保护记录")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(names.isEmpty ? Theme.label : Theme.red)
                    Text(names.isEmpty
                         ? String(format: "标志位 0x%016llX", flags)
                         : names.joined(separator: " / "))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        case .stageChange(let chargeStage, let workStatus):
            HStack(spacing: 10) {
                CircleIconBadge(icon: "arrow.triangle.swap", color: Theme.orange, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("阶段变化")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.label)
                    Text("充电阶段 \(chargeStage) · 工作状态 \(workStatus)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    // MARK: - 参数编辑弹窗（电源参数 + 盲充组，func 22 写入）

    @State private var draftPower: [String: String] = [:]
    @State private var draftStages: [Int: [String: String]] = [:]
    @State private var draftProtocol: [String: String] = [:]
    @State private var draftCharge: [String: String] = [:]
    @State private var batchProgress: String?
    @State private var activeStage = 1
    /// 别名编辑草稿（空 = 未修改，显示当前别名占位）
    @State private var aliasDrafts: [Int: String] = [:]
    @State private var aliasSaving = false
    @State private var configSaving = false
    // 充电配置草稿（官方位域 + 复充次数）
    @State private var activeConfigStage = 1
    @State private var configFiveStage = false
    @State private var configAutoCharge = false
    @State private var configRechargeHalf = false
    @State private var configPrevVoltage = false
    @State private var configRechargeCount = 0
    // 辅助计算（官方「帮我计算」同款：电池类型+串数+充电电流 → 五段参数预填）
    @State private var showAuxCalc = false
    @State private var auxTypeIsTernary = false
    @State private var auxCellCount = ""
    @State private var auxCurrent = ""

    private var paramsSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    readParamsCard
                    powerParamsCard
                    chargeConfigCard
                    chargeLimitsCard
                    stageParamsCard
                    protocolParamsCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("充电参数")
            .navigationBarTitleDisplayMode(.inline)
            .onReceive(store.$controlToast) { message in
                if let message { paramsToast = message }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let name = batchProgress ?? store.pendingCommandName {
                    ProgressView(name)
                        .frame(maxWidth: .infinity)
                        .padding(12)
                        .background(Theme.surface)
                } else if let paramsToast {
                    HStack(spacing: 10) {
                        Text(paramsToast)
                            .font(.subheadline)
                            .foregroundStyle(Theme.label)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("关闭") { self.paramsToast = nil }
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .padding(.horizontal, 16)
                    .background(Theme.surface)
                }
            }
            .onAppear {
                paramsToast = nil
                syncChargeConfigDraft()
                autoReadMissingParams()
                // 别名每次进参数页都刷新（小程序改名后同步；不再依赖 aliasNames.isEmpty，避免无别名时反复补拉）
                Task { await store.refreshAlias() }
            }
            .onChange(of: store.stageSettings?.updatedAt) { _ in syncChargeConfigDraft() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("权限 \(auth) 级") {
                        passwordLevel = auth < 5 ? 5 : 9
                        passwordText = ""
                        showParamsUnlock = true
                    }
                    .disabled(!connected || store.pendingCommandName != nil)
                }
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showParams = false } }
            }
            .sheet(isPresented: $showParamsUnlock) {
                passwordSheet { showParamsUnlock = false }
            }
            .sheet(isPresented: $showAuxCalc) { auxCalcSheet }
        }
    }

    /// 辅助计算 sheet：输入电池类型/串数/充电电流，按官方公式预填当前组五段参数
    private var auxCalcSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("电池类型")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.label)
                    Picker("电池类型", selection: $auxTypeIsTernary) {
                        Text("三元锂 (4.2V)").tag(true)
                        Text("磷酸铁锂 (3.65V)").tag(false)
                    }
                    .pickerStyle(.segmented)
                }
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("电池串数")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.label)
                        TextField("如 16", text: $auxCellCount)
                            .keyboardType(.numberPad)
                            .font(.system(size: 15, design: .rounded))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("充电电流 (A)")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.label)
                        TextField("如 20", text: $auxCurrent)
                            .keyboardType(.decimalPad)
                            .font(.system(size: 15, design: .rounded))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                let valid = (Double(auxCellCount) ?? 0) > 0 && (Double(auxCurrent) ?? 0) > 0
                let cells = Double(auxCellCount) ?? 0
                let cur = Double(auxCurrent) ?? 0
                let th: [Double] = auxTypeIsTernary ? [3.2, 3.4, 4.18, 4.2] : [2.8, 3.0, 3.5, 3.65]
                let five = isFiveStageConfig(activeStage)
                VStack(alignment: .leading, spacing: 5) {
                    Text("预览（\(five ? "五段式" : "三段式")，组 \(blindGroupLabel(activeStage))）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                    if valid {
                        Text("预充 \(String(format: "%.1f", th[0]*cells+0.5))V / \(five ? String(format: "%.2f", cur/4) : String(format: "%.2f", cur))A → CC1 \(String(format: "%.1f", th[1]*cells+0.5))V / \(five ? String(format: "%.2f", cur/2) : String(format: "%.2f", cur))A → 快充 \(String(format: "%.1f", th[2]*cells+0.5))V / \(String(format: "%.2f", cur))A → CC2 \(String(format: "%.1f", th[3]*cells+0.5))V / \(five ? String(format: "%.2f", cur/2) : String(format: "%.2f", cur))A → 停止 \(five ? String(format: "%.2f", cur/8) : "0.50")A")
                            .font(.system(size: 12, design: .rounded))
                            .foregroundStyle(Theme.label)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("输入电池类型、串数与充电电流后自动生成参数")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.tertiary)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text("官方同款公式：切换电压=单体阈值×串数+0.5；五段电流=I/4·I/2·I·I/2·I/8，三段各段=I、停止 0.5A。计算后预填当前组，请逐项确认写入。")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button {
                    auxCalcApply()
                } label: {
                    Text("计算并预填当前组")
                        .font(.system(size: 15, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .foregroundStyle(.white)
                        .background(valid ? Theme.brand : Theme.secondary.opacity(0.5),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                .disabled(!valid)
            }
            .padding(16)
            .background(Theme.groupedBackground)
            .navigationTitle("辅助计算")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("关闭") { showAuxCalc = false } }
            }
        }
        .presentationDetents([.medium])
    }

    /// 按官方公式计算并预填当前组草稿（三段/五段由该组 chargeConfig bit3 判定）
    private func auxCalcApply() {
        guard let cells = Double(auxCellCount), cells > 0,
              let i = Double(auxCurrent), i > 0 else { return }
        let th: [Double] = auxTypeIsTernary ? [3.2, 3.4, 4.18, 4.2] : [2.8, 3.0, 3.5, 3.65]
        let n = String(activeStage)
        let five = isFiveStageConfig(activeStage)
        var d = draftStages[activeStage] ?? [:]
        d["prechargeVoltage\(n)"] = String(format: "%.1f", th[0] * cells + 0.5)
        d["constantCurrent1Voltage\(n)"] = String(format: "%.1f", th[1] * cells + 0.5)
        d["fastChargeVoltage\(n)"] = String(format: "%.1f", th[2] * cells + 0.5)
        d["constantCurrent2Voltage\(n)"] = String(format: "%.1f", th[3] * cells + 0.5)
        if five {
            d["prechargeCurrent\(n)"] = String(format: "%.2f", i / 4)
            d["constantCurrent1Current\(n)"] = String(format: "%.2f", i / 2)
            d["fastChargeCurrent\(n)"] = String(format: "%.2f", i)
            d["constantCurrent2Current\(n)"] = String(format: "%.2f", i / 2)
            d["stopCurrent\(n)"] = String(format: "%.2f", i / 8)
        } else {
            d["prechargeCurrent\(n)"] = String(format: "%.2f", i)
            d["constantCurrent1Current\(n)"] = String(format: "%.2f", i)
            d["fastChargeCurrent\(n)"] = String(format: "%.2f", i)
            d["constantCurrent2Current\(n)"] = String(format: "%.2f", i)
            d["stopCurrent\(n)"] = "0.50"
        }
        draftStages[activeStage] = d
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showAuxCalc = false
    }

    /// 从充电配置的 bit 3 读取三段式／五段式。
    private func isFiveStageConfig(_ stage: Int) -> Bool {
        guard let raw = store.stageSettings?.groups[stage]?["chargeConfig\(stage)"] else { return false }
        return Int(raw) & 0x08 != 0
    }

    private var readParamsCard: some View {
        // 一次算全量改动对比（电源/阶段/协议三块遍历），按钮文案与 disabled 复用，避免重复计算
        let modifiedPairs = modifiedParamPairs
        return AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(icon: "arrow.down.circle", title: "参数读写", tint: Theme.brand) {
                    HStack(spacing: 8) {
                        if store.isReadingSettings {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Button {
                            Task { await store.readSettings() }
                        } label: {
                            Label("一键读取", systemImage: "arrow.down.circle")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.brand)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Theme.brand.opacity(0.10),
                                            in: RoundedRectangle(cornerRadius: 2, style: .continuous))
                        }
                        .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                        .disabled(!connected || store.isReadingSettings)
                    }
                }
                Button {
                    applyAllModified()
                } label: {
                    Label(
                        modifiedPairs.isEmpty
                            ? "应用全部修改（无改动）"
                            : "应用全部修改（\(modifiedPairs.count) 项）",
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .foregroundStyle(.white)
                    .background(
                        !modifiedPairs.isEmpty && connected ? Theme.green : Theme.secondary.opacity(0.5),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                }
                .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                .disabled(modifiedPairs.isEmpty || !connected || store.pendingCommandName != nil || batchProgress != nil)
                if let status = store.settingsReadStatus {
                    Text(status).font(.caption).foregroundStyle(Theme.secondary)
                }

            }
        }
    }

    /// 进入参数页自动补拉缺失块：电源/别名由连接自动读与 onAppear 强制刷新兜底；充电/系统缺哪块拉哪块
    private func autoReadMissingParams() {
        guard connected else { return }
        var blocks: [ChargerSettingsBlock] = []
        if store.powerSettings == nil { blocks.append(.power) }
        if store.stageSettings == nil { blocks.append(.charge) }
        if store.systemSettings == nil { blocks.append(.system) }
        guard !blocks.isEmpty else { return }
        Task { await store.readSettings(blocks: blocks) }
    }

    /// 草稿按显示分组收集，批量发送时顺序稳定。
    private var parameterDrafts: [(def: ChargerRegDef, text: String, current: Double)] {
        var result: [(ChargerRegDef, String, Double)] = []
        func collect(_ defs: [ChargerRegDef], drafts: [String: String], values: [String: Double]) {
            for def in defs {
                if let text = drafts[def.key], let current = values[def.key] {
                    result.append((def, text, current))
                }
            }
        }
        collect(ChargerRealtimeTable.powerParams, drafts: draftPower, values: store.powerSettings?.values ?? [:])
        for group in ChargerStageParamGroup.all {
            collect(group.defs, drafts: draftStages[group.index] ?? [:], values: store.stageSettings?.groups[group.index] ?? [:])
        }
        collect([ChargerRealtimeTable.closeCurrentDef], drafts: draftCharge, values: store.stageSettings?.groups[-1] ?? [:])
        let protocolDefs = ChargerRealtimeTable.systemParams.filter { ["reserved22", "reserved23", "reserved24"].contains($0.key) }
        collect(protocolDefs, drafts: draftProtocol, values: store.systemSettings?.values ?? [:])
        return result
    }

    private var modifiedParamPairs: [(def: ChargerRegDef, value: Double)] {
        parameterDrafts.compactMap { draft in
            guard let value = parseSettingValue(draft.text),
                  abs(value - draft.current) > 0.0001 else { return nil }
            return (draft.def, value)
        }
    }

    private func parseSettingValue(_ text: String) -> Double? {
        guard let value = Double(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")),
              value.isFinite else { return nil }
        return value
    }

    /// 每项写入并回读后再继续，全部核对后才保存应用。
    private func applyAllModified() {
        guard batchProgress == nil else { return }
        if let invalid = parameterDrafts.first(where: { draft in
            guard let value = parseSettingValue(draft.text) else { return true }
            return draft.def.encode(value) == nil
        }) {
            paramsToast = "\(invalid.def.name)的输入无效，请修改后再应用"
            return
        }
        let pairs = modifiedParamPairs
        guard !pairs.isEmpty else { return }
        let level = pairs.map { $0.def.chargingWriteLevel }.reduce(5, max)
        if auth < level {
            passwordLevel = level
            passwordText = ""
            dismissKeyboard()
            showParamsUnlock = true
            return
        }
        dismissKeyboard()
        paramsToast = nil
        batchProgress = "准备应用设置…"
        Task {
            defer { batchProgress = nil }
            for (index, pair) in pairs.enumerated() {
                batchProgress = "核对 \(index + 1)/\(pairs.count) · \(pair.def.name)"
                guard await store.writeParameter(pair.def, value: pair.value, name: pair.def.name) else {
                    let confirmed = index == 0 ? "尚无参数确认" : "已确认前 \(index) 项"
                    paramsToast = "\(confirmed) · \(store.controlToast ?? "设备未确认后续设置")"
                    return
                }
            }
            batchProgress = "保存应用参数…"
            if await store.performControl(.saveApplication) {
                paramsToast = "\(pairs.count) 项参数已核对并保存"
            } else {
                paramsToast = "参数已核对，保存未确认 · \(store.controlToast ?? "设备未应答")"
            }
        }
    }

    private var chargeLimitsCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(icon: "bolt.badge.clock", title: "充电通用参数", tint: Theme.brand)
                let def = ChargerRealtimeTable.closeCurrentDef
                if let value = store.stageSettings?.value(-1, def.key) {
                    paramRow(def: def, storeValue: value, text: bindingFor(key: def.key, in: $draftCharge, initial: value)) { updated in
                        Task { await store.writeParameter(def, value: updated, name: def.name) }
                    }
                } else {
                    emptyHint("读取充电参数后可查看关机电流")
                }
            }
        }
    }

    private var powerParamsCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(icon: "bolt.horizontal.circle", title: "电源参数", tint: Theme.indigo)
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
                    emptyHint("点右上角「一键读取」拉取电源参数")
                }
            }
        }
    }

    /// 充电配置卡（官方「充电配置」弹窗同构：chargeConfig{N} 位域 + constantVoltage{N} 自动复充次数）
    private var chargeConfigCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(icon: "gearshape.2", title: "充电配置", tint: Theme.teal)
                Picker("参数组", selection: $activeConfigStage) {
                    Text(blindGroupLabel(1)).tag(1)
                    Text(blindGroupLabel(2)).tag(2)
                    Text(blindGroupLabel(3)).tag(3)
                    Text(store.aliasNames[4] ?? "单体").tag(4)
                }
                .pickerStyle(.segmented)
                .onChange(of: activeConfigStage) { _ in syncChargeConfigDraft() }

                if store.stageSettings != nil {
                    configToggleRow(label: "充电方式", options: ["三段式", "五段式"], selection: $configFiveStage)
                    configToggleRow(label: "开机自动充电", options: ["否", "是"], selection: $configAutoCharge)
                    configToggleRow(label: "复充电流减半", options: ["否", "是"], selection: $configRechargeHalf)
                    configToggleRow(label: "复充电压选择", options: ["设置电压", "前回电压"], selection: $configPrevVoltage)
                    configCountRow
                    Button {
                        applyChargeConfig()
                    } label: {
                        Label("应用配置（写入组 \(activeConfigStage == 4 ? "单体" : String(activeConfigStage))）",
                              systemImage: "checkmark.circle")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .foregroundStyle(.white)
                            .background(Theme.teal, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .opacity(connected ? 1 : 0.4)
                    }
                    .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                    .disabled(!connected || store.pendingCommandName != nil || batchProgress != nil || configSaving || aliasSaving)
                    Text("复充次数可设为关闭、指定次数或持续。应用后会保存到所选参数组。")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    emptyHint("读取充电参数后可编辑充电配置")
                }
            }
            .disabled(configSaving)
        }
    }

    /// 是/否（或双选项）切换行
    private func configToggleRow(label: String, options: [String], selection: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.label)
            Spacer(minLength: 8)
            HStack(spacing: 0) {
                ForEach(0..<2, id: \.self) { i in
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        selection.wrappedValue = (i == 1)
                    } label: {
                        Text(options[i])
                            .font(.system(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .foregroundStyle(selection.wrappedValue == (i == 1) ? .white : Theme.secondary)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(selection.wrappedValue == (i == 1) ? Theme.teal : .clear)
                            )
                    }
                    .buttonStyle(PressableStyle(scale: 0.94, brightness: 0))
                }
            }
            .padding(2)
            .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .frame(width: 168)
        }
        .padding(.vertical, 2)
    }

    /// 自动复充次数（constantVoltage：0=关闭 1-9=次数 255=持续）
    private var configCountRow: some View {
        HStack(spacing: 8) {
            Text("自动复充次数")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.label)
            Spacer(minLength: 8)
            Menu {
                Button("关闭") { configRechargeCount = 0 }
                ForEach(1...9, id: \.self) { n in
                    Button("\(n) 次") { configRechargeCount = n }
                }
                Button("持续") { configRechargeCount = 255 }
            } label: {
                HStack(spacing: 6) {
                    Text(configRechargeCount == 0 ? "关闭" : configRechargeCount == 255 ? "持续" : "\(configRechargeCount) 次")
                        .font(.system(size: 13, weight: .semibold))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(Theme.teal)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Theme.teal.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(.vertical, 2)
    }

    /// 从 store 同步充电配置草稿（读值按位域展开）
    private func syncChargeConfigDraft() {
        guard let values = store.stageSettings?.groups[activeConfigStage] else { return }
        let raw = Int(values["chargeConfig\(activeConfigStage)"] ?? 0)
        configFiveStage = raw & 0b1000 != 0
        configPrevVoltage = raw & 0b100 != 0
        configRechargeHalf = raw & 0b10 != 0
        configAutoCharge = raw & 0b1 != 0
        configRechargeCount = Int(values["constantVoltage\(activeConfigStage)"] ?? 0)
    }

    /// 把充电配置位和复充次数一次写入，再保存应用。
    private func applyChargeConfig() {
        guard !configSaving, !aliasSaving else { return }
        if auth < 5 {
            passwordLevel = 5
            passwordText = ""
            showParamsUnlock = true
            return
        }
        let n = activeConfigStage
        guard let group = ChargerStageParamGroup.all.first(where: { $0.index == n }),
              let def = group.defs.first(where: { $0.key == "chargeConfig\(n)" }),
              let original = store.stageSettings?.value(n, def.key),
              let rechargeCount = UInt8(exactly: configRechargeCount) else { return }
        let flags = (UInt8(original) & 0xF0) | (configFiveStage ? 8 : 0)
            | (configPrevVoltage ? 4 : 0) | (configRechargeHalf ? 2 : 0) | (configAutoCharge ? 1 : 0)
        configSaving = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task {
            defer { configSaving = false }
            await store.setChargeConfiguration(group: n, flags: flags, rechargeCount: rechargeCount)
        }
    }

    /// 协议充参数卡（官方「协议充参数设置」组：CAN/蓝牙/485 协议充电的功率上限，系统块 reserved22-24）
    private var protocolParamsCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(icon: "antenna.radiowaves.left.and.right", title: "协议充参数设置", tint: Theme.teal)
                if let values = store.systemSettings {
                    let defs = ChargerRealtimeTable.systemParams.filter { ["reserved22", "reserved23", "reserved24"].contains($0.key) }
                    ForEach(defs, id: \.key) { def in
                        paramRow(def: def,
                                 storeValue: values.value(def.key),
                                 text: bindingFor(key: def.key, in: $draftProtocol, initial: values.value(def.key)),
                                 onWrite: { value in
                                     Task { await store.writeParameter(def, value: value, name: def.name) }
                                 })
                    }
                    Text("通讯模式（CAN/蓝牙/485）协议充电时的最大功率 / 电压 / 电流上限。")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.tertiary)
                } else {
                    emptyHint("读取后显示（随「一键读取」系统参数块返回）")
                }
            }
        }
    }

    private var stageParamsCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(icon: "list.bullet.rectangle", title: "充电阶段参数", tint: Theme.orange)
                Picker("参数组", selection: $activeStage) {
                    Text(blindGroupLabel(1)).tag(1)
                    Text(blindGroupLabel(2)).tag(2)
                    Text(blindGroupLabel(3)).tag(3)
                    Text(store.aliasNames[4] ?? "单体").tag(4)
                }
                .pickerStyle(.segmented)
                .disabled(aliasSaving)

                let stage = activeStage
                let draft = aliasDrafts[stage] ?? ""
                let canSaveAlias = connected && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !aliasSaving && !configSaving && batchProgress == nil && store.pendingCommandName == nil
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("组别名")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.label)
                        if let current = store.aliasNames[stage] {
                            Text("设备回读：\(current)")
                                .font(.caption2)
                                .foregroundStyle(Theme.secondary)
                        }
                    }
                    Spacer(minLength: 4)
                    TextField("最多 8 个字符", text: Binding(
                        get: { aliasDrafts[stage] ?? "" },
                        set: { aliasDrafts[stage] = $0 }
                    ))
                    .font(.system(size: 14, design: .rounded))
                    .multilineTextAlignment(.trailing)
                    .frame(minWidth: 80, maxWidth: 124)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("参数组名称")
                    .disabled(aliasSaving)
                    Button {
                        saveAlias(group: stage, draft: draft)
                    } label: {
                        Group {
                            if aliasSaving {
                                ProgressView().controlSize(.small).tint(.white)
                            } else {
                                Image(systemName: auth < 5 ? "lock.fill" : "paperplane.fill")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 36, height: 36)
                        .background(canSaveAlias || aliasSaving ? Theme.brand : Theme.secondary.opacity(0.5),
                                    in: RoundedRectangle(cornerRadius: 8))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle(scale: 0.92, brightness: 0))
                    .disabled(!canSaveAlias)
                    .accessibilityLabel(aliasSaving ? "正在核对名称" : (auth < 5 ? "解锁名称保存" : "保存名称"))
                }
                Divider().opacity(0.5)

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
                    // 辅助计算（官方「点击帮我计算」同源：三值即组内三字段，非独立寄存器）
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text("辅助计算")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.secondary)
                            Spacer(minLength: 8)
                            Button {
                                auxTypeIsTernary = false
                                auxCellCount = ""
                                auxCurrent = ""
                                showAuxCalc = true
                            } label: {
                                Label("帮我计算", systemImage: "wand.and.stars")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Theme.brand)
                            }
                            .buttonStyle(PressableStyle(scale: 0.94, brightness: 0))
                        }
                        HStack(spacing: 8) {
                            auxValue("最大电流", values["fastChargeCurrent\(activeStage)"], "A")
                            auxValue("最大电压", values["constantCurrent2Voltage\(activeStage)"], "V")
                            auxValue("停止电流", values["stopCurrent\(activeStage)"], "A")
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else if group != nil {
                    emptyHint("点右上角「一键读取」拉取充电参数")
                }
            }
        }
    }

    private func saveAlias(group: Int, draft: String) {
        guard !aliasSaving, !configSaving else { return }
        if auth < 5 {
            passwordLevel = 5
            passwordText = ""
            dismissKeyboard()
            showParamsUnlock = true
            return
        }
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        aliasSaving = true
        dismissKeyboard()
        Task {
            defer { aliasSaving = false }
            if await store.writeAlias(index: group, name: name) {
                aliasDrafts.removeValue(forKey: group)
            }
        }
    }

    private func emptyHint(_ text: String) -> some View {
        Text(text)
            .font(Theme.caption)
            .foregroundStyle(Theme.tertiary)
            .frame(maxWidth: .infinity, minHeight: 40)
    }

    /// 辅助计算小卡：无值显示 --
    private func auxValue(_ label: String, _ value: Double?, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiary)
            Text(value.map { trimNumber($0) } ?? "--")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Theme.label)
            + Text(" \(unit)")
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
        paramRow(def, storeValue: storeValue, text: text, onWrite: onWrite)
    }

    @ViewBuilder
    private func paramRow(_ def: ChargerRegDef, storeValue: Double?, text: Binding<String>, onWrite: @escaping (Double) -> Void) -> some View {
        let label = def.name
        let unit = def.unit
        let requiresUnlock = auth < def.chargingWriteLevel
        let parsedValue = parseSettingValue(text.wrappedValue)
        let canWrite = parsedValue.map { def.encode($0) != nil } ?? false
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.label)
                if let storeValue {
                    Text("当前 \(trimNumber(storeValue))\(unit.isEmpty ? "" : " \(unit)")")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiary)
                }
            }
            Spacer(minLength: 4)
            TextField("数值", text: text)
                .accessibilityLabel("\(label) \(unit)")
                .font(.system(size: 14, design: .rounded))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 84)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Button {
                dismissKeyboard()
                if requiresUnlock {
                    passwordLevel = def.chargingWriteLevel
                    passwordText = ""
                    showParamsUnlock = true
                } else if let value = parsedValue { onWrite(value) }
            } label: {
                Image(systemName: requiresUnlock ? "lock.fill" : "paperplane.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(requiresUnlock || canWrite ? Theme.brand : Theme.secondary.opacity(0.5),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(PressableStyle(scale: 0.92, brightness: 0))
            .disabled((!requiresUnlock && !canWrite) || !connected || store.pendingCommandName != nil || batchProgress != nil)
            .accessibilityLabel(requiresUnlock ? "解锁\(label)" : "写入\(label)")
        }
        .padding(.vertical, 3)
    }

    // MARK: - 密码校验弹窗（func 23）

    @State private var passwordLevel = 1
    @State private var passwordText = ""

    private func passwordSheet(onClose: @escaping () -> Void) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label("当前权限 \(auth) 级", systemImage: "lock.shield")
                        .font(.headline)
                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 12) {
                            sectionHeader(icon: "bolt.badge.checkmark", title: "一键获取 9 级权限", tint: Theme.green)
                            Text("适用于已绑定到蚂蚁账号的充电机。")
                                .font(Theme.caption)
                                .foregroundStyle(Theme.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let status = store.cloudAuthStatus {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text(status).font(Theme.caption).foregroundStyle(Theme.secondary)
                                }
                            }
                            if let error = store.authError {
                                HStack(spacing: 6) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.system(size: 12, weight: .semibold))
                                    Text(error)
                                        .font(.system(size: 13, weight: .semibold))
                                }
                                .foregroundStyle(Theme.red)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                            Button {
                                Task { await store.requestAuth9Code() }
                            } label: {
                                Label("一键获取 9 级权限", systemImage: "key.horizontal.fill")
                                    .font(.system(size: 15, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 46)
                                    .foregroundStyle(.white)
                                    .background(connected ? Theme.green : Theme.secondary.opacity(0.5),
                                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                            .disabled(!connected || store.cloudAuthStatus != nil || store.authenticating)
                            Button {
                                showAntBMSAccount = true
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: antbmsAccount.isLoggedIn ? "person.crop.circle.badge.checkmark" : "person.crop.circle.badge.exclamationmark")
                                        .font(.system(size: 14, weight: .semibold))
                                    Text(antbmsAccount.isLoggedIn ? "蚂蚁账号：已登录" : "蚂蚁账号：未登录（点此登录）")
                                        .font(.system(size: 13, weight: .semibold))
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(Theme.tertiary)
                                }
                                .foregroundStyle(antbmsAccount.isLoggedIn ? Theme.green : Theme.orange)
                            }
                            .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                        }
                    }
                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 12) {
                            sectionHeader(icon: "lock.shield", title: "手动密码校验", tint: Theme.brand)
                            Text("常规启停需 1 级，切换模式需 5 级。旧版固件的电源输出可能需要 9 级。")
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
                            SecureField(passwordLevel >= 5 ? "12 字节密码" : "8 位密码", text: $passwordText)
                                .font(.system(size: 16, design: .monospaced))
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                                .padding(12)
                                .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            if passwordLevel >= 5, let info = store.chipIdInfo {
                                Text("设备唯一码：\(info.uniqueCode)")
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(Theme.tertiary)
                            }
                            Button {
                                Task {
                                    await store.authenticate(level: passwordLevel, password: passwordText)
                                }
                            } label: {
                                Label(store.authenticating ? "正在校验…" : "校验密码", systemImage: "checkmark.seal.fill")
                                    .font(.system(size: 15, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 46)
                                    .foregroundStyle(.white)
                                    .background(Theme.brand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .opacity(passwordText.isEmpty || !connected ? 0.4 : 1)
                            }
                            .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                            .disabled(passwordText.isEmpty || !connected || store.authenticating)
                            Text("密码仅本次会话使用，不会保存。校验通过后权限等级自动更新。")
                                .font(Theme.caption)
                                .foregroundStyle(Theme.tertiary)
                        }
                    }
                }
                .padding(16)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("权限")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成", action: onClose) }
            }
            .sheet(isPresented: $showAntBMSAccount) {
                antbmsAccountSheet
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - 蚂蚁账号登录 sheet

    @State private var antbmsMobile = ""
    @State private var antbmsCode = ""
    @State private var antbmsTokenInput = ""
    @State private var antbmsBusy = false
    @State private var antbmsError: String?
    @State private var smsSent = false

    private var antbmsAccountSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 12) {
                            sectionHeader(icon: "person.crop.circle", title: "蚂蚁账号（antbms.com）", tint: Theme.brand)
                            if let account = antbmsAccount.account, antbmsAccount.isLoggedIn {
                                Text("已登录：userId \(account.userId.isEmpty ? "--" : account.userId)")
                                    .font(Theme.caption)
                                    .foregroundStyle(Theme.green)
                                Button(role: .destructive) {
                                    antbmsAccount.logout()
                                } label: {
                                    Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                                        .font(.system(size: 14, weight: .semibold))
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 42)
                                }
                                .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                            } else {
                                TextField("手机号", text: $antbmsMobile)
                                    .keyboardType(.phonePad)
                                    .font(.system(size: 15, design: .monospaced))
                                    .padding(11)
                                    .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                HStack(spacing: 10) {
                                    TextField("验证码", text: $antbmsCode)
                                        .keyboardType(.numberPad)
                                        .font(.system(size: 15, design: .monospaced))
                                        .padding(11)
                                        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    Button {
                                        sendSmsCodeTask()
                                    } label: {
                                        Text(smsSent ? "已发送" : "发送验证码")
                                            .font(.system(size: 13, weight: .semibold))
                                            .padding(.horizontal, 12)
                                            .frame(height: 42)
                                            .foregroundStyle(Theme.brand)
                                            .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    }
                                    .disabled(antbmsMobile.count < 11 || antbmsBusy || smsSent)
                                }
                                Button {
                                    loginTask()
                                } label: {
                                    Label("登录", systemImage: "person.badge.key")
                                        .font(.system(size: 15, weight: .semibold))
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 44)
                                        .foregroundStyle(.white)
                                        .background(Theme.brand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .opacity(antbmsMobile.isEmpty || antbmsCode.isEmpty || antbmsBusy ? 0.4 : 1)
                                }
                                .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                                Text("官方发码接口带滑块校验：若发送失败（提示验证码相关错误），改用下方手动粘贴 accessToken。")
                                    .font(Theme.caption)
                                    .foregroundStyle(Theme.tertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 12) {
                            sectionHeader(icon: "key.fill", title: "手动粘贴 accessToken（兜底）", tint: Theme.orange)
                            SecureField("Bearer 后面的 token 串", text: $antbmsTokenInput)
                                .font(.system(size: 13, design: .monospaced))
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .padding(11)
                                .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            Button {
                                let token = antbmsTokenInput
                                    .trimmingCharacters(in: .whitespacesAndNewlines)
                                    .replacingOccurrences(of: "Bearer ", with: "")
                                guard !token.isEmpty else { return }
                                antbmsAccount.save(token: token)
                                antbmsTokenInput = ""
                                antbmsError = nil
                            } label: {
                                Label("保存 Token", systemImage: "tray.and.arrow.down.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 42)
                                    .foregroundStyle(.white)
                                    .background(Theme.orange, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                            Text("token 可用抓包工具从官方小程序/App 的请求头 Authorization 里取（任意 antbms.com 接口均可）。")
                                .font(Theme.caption)
                                .foregroundStyle(Theme.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let error = antbmsError {
                        Text(error)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("蚂蚁账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showAntBMSAccount = false } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func sendSmsCodeTask() {
        antbmsBusy = true
        antbmsError = nil
        Task {
            defer { antbmsBusy = false }
            do {
                try await AntChargerCloudAuth.sendSmsCode(mobile: antbmsMobile)
                smsSent = true
            } catch {
                antbmsError = error.localizedDescription
            }
        }
    }

    private func loginTask() {
        antbmsBusy = true
        antbmsError = nil
        Task {
            defer { antbmsBusy = false }
            do {
                let account = try await AntChargerCloudAuth.smsLogin(mobile: antbmsMobile, code: antbmsCode)
                antbmsAccount.save(userId: account.userId, token: account.accessToken)
                showAntBMSAccount = false
            } catch {
                antbmsError = error.localizedDescription
            }
        }
    }

    // MARK: - 诊断弹窗

    private var diagnosticsSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    // 刷新控制：轮询开关 + 间隔
                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 12) {
                            sectionHeader(icon: "arrow.triangle.2.circlepath", title: "实时刷新", tint: Theme.brand) {
                                Text(store.isPolling ? "进行中" : "已暂停")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(store.isPolling ? Theme.green : Theme.tertiary)
                            }
                            Toggle(isOn: Binding(
                                get: { store.isPolling },
                                set: { on in on ? store.startPolling() : store.stopPolling() }
                            )) {
                                Text("轮询开关")
                                    .font(.system(size: 15))
                                    .foregroundStyle(Theme.label)
                            }
                            .tint(Theme.brand)
                            Button {
                                Task { await store.refreshRealtime() }
                            } label: {
                                Label("读取一次实时数据", systemImage: "arrow.clockwise")
                            }
                            .disabled(!connected || store.pendingCommandName != nil)
                            if let message = store.controlToast, message.contains("读取实时数据") {
                                Text(message).font(.caption).foregroundStyle(Theme.red)
                            }
                            Picker("轮询间隔", selection: $store.pollInterval) {
                                Text("0.5 秒").tag(TimeInterval(0.5))
                                Text("1 秒").tag(TimeInterval(1))
                                Text("2 秒").tag(TimeInterval(2))
                                Text("3 秒").tag(TimeInterval(3))
                                Text("5 秒").tag(TimeInterval(5))
                            }
                            .pickerStyle(.segmented)
                            Text(remoteDevice == nil ? "暂停后仍可手动读取。" : "远程刷新受云盒轮询间隔影响。")
                                .font(Theme.caption)
                                .foregroundStyle(Theme.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            sectionHeader(icon: "waveform.path.ecg", title: "连接状态", tint: Theme.brand)
                            ConnectionBannerTile(
                                connected: connected,
                                deviceName: deviceName ?? ""
                            )
                            LazyVGrid(
                                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                                spacing: 8
                            ) {
                                StatusTile(icon: "cpu", title: "协议", value: "蚂蚁 3.0.2")
                                StatusTile(icon: "number", title: "通讯地址",
                                           value: String(format: "0x%02X", store.address))
                                StatusTile(icon: "lock.shield", title: "权限", value: "\(store.currentAuth) 级")
                                StatusTile(icon: "arrow.triangle.branch", title: "最近应答", value: store.lastAck.isEmpty ? "--" : store.lastAck)
                                StatusTile(icon: "clock", title: "实时回包时间",
                                           value: store.lastRealtimeAt?.formatted(date: .omitted, time: .standard) ?? "--")
                            }
                        }
                    }


                    LogPanel(title: "通信日志", logs: store.logs)

                    Button {
                        copyToPasteboard(store.logs.joined(separator: "\n"), fallback: "暂无日志")
                    } label: {
                        Label("复制通信日志", systemImage: "doc.on.doc")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .foregroundStyle(Theme.brand)
                            .background(Theme.brand.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))

                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            sectionHeader(icon: "number.square", title: "原始数据", tint: Theme.indigo)
                            let rawHex = rt?.rawHex ?? ""
                            Text(rawHex.isEmpty ? "暂无数据" : rawHex)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Theme.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("刷新与诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showDiagnostics = false } }
            }
            .overlay(alignment: .bottom) {
                if copyToast {
                    Text("已复制到剪贴板")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Theme.label.opacity(0.85), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .padding(.bottom, 24)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: copyToast)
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
                    // 权限：等级 + 校验入口
                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            sectionHeader(icon: "lock.shield", title: "权限", tint: Theme.green) {
                                Text("\(auth) 级")
                                    .font(.system(size: 12, weight: .bold, design: .rounded))
                                    .foregroundStyle(auth >= 5 ? Theme.green : Theme.secondary)
                            }
                            Text("控制类 1 级 · 重启/恢复出厂 3 级 · 电源模式/自检/充电模式 5 级 · 开关机与参数写入 9 级")
                                .font(Theme.caption)
                                .foregroundStyle(Theme.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                            settingsLinkRow(icon: "checkmark.shield.fill", title: "权限（一键 9 级 / 校验密码）", tint: Theme.green) {
                                showSettings = false
                                showPassword = true
                            }
                        }
                    }

                    // 数据工具
                    AppleCard(padding: 4) {
                        VStack(spacing: 0) {
                            settingsLinkRow(icon: "slider.horizontal.3", title: "充电参数", tint: Theme.indigo) {
                                showSettings = false
                                showParams = true
                            }
                            HairLine(inset: 14)
                            settingsLinkRow(icon: "trash", title: "清空缓存数据", tint: Theme.red, note: "实时帧/设置/历史") {
                                store.clearCache()
                                showSettings = false
                            }
                        }
                    }

                    // 通讯地址
                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            sectionHeader(icon: "number", title: "通讯地址", tint: Theme.indigo)
                            TextField("默认 0xC1，可填自定义地址", text: $store.customAddressHex)
                                .font(.system(size: 14, design: .monospaced))
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.characters)
                                .padding(11)
                                .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            Text("默认 C1。设备设置过自定义通讯地址时填新地址。")
                                .font(Theme.caption)
                                .foregroundStyle(Theme.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    // 远程设备（云盒链路）
                    if remoteDevice != nil {
                        AppleCard(padding: 14) {
                            VStack(alignment: .leading, spacing: 10) {
                                sectionHeader(icon: "antenna.radiowaves.left.and.right", title: "远程设备", tint: Theme.orange) {
                                    Text(connected ? "已连接" : "未连接")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(connected ? Theme.green : Theme.tertiary)
                                }
                                if connected {
                                    Text("云盒链路在线，实时数据由网关代为轮询下发。")
                                        .font(Theme.caption)
                                        .foregroundStyle(Theme.tertiary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("充电机设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showSettings = false } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// 设置页跳转行：图标底座 + 标题 + 右侧说明/箭头
    private func settingsLinkRow(icon: String, title: String, tint: Color,
                                 note: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 22)
                Text(title)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.label)
                Spacer(minLength: 8)
                if let note {
                    Text(note)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 10)
            .frame(height: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
    }
}

struct RemoteChargerDetailView: View {
    let device: CloudBoxDevice
    @ObservedObject private var cloudBox = CloudBoxStore.shared
    @StateObject private var store = ChargerStore()

    var body: some View {
        ChargerDetailView(
            store: store,
            remoteDevice: device,
            remoteConnected: cloudBox.isConnected(to: device)
        )
    }
}

