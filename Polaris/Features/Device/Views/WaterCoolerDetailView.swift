import SwiftUI
import UIKit

/// 水冷设备详情页（潘驴科技 FFE0/FFE1 Modbus RTU 实时监控 + 四模式切换 + 日志导出）。
struct WaterCoolerDetailView: View {
    @EnvironmentObject private var ble: DeviceBLEManager
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var store: WaterCoolerStore

    @State private var showSettings = false
    @State private var fixedSpeedDraft: Double = 100
    @State private var isEditingFixedSpeed = false
    @State private var showAllCharacteristics = false
    @State private var exportURL: URL?
    @State private var showShareSheet = false
    @State private var copyToast = false

    private var connected: Bool { ble.isConnected(.waterCooler) }

    private var statusColor: Color {
        guard connected else { return Theme.secondary }
        if let temp = store.temperatureC, temp >= 85 { return AppleProColors.danger }
        if (store.outputPercent ?? 0) > 0 { return AppleProColors.charge }
        return PolarisDeviceStyle.waterCoolerTint
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            AppleProDeviceDetailStack(bottom: 48) {
                headerRow
                AppleProDeviceSection(title: "实时监控")
                heroTemperatureCard
                outputAndRPMCard
                AppleProDeviceSection(title: "模式切换")
                modeSwitchCard
                if store.currentMode == .constantSpeed {
                    fixedSpeedCard
                }
                if store.startTempC != nil || store.fullSpeedTempC != nil {
                    AppleProDeviceSection(title: "设备温控参数")
                    tempParamsCard
                }
            }
        }
        .background(Theme.groupedBackground)
        .navigationTitle("水冷")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    store.refreshAllNow()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("刷新水冷数据")
                .disabled(!connected)

                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("水冷设置与日志")
            }
        }
        .onAppear {
            store.attach(ble)
            fixedSpeedDraft = Double(store.fixedSpeedPercent)
        }
        .onChange(of: store.fixedSpeedPercent) { _, newValue in
            if !isEditingFixedSpeed {
                fixedSpeedDraft = Double(newValue)
            }
        }
        .sheet(isPresented: $showSettings) {
            settingsSheet
        }
        .sheet(isPresented: $showShareSheet) {
            if let exportURL {
                WaterCoolerShareSheet(items: [exportURL])
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = store.controlToast {
                toastPill(toast)
            } else if copyToast {
                toastPill("已复制全部水冷日志到剪贴板")
            }
        }
        .animation(Motion.gated(.easeOut(duration: 0.2)), value: store.controlToast)
        .animation(Motion.gated(.easeOut(duration: 0.2)), value: copyToast)
    }

    // MARK: - 顶栏

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ble.connectedDevice(for: .waterCooler)?.displayName ?? (store.deviceName.isEmpty ? "潘驴水冷" : store.deviceName))
                    .scaledFont(24, weight: .bold)
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                Text(store.currentMode.map { "当前：\($0.title)" } ?? "潘驴科技 · 实时监控与四模式控制")
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 8)
            StatusPill(
                text: connected ? "已连接" : "未连接",
                color: connected ? AppleProColors.charge : Theme.secondary,
                pulsing: connected
            )
        }
    }

    // MARK: - 温度核心仪表卡

    private var heroTemperatureCard: some View {
        AppleCard(padding: 20) {
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .stroke(Theme.surfaceAlt, lineWidth: 10)
                    Circle()
                        .trim(from: 0, to: temperatureArcProgress)
                        .stroke(
                            AngularGradient(
                                colors: [PolarisDeviceStyle.waterCoolerTint, AppleProColors.charge, AppleProColors.warning],
                                center: .center
                            ),
                            style: StrokeStyle(lineWidth: 10, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .animation(Motion.gated(.easeOut(duration: 0.35)), value: temperatureArcProgress)

                    VStack(spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(store.temperatureC.map { String(format: "%.1f", $0) } ?? "--")
                                .scaledFont(46, weight: .bold, design: .rounded)
                                .monospacedDigit()
                                .foregroundStyle(Theme.label)
                            Text("°C")
                                .scaledFont(18, weight: .semibold, design: .rounded)
                                .foregroundStyle(Theme.secondary)
                        }
                        Text("当前运行状态")
                            .scaledFont(11, weight: .medium)
                            .foregroundStyle(Theme.tertiary)
                        Text(connected ? store.runningStatusText : "未连接")
                            .scaledFont(12, weight: .bold)
                            .foregroundStyle(statusColor)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(statusColor.opacity(0.14), in: Capsule())
                    }
                }
                .frame(width: 184, height: 184)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var temperatureArcProgress: CGFloat {
        guard let temp = store.temperatureC else { return 0 }
        let normalized = (temp - 10.0) / 70.0
        return CGFloat(min(max(normalized, 0.04), 1.0))
    }

    // MARK: - 当前输出 % 与平均转速 RPM

    private var outputAndRPMCard: some View {
        let outputPct = store.outputPercent
        let rpm = store.averageRPM
        let ratio = CGFloat(min(max(Double(outputPct ?? 0) / 100.0, 0), 1))

        return AppleCard(padding: 16) {
            VStack(spacing: 14) {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill((outputPct ?? 0) > 0 ? AppleProColors.charge : AppleProColors.warning)
                                .frame(width: 7, height: 7)
                            Text("当前输出")
                                .scaledFont(12, weight: .semibold)
                                .foregroundStyle(Theme.secondary)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(outputPct.map { "\($0)" } ?? "--")
                                .scaledFont(28, weight: .bold, design: .rounded)
                                .monospacedDigit()
                                .foregroundStyle(Theme.label)
                            Text("%")
                                .scaledFont(14, weight: .semibold)
                                .foregroundStyle(Theme.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Rectangle()
                        .fill(Theme.separator)
                        .frame(width: 1, height: 42)
                        .padding(.horizontal, 12)

                    VStack(alignment: .trailing, spacing: 4) {
                        HStack(spacing: 5) {
                            Text("平均转速")
                                .scaledFont(12, weight: .semibold)
                                .foregroundStyle(Theme.secondary)
                            Circle()
                                .fill((rpm ?? 0) > 0 ? PolarisDeviceStyle.waterCoolerTint : AppleProColors.warning)
                                .frame(width: 7, height: 7)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(rpm.map { "\($0)" } ?? "--")
                                .scaledFont(28, weight: .bold, design: .rounded)
                                .monospacedDigit()
                                .foregroundStyle(Theme.label)
                            Text("RPM")
                                .scaledFont(13, weight: .semibold, design: .rounded)
                                .foregroundStyle(Theme.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Theme.surfaceAlt)
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [PolarisDeviceStyle.waterCoolerTint, AppleProColors.charge],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(ratio > 0 ? 10 : 0, geo.size.width * ratio))
                            .animation(Motion.gated(.easeOut(duration: 0.3)), value: ratio)
                    }
                }
                .frame(height: 12)
            }
        }
    }

    // MARK: - 四模式切换

    private var modeSwitchCard: some View {
        AppleCard(padding: 14) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                ForEach(PanlvWaterCoolerMode.displayOrder) { mode in
                    let active = store.currentMode == mode
                    Button {
                        Task { await store.switchMode(mode) }
                    } label: {
                        VStack(spacing: 8) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(active ? AppleProColors.warning : Theme.surfaceAlt)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .strokeBorder(active ? AppleProColors.warning.opacity(0.6) : Theme.separator.opacity(0.4), lineWidth: 1)
                                    )
                                    .shadow(color: active ? AppleProColors.warning.opacity(0.32) : .clear, radius: 8, y: 3)
                                Image(systemName: mode.symbol)
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(active ? AppleProColors.readableInk(on: AppleProColors.warning, scheme: colorScheme) : Theme.secondary)
                            }
                            .frame(height: 56)

                            Text(mode.title)
                                .scaledFont(11.5, weight: active ? .bold : .medium)
                                .foregroundStyle(active ? AppleProColors.warning : Theme.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                    .buttonStyle(PressableStyle(scale: 0.94, brightness: 0))
                    .disabled(!connected || store.isBusyCommand)
                }
            }
        }
    }

    // MARK: - 定速模式目标输出滑杆

    private var fixedSpeedCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("定速目标输出", systemImage: "fanblades.fill")
                        .scaledFont(14, weight: .semibold)
                        .foregroundStyle(Theme.label)
                    Spacer()
                    Text("\(Int(fixedSpeedDraft.rounded()))%")
                        .scaledFont(15, weight: .bold, design: .rounded)
                        .monospacedDigit()
                        .foregroundStyle(PolarisDeviceStyle.waterCoolerTint)
                }

                Slider(
                    value: $fixedSpeedDraft,
                    in: 0...100,
                    step: 5,
                    onEditingChanged: { editing in
                        isEditingFixedSpeed = editing
                        if !editing {
                            let target = Int(fixedSpeedDraft.rounded())
                            Task { await store.setFixedSpeed(target) }
                        }
                    }
                )
                .tint(PolarisDeviceStyle.waterCoolerTint)
                .disabled(!connected || store.isBusyCommand)

                HStack(spacing: 8) {
                    ForEach([0, 25, 50, 75, 100], id: \.self) { pct in
                        let selected = store.fixedSpeedPercent == pct
                        Button {
                            fixedSpeedDraft = Double(pct)
                            Task { await store.setFixedSpeed(pct) }
                        } label: {
                            Text(pct == 0 ? "停止" : "\(pct)%")
                                .scaledFont(12, weight: .semibold, design: .rounded)
                                .frame(maxWidth: .infinity)
                                .frame(height: 32)
                                .foregroundStyle(selected ? AppleProColors.readableInk(on: PolarisDeviceStyle.waterCoolerTint, scheme: colorScheme) : Theme.label)
                                .background(
                                    selected ? PolarisDeviceStyle.waterCoolerTint : Theme.surfaceAlt,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableStyle(scale: 0.95, brightness: 0))
                        .disabled(!connected || store.isBusyCommand)
                    }
                }
            }
        }
    }

    // MARK: - 温控参数摘要

    private var tempParamsCard: some View {
        AppleCard(padding: 14) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                paramTile("启动温度", store.startTempC.map { "\($0)°C" } ?? "--", PolarisDeviceStyle.waterCoolerTint)
                paramTile("全速温度", store.fullSpeedTempC.map { "\($0)°C" } ?? "--", AppleProColors.warning)
                paramTile("关闭温度", store.stopTempC.map { "\($0)°C" } ?? "--", AppleProColors.danger)
                paramTile("初始转速", store.initialSpeedPercent.map { "\($0)%" } ?? "--", AppleProColors.charge)
            }
        }
    }

    private func paramTile(_ title: String, _ value: String, _ tint: Color) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .scaledFont(15, weight: .bold, design: .rounded)
                .monospacedDigit()
                .foregroundStyle(tint)
            Text(title)
                .scaledFont(10.5, weight: .medium)
                .foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .background(Theme.surfaceAlt.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 设置与调试日志弹窗

    private var settingsSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("平均转速换算标定")
                                .font(Theme.headline)
                                .foregroundStyle(Theme.label)
                            HStack {
                                Text("100% 满速额定转速")
                                    .font(Theme.caption)
                                    .foregroundStyle(Theme.secondary)
                                Spacer()
                                Text("\(store.ratedMaxRPM) RPM")
                                    .scaledFont(14, weight: .bold, design: .rounded)
                                    .monospacedDigit()
                                    .foregroundStyle(PolarisDeviceStyle.waterCoolerTint)
                            }
                            Stepper(value: $store.ratedMaxRPM, in: 1000...30000, step: 500) {
                                Text("按水泵/风扇额定满速微调")
                                    .font(Theme.caption)
                                    .foregroundStyle(Theme.tertiary)
                            }
                            Text("潘驴水冷 BLE 实时轮询仅上报温度与输出百分比，平均转速按「当前输出% × 满速额定 RPM」实时换算。")
                                .scaledFont(11)
                                .foregroundStyle(Theme.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("原始蓝牙日志（\(store.packetCount) 条）")
                                    .font(Theme.headline)
                                    .foregroundStyle(Theme.label)
                                Spacer()
                                Button("清空") { store.clearLogsOnly() }
                                    .font(Theme.caption)
                                    .foregroundStyle(AppleProColors.danger)
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                    .disabled(store.entries.isEmpty)
                            }
                            HStack(spacing: 10) {
                                Button {
                                    showSettings = false
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                        exportLogFile()
                                    }
                                } label: {
                                    Label("导出 .txt", systemImage: "square.and.arrow.up")
                                        .scaledFont(13, weight: .semibold)
                                        .frame(maxWidth: .infinity)
                                        .frame(minHeight: 44)
                                        .foregroundStyle(AppleProColors.readableInk(on: PolarisDeviceStyle.waterCoolerTint, scheme: colorScheme))
                                        .background(PolarisDeviceStyle.waterCoolerTint, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .disabled(store.entries.isEmpty && store.characteristics.isEmpty)

                                Button {
                                    UIPasteboard.general.string = store.buildExportText()
                                    copyToast = true
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copyToast = false }
                                } label: {
                                    Label("复制日志", systemImage: "doc.on.doc")
                                        .scaledFont(13, weight: .semibold)
                                        .frame(maxWidth: .infinity)
                                        .frame(minHeight: 44)
                                        .foregroundStyle(Theme.label)
                                        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .disabled(store.entries.isEmpty && store.characteristics.isEmpty)
                            }

                            if !store.entries.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(Array(store.entries.suffix(20).reversed())) { entry in
                                        Text(entry.formattedLine)
                                            .scaledFont(10, design: .monospaced)
                                            .foregroundStyle(Theme.secondary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                                .padding(8)
                                .background(Theme.surfaceAlt.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }
                    }

                    if connected {
                        Button(role: .destructive) {
                            ble.disconnect(.waterCooler)
                            showSettings = false
                        } label: {
                            Text("断开水冷连接")
                                .font(Theme.headline)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                        }
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                    }
                }
                .padding(.horizontal, Theme.page)
                .padding(.vertical, 12)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("水冷设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showSettings = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func toastPill(_ text: String) -> some View {
        ToastView(text: text)
            .padding(.bottom, 24)
            .transition(Motion.gatedTransition(.move(edge: .bottom).combined(with: .opacity)))
    }

    private func exportLogFile() {
        guard let url = store.writeExportFile() else { return }
        exportURL = url
        showShareSheet = true
    }
}

private struct WaterCoolerShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
