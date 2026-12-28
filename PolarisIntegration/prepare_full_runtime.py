#!/usr/bin/env python3
"""Build-only migration of the entire pinned NinebotDash iOS runtime.
No upstream scripts, credentials, original App entry or publication.
"""
import argparse
import hashlib
import json
import plistlib
from pathlib import Path
import shutil
import subprocess
import tempfile
from apply_transport_overlay import apply as apply_transport_overlay
from apply_polaris_themes import apply as apply_polaris_themes
from apple_pro_design import native_phone_colors, native_gallery_layout

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
LOCK = json.loads((HERE / "FullRuntimeLock.json").read_text())

def git_blob(data):
    return hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest()

def replace_once(text, before, after):
    if text.count(before) != 1:
        raise ValueError("Host anchor changed: " + before[:100])
    return text.replace(before, after, 1)

def adapt_content(text):
    # 上游 NinebotDash v1.7.1 已原生内置 25 km/h 满刻度档位及持久化（nd_max_scale）。
    # 校验只有一个 25.0 tag，避免历史补丁重复插入两个 25 导致 segmented Picker 回显与记忆异常。
    if text.count('Text("25").tag(25.0)') != 1:
        raise ValueError("Expected exactly one 25 km/h maxScaleKmh segment in ContentView.swift")
    text = replace_once(text, "isActiveTab: primaryTab == .themes", "isActiveTab: primaryTab == .themes && hostVisible")
    text = replace_once(text, "struct ContentView: View {", """struct ContentView: View {
    let onCarPlay: () -> Void
    let hostSessionActive: () -> Bool
    let hostVisible: Bool
    init(onCarPlay: @escaping () -> Void, controller: DashboardController, hostSessionActive: @escaping () -> Bool, hostVisible: Bool) {
        self.onCarPlay = onCarPlay
        self.hostSessionActive = hostSessionActive
        self.hostVisible = hostVisible
        self.controller = controller
    }
""")
    text = replace_once(text, "    @StateObject private var controller = DashboardController()", "    @ObservedObject private var controller: DashboardController\n    @AppStorage(PolarisInstrumentMenu.sharedKey) private var polarisSelectedTargetID = \"auto\"")
    text = replace_once(text, "        .animation(.easeInOut(duration: 0.2), value: controller.showWelcomeNotice)", """        .onDisappear {
            if !hostSessionActive() { controller.shutdownHostRuntime() }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("Polaris.host.didLogout"))) { _ in
            if !hostSessionActive() { controller.shutdownHostRuntime() }
        }
        .animation(.easeInOut(duration: 0.2), value: controller.showWelcomeNotice)""")
    text = replace_once(text,
        '                    if controller.dashboardModel.brand != .zeeho {\n                        RowDivider()\n                        bleRow\n                    }',
        '                    if controller.dashboardModel.brand != .zeeho && !PolarisInstrumentMenu.isNiuTarget(polarisSelectedTargetID) {\n                        RowDivider()\n                        bleRow\n                    }')
    text = replace_once(text,
        '    private var streamStatusColor: Color {\n        if controller.isStreamingToNinebot {\n            if controller.streamStats.unsupportedDashboardDetected { return DS.red }\n            if controller.streamStats.portConflictDetected { return DS.amber }\n            return controller.streamStats.isConnected ? DS.green : DS.amber\n        }\n        return DS.textTertiary\n    }\n\n    private var streamStatusTitle: String {\n        controller.isStreamingToNinebot ? controller.streamStats.statusText : "未投屏"\n    }',
        '    private var streamStatusColor: Color {\n        if controller.polarisNiuStreaming {\n            if controller.polarisNiuStatusText.hasPrefix("失败：") { return DS.red }\n            return controller.polarisNiuStatusText.contains("投屏中") ? DS.green : DS.amber\n        }\n        if controller.isStreamingToNinebot {\n            if controller.streamStats.unsupportedDashboardDetected { return DS.red }\n            if controller.streamStats.portConflictDetected { return DS.amber }\n            return controller.streamStats.isConnected ? DS.green : DS.amber\n        }\n        if PolarisInstrumentMenu.isNiuTarget(polarisSelectedTargetID),\n           controller.polarisNiuStatusText.hasPrefix("失败：") {\n            return DS.red\n        }\n        return DS.textTertiary\n    }\n\n    private var streamStatusTitle: String {\n        if controller.polarisNiuStreaming {\n            return controller.polarisNiuStatusText.isEmpty ? "小牛连接中…" : controller.polarisNiuStatusText\n        }\n        if controller.isStreamingToNinebot {\n            return controller.streamStats.statusText\n        }\n        if PolarisInstrumentMenu.isNiuTarget(polarisSelectedTargetID),\n           controller.polarisNiuStatusText.hasPrefix("失败：") {\n            return "投屏已断开"\n        }\n        return "未投屏"\n    }')
    text = replace_once(text,
        '            if controller.isStreamingToNinebot {\n                streamStatsPills',
        '            if controller.polarisNiuStreaming {\n                HStack(spacing: 6) {\n                    PillLabel(text: "小牛 TCP 11119", color: DS.accentText)\n                    PillLabel(text: "\\(controller.targetFps) FPS", color: DS.textSecondary, monospaced: true)\n                }\n                .padding(.horizontal, 6)\n                .padding(.top, 6)\n                .padding(.bottom, 4)\n            } else if controller.isStreamingToNinebot {\n                streamStatsPills')
    text = replace_once(text,
        '        if controller.isStreamingToNinebot {\n            let liveTarget = controller.streamStats.targetIP.isEmpty ? controller.targetIP : controller.streamStats.targetIP\n            return "目标仪表：\\(liveTarget)"\n        }',
        '        if controller.polarisNiuStreaming {\n            return "目标仪表：\\(controller.targetIP) · TCP 11119"\n        }\n        if controller.isStreamingToNinebot {\n            let liveTarget = controller.streamStats.targetIP.isEmpty ? controller.targetIP : controller.streamStats.targetIP\n            return "目标仪表：\\(liveTarget)"\n        }\n        if let niu = PolarisInstrumentMenu.item(for: polarisSelectedTargetID), PolarisInstrumentMenu.isNiuTarget(niu.id) {\n            if controller.polarisNiuStatusText.hasPrefix("失败：") {\n                return controller.polarisNiuStatusText\n            }\n            return "连上小牛仪表 Wi-Fi 后，直接点击下方按钮投屏（TCP 11119）"\n        }')
    text = replace_once(text,
        'OverlayBadge(text: controller.dashboardModel.shortBadge)',
        'OverlayBadge(text: PolarisInstrumentMenu.isNiuTarget(polarisSelectedTargetID) ? "小牛 · 11119" : controller.dashboardModel.shortBadge)')
    text = replace_once(text,
        'Text(streaming ? "停止投屏" : "开始投屏到\\(controller.dashboardModel.shortActionTitle)")',
        'Text(streaming ? "停止投屏" : "开始投屏到\\(PolarisInstrumentMenu.isNiuTarget(polarisSelectedTargetID) ? (PolarisInstrumentMenu.item(for: polarisSelectedTargetID)?.title ?? "小牛仪表") : controller.dashboardModel.shortActionTitle)")')
    text = replace_once(text, "                liveTelemetrySection\n", "                // No standalone telemetry panel in Polaris reference layout.\n")
    text = replace_once(text, "                    navigationRow\n", """                    navigationRow
                    RowDivider()
                    ListRow(title: "CarPlay", subtitle: "本机 CarPlay · 原有投屏功能",
                            icon: "airplayvideo", tint: DS.purple, action: onCarPlay)
""")
    # Preserve the original settings implementations, but expose them only in Devices.
    text = replace_once(text, "                    if controller.externalControllerConfig.enabled {\n                        RowDivider()\n                        externalControllerRow\n                    }\n                    RowDivider()\n                    batteryRow\n", "")
    for name in ("Controller", "Battery"):
        text = replace_once(text, "    @State private var show" + name + "Settings = false\n", "")
    text = replace_once(text, """            .sheet(isPresented: $showControllerSettings) {
                ExternalControllerSettingsView(controller: controller)
            }
            .sheet(isPresented: $showBatterySettings) {
                BatterySettingsView(controller: controller)
            }
""", "")
    # v1.7.2 adds an incoming-navigation callback that still clears the two sheet
    # flags Polaris removed above (Controller/Battery settings now live in Devices).
    text = replace_once(text, "                    showControllerSettings = false\n                    showBatterySettings = false\n", "")
    a = text.index("    private var externalControllerRow: some View {")
    b = text.index("\n    // MARK: Tools", text.index("    private var batteryRow: some View {", a) + 1)
    text = text[:a] + text[b:]
    for name in ("battery", "externalController"):
        text = replace_once(text, "        case " + name + "\n", "")
        a = text.index("                    NavigationLink(value: Subpage." + name + ") {")
        b = text.index("\n                    }\n", a) + len("\n                    }\n")
        text = text[:a] + text[b:]
    for name in ("battery", "externalController"):
        a = text.index("                case ." + name + ":\n")
        b = text.index("\n                    )\n", a) + len("\n                    )\n")
        text = text[:a] + text[b:]
    for marker in ("showControllerSettings", "showBatterySettings", "externalControllerRow", "batteryRow", "Subpage.battery", "Subpage.externalController"):
        if marker in text:
            raise ValueError("Instrument device entry remains: " + marker)
    text = replace_once(text, "        .background(PanelWindowAppearance(style: panelAppearance.interfaceStyle).frame(width: 0, height: 0))\n", "        // Polaris owns global window appearance.\n")
    a = text.index('                Section("面板外观") {')
    b = text.index('                Section("功能") {', a)
    text = text[:a] + text[b:]
    # Owner's 2026-12-07 UI correction: remove the entire About section from
    # the instrument settings, not its other functional sections or notices.
    a = text.index('                Section("关于") {\n')
    b = text.index('                    LabeledContent("本机地址", value: controller.localIP)\n                }\n', a)
    b += len('                    LabeledContent("本机地址", value: controller.localIP)\n                }\n')
    text = text[:a] + text[b:]
    if 'Section("关于")' in text:
        raise ValueError("Instrument About section still present")
    # Move the original diagnostic UI, not the log controller, into the host Mine page.
    text = replace_once(text, "                    RowDivider()\n                    logsRows\n", "")
    text = replace_once(text, '''                Text("NinebotDash v\\(controller.currentAppShortVersion)　开源免费，谨防倒卖")
                    .font(.caption)
                    .foregroundStyle(DS.textTertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
''', "")
    for state in ("    @State private var showLogs = false\n",
                  "    @State private var copiedLogHint = false\n",
                  "    @State private var exportedShareItem: ShareableURL?\n"):
        text = replace_once(text, state, "")
    share_sheet = """            .sheet(item: $exportedShareItem) { item in
                ActivityShareSheet(items: [item.url]) {
                    exportedShareItem = nil
                }
                .ignoresSafeArea()
            }
"""
    text = replace_once(text, share_sheet, "")
    a = text.index("    @ViewBuilder\n    private var logsRows: some View {")
    b = text.index("    // MARK: Bottom primary action", a)
    logs = text[a:b]
    # The dedicated logs screen has its own viewport, not the old inline 200pt panel.
    logs = replace_once(logs, "                    .frame(height: 200)", "                    .frame(minHeight: 240, maxHeight: .infinity)")
    text = text[:a] + text[b:]
    diagnostic_view = """
/// Original upstream diagnostic controls, hosted by Polaris's Mine tab.
struct PolarisNativeDiagnosticLogs: View {
    @ObservedObject var controller: DashboardController
    @State private var showLogs = true
    @State private var copiedLogHint = false
    @State private var exportedShareItem: ShareableURL?
    var body: some View {
        VStack(spacing: 0) { logsRows }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(DS.bg)
        .navigationTitle("诊断日志")
        .navigationBarTitleDisplayMode(.inline)
""" + share_sheet + """
    }

""" + logs + "}\n"
    # Keep access to the original private ListRow/SecondaryButton/share helpers.
    text = replace_once(text, "private struct ShareableURL: Identifiable, Equatable {",
                        diagnostic_view + "\nprivate struct ShareableURL: Identifiable, Equatable {")
    text = replace_once(text, 'Text("欢迎使用 NinebotDash")', 'Text("欢迎使用 Polaris")')
    text = replace_once(text, "添加「打开 NinebotDash」操作并保存", "添加「打开 Polaris」操作并保存")
    text = replace_once(text, "打开 App → NinebotDash", "打开 App → Polaris")
    text = replace_once(text, "本软件完全免费开源，不收取任何费用！", "NinebotDash 原项目免费开源，不收取任何费用！")
    colors = native_phone_colors(ROOT)
    for before, after in colors.items():
        text = replace_once(text, before, after)
    # 仪表尺寸选择：CarPlay 风格胶囊值 + Apple HIG 独立分组列表（支持搜索），
    # 同时通过 @AppStorage 绑定共享键 polaris.instrument.target，确保两侧即时同步。
    text = replace_once(
        text,
        '    @State private var navigationPath: [Subpage] = []',
        '    @State private var navigationPath: [Subpage] = []\n'
        '    @State private var polarisShowSizePicker = false\n'
        '    @AppStorage(PolarisInstrumentMenu.sharedKey) private var polarisSelectedTargetID = "auto"',
    )
    text = replace_once(
        text,
        """                    Menu {
                        ForEach(NinebotDashboardModel.groupedByBrand) { group in
                            Section(group.brand.displayName) {
                                ForEach(group.models) { model in
                                    Button {
                                        controller.dashboardModel = model
                                    } label: {
                                        Text(model.compactTitle)
                                        Text(model.pickerSubtitle)
                                        if model == controller.dashboardModel {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 12) {
                            SettingsLabel(
                                title: "仪表尺寸",
                                subtitle: controller.dashboardModel.pickerSubtitle,
                                icon: "display",
                                tint: DS.accent
                            )
                            Spacer(minLength: 8)
                            HStack(spacing: 4) {
                                Text(controller.dashboardModel.compactTitle)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(DS.accentText)
                                    .lineLimit(1)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .tint(.primary)""",
        """                    Button {
                        polarisShowSizePicker = true
                    } label: {
                        HStack(spacing: 12) {
                            SettingsLabel(
                                title: "仪表尺寸",
                                icon: "display",
                                tint: DS.accent
                            )
                            .layoutPriority(1)
                            .fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 8)
                            HStack(spacing: 5) {
                                Text(
                                    PolarisInstrumentMenu.displayTitle(
                                        for: polarisSelectedTargetID,
                                        fallback: controller.dashboardModel.compactTitle
                                    )
                                )
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DS.accentText)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .truncationMode(.tail)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(DS.accentText.opacity(0.75))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(DS.surfaceHigh, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .layoutPriority(0)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .tint(.primary)
                    .sheet(isPresented: $polarisShowSizePicker) {
                        PolarisInstrumentSizePickerSheet(
                            selectedID: polarisSelectedTargetID,
                            onSelect: { item in
                                polarisSelectedTargetID = item.id
                                PolarisInstrumentMenu.apply(item, controller: controller)
                            }
                        )
                    }""",
    )
    return text

def adapt_external_controller_view(text):
    text = replace_once(text, "    var embedsInNavigationStack: Bool = true\n", "    var embedsInNavigationStack: Bool = true\n    var hostScanOnEntry: Bool = false\n    @State private var hostEntryHandled = false\n")
    text = replace_once(text, '.navigationTitle("外接控制器")', '.navigationTitle("控制器设置")')
    text = replace_once(text, ".onAppear { syncDraftsFromConfig() }", """.onAppear {
            syncDraftsFromConfig()
            if hostScanOnEntry && !hostEntryHandled {
                hostEntryHandled = true
                // Preserve explicit brand selection for a controller not yet configured.
                // A configured/enabled controller can open its original scanner immediately.
                if controller.externalControllerConfig.enabled && !controller.isControllerActive {
                    showScannerSheet = true
                }
            }
        }""")
    text = replace_once(text, "                controller.selectExternalControllerDevice(device)",
                        "                guard controller.connectSelectedHostController(device) else { return }")
    text = replace_once(text, 'feedbackText = "已选择控制器：\\(device.name)"',
                        'feedbackText = "正在连接控制器：\\(device.name)"')
    # Keep the four live controller readings in its dedicated settings only.
    text = replace_once(text, '                        Text("控制器 \\(spd) | 功率 \\(pwr) | 电压 \\(volt)")',
                        '''                        Text("控制器 \\(spd) | 功率 \\(pwr) | 电压 \\(volt)")
                        let age = t.lastUpdatedAt.map { context.date.timeIntervalSince($0) }
                        let amps = age.map { (0...3).contains($0) } == true
                            ? t.lineCurrentAmps.flatMap { $0.isFinite ? $0 : nil } : nil
                        Text("电流 " + (amps.map { String(format: "%.1f A", $0) } ?? "-- A"))''')
    return text

