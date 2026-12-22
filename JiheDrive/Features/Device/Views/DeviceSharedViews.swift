import SwiftUI
import Combine

// MARK: - 通用小件

extension View {
    func deviceDetailActions<Actions: View>(
        isVisible: Bool = true,
        @ViewBuilder _ actions: @escaping () -> Actions
    ) -> some View {
        toolbar {
            if isVisible {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        actions()
                    } label: {
                        Label("设备操作", systemImage: "ellipsis.circle")
                            .labelStyle(.iconOnly)
                    }
                    .menuOrder(.fixed)
                    .accessibilityLabel("设备操作")
                }
            }
        }
    }
}

struct DevicePollingAction: View {
    let isPolling: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(
                isPolling ? "暂停刷新" : "恢复刷新",
                systemImage: isPolling ? "pause.circle" : "play.circle"
            )
        }
    }
}

// StatusPill 用 Core/Design/AppleUI.swift 的版本（支持 pulsing 呼吸动画）。

struct DeviceCommunicationLogSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    let logs: [String]

    var body: some View {
        NavigationStack {
            Group {
                if logs.isEmpty {
                    ContentUnavailableView("暂无通信记录", systemImage: "doc.text.magnifyingglass")
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(logs.indices, id: \.self) { index in
                                Text(logs[index])
                                    .font(.system(size: 11, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Theme.page)
                    }
                }
            }
            .background(Theme.groupedBackground)
            .navigationTitle("通信日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(copied ? "已复制" : "复制") {
                        UIPasteboard.general.string = logs.joined(separator: "\n")
                        copied = true
                    }
                    .disabled(logs.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onChange(of: logs) { _, _ in copied = false }
        }
    }
}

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
                    .font(.system(size: 21, weight: .semibold, design: .rounded))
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
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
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
        let tint: Color = connected ? Theme.green : Theme.secondary
        return HStack(spacing: 10) {
            CircleIconBadge(icon: connected ? "antenna.rtl.fill" : "antenna.rtl.slash", color: tint, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(connected ? "已连接" : "未连接")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(connected ? tint : Theme.secondary)
                Text(deviceName.isEmpty ? "--" : deviceName)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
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
struct BatteryOverviewCard: View {
    let soc: Double?
    let status: String
    let capacity: String?
    let specification: String
    let specificationUnit: String?
    let tint: Color

    var body: some View {
        AppleCard(padding: 0) {
            VStack(spacing: 0) {
                ZStack {
                    Circle().stroke(Theme.surfaceAlt, lineWidth: 12)
                    Circle()
                        .trim(from: 0, to: CGFloat(min(1, max(0, (soc ?? 0) / 100))))
                        .stroke(tint, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeInOut(duration: 0.45), value: soc)

                    VStack(spacing: 6) {
                        if let soc {
                            HStack(alignment: .firstTextBaseline, spacing: 2) {
                                Text("\(Int(soc))")
                                    .font(.system(size: 46, weight: .bold, design: .rounded))
                                Text("%")
                                    .font(.system(size: 22, weight: .bold))
                            }
                            .foregroundStyle(Theme.label)
                        } else {
                            Text("--")
                                .font(.system(size: 44, weight: .bold, design: .rounded))
                                .foregroundStyle(Theme.label)
                        }
                        Text(status)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.secondary)
                    }
                }
                .frame(width: 180, height: 180)
                .padding(.vertical, 22)

                Divider().opacity(0.6)
                HStack(spacing: 0) {
                    infoCell("容量概览", capacity ?? "--", capacity == nil ? nil : "Ah")
                    Rectangle()
                        .fill(Theme.separator.opacity(0.5))
                        .frame(width: 1, height: 34)
                    infoCell("电池规格", specification, specificationUnit)
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 8)
            }
        }
    }

    private func infoCell(_ label: String, _ value: String, _ unit: String?) -> some View {
        VStack(spacing: 4) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let unit {
                    Text(unit)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

struct BatteryPowerCard: View {
    let title: String
    let status: String
    let powerTitle: String
    let power: String
    let tint: Color

    var body: some View {
        AppleCard(padding: 14) {
            HStack(spacing: 12) {
                CircleIconBadge(icon: "bolt.fill", color: tint, size: 42)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                    Text(status)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Theme.label)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(powerTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                    Text(power)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(tint)
                }
            }
        }
    }
}

struct BatteryVoltagePeakCard: View {
    let voltage: Double?

    var body: some View {
        AppleCard(padding: 12) {
            HStack(spacing: 10) {
                CircleIconBadge(icon: "waveform.path.ecg", color: Theme.orange, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("动态压差峰值")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.label)
                    Text("本次会话最大单体压差")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                }
                Spacer()
                Text(voltage.map { String(format: "%.3f V", $0) } ?? "--")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color(hex: 0xF5A623))
            }
        }
    }
}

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
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 19, weight: .bold, design: .rounded))
                    .foregroundStyle(valueColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(unit)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(valueColor.opacity(0.7))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous))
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
                                    .font(.system(size: 11, design: .monospaced))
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

