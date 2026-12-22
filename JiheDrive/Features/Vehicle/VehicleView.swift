import SwiftUI

/// 车辆主页：3D 车模主视觉 + 车辆状态概览，含消息、位置、设置入口。
struct VehicleView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject private var themeStore: ThemeStore
    @EnvironmentObject private var wallpaperStore: WallpaperStore
    @EnvironmentObject private var videoStore: VideoBackdropStore
    @EnvironmentObject private var messages: MessageStore
    @EnvironmentObject private var appearance: AppearanceStore
    @EnvironmentObject private var seatLinkage: SeatLinkageStore
    @Environment(\.scenePhase) private var scenePhase
    /// 回前台刷新只在真正后台返回时触发：冷启动 inactive→active 也会回调 onChange，
    /// 不区分会与 .task 生命周期完全重叠（HAR 实锤冷启动 V2/rideInfo/tire 各多打一整轮）
    @State private var wasAppBackgrounded = false
    @Environment(\.activeMainTab) private var activeMainTab
    @Environment(\.selectMainTab) var selectMainTab

    @StateObject private var model3D = VehicleModelLoader()
    @State private var heroGLB: (vin: String, file: URL)?
    /// 3D 模型下载失败（仪表 Wi-Fi 等无互联网网络常见）：主视觉回落车图并提示
    @State private var glbLoadFailed = false
    @State private var loadedModelVin: String?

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
    @ObservedObject private var signin = SigninStore.shared
    @StateObject private var carKey = CarKeyStore.shared
    @State private var showCarKey = false

    @State var showMap = false
    @State private var showPicker = false
    @State private var showTheme = false
    @State private var themeFocus: ThemeFocus = .none
    @State private var showDashboardWallpaper = false
    @State private var showTire = false
    @State private var showBattery = false
    @State private var show3D = false
    @State private var showSettings = false
    @State var showReplay = false
    @State private var showMessages = false
    @State var showShare = false
    @State var showFindNav = false
    @State private var showCushionConfirm = false
    @State private var pinningHero = false
    @State private var cameraReset = 0
    @State private var didResetForScroll = false
    /// 自绘下拉刷新：scrollY 是内容顶部相对滚动视口的偏移（顶部回弹时为正）
    @State private var scrollY: CGFloat = 0
    @State private var refreshing = false

    var body: some View {
        NavigationStack {
            vehicleHome
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(isPresented: $showMap) {
                    if let vehicle = model.selectedVehicle {
                        TrackMapView(
                            vehicle: vehicle,
                            address: locationLabel(vehicle),
                            vehicleImage: mapMarkerImage(vehicle)
                        )
                        .toolbar(.hidden, for: .navigationBar, .tabBar)
                    }
                }
        }
        .preference(key: VehicleMapDetailActiveKey.self, value: showMap)
    }

    private var vehicleHome: some View {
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
                } else if model.loading || !model.didResolveVehicleList {
                    loadingState
                } else {
                    emptyState
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .top) {
                // 切换车辆那一块固定在屏幕顶部，不随整页滚动
                if let vehicle = model.selectedVehicle {
                    VStack(alignment: .trailing, spacing: 10) {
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
                        carKeyBadge
                    }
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
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            .animation(Motion.quick, value: showSpinner)
        }
        .ignoresSafeArea(edges: .top)
        .background(Theme.groupedBackground.ignoresSafeArea())
        .overlay(alignment: .bottom) {
            if let message = toast {
                ToastView(text: message)
                    .padding(.bottom, 104)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .sheet(isPresented: $showPicker) { VehiclePickerSheet() }
        .sheet(isPresented: $showTheme, onDismiss: { themeFocus = .none }) {
            ThemeSheet(focus: themeFocus)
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
        .sheet(isPresented: $show3D) {
            if let vehicle = model.selectedVehicle { Vehicle3DSheet(vehicle: vehicle) }
        }
        .sheet(isPresented: $showSettings) {
            if let vehicle = model.selectedVehicle { VehicleSettingsView(vehicle: vehicle) }
        }
        .sheet(isPresented: $showShare) {
            if let vehicle = model.selectedVehicle {
                CarShareSheet(vin: vehicle.vinNo, imageURL: vehicle.imageURL)
            }
        }
        .confirmationDialog("导航到车辆", isPresented: $showFindNav, titleVisibility: .visible) {
            if let vehicle = model.selectedVehicle, let coordinate = vehicle.coordinate {
                ForEach(NavigationLauncher.options(
                    lat: coordinate.latitude,
                    lon: coordinate.longitude,
                    name: vehicle.name
                )) { option in
                    Button(option.title) { option.action() }
                }
            }
            Button("取消", role: .cancel) {}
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
            .presentationDetents([.large])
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
        .task(id: "\(model.sessionGeneration)|\(model.selectedVehicle?.vinNo ?? "")") {
            await runHomeLifecycle()
        }
        .onChange(of: model.selectedVehicle?.vinNo) { _, vin in
            guard let vin else { return }
            restoreCachedHero(vin: vin)
            loadedModelVin = vin
            optimisticSeatOpen = false
            pinningHero = false
        }
        .onChange(of: activeMainTab) { _, tab in
            // 切回车辆页立即补一次电池 + 灵动岛：节拍离开期间不跑，回来不等下一整拍
            guard tab == .vehicle, scenePhase == .active else { return }
            Task {
                if let vin = model.selectedVehicle?.vinNo {
                    await model.loadBattery(vin: vin, quiet: true)
                }
                syncChargeIsland()
            }
        }
        // 3D 模型地址只有详情接口带，详情回来晚了要补一次加载
        .onChange(of: model.selectedVehicle?.model3DURL) { _, url in
            guard url != nil else { return }
            Task { await loadHeroModel() }
        }
        .onChange(of: model.selectedVehicle?.soc) { _, _ in
            WidgetSnapshot.publish(from: model, signin: signin, ride: rideExtra)
            syncChargeIsland()
        }
        .onChange(of: model.selectedVehicle?.isCharging) { _, _ in
            syncChargeIsland()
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
            // 回前台轻量刷新，不整页重载 3D/视频，避免闪白。
            // 只在「后台→前台」触发：冷启动的 inactive→active 跳过，避免与 runHomeLifecycle 重叠
            if newPhase == .background { wasAppBackgrounded = true }
            guard newPhase == .active, wasAppBackgrounded else { return }
            wasAppBackgrounded = false
            Task {
                await model.refreshQuiet()
                await model.refreshSeat(vin: model.selectedVehicle?.vinNo ?? "")
                // 回前台刷新：新到消息照常弹横幅，老消息由 30 分钟新鲜窗口挡下
                await messages.refresh()
                syncChargeIsland()
                if let vin = model.selectedVehicle?.vinNo {
                    await loadRideSummary(vin: vin)
                    await signin.syncWidget(model: model, ride: rideExtra)
                }
            }
        }
    }

    // MARK: - 主视觉

    private func hero(_ vehicle: Vehicle, proxy: GeometryProxy) -> some View {
        let bar = ScreenMetrics.statusBarHeight
        let fullHeight = proxy.size.height + bar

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
            screenActive: activeMainTab == .vehicle && !showMap,
            // 灯光同时跟随深色模式与车辆开机状态：两者都满足才亮灯（isLocked=true=锁车关机）
            lightsOn: appearance.resolvedScheme == .dark && !vehicle.isLocked,
            isDark: appearance.resolvedScheme == .dark,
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
            showsTopRow: false
        )
        .id(vehicle.vinNo)
    }

    /// 确认后真正下发开坐垫：模型乐观开盖，不等云端回传
    private func openCushion(_ vehicle: Vehicle) {
        optimisticSeatOpen = true // 3D 模型立即开盖，不等云端
        seatSyncToken += 1 // 同步驱动 HeroStage：图标与 3D 坐垫一起切成打开态
        busy = "cushion"
        Task {
            do {
                try await model.openCushion(vehicle)
                showToast("指令已发送，等待车辆响应")
            } catch {
                // 指令没发出去（离线/无智能服务等）：撤销乐观开盖，别让图标和模型停在假打开态
                optimisticSeatOpen = false
                seatSyncToken += 1
                showToast(error.localizedDescription)
            }
            busy = nil
        }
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

    /// 磁盘上已有的 GLB：第一帧就交给舞台，不等 task / 详情接口。
    private func resolvedGLB(_ vehicle: Vehicle) -> URL? {
        if let heroGLB, heroGLB.vin == vehicle.vinNo { return heroGLB.file }
        return GLBModelStore.cached(vin: vehicle.vinNo, remote: vehicle.model3DURL)
    }

    /// 切车时先用这份 VIN 缓存，避免 3D / 车图重新下载闪一下
    private func restoreCachedHero(vin: String) {
        let vehicle = model.selectedVehicle
        let remote = vehicle?.model3DURL
        glbLoadFailed = false
        if let file = GLBModelStore.cached(vin: vin, remote: remote) {
            heroGLB = (vin, file)
            model3D.clear()
            return
        }
        if let remote, vehicle?.isGLBModel != true {
            model3D.restore(vin: vin, url: remote)
            heroGLB = nil
            return
        }
        heroGLB = nil
        if VehicleModelLoader.cachedScene(vin: vin) == nil {
            model3D.clear()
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
            heroGLB = (vin, cached)
            model3D.clear()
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
            model3D.clear()
            let file = try? await GLBModelStore.localFile(for: url, vin: vin)
            guard !Task.isCancelled, model.selectedVehicle?.vinNo == vin else { return }
            if let file {
                heroGLB = (vin, file)
                glbLoadFailed = false
            } else if !glbLoadFailed {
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
        await resolveAddressIfNeeded()
        await signin.syncWidget(model: model, ride: rideExtra)
        await messages.refresh()
        syncChargeIsland()
        cameraReset += 1
        model.markUpdated()
    }

    private func syncChargeIsland() {
        guard let vehicle = model.selectedVehicle else { return }
        let live = model.liveBatteryOfSelected
        // 进程级入口：充电节拍由 AppModel 托管（TabView 切 tab 杀不死），这里只负责喂最新帧
        model.chargeIslandHeartbeat(vehicle: vehicle, battery: live)
    }

    private func loadRideSummary(vin: String) async {
        if rideExtra == nil { rideLoading = true }
        defer { rideLoading = false }
        if let extra = await RideTrackService.rideExtra(vin: vin) {
            // 首批加载已脱离 .task 的取消（iOS 27.3 兼容），切车后旧车结果回来时不得覆盖新车数据
            guard WidgetSnapshot.sameVin(model.selectedVehicle?.vinNo, vin) else { return }
            rideExtra = extra
        }
    }

    /// 第二批非首屏请求：签到 / 消息 / 地址解析，错开 1.2 秒再发，不和首屏关键数据抢连接
    private func loadDeferred() async {
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        guard !Task.isCancelled else { return }
        async let sign: Void = signin.refresh()
        async let addr: Void = resolveAddressIfNeeded()
        async let inbox: Void = messages.refresh()
        _ = await (sign, addr, inbox)
    }

    /// 首屏生命周期。独立成方法：内联在 body 的 .task 里会把 SwiftUI 类型检查拖到超时
    /// （CI b398 实锤 "unable to type-check in reasonable time"）。
    private func runHomeLifecycle() async {
        guard let vin = model.selectedVehicle?.vinNo else { return }
        if loadedModelVin != vin {
            restoreCachedHero(vin: vin)
            loadedModelVin = vin
        }
        rideExtra = nil
        resolvedAddress = nil
        // 第一批：首屏可见的关键数据，立即并发
        async let modelTask: Void = loadHeroModel()
        async let photo: Void = cacheSelectedPhoto()
        async let ride: Void = loadRideSummary(vin: vin)
        async let battery: Void = model.loadBattery(vin: vin)
        async let detail: Void = model.loadDetail(vin: vin)
        async let tire: Void = model.loadTire(vin: vin)
        // 第二批：签到/消息/地址解析不参与首屏渲染，错开 1.2 秒再发，
        // 避免 9 个请求同一瞬间打满连接池拖慢第一批（实测频次不会触发风控，纯粹为首屏速度）
        async let deferred: Void = loadDeferred()
        _ = await (modelTask, photo, ride, battery, detail, tire, deferred)
        await signin.syncWidget(model: model, ride: rideExtra)
        syncChargeIsland()
        model.markUpdated()

        // 统一节拍：10 秒粒度计数器。
        // - 消息：30 秒一拍，前台任何 Tab 都刷——之前只在车辆 Tab 刷，切走就停，
        //   这是「通知太慢」的主因；MessageStore 内部有 10s 去重与在途合流兜底。
        // - 车辆全量：60 秒一拍，只在车辆 Tab（充电期间放宽为 10 秒一拍，保电池与灵动岛）。
        var tick = 0
        while !Task.isCancelled {
            let charging = model.liveBatteryOfSelected?.isLiveCharging == true
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { break }
            guard scenePhase == .active else { continue }
            tick += 1
            if tick.isMultiple(of: 3) {
                await messages.refresh()
            }
            guard activeMainTab == .vehicle || charging else { continue }
            if charging || tick.isMultiple(of: 6) {
                if let seatVin = model.selectedVehicle?.vinNo {
                    await model.refreshSeat(vin: seatVin)
                }
                await model.refreshQuiet()
                syncChargeIsland()
                if let current = model.selectedVehicle?.vinNo {
                    await loadRideSummary(vin: current)
                    await model.loadTire(vin: current)
                    await signin.syncWidget(model: model, ride: rideExtra)
                }
            }
        }
    }

    // MARK: - 内容面板

    private func content(_ vehicle: Vehicle) -> some View {
        VStack(spacing: 8) {
            actionDock(vehicle)
            if vehicle.isShared {
                sharedHint
            }
            placeShortcuts()
            duoCards(vehicle)
            ridingCard(vehicle)

            if let error = model.errorMessage {
                SoftBanner(text: error, icon: "wifi.exclamationmark", tone: Theme.orange)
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
                    .font(.system(size: 11))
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

    // MARK: - 蓝牙钥匙（右上角第二行）

    private var carKeyBadge: some View {
        let connected = carKey.phase == .ready
        let busy = carKey.phase.isConnecting
        let tint: Color = connected ? Color(hex: 0x0EA5E9) : (busy ? .orange : Theme.secondary)
        return Button {
            showCarKey = true
        } label: {
            ZStack {
                Circle()
                    .fill(.regularMaterial)
                    .frame(width: 38, height: 38)
                Circle()
                    .fill(tint.opacity(connected ? 0.18 : 0.10))
                    .frame(width: 38, height: 38)
                BluetoothGlyph()
                    .frame(width: 15, height: 20)
                    .foregroundStyle(tint)
            }
            .frame(width: 38, height: 38)
            .shadow(color: Color.black.opacity(0.10), radius: 5, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(connected ? "车辆蓝牙已连接" : (busy ? "车辆蓝牙连接中" : "车辆蓝牙未连接"))
    }

    // MARK: - 寻车 / 解锁 / 设置

    private func actionDock(_ vehicle: Vehicle) -> some View {
        // 智能服务到期的车云端下发不到车端：寻车/开关机置灰，设置仍可进但整页只读
        let noService = model.lacksSmartService(vehicle.vinNo)
        return HStack(alignment: .center, spacing: 16) {
            sideActionCard(
                icon: "light.beacon.max.fill",
                title: "寻车",
                tint: Theme.label,
                busy: busy == "find",
                locked: noService
            ) {
                run("find", success: "寻车指令已发送") { try await model.findVehicle(vehicle) }
            }
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.55).onEnded { _ in
                    // 长按手势挂在 Button 外层，Button 的 .disabled 拦不住它，必须自己判一次
                    guard !noService else {
                        showToast(AppModel.noSmartServiceMessage)
                        return
                    }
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

    private func sideActionCard(
        icon: String,
        title: String,
        tint: Color,
        busy: Bool,
        locked: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Theme.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Theme.separator.opacity(0.55), lineWidth: 0.5)
                    )
                    .shadow(color: Theme.cardShadow, radius: 10, y: 4)
                if busy {
                    ProgressView().tint(tint)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(tint)
                }
            }
            .frame(width: 72, height: 72)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.94, brightness: 0))
        .disabled(self.busy != nil || locked)
        .opacity(locked ? 0.45 : 1)
        .accessibilityLabel(title)
    }

    /// 横向大按钮「一键解锁 / 点击关锁」
    private func unlockButton(_ vehicle: Vehicle) -> some View {
        let locked = vehicle.isLocked
        let online = vehicle.isOnline
        let loading = busy == "lock"
        // 智能服务已到期：云端下发不到车端，按钮置灰并说明原因
        let noService = model.lacksSmartService(vehicle.vinNo)
        let accent = locked ? Color(hex: 0x30D158) : Color(hex: 0xFF9F0A)

        return Button {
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
        } label: {
            ZStack {
                HStack {
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(0.22))
                            .frame(width: 40, height: 40)
                        if loading {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .tint(.white)
                                .scaleEffect(0.85)
                        } else {
                            Image(systemName: locked ? "lock.fill" : "lock.open.fill")
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(.white)
                                .contentTransition(.symbolEffect(.replace))
                        }
                    }
                    Spacer(minLength: 0)
                }

                VStack(spacing: 2) {
                    Text(loading ? "请求中…" : (locked ? "开机" : "关机"))
                        .font(.system(size: 16, weight: .heavy))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(noService
                         ? "智能服务已到期"
                         : (online ? (locked ? "车辆已关机" : "车辆已开机") : "离线 · 指令将排队"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.82))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .frame(height: 72)
            .background {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [accent.opacity(0.88), accent.opacity(0.62)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.42), lineWidth: 1)
                    )
            }
            .shadow(color: accent.opacity(0.28), radius: 16, x: 0, y: 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.97, brightness: 0.03))
        .disabled(busy != nil || noService)
        .opacity(noService ? 0.5 : 1)
        .animation(Motion.spring, value: locked)
        .animation(Motion.quick, value: online)
        .accessibilityLabel(locked ? "开机" : "关机")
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
            Image(systemName: "bolt.car")
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(Theme.tertiary)
            Text(model.errorMessage ?? "账号下还没有车辆")
                .font(Theme.headline)
                .foregroundStyle(Theme.label)
                .multilineTextAlignment(.center)
            Button {
                Task { await model.bootstrap() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                    Text("重新加载")
                        .font(.system(size: 14, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(Capsule().fill(Theme.brand))
            }
            .buttonStyle(PressableStyle(scale: 0.95, brightness: 0))
            .padding(.top, 6)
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
        withAnimation(Motion.spring) { toast = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            withAnimation(Motion.quick) { toast = nil }
        }
    }
}

private struct VehicleScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
