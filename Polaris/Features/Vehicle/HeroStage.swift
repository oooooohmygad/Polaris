import SceneKit
import SwiftUI
import UIKit

/// 主视觉背景来源
enum BackdropSelection: Equatable {
    case video
    case photo
    case theme(VehicleTheme)

    var isDefault: Bool {
        if case .theme(let theme) = self { return theme.isDefault }
        return false
    }

    /// 视频 / 壁纸主题需要和下方页面做渐隐，默认灰底不用
    var blendsIntoPage: Bool { !isDefault }
}

/// 车辆主视觉：左右贴边铺满，背景走 `.background` 不参与布局测量
struct HeroStage: View {
    let vehicle: Vehicle
    let selection: BackdropSelection
    let videoURL: URL?
    let videoPoster: UIImage?
    let photo: UIImage?
    let modelScene: SCNScene?
    /// 接口给的是 glb 时就地渲染（与安卓版同一套 model-viewer）
    var modelGLBFile: URL? = nil
    var localVehiclePhotoURL: URL? = nil
    var prefers3D: Bool = false
    /// 3D 模型下载失败（常见于仪表 Wi-Fi 等无互联网网络）：回落官方车图并提示，点提示可重试
    var modelGLBFailed: Bool = false
    var onRetryModel: (() -> Void)? = nil
    /// 车辆 Tab 是否在前台：不在时暂停背景视频与 3D 渲染，翻页不吃 GPU
    var screenActive: Bool = true
    /// 全车灯跟随外观深浅色：深色亮灯，nil 不下发
    var lightsOn: Bool? = nil
    /// 实时电池充电态；列表里的充电标记不再当默认
    var liveCharging: Bool? = nil
    /// 电池接口在拉取中（首次进入/切车）：电量区显示骨架而不是 0% 空数据
    var batteryLoading: Bool = false
    /// 真实坐垫状态：开→3D 模型坐垫自动打开，关→自动合上
    var seatOpen: Bool = false
    /// 状态变化计数，变化时触发 jhSetSeat 下发
    var seatSyncToken: Int = 0
    /// 官方胎压接口读数（bar），优先于车辆详情里的字段
    var tireFrontBar: Double? = nil
    var tireRearBar: Double? = nil
    var tireFrontTemp: Double? = nil
    var tireRearTemp: Double? = nil
    var topInset: CGFloat = 12
    var height: CGFloat = 470
    let onPickVehicle: () -> Void
    let onPickModel: () -> Void
    /// 极核云端官方主题（位于车辆背景与仪表壁纸之间）
    var onOpenOfficialThemes: (() -> Void)? = nil
    /// 车机仪表壁纸（不是英雄区背景）
    let onOpenDashboardWallpaper: () -> Void
    /// 官方消息收件箱
    var onOpenMessages: (() -> Void)? = nil
    var unreadCount: Int = 0
    /// 车辆页动态主题（视频背景）
    let onOpenTheme: () -> Void
    let onOpenCushion: () -> Void
    /// 胎压监测二级页
    var onOpenTire: (() -> Void)? = nil
    /// 电量详情
    var onOpenBattery: (() -> Void)? = nil
    /// 拖 3D 时通知外层停掉页面滚动
    var onInteract: ((Bool) -> Void)? = nil
    /// 多车才显示左上角切换箭头
    var canSwitchVehicle: Bool = true
    /// 递增后 3D 回到初始角度并重新显示胎压标注
    var cameraReset: Int = 0
    /// 顶栏是否内置于主视觉。首页整页滚动后顶栏由外层固定渲染（不随页面滚走），
    /// 这里只留等高占位，保证电量区位置不变
    var showsTopRow: Bool = true
    /// 自学习剩余续航（km）；有稳定样本时替代官方表显续航并附带「实测」标识
    var learnedRangeKm: Int? = nil

    @State private var renderedGLB: URL?
    @State private var failedGLB: URL?
    @State private var modelRotated = false
    @State private var localReset = 0
    /// scrim 覆盖文字区（顶栏 + 电量块 + 状态行）的余量，随 Dynamic Type 放大
    @ScaledMetric(relativeTo: .title2) private var scrimTextSpan: CGFloat = 190
    private var glbVisible: Bool { renderedGLB != nil && renderedGLB == modelGLBFile }

