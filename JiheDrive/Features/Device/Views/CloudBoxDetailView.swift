import SwiftUI

/// 云盒远程设备的导航路由
enum CloudBoxRoute: Hashable {
    case current
}

/// 云盒远程设备详情页：连接中/已连接/未连接三态，展示远程计量与电池数据。
struct CurrentCloudBoxDetailView: View {
    @ObservedObject private var store = CloudBoxStore.shared

    var body: some View {
        Group {
            if let target = store.connectingDevice, !store.isConnected(to: target) {
                VStack(spacing: 10) {
                    ProgressView("正在连接 \(target.displayName)")
                    if store.recoveringDeviceConnection {
                        Text("正在恢复云盒连接")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.groupedBackground)
            } else if let device = store.activeDevice {
                detail(for: device)
                    .id([device.id, device.kind, String(store.activeSessionID ?? 0)])
            } else {
                ContentUnavailableView("云盒未连接蓝牙设备", systemImage: "antenna.radiowaves.left.and.right",
                                       description: Text(store.deviceStatusText))
            }
        }
    }

    @ViewBuilder
    private func detail(for device: CloudBoxDevice) -> some View {
        switch device.deviceKind {
        case .charger: RemoteChargerDetailView(device: device)
        case .chargerBenfu: RemoteBenfuChargerDetailView(device: device)
        case .meterZX: RemoteZxMeterDetailView(device: device)
        case .meterSuniu: RemoteSuniuMeterDetailView(device: device)
        default: CloudBoxDetailView(device: device)
        }
    }
}

/// 云盒远程设备详情：经 4G 云盒（WebSocket）连接 BLE 设备，hex 回传后由端侧协议解析器解码。
/// 充电器展示解析后的实时数据，其余类型展示原始帧。
struct CloudBoxDetailView: View {
    let device: CloudBoxDevice
    @ObservedObject private var store = CloudBoxStore.shared
    @State private var showRegisters = false
    @State private var showLogs = false

