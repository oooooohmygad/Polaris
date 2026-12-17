import SwiftUI
#if POLARIS_FULL_RUNTIME
import PolarisInstrumentRuntime
#endif

// MARK: - 通用小件

// StatusPill 用 Core/Design/AppleUI.swift 的版本（支持 pulsing 呼吸动画）。

struct MetricTile: View {
    let title: String
    let value: String
    let unit: String
    var accent: Color = Theme.brand

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(Theme.caption)
                .foregroundStyle(Theme.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .scaledFont(21, weight: .semibold, design: .rounded)
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(unit)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous))
    }
}

/// 彩色圆形图标底座（充电卡 / 峰值压差卡等行卡用；AppleUI.IconBadge 是圆角矩形底，勿混用）
struct CircleIconBadge: View {
    let icon: String
    let color: Color
    var size: CGFloat = 42

    var body: some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.14))
            Image(systemName: icon)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(color)
        }
        .frame(width: size, height: size)
    }
}

/// 状态磁贴（诊断弹窗「状态信息」网格用）：图标+标题一行，数值带状态色
struct StatusTile: View {
    let icon: String
    let title: String
    let value: String
    var valueColor: Color = Theme.label

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(valueColor.opacity(0.85))
                Text(title)
                    .scaledFont(12, weight: .medium)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
            Text(value)
                .scaledFont(15, weight: .semibold, design: .rounded)
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// 连接状态横幅（诊断弹窗顶部）：圆形图标底座 + 设备名，占满整行
struct ConnectionBannerTile: View {
    let connected: Bool
    let deviceName: String