    private var onDark: Bool { !selection.isDefault || videoURL != nil }

    private var primary: Color { onDark ? .white : Theme.label }
    private var secondaryText: Color { onDark ? Color.white.opacity(0.82) : Theme.secondary }

    /// 深色主视觉（照片/视频主题）上的状态文字：浅色方案下的 charge/warning/danger 是深色，
    /// 压在暗色 scrim 上对比不足；这里回退为白字，状态仍由文案与图标表达。
    private func onDarkStatus(_ color: Color) -> Color { onDark ? .white : color }

    /// 主题底边伸进内容区的渐隐高度
    static let pageBlend: CGFloat = 36

    private var charging: Bool { liveCharging == true }

    var body: some View {
        let tail = selection.blendsIntoPage ? Self.pageBlend : 0
        return ZStack(alignment: .top) {
            backdrop
                .frame(height: height + tail)
                .mask(alignment: .top) { backdropMask(total: height + tail) }
                .allowsHitTesting(false)

            bottomWash(tail: tail)
                .frame(height: height + tail, alignment: .bottom)
                .allowsHitTesting(false)

            carLayer
                .frame(height: height)
                .clipped()

            VStack(spacing: 0) {
                if showsTopRow {
                    topRow
                } else {
                    // 顶栏外置固定时保留等高占位，电量区起始位置不变
                    Color.clear.frame(height: 38)
                }
                batteryBlock
                    .padding(.top, 10)
                statusRow
                    .padding(.top, 10)
                Spacer(minLength: 0)
                    .allowsHitTesting(false)
                tireBar
                    .padding(.bottom, selection.blendsIntoPage ? 10 : 6)
            }
            .padding(.horizontal, 18)
            .padding(.top, topInset)
            .background(Color.clear)
            .frame(height: height)
            .clipped()
            .allowsHitTesting(true)
        }
        .frame(height: height + tail, alignment: .top)
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private func resetCamera() {
        localReset += 1
        if modelGLBFile == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.68) {
                modelRotated = false
            }
        }
    }

    // MARK: - 背景

    @ViewBuilder
    private var backdrop: some View {
        Group {
            switch selection {
                case .video:
                    videoBackdrop(url: videoURL, poster: videoPoster.map { .image($0) } ?? .none, plays: screenActive)

            case .photo:
                if let photo {
                    fillImage(photo).overlay(scrim)
                } else {
                    placeholderBackdrop.overlay(scrim)
                }

            case .theme(let theme):
                if theme.isDefault {
                    Theme.groupedBackground
                } else if let remote = theme.videoURL {
                    // 云端动态主题：封面垫底 + 循环视频（以前只贴了静图）
                    videoBackdrop(url: remote, poster: .remote(theme.posterURL), plays: screenActive)
                } else {
                    themeBackground(theme).overlay(scrim)
                }
            }
        }
        .clipped()
    }

    private func backdropMask(total: CGFloat) -> some View {
        let fadeStart = total > 1 ? min(0.94, max(0.62, height / total)) : 1
        return LinearGradient(
            stops: selection.blendsIntoPage
                ? [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: fadeStart),
                    .init(color: Color.black.opacity(0.4), location: min(1, fadeStart + 0.2)),
                    .init(color: .clear, location: 1)
                ]
                : [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: 1)
                ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    @ViewBuilder
    private func bottomWash(tail: CGFloat) -> some View {
        if tail > 0 {
            LinearGradient(
                stops: [
                    .init(color: Theme.groupedBackground.opacity(0), location: 0),
                    .init(color: Theme.groupedBackground.opacity(0.28), location: 0.45),
                    .init(color: Theme.groupedBackground.opacity(0.72), location: 0.78),
                    .init(color: Theme.groupedBackground.opacity(0.92), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: tail + 36)
            .allowsHitTesting(false)
        }
    }

    private enum PosterSource {
        case none
        case image(UIImage)
        case remote(URL?)
    }

    @ViewBuilder
    private func videoBackdrop(url: URL?, poster: PosterSource, plays: Bool = true) -> some View {
        if let url {
            ZStack {
                switch poster {
                case .image(let img):
                    fillImage(img)
                case .remote(let remote):
                    if let remote {
                        Color.clear.overlay {
                            CachedRemoteImage(url: remote, contentMode: .fill)
                        }
                        .clipped()
                    } else {
                        Color(hex: 0x0B1A16)
                    }
                case .none:
                    Color(hex: 0x0B1A16)
                }

                CachedLoopingVideo(url: url, fadeBottom: selection.blendsIntoPage, plays: plays)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .allowsHitTesting(false)

                // 视频层 fadeBottom 会把底部 78%~100% 渐隐到透明，露出垫底的 poster
                //（自定义视频时 poster = 视频开头 0.2s 的静帧 → 轮胎下方出现「视频开始的残影」）。
                // 这里按视频可见度的反比垫页面色（stops 对齐 LoopingVideoView.fadeMask）：
                // 视频越透明处页面色越实，合成 = 淡化视频 + 页面色，静帧被页面色盖死，
                // 从机制上排除任何垫底层透出。页面色随深浅色自动切换。
                if selection.blendsIntoPage {
                    LinearGradient(
                        stops: [
                            .init(color: Theme.groupedBackground.opacity(0), location: 0),
                            .init(color: Theme.groupedBackground.opacity(0), location: 0.78),
                            .init(color: Theme.groupedBackground.opacity(0.65), location: 0.90),
                            .init(color: Theme.groupedBackground.opacity(1), location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .allowsHitTesting(false)
                }
            }
            .clipped()
            .overlay(scrim)
        } else {
            placeholderBackdrop.overlay(scrim)
        }
    }

    private func fillImage(_ image: UIImage) -> some View {
        Color.clear
            .overlay {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .allowsHitTesting(false)
            }
            .clipped()
    }

    @ViewBuilder
    private func themeBackground(_ theme: VehicleTheme) -> some View {
        if let poster = theme.posterURL {
            ZStack {
                LinearGradient(colors: theme.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                Color.clear.overlay {
                    CachedRemoteImage(url: poster, contentMode: .fill)
                }
                .clipped()
            }
        } else {
            LinearGradient(colors: theme.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private var placeholderBackdrop: some View {
        LinearGradient(
            colors: [Color(hex: 0x102A38), Color(hex: 0x1E4A5A), Color(hex: 0x2C6E63)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// 压住顶栏 + 电量块 + 状态行：最亮照片上白字也 ≥4.5:1，之后快速淡出，不压车图中段
    private var scrim: some View {
        let total = max(height + (selection.blendsIntoPage ? Self.pageBlend : 0), 1)
        let textBottom = min(0.82, max(0.40, (topInset + scrimTextSpan) / total))
        return LinearGradient(
            stops: [
                .init(color: Color(hex: 0x080E18).opacity(0.70), location: 0),
                .init(color: Color(hex: 0x080E18).opacity(0.66), location: textBottom),
                .init(color: Color(hex: 0x080E18).opacity(0.30), location: min(1, textBottom + 0.12)),
                .init(color: Color.clear, location: min(1, textBottom + 0.28))
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .allowsHitTesting(false)
    }

    // MARK: - 车 / 3D

    /// 车图和顶栏电量之间留空，避免贴在标题下面
    private var carTopPad: CGFloat { topInset + 70 }
    /// 3D 比 2D 更靠上一点，镜头拉近后不要离顶栏太远；下移用 offset，不缩画布
    private var glbTopPad: CGFloat { topInset + 44 }
    /// 底部留量给胎压标注；2D 稍紧
    private var carBottomPad: CGFloat { prefers3D ? 28 : 20 }
    /// 3D 整体下移，贴近底部胎压标注（画布尺寸不变，车不会被压小）
    private var glbDropOffset: CGFloat { 14 }
    private var hasTire: Bool { validBar(frontBar) != nil || validBar(rearBar) != nil }
    private var has3D: Bool { prefers3D || modelGLBFile != nil || modelScene != nil }
    private var showTireMarks: Bool { hasTire && (!has3D || !modelRotated) }

    /// 3D 还没就绪时隐藏坐垫按钮，别让它浮在 loading 文案上
    private var seatButtonHidden: Bool {
        modelGLBFile != nil && failedGLB != modelGLBFile && !glbVisible
    }

    @ViewBuilder
    private var carLayer: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let modelGLBFile, modelGLBFile != failedGLB {
                    ZStack {
                        if !glbVisible { fallbackCar }

                        Color.clear
                            .overlay {
                                ModelViewerWebView(
                                    glbFile: modelGLBFile,
                                    reuseKey: "hero-\(vehicle.vinNo)-flat2",
                                    interactive: true,
                                    autoRotate: false,
                                    resetToken: cameraReset + localReset,
                                    active: screenActive,
                                    lightsOn: lightsOn,
                                    onDrag: { dragging in
                                        if dragging { modelRotated = true }
                                        onInteract?(dragging)
                                    },
                                    onTap: onPickModel,
                                    onOrbitChanged: { rotated in
                                        modelRotated = rotated
                                    },
                                    onReady: { renderedGLB = modelGLBFile },
                                    onLoadFailed: {
                                        renderedGLB = nil
                                        failedGLB = modelGLBFile
                                    },
                                    onLoading: { renderedGLB = nil },
                                    seatOpen: seatOpen,
                                    seatToken: seatSyncToken
                                )
                                .padding(.top, glbTopPad)
                                .padding(.bottom, carBottomPad)
                                .allowsHitTesting(glbVisible)
                            }
                    }
                    .simultaneousGesture(heroDrag)
                        // 双击复位到初始姿态；单击保持原有「更换车辆外观」入口
                        .simultaneousGesture(
                            TapGesture(count: 2)
                                .exclusively(before: TapGesture())
                                .onEnded { tap in
                                    switch tap {
                                    case .first: resetCamera()
                                    case .second: onPickModel()
                                    }
                                }
                        )
                        .offset(y: glbDropOffset)
                        .onChange(of: vehicle.vinNo) { _, _ in
                            modelRotated = false
                        }
                } else if let modelScene {
                    VehicleSceneView(
                        scene: modelScene,
                        interactive: true,
                        autoSpin: false,
                        spinSpeed: 0,
                        resetToken: cameraReset + localReset,
                        active: screenActive,
                        onDrag: { dragging in
                            if dragging { modelRotated = true }
                            onInteract?(dragging)
                        }
                    )
                    .padding(.top, glbTopPad)
                    .padding(.bottom, carBottomPad)
                    .offset(y: glbDropOffset)
                    .simultaneousGesture(heroDrag)
                    .simultaneousGesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { tap in
                        switch tap {
                        case .first: resetCamera()
                        case .second: onPickModel()
                        }
                    })
                } else {
                    fallbackCar
                    if prefers3D && (modelGLBFailed || failedGLB != nil && failedGLB == modelGLBFile) {
                        Button {
                            failedGLB = nil
                            onRetryModel?()
                        } label: {
                            Label("3D 车模未载入，点按重试", systemImage: "arrow.clockwise")
                                .font(Theme.caption)
                                .foregroundStyle(Theme.label)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .frame(minHeight: 44)
                                .background(Capsule().fill(.ultraThinMaterial))
                        }
                        .buttonStyle(PressableStyle(scale: 0.95, brightness: 0))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 4)
                    }
                }
            }

            // 坐垫：叠在车图右上，不进顶栏；
            // 3D 加载中隐藏，避免压在 loading 文案上
            if !seatButtonHidden {
                Button(action: onOpenCushion) {
                    SeatIcon(size: 18, open: seatOpen)
                        .foregroundStyle(Theme.label)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(
                            Capsule(style: .continuous)
                                .fill(AppleProColors.surface.opacity(0.82))
                        )
                        .shadow(color: Color.black.opacity(0.08), radius: 8, y: 2)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.94, brightness: 0))
                .padding(.top, topInset + 126)
                .padding(.trailing, 30)
                .accessibilityLabel(seatOpen ? "坐垫已打开" : "打开坐垫")
                .animation(Motion.gated(.easeInOut(duration: 0.2)), value: seatOpen)
            }
        }
        .transaction { $0.animation = nil }
    }

    private var fallbackCar: some View {
        twoDCar
            .padding(.top, carTopPad)
            .padding(.horizontal, 4)
            .padding(.bottom, carBottomPad)
            .contentShape(Rectangle())
            .onTapGesture(perform: onPickModel)
            .accessibilityAction(named: Text("更换车辆外观")) { onPickModel() }
    }

    private var twoDCar: some View {
        Color.clear
            .overlay(alignment: .bottom) {
                ZStack(alignment: .bottom) {
                    Ellipse()
                        .fill(Color.black.opacity(onDark ? 0.22 : 0.07))
                        .frame(width: 260, height: 14)
                        .blur(radius: 6)
                        .offset(y: 6)
                    if let url = localVehiclePhotoURL ?? vehicle.imageURL {
                        BottomFitVehicleImage(url: url).id(url)
                    } else {
                        placeholder
                    }
                }
                .padding(.horizontal, 6)
                .scaleEffect(0.98, anchor: .bottom)
                .shadow(color: Color.black.opacity(onDark ? 0.28 : 0.10), radius: 16, x: 0, y: 10)
            }
            .transaction { $0.animation = nil }
    }

    private var placeholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "bolt.car.fill")
                .font(.system(size: 54, weight: .regular))
            Text("暂未获取车辆图片")
                .font(Theme.caption)
        }
        .foregroundStyle(primary.opacity(0.7))
    }

    // MARK: - 顶部：车名 + 主题(衣服) + 仪表壁纸

    /// 顶栏实际渲染交给 HeroTopBar；整页滚动时可由外层用同一组件固定渲染
    private var topRow: some View {
        HeroTopBar(
            vehicle: vehicle,
            selection: selection,
            videoURL: videoURL,
            canSwitchVehicle: canSwitchVehicle,
            onPickVehicle: onPickVehicle,
            onOpenTheme: onOpenTheme,
            onOpenOfficialThemes: onOpenOfficialThemes,
            onOpenDashboardWallpaper: onOpenDashboardWallpaper,
            onOpenMessages: onOpenMessages,
            unreadCount: unreadCount
        )
    }

    // MARK: - 电量（电量% + 续航挤在左侧，短进度条 140×6）

    private var batteryBlock: some View {
        let energy = charging ? onDarkStatus(AppleProColors.charge) : primary
        let content = VStack(alignment: .leading, spacing: 7) {
            if batteryLoading, vehicle.soc <= 0 {
                // 电量接口在拉：骨架占位，不闪 0%
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        SkeletonBar(width: 64, height: 24, radius: 8)
                        SkeletonBar(width: 92, height: 15, radius: 6)
                    }
                    SkeletonBar(height: 6, radius: 3)
                        .frame(width: 140)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text("\(soc)")
                        .scaledFont(24, weight: .semibold)
                        .foregroundStyle(energy)
                        .monospacedDigit()
                    Text("%")
                        .scaledFont(13, weight: .medium)
                        .foregroundStyle(charging ? onDarkStatus(AppleProColors.charge) : secondaryText)
                        .padding(.trailing, 9)

                    let shownRange = learnedRangeKm ?? vehicle.rangeKm
                    Text("\(shownRange)")
                        .scaledFont(15, weight: .semibold)
                        .foregroundStyle(primary)
                        .monospacedDigit()
                    Text("km")
                        .scaledFont(13, weight: .medium)
                        .foregroundStyle(secondaryText)
                    if learnedRangeKm != nil {
                        Text("实测")
                            .scaledFont(9.5, weight: .semibold)
                            .foregroundStyle(onDark ? Color.white.opacity(0.92) : AppleProColors.action)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule().fill(
                                    onDark
                                        ? Color.white.opacity(0.18)
                                        : AppleProColors.action.opacity(0.12)
                                )
                            )
                            .padding(.leading, 4)
                    }
                }

                ChargingBar(
                    progress: socRatio,
                    charging: charging,
                    track: primary.opacity(0.18),
                    fill: socColor
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: 44)
        .contentShape(Rectangle())

        return Group {
            if let onOpenBattery {
                Button(action: onOpenBattery) { content }
                    .buttonStyle(.plain)
                    .accessibilityLabel("电池详情")
                    .accessibilityValue(batteryReadout)
            } else {
                content
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("电池详情")
                    .accessibilityValue(batteryReadout)
            }
        }
    }

    /// VoiceOver 值：保留电量、续航与充电态（标签不再覆盖读数）
    private var batteryReadout: String {
        if batteryLoading, vehicle.soc <= 0 { return "加载中" }
        var text = "\(soc)%，续航 \(learnedRangeKm ?? vehicle.rangeKm) 公里"
        if learnedRangeKm != nil { text += "，实测" }
        if charging { text += "，充电中" }
        return text
    }

    private var statusRow: some View {
        HStack(spacing: 10) {
            signalBars

            if charging {
                ChargingChip(tint: onDarkStatus(AppleProColors.charge))
            }

            HStack(spacing: 4) {
                Image(systemName: vehicle.isLocked ? "lock.fill" : "lock.open.fill")
                    .font(.system(size: 11, weight: .semibold))
                Text(vehicle.isLocked ? "已关机" : "已开机")
                    .scaledFont(11, weight: .semibold)
            }
            .foregroundStyle(vehicle.isLocked ? primary.opacity(0.92) : onDarkStatus(AppleProColors.warning))

            Spacer(minLength: 0)
        }
    }

    /// 四格信号，用 gsmRxLevel 0–5
    private var signalBars: some View {
        let level = min(5, max(0, vehicle.signalLevel))
        let active = onDark ? Color.white : Theme.brand
        let inactive = onDark ? Color.white.opacity(0.28) : Theme.tertiary.opacity(0.45)
        return HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(index < level ? active : inactive)
                    .frame(width: 3.5, height: CGFloat(5 + index * 3))
            }
        }
        .accessibilityLabel(vehicle.signalText ?? "信号 \(level)")
    }

    private var soc: Int { min(max(vehicle.soc, 0), 100) }
    private var socRatio: CGFloat { CGFloat(soc) / 100 }

    private var socColor: Color {
        if charging { return onDark ? AppleProColors.chargeOnDark : AppleProColors.charge }
        if soc <= 15 { return onDark ? AppleProColors.rgb(AppleProPalette.dangerDark) : AppleProColors.danger }
        if soc <= 30 { return onDark ? AppleProColors.rgb(AppleProPalette.warningDark) : AppleProColors.warning }
        return onDark ? .white : Theme.brand
    }

    // MARK: - 胎压

    @ViewBuilder
    private var tireBar: some View {
        if showTireMarks {
            Button {
                onOpenTire?()
            } label: {
                HStack(spacing: 0) {
                    tireColumn(title: "前轮", bar: validBar(frontBar), temp: tireFrontTemp)
                    tireColumn(title: "后轮", bar: validBar(rearBar), temp: tireRearTemp)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(onOpenTire == nil)
        }
    }

    private func tireColumn(title: String, bar: Double?, temp: Double?) -> some View {
        let tint = tireTint(bar)
        return VStack(spacing: 1) {
            Text(title)
                .scaledFont(9, weight: .medium)
                .foregroundStyle(tint)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(bar.map { String(format: "%.1f", $0) } ?? "--")
                    .scaledFont(15, weight: .semibold, design: .rounded)
                    .foregroundStyle(tint)
                    .monospacedDigit()
                Text("bar")
                    .scaledFont(9, weight: .medium)
                    .foregroundStyle(tint)
                if let temp, temp > -40, temp < 120 {
                    Text(String(format: "%.0f°", temp))
                        .scaledFont(9, weight: .medium)
                        .foregroundStyle(tint)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var frontBar: Double? {
        tireFrontBar ?? vehicle.tireFrontKpa.map { $0 / 100 }
    }

    private var rearBar: Double? {
        tireRearBar ?? vehicle.tireRearKpa.map { $0 / 100 }
    }

    /// 0 / 异常值不当成有效胎压
    private func validBar(_ value: Double?) -> Double? {
        guard let value, value > 0.3, value < 6 else { return nil }
        return value
    }

    private func tireTint(_ bar: Double?) -> Color {
        guard let bar else { return onDark ? Color.white.opacity(0.8) : Theme.tertiary }
        if bar < 1.8 { return onDarkStatus(AppleProColors.danger) }
        if bar < 2.1 || bar > 2.9 { return onDarkStatus(AppleProColors.warning) }
        return onDarkStatus(AppleProColors.charge)
    }

    private var heroDrag: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { _ in onInteract?(true) }
            .onEnded { _ in onInteract?(false) }
    }
}

/// 车辆页顶栏：车名切换 + 主题 / 仪表壁纸 / 消息。
/// 首页整页滚动后由外层固定渲染在屏幕顶部，不随内容滚走
struct HeroTopBar: View {
    let vehicle: Vehicle
    let selection: BackdropSelection
    var videoURL: URL? = nil
    var canSwitchVehicle: Bool = true
    let onPickVehicle: () -> Void
    let onOpenTheme: () -> Void
    var onOpenOfficialThemes: (() -> Void)? = nil
    let onOpenDashboardWallpaper: () -> Void
    var onOpenMessages: (() -> Void)? = nil
    var unreadCount: Int = 0

    private var onDark: Bool { !selection.isDefault || videoURL != nil }
    private var primary: Color { onDark ? .white : Theme.label }
    private var secondaryText: Color { onDark ? Color.white.opacity(0.82) : Theme.secondary }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onPickVehicle) {
                HStack(spacing: 5) {
                    Text(vehicle.name)
                        .scaledFont(19, weight: .heavy)
                        .foregroundStyle(primary)
                        .shadow(color: onDark ? Color.black.opacity(0.2) : .clear, radius: 8)
                        .fixedSize(horizontal: false, vertical: true)
                    if canSwitchVehicle {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(secondaryText)
                    }
                }
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
            // 不再按 canSwitchVehicle 禁用：只有一台车时这里改为打开 3D 车模选择，
            // 否则首次进入后点击车辆会完全无响应。
            .accessibilityLabel(canSwitchVehicle ? "切换车辆" : "选择 3D 车模")
            .accessibilityValue(vehicle.name)

            Spacer(minLength: 8)

            HStack(spacing: 1) {
                // 主题：衣服图标（车辆背景）
                frostedCircle(action: onOpenTheme, label: "车辆背景") {
                    Image("ThemeShirt")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 22, height: 22)
                }
                // 官方主题：极核账号下已有/可用的云端官方主题
                if let onOpenOfficialThemes {
                    frostedCircle(action: onOpenOfficialThemes, label: "官方主题") {
                        Image(systemName: "sparkles.rectangle.stack")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.label)
                    }
                }
                // 壁纸：车机仪表壁纸
                frostedCircle(action: onOpenDashboardWallpaper, label: "仪表壁纸") {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.label)
                }
                if let onOpenMessages {
                    frostedCircle(action: onOpenMessages, label: "消息", badge: unreadCount) {
                        Image(systemName: unreadCount > 0 ? "bell.badge.fill" : "bell.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.label)
                    }
                }
            }
        }
    }

    private func frostedCircle<Content: View>(
        action: @escaping () -> Void,
        label: String,
        badge: Int = 0,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Button(action: action) {
            content()
                .frame(width: 38, height: 38)
                .background(Circle().fill(AppleProColors.surface.opacity(0.82)))
                .shadow(color: Color.black.opacity(0.06), radius: 6, y: 1)
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text(badge > 9 ? "9+" : "\(badge)")
                            .scaledFont(9, weight: .bold)
                            .foregroundStyle(AppleProColors.onAction)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(AppleProColors.danger))
                            .offset(x: 4, y: -4)
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .accessibilityLabel(badge > 0 ? "\(label)，\(badge) 条未读" : label)
        }
        .buttonStyle(PressableStyle(scale: 0.9, brightness: 0))
    }
}

/// 状态行「充电中」小标
private struct ChargingChip: View {
    var tint: Color = AppleProColors.charge
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 11, weight: .semibold))
                .scaleEffect(pulse ? 1.15 : 0.9)
            Text("充电中")
                .scaledFont(11, weight: .semibold)
        }
        .foregroundStyle(tint)
        .onAppear {
            withAnimation(Motion.gated(.easeInOut(duration: 0.7).repeatForever(autoreverses: true))) {
                pulse = true
            }
        }
    }
}

/// 车图贴底等比缩放，避免 fit 在高框里上下居中留白
private struct BottomFitVehicleImage: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity)
            } else {
                Color.clear.frame(height: 1)
            }
        }
        .transaction { $0.animation = nil }
        .task(id: url.absoluteString) {
            if let cached = ResourceCache.cachedImage(url) {
                image = cached
                return
            }
            if let loaded = await ResourceCache.image(for: url) {
                image = loaded
            }
        }
        .onAppear {
            if image == nil {
                image = ResourceCache.cachedImage(url)
            }
        }
    }
}