def adapt_controller(text):
    text = text.replace("设置 → 外接控制器", "设备 → 控制器").replace("「电量设置」", "「设备 → 电量来源设置」")
    text = replace_once(text, "    func selectExternalControllerDevice(_ device: BLEDiscoveredDevice) {", """    func connectSelectedHostController(_ device: BLEDiscoveredDevice) -> Bool {
        guard !isControllerActive, !device.isNinebotCandidate else { return false }
        stopExternalControllerScan()
        selectExternalControllerDevice(device)
        var next = externalControllerConfig
        next.enabled = true
        updateExternalControllerConfig(next)
        connectExternalController(disableDemoImmediately: false)
        return true
    }

    func selectExternalControllerDevice(_ device: BLEDiscoveredDevice) {""")
    # Module-boundary fix: initialize from the very same upstream streamer.
    text = replace_once(text, "    @Published var streamStats = NinebotStreamStats()", "    @Published var streamStats: NinebotStreamStats")
    text = replace_once(text, "    private let streamer = NinebotStreamer()", "    private let streamer: NinebotStreamer\n    private let hostBattery: PolarisHostBatteryFeed\n    private let hostProjection: PolarisProjectionHooks\n    private var releaseHostProjection: (() -> Void)?\n    @Published private(set) var hostProjectionDraining = false")
    # 投屏断线看门狗：车机中途关机时上游不会停止推流，
    # 重新开机后仪表收到无握手的数据会卡在启动界面，必须在失联时彻底停流并重新握手。
    text = replace_once(text, "    private var vehicleBootGuard = NinebotVehicleBootGuard()",
        """    private var vehicleBootGuard = NinebotVehicleBootGuard()
    // Polaris: 独立于九号 BLE 的三场景自适应投屏看门狗（90s 短离车保活 + 10930 轻探活 + 持久化续投）
    private var polarisWatchdogTimer: Timer?
    private var polarisSessionStartAt: TimeInterval = 0
    private var polarisSessionHadFrames = false
    private var polarisLastFramesSent: UInt64 = 0
    private var polarisLastFrameProgressAt: TimeInterval = 0
    private var polarisStreamWatchdogArmed = false
    private var polarisLastStreamLocalIP: String = ""
    private var polarisLastStreamSubnet: String = ""
    private var polarisLastStreamTargetIP: String = ""
    private var polarisResumeAfterReconnect = false
    private var polarisReconnectReadyAt: TimeInterval = 0
    private var polarisDropAtUptime: TimeInterval = 0
    private var polarisAwaySinceUptime: TimeInterval? = nil
    private var polarisPortDownSinceUptime: TimeInterval? = nil
    private var polarisPortOnlineSinceUptime: TimeInterval? = nil
    private var polarisSawPortOffline = false
    private var polarisLastPortProbeAt: TimeInterval = 0
    private var polarisPortProbeInFlight = false
    private var polarisExitVerifyTask: Task<Void, Never>? = nil
    private var polarisGraceKeepAliveHeld = false
    private var polarisAutoResumeAttempts = 0
    private var polarisLastLoggedProbeTarget: String = ""
    private var polarisPowerOffDeferLogged = false
    private var polarisPoweredOffSinceUptime: TimeInterval? = nil
    private var polarisDisconnectedSinceUptime: TimeInterval? = nil
    /// Polaris: 状态驱动的后台无感「关闭再开启」与 10 分钟等待上限
    private var polarisUserWantsProjection = false
    private var polarisSilentWaiting = false
    private var polarisSilentDraining = false
    private var polarisWaitStartedAtUptime: TimeInterval? = nil
    private var polarisLastObservedPowerEpoch: UInt64 = 0
    private var polarisSawPowerOnInSession = false
    private var polarisSawPowerOffDuringSession = false
    private var polarisLastPowerEdgeRestartAt: TimeInterval = 0
    @Published var polarisNiuStreaming = false
    @Published var polarisNiuStatusText = ""
    private var polarisIsNiuSelected: Bool {
        PolarisInstrumentMenu.selectedNiuItem != nil
    }""")
    text = replace_once(text, "    deinit {\n        wifiMonitor.cancel()\n        wifiPollTimer?.invalidate()",
        "    deinit {\n        wifiMonitor.cancel()\n        wifiPollTimer?.invalidate()\n        polarisWatchdogTimer?.invalidate()\n        polarisExitVerifyTask?.cancel()")
    text = replace_once(text, "    init() {\n        UIDevice.current.isBatteryMonitoringEnabled = true", """    init(hostBattery: PolarisHostBatteryFeed, hostProjection: PolarisProjectionHooks, hostBLE: PolarisBLEHooks) {
        let streamer = NinebotStreamer()
        self.streamer = streamer
        self.streamStats = streamer.stats
        self.hostBattery = hostBattery
        self.hostProjection = hostProjection
        UIDevice.current.isBatteryMonitoringEnabled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // 冷启动默认绝不私自用上次遗留意图自动开投；仅当用户显式开启了自动联动开关时才恢复。
            if self.autoConnectAndCastOnDashboardWiFi {
                self.polarisRestorePersistedResumeIfNeeded()
            } else {
                self.hostProjection.clearNativeResumeIntent()
            }
        }""")
    text = replace_once(text, "    private let batteryResolver = BatteryTelemetryResolver()", "    private let batteryResolver = BatteryTelemetryResolver()\n    private let hostBattery: PolarisHostBatteryFeed\n    private let niuSubmitFrame: @Sendable (CVPixelBuffer) -> Void\n    private var niuStreaming = false")
    text = replace_once(text, "    func resetFrameGate() {", "    func updateNiuStreaming(_ active: Bool) {\n        lock.withLock { niuStreaming = active }\n    }\n\n    func resetFrameGate() {")
    text = replace_once(text, "        tileProcessor: DarkMapTileProcessor\n    ) {", "        tileProcessor: DarkMapTileProcessor,\n        hostBattery: PolarisHostBatteryFeed,\n        niuSubmitFrame: @escaping @Sendable (CVPixelBuffer) -> Void\n    ) {")
    text = replace_once(text, "        self.tileProcessor = tileProcessor", "        self.tileProcessor = tileProcessor\n        self.hostBattery = hostBattery\n        self.niuSubmitFrame = niuSubmitFrame")
    text = replace_once(text, "        tileProcessor: tileProcessor\n    )", "        tileProcessor: tileProcessor,\n        hostBattery: hostBattery,\n        niuSubmitFrame: hostProjection.niuSubmitFrame\n    )")
    text = replace_once(text,
        "        let (curThemeDesc, curModel, curDemo, curDemoNav, curDemoTire, curRangeMode, curPreferBLE, curCtrlCfg, curBmsCfg, curMaxScale, curStreaming, curAntiPreempt, curForeground, curTarget, curBat, curChg, curBatCfg, curXiaoha, curAmapKey, curDarkMap, curSimpleNav) = lock.withLock {",
        "        var curNiuStreaming = false\n        let (curThemeDesc, curModel, curDemo, curDemoNav, curDemoTire, curRangeMode, curPreferBLE, curCtrlCfg, curBmsCfg, curMaxScale, curStreaming, curAntiPreempt, curForeground, curTarget, curBat, curChg, curBatCfg, curXiaoha, curAmapKey, curDarkMap, curSimpleNav) = lock.withLock {\n            curNiuStreaming = niuStreaming")
    text = replace_once(text,
        "        let streamerReady = curStreaming && streamer.acceptsVideoFrames",
        "        let streamerReady = curStreaming && (curNiuStreaming || streamer.acceptsVideoFrames)")
    text = replace_once(text,
        "                streamer.noteRenderMs(renderer.lastRenderMs)\n                streamer.submitFrame(pb)",
        "                if curNiuStreaming {\n                    niuSubmitFrame(pb)\n                } else {\n                    streamer.noteRenderMs(renderer.lastRenderMs)\n                    streamer.submitFrame(pb)\n                }")
    text = replace_once(text,
        "        let streamerReady = isStreamingToNinebot && streamer.acceptsVideoFrames",
        "        let streamerReady = isStreamingToNinebot && (polarisNiuStreaming || streamer.acceptsVideoFrames)")
    # Both the live and gallery paths go through the existing arbiter and resolver.
    # Base BMS/meter takes precedence when present; no new BLE poller.
    before = """            let bmsConnected = bmsStateSnapshot.isConnected
            let bmsTel = smartBMSClient.telemetry
            let bmsPowerFallback: Double? = (curBmsCfg.enabled && curBmsCfg.usePowerFallbackWhenNoVehicleOrController && bmsConnected)"""
    after = """            let hostSample = hostBattery.read(now: Date(), uptime: now)
            let bmsConnected = hostSample != nil || bmsStateSnapshot.isConnected
            let bmsTel = hostSample?.telemetry ?? smartBMSClient.telemetry
            let bmsEnabled = hostSample != nil || curBmsCfg.enabled
            let bmsPowerFallback: Double? = (bmsEnabled && curBmsCfg.usePowerFallbackWhenNoVehicleOrController && bmsConnected)"""
    if text.count(before) != 2:
        raise ValueError("Original BMS input points changed")
    text = text.replace(before, after)
    before = "                bmsEnabled: curBmsCfg.enabled,"
    if text.count(before) != 2:
        raise ValueError("Original resolver input points changed")
    text = text.replace(before, "                bmsEnabled: bmsEnabled,")
    before = "                if case .connected(let name) = bmsStateSnapshot { return name }"
    if text.count(before) != 2:
        raise ValueError("Original battery source label changed")
    text = text.replace(before, "                if let hostSample { return hostSample.source }\n" + before)
    text = replace_once(text,
        "    private var lastBLEHistoryAt: Double = 0",
        "    private var lastBLEHistoryAt: Double = 0\n    private var polarisIntegratedTripKm: Double = 0")
    trip_target = """        }

        snap.vehicleBatteryPercent = resolvedBat.percent
        snap.vehicleBatteryVoltage = resolvedBat.voltageVolts
        snap.batterySourceKind = resolvedBat.sourceKind
        snap.batteryNominalVoltage = resolvedBat.nominalVoltage
        snap.batteryIsEstimated = resolvedBat.isEstimated"""
    trip_replacement = trip_target + """

        // Polaris：GPS 未产出 TRIP 时，使用外控/BLE 实时车速积分兜底，避免主题 TRIP 为空。
        if !curDemo, dt > 0, dt <= 5.0, snap.speedKmh >= 1.5, snap.speedKmh.isFinite {
            polarisIntegratedTripKm += (snap.speedKmh * dt) / 3600.0
        }
        if !curDemo, snap.tripDistanceKm <= 0.001, polarisIntegratedTripKm > 0 {
            snap.tripDistanceKm = polarisIntegratedTripKm
        }"""
    text = replace_once(text, trip_target, trip_replacement)
    preview_trip_target = """        }
        snap.vehicleBatteryPercent = resolvedBat.percent
        snap.vehicleBatteryVoltage = resolvedBat.voltageVolts
        snap.batterySourceKind = resolvedBat.sourceKind
        snap.batteryNominalVoltage = resolvedBat.nominalVoltage
        snap.batteryIsEstimated = resolvedBat.isEstimated"""
    preview_trip_replacement = preview_trip_target + """
        if !curDemo, snap.tripDistanceKm <= 0.001, polarisIntegratedTripKm > 0 {
            snap.tripDistanceKm = polarisIntegratedTripKm
        }"""
    text = replace_once(text, preview_trip_target, preview_trip_replacement)
    text = replace_once(text, "    private let bleTransport = CoreBluetoothTransport()", "    private let bleTransport: CoreBluetoothTransport\n    private var hostRuntimeClosed = false")
    text = replace_once(text, "        self.hostProjection = hostProjection\n        UIDevice", "        self.hostProjection = hostProjection\n        self.bleTransport = CoreBluetoothTransport(hostBLE: hostBLE)\n        let hostAudioActive = hostProjection.isHostAudioActive\n        AudioSessionCoordinator.shared.setHostAudioActiveProvider(hostAudioActive)\n        UIDevice")
    text = replace_once(text, "    func evaluateDashboardWiFiAutoTrigger(reason: String) {", "    func evaluateDashboardWiFiAutoTrigger(reason: String) {\n        guard !hostRuntimeClosed else { return }")
    text = replace_once(text, "    func evaluateDashboardWiFiAutoTrigger(reason: String) {\n        guard !hostRuntimeClosed else { return }", """    /// Polaris：提取有效 IPv4 的 /24 网段前缀（如 192.168.0.），非有效 IPv4 返回空串。
    private func polarisSubnetPrefix(_ ip: String) -> String {
        let parts = ip.split(separator: ".")
        guard parts.count == 4, parts.allSatisfy({ UInt8($0) != nil }) else { return "" }
        return "\\(parts[0]).\\(parts[1]).\\(parts[2])."
    }

    /// Polaris：极核/九号通用投屏看门狗定时器（彻底独立于上游九号 BLE `hasEverConnectedBLE` 与省电开关），
    /// 只要处于推流中、等待回连中或车机退屏守候态即每 2 秒巡检一次，确保车机关机/离车立刻停流，回来开机自动重投。
    private func syncPolarisWatchdogTimer() {
        let shouldWatch = !hostRuntimeClosed && (isStreamingToNinebot || polarisResumeAfterReconnect || stoppedByDashboardExitForWiFiKey != nil)
        if shouldWatch {
            guard polarisWatchdogTimer == nil else { return }
            polarisWatchdogTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.polarisCheckStreamLiveness(now: ProcessInfo.processInfo.systemUptime)
                }
            }
        } else {
            polarisWatchdogTimer?.invalidate()
            polarisWatchdogTimer = nil
        }
    }

    /// Polaris：三场景自适应时序参数（与 CarPlay 侧 ProjectionResumePolicy 保持一致）
    private static let polarisOldSessionCooldownSec: TimeInterval = 11.0
    private static let polarisAwayKeepAliveGraceSec: TimeInterval = 90.0
    private static let polarisWaitTimeoutSec: TimeInterval = 10.0 * 60.0
    private static let polarisPowerEdgeDebounceSec: TimeInterval = 6.0
    private static let polarisPeerExitVerifyDelaySec: TimeInterval = 3.0
    private static func polarisProbeIntervalSec(elapsedSinceDrop: TimeInterval) -> TimeInterval {
        if elapsedSinceDrop < 120.0 { return 5.0 }
        if elapsedSinceDrop < 600.0 { return 12.0 }
        return 20.0
    }
    private static func polarisRetryCooldownSec(attempt: Int) -> TimeInterval {
        let schedule: [TimeInterval] = [6.0, 10.0, 15.0, 20.0, 30.0]
        guard attempt >= 1 else { return 6.0 }
        return schedule[min(attempt - 1, schedule.count - 1)]
    }

    private func polarisEffectiveTargetIP(wifiIP: String) -> String {
        let liveSubnet = polarisSubnetPrefix(wifiIP)
        let savedSubnet = polarisSubnetPrefix(polarisLastStreamTargetIP)
        if !liveSubnet.isEmpty {
            if !savedSubnet.isEmpty && savedSubnet == liveSubnet {
                return polarisLastStreamTargetIP
            }
            return liveSubnet + "1"
        }
        if !polarisLastStreamSubnet.isEmpty {
            if !savedSubnet.isEmpty && savedSubnet == polarisLastStreamSubnet {
                return polarisLastStreamTargetIP
            }
            return polarisLastStreamSubnet + "1"
        }
        return polarisLastStreamTargetIP
    }

    private var polarisUsesPXC10930: Bool {
        if polarisIsNiuSelected || polarisNiuStreaming { return false }
        return dashboardModel.brand != .ninebot
    }

    /// 车辆是否正在行驶中：改装外接控制器（如速牛）骑行时云端 lockStatus 可能滞后或常驻 0，
    /// 只要车速有效即视为运行中，绝不误杀正常推流或死锁自动重连。
    private var polarisVehicleIsMoving: Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if let ctrlSpeed = controllerTelemetry.freshSpeedKmh(at: now, now: Date()), ctrlSpeed >= 1.5 {
            return true
        }
        if let bleSpeed = bleTelemetry.speedKmh, bleSpeed >= 1.5 {
            return true
        }
        let gpsSpeed = sensorProvider.currentSnapshot(
            dashboardConnected: streamer.stats.isConnected,
            maxScaleKmh: maxScaleKmh,
            batteryLevel: Double(UIDevice.current.batteryLevel),
            isCharging: UIDevice.current.batteryState == .charging
        ).speedKmh
        return gpsSpeed >= 2.5
    }

    /// Polaris：仅当用户显式开启了「连上车机 Wi-Fi 自动联动」开关时，冷启动才从持久化意图恢复守候；
    /// 否则新打开 App 尚未点击「开始投屏」前绝不擅自自动向车机投屏。
    private func polarisRestorePersistedResumeIfNeeded() {
        guard autoConnectAndCastOnDashboardWiFi else { return }
        guard !hostRuntimeClosed, !isStreamingToNinebot, !polarisResumeAfterReconnect,
              userManuallyStoppedForWiFiKey == nil, stoppedByDashboardExitForWiFiKey == nil else { return }
        guard let saved = hostProjection.loadNativeResumeIntent() else { return }
        let subnet = saved.subnet.isEmpty ? polarisSubnetPrefix(saved.dashboardIP) : saved.subnet
        guard !subnet.isEmpty || !saved.dashboardIP.isEmpty else { return }
        if !subnet.isEmpty { polarisLastStreamSubnet = subnet }
        if !saved.dashboardIP.isEmpty { polarisLastStreamTargetIP = saved.dashboardIP }
        polarisResumeAfterReconnect = true
        polarisSawPortOffline = true
        polarisPortOnlineSinceUptime = nil
        polarisAutoResumeAttempts = 0
        appendLog("已开启自动联动且检测到上次仪表投屏未手动停止，连回车机热点且 10930 就绪后将自动续投", category: "NINEBOT")
        syncPolarisWatchdogTimer()
    }

    /// Polaris：与 CarPlay 侧 ProjectionResumePolicy 对齐的跨会话保活宽限策略：
    /// - 手机仍在车机 /24 网段（人还在车旁，只是车机关机）→ 永不释放保活，持续守候车机开机自动重连；
    /// - 手机已离开车机网段 → 存在续投意图时放宽到 15 分钟（覆盖「关机→掉出热点→再开机」），超期后释放省电并落盘续投意图。
    private func polarisReleaseGraceKeepAliveIfNeeded(now: TimeInterval, wifiIP: String) {
        guard polarisGraceKeepAliveHeld else { return }
        let liveSubnet = polarisSubnetPrefix(wifiIP)
        if !liveSubnet.isEmpty && !polarisLastStreamSubnet.isEmpty && liveSubnet == polarisLastStreamSubnet {
            return
        }
        let isActive = UIApplication.shared.applicationState == .active
        let awayElapsed = polarisAwaySinceUptime.map { now - $0 }
        let downElapsed = polarisPortDownSinceUptime.map { now - $0 }
        let hasIntent = polarisResumeAfterReconnect || hostProjection.loadNativeResumeIntent() != nil
        let grace: TimeInterval = hasIntent ? max(Self.polarisAwayKeepAliveGraceSec, Self.polarisWaitTimeoutSec) : Self.polarisAwayKeepAliveGraceSec
        let shouldStop = (awayElapsed ?? 0) >= grace
            || (!isActive && (downElapsed ?? 0) >= grace)
        guard shouldStop else { return }
        polarisGraceKeepAliveHeld = false
        keepAlive.stop()
        let target = polarisEffectiveTargetIP(wifiIP: wifiIP)
        if !polarisLastStreamSubnet.isEmpty || !target.isEmpty {
            hostProjection.saveNativeResumeIntent(polarisLastStreamSubnet, target)
        }
        appendLog("离开车机已超保活宽限，已释放后台保活省电（回来连网打开 App 自动续投）", category: "NINEBOT")
    }

    /// Polaris：收到车机退屏信号后延迟 3 秒与 7 秒轻探 10930（并结合云端锁车态），精准区分「车机关机重启（热点常驻）」与「用户按 Back 退回主页」。
    private func polarisVerifyDashboardExitAfterDelay(targetIP: String) {
        polarisExitVerifyTask?.cancel()
        guard polarisUsesPXC10930, !targetIP.isEmpty else { return }
        polarisExitVerifyTask = Task { @MainActor [weak self] in
            let checkpoints: [TimeInterval] = [Self.polarisPeerExitVerifyDelaySec, 4.0]
            for waitSec in checkpoints {
                try? await Task.sleep(nanoseconds: UInt64(waitSec * 1_000_000_000))
                guard !Task.isCancelled, let self,
                      !self.hostRuntimeClosed, !self.isStreamingToNinebot,
                      self.stoppedByDashboardExitForWiFiKey != nil else { return }
                let wifiIP = LocalNetworkAddress.wifiIPv4() ?? ""
                let onSubnet = !self.polarisLastStreamSubnet.isEmpty && self.polarisSubnetPrefix(wifiIP) == self.polarisLastStreamSubnet
                let probeIP = self.polarisEffectiveTargetIP(wifiIP: wifiIP)
                var portStillUp = false
                if onSubnet && !probeIP.isEmpty {
                    portStillUp = await self.hostProjection.probeDashboardPort(probeIP, 10930)
                }
                guard !Task.isCancelled, !self.hostRuntimeClosed, !self.isStreamingToNinebot,
                      self.stoppedByDashboardExitForWiFiKey != nil else { return }
                // 以本地网络与 10930 端口实测为准，绝不被滞后云端锁车态误导
                if !onSubnet || !portStillUp {
                    let now = ProcessInfo.processInfo.systemUptime
                    self.stoppedByDashboardExitForWiFiKey = nil
                    self.polarisResumeAfterReconnect = !self.polarisLastStreamSubnet.isEmpty
                    self.polarisSawPortOffline = true
                    self.polarisPortOnlineSinceUptime = nil
                    self.polarisPortDownSinceUptime = now
                    self.polarisAutoResumeAttempts = 0
                    self.polarisDropAtUptime = now
                    self.polarisLastLoggedProbeTarget = ""
                    self.polarisReconnectReadyAt = now
                    self.appendLog("断开复检确认车机关机/重启（目标 \\(probeIP):10930，可达=\\(portStillUp)，同网段=\\(onSubnet)），进入自动续投守候", category: "NINEBOT")
                    self.syncPolarisWatchdogTimer()
                    return
                }
            }
            guard !Task.isCancelled, let self,
                  !self.hostRuntimeClosed, !self.isStreamingToNinebot,
                  self.stoppedByDashboardExitForWiFiKey != nil else { return }
            self.polarisGraceKeepAliveHeld = false
            self.keepAlive.stop()
            self.appendLog("断开 7 秒复检 10930 仍在线，确认为车机主动退回主页（不强抢屏幕，离车或关机重启后解锁自动续投）", category: "NINEBOT")
        }
    }

    /// Polaris：在后台无感地完成「关闭再开启」的清理阶段（彻底销毁旧 socket/编码器，但不修改前台 `isStreamingToNinebot`，
    /// 不释放会话锁，不停静音保活），用户前台无任何闪断感；并开始 10 分钟等待必要条件计时。
    private func polarisEnterSilentWait(reason: String, now: TimeInterval, wifiIP: String, ipDropped: Bool, sawPortDown: Bool) {
        guard !hostRuntimeClosed, polarisUserWantsProjection else { return }
        polarisPoweredOffSinceUptime = nil
        polarisDisconnectedSinceUptime = nil
        let cooldown: TimeInterval = (sawPortDown && polarisAutoResumeAttempts == 0)
            ? 0.0
            : (polarisAutoResumeAttempts == 0 ? Self.polarisOldSessionCooldownSec : Self.polarisRetryCooldownSec(attempt: polarisAutoResumeAttempts))
        polarisLastFrameProgressAt = now
        polarisStreamWatchdogArmed = false
        polarisSessionHadFrames = false
        polarisLastStreamLocalIP = ""
        polarisResumeAfterReconnect = !polarisLastStreamSubnet.isEmpty
        polarisSilentWaiting = true
        polarisSawPowerOnInSession = false
        polarisSawPowerOffDuringSession = false
        polarisDropAtUptime = now
        polarisReconnectReadyAt = now + cooldown
        polarisPortOnlineSinceUptime = nil
        polarisLastPortProbeAt = 0
        polarisLastLoggedProbeTarget = ""
        if polarisWaitStartedAtUptime == nil {
            polarisWaitStartedAtUptime = now
        }
        if ipDropped {
            polarisAwaySinceUptime = now
            polarisAutoResumeAttempts = 0
        }
        if sawPortDown {
            polarisSawPortOffline = true
            polarisPortDownSinceUptime = now
        }
        let target = polarisEffectiveTargetIP(wifiIP: wifiIP)
        if !polarisLastStreamSubnet.isEmpty || !target.isEmpty {
            hostProjection.saveNativeResumeIntent(polarisLastStreamSubnet, target)
        }
        appendLog("\\(reason)（前台保持投屏态，后台无感重置重连，最长等待 10 分钟）", category: "NINEBOT")
        if !polarisSilentDraining {
            polarisSilentDraining = true
            streamer.polarisStopAllAndDrain(sendPeerStop: false) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.polarisSilentDraining = false
                }
            }
        }
        autoTriggeredForWiFiKey = nil
        pendingAutoCastWiFiKey = nil
        lastBlockedAutoTriggerLogKey = nil
        lastIdle5013Reachable = nil
        vehicleBootGuard.armBootSettle(now: now)
        syncPolarisWatchdogTimer()
    }

    /// Polaris：后台无感重启推流管线（复用当前 `isStreamingToNinebot = true` 与会话锁，绝不触发前台停止/启动闪烁）。
    private func polarisPerformSilentRestart(wifiIP: String) {
        guard !hostRuntimeClosed, polarisUserWantsProjection, isStreamingToNinebot, !polarisSilentDraining else { return }
        let startSubnet = polarisSubnetPrefix(wifiIP)
        if !startSubnet.isEmpty {
            polarisLastStreamLocalIP = wifiIP
            polarisLastStreamSubnet = startSubnet
        }
        let cleanedIP = targetIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveStartIP: String = {
            if polarisUsesPXC10930, !startSubnet.isEmpty {
                if polarisSubnetPrefix(cleanedIP) == startSubnet { return cleanedIP }
                if polarisSubnetPrefix(polarisLastStreamTargetIP) == startSubnet { return polarisLastStreamTargetIP }
                return startSubnet + "1"
            }
            return polarisSubnetPrefix(cleanedIP) == startSubnet && !startSubnet.isEmpty
                ? cleanedIP
                : (!startSubnet.isEmpty ? (startSubnet + "1") : cleanedIP)
        }()
        let streamTargetIP = (polarisUsesPXC10930 && !effectiveStartIP.isEmpty) ? effectiveStartIP : cleanedIP
        polarisSilentWaiting = false
        polarisSessionStartAt = ProcessInfo.processInfo.systemUptime
        polarisSessionHadFrames = false
        polarisStreamWatchdogArmed = false
        polarisLastFrameProgressAt = polarisSessionStartAt
        polarisLastLoggedProbeTarget = ""
        polarisPoweredOffSinceUptime = nil
        polarisDisconnectedSinceUptime = nil
        polarisLastObservedPowerEpoch = hostProjection.vehiclePowerEpoch()
        polarisSawPowerOnInSession = (hostProjection.vehiclePowerState() == 1)
        polarisSawPowerOffDuringSession = false
        if !effectiveStartIP.isEmpty { polarisLastStreamTargetIP = effectiveStartIP }
        pipeline.resetFrameGate()
        pipeline.update(streaming: true, targetIP: streamTargetIP)
        streamer.setPowerSavingEnabled(powerSavingEnabled)
        activeStreamStartGen = streamer.start(targetIP: streamTargetIP, model: dashboardModel, fps: targetFps)
        polarisLastFramesSent = streamer.stats.framesSent
        appendLog("后台无感重新建立仪表投屏连接：\\(streamTargetIP)（第 \\(polarisAutoResumeAttempts) 次）", category: "NINEBOT")
    }

    /// Polaris：三场景自适应投屏断联检测与安全回连看门狗。
    /// 1) 只要用户已点击「开始投屏」，持续监测三大核心必要条件（Wi-Fi 网段 / 车机开机沿 / 10930 端口）；
    /// 2) 车机关机→开机（开机沿）或 Wi-Fi 离开→连回或停帧时，在后台无感执行「关闭再开启」（前台不闪断）；
    /// 3) 若连续 10 分钟仍等不到必要条件恢复，则彻底自动关闭投屏并释放保活。
    func polarisCheckStreamLiveness(now: TimeInterval) {
        guard !hostRuntimeClosed else { return }
        if polarisNiuStreaming { return }
        polarisRestorePersistedResumeIfNeeded()
        let wifiIP = LocalNetworkAddress.wifiIPv4() ?? ""

        // 10 分钟等待必要条件上限：超时自动彻底关闭投屏
        if polarisUserWantsProjection, polarisSilentWaiting,
           let waitStart = polarisWaitStartedAtUptime,
           now - waitStart >= Self.polarisWaitTimeoutSec {
            appendLog("等待车机投屏必要条件（Wi-Fi / 车机开机 / 10930）超过 10 分钟，自动关闭投屏", category: "NINEBOT")
            stopNinebotStreaming(recordManualStop: true)
            return
        }

        // 后台无感等待态：持续监测 Wi-Fi + 车辆开机沿 + 10930 端口，任一核心条件恢复即无缝重连
        if isStreamingToNinebot && polarisSilentWaiting {
            guard !polarisSilentDraining else { return }
            let currentSubnet = polarisSubnetPrefix(wifiIP)
            let onSubnet = !currentSubnet.isEmpty && (polarisLastStreamSubnet.isEmpty || currentSubnet == polarisLastStreamSubnet)
            hostProjection.refreshVehiclePowerState()
            let epoch = hostProjection.vehiclePowerEpoch()
            if epoch > polarisLastObservedPowerEpoch {
                polarisLastObservedPowerEpoch = epoch
                if onSubnet {
                    appendLog("等待期间检测到车辆开机沿 #\\(epoch)，立即探测 10930 准备无感重连", category: "NINEBOT")
                    polarisReconnectReadyAt = 0
                    polarisLastPortProbeAt = 0
                    polarisPortOnlineSinceUptime = nil
                    polarisAutoResumeAttempts = 0
                    polarisSawPortOffline = true
                }
            }
            if !onSubnet {
                if polarisAwaySinceUptime == nil { polarisAwaySinceUptime = now }
                polarisPortOnlineSinceUptime = nil
                polarisAutoResumeAttempts = 0
                return
            }
            polarisAwaySinceUptime = nil
            if !polarisSawPortOffline || polarisAutoResumeAttempts > 0 {
                guard now >= polarisReconnectReadyAt else { return }
            }
            let probeIP = polarisEffectiveTargetIP(wifiIP: wifiIP)
            if polarisUsesPXC10930 && !probeIP.isEmpty {
                if polarisPortOnlineSinceUptime == nil {
                    let elapsed = polarisDropAtUptime > 0 ? max(0, now - polarisDropAtUptime) : 0
                    let probeGap = Self.polarisProbeIntervalSec(elapsedSinceDrop: elapsed)
                    if polarisLastPortProbeAt > 0, now - polarisLastPortProbeAt < probeGap {
                        return
                    }
                    guard !polarisPortProbeInFlight else { return }
                    polarisLastPortProbeAt = now
                    polarisPortProbeInFlight = true
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        let reachable = await self.hostProjection.probeDashboardPort(probeIP, 10930)
                        self.polarisPortProbeInFlight = false
                        guard !self.hostRuntimeClosed, self.isStreamingToNinebot,
                              self.polarisSilentWaiting, !self.polarisSilentDraining else { return }
                        let t = ProcessInfo.processInfo.systemUptime
                        if !reachable {
                            self.polarisSawPortOffline = true
                            self.polarisPortOnlineSinceUptime = nil
                            if self.polarisPortDownSinceUptime == nil { self.polarisPortDownSinceUptime = t }
                            if self.polarisAutoResumeAttempts > 0 { self.polarisAutoResumeAttempts = 0 }
                            if self.polarisLastLoggedProbeTarget != probeIP {
                                self.polarisLastLoggedProbeTarget = probeIP
                                self.appendLog("10930 轻探活等待中（目标 \\(probeIP):10930 暂未就绪，本机 \\(wifiIP)）", category: "NINEBOT")
                            }
                            return
                        }
                        self.polarisPortDownSinceUptime = nil
                        self.polarisPortOnlineSinceUptime = t
                        self.polarisLastLoggedProbeTarget = ""
                        let settle = self.polarisSawPortOffline ? 2.5 : 1.5
                        self.appendLog("车机投屏服务（\\(probeIP):10930）已就绪，\\(String(format: "%.1f", settle)) 秒后后台无感重连", category: "NINEBOT")
                    }
                    return
                }
                let settleSec: TimeInterval = polarisSawPortOffline ? 2.5 : 1.5
                guard now >= (polarisPortOnlineSinceUptime ?? now) + settleSec else { return }
            }
            polarisAutoResumeAttempts += 1
            let nextCooldown = Self.polarisRetryCooldownSec(attempt: polarisAutoResumeAttempts)
            polarisReconnectReadyAt = now + nextCooldown
            polarisPortOnlineSinceUptime = nil
            refreshLocalIP()
            polarisPerformSilentRestart(wifiIP: wifiIP)
            return
        }

        if !isStreamingToNinebot {
            polarisStreamWatchdogArmed = false
            polarisSessionHadFrames = false
            polarisLastStreamLocalIP = ""
            if userManuallyStoppedForWiFiKey != nil {
                polarisResumeAfterReconnect = false
                polarisAutoResumeAttempts = 0
                polarisAwaySinceUptime = nil
                polarisPortDownSinceUptime = nil
                polarisPortOnlineSinceUptime = nil
                polarisSawPortOffline = false
                if polarisGraceKeepAliveHeld {
                    polarisGraceKeepAliveHeld = false
                    keepAlive.stop()
                }
                syncPolarisWatchdogTimer()
                return
            }
            // 车机侧按 Back 主动退回主页：不强抢车机屏幕；若离车或后续 10930 下线（车机关机），自动解锁续投
            if stoppedByDashboardExitForWiFiKey != nil {
                let currentSubnet = polarisSubnetPrefix(wifiIP)
                if currentSubnet.isEmpty || currentSubnet != polarisLastStreamSubnet {
                    stoppedByDashboardExitForWiFiKey = nil
                    polarisAwaySinceUptime = now
                    polarisSawPortOffline = true
                    polarisPortOnlineSinceUptime = nil
                    polarisAutoResumeAttempts = 0
                    polarisResumeAfterReconnect = !polarisLastStreamSubnet.isEmpty
                    appendLog("已离开车机热点，解锁下次回到车旁自动续投", category: "NINEBOT")
                } else if polarisUsesPXC10930, !polarisPortProbeInFlight, now - polarisLastPortProbeAt >= 3.0 {
                    let probeIP = polarisEffectiveTargetIP(wifiIP: wifiIP)
                    if !probeIP.isEmpty {
                        polarisLastPortProbeAt = now
                        polarisPortProbeInFlight = true
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            let stillUp = await self.hostProjection.probeDashboardPort(probeIP, 10930)
                            self.polarisPortProbeInFlight = false
                            guard !self.hostRuntimeClosed, !self.isStreamingToNinebot,
                                  self.stoppedByDashboardExitForWiFiKey != nil else { return }
                            if !stillUp {
                                let t = ProcessInfo.processInfo.systemUptime
                                self.stoppedByDashboardExitForWiFiKey = nil
                                self.polarisResumeAfterReconnect = !self.polarisLastStreamSubnet.isEmpty
                                self.polarisSawPortOffline = true
                                self.polarisPortDownSinceUptime = t
                                self.polarisPortOnlineSinceUptime = nil
                                self.polarisAutoResumeAttempts = 0
                                self.polarisReconnectReadyAt = t
                                self.polarisLastLoggedProbeTarget = ""
                                self.appendLog("检测到车机关机（目标 \\(probeIP):10930 无响应），下次开机将自动恢复仪表投屏", category: "NINEBOT")
                                self.syncPolarisWatchdogTimer()
                            }
                        }
                    }
                }
                syncPolarisWatchdogTimer()
                return
            }
            guard polarisResumeAfterReconnect, !hostProjectionDraining else {
                syncPolarisWatchdogTimer()
                return
            }
            let currentSubnet = polarisSubnetPrefix(wifiIP)
            if currentSubnet.isEmpty || currentSubnet != polarisLastStreamSubnet {
                // 场景 3 / 场景 2：手机已离开车机 Wi-Fi 覆盖
                if polarisAwaySinceUptime == nil { polarisAwaySinceUptime = now }
                polarisPortOnlineSinceUptime = nil
                polarisAutoResumeAttempts = 0
                polarisReleaseGraceKeepAliveIfNeeded(now: now, wifiIP: wifiIP)
                return
            }

            // 已在车机热点网段内
            polarisAwaySinceUptime = nil
            // 同步刷新车辆开关机状态（仅记录日志，绝不阻断 10930 就绪后的自动重连）
            hostProjection.refreshVehiclePowerState()
            // 若已确认车机端口掉线过（车机关机冷启动，旧会话已清空），不再死等 11s 冷却，立即允许轻探 10930
            if !polarisSawPortOffline {
                guard now >= polarisReconnectReadyAt else { return }
            } else if polarisAutoResumeAttempts > 0 {
                guard now >= polarisReconnectReadyAt else { return }
            }

            let probeIP = polarisEffectiveTargetIP(wifiIP: wifiIP)
            if polarisUsesPXC10930 && !probeIP.isEmpty {
                if polarisPortOnlineSinceUptime == nil {
                    let elapsed = polarisDropAtUptime > 0 ? max(0, now - polarisDropAtUptime) : 0
                    let probeGap = Self.polarisProbeIntervalSec(elapsedSinceDrop: elapsed)
                    if polarisLastPortProbeAt > 0, now - polarisLastPortProbeAt < probeGap {
                        polarisReleaseGraceKeepAliveIfNeeded(now: now, wifiIP: wifiIP)
                        return
                    }
                    guard !polarisPortProbeInFlight else { return }
                    polarisLastPortProbeAt = now
                    polarisPortProbeInFlight = true
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        let reachable = await self.hostProjection.probeDashboardPort(probeIP, 10930)
                        self.polarisPortProbeInFlight = false
                        guard !self.hostRuntimeClosed, !self.isStreamingToNinebot,
                              self.polarisResumeAfterReconnect, !self.hostProjectionDraining else { return }
                        let t = ProcessInfo.processInfo.systemUptime
                        if !reachable {
                            self.polarisSawPortOffline = true
                            self.polarisPowerOffDeferLogged = false
                            self.polarisPortOnlineSinceUptime = nil
                            if self.polarisPortDownSinceUptime == nil { self.polarisPortDownSinceUptime = t }
                            if self.polarisAutoResumeAttempts > 0 { self.polarisAutoResumeAttempts = 0 }
                            if self.polarisLastLoggedProbeTarget != probeIP {
                                self.polarisLastLoggedProbeTarget = probeIP
                                self.appendLog("10930 轻探活等待中（目标 \\(probeIP):10930 暂未就绪，本机 \\(wifiIP)）", category: "NINEBOT")
                            }
                            self.polarisReleaseGraceKeepAliveIfNeeded(now: t, wifiIP: wifiIP)
                            return
                        }
                        let powerRaw = self.hostProjection.vehiclePowerState()
                        self.polarisPowerOffDeferLogged = false
                        self.polarisPortDownSinceUptime = nil
                        self.polarisPortOnlineSinceUptime = t
                        self.polarisLastLoggedProbeTarget = ""
                        let settle = self.polarisSawPortOffline ? 3.0 : 2.0
                        self.appendLog("车机投屏服务（\\(probeIP):10930）已就绪（本机 \\(wifiIP)，经历下线=\\(self.polarisSawPortOffline ? "是" : "否")，云端锁车态=\\(powerRaw)），\\(Int(settle)) 秒后自动恢复仪表投屏", category: "NINEBOT")
                    }
                    return
                }
                let settleSec: TimeInterval = polarisSawPortOffline ? 3.0 : 2.0
                guard now >= (polarisPortOnlineSinceUptime ?? now) + settleSec else { return }
            }

            polarisAutoResumeAttempts += 1
            let nextCooldown = Self.polarisRetryCooldownSec(attempt: polarisAutoResumeAttempts)
            polarisReconnectReadyAt = now + nextCooldown
            polarisPortOnlineSinceUptime = nil
            // 保持 polarisResumeAfterReconnect = true，直到真正出帧或用户手动停止；永不自杀看门狗
            autoTriggeredForWiFiKey = nil
            pendingAutoCastWiFiKey = nil
            lastBlockedAutoTriggerLogKey = nil
            lastIdle5013Reachable = nil
            refreshLocalIP()
            appendLog("10930 就绪且冷却已满，发起第 \\(polarisAutoResumeAttempts) 次自动回连仪表投屏（\\(wifiIP)）", category: "NINEBOT")
            startNinebotStreaming(isAutoInitiated: true)
            return
        }

        let liveSubnet = polarisSubnetPrefix(wifiIP)
        if polarisLastStreamLocalIP.isEmpty, !liveSubnet.isEmpty {
            polarisLastStreamLocalIP = wifiIP
            polarisLastStreamSubnet = liveSubnet
        }

        // 同网段内 DHCP 重分配 / 热点重连只换末位 IP，不算断流；只有 /24 网段变化或彻底无 Wi-Fi 才算 ipDropped。
        let ipDroppedOrChanged: Bool = {
            if !polarisLastStreamSubnet.isEmpty {
                return polarisSubnetPrefix(wifiIP) != polarisLastStreamSubnet
            }
            if !polarisLastStreamLocalIP.isEmpty {
                return wifiIP != polarisLastStreamLocalIP
            }
            return wifiIP.isEmpty && polarisSessionStartAt > 0 && (now - polarisSessionStartAt >= 6.0)
        }()

        let frames = streamer.stats.framesSent
        var stalled = false
        var poweredOffWhileStalled = false
        // 监测权威车辆「关机(0) → 开机(1)」沿：即使车机快关快开导致 TCP 半开仍持续计数出帧，
        // 仅当本轮投屏开始后确实先观测过 `已锁车关机(0)`，才在开机沿触发后台无感重连；
        // 忽略开投前遗留的旧 `0` 滞后补更新（避免刚点投屏显示 0.5s 后又被自己闪断一次）。
        hostProjection.refreshVehiclePowerState()
        let livePowerState = hostProjection.vehiclePowerState()
        let livePowerEpoch = hostProjection.vehiclePowerEpoch()
        if livePowerEpoch > polarisLastObservedPowerEpoch {
            let prevEpoch = polarisLastObservedPowerEpoch
            let sawOff = polarisSawPowerOffDuringSession
            polarisLastObservedPowerEpoch = livePowerEpoch
            polarisSawPowerOffDuringSession = false
            let onSubnet = !ipDroppedOrChanged && !polarisSubnetPrefix(wifiIP).isEmpty
            if polarisUserWantsProjection, onSubnet, sawOff,
               (polarisLastPowerEdgeRestartAt == 0 || now - polarisLastPowerEdgeRestartAt >= Self.polarisPowerEdgeDebounceSec) {
                polarisLastPowerEdgeRestartAt = now
                polarisEnterSilentWait(
                    reason: "检测到车辆开机沿 #\\(prevEpoch)→#\\(livePowerEpoch)（投屏中），后台无感重建投屏连接",
                    now: now,
                    wifiIP: wifiIP,
                    ipDropped: false,
                    sawPortDown: true
                )
                return
            } else if polarisUserWantsProjection && !sawOff {
                appendLog("忽略开投前遗留云端状态补更新 #\\(prevEpoch)→#\\(livePowerEpoch)（本轮投屏未曾观测到关机态），保持当前投屏不中断", category: "NINEBOT")
            }
        }
        if livePowerState == 1 {
            polarisSawPowerOnInSession = true
        } else if livePowerState == 0 && polarisSawPowerOnInSession {
            polarisSawPowerOffDuringSession = true
        }
        let vehicleMoving = polarisVehicleIsMoving
        polarisPoweredOffSinceUptime = nil
        // 非 PXC（九号 UDP）模式补充心跳失联判定：关闭省电时 UDP 发包不报错会导致 framesSent 持续涨，
        // 必须看 streamer.stats.isConnected，连续失联 >= 8 秒即判定车机已关机停流。
        if !polarisUsesPXC10930 && polarisSessionHadFrames {
            if !streamer.stats.isConnected {
                if polarisDisconnectedSinceUptime == nil { polarisDisconnectedSinceUptime = now }
                if now - (polarisDisconnectedSinceUptime ?? now) >= 8.0 {
                    stalled = true
                }
            } else {
                polarisDisconnectedSinceUptime = nil
            }
        } else {
            polarisDisconnectedSinceUptime = nil
        }
        if frames < polarisLastFramesSent {
            // 新会话刚把统计清零：仅同步基线，不误判为已出帧
            polarisLastFramesSent = frames
        }
        if frames > polarisLastFramesSent && frames > 0 {
            polarisLastFramesSent = frames
            polarisLastFrameProgressAt = now
            polarisStreamWatchdogArmed = true
            let negotiatedIP = streamer.stats.targetIP.trimmingCharacters(in: .whitespacesAndNewlines)
            if !polarisSubnetPrefix(negotiatedIP).isEmpty, negotiatedIP != polarisLastStreamTargetIP {
                polarisLastStreamTargetIP = negotiatedIP
                if polarisUsesPXC10930, NinebotDashboardModel.isKnownDefaultIP(targetIP), targetIP != negotiatedIP {
                    targetIP = negotiatedIP
                }
            }
            if !polarisSessionHadFrames {
                polarisSessionHadFrames = true
                let target = !polarisSubnetPrefix(negotiatedIP).isEmpty ? negotiatedIP : polarisEffectiveTargetIP(wifiIP: wifiIP)
                if !polarisLastStreamSubnet.isEmpty || !target.isEmpty {
                    hostProjection.saveNativeResumeIntent(polarisLastStreamSubnet, target)
                }
            }
            polarisGraceKeepAliveHeld = false
            polarisWaitStartedAtUptime = nil
            polarisAwaySinceUptime = nil
            polarisPortDownSinceUptime = nil
            polarisPortOnlineSinceUptime = nil
            polarisSawPortOffline = false
            polarisPowerOffDeferLogged = false
            polarisLastLoggedProbeTarget = ""
            if polarisAutoResumeAttempts > 0 {
                polarisAutoResumeAttempts = 0
            }
        } else if !polarisStreamWatchdogArmed {
            polarisLastFrameProgressAt = now
            polarisStreamWatchdogArmed = true
        } else {
            let silentSec = now - polarisLastFrameProgressAt
            let stallLimit: TimeInterval = polarisSessionHadFrames ? 6.0 : 14.0
            if silentSec >= stallLimit {
                stalled = true
            } else if polarisSessionHadFrames && silentSec >= 3.0 && livePowerState == 0 && !vehicleMoving {
                poweredOffWhileStalled = true
            }
        }

        guard ipDroppedOrChanged || stalled || poweredOffWhileStalled else { return }
        if polarisUserWantsProjection && !hostRuntimeClosed {
            let dropReason: String = {
                if poweredOffWhileStalled { return "检测到车辆关机且推流停帧，转入后台无感守候" }
                if ipDroppedOrChanged { return "车机 Wi-Fi 暂时断开，转入后台无感守候等待回连" }
                return "投屏失联无新帧，转入后台无感守候等待恢复"
            }()
            polarisEnterSilentWait(
                reason: dropReason,
                now: now,
                wifiIP: wifiIP,
                ipDropped: ipDroppedOrChanged,
                sawPortDown: stalled || poweredOffWhileStalled
            )
            return
        }
        polarisPoweredOffSinceUptime = nil
        polarisDisconnectedSinceUptime = nil
        let cooldown: TimeInterval = polarisAutoResumeAttempts == 0 ? Self.polarisOldSessionCooldownSec : Self.polarisRetryCooldownSec(attempt: polarisAutoResumeAttempts)
        polarisLastFrameProgressAt = now
        polarisStreamWatchdogArmed = false
        polarisSessionHadFrames = false
        polarisLastStreamLocalIP = ""
        polarisResumeAfterReconnect = !polarisLastStreamSubnet.isEmpty
        polarisDropAtUptime = now
        polarisReconnectReadyAt = now + cooldown
        polarisPortOnlineSinceUptime = nil
        polarisLastPortProbeAt = 0
        polarisLastLoggedProbeTarget = ""
        if ipDroppedOrChanged {
            polarisAwaySinceUptime = now
            polarisAutoResumeAttempts = 0
        }
        if stalled || poweredOffWhileStalled {
            polarisSawPortOffline = true
            polarisPortDownSinceUptime = now
        }
        let target = polarisEffectiveTargetIP(wifiIP: wifiIP)
        if !polarisLastStreamSubnet.isEmpty || !target.isEmpty {
            hostProjection.saveNativeResumeIntent(polarisLastStreamSubnet, target)
        }
        let dropReason: String = {
            if poweredOffWhileStalled { return "检测到车辆已关机且推流停帧，已停流并由 \\(target):10930 轻探活守候自动续投" }
            if ipDroppedOrChanged { return "车机 Wi-Fi 暂时断开，已停流并保留 90 秒短离车保活等待自动续投" }
            return "投屏失联无新帧，已停流并由 \\(target):10930 轻探活等待车机恢复自动续投"
        }()
        appendLog(dropReason, category: "NINEBOT")
        stopNinebotStreaming(recordManualStop: false)
        autoTriggeredForWiFiKey = nil
        pendingAutoCastWiFiKey = nil
        lastBlockedAutoTriggerLogKey = nil
        lastIdle5013Reachable = nil
        vehicleBootGuard.armBootSettle(now: now)
        syncPolarisWatchdogTimer()
    }

    func evaluateDashboardWiFiAutoTrigger(reason: String) {
        guard !hostRuntimeClosed else { return }""")
    text = replace_once(text, "    private func syncBackgroundPowerState() {", "    private func syncBackgroundPowerState() {\n        guard !hostRuntimeClosed else { return }")
    text = replace_once(text, "    func startNinebotStreaming(isAutoInitiated: Bool = false) {\n        refreshLocalIP()", """    func shutdownHostRuntime() {
        guard !hostRuntimeClosed else { return }
        hostRuntimeClosed = true
        wifiMonitor.cancel()
        wifiPollTimer?.invalidate()
        wifiPollTimer = nil
        polarisWatchdogTimer?.invalidate()
        polarisWatchdogTimer = nil
        polarisExitVerifyTask?.cancel()
        polarisExitVerifyTask = nil
        polarisGraceKeepAliveHeld = false
        for token in lifecycleObservers { NotificationCenter.default.removeObserver(token) }
        lifecycleObservers.removeAll()
        stopNinebotStreaming(recordManualStop: false)
        stopNavigation()
        navCandidateRequestID &+= 1
        navSearchRequestID &+= 1
        amapKeyMutationID &+= 1
        activeCandidateTask?.cancel()
        activeCandidateTask = nil
        activeSearchTask?.cancel()
        activeSearchTask = nil
        activeKeyValidationTask?.cancel()
        activeKeyValidationTask = nil
        blePairingClient.cancelPairing()
        bleClient.disconnect()
        externalControllerClient.disconnect()
        smartBMSClient.disconnect()
        bleTransport.stopScan()
        bleTransport.controllerChannel.stopScan()
        bleTransport.bmsChannel.stopScan()
        bleTransport.configureXiaohaScan(enabled: false, intervalSec: 20, boundPrefix: nil, boundDeviceID: nil)
        previewServer.stop()
        sensorProvider.stop()
        pipeline.setPaused(true)
        hostBattery.clear()
    }

    func startNinebotStreaming(isAutoInitiated: Bool = false) {
        refreshLocalIP()""")
    # Guard all original manual and automatic starts at the common entry point.
    text = replace_once(text, "    func startNinebotStreaming(isAutoInitiated: Bool = false) {\n        refreshLocalIP()", """    func startNinebotStreaming(isAutoInitiated: Bool = false) {
        guard !hostRuntimeClosed, !isStreamingToNinebot, !hostProjectionDraining, releaseHostProjection == nil else { return }
        refreshLocalIP()
        let startWifiIP = LocalNetworkAddress.wifiIPv4() ?? ""
        let startSubnet = polarisSubnetPrefix(startWifiIP)
        if !startSubnet.isEmpty {
            polarisLastStreamLocalIP = startWifiIP
            polarisLastStreamSubnet = startSubnet
        } else {
            polarisLastStreamLocalIP = ""
        }
        polarisSessionStartAt = ProcessInfo.processInfo.systemUptime
        polarisSessionHadFrames = false
        polarisStreamWatchdogArmed = false
        polarisLastLoggedProbeTarget = ""
        polarisPoweredOffSinceUptime = nil
        polarisDisconnectedSinceUptime = nil
        polarisUserWantsProjection = true
        polarisSilentWaiting = false
        polarisWaitStartedAtUptime = nil
        polarisLastObservedPowerEpoch = hostProjection.vehiclePowerEpoch()
        polarisSawPowerOnInSession = (hostProjection.vehiclePowerState() == 1)
        polarisSawPowerOffDuringSession = false
""")
    text = replace_once(text,
        "        guard !cleanedIP.isEmpty || dashboardModel.brand == .zeeho else {",
        "        guard !cleanedIP.isEmpty || dashboardModel.brand == .zeeho || polarisIsNiuSelected else {")
    text = replace_once(text, "        userManuallyStoppedForWiFiKey = nil\n        stoppedByDashboardExitForWiFiKey = nil\n        confirmedPowerOffSinceDashboardExit = false", """        guard let release = hostProjection.acquire() else {
            appendLog("其他投屏会话尚未释放，请先停止 CarPlay 或诊断连接", category: "NINEBOT")
            return
        }
        releaseHostProjection = release
        userManuallyStoppedForWiFiKey = nil
        stoppedByDashboardExitForWiFiKey = nil
        confirmedPowerOffSinceDashboardExit = false
        if let niuItem = PolarisInstrumentMenu.selectedNiuItem {
            let niuIP: String = {
                if startSubnet == "172.20.10." {
                    return polarisSubnetPrefix(cleanedIP) == startSubnet && cleanedIP != "172.20.10.1" ? cleanedIP : ""
                }
                if !startSubnet.isEmpty {
                    if polarisSubnetPrefix(cleanedIP) == startSubnet { return cleanedIP }
                    return startSubnet + "1"
                }
                return cleanedIP.isEmpty ? "192.168.1.1" : cleanedIP
            }()
            cancelPendingAutoCastDelay()
            polarisNiuStreaming = true
            polarisNiuStatusText = niuIP.isEmpty ? "手机热点模式，请手填小牛仪表 IP" : "正在连接 \\(niuIP):11119…"
            pipeline.resetFrameGate()
            pipeline.updateNiuStreaming(true)
            pipeline.update(streaming: true, targetIP: niuIP)
            isStreamingToNinebot = true
            pipeline.startTimer(fps: effectiveRenderFps)
            sensorProvider.setBackgroundLocationEnabled(true)
            syncIdleTimerDisabled()
            if keepAliveEnabled {
                keepAlive.start()
                appendLog("后台静音保活：\\(keepAlive.isRunning ? "已开启" : "开启失败")", category: "SYS")
            }
            let started = hostProjection.niuStart(
                niuItem.id,
                niuIP,
                targetFps,
                { [weak self] msg in
                    Task { @MainActor in self?.appendLog(msg, category: "NIU") }
                },
                { [weak self] status in
                    Task { @MainActor in self?.polarisNiuStatusText = status }
                },
                { [weak self] reason in
                    Task { @MainActor in
                        guard let self, self.polarisNiuStreaming else { return }
                        self.polarisNiuStreaming = false
                        self.polarisNiuStatusText = "失败：\\(reason)"
                        self.appendLog("小牛投屏已断开：\\(reason)", category: "NIU")
                        self.pipeline.updateNiuStreaming(false)
                        self.pipeline.update(streaming: false)
                        self.isStreamingToNinebot = false
                        self.keepAlive.stop()
                        self.sensorProvider.setBackgroundLocationEnabled(false)
                        if let rel = self.releaseHostProjection {
                            self.releaseHostProjection = nil
                            rel()
                        }
                        self.syncIdleTimerDisabled()
                        self.syncBackgroundPowerState()
                    }
                }
            )
            if !started {
                polarisNiuStreaming = false
                pipeline.updateNiuStreaming(false)
                pipeline.update(streaming: false)
                isStreamingToNinebot = false
                keepAlive.stop()
                sensorProvider.setBackgroundLocationEnabled(false)
                if let rel = releaseHostProjection {
                    releaseHostProjection = nil
                    rel()
                }
                return
            }
            UserDefaults.standard.set(true, forKey: "polaris.instrument.hasUsed")
            syncBackgroundPowerState()
            return
        }""")
    text = replace_once(text, "        activeStreamStartGen = streamer.start(targetIP: cleanedIP, model: dashboardModel, fps: targetFps)\n        syncBackgroundPowerState()", """        let effectiveStartIP: String = {
            if polarisUsesPXC10930, !startSubnet.isEmpty {
                if polarisSubnetPrefix(cleanedIP) == startSubnet { return cleanedIP }
                if polarisSubnetPrefix(polarisLastStreamTargetIP) == startSubnet { return polarisLastStreamTargetIP }
                return startSubnet + "1"
            }
            return polarisSubnetPrefix(cleanedIP) == startSubnet && !startSubnet.isEmpty
                ? cleanedIP
                : (!startSubnet.isEmpty ? (startSubnet + "1") : cleanedIP)
        }()
        let streamTargetIP = (polarisUsesPXC10930 && !effectiveStartIP.isEmpty) ? effectiveStartIP : cleanedIP
        activeStreamStartGen = streamer.start(targetIP: streamTargetIP, model: dashboardModel, fps: targetFps)
        polarisLastFramesSent = streamer.stats.framesSent
        if !effectiveStartIP.isEmpty { polarisLastStreamTargetIP = effectiveStartIP }
        // 手动开始原生仪表投屏即锚定续投意图（与 CarPlay 侧一致），避免启动期车机重启或 App 被杀后丢意图
        if !polarisLastStreamSubnet.isEmpty || !effectiveStartIP.isEmpty {
            hostProjection.saveNativeResumeIntent(polarisLastStreamSubnet, effectiveStartIP)
        }
        polarisExitVerifyTask?.cancel()
        polarisExitVerifyTask = nil
        UserDefaults.standard.set(true, forKey: "polaris.instrument.hasUsed")
        syncBackgroundPowerState()
        syncPolarisWatchdogTimer()""")
    text = replace_once(text, """        if fromDashboardExit {
            stoppedByDashboardExitForWiFiKey = liveKey
        } else if recordManualStop, let key = liveKey {
            userManuallyStoppedForWiFiKey = key
            stoppedByDashboardExitForWiFiKey = nil
        }""", """        if fromDashboardExit {
            stoppedByDashboardExitForWiFiKey = liveKey ?? polarisLastStreamSubnet
            polarisResumeAfterReconnect = !polarisLastStreamSubnet.isEmpty
            polarisVerifyDashboardExitAfterDelay(targetIP: polarisEffectiveTargetIP(wifiIP: LocalNetworkAddress.wifiIPv4() ?? ""))
        } else if recordManualStop {
            if let key = liveKey { userManuallyStoppedForWiFiKey = key }
            stoppedByDashboardExitForWiFiKey = nil
            polarisExitVerifyTask?.cancel()
            polarisExitVerifyTask = nil
            polarisUserWantsProjection = false
            polarisSilentWaiting = false
            polarisSawPowerOnInSession = false
            polarisSawPowerOffDuringSession = false
            polarisWaitStartedAtUptime = nil
            polarisResumeAfterReconnect = false
            polarisAutoResumeAttempts = 0
            polarisAwaySinceUptime = nil
            polarisPortDownSinceUptime = nil
            polarisPortOnlineSinceUptime = nil
            polarisSawPortOffline = false
            polarisGraceKeepAliveHeld = false
            hostProjection.clearNativeResumeIntent()
        } else if !hostRuntimeClosed, !polarisLastStreamSubnet.isEmpty {
            // 非用户主动停止（如车机重启期间 10930 尚未就绪或离车断流）：
            // 保持自动续投意图与看门狗存活，并保留 90 秒短离车保活宽限窗。
            polarisResumeAfterReconnect = true
            let now = ProcessInfo.processInfo.systemUptime
            if polarisDropAtUptime == 0 { polarisDropAtUptime = now }
            let minNext = now + Self.polarisRetryCooldownSec(attempt: max(1, polarisAutoResumeAttempts))
            if polarisReconnectReadyAt < minNext {
                polarisReconnectReadyAt = minNext
            }
        }""")
    text = replace_once(text, "        streamer.stop()\n        keepAlive.stop()", """        // 关键：仅用户主动手动停止（recordManualStop == true）时才向极核车机发送 0x20590 control=0；
        // 看门狗停流/车机关机浅休眠/断网保护时绝不发 control=0，避免让车机关闭 10930 导致之后再也连不上。
        if polarisNiuStreaming {
            polarisNiuStreaming = false
            polarisNiuStatusText = ""
            pipeline.updateNiuStreaming(false)
            hostProjection.niuStop()
            if let release = releaseHostProjection {
                releaseHostProjection = nil
                release()
            }
        } else if let release = releaseHostProjection {
            releaseHostProjection = nil
            hostProjectionDraining = true
            streamer.polarisStopAllAndDrain(sendPeerStop: recordManualStop) { [weak self] in
                Task { @MainActor in
                    release()
                    self?.hostProjectionDraining = false
                }
            }
        } else if !hostProjectionDraining {
            streamer.polarisStop(sendPeerStop: recordManualStop)
        }
        // 场景 3（短离车 <90s）：非手动停止且正在等待自动续投时，先保留后台保活 90 秒，
        // 锁屏揣兜走回来不掏手机即可秒连；超 90 秒由 polarisReleaseGraceKeepAliveIfNeeded 自动释放省电。
        if !hostRuntimeClosed && !recordManualStop && polarisResumeAfterReconnect {
            polarisGraceKeepAliveHeld = true
        } else {
            polarisGraceKeepAliveHeld = false
            keepAlive.stop()
        }""")
    text = replace_once(text, "        sensorProvider.setBackgroundLocationEnabled(false)\n        syncBackgroundPowerState()", """        sensorProvider.setBackgroundLocationEnabled(false)
        syncBackgroundPowerState()
        syncPolarisWatchdogTimer()""")
    # 在 2 秒 Wi-Fi 巡检、网络变化监听与回到前台时均触发投屏断联与自动回连看门狗
    text = replace_once(text, """                    self.lastPeriodicWiFiCheckUptime = ProcessInfo.processInfo.systemUptime
                    self.evaluateDashboardWiFiAutoTrigger(reason: "Wi-Fi 状态巡检")""",
        """                    self.lastPeriodicWiFiCheckUptime = ProcessInfo.processInfo.systemUptime
                    self.polarisCheckStreamLiveness(now: ProcessInfo.processInfo.systemUptime)
                    self.evaluateDashboardWiFiAutoTrigger(reason: "Wi-Fi 状态巡检")""")
    text = replace_once(text, """        refreshLocalIP()
        evaluateDashboardWiFiAutoTrigger(reason: "回到前台")""",
        """        refreshLocalIP()
        polarisLastLoggedProbeTarget = ""
        polarisPowerOffDeferLogged = false
        syncPolarisWatchdogTimer()
        polarisCheckStreamLiveness(now: ProcessInfo.processInfo.systemUptime)
        evaluateDashboardWiFiAutoTrigger(reason: "回到前台")""")
    # 全软件 Polaris 统一诊断日志：扩大日志缓冲容量避免高频遥测冲掉关键事件，
    # 导出文件统一以 Polaris-Log- 开头，报告头与元数据改为 Polaris 并并入宿主全模块诊断状态。
    text = replace_once(text, "    private let logStore = DiagnosticLogStore(maxEntries: 1500)",
        "    private let logStore = DiagnosticLogStore(maxEntries: 4000)")
    text = replace_once(text, "        if logs.count > 1500 {\n            logs.removeFirst(logs.count - 1500)\n        }",
        "        if logs.count > 4000 {\n            logs.removeFirst(logs.count - 4000)\n        }")
    text = replace_once(text,
        """    func exportDiagnosticText() -> String {
        logStore.buildExportText(metadata: currentExportMetadata(), redacted: redactDiagnosticLogs)
    }

    /// Writes complete diagnostic log report into a shareable temporary `.txt` file.
    func exportDiagnosticFileURL() -> URL? {
        do {
            let url = try logStore.writeExportFile(metadata: currentExportMetadata(), redacted: redactDiagnosticLogs)
            appendLog("已生成导出日志文件：\\(url.lastPathComponent)", category: "LOG")
            return url
        } catch {
            appendLog("导出日志文件失败：\\(error.localizedDescription)", category: "LOG")
            return nil
        }
    }""",
        """    func exportDiagnosticText() -> String {
        logStore.buildExportText(metadata: currentExportMetadata(), redacted: redactDiagnosticLogs)
            .replacingOccurrences(
                of: "================ NinebotDash 诊断日志 ================",
                with: "================ Polaris 全软件诊断日志 ================"
            )
    }

    /// Writes complete app-wide Polaris diagnostic report into a shareable temporary `Polaris-Log-*.txt` file.
    func exportDiagnosticFileURL() -> URL? {
        do {
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyyMMdd-HHmmss"
            let stamp = fmt.string(from: Date())
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("Polaris-Log-\\(stamp).txt")
            let content = exportDiagnosticText()
            try content.write(to: url, atomically: true, encoding: .utf8)
            appendLog("已生成导出日志文件：\\(url.lastPathComponent)", category: "LOG")
            return url
        } catch {
            appendLog("导出日志文件失败：\\(error.localizedDescription)", category: "LOG")
            return nil
        }
    }""")
    text = replace_once(text, '            ("应用版本", "NinebotDash \\(appVersionLabel)"),',
        '            ("应用版本", "Polaris \\(appVersionLabel)"),')
    text = replace_once(text,
        '            (isZeeho ? "极核目标 IP" : "九号目标 IP", "\\(targetIP) (\\(targetPortLabel))"),\n'
        '            ("仪表型号", "\\(dashboardModel.displayName) (\\(dashboardModel.width)×\\(dashboardModel.height) · \\(dashboardModel.codec.rawValue))"),\n'
        '            ("推流状态", "\\(stats.statusText) | 运行=\\(stats.isRunning) | 心跳=\\(stats.isConnected)"),',
        '            ((polarisIsNiuSelected || polarisNiuStreaming) ? "小牛目标 IP" : (isZeeho ? "极核目标 IP" : "九号目标 IP"), (polarisIsNiuSelected || polarisNiuStreaming) ? "\\(targetIP) (TCP 11119)" : "\\(targetIP) (\\(targetPortLabel))"),\n'
        '            ("仪表型号", (polarisIsNiuSelected || polarisNiuStreaming) ? "\\(PolarisInstrumentMenu.selectedNiuItem?.title ?? "小牛仪表") (\\(PolarisInstrumentMenu.selectedNiuItem?.subtitle ?? "TCP 11119"))" : "\\(dashboardModel.displayName) (\\(dashboardModel.width)×\\(dashboardModel.height) · \\(dashboardModel.codec.rawValue))"),\n'
        '            ("推流状态", (polarisIsNiuSelected || polarisNiuStreaming) ? "\\(polarisNiuStatusText.isEmpty ? "未启动" : polarisNiuStatusText) | 运行=\\(polarisNiuStreaming) | 协议=TCP 11119" : "\\(stats.statusText) | 运行=\\(stats.isRunning) | 心跳=\\(stats.isConnected)"),')
    text = replace_once(text, '            ("HTTP 预览", isPreviewServerRunning ? "http://\\(localIP):\\(activeHttpPort)" : "已关闭")\n        ]',
        '            ("HTTP 预览", isPreviewServerRunning ? "http://\\(localIP):\\(activeHttpPort)" : "已关闭")\n        ] + hostProjection.hostDiagnosticMetadata()')
    text = replace_once(text,
        'appendLog("\\(reason) | NinebotDash \\(appVersionLabel) |',
        'appendLog("\\(reason) | Polaris \\(appVersionLabel) |')
    text = replace_once(text, '                ("应用", "NinebotDash"),',
        '                ("应用", "Polaris"),')
    text = replace_once(text,
        '            return self.logStore.buildExportText(metadata: [',
        '            return self.logStore.buildExportText(metadata: [')
    text = replace_once(text,
        '                ("推流状态", "\\(stats.statusText) · 帧=\\(stats.framesSent) · 包=\\(stats.packetsSent)")\n            ])',
        '                ("推流状态", "\\(stats.statusText) · 帧=\\(stats.framesSent) · 包=\\(stats.packetsSent)")\n            ] + self.hostProjection.hostDiagnosticMetadata()).replacingOccurrences(of: "================ NinebotDash 诊断日志 ================", with: "================ Polaris 全软件诊断日志 ================")')
    text = replace_once(text, """                self.refreshLocalIP()
                self.evaluateDashboardWiFiAutoTrigger(reason: "Wi-Fi 网络变化")""",
        """                self.refreshLocalIP()
                self.polarisCheckStreamLiveness(now: ProcessInfo.processInfo.systemUptime)
                self.evaluateDashboardWiFiAutoTrigger(reason: "Wi-Fi 网络变化")""")
    # 暴露锁定的上游 NinebotDash 内核版本号，供主题市场兼容性校验使用，
    # 避免误用宿主 Polaris 独立版本号（1.0.x）导致拦截新主题。
    upstream_version = LOCK["upstream_version"]
    text = replace_once(
        text,
        """    var currentAppShortVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }""",
        f"""    var currentAppShortVersion: String {{
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }}

    /// 随上游同步锁定的内置 NinebotDash 仪表内核版本号（用于主题市场兼容校验）。
    var embeddedNinebotDashVersion: String {{ "{upstream_version}" }}""",
    )
    # 前台主动启动时的瞬时启动失败不得停掉自动续投，也不得覆盖用户按钮状态。
    text = replace_once(text,
        "                guard let self, failedGen == self.activeStreamStartGen, self.isStreamingToNinebot else { return }\n                self.stopNinebotStreaming(sendBLEStop: true, recordManualStop: false)",
        "                guard let self, failedGen == self.activeStreamStartGen, self.isStreamingToNinebot else { return }\n                guard !self.hostRuntimeClosed else { return }\n                self.stopNinebotStreaming(sendBLEStop: true, recordManualStop: false)")
    a = text.index("    func checkForUpdates(manual: Bool = false) {")
    b = text.index("    func toggleNinebotStreaming()", a)
    return text[:a] + """    func checkForUpdates(manual: Bool = false) {
        hasTriggeredInitialUpdateCheck = true
        isCheckingForUpdates = false
        isUpdateAvailable = false
        latestReleaseInfo = nil
        updateStatusText = "Polaris 独立更新源尚未配置"
    }

""" + text[b:]

