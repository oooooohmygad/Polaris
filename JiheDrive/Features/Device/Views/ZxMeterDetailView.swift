import SwiftUI

/// zx 计量模块详情页：环形 SOC 为主体，电池/设备信息收在右上角信息弹层里。
struct ZxMeterDetailView: View {
    @EnvironmentObject private var ble: DeviceBLEManager
    @ObservedObject var store: ZxMeterStore
    var remoteDevice: CloudBoxDevice? = nil
    var remoteConnected = false
    var remoteGatewayPolling = false

    /// 右上角信息弹层（电池信息 + 设备信息）开关
    @State private var showLogs = false
    @State private var showInfo = false

    private var connected: Bool { remoteDevice == nil ? ble.isConnected(.meterZX) : remoteConnected }
    private var snap: ZxMeterSnapshot? { store.snapshot }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 8) {
                if remoteDevice != nil, !connected, snap == nil {
                    // 远程未连接且无缓存数据：整页显示连接进度，不再一片空白
                    RemoteConnectingCard()
                } else {
                    heroCard
                    if let bms = store.bms { bmsCard(bms) }
                    if let snap, !snap.bmsName.isEmpty || !snap.bmsMac.isEmpty {
                        bmsBindCard(snap)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 48)
        }
        .background(Theme.groupedBackground)
        .navigationTitle(remoteDevice == nil ? "ZX 计量" : "ZX 计量 · 远程")
        .navigationBarTitleDisplayMode(.inline)
        .deviceDetailActions {
            Button { showInfo = true } label: {
                Label("设备信息", systemImage: "info.circle")
            }
            Section("设备维护") {
                if remoteDevice == nil || !remoteGatewayPolling {
                    DevicePollingAction(isPolling: store.isPolling) {
                        store.isPolling ? store.stopPolling() : store.startPolling()
                    }
                    .disabled(!connected)
                }
                Button { showLogs = true } label: {
                    Label("通信日志", systemImage: "doc.text.magnifyingglass")
                }
            }
        }
        .sheet(isPresented: $showLogs) {
            DeviceCommunicationLogSheet(logs: store.logs)
        }
        .sheet(isPresented: $showInfo) { infoSheet }
        .onAppear {
            if let remoteDevice {
                store.attachRemote(remoteDevice)
                store.startPolling()
            } else if connected {
                store.attach(ble)
                store.startPolling()
            }
        }
        .onChange(of: remoteConnected) { _, connected in
            if remoteDevice != nil, !connected { store.clearCache() }
        }
        .onDisappear {
            store.stopPolling()
            store.deactivate()
        }
    }

    // MARK: - 信息弹层（电池信息 + 设备信息）

    private var infoSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 8) {
                    HStack {
                        StatusPill(
                            text: connected ? "已连接" : "未连接",
                            color: connected ? Theme.green : Theme.secondary,
                            pulsing: connected
                        )
                        if connected, snap?.commOnline == true {
                            StatusPill(text: "通讯中", color: Theme.green, pulsing: true)
                        } else if connected {
                            StatusPill(text: "未通讯", color: Theme.orange, pulsing: false)
                        }
                        Spacer()
                    }
                    if let error = store.lastError {
                        Text(error)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    batteryGrid
                    deviceInfoCard
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("设备与电池信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showInfo = false }
                }
            }
        }
    }

    // MARK: - Hero

    private var heroCard: some View {
        let soc = snap.flatMap { $0.soc > 0 ? Double($0.soc) : nil }
        return AppleCard(padding: 0) {
            VStack(spacing: 0) {
                ZStack {
                    Circle().stroke(Theme.surfaceAlt, lineWidth: 12)
                    Circle()
                        .trim(from: 0, to: CGFloat(min(1, max(0, (soc ?? 0) / 100))))
                        .stroke(socGradient, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeInOut(duration: 0.45), value: soc ?? 0)
                    VStack(spacing: 6) {
                        if let soc {
                            HStack(alignment: .firstTextBaseline, spacing: 2) {
                                Text("\(Int(soc))")
                                    .font(.system(size: 46, weight: .bold, design: .rounded))
                                    .foregroundStyle(Theme.label)
                                Text("%")
                                    .font(.system(size: 22, weight: .bold))
                                    .foregroundStyle(Theme.label)
                            }
                        } else {
                            Text("--")
                                .font(.system(size: 44, weight: .bold, design: .rounded))
                                .foregroundStyle(Theme.label)
                        }
                        Text(connected ? (snap?.isCharging == true ? "充电中" : "未充电状态") : "未连接")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.secondary)
                    }
                }
                .frame(width: 180, height: 180)
                .padding(.vertical, 22)

                Divider().opacity(0.6)

                HStack(spacing: 0) {
                    infoCell("剩余容量",
                             snap.flatMap { $0.remainCapacity > 0 ? String(format: "%.1f", $0.remainCapacity) : nil },
                             nil, unit: "Ah")
                    sep
                    infoCell("电池串数", snap.flatMap { $0.cellCount > 0 ? "\($0.cellCount)" : nil },
                             snap.flatMap { $0.cellCount > 0 ? "串" : nil })
                    sep
                    infoCell("总容量", snap.flatMap { $0.totalCapacity > 0 ? "\($0.totalCapacity)" : nil },
                             snap.flatMap { $0.totalCapacity > 0 ? "Ah" : nil })
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 8)
            }
        }
    }

    private var socGradient: LinearGradient {
        LinearGradient(
            colors: [Color(hex: 0x86EFAC), Color(hex: 0x0F9D77)],
            startPoint: .top, endPoint: .bottom
        )
    }

    private var sep: some View {
        Rectangle()
            .fill(Theme.separator.opacity(0.5))
            .frame(width: 1, height: 34)
    }

    private func infoCell(_ label: String, _ value: String?, _ unit: String?, unit fallback: String? = nil) -> some View {
        let finalUnit = unit ?? fallback
        return VStack(spacing: 4) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value ?? "--")
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let finalUnit, value != nil {
                    Text(finalUnit)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 保护板 BMS 看板

    /// 保护板看板：MOS 状态 + 电压/电流/压差/循环 + 六路温度 + 单体电压列表
    private func bmsCard(_ b: ZxBmsData) -> some View {
        let maxV = b.cellVoltages.max()
        let minV = b.cellVoltages.min()
        return AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("保护板 BMS")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.label)
                    Spacer()
                    mosPill("充电 MOS", on: b.chargeMosOn)
                    mosPill("放电 MOS", on: b.dischargeMosOn)
                }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()),
                                    GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    statCell("总电压", b.totalVoltage > 0 ? String(format: "%.2f", b.totalVoltage) : nil, "V")
                    statCell("电流", String(format: "%.2f", b.current), "A")
                    statCell("功率", "\(b.power)", "W")
                    statCell("循环次数", b.cycles > 0 ? "\(b.cycles)" : nil, nil)
                    statCell("最高电压", b.maxCellVoltage > 0 ? String(format: "%.3f", b.maxCellVoltage) : nil, "V")
                    statCell("最低电压", b.minCellVoltage > 0 ? String(format: "%.3f", b.minCellVoltage) : nil, "V")
                    statCell("平均电压", b.avgCellVoltage > 0 ? String(format: "%.3f", b.avgCellVoltage) : nil, "V")
                    statCell("压差", b.diffCellVoltage > 0 ? String(format: "%.3f", b.diffCellVoltage) : nil, "V")
                }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    tempCell("mos 温度", b.mosTemp)
                    tempCell("均衡温度", b.balTemp)
                    ForEach(Array(b.cellTemps.enumerated()), id: \.offset) { index, value in
                        tempCell("电池温度\(index + 1)", value)
                    }
                }
                if !b.cellVoltages.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("单体电压")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Theme.label)
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            ForEach(Array(b.cellVoltages.enumerated()), id: \.offset) { index, volt in
                                cellView(index: index + 1, volt: volt, isMax: volt == maxV, isMin: volt == minV)
                            }
                        }
                    }
                }
            }
        }
    }

    private func mosPill(_ label: String, on: Bool) -> some View {
        HStack(spacing: 4) {
            Circle().fill(on ? Theme.green : Theme.secondary).frame(width: 6, height: 6)
            Text("\(label) \(on ? "打开" : "关闭")")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(on ? Theme.green : Theme.secondary)
        }
    }

    private func statCell(_ label: String, _ value: String?, _ unit: String?) -> some View {
        VStack(spacing: 4) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value ?? "--")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(value == nil ? Theme.tertiary : Theme.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if let unit, value != nil {
                    Text(unit)
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.tertiary)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func tempCell(_ label: String, _ value: Int) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondary)
            Spacer()
            Text("\(value)°C")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.label)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// 单体电压格：最高亮红、最低亮黄
    private func cellView(index: Int, volt: Double, isMax: Bool, isMin: Bool) -> some View {
        let background = isMax ? Color.red.opacity(0.10) : (isMin ? Color.yellow.opacity(0.16) : Theme.surfaceAlt)
        let foreground = isMax ? Theme.red : (isMin ? Color(hex: 0xB45309) : Theme.label)
        return HStack(spacing: 8) {
            Text("\(index)")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Theme.secondary)
                .frame(width: 22)
            Spacer()
            Text(String(format: "%.3f V", volt))
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(foreground)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 电池信息网格

    private var batteryGrid: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                Text("电池信息")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.label)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    metric("总电压", snap.map { String(format: "%.2f", $0.totalVoltage) }, "V")
                    metric("充电电流", snap.map { String(format: "%.1f", $0.chargeCurrent) }, "A")
                    metric("放电电流", snap.map { String(format: "%.1f", $0.dischargeCurrent) }, "A")
                    metric("温度", snap.flatMap { $0.temperature != 0 ? "\($0.temperature)" : nil }, "°C")
                    metric("平均单串电压", snap.map { String(format: "%.3f", $0.avgCellVoltage) }, "V")
                    metric("保护板", snap?.protectionBoard, nil)
                }
            }
        }
    }

    private func metric(_ label: String, _ value: String?, _ unit: String?) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
            Spacer(minLength: 4)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value ?? "--")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(value == nil ? Theme.tertiary : Theme.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let unit, value != nil {
                    Text(unit)
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.tertiary)
                }
            }
        }
        .padding(10)
        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 设备信息 / BMS 绑定

    private var deviceInfoCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("设备信息")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.label)
                row("适配车型", snap.flatMap { $0.carModel.isEmpty ? nil : $0.carModel })
                row("固件版本", snap.flatMap { $0.firmwareVersion.isEmpty ? nil : $0.firmwareVersion })
                row("软件版本", snap.flatMap { $0.softwareVersion.isEmpty ? nil : $0.softwareVersion })
                row("设备 MAC", snap.flatMap { $0.deviceMac.isEmpty ? nil : $0.deviceMac })
                if let snap, !snap.mcHardware.isEmpty {
                    row("主控硬件", snap.mcHardware)
                    row("主控软件", snap.mcSoftware)
                }
            }
        }
    }

    private func bmsBindCard(_ snap: ZxMeterSnapshot) -> some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("已绑定保护板")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.label)
                row("保护板名称", snap.bmsName.isEmpty ? nil : snap.bmsName)
                row("保护板 MAC", snap.bmsMac.isEmpty ? nil : snap.bmsMac)
            }
        }
    }

    private func row(_ label: String, _ value: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
            Spacer(minLength: 8)
            Text(value ?? "--")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(value == nil ? Theme.tertiary : Theme.label)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

}

struct RemoteZxMeterDetailView: View {
    let device: CloudBoxDevice
    @ObservedObject private var cloudBox = CloudBoxStore.shared
    @StateObject private var store = ZxMeterStore()

    var body: some View {
        ZxMeterDetailView(
            store: store,
            remoteDevice: device,
            remoteConnected: cloudBox.isConnected(to: device),
            remoteGatewayPolling: cloudBox.gatewayPolling
        )
    }
}