/// 扫描弹窗专用轻量观察器。
/// DeviceScanSheet 不直接 @ObservedObject 整个 CloudBoxStore / DeviceBLEManager：
/// 远程设备连着时 store 每来一帧就改 rawFrames/frameCount/realtime/logs，
/// 直接观察会让整张扫描列表按帧重算，滚动和点击都发涩；
/// 这里把两个 store 的高频 objectWillChange 合并到主队列下一拍，
/// 只采样扫描相关字段，且只有值真的变化才发布给 SwiftUI。
final class ScanMonitor: ObservableObject {
    @Published private(set) var bleScanning = false
    @Published private(set) var bleError: String?

    @Published private(set) var remoteLoggedIn = false
    @Published private(set) var remoteScanning = false
    @Published private(set) var remoteScanned: [CloudBoxScanDevice] = []
    @Published private(set) var remoteFeedback: String?
    @Published private(set) var remoteDeviceConnecting = false
    @Published private(set) var remoteTarget: CloudBoxDevice?
    @Published private(set) var recoveringRemoteConnection = false
    @Published private(set) var gatewayOnline = false
    @Published private(set) var gatewayHasDevice = false
    @Published private(set) var gatewayConnectedDevice: CloudBoxDevice?

    private let ble: DeviceBLEManager
    private let remote: CloudBoxStore
    private var cancellables = Set<AnyCancellable>()
    private var syncScheduled = false

    init(ble: DeviceBLEManager = .shared, remote: CloudBoxStore = .shared) {
        self.ble = ble
        self.remote = remote
        pull()
        ble.objectWillChange
            .sink { [weak self] _ in self?.schedulePull() }
            .store(in: &cancellables)
        remote.objectWillChange
            .sink { [weak self] _ in self?.schedulePull() }
            .store(in: &cancellables)
    }

    private func schedulePull() {
        guard !syncScheduled else { return }
        syncScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.syncScheduled = false
            self.pull()
        }
    }

    private func pull() {
        if bleScanning != ble.isScanning { bleScanning = ble.isScanning }
        if bleError != ble.lastError { bleError = ble.lastError }

        // CloudBoxStore 是 @MainActor；本方法只从 init 与 DispatchQueue.main.async 调用，必在主线程
        MainActor.assumeIsolated {
            if remoteLoggedIn != remote.isLoggedIn { remoteLoggedIn = remote.isLoggedIn }
            if remoteScanning != remote.isScanning { remoteScanning = remote.isScanning }
            let scanned = remote.scannedDevices
            if Self.scanListChanged(remoteScanned, scanned) { remoteScanned = scanned }
            if remoteFeedback != remote.scanFeedback { remoteFeedback = remote.scanFeedback }
            if remoteDeviceConnecting != remote.deviceConnecting { remoteDeviceConnecting = remote.deviceConnecting }
            if remoteTarget != remote.connectingDevice { remoteTarget = remote.connectingDevice }
            if recoveringRemoteConnection != remote.recoveringDeviceConnection {
                recoveringRemoteConnection = remote.recoveringDeviceConnection
            }

            let online = remote.isLoggedIn && remote.currentGateway?.online == true
            if gatewayOnline != online { gatewayOnline = online }
            if gatewayHasDevice != remote.gatewayHasDevice { gatewayHasDevice = remote.gatewayHasDevice }
            if gatewayConnectedDevice != remote.gatewayConnectedDevice { gatewayConnectedDevice = remote.gatewayConnectedDevice }
        }
    }

    private static func scanListChanged(_ old: [CloudBoxScanDevice], _ new: [CloudBoxScanDevice]) -> Bool {
        guard old.count == new.count else { return true }
        for (a, b) in zip(old, new) {
            if a.id != b.id || a.name != b.name || a.signal != b.signal
                || a.kind != b.kind || a.manufacturerKind != b.manufacturerKind {
                return true
            }
        }
        return false
    }
}

/// 扫描筛选：zx / 蓝宝计量合并「计量模块」入口；蚂蚁 / 本富充电器合并「充电器」入口
private enum DeviceScanFilter: Hashable {
    case all
    case kind(DeviceKind)
    case meterGroup
    case chargerGroup
}

