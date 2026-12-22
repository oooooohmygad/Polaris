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
    /// 已保存 Wi-Fi 时是否正在「切换设备 / 重新输入」
    @State private var editingWiFi = false
    /// 本次页面生命周期是否已自动发起过连接（避免从子页返回时重复自动连）
    @State private var autoConnectTried = false
    /// 连接尝试代次：切换设备/重连后作废旧 Task 对 joining/joinMessage 的回写
    @State private var joinAttempt = 0
    @State private var saveResult = ""
    @State private var showFiles = false
    @State private var showSettings = false
    @State private var showLogs = false
    @State private var showLiveFullscreen = false

    private let accent = Theme.label
    private var connected: Bool { store.isConnected }

    var body: some View {
        Group {
            if connected {
                mainContent
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 8) {
                        headerRow
                        if case .failed(let reason) = store.phase {
                            Text(reason)
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        wifiCard
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, 48)
                }
            }
        }
        .background(Theme.groupedBackground)
        .navigationTitle("记录仪（实验）")
        .navigationBarTitleDisplayMode(.inline)
        .deviceDetailActions {
            Button { showSettings = true } label: {
                Label("设备设置", systemImage: "gearshape")
            }
            .disabled(!connected)
            Section("设备维护") {
                Button { showLogs = true } label: {
                    Label("通信日志", systemImage: "doc.text.magnifyingglass")
                }
            }
        }
        // 文件/设置/日志一律推送页面（不用 sheet 弹窗）。
        // 关键：sheet 不触发底层 onDisappear/onAppear，回放列表 load() 给设备发了
        // playback exit + exitrecorder 后没人重启直播 → 返回黑屏；
        // 推送页面返回时 mainContent.onAppear 会重新 startLive 恢复画面。
        .navigationDestination(isPresented: $showFiles) {
            DashcamFilesView()
        }
        .navigationDestination(isPresented: $showSettings) {
            DashcamSettingsView()
        }
        .navigationDestination(isPresented: $showLogs) {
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
        // 实时画面全屏（横屏，共享解码器）
        .fullScreenCover(isPresented: $showLiveFullscreen) {
            DashcamLiveFullscreenView(store: store)
        }
        // 一键连接面板（简化版底部弹层）：申请热点 → 等网络 → 探测 → 成功/失败
        .overlay(alignment: .bottom) {
            if let stage = store.connectStage {
                DashcamConnectSheet(
                    stage: stage,
                    onClose: { store.dismissConnectSheet() },
                    onSwitchDevice: {
                        // 中止当前连接流程 → 收起面板 → 展示输入表单重新填写
                        joinAttempt += 1
                        joining = false
                        joinMessage = ""
                        store.abortConnectFlow()
                        ssidField = ""
                        passwordField = ""
                        editingWiFi = true
                    }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(10)
            }
        }
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: store.connectStage)
        .onAppear {
            if ssidField.isEmpty {
                ssidField = store.savedSSID
                passwordField = store.savedPassword
            }
            // 没存过 Wi-Fi → 展示输入表单；存过 → 展示已保存设备卡（可切换设备重新输入）
            editingWiFi = store.savedSSID.isEmpty
            // 存过 Wi-Fi：进页面直接弹连接面板自动连（首次未保存则先让用户输入）
            if !autoConnectTried, !store.savedSSID.isEmpty, !store.isConnected, !joining {
                autoConnectTried = true
                joinWiFi()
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
            VStack(spacing: 14) {
                liveArea
                recordButton
                quickEntries
                if !saveResult.isEmpty {
                    Text(saveResult)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.brand)
                }
                statusLine
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 48)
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
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(Theme.label)
                Text(store.scheme.isEmpty ? "Novatek 方案 · WiFi 直连" : "\(store.scheme) 方案 · WiFi 直连")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 8)
            StatusPill(
                text: store.phase == .probing ? "连接中"
                    : (connected ? "已连接" : (store.phase == .idle ? "未连接" : "失败")),
                color: connected ? Theme.green : (store.phase == .probing ? Theme.brand : Theme.secondary),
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
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.secondary)
                    }
                }
                // 顶部覆盖层：左=录像计时红标（参考官方 00:00:49），右=实时帧率
                VStack {
                    HStack(spacing: 8) {
                        if store.recording, let seconds = store.recordSeconds {
                            Text(Self.timeString(seconds))
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Theme.red, in: Capsule())
                        }
                        Spacer()
                        if store.liveActive {
                            Text("实时 \(String(format: "%.0f", store.liveFPS)) fps")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.45), in: Capsule())
                        }
                    }
                    Spacer()
                    HStack {
                        Spacer()
                        // 全屏入口（转横屏铺满，共享同一解码器直播不中断）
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
                        .strokeBorder(Theme.red.opacity(store.recording ? 0.4 : 0.9), lineWidth: 4)
                        .frame(width: 86, height: 86)
                    // 录像中=实心；待机=空心环+内点（对齐官方语义）
                    if store.recording {
                        Circle()
                            .fill(Theme.red)
                            .frame(width: 62, height: 62)
                    } else {
                        Circle()
                            .fill(Theme.red)
                            .frame(width: 58, height: 58)
                    }
                }
            }
            .buttonStyle(PressableStyle(scale: 0.92, brightness: 0))
            .disabled(!connected)
            Text(store.recording ? "暂停录像" : "开始录像")
                .font(.system(size: 14, weight: .semibold))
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
                    .font(.system(size: 12, weight: .medium))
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
        .font(.system(size: 11))
        .foregroundStyle(Theme.tertiary)
        .frame(maxWidth: .infinity)
    }

    // MARK: - 一键连接（未连接时显示）

    /// 连接卡：没存过 Wi-Fi → 输入表单；存过 → 已保存设备卡（点「连接记录仪」直接弹连接动画，
    /// 「切换设备」重新输入 / 换记录仪）
    private var wifiCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                let hasSaved = !store.savedSSID.isEmpty
                if hasSaved && !editingWiFi {
                    savedWiFiView
                } else {
                    wifiFormView(hasSaved: hasSaved)
                }
                if !joinMessage.isEmpty {
                    Text(joinMessage)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.orange)
                }
                Label("系统弹窗点「加入」即可，连上后蜂窝数据照常可用。", systemImage: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 已保存设备卡：设备图标 + 热点名 + 「连接记录仪」主按钮 + 「切换设备」次按钮
    private var savedWiFiView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Theme.surfaceAlt)
                        .frame(width: 42, height: 42)
                    Image(systemName: "wifi.router")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.label)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("已保存的记录仪")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                    Text(store.savedSSID)
                        .font(.system(size: 15, weight: .bold, design: .monospaced))
                        .foregroundStyle(Theme.label)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Button("切换设备") {
                    ssidField = ""
                    passwordField = ""
                    editingWiFi = true
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.label)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Theme.surfaceAlt, in: Capsule())
            }
            actionButton(
                title: joining ? "正在连接…" : "连接记录仪",
                icon: "wifi.router",
                tint: accent,
                enabled: !joining
            ) {
                if ssidField.isEmpty { ssidField = store.savedSSID }
                if passwordField.isEmpty { passwordField = store.savedPassword }
                joinWiFi()
            }
        }
    }

    /// 输入表单（首次使用 / 切换设备时）
    private func wifiFormView(hasSaved: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("连接记录仪 Wi-Fi")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.label)
                Spacer()
                if hasSaved {
                    Button("取消") {
                        ssidField = store.savedSSID
                        passwordField = store.savedPassword
                        editingWiFi = false
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                }
            }
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "wifi")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 20)
                    TextField("Wi-Fi 名称（如 DC1_5G_xxxx）", text: $ssidField)
                        .font(.system(size: 13))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "key")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 20)
                    SecureField("Wi-Fi 密码", text: $passwordField)
                        .font(.system(size: 13))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
            }
            .padding(10)
            .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            actionButton(
                title: joining ? "正在连接…" : "连接",
                icon: "wifi.router",
                tint: accent,
                enabled: !joining
            ) {
                joinWiFi()
            }
        }
    }

    private func joinWiFi() {
        joinAttempt += 1
        let attempt = joinAttempt
        joining = true
        joinMessage = ""
        Task {
            let error = await store.joinWiFi(ssid: ssidField, password: passwordField)
            // 期间点了「切换设备」/重新发起连接：本次结果作废，不覆盖新状态
            guard attempt == joinAttempt else { return }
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
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.label)
                    Spacer()
                    if !store.logs.isEmpty {
                        Button("复制") {
                            UIPasteboard.general.string = store.logs.joined(separator: "\n")
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                    }
                }
                if store.logs.isEmpty {
                    Text("暂无记录")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                } else {
                    ForEach(store.logs.prefix(30).indices, id: \.self) { index in
                        Text(store.logs[index])
                            .font(.system(size: 11, design: .monospaced))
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
                    .font(.system(size: 13, weight: .bold))
            }
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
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
                    .font(.system(size: 14, weight: .bold))
            }
            .foregroundStyle(enabled ? Color.white : Theme.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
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

/// 实时画面全屏（横屏黑底铺满）：共享 store.decoder，直播流不中断；
/// 保留录像计时红标与 fps；点 ✕ 退出回竖屏。
struct DashcamLiveFullscreenView: View {
    @ObservedObject var store: DashcamStore

    var body: some View {
        DashcamFullscreenScaffold {
            DashcamLiveView(decoder: store.decoder, isLive: store.liveActive)
        } controls: {
            HStack(spacing: 10) {
                if store.recording, let seconds = store.recordSeconds {
                    Text(DashcamDetailView.timeString(seconds))
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Theme.red, in: Capsule())
                }
                Text("实时 \(String(format: "%.0f", store.liveFPS)) fps")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.45), in: Capsule())
                Spacer()
            }
        }
    }
}