    var body: some View {
        let tint: Color = connected ? AppleProColors.charge : Theme.secondary
        return HStack(spacing: 10) {
            CircleIconBadge(icon: connected ? "antenna.rtl.fill" : "antenna.rtl.slash", color: tint, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(connected ? "已连接" : "未连接")
                    .scaledFont(14, weight: .semibold)
                    .foregroundStyle(connected ? tint : Theme.secondary)
                Text(deviceName.isEmpty ? "--" : deviceName)
                    .scaledFont(12, weight: .medium, design: .monospaced)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
        .padding(11)
        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// 带图标的指标卡：
/// 标题行 = 15pt 图标 + 12pt 标题；数值 19pt 加粗，单位同色小字。
struct MetricCard: View {
    let icon: String
    let iconColor: Color
    let title: String
    let value: String
    let unit: String
    var valueColor: Color = Theme.label

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(iconColor)
                Text(title)
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .scaledFont(19, weight: .bold, design: .rounded)
                    .foregroundStyle(valueColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(unit)
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(valueColor.opacity(0.7))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .appleProCardSurface(radius: Theme.buttonRadius)
    }
}

struct LogPanel: View {
    let title: String
    let logs: [String]

    var body: some View {
        AppleCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(title)
                        .font(Theme.headline)
                        .foregroundStyle(Theme.label)
                    Spacer()
                    if !logs.isEmpty {
                        Text("\(logs.count) 条")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.tertiary)
                    }
                }
                if logs.isEmpty {
                    Text("暂无通信记录")
                        .font(Theme.footnote)
                        .foregroundStyle(Theme.tertiary)
                        .frame(height: 44)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(logs.indices, id: \.self) { index in
                                Text(logs[index])
                                    .scaledFont(11, design: .monospaced)
                                    .foregroundStyle(Theme.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .frame(maxHeight: 130)
                }
            }
        }
    }
}

// MARK: - 蓝牙列表 / 连接弹窗

/// 扫描筛选：把 zx / 蓝宝两个计量模块合并成一个「计量模块」入口
private enum DeviceScanFilter: Hashable {
    case all
    case kind(DeviceKind)
    case meterGroup
    case controller
}

struct DeviceScanSheet: View {
    @EnvironmentObject private var ble: DeviceBLEManager
    #if POLARIS_FULL_RUNTIME
    @EnvironmentObject private var instrumentRuntime: SharedInstrumentDeviceRuntime
    #endif
    /// 发现列表走 manager 的独立小对象（BLEDiscoveryStore）：RSSI 风暴只重算本 sheet，
    /// 不再连累常驻的设备页/详情页；ble 仍提供 isScanning/lastError/连接操作
    @ObservedObject private var discovery = DeviceBLEManager.shared.discovery
    @Environment(\.dismiss) private var dismiss
    let filter: DeviceKind?
    let onConnected: (BLEDevice) -> Void
    /// 有记忆名称时：扫到同名设备直接连接，不再等手动点击
    var autoConnectName: String? = nil
    /// 只筛计量模块：从设备页单条「计量模块」入口进入时打开
    var meterGroupOnly: Bool = false
    var controllerOnly: Bool = false
    /// Optional full-runtime handoff; the original scanner remains unchanged for other devices.
    var onOpenCompatibleBattery: (() -> Void)? = nil
    var onOpenController: (() -> Void)? = nil

    @State private var scanReady = false
    @State private var controllerScanActive = false
    @State private var controllerRefreshID = UUID()
    @State private var handingOff = false
    @State private var activeFilter: DeviceScanFilter = .all
    /// 正在连接的设备：按钮转 spinner、其余行禁点，避免「点了没反应」的卡顿感
    @State private var connectingID: UUID?
    /// 记忆设备自动连接只触发一次；失败后放开，允许手动点击重试
    @State private var autoConnectDone = false
    @State private var selectedChargerBrand: ChargerBrand = {
        if let raw = UserDefaults.standard.string(forKey: "device.charger.selectedBrand"),
           let saved = ChargerBrand(rawValue: raw) {
            return saved
        }
        return .ant
    }()

    /// 常见手机/穿戴/杂设备关键词：扫描列表不显示（大小写不敏感）
    private static let junkKeywords: [String] = [
        "iphone", "ipad", "macbook", "imac", "airpod", "android", "galaxy",
        "xiaomi", "redmi", "honor", "huawei", "oppo", "vivo", "oneplus",
        "realme", "pixel", "sm-g", "sm-a", "watch", "buds", "band",
        "手环", "手机", "耳机", "平板", "电视", "音箱",
    ]

    private var visibleDevices: [BLEDevice] {
        let base = discovery.devices.filter { device in
            // 无名设备 + 手机/穿戴等杂设备全部隐藏
            guard !device.name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
            let lower = device.name.lowercased()
            return !Self.junkKeywords.contains { lower.contains($0) }
        }
        if let allowedKinds {
            return base.filter { allowedKinds.contains($0.kind) }
        }
        return base
    }

    /// 当前筛选覆盖的类型；nil 表示全部
    private var allowedKinds: Set<DeviceKind>? {
        switch activeFilter {
        case .all: return nil
        case .kind(let kind): return [kind]
        case .meterGroup: return [.meterZX, .meterBlueBabe, .meterDL]
        case .controller: return []
        }
    }

    /// 记忆名称命中：优先精确匹配，其次包含关系（广播名有时带后缀）
    private var rememberedMatch: BLEDevice? {
        guard let name = autoConnectName else { return nil }
        let remembered = name.trimmingCharacters(in: .whitespaces)
        guard remembered.count >= 3 else { return nil }
        // Huangjin's unnamed FF04 advertisements can share the same display name.
        // Never auto-select a different pack by a common name or prefix.
        if allowedKinds?.contains(.bms) != false,
           let saved = DeviceBLEManager.savedConnections()[.bms],
           saved.name == remembered, BMSBrand.detect(name: remembered) == .huangjin {
            return discovery.devices.first { $0.id == saved.id && $0.kind == .bms && $0.bmsBrand == .huangjin }
        }
        return discovery.devices.first { device in
            let advertised = device.name.trimmingCharacters(in: .whitespaces)
            guard !advertised.isEmpty else { return false }
            if let allowedKinds, !allowedKinds.contains(device.kind) { return false }
            // 精确优先；广播名带后缀时接受前缀包含，短名不猜，避免连错设备
            return remembered == advertised
                || advertised.hasPrefix(remembered)
                || (advertised.count >= 3 && remembered.hasPrefix(advertised))
        }
    }

    private func tryRememberedConnect() {
        guard scanReady, !handingOff, !autoConnectDone, connectingID == nil,
              let device = rememberedMatch else { return }
        autoConnectDone = true
        connectingID = device.id
        Task {
            do {
                try await ble.connect(device)
                onConnected(device)
                dismiss()
            } catch {
                ble.log("记忆设备重连失败：\(error.localizedDescription)")
                // Huangjin first-read failure requires a deliberate manual retry.
                if device.bmsBrand != .huangjin { autoConnectDone = false }
            }
            connectingID = nil
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    scanStatusBar
                    if activeFilter != .controller, let error = ble.lastError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(Theme.footnote)
                            .foregroundStyle(AppleProColors.danger)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(AppleProColors.danger.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    filterChips
                    if activeFilter == .controller {
                        PolarisControllerProtocolEntry(disabled: handingOff, onSelect: handoffController)
                        controllerScanPanel
                    } else {
                    compatibleBatteryEntry
                    controllerEntry
                    chargerBrandBar

                    if visibleDevices.isEmpty {
                        rememberedHint
                        if !showsConnectableUnknownDevices {
                            emptyState
                        }
                    } else {
                        VStack(spacing: 10) {
                            ForEach(Array(visibleDevices.enumerated()), id: \.element.id) { index, device in
                                deviceCard(device)
                                    .staggerIn(min(index, 6))
                            }
                        }
                    }

                    unknownDevicesSection
                    }
                }
                .padding(.horizontal, Theme.page)
                .padding(.top, 6)
                .padding(.bottom, 28)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("连接设备")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") {
                        ble.stopScan()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if activeFilter == .controller {
                            controllerRefreshID = UUID()
                        } else {
                            ble.startScan()
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(handingOff || connectingID != nil)
                    .accessibilityLabel("重新扫描")
                }
            }
            .task {
                if controllerOnly && onOpenController != nil {
                    selectFilter(.controller)
                } else {
                    activeFilter = meterGroupOnly ? .meterGroup : (filter.map(DeviceScanFilter.kind) ?? .all)
                    scanReady = true
                    ble.startScan()
                    tryRememberedConnect()
                }
            }
            .onChange(of: discovery.devices) { _, _ in tryRememberedConnect() }
            .onDisappear {
                scanReady = false
                ble.stopScan()
                #if POLARIS_FULL_RUNTIME
                instrumentRuntime.session?.stopControllerDiscovery()
                #endif
            }
        }
    }

    /// Keep protocol-specific discovery separate. Never scan with both runtimes from this sheet.
    @ViewBuilder
    private var compatibleBatteryEntry: some View {
        if let onOpenCompatibleBattery,
           allowedKinds == nil || allowedKinds?.contains(.bms) == true
               || allowedKinds?.contains(where: { DeviceKind.meterKinds.contains($0) }) == true {
            PolarisCompatibleBatteryScanEntry(disabled: connectingID != nil || handingOff) {
                guard connectingID == nil, !handingOff else { return }
                handingOff = true
                ble.stopScan()
                onOpenCompatibleBattery()
            }
        }
    }

    private func handoffController() {
        guard let onOpenController, connectingID == nil, !handingOff else { return }
        handingOff = true
        scanReady = false
        controllerScanActive = false
        ble.stopScan()
        #if POLARIS_FULL_RUNTIME
        instrumentRuntime.session?.stopControllerDiscovery()
        #endif
        onOpenController()
    }

    private func selectFilter(_ item: DeviceScanFilter) {
        guard connectingID == nil, !handingOff, activeFilter != item else { return }
        if item == .controller {
            scanReady = false
            controllerScanActive = false
            ble.stopScan()
        } else if activeFilter == .controller {
            controllerScanActive = false
            #if POLARIS_FULL_RUNTIME
            instrumentRuntime.session?.stopControllerDiscovery()
            #endif
            scanReady = true
            ble.startScan()
        }
        withAnimation(Motion.gated(.easeOut(duration: 0.18))) { activeFilter = item }
    }

    @ViewBuilder
    private var controllerScanPanel: some View {
        #if POLARIS_FULL_RUNTIME
        PolarisControllerDiscoveryPanel(scanning: $controllerScanActive, refreshID: controllerRefreshID,
            onSelected: { dismiss() }, emptyContent: { emptyState })
        #else
        EmptyView()
        #endif
    }

    private var controllerEntry: some View {
        PolarisControllerScanEntry(visible: onOpenController != nil && allowedKinds == nil,
            disabled: connectingID != nil || handingOff,
            onSelect: { selectFilter(.controller) })
    }

    // MARK: 扫描状态条

    private var scanIsActive: Bool { activeFilter == .controller ? controllerScanActive : ble.isScanning }

    private var scanStatusBar: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(scanIsActive ? Theme.brand.opacity(0.14) : Theme.surfaceAlt)
                if scanIsActive {
                    ProgressView()
                        .tint(Theme.brand)
                } else {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                }
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 1) {
                Text(scanIsActive ? "正在搜索附近设备" : "扫描已暂停")
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(scanIsActive ? Theme.brand : Theme.secondary)
                Text(scanIsActive
                     ? "约 15 秒后自动停止，可随时手动重扫"
                     : "点右上角重新扫描")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
            }