struct DeviceScanSheet: View {
    /// 扫描相关状态统一走轻量观察器（屏蔽远程帧/日志等高频发布，避免整页每帧重算）
    @StateObject private var monitor = ScanMonitor()
    private let ble = DeviceBLEManager.shared
    private let remoteStore = CloudBoxStore.shared
    /// 发现列表走 manager 的独立小对象（BLEDiscoveryStore）：RSSI 风暴只重算本 sheet，
    /// 不再连累常驻的设备页/详情页；ble 仍提供连接操作
    @ObservedObject private var discovery = DeviceBLEManager.shared.discovery
    @Environment(\.dismiss) private var dismiss
    let filter: DeviceKind?
    let onConnected: (BLEDevice) -> Void
    /// 有记忆名称时：扫到同名设备直接连接，不再等手动点击
    var autoConnectName: String? = nil
    /// 只筛计量模块：从设备页单条「计量模块」入口进入时打开
    var meterGroupOnly: Bool = false
    /// 只筛充电器组（蚂蚁/本富）：从设备页单条「充电器」入口进入时打开
    var chargerGroupOnly: Bool = false

    @State private var activeFilter: DeviceScanFilter = .all
    /// 正在连接的设备：按钮转 spinner、其余行禁点，避免「点了没反应」的卡顿感
    @State private var connectingID: UUID?
    /// 记忆设备自动连接只触发一次；失败后放开，允许手动点击重试
    @State private var autoConnectDone = false

    // 远程扫描（云盒 4G 网关）：远程已开启时，扫描页提供「本机蓝牙 / 远程云盒」切换
    @AppStorage(CloudBoxConfig.enabledKey) private var cloudBoxEnabled = false
    @AppStorage("device.scan.remoteMode") private var remoteScanMode = false
    /// 远程扫描是否展示无法识别（我们不支持）的设备；默认关闭，只列可识别的支持设备
    @AppStorage("device.scan.remoteShowUnsupported") private var remoteShowUnsupported = false

    /// 只看设置里的远程总开关：未开启就不出现切换控件和远程分区；
    /// 开启后即使还没选中过远程设备（首次使用 / 网关离线）也要露出，进入远程档即可连服务并扫描
    private var remoteScanAvailable: Bool {
        cloudBoxEnabled
    }

    /// 常见手机/穿戴/杂设备关键词：扫描列表不显示（大小写不敏感）
    private static let junkKeywords: [String] = [
        "iphone", "ipad", "macbook", "imac", "airpod", "android", "galaxy",
        "xiaomi", "redmi", "honor", "huawei", "oppo", "vivo", "oneplus",
        "realme", "pixel", "sm-g", "sm-a", "watch", "buds", "band",
        "手环", "手机", "耳机", "平板", "电视", "音箱",
    ]