def adapt_hot_theme_market(text):
    text = replace_once(
        text,
        """        let isCompatibleApp = ThemeRegistryClient.isAppVersionCompatible(
            minAppVersion: entry.minAppVersion,
            currentAppVersion: controller.currentAppShortVersion
        )""",
        """        let isCompatibleApp = ThemeRegistryClient.isAppVersionCompatible(
            minAppVersion: entry.minAppVersion,
            currentAppVersion: controller.embeddedNinebotDashVersion
        )""",
    )
    text = replace_once(
        text,
        '                Text("需要 NinebotDash v\\(minVer) 或更高版本（当前 v\\(controller.currentAppShortVersion)）")',
        '                Text("需要仪表内核 NinebotDash v\\(minVer) 或更高版本（当前内置 v\\(controller.embeddedNinebotDashVersion)）")',
    )
    return text

def adapt_navigation_sheet(text):
    text = replace_once(text, "import SwiftUI\n", "import SwiftUI\nimport MapKit\n")
    text = replace_once(
        text,
        """                    RouteOptionsOverviewMap(routes: routes, selectedIndex: selectedIdx)
                        .frame(height: 152)""",
        """                    RouteOptionsOverviewMap(
                        routes: routes,
                        selectedIndex: selectedIdx,
                        onSelectRoute: { controller.selectCandidateRoute(index: $0) }
                    )
                        .frame(height: 210)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(DS.border.opacity(0.65), lineWidth: 0.75)
                        )""",
    )
    marker = "/// Lightweight zero-API-cost vector comparison preview for up to 3 Amap candidate routes.\nprivate struct RouteOptionsOverviewMap: View {"
    end_marker = "\n#endif"
    if marker not in text:
        raise ValueError("Host anchor changed: RouteOptionsOverviewMap")
    start_idx = text.index(marker)
    end_idx = text.rindex(end_marker)
    replacement = '''/// Real Apple MapKit route comparison map for Amap candidate routes (GCJ-02 aligns natively on China MapKit).
private struct RouteOptionsOverviewMap: View {
    let routes: [NavigationRoute]
    let selectedIndex: Int
    var onSelectRoute: ((Int) -> Void)? = nil

    var body: some View {
        PolarisRouteOptionsMapView(
            routes: routes,
            selectedIndex: selectedIndex,
            onSelectRoute: onSelectRoute
        )
    }
}

private final class PolarisRoutePolyline: MKPolyline {
    var routeIndex: Int = 0
    var isSelected: Bool = false
    var isCasing: Bool = false
}

private final class PolarisRouteBadgeAnnotation: NSObject, MKAnnotation {
    enum Kind {
        case origin
        case destination
        case routeNumber(Int, Bool)
    }
    let coordinate: CLLocationCoordinate2D
    let kind: Kind

    init(coordinate: CLLocationCoordinate2D, kind: Kind) {
        self.coordinate = coordinate
        self.kind = kind
    }
}

private struct PolarisRouteOptionsMapView: UIViewRepresentable {
    let routes: [NavigationRoute]
    let selectedIndex: Int
    let onSelectRoute: ((Int) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelectRoute: onSelectRoute)
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        map.delegate = context.coordinator
        map.showsUserLocation = false
        map.showsCompass = false
        map.showsScale = false
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.isZoomEnabled = true
        map.isScrollEnabled = true
        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = config
        context.coordinator.apply(routes: routes, selectedIndex: selectedIndex, to: map)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.onSelectRoute = onSelectRoute
        context.coordinator.apply(routes: routes, selectedIndex: selectedIndex, to: map)
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var onSelectRoute: ((Int) -> Void)?
        private var lastFingerprint: String = ""
        private var lastSelectedIndex: Int = -1

        init(onSelectRoute: ((Int) -> Void)?) {
            self.onSelectRoute = onSelectRoute
        }

        func apply(routes: [NavigationRoute], selectedIndex: Int, to map: MKMapView) {
            let sampled = routes.map { $0.sampledOverviewPoints(maxPoints: 180) }
            let safeSel = max(0, min(sampled.count - 1, selectedIndex))
            let fp = fingerprint(sampled)
            let routesChanged = fp != lastFingerprint
            guard routesChanged || safeSel != lastSelectedIndex else { return }
            lastFingerprint = fp
            lastSelectedIndex = safeSel

            map.removeOverlays(map.overlays)
            map.removeAnnotations(map.annotations)

            var unionRect = MKMapRect.null

            // Unselected routes first
            for (idx, pts) in sampled.enumerated() where idx != safeSel && pts.count >= 2 {
                let coords = pts.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
                let poly = PolarisRoutePolyline(coordinates: coords, count: coords.count)
                poly.routeIndex = idx
                poly.isSelected = false
                poly.isCasing = false
                map.addOverlay(poly, level: .aboveRoads)
                unionRect = unionRect.union(poly.boundingMapRect)
            }

            // Selected route on top (outer casing + inner Aurora Blue stroke)
            if sampled.indices.contains(safeSel), sampled[safeSel].count >= 2 {
                let coords = sampled[safeSel].map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
                let casing = PolarisRoutePolyline(coordinates: coords, count: coords.count)
                casing.routeIndex = safeSel
                casing.isSelected = true
                casing.isCasing = true
                map.addOverlay(casing, level: .aboveRoads)

                let line = PolarisRoutePolyline(coordinates: coords, count: coords.count)
                line.routeIndex = safeSel
                line.isSelected = true
                line.isCasing = false
                map.addOverlay(line, level: .aboveRoads)
                unionRect = unionRect.union(line.boundingMapRect)
            }

            // Route number badges when multiple candidates exist
            if sampled.count > 1 {
                let order = sampled.indices.filter { $0 != safeSel } + [safeSel]
                for idx in order {
                    let pts = sampled[idx]
                    guard pts.count >= 2 else { continue }
                    let anchor = bestSeparatedPoint(for: idx, in: sampled)
                    let coord = CLLocationCoordinate2D(latitude: anchor.latitude, longitude: anchor.longitude)
                    map.addAnnotation(PolarisRouteBadgeAnnotation(coordinate: coord, kind: .routeNumber(idx, idx == safeSel)))
                }
            }

            // Origin & Destination markers
            if let activePts = sampled.indices.contains(safeSel) ? sampled[safeSel] : sampled.first,
               let startPt = activePts.first,
               let endPt = activePts.last {
                map.addAnnotation(
                    PolarisRouteBadgeAnnotation(
                        coordinate: CLLocationCoordinate2D(latitude: startPt.latitude, longitude: startPt.longitude),
                        kind: .origin
                    )
                )
                map.addAnnotation(
                    PolarisRouteBadgeAnnotation(
                        coordinate: CLLocationCoordinate2D(latitude: endPt.latitude, longitude: endPt.longitude),
                        kind: .destination
                    )
                )
            }

            if routesChanged, !unionRect.isNull, unionRect.size.width + unionRect.size.height > 0 {
                let padding = UIEdgeInsets(top: 34, left: 32, bottom: 34, right: 32)
                map.setVisibleMapRect(unionRect, edgePadding: padding, animated: false)
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let poly = overlay as? PolarisRoutePolyline else {
                return MKOverlayRenderer(overlay: overlay)
            }
            let renderer = MKPolylineRenderer(polyline: poly)
            renderer.lineCap = .round
            renderer.lineJoin = .round
            let isDark = mapView.traitCollection.userInterfaceStyle == .dark
            if poly.isSelected {
                if poly.isCasing {
                    renderer.strokeColor = isDark
                        ? UIColor(red: 0.02, green: 0.09, blue: 0.16, alpha: 0.90)
                        : UIColor.white.withAlphaComponent(0.95)
                    renderer.lineWidth = 7.5
                } else {
                    renderer.strokeColor = isDark
                        ? UIColor(red: 0x5C / 255.0, green: 0xC8 / 255.0, blue: 1.0, alpha: 1.0)
                        : UIColor(red: 0x0B / 255.0, green: 0x61 / 255.0, blue: 0xB8 / 255.0, alpha: 1.0)
                    renderer.lineWidth = 4.6
                }
            } else {
                renderer.strokeColor = isDark
                    ? UIColor(red: 0.56, green: 0.67, blue: 0.80, alpha: 0.55)
                    : UIColor(red: 0.36, green: 0.47, blue: 0.60, alpha: 0.62)
                renderer.lineWidth = 3.6
            }
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let badge = annotation as? PolarisRouteBadgeAnnotation else { return nil }
            let reuseID = "polaris.nav.route.badge"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: reuseID)
                ?? MKAnnotationView(annotation: badge, reuseIdentifier: reuseID)
            view.annotation = badge
            view.canShowCallout = false
            view.displayPriority = .required
            let isDark = mapView.traitCollection.userInterfaceStyle == .dark
            switch badge.kind {
            case .origin:
                view.image = badgeImage(
                    text: "起",
                    fill: UIColor(red: 0.06, green: 0.46, blue: 0.29, alpha: 1),
                    textColor: .white,
                    borderColor: .white,
                    diameter: 24
                )
                view.zPriority = MKAnnotationViewZPriority(rawValue: 900)
            case .destination:
                view.image = badgeImage(
                    text: "终",
                    fill: UIColor(red: 0.86, green: 0.22, blue: 0.24, alpha: 1),
                    textColor: .white,
                    borderColor: .white,
                    diameter: 24
                )
                view.zPriority = MKAnnotationViewZPriority(rawValue: 910)
            case .routeNumber(let idx, let isSel):
                let fill: UIColor
                let textCol: UIColor
                if isSel {
                    fill = isDark
                        ? UIColor(red: 0x5C / 255.0, green: 0xC8 / 255.0, blue: 1.0, alpha: 1.0)
                        : UIColor(red: 0x0B / 255.0, green: 0x61 / 255.0, blue: 0xB8 / 255.0, alpha: 1.0)
                    textCol = isDark ? UIColor(red: 0.02, green: 0.08, blue: 0.14, alpha: 1) : .white
                } else {
                    fill = isDark
                        ? UIColor(red: 0.12, green: 0.18, blue: 0.27, alpha: 0.94)
                        : UIColor(red: 0.24, green: 0.34, blue: 0.46, alpha: 0.92)
                    textCol = .white
                }
                view.image = badgeImage(
                    text: "\\(idx + 1)",
                    fill: fill,
                    textColor: textCol,
                    borderColor: .white,
                    diameter: isSel ? 23 : 20
                )
                view.zPriority = MKAnnotationViewZPriority(rawValue: isSel ? 850 : 750)
            }
            return view
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            guard let badge = view.annotation as? PolarisRouteBadgeAnnotation else { return }
            mapView.deselectAnnotation(badge, animated: false)
            if case .routeNumber(let idx, _) = badge.kind {
                onSelectRoute?(idx)
            }
        }

        private func badgeImage(
            text: String,
            fill: UIColor,
            textColor: UIColor,
            borderColor: UIColor,
            diameter: CGFloat
        ) -> UIImage {
            let pad: CGFloat = 4
            let size = CGSize(width: diameter + pad * 2, height: diameter + pad * 2)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                let cg = ctx.cgContext
                let circleRect = CGRect(x: pad, y: pad, width: diameter, height: diameter)
                cg.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 4, color: UIColor.black.withAlphaComponent(0.30).cgColor)
                fill.setFill()
                UIBezierPath(ovalIn: circleRect).fill()
                cg.setShadow(offset: .zero, blur: 0, color: nil)
                borderColor.setStroke()
                let border = UIBezierPath(ovalIn: circleRect.insetBy(dx: 0.8, dy: 0.8))
                border.lineWidth = 1.6
                border.stroke()
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: diameter >= 23 ? 11 : 10, weight: .bold),
                    .foregroundColor: textColor,
                ]
                let ns = text as NSString
                let sz = ns.size(withAttributes: attrs)
                ns.draw(
                    at: CGPoint(x: circleRect.midX - sz.width / 2, y: circleRect.midY - sz.height / 2),
                    withAttributes: attrs
                )
            }
        }

        private func fingerprint(_ sampled: [[NavigationGeoPoint]]) -> String {
            sampled.map { pts in
                guard let a = pts.first, let b = pts.last else { return "0" }
                return "\\(pts.count):\\(Int(a.latitude * 10000)),\\(Int(a.longitude * 10000))->\\(Int(b.latitude * 10000)),\\(Int(b.longitude * 10000))"
            }.joined(separator: "|")
        }

        private func bestSeparatedPoint(for routeIdx: Int, in all: [[NavigationGeoPoint]]) -> NavigationGeoPoint {
            let pts = all[routeIdx]
            let lo = max(1, pts.count / 5)
            let hi = max(lo, min(pts.count - 2, (pts.count * 4) / 5))
            let midLat = pts[pts.count / 2].latitude
            let cosLat = max(0.15, cos(midLat * .pi / 180.0))
            var bestPt = pts[pts.count / 2]
            var bestMinDistSq: Double = -1.0
            for i in lo...hi {
                let p = pts[i]
                var minDistSq: Double = .greatestFiniteMagnitude
                for (otherIdx, otherPts) in all.enumerated() where otherIdx != routeIdx {
                    let step = max(1, otherPts.count / 28)
                    var j = 0
                    while j < otherPts.count {
                        let q = otherPts[j]
                        let dx = (p.longitude - q.longitude) * cosLat
                        let dy = p.latitude - q.latitude
                        let d2 = dx * dx + dy * dy
                        if d2 < minDistSq { minDistSq = d2 }
                        j += step
                    }
                }
                if minDistSq > bestMinDistSq {
                    bestMinDistSq = minDistSq
                    bestPt = p
                }
            }
            return bestPt
        }
    }
}'''
    return text[:start_idx] + replacement + text[end_idx:]

