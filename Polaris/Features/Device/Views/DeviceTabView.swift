import SwiftUI
#if POLARIS_FULL_RUNTIME
import PolarisInstrumentRuntime
#endif

/// 设备 Tab 入口：未连接先展示设备列表与连接弹窗，连接后按设备类型进入各自专属详情页。
/// 详情推入时上抛 DeviceDetailActiveKey，主界面隐藏悬浮 Tab 栏（二级页面形态）。
struct DeviceTabView: View {
    @EnvironmentObject private var appearance: AppearanceStore
    @Environment(\.activeMainTab) private var activeMainTab

    @StateObject private var ble = DeviceBLEManager.shared
    @ObservedObject private var bmsStore = BMSStore.shared
    @StateObject private var headlightStore = MotorStore()
    @StateObject private var chargerStore = ChargerStore()
    @StateObject private var benfuChargerStore = BenfuChargerStore()
    @StateObject private var dianjingStore = DianjingStore()
    @StateObject private var lampStore = LampStore()
    @ObservedObject private var dashcamStore = DashcamStore.shared
    @ObservedObject private var debugMode = DebugModeStore.shared
    @ObservedObject private var blueBabeStore = BlueBabeMeterStore.shared
    @ObservedObject private var zxStore = ZxMeterStore.shared
    @ObservedObject private var dlStore = DLMeterStore.shared
    @ObservedObject private var luXingStore = LuXingMeterStore.shared
    @ObservedObject private var suniuStore = SuniuMeterStore.shared
    @ObservedObject private var waterCoolerStore = WaterCoolerStore.shared

    @State private var showScan = false
    @State private var showBLELogs = false
    @State private var showClearAllConfirm = false
    @State private var showDeviceSettings = false
    /// Polaris 智能云盒：开启后展示设备号，录入接口尚未开放。
    /// Preserve existing preference keys so upgrades retain the user’s settings.
    @AppStorage("device.rideCloudBox.enabled") private var polarisCloudBoxEnabled = false
    @AppStorage("device.rideCloudBox.deviceNo") private var polarisCloudBoxDeviceNo = ""
    @State private var scanFilter: DeviceKind?
    /// 点「上次连接」名称进扫描页时，带上记忆名称：扫到即连
    @State private var scanAutoConnectName: String?
    /// 从单条「计量模块」入口进扫描页：只显示两类计量设备
    @State private var scanMeterGroupOnly = false
    @State private var scanControllerOnly = false
    @State private var path = NavigationPath()
    #if POLARIS_FULL_RUNTIME
    @EnvironmentObject private var instrumentRuntime: SharedInstrumentDeviceRuntime
    @AppStorage(PolarisInstrumentSession.controllerMemoryKey) private var controllerMemory: Data?
    @State private var showInstrumentBatterySettings = false
    @State private var showInstrumentControllerSettings = false
    private enum InstrumentDeviceRoute: Hashable { case controller, controllerScan }
    #endif

    var body: some View {
        devicePage
            .environmentObject(ble)
    }

    /// 页面骨架：导航 + 列表（拆开写，整块 body 曾把类型检查拖到超时）
    private var devicePage: some View {
        NavigationStack(path: $path) {
            deviceScroll
                .navigationDestination(for: DeviceKind.self) { kind in
                    detailView(for: kind)
                }
                #if POLARIS_FULL_RUNTIME
                .navigationDestination(for: InstrumentDeviceRoute.self) { route in
                    if let session = instrumentRuntime.session {
                        PolarisControllerOverview(session: session, scanOnEntry: route == .controllerScan)
                    }
                }
                #endif
        }
        .onChange(of: activeMainTab) { _, tab in
            if tab == .device {
                deviceLifecycle.syncListPolling()
            } else {
                // 多类同时连接：离开设备页只停扫描，保持已连接设备的轮询；
                // 记录仪实时画面停掉（RTSP 常驻吃电，回详情页再开）
                deviceLifecycle.leaveDeviceTab()
            }
        }
        .onChange(of: ble.powerState) { _, state in
            if state == .poweredOn { deviceLifecycle.reconnectSavedDevices() }
        }
        .onAppear {
            deviceLifecycle.reconnectSavedDevices()
            deviceLifecycle.syncListPolling()
        }
        .onChange(of: ble.connectedDevices) { _, _ in
            deviceLifecycle.syncListPolling()
        }
        .onChange(of: path) { _, newPath in
            if newPath.isEmpty { deviceLifecycle.syncListPolling() }
        }
    }

