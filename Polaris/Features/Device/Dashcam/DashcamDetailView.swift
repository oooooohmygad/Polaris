import SwiftUI
import UIKit

/// 极核记录仪（实验）详情页：
/// 全宽 16:9 实时画面（左上录像计时红标 / 右上 fps）→ 大红录像按钮 →
/// 设备文件（回放）/ 一键拍照 两入口；右上工具栏进设置与通信日志。
struct DashcamDetailView: View {
    @ObservedObject var store: DashcamStore
    @State private var ssidField = ""
    @State private var passwordField = ""
    @State private var joining = false
    @State private var joinMessage = ""
    @State private var saveResult = ""
    @State private var showFiles = false
    @State private var showSettings = false
    @State private var showLogs = false
    @State private var showLiveFullscreen = false

    private let accent = AppleProColors.action
    private var connected: Bool { store.isConnected }

    var body: some View {
        Group {
            if connected {
                mainContent
            } else {
                ScrollView(showsIndicators: false) {
                    AppleProDeviceDetailStack(bottom: 48) {
                        headerRow
                        if case .failed(let reason) = store.phase {
                            Text(reason)
                                .scaledFont(11)
                                .foregroundStyle(AppleProColors.danger)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        AppleProDeviceSection(title: "连接配置")
                        wifiCard
                        logCard
                    }
                }
            }
        }
        .background(Theme.groupedBackground)
        .navigationTitle("记录仪（实验）")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 14) {
                    Button {
                        showLogs = true
                    } label: {
                        Image(systemName: "text.bubble")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .accessibilityLabel("通信日志")
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .accessibilityLabel("设置")
                }
                .foregroundStyle(connected ? accent : Theme.secondary)
                .disabled(!connected)
            }
        }
        .sheet(isPresented: $showFiles) {
            NavigationStack { DashcamFilesView() }
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            guard store.scheme == "Qz" else { return }
            Task { await store.endQzSettings() }
        }) {
            NavigationStack { DashcamSettingsView() }
        }
        .sheet(isPresented: $showLogs) {
            NavigationStack {
                ScrollView {
                    VStack(spacing: 8) {
                        logCard
                    }
                    .padding(14)
                }
                .background(Theme.groupedBackground)
                .navigationTitle("通信日志")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .fullScreenCover(isPresented: $showLiveFullscreen) {
            DashcamLiveFullscreenView(store: store)
        }
        .onAppear {
            if ssidField.isEmpty {
                ssidField = store.savedSSID
                passwordField = store.savedPassword
            }
        }
        .onDisappear {
            // 离开页面停拉流省电，连接与轮询保留
            store.stopLive()
        }
    }

    // MARK: - 主内容（已连接）

    private var mainContent: some View {
        ScrollView(showsIndicators: false) {
            AppleProDeviceDetailStack(bottom: 48) {
                AppleProDeviceSection(title: "实时画面")
                liveArea
                recordButton
                AppleProDeviceSection(title: "文件与拍照")
                quickEntries
                if !saveResult.isEmpty {
                    Text(saveResult)
                        .scaledFont(12)
                        .foregroundStyle(Theme.brand)
                }
                statusLine
            }
        }
        // 连接成功即自动开播（离开页面 onDisappear 已停流，回来直接拉）
        .onAppear {
            store.startLive()
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(store.host.isEmpty ? "未连接" : store.host)
                    .scaledFont(24, weight: .bold)
                    .foregroundStyle(Theme.label)
                Text(store.scheme.isEmpty ? "Novatek 方案 · WiFi 直连" : "\(store.scheme) 方案 · WiFi 直连")
                    .scaledFont(12)
                    .foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 8)
            StatusPill(
                text: store.phase == .probing ? "连接中"
                    : (connected ? "已连接" : (store.phase == .idle ? "未连接" : "失败")),
                color: connected ? AppleProColors.charge : (store.phase == .probing ? Theme.brand : Theme.secondary),
                pulsing: connected || store.phase == .probing
            )
        }
    }

    // MARK: - 实时画面区

    private var liveArea: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.black)
                    .aspectRatio(16 / 9, contentMode: .fit)
                if store.liveActive {
                    DashcamLiveView(decoder: store.decoder, isLive: store.liveActive)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "video.slash")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(Theme.secondary)
                        Text("画面未开启")
                            .scaledFont(12)
                            .foregroundStyle(Theme.secondary)
                    }
                }
                // 顶部覆盖层：左=录像计时红标（参考官方 00:00:49），右=实时帧率
                VStack {
                    HStack(spacing: 8) {
                        if store.recording, let seconds = store.recordSeconds {
                            Text(Self.timeString(seconds))
                                .scaledFont(11, weight: .bold, design: .monospaced)
                                .foregroundStyle(AppleProColors.onAction)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(AppleProColors.danger, in: Capsule())
                        }
                        Spacer()
                        if store.liveActive {
                            Text("实时 \(String(format: "%.0f", store.liveFPS)) fps")
                                .scaledFont(11, weight: .bold, design: .monospaced)
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.45), in: Capsule())
                        }
                    }
                    Spacer()
                    HStack {
                        Spacer()
                        DashcamFullscreenOrientation.expandButton(isFullscreen: false) {
                            showLiveFullscreen = true
                        }
                        .disabled(!store.liveActive)
                    }
                }
                .padding(10)
            }

            // 进页面自动开播，开始/停止画面按钮已移除；只留保存截图
            smallButton(
                title: "保存截图",
                icon: "square.and.arrow.down",
                tint: Theme.brand
            ) {
                saveSnapshot()
            }
            .disabled(store.decoder.snapshot() == nil)
        }
    }

    // MARK: - 录像大按钮

    private var recordButton: some View {
        VStack(spacing: 8) {
            Button {
                store.toggleRecord()
            } label: {
                ZStack {
                    Circle()
                        .strokeBorder(AppleProColors.danger.opacity(store.recording ? 0.4 : 0.9), lineWidth: 4)
                        .frame(width: 86, height: 86)
                    // 录像中=实心；待机=空心环+内点（对齐官方语义）
                    if store.recording {
                        Circle()
                            .fill(AppleProColors.danger)
                            .frame(width: 62, height: 62)
                    } else {
                        Circle()
                            .fill(AppleProColors.danger)
                            .frame(width: 58, height: 58)
                    }
                }
            }
            .buttonStyle(PressableStyle(scale: 0.92, brightness: 0))
            .disabled(!connected)
            .accessibilityLabel(store.recording ? "暂停录像" : "开始录像")
            .accessibilityValue(store.recording ? "录像中" : "待机")
            Text(store.recording ? "暂停录像" : "开始录像")
                .scaledFont(14, weight: .semibold)
                .foregroundStyle(Theme.label)
        }
        .padding(.top, 4)
    }

    // MARK: - 底部入口（设备文件 / 一键拍照）

    private var quickEntries: some View {
        HStack(alignment: .top, spacing: 0) {
            Spacer()
            entryButton(icon: "folder.fill", title: "设备文件", tint: Theme.brand) {
                showFiles = true
            }
            Spacer()
            entryButton(icon: "camera", title: "一键拍照", tint: Theme.label) {
                store.capture()
            }
            Spacer()
        }
        .padding(.top, 8)
    }

    private func entryButton(icon: String, title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button {
            action()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(tint)
                Text(title)
                    .scaledFont(12, weight: .medium)
                    .foregroundStyle(Theme.label)
            }
            .frame(width: 120)
        }
        .buttonStyle(PressableStyle(scale: 0.92, brightness: 0))
        .disabled(icon == "camera" && !connected)
    }

    // MARK: - 状态行

    private var statusLine: some View {
        HStack(spacing: 6) {
            Image(systemName: "bolt.badge.fill")
                .font(.system(size: 10))
            Text("电量 \(store.battery.map { "\($0)%" } ?? "--")")
            Text("·")
            Text("SD \(store.sdFreeText ?? "--")")
            Text("·")
            Text("固件 \(store.firmware ?? "--")")
        }
        .scaledFont(11)
        .foregroundStyle(Theme.tertiary)
        .frame(maxWidth: .infinity)
    }

    // MARK: - 一键连接（未连接时显示）

    private var wifiCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("一键连接记录仪热点")
                        .scaledFont(14, weight: .bold)
                        .foregroundStyle(Theme.label)
                    Spacer()
                    if !store.savedSSID.isEmpty {
                        Button("忘记配置") {
                            store.forgetWiFi()
                            ssidField = ""
                            passwordField = ""
                        }
                        .scaledFont(12, weight: .semibold)
                        .foregroundStyle(AppleProColors.danger)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                }
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "wifi")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(accent)
                            .frame(width: 20)
                        TextField("热点名称（机器贴纸上，如 DC1_5G_xxxx）", text: $ssidField)
                            .scaledFont(13)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                    Divider()
                    HStack(spacing: 8) {
                        Image(systemName: "key")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(accent)
                            .frame(width: 20)
                        SecureField("热点密码（机器贴纸/说明书上）", text: $passwordField)
                            .scaledFont(13)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                }
                .padding(10)
                .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                actionButton(
                    title: joining ? "正在连接…" : "一键连接",
                    icon: "wifi.router",
                    tint: accent,
                    enabled: !joining
                ) {
                    joinWiFi()
                }
                if !joinMessage.isEmpty {
                    Text(joinMessage)
                        .scaledFont(11)
                        .foregroundStyle(AppleProColors.warning)
                }
                Label("系统会弹出「加入网络」确认框，点加入即可；连上记录仪后蜂窝数据照常可用。", systemImage: "info.circle")
                    .scaledFont(11)
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func joinWiFi() {
        joining = true
        joinMessage = ""
        Task {
            let error = await store.joinWiFi(ssid: ssidField, password: passwordField)
            joining = false
            if let error {
                joinMessage = error
            }
        }
    }

    // MARK: - 日志

    private var logCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("通信日志")
                        .scaledFont(14, weight: .bold)
                        .foregroundStyle(Theme.label)
                    Spacer()
                    if !store.logs.isEmpty {
                        Button("复制") {
                            UIPasteboard.general.string = store.logs.joined(separator: "\n")
                        }
                        .scaledFont(12, weight: .semibold)
                        .foregroundStyle(accent)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                }
                if store.logs.isEmpty {
                    Text("暂无记录")
                        .scaledFont(12)
                        .foregroundStyle(Theme.tertiary)
                } else {
                    ForEach(store.logs.prefix(30).indices, id: \.self) { index in
                        Text(store.logs[index])
                            .scaledFont(11, design: .monospaced)
                            .foregroundStyle(Theme.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    // MARK: - 组件

    private func smallButton(title: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button {
            action()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .scaledFont(13, weight: .bold)
            }
            .foregroundStyle(AppleProColors.onAction)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 44)
            .background(tint, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(PressableStyle(scale: 0.95, brightness: 0))
    }

    private func actionButton(title: String, icon: String, tint: Color, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                Text(title)
                    .scaledFont(14, weight: .bold)
            }
            .foregroundStyle(enabled ? AppleProColors.onAction : Theme.secondary)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 44)
            .background(enabled ? tint : Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PressableStyle(scale: 0.95, brightness: 0))
        .disabled(!enabled)
    }

    // MARK: - 截图保存

    private func saveSnapshot() {
        guard let image = store.snapshotJPEG() else {
            saveResult = "暂无画面可保存"
            clearSaveResultLater()
            return
        }
        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
        saveResult = "已保存到相册"
        clearSaveResultLater()
    }

    private func clearSaveResultLater() {
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            saveResult = ""
        }
    }

    fileprivate static func timeString(_ seconds: Int) -> String {
        String(format: "%02d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
    }
}

/// 实时画面全屏（横屏黑底铺满）：共享 store.decoder，直播流不中断
struct DashcamLiveFullscreenView: View {
    @ObservedObject var store: DashcamStore

    var body: some View {
        DashcamFullscreenScaffold {
            DashcamLiveView(decoder: store.decoder, isLive: store.liveActive)
        } controls: {
            HStack(spacing: 10) {
                if store.recording, let seconds = store.recordSeconds {
                    Text(DashcamDetailView.timeString(seconds))
                        .scaledFont(11, weight: .bold, design: .monospaced)
                        .foregroundStyle(AppleProColors.onAction)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(AppleProColors.danger, in: Capsule())
                }
                Text("实时 \(String(format: "%.0f", store.liveFPS)) fps")
                    .scaledFont(11, weight: .bold, design: .monospaced)
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.45), in: Capsule())
                Spacer()
            }
        }
    }
}