def adapt_ble(text):
    text = replace_once(text, "    override init() {\n        super.init()", """    private let hostBLE: PolarisBLEHooks
    private let hostBLEOwner = UUID()
    /// Polaris：收紧自动回连兜底扫描时长（6 秒后停扫描，继续由 CoreBluetooth 零干扰 pending connect 守候），
    /// 避免程序打开期间无休止全信道 BLE 扫描抢占 2.4 GHz 射频、干扰蓝牙耳机音频播放与其他蓝牙外设。
    private var controllerFallbackScanStopWork: DispatchWorkItem?
    private var bmsFallbackScanStopWork: DispatchWorkItem?
    private var ninebotFallbackScanStopWork: DispatchWorkItem?

    init(hostBLE: PolarisBLEHooks) {
        self.hostBLE = hostBLE
        super.init()""")
    text = replace_once(text, "    private var xiaohaIntervalSec: TimeInterval = 20.0", "    private var xiaohaIntervalSec: TimeInterval = 45.0")
    text = replace_once(text,
        "        if appInBackground && !userScanning && !controllerUserScanning && !bmsUserScanning {",
        "        // Polaris：非用户手动扫描页时始终优先携带已知服务 UUID 过滤；仅在前台小哈 4s 短窗且无已知 Service UUID 时放行单次无过滤扫描（小哈广播无 UUID）\n        if !userScanning && !controllerUserScanning && !bmsUserScanning && !(!appInBackground && xiaohaWindowActive && xiaohaKnownServiceUUIDs.isEmpty) {")
    text = replace_once(text,
        "        let wantDuplicates = userScanning || controllerUserScanning || bmsUserScanning || xiaohaWindowActive",
        "        // Polaris：关闭 AllowDuplicates（含保护板/控制器扫描），避免持续高占空比全信道扫描抢占 2.4GHz 射频导致蓝牙耳机高频卡顿\n        let wantDuplicates = false")
    text = replace_once(text,
        "    private func cancelSavedUUIDFallbackOnQueue() {\n        savedUUIDFallbackWork?.cancel()\n        savedUUIDFallbackWork = nil\n    }",
        "    private func cancelSavedUUIDFallbackOnQueue() {\n        savedUUIDFallbackWork?.cancel()\n        savedUUIDFallbackWork = nil\n        ninebotFallbackScanStopWork?.cancel()\n        ninebotFallbackScanStopWork = nil\n    }")
    text = replace_once(text,
        "            self.syncUnderlyingScanOnQueue()\n            self.startConnectedReprobeTimerOnQueue()",
        """            self.syncUnderlyingScanOnQueue()
            self.startConnectedReprobeTimerOnQueue()
            self.ninebotFallbackScanStopWork?.cancel()
            let stopWork = DispatchWorkItem { [weak self] in
                guard let self, self.fallbackScanWhileConnecting else { return }
                self.fallbackScanWhileConnecting = false
                self.ninebotFallbackScanStopWork = nil
                self.syncUnderlyingScanOnQueue()
            }
            self.ninebotFallbackScanStopWork = stopWork
            self.queue.asyncAfter(deadline: .now() + 6.0, execute: stopWork)""")
    text = replace_once(text,
        "    private func cancelControllerSavedUUIDFallbackOnQueue() {\n        controllerSavedUUIDFallbackWork?.cancel()\n        controllerSavedUUIDFallbackWork = nil\n    }",
        "    private func cancelControllerSavedUUIDFallbackOnQueue() {\n        controllerSavedUUIDFallbackWork?.cancel()\n        controllerSavedUUIDFallbackWork = nil\n        controllerFallbackScanStopWork?.cancel()\n        controllerFallbackScanStopWork = nil\n    }")
    text = replace_once(text,
        "                self.controllerFallbackScanWhileConnecting = true\n                self.controllerAdapter?.onLog?(\"已记住的控制器地址暂未响应，自动切换按名称扫描广播…\")\n                self.syncUnderlyingScanOnQueue()",
        """                self.controllerFallbackScanWhileConnecting = true
                self.controllerAdapter?.onLog?("已记住的控制器地址暂未响应，短扫 6 秒匹配广播后转静默守候…")
                self.syncUnderlyingScanOnQueue()
                self.controllerFallbackScanStopWork?.cancel()
                let stopWork = DispatchWorkItem { [weak self] in
                    guard let self, self.controllerFallbackScanWhileConnecting else { return }
                    self.controllerFallbackScanWhileConnecting = false
                    self.controllerFallbackScanStopWork = nil
                    self.syncUnderlyingScanOnQueue()
                }
                self.controllerFallbackScanStopWork = stopWork
                self.queue.asyncAfter(deadline: .now() + 6.0, execute: stopWork)""")
    text = replace_once(text,
        "    private func cancelBMSSavedUUIDFallbackOnQueue() {\n        bmsSavedUUIDFallbackWork?.cancel()\n        bmsSavedUUIDFallbackWork = nil\n    }",
        "    private func cancelBMSSavedUUIDFallbackOnQueue() {\n        bmsSavedUUIDFallbackWork?.cancel()\n        bmsSavedUUIDFallbackWork = nil\n        bmsFallbackScanStopWork?.cancel()\n        bmsFallbackScanStopWork = nil\n    }")
    text = replace_once(text,
        "                self.bmsFallbackScanWhileConnecting = true\n                self.bmsAdapter?.onLog?(\"已记住的 BMS 设备地址暂未响应，自动切换按名称扫描广播…\")\n                self.syncUnderlyingScanOnQueue()",
        """                self.bmsFallbackScanWhileConnecting = true
                self.bmsAdapter?.onLog?("已记住的 BMS 设备地址暂未响应，短扫 6 秒匹配广播后转静默守候…")
                self.syncUnderlyingScanOnQueue()
                self.bmsFallbackScanStopWork?.cancel()
                let stopWork = DispatchWorkItem { [weak self] in
                    guard let self, self.bmsFallbackScanWhileConnecting else { return }
                    self.bmsFallbackScanWhileConnecting = false
                    self.bmsFallbackScanStopWork = nil
                    self.syncUnderlyingScanOnQueue()
                }
                self.bmsFallbackScanStopWork = stopWork
                self.queue.asyncAfter(deadline: .now() + 6.0, execute: stopWork)""")
    text = replace_once(text, "        cancelSavedUUIDFallbackOnQueue()\n        fallbackScanWhileConnecting = false\n        stopConnectedReprobeTimerOnQueue()\n        activePeripheral = peripheral", """        guard hostBLE.acquire(peripheral.identifier, hostBLEOwner) else {
            onDisconnected?("设备已有 Polaris 蓝牙会话，请先断开")
            return
        }
        cancelSavedUUIDFallbackOnQueue()
        fallbackScanWhileConnecting = false
        stopConnectedReprobeTimerOnQueue()
        activePeripheral = peripheral""")
    text = replace_once(text, "    private func beginImmediateControllerConnectOnQueue(_ peripheral: CBPeripheral, isSavedUUIDAttempt: Bool) {", """    private func beginImmediateControllerConnectOnQueue(_ peripheral: CBPeripheral, isSavedUUIDAttempt: Bool) {
        guard hostBLE.acquire(peripheral.identifier, hostBLEOwner) else {
            controllerAdapter?.onDisconnected?(controllerClientAttemptToken, "设备已有 Polaris 蓝牙会话，请先断开")
            return
        }""")
    text = replace_once(text, "    private func initiateBMSPeripheralConnection(_ peripheral: CBPeripheral, isSavedUUIDAttempt: Bool) {", """    private func initiateBMSPeripheralConnection(_ peripheral: CBPeripheral, isSavedUUIDAttempt: Bool) {
        guard hostBLE.acquireBattery(peripheral.identifier, hostBLEOwner) else {
            bmsAdapter?.onDisconnected?("设备已有 Polaris 蓝牙会话，请先断开")
            return
        }""")
    for event in ("didFailToConnect", "didDisconnectPeripheral"):
        anchor = "    func centralManager(_ central: CBCentralManager, " + event + " peripheral: CBPeripheral, error: Error?) {"
        text = replace_once(text, anchor, anchor + "\n        hostBLE.release(peripheral.identifier, hostBLEOwner)")
    text = replace_once(text, "        let mapped = mapState(central.state)\n", """        if central.state == .poweredOff || central.state == .unauthorized || central.state == .unsupported {
            hostBLE.releaseAll(hostBLEOwner)
        }
        let mapped = mapState(central.state)
""")
    return text