    private var rt: ChargerRealtime? { store.chargerRealtime }
    private var gateway: CloudBoxGateway? { store.currentGateway }
    private var accent: Color { device.deviceKind?.accent ?? Theme.brand }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                heroCard
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    realtimeContent
                }
                if !store.rawFrames.isEmpty { rawCard }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 48)
        }
        .background(Theme.groupedBackground)
        .navigationTitle(device.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .deviceDetailActions {
            Section("设备维护") {
                Button { showLogs = true } label: {
                    Label("通信日志", systemImage: "doc.text.magnifyingglass")
                }
            }
            Button(role: .destructive) {
                store.disconnectGatewayDevice()
            } label: {
                Label("断开连接", systemImage: "link.slash")
            }
            .disabled(store.deviceConnecting || !store.isConnected(to: device))
        }
        .sheet(isPresented: $showLogs) {
            DeviceCommunicationLogSheet(logs: store.logs)
        }
    }

    @ViewBuilder private var realtimeContent: some View {
        switch device.deviceKind {
        case .charger, .chargerBenfu:
            if store.deviceConnected && !store.isStale {
                if let rt = store.benfuRealtime {
                    AppleCard(padding: 16) {
                        HStack(spacing: 8) {
                            leadTile(String(format: "%.1f", rt.realtimeVoltage), "V", "输出电压", Theme.green)
                            leadTile(String(format: "%.1f", rt.realtimeCurrent), "A", "输出电流", Theme.brand)
                            leadTile(String(format: "%.0f", rt.realtimeVoltage * rt.realtimeCurrent), "W", "输出功率", Theme.orange)
                            leadTile(rt.statusText, "", "状态", accent)
                        }
                    }
                } else if rt != nil {
                    summaryCard
                    if showRegisters { registerCard }
                } else {
                    waitingCard
                }
            } else if store.deviceConnected {
                waitingCard
            }
        case .meterZX:
            if store.deviceConnected {
                if !store.isStale, let rt = store.zxRealtime {
                    AppleCard(padding: 16) {
                        HStack(spacing: 8) {
                            leadTile("\(rt.soc)", "%", "电量", Theme.green)
                            leadTile(String(format: "%.1f", rt.totalVoltage), "V", "总电压", Theme.brand)
                            leadTile(String(format: "%.1f", rt.meterCurrent ?? 0), "A", "电流", accent)
                        }
                    }
                } else {
                    waitingCard
                }
            }
        default:
            unsupportedCard
        }
    }

    /// 连接后数据未到/过期的等待占位：服务端会回放最近帧，通常一秒内上屏
    private var waitingCard: some View {
        AppleCard(padding: 16) {
            VStack(spacing: 8) {
                ProgressView()
                Text(store.lastRealtimeAt == nil ? "正在接收远程数据…" : "数据已过期，等待下一帧…")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                Text("云盒持续轮询设备，数据回传后立即显示。")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
    }

    // MARK: - 顶部卡片

    private var heroCard: some View {
        AppleCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(accent.opacity(0.14))
                        Image(systemName: device.deviceKind?.icon ?? "antenna.radiowaves.left.and.right")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                    .frame(width: 46, height: 46)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(device.displayName)
                            .font(Theme.headline)
                            .foregroundStyle(Theme.label)
                            .lineLimit(1)
                        Text("\(device.title) · 远程")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.secondary)
                    }

                    Spacer(minLength: 4)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        StatusPill(
                            text: store.deviceStatusText,
                            color: store.deviceConnected && !store.isStale ? Theme.green : Theme.secondary
                        )
                    }
                }

                HairLine()

                VStack(alignment: .leading, spacing: 6) {
                    infoRow("MAC", device.mac.isEmpty ? "--" : device.mac)
                    infoRow("网关", gatewayText)
                    if let status = store.lastStatus, !status.isEmpty, store.deviceConnected == false {
                        infoRow("提示", status)
                    }
                    if let error = store.lastError, !error.isEmpty {
                        infoRow("错误", error)
                    }
                }

            }
        }
    }

    private var gatewayText: String {
        guard let gw = gateway else { return "未发现" }
        let state = gw.online ? "在线" : "离线"
        let csq = gw.csq.map { " · CSQ \($0)" } ?? ""
        return "\(gw.gwId) · \(state)\(csq)"
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(Theme.tertiary)
                .frame(width: 36, alignment: .leading)
            Text(value)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Theme.secondary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
    }

    // MARK: - 充电机实时数据

    private var summaryCard: some View {
        AppleCard(padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 8) {
                    Text("实时数据")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.label)
                    Spacer(minLength: 4)
                    if let at = store.lastFrameAt {
                        Text("更新 \(timeText(at)) · 第 \(store.frameCount) 帧")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.tertiary)
                    }
                }

                if let rt = rt {
                    HStack(spacing: 8) {
                        leadTile(String(format: "%.0f", Double(rt.soc)), "%", "电池电量", Theme.green)
                        leadTile(String(format: "%.1f", rt.values["batteryVoltageRead"] ?? 0), "V", "电池电压", Theme.brand)
                        leadTile(String(format: "%.1f", abs(rt.values["outputCurrentRead"] ?? 0)), "A", "输出电流", accent)
                        leadTile(String(format: "%.0f", rt.values["outputPowerRead"] ?? 0), "W", "输出功率", Theme.orange)
                    }

                    HairLine()

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        metricCell("输入电压", rt, "inputVoltageRead", "V")
                        metricCell("输入电流", rt, "inputCurrentRead", "A")
                        metricCell("母线电压", rt, "busVoltageRead", "V")
                        metricCell("工作状态", rt, "workingStatusRead", "")
                        metricCell("充电模式", rt, "chargingModeRead", "")
                        metricCell("工作阶段", rt, "workStageRead", "")
                        metricCell("电池温度", rt, "batteryTemperatureRead", "℃")
                        metricCell("外壳温度", rt, "shellTemperatureRead", "℃")
                        metricCell("LLC MOS 温度", rt, "llcmosTemperatureRead", "℃")
                        metricCell("电池串数", rt, "baterryNumRead", "")
                        metricCell("最高单体", rt, "maxVoltageRead", "V")
                        metricCell("最低单体", rt, "minVoltageRead", "V")
                        metricCell("剩余充电时间", rt, "chargeTimeRead", "min")
                        metricCell("权限等级", rt, "currentAuthRead", "")
                        metricCell("累计充电容量", rt, "cumulativeChargingCapacityRead", "Ah")
                        metricCell("本次充电容量", rt, "thisChargingCapacityRead", "Ah")
                        metricCell("输入功率", rt, "inputPowerRead", "W")
                        metricCell("设定功率", rt, "setPowerRead", "W")
                        metricCell("风扇转速", rt, "fanSpeedRead", "RPM")
                        metricCell("LLC 频率", rt, "llcFrequencyRead", "KHz")
                    }

                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { showRegisters.toggle() }
                    } label: {
                        HStack {
                            Text(showRegisters ? "收起全部寄存器" : "全部寄存器（\(ChargerRealtimeTable.realtime.count - 3) 项）")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.brand)
                            Spacer()
                            Image(systemName: showRegisters ? "chevron.up" : "chevron.down")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.brand)
                        }
                    }
                    .buttonStyle(PressableStyle(scale: 0.99, brightness: 0))
                }
            }
        }
    }

    private var registerCard: some View {
        AppleCard(padding: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("全部寄存器")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.label)
                if let rt = rt {
                    ForEach(ChargerRealtimeTable.realtime.indices, id: \.self) { index in
                        let def = ChargerRealtimeTable.realtime[index]
                        if def.key != "protectionFlagRead" && def.key != "promptFlagRead" && def.key != "pushFlagRead" {
                            HStack(spacing: 8) {
                                Text(def.name)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.secondary)
                                Text(String(format: "0x%02X", def.offset))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(Theme.tertiary)
                                Spacer(minLength: 4)
                                Text(valueText(rt, def) + (def.unit.isEmpty ? "" : " \(def.unit)"))
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Theme.label)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
        }
    }

    private var unsupportedCard: some View {
        AppleCard(padding: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("远程数据帧")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.label)
                Text("\(device.title) 回传数据后，可在此查看原始数据帧。")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var rawCard: some View {
        let frames = Array(store.rawFrames.suffix(5).reversed())
        return AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("原始数据帧（最近 \(frames.count) 条）")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Theme.label)
                ForEach(frames.indices, id: \.self) { index in
                    Text(frames[index])
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - 小组件

    private func leadTile(_ value: String, _ unit: String, _ label: String, _ color: Color) -> some View {
        VStack(spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(unit)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
            }
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func metricCell(_ label: String, _ rt: ChargerRealtime, _ key: String, _ unit: String) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(valueText(rt, key) + (unit.isEmpty ? "" : " \(unit)"))
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.label)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func valueText(_ rt: ChargerRealtime, _ key: String) -> String {
        guard let value = rt.values[key] else { return "--" }
        guard let def = ChargerRealtimeTable.realtime.first(where: { $0.key == key }) else {
            return String(format: "%.1f", value)
        }
        return valueText(value, def)
    }

    private func valueText(_ rt: ChargerRealtime, _ def: ChargerRegDef) -> String {
        guard let value = rt.values[def.key] else { return "--" }
        return valueText(value, def)
    }

    private func valueText(_ value: Double, _ def: ChargerRegDef) -> String {
        if def.range >= 1000 { return String(format: "%.3f", value) }
        if def.range >= 100 { return String(format: "%.2f", value) }
        if def.range >= 10 { return String(format: "%.1f", value) }
        return String(format: "%.0f", value)
    }

    private func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }
}
