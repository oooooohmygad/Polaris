import SwiftUI
import UIKit

struct RootView: View {
    @StateObject private var model = AppModel()
    @StateObject private var themeStore = ThemeStore()
    @StateObject private var wallpaperStore = WallpaperStore()
    @StateObject private var videoStore = VideoBackdropStore()
    @StateObject private var appearance = AppearanceStore()
    @StateObject private var messages = MessageStore.shared
    @StateObject private var seatLinkage = SeatLinkageStore()
    @StateObject private var updater = AppUpdateService.shared
    /// 共享 BLE 管理器：开机就尝试回连已记忆的设备，不必先进入设备页。
    @StateObject private var ble = DeviceBLEManager.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Theme.groupedBackground.ignoresSafeArea()

            if model.canEnterMainApp {
                MainTabView()
                    .transition(Motion.gatedTransition(.opacity))
            } else {
                LoginView()
                    .ignoresSafeArea(.keyboard)
                    .transition(Motion.gatedTransition(.opacity))
            }
        }
        .modifier(PolarisChargeRefreshModifier(model: model))
        .environmentObject(model)
        .environmentObject(themeStore)
        .environmentObject(wallpaperStore)
        .environmentObject(videoStore)
        .environmentObject(appearance)
        .environmentObject(messages)
        .environmentObject(seatLinkage)
        .environmentObject(updater)
        // 在线更新：自动检查发现新版时全局弹出更新页（24h 一次，可忽略/稍后）
        .sheet(isPresented: $updater.offerSheet) {
            UpdateSheet(automatic: true)
                .environmentObject(updater)
        }
        .preferredColorScheme(appearance.mode == .system ? nil : appearance.resolvedScheme)
        .tint(Theme.brand)
        .animation(Motion.gated(Motion.spring), value: model.canEnterMainApp)
        .animation(nil, value: appearance.resolvedScheme)
        .task {
            await model.bootstrap()
            if let video = themeStore.resolvedVideoURL(local: videoStore.url) {
                _ = await ResourceCache.file(for: video, folder: "videos")
            }
            _ = await ResourceCache.image(for: themeStore.current.posterURL)
            _ = await ResourceCache.image(for: model.selectedVehicle?.imageURL)
        }
        .onAppear {
            let ver = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
            PolarisDiagnosticLog.log("APP", "Polaris 启动完成：v\(ver) (build \(build))，登录态=\(model.isLoggedIn)，本地模式=\(model.isLocalOnlyMode)")
            appearance.applyToWindows(setStyle: true)
            KeyboardAvoidance.setKeyboardRegion(!model.canEnterMainApp)
            armProjectionAutoResumeIfNeeded()
        }
        .onChange(of: model.canEnterMainApp) { _, entered in
            KeyboardAvoidance.setKeyboardRegion(!entered)
            if entered { armProjectionAutoResumeIfNeeded() }
            #if POLARIS_FULL_RUNTIME
            if !entered {
                AppDelegate.setInstrumentRotationAllowed(false)
                NotificationCenter.default.post(name: Notification.Name("Polaris.host.didLogout"), object: nil)
            }
            #endif
        }
        .onChange(of: model.isLoggedIn ? model.selectedVehicle?.vinNo : nil, initial: true) { previous, vin in
            guard vin != nil || previous != nil else { return }
            CarKeyStore.shared.selectVehicle(vin: vin)
        }
        .onChange(of: scenePhase == .active && model.isLoggedIn ? model.selectedVehicle?.vinNo : nil, initial: true) { _, vin in
            guard let vin else { return }
            let key = CarKeyStore.shared
            key.selectVehicle(vin: vin)
            key.reconnectRememberedVehicle()
        }
        .onChange(of: model.bluetoothMetadataVIN) { _, vin in
            guard scenePhase == .active, model.isLoggedIn,
                  WidgetSnapshot.sameVin(vin, model.selectedVehicle?.vinNo) else { return }
            let key = CarKeyStore.shared
            if !key.hasRememberedVehicle { key.reconnectRememberedVehicle() }
        }
        .task(id: model.canEnterMainApp) {
            guard model.canEnterMainApp else { return }
            LocationPermissionRequester.shared.request()
            guard model.isLoggedIn else { return }
            await messages.requestPermission()
            await messages.refresh()
            // 登录后延迟 5 秒做一次在线更新检查（节奏受 24h 策略约束）
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled { await updater.autoCheckIfNeeded() }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled else { break }
                await messages.refresh()
            }
        }
        .onChange(of: appearance.mode) { _, _ in
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                appearance.refreshResolved()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                PolarisDiagnosticLog.log("APP", "应用回到前台（active）")
                appearance.applyToWindows(setStyle: false)
                guard model.canEnterMainApp else { return }
                // 回前台时若车辆列表还没拉到（网络权限/断网期间启动失败）就补拉，
                // 避免首页一直空着只能退出重登
                if model.isLoggedIn {
                    if model.vehicles.isEmpty {
                        Task { await model.bootstrap() }
                    }
                    Task { await messages.refresh() }
                }
                // 回到前台时恢复全部「连接记忆」设备的靠近自动回连守候，并确保已连接 BMS 恢复轮询与体检
                ble.handleAppBecameActive()
                BMSStore.shared.ensureConnectedPolling(ble)
            } else if phase == .background {
                PolarisDiagnosticLog.log("APP", "应用进入后台（background）")
                MessageBackgroundRefresh.schedule()
            }
        }
        // 蓝牙恢复可用后回连。用 task(id:) 而不是 onChange：
        // 应用启动时 powerState 可能在我们订阅前就已经是 poweredOn，
        // onChange 不会触发，设备就永远不自动回连。
        .task(id: ble.powerState) {
            guard ble.powerState == .poweredOn else { return }
            ble.autoConnectSavedDevice()
        }
        // 进入主界面（含本地设备模式）后立即尝试回连；若蓝牙未就绪，上面的 task 会在就绪后补上。
        .task(id: model.canEnterMainApp) {
            guard model.canEnterMainApp else { return }
            ble.autoConnectSavedDevice()
        }
        // 续航自学习按车辆分档：VIN / 官方续航 / 电量变化时同步档案与官方续航兜底基线
        .task(id: "\(model.selectedVehicle?.vinNo ?? (model.isLocalOnlyMode ? "LOCAL" : ""))|\(model.selectedVehicle?.rangeKm ?? 0)|\(model.selectedVehicle?.soc ?? 0)") {
            guard let vehicle = model.selectedVehicle else {
                RangeLearningService.shared.bind(vin: model.isLocalOnlyMode ? "LOCAL" : "")
                return
            }
            RangeLearningService.shared.bind(vin: vehicle.vinNo)
            RangeLearningService.shared.updateOfficialVehicle(
                vin: vehicle.vinNo,
                rangeKm: vehicle.rangeKm,
                socPercent: vehicle.soc
            )
        }
        .animation(nil, value: scenePhase)
    }

    /// App 冷启动投屏意图核验：
    /// 未开启「连上车机 Wi-Fi 自动开始投屏」开关时，冷启动绝不自作主张恢复上次遗留意图自动开投
    /// （同时清理陈旧持久化意图，防止打开 App 还没点「开始投屏」车机就自己开始投屏）；
    /// 本次会话内手动点「开始投屏」后的车机关机→再开机续投由内存态主管接管。
    private func armProjectionAutoResumeIfNeeded() {
        guard model.canEnterMainApp else { return }
        let autoStartCarPlay = UserDefaults.standard.bool(forKey: "mirror.autoStart.wifi")
        if ProjectionResumePolicy.shouldArmPersistedAutoResume(
            hasPersistedIntent: ProjectionResumePolicy.loadIntent(for: .carPlay) != nil,
            autoStartEnabled: autoStartCarPlay
        ) {
            CPMirrorController.shared.armPersistedAutoResume()
        } else if !autoStartCarPlay {
            ProjectionResumePolicy.clearIntent(onlyIfMode: .carPlay)
        }
    }
}