/// 一键连接面板（简化版）：白底底部弹层——标题 + 设备图 + 提示 + 进度条 + 切换设备入口。
/// 白底固定配色（深色模式也保持白底）；无扫动动画、无彩色强调（仅成功绿/失败红语义色）。
struct DashcamConnectSheet: View {
    let stage: DashcamStore.ConnectStage
    var onClose: () -> Void
    var onSwitchDevice: () -> Void

    // 固定浅色面板配色（不随深浅色主题变）
    private let ink = Color(hex: 0x111111)
    private let sub = Color(hex: 0x6B7280)
    private let track = Color(hex: 0xE5E7EB)
    private let okGreen = Color(hex: 0x16A34A)
    private let badRed = Color(hex: 0xDC2626)

    @State private var tipPulse = false

    private var title: String {
        switch stage {
        case .applyingWiFi: return "正在连接 Wi-Fi"
        case .waitingNetwork: return "等待网络就绪"
        case .probing: return "正在查找记录仪"
        case .success: return "连接成功"
        case .failed: return "连接失败"
        }
    }

    private var hint: String {
        switch stage {
        case .applyingWiFi: return "请在系统弹窗点「加入」"
        case .waitingNetwork: return "热点已连接，稍候…"
        case .probing: return "正在局域网内探测记录仪"
        case .success: return "正在进入实时画面"
        case .failed(let message): return message
        }
    }