            Spacer(minLength: 8)

            if !visibleDevices.isEmpty {
                Text("\(visibleDevices.count) 台")
                    .scaledFont(12, weight: .bold, design: .rounded)
                    .foregroundStyle(Theme.brand)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.brand.opacity(0.10), in: Capsule())
            }
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: 分类过滤 chips

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(.all, title: "全部", icon: "circle.grid.2x2.fill", tint: Theme.brand)
                // 记录仪走 WiFi 直连不进蓝牙扫描，只列 scannableKinds；
                // zx / 蓝宝两个计量模块合并成一个入口
                ForEach(DeviceKind.scannableKinds.filter { !DeviceKind.meterKinds.contains($0) }) { kind in
                    filterChip(.kind(kind), title: kind.shortTitle, icon: kind.icon, tint: kind.accent)
                }
                filterChip(.meterGroup, title: "计量模块", icon: PolarisDeviceIconCatalog.meterGroup, tint: PolarisDeviceStyle.meterGroupTint)
                if onOpenController != nil {
                    filterChip(.controller, title: "控制器", icon: DeviceKind.controllerIcon, tint: PolarisDeviceStyle.controllerTint)
                        .disabled(connectingID != nil || handingOff)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func filterChip(_ item: DeviceScanFilter, title: String, icon: String, tint: Color) -> some View {
        let selected = activeFilter == item
        return Button {
            selectFilter(item)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .scaledFont(13, weight: selected ? .semibold : .regular)
            }
            .foregroundStyle(selected ? AppleProColors.onAction : Theme.label)
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(selected ? tint : Theme.surface, in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: 设备卡

    /// 灯具扫到后标题用产品目录名，和速调试列表一样。
    private func scanTitle(_ device: BLEDevice) -> String {
        if device.kind == .lamp, let product = LampCatalog.productName(for: device.name), !product.isEmpty {
            return product
        }
        return device.displayName
    }

    /// 已经用产品名当标题时，蓝牙名放到副标题。
    private func scanBleName(_ device: BLEDevice) -> String? {
        guard device.kind == .lamp,
              let product = LampCatalog.productName(for: device.name),
              !product.isEmpty, product != device.name else { return nil }
        return device.name
    }

    private func deviceCard(_ device: BLEDevice) -> some View {
        let isConnecting = connectingID == device.id
        let accent = device.kind.accent
        return HStack(spacing: 12) {
            // 类别徽标：与设备页卡片共用同一套 POLARIS 极光蓝徽章
            PolarisDeviceBadge(symbol: device.kind.icon, tint: accent, size: 42, iconSize: 18, cornerRadius: 12)

            VStack(alignment: .leading, spacing: 4) {
                Text(scanTitle(device))
                    .font(Theme.headline)
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(device.kind.title)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(accent.opacity(0.12), in: Capsule())
                    if let bleName = scanBleName(device) {
                        Text(bleName)
                            .lineLimit(1)
                    }
                    if isConnecting {
                        Label("连接中…", systemImage: "circle.dotted")
                    } else {
                        signalMeter(rssi: device.rssi)
                    }
                }
                .scaledFont(11, weight: .semibold)
                .foregroundStyle(isConnecting ? accent : Theme.secondary)
            }

            Spacer(minLength: 6)

            Menu {
                ForEach(DeviceKind.allCases) { kind in
                    Button {
                        ble.setKind(kind, for: device.id)
                    } label: {
                        Label("按\(kind.shortTitle)打开", systemImage: kind.icon)
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 18))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("按类型打开")
            .accessibilityValue("当前类型：\(device.kind.title)")
            .opacity(isConnecting ? 0.35 : 1)

            Button {
                guard connectingID == nil else { return }
                var target = device
                if target.kind == .charger, target.chargerBrand == nil {
                    target.chargerBrand = selectedChargerBrand
                }
                if target.kind == .charger, let brand = target.chargerBrand {
                    UserDefaults.standard.set(brand.rawValue, forKey: "device.charger.selectedBrand")
                }
                connectingID = target.id
                Task {
                    do {
                        try await ble.connect(target)
                        onConnected(target)
                        dismiss()
                    } catch {
                        ble.log("连接失败：\(error.localizedDescription)")
                    }
                    connectingID = nil
                }
            } label: {
                if isConnecting {
                    ProgressView()
                        .frame(width: 44, height: 44)
                } else {
                    Text("连接")
                        .scaledFont(13, weight: .semibold)
                        .foregroundStyle(AppleProColors.onAction)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 7)
                        .background(
                            Capsule().fill(
                                LinearGradient(
                                    colors: [accent, accent.opacity(0.75)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing
                                )
                            )
                        )
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(PressableStyle(scale: 0.94, brightness: 0))
            .disabled(connectingID != nil && !isConnecting)
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .opacity(connectingID == nil || isConnecting ? 1 : 0.45)
    }

    // MARK: 信号强度（3 格，按 RSSI 分档着色）

    @ViewBuilder
    private func signalMeter(rssi: Int) -> some View {
        let bars = rssi >= -63 ? 3 : (rssi >= -76 ? 2 : 1)
        let tint: Color = bars == 3 ? AppleProColors.charge : (bars == 2 ? AppleProColors.warning : AppleProColors.danger)
        HStack(spacing: 4) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint.opacity(0.8))
            HStack(alignment: .bottom, spacing: 1.5) {
                ForEach(0..<3, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(index < bars ? tint : Theme.separator.opacity(0.5))
                        .frame(width: 3, height: CGFloat(4 + index * 3))
                }
            }
            Text("\(rssi)")
                .scaledFont(11, weight: .semibold, design: .monospaced)
                .foregroundStyle(Theme.tertiary)
        }
    }

    // MARK: 空态

    // MARK: 记忆提示

    /// 扫描不到设备 ≠ 没记忆：设备没上电/不在信号范围时，
    /// 把连接记忆亮出来，明确告诉用户「记忆还在，设备到了就能自动连」。
    private var rememberedHint: some View {
        let saved = DeviceBLEManager.savedConnections()
        let names = DeviceKind.scannableKinds.compactMap { kind -> String? in
            guard let entry = saved[kind], !entry.name.isEmpty else { return nil }
            if let allowedKinds, !allowedKinds.contains(kind) { return nil }
            return entry.name
        }
        return Group {
            if !names.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.brand)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("上次连接：\(names.joined(separator: "、"))")
                            .scaledFont(13, weight: .semibold)
                            .foregroundStyle(Theme.label)
                        Text("记忆已保留，设备上电进入范围后扫到即连")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(Theme.brand.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    // MARK: 充电器品牌选择条

    @ViewBuilder
    private var chargerBrandBar: some View {
        if activeFilter == .kind(.charger) {
            VStack(alignment: .leading, spacing: 8) {
                Text("充电器协议品牌")
                    .scaledFont(12.5, weight: .semibold)
                    .foregroundStyle(Theme.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(ChargerBrand.allCases) { brand in
                            let selected = selectedChargerBrand == brand
                            Button {
                                selectedChargerBrand = brand
                                UserDefaults.standard.set(brand.rawValue, forKey: "device.charger.selectedBrand")
                            } label: {
                                Text(brand.shortTitle)
                                    .scaledFont(12, weight: selected ? .semibold : .regular)
                                    .foregroundStyle(selected ? AppleProColors.onAction : Theme.label)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(selected ? PolarisDeviceStyle.chargerTint : Theme.surfaceAlt, in: Capsule())
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
                Text(selectedChargerBrand.protocolSummary)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private var showsConnectableUnknownDevices: Bool {
        (activeFilter == .kind(.waterCooler) || activeFilter == .kind(.charger)) && !discovery.unrecognized.isEmpty
    }

    // MARK: 其他蓝牙设备（未识别）

    /// 改过名 / 白名单外的广播设备：
    /// - 「全部」筛选下只展示，防止误连；
    /// - 「水冷」与「充电器」筛选下允许直接点选连接（水冷用于全特征抓包导日志，充电器按当前选中品牌连接）。
    @ViewBuilder
    private var unknownDevicesSection: some View {
        let canConnectAsWaterCooler = activeFilter == .kind(.waterCooler)
        let canConnectAsCharger = activeFilter == .kind(.charger)
        if (activeFilter == .all || canConnectAsWaterCooler || canConnectAsCharger) && !discovery.unrecognized.isEmpty {
            // 落库时已按 RSSI 排好并截尾 30 台，这里直接用
            let items = discovery.unrecognized
            VStack(alignment: .leading, spacing: 10) {
                Text(canConnectAsWaterCooler
                     ? "附近蓝牙设备（点选你的水冷连接，\(items.count)）"
                     : (canConnectAsCharger ? "附近蓝牙设备（按 \(selectedChargerBrand.shortTitle) 连接，\(items.count)）" : "其他蓝牙设备（\(items.count)）"))
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(Theme.secondary)
                VStack(spacing: 8) {
                    ForEach(items) { item in
                        let isConnecting = connectingID == item.id
                        HStack(spacing: 10) {
                            Image(systemName: canConnectAsWaterCooler ? "drop.fill" : (canConnectAsCharger ? "powerplug.fill" : "questionmark.circle"))
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(canConnectAsWaterCooler ? PolarisDeviceStyle.waterCoolerTint : (canConnectAsCharger ? PolarisDeviceStyle.chargerTint : Theme.tertiary))
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .scaledFont(14, weight: .medium)
                                    .foregroundStyle(Theme.label)
                                    .lineLimit(1)
                                Text("\(item.rssi) dBm")
                                    .scaledFont(11, weight: .semibold, design: .rounded)
                                    .foregroundStyle(Theme.tertiary)
                            }
                            Spacer(minLength: 4)
                            if canConnectAsWaterCooler || canConnectAsCharger {
                                Button {
                                    guard connectingID == nil else { return }
                                    let target = BLEDevice(
                                        id: item.id,
                                        name: item.name,
                                        rssi: item.rssi,
                                        kind: canConnectAsWaterCooler ? .waterCooler : .charger,
                                        chargerBrand: canConnectAsCharger ? selectedChargerBrand : nil
                                    )
                                    if canConnectAsCharger {
                                        UserDefaults.standard.set(selectedChargerBrand.rawValue, forKey: "device.charger.selectedBrand")
                                    }
                                    connectingID = target.id
                                    Task {
                                        do {
                                            try await ble.connect(target)
                                            onConnected(target)
                                            dismiss()
                                        } catch {
                                            ble.log("连接失败：\(error.localizedDescription)")
                                        }
                                        connectingID = nil
                                    }
                                } label: {
                                    if isConnecting {
                                        ProgressView().frame(width: 44, height: 44)
                                    } else {
                                        Text("连接")
                                            .scaledFont(12.5, weight: .semibold)
                                            .foregroundStyle(AppleProColors.onAction)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(
                                                Capsule().fill(canConnectAsWaterCooler ? PolarisDeviceStyle.waterCoolerTint : PolarisDeviceStyle.chargerTint)
                                            )
                                            .frame(minHeight: 44)
                                            .contentShape(Rectangle())
                                    }
                                }
                                .buttonStyle(PressableStyle(scale: 0.94, brightness: 0))
                                .disabled(connectingID != nil && !isConnecting)
                            }
                        }
                    }
                }
                Text(canConnectAsWaterCooler
                     ? "选中你的水冷蓝牙设备连接后，Polaris 会自动记录广播、全 GATT 服务/特征与实时原始报文，在详情页可一键导出日志。"
                     : (canConnectAsCharger
                        ? "若你的充电器改过名或不在默认白名单，先在上方选好协议品牌，再直接点右侧连接即可。"
                        : "这些设备不在识别规则里（可能改过名），暂不可连接。把名字反馈给开发者即可加入识别。"))
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Theme.brand.opacity(0.16), Theme.brand.opacity(0.05)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: scanIsActive ? "iphone.radiowaves.left.and.right" : "bluetooth.slash")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Theme.brand)
            }
            .frame(width: 72, height: 72)

            VStack(spacing: 5) {
                Text(scanIsActive ? "正在搜索附近的车辆设备…" : "没有发现设备")
                    .scaledFont(14, weight: .semibold)
                    .foregroundStyle(Theme.label)
                Text(scanIsActive
                     ? "请确认设备已上电并在附近，首次搜索可能需要几秒"
                     : "点右上角重新扫描，或确认设备已上电")
                    .font(Theme.footnote)
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 52)
        .padding(.horizontal, 20)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