    /// 列表容器 + 背景/偏好/弹窗
    private var deviceScroll: some View {
        ScrollView(showsIndicators: false) {
            deviceList
        }
        .background(Theme.groupedBackground)
        .preference(key: DeviceDetailActiveKey.self, value: !path.isEmpty)
        #if POLARIS_FULL_RUNTIME
        .sheet(isPresented: $showInstrumentBatterySettings) {
            if let session = instrumentRuntime.session {
                VStack(spacing: 0) {
                    PolarisBatteryDeviceSettings(session: session)
                    RangeLearningSummaryRow()
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Theme.groupedBackground)
                }
            }
        }
        .sheet(isPresented: $showInstrumentControllerSettings) {
            if let session = instrumentRuntime.session {
                NavigationStack {
                    PolarisControllerDeviceDetail(session: session, scanOnEntry: false)
                }
                .presentationDetents([.large])
            }
        }
        #endif
        .animation(nil, value: appearance.resolvedScheme)
        .modifier(PolarisDeviceSheets(
            showScan: $showScan,
            scanFilter: scanFilter,
            scanAutoConnectName: scanAutoConnectName,
            scanMeterGroupOnly: scanMeterGroupOnly,
            scanControllerOnly: scanControllerOnly,
            onOpenCompatibleBattery: compatibleBatteryScanAction,
            onOpenController: controllerScanAction,
            onConnectedKind: { kind in path.append(kind) },
            showBLELogs: $showBLELogs,
            bleLogSheet: { AnyView(bleLogSheet) },
            showDeviceSettings: $showDeviceSettings,
            deviceSettingsSheet: { AnyView(deviceSettingsSheet) },
            showClearAllConfirm: $showClearAllConfirm,
            onClearAll: { clearAllBleCaches() }
        ))
    }

    private var deviceList: some View {
        VStack(spacing: AppleProPageLayout.cardSpacing) {
            deviceHeader
                .staggerIn(0)

            AppleProSectionLabel(title: "连接设备", subtitle: "查看连接状态与实时数据")

            // zx / 蓝宝两个计量模块合并成一张「计量模块」卡
            ForEach(mainKinds.indices, id: \.self) { index in
                deviceListCard(mainKinds[index])
                    .staggerIn(index + 1)
            }
            #if POLARIS_FULL_RUNTIME
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                meterGroupCard(now: context.date)
            }
            .staggerIn(mainKinds.count + 1)
            TimelineView(.periodic(from: .now, by: 1.0)) { context in
                swapBatteryCard(now: context.date)
            }
            .staggerIn(mainKinds.count + 2)
            #else
            meterGroupCard()
                .staggerIn(mainKinds.count + 1)
            swapBatteryCard()
                .staggerIn(mainKinds.count + 2)
            #endif
            #if POLARIS_FULL_RUNTIME
            controllerDeviceCard
                .staggerIn(mainKinds.count + 3)
            #endif

            if let error = ble.lastError {
                Text(error)
                    .font(Theme.footnote)
                    .foregroundStyle(AppleProColors.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, Theme.page)
        .padding(.top, 4)
        .padding(.bottom, AppleProPageLayout.bottomClearance)
    }

    // Open the existing native battery settings only after the host scanner sheet closes.
    private var compatibleBatteryScanAction: (() -> Void)? {
        #if POLARIS_FULL_RUNTIME
        return {
            instrumentRuntime.ensureSession()
            showInstrumentBatterySettings = true
        }
        #else
        return nil
        #endif
    }

    private var controllerScanAction: (() -> Void)? {
        #if POLARIS_FULL_RUNTIME
        return {
            instrumentRuntime.ensureSession()
            showInstrumentControllerSettings = true
        }
        #else
        return nil
        #endif
    }

    /// 设备页标题行（拆出来降类型检查负担：整块 body 曾把编译器拖到超时）
    private var deviceHeader: some View {
        LargeTitle("设备") {
            HStack(spacing: 6) {
                circleButton(icon: "magnifyingglass", label: "扫描设备") {
                    requestScan(filter: nil)
                }
                circleButton(icon: "gearshape", label: "设备设置") {
                    showDeviceSettings = true
                }
                if debugMode.isEnabled {
                    circleButton(icon: "doc.text.magnifyingglass", label: "蓝牙日志") {
                        showBLELogs = true
                    }
                }
                if ble.isConnected {
                    // 清除全部蓝牙缓存并断开：忘记连接记忆 + 清空扫描/日志，
                    // 下次启动不自动回连（危险操作，先确认）
                    circleButton(icon: "trash", label: "清除缓存并断开", tint: AppleProColors.danger) {
                        showClearAllConfirm = true
                    }
                }
            }
        }
    }

    /// 主列表里除两类计量模块外的设备（计量模块合并成单条入口）
    private var mainKinds: [DeviceKind] {
        DeviceKind.allCases.filter { !DeviceKind.meterKinds.contains($0) }
    }

    /// Retain the original view-owned stores; the coordinator never creates new instances.
    private var deviceLifecycle: PolarisDeviceConnectionLifecycle {
        PolarisDeviceConnectionLifecycle(
            ble: ble,
            bmsStore: bmsStore,
            headlightStore: headlightStore,
            chargerStore: chargerStore,
            benfuChargerStore: benfuChargerStore,
            dianjingStore: dianjingStore,
            lampStore: lampStore,
            blueBabeStore: blueBabeStore,
            zxStore: zxStore,
            dlStore: dlStore,
            luXingStore: luXingStore,
            suniuStore: suniuStore,
            waterCoolerStore: waterCoolerStore,
            dashcamStore: dashcamStore
        )
    }

    private func clearAllBleCaches() {
        deviceLifecycle.clearAllBleCaches {
        #if POLARIS_FULL_RUNTIME
        instrumentRuntime.forgetControllerConnection()
        instrumentRuntime.session?.forgetBattery()
        #endif
        }
    }

    /// 标题右侧圆形图标按钮（扫描 / 日志 / 断开）
    private func circleButton(icon: String, label: String, tint: Color = BentoTokens.actionInk, action: @escaping () -> Void) -> some View {
        AppleProHeaderButton(symbol: icon, label: label, tint: tint, action: action)
    }

    /// 换电模块常驻入口：目前支持小哈换电，预留铁塔 / 智租 / 宇谷 / e换电等协议扩展位
    private func swapBatteryCard(now: Date = Date()) -> some View {
        #if POLARIS_FULL_RUNTIME
        let session = instrumentRuntime.session
        let enabled = session?.xiaohaEnabled == true
        let reading = session?.xiaohaReading(now: now)
        let prefix = session?.xiaohaBoundPrefix ?? ""
        #else
        let enabled = false
        let reading: (observedAt: Date, soc: Int, prefix: String, rssi: Int, ageSec: TimeInterval)? = nil
        let prefix = ""
        #endif
        let subtitle: String = {
            if let reading {
                let ageText = reading.ageSec < 60 ? "\(Int(reading.ageSec))秒前" : "\(Int(reading.ageSec / 60))分钟前"
                return "\(reading.prefix.isEmpty ? "小哈换电" : reading.prefix) · \(ageText)更新"
            }
            if enabled {
                return prefix.isEmpty ? "已开启小哈广播监听 · 等待电池信号" : "已绑定 \(prefix) · 等待广播"
            }
            return SwapBatteryRegistry.deviceCardSubtitle
        }()
        return AppleCard(padding: 14, onTap: {
            #if POLARIS_FULL_RUNTIME
            instrumentRuntime.ensureSession()
            showInstrumentBatterySettings = true
            #endif
        }) {
            HStack(spacing: 12) {
                PolarisDeviceBadge(symbol: "battery.100.bolt", tint: AppleProColors.charge)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("换电模块")
                            .font(Theme.headline)
                            .foregroundStyle(Theme.label)
                        if reading != nil {
                            StatusPill(text: "已读取", color: AppleProColors.charge, pulsing: true)
                        } else if enabled {
                            StatusPill(text: "监听中", color: AppleProColors.warning, pulsing: true)
                        }
                    }
                    Text(subtitle)
                        .font(Theme.caption)
                        .foregroundStyle(reading != nil ? Theme.label : Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.tertiary)
            }
            if let reading {
                HStack(spacing: 8) {
                    PolarisDeviceSummaryTile(value: "\(reading.soc)", unit: "%", label: "剩余电量", color: AppleProColors.charge)
                    PolarisDeviceSummaryTile(value: "\(reading.rssi)", unit: "dBm", label: "信号", color: Theme.brand)
                    PolarisDeviceSummaryTile(value: "小哈", unit: "", label: "协议", color: AppleProColors.action)
                }
            }
        }
    }

    /// 计量模块单条入口：zx / 蓝宝不分别列出，连接成功后按广播名自动识别并进对应详情
    private func meterGroupCard(now: Date = Date()) -> some View {
        let meterKinds: [DeviceKind] = [.meterZX, .meterBlueBabe, .meterDL, .meterLuXing, .meterSuniu]
        let connectedKind = meterKinds.first { ble.isConnected($0) }
        let connectedDevice = connectedKind.flatMap { ble.connectedDevice(for: $0) }
        let remembered = meterKinds.compactMap { DeviceBLEManager.savedConnections()[$0]?.name }
            .first { !$0.isEmpty }
        #if POLARIS_FULL_RUNTIME
        let native = nativeBatterySession(forMeter: true)
        #endif
        let subtitle: String = {
            if let connectedDevice { return connectedDevice.displayName }
            #if POLARIS_FULL_RUNTIME
            if let native { return native.nativeBatteryName.isEmpty ? native.nativeBatteryProtocol : native.nativeBatteryName }
            #endif
            if let remembered { return "上次连接：\(remembered)" }
            return "XDWL / BlueBabe / 达锂 / 陆行 / 速牛 · 连接后自动识别"
        }()
        return AppleCard(padding: 14, onTap: {
            if let connectedKind {
                path.append(connectedKind)
            } else {
                #if POLARIS_FULL_RUNTIME
                if let session = instrumentRuntime.session,
                   (session.nativeBatteryActive || session.nativeBatteryConnected), session.nativeBatteryIsMeter {
                    showInstrumentBatterySettings = true
                    return
                }
                #endif
                requestScan(filter: nil, autoConnectName: remembered, meterGroupOnly: true)
            }
        }) {
            VStack(spacing: 8) {
            HStack(spacing: 12) {
                PolarisDeviceBadge(symbol: PolarisDeviceIconCatalog.meterGroup, tint: PolarisDeviceStyle.meterGroupTint)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("计量模块")
                            .font(Theme.headline)
                            .foregroundStyle(Theme.label)
                        if connectedKind != nil {
                            StatusPill(text: "已连接", color: AppleProColors.charge, pulsing: true)
                        }
                        #if POLARIS_FULL_RUNTIME
                        if connectedKind == nil, let native {
                            PolarisBatteryDeviceViews.statusPill(native)
                        }
                        #endif
                    }
                    Text(subtitle)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                #if POLARIS_FULL_RUNTIME
                if connectedKind == nil, let native {
                    PolarisBatteryDeviceViews.disconnectButton(native, title: "计量模块")
                }
                #endif
                Image(systemName: connectedKind == nil && !hasNativeBattery(forMeter: true) ? "magnifyingglass" : "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.tertiary)
            }
            #if POLARIS_FULL_RUNTIME
            if connectedKind == nil, let native, native.nativeBatteryConnected {
                PolarisBatteryDeviceViews.summary(native, now: now)
            }
            Divider()
            instrumentBatterySettingsLink(forMeter: true)
            #endif
            }
        }
        .accessibilityLabel("计量模块")
    }

    #if POLARIS_FULL_RUNTIME
    private var controllerDeviceCard: some View {
        // 控制器与保护板保持一致：点卡片直接进扫描页，
        // 扫到记忆中/同类的设备就立即连接。设置页仍可从卡片内的入口进入。
        PolarisControllerDeviceCard(onOpenSettings: {
            instrumentRuntime.ensureSession()
            path.append(InstrumentDeviceRoute.controller)
        }, onOpenScan: {
            instrumentRuntime.ensureSession()
            requestScan(filter: nil, controllerOnly: true)
        })
    }

    private func nativeBatterySession(forMeter: Bool) -> PolarisInstrumentSession? {
        PolarisBatteryDeviceViews.session(instrumentRuntime.session, forMeter: forMeter)
    }

    private func instrumentBatterySettingsLink(forMeter: Bool) -> some View {
        PolarisBatterySettingsLink(forMeter: forMeter, onOpen: {
            instrumentRuntime.ensureSession()
            showInstrumentBatterySettings = true
        })
    }
    #endif

    /// 灯具在卡片上显示产品名，蓝牙广播名留给详情页副标题。
    private func deviceFacingName(_ device: BLEDevice?) -> String {
        guard let device else { return "" }
        if device.kind == .lamp, let product = LampCatalog.productName(for: device.name), !product.isEmpty {
            return product
        }
        return device.displayName
    }

    private func rememberedFacingName(_ name: String, kind: DeviceKind) -> String {
        if kind == .lamp, let product = LampCatalog.productName(for: name), !product.isEmpty {
            return product
        }
        return name
    }

    @ViewBuilder
    private func deviceListCard(_ kind: DeviceKind) -> some View {
        #if POLARIS_FULL_RUNTIME
        if kind == .bms {
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                deviceCard(kind, now: context.date)
            }
        } else {
            deviceCard(kind)
        }
        #else
        deviceCard(kind)
        #endif
    }

    private func hasNativeBattery(forMeter: Bool) -> Bool {
        #if POLARIS_FULL_RUNTIME
        return nativeBatterySession(forMeter: forMeter) != nil
        #else
        return false
        #endif
    }

    private func deviceCard(_ kind: DeviceKind, now: Date = Date()) -> some View {
        // 记录仪走 WiFi 直连（DashcamStore），其余按蓝牙连接状态
        let connected = kind == .dashcam ? dashcamStore.isConnected : ble.isConnected(kind)
        let device = kind == .dashcam ? nil : ble.connectedDevice(for: kind)
        let savedName = DeviceBLEManager.savedConnections()[kind]?.name
        let rememberedName = savedName?.isEmpty == true ? nil : savedName
        let accent = BentoTokens.actionInk
        #if POLARIS_FULL_RUNTIME
        let native = kind == .bms ? nativeBatterySession(forMeter: false) : nil
        #endif
        let subtitle: String = {
            if connected { return device.map(deviceFacingName) ?? kind.detail }
            #if POLARIS_FULL_RUNTIME
            if let native { return native.nativeBatteryName.isEmpty ? native.nativeBatteryProtocol : native.nativeBatteryName }
            #endif
            return rememberedName.map { "上次连接：\(rememberedFacingName($0, kind: kind))" } ?? kind.detail
        }()
        return AppleCard(padding: 14, onTap: {
            if kind == .dashcam {
                // 不进蓝牙扫描，也不自动探测。进详情后由用户点一键连接。
                path.append(kind)
                return
            }
            if connected {
                path.append(kind)
            } else {
                #if POLARIS_FULL_RUNTIME
                if kind == .bms, let session = instrumentRuntime.session,
                   (session.nativeBatteryActive || session.nativeBatteryConnected), !session.nativeBatteryIsMeter {
                    showInstrumentBatterySettings = true
                    return
                }
                #endif
                // 有记忆名称就带进扫描页，扫到同名设备直接连（点睛/灯具默认不自动回连，靠这里手动触发）
                requestScan(filter: kind, autoConnectName: rememberedName)
            }
        }) {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    PolarisDeviceCardIcon(kind: kind)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(kind.title)
                                .font(Theme.headline)
                                .foregroundStyle(Theme.label)
                            if connected {
                                StatusPill(text: "已连接", color: AppleProColors.charge, pulsing: true)
                            }
                            #if POLARIS_FULL_RUNTIME
                            if !connected, let native {
                                PolarisBatteryDeviceViews.statusPill(native)
                            }
                            #endif
                        }
                        Text(subtitle)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)
                    if connected && kind != .dashcam {
                        // 只断这一类，其它已连接设备保持（记录仪在详情页内断开）
                        Button {
                            ble.disconnect(kind)
                        } label: {
                            Image(systemName: "xmark.circle")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(Theme.secondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableStyle(scale: 0.9, brightness: 0))
                        .accessibilityLabel("断开\(kind.title)")
                    }
                    #if POLARIS_FULL_RUNTIME
                    if !connected, let native {
                        PolarisBatteryDeviceViews.disconnectButton(native, title: kind.title)
                    }
                    #endif
                    let hasDetail = connected || kind == .dashcam || (kind == .bms && hasNativeBattery(forMeter: false))
                    Image(systemName: hasDetail ? "chevron.right" : "magnifyingglass")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(hasDetail ? Theme.tertiary : accent)
                }

                if connected {
                    deviceSummary(kind)
                }
                #if POLARIS_FULL_RUNTIME
                if kind == .bms {
                    if !connected, let native, native.nativeBatteryConnected {
                        PolarisBatteryDeviceViews.summary(native, now: now)
                    }
                    Divider()
                    instrumentBatterySettingsLink(forMeter: false)
                }
                #endif
            }
        }
    }

    /// 连接后的实时摘要格（值大字 + 标签小字）
    private func deviceSummary(_ kind: DeviceKind) -> some View {
        switch kind {
        case .bms:
            let isHuangjin = ble.connectedDevice(for: .bms)?.bmsBrand == .huangjin
            let rt = isHuangjin ? bmsStore.freshHuangjinRealtime : bmsStore.realtime
            let missing = isHuangjin && rt == nil
            let soc = rt?.soc ?? 0
            return AnyView(HStack(spacing: 8) {
                summaryTile(value: missing ? "--" : "\(soc)", unit: "%", label: "电量", color: AppleProColors.charge)
                summaryTile(value: missing ? "--" : String(format: "%.1f", rt?.totalVoltage ?? 0), unit: "V", label: "电压", color: Theme.brand)
                summaryTile(value: missing ? "--" : String(format: "%.1f", abs(rt?.current ?? 0)), unit: "A", label: "电流", color: AppleProColors.action)
                summaryTile(value: missing ? "--" : "\(rt.map { abs($0.power) } ?? 0)", unit: "W", label: "功率", color: AppleProColors.warning)
            })
        case .shilanLight:
            // 已存记忆：显示记忆预设，点击直接下发移动（不进详情页）；未存：显示当前角度
            let saved = HeadlightMemory.load()
            if saved.isEmpty {
                let p = headlightStore.params
                return AnyView(HStack(spacing: 8) {
                    summaryTile(value: "\(p.absolutePercent)", unit: "%", label: "当前高度", color: AppleProColors.action)
                    summaryTile(value: "\(p.targetPercent)", unit: "%", label: "目标", color: AppleProColors.warning)
                    summaryTile(value: "\(p.minPercent)–\(p.maxPercent)", unit: "%", label: "限位", color: Theme.label)
                    summaryTile(value: headlightStore.busy ? "运行" : "空闲", unit: "", label: "电机", color: headlightStore.busy ? AppleProColors.warning : AppleProColors.charge)
                })
            }
            return AnyView(HStack(spacing: 8) {
                ForEach(saved.prefix(4)) { item in
                    summaryTile(value: "\(item.percent)", unit: "%", label: item.name, color: AppleProColors.action)
                        .onTapGesture { triggerHeadlightMemory(item.percent) }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel("使用记忆 \(item.name)：\(item.percent)%")
                }
            })
        case .charger:
            // 连接即轮询/监听实时帧；兼容蚂蚁及 6 套只读多品牌充电器协议
            let rt = chargerStore.realtime
            return AnyView(HStack(spacing: 8) {
                summaryTile(value: rt?.parsed == true ? String(format: "%.1f", rt?.outputVoltage ?? 0) : "--", unit: "V", label: "输出电压", color: AppleProColors.charge)
                summaryTile(value: rt?.parsed == true ? String(format: "%.1f", rt?.chargerCurrent ?? 0) : "--", unit: "A", label: "输出电流", color: Theme.brand)
                summaryTile(value: rt?.parsed == true ? "\(abs(rt?.power ?? 0))" : "--", unit: "W", label: "功率", color: AppleProColors.warning)
                summaryTile(value: chargerStore.activeBrand.shortTitle, unit: "", label: rt?.parsed == true ? "实时帧" : "协议", color: rt?.parsed == true ? AppleProColors.charge : Theme.secondary)
            })
        case .dianjingMeter:
            // 实时配置摘要：显示模式（单显/轮切）· 表盘颜色/模式 · 轮换速度 · 背光亮度
            // 寄存器 7 语义 1=轮切 / 2=单屏（与 DianjingStore.isAutoStyleRotating 一致）
            let rotating = dianjingStore.autoStyleState == 1
            let mode = rotating ? "轮切" : "单显"
            let theme = dianjingThemeTitle(dianjingStore.dialStyle)
            let rotation = dianjingStore.autoStyleTime > 0 ? "\(dianjingStore.autoStyleTime)s" : "--"
            let backlightIndex = max(0, min(2, dianjingStore.backlight - 1))
            return AnyView(HStack(spacing: 8) {
                summaryTile(value: mode, unit: "", label: "显示模式",
                            color: rotating ? AppleProColors.action : Theme.brand)
                summaryTile(value: dianjingStore.dialStyle.isEmpty ? "--" : dianjingStore.dialStyle,
                            unit: "", label: theme.isEmpty ? "颜色/模式" : theme, color: .indigo)
                summaryTile(value: rotation, unit: "", label: "轮换速度",
                            color: rotating ? AppleProColors.charge : Theme.secondary)
                summaryTile(value: ["低", "中", "高"][backlightIndex], unit: "", label: "背光亮度",
                            color: AppleProColors.warning)
            })
        case .lamp:
            // 灯具：显示目录识别产品与模式库数量，点击卡片进详情调节（通道对用户无意义，不展示）
            return AnyView(HStack(spacing: 8) {
                summaryTile(value: lampStore.catalogProductName ?? "通用 RGB", unit: "", label: "产品", color: Theme.brand)
                summaryTile(value: "\(lampStore.libraryModes.count)", unit: "个", label: "模式库", color: AppleProColors.action)
            })
        case .dashcam:
            // 记录仪：电量 / 录像状态 / 实时画面帧率 / 直连地址
            return AnyView(HStack(spacing: 8) {
                summaryTile(value: dashcamStore.battery.map { "\($0)" } ?? "--", unit: "%", label: "电量", color: AppleProColors.charge)
                summaryTile(value: dashcamStore.recording ? "录像中" : "待机", unit: "", label: "状态",
                            color: dashcamStore.recording ? AppleProColors.danger : Theme.secondary)
                summaryTile(value: dashcamStore.liveActive ? String(format: "%.0f", dashcamStore.liveFPS) : "--",
                            unit: dashcamStore.liveActive ? "fps" : "", label: "实时画面",
                            color: dashcamStore.liveActive ? Theme.brand : Theme.secondary)
                summaryTile(value: dashcamStore.host.isEmpty ? "--" : dashcamStore.host, unit: "", label: "地址", color: Theme.secondary)
            })
        case .meterZX:
            let snap = zxStore.snapshot
            return AnyView(HStack(spacing: 8) {
                summaryTile(value: snap.flatMap { $0.soc > 0 ? "\($0.soc)" : nil } ?? "--", unit: "%", label: "电量", color: PolarisDeviceStyle.meterGroupTint)
                summaryTile(value: snap.flatMap { $0.totalVoltage > 0 ? String(format: "%.1f", $0.totalVoltage) : nil } ?? "--", unit: "V", label: "电压", color: Theme.brand)
                summaryTile(value: snap.flatMap { $0.dischargeCurrent > 0 ? String(format: "%.1f", $0.dischargeCurrent) : nil } ?? "--", unit: "A", label: "放电电流", color: AppleProColors.warning)
                summaryTile(value: snap.flatMap { $0.carModel.isEmpty ? nil : $0.carModel } ?? "--", unit: "", label: "车型", color: Theme.secondary)
            })
        case .meterBlueBabe:
            let t1 = blueBabeStore.table1
            return AnyView(HStack(spacing: 8) {
                summaryTile(value: t1?.meterSOC.map { String(format: "%.0f", $0) } ?? "--", unit: "%", label: "电量", color: PolarisDeviceStyle.meterGroupTint)
                summaryTile(value: t1?.totalVoltage.map { String(format: "%.1f", $0) } ?? "--", unit: "V", label: "电压", color: Theme.brand)
                summaryTile(value: t1?.totalCurrent.map { String(format: "%.1f", $0) } ?? "--", unit: "A", label: "电流", color: PolarisDeviceStyle.lampTint)
                summaryTile(value: t1?.batteryStatus ?? "--", unit: "", label: "状态", color: Theme.secondary)
            })
        case .meterDL:
            let snap = dlStore.snapshot
            return AnyView(HStack(spacing: 8) {
                summaryTile(value: snap?.soc.map { String(format: "%.0f", $0) } ?? "--", unit: "%", label: "电量", color: PolarisDeviceStyle.meterGroupTint)
                summaryTile(value: snap?.totalVoltage.map { String(format: "%.1f", $0) } ?? "--", unit: "V", label: "电压", color: Theme.brand)
                summaryTile(value: snap?.current.map { String(format: "%.1f", $0) } ?? "--", unit: "A", label: "电流", color: PolarisDeviceStyle.lampTint)
                summaryTile(value: snap?.statusText ?? "--", unit: "", label: "状态", color: Theme.secondary)
            })
        case .chargerBenfu:
            let rt = benfuChargerStore.realtime
            return AnyView(HStack(spacing: 8) {
                summaryTile(value: rt.map { String(format: "%.1f", $0.realtimeVoltage) } ?? "--", unit: "V", label: "输出电压", color: AppleProColors.charge)
                summaryTile(value: rt.map { String(format: "%.1f", $0.realtimeCurrent) } ?? "--", unit: "A", label: "输出电流", color: Theme.brand)
                summaryTile(value: rt.map { String(format: "%.0f", $0.realtimeVoltage * $0.realtimeCurrent) } ?? "--", unit: "W", label: "功率", color: AppleProColors.warning)
                summaryTile(value: rt?.statusText ?? "本富", unit: "", label: "状态", color: rt != nil ? AppleProColors.charge : Theme.secondary)
            })
        case .meterLuXing:
            let snap = luXingStore.snapshot
            return AnyView(HStack(spacing: 8) {
                summaryTile(value: snap?.soc.map { String(format: "%.0f", $0) } ?? "--", unit: "%", label: "电量", color: PolarisDeviceStyle.meterGroupTint)
                summaryTile(value: snap?.totalVoltage.map { String(format: "%.1f", $0) } ?? "--", unit: "V", label: "电压", color: Theme.brand)
                summaryTile(value: snap?.current.map { String(format: "%.1f", $0) } ?? "--", unit: "A", label: "电流", color: PolarisDeviceStyle.lampTint)
                summaryTile(value: snap?.power.map { String(format: "%.0f", $0) } ?? "--", unit: "W", label: "功率", color: AppleProColors.warning)
            })
        case .meterSuniu:
            let t1 = suniuStore.table1
            return AnyView(HStack(spacing: 8) {
                summaryTile(value: t1.map { String(format: "%.0f", $0.soc) } ?? "--", unit: "%", label: "电量", color: PolarisDeviceStyle.meterGroupTint)
                summaryTile(value: t1.map { String(format: "%.1f", $0.totalVoltage) } ?? "--", unit: "V", label: "电压", color: Theme.brand)
                summaryTile(value: t1.map { String(format: "%.1f", $0.totalCurrent) } ?? "--", unit: "A", label: "电流", color: PolarisDeviceStyle.lampTint)
                summaryTile(value: t1?.batteryStatus ?? "--", unit: "", label: "状态", color: Theme.secondary)
            })
        case .waterCooler:
            return AnyView(HStack(spacing: 8) {
                summaryTile(
                    value: waterCoolerStore.temperatureC.map { String(format: "%.1f", $0) } ?? "--",
                    unit: "℃",
                    label: "温度",
                    color: PolarisDeviceStyle.waterCoolerTint
                )
                summaryTile(
                    value: waterCoolerStore.outputPercent.map(String.init) ?? "--",
                    unit: "%",
                    label: "输出",
                    color: AppleProColors.charge
                )
                summaryTile(
                    value: waterCoolerStore.averageRPM.map(String.init) ?? "--",
                    unit: "RPM",
                    label: "平均转速",
                    color: Theme.brand
                )
                summaryTile(
                    value: waterCoolerStore.currentMode?.shortTitle ?? waterCoolerStore.runningStatusText,
                    unit: "",
                    label: "模式",
                    color: AppleProColors.warning
                )
            })
        }
    }

    private func fmt1(_ value: Double?) -> String {
        guard let value else { return "--" }
        return String(format: "%.1f", value)
    }

    /// 点睛表盘样式 ID → 主题名（对齐 DianjingDetailView.styleGroups 分组）
    private func dianjingThemeTitle(_ style: String) -> String {
        let table = ["A01": "样式1", "A02": "样式2", "A03": "样式3", "A04": "样式4",
                     "B01": "单体电压", "B02": "电池信息", "B03": "电池健康",
                     "C01": "里程", "D01": "温度", "E01": "胎压"]
        let id = style.uppercased()
        for (key, title) in table where id.contains(key) { return title }
        return ""
    }

    /// 列表记忆格点击：已连接石栏设备时直接下发移动，不进详情页；
    /// 参数未读时先读参数再动；未连接则不动（点击卡片本体才扫描/进详情）
    private func triggerHeadlightMemory(_ percent: Int) {
        guard ble.isConnected(.shilanLight) else { return }
        if !headlightStore.paramsLoaded {
            headlightStore.attach(ble, handlerKey: "headlight")
            headlightStore.loadParams()
            // 参数读到后自动走到记忆位（loadParams 成功后由详情/列表共用 store 触发）
            Task {
                for _ in 0..<10 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    if headlightStore.paramsLoaded {
                        headlightStore.moveTo(percent: Double(percent))
                        return
                    }
                }
            }
            return
        }
        headlightStore.moveTo(percent: Double(percent))
    }

    private func summaryTile(value: String, unit: String, label: String, color: Color) -> some View {
        VStack(spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .scaledFont(16, weight: .bold, design: .rounded)
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if !unit.isEmpty {
                    Text(unit)
                        .scaledFont(11, weight: .semibold)
                        .foregroundStyle(Theme.secondary)
                }
            }
            Text(label)
                .scaledFont(11)
                .foregroundStyle(Theme.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 交互

    private func requestScan(filter: DeviceKind?, autoConnectName: String? = nil,
                             meterGroupOnly: Bool = false, controllerOnly: Bool = false) {
        scanFilter = filter
        scanAutoConnectName = autoConnectName
        scanMeterGroupOnly = meterGroupOnly
        scanControllerOnly = controllerOnly
        showScan = true
    }

    /// 设备设置：云盒绑定 + 记忆管理（按类型忘记）+ 自动回连开关 + 扫描筛选说明
    private var connectionMemoryCard: some View {
        let saved = DeviceBLEManager.savedConnections()
        #if POLARIS_FULL_RUNTIME
        let controllerName = PolarisInstrumentSession.savedControllerName(from: controllerMemory)
        #else
        let controllerName: String? = nil
        #endif
        return AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("连接记忆")
                    .scaledFont(14, weight: .bold)
                    .foregroundStyle(Theme.label)
                if saved.isEmpty && controllerName == nil {
                    Text("暂无记忆。连接过设备后会按类型记住，后续靠近车机自动回连。")
                        .scaledFont(12)
                        .foregroundStyle(Theme.secondary)
                }
                ForEach(DeviceKind.allCases) { kind in
                    if let entry = saved[kind] {
                        let status: (String, Color)? = {
                            if ble.isConnected(kind) { return ("使用中", AppleProColors.charge) }
                            if ble.isWatching(kind) { return ("等待靠近", Theme.brand) }
                            if ble.isManuallyPaused(kind) { return ("已暂停", Theme.secondary) }
                            return nil
                        }()
                        memoryRow(title: kind.title, name: entry.name, icon: kind.icon,
                                  color: kind.accent, status: status) {
                            ble.removeSavedConnection(kind: kind)
                        }
                    }
                }
                #if POLARIS_FULL_RUNTIME
                if let controllerName {
                    TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                        let connected = instrumentRuntime.session?.controllerConnected == true
                        let status: (String, Color)? = connected
                            ? ("使用中", AppleProColors.charge)
                            : (DeviceBLEManager.autoReconnectEnabled ? ("等待靠近", Theme.brand) : nil)
                        memoryRow(title: "控制器", name: controllerName, icon: DeviceKind.controllerIcon,
                                  color: Theme.brand, status: status) {
                            instrumentRuntime.forgetControllerConnection()
                        }
                    }
                }
                #endif
            }
        }
    }

    private func memoryRow(title: String, name: String, icon: String, color: Color,
                           status: (String, Color)?, onForget: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(Theme.label)
                Text(name)
                    .scaledFont(11, design: .monospaced)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let status { StatusPill(text: status.0, color: status.1, pulsing: false) }
            Button(action: onForget) {
                Text("忘记")
                    .scaledFont(12, weight: .bold)
                    .foregroundStyle(AppleProColors.danger)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(AppleProColors.danger.opacity(0.10), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.93, brightness: 0))
            .accessibilityLabel("忘记" + title)
        }
        .padding(.vertical, 3)
    }

    private var deviceSettingsSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    polarisCloudBoxCard

                    // 自动回连开关
                    AppleCard(padding: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("靠近自动回连")
                                    .scaledFont(14, weight: .bold)
                                    .foregroundStyle(Theme.label)
                                Text("自动守候连接记忆里的全部设备，离开后再靠近车机即可秒连（省电无后台轮询）")
                                    .scaledFont(11)
                                    .foregroundStyle(Theme.secondary)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { DeviceBLEManager.autoReconnectEnabled },
                                set: { ble.setAutoReconnectEnabled($0) }
                            ))
                            .labelsHidden()
                            .tint(BentoTokens.accentFill)
                        }
                    }

                    connectionMemoryCard

                    // 扫描筛选说明
                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("按类型扫描")
                                .scaledFont(14, weight: .bold)
                                .foregroundStyle(Theme.label)
                            Text("点某类设备卡片只扫描该类型；点右上角「扫描设备」扫全部类型，扫描页内也可随时切换类型筛选。")
                                .scaledFont(12)
                                .foregroundStyle(Theme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("设备设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showDeviceSettings = false }
                }
            }
        }
    }

    /// 绑定 Polaris 智能云盒。开关打开后露出设备号，输入框暂不可用。
    private var polarisCloudBoxCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("绑定 POLARIS 智能云盒")
                            .scaledFont(14, weight: .bold)
                            .foregroundStyle(Theme.label)
                        Text("已连接的设备将支持 4G 远程数据监测以及调试")
                            .scaledFont(11)
                            .foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: $polarisCloudBoxEnabled)
                        .labelsHidden()
                        .tint(BentoTokens.accentFill)
                }

                if polarisCloudBoxEnabled {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("设备号")
                            .scaledFont(12, weight: .semibold)
                            .foregroundStyle(Theme.secondary)
                        TextField("请输入设备号", text: $polarisCloudBoxDeviceNo)
                            .scaledFont(14, design: .monospaced)
                            .foregroundStyle(Theme.label)
                            .padding(.horizontal, 12)
                            .frame(height: 40)
                            .background(
                                Theme.surfaceAlt,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .disabled(true)
                        Text("设备号录入即将开放")
                            .scaledFont(11)
                            .foregroundStyle(Theme.tertiary)
                    }
                    .transition(Motion.gatedTransition(.opacity.combined(with: .move(edge: .top))))
                }
            }
            .animation(Motion.gated(.easeInOut(duration: 0.2)), value: polarisCloudBoxEnabled)
        }
    }

    private var bleLogSheet: some View {
        NavigationStack {
            ScrollView {
                if ble.logs.isEmpty {
                    Text("暂无通信记录")
                        .font(Theme.footnote)
                        .foregroundStyle(Theme.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Theme.page)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            UIPasteboard.general.string = ble.logs.joined(separator: "\n")
                        } label: {
                            Label("复制全部日志", systemImage: "doc.on.doc")
                                .scaledFont(13, weight: .semibold)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .padding(.bottom, 4)

                        ForEach(ble.logs.indices, id: \.self) { index in
                            Text(ble.logs[index])
                                .scaledFont(11, design: .monospaced)
                                .foregroundStyle(Theme.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(Theme.page)
                }
            }
            .background(Theme.groupedBackground)
            .navigationTitle("蓝牙日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("清空") { ble.clearLogs() }
                        .disabled(ble.logs.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showBLELogs = false } }
            }
        }
    }

    @ViewBuilder
    private func detailView(for kind: DeviceKind) -> some View {
        switch kind {
        // 保护板与两类计量模块共用同一个「保护板详情页」（见 BatteryPanelData.swift），
        // 计量专属参数/操作收在该页右上角「更多」里
        case .bms: BMSDetailView(source: .bms)
        case .shilanLight: HeadlightDetailView(store: headlightStore)
        case .charger: ChargerDetailView(store: chargerStore)
        case .chargerBenfu: BenfuChargerDetailView(store: benfuChargerStore)
        case .dianjingMeter: DianjingDetailView(store: dianjingStore)
        case .lamp: LampDetailView(store: lampStore)
        case .dashcam: DashcamDetailView(store: dashcamStore)
        case .waterCooler: WaterCoolerDetailView(store: waterCoolerStore)
        case .meterZX: BMSDetailView(source: .zxMeter)
        case .meterBlueBabe: BMSDetailView(source: .blueBabe)
        case .meterDL: BMSDetailView(source: .dlMeter)
        case .meterLuXing: BMSDetailView(source: .luxingMeter)
        case .meterSuniu: BMSDetailView(source: .suniuMeter)
        }
    }
}
