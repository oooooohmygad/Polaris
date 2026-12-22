import SwiftUI

/// 速牛计量详情页。远程模式在电量概览下展示云盒回传的实时数据和电池配置。
struct SuniuMeterDetailView: View {
    @EnvironmentObject private var ble: DeviceBLEManager
    @ObservedObject var store: SuniuMeterStore
    var remoteDevice: CloudBoxDevice? = nil
    var remoteConnected = false
    var remoteUpdatedAt: Date? = nil

    @State private var showLogs = false
    @State private var showInfo = false
    @State private var matchCodeInput = ""
    // 参数设置输入
    @State private var seriesInput = ""
    @State private var capacityInput = ""
    @State private var parallelInput = ""
    @State private var consumptionInput = ""
    @State private var chargeCurrentInput = ""
    @State private var noLoadCurrentInput = ""
    @State private var confirmAction: ConfirmWriteAction?

    /// 危险操作确认类型
    enum ConfirmWriteAction: String, Identifiable {
        case clearCharge = "清除充电能量记录"
        case clearDischarge = "清除放电能量记录"
        case restart = "重启设备"
        var id: String { rawValue }
    }

    private var connected: Bool { remoteDevice == nil ? ble.isConnected(.meterSuniu) : remoteConnected }
    private var t1: SuniuTable1? { store.table1 }
    private var t2: SuniuTable2? { store.table2 }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 8) {
                if let remoteDevice {
                    if connected {
                        remoteDashboard(remoteDevice)
                    } else {
                        RemoteConnectingCard()
                    }
                } else {
                    heroCard
                    if connected { statusTiles }
                    if store.lastError != nil { errorCard }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 48)
        }
        .background(Theme.groupedBackground)
        .navigationTitle(remoteDevice == nil ? "速牛计量" : "速牛计量 · 远程")
        .navigationBarTitleDisplayMode(.inline)
        .deviceDetailActions {
            Button { showInfo = true } label: {
                Label("设备信息", systemImage: "info.circle")
            }
            Section("设备维护") {
                if remoteDevice == nil {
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
        .confirmationDialog(confirmAction?.rawValue ?? "", isPresented: Binding(
            get: { confirmAction != nil },
            set: { if !$0 { confirmAction = nil } }
        ), titleVisibility: .visible) {
            Button("确认\(confirmAction?.rawValue ?? "")", role: .destructive) {
                switch confirmAction {
                case .clearCharge: store.writeOperating(label: "清除充电能量记录", dataNumber: 9, startAddress: 20, writeLength: 65)
                case .clearDischarge: store.writeOperating(label: "清除放电能量记录", dataNumber: 8, startAddress: 18, writeLength: 33)
                case .restart: store.writeOperating(label: "设备重启", dataNumber: 3, startAddress: 48, writeLength: 49)
                case nil: break
                }
            }
            Button("取消", role: .cancel) {}
        }
        .onAppear {
            matchCodeInput = store.matchCodeText
            seriesInput = (t2?.batterySeriesCount ?? 0) > 0 ? "\(t2!.batterySeriesCount)" : ""
            capacityInput = (t2?.batteryCapacityAh ?? 0) > 0 ? String(format: "%.1f", t2!.batteryCapacityAh) : ""
            parallelInput = (t2?.parallelCount ?? 0) > 0 ? "\(t2!.parallelCount)" : ""
            consumptionInput = (t2?.consumptionPer100km ?? 0) > 0 ? String(format: "%.2f", t2!.consumptionPer100km) : ""
            if remoteDevice == nil, connected {
                store.attach(ble)
                store.startPolling()
            }
        }
        .onDisappear {
            if remoteDevice == nil { store.deactivate() }
        }
    }

    // MARK: - 主卡（SOC 环）

    private var heroCard: some View {
        AppleCard(padding: 18) {
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .stroke(Theme.surfaceAlt, lineWidth: 12)
                    Circle()
                        .trim(from: 0, to: connected ? CGFloat(min(1, max(0, (t1?.soc ?? 0) / 100))) : 0)
                        .stroke(t1?.isCharging == true ? Theme.green : Theme.brand,
                                style: StrokeStyle(lineWidth: 12, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeInOut(duration: 0.45), value: t1?.soc ?? 0)
                    VStack(spacing: 4) {
                        Text(connected ? (t1.map { String(format: "%.0f", $0.soc) } ?? "--") : "--")
                            .font(.system(size: 40, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.label)
                        Text("SOC %")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.tertiary)
                    }
                }
                .frame(width: 150, height: 150)

                HStack(spacing: 10) {
                    infoTile("电压", t1.flatMap { $0.totalVoltage > 0 ? String(format: "%.2f V", $0.totalVoltage) : nil } ?? "--")
                    infoTile("电流", t1.map { String(format: "%.2f A", $0.totalCurrent) } ?? "--")
                    infoTile("功率", t1.map { "\($0.realtimePower) W" } ?? "--")
                    infoTile("温度", t1.map { "\($0.temperature) ℃" } ?? "--")
                }
            }
        }
    }

    private var statusTiles: some View {
        HStack(spacing: 8) {
            tile("电池状态", t1?.batteryStatus ?? "--",
                 color: t1?.isCharging == true ? Theme.green : (t1?.isDischarging == true ? Color(hex: 0x0EA5E9) : Theme.secondary))
            tile("剩余续航", t1.flatMap { $0.remainMileage > 0 ? "\($0.remainMileage) km" : nil } ?? "--", color: Theme.brand)
            tile("剩余容量", t1.flatMap { $0.remainCapacityAh > 0 ? String(format: "%.1f Ah", $0.remainCapacityAh) : nil } ?? "--", color: Theme.orange)
            tile("单体压差", t1.flatMap { $0.voltageDiff > 0 ? String(format: "%.3f V", $0.voltageDiff) : nil } ?? "--",
                 color: Theme.teal)
        }
    }

    // MARK: - 远程计量面板

    @ViewBuilder
    private func remoteDashboard(_ device: CloudBoxDevice) -> some View {
        remoteOverviewCard
        remoteStatusBar(device)
        if store.lastError != nil { errorCard }
        remotePowerCard
        remoteMetrics
        BatteryVoltagePeakCard(voltage: store.peakVoltageDiff)
        energyCard
        batteryConfigurationCard
    }

    private var remoteOverviewCard: some View {
        let chemistry = t2?.batteryType ?? "--"
        let series = t2?.batterySeriesCount ?? 0
        let capacity = t1.map { data in
            let rated = t2.flatMap { $0.batteryCapacityAh > 0 ? String(format: "%.1f", $0.batteryCapacityAh) : nil }
            return String(format: "%.1f", data.remainCapacityAh) + " / " + (rated ?? "--")
        }
        return BatteryOverviewCard(
            soc: t1?.soc,
            status: t1.map { $0.batteryStatus == "--" ? "已连接" : $0.batteryStatus } ?? "等待数据",
            capacity: capacity,
            specification: series > 0 ? "\(chemistry) / \(series)" : chemistry,
            specificationUnit: series > 0 ? "串" : nil,
            tint: remoteFlowColor
        )
    }

    private var remoteFlowColor: Color {
        if t1?.isCharging == true { return Theme.green }
        if t1?.isDischarging == true { return Color(hex: 0x0EA5E9) }
        return t1 == nil ? Theme.secondary : Theme.brand
    }

    private func remoteStatusBar(_ device: CloudBoxDevice) -> some View {
        AppleCard(padding: 12) {
            HStack(spacing: 8) {
                Image(systemName: "waveform.path.ecg")
                    .foregroundStyle(remoteFlowColor)
                    .accessibilityHidden(true)
                Text(device.displayName)
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                Spacer(minLength: 4)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    if let remoteUpdatedAt {
                        if context.date.timeIntervalSince(remoteUpdatedAt) > 5 {
                            Label("数据已过期", systemImage: "clock")
                                .foregroundStyle(Theme.orange)
                        } else {
                            Text(remoteUpdatedAt.formatted(.dateTime.hour().minute().second()))
                                .monospacedDigit()
                                .foregroundStyle(Theme.secondary)
                                .accessibilityLabel(Text("更新时间"))
                                .accessibilityValue(Text(remoteUpdatedAt.formatted(.dateTime.hour().minute().second())))
                        }
                    } else {
                        Text("等待实时数据")
                            .foregroundStyle(Theme.secondary)
                    }
                }
            }
            .font(.system(size: 13, weight: .semibold))
        }
    }

    private var remotePowerCard: some View {
        let charging = t1?.isCharging == true
        let hours = t1?.fullChargeHours ?? 0
        let hasEstimate = charging && hours > 0
        let batteryStatus = t1?.chargerConnected == true && !charging ? "充电器已接入" : (t1?.batteryStatus ?? "--")
        return BatteryPowerCard(
            title: hasEstimate ? "预计充满" : "电池状态",
            status: hasEstimate ? "\(hours) 小时" : batteryStatus,
            powerTitle: charging ? "充电功率" : "实时功率",
            power: t1.map { "\(abs($0.realtimePower)) W" } ?? "--",
            tint: remoteFlowColor
        )
    }

    private var remoteMetrics: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            remoteMetric("总电压", "battery.100", t1.map { String(format: "%.2f", $0.totalVoltage) } ?? "--", "V", Theme.brand)
            remoteMetric("实时电流", "gauge", t1.map { String(format: "%.2f", $0.totalCurrent) } ?? "--", "A", remoteFlowColor)
            remoteMetric("实时功率", "bolt.fill", t1.map { String($0.realtimePower) } ?? "--", "W", Color(hex: 0x0EA5E9))

            remoteMetric("实时压差", "waveform.path", voltageText(t1?.reportedVoltageDiff), "V", Theme.orange)
            remoteMetric("电池温度", "thermometer", t1.map { String($0.temperature) } ?? "--", "℃", Theme.orange)
            remoteMetric("剩余续航", "road.lanes", t1.map { String($0.remainMileage) } ?? "--", "km", Theme.teal)

            remoteMetric("最高单体", "arrow.up.circle.fill", voltageText(t1.flatMap { $0.highestCell > 0 ? $0.highestCell : nil }), "V", Theme.red)
            remoteMetric("最低单体", "arrow.down.circle.fill", voltageText(t1.flatMap { $0.lowestCell > 0 ? $0.lowestCell : nil }), "V", Theme.teal)
            remoteMetric("循环次数", "arrow.2.circlepath", t2.map { String($0.cycleCount) } ?? "--", "次", Theme.green)
        }
    }

    private func voltageText(_ value: Double?) -> String {
        value.map { String(format: "%.3f", $0) } ?? "--"
    }

    private func remoteMetric(_ title: String, _ icon: String, _ value: String, _ unit: String, _ tint: Color) -> some View {
        MetricCard(icon: icon, iconColor: tint, title: title, value: value, unit: unit, valueColor: tint)
    }

    private var energyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("能耗统计")
                .font(Theme.headline)
                .foregroundStyle(Theme.label)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 6)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                energyMetric("累计充电", "bolt.batteryblock", t1?.chargeEnergy, Theme.green)
                energyMetric("累计放电", "battery.25", t1?.dischargeEnergy, Theme.brand)
                energyMetric("累计能量", "chart.bar", t1?.totalEnergy, Theme.orange)
                energyMetric("回收能量", "arrow.uturn.left", t1?.recoveredEnergy, Theme.teal)
            }
        }
    }

    @ViewBuilder
    private func energyMetric(_ title: String, _ icon: String, _ wattHours: Double?, _ tint: Color) -> some View {
        if let wattHours, abs(wattHours) >= 1000 {
            remoteMetric(title, icon, String(format: "%.2f", wattHours / 1000), "kWh", tint)
        } else {
            remoteMetric(title, icon, wattHours.map { String(format: "%.0f", $0) } ?? "--", "Wh", tint)
        }
    }

    private var batteryConfigurationCard: some View {
        let series = t2.flatMap { $0.batterySeriesCount > 0 ? "\($0.batterySeriesCount) 串" : nil }
        let parallel = t2.flatMap { $0.parallelCount > 0 ? "\($0.parallelCount) 并" : nil }
        let layout = [series, parallel].compactMap { $0 }.joined(separator: " / ")
        let capacity = t2.flatMap { $0.batteryCapacityAh > 0 ? String(format: "%.1f Ah", $0.batteryCapacityAh) : nil }
        let consumption = t2.flatMap { $0.consumptionPer100km > 0 ? String(format: "%.2f kWh/100 km", $0.consumptionPer100km) : nil }
        return telemetryCard("电池配置") {
            VStack(spacing: 0) {
                infoRow("电池类型", t2?.batteryType ?? "--")
                infoRow("串并配置", layout.isEmpty ? "--" : layout)
                infoRow("标称容量", capacity ?? "--")
                infoRow("百公里耗能", consumption ?? "--")
                infoRow("绑定保护板", t1.map { $0.boundName.isEmpty ? boardTypeText : $0.boundName } ?? "--", showsDivider: false)
            }
        }
    }

    private func telemetryCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text(title)
                    .font(Theme.headline)
                    .foregroundStyle(Theme.label)
                    .accessibilityAddTraits(.isHeader)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var errorCard: some View {
        AppleCard(padding: 14) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.red)
                Text(store.lastError ?? "")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.label)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - 信息弹层（设备信息 + 匹配码）

    private var infoSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 8) {
                    AppleCard(padding: 14) {
                        VStack(spacing: 0) {
                            infoRow("设备", remoteDevice?.displayName
                                    ?? ble.connectedDevice(for: .meterSuniu)?.displayName ?? "未连接")
                            infoRow("状态", connected ? "已连接" : "未连接",
                                    tint: connected ? Theme.green : Theme.secondary)
                            infoRow("序列号", t2?.serialNumber.isEmpty == false ? t2!.serialNumber : "--")
                            infoRow("硬件版本", t2?.hardwareVersion.isEmpty == false ? t2!.hardwareVersion : "--")
                            infoRow("软件版本", t2?.softwareVersion.isEmpty == false ? t2!.softwareVersion : "--")
                            infoRow("MCU 版本", t1?.mcuVersion.isEmpty == false ? t1!.mcuVersion : "--")
                            infoRow("设备 MAC", t1.flatMap { $0.deviceMac.isEmpty ? nil : $0.deviceMac }
                                    ?? remoteDevice?.mac ?? "--", showsDivider: false)
                        }
                    }
                    AppleCard(padding: 14) {
                        VStack(spacing: 0) {
                            infoRow("电池类型", t2?.batteryType ?? "--")
                            infoRow("电池串数", (t2?.batterySeriesCount ?? 0) > 0 ? "\(t2!.batterySeriesCount) 串" : "--")
                            infoRow("电池容量", t2.flatMap { $0.batteryCapacityAh > 0 ? String(format: "%.1f Ah", $0.batteryCapacityAh) : nil } ?? "--")
                            infoRow("循环次数", t2.map { "\($0.cycleCount) 次" } ?? "--")
                            infoRow("并联个数", (t2?.parallelCount ?? 0) > 0 ? "\(t2!.parallelCount) 个" : "--")
                            infoRow("绑定保护板", boardTypeText, showsDivider: false)
                        }
                    }
                    matchCodeCard
                    settingsCard
                    maintenanceCard
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("设备信息")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - 参数设置卡（官方 0x18 写参数，寄存器/长度均按小程序实锤）

    private var batteryTypeCode: Int? {
        switch t2?.batteryType ?? "--" {
        case "三元锂": return 1
        case "磷酸铁锂": return 2
        case "铅酸": return 3
        default: return nil
        }
    }

    private var settingsCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("参数设置")
                    .font(Theme.headline)
                    .foregroundStyle(Theme.label)
                Text("写入后设备即时生效，读取值会在下个轮询周期刷新。")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondary)

                HStack(spacing: 8) {
                    ForEach([("三元锂", 1), ("磷酸铁锂", 2), ("铅酸", 3)], id: \.1) { name, code in
                        Button {
                            store.writeParameter(label: "电池类型(\(name))", dataNumber: 2, startAddress: 46,
                                                 readLength: 1, writeLength: 10, valueArray: [UInt8(code)])
                        } label: {
                            Text(name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(batteryTypeCode == code ? Theme.brand : Theme.label)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(
                                    (batteryTypeCode == code ? Theme.brand.opacity(0.14) : Theme.surfaceAlt),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                        }
                        .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                    }
                }

                settingInputRow("电池串数", text: $seriesInput, placeholder: "如 13", unit: "串") {
                    guard let n = Int(seriesInput), n > 0, n <= 999 else { return }
                    store.writeParameter(label: "电池串数", dataNumber: 2, startAddress: 47,
                                         readLength: 1, writeLength: 10, valueArray: [UInt8(n)])
                }
                settingInputRow("电池容量", text: $capacityInput, placeholder: "如 20.0", unit: "Ah") {
                    guard let v = Double(capacityInput), v > 0 else { return }
                    // 官方：×1000 后 4 字节大端（wl13）
                    store.writeParameter(label: "电池容量", dataNumber: 2, startAddress: 48,
                                         readLength: 4, writeLength: 13,
                                         valueArray: SuniuMeterProtocol.bytes32Big(Int((v * 1000).rounded())))
                }
                settingInputRow("并联个数", text: $parallelInput, placeholder: "如 1", unit: "个") {
                    guard let n = Int(parallelInput), n > 0 else { return }
                    store.writeParameter(label: "并联个数", dataNumber: 2, startAddress: 59,
                                         readLength: 1, writeLength: 10, valueArray: [UInt8(n)])
                }
                settingInputRow("百公里耗能", text: $consumptionInput, placeholder: "如 1.80", unit: "kWh") {
                    guard let v = Double(consumptionInput), v > 0 else { return }
                    // 官方：×100 后 2 字节大端（wl11）
                    store.writeParameter(label: "百公里耗能", dataNumber: 2, startAddress: 60,
                                         readLength: 2, writeLength: 11,
                                         valueArray: SuniuMeterProtocol.scaledBytes16(v, decimals: 2))
                }
            }
        }
    }

    // MARK: - 校准与维护卡（0x20 校准 / 0x31 操作）

    private var maintenanceCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("校准与维护")
                    .font(Theme.headline)
                    .foregroundStyle(Theme.label)

                Button {
                    store.writeSystem(label: "空载电流自动校准", dataNumber: 16, startAddress: nil,
                                      writeLength: 9, valueArray: [0, 0])
                } label: {
                    settingButtonLabel("空载电流自动校准（当前电流归零）")
                }
                .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))

                settingInputRow("充电电流校准", text: $chargeCurrentInput, placeholder: "当前实际电流", unit: "A") {
                    guard let v = Double(chargeCurrentInput) else { return }
                    store.writeSystem(label: "充电电流校准", dataNumber: 17, startAddress: nil,
                                      writeLength: 11,
                                      valueArray: SuniuMeterProtocol.bytes32Big(Int((v * 1000).rounded())))
                }
                settingInputRow("空载电流校准", text: $noLoadCurrentInput, placeholder: "空载底电流", unit: "A") {
                    guard let v = Double(noLoadCurrentInput) else { return }
                    store.writeSystem(label: "空载电流校准", dataNumber: 18, startAddress: nil,
                                      writeLength: 11,
                                      valueArray: SuniuMeterProtocol.bytes32Big(Int((v * 1000).rounded())))
                }

                Button {
                    confirmAction = .clearCharge
                } label: {
                    settingButtonLabel("清除充电能量记录", tint: Theme.orange)
                }
                .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                Button {
                    confirmAction = .clearDischarge
                } label: {
                    settingButtonLabel("清除放电能量记录", tint: Theme.orange)
                }
                .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                Button {
                    confirmAction = .restart
                } label: {
                    settingButtonLabel("重启设备（重启后需重新连接）", tint: Theme.red)
                }
                .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))

                snCRCCard
            }
        }
    }

    /// 写入校验码（增强 CRC 偏移）：速牛服务器 computeSnCrc 按序列号下发，App 无微信登录态拿不到。
    /// 设备回 128（校验错）时从小程序抓包贴数字进来；默认 0（与官方获取失败时行为一致）。
    private var snCRCCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("写入校验码（高级）")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.label)
            Text("写入报「校验错误(128)」时，从小程序抓包 computeSnCrc 响应贴数字进来；留空按 0 发。")
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                TextField("0", text: snCRCInputBinding)
                    .keyboardType(.numberPad)
                    .font(.system(size: 15, design: .monospaced))
                    .padding(8)
                    .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text(store.snCRCText.isEmpty ? "当前：0" : "当前：\(store.snCRCText)")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.tertiary)
            }
        }
        .padding(.top, 4)
    }

    private var snCRCInputBinding: Binding<String> {
        Binding(get: { store.snCRCText }, set: { store.snCRCText = $0 })
    }

    private func settingButtonLabel(_ text: String, tint: Color = Theme.brand) -> some View {
        Text(text)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func settingInputRow(_ title: String, text: Binding<String>, placeholder: String, unit: String, onWrite: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 14))
                .foregroundStyle(Theme.secondary)
            TextField(placeholder, text: text)
                .keyboardType(.decimalPad)
                .font(.system(size: 14, design: .monospaced))
                .multilineTextAlignment(.center)
                .padding(8)
                .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .frame(width: 90)
            Text(unit)
                .font(.system(size: 12))
                .foregroundStyle(Theme.tertiary)
            Spacer(minLength: 0)
            Button(action: onWrite) {
                Text("写入")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Theme.brand)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Theme.brand.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(PressableStyle(scale: 0.95, brightness: 0))
        }
    }

    private var boardTypeText: String {
        switch t1?.boardType ?? 0 {
        case 1: return "蚂蚁保护板"
        case 2: return "彦阳保护板"
        case 3: return "极空保护板"
        case 4: return "嘉佰达保护板"
        default: return t1.map { $0.boardType > 0 ? "类型\($0.boardType)" : "--" } ?? "--"
        }
    }

    private var matchCodeCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("匹配码")
                    .font(Theme.headline)
                    .foregroundStyle(Theme.label)
                Text("设备的 6 位数字密码（官方默认 888888，部分设备由小程序登录后服务器下发）。设备报「匹配码错误」时在这里填入正确密码。")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextField("888888", text: $matchCodeInput)
                    .keyboardType(.numberPad)
                    .font(.system(size: 18, weight: .bold, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .padding(10)
                    .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Button {
                    let digits = matchCodeInput.filter { $0.isNumber }
                    guard digits.count == 6 else { return }
                    store.clearError()
                    if let remoteDevice {
                        CloudBoxStore.shared.updateSuniuMatchCode(digits, for: remoteDevice)
                        store.appendUserNote("已提交远程匹配码")
                    } else {
                        store.matchCodeText = digits
                        store.appendUserNote("匹配码已更新，下个轮询周期生效")
                    }
                } label: {
                    Text("保存匹配码")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.brand)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Theme.brand.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                .disabled(matchCodeInput.filter { $0.isNumber }.count != 6)
            }
        }
    }

    // MARK: - 小组件

    private func infoTile(_ label: String, _ value: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.label)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.tertiary)
        }
        .frame(maxWidth: .infinity)
    }

    private func tile(_ label: String, _ value: String, color: Color) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func infoRow(_ title: String, _ value: String, tint: Color = Theme.label, showsDivider: Bool = true) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.secondary)
                Spacer(minLength: 8)
                Text(value)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
                    .multilineTextAlignment(.trailing)
            }
            .padding(.vertical, 9)
            if showsDivider { Divider().opacity(0.5) }
        }
    }
}

/// 远程速牛计量详情页（云盒链路）：轮询由固件执行，数据经 CloudBoxStore 回放
struct RemoteSuniuMeterDetailView: View {
    let device: CloudBoxDevice
    @ObservedObject private var cloudBox = CloudBoxStore.shared

    var body: some View {
        SuniuMeterDetailView(store: cloudBox.remoteSuniuStore, remoteDevice: device,
                             remoteConnected: cloudBox.isConnected(to: device),
                             remoteUpdatedAt: cloudBox.lastRealtimeAt)
    }
}
