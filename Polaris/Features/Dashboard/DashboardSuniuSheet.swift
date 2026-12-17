#if canImport(NinebotDashCore)
import SwiftUI

@MainActor
struct DashboardSuniuReferenceRow: View {
    @ObservedObject private var ble = DeviceBLEManager.shared
    @State private var showing = false
    var body: some View {
        Button { showing = true } label: {
            DashboardReferenceRow(title: "外接控制器", subtitle: ble.suniuStatus, symbol: "cpu", accent: .lavender) {
                Text(ble.suniuBusy ? "详情" : "连接").font(.caption.weight(.semibold)).padding(8)
                    .background(BentoTokens.elevated, in: Capsule()).foregroundStyle(BentoTokens.actionInk)
            }
        }.buttonStyle(.plain).sheet(isPresented: $showing) { DashboardSuniuSheet() }
    }
}

@MainActor
private struct DashboardSuniuSheet: View {
    @ObservedObject private var ble = DeviceBLEManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?
    @State private var confirm = false
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: BentoTokens.spacing) {
                    DashboardReferenceGroup(title: "速牛控制器") {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(ble.suniuStatus).font(.subheadline.weight(.medium))
                            if ble.suniuBusy {
                                Button("断开连接", role: .destructive) { ble.stopSuniu() }
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            } else {
                                Button(ble.suniuScanning ? "停止扫描" : "扫描设备") {
                                    if ble.suniuScanning { ble.stopSuniuScan() }
                                    else { ble.startSuniuScan() }
                                }.buttonStyle(.borderedProminent).tint(BentoTokens.accentFill).foregroundStyle(BentoTokens.coloredInk)
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                ForEach(ble.suniuCandidates) { device in
                                    Button { selected = device.id; confirm = true } label: {
                                        HStack {
                                            Text(device.name)
                                            Spacer()
                                            Text("\(device.rssi) dBm").font(.caption)
                                            Image(systemName: "chevron.right")
                                        }
                                        .foregroundStyle(BentoTokens.text)
                                        .frame(minHeight: 44)
                                        .padding(.vertical, 4)
                                        .contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                }
                            }
                            Text("仅限静止台架验证。仅支持已识别的 FF00 标准控制器通道；不支持改名设备、灯具或其他协议。无自动连接，不修改控制参数。")
                                .font(.caption).foregroundStyle(BentoTokens.secondary)
                        }.padding(BentoTokens.cardInset)
                    }
                    if let reading = ble.suniuReading {
                        DashboardReferenceGroup(title: "只读实时数据") {
                            VStack(spacing: 8) {
                                LabeledContent("母线电压", value: String(format: "%.1f V", reading.voltage))
                                LabeledContent("母线电流", value: String(format: "%+.1f A", reading.current))
                                LabeledContent("母线功率", value: String(format: "%+.0f W", reading.power))
                                LabeledContent("电机转速", value: "\(reading.rpm) rpm")
                                Text("协议原始方向，未经实车校准。非电机输出功率。").font(.caption)
                            }.padding(BentoTokens.cardInset)
                        }
                    }
                }.padding(BentoTokens.pageInset)
            }.background(BentoTokens.canvas).foregroundStyle(BentoTokens.text)
                .navigationTitle("外接控制器").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .confirmationDialog("确认车辆静止并连接只读控制器？", isPresented: $confirm, titleVisibility: .visible, presenting: selected) { id in
            Button("连接") { ble.connectSuniu(id); selected = nil }
            Button("取消", role: .cancel) { selected = nil }
        }
        .onDisappear { ble.stopSuniuScan(); selected = nil }
    }
}
#endif
