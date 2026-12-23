import SwiftUI

/// 蓝牙钥匙详情页：扫描/连接车辆、钥匙状态与连接日志。
struct CarKeyDetailView: View {
    @ObservedObject private var key = CarKeyStore.shared
    @ObservedObject private var debugMode = DebugModeStore.shared
    @Environment(\.openURL) private var openURL
    @State private var showConnectionLog = false
    @State private var copiedLog = false

    private var choosingVehicle: Bool {
        key.phase == .scanning && !key.candidates.isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                status
                if choosingVehicle {
                    nearbyVehicles
                }
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 24)
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actions
                .frame(maxWidth: 440)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .background(Theme.groupedBackground)
        }
        .background(Theme.groupedBackground)
        .navigationTitle("车辆蓝牙")
        .navigationBarTitleDisplayMode(.inline)
        .deviceDetailActions(isVisible: debugMode.isEnabled) {
            Section("设备维护") {
                Button {
                    copiedLog = false
                    showConnectionLog = true
                } label: {
                    Label("连接日志", systemImage: "doc.text.magnifyingglass")
                }
            }
        }
        .sheet(isPresented: $showConnectionLog) { connectionLogSheet }
    }

    private var connectionLogSheet: some View {
        NavigationStack {
            Group {
                if key.connectionLog.isEmpty {
                    ContentUnavailableView("暂无连接记录", systemImage: "list.bullet.clipboard",
                                           description: Text("开启调试后重新连接一次，再回到这里查看。"))
                } else {
                    ScrollView {
                        Text(key.connectionLog.joined(separator: "\n"))
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                }
            }
            .navigationTitle("蓝牙连接日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(copiedLog ? "已复制" : "复制") {
                        UIPasteboard.general.string = key.connectionLog.joined(separator: "\n")
                        copiedLog = true
                    }
                    .disabled(key.connectionLog.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showConnectionLog = false }
                }
            }
            .onChange(of: key.connectionLog) { _, _ in copiedLog = false }
        }
    }

    private var status: some View {
        VStack(spacing: 10) {
            connectionMark
                .padding(.bottom, 12)
            Text(title)
                .font(.largeTitle.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            if key.phase.isConnecting && !choosingVehicle {
                ProgressView()
                    .accessibilityLabel("正在连接")
                    .padding(.top, 6)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    private var connectionMark: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                Circle()
                    .strokeBorder(Theme.brand.opacity(0.12), lineWidth: 1)
                    .frame(width: 136, height: 136)
                Circle()
                    .strokeBorder(Theme.brand.opacity(0.20), lineWidth: 1)
                    .frame(width: 110, height: 110)
                Circle()
                    .fill(Theme.brand.opacity(0.10))
                    .frame(width: 88, height: 88)
                BluetoothGlyph()
                    .frame(width: 32, height: 44)
                    .foregroundStyle(Theme.brand)
            }
            if key.phase == .ready {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 27, height: 27)
                    .background(Color.green, in: Circle())
                    .offset(x: -15, y: -15)
            }
        }
        .accessibilityHidden(true)
    }

    private var title: String {
        switch key.phase {
        case .idle: return "连接你的车辆"
        case .failed: return key.failedAfterConnecting ? "钥匙服务未就绪" : "蓝牙连接未完成"
        case .scanning: return choosingVehicle ? "选择车辆" : "正在查找车辆"
        case .connecting: return "正在连接车辆"
        case .discovering: return "正在读取钥匙服务"
        case .authenticating: return "正在验证配对"
        case .binding, .broadcasting: return "正在配对"
        case .ready: return "车辆蓝牙已连接"
        }
    }

    private var subtitle: String? {
        switch key.phase {
        case .idle, .scanning:
            return choosingVehicle ? nil : "打开 iPhone 蓝牙并靠近车辆。"
        case .failed:
            return key.connectionIssue ?? "请靠近车辆后重试。"
        case .binding, .broadcasting:
            return "如果 iPhone 弹出配对请求，请核对设备名称后点「配对」。"
        case .connecting, .discovering, .authenticating, .ready:
            return key.connectedName.isEmpty ? nil : key.connectedName
        }
    }

    private var nearbyVehicles: some View {
        VStack(spacing: 0) {
            ForEach(key.candidates) { candidate in
                Button {
                    key.connectCandidate(id: candidate.id)
                } label: {
                    HStack(spacing: 14) {
                        BluetoothGlyph()
                            .frame(width: 13, height: 18)
                            .foregroundStyle(Theme.brand)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(candidate.name)
                                .fontWeight(.medium)
                            if candidate.matchesVehicle {
                                Text("与当前车辆信息匹配")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text("连接")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.brand)
                    }
                    .foregroundStyle(.primary)
                    .padding(16)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if candidate.id != key.candidates.last?.id {
                    Divider().padding(.leading, 43)
                }
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
    }

    private var actions: some View {
        VStack(spacing: 4) {
            switch key.phase {
            case .idle, .failed:
                Button {
                    key.start()
                } label: {
                    Text(key.phase == .failed ? "重新连接" : (key.hasRememberedVehicle ? "连接车辆" : "配对车辆"))
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(Theme.brand)
                if key.phase == .failed, key.needsBluetoothPermission,
                   let settings = URL(string: UIApplication.openSettingsURLString) {
                    Button("打开 App 设置") { openURL(settings) }
                        .frame(minHeight: 44)
                }
                if key.hasRememberedVehicle {
                    Button("重新配对") { key.start(pairNewKey: true) }
                        .frame(minHeight: 44)
                }
            case .ready:
                Button("断开连接") { key.stop() }
                    .frame(minHeight: 44)
            default:
                Button("取消") { key.stop() }
                    .frame(minHeight: 44)
            }
        }
    }
}


struct BluetoothGlyph: View {
    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            Path { path in
                path.move(to: CGPoint(x: width * 0.48, y: height * 0.08))
                path.addLine(to: CGPoint(x: width * 0.86, y: height * 0.30))
                path.addLine(to: CGPoint(x: width * 0.14, y: height * 0.72))
                path.move(to: CGPoint(x: width * 0.14, y: height * 0.28))
                path.addLine(to: CGPoint(x: width * 0.86, y: height * 0.70))
                path.addLine(to: CGPoint(x: width * 0.48, y: height * 0.92))
                path.addLine(to: CGPoint(x: width * 0.48, y: height * 0.08))
            }
            .stroke(style: StrokeStyle(lineWidth: width * 0.12, lineCap: .round, lineJoin: .round))
        }
    }
}
