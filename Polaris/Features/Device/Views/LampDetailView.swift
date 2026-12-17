import SwiftUI
import UIKit

/// 速牛灯具调试页（仅通用 RGB 调试）：
/// 多灯同步群控 → 颜色调节（HSV 色轮 + 预设）。顶部状态卡已去掉，断开在导航栏。
/// → 亮度/速度 → 模式库（3 列紧凑网格）→ 底部命令状态条。
/// 通用控制走 80/81/82/85 命令映射；主灯指令成功后同帧经 mirrorSink 广播给群控灯。
struct LampDetailView: View {
    @EnvironmentObject private var ble: DeviceBLEManager
    @ObservedObject var store: LampStore
    @StateObject private var groupStore = LampGroupStore()
    @State private var showDiagnostics = false
    @State private var showGroupPicker = false
    @State private var brightness: Double = 0.5
    @State private var speed: Double = 0.5
    @State private var hue: Double = 0
    @State private var saturation: Double = 1
    @State private var appliedModeId: String?
    /// 模式库当前选中的分组（开机/行车/转向…；失效时自动回退第一个分组）
    @State private var selectedGroupKey: String = ""
    @State private var toast: String?
    @State private var copyToast = false
    /// 发送合并标记：拖动期间只排一拍，到点发最新值（不反复取消/新建 Task，避免 UI 抖动）
    @State private var colorSendScheduled = false
    @State private var levelSendScheduled = false
    /// 正在拖动的控件：设备回显不回拉本地滑块，避免打架
    @State private var colorDragging = false
    @State private var brightnessDragging = false
    @State private var speedDragging = false

    private enum LevelKind { case brightness, speed }

    private var connected: Bool { ble.isConnected(.lamp) }
    /// 就绪门控：连接 + 通道识别 + 3.5s 模块握手全部完成才开放调节
    private var canControl: Bool { store.canControl }
    private var settling: Bool { connected && store.readyPhase == .settling }

    private var currentColor: Color {
        Color(hue: hue / 360, saturation: saturation, brightness: 1)
    }

    /// 灯具回报的颜色（未上报时显示占位灰）
    private var echoColor: Color {
        if let c = store.deviceColor {
            return DomainColor.color(red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)
        }
        return Theme.surfaceAlt
    }

    private var rgb: (r: Int, g: Int, b: Int) {
        let ui = UIColor(currentColor)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return (Int(r * 255), Int(g * 255), Int(b * 255))
    }

    private var hexText: String {
        let c = rgb
        return String(format: "%02X%02X%02X", c.r, c.g, c.b)
    }

    /// 预设色板（name, color, hue, sat），HSV 色轮用
    private let presets: [(name: String, color: Color, hue: Double, sat: Double)] = [
        ("红色", DomainColor.color(red: 1, green: 0, blue: 0), 0, 1),
        ("橙色", DomainColor.color(red: 1, green: 0.28, blue: 0), 16, 1),
        ("黄色", DomainColor.color(red: 1, green: 0.77, blue: 0), 46, 1),
        ("绿色", DomainColor.color(red: 0, green: 1, blue: 0.38), 140, 1),
        ("青色", DomainColor.color(red: 0, green: 0.88, blue: 1), 187, 1),
        ("蓝色", DomainColor.color(red: 0, green: 0.38, blue: 1), 217, 1),
        ("紫色", DomainColor.color(red: 0.66, green: 0.25, blue: 1), 276, 1),
        ("粉色", DomainColor.color(red: 1, green: 0.25, blue: 0.63), 324, 1),
        ("白色", DomainColor.color(red: 1, green: 1, blue: 1), 0, 0),
    ]

