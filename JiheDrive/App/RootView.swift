import SwiftUI
import UIKit

/// 根容器：注入全局状态，按登录态在 MainTabView 与 LoginView 间切换。
struct RootView: View {
    @StateObject private var model = AppModel()
    @StateObject private var themeStore = ThemeStore()
    @StateObject private var wallpaperStore = WallpaperStore()
    @StateObject private var videoStore = VideoBackdropStore()
    @StateObject private var appearance = AppearanceStore()
    @StateObject private var messages = MessageStore.shared
    @StateObject private var seatLinkage = SeatLinkageStore()
    @StateObject private var updater = AppUpdateService.shared
    @Environment(\.scenePhase) private var scenePhase

    private var bluetoothVehicleVIN: String? {
        model.isLoggedIn ? model.selectedVehicle?.vinNo : nil
    }

    var body: some View {
        ZStack {
            Theme.groupedBackground.ignoresSafeArea()

            if model.isLoggedIn {
                MainTabView()
                    .transition(.opacity)
            } else {
                LoginView()
                    .ignoresSafeArea(.keyboard)
                    .transition(.opacity)
            }
        }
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
        .animation(Motion.spring, value: model.isLoggedIn)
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
            appearance.applyToWindows(setStyle: true)
            KeyboardAvoidance.setKeyboardRegion(!model.isLoggedIn)
        }
        .onChange(of: model.isLoggedIn) { _, loggedIn in
            KeyboardAvoidance.setKeyboardRegion(!loggedIn)
            if !loggedIn, let mirror = CPMirrorController.current, mirror.phase.isRunning {
                mirror.stop()
            }
        }
        .onChange(of: bluetoothVehicleVIN, initial: true) { previous, vin in
            guard vin != nil || previous != nil else { return }
            CarKeyStore.shared.selectVehicle(vin: vin)
        }
        .onChange(of: scenePhase == .active ? bluetoothVehicleVIN : nil, initial: true) { _, vin in
            guard let vin else { return }
            let key = CarKeyStore.shared
            key.selectVehicle(vin: vin)
            key.reconnectRememberedVehicle()
        }
        .onChange(of: model.bluetoothMetadataVIN) { _, vin in
            guard scenePhase == .active, WidgetSnapshot.sameVin(vin, bluetoothVehicleVIN) else { return }
            let key = CarKeyStore.shared
            if !key.hasRememberedVehicle { key.reconnectRememberedVehicle() }
        }
        .task(id: model.isLoggedIn) {
            guard model.isLoggedIn else { return }
            LocationPermissionRequester.shared.request()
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
            BMSOverlayBurnIn.isAppBackground = phase != .active
            if let mirror = CPMirrorController.current {
                switch phase {
                case .active: mirror.resumeFromBackground()
                case .inactive: mirror.willResignActive()
                case .background: mirror.enterBackground()
                @unknown default: break
                }
            }
            if phase == .active {
                appearance.applyToWindows(setStyle: false)
                guard model.isLoggedIn else { return }
                // 回前台时若车辆列表还没拉到（网络权限/断网期间启动失败）就补拉，
                // 避免首页一直空着只能退出重登
                if model.vehicles.isEmpty {
                    Task { await model.bootstrap() }
                }
                // 回前台刷新：新到消息照常弹横幅；是否「新」由 30 分钟新鲜窗口把关，
                // App 挂了几小时后回前台不会补弹老消息
                messages.stopGracePolling()
                Task { await messages.refresh() }
            }
            if phase == .background {
                MessageBackgroundRefresh.schedule()
                // BGAppRefresh 是机会性调度（15 分钟起步、一天没几次）：
                // 刚退后台先靠 beginBackgroundTask 宽限轮询 2 分钟接住即时消息
                messages.startGracePolling()
            }
        }
        .animation(nil, value: scenePhase)
    }
}