def adapt_background_keep_alive(text):
    # 使用 48 kHz（硬件与蓝牙 A2DP 原生采样率）避免 8 kHz 重采样干扰蓝牙音频；
    # volume=1.0 配合 ±4 LSB（-78 dBFS）严格非零静音防 iOS 26/27 假静音挂起；
    # 路由变化时仅在类别真正离开 .playback/.playAndRecord 或旧设备断开导致停播时才恢复，
    # 不因新蓝牙耳机接入或同类 .categoryChange 无谓重启播放。
    text = replace_once(text,
        "let wav = Self.makeSubAudibleKeepAliveWAV(durationSeconds: 1.0, sampleRate: 8000, freqHz: 20.0)",
        "let wav = Self.makeSubAudibleKeepAliveWAV(durationSeconds: 1.0, sampleRate: 48000, freqHz: 20.0)")
    text = replace_once(text, "            p.volume = 0.005", "            p.volume = 1.0")
    text = replace_once(text, "                player.volume = 0.005", "                player.volume = 1.0")
    text = replace_once(text,
        """        if reason == .oldDeviceUnavailable || reason == .newDeviceAvailable || reason == .categoryChange {
            resumePlaybackIfNeeded(reason: "音频路由变更")
        }""",
        """        if reason == .categoryChange {
            let cat = AVAudioSession.sharedInstance().category
            if cat != .playback && cat != .playAndRecord {
                resumePlaybackIfNeeded(reason: "音频类别变更")
            }
        } else if reason == .oldDeviceUnavailable {
            resumePlaybackIfNeeded(reason: "音频设备断开")
        }""")
    return text

