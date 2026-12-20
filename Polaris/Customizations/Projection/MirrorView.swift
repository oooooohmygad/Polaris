import SwiftUI
import WebKit

/// CarPlay 页：单页流程——预览即操作面（点按/滑动直接控制），
/// 启动立即进进度（自检是第 0 步），Wi-Fi 与输出设置内联成卡片，无流程弹窗。
struct MirrorView: View {
    var onRevealCarPlay: (() -> Void)? = nil
    @EnvironmentObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @StateObject var store = MirrorStore()
    /// 进程级共享控制器：投屏会话与自动续投守候不随视图创建/销毁（切标签页也不中断），
    /// App 启动后由 RootView 统一武装续投，不要求用户先进入仪表页。
    @ObservedObject var controller = CPMirrorController.shared
    /// 叠画数据源（保护板优先，未连保护板时用计量模块）；1Hz 去重发布，避免整页高频重算
    @ObservedObject var overlaySource = BMSOverlayBurnIn.shared
    @ObservedObject private var ble = DeviceBLEManager.shared

    @State private var checks: [CPMirrorDiagnostics.CheckResult] = []
    @State private var runningChecks = false
    /// 自检硬性失败的合并原因（内联展示，不再弹窗）
    @State private var checkFailure: String?
    @State private var showFullscreen = false
    @State var wifiSaveTask: Task<Void, Never>?
    @State var wifiSaved = false
    @State var showLogs = false
    @State var showSettings = false
    @State var showQRScan = false
    @State var showVehicleModelPicker = false
    /// 自动投屏看护任务：App 前台时周期检测是否连上已存 Wi-Fi
    @State private var autoStartTask: Task<Void, Never>?
    /// 车机断电/离车重连时的 10930 端口就绪时刻、退避重试计数与下次允许重连时刻
    @State private var dashReconnectSubnetSince: TimeInterval?
    @State private var dashReconnectSawOffline = false
    @State private var dashReconnectSawPortDown = false
    @State private var dashReconnectAttempts = 0
    @State private var dashReconnectNextRetryAt: TimeInterval = 0
    @State private var dashReconnectLastProbeAt: TimeInterval = 0
    @State private var dashReconnectProbing = false
    @State private var mirrorStartTask: Task<Void, Never>?
    /// 调试模式（全局开关在「我的」右上角瓢虫图标）：开了才显示运行日志入口
    @ObservedObject var debugMode = DebugModeStore.shared
    /// 投屏时返回后台自动画中画（CarPlay 设置里可开关）
    @State var autoPiPOnBackground = CPDisplayConfig.autoPiPOnBackground
    /// 主屏图标大小要重启 CarPlay 才生效
    @State var displayNeedsRestart = false
    @State var carPlayAppearance = CPDisplayConfig.appearance
    @State var carPlayIconSize = CPDisplayConfig.iconSize
    @State private var exitButtonVisible = true
    @State private var exitFadeTask: Task<Void, Never>?
    @State private var showVehicleInfo = false
    /// 全屏是否横屏（用户点旋转按钮自选，不自动翻转）
    @State private var fullscreenLandscape = false
    /// 投屏时保持屏幕常亮（关闭 = 允许自动锁屏，靠保活/画中画维持会话）
    @State var keepScreenOn = CPMirrorController.keepScreenOn
    // BMS 叠画（本地状态驱动 UI；写入 UserDefaults 持久化）
    @State var bmsOverlayEnabled = BMSOverlayConfig.enabled
    @State var bmsOverlayPosition = BMSOverlayConfig.position
    @State var bmsOverlaySize = BMSOverlayConfig.size
    @State var bmsOverlayFields = BMSOverlayConfig.fields
    @State var bmsOverlayOpacity = BMSOverlayConfig.overlayOpacity
    /// 叠画是否处于「手动拖拽放置」状态：拖拽写入 customPoint 后四角预设不再高亮，
    /// 避免「按钮亮着左上、卡片却停在中间」的视觉冲突；点四角任一即回到预设态。
    @State var bmsOverlayCustom = BMSOverlayConfig.customPoint != nil
    // ↑ 标注 internal（无 private）的成员被 MirrorView+Settings.swift 扩展使用，勿改回 private

    var body: some View {
        // 生命周期修饰链拆出 body（表达式过大导致编译器类型检查超时）
        withLifecycleModifiers(
            mainContent
                .background(Theme.groupedBackground)
        )
    }

    /// 页面主体（标题 + 预览 + 启动卡）：固定布局不滚动，
    /// 内容按屏排布，小屏机型靠预览区自适应高度容纳
    private var mainContent: some View {
        VStack(spacing: 14) {
            LargeTitle("CarPlay", subtitle: "本机连接与仪表投屏") {
                HStack(spacing: 10) {
                    circleIcon("gearshape", label: "CarPlay 设置") { showSettings = true }
                    // 运行日志只在调试模式下显示（全局开关在「我的」右上角瓢虫图标）
                    if debugMode.isEnabled {
                        circleIcon("doc.text.magnifyingglass", label: "运行日志") { showLogs = true }
                    }
                }
            }
            .staggerIn(0)
            .padding(.top, 8)

            previewSection.staggerIn(1)

            launchCard.staggerIn(2)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.page)
        .padding(.bottom, 118)
    }

