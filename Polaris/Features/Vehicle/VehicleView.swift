import SwiftUI

struct VehicleView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject private var themeStore: ThemeStore
    @EnvironmentObject private var wallpaperStore: WallpaperStore
    @EnvironmentObject private var videoStore: VideoBackdropStore
    @EnvironmentObject private var messages: MessageStore
    @EnvironmentObject private var appearance: AppearanceStore
    @EnvironmentObject private var seatLinkage: SeatLinkageStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.activeMainTab) private var activeMainTab

    @StateObject private var model3D = VehicleModelLoader()
    @State private var heroGLB: URL?
    /// 3D 模型下载失败（仪表 Wi-Fi 等无互联网网络常见）：主视觉回落车图并提示
    @State private var glbLoadFailed = false
    @State private var loadedModelVin: String?
    /// 内置车模目录当前选中的车型；官方接口没有 3D 时用它兜底
    /// 内置车模本地文件，下载完成后才有值
    /// 车模选择面板

    @State private var busy: String?
    @State private var toast: String?

    @State private var seatSyncToken = 0 // 云端坐垫状态变化计数，驱动主页 3D 模型
    @State var rideExtra: RideTrackService.RideExtra?
    @State var rideLoading = false
    @State var resolvedAddress: String?
    /// 开坐垫乐观更新：点击立即让 3D 模型开盖，不等云端回传；关坐垫仍跟云端状态
    @State private var optimisticSeatOpen = false
    /// 定位隐私遮挡：开启后首页地图/地址模糊隐藏（记忆在本地设置）
    @AppStorage("privacy.hideLocation") var hideLocation = false
    @StateObject private var signin = SigninStore()
    @ObservedObject private var rangeLearning = RangeLearningService.shared

    @State var showMap = false
    @State private var showPicker = false
    @State private var showTheme = false
    @State private var themeFocus: ThemeFocus = .none
    @State private var showOfficialThemes = false
    @State private var showDashboardWallpaper = false
    @State private var showTire = false
    @State private var showBattery = false
    @State private var showSettings = false
    @State private var show3D = false
    @State private var showVehicleDetail = false
    @State private var showCarKey = false
    @StateObject private var carKey = CarKeyStore.shared
    @State var showReplay = false
    @State private var showMessages = false
    @State private var showCushionConfirm = false
    @State private var pinningHero = false
    @State private var cameraReset = 0
    @State private var didResetForScroll = false
    /// 自绘下拉刷新：scrollY 是内容顶部相对滚动视口的偏移（顶部回弹时为正）
    @State private var scrollY: CGFloat = 0
    @State private var refreshing = false

    var body: some View {
        GeometryReader { proxy in
            let bar = ScreenMetrics.statusBarHeight
            let heroSeam = max(388, (proxy.size.height + bar) * 0.47)
            let showSpinner = refreshing || scrollY > 40
            VStack(spacing: 0) {
                if let vehicle = model.selectedVehicle {
                    // 整页合一滚动：主视觉随内容一起滚走，下拉时整页回弹触发刷新。
                    // 3D 模型拖拽时 onInteract 置 pinningHero 关掉页面滚动，不影响模型旋转
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 0) {
                            hero(vehicle, proxy: proxy)
                            content(vehicle)
                                .padding(.top, themeStore.selection.blendsIntoPage ? -HeroStage.pageBlend : 0)
                        }
                        .padding(.bottom, 128)
                        .background {
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: VehicleScrollOffsetKey.self,
                                    value: geo.frame(in: .named("vehicleHome")).minY
                                )
                            }
                        }
                    }
                    .coordinateSpace(name: "vehicleHome")
                    .scrollDisabled(pinningHero)
                    .onPreferenceChange(VehicleScrollOffsetKey.self) { y in
                        scrollY = y
                        // 拉过 72pt 触发一次刷新；防抖由 refreshing 状态守着
                        if y > 72, !refreshing {
                            refreshing = true
                            Task {
                                await reloadPage()
                                refreshing = false
                            }
                        }
                        if y < -36, !didResetForScroll {
                            didResetForScroll = true
                            cameraReset += 1
                        } else if y > -8 {
                            didResetForScroll = false
                        }
                    }
                } else if model.loading || !model.hasCompletedInitialVehicleLoad {
                    loadingState
                } else {
                    emptyState
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .top) {
                // 切换车辆那一块固定在屏幕顶部，不随整页滚动
                if let vehicle = model.selectedVehicle {
                    HeroTopBar(
                        vehicle: vehicle,
                        selection: themeStore.selection,
                        videoURL: themeStore.resolvedVideoURL(local: videoStore.url),
                        canSwitchVehicle: model.vehicles.count > 1,
                        onPickVehicle: {
                            if model.vehicles.count > 1 {
                                showPicker = true
                            } else {
                                showToast("当前账号只有一台车辆")
                            }
                        },
                        onOpenTheme: {
                            themeFocus = .theme
                            showTheme = true
                        },
                        onOpenOfficialThemes: {
                            showOfficialThemes = true
                        },
                        onOpenDashboardWallpaper: {
                            if vehicle.isCarMaster {
                                showDashboardWallpaper = true
                            } else {
                                showToast("分享车辆暂不支持仪表壁纸")
                            }
                        },
                        onOpenMessages: { showMessages = true },
                        unreadCount: messages.unreadCount
                    )
                    .padding(.horizontal, 18)
                    .padding(.top, bar + 8)
                }
            }
            .overlay(alignment: .top) {
                // 刷新指示器悬浮在主视觉与内容交界处，不再压住开机按钮那一行
                if showSpinner {
                    ProgressView()
                        .controlSize(.regular)
                        .frame(width: 38, height: 38)
                        .background(Circle().fill(.regularMaterial))
                        .shadow(color: Color.black.opacity(0.12), radius: 10, y: 3)
                        .padding(.top, heroSeam - 19)
                        .transition(Motion.gatedTransition(.opacity.combined(with: .scale(scale: 0.8))))
                }
            }
            .animation(Motion.gated(Motion.quick), value: showSpinner)
        }
        .ignoresSafeArea(edges: .top)
        .background(Theme.groupedBackground.ignoresSafeArea())
        .overlay(alignment: .bottom) {
            if let message = toast {
                ToastView(text: message)
                    .padding(.bottom, 104)
                    .transition(Motion.gatedTransition(.move(edge: .bottom).combined(with: .opacity)))
            }
        }
        .sheet(isPresented: $showPicker) { VehiclePickerSheet() }
        .sheet(isPresented: $showTheme, onDismiss: { themeFocus = .none }) {
            ThemeSheet(focus: themeFocus)
        }
        .sheet(isPresented: $showOfficialThemes) {
            if let vehicle = model.selectedVehicle {
                OfficialThemeSheet(vehicle: vehicle)
            }
        }
        .sheet(isPresented: $showDashboardWallpaper) {
            if let vehicle = model.selectedVehicle {
                DashboardWallpaperSheet(vehicle: vehicle)
            }
        }
        .sheet(isPresented: $showTire) {
            if let vehicle = model.selectedVehicle { TireSheet(vehicle: vehicle) }
        }
        .sheet(isPresented: $showBattery) {
            if let vehicle = model.selectedVehicle { BatterySheet(vehicle: vehicle) }
        }
        .sheet(isPresented: $showMap) {
            if let vehicle = model.selectedVehicle {
                TrackMapView(
                    vehicle: vehicle,
                    address: locationLabel(vehicle),
                    vehicleImage: mapMarkerImage(vehicle)
                )
            }
        }
        .sheet(isPresented: $showSettings) {
            if let vehicle = model.selectedVehicle { VehicleSettingsView(vehicle: vehicle) }
        }
        .sheet(isPresented: $show3D) {
            if let vehicle = model.selectedVehicle { Vehicle3DSheet(vehicle: vehicle) }
        }
        .sheet(isPresented: $showVehicleDetail) {
            if let vehicle = model.selectedVehicle { VehicleDetailView(vehicle: vehicle) }
        }
        .sheet(isPresented: $showCarKey) {
            NavigationStack {
                CarKeyDetailView()
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { showCarKey = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showMessages) {
            MessageInboxView(store: messages)
        }
        .alert("打开坐垫", isPresented: $showCushionConfirm) {
            Button("取消", role: .cancel) {}
            Button("打开坐垫") {
                guard let vehicle = model.selectedVehicle else { return }
                openCushion(vehicle)
            }
        } message: {
            Text("座桶锁为电控释放，打开后需手动关闭。确认要弹开坐垫吗？")
        }
        .fullScreenCover(isPresented: $showReplay) {
            RideHomeView(showsClose: true)
        }
        .task(id: model.selectedVehicle?.vinNo) {
            guard let vin = model.selectedVehicle?.vinNo else { return }
            if loadedModelVin != vin {
                restoreCachedHero(vin: vin)
                loadedModelVin = vin
            }
            rideExtra = nil
            resolvedAddress = nil
            async let modelTask: Void = loadHeroModel()
            async let photo: Void = cacheSelectedPhoto()
            async let ride: Void = loadRideSummary(vin: vin)
            async let battery: Void = model.loadBattery(vin: vin)
            async let detail: Void = model.loadDetail(vin: vin)
            async let tire: Void = model.loadTire(vin: vin)
            async let sign: Void = signin.refresh()
            async let addr: Void = resolveAddressIfNeeded()
            async let inbox: Void = messages.refresh()
            _ = await (modelTask, photo, ride, battery, detail, tire, sign, addr, inbox)
            RangeLearningService.shared.ingestCloudBattery(
                vin: vin,
                battery: model.liveBatteryOfSelected,
                todayKm: rideExtra?.todayKm
            )
            await signin.syncWidget(model: model, ride: rideExtra)
            model.markUpdated()

            // Vehicle-only refresh; charging refresh is owned by the root modifier.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled else { break }
                guard scenePhase == .active, activeMainTab == .vehicle else { continue }
                if let vin = model.selectedVehicle?.vinNo { await model.refreshSeat(vin: vin) }
                await model.refreshQuiet()
                await messages.refresh()
                if let current = model.selectedVehicle?.vinNo {
                    await loadRideSummary(vin: current)
                    await model.loadTire(vin: current)
                    RangeLearningService.shared.ingestCloudBattery(
                        vin: current,
                        battery: model.liveBatteryOfSelected,
                        todayKm: rideExtra?.todayKm
                    )
                    await signin.syncWidget(model: model, ride: rideExtra)
                }
            }
        }
        .onChange(of: model.selectedVehicle?.vinNo) { _, vin in
            guard let vin else { return }
            restoreCachedHero(vin: vin)
            loadedModelVin = vin
            optimisticSeatOpen = false
        }
        .onChange(of: activeMainTab) { _, tab in
            // 切回车辆页立即补一次电池 + 灵动岛：节拍离开期间不跑，回来不等下一整拍
            guard tab == .vehicle, scenePhase == .active else { return }
            Task {
                if let vin = model.selectedVehicle?.vinNo {
                    await model.loadBattery(vin: vin, quiet: true)
                }
            }
        }
        // 3D 模型地址只有详情接口带，详情回来晚了要补一次加载
        .onChange(of: model.selectedVehicle?.model3DURL) { _, url in
            guard url != nil else { return }
            Task { await loadHeroModel() }
        }
        .onChange(of: model.selectedVehicle?.soc) { _, _ in
            WidgetSnapshot.publish(from: model, signin: signin, ride: rideExtra)
        }
        .onChange(of: model.selectedVehicle?.seat) { _, _ in
            // 云端坐垫状态变化：主页 3D 模型跟着开/合（该车型关闭联动时不跟随）；
            // 云端确认已开时由真实状态接管乐观值
            if model.selectedVehicle?.seat?.isOpen() == true { optimisticSeatOpen = false }
            guard seatLinkage.isLinked(vin: model.selectedVehicle?.vinNo) else { return }
            seatSyncToken += 1
        }
        .onChange(of: model.selectedVehicle?.vinNo) { _, _ in
            seatSyncToken += 1 // 切车后也要按新车状态摆坐垫
        }
        .onReceive(seatLinkage.objectWillChange) { _ in
            // 联动开关变化：重新摆一次坐垫（关→合上，开→按真实状态摆）
            seatSyncToken += 1
        }
        .onReceive(model3D.$state) { state in
            if case .ready = state, let vin = model.selectedVehicle?.vinNo {
                snapshotMarkerIfNeeded(vin: vin)
            }
        }
        .onChange(of: model.selectedVehicle?.latitude) { _, _ in
            Task { await resolveAddressIfNeeded() }
        }
        .onChange(of: model.selectedVehicle?.longitude) { _, _ in
            Task { await resolveAddressIfNeeded() }
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            // 回前台轻量刷新，不整页重载 3D/视频，避免闪白
            Task {
                await model.refreshQuiet()
                await model.refreshSeat(vin: model.selectedVehicle?.vinNo ?? "")
                await messages.refresh()
                if let vin = model.selectedVehicle?.vinNo {
                    await loadRideSummary(vin: vin)
                    RangeLearningService.shared.ingestCloudBattery(
                        vin: vin,
                        battery: model.liveBatteryOfSelected,
                        todayKm: rideExtra?.todayKm
                    )
                    await signin.syncWidget(model: model, ride: rideExtra)
                }
            }
        }
    }

    // MARK: - 主视觉

    private func hero(_ vehicle: Vehicle, proxy: GeometryProxy) -> some View {
        let bar = ScreenMetrics.statusBarHeight
        let fullHeight = proxy.size.height + bar
        let packWh = RangeLearningService.inferredPackWh(from: model.liveBatteryOfSelected)
        let learnedHome = rangeLearning.homeRange(
            forVin: vehicle.vinNo,
            socPercent: vehicle.soc,
            officialRangeKm: vehicle.rangeKm,
            packNominalWh: packWh
        )

        return HeroStage(
            vehicle: vehicle,
            selection: themeStore.selection,
            videoURL: themeStore.resolvedVideoURL(local: videoStore.url),
            videoPoster: videoStore.poster,
            photo: wallpaperStore.image,
            modelScene: model3D.scene,
            modelGLBFile: resolvedGLB(vehicle),
            prefers3D: vehicle.model3DURL != nil,
            modelGLBFailed: glbLoadFailed,
            onRetryModel: {
                glbLoadFailed = false
                Task { await loadHeroModel() }
            },
            screenActive: activeMainTab == .vehicle,
            lightsOn: appearance.resolvedScheme == .dark,
            liveCharging: model.liveBatteryOfSelected?.isLiveCharging,
            batteryLoading: model.batteryLoading,
            // 关闭该车型的坐垫联动时，模型保持合上，不跟随云端坐垫状态；
            // 用户刚点过"开坐垫"则立即响应，云端状态到位后接管
            seatOpen: optimisticSeatOpen || (seatLinkage.isLinked(vin: vehicle.vinNo) && model.selectedVehicle?.seat?.isOpen() == true),
            seatSyncToken: seatSyncToken,
            tireFrontBar: model.tire?.frontBar,
            tireRearBar: model.tire?.rearBar,
            tireFrontTemp: model.tire?.frontTemp,
            tireRearTemp: model.tire?.rearTemp,
            topInset: bar + 8,
            height: max(388, fullHeight * 0.47),
            onPickVehicle: {
                if model.vehicles.count > 1 {
                    showPicker = true
                } else {
                    showToast("当前账号只有一台车辆")
                }
            },
            onOpenOfficialThemes: {
                showOfficialThemes = true
            },
            onOpenDashboardWallpaper: {
                if vehicle.isCarMaster {
                    showDashboardWallpaper = true
                } else {
                    showToast("分享车辆暂不支持仪表壁纸")
                }
            },
            onOpenMessages: { showMessages = true },
            unreadCount: messages.unreadCount,
            onOpenTheme: {
                themeFocus = .theme
                showTheme = true
            },
            onOpenCushion: {
                showCushionConfirm = true // 先确认再下发，避免误触直接弹开座桶
            },
            onOpenTire: {
                showTire = true
            },
            onOpenBattery: {
                showBattery = true
            },
            onInteract: { pinningHero = $0 },
            canSwitchVehicle: model.vehicles.count > 1,
            cameraReset: cameraReset,
            showsTopRow: false,
            learnedRangeKm: learnedHome.isLearned ? learnedHome.value : nil
        )
    }

    /// 确认后真正下发开坐垫：模型乐观开盖，不等云端回传
    private func openCushion(_ vehicle: Vehicle) {
        optimisticSeatOpen = true // 3D 模型立即开盖，不等云端
        run("cushion") { try await model.openCushion(vehicle) }
        // 开坐垫后尽快拉坐垫状态（注意：loadBattery 不含坐垫，必须走 refreshSeat）；
        // IoT 执行 + 云端上报有延迟，8/16/30 秒三轮确认，坐垫确认打开即停
        Task {
            for delay in [8.0, 16.0, 30.0] {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                await model.refreshSeat(vin: vehicle.vinNo)
                if model.selectedVehicle?.seat?.isOpen() == true { break }
            }
        }
    }

    /// 车辆首页主视觉：沿用 jihe 原始逻辑，只用官方接口下发的车模。
    private func resolvedGLB(_ vehicle: Vehicle) -> URL? {
        if let heroGLB { return heroGLB }
        return HeroAssetCache.glb(for: vehicle.vinNo)
            ?? GLBModelStore.cached(vin: vehicle.vinNo, remote: vehicle.model3DURL)
    }

    private func restoreCachedHero(vin: String) {
        guard let vehicle = model.selectedVehicle, vehicle.vinNo == vin else { return }
        heroGLB = GLBModelStore.cached(vin: vin, remote: vehicle.model3DURL)
        model3D.clear()
        if let remote = vehicle.model3DURL, !vehicle.isGLBModel {
            model3D.restore(vin: vin, url: remote)
        }
    }

    /// glb 走 model-viewer，其余格式交给 SceneKit；同一 VIN 命中磁盘/内存缓存就不再请求
    private func loadHeroModel() async {
        guard let vehicle = model.selectedVehicle else {
            heroGLB = nil
            model3D.clear()
            return
        }
        let vin = vehicle.vinNo
        glbLoadFailed = false
        if let cached = GLBModelStore.cached(vin: vin, remote: vehicle.model3DURL) {
            // 文件已在磁盘：只同步状态并确保 WebView 池是热的，不再走下载
            heroGLB = cached
            snapshotMarkerIfNeeded(vin: vin)
            return
        }
        guard let url = vehicle.model3DURL else {
            guard model.selectedVehicle?.vinNo == vin else { return }
            heroGLB = nil
            model3D.clear()
            snapshotMarkerIfNeeded(vin: vin)
            return
        }
        if vehicle.isGLBModel {
            if let cached = GLBModelStore.cached(vin: vin, remote: url) {
                heroGLB = cached
                snapshotMarkerIfNeeded(vin: vin)
                return
            }
            let file = try? await GLBModelStore.localFile(for: url, vin: vin)
            guard !Task.isCancelled, model.selectedVehicle?.vinNo == vin,
                  model.selectedVehicle?.model3DURL.map(ResourceCache.stableIdentity) == ResourceCache.stableIdentity(url) else { return }
            if let file {
                heroGLB = file
                glbLoadFailed = false
            } else {
                // 下载失败（常见于仪表 Wi-Fi 无互联网）：回落车图并提示，不再永远转圈
                glbLoadFailed = true
                showToast("3D 模型下载失败，已临时改用官方车图")
            }
        } else {
            heroGLB = nil
            model3D.load(url, vin: vin)
        }
        snapshotMarkerIfNeeded(vin: vin)
    }

    private func cacheSelectedPhoto() async {
        guard let vehicle = model.selectedVehicle, let url = vehicle.imageURL else { return }
        let vin = vehicle.vinNo
        let image = await ResourceCache.image(for: url)
        guard model.selectedVehicle?.vinNo == vin else { return }
        if let image {
            HeroAssetCache.rememberPhoto(image, vin: vin)
            if let data = image.pngData() {
                WidgetSnapshot.saveImage(data, vin: vin)
            }
        }
    }

    private func snapshotMarkerIfNeeded(vin: String) {
        if let scene = model3D.scene ?? VehicleModelLoader.cachedScene(vin: vin),
           let shot = VehicleSceneSnapshot.image(from: scene) {
            HeroAssetCache.rememberSnapshot(shot, vin: vin)
            return
        }
        if let photo = HeroAssetCache.photo(for: vin) {
            HeroAssetCache.rememberPhoto(photo, vin: vin)
        }
    }

    func mapMarkerImage(_ vehicle: Vehicle) -> UIImage? {
        HeroAssetCache.photo(for: vehicle.vinNo)
            ?? ResourceCache.cachedImage(vehicle.imageURL)
            ?? WidgetSnapshot.displayImage(vin: vehicle.vinNo)
    }

    private func reloadPage() async {
        await model.loadVehicles()
        guard let vin = model.selectedVehicle?.vinNo else { return }
        async let battery: Void = model.loadBattery(vin: vin, quiet: true)
        async let detail: Void = model.loadDetail(vin: vin)
        async let tire: Void = model.loadTire(vin: vin)
        async let seat: Void = model.refreshSeat(vin: vin)
        _ = await (battery, detail, tire, seat)
        await loadRideSummary(vin: vin)
        RangeLearningService.shared.ingestCloudBattery(
            vin: vin,
            battery: model.liveBatteryOfSelected,
            todayKm: rideExtra?.todayKm
        )
        await resolveAddressIfNeeded()
        await signin.syncWidget(model: model, ride: rideExtra)
        await messages.refresh()
        cameraReset += 1
        model.markUpdated()
    }

    private func loadRideSummary(vin: String) async {
        if rideExtra == nil { rideLoading = true }
        defer { rideLoading = false }
        if let extra = await RideTrackService.rideExtra(vin: vin) {
            rideExtra = extra
        }
    }

    // MARK: - 内容面板

    private func content(_ vehicle: Vehicle) -> some View {
        VStack(spacing: AppleProPageLayout.sectionSpacing) {
            AppleProSectionLabel(title: "车辆控制")
            actionDock(vehicle)
            if vehicle.isShared {
                sharedHint
            }
            AppleProSectionLabel(title: "车辆信息")
            duoCards(vehicle)
            ridingCard(vehicle)
            quickToolStrip(vehicle)

            if let error = model.errorMessage {
                SoftBanner(text: error, icon: "wifi.exclamationmark", tone: AppleProColors.warning)
            }
            updatedAtFooter
        }
        .padding(.horizontal, 16)
        .padding(.top, themeStore.selection.blendsIntoPage ? 8 : 4)
        .padding(.bottom, 8)
        .background(alignment: .top) { contentBackdrop }
    }

    /// 数据最近一次成功刷新的时间
    private var updatedAtFooter: some View {
        Group {
            if let date = model.lastUpdatedAt {
                Text("更新于 " + Self.timeFormatter.string(from: date))
                    .scaledFont(11)
                    .foregroundStyle(Theme.tertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
            }
        }
        .transaction { $0.animation = nil }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    @ViewBuilder
    private var contentBackdrop: some View {
        if themeStore.selection.blendsIntoPage {
            VStack(spacing: 0) {
                LinearGradient(
                    stops: [
                        .init(color: Theme.groupedBackground.opacity(0), location: 0),
                        .init(color: Theme.groupedBackground.opacity(0.35), location: 0.4),
                        .init(color: Theme.groupedBackground.opacity(0.82), location: 0.78),
                        .init(color: Theme.groupedBackground, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: HeroStage.pageBlend + 20)
                Theme.groupedBackground
            }
        } else {
            Theme.groupedBackground
        }
    }

    // MARK: - 寻车 / 解锁 / 设置

    private func actionDock(_ vehicle: Vehicle) -> some View {
        HStack(alignment: .center, spacing: 10) {
            sideActionCard(
                icon: "light.beacon.max.fill",
                title: "寻车",
                tint: Theme.label,
                busy: busy == "find"
            ) {
                run("find", success: "寻车指令已发送") { try await model.findVehicle(vehicle) }
            }
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.55).onEnded { _ in
                    run("find", success: "已发送鸣笛闪灯") {
                        try await model.loudFindVehicle(vehicle)
                    }
                }
            )

            unlockButton(vehicle)

            sideActionCard(
                icon: "slider.horizontal.3",
                title: "设置",
                tint: Theme.label,
                busy: false
            ) {
                if vehicle.isCarMaster {
                    showSettings = true
                } else {
                    showToast("分享车辆暂不支持车辆设置")
                }
            }
        }
    }

    private func quickToolStrip(_ vehicle: Vehicle) -> some View {
        HStack(spacing: 9) {
            quickToolChip(icon: "cube.transparent", title: "3D 看车", active: false) {
                show3D = true
            }
            quickToolChip(icon: "doc.text.magnifyingglass", title: "车辆档案", active: false) {
                showVehicleDetail = true
            }
            quickToolChip(
                icon: "key.radiowaves.forward.fill",
                title: carKey.phase == .ready ? "钥匙已连" : "蓝牙钥匙",
                active: carKey.phase == .ready
            ) {
                showCarKey = true
            }
        }
    }

    private func quickToolChip(
        icon: String,
        title: String,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(active ? AppleProColors.charge : AppleProColors.action)
                Text(title)
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(Theme.label)
                    .lineLimit(1) // impeccable-disable line-limit-one: concise 4-char chip label with minimumScaleFactor(0.8)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 44)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(active ? AppleProColors.charge.opacity(0.45) : Theme.separator.opacity(0.45), lineWidth: 0.6)
            }
        }
        .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
    }

    private func sideActionCard(
        icon: String,
        title: String,
        tint: Color,
        busy: Bool,
        action: @escaping () -> Void
    ) -> some View {
        PolarisVehicleSideActionCard(icon: icon, title: title, tint: tint,
                                     busy: busy, disabled: self.busy != nil, action: action)
    }

    /// 横向大按钮「一键解锁 / 点击关锁」
    private func unlockButton(_ vehicle: Vehicle) -> some View {
        let locked = vehicle.isLocked
        let online = vehicle.isOnline
        let loading = busy == "lock"

        return PolarisVehiclePowerButton(locked: locked, online: online, loading: loading, disabled: busy != nil) {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            let queued = !online
            run(
                "lock",
                success: queued
                    ? "车辆离线，指令已排队，上线后执行"
                    : (locked ? "开机指令已发送" : "关机指令已发送")
            ) {
                try await model.toggleLock(vehicle)
            }

        }
    }

    // MARK: - 状态

    private var loadingState: some View {
        VStack(spacing: 12) {
            SkeletonBar(height: 360, radius: 0)
            HStack(spacing: 9) {
                SkeletonBar(height: 198, radius: 16)
                SkeletonBar(height: 198, radius: 16)
            }
            .padding(.horizontal, 16)
            SkeletonBar(height: 88, radius: 16)
                .padding(.horizontal, 16)
        }
        .padding(.top, ScreenMetrics.statusBarHeight)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: model.isLocalOnlyMode ? "antenna.radiowaves.left.and.right" : "bolt.car")
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(Theme.tertiary)
            Text(model.isLocalOnlyMode ? "本地设备模式已开启" : (model.errorMessage ?? "账号下还没有车辆"))
                .font(Theme.headline)
                .foregroundStyle(Theme.label)
                .multilineTextAlignment(.center)
            if model.isLocalOnlyMode {
                Text("可前往「设备」与「仪表」连接蓝牙外设、保护板、换电广播及投屏；后续可随时在「我的」登录云端账号。")
                    .scaledFont(13)
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                Button {
                    withAnimation(Motion.gated(Motion.spring)) {
                        model.exitLocalOnlyMode()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "person.crop.circle")
                            .scaledFont(12, weight: .semibold)
                        Text("登录云端账号")
                            .scaledFont(14, weight: .semibold)
                    }
                    .foregroundStyle(AppleProColors.onAction)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .frame(minHeight: 44)
                    .background(Capsule().fill(Theme.brand))
                }
                .buttonStyle(PressableStyle(scale: 0.95, brightness: 0))
                .padding(.top, 6)
            } else {
                Button {
                    Task { await model.bootstrap() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise")
                            .scaledFont(12, weight: .semibold)
                        Text("重新加载")
                            .scaledFont(14, weight: .semibold)
                    }
                    .foregroundStyle(AppleProColors.onAction)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .frame(minHeight: 44)
                    .background(Capsule().fill(Theme.brand))
                }
                .buttonStyle(PressableStyle(scale: 0.95, brightness: 0))
                .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, ScreenMetrics.statusBarHeight + 120)
    }

    // MARK: - 工具

    private func run(
        _ key: String,
        success: String = "指令已发送，等待车辆响应",
        action: @escaping () async throws -> Void
    ) {
        busy = key
        Task {
            do {
                try await action()
                showToast(success)
            } catch {
                showToast(error.localizedDescription)
            }
            busy = nil
        }
    }

    private func showToast(_ text: String) {
        withAnimation(Motion.gated(Motion.spring)) { toast = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            withAnimation(Motion.gated(Motion.quick)) { toast = nil }
        }
    }
}

private struct VehicleScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