def adapt_audio_session_coordinator(text):
    # 协调宿主侧 CPKeepAlive / 充电保活：宿主仍持有音频会话时，绝不调用 setActive(false) 把对方打断。
    text = replace_once(text,
        "    private var appliedState: AppliedState?",
        """    private var appliedState: AppliedState?
    private var hostAudioActiveProvider: (() -> Bool)?

    func setHostAudioActiveProvider(_ provider: @escaping () -> Bool) {
        lock.withLock { hostAudioActiveProvider = provider }
    }

    private func isHostAudioBusy() -> Bool {
        let provider: (() -> Bool)? = lock.withLock { hostAudioActiveProvider }
        return provider?() ?? false
    }""")
    text = replace_once(text,
        """        if shouldDeactivateNow {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }""",
        """        if shouldDeactivateNow && !isHostAudioBusy() {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }""")
    text = replace_once(text,
        """            } else {
                try session.setActive(false, options: .notifyOthersOnDeactivation)
            }""",
        """            } else if !isHostAudioBusy() {
                try session.setActive(false, options: .notifyOthersOnDeactivation)
            }""")
    return text

def adapt_gallery(text):
    # Keep the original rendered image, swipe, step and dismiss gestures.
    # Present above the host's entire tab shell, not inside its clipped content.
    text = replace_once(text, "        .overlay {\n            if isZoomed {\n                zoomOverlay\n                    .transition(.opacity)\n            }\n        }\n        .animation(.easeInOut(duration: 0.18), value: isZoomed)", "        .fullScreenCover(isPresented: $isZoomed) {\n            zoomOverlay\n                .frame(maxWidth: .infinity, maxHeight: .infinity)\n                .background(Color.black.ignoresSafeArea())\n        }")
    text = replace_once(text, "            } else {\n                previewEngine.pauseSimulation()\n            }\n        }\n        .onChange(of: scenePhase)", "            } else {\n                isZoomed = false\n                previewEngine.pauseSimulation()\n            }\n        }\n        .onChange(of: scenePhase)")
    for before, after in native_gallery_layout().items():
        text = replace_once(text, before, after)
    return text