    /// onAppear / onChange / sheet / 全屏 cover 等生命周期修饰（从 body 拆出）
    private func withLifecycleModifiers(_ view: some View) -> some View {
        view
            .onAppear {
                // 只做本地检查；蓝牙/定位/本地网络权限一律延迟到真正需要时
                store.recheckIdentity()
                overlaySource.synchronizeEnabled()
                bmsOverlayCustom = BMSOverlayConfig.customPoint != nil
                if !controller.phase.isRunning,
                   !controller.shouldAutoResumeAfterReconnect,
                   ProjectionSessionGate.shared.owner == nil,
                   // 意图由「手动开始投屏」锚定、「手动停止」清除（24h 有效）——
                   // 它存在就说明用户处于投屏状态且没有收手，App 重启后允许自动续投
                   // （手机靠近车机热点 + 车机开机 + 10930 就绪即自动连接并投屏）。
                   // 没有手动开始过投屏 → 没有意图 → 不会误投（问题 1 仍被封住）。
                   ProjectionResumePolicy.shouldArmPersistedAutoResume(
                       hasPersistedIntent: ProjectionResumePolicy.loadIntent(for: .carPlay) != nil
                   ) {
                    controller.armPersistedAutoResume()
                }
                startAutoStartWatcherIfNeeded()
            }
            .onDisappear {
                autoStartTask?.cancel()
                autoStartTask = nil
            }
            #if POLARIS_FULL_RUNTIME
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("Polaris.host.didLogout"))) { _ in
                autoStartTask?.cancel()
                autoStartTask = nil
                mirrorStartTask?.cancel()
                showFullscreen = false
                controller.stop(reason: "退出登录")
            }
            #endif
            // 叠画数据刷新不再挂 onChange：BLE 实时数据高频变化会把主线程
            // 轰炸出卡顿，且切页/锁屏后 onChange 停刷导致仪表数据冻结。
            // 仅启用叠画时运行定时器；切页/锁屏仍保留原有刷新。
            .onChange(of: bmsOverlayEnabled) { _, value in
                BMSOverlayConfig.enabled = value
                overlaySource.synchronizeEnabled()
            }
            .onChange(of: bmsOverlayPosition) { _, _ in refreshBMSOverlayBurnIn() }
            .onChange(of: bmsOverlaySize) { _, _ in refreshBMSOverlayBurnIn() }
            .onChange(of: bmsOverlayFields) { _, _ in refreshBMSOverlayBurnIn() }
            .onChange(of: controller.phase) { _, phase in
                handlePhase(phase)
            }
            // CarPlay 主屏「车辆按钮」点按（requestUI）：退全屏并弹车辆信息页
            .onChange(of: controller.carUIRequestID) { _, id in
                guard id != nil else { return }
                onRevealCarPlay?()
                showFullscreen = false
                showVehicleInfo = true
            }
            .sheet(isPresented: $showVehicleInfo) { vehicleInfoSheet }
            .sheet(isPresented: $showSettings) { settingsSheet }
            .onChange(of: showSettings) { _, shown in
                if !shown { displayNeedsRestart = false }
            }
            .sheet(isPresented: $showLogs) { logsSheet }
            .onChange(of: showFullscreen) { _, active in
                handleFullscreenToggle(active)
            }
            // 回后台自动切画中画：退后台只登记等待，由系统
            // Home 手势转场自动从内联画面接管（不主动 startPictureInPicture）。
            // 全屏页里按 Home 同样生效，不再被 showFullscreen 拦截。
            // 锁屏会先走 .inactive（退后台前停本地解码与画中画），再走 .background（判后台资格）。
            .onChange(of: scenePhase) { _, phase in
                // 后台时叠画渲染节流从 0.8s 拉长到 3s：切后台瞬间主线程被
                // 全树重算 + 系统快照占满，高频渲染是卡死嫌疑之一
                BMSOverlayBurnIn.isAppBackground = phase != .active
                handleScenePhase(phase)
            }
            // 自动投屏：开关切换时启停看护；连上目标 Wi-Fi 立即检测一次
            .onChange(of: store.autoStartOnWiFi) { _, enabled in
                if enabled { startAutoStartWatcherIfNeeded() }
                else {
                    autoStartTask?.cancel()
                    autoStartTask = nil
                }
            }
            .onChange(of: store.currentSSID) { _, _ in
                // 车机重启自动续投不要求前台：连上网段变化立即驱动一次探测（问题 2）
                maybeResumeAfterReconnect()
                maybeAutoStartCarPlay()
            }
            .onChange(of: controller.shouldAutoResumeAfterReconnect) { _, pending in
                dashReconnectSubnetSince = nil
                dashReconnectSawPortDown = false
                dashReconnectLastProbeAt = 0
                if pending {
                    dashReconnectSawOffline = !CPUserFacing.onDashboardSubnet(store.dashboardIP)
                    dashReconnectAttempts = 0
                    dashReconnectNextRetryAt = 0
                    startAutoStartWatcherIfNeeded()
                }
            }
            .fullScreenCover(isPresented: $showFullscreen) {
                fullscreenView
            }
    }

    /// 全屏开合：退出恢复竖屏 + 主动要关键帧防预览黑屏
    private func handleFullscreenToggle(_ active: Bool) {
        if !active {
            fullscreenLandscape = false
            setFullscreenLandscape(false)
            controller.requestKeyFrame()
        }
    }

    /// 前后台/锁屏：业务判断全部在总控里（退后台停本地解码与画中画、
    /// 进后台判后台资格、回前台恢复 + 补关键帧），这里只转场景。
    private func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            store.recheckIdentity()
            controller.resumeFromBackground()
            if controller.shouldAutoResumeAfterReconnect && !controller.phase.isRunning {
                VehiclePowerMonitor.shared.triggerRefreshIfNeeded(minInterval: 2.0)
                maybeAutoStartCarPlay()
            }
            startAutoStartWatcherIfNeeded()
            controller.syncAutoPictureInPicturePolicy()
        case .inactive:
            controller.willResignActive()
            if autoPiPOnBackground { controller.prepareBackgroundPiP() }
        case .background:
            // 自动画中画兜底：系统没从内联画面接管时主动拉起一次
            controller.handleSceneGoingBackground()
            controller.enterBackground()
        @unknown default: break
        }
    }

    // MARK: - 自动投屏（连上已存 Wi-Fi 自动启动）

    /// App 在前台、且还没在投屏时，隔几秒看一次是不是已经连上保存的 Wi-Fi 或车机重启后的仪表网段。
    /// 不在前台就只睡觉，避免后台空转定位。
    private func startAutoStartWatcherIfNeeded() {
        guard store.autoStartOnWiFi || controller.shouldAutoResumeAfterReconnect else { return }
        autoStartTask?.cancel()
        autoStartTask = Task { @MainActor in
            while !Task.isCancelled {
                // 车机重启自动续投在后台也继续守候（问题 2）：
                // 车机关机热点掉线会拆掉 controller 内 10930 守候器，只剩这里能驱动重连，
                // 过去被 scenePhase == .active 挡住，人在车旁但 App 在后台就永远不重投。
                if controller.shouldAutoResumeAfterReconnect, !controller.phase.isRunning {
                    store.detectSSID()
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    if !Task.isCancelled { maybeResumeAfterReconnect() }
                } else if scenePhase == .active, !controller.phase.isRunning {
                    store.detectSSID()
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    if !Task.isCancelled { maybeAutoStartCarPlay() }
                }
                let gapNs: UInt64 = controller.shouldAutoResumeAfterReconnect ? 1_200_000_000 : 3_500_000_000
                try? await Task.sleep(nanoseconds: gapNs)
            }
        }
    }

    /// 结合当前手机 Wi-Fi 网段推导有效极核仪表 IP：
    /// 若配置的是默认已知网关（如 192.168.0.1），而实际连的是另一极核网段（如 192.168.49.x），自动切到 192.168.49.1。
    private func resolvedDashboardIP() -> String {
        let configured = store.dashboardIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let local = CPMirrorDiagnostics.localIPv4() ?? ""
        let liveSubnet = ProjectionResumePolicy.subnetPrefix(local)
        if !liveSubnet.isEmpty {
            let candidateGateway = liveSubnet + "1"
            if ProjectionResumePolicy.subnetPrefix(configured) == liveSubnet {
                return configured
            }
            if (configured.isEmpty || ZeehoMirrorLink.knownGateways.contains(configured)),
               ZeehoMirrorLink.knownGateways.contains(candidateGateway) {
                return candidateGateway
            }
        }
        return configured
    }

    private func maybeAutoStartCarPlay() {
        guard model.isLoggedIn, scenePhase == .active, !runningChecks, mirrorStartTask == nil else { return }
        guard ProjectionSessionGate.shared.owner == nil else { return }
        if controller.shouldAutoResumeAfterReconnect, !controller.phase.isRunning {
            maybeResumeAfterReconnect()
            return
        }
        guard store.shouldAutoStartCarPlay(isRunning: controller.phase.isRunning) else { return }
        store.markAutoStartAttempt()
        controller.appendLog("已连上保存的 Wi-Fi，自动启动 CarPlay")
        startMirror(automatic: true)
    }

    /// 车机关机→开机后的自动续投：**不要求 App 在前台**（问题 2）。
    ///
    /// 车机关机时热点掉线会把 CarPlay 会话与 CPMirrorController 的 10930 守候器一起拆掉
    /// （`stop(failed:)` 换 token + cancel watcher），此时只剩本路径能驱动重连；
    /// 过去它被 `scenePhase == .active` 挡住，人在车旁但 App 在后台就永远不重投。
    private func maybeResumeAfterReconnect() {
        guard model.isLoggedIn, !runningChecks, mirrorStartTask == nil else { return }
        guard ProjectionSessionGate.shared.owner == nil else { return }
        guard controller.shouldAutoResumeAfterReconnect, !controller.phase.isRunning else { return }
        // 用户在这张网上手动停过投屏：车机重启也不自动恢复，直到离开该网或重开开关
        guard !store.isUserStoppedOnCurrentNetwork else { return }
        let targetIP = resolvedDashboardIP()
        // 只有手机真正处在车机热点所在 /24 网段才续投；「钥匙串里记过密码的任意
        // 网络（含家里路由器）」不算车机热点，避免未开自动投屏也在家里误投（问题 1）。
        let onDashNet = ProjectionResumePolicy.shouldAutoStartOnCurrentWiFi(
            localIPv4: CPMirrorDiagnostics.localIPv4() ?? "",
            dashboardIP: targetIP
        )
        if !onDashNet {
            dashReconnectSawOffline = true
            dashReconnectSubnetSince = nil
            dashReconnectAttempts = 0
            dashReconnectNextRetryAt = 0
            dashReconnectLastProbeAt = 0
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= dashReconnectNextRetryAt, !dashReconnectProbing else { return }
        let dropAt = controller.lastAutoResumeDropUptime
        let oldSessionReadyAt = dropAt > 0 ? dropAt + ProjectionResumePolicy.oldSessionCooldownSec : now
        guard now >= oldSessionReadyAt else { return }

        // 统一由纯 TCP 10930 轻探活判定车机是否真正开机就绪，不被滞后云端状态或 Wi-Fi 常驻锁死
        let elapsed = dropAt > 0 ? max(0, now - dropAt) : 0
        let probeGap = ProjectionResumePolicy.probeIntervalSec(elapsedSinceDrop: elapsed)
        if dashReconnectSubnetSince == nil {
            guard dashReconnectLastProbeAt == 0 || now - dashReconnectLastProbeAt >= probeGap else { return }
            dashReconnectLastProbeAt = now
            dashReconnectProbing = true
            Task { @MainActor in
                let reachable = await ProjectionResumePolicy.probeTCPPort(
                    host: targetIP,
                    port: ProjectionResumePolicy.defaultDashboardPort,
                    timeoutSec: 1.5
                )
                dashReconnectProbing = false
                guard controller.shouldAutoResumeAfterReconnect, !controller.phase.isRunning else { return }
                if !reachable {
                    dashReconnectSawPortDown = true
                    dashReconnectSubnetSince = nil
                    dashReconnectAttempts = 0
                    return
                }
                let readyNow = ProcessInfo.processInfo.systemUptime
                dashReconnectSubnetSince = readyNow
                let settle = ProjectionResumePolicy.settleAfterPortReadySec(sawPortDown: dashReconnectSawPortDown)
                controller.appendLog("车机 \(targetIP):10930 服务已就绪，\(Int(settle)) 秒后自动恢复 CarPlay 与仪表投屏")
            }
            return
        }

        let settleSec = ProjectionResumePolicy.settleAfterPortReadySec(sawPortDown: dashReconnectSawPortDown)
        guard now >= (dashReconnectSubnetSince ?? now) + settleSec else { return }
        dashReconnectAttempts += 1
        let backoff = ProjectionResumePolicy.handshakeRetryBackoffSec(attempt: dashReconnectAttempts)
        dashReconnectNextRetryAt = now + backoff
        dashReconnectSubnetSince = nil
        controller.appendLog("10930 已就绪，发起第 \(dashReconnectAttempts) 次自动恢复 CarPlay 与仪表投屏")
        startMirror(automatic: true)
    }

    /// Wi-Fi 未连上仪表热点时自动弹设置（启动预检里调用）
    private func openSettingsForWiFiIfNeeded() {
        let current = store.currentSSID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolved = store.resolvedSSID
        // 已定位到当前 Wi-Fi 且与预设一致 → 不打扰
        if !current.isEmpty, current == resolved { return }
        showSettings = true
        controller.appendLog("当前 Wi-Fi 与预设不一致，已打开设置以便填写当前网络")
    }

    // MARK: - 预览区（第一交互面）

    /// 预览框固定 1024:480。投屏分辨率只改仪表输出，不改这块的大小。
    private var streamAspect: CGFloat { 1024.0 / 480.0 }

    /// 出画前是同尺寸舞台；出画后卡片可点按转发触控，全屏 / 画中画在画面下方。
    @ViewBuilder
    private var previewSection: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                DomainColor.c121826,
                                DomainColor.c1C2740
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                if controller.hasVideo {
                    CPPreviewView(controller: controller, paused: showFullscreen, interactive: true)
                    GeometryReader { geo in
                        if bmsOverlayEnabled {
                            BMSDraggableOverlay(
                                size: bmsOverlaySize,
                                fields: bmsOverlayFields,
                                realtime: overlaySource.previewRealtime,
                                connected: overlaySource.previewConnected,
                                canvas: geo.size,
                                batterySample: overlaySource.previewBattery,
                                controllerSample: overlaySource.previewController
                            )
                        }
                    }
                    .clipped()
                } else {
                    Image(systemName: controller.phase.isRunning
                          ? "iphone.gen3.radiowaves.left.and.right"
                          : "airplayvideo")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.72))
                }
            }
            .aspectRatio(streamAspect, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.18), radius: 18, y: 8)

            if controller.hasVideo {
                HStack(spacing: 10) {
                    previewActionButton(icon: "arrow.up.left.and.arrow.down.right", title: "全屏") {
                        showFullscreen = true
                    }
                    previewActionButton(icon: "pip.enter", title: "画中画") {
                        _ = controller.startPictureInPicture()
                    }
                }
            }
        }
        .padding(.horizontal, -8)
    }

    /// 预览下方操作行的宽按钮
    private func previewActionButton(icon: String, title: String,
                                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .scaledFont(14, weight: .semibold)
                .foregroundStyle(Theme.label)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
    }

    // MARK: - Wi-Fi 预设

    /// 标题右侧圆形图标按钮
    private func circleIcon(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        AppleProHeaderButton(symbol: icon, label: label, action: action)
    }

    // MARK: - 车辆信息页（CarPlay 主屏车辆按钮点按后弹出）

    @State private var refreshingInfo = false

    private var vehicleInfoSheet: some View {
        SheetShell(
            title: "车辆信息",
            subtitle: "在 CarPlay 主屏点按车辆按钮打开",
            onClose: { showVehicleInfo = false },
            trailing: {
                Button {
                    refreshInfo()
                } label: {
                    Group {
                        if refreshingInfo {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 14, weight: .semibold))
                        }
                    }
                    .foregroundStyle(Theme.brand)
                    .frame(width: 44, height: 44)
                    .background(Theme.surfaceAlt, in: Circle())
                }
                .disabled(refreshingInfo)
                .accessibilityLabel("刷新车辆数据")
            }
        ) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    if let vehicle = model.selectedVehicle {
                        AppleCard(padding: 16) {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 10) {
                                    Image(systemName: "car.fill")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(Theme.brand)
                                        .frame(width: 28)
                                    Text(vehicle.name)
                                        .font(Theme.headline)
                                        .foregroundStyle(Theme.label)
                                    Spacer(minLength: 0)
                                    StatusPill(text: vehicle.isOnline ? "在线" : "离线",
                                               color: vehicle.isOnline ? AppleProColors.charge : Theme.secondary)
                                }
                                Divider()
                                vehicleInfoRow("battery.100percent", "电量",
                                               "\(vehicle.soc)% · 续航 \(vehicle.rangeKm) km")
                                vehicleInfoRow("bolt.fill", "充电状态",
                                               vehicle.isCharging ? "充电中" : "未充电")
                                vehicleInfoRow("lock.fill", "锁车状态",
                                               vehicle.isLocked ? "已锁车" : "已解锁")
                                if let tire = model.tire {
                                    if let front = tire.frontBar, let rear = tire.rearBar {
                                        vehicleInfoRow("gauge.high", "胎压",
                                                       String(format: "前 %.1f bar · 后 %.1f bar", front, rear))
                                    }
                                    if let front = tire.frontTemp, let rear = tire.rearTemp {
                                        vehicleInfoRow("thermometer.medium", "胎温",
                                                       String(format: "前 %.0f℃ · 后 %.0f℃", front, rear))
                                    }
                                }
                                if let battery = model.liveBatteryOfSelected {
                                    vehicleInfoRow("bolt.horizontal.fill", "电池电压",
                                                   String(format: "%.1f V", battery.voltage))
                                    if let power = battery.power, power > 0 {
                                        vehicleInfoRow("waveform.path.ecg", "实时功率",
                                                       String(format: "%.0f W", power))
                                    }
                                    if let current = battery.current, current > 0 {
                                        vehicleInfoRow("arrow.up.arrow.down", "实时电流",
                                                       String(format: "%.1f A", current))
                                    }
                                    vehicleInfoRow("thermometer.medium", "电池温度",
                                                   String(format: "%.1f ℃", battery.temperature))
                                }
                                if let updated = model.lastUpdatedAt {
                                    vehicleInfoRow("clock.arrow.circlepath", "数据更新于",
                                                   DateFormatter.localizedString(from: updated,
                                                                                dateStyle: .none, timeStyle: .short))
                                }
                            }
                        }
                    } else {
                        AppleCard(padding: 16) {
                            Text("暂无车辆数据（未登录或列表未加载）")
                                .font(Theme.footnote)
                                .foregroundStyle(Theme.secondary)
                        }
                    }

                    AppleCard(padding: 16) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 10) {
                                // "carplay" 符号在当前系统不存在（carplay.fill 同理，
                                // 之前已验证无效），Image(systemName:) 找不到符号会
                                // 静默渲染成空白 → 图标看着是「透明」的。
                                // 换成确认存在的 airplayvideo（Tab 栏同款，SF Symbols 1 起）。
                                Image(systemName: "airplayvideo")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(Theme.brand)
                                    .frame(width: 28)
                                Text("CarPlay 状态")
                                    .font(Theme.headline)
                                    .foregroundStyle(Theme.label)
                                Spacer(minLength: 0)
                            }
                            Divider()
                            vehicleInfoRow("dot.radiowaves.left.and.right", "连接",
                                           controller.phase.label)
                            vehicleInfoRow("gauge.with.needle", "极核仪表投屏",
                                           controller.zeehoSpecText)
                        }
                    }
                }
                .padding(.horizontal, Theme.page)
                .padding(.top, 16)
                .padding(.bottom, 40)
            }
            .background(Theme.groupedBackground)
        }
        .sheetChrome()
        .onAppear {
            // 打开即补一次车辆数据，避免图标/文字因数据未加载而空白
            if model.selectedVehicle == nil {
                Task { await model.loadVehicles() }
            }
            refreshInfo()
        }
    }

    /// 车辆信息页刷新：轻量轮询（电池+详情+胎压），不刷车辆列表
    private func refreshInfo() {
        guard !refreshingInfo else { return }
        refreshingInfo = true
        Task {
            await model.refreshQuiet()
            refreshingInfo = false
        }
    }

    private func vehicleInfoRow(_ icon: String, _ title: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.secondary)
                .frame(width: 24)
            Text(title)
                .font(Theme.footnote)
                .foregroundStyle(Theme.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(Theme.footnote.weight(.semibold))
                .foregroundStyle(Theme.label)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
        }
    }

    // MARK: - 启动卡（自检并入进度：点启动立即响应）

    private var launchCard: some View {
        AppleCard(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(phaseColor.opacity(0.14))
                        Image(systemName: "car.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(phaseColor)
                    }
                    .frame(width: 52, height: 52)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(controller.phase.isRunning ? "CarPlay 已连接" : "本机 CarPlay")
                            .font(Theme.headline)
                            .foregroundStyle(Theme.label)
                        Text(launchSubtitle)
                            .scaledFont(12.5, weight: .medium)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    StatusPill(text: controller.phase.label,
                               color: phaseColor,
                               pulsing: awaitingPicture)
                }

                startButton

                if !controller.hasVideo, !controller.phase.isRunning, !store.resolvedSSID.isEmpty {
                    Text("将使用「\(store.resolvedSSID)」")
                        .scaledFont(12, weight: .medium)
                        .foregroundStyle(Theme.tertiary)
                }

                if let issue = issueText {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(AppleProColors.warning)
                        Text(issue)
                            .font(Theme.footnote)
                            .foregroundStyle(Theme.label)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .background(AppleProColors.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if case .liveFallback = controller.phase {
                    Button {
                        controller.retryBootstrap()
                    } label: {
                        Label("重试本机 CarPlay", systemImage: "arrow.clockwise")
                            .scaledFont(14, weight: .semibold)
                            .foregroundStyle(Theme.brand)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 44)
                            .background(Theme.brand.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous))
                    }
                    .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                }

                dashboardCastRow
            }
        }
        .transaction { $0.animation = nil }
    }

    /// 阶段配色：出画=绿，失败/缺身份=红，回退=橙，其余=蓝
    private var phaseColor: Color {
        switch controller.phase {
        case .localStreaming, .streaming: return AppleProColors.charge
        case .failed, .identityMissing: return AppleProColors.danger
        case .liveFallback, .stopped: return AppleProColors.warning
        default: return Theme.brand
        }
    }

    /// 处于「已启动但还没出画面」的阶段——用于延迟排障提示
    private var awaitingPicture: Bool {
        switch controller.phase {
        case .starting, .transportReady, .linkConnected, .authenticated,
             .identified, .sessionRequested, .waitingControl, .controlConnected:
            return true
        default:
            return false
        }
    }

    private var launchSubtitle: String {
        if controller.hasVideo { return "本地预览与触控可用" }
        switch controller.phase {
        case .stopped:
            return "已停止，可再次启动"
        case .failed:
            return "异常已停止，修正后可再启动"
        case .idle, .identityMissing:
            return "点启动后先自检，再唤起本机画面"
        default:
            return awaitingPicture ? "正在连接，请稍候…" : "点启动后先自检，再唤起本机画面"
        }
    }

    func refreshBMSOverlayBurnIn() {
        BMSOverlayBurnIn.shared.refresh(
            realtime: overlaySource.previewRealtime,
            connected: overlaySource.previewConnected,
            enabled: bmsOverlayEnabled,
            position: bmsOverlayPosition,
            size: bmsOverlaySize,
            fields: bmsOverlayFields,
            batterySample: overlaySource.previewBattery,
            controllerSample: overlaySource.previewController
        )
    }

    private func handlePhase(_ phase: CPMirrorController.Phase) {
        switch phase {
        case .localStreaming, .streaming:
            store.noteAutoStartSucceeded()
            dashReconnectAttempts = 0
            dashReconnectNextRetryAt = 0
            dashReconnectSawOffline = false
            dashReconnectSawPortDown = false
            dashReconnectLastProbeAt = 0
        default:
            break
        }
    }

    /// 首页直接开关仪表投屏，不必再进设置。
    private var dashboardCastRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("投到极核仪表", isOn: $store.castToZeeho)
                .scaledFont(14, weight: .semibold)
                .foregroundStyle(Theme.label)
                .tint(BentoTokens.accentFill)
                .onChange(of: store.castToZeeho) { _, value in
                    store.commitCastToZeeho()
                    controller.setCastToZeeho(value)
                }
            if store.castToZeeho {
            HStack(spacing: 8) {
                Text(controller.zeehoStatus == "未启用" ? "启动后连仪表" : controller.zeehoStatus)
                    .scaledFont(12, weight: .medium)
                    .foregroundStyle(Theme.tertiary)
                Spacer(minLength: 0)
                if controller.phase.isRunning,
                   controller.zeehoStatus.contains("失败") || controller.zeehoStatus.contains("已停止")
                    || controller.zeehoStatus.contains("网段") || controller.zeehoStatus.contains("等待")
                    || controller.zeehoStatus.contains("冷却") || controller.zeehoStatus.contains("暂停")
                    || controller.zeehoStatus.contains("稳定") || controller.zeehoStatus.contains("关机")
                    || controller.zeehoStatus.contains("退回主页") || controller.zeehoStatus.contains("即将重连") {
                    Button {
                        controller.retryDashboardLink()
                    } label: {
                        Text(controller.zeehoStatus.contains("退回主页") ? "恢复投屏" : "重试投屏")
                            .font(Theme.caption.weight(.semibold))
                            .foregroundStyle(Theme.brand)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle(scale: 0.92, brightness: 0))
                }
            }
            }
        }
        .padding(.top, 2)
    }

    private var issueText: String? {
        if let checkFailure { return checkFailure }
        if let message = controller.phase.userMessage, !message.isEmpty { return message }
        if store.castToZeeho {
            let status = controller.zeehoStatus
            if status.contains("失败") || status.contains("已停止") || status.hasPrefix("Wi-Fi") {
                return CPUserFacing.explain(status)
            }
        }
        return nil
    }

    // MARK: - 启动按钮

    private var startButton: some View {
        Button {
            if controller.phase.isRunning {
                showFullscreen = false
                dashReconnectAttempts = 0
                dashReconnectNextRetryAt = 0
                dashReconnectSawOffline = false
                dashReconnectSawPortDown = false
                dashReconnectLastProbeAt = 0
                ProjectionResumePolicy.clearIntent(onlyIfMode: .carPlay)
                store.noteUserStoppedMirror()
                controller.stop()
            } else {
                startMirror(automatic: false)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: controller.phase.isRunning ? "stop.fill" : "play.fill")
                Text(controller.phase.isRunning ? "停止 CarPlay" : "启动本机 CarPlay")
                    .font(Theme.headline)
            }
            .foregroundStyle(AppleProColors.onAction)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: BentoTokens.controlRadius, style: .continuous)
                    .fill(controller.phase.isRunning ? AnyShapeStyle(AppleProColors.danger) : AnyShapeStyle(AppleProColors.action))
            )
        }
        .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
    }

    /// 启动：点按钮立即进进度（自检 = 第 0 步），自检通过自动继续发起会话；
    /// 硬性失败内联展示原因，不再弹窗打断。
    @MainActor
    private func startMirror(automatic: Bool = false) {
        guard model.isLoggedIn, mirrorStartTask == nil else { return }
        checkFailure = nil
        mirrorStartTask = Task {
            defer { mirrorStartTask = nil }
            guard !Task.isCancelled, model.isLoggedIn else { return }
            // 权限在这一步才请求：本地网络（CarPlay 会话必需）+ Wi-Fi 名称检测（定位）
            CPLocalNetworkGate.requestAuthorizationIfNeeded()
            store.detectSSID()
            // 用手机当前这张网（家里 Wi-Fi 或仪表热点）写进 StartSession
            store.adoptLiveNetwork()
            store.commitWiFi()
            store.commitDashboardIP()
            store.commitCastToZeeho()

            let effectiveDashIP = resolvedDashboardIP()
            let onDashNet = CPUserFacing.onDashboardSubnet(effectiveDashIP)
            var castDash = store.castToZeeho
            if castDash, !onDashNet {
                castDash = false
                controller.appendLog("当前不在仪表网段（家里/其他 Wi-Fi），先只开本机 CarPlay；投仪表请连车机热点后再打开开关")
            }

            let results = await runChecks(includeDashboard: castDash, dashboardIPOverride: effectiveDashIP)
            guard !Task.isCancelled, model.isLoggedIn else { return }
            let hardFailures = results.filter { !$0.passed && !$0.warning }
            if !hardFailures.isEmpty {
                checkFailure = hardFailures
                    .map { result in
                        result.name == "配件身份" ? result.detail : "\(result.name)：\(CPUserFacing.explain(result.detail))"
                    }
                    .joined(separator: "\n")
                if !automatic, hardFailures.contains(where: { $0.name.contains("Wi-Fi") }) {
                    openSettingsForWiFiIfNeeded()
                }
                return
            }
            let localIP = CPMirrorDiagnostics.localIPv4() ?? ""
            guard !localIP.isEmpty else {
                checkFailure = CPUserFacing.noLocalIP
                return
            }
            controller.start(dashboardIP: effectiveDashIP, localIP: localIP,
                             castToZeeho: castDash, isAutoResume: automatic && controller.shouldAutoResumeAfterReconnect)
        }
    }

    // MARK: - 全屏（纯黑容器 + 5 秒淡出退出按钮）

    private var fullscreenView: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            // 等比缩放完整显示（不裁切上下/左右），翻转与否由用户点旋转按钮决定
            CPPreviewView(controller: controller, fullscreen: true) {
                reviveFullscreenExit()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                GeometryReader { geo in
                    if bmsOverlayEnabled {
                        BMSDraggableOverlay(
                            size: bmsOverlaySize,
                            fields: bmsOverlayFields,
                            realtime: overlaySource.previewRealtime,
                            connected: overlaySource.previewConnected,
                            canvas: geo.size,
                            batterySample: overlaySource.previewBattery,
                            controllerSample: overlaySource.previewController
                        )
                    }
                }.clipped()
            }

            if exitButtonVisible {
                HStack(spacing: 10) {
                    // 翻转由用户自选：点按切换横竖屏（不强制、不自动）
                    Button {
                        fullscreenLandscape.toggle()
                        setFullscreenLandscape(fullscreenLandscape)
                    } label: {
                        Image(systemName: fullscreenLandscape
                              ? "rectangle.landscape.rotate" : "rectangle.portrait.rotate")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(Color.black.opacity(0.55)))
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
                            .shadow(color: .black.opacity(0.4), radius: 6, y: 2)
                    }
                    .buttonStyle(PressableStyle(scale: 0.92, brightness: 0))
                    .accessibilityLabel("旋转画面")

                    Button {
                        showFullscreen = false
                    } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(Color.black.opacity(0.55)))
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
                            .shadow(color: .black.opacity(0.4), radius: 6, y: 2)
                    }
                    .buttonStyle(PressableStyle(scale: 0.92, brightness: 0))
                    .accessibilityLabel("退出全屏")
                }
                .padding(16)
                .transition(Motion.gatedTransition(.opacity))
            }
        }
        .onAppear {
            reviveFullscreenExit()
            // 翻转不自动：进全屏保持当前方向，用户点旋转按钮自选
        }
        .onDisappear {
            exitFadeTask?.cancel()
            exitFadeTask = nil
            exitButtonVisible = true
        }
    }

    /// 全屏自动横屏：门控放行横屏 + 请求几何旋转；退出时回到竖屏。
    /// 双保险：requestGeometryUpdate（iOS 16+）+ KVC 触发（兜底旧路径），
    /// 全部在主线程异步执行，避免与转场动画竞态导致旋转请求被吞。
    private func setFullscreenLandscape(_ landscape: Bool) {
        AppDelegate.orientationMask = landscape ? .landscape : .portrait
        DispatchQueue.main.async {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
            if landscape {
                try? scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
                UIDevice.current.setValue(UIInterfaceOrientation.landscapeRight.rawValue, forKey: "orientation")
            } else {
                try? scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
                UIDevice.current.setValue(UIInterfaceOrientation.portrait.rawValue, forKey: "orientation")
            }
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }

    /// 全屏退出按钮：5 秒无操作淡出到消失，触摸画面立即恢复。
    private func reviveFullscreenExit() {
        exitFadeTask?.cancel()
        withAnimation(Motion.gated(.easeInOut(duration: 0.2))) { exitButtonVisible = true }
        exitFadeTask = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(Motion.gated(.easeInOut(duration: 0.3))) { exitButtonVisible = false }
            }
        }
    }

    // MARK: - 自检（并入启动进度，结果内联展示）

    private func runChecks(includeDashboard: Bool? = nil, dashboardIPOverride: String? = nil) async -> [CPMirrorDiagnostics.CheckResult] {
        await MainActor.run { runningChecks = true }
        let results = await CPMirrorDiagnostics.preflight(
            dashboardIP: dashboardIPOverride ?? resolvedDashboardIP(),
            includeDashboard: includeDashboard ?? store.castToZeeho
        )
        await MainActor.run {
            checks = results
            runningChecks = false
        }
        MirrorLogStore.append("预检完成：" + results.map {
            "\($0.name)=\($0.passed ? "通过" : ($0.warning ? "提示" : "未通过"))"
        }.joined(separator: "，"))
        return results
    }


}

// MARK: - 分享面板

// 日志导出改走 SystemSheetPresenter（命令式 present）：
// SwiftUI `.sheet` 嵌 UIActivityViewController 在 iOS 26 上白屏，与更新页同一根因。

// 2026-11-30：画面氛围光（边缘联动色）整套下线——预览边框方案与烧进画面的内发光都删了，
// 投屏画面只保留 BMS 叠画卡片。BMSOverlayConfig 里的 glow / ambilight 配置项一并移除。
