import SwiftUI
import Combine

/// 远程设备（云盒）入口卡：放在「设备页 → 设备设置」里。
/// 卡片上保留总开关，点卡片打开配置信息弹层（连接状态 / 网关 / 令牌 / 当前远程设备）。
/// 扫描与断开连接统一在设备页扫描弹窗的「远程云盒」分区操作。
struct CloudBoxSettingsCard: View {
    var onOpenDevice: (() -> Void)? = nil
    @Environment(\.selectMainTab) private var selectMainTab
    private let store = CloudBoxStore.shared
    @AppStorage(CloudBoxConfig.enabledKey) private var enabled = false
    @State private var showConfiguration = false
    @State private var openDeviceAfterDismiss = false
    @State private var connected = CloudBoxStore.shared.deviceConnected
    @State private var currentDevice = CloudBoxStore.shared.activeDevice

    var body: some View {
        AppleCard(padding: 14) {
            HStack(spacing: 12) {
                Button {
                    showConfiguration = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.brand)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("远程设备")
                                .font(Theme.headline)
                                .foregroundStyle(Theme.label)
                            Text(entryStatus)
                                .font(Theme.caption)
                                .foregroundStyle(Theme.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("远程设备配置")

                Toggle("", isOn: $enabled)
                    .labelsHidden()
                    .tint(Theme.brand)
            }
        }
        .sheet(isPresented: $showConfiguration, onDismiss: {
            guard openDeviceAfterDismiss else { return }
            openDeviceAfterDismiss = false
            handleOpenDevice()
        }) {
            CloudBoxConfigurationSheet {
                openDeviceAfterDismiss = true
                showConfiguration = false
            }
        }
        .onReceive(store.$deviceConnected.removeDuplicates()) { connected = $0 }
        .onReceive(store.$activeDevice.removeDuplicates()) { currentDevice = $0 }
    }

    private func handleOpenDevice() {
        if let onOpenDevice { onOpenDevice() } else { selectMainTab(.device) }
    }

    private var entryStatus: String {
        if !enabled { return "已关闭 · 开启后可查看配置" }
        if connected, let currentDevice { return "已连接 · \(currentDevice.displayName)" }
        return "已开启 · 点开查看配置信息"
    }
}

/// 远程设备配置信息弹层：只展示状态与配置项（开关、连线、网关、令牌、当前远程设备）；
/// 扫描、断开/切换远程设备都在设备页扫描弹窗里操作。
private struct CloudBoxConfigurationSheet: View {
    let openDevice: () -> Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = CloudBoxStore.shared
    @AppStorage(CloudBoxConfig.enabledKey) private var enabled = false
    @AppStorage(CloudBoxConfig.tokenKey) private var token = ""
    @State private var path: [Page] = []
    @State private var detent: PresentationDetent = .medium
    @State private var tokenDraft = ""

    private enum Page: Hashable { case token }

    private var gatewayOnline: Bool { store.isLoggedIn && store.currentGateway?.online == true }

    private var gatewayStatus: String {
        if store.isConnecting { return "连接中" }
        if gatewayOnline { return "在线" }
        if store.isLoggedIn { return "等待上线" }
        return "未连接"
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    statusHero
                    if enabled {
                        if !store.isLoggedIn || !gatewayOnline { gatewayCard }
                        deviceSection
                    } else {
                        disabledHint
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("远程设备")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("访问令牌") {
                        tokenDraft = token
                        path.append(.token)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .token: tokenPage
                }
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
    }

    // MARK: - 主页面卡片

    private var statusColor: Color {
        if store.isConnecting { return Theme.orange }
        if gatewayOnline { return Theme.green }
        return Theme.secondary
    }

    private var heroStatus: String {
        if !enabled { return "关闭后不连接云盒与远程设备" }
        if store.isConnecting { return "正在连接远程服务…" }
        if gatewayOnline { return "云盒已上线" }
        if store.isLoggedIn { return "等待云盒上线" }
        return store.lastError ?? "未连接远程服务"
    }

    private var statusHero: some View {
        AppleCard(padding: 16) {
            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Theme.brand.opacity(0.14))
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Theme.brand)
                    }
                    .frame(width: 46, height: 46)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("远程设备")
                            .font(Theme.headline)
                            .foregroundStyle(Theme.label)
                        Text(heroStatus)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(2)
                    }

