import SwiftUI
import UIKit

/// 水冷设备详情页（常驻蓝牙 + 全服务/特征发现 + 原始报文日志导出）。
struct WaterCoolerDetailView: View {
    @EnvironmentObject private var ble: DeviceBLEManager
    @ObservedObject var store: WaterCoolerStore

    @State private var showAllCharacteristics = false
    @State private var exportURL: URL?
    @State private var showShareSheet = false
    @State private var copyToast = false

    private var connected: Bool { ble.isConnected(.waterCooler) }

    var body: some View {
        ScrollView(showsIndicators: false) {
            AppleProDeviceDetailStack(bottom: 48) {
                headerRow
                AppleProDeviceSection(title: "采集概览")
                overviewCard
                AppleProDeviceSection(title: "日志操作")
                actionsCard
                AppleProDeviceSection(title: "GATT 服务与特征")
                gattCard
                AppleProDeviceSection(title: "原始日志流（最新在前）")
                rawLogCard
            }
        }
        .background(Theme.groupedBackground)
        .navigationTitle("水冷")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    exportLogFile()
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("导出日志")
                .disabled(store.entries.isEmpty && store.characteristics.isEmpty)
            }
        }
        .onAppear {
            store.attach(ble)
        }
        .sheet(isPresented: $showShareSheet) {
            if let exportURL {
                WaterCoolerShareSheet(items: [exportURL])
            }
        }
        .overlay(alignment: .bottom) {
            if copyToast {
                Text("已复制全部水冷日志到剪贴板")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Theme.label.opacity(0.88), in: Capsule())
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: copyToast)
    }

    // MARK: - 顶栏

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ble.connectedDevice(for: .waterCooler)?.displayName ?? (store.deviceName.isEmpty ? "水冷设备" : store.deviceName))
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                Text("全特征自动订阅 · 原始报文落日志")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 8)
            StatusPill(
                text: connected ? "已连接" : "未连接",
                color: connected ? Theme.green : Theme.secondary,
                pulsing: connected
            )
        }
    }

    // MARK: - 概览卡

    private var overviewCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    metricBox(value: "\(store.services.count)", label: "服务", tint: PolarisDeviceStyle.waterCoolerTint)
                    metricBox(value: "\(store.characteristics.count)", label: "特征", tint: Theme.brand)
                    metricBox(value: "\(store.subscribedCount)", label: "已订阅", tint: Theme.green)
                    metricBox(value: "\(store.packetCount)", label: "累计报文", tint: Theme.orange)
                }
                if !store.advertisementSummary.isEmpty {
                    Text("广播：\(store.advertisementSummary)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("连接后会自动发现全部服务/特征、读取可读特征初值，并订阅所有通知通道；期间只读不写任何未知指令。运行水泵或调温几分钟后导出日志即可做协议解析。")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func metricBox(value: String, label: String, tint: Color) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .background(Theme.surfaceAlt.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 操作卡

    private var actionsCard: some View {
        AppleCard(padding: 14) {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    Button {
                        exportLogFile()
                    } label: {
                        Label("导出日志文件", systemImage: "square.and.arrow.up")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                            .foregroundStyle(.white)
                            .background(PolarisDeviceStyle.waterCoolerTint, in: RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous))
                    }
                    .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                    .disabled(store.entries.isEmpty && store.characteristics.isEmpty)

                    Button {
                        UIPasteboard.general.string = store.buildExportText()
                        copyToast = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copyToast = false }
                    } label: {
                        Label("复制全部", systemImage: "doc.on.doc")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                            .foregroundStyle(Theme.label)
                            .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous))
                    }
                    .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                    .disabled(store.entries.isEmpty && store.characteristics.isEmpty)
                }

                HStack(spacing: 10) {
                    Button {
                        store.readAllReadableCharacteristics()
                    } label: {
                        Label("重读全部可读特征", systemImage: "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 38)
                            .foregroundStyle(Theme.brand)
                            .background(Theme.brand.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous))
                    }
                    .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                    .disabled(!connected)

                    Button(role: .destructive) {
                        store.clearLogsOnly()
                    } label: {
                        Label("清空日志", systemImage: "trash")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 38)
                            .foregroundStyle(Theme.red)
                            .background(Theme.red.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous))
                    }
                    .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                    .disabled(store.entries.isEmpty)
                }
            }
        }
    }

    // MARK: - GATT 特征清单

    private var gattCard: some View {
        AppleCard(padding: 14) {
            if store.characteristics.isEmpty {
                Text("连接水冷设备后，这里会列出全部发现的 Service 与 Characteristic。")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    let visible = showAllCharacteristics ? store.characteristics : Array(store.characteristics.prefix(8))
                    ForEach(visible) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text("\(item.serviceUUID) / \(item.characteristicUUID)")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Theme.label)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if item.isNotifying {
                                    Text("订阅中")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(Theme.green)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Theme.green.opacity(0.12), in: Capsule())
                                }
                            }
                            Text("属性：\(item.properties) · 收包 \(item.lastCount) 次")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.secondary)
                            if !item.lastHex.isEmpty {
                                Text(item.lastHex)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(Theme.tertiary)
                                    .lineLimit(2)
                            }
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.surfaceAlt.opacity(0.55), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    if store.characteristics.count > 8 {
                        Button(showAllCharacteristics ? "收起部分特征" : "展开全部 \(store.characteristics.count) 个特征") {
                            showAllCharacteristics.toggle()
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.brand)
                    }
                }
            }
        }
    }

    // MARK: - 原始日志流

    private var rawLogCard: some View {
        AppleCard(padding: 14) {
            if store.entries.isEmpty {
                Text("暂无采集日志。请先在设备页连接你的水冷蓝牙设备。")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("当前共 \(store.entries.count) 条（页面预览最近 80 条，导出文件含全量日志）")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiary)
                    ForEach(store.entries.suffix(80).reversed()) { entry in
                        Text(entry.formattedLine)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Theme.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 2)
                        Divider().opacity(0.35)
                    }
                }
            }
        }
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