    var body: some View {
        withEchoSync(
            ScrollView(showsIndicators: true) {
                AppleProDeviceDetailStack(bottom: 48) {
                    if settling {
                        lampSkeleton
                    } else {
                        if store.authStatusText != nil || store.unconfirmedHint != nil {
                            lampHintBanner
                        }
                        AppleProDeviceSection(title: "设备与群控")
                        groupCard
                        AppleProDeviceSection(title: "灯光控制")
                        colorCard
                            .disabled(!canControl)
                        levelsCard
                            .disabled(!canControl)
                        AppleProDeviceSection(title: "灯光模式")
                        modeCard
                            .disabled(!canControl)
                        commandStatusBar
                    }
                }
            }
            .background(Theme.groupedBackground)
            .navigationTitle("日行灯")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        ble.disconnect(.lamp)
                    } label: {
                        Image(systemName: "link.slash")
                    }
                    .accessibilityLabel("断开")
                    .disabled(!connected)
                    Button {
                        showDiagnostics = true
                    } label: {
                        Image(systemName: "waveform.path.ecg")
                    }
                    .accessibilityLabel("诊断")
                }
            }
            .onAppear {
                store.attach(ble)
                // 群控镜像：主灯每条指令成功后同帧广播给已就绪的群控灯
                store.mirrorSink = { [weak groupStore] frame in groupStore?.broadcast(frame) }
                var excluded = Set<UUID>()
                if let id = ble.connectedDevice(for: .lamp)?.id { excluded.insert(id) }
                groupStore.excludedIDs = excluded
            }
            .onDisappear {
                store.deactivate()
                groupStore.stopScan()
            }
            .onChange(of: connected) { _, isOn in
                if isOn {
                    store.armSettleIfNeeded()
                } else {
                    store.connectionLost()
                    groupStore.stopScan()
                }
            }
            .sheet(isPresented: $showDiagnostics) { diagnosticsSheet }
            .sheet(isPresented: $showGroupPicker) { groupPickerSheet }
            .overlay(alignment: .bottom) {
                if let toast, !settling {
                    ToastView(text: toast)
                        .padding(.bottom, 28)
                        .transition(Motion.gatedTransition(.move(edge: .bottom).combined(with: .opacity)))
                }
            }
            .animation(Motion.gated(Motion.quick), value: toast)
        )
    }

    /// 设备回显：灯具回报的状态自动同步到滑块 / 色轮（拆出 body，降低表达式复杂度）
    private func withEchoSync(_ view: some View) -> some View {
        view
            .onChange(of: store.deviceBrightness) { _, value in
                guard let value, !brightnessDragging else { return }
                brightness = Double(value) / 255.0
            }
            .onChange(of: store.deviceSpeed) { _, value in
                guard let value, !speedDragging else { return }
                speed = Double(value) / 255.0
            }
            .onChange(of: store.deviceColor) { _, color in
                syncDeviceColorEcho(color)
            }
    }

    /// 灯具回报 RGB → 同步色轮（拆成独立方法避免 onChange 链类型检查超时）
    private func syncDeviceColorEcho(_ color: LampRGBState?) {
        guard let color, !colorDragging else { return }
        let ui = DomainColor.uiColor(red: CGFloat(color.r) / 255, green: CGFloat(color.g) / 255,
                         blue: CGFloat(color.b) / 255, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        hue = Double(h * 360)
        saturation = Double(s)
    }

    private func showToast(_ text: String) {
        withAnimation(Motion.gated(Motion.quick)) { toast = text }
        Task {
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            withAnimation(Motion.gated(Motion.quick)) { toast = nil }
        }
    }

    // MARK: - 就绪前骨架：不显示顶部状态卡

    private var lampSkeleton: some View {
        VStack(spacing: 10) {
            skeletonCard(height: 210) {
                SkeletonBar(height: 160, radius: 16)
            }
            skeletonCard(height: 92) {
                SkeletonBar(height: 28, radius: 14)
            }
            skeletonCard(height: 240) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(0..<6, id: \.self) { _ in
                        SkeletonBar(height: 64, radius: 12)
                    }
                }
            }
        }
    }

    private func skeletonCard<Content: View>(height: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, minHeight: height, alignment: .topLeading)
            .padding(14)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    // MARK: - 多灯同步群控卡

    private var groupCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: DeviceKind.lamp.icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.brand)
                    Text("多灯同步")
                        .scaledFont(15, weight: .bold)
                        .foregroundStyle(Theme.label)
                    Spacer()
                    if !groupStore.lamps.isEmpty {
                        Text("\(groupStore.readyCount)/\(groupStore.lamps.count) 已同步")
                            .scaledFont(11, weight: .bold)
                            .foregroundStyle(groupStore.readyCount == groupStore.lamps.count ? AppleProColors.charge : AppleProColors.warning)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Theme.surfaceAlt, in: Capsule())
                    }
                }

                if groupStore.lamps.isEmpty {
                    Button {
                        showGroupPicker = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Theme.brand)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("添加同款灯具")
                                    .scaledFont(13, weight: .semibold)
                                    .foregroundStyle(Theme.brand)
                                Text("扫描附近的日行灯加入群控，颜色/亮度/模式与主灯同步下发")
                                    .scaledFont(11)
                                    .foregroundStyle(Theme.tertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Theme.brand.opacity(0.35), style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                        )
                    }
                    .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                } else {
                    ForEach(groupStore.lamps) { lamp in
                        groupLampRow(lamp)
                    }
                    Button {
                        showGroupPicker = true
                    } label: {
                        Label("继续添加", systemImage: "plus.circle.fill")
                            .scaledFont(13, weight: .semibold)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 44)
                            .foregroundStyle(Theme.brand)
                            .background(Theme.brand.opacity(0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                }
            }
        }
    }

    private func groupLampRow(_ lamp: LampGroupStore.GroupLamp) -> some View {
        let dotColor = lamp.echoColor.map {
            DomainColor.color(red: Double($0.r) / 255, green: Double($0.g) / 255, blue: Double($0.b) / 255)
        } ?? Theme.tertiary
        let phaseColor: Color = {
            switch lamp.phase {
            case .ready: return AppleProColors.charge
            case .failed: return AppleProColors.danger
            default: return AppleProColors.warning
            }
        }()
        return HStack(spacing: 10) {
            Circle()
                .fill(dotColor)
                .frame(width: 14, height: 14)
                .overlay(Circle().strokeBorder(Theme.separator.opacity(0.6), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.12), radius: 4)
            VStack(alignment: .leading, spacing: 1) {
                Text(lamp.name)
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                Text(lamp.error.isEmpty ? lamp.phase.title : "\(lamp.phase.title) · \(lamp.error)")
                    .scaledFont(11, weight: .medium)
                    .foregroundStyle(phaseColor)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if lamp.phase == .settling || lamp.phase == .connecting {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Image(systemName: lamp.phase == .ready ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(phaseColor)
            }
            Button {
                groupStore.remove(lamp.id)
            } label: {
                Image(systemName: "minus.circle.fill")
                    .font(.system(size: 19))
                    .foregroundStyle(AppleProColors.danger.opacity(0.55))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.88, brightness: 0))
            .accessibilityLabel("移除 \(lamp.name)")
        }
        .padding(.vertical, 5)
    }

    // MARK: - 群控选灯弹窗

    private var groupPickerSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 10) {
                    if !groupStore.powerReady {
                        Label("蓝牙未就绪，请确认系统蓝牙已开启后重试", systemImage: "antenna.radiowaves.left.and.right.slash")
                            .scaledFont(12, weight: .semibold)
                            .foregroundStyle(Theme.secondary)
                            .frame(maxWidth: .infinity, minHeight: 80)
                    } else if groupStore.candidates.isEmpty {
                        VStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.regular)
                            Text("正在扫描附近的日行灯…")
                                .scaledFont(12, weight: .semibold)
                                .foregroundStyle(Theme.secondary)
                            Text("只显示速牛产品目录里的灯")
                                .scaledFont(11)
                                .foregroundStyle(Theme.tertiary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 140)
                    } else {
                        ForEach(groupStore.candidates) { candidate in
                            Button {
                                groupStore.connect(candidate)
                                showGroupPicker = false
                                showToast("已加入「\(candidate.productName)」，等待模块就绪后同步")
                            } label: {
                                HStack(spacing: 10) {
                                    CircleIconBadge(icon: "lightbulb.fill", color: Theme.brand, size: 38)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(candidate.productName)
                                            .scaledFont(13.5, weight: .semibold)
                                            .foregroundStyle(Theme.label)
                                            .lineLimit(1)
                                        Text("\(candidate.name) · \(candidate.rssi) dBm")
                                            .scaledFont(11, weight: .medium)
                                            .foregroundStyle(Theme.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Theme.tertiary)
                                }
                                .padding(12)
                                .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                            .disabled(groupStore.lamps.contains(where: { $0.id == candidate.id }))
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("附近的灯具")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showGroupPicker = false } }
            }
            .onAppear { groupStore.startScan() }
            .onDisappear { groupStore.stopScan() }
        }
    }

    // MARK: - 状态提示条（GAUT/NAUT 认证状态 + 指令无回报警示）

    /// 「连上调不了」的原因提示：灯具推送的认证状态 + 指令无回报警示
    private var lampHintBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let auth = store.authStatusText {
                Label(auth, systemImage: "lock.shield.fill")
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(AppleProColors.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let hint = store.unconfirmedHint {
                Label(hint, systemImage: "questionmark.circle.fill")
                    .scaledFont(12)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppleProColors.warning.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - 颜色调节（紧凑色轮 + 实时色块）

    private var colorCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    sectionHeader("颜色调节", icon: "paintpalette.fill", color: Theme.brand)
                    Spacer()
                    Text("#\(hexText)")
                        .scaledFont(12, weight: .bold, design: .monospaced)
                        .foregroundStyle(Theme.label)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }

                // 左色轮右色块：色轮不再撑满整卡
                HStack(alignment: .center, spacing: 16) {
                    hsvWheel
                        .frame(width: 190, height: 190)

                    VStack(spacing: 10) {
                        // 本机选择色 / 设备回显色 并排展示
                        HStack(spacing: 12) {
                            VStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(currentColor)
                                    .frame(width: 60, height: 60)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .strokeBorder(.white, lineWidth: 3)
                                    )
                                    .shadow(color: Color.black.opacity(0.12), radius: 8)
                                Text("本机选择")
                                    .scaledFont(11, weight: .semibold)
                                    .foregroundStyle(Theme.secondary)
                            }
                            VStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(echoColor)
                                    .frame(width: 60, height: 60)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .strokeBorder(Theme.separator.opacity(0.6), lineWidth: 2)
                                    )
                                Text(store.echoSource ?? "设备回显")
                                    .scaledFont(11, weight: .semibold)
                                    .foregroundStyle(store.deviceColor == nil ? Theme.tertiary : Theme.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                            }
                        }
                        Text(saturation < 0.06 ? "白色" : "R\(rgb.r) G\(rgb.g) B\(rgb.b)")
                            .scaledFont(11, weight: .semibold, design: .monospaced)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                }

                // 预设色板：每个色点都是带名称/色值/选中态的按钮
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 5), spacing: 0) {
                    ForEach(presets.indices, id: \.self) { index in
                        let preset = presets[index]
                        let selected = abs(hue - preset.hue) < 2 && abs(saturation - preset.sat) < 0.03
                        Button {
                            hue = preset.hue
                            saturation = preset.sat
                            scheduleColorSend()
                        } label: {
                            Circle()
                                .fill(preset.color)
                                .frame(width: 30, height: 30)
                                .overlay(Circle().strokeBorder(selected ? Theme.label : .white, lineWidth: selected ? 3 : 2))
                                .shadow(color: Color.black.opacity(0.12), radius: selected ? 9 : 4)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableStyle(scale: 0.9, brightness: 0))
                        .accessibilityLabel(preset.name)
                        .accessibilityValue(hexString(preset.color))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
    }

    /// HSV 色轮：锥形渐变（色相）+ 径向白化（饱和度），拖动取色
    private var hsvWheel: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let center = size / 2
            let radius = center - 6
            let angleRad = hue * .pi / 180
            let dotR = saturation * (radius - 4)
            ZStack {
                Circle()
                    .fill(
                        AngularGradient(
                            colors: [0, 60, 120, 180, 240, 300, 360].map {
                                Color(hue: $0 / 360, saturation: 1, brightness: 1)
                            },
                            center: .center,
                            startAngle: .degrees(0),
                            endAngle: .degrees(360)
                        )
                    )
                    .frame(width: size - 12, height: size - 12)
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [.white, .white.opacity(0)],
                            center: .center,
                            startRadius: 0,
                            endRadius: radius
                        )
                    )
                    .frame(width: size - 12, height: size - 12)
                Circle()
                    .strokeBorder(.black.opacity(0.2), lineWidth: 1)
                    .frame(width: size - 12, height: size - 12)
                Circle()
                    .fill(.white)
                    .frame(width: 18, height: 18)
                    .shadow(color: .black.opacity(0.3), radius: 4)
                    .overlay(Circle().fill(currentColor).frame(width: 13, height: 13))
                    .position(x: center + cos(angleRad) * dotR, y: center + sin(angleRad) * dotR)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let dx = value.location.x - center
                        let dy = value.location.y - center
                        let distance = sqrt(dx * dx + dy * dy)
                        guard distance <= radius else { return }
                        var newHue = atan2(dy, dx) * 180 / .pi
                        if newHue < 0 { newHue += 360 }
                        hue = newHue
                        saturation = min(1, distance / radius)
                        colorDragging = true
                        scheduleColorSend()
                    }
                    .onEnded { _ in colorDragging = false }
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("色相与饱和度色轮")
        .accessibilityValue("色相 \(Int(hue.rounded()))°，饱和度 \(Int((saturation * 100).rounded()))%")
        .accessibilityHint("上下轻扫调整色相，更多操作可调整饱和度")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjustHue(by: 15)
            case .decrement: adjustHue(by: -15)
            @unknown default: break
            }
        }
        .accessibilityAction(named: Text("提高饱和度")) { adjustSaturation(by: 0.1) }
        .accessibilityAction(named: Text("降低饱和度")) { adjustSaturation(by: -0.1) }
    }

    /// VoiceOver 可调色轮：轻扫调色相，自定义操作调饱和度
    private func adjustHue(by delta: Double) {
        hue = (hue + delta + 360).truncatingRemainder(dividingBy: 360)
        scheduleColorSend()
    }

    private func adjustSaturation(by delta: Double) {
        saturation = min(1, max(0, saturation + delta))
        scheduleColorSend()
    }

    private func hexString(_ color: Color) -> String {
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X",
                      Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    // MARK: - 亮度 / 速度（单卡双滑条）

    private var levelsCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader("亮度与速度", icon: "slider.horizontal.3", color: Theme.brand)
                levelRow(icon: "sun.max.fill", title: "灯光亮度", value: $brightness,
                         deviceValue: store.deviceBrightness,
                         dragging: $brightnessDragging, kind: .brightness)
                Divider()
                levelRow(icon: "forward.end.fill", title: "模式速度", value: $speed,
                         deviceValue: store.deviceSpeed,
                         dragging: $speedDragging, kind: .speed)
            }
        }
    }

    /// 单行滑条：标题 + 设备回报徽标 + 当前值，滑条通栏好拖；
    /// 松手即下发（拖动期间 300ms 节流合并）
    private func levelRow(icon: String, title: String, value: Binding<Double>,
                          deviceValue: Int?, dragging: Binding<Bool>, kind: LevelKind) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.brand)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(title)
                        .scaledFont(13, weight: .semibold)
                        .foregroundStyle(Theme.label)
                    Spacer(minLength: 8)
                    if let deviceValue {
                        Text("设备 \(deviceValue)")
                            .scaledFont(11, weight: .bold, design: .rounded)
                            .foregroundStyle(AppleProColors.charge)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(AppleProColors.charge.opacity(0.10), in: Capsule())
                    }
                    Text("\(Int(value.wrappedValue * 255))")
                        .scaledFont(15, weight: .bold, design: .rounded)
                        .foregroundStyle(Theme.label)
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                }
                Slider(value: value, in: 0...1) { editing in
                    dragging.wrappedValue = editing
                    if !editing { scheduleLevelSend(kind, immediate: true) }
                }
                .tint(Theme.brand)
                .onChange(of: value.wrappedValue) { _, _ in
                    guard dragging.wrappedValue else { return }
                    scheduleLevelSend(kind)
                }
            }
        }
    }

    // MARK: - 模式库（按产品目录，每产品独立数据，速调试同款离线库）

    /// 分组列表：保持库内原序，组内模式原序
    private var libraryGroups: [(id: String, title: String, modes: [LampLibraryMode])] {
        var order: [String] = []
        var buckets: [String: [LampLibraryMode]] = [:]
        for mode in store.libraryModes {
            if buckets[mode.groupName] == nil { order.append(mode.groupName) }
            buckets[mode.groupName, default: []].append(mode)
        }
        return order.map { key in
            let title = store.libraryModes.first { $0.groupName == key }?.groupTitle ?? key
            return (key, title, buckets[key] ?? [])
        }
    }

    private var modeCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    sectionHeader("模式库", icon: "square.grid.2x2.fill", color: Theme.brand)
                    Spacer()
                    if !store.libraryModes.isEmpty {
                        Text("\(store.libraryModes.count) 个")
                            .scaledFont(11, weight: .bold)
                            .foregroundStyle(Theme.brand)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Theme.surfaceAlt, in: Capsule())
                    }
                }

                if let product = store.catalogProductName {
                    Text("产品「\(product)」的专属模式，点按即下发。")
                        .scaledFont(11)
                        .foregroundStyle(Theme.secondary)
                }

                if store.libraryModes.isEmpty {
                    Text(store.catalogProductName == nil
                         ? "未匹配到产品目录，暂无该产品的模式数据。"
                         : "产品目录中暂未收录该产品的模式。")
                        .font(Theme.footnote)
                        .foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                } else {
                    // 分组 tab（开机/行车/转向/急刹…），横滑切换
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(libraryGroups, id: \.id) { group in
                                let selected = group.id == activeGroupKey
                                Button {
                                    selectedGroupKey = group.id
                                } label: {
                                    HStack(spacing: 5) {
                                        Text(group.title)
                                        Text("\(group.modes.count)")
                                            .scaledFont(11, weight: .heavy)
                                            .opacity(0.75)
                                    }
                                    .scaledFont(12.5, weight: .bold)
                                    .foregroundStyle(selected ? AppleProColors.onAction : Theme.label)
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 7)
                                    .background(
                                        selected ? AnyShapeStyle(Theme.brand) : AnyShapeStyle(Theme.surfaceAlt),
                                        in: Capsule())
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(PressableStyle(scale: 0.94, brightness: 0))
                            }
                        }
                        .padding(.vertical, 1)
                    }

                    // 当前分组的模式网格：3 列紧凑（此前 2 列块太宽），色块动画预览 + 名称
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                        ForEach(activeGroupModes) { mode in
                            libraryModeTile(mode)
                        }
                    }
                }
            }
        }
    }

    /// 当前选中的分组（状态里的 key 失效时回退第一个分组，产品切换后自动跟随）
    private var activeGroupKey: String {
        if libraryGroups.contains(where: { $0.id == selectedGroupKey }) { return selectedGroupKey }
        return libraryGroups.first?.id ?? ""
    }

    private var activeGroupModes: [LampLibraryMode] {
        libraryGroups.first { $0.id == activeGroupKey }?.modes ?? []
    }

    /// 模式格（3 列紧凑）：色块动画预览 + 名称，点按即下发；设备回报的当前模式号也会高亮
    private func libraryModeTile(_ mode: LampLibraryMode) -> some View {
        let selected = appliedModeId == mode.id
            || (store.deviceMode != nil && mode.number == store.deviceMode)
        return Button {
            appliedModeId = mode.id
            Task {
                await store.applyLibraryMode(mode)
                showToast(store.lastError.isEmpty
                          ? "已下发「\(mode.displayName)」"
                          : "下发失败：\(store.lastError)")
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                LampModePreviewChip(visual: mode.visual)
                    .frame(height: 16)
                Text(mode.displayName)
                    .scaledFont(11, weight: .semibold)
                    .foregroundStyle(selected ? Theme.brand : Theme.label)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                selected ? Theme.brand.opacity(0.10) : Theme.surfaceAlt,
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(selected ? Theme.brand.opacity(0.55) : Theme.separator.opacity(0.5), lineWidth: 1)
            )
        }
        .buttonStyle(PressableStyle(scale: 0.95, brightness: 0))
    }

    // MARK: - 底部命令状态条

    private var commandStatusBar: some View {
        HStack(spacing: 8) {
            Image(systemName: store.lastError.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(store.lastError.isEmpty ? AppleProColors.charge : AppleProColors.danger)
            Text(statusText)
                .scaledFont(12, weight: .semibold)
                .foregroundStyle(store.lastError.isEmpty ? Theme.secondary : AppleProColors.danger)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private var statusText: String {
        if !store.lastError.isEmpty { return store.lastError }
        if settling { return "主灯模块就绪中，调节即将开放" }
        if canControl {
            return groupStore.readyCount > 0
                ? "主灯已就绪 · 群控 \(groupStore.readyCount) 台同步"
                : "设备已就绪，可以开始调试"
        }
        return connected ? "等待灯具模块就绪" : "未连接设备"
    }

    // MARK: - 发送合并（拖动期间 250-300ms 一拍，到点发最新值）

    /// 颜色：拖动色轮/预设期间 250ms 一拍
    private func scheduleColorSend() {
        guard !colorSendScheduled else { return }
        colorSendScheduled = true
        Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            colorSendScheduled = false
            guard canControl else { return }
            let c = rgb
            await store.setColor(red: c.r, green: c.g, blue: c.b)
        }
    }

    /// 亮度/速度：拖动期间 300ms 一拍；松手立即发最终值
    private func scheduleLevelSend(_ kind: LevelKind, immediate: Bool = false) {
        guard canControl else { return }
        if immediate {
            levelSendScheduled = false
            switch kind {
            case .brightness:
                Task { await store.setGeneric(LampProtocol.GenericCommand.brightness, value: Int(brightness * 255)) }
            case .speed:
                Task { await store.setGeneric(LampProtocol.GenericCommand.modeSpeed, value: Int(speed * 255)) }
            }
            return
        }
        guard !levelSendScheduled else { return }
        levelSendScheduled = true
        Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            levelSendScheduled = false
            guard canControl else { return }
            switch kind {
            case .brightness:
                await store.setGeneric(LampProtocol.GenericCommand.brightness, value: Int(brightness * 255))
            case .speed:
                await store.setGeneric(LampProtocol.GenericCommand.modeSpeed, value: Int(speed * 255))
            }
        }
    }

    // MARK: - 诊断弹窗

    private var diagnosticsSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    AppleCard(padding: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            ConnectionBannerTile(
                                connected: connected,
                                deviceName: ble.connectedDevice(for: .lamp)?.displayName ?? ""
                            )
                            LazyVGrid(
                                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                                spacing: 8
                            ) {
                                StatusTile(icon: "paintpalette.fill", title: "产品",
                                           value: store.catalogProductName ?? "未匹配目录")
                                StatusTile(icon: "square.grid.2x2.fill", title: "模式库",
                                           value: "\(store.libraryModes.count) 个")
                                StatusTile(icon: "lightbulb.2.fill", title: "群控同步",
                                           value: "\(groupStore.readyCount) 台")
                                StatusTile(icon: "number", title: "调试协议", value: "通用 RGB")
                            }
                        }
                    }

                    LogPanel(title: "通信日志", logs: store.logs)

                    Button {
                        UIPasteboard.general.string = store.logs.joined(separator: "\n")
                        copyToast = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copyToast = false }
                    } label: {
                        Label("复制通信日志", systemImage: "doc.on.doc")
                            .scaledFont(14, weight: .semibold)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 44)
                            .foregroundStyle(Theme.brand)
                            .background(Theme.brand.opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.buttonRadius, style: .continuous))
                    }
                    .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showDiagnostics = false } }
            }
            .overlay(alignment: .bottom) {
                if copyToast {
                    ToastView(text: "已复制到剪贴板")
                        .padding(.bottom, 24)
                        .transition(Motion.gatedTransition(.move(edge: .bottom).combined(with: .opacity)))
                }
            }
            .animation(Motion.gated(.easeOut(duration: 0.2)), value: copyToast)
        }
    }

    private func sectionHeader(_ title: String, icon: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(color)
            Text(title)
                .scaledFont(15, weight: .bold)
                .foregroundStyle(Theme.label)
        }
    }
}