                    Spacer(minLength: 4)
                    Toggle("", isOn: $enabled)
                        .labelsHidden()
                        .tint(Theme.brand)
                }

                if enabled {
                    HairLine()
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 7, height: 7)
                        Text(gatewayStatus)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(statusColor)
                        Spacer(minLength: 8)
                        if store.isLoggedIn, let gw = store.currentGateway {
                            Text("\(gw.gwId)\(gw.csq.map { " · CSQ \($0)" } ?? "")")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Theme.tertiary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    private var gatewayCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                if !store.isLoggedIn {
                    Button {
                        store.reconnect()
                    } label: {
                        HStack(spacing: 6) {
                            if store.isConnecting {
                                ProgressView().tint(.white)
                            }
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text(store.isConnecting ? "连接中…" : "连接远程服务")
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous)
                            .fill(Theme.brand.opacity(store.isConnecting ? 0.6 : 1)))
                    }
                    .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
                    .disabled(store.isConnecting)
                }
                if let error = store.lastError, !store.isLoggedIn {
                    Text(error)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if store.isLoggedIn {
                    HStack(spacing: 6) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 12))
                        Text("云盒 4G 模块尚未连上服务器，上线后可远程操作设备。")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder private var deviceSection: some View {
        if let device = store.activeDevice {
            deviceCard(device)
        } else {
            emptyDeviceCard
        }
    }

    private func deviceCard(_ device: CloudBoxDevice) -> some View {
        AppleCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    kindBadge(device.deviceKind)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(device.displayName)
                            .font(Theme.headline)
                            .foregroundStyle(Theme.label)
                            .lineLimit(1)
                        Text(store.deviceStatusText)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    StatusPill(
                        text: store.deviceConnecting ? "连接中" : (store.deviceConnected ? "已连接" : "未连接"),
                        color: store.deviceConnecting ? Theme.orange : (store.deviceConnected ? Theme.green : Theme.secondary)
                    )
                }

                HairLine()

                VStack(spacing: 8) {
                    if store.deviceConnected {
                        primaryButton("到设备页查看", icon: "arrow.up.right") {
                            openDevice()   // 闭包会置标记并关闭本弹层，onDismiss 后跳设备页
                        }
                    }
                    Text("断开或切换远程设备请到设备页扫描弹窗的「远程云盒」分区操作。")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var emptyDeviceCard: some View {
        AppleCard(padding: 16) {
            VStack(spacing: 12) {
                if store.gatewayHasDevice, let device = store.gatewayConnectedDevice {
                    HStack(spacing: 12) {
                        kindBadge(device.deviceKind)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("云盒已连接")
                                .font(Theme.caption)
                                .foregroundStyle(Theme.secondary)
                            Text(device.displayName)
                                .font(Theme.headline)
                                .foregroundStyle(Theme.label)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                    }
                    Text("到设备页扫描弹窗的「远程云盒」分区可断开该设备或重新扫描。")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if gatewayOnline {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.brand)
                        Text("到设备页点右上角「扫描设备」，在扫描弹窗切到「远程云盒」即可通过云盒扫描并连接设备。")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "hourglass")
                            .font(.system(size: 12))
                        Text("等待云盒上线后即可扫描设备。")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private var disabledHint: some View {
        AppleCard(padding: 16) {
            HStack(spacing: 12) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.tertiary)
                Text("开启后可通过 4G 云盒远程连接车上的蓝牙设备，人在远处也能查看与设置。")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - 按钮与徽章

    private func primaryButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous)
                .fill(Theme.brand))
        }
        .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
    }

    private func kindBadge(_ kind: DeviceKind?) -> some View {
        let accent = kind?.accent ?? Theme.brand
        return ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(accent.opacity(0.14))
            Image(systemName: kind?.icon ?? "dot.radiowaves.left.and.right")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(accent)
        }
        .frame(width: 42, height: 42)
    }

    private var tokenPage: some View {
        Form {
            SecureField("输入访问令牌", text: $tokenDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
        .navigationTitle("访问令牌")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    token = tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    if enabled { store.reconnect() }
                    path.removeLast()
                }
            }
        }
    }
}