def adapt_credentials(text):
    # Preserve the original credential format and storage implementation.
    # Only change its service namespace; never import old app credentials.
    return replace_once(text, '"com.zyfzsi.ninebotdash.ble"', '"com.hanlin.polaris.instrument.ble"')

def verify_resource_files(directory, expected):
    """Require the pinned byte-for-byte resource closure, not a recreated theme."""
    if not directory.is_dir():
        raise ValueError("Missing original resource directory: " + str(directory))
    actual = {p.relative_to(directory).as_posix(): p
              for p in directory.rglob("*") if p.is_file()}
    if set(actual) != set(expected):
        missing = sorted(set(expected) - set(actual))
        extra = sorted(set(actual) - set(expected))
        raise ValueError(f"Original resource closure mismatch: missing={missing}, extra={extra}")
    for name, digest in expected.items():
        if actual[name].is_symlink() or git_blob(actual[name].read_bytes()) != digest:
            raise ValueError("Original resource blob mismatch: " + name)

def verify_upstream_resources(upstream):
    resource = LOCK["core_resources"]
    if git_blob((upstream / "Package.swift").read_bytes()) != resource["package_blob"]:
        raise ValueError("Original resource package declaration changed")
    tree = subprocess.check_output(
        ["git", "-C", str(upstream), "rev-parse", "HEAD:" + resource["path"]],
        text=True).strip()
    if tree != resource["tree"]:
        raise ValueError("Original resource tree changed")
    verify_resource_files(upstream / resource["path"], resource["files"])
    print("Verified", len(resource["files"]), "original core resource blobs.")

def verify_built_resources(app, acknowledged):
    """Check the actual simulator application contains the original SwiftPM resources."""
    if not acknowledged:
        raise ValueError("Explicit private evaluation acknowledgment required")
    app = Path(app).resolve()
    if app.suffix != ".app" or not app.is_dir():
        raise ValueError("Expected a built Polaris application directory")
    resource = LOCK["core_resources"]
    bundles = [p for p in app.rglob(resource["bundle"]) if p.is_dir()]
    if len(bundles) != 1:
        raise ValueError("Expected exactly one original SwiftPM resource bundle in the app")
    verify_resource_files(bundles[0] / "Resources", resource["files"])
    print("Built application contains all", len(resource["files"]), "original core resource blobs.")

def verify_host_capabilities(upstream):
    """Check the original runtime's OS declarations survive host integration."""
    with (upstream / "iOSApp" / "Info.plist").open("rb") as f:
        original = plistlib.load(f)
    actual_version = original.get("CFBundleShortVersionString")
    expected_version = LOCK.get("upstream_version")
    if not expected_version or actual_version != expected_version:
        raise ValueError(
            f"Upstream version mismatch: FullRuntimeLock.json has {expected_version!r}, "
            f"upstream iOSApp/Info.plist has {actual_version!r}"
        )
    with (ROOT / "Polaris" / "Info.plist").open("rb") as f:
        host = plistlib.load(f)
    for key, value in original.items():
        if key.startswith("NS") and key.endswith("UsageDescription"):
            if not isinstance(host.get(key), str) or not host[key].strip():
                raise ValueError("Missing host privacy usage description: " + key)
    for key in ("UIBackgroundModes", "UIRequiredDeviceCapabilities",
                "UISupportedInterfaceOrientations"):
        missing = set(original.get(key, [])) - set(host.get(key, []))
        if missing:
            raise ValueError("Missing host " + key + ": " + ", ".join(sorted(missing)))
    print("Original iOS privacy descriptions, background modes, capabilities and orientations covered by host.")