/// 模式色块动画预览：按名称推断的色板/灯效渲染——
/// 彩虹=全谱流光、呼吸=明暗脉动、频闪=急闪、流动=亮带横扫、常亮=静态渐变。
/// 动画走 Core Animation（repeatForever），仅可见格子各自跑，不占主线程。
struct LampModePreviewChip: View {
    let visual: LampLibraryMode.Visual

    @State private var hueShift = false
    @State private var breathe = false
    @State private var strobe = false
    @State private var flowing = false

    private var colors: [Color] {
        visual.stops.map { DomainColor.color(red: $0.0, green: $0.1, blue: $0.2) }
    }

    private var opacityLevel: Double {
        switch visual.effect {
        case .breathe: return breathe ? 0.45 : 1.0
        case .strobe: return strobe ? 0.2 : 1.0
        default: return 1.0
        }
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
                    .hueRotation(.degrees(visual.effect == .rainbow && hueShift ? 360 : 0))
                if visual.effect == .flow {
                    LinearGradient(colors: [.white.opacity(0), .white.opacity(0.85), .white.opacity(0)],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: geo.size.width * 0.55)
                        .offset(x: flowing ? geo.size.width * 1.3 : -geo.size.width * 1.3)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .opacity(opacityLevel)
        .onAppear(perform: startAnimation)
    }

    private func startAnimation() {
        switch visual.effect {
        case .rainbow:
            withAnimation(Motion.gated(.linear(duration: 4).repeatForever(autoreverses: false))) { hueShift = true }
        case .breathe:
            withAnimation(Motion.gated(.easeInOut(duration: 1.2).repeatForever(autoreverses: true))) { breathe = true }
        case .strobe:
            withAnimation(Motion.gated(.easeInOut(duration: 0.35).repeatForever(autoreverses: true))) { strobe = true }
        case .flow:
            withAnimation(Motion.gated(.linear(duration: 1.1).repeatForever(autoreverses: false))) { flowing = true }
        case .steady:
            break
        }
    }
}