    /// 各阶段进度落点（申请→等网→探测→成功）
    private var progress: Double {
        switch stage {
        case .applyingWiFi: return 0.18
        case .waitingNetwork: return 0.45
        case .probing: return 0.72
        case .success: return 1.0
        case .failed: return 0.3
        }
    }

    private var isSuccess: Bool {
        if case .success = stage { return true }
        return false
    }

    private var isInProgress: Bool {
        if isSuccess || isFailed { return false }
        return true
    }

    /// failed 带 String 关联值，不能直接 `stage == .failed`（表达式上下文推不出关联值）
    private var isFailed: Bool {
        if case .failed = stage { return true }
        return false
    }

    private var barTint: Color {
        if isFailed { return badRed }
        if isSuccess { return okGreen }
        return ink
    }

    var body: some View {
        ZStack {
            // 压暗背景：进行中不可点掉（NEHotspot 申请无法取消），失败可点背景关闭
            Color.black.opacity(0.32)
                .ignoresSafeArea()
                .onTapGesture { if isFailed { onClose() } }

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                panel
            }
            .ignoresSafeArea(edges: .bottom)
        }
    }

    private var panel: some View {
        VStack(spacing: 14) {
            // 底部弹层拖拽条
            Capsule()
                .fill(Color(hex: 0xD1D5DB))
                .frame(width: 36, height: 4)
                .padding(.top, 10)

            // 标题行（成功/失败带语义图标）
            HStack(spacing: 7) {
                if isSuccess {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(okGreen)
                } else if isFailed {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(badRed)
                }
                Text(title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(ink)
                    .contentTransition(.opacity)
            }
            .animation(.easeInOut(duration: 0.2), value: stage)

            if isFailed {
                // 失败态：排查文案 + 关闭按钮
                ScrollView(showsIndicators: false) {
                    Text(hint)
                        .font(.system(size: 11.5))
                        .foregroundStyle(sub)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 140)
                .padding(.horizontal, 26)
            } else {
                Image("DashcamDevice")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 116)
                    .padding(.top, 2)

                Text(hint)
                    .font(.system(size: 12))
                    .foregroundStyle(sub)
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.2), value: stage)
            }

            progressBar
                .padding(.horizontal, 26)

            if isFailed {
                Button {
                    onClose()
                } label: {
                    Text("关闭")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(ink, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                .padding(.horizontal, 26)
            } else if !isSuccess {
                // 连接进行中：可切换到其他记录仪重新输入 Wi-Fi 信息
                Button {
                    onSwitchDevice()
                } label: {
                    Text("切换设备")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(sub)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(Color(hex: 0xF3F4F6), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 330)
        .background(
            Color.white,
            ignoresSafeAreaEdges: .bottom
        )
        .clipShape(
            UnevenRoundedRectangle(
                topLeadingRadius: 26,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 26,
                style: .continuous
            )
        )
    }

    /// 进度条（美化版）：6pt 胶囊轨道 + 弹性填充（进行中墨黑 / 成功绿 / 失败红），
    /// 填充头部挂一颗白色呼吸光点标示当前进度（无往复扫动）
    private var progressBar: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(track)
                Capsule()
                    .fill(barTint)
                    .frame(width: max(8, proxy.size.width * progress))
                    .overlay(alignment: .trailing) {
                        if isInProgress {
                            Circle()
                                .fill(Color.white)
                                .frame(width: 4, height: 4)
                                .padding(.trailing, 2)
                                .scaleEffect(tipPulse ? 1.5 : 0.8)
                                .opacity(tipPulse ? 1.0 : 0.5)
                                .animation(
                                    .easeInOut(duration: 0.9).repeatForever(autoreverses: true),
                                    value: tipPulse)
                        }
                    }
            }
            .animation(.spring(response: 0.55, dampingFraction: 0.85), value: progress)
        }
        .frame(height: 6)
        .onAppear { tipPulse = true }
    }
}