def stage_runtime(upstream, destination):
    upstream = Path(upstream).resolve()
    destination = Path(destination).resolve()
    if destination.exists() or upstream == destination or upstream in destination.parents:
        raise ValueError("Use a separate new disposable destination")
    def git(*args):
        return subprocess.check_output(["git", "-C", str(upstream), *args], text=True).strip()
    if git("rev-parse", "HEAD") != LOCK["commit"] or git("status", "--porcelain", "--untracked-files=all"):
        raise ValueError("Full runtime requires a pristine pinned checkout")
    verify_host_capabilities(upstream)
    verify_upstream_resources(upstream)
    actual = {p.name for p in (upstream / "iOSApp").glob("*.swift")}
    if actual != set(LOCK["files"]) | {LOCK["excluded_entry"]}:
        raise ValueError("Runtime file closure changed")
    for name, expected in {**LOCK["files"], LOCK["excluded_entry"]: LOCK["excluded_entry_blob"]}.items():
        if git_blob((upstream / "iOSApp" / name).read_bytes()) != expected:
            raise ValueError("Runtime source blob mismatch: " + name)
    sources = destination / "Sources" / "PolarisInstrumentRuntime"
    sources.mkdir(parents=True)
    for name in LOCK["license_files"]:
        shutil.copyfile(upstream / name, destination / name)
    for name in LOCK["files"]:
        data = (upstream / "iOSApp" / name).read_bytes()
        adapters = {
            "ContentView.swift": adapt_content,
            "DashboardController.swift": adapt_controller,
            "CoreBluetoothTransport.swift": adapt_ble,
            "BackgroundKeepAlive.swift": adapt_background_keep_alive,
            "AudioSessionCoordinator.swift": adapt_audio_session_coordinator,
            "KeychainCredentialStore.swift": adapt_credentials,
            "ThemeGalleryView.swift": adapt_gallery,
            "ExternalControllerSettingsView.swift": adapt_external_controller_view,
            "HotThemeMarketView.swift": adapt_hot_theme_market,
            "NavigationSheetView.swift": adapt_navigation_sheet,
        }
        if name in adapters:
            body = data.decode("utf-8")
            body = adapters[name](body)
            data = ("// Modified 2026-12-07 for unofficial Polaris integration.\n" + body).encode("utf-8")
        (sources / name).write_bytes(data)
    (sources / "PolarisInstrumentRoot.swift").write_text("""// Polaris integration adapter, 2026-12-07.
#if os(iOS)
import SwiftUI
import NinebotDashCore
@MainActor
public final class PolarisInstrumentSession: ObservableObject {
    fileprivate let controller: DashboardController
    public init(hostBattery: PolarisHostBatteryFeed, hostProjection: PolarisProjectionHooks, hostBLE: PolarisBLEHooks) {
        controller = DashboardController(hostBattery: hostBattery, hostProjection: hostProjection, hostBLE: hostBLE)
    }
    public func shutdown() { controller.shutdownHostRuntime() }
    public func appendHostLog(_ message: String, category: String) {
        controller.appendLog(message, category: category)
    }
    public func disconnectController() { controller.disconnectExternalController() }
    public func stopControllerDiscovery() { controller.stopExternalControllerScan() }
    public func disconnectBattery() { controller.disconnectBMS() }
    public var controllerConnected: Bool { controller.controllerState.isConnected }
    public var controllerActive: Bool { controller.isControllerActive }
    public var controllerName: String { controller.externalControllerConfig.deviceNameHint }
    public var controllerStatus: String { controller.controllerState.statusText }
    public var controllerProtocol: String { controller.externalControllerConfig.kind.displayName }
    public var nativeBatteryActive: Bool { controller.isBMSActive }
    public var nativeBatteryName: String { controller.bmsConfig.deviceNameHint }
    public var nativeBatteryConnected: Bool { controller.bmsState.isConnected }
    public var nativeBatteryStatus: String { controller.bmsState.statusText }
    public var nativeBatteryProtocol: String { (controller.bmsTelemetry.detectedKind ?? controller.bmsConfig.kind).displayName }
    public var nativeBatteryIsMeter: Bool {
        let kind = controller.bmsTelemetry.detectedKind ?? controller.bmsConfig.kind
        return kind == .lanbao || kind == .luxing
    }
    public var xiaohaEnabled: Bool { controller.batterySettings.xiaohaEnabled }
    public var xiaohaBoundPrefix: String { controller.batterySettings.xiaohaBoundPrefix ?? "" }
    public func xiaohaReading(now: Date = Date()) -> (observedAt: Date, soc: Int, prefix: String, rssi: Int, ageSec: TimeInterval)? {
        guard controller.batterySettings.xiaohaEnabled,
              let reading = controller.latestXiaohaReading else { return nil }
        let age = now.timeIntervalSince(reading.observedAt)
        guard age >= 0, age <= 1800 else { return nil }
        return (reading.observedAt, reading.percent, reading.devicePrefix, reading.rssi, age)
    }
    public static let controllerMemoryKey = "nd_ext_controller_config"

    private static var storedControllerConfig: ExternalControllerConfig? {
        UserDefaults.standard.data(forKey: controllerMemoryKey)
            .flatMap { try? JSONDecoder().decode(ExternalControllerConfig.self, from: $0) }
    }

    public static var savedControllerName: String {
        savedControllerName(from: UserDefaults.standard.data(forKey: controllerMemoryKey)) ?? ""
    }

    public static func savedControllerName(from data: Data?) -> String? {
        guard let data, let config = try? JSONDecoder().decode(ExternalControllerConfig.self, from: data),
              config.isDeviceConfigured else { return nil }
        return config.deviceNameHint.isEmpty ? config.kind.displayName : config.deviceNameHint
    }

    public static var canReconnectSavedController: Bool {
        guard let config = storedControllerConfig else { return false }
        return config.enabled && config.isDeviceConfigured
    }

    public func reconnectSavedController() {
        let config = controller.externalControllerConfig
        guard config.enabled, config.isDeviceConfigured, !controller.isControllerActive else { return }
        controller.connectExternalController(disableDemoImmediately: false)
    }

    public func forgetBattery() {
        controller.disconnectBMS()
        var cfg = controller.bmsConfig
        cfg.enabled = false
        cfg.deviceNameHint = ""
        cfg.preferredDeviceID = nil
        cfg.lanbaoMatchCode = ""
        controller.updateBMSConfig(cfg)
    }
    public func controllerReadings(now: Date = Date()) -> (speed: Double?, power: Double?, voltage: Double?, current: Double?) {
        guard controller.controllerState.isConnected else { return (nil, nil, nil, nil) }
        let t = controller.controllerTelemetry
        let speed = t.freshSpeedKmh(at: ProcessInfo.processInfo.systemUptime, now: now)
        guard let observed = t.lastUpdatedAt, (0...3).contains(now.timeIntervalSince(observed)) else {
            return (speed.flatMap { $0.isFinite ? $0 : nil }, nil, nil, nil)
        }
        func finite(_ v: Double?) -> Double? { v.flatMap { $0.isFinite ? $0 : nil } }
        return (finite(speed), finite(t.powerWatts), finite(t.packVoltageVolts), finite(t.lineCurrentAmps))
    }
    public func controllerTemperatures(now: Date = Date()) -> (controllerTempC: Int?, motorTempC: Int?) {
        guard controller.controllerState.isConnected else { return (nil, nil) }
        let t = controller.controllerTelemetry
        guard let observed = t.lastUpdatedAt, (0...3).contains(now.timeIntervalSince(observed)) else {
            return (nil, nil)
        }
        return (t.controllerTempC, t.motorTempC)
    }
    public func nativeBatteryReadings(now: Date = Date()) -> (observedAt: Date, soc: Int?, voltage: Double?, current: Double?, power: Double?)? {
        guard controller.bmsState.isConnected else { return nil }
        let t = controller.bmsTelemetry
        guard let observed = t.lastUpdatedAt, (0...8).contains(now.timeIntervalSince(observed)), t.hasValidBatteryData else { return nil }
        return (observed, t.socPercent, t.packVoltageVolts, t.currentAmps, t.dischargePowerWatts)
    }
    public func nativeBatteryPackSpec(now: Date = Date()) -> (designCapacityAh: Double?, remainingCapacityAh: Double?, cellCount: Int?, voltage: Double?, dischargePowerWatts: Double?)? {
        guard controller.bmsState.isConnected else { return nil }
        let t = controller.bmsTelemetry
        guard let observed = t.lastUpdatedAt, (0...8).contains(now.timeIntervalSince(observed)), t.hasValidBatteryData else { return nil }
        return (t.designCapacityAh, t.remainingCapacityAh, t.cellCount, t.packVoltageVolts, t.dischargePowerWatts)
    }
    public func forgetController() {
        controller.disconnectExternalController()
        controller.updateExternalControllerConfig(Self.withoutRememberedDevice(controller.externalControllerConfig))
    }

    public static func forgetStoredController() {
        guard let existing = storedControllerConfig,
              let data = try? JSONEncoder().encode(withoutRememberedDevice(existing)) else { return }
        UserDefaults.standard.set(data, forKey: controllerMemoryKey)
    }

    private static func withoutRememberedDevice(_ existing: ExternalControllerConfig) -> ExternalControllerConfig {
        var config = existing
        config.enabled = false
        config.deviceNameHint = ""
        config.preferredDeviceID = nil
        config.lingboBondPassword = ""
        config.lastAutoSyncedSummary = nil
        return config
    }

}
@MainActor
public struct PolarisInstrumentRoot: View {
    private let session: PolarisInstrumentSession
    private let onCarPlay: () -> Void
    private let hostSessionActive: () -> Bool
    private let hostVisible: Bool
    public init(session: PolarisInstrumentSession, hostSessionActive: @escaping () -> Bool, hostVisible: Bool, onCarPlay: @escaping () -> Void) {
        self.session = session
        self.hostSessionActive = hostSessionActive
        self.hostVisible = hostVisible
        self.onCarPlay = onCarPlay
    }
    public var body: some View { ContentView(onCarPlay: onCarPlay, controller: session.controller, hostSessionActive: hostSessionActive, hostVisible: hostVisible) }
}
@MainActor
public struct PolarisControllerDeviceDetail: View {
    private let session: PolarisInstrumentSession
    private let scanOnEntry: Bool
    public init(session: PolarisInstrumentSession, scanOnEntry: Bool = false) {
        self.session = session
        self.scanOnEntry = scanOnEntry
    }
    public var body: some View {
        ExternalControllerSettingsView(controller: session.controller, embedsInNavigationStack: false, hostScanOnEntry: scanOnEntry)
    }
}
/// Host scan panel: original scan, registry and selection; no duplicate protocol client.
@MainActor
public struct PolarisControllerScanPanel<EmptyContent: View>: View {
    @ObservedObject private var controller: DashboardController
    @ObservedObject private var scan: AccessoryDeviceScan
    private let surface: Color
    private let ink: Color
    private let secondary: Color
    private let accent: Color
    private let icon: String
    @Binding private var scanning: Bool
    private let refreshID: UUID
    private let onSelected: () -> Void
    private let emptyContent: () -> EmptyContent
    @State private var includeUnknown = false

    public init(session: PolarisInstrumentSession, surface: Color, ink: Color,
                secondary: Color, accent: Color, icon: String,
                scanning: Binding<Bool>, refreshID: UUID, onSelected: @escaping () -> Void,
                @ViewBuilder emptyContent: @escaping () -> EmptyContent) {
        self.controller = session.controller
        self.scan = session.controller.controllerDeviceScan
        self.surface = surface
        self.ink = ink
        self.secondary = secondary
        self.accent = accent
        self.icon = icon
        self._scanning = scanning
        self.refreshID = refreshID
        self.onSelected = onSelected
        self.emptyContent = emptyContent
    }

    private var devices: [BLEDiscoveredDevice] {
        (includeUnknown ? scan.snapshot.devices : scan.snapshot.matchingDevices)
            .filter { !$0.isNinebotCandidate }
    }

    /// 扫描到记忆中/同名的控制器时自动连接一次，行为对齐保护板：
    /// 用户点开扫描后不必再手动点设备列表。
    @State private var autoConnectAttempted = false

    private func autoConnectIfNeeded() {
        guard !autoConnectAttempted, !controller.isControllerActive, scanning else { return }
        let remembered = PolarisInstrumentSession.savedControllerName
        guard !remembered.isEmpty else { return }
        guard let match = devices.first(where: {
            $0.name.compare(remembered, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) else { return }
        autoConnectAttempted = true
        guard controller.connectSelectedHostController(match) else { return }
        scanning = false
        onSelected()
    }

    public var body: some View {
        VStack(spacing: 10) {
            if controller.isControllerActive {
                Text("控制器已连接或正在连接，可在上方品牌协议中管理。")
                    .font(.footnote).foregroundStyle(secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14).background(surface, in: RoundedRectangle(cornerRadius: 14))
            } else {
                Toggle("显示未识别的设备", isOn: $includeUnknown)
                    .font(.subheadline).foregroundStyle(ink).tint(accent)
                    .padding(14).background(surface, in: RoundedRectangle(cornerRadius: 14))
                if devices.isEmpty {
                    emptyContent()
                } else {
                    Color.clear.frame(height: 0)
                        .onAppear { autoConnectIfNeeded() }
                        .onChange(of: devices.count) { _, _ in autoConnectIfNeeded() }
                }
                ForEach(devices) { device in
                    Button {
                        guard controller.connectSelectedHostController(device) else { return }
                        scanning = false
                        onSelected()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: icon)
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(ink)
                                .frame(width: 42, height: 42)
                                .background(accent.opacity(0.20), in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(device.name).font(.headline).foregroundStyle(ink).lineLimit(1)
                                Text(ExternalControllerRegistry.scannerBadgeText(for: device) ?? "未识别 · 请在设置确认协议")
                                    .font(.caption).foregroundStyle(secondary)
                            }
                            Spacer(minLength: 4)
                            Text(device.rssi == 0 ? "系统已连" : (device.rssi == 127 ? "—" : (device.rssi >= -65 ? "信号强" : (device.rssi >= -80 ? "信号中" : "信号弱"))))
                                .font(.caption).foregroundStyle(secondary)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(secondary)
                        }
                        .padding(14).background(surface, in: RoundedRectangle(cornerRadius: 18))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .task(id: refreshID) {
            controller.stopExternalControllerScan()
            scanning = false
            guard !controller.isControllerActive else { return }
            controller.startExternalControllerScan()
            scanning = true
            do { try await Task.sleep(nanoseconds: 15_000_000_000) }
            catch { return }
            guard !Task.isCancelled else { return }
            controller.stopExternalControllerScan()
            scanning = false
        }
        .onDisappear {
            controller.stopExternalControllerScan()
            scanning = false
        }
    }
}
@MainActor
public struct PolarisInstrumentDiagnosticLogs: View {
    private let session: PolarisInstrumentSession
    public init(session: PolarisInstrumentSession) { self.session = session }
    public var body: some View {
        PolarisNativeDiagnosticLogs(controller: session.controller)
    }
}
@MainActor
public struct PolarisBatteryDeviceSettings: View {
    private let session: PolarisInstrumentSession
    public init(session: PolarisInstrumentSession) { self.session = session }
    public var body: some View {
        BatterySettingsView(controller: session.controller)
    }
}
#endif
""", encoding="utf-8")
    shutil.copyfile(HERE / "PolarisHostBatteryFeed.swift", sources / "PolarisHostBatteryFeed.swift")
    shutil.copyfile(HERE / "PolarisProjectionHooks.swift", sources / "PolarisProjectionHooks.swift")
    shutil.copyfile(HERE / "PolarisBLEHooks.swift", sources / "PolarisBLEHooks.swift")
    (destination / "Package.swift").write_text("""// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "PolarisInstrumentRuntime",
    platforms: [.iOS(.v17)],
    products: [.library(name: "PolarisInstrumentRuntime", targets: ["PolarisInstrumentRuntime"])],
    dependencies: [.package(name: "NinebotDash", path: """ + json.dumps(str(upstream)) + """)],
    targets: [.target(name: "PolarisInstrumentRuntime",
        dependencies: [.product(name: "NinebotDashCore", package: "NinebotDash")],
        swiftSettings: [.swiftLanguageMode(.v5)])]
)
""", encoding="utf-8")
    print("Staged all", len(LOCK["files"]), "original runtime files, with host/UI and update adaptations only.")
    return destination

def verify_source_only(upstream, acknowledged):
    """Validate pinned source closure and all iOS host patches without Xcode.
    Never mutate the supplied checkout. This is not a Swift compile or a
    transport-overlay/core build check.
    """
    if not acknowledged:
        raise ValueError("Explicit private evaluation acknowledgment required")
    upstream = Path(upstream).resolve()
    if upstream == ROOT or ROOT in upstream.parents:
        raise ValueError("Separate upstream checkout required")
    with tempfile.TemporaryDirectory(prefix="polaris-source-preflight-") as directory:
        stage = stage_runtime(upstream, Path(directory) / "Runtime")
        sources = stage / "Sources" / "PolarisInstrumentRuntime"
        generated = {p.name for p in sources.glob("*.swift")}
        expected = set(LOCK["files"]) | {"PolarisInstrumentRoot.swift",
            "PolarisHostBatteryFeed.swift", "PolarisProjectionHooks.swift", "PolarisBLEHooks.swift"}
        if generated != expected:
            raise ValueError("Generated runtime source closure mismatch")
        for name in LOCK["license_files"]:
            if not (stage / name).is_file():
                raise ValueError("Missing upstream notice: " + name)
    print("Pinned runtime source generation and closure verified; no Xcode, core overlay or iOS compilation performed.")

def generate(upstream, acknowledged):
    if not acknowledged:
        raise ValueError("Explicit private evaluation acknowledgment required")
    from customization_overlay import validated_project_spec
    spec = validated_project_spec(ROOT)
    upstream = Path(upstream).resolve()
    if upstream == ROOT or ROOT in upstream.parents:
        raise ValueError("Separate upstream checkout required")
    stage = Path(tempfile.mkdtemp(prefix="polaris-full-runtime-", dir=upstream.parent)) / "Runtime"
    stage_runtime(upstream, stage)
    # Apply the already reviewed local worker/queue drain overlay on the
    # disposable core checkout, inject Polaris first-party DashCanvas themes,
    # then add the full-runtime all-transport barrier.
    apply_transport_overlay(upstream, True)
    apply_polaris_themes(upstream)
    streamer_path = upstream / "Sources/NinebotDashCore/NinebotStreamer.swift"
    streamer_source = streamer_path.read_text(encoding="utf-8")
    streamer_source = replace_once(streamer_source,
        "    /// Submits a rendered BGRA pixel buffer using a latest-frame-wins policy.",
        """    /// Host lease barrier. The MainActor controller must not restart until
    /// completion. Wait for both local transport queues, including PXC workers
    /// left by an earlier model switch. Not a remote or BLE exit acknowledgement.
    public func polarisStopAllAndDrain(sendPeerStop: Bool = true, completion: @escaping () -> Void) {
        polarisStop(sendPeerStop: sendPeerStop)
        let drains = DispatchGroup()
        drains.enter()
        queue.async { [self] in
            _ = self.stats
            drains.leave()
        }
        drains.enter()
        zeehoStreamer.polarisStopAndDrain(sendPeerStop: sendPeerStop) {
            drains.leave()
        }
        drains.notify(queue: .global(qos: .userInitiated), execute: completion)
    }

    /// Submits a rendered BGRA pixel buffer using a latest-frame-wins policy.""")
    streamer_path.write_text(streamer_source, encoding="utf-8")
    anchor = "targets:\n  Polaris:"
    dep = "    dependencies:\n      - target: PolarisWidget"
    if "\npackages:" in spec:
        raise ValueError("Review base package configuration")
    spec = replace_once(spec, anchor, "packages:\n  NinebotDash:\n    path: " + json.dumps(str(upstream)) +
        "\n  PolarisInstrumentRuntime:\n    path: " + json.dumps(str(stage)) + "\n\n" + anchor)
    spec = replace_once(spec, dep, "    dependencies:\n      - package: PolarisInstrumentRuntime\n        product: PolarisInstrumentRuntime\n      - package: NinebotDash\n        product: NinebotDashCore\n      - target: PolarisWidget")
    setting = "        PRODUCT_BUNDLE_IDENTIFIER: com.hanlin.polaris\n"
    spec = replace_once(spec, setting, setting + '        SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited) POLARIS_FULL_RUNTIME"\n')
    with tempfile.NamedTemporaryFile(mode="w", suffix=".yml", prefix=".polaris-full-", dir=ROOT) as f:
        f.write(spec)
        f.flush()
        subprocess.run(["xcodegen", "generate", "--spec", f.name], cwd=ROOT, check=True)
    print("Full runtime mounted in the generated private-evaluation build; no signing or distribution.")

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--upstream", type=Path)
    source.add_argument("--verify-built-app", type=Path, help="Check original resources inside the built simulator app")
    parser.add_argument("--acknowledge-private-evaluation", action="store_true")
    parser.add_argument("--verify-source-only", action="store_true", help="Check pinned source generation without Xcode or checkout mutation")
    args = parser.parse_args()
    if args.verify_built_app:
        if args.verify_source_only:
            parser.error("--verify-source-only requires --upstream")
        verify_built_resources(args.verify_built_app, args.acknowledge_private_evaluation)
    elif args.verify_source_only:
        verify_source_only(args.upstream, args.acknowledge_private_evaluation)
    else:
        generate(args.upstream, args.acknowledge_private_evaluation)
