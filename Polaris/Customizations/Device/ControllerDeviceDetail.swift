import SwiftUI
#if POLARIS_FULL_RUNTIME
import PolarisInstrumentRuntime

/// Same overview / settings separation as the protection board and meter.
@MainActor
struct PolarisControllerOverview: View {
    let session: PolarisInstrumentSession
    let scanOnEntry: Bool
    @State private var showSettings = false
    @State private var initialScanHandled = false
    @State private var scanSettings = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { timeline in
            let readings = session.controllerReadings(now: timeline.date)
            let temps = session.controllerTemperatures(now: timeline.date)
            ScrollView(showsIndicators: false) {
                AppleProDeviceDetailStack {
                    AppleProDeviceSection(title: "实时数据")
                    AppleCard(padding: 16) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Label("实时车速", systemImage: "speedometer")
                                    .font(Theme.headline).foregroundStyle(Theme.label)
                                Spacer()
                                StatusPill(text: session.controllerConnected ? "已连接" : (session.controllerActive ? "连接中" : "未连接"),
                                           color: session.controllerConnected ? AppleProColors.charge : (session.controllerActive ? AppleProColors.warning : Theme.secondary),
                                           pulsing: session.controllerActive)
                            }
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(format(readings.speed, "%.1f"))
                                    .scaledFont(48, weight: .bold, design: .rounded)
                                    .monospacedDigit().foregroundStyle(Theme.brand)
                                Text("km/h").font(Theme.caption).foregroundStyle(Theme.secondary)
                                Spacer()
                            }
                            Text(session.controllerConnected ? (readings.speed == nil ? "等待实时数据" : session.controllerStatus) : session.controllerStatus)
                                .font(Theme.caption).foregroundStyle(Theme.secondary)
                        }
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        MetricCard(icon: "bolt.fill", iconColor: AppleProColors.warning, title: "实时功率", value: format(readings.power, "%.0f"), unit: "W", valueColor: AppleProColors.warning)
                        MetricCard(icon: "battery.100", iconColor: Theme.brand, title: "总电压", value: format(readings.voltage, "%.2f"), unit: "V", valueColor: Theme.brand)
                        MetricCard(icon: "gauge", iconColor: AppleProColors.action, title: "实时电流", value: format(readings.current, "%.1f"), unit: "A", valueColor: AppleProColors.action)
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
                        MetricCard(icon: "thermometer.medium", iconColor: tempColor(temps.controllerTempC), title: "控制器温度", value: formatTemp(temps.controllerTempC), unit: "℃", valueColor: tempColor(temps.controllerTempC))
                        MetricCard(icon: "flame", iconColor: tempColor(temps.motorTempC), title: "电机温度", value: formatTemp(temps.motorTempC), unit: "℃", valueColor: tempColor(temps.motorTempC))
                    }
                    AppleProDeviceSection(title: "连接信息")
                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("连接信息", systemImage: DeviceKind.controllerIcon).font(Theme.headline)
                            infoRow("设备名称", session.controllerName.isEmpty ? "未选择" : session.controllerName)
                            infoRow("控制器协议", session.controllerProtocol)
                            infoRow("连接状态", session.controllerStatus)
                            if session.controllerActive {
                                Button("断开连接", role: .destructive) { session.disconnectController() }
                                    .font(Theme.headline).frame(maxWidth: .infinity, minHeight: 44)
                            } else {
                                Button("连接设置") { openSettings(scan: false) }
                                    .font(Theme.headline).frame(maxWidth: .infinity, minHeight: 44)
                            }
                        }
                    }
                }

            }
        }
        .background(Theme.groupedBackground)
        .navigationTitle("控制器")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { openSettings(scan: false) } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("控制器设置")
            }
        }
        .onAppear {
            guard !initialScanHandled else { return }
            initialScanHandled = true
            if scanOnEntry { openSettings(scan: true) }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                PolarisControllerDeviceDetail(session: session, scanOnEntry: scanSettings)
            }
            .presentationDetents([.large])
        }
    }

    private func openSettings(scan: Bool) {
        scanSettings = scan
        showSettings = true
    }

    private func format(_ value: Double?, _ pattern: String) -> String {
        guard let value, value.isFinite else { return "--" }
        return String(format: pattern, value)
    }

    private func formatTemp(_ value: Int?) -> String {
        guard let value else { return "--" }
        return "\(value)"
    }

    private func tempColor(_ value: Int?) -> Color {
        guard let value else { return Theme.secondary }
        if value >= 95 { return AppleProColors.danger }
        if value >= 75 { return AppleProColors.warning }
        return AppleProColors.action
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(Theme.caption).foregroundStyle(Theme.secondary)
            Spacer(minLength: 8)
            Text(value).font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.label)
                .multilineTextAlignment(.trailing)
        }
    }
}
#endif
