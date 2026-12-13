import SwiftUI

/// 蓝宝计量模块详情页：
/// 数据源状态条 + SOC 环 + 表1 实时网格 + 设备信息（表2）+ 设备设置（校准/清记录/重启）+ 匹配码。
struct BlueBabeMeterDetailView: View {
    @EnvironmentObject private var ble: DeviceBLEManager
    @ObservedObject var store: BlueBabeMeterStore

    @State private var showSettings = false
    @State private var showMatchCode = false
    @State private var toast = ""
    @State private var showVoltageInput = false
    @State private var showCurrentInput = false
    @State private var voltageInput = ""
    @State private var currentInput = ""
    @State private var matchCodeInput = ""

    private var connected: Bool { ble.isConnected(.meterBlueBabe) }
    private var t1: BlueBabeTable1? { store.table1 }

    var body: some View {
        ScrollView(showsIndicators: false) {
            AppleProDeviceDetailStack(bottom: 48) {
                headerRow
                sourceBar
                AppleProDeviceSection(title: "电池概览")
                heroCard
                AppleProDeviceSection(title: "实时指标")
                realtimeGrid
                AppleProDeviceSection(title: "电池与设备信息")
                batteryInfoCard
                deviceInfoCard
                if !store.logs.isEmpty { logCard }
            }
        }
        .background(Theme.groupedBackground)
        .navigationTitle("蓝宝计量")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    store.isPolling ? store.stopPolling() : store.startPolling()
                } label: {
                    Image(systemName: store.isPolling ? "pause.circle" : "play.circle")
                }
                Button {
                    matchCodeInput = store.matchCodeText
                    showMatchCode = true
                } label: {
                    Image(systemName: "lock.rotation")
                }
                .accessibilityLabel("匹配码")
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("设备设置")
            }
        }
        .onAppear {
            if connected { store.attach(ble); store.startPolling() }
        }
        .onDisappear {
            if ble.isConnected(.meterBlueBabe) { return }
            store.stopPolling()
            store.deactivate()
        }
        .sheet(isPresented: $showSettings) { settingsSheet }
        .sheet(isPresented: $showMatchCode) { matchCodeSheet }
        .alert("电压校准", isPresented: $showVoltageInput) {
            TextField("当前总电压 (V)", text: $voltageInput)
            Button("确定") {
                Task { toast = await store.calibrateVoltage(Double(voltageInput) ?? 0) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("校准电量计采集的当前电池总电压（mV 精度，出厂已校准，偏差大时才需重校）")
        }
        .alert("充电电流校准", isPresented: $showCurrentInput) {
            TextField("当前电流 (A)", text: $currentInput)
            Button("确定") {
                Task { toast = await store.calibrateChargeCurrent(Double(currentInput) ?? 0) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("校准电流磁环采集电流；安装磁环首次使用需先做空载电流校准")
        }
        .overlay(alignment: .bottom) {
            if !toast.isEmpty {
                Text(toast)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.78), in: Capsule())
                    .padding(.bottom, 24)
                    .onAppear {
                        Task {
                            try? await Task.sleep(nanoseconds: 2_000_000_000)
                            toast = ""
                        }
                    }
            }
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(ble.connectedDevice(for: .meterBlueBabe)?.displayName ?? "蓝宝计量模块")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(Theme.label)
                .lineLimit(1)
            Spacer(minLength: 8)
            StatusPill(
                text: connected ? "已连接" : "未连接",
                color: connected ? Theme.green : Theme.secondary,
                pulsing: connected
            )
        }
    }

    /// 数据源状态条：连接状态切换 / 读取失败一目了然
    private var sourceBar: some View {
        AppleCard(padding: 12) {
            HStack(spacing: 10) {
                Image(systemName: statusIcon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(statusColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusText)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.label)
                    if let error = store.lastError {
                        Text(error)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.red)
                    } else if let snap = store.snapshot, !connected {
                        Text("数据缓存于 \(snap.updatedAt.formatted(date: .omitted, time: .shortened))")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.secondary)
                    } else {
                        Text(connected ? "每 0.4s 轮询表1实时数据" : "连接设备后开始读取 BMS 数据")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.secondary)
                    }
                }
                Spacer()
                if connected {
                    StatusPill(text: "实时", color: Theme.green, pulsing: true)
                } else if store.snapshot != nil {
                    StatusPill(text: "缓存", color: Theme.orange, pulsing: false)
                }
            }
        }
    }

    private var statusIcon: String {
        if let error = store.lastError, connected { return "exclamationmark.triangle.fill" }
        if connected { return "dot.radioworld.left.and.right" }
        return store.snapshot != nil ? "clock.arrow.circlepath" : "antenna.radiowaves.left.and.right.slash"
    }

    private var statusColor: Color {
        if store.lastError != nil, connected { return Theme.red }
        return connected ? Theme.green : Theme.secondary
    }

    private var statusText: String {
        if connected {
            return store.lastError == nil ? "计量模块实时数据" : "读取异常"
        }
        return store.snapshot != nil ? "设备已断开，显示最后缓存" : "未连接计量模块"
    }

    // MARK: - Hero（SOC 环 + 状态）

    private var heroCard: some View {
        let soc = t1?.meterSOC
        let status = t1?.batteryStatus ?? "--"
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
                                Text(String(format: "%.0f", soc))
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
                        Text(connected ? "电池状态：\(status)" : "未连接")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.secondary)
                    }
                }
                .frame(width: 180, height: 180)
                .padding(.vertical, 22)

                Divider().opacity(0.6)

                HStack(spacing: 0) {
                    infoCell("剩余容量",
                             t1?.remainCapacity.flatMap { String(format: "%.2f", $0) } ?? "--",
                             t1?.remainCapacity != nil ? "Ah" : nil)
                    separator
                    infoCell("剩余续航",
                             t1?.remainingMileage.flatMap { String(format: "%.0f", $0) } ?? "--",
                             t1?.remainingMileage != nil ? "km" : nil)
                    separator
                    infoCell("充满还需",
                             t1?.remainFullChargeTime.flatMap { String(format: "%.1f", $0) } ?? "--",
                             t1?.remainFullChargeTime != nil ? "h" : nil)
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 8)
            }
        }
    }

    private var socGradient: LinearGradient {
        LinearGradient(
            colors: [Color(hex: 0xFDBA74), Color(hex: 0xF2730C)],
            startPoint: .top, endPoint: .bottom
        )
    }

    private var separator: some View {
        Rectangle()
            .fill(Theme.separator.opacity(0.5))
            .frame(width: 1, height: 34)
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

    // MARK: - 表1 实时网格

    private var realtimeGrid: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                Text("实时数据")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.label)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    metric("总电压", t1?.totalVoltage.map { String(format: "%.2f", $0) }, "V")
                    metric("总电流", t1?.totalCurrent.map { String(format: "%.2f", $0) }, "A")
                    metric("实时功率", t1?.realtimePower.map { String(format: "%.0f", $0) }, "W")
                    metric("当前温度", t1?.currentTemperature.map { String(format: "%.0f", $0) }, "°C")
                    metric("OCV 电量", t1?.ocvSoc.map { String(format: "%.1f", $0) }, "%")
                    metric("同步 BMS 电量", t1?.boardSyncedSoc.map { String(format: "%.1f", $0) }, "%")
                    metric("充电能量记录", t1?.chargeEnergy.map { String(format: "%.0f", $0) }, "Wh")
                    metric("放电能量记录", t1?.dischargeEnergy.map { String(format: "%.0f", $0) }, "Wh")
                    metric("总节能记录", t1?.totalEnergySaving.map { String(format: "%.2f", $0) }, "Wh")
                    metric("回收节能记录", t1?.recoveredEnergy.map { String(format: "%.0f", $0) }, "Wh")
                    metric("整车通信", t1?.vehicleCommStatus, nil)
                    metric("充电器信号", t1?.chargerSignal, nil)
                    metric("运行状态", t1?.runStatus, nil)
                    metric("电量计算方式", t1?.batteryCalcMethod, nil)
                    metric("BMS 类型", t1?.protectionBoard, nil)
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

    // MARK: - 电池信息（表2 电池配置 + 表1 电池状态）

    private var batteryInfoCard: some View {
        let t2 = store.table2
        return AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("电池信息")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.label)
                    Spacer()
                    if connected, t2 == nil {
                        Text("读取中…")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.secondary)
                    }
                }
                infoRow("电池类型", t2?.batteryType)
                infoRow("电池串数", t2?.batterySeriesCount.map { "\($0)" }, unit: "串")
                infoRow("电池容量", t2?.batteryCapacity.map { String(format: "%.3f", $0) }, unit: "Ah")
                infoRow("电池并联个数", t2?.batteryParallelCount.map { "\($0)" }, unit: "个")
                infoRow("电池循环次数", t2?.batteryCycleCount.map { "\($0)" }, unit: "次")
                infoRow("百公里耗能", t2?.energyPer100km.map { String(format: "%.2f", $0) }, unit: "kWh")
                infoRow("最高单串电压", t1?.highestCellVoltage.map { String(format: "%.3f", $0) }, unit: "V")
                infoRow("最低单串电压", t1?.lowestCellVoltage.map { String(format: "%.3f", $0) }, unit: "V")
                infoRow("电池压差", t1?.voltageDiff.map { String(format: "%.3f", $0) }, unit: "V")
                if let s1 = t2?.batterySerial1, !s1.isEmpty { infoRow("电池序列号1", s1) }
                if let s2 = t2?.batterySerial2, !s2.isEmpty { infoRow("电池序列号2", s2) }
                if let s3 = t2?.batterySerial3, !s3.isEmpty { infoRow("电池序列号3", s3) }
            }
        }
    }

    // MARK: - 设备信息（表2 设备标识）

    private var deviceInfoCard: some View {
        let t2 = store.table2
        return AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("设备信息")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.label)
                    Spacer()
                    if connected, t2 == nil {
                        Text("读取中…")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.secondary)
                    }
                }
                infoRow("设备序列号", t2?.serialNumber)
                infoRow("硬件版本", t2?.hardwareVersion)
                infoRow("软件版本", t2?.softwareVersion)
                infoRow("设备编码", t2?.deviceCode)
                infoRow("电量计算方式", t1?.batteryCalcMethod)
                infoRow("绑定设备", t1?.boundDeviceName)
                infoRow("绑定 MAC", t1?.boundDeviceMac)
                if let mac = t1?.deviceMac, !mac.isEmpty {
                    infoRow("设备 MAC", mac)
                }
            }
        }
    }

    private func infoRow(_ label: String, _ value: String?, unit: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
            Spacer(minLength: 8)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value ?? "--")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(value == nil ? Theme.tertiary : Theme.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let unit, value != nil {
                    Text(unit)
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.tertiary)
                }
            }
        }
    }

    private var logCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("通信日志")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.label)
                ForEach(Array(store.logs.suffix(12).enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: - 设置弹窗

    private var settingsSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("校准")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Theme.label)
                            settingButton("电压校准", subtitle: "校准电量计采集的当前电池总电压") {
                                showVoltageInput = true
                            }
                            settingButton("充电电流校准", subtitle: "校准电流磁环采集电流") {
                                showCurrentInput = true
                            }
                            settingButton("空载电流校准", subtitle: "未充电状态下校准零点") {
                                Task { toast = await store.calibrateNoLoadCurrent() }
                            }
                        }
                    }
                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("能量记录")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Theme.label)
                            settingButton("清除充电能量记录", subtitle: "不可恢复，谨慎操作") {
                                Task { toast = await store.clearEnergyRecord(charge: true) }
                            }
                            settingButton("清除放电能量记录", subtitle: "不可恢复，谨慎操作") {
                                Task { toast = await store.clearEnergyRecord(charge: false) }
                            }
                        }
                    }
                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("设备")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Theme.label)
                            settingButton("设备重启", subtitle: "重启后需重新连接", tint: Theme.red) {
                                Task { toast = await store.restartDevice() }
                            }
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
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showSettings = false } }
            }
        }
        .presentationDetents([.medium])
    }

    private func settingButton(_ title: String, subtitle: String, tint: Color = Theme.brand, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(tint)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(10)
            .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
        .disabled(!connected)
        .opacity(connected ? 1 : 0.45)
    }

    private var matchCodeSheet: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("输入设备的 6 位数字匹配码（出厂默认 666666）。连接后设备会主动推送匹配码首包并自动捕获覆盖")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                TextField("666666", text: $matchCodeInput)
                    .keyboardType(.numberPad)
                    .font(.system(size: 22, weight: .bold, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .padding(12)
                    .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 24)
                if !connected {
                    Text("设备未连接时修改将在下次连接生效")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiary)
                }
                Spacer()
            }
            .padding(.top, 24)
            .background(Theme.groupedBackground)
            .navigationTitle("匹配码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        let digits = matchCodeInput.filter { $0.isNumber }
                        guard digits.count == 6 else { return }
                        store.matchCodeText = digits
                        showMatchCode = false
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