    private static func isJunkName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return junkKeywords.contains { lower.contains($0) }
    }

    private var visibleDevices: [BLEDevice] {
        let base = discovery.devices.filter { device in
            // 无名设备 + 手机/穿戴等杂设备全部隐藏
            guard !device.name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
            return !Self.isJunkName(device.name)
        }
        if let allowedKinds {
            return base.filter { allowedKinds.contains($0.kind) }
        }
        return base
    }

    /// 当前筛选把蓝牙结果全部滤掉了（其实是扫到了别的类型）
    private var filterHidesResults: Bool {
        activeFilter != .all && visibleDevices.isEmpty && !discovery.devices.isEmpty
    }

    /// 当前筛选覆盖的类型；nil 表示全部
    private var allowedKinds: Set<DeviceKind>? {
        switch activeFilter {
        case .all: return nil
        case .kind(let kind): return [kind]
        case .meterGroup: return DeviceKind.meterKinds
        case .chargerGroup: return DeviceKind.chargerKinds
        }
    }

    /// 记忆名称命中：优先精确匹配，其次包含关系（广播名有时带后缀）
    private var rememberedMatch: BLEDevice? {
        guard let name = autoConnectName else { return nil }
        let remembered = name.trimmingCharacters(in: .whitespaces)
        guard remembered.count >= 3 else { return nil }
        let candidates = discovery.devices.filter { allowedKinds?.contains($0.kind) ?? true }
        let saved = DeviceBLEManager.savedConnections()
        if let exact = candidates.first(where: { saved[$0.kind]?.id == $0.id && saved[$0.kind]?.name == name }) {
            return exact
        }
        if let exact = candidates.first(where: { $0.name.trimmingCharacters(in: .whitespaces) == remembered }) {
            return exact
        }
        return candidates.first { device in
            let advertised = device.name.trimmingCharacters(in: .whitespaces)
            return advertised.count >= 3 && (advertised.hasPrefix(remembered) || remembered.hasPrefix(advertised))
        }
    }

    private func tryRememberedConnect() {
        // 远程通道下不触发本机蓝牙记忆自动连接（蓝牙并未在扫，避免拿旧结果误连）
        guard !remoteActive else { return }
        guard !autoConnectDone, connectingID == nil, let device = rememberedMatch else { return }
        autoConnectDone = true
        connectingID = device.id
        Task {
            do {
                try await ble.connect(device)
                onConnected(device)
            } catch {
                ble.log("记忆设备重连失败：\(error.localizedDescription)")
                autoConnectDone = false
            }
            connectingID = nil
        }
    }

    /// 远程通道是否为当前通道（远程总开关开启且处于远程档时生效）
    private var remoteActive: Bool {
        remoteScanMode && remoteScanAvailable
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 14) {
                    // 模式切换：正文顶部整行双段（本机蓝牙 / 远程云盒），设置开启远程即显示
                    if remoteScanAvailable {
                        scanModeSwitcher
                    }
                    scanHeroCard
                    // 类型筛选两块共用：蓝牙列表与远程列表都按同一 activeFilter / allowedKinds 过滤
                    filterChips
                    // 只显示当前通道：远程档不混入本地蓝牙列表（2026-12-20 用户指令），反之亦然
                    if remoteActive {
                        remoteBlock
                    } else {
                        bleBlock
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
                        refreshScan()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel(remoteActive ? "重新远程扫描" : "重新蓝牙扫描")
                }
            }
            .task {
                activeFilter = meterGroupOnly ? .meterGroup
                    : (chargerGroupOnly ? .chargerGroup
                        : (filter.map(DeviceScanFilter.kind) ?? .all))
                if filter != nil || meterGroupOnly || chargerGroupOnly { remoteScanMode = false }
                startActiveScan(restart: false)
            }
            .onChange(of: discovery.devices) { _, _ in tryRememberedConnect() }
            .onChange(of: monitor.gatewayOnline) { _, online in
                guard online, remoteActive else { return }
                startRemoteScan(restart: false)
            }
            .onDisappear { ble.stopScan() }
        }
    }

    // MARK: 分区：本机蓝牙

    @ViewBuilder private var bleBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(
                icon: "dot.radiowaves.left.and.right",
                title: "本机蓝牙",
                tint: Theme.brand,
                status: monitor.bleScanning ? "扫描中" : (remoteActive ? "未扫描" : "已暂停"),
                statusColor: monitor.bleScanning ? Theme.brand : Theme.secondary,
                busy: monitor.bleScanning,
                count: visibleDevices.isEmpty ? nil : visibleDevices.count
            )
            if let error = monitor.bleError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.footnote)
                    .foregroundStyle(Theme.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Theme.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            rememberedHint
            if visibleDevices.isEmpty {
                emptyState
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

    // MARK: 分区：远程设备（云盒网关）

    private var gatewayOnline: Bool {
        monitor.gatewayOnline
    }

    /// 远程结果同样吃上方共用的类型筛选（与蓝牙列表同一套 allowedKinds）；
    /// 默认再过滤掉 scanKind 为 nil 的设备（无法识别 = 我们不支持），由「显示不支持的设备」开关放行
    private var remoteKnownResults: [CloudBoxScanDevice] {
        monitor.remoteScanned.filter { result in
            let kind = remoteStore.scanKind(for: result)
            if let allowedKinds {
                return kind.map(allowedKinds.contains) ?? false
            }
            if let kind, kind != .dashcam { return true }
            guard remoteShowUnsupported else { return false }
            // 即使打开开关，手机/穿戴等杂设备也不展示
            return !Self.isJunkName(result.name)
        }
    }

    /// 被「不支持过滤」隐藏的设备数（含记录仪等不能走远程连接的类别，不含杂设备）
    private var remoteUnsupportedHiddenCount: Int {
        monitor.remoteScanned.filter { result in
            let kind = remoteStore.scanKind(for: result)
            if let kind, kind != .dashcam { return false }
            return !Self.isJunkName(result.name)
        }.count
    }

    private var remoteUnsupportedToggleHint: String {
        if remoteShowUnsupported { return "已显示全部扫描结果，可按类型手动连接" }
        let hidden = remoteUnsupportedHiddenCount
        if hidden > 0 { return "已隐藏 \(hidden) 台无法识别的设备，打开开关可查看" }
        return "只显示可识别的支持设备"
    }

    private var remoteUnsupportedToggle: some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("显示不支持的设备")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.label)
                Text(remoteUnsupportedToggleHint)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
                    .lineLimit(2)
            }
            Spacer(minLength: 6)
            Toggle("", isOn: $remoteShowUnsupported)
                .labelsHidden()
                .tint(Theme.brand)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var remoteEmptyMessage: String {
        if allowedKinds == nil, !remoteShowUnsupported, remoteUnsupportedHiddenCount > 0 {
            return "本轮扫描已隐藏 \(remoteUnsupportedHiddenCount) 台无法识别的设备"
        }
        return "本轮没有符合当前类型的设备"
    }

    /// 当前连接的远程设备（只展示这一条，不再列服务器档案/历史设备）
    private var currentRemoteDevice: CloudBoxDevice? {
        monitor.gatewayConnectedDevice
    }

    private var remoteSectionStatus: String {
        if monitor.remoteDeviceConnecting { return "连接中" }
        if !monitor.remoteLoggedIn { return "未连接服务" }
        if !gatewayOnline { return "等待云盒上线" }
        if monitor.remoteScanning { return "扫描中" }
        if monitor.gatewayHasDevice { return "已连设备" }
        return "云盒在线"
    }

    private var remoteSectionStatusColor: Color {
        if monitor.remoteScanning || monitor.remoteDeviceConnecting { return Theme.brand }
        if !monitor.remoteLoggedIn || !gatewayOnline { return Theme.secondary }
        return Theme.green
    }

    private var remoteSessionMessage: String {
        if let target = monitor.remoteTarget { return "正在连接 \(target.displayName)" }
        if !monitor.remoteLoggedIn { return "等待远程服务连接" }
        if !gatewayOnline { return "等待云盒上线" }
        if let device = currentRemoteDevice { return "已连接 · \(device.displayName)" }
        if monitor.gatewayHasDevice { return "已连接 · 正在同步设备信息" }
        return "云盒未连接设备"
    }

    private var remoteBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(
                icon: "antenna.radiowaves.left.and.right",
                title: "远程设备 · 云盒",
                tint: Theme.brand,
                status: remoteSectionStatus,
                statusColor: remoteSectionStatusColor,
                busy: monitor.remoteScanning || monitor.remoteDeviceConnecting,
                count: remoteKnownResults.isEmpty ? nil : remoteKnownResults.count
            )
            remoteSessionCard
            if let feedback = monitor.remoteFeedback, !monitor.remoteScanning {
                feedbackBanner(feedback)
            }
            if !monitor.remoteScanned.isEmpty || remoteShowUnsupported {
                remoteUnsupportedToggle
            }
            ForEach(remoteKnownResults) { result in
                remoteDeviceCard(result)
            }
            if remoteKnownResults.isEmpty && !monitor.remoteScanned.isEmpty {
                Text(remoteEmptyMessage)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondary)
            }
        }
    }

    private func feedbackBanner(_ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.brand)
            Text(text)
                .font(Theme.caption)
                .foregroundStyle(Theme.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Theme.brand.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: 分区头（图标 + 名称 + 状态 + 台数胶囊）

    private func sectionHeader(icon: String, title: String, tint: Color, status: String,
                               statusColor: Color, busy: Bool, count: Int?) -> some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(tint.opacity(0.14))
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 24, height: 24)
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.label)
            Spacer(minLength: 6)
            if busy {
                ProgressView().controlSize(.mini)
            }
            Text(status)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(statusColor)
            if let count {
                Text("\(count) 台")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(tint.opacity(0.10), in: Capsule())
            }
        }
        .padding(.horizontal, 2)
    }

    // MARK: 顶部扫描状态主卡（跟随当前通道切换内容）

    private var activeScanning: Bool {
        remoteActive ? (monitor.remoteScanning || monitor.remoteDeviceConnecting) : monitor.bleScanning
    }

    private var heroTitle: String {
        if remoteActive {
            if monitor.remoteDeviceConnecting { return "正在连接远程设备" }
            if !monitor.remoteLoggedIn { return "远程服务未连接" }
            if !gatewayOnline { return "等待云盒上线" }
            if monitor.remoteScanning { return "正在远程扫描车附近的设备" }
            if monitor.gatewayHasDevice { return "云盒已连接设备" }
            return "远程扫描就绪"
        }
        return monitor.bleScanning ? "正在搜索附近蓝牙设备" : "蓝牙扫描已暂停"
    }

    private var heroSubtitle: String {
        if remoteActive {
            if monitor.remoteDeviceConnecting {
                return monitor.recoveringRemoteConnection ? "正在恢复云盒连接" : "等待云盒确认设备连接"
            }
            if !monitor.remoteLoggedIn { return "点右上角 ↻ 重连远程服务" }
            if !gatewayOnline { return "云盒上线后会自动开始扫描" }
            if monitor.remoteScanning { return "经云盒 4G 网关扫描，约 15 秒内出结果" }
            if monitor.gatewayHasDevice { return "点 ↻ 扫描周边，选择设备后切换连接" }
            if let feedback = monitor.remoteFeedback, !feedback.isEmpty { return feedback }
            return "点右上角 ↻ 开始远程扫描"
        }
        return monitor.bleScanning
            ? "约 15 秒后自动停止，可随时手动重扫"
            : "点右上角 ↻ 重新扫描"
    }

    private var heroTitleColor: Color {
        if remoteActive {
            if monitor.remoteDeviceConnecting || monitor.remoteScanning { return Theme.brand }
            if !monitor.remoteLoggedIn || !gatewayOnline { return Theme.secondary }
            if monitor.gatewayHasDevice { return Theme.green }
            return Theme.label
        }
        return monitor.bleScanning ? Theme.brand : Theme.secondary
    }

    private var heroCount: Int? {
        if remoteActive {
            let n = remoteKnownResults.count
            return n > 0 ? n : nil
        }
        return visibleDevices.isEmpty ? nil : visibleDevices.count
    }

    private var scanHeroCard: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(activeScanning ? Theme.brand.opacity(0.14) : Theme.surfaceAlt)
                if activeScanning {
                    ProgressView()
                        .tint(Theme.brand)
                } else {
                    // SF Symbols 没有 bluetooth 符号（不存在会渲染成空白），统一用已确认存在的信号图标
                    Image(systemName: remoteActive ? "antenna.radiowaves.left.and.right" : "dot.radiowaves.left.and.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(remoteActive ? Theme.brand : Theme.secondary)
                }
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text(heroTitle)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(heroTitleColor)
                    .lineLimit(1)
                Text(heroSubtitle)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            if let count = heroCount {
                Text("\(count) 台")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.brand)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.brand.opacity(0.10), in: Capsule())
            }
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: 远程设备卡片（与蓝牙设备卡同一套视觉语言）

    // MARK: 扫描调度（同一时刻只跑开关选中的一路）

    /// 切换扫描通道：新通道立即开扫，旧通道停止扫描；两边已有结果都保留、都能点。
    private func switchScanChannel(toRemote isRemote: Bool) {
        let targetRemote = isRemote && remoteScanAvailable
        guard connectingID == nil, remoteScanMode != targetRemote else { return }
        withAnimation(.easeOut(duration: 0.18)) { remoteScanMode = targetRemote }
        if targetRemote {
            ble.stopScan()
            startRemoteScan(restart: false)
        } else {
            remoteStore.cancelScan()
            ble.startScan()
        }
    }

    /// 启动当前通道扫描
    private func startActiveScan(restart: Bool) {
        if remoteActive {
            startRemoteScan(restart: restart)
        } else {
            ble.startScan()
        }
    }

    /// 右上角 ↻：重扫当前通道
    private func refreshScan() {
        startActiveScan(restart: true)
    }

    /// 远程扫描调度：
    /// - 未连接/登录失效：ensureConnected；手动刷新时强制 reconnect；
    /// - 云盒离线：不扫，等 gatewayOnline 变 true 后由 onChange 自动补扫；
    /// 已连设备时由网关能力决定是否可以同时扫描。
    private func startRemoteScan(restart: Bool) {
        remoteStore.ensureConnected()
        guard remoteStore.isLoggedIn, remoteStore.currentGateway?.online == true else { return }
        guard !remoteStore.deviceConnecting, !remoteStore.isScanning else { return }
        if !restart && remoteStore.gatewayHasDevice && remoteStore.currentGateway?.scanWhileConnected != true { return }
        remoteStore.startScan()
    }

    private func remoteKindBadge(_ kind: DeviceKind?) -> some View {
        let accent = kind?.accent ?? Theme.brand
        return ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [accent.opacity(0.24), accent.opacity(0.08)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                )
            Image(systemName: kind?.icon ?? "dot.radiowaves.left.and.right")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(accent)
        }
        .frame(width: 42, height: 42)
    }

    private func remoteKindChip(_ text: String, accent: Color) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(accent)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(accent.opacity(0.12), in: Capsule())
    }

    private func remoteConnectCapsule(accent: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("连接")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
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
        }
        .buttonStyle(PressableStyle(scale: 0.94, brightness: 0))
        .disabled(!gatewayOnline || monitor.remoteScanning || monitor.remoteDeviceConnecting)
    }

    private func remoteDeviceCard(_ result: CloudBoxScanDevice) -> some View {
        let kind = remoteStore.scanKind(for: result)
        let accent = kind?.accent ?? Theme.brand
        let detail = [kind?.title, result.mac].compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: 12) {
            remoteKindBadge(kind)
            VStack(alignment: .leading, spacing: 4) {
                Text(result.displayName)
                    .font(Theme.headline)
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            if monitor.remoteTarget?.id == result.id {
                ProgressView()
                    .frame(width: 44)
                    .accessibilityLabel("连接中")
            } else if currentRemoteDevice?.id == result.id {
                Text("已连接")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.green)
            } else if let kind {
                remoteConnectCapsule(accent: accent) {
                    remoteStore.connectScannedDevice(result, as: kind)
                }
            } else {
                Menu {
                    ForEach(DeviceKind.allCases.filter { $0 != .dashcam }) { option in
                        Button(option.detail) { remoteStore.connectScannedDevice(result, as: option) }
                    }
                } label: {
                    Text("选择类型")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(accent.opacity(0.12), in: Capsule())
                }
                .disabled(!remoteConnectEnabled)
            }
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .opacity(remoteConnectEnabled || currentRemoteDevice?.id == result.id || monitor.remoteTarget?.id == result.id ? 1 : 0.55)
    }

    private var remoteConnectEnabled: Bool {
        gatewayOnline && !monitor.remoteScanning && !monitor.remoteDeviceConnecting
    }

    private var remoteSessionCard: some View {
        HStack(spacing: 12) {
            remoteKindBadge(monitor.remoteTarget?.deviceKind ?? currentRemoteDevice?.deviceKind)
            Text(remoteSessionMessage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.label)
                .lineLimit(2)
            Spacer(minLength: 6)
            if monitor.gatewayHasDevice {
                Button("断开", role: .destructive) {
                    remoteStore.disconnectGatewayDevice()
                }
                .font(.system(size: 13, weight: .semibold))
                .tint(Theme.red)
                .disabled(monitor.remoteDeviceConnecting)
            }
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: 「本机蓝牙 / 远程云盒」模式切换（正文顶部整行双段，切换即扫当前模式列表）

    private var scanModeSwitcher: some View {
        HStack(spacing: 4) {
            modeSegment("本机蓝牙", icon: "dot.radiowaves.left.and.right", isRemote: false)
            modeSegment("远程云盒", icon: "antenna.radiowaves.left.and.right", isRemote: true)
        }
        .padding(4)
        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("扫描模式")
    }

    private func modeSegment(_ title: String, icon: String, isRemote: Bool) -> some View {
        let active = remoteScanMode == isRemote
        return Button {
            switchScanChannel(toRemote: isRemote)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(active ? Color.white : Theme.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(active ? Theme.brand : Color.clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
        .disabled(connectingID != nil)
        .accessibilityLabel(active ? "\(title)扫描（当前）" : "切换到\(title)扫描")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    // MARK: 分类过滤 chips

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(.all, title: "全部", icon: "circle.grid.2x2.fill", tint: Theme.brand)
                // 记录仪走 WiFi 直连不进蓝牙扫描，只列 scannableKinds；
                // zx / 蓝宝计量合并一个入口；蚂蚁 / 本富充电器合并一个入口
                ForEach(DeviceKind.scannableKinds.filter {
                    !DeviceKind.meterKinds.contains($0) && !DeviceKind.chargerKinds.contains($0)
                }) { kind in
                    filterChip(.kind(kind), title: kind.shortTitle, icon: kind.icon, tint: kind.accent)
                }
                filterChip(.chargerGroup, title: "充电器", icon: "powerplug.fill", tint: Theme.orange)
                filterChip(.meterGroup, title: "计量模块", icon: "gauge", tint: Color(hex: 0x2BD1A0))
            }
            .padding(.vertical, 2)
        }
    }

    private func filterChip(_ item: DeviceScanFilter, title: String, icon: String, tint: Color) -> some View {
        let selected = activeFilter == item
        return Button {
            withAnimation(.easeOut(duration: 0.18)) { activeFilter = item }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
            }
            .foregroundStyle(selected ? Color.white : Theme.label)
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(selected ? tint : Theme.surface, in: Capsule())
        }
        .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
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
            // 类别徽标：与设备页卡片同一套渐变视觉
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [accent.opacity(0.24), accent.opacity(0.08)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: device.kind.icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .frame(width: 42, height: 42)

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
                .font(.system(size: 11, weight: .semibold))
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
                    .frame(width: 30, height: 30)
            }
            .opacity(isConnecting ? 0.35 : 1)

            Button {
                guard connectingID == nil else { return }
                connectingID = device.id
                Task {
                    do {
                        try await ble.connect(device)
                        onConnected(device)
                    } catch {
                        ble.log("连接失败：\(error.localizedDescription)")
                    }
                    connectingID = nil
                }
            } label: {
                if isConnecting {
                    ProgressView()
                        .frame(width: 44)
                } else {
                    Text("连接")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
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
        let tint: Color = bars == 3 ? Theme.green : (bars == 2 ? Theme.orange : Theme.red)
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
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.tertiary)
        }
    }

    // MARK: 空态

    // MARK: 记忆提示

    /// 本机连接记忆随当前类型筛选展示。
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
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.label)
                        if autoConnectName != nil {
                            Text("扫到上次设备时尝试连接")
                                .font(Theme.caption)
                                .foregroundStyle(Theme.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(Theme.brand.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    // MARK: 其他蓝牙设备（未识别，可手动选类型连接）

    /// 白名单外 / 改过名的广播设备：只在「全部」筛选下展示，用户选择设备类型后可直接连接。
    @ViewBuilder
    private var unknownDevicesSection: some View {
        if activeFilter == .all && !discovery.unrecognized.isEmpty {
            // 落库时已按 RSSI 排好并截尾 30 台，这里直接用
            let items = discovery.unrecognized
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Theme.secondary.opacity(0.12))
                        Image(systemName: "questionmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Theme.secondary)
                    }
                    .frame(width: 24, height: 24)
                    Text("其他蓝牙设备")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.label)
                    Spacer(minLength: 6)
                    Text("选类型可连接")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.tertiary)
                    Text("\(items.count) 台")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Theme.secondary.opacity(0.10), in: Capsule())
                }
                .padding(.horizontal, 2)

                VStack(spacing: 8) {
                    ForEach(items) { item in
                        unknownDeviceCard(item)
                    }
                }
            }
        }
    }

    private func unknownDeviceCard(_ item: UnrecognizedDevice) -> some View {
        let isConnecting = connectingID == item.id
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Theme.surfaceAlt)
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .font(Theme.headline)
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                if isConnecting {
                    Label("连接中…", systemImage: "circle.dotted")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.brand)
                } else {
                    HStack(spacing: 6) {
                        Text("未识别设备 · 选择类型后连接")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.tertiary)
                            .lineLimit(1)
                        signalMeter(rssi: item.rssi)
                    }
                }
            }
            Spacer(minLength: 6)

            if isConnecting {
                ProgressView()
                    .frame(width: 44)
            } else {
                Menu {
                    ForEach(DeviceKind.allCases.filter { $0 != .dashcam }) { option in
                        Button {
                            connectUnrecognized(item, as: option)
                        } label: {
                            Label("按\(option.shortTitle)连接", systemImage: option.icon)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "questionmark.circle")
                            .font(.system(size: 12, weight: .semibold))
                        Text("选择类型")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Theme.brand, in: Capsule())
                }
                .disabled(connectingID != nil)
            }
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .opacity(connectingID == nil || isConnecting ? 1 : 0.45)
    }

    /// 未识别设备：按用户选择的类型直接构造设备并连接（同类替换、记忆与已识别设备一致）
    private func connectUnrecognized(_ item: UnrecognizedDevice, as kind: DeviceKind) {
        guard connectingID == nil else { return }
        let device = BLEDevice(
            id: item.id,
            name: item.name,
            rssi: item.rssi,
            kind: kind,
            bmsBrand: kind == .bms ? BMSBrand.detect(name: item.name) : nil,
            lampTransport: kind == .lamp ? LampTransport.detect(name: item.name) : nil
        )
        connectingID = item.id
        Task {
            do {
                try await ble.connect(device)
                onConnected(device)
            } catch {
                ble.log("连接失败：\(error.localizedDescription)")
            }
            connectingID = nil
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
                // bluetooth.slash 不是有效 SF Symbol（会空白），空闲态用放大镜、扫描中用信号波
                Image(systemName: monitor.bleScanning ? "dot.radiowaves.left.and.right" : "magnifyingglass")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Theme.brand)
            }
            .frame(width: 72, height: 72)

            VStack(spacing: 5) {
                Text(monitor.bleScanning ? "正在搜索附近的车辆设备…"
                     : (filterHidesResults ? "没有扫到这个类型的设备" : "没有发现设备"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.label)
                Text(monitor.bleScanning
                     ? "请确认设备已上电并在附近，首次搜索可能需要几秒"
                     : (filterHidesResults
                        ? "切换上方类型，或点右上角 ↻ 重新扫描"
                        : "点右上角重新扫描，或确认设备已上电"))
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

/// 远程设备未就绪时的占位卡：转圈 + 实时状态（连接中 / 等待云盒上线 / 等待数据）+ 重试按钮。
/// 详情页在远程未连接且无缓存数据时用它整页替换内容区，避免"点进来一片空白"。
struct RemoteConnectingCard: View {
    @ObservedObject private var store = CloudBoxStore.shared
    var accent: Color = Theme.brand
    /// 空态附加说明（如云盒离线时的预期行为）
    var hint: String = "连接就绪后自动展示实时数据"

    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
                .scaleEffect(1.2)
            VStack(spacing: 5) {
                Text(store.deviceStatusText)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.label)
                Text(hint)
                    .font(.system(size: 11))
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
