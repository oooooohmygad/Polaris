import Foundation
import ImageIO
import UIKit

/// 线程安全的「最新视频帧」槽：CarPlay 收帧线程写入，仪表拉帧线程取走。
final class CPFrameBox {
    private let lock = NSLock()
    private var frame: Data?

    var latest: Data? {
        lock.withLock { frame }
    }

    func store(_ data: Data) {
        lock.withLock { frame = data }
    }

    func clear() {
        lock.withLock { frame = nil }
    }
}

/// 投屏总控：本机 CarPlay（CoreAccessories 直连 + RTSP 接收）为核心，
/// 画面与触控在本地预览即可使用；「投屏到极核仪表」是可开关的输出选项。
final class CPMirrorController: ObservableObject {

    /// 进程级共享实例：投屏会话与自动续投守候必须在整个 App 生命周期内唯一存在，
    /// 不能随「仪表页」被创建/销毁。过去它是 MirrorView 的 @StateObject，
    /// 用户从其他标签打开 App 时根本没有守候者，「车机开机自动连接投屏」因此失效。
    static let shared = CPMirrorController()

    enum Phase: Equatable {
        case idle
        case identityMissing(String)
        case starting
        case transportReady
        case linkConnected
        case authenticated
        case identified
        case sessionRequested
        case waitingControl
        case controlConnected
        case localStreaming          // 本地画面已通，可预览与操作（核心目标）
        case streaming               // 本地 + 极核仪表同时投屏
        case liveFallback(String)    // 引导失败但接收端仍在运行，等待已有/手动会话
        case stopped(String?)
        case failed(String)

        var label: String {
            switch self {
            case .idle: return "未启动"
            case .identityMissing: return "缺少配件身份"
            case .starting: return "正在启动…"
            case .transportReady: return "配件端点已就绪"
            case .linkConnected: return "链路已连接"
            case .authenticated: return "认证已通过"
            case .identified: return "识别已通过"
            case .sessionRequested: return "已请求会话"
            case .waitingControl: return "等待手机回连…"
            case .controlConnected: return "控制连接已建立"
            case .localStreaming: return "本机已出画"
            case .streaming: return "本机 + 仪表投屏中"
            case .liveFallback: return "连接中断，可重试"
            case .stopped: return "已停止"
            case .failed: return "已停止（异常）"
            }
        }

        var userMessage: String? {
            switch self {
            case .identityMissing(let hint), .failed(let hint), .liveFallback(let hint):
                return CPUserFacing.explain(hint)
            case .stopped(let hint):
                return hint
            default:
                return nil
            }
        }

        var isRunning: Bool {
            switch self {
            case .idle, .identityMissing, .stopped, .failed:
                return false
            default:
                return true
            }
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var logs: [String] = []
    /// 本地 CarPlay 与极核输出解耦：关闭后仍保留预览和触控。
    @Published private(set) var castToZeeho: Bool = (UserDefaults.standard.object(forKey: "mirror.cast.zeeho") as? Bool ?? true)
    @Published private(set) var zeehoStatus = "未启用"
    /// 车机关机/Wi-Fi 中断导致投屏被迫停止时置位，车机重新开机连回热点后自动恢复 CarPlay + 仪表投屏
    @Published private(set) var shouldAutoResumeAfterReconnect = false
    /// 后台正在执行无感重连/等待车机条件就绪：前台 UI 保持「投屏中 / 停止按钮」形态，不闪烁回「未启动」
    @Published private(set) var isSilentReconnecting = false
    /// 供前台视图判定是否呈现活跃投屏态（真实运行中 或 后台无感重连守候中）
    var isDisplayRunning: Bool { phase.isRunning || isSilentReconnecting }
    /// 最近一次因断网/断联停掉 CarPlay 的单调时刻（供 MirrorView 动态计算旧会话剩余冷却，避免多等）
    private(set) var lastAutoResumeDropUptime: TimeInterval = 0
    /// 已收到第一帧 CarPlay 视频（出画后才显示视频区/操作行/按键条）。
    @Published private(set) var hasVideo = false
    /// 极核仪表协商出的投屏规格文案（如「极核 6.2 寸 1024×480 · H.264」）。
    @Published private(set) var zeehoSpecText = "极核 6.2 寸 1024×480 · H.264"
    /// 用户选择的仪表车型档案 ID（"auto" = 自动适配）；「我的/投屏页」可改，持久化。
    /// 仪表与 CarPlay 共用同一份选择：镜像侧只读它，不再单独存偏好。
    @Published private(set) var zeehoModelID: String = InstrumentTargetStore.shared.targetID
    /// CarPlay 主屏「车辆按钮」被点按（requestUI）：每次点按生成新 UUID，
    /// 页面层 onChange(of:) 响应后打开车辆信息页。
    @Published private(set) var carUIRequestID: UUID?

    /// 极核仪表车型选项（与 ZeehoMirrorLink.DisplayProfile 对齐）
    /// CarPlay 侧切换目标后，通知仪表侧同步尺寸（由界面注入）。
    var onInstrumentTargetChanged: ((String) -> Void)?

    /// 从共享选择源刷新本地镜像值。
    /// 属性默认值发生在非隔离上下文，不能直接读 MainActor 隔离的 store，
    /// 因此在主线程的入口处同步一次即可。
    func syncInstrumentTargetFromStore(instrumentModelID: String? = nil) {
        InstrumentTargetStore.shared.reloadFromDefaults()
        let wasNiu = selectedNiuPreset != nil
        // 任一侧有自适应能力即可覆盖另一侧：共享选择为「自动适配」时，
        // 回退到仪表当前尺寸对应的目标，避免 CarPlay 拿不到规格。
        let current = InstrumentTargetStore.shared
            .effectiveTargetID(instrumentModelID: instrumentModelID)
        guard current != zeehoModelID else { return }
        zeehoModelID = current
        let isNiu = selectedNiuPreset != nil
        zeehoLink?.preferredProfile = Self.profile(for: current)
        if let niuPreset = selectedNiuPreset {
            zeehoSpecText = "\(niuPreset.name) \(niuPreset.width)×\(niuPreset.height) @\(niuPreset.fps)fps · TCP 11119"
        }
        if phase.isRunning, castToZeeho, wasNiu != isNiu {
            retryDashboardLink()
        }
    }


    /// 与仪表「仪表尺寸」枚举同一目录：自动适配 + 全部车型（含台铃与摩托车）。
    static var zeehoModels: [(id: String, name: String)] {
        InstrumentDisplayCatalog.allEntries.map { ($0.id, $0.title) }
    }

    var zeehoModelName: String {
        Self.zeehoModels.first { $0.id == zeehoModelID }?.name ?? "自动适配"
    }

    /// 选择仪表车型：立即写偏好并在链路存活时热切换；跨协议族（极核 ↔ 小牛）时重建对应链路。
    func setZeehoModel(_ id: String) {
        let wasNiu = selectedNiuPreset != nil
        InstrumentTargetStore.shared.select(id)
        zeehoModelID = id
        let isNiu = selectedNiuPreset != nil
        zeehoLink?.preferredProfile = Self.profile(for: id)
        if let niuPreset = selectedNiuPreset {
            zeehoSpecText = "\(niuPreset.name) \(niuPreset.width)×\(niuPreset.height) · TCP 11119"
        }
        if phase.isRunning, castToZeeho, wasNiu != isNiu {
            appendLog("检测到投屏协议切换（\(wasNiu ? "小牛" : "极核") → \(isNiu ? "小牛" : "极核")），正在重建链路")
            retryDashboardLink()
        }
        // 反向同步：CarPlay 选了具体尺寸时，仪表尺寸设置也切到同一项，
        // 保证两侧菜单一致、显示同一目标。
        if let modelID = InstrumentTargetStore.instrumentModelID(forTarget: id) {
            onInstrumentTargetChanged?(modelID)
            NotificationCenter.default.post(name: .polarisInstrumentTargetSynced,
                                            object: nil, userInfo: ["modelID": modelID])
        }
        appendLog("仪表车型已选：\(Self.zeehoModels.first { $0.id == id }?.name ?? "自动适配")")
    }

    static func profile(for id: String) -> ZeehoMirrorLink.DisplayProfile? {
        // 自动适配返回 nil：交给链路按仪表上报尺寸协商（真实自适应）
        guard let spec = InstrumentDisplayCatalog.mirrorProfile(for: id) else { return nil }
        return ZeehoMirrorLink.DisplayProfile(
            width: spec.width, height: spec.height,
            name: spec.name, gateway: spec.gateway)
    }

    /// 生成 CarPlay 主屏车辆按钮图标集：多尺寸标准 PNG（协议上限 192px），
    /// /info 以 prerendered 形式下发，CarPlay 挑合适尺寸渲染。
    static func vehicleButtonIconSet() -> [Data] {
        [48, 96, 120, 180].compactMap { vehicleButtonIconPNG(size: CGFloat($0)) }
    }

    /// 生成单张正方形图标；scale 固定 1（默认会取屏幕 3x 缩放，尺寸翻三倍
    /// 全被 192px 上限丢掉）；用 ImageIO 写出标准 PNG，避免 UIImage.pngData()
    /// 的 CgBI 块导致 /info 的 IHDR 尺寸解析失败——这是图标/名称不显示的根因。
    static func vehicleButtonIconPNG(size: CGFloat = 128) -> Data? {
        let pixel = max(1, Int(size.rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: pixel, height: pixel),
                                            format: format).image { context in
            let rect = CGRect(x: 0, y: 0, width: pixel, height: pixel)
            if let mark = UIImage(named: "BrandMark") ?? UIImage(named: "AppIcon") {
                mark.draw(in: rect)
            } else {
                DomainColor.uiColor(red: 0.06, green: 0.16, blue: 0.31, alpha: 1).setFill()
                context.fill(rect)
                let radius = CGFloat(pixel) * 0.28
                let width = CGFloat(pixel) * 0.11
                func ring(_ center: CGPoint, _ color: UIColor) {
                    let path = UIBezierPath(arcCenter: center, radius: radius,
                                             startAngle: 0, endAngle: .pi * 2, clockwise: true)
                    path.lineWidth = width
                    color.setStroke()
                    path.stroke()
                }
                ring(CGPoint(x: CGFloat(pixel) * 0.40, y: CGFloat(pixel) * 0.54),
                     DomainColor.uiColor(white: 0.90, alpha: 1))
                ring(CGPoint(x: CGFloat(pixel) * 0.62, y: CGFloat(pixel) * 0.46),
                     DomainColor.uiColor(red: 0.25, green: 0.78, blue: 0.95, alpha: 1))
            }
        }
        return Self.standardPNGData(from: image)
    }

    /// 写出可被协议正确解析的标准 PNG（跳过 Apple CgBI 私有块）。
    private static func standardPNGData(from image: UIImage) -> Data? {
        guard let cgImage = image.cgImage else { return image.pngData() }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, "public.png" as CFString, 1, nil
        ) else { return image.pngData() }
        CGImageDestinationAddImage(destination, cgImage, [
            kCGImagePropertyHasAlpha: true,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return image.pngData() }
        return data as Data
    }

    func clearLogs() {
        DispatchQueue.main.async { [weak self] in self?.logs.removeAll() }
    }

    private let videoBox = CPFrameBox()
    /// 原始视频帧广播：预览层直接订阅，避免依赖转码器自解码。
    let frameHub = CPVideoFrameHub()
    /// 兼容性重编码管线（1024×480@25fps/2.5Mbps/Baseline）
    let transcoder = CPVideoTranscoder()
    /// 可操作预览窗口服务：画面以 MJPEG 提供给本机弹窗与同网设备，触控/按键回传。
    let previewServer = CPBrowserServer()
    /// 系统画中画悬浮窗（可拖动/缩放/覆盖其他 App，离开 App 也能保持）。
    let pip = CPPictureInPicture()

    /// 投屏时保持屏幕常亮（默认开，历史行为）。关闭后投屏中允许自动锁屏——
    /// 锁屏期间靠静音音频保活 + 画中画维持会话。
    static var keepScreenOn: Bool {
        get {
            UserDefaults.standard.object(forKey: "mirror.keepScreenOn") == nil
                ? true : UserDefaults.standard.bool(forKey: "mirror.keepScreenOn")
        }
        set { UserDefaults.standard.set(newValue, forKey: "mirror.keepScreenOn") }
    }
    private var bootstrap: CPBootstrap?
    private var bootstrapWatchTask: Task<Void, Never>?
    /// 整段会话盯 Wi-Fi：断网或切网后自动走停止，避免界面停在「运行中」要手点
    private var linkWatchTask: Task<Void, Never>?
    /// 启动后画面未出的自救：10/18 秒各补发一次关键帧请求（停止/再启动偶发黑屏兜底）
    private var firstFrameWatchTask: Task<Void, Never>?
    private var networkRestartCount = 0
    private var receiver: CPReceiver?
    private var zeehoLink: ZeehoMirrorLink?
    private var niuLink: NiuMirrorLink?
    /// 当前选中的小牛 TCP 11119 仪表预设（nil 表示走原极核 PXC 链路）
    private var selectedNiuPreset: NiuPresetProfile? {
        NiuMirrorProtocol.presetProfile(forTargetID: zeehoModelID)
    }
    /// 当前目标仪表探活端口（极核 10930 / 小牛 11119）
    private var activeDashboardPort: UInt16 {
        selectedNiuPreset != nil ? NiuMirrorProtocol.port : ProjectionResumePolicy.defaultDashboardPort
    }
    /// 仪表链路是否已启动（幂等标记：引导阶段与出画兜底都会触发启动，防双重拉起）。
    private var dashboardActive = false
    private var feederTask: Task<Void, Never>?
    private let stateLock = NSLock()
    private var firstFrameSent = false
    /// 最近一次「向车机送出视频帧」的单调时刻（车机是纯拉帧端：断电后不再请求帧，
    /// 这是跨协议、不依赖车机自身心跳的死亡信号）。
    private var lastDashboardFrameUptime: TimeInterval = 0
    /// 最近一次收到本机 CarPlay 视频帧的单调时刻（同机 CarPlay 正常时持续出帧）。
    private var lastCarPlayFrameUptime: TimeInterval = 0
    /// 进程级投屏健康监护：1s 一拍，独立于极核心跳与 Wi-Fi 地址判断，
    /// 负责「车机关机识别」「状态自愈」「守候器补位」「本机 CarPlay 静默重启」。
    private var healthWatchTask: Task<Void, Never>?
    private var healthProbing = false
    private var healthLastSilenceLogAt: TimeInterval = 0
    private var healthLastArmAt: TimeInterval = 0
    /// 本机 CarPlay 静默后发起关键帧探测的时刻（0 表示未探测；两段式判定避免静态画面被误杀）
    private var carPlayKeyFrameProbeUptime: TimeInterval = 0
    /// 云端连续确认「车辆已关机/锁车」的起始时刻（应对车机关机浅休眠期热点/10930/拉帧未瞬间断电）
    private var poweredOffSinceUptime: TimeInterval?
    /// 本次仪表链路是否已送出过帧（用于区分「刚拉起还没首帧」与「投过帧后突然静默」）
    private var dashboardSentAnyFrame = false
    private var localVideoReceived = false
    private var hadLocalVideoInSession = false
    private var pendingControlConnected = false
    private var dashboardIP: String = ""
    private var localIP: String = ""
    private var currentConfiguration: CPInfo.Configuration?
    private var currentIdentity: CPAccessoryIdentity?
    private var startToken = UUID()
    // Main-queue ownership; keep lease until local receiver cleanup completes.
    private var projectionLease: ProjectionSessionGate.Lease?
    private var projectionStopping = false

    private var pipWanted = false
    /// 会话中断后的自动重连计数（出画即清零，最多 2 次）
    private var sessionRestarts = 0
    /// 同一次会话只自动重连一次，防控制连接抖动刷重连
    private var sessionEndHandled = false
    /// 仪表链路断开后的退避重连计数（出画即清零，最多 3 次）
    /// 待执行的退避重连任务：Wi-Fi 掉线/手动重试/停止时要能取消掉
    private var reconnectWork: DispatchWorkItem?
    /// 车机关机离网后的持续看护任务：三场景自适应（90s 短离车保活 + 10930 轻探活 + 持久化续投）
    private var dashboardReturnTask: Task<Void, Never>?
    private var dashboardReturnTaskID: UUID?
    /// 收到 peerExited 后延迟 3s 轻探 10930，精准区分「车机关机重启」与「用户按 Back 退回主页」
    private var peerExitVerifyTask: Task<Void, Never>?
    private var peerExitVerifyTaskID: UUID?
    /// 进后台后延迟再决定要不要停会话：Siri 会让静音播放先停、中断通知后到，
    /// 立刻按「没在播」停掉会把呼叫 Siri 变成结束投屏。
    private var backgroundHoldWork: DispatchWorkItem?
    private var dashboardReconnects = 0
    /// 是否由断联自动恢复拉起（出画前失败不丢失自动续投标记）
    private var initiatedByAutoResume = false
    /// 最近一次仪表链路断开的单调时间戳（用于强制等待车机旧会话 10s 有效期彻底释放，防车机卡死）
    private var dashboardDroppedAtUptime: TimeInterval = 0
    /// 进程级自动续投主管：不依赖 SwiftUI 视图生命周期与 scenePhase。
    /// 视图里的 maybeResumeAfterReconnect 只是前台/活跃时的补充触发；本主管在 stop(failed:)
    /// 之后持续守候，手机回到车机 /24 网段 + 10930 就绪 + 冷却/退避满足即自动重启投屏，
    /// 解决「手机没换网、App 在后台/切了页，车机关机再开机却再也不重连」。
    private var autoResumeSupervisorTask: Task<Void, Never>?
    private var resumeSubnetSince: TimeInterval?
    private var resumeSawPortDown = false
    private var resumePowerOffDeferLogged = false
    private var resumeLastProbeDiagKey = ""
    private var resumeAttempts = 0
    private var resumeNextRetryAt: TimeInterval = 0
    private var resumeLastProbeAt: TimeInterval = 0
    private var resumeProbing = false
    /// stop(failed:true, keepAliveForAutoResume:true) 期间跨会话保活：
    /// 车机关机热点消失时 TCP 在 <1 秒断开，不能立刻停掉 CPKeepAlive（否则 iOS 瞬间挂起进程、
    /// 后台永远等不到车机开机）；交由进程级续投主管按宽限窗统一托管并在超期后释放省电。
    private var keepAliveHeldForAutoResume = false
    private var resumeAwaySinceUptime: TimeInterval?
    private var resumePortDownSinceUptime: TimeInterval?
    /// 等待投屏必要条件（Wi-Fi / 车机开机 / 10930）恢复的计时起点；超 10 分钟自动彻底关闭投屏
    private var waitConditionsStartedAtUptime: TimeInterval?
    /// 已观测到的车辆「关机(0) → 开机(1)」沿计数器（用于开机沿触发后台无感重连）
    private var lastObservedPowerOnEpoch: UInt64 = VehiclePowerMonitor.shared.powerSnapshot().powerOnEpoch
    private var sawPowerOnInSession = false
    private var sawPowerOffDuringSession = false
    private var lastPowerEdgeRestartAtUptime: TimeInterval = 0

    /// 从持久化续投意图恢复待续投状态（场景 2：App 挂起/被杀重开后在 4 小时有效期内自动续投）。
    func armPersistedAutoResume() {
        guard !phase.isRunning, !shouldAutoResumeAfterReconnect else { return }
        shouldAutoResumeAfterReconnect = true
        lastAutoResumeDropUptime = 0
        appendLog("检测到上次 CarPlay 投屏未手动停止，连回车机热点且 10930 就绪后将自动续投")
        startAutoResumeSupervisor()
    }

    // MARK: - 进程级自动续投主管

    /// 启动自动续投守候循环。幂等：重复调用只重置计时，不叠加任务。
    /// 只有在 `shouldAutoResumeAfterReconnect` 为真且会话未运行时才真正探测；
    /// 其余时间空转（每 2s 一次轻量判断），避免与视图里的前台续投重复触发。
    func startAutoResumeSupervisor() {
        autoResumeSupervisorTask?.cancel()
        autoResumeSupervisorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.tickAutoResume()
            }
        }
    }

    /// 进程级续投一拍：仅在「用户未手动停止 + 会话已停 + 无其它占用 + 手机在车机 /24 网段
    /// + 10930 轻探就绪 + 旧会话冷却/重试退避已满」时自动重启投屏。
    /// 同时统一托管跨会话宽限保活（keepAliveHeldForAutoResume），确保后台车机关机再开机不断链。
    @MainActor
    private func tickAutoResume() {
        guard shouldAutoResumeAfterReconnect, !phase.isRunning,
              ProjectionSessionGate.shared.owner == nil, !projectionStopping else { return }
        let intent = ProjectionResumePolicy.loadIntent(for: .carPlay)
        let targetIP = effectiveDashboardIP()
        let localNow = CPMirrorDiagnostics.localIPv4() ?? ""
        let onDashNet = ProjectionResumePolicy.shouldAutoStartOnCurrentWiFi(
            localIPv4: localNow,
            dashboardIP: targetIP
        )
        let now = ProcessInfo.processInfo.systemUptime
        let isAppActive = UIApplication.shared.applicationState == .active
        // 10 分钟等待上限：自投屏断联/进入等待起若连续 10 分钟等不到核心必要条件，彻底关闭投屏
        waitConditionsStartedAtUptime = ProjectionResumePolicy.nextWaitStartedAt(
            currentWaitStartedAt: waitConditionsStartedAtUptime,
            conditionsHealthy: false,
            nowUptime: now
        )
        if ProjectionResumePolicy.shouldTimeoutWaitingConditions(
            waitStartedAtUptime: waitConditionsStartedAtUptime,
            nowUptime: now
        ) {
            appendLog("等待车机投屏必要条件已超过 10 分钟，自动关闭投屏并释放保活")
            stop(reason: "等待车机投屏条件超时（10 分钟），已自动关闭投屏", failed: false)
            return
        }
        // 监测权威车辆开机沿（关机 0 → 开机 1）：一旦车机开机，立即重置退避/冷却加快探活重连
        let powerSnap = VehiclePowerMonitor.shared.powerSnapshot()
        if powerSnap.powerOnEpoch > lastObservedPowerOnEpoch {
            lastObservedPowerOnEpoch = powerSnap.powerOnEpoch
            if onDashNet {
                appendLog("检测到车辆开机沿 #\(powerSnap.powerOnEpoch)，立即探测 10930 并在后台无感恢复投屏")
                resumeNextRetryAt = 0
                resumeLastProbeAt = 0
                resumeSubnetSince = nil
                resumeAttempts = 0
                lastAutoResumeDropUptime = 0
            }
        }
        if !onDashNet {
            // 手机不在车机网段：清探测进度，但管理跨会话保活宽限窗（有投屏意图宽限 15 分钟）
            resumeSubnetSince = nil
            resumeAttempts = 0
            resumeNextRetryAt = 0
            resumeLastProbeAt = 0
            resumePortDownSinceUptime = nil
            if keepAliveHeldForAutoResume {
                if resumeAwaySinceUptime == nil { resumeAwaySinceUptime = now }
                let awayElapsed = now - (resumeAwaySinceUptime ?? now)
                if ProjectionResumePolicy.shouldReleaseKeepAlive(
                    awayElapsedSec: awayElapsed,
                    portDownElapsedSec: nil,
                    isAppActive: isAppActive,
                    onDashboardSubnet: false,
                    hasResumeIntent: intent != nil
                ) {
                    releaseAutoResumeKeepAlive("离开车机热点已超过保活宽限，释放后台音频省电（回到车旁打开 App 仍自动续投）")
                }
            }
            return
        }
        // 手机已回到车机 /24 网段（人还在车旁）：不释放跨会话保活，持续守候 10930 就绪
        resumeAwaySinceUptime = nil
        // 同步刷新车辆开关机状态（仅记日志供排查，绝不阻断 10930 就绪后的自动重连）
        VehiclePowerMonitor.shared.triggerRefreshIfNeeded(minInterval: 4.0)
        guard now >= resumeNextRetryAt, !resumeProbing else { return }
        let dropAt = lastAutoResumeDropUptime
        let cooldown = ProjectionResumePolicy.effectiveReconnectCooldownSec(
            sawPortDown: resumeSawPortDown,
            attempt: resumeAttempts
        )
        let oldSessionReadyAt = dropAt > 0 ? dropAt + cooldown : now
        guard now >= oldSessionReadyAt else { return }

        let elapsed = dropAt > 0 ? max(0, now - dropAt) : 0
        let probeGap = ProjectionResumePolicy.probeIntervalSec(elapsedSinceDrop: elapsed)
        if resumeSubnetSince == nil {
            guard resumeLastProbeAt == 0 || now - resumeLastProbeAt >= probeGap else { return }
            resumeLastProbeAt = now
            resumeProbing = true
            let token = startToken
            Task { @MainActor [weak self] in
                let probePort = self?.activeDashboardPort ?? ProjectionResumePolicy.defaultDashboardPort
                let probe = await ProjectionResumePolicy.probeTCPPortDetailed(
                    host: targetIP,
                    port: probePort,
                    timeoutSec: 1.5
                )
                let reachable = probe.reachable
                guard let self else { return }
                // 先清探测中标志：会话若已在探测期间换了 token（例如被手动重启/停止），
                // 不能把 resumeProbing 永久卡住，否则整个主管从此空转不再探测。
                self.resumeProbing = false
                guard self.startToken == token, self.shouldAutoResumeAfterReconnect, !self.phase.isRunning else { return }
                if !reachable {
                    let diagKey = "\(targetIP)|\(probe.errnoCode)|\(probe.interfaceName ?? "default")"
                    if diagKey != self.resumeLastProbeDiagKey {
                        self.resumeLastProbeDiagKey = diagKey
                        self.appendLog("10930 轻探活未就绪（\(targetIP) via \(probe.interfaceName ?? "default")）：\(probe.detail)")
                    }
                    self.resumeSawPortDown = true
                    self.resumePowerOffDeferLogged = false
                    if self.resumePortDownSinceUptime == nil {
                        self.resumePortDownSinceUptime = ProcessInfo.processInfo.systemUptime
                    }
                    self.resumeSubnetSince = nil
                    self.resumeAttempts = 0
                    return
                }
                self.resumeLastProbeDiagKey = ""
                let powerRaw = VehiclePowerMonitor.shared.freshState().rawValue
                if ProjectionResumePolicy.shouldDeferAutoResumeForPowerOff(
                    vehiclePowerStateRaw: powerRaw,
                    sawPortDown: self.resumeSawPortDown,
                    isMoving: self.isVehicleMoving()
                ) {
                    if !self.resumePowerOffDeferLogged {
                        self.resumePowerOffDeferLogged = true
                        self.appendLog("10930（\(targetIP)）仍在线但云端显示锁车关机且未见端口下线，暂缓自动重连以防浅休眠误连")
                    }
                    self.resumeSubnetSince = nil
                    return
                }
                self.resumePowerOffDeferLogged = false
                self.resumePortDownSinceUptime = nil
                self.resumeSubnetSince = ProcessInfo.processInfo.systemUptime
                let settle = ProjectionResumePolicy.settleAfterPortReadySec(sawPortDown: self.resumeSawPortDown)
                self.appendLog("车机 \(targetIP):10930 服务已就绪（经历下线=\(self.resumeSawPortDown ? "是" : "否")，锁车态=\(powerRaw)），\(Int(settle)) 秒后自动恢复 CarPlay 与仪表投屏")
            }
            return
        }

        let settleSec = ProjectionResumePolicy.settleAfterPortReadySec(sawPortDown: resumeSawPortDown)
        guard now >= (resumeSubnetSince ?? now) + settleSec else { return }
        resumeAttempts += 1
        let backoff = ProjectionResumePolicy.handshakeRetryBackoffSec(attempt: resumeAttempts)
        resumeNextRetryAt = now + backoff
        resumeSubnetSince = nil
        let local = CPMirrorDiagnostics.localIPv4() ?? localIP
        syncWiFiPresetForAutoResume(intent: intent)
        let resumeCast = intent?.castToZeeho ?? castToZeeho
        appendLog("10930 已就绪，发起第 \(resumeAttempts) 次自动恢复 CarPlay 与仪表投屏（进程级，本机 \(local)，投仪表=\(resumeCast ? "开" : "关")）")
        start(dashboardIP: targetIP, localIP: local, castToZeeho: resumeCast, isAutoResume: true)
    }

    /// 后台自动续投前对齐 CarPlay Wi-Fi 预设：
    /// 优先用当前实测 SSID + Keychain 密码；后台定位拿不到 SSID 时，回退使用投屏意图里锚定的车机热点 SSID，
    /// 防止上次在家连过路由器把 CPWiFiDefaults 改成家里 Wi-Fi，导致车旁自动续投发错 SSID 永远超时。
    private func syncWiFiPresetForAutoResume(intent: ProjectionResumePolicy.Intent?) {
        let currentChannel = UInt8(clamping: UserDefaults.standard.integer(forKey: "cp.wifi.channel"))
        if let liveSSID = MirrorStore.currentSSIDSnapshot(), !liveSSID.isEmpty {
            let savedPresetSSID = UserDefaults.standard.string(forKey: "cp.wifi.ssid") ?? ""
            if liveSSID.caseInsensitiveCompare(savedPresetSSID) != .orderedSame {
                let pwd = MirrorStore.savedPassword(for: liveSSID) ?? ""
                CPWiFiDefaults.save(ssid: liveSSID, password: pwd, channel: currentChannel)
                appendLog("自动续投已对齐当前车机热点 SSID=\(liveSSID)")
            }
            return
        }
        if let intentSSID = intent?.ssid, !intentSSID.isEmpty {
            let savedPresetSSID = UserDefaults.standard.string(forKey: "cp.wifi.ssid") ?? ""
            if intentSSID.caseInsensitiveCompare(savedPresetSSID) != .orderedSame {
                let pwd = MirrorStore.savedPassword(for: intentSSID) ?? ""
                CPWiFiDefaults.save(ssid: intentSSID, password: pwd, channel: currentChannel)
                appendLog("后台自动续投已恢复车机热点预设 SSID=\(intentSSID)")
            }
        }
    }

    private func releaseAutoResumeKeepAlive(_ reason: String) {
        guard keepAliveHeldForAutoResume else { return }
        keepAliveHeldForAutoResume = false
        resumeAwaySinceUptime = nil
        resumePortDownSinceUptime = nil
        CPKeepAlive.shared.stop()
        appendLog(reason)
    }

    /// 手动停止 / 明确放弃续投时清空主管进度（下一次续投重新从冷却开始）。
    private func resetAutoResumeProgress() {
        resumeSubnetSince = nil
        resumeSawPortDown = false
        resumeAttempts = 0
        resumeNextRetryAt = 0
        resumeLastProbeAt = 0
        resumeProbing = false
        resumeAwaySinceUptime = nil
        resumePortDownSinceUptime = nil
    }

    // MARK: - 启动 / 停止

    /// 先起 RTSP 接收端；拿到实际监听端口后再发起 iAP2 引导（端口就绪前发会话会白等）。
    /// castToZeeho = false 时完全不触碰极核链路，本地 CarPlay 独立运行。
    func start(dashboardIP: String, localIP: String, castToZeeho: Bool, isAutoResume: Bool = false) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.start(dashboardIP: dashboardIP, localIP: localIP, castToZeeho: castToZeeho, isAutoResume: isAutoResume)
            }
            return
        }
        guard !phase.isRunning, !projectionStopping, projectionLease == nil else { return }
        guard let lease = ProjectionSessionGate.shared.acquire(.carPlay) else {
            setPhase(.failed("仪表投屏会话仍占用资源，请先停止另一投屏模式"))
            return
        }
        projectionLease = lease
        let token = UUID()
        startToken = token
        // 灵动岛独立存活探针：投屏真死（车机断电/离网/离开车机网段）时，
        // 进程级续期循环 30s 内结束活动，即使后台 @MainActor 看门狗被节流（问题 4）。
        CastLiveActivityController.setLivenessProbe { [weak self] in
            guard let self, self.phase.isRunning else { return false }
            guard CPMirrorDiagnostics.localIPv4() != nil else { return false }
            if !self.hasVideo && !self.localVideoReceived && !self.hadLocalVideoInSession {
                return false
            }
            let dashExpected = self.castToZeeho && (self.dashboardActive || self.phase == .streaming)
            if dashExpected && !self.dashboardNetworkAlive() {
                return false
            }
            return true
        }
        // 息屏开关：关掉后投屏中允许自动锁屏（锁屏存活靠 CPKeepAlive + 画中画）
        UIApplication.shared.isIdleTimerDisabled = Self.keepScreenOn
        // 黑屏修复关键：音频会话必须在前台、虚拟 CarPlay 路由被选中之前激活并全程持有。
        // 保活日志进投屏日志：锁屏断连时能看到「会话类别被改/恢复失败」这类元凶
        CPKeepAlive.shared.onLog = { [weak self] in self?.appendLog("[保活] \($0)") }
        CPKeepAlive.shared.start()
        if SpeedOverlayConfig.enabled {
            SpeedLocator.shared.start()
        }
        Task { @MainActor in SpeedOverlayBurnIn.shared.setPipelineActive(true) }
        // 会话收尾标记：先取旧值再置 false——下次启动若旧值为 false，
        // 说明上次进程没走到正常停止就被系统击杀（SIGKILL/看门狗无崩溃报告），
        // 把「无日志闪退」变成日志里可判定的证据
        let previousCleanExit = UserDefaults.standard.object(forKey: "mirror.session.cleanExit") as? Bool
        UserDefaults.standard.set(false, forKey: "mirror.session.cleanExit")
        DispatchQueue.main.async { [weak self] in
            self?.logs.removeAll(keepingCapacity: true)
            if previousCleanExit == false {
                self?.appendLog("[上次会话] 未正常收尾：进程被系统击杀（内存压力/看门狗）或被手动强杀；结合崩溃前内存曲线判定")
            }
        }
        self.dashboardIP = dashboardIP
        self.localIP = localIP
        self.castToZeeho = castToZeeho
        self.initiatedByAutoResume = isAutoResume
        self.keepAliveHeldForAutoResume = false
        self.lastObservedPowerOnEpoch = VehiclePowerMonitor.shared.powerSnapshot().powerOnEpoch
        self.sawPowerOnInSession = (VehiclePowerMonitor.shared.freshState() == .poweredOn)
        self.sawPowerOffDuringSession = false
        if !isAutoResume {
            self.isSilentReconnecting = false
            self.waitConditionsStartedAtUptime = nil
            // 用户手动开始投屏：仅当处于车机网段或开启极核投屏时才锚定车机续投意图（24h 有效），
            // 避免在家用路由器试用纯本机 CarPlay 时把车机投屏意图与 castToZeeho 冲掉。
            let onDashNet = ProjectionResumePolicy.shouldAutoStartOnCurrentWiFi(
                localIPv4: localIP,
                dashboardIP: dashboardIP
            )
            if castToZeeho || onDashNet {
                let anchorSSID = MirrorStore.currentSSIDSnapshot()
                    ?? UserDefaults.standard.string(forKey: "cp.wifi.ssid")
                ProjectionResumePolicy.saveIntent(
                    mode: .carPlay,
                    subnet: ProjectionResumePolicy.subnetPrefix(dashboardIP),
                    dashboardIP: dashboardIP,
                    castToZeeho: castToZeeho,
                    ssid: anchorSSID
                )
                self.shouldAutoResumeAfterReconnect = true
            } else {
                self.shouldAutoResumeAfterReconnect = false
            }
        }
        // 手动/自动恢复都要重置上次续投的冷却与退避进度
        resetAutoResumeProgress()
        startAutoResumeSupervisor()
        self.dashboardDroppedAtUptime = 0
        self.localVideoReceived = false
        self.hadLocalVideoInSession = false
        self.hasVideo = false
        self.dashboardActive = false
        self.resetDashboardFrameClock()
        self.markCarPlayFrame()
        self.carPlayKeyFrameProbeUptime = 0
        self.poweredOffSinceUptime = nil
        self.healthLastArmAt = 0
        self.healthLastSilenceLogAt = 0
        self.healthProbing = false
        self.pendingControlConnected = false
        self.startFirstFrameWatch(token: token)
        // 内存看护：定期把 phys_footprint 写进投屏日志（Jetsam 杀进程没有
        // 崩溃报告，下次「无日志闪退」时能从日志直接看到内存爬坡曲线）
        memoryWatchTask?.cancel()
        memoryWatchTask = MirrorMemoryWatch.start(log: { [weak self] in self?.appendLog($0) },
                                                  onMemoryPressure: { [weak self] in
            guard let self else { return }
            self.transcoder.invalidate()
            self.requestKeyFrame()
        })
        self.transcoder.onKeyframeNeeded = { [weak self] in self?.requestKeyFrame() }
        // 每次启动前应用最新画面/投屏参数（分辨率/帧率/外观/极核帧率码率编码档）
        self.transcoder.configureCastSettings()
        if castToZeeho {
            // 投屏叠画依赖 BMS 轮询数据：投屏期间保活（用户在投屏页/锁屏也不停）
            Task { @MainActor in BMSStore.shared.setCastKeepAlive(true) }
        }
        self.applyCarPlayAppearance()
        self.zeehoStatus = castToZeeho ? "等待连接" : "未启用"
        setCropMode(UserDefaults(suiteName: MirrorLogStore.appGroupID)?.string(forKey: "mirror.crop") ?? "crop")
        startPreviewServer()

        let identity: CPAccessoryIdentity
        do {
            identity = try CPAccessoryIdentity.load()
        } catch {
            appendLog("缺少配件身份：\(error.localizedDescription)")
            rollbackPartialStart()
            setPhase(.identityMissing(CPUserFacing.explain(error.localizedDescription + "\n" + CPAccessoryIdentity.diagnosticSummary())))
            return
        }

        var configuration = CPInfo.Configuration.default(deviceID: CPDeviceID.persistent())
        configuration.name = "POLARIS"
        configuration.oemIconLabel = "POLARIS"
        configuration.address = localIP
        // CarPlay 主屏车辆按钮：多尺寸标准 PNG；点按后 iPhone 发 requestUI，App 弹出车辆信息页
        let icons = Self.vehicleButtonIconSet()
        configuration.oemIconSet = icons
        configuration.oemIconPNG = icons.last
        if icons.isEmpty {
            appendLog("车辆按钮图标生成失败，主屏可能不显示 OEM 图标")
        } else {
            let sizes = icons.compactMap { CPInfo.vehicleButtonSize(in: $0) }
            appendLog("车辆按钮图标已就绪：\(sizes.map(String.init).joined(separator: "/"))px · 名称「POLARIS」")
        }
        currentConfiguration = configuration
        currentIdentity = identity
        setPhase(.starting)
        startLinkWatch(token: token)
        // 进程级健康监护：1s 一拍，负责识别「车机关机但本机 CarPlay 仍在出帧」的假投屏态
        startHealthWatch(token: token)
        appendLog("启动同机 CarPlay（\(configuration.width)×\(configuration.height)@\(configuration.maxFPS) · \(CPDisplayConfig.resolution.rawValue)档，音频留在手机，极核投屏\(castToZeeho ? "开启" : "关闭")）")

        // 1) 极核仪表输出链路（可选）
        if castToZeeho { installZeehoLink() }

        // 2) CarPlay RTSP 接收端
        let receiver = CPReceiver()
        receiver.onLog = { [weak self] in self?.appendLog($0) }
        // 全量帧：转码器（极核仪表输出）依赖连续解码流，不做任何丢弃。
        // 但它只服务三处消费者——仪表投屏 / 画中画 / 网页预览；都不在用时
        // 别白解一路（整条 VT 解码管线跟预览抢 CPU/GPU，预览就发涩）
        receiver.onVideo = { [weak self] data, codec in
            guard let self, self.startToken == token else { return }
            // 任何一路 CarPlay 帧都算本机会话活着（健康监护用）
            self.markCarPlayFrame()
            // 关键修复：首帧就绪与拉起极核仪表链路必须挂在 onVideo 而不是 onLocalVideo！
            // 锁屏/后台关闭本机预览时（isLocalVideoEnabled == false），CPSession 会拦截 onLocalVideo，
            // 导致后台自动重连成功收到视频后 localVideoReceived 永远为 false、永远拉不起仪表推流！
            if !self.localVideoReceived {
                self.markVideoSessionReady(token: token)
            }
            // H.264 / H.265 都进转码器：极核只要 H.264，HEVC 会在转码器里解码再重编码。
            // 仅在仪表链路真正活跃（dashboardActive）或本地画中画/预览观看时才喂转码器，
            // 车机关机等重连期间不再 30fps 空转解码浪费电量。
            if (self.castToZeeho && self.dashboardActive) || self.pip.isActive || self.pipWanted
                || CPDisplayConfig.autoPiPOnBackground
                || self.previewServer.hasActiveViewers() {
                self.transcoder.appendAnnexB(data, codec: codec)
            }
        }
        // 本机预览帧：受接收端背压控制（积压时跳到关键帧），仅负责喂本机预览画面
        receiver.onLocalVideo = { [weak self] data, codec in
            guard let self, self.startToken == token else { return }
            self.frameHub.publish(.frame(data, codec))
            if !self.localVideoReceived {
                self.markVideoSessionReady(token: token)
            }
        }
        // CarPlay 主屏「车辆按钮」点按 → 打开 App 内车辆信息页
        receiver.onCarUIRequested = { [weak self] in
            DispatchQueue.main.async { [weak self] in self?.carUIRequestID = UUID() }
        }
        // 出过画面的控制连接断开 = 会话被系统结束（锁屏收回最典型）：自动重连
        receiver.onSessionEnded = { [weak self] in
            guard let self, self.startToken == token else { return }
            self.handleSessionEnded()
        }
        receiver.onControlConnected = { [weak self] in
            guard let self, self.startToken == token else { return }
            // 通知引导会话：否则它会在 45 秒后误判为「未收到控制连接」。
            if let bootstrap = self.bootstrap {
                bootstrap.didConnectControl()
            } else {
                self.pendingControlConnected = true
            }
        }
        receiver.onFailure = { [weak self] reason in
            guard let self, self.startToken == token else { return }
            // NoAuth / Bonjour 类失败不应整页判死——TCP 7000 可能仍在听；
            // 真正无端口时 listen 失败会在启动早期触发，这里降级为告警并允许引导继续。
            let soft = reason.contains("NoAuth") || reason.contains("-65555")
                || reason.contains("发现服务") || reason.contains("Bonjour")
            if soft {
                self.appendLog("本地接收端告警（不中断引导）：\(reason)")
                return
            }
            self.appendLog("本地接收端失败：\(reason)")
            self.stop(reason: reason, failed: true)
        }
        receiver.onListening = { [weak self] port in
            guard let self, self.startToken == token, self.receiver === receiver else { return }
            var live = configuration
            live.port = port
            self.currentConfiguration = live
            self.appendLog("控制端口 \(port) 就绪，等待本机网络后发起 CarPlay 会话")
            self.startBootstrapWhenNetworkReady(with: live, identity: identity, token: token)
        }
        receiver.start(configuration: configuration, identity: identity)
        self.receiver = receiver
    }

    /// 启动后画面未出的自救：停止→再启动偶发黑屏时补发关键帧请求；
    /// 出画后自动退出，不干扰正常会话。
    private func startFirstFrameWatch(token: UUID) {
        firstFrameWatchTask?.cancel()
        firstFrameWatchTask = Task { [weak self] in
            for wait in [10.0, 18.0] {
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard let self, !Task.isCancelled, self.startToken == token else { return }
                guard self.phase.isRunning, !self.localVideoReceived else { return }
                self.requestKeyFrame()
                self.appendLog("启动 \(Int(wait)) 秒仍无画面：已再次请求关键帧（重启会话或导出运行日志定位）")
            }
        }
    }

    /// 统一首帧就绪处理：无论前台预览是否开启，收到首帧 CarPlay 视频即切入就绪态并拉起极核仪表推流。
    private func markVideoSessionReady(token: UUID) {
        DispatchQueue.main.async { [weak self] in
            // 必须核 token：停止后 receiver 收尾帧若再把 hasVideo/phase 拉回，
            // 页面会停在「已连接」+ 预览黑屏（无新帧可喂）
            guard let self, self.startToken == token, self.phase.isRunning,
                  !self.localVideoReceived else { return }
            self.localVideoReceived = true
            self.hadLocalVideoInSession = true
            self.hasVideo = true
            // 新会话出画：清掉自动重连的防抖与计数，下次中断还能再自愈
            self.sessionEndHandled = false
            self.sessionRestarts = 0
            self.pip.startFeed()
            // 画面就绪即按「后台自动画中画」设置同步系统自动接管开关
            self.syncAutoPictureInPicturePolicy()
            self.appendLog("已收到 CarPlay 视频，本地预览与触控可用")
            self.setPhase(.localStreaming)
            // 兜底：引导已死/晚连/重连场景下 .controlConnected 可能不会再来，
            // 出画时仪表链路还没跑就由这里拉起（startDashboardLink 幂等，不会重复启动）
            if self.castToZeeho { self.startDashboardLink() }
        }
    }

    /// 用户点停止：reason 为空。异常收尾：failed=true 时首页显示红色原因，并拆掉仪表投屏和本机 CarPlay。
    /// keepAliveForAutoResume=true 时，在保留续投意图的异常断连下不释放 CPKeepAlive，
    /// 避免后台进程瞬间被 iOS 挂起导致车机开机后无法自动重连（由进程级主管按宽限窗统一回收）。
    func stop(reason: String? = nil, failed: Bool = false, keepAliveForAutoResume: Bool = false) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.stop(reason: reason, failed: failed, keepAliveForAutoResume: keepAliveForAutoResume)
            }
            return
        }
        guard !projectionStopping, let lease = projectionLease else {
            if !failed {
                shouldAutoResumeAfterReconnect = false
                initiatedByAutoResume = false
                ProjectionResumePolicy.clearIntent(onlyIfMode: .carPlay)
                resetAutoResumeProgress()
                autoResumeSupervisorTask?.cancel()
                autoResumeSupervisorTask = nil
                if keepAliveHeldForAutoResume {
                    releaseAutoResumeKeepAlive("用户手动停止，释放自动续投后台保活")
                }
            }
            // 幂等收尾：即使已处于停止流程或租赁已释放，也确保灵动岛
            // 不再残留「投屏中」（问题 4）。重复调用不报错、不重复弹。
            CastLiveActivityController.sync(hasVideo: false, running: false, dashboard: false, sizeText: "")
            return
        }
        projectionStopping = true
        startToken = UUID()
        let closingReceiver = receiver
        UIApplication.shared.isIdleTimerDisabled = false
        let hasFreshIntent = ProjectionResumePolicy.loadIntent(for: .carPlay) != nil
        let holdKeepAlive = failed && keepAliveForAutoResume && (hasFreshIntent || initiatedByAutoResume)
        if holdKeepAlive {
            keepAliveHeldForAutoResume = true
            let now = ProcessInfo.processInfo.systemUptime
            if !dashboardNetworkAlive() {
                resumeAwaySinceUptime = now
                resumePortDownSinceUptime = nil
            } else {
                resumeAwaySinceUptime = nil
                resumePortDownSinceUptime = now
            }
            // 确保保活会话持续运行，避免后台立刻被系统挂起
            CPKeepAlive.shared.start()
        } else {
            keepAliveHeldForAutoResume = false
            resumeAwaySinceUptime = nil
            resumePortDownSinceUptime = nil
            CPKeepAlive.shared.stop()
        }
        SpeedLocator.shared.stop()
        Task { @MainActor in SpeedOverlayBurnIn.shared.setPipelineActive(false) }
        bootstrapWatchTask?.cancel()
        bootstrapWatchTask = nil
        linkWatchTask?.cancel()
        linkWatchTask = nil
        healthWatchTask?.cancel()
        healthWatchTask = nil
        healthProbing = false
        carPlayKeyFrameProbeUptime = 0
        poweredOffSinceUptime = nil
        firstFrameWatchTask?.cancel()
        firstFrameWatchTask = nil
        networkRestartCount = 0
        sessionEndHandled = false
        sessionRestarts = 0
        dashboardReconnects = 0
        dashboardDroppedAtUptime = 0
        dashboardReturnTask?.cancel()
        dashboardReturnTask = nil
        dashboardReturnTaskID = nil
        peerExitVerifyTask?.cancel()
        peerExitVerifyTask = nil
        peerExitVerifyTaskID = nil
        if !failed {
            shouldAutoResumeAfterReconnect = false
            isSilentReconnecting = false
            sawPowerOnInSession = false
            sawPowerOffDuringSession = false
            waitConditionsStartedAtUptime = nil
            initiatedByAutoResume = false
            ProjectionResumePolicy.clearIntent(onlyIfMode: .carPlay)
            resetAutoResumeProgress()
            autoResumeSupervisorTask?.cancel()
            autoResumeSupervisorTask = nil
        } else if hasFreshIntent || initiatedByAutoResume && castToZeeho {
            // 用户仍处于投屏状态（手动开始投屏后未点停止）：
            // 后台执行干净的「关闭再开启」守候，前台 UI 保持投屏中不闪烁回未启动；最多等待 10 分钟。
            shouldAutoResumeAfterReconnect = true
            isSilentReconnecting = true
            if waitConditionsStartedAtUptime == nil {
                waitConditionsStartedAtUptime = ProcessInfo.processInfo.systemUptime
            }
            initiatedByAutoResume = false
        }
        // 进程级续投主管：stop(failed:) 后视图侧触发不可靠（后台/视图未挂载/被防抖锁死），
        // 由这里无条件接管守候，直到出画或用户手动停止。
        if shouldAutoResumeAfterReconnect {
            startAutoResumeSupervisor()
        }
        reconnectWork?.cancel()
        reconnectWork = nil
        backgroundHoldWork?.cancel()
        backgroundHoldWork = nil
        feederTask?.cancel()
        feederTask = nil
        previewPumpTask?.cancel()
        previewPumpTask = nil
        memoryWatchTask?.cancel()
        memoryWatchTask = nil
        previewServer.stop()
        pip.stop()
        pipWanted = false
        bootstrap?.stop()
        bootstrap = nil
        receiver = nil
        zeehoLink?.stop(sendPeerStop: !failed)
        zeehoLink = nil
        niuLink?.stop(sendPeerStop: !failed)
        niuLink = nil
        dashboardActive = false
        videoBox.clear()
        frameHub.publish(.reset)
        transcoder.invalidate()
        stateLock.lock()
        firstFrameSent = false
        stateLock.unlock()
        localVideoReceived = false
        hadLocalVideoInSession = false
        // 停止后必须清掉「有画面」标记：回后台自动画中画靠它做守卫，
        // 不清的话停止 CarPlay 后退后台还会弹出冻结在最后一帧的画中画
        let clearUI = { [weak self] in
            guard let self else { return }
            self.hasVideo = false
        }
        if Thread.isMainThread { clearUI() } else { DispatchQueue.main.async { clearUI() } }
        currentConfiguration = nil
        currentIdentity = nil
        zeehoStatus = "未启用"
        zeehoSpecText = "极核 6.2 寸 1024×480 · H.264"
        // 停止投屏即解除 BMS 轮询保活（设备页回到自己的 onAppear/onDisappear 管理）
        Task { @MainActor in BMSStore.shared.setCastKeepAlive(false) }
        let explained = reason.map(CPUserFacing.explain)
        if phase.isRunning || failed {
            setPhase(failed ? .failed(explained ?? "已停止") : .stopped(explained))
        }
        appendLog(explained.map { "已停止：\($0)" } ?? "投屏已停止")
        CastLiveActivityController.sync(hasVideo: false, running: false, dashboard: false, sizeText: "")
        // Keep the receiver alive until its queued teardown has actually run.
        // The callback owns this controller until the lease is released.
        if let closingReceiver {
            closingReceiver.stop { [self] in finishProjectionStop(lease) }
        } else {
            finishProjectionStop(lease)
        }
    }

    private func finishProjectionStop(_ lease: ProjectionSessionGate.Lease) {
        guard projectionLease == lease else { return }
        projectionLease = nil
        projectionStopping = false
        ProjectionSessionGate.shared.release(lease)
    }

    /// start() 在发会话前失败：收掉已激活的保活，避免身份缺失后音频会话还挂着。
    private func rollbackPartialStart() {
        startToken = UUID()
        UIApplication.shared.isIdleTimerDisabled = false
        CPKeepAlive.shared.stop()
        healthWatchTask?.cancel()
        healthWatchTask = nil
        healthProbing = false
        firstFrameWatchTask?.cancel()
        firstFrameWatchTask = nil
        memoryWatchTask?.cancel()
        memoryWatchTask = nil
        previewServer.stop()
        Task { @MainActor in BMSStore.shared.setCastKeepAlive(false) }
        if let lease = projectionLease { finishProjectionStop(lease) }
    }

    /// 引导失败后重试（不重启接收端，画面/触控不中断）。重试也带上 IP 盯守。
    func retryBootstrap() {
        guard phase.isRunning, var configuration = currentConfiguration,
              let identity = currentIdentity else { return }
        if let ip = CPMirrorDiagnostics.localIPv4(), ip != configuration.address {
            appendLog("本机 IP 已变化（\(configuration.address) → \(ip)），用新地址重试")
            configuration.address = ip
            currentConfiguration = configuration
        }
        appendLog("重新发起本机 CarPlay 引导…")
        bootstrap?.stop()
        bootstrap = nil
        setPhase(.starting)
        startBootstrap(with: configuration, identity: identity, token: startToken)
        startAddressWatch(initialAddress: configuration.address,
                          configuration: configuration, identity: identity, token: startToken)
    }

    /// 会话被结束（锁屏被系统收回、路由变化、系统抢占）：自动重连最多 2 次，出画即清零。
    /// Wi-Fi 已经没了，或两次仍无画面：优雅停掉失效接收端但保留自动续投保活，交由进程级主管守候车机回来。
    private func handleSessionEnded() {
        guard phase.isRunning, !sessionEndHandled else { return }
        let hasResumeIntent = ProjectionResumePolicy.loadIntent(for: .carPlay) != nil
        let shouldHoldKeepAlive = hasResumeIntent || (castToZeeho && (localVideoReceived || hadLocalVideoInSession))
        guard CPMirrorDiagnostics.localIPv4() != nil else {
            if shouldHoldKeepAlive {
                shouldAutoResumeAfterReconnect = true
                lastAutoResumeDropUptime = ProcessInfo.processInfo.systemUptime
            }
            stop(
                reason: shouldHoldKeepAlive ? "车机 Wi-Fi 已断开，保持后台守候等待开机自动恢复" : "Wi-Fi 已断开",
                failed: true,
                keepAliveForAutoResume: shouldHoldKeepAlive
            )
            return
        }
        guard sessionRestarts < 2,
              let configuration = currentConfiguration, let identity = currentIdentity else {
            if shouldHoldKeepAlive {
                shouldAutoResumeAfterReconnect = true
                lastAutoResumeDropUptime = ProcessInfo.processInfo.systemUptime
            }
            stop(
                reason: "CarPlay 会话被系统中断，等待自动恢复",
                failed: true,
                keepAliveForAutoResume: shouldHoldKeepAlive
            )
            return
        }
        sessionEndHandled = true
        sessionRestarts += 1
        localVideoReceived = false
        let attempt = sessionRestarts
        appendLog("CarPlay 会话已中断，3 秒后第 \(attempt)/2 次自动重连")
        setPhase(.liveFallback("会话已中断，正在自动重连 \(attempt)/2"))
        let token = startToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.startToken == token, self.phase.isRunning,
                  !self.localVideoReceived else { return }
            self.bootstrap?.stop()
            self.bootstrap = nil
            self.startBootstrap(with: configuration, identity: identity, token: token)
            self.startAddressWatch(initialAddress: configuration.address,
                                   configuration: configuration, identity: identity, token: token)
            let giveUpAfter: TimeInterval = attempt >= 2 ? 18 : 15
            DispatchQueue.main.asyncAfter(deadline: .now() + giveUpAfter) { [weak self] in
                guard let self, self.startToken == token, self.phase.isRunning,
                      !self.localVideoReceived else { return }
                let hold = ProjectionResumePolicy.loadIntent(for: .carPlay) != nil
                    || (self.castToZeeho && self.hadLocalVideoInSession)
                if hold {
                    self.shouldAutoResumeAfterReconnect = true
                    self.lastAutoResumeDropUptime = ProcessInfo.processInfo.systemUptime
                }
                self.stop(
                    reason: "CarPlay 会话被系统中断，等待自动恢复",
                    failed: true,
                    keepAliveForAutoResume: hold
                )
            }
        }
    }

    // MARK: - 进程级投屏健康监护（车机关机识别 / 状态自愈 / 守候器补位）

    /// 收帧线程/送帧线程写入，健康监护在主线程读取。
    func markCarPlayFrame() {
        stateLock.lock()
        lastCarPlayFrameUptime = ProcessInfo.processInfo.systemUptime
        carPlayKeyFrameProbeUptime = 0
        stateLock.unlock()
    }

    func markDashboardFrame() {
        stateLock.lock()
        lastDashboardFrameUptime = ProcessInfo.processInfo.systemUptime
        dashboardSentAnyFrame = true
        stateLock.unlock()
    }

    private func carPlayFrameSilence(now: TimeInterval) -> TimeInterval? {
        stateLock.lock()
        let last = lastCarPlayFrameUptime
        stateLock.unlock()
        guard last > 0 else { return nil }
        return max(0, now - last)
    }

    private func dashboardFrameSilence(now: TimeInterval) -> (silence: TimeInterval?, sentAny: Bool) {
        stateLock.lock()
        let last = lastDashboardFrameUptime
        let sentAny = dashboardSentAnyFrame
        stateLock.unlock()
        guard last > 0 else { return (nil, sentAny) }
        return (max(0, now - last), sentAny)
    }

    /// 仪表链路拉起时调用：把「静默起点」重置为此刻，避免刚拉起就误判车机关机。
    private func resetDashboardFrameClock() {
        stateLock.lock()
        lastDashboardFrameUptime = ProcessInfo.processInfo.systemUptime
        dashboardSentAnyFrame = false
        stateLock.unlock()
    }

    /// 启动进程级健康监护：1s 一拍，覆盖 Wi-Fi / 本机 CarPlay / 车机输出三层。
    /// 这是「车机关机了但 App 还显示投屏中」的结构性兜底——过去只有极核链路的 8 秒心跳
    /// 与 Wi-Fi 地址变化两种检测，同机 CarPlay 在车机关机后照常出帧，
    /// 于是 `phase`/`hasVideo` 全部保持「在投」，而车机那侧早已断电。
    private func startHealthWatch(token: UUID) {
        healthWatchTask?.cancel()
        healthWatchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled, self.startToken == token else { return }
                self.tickHealth(token: token)
            }
        }
    }

    @MainActor
    private func tickHealth(token: UUID) {
        guard startToken == token, phase.isRunning else { return }
        let now = ProcessInfo.processInfo.systemUptime

        // 0) 车辆开关机权威状态机：
        //    - 若观测到「关机(0) → 开机(1)」沿（即使 TCP 仍半开未报停帧，如车机快关快开黑屏），
        //      且手机仍在车机网段内 → 立即在后台无感执行「关闭再开启」干净重连（前台不闪断）；
        //    - 仅在真实停帧 >= 3s 且静止且云端关机时提前停流转入后台无感重连。
        if castToZeeho, dashboardActive {
            VehiclePowerMonitor.shared.triggerRefreshIfNeeded(minInterval: 4.0)
            let powerSnap = VehiclePowerMonitor.shared.powerSnapshot()
            let clock = dashboardFrameSilence(now: now)
            if powerSnap.powerOnEpoch > lastObservedPowerOnEpoch {
                let prevEpoch = lastObservedPowerOnEpoch
                let sawOff = sawPowerOffDuringSession
                lastObservedPowerOnEpoch = powerSnap.powerOnEpoch
                sawPowerOffDuringSession = false
                if ProjectionResumePolicy.shouldTriggerSilentRestartOnPowerOnEdge(
                    previousEpoch: prevEpoch,
                    currentEpoch: powerSnap.powerOnEpoch,
                    isProjectionWanted: true,
                    onDashboardSubnet: dashboardNetworkAlive(),
                    lastRestartAtUptime: lastPowerEdgeRestartAtUptime,
                    nowUptime: now,
                    sawPowerOffDuringSession: sawOff
                ) {
                    lastPowerEdgeRestartAtUptime = now
                    appendLog("检测到车辆开机沿 #\(powerSnap.powerOnEpoch)，在后台无感执行投屏重连（前台保持投屏态）")
                    shouldAutoResumeAfterReconnect = true
                    isSilentReconnecting = true
                    resumeSawPortDown = true
                    lastAutoResumeDropUptime = 0
                    waitConditionsStartedAtUptime = now
                    stop(
                        reason: "检测到车机重新开机，正在后台无感恢复投屏",
                        failed: true,
                        keepAliveForAutoResume: true
                    )
                    return
                } else if !sawOff {
                    appendLog("忽略开投前遗留云端状态补更新 #\(prevEpoch)→#\(powerSnap.powerOnEpoch)（本轮投屏未曾观测到关机态），保持当前投屏不中断")
                }
            }
            if powerSnap.state == .poweredOn {
                sawPowerOnInSession = true
            } else if powerSnap.state == .poweredOff && sawPowerOnInSession {
                sawPowerOffDuringSession = true
            }
            if powerSnap.state == .poweredOff, clock.sentAny {
                if poweredOffSinceUptime == nil { poweredOffSinceUptime = now }
                let offElapsed = now - (poweredOffSinceUptime ?? now)
                if ProjectionResumePolicy.shouldStopForVehiclePowerOff(
                    isPoweredOff: true,
                    poweredOffElapsedSec: offElapsed,
                    dashboardSilentSec: clock.silence,
                    isMoving: isVehicleMoving()
                ) {
                    appendLog("车机已停帧 \(Int(clock.silence ?? 0))s 且云端显示锁车，后台暂停推流并守候开机自动重连")
                    shouldAutoResumeAfterReconnect = true
                    isSilentReconnecting = true
                    waitConditionsStartedAtUptime = now
                    lastAutoResumeDropUptime = now
                    stop(
                        reason: "车机已关机，正在后台守候开机自动重连",
                        failed: true,
                        keepAliveForAutoResume: true
                    )
                    return
                }
            } else {
                poweredOffSinceUptime = nil
                if clock.sentAny, let silence = clock.silence, silence < 5.0 {
                    waitConditionsStartedAtUptime = nil
                    isSilentReconnecting = false
                }
            }
        }

        // A) 车机输出静默：车机是「纯拉帧」端，正常投屏时持续请求帧；断电后 TCP 常是半开
        //    （不发 FIN），此时「不再拉帧」是唯一跨协议死信号。静默超阈值再去轻探 10930 复核，
        //    端口也不通才判定车机已关机——避免车机屏幕休眠等正常静默被误杀。
        if castToZeeho, dashboardActive, !healthProbing {
            let clock = dashboardFrameSilence(now: now)
            if ProjectionResumePolicy.shouldProbeAfterSilence(
                secondsSinceLastFrame: clock.silence,
                sentAnyFrame: clock.sentAny
            ) {
                healthProbing = true
                let targetIP = effectiveDashboardIP()
                let silenceSec = Int(clock.silence ?? 0)
                Task { @MainActor [weak self] in
                    let probePort = self?.activeDashboardPort ?? ProjectionResumePolicy.defaultDashboardPort
                    let portReady = await ProjectionResumePolicy.probeTCPPort(
                        host: targetIP,
                        port: probePort,
                        timeoutSec: 1.5
                    )
                    guard let self, self.startToken == token else { return }
                    self.healthProbing = false
                    guard self.phase.isRunning, self.castToZeeho, self.dashboardActive else { return }
                    if !portReady || !self.dashboardNetworkAlive() {
                        self.appendLog("车机已静默 \(silenceSec) 秒且 \(targetIP):\(probePort) 无响应，判定车机已关机/重启，停止投屏并保持后台守候等待开机自动重连")
                        self.shouldAutoResumeAfterReconnect = true
                        self.lastAutoResumeDropUptime = ProcessInfo.processInfo.systemUptime
                        self.stop(
                            reason: "车机已关机，投屏已暂停（开机后自动重连）",
                            failed: true,
                            keepAliveForAutoResume: true
                        )
                    } else if now - self.healthLastSilenceLogAt > 30 {
                        self.healthLastSilenceLogAt = now
                        self.appendLog("车机 \(targetIP):10930 在线但已 \(silenceSec) 秒未拉帧（可能屏幕休眠），保持连接")
                    }
                }
                return
            }
        }

        // B) 状态自愈：车机链路已断但 phase 还挂在「本机 + 仪表投屏中」→ 立刻降级，界面不再谎报投屏中。
        if castToZeeho, !dashboardActive, phase == .streaming {
            appendLog("仪表链路已断开，界面从「仪表投屏中」降级为本机投屏")
            setPhase(.localStreaming)
            syncCastIsland()
        }

        // C) 本机 CarPlay 静默：AirPlay 屏幕流按画面变化出帧，静态地图/等红灯/锁屏静止常超 10 秒不出新帧。
        //    两段式探测避免误杀：满 10 秒先请求一次关键帧验证存活；若再静默 6 秒仍无帧且不在 Siri/通话中断中，
        //    才判定本地会话确实失效并触发重连。
        if (UIApplication.shared.applicationState == .active || canKeepSessionInBackground),
           !CPKeepAlive.shared.isInterrupted {
            let silence = carPlayFrameSilence(now: now)
            stateLock.lock()
            let probeAt = carPlayKeyFrameProbeUptime
            stateLock.unlock()
            if ProjectionResumePolicy.shouldProbeCarPlayKeyFrame(
                secondsSinceLastFrame: silence,
                hasVideo: hasVideo,
                alreadyProbed: probeAt > 0
            ) {
                stateLock.lock()
                carPlayKeyFrameProbeUptime = now
                stateLock.unlock()
                requestKeyFrame()
            } else if probeAt > 0,
                      ProjectionResumePolicy.shouldRestartCarPlayAfterProbe(
                        secondsSinceLastFrame: silence,
                        secondsSinceProbe: max(0, now - probeAt),
                        hasVideo: hasVideo
                      ) {
                appendLog("本机 CarPlay 关键帧探测后仍 \(Int(silence ?? 0)) 秒无帧，判定本地会话失效，尝试重新拉起")
                markCarPlayFrame()
                handleSessionEnded()
                return
            }
        }

        // D) 守候器补位：投过车机、现在既没在推流也没人在守候 → 补位拉起 10930 轻探活。
        //    防止任何一次静默退出（守候器 guard 不满足而 return）让「车机开机自动重连」永久失效。
        if castToZeeho, !dashboardActive, dashboardReturnTask == nil, peerExitVerifyTask == nil,
           localVideoReceived, zeehoStatus != "车机已退回主页",
           now - healthLastArmAt >= 10 {
            healthLastArmAt = now
            appendLog("检测到仪表链路无人守候，补位启动 10930 轻探活守候")
            scheduleDashboardReconnect()
        }
    }

    /// 会话全程盯本机 Wi-Fi。en0 会在发起会话时空 1～2 秒，所以要连续多拍才认定断开。
    /// 断网或出画后换了地址：CarPlay 回连地址已经失效，按停止按钮收尾。
    /// 引导失败后一直没有画面，同样收掉，不把「停止」留在界面上。
    private func startLinkWatch(token: UUID) {
        linkWatchTask?.cancel()
        linkWatchTask = Task { [weak self] in
            var everHadIP = !(self?.currentConfiguration?.address ?? "").isEmpty
            var missingIP = 0
            var shiftedIP = 0
            var fallbackSilent = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled, self.startToken == token, self.phase.isRunning else { return }
                let ip = CPMirrorDiagnostics.localIPv4() ?? ""
                if ip.isEmpty {
                    shiftedIP = 0
                    if everHadIP || self.localVideoReceived {
                        missingIP += 1
                        if missingIP >= 4 {
                            await MainActor.run {
                                guard self.startToken == token, self.phase.isRunning else { return }
                                if self.castToZeeho && (self.localVideoReceived || self.hadLocalVideoInSession) {
                                    // 场景 3（短离车 <90s）：不立即杀掉 CarPlay 与后台保活，
                                    // 交给 dashboardReturnWatcher 持有 90 秒宽限窗；90 秒内走回来不掏手机直接秒连，
                                    // 超过 90 秒由 watcher 统一停保活省电并落盘续投意图。
                                    if self.dashboardActive {
                                        self.appendLog("车机 Wi-Fi 暂时断开，暂停仪表推流并保持 90 秒短离车保活")
                                        self.dashboardLinkDropped()
                                    } else if self.dashboardReturnTask == nil {
                                        self.scheduleDashboardReconnect()
                                    }
                                    return
                                }
                                self.stop(reason: "Wi-Fi 已断开", failed: true)
                            }
                            if !(await MainActor.run { self.castToZeeho && (self.localVideoReceived || self.hadLocalVideoInSession) }) {
                                return
                            }
                        }
                    }
                } else {
                    everHadIP = true
                    missingIP = 0
                    let bound = self.currentConfiguration?.address ?? ""
                    if self.localVideoReceived, !bound.isEmpty, ip != bound {
                        shiftedIP += 1
                        if shiftedIP >= 3 {
                            let shouldStop = await MainActor.run { () -> Bool in
                                guard self.startToken == token, self.phase.isRunning else { return true }
                                if self.castToZeeho {
                                    // 切到了非车机网段（如家里/公司 Wi-Fi）：先走 90s 短离车保活观察，不立刻杀会话；
                                    // 若已回到车机网段但 DHCP 分配了新 IP：CarPlay 绑定地址变了，保存续投意图并停掉让其立即按新 IP 恢复。
                                    if !self.dashboardNetworkAlive() {
                                        if self.dashboardActive {
                                            self.appendLog("手机已切换到其他 Wi-Fi，暂停仪表推流并等待回到车机热点")
                                            self.dashboardLinkDropped()
                                        } else if self.dashboardReturnTask == nil {
                                            self.scheduleDashboardReconnect()
                                        }
                                        return false
                                    }
                                    let anchorSSID = MirrorStore.currentSSIDSnapshot()
                                        ?? UserDefaults.standard.string(forKey: "cp.wifi.ssid")
                                    ProjectionResumePolicy.saveIntent(
                                        mode: .carPlay,
                                        subnet: ProjectionResumePolicy.subnetPrefix(ip),
                                        dashboardIP: self.dashboardIP,
                                        castToZeeho: self.castToZeeho,
                                        ssid: anchorSSID
                                    )
                                    self.shouldAutoResumeAfterReconnect = true
                                    // 仅当刚刚才从车机推流断掉时才刷新冷却起点；若本来就没连上仪表，不白等 11 秒
                                    if self.dashboardActive {
                                        self.lastAutoResumeDropUptime = ProcessInfo.processInfo.systemUptime
                                    }
                                }
                                self.stop(
                                    reason: "Wi-Fi 地址已变化，正在按新地址自动恢复",
                                    failed: true,
                                    keepAliveForAutoResume: self.castToZeeho || ProjectionResumePolicy.loadIntent(for: .carPlay) != nil
                                )
                                return true
                            }
                            if shouldStop { return }
                        }
                    } else {
                        shiftedIP = 0
                    }
                }
                if case .liveFallback = self.phase, !self.localVideoReceived {
                    fallbackSilent += 1
                    if fallbackSilent >= 20 {
                        await MainActor.run {
                            guard self.startToken == token, self.phase.isRunning,
                                  !self.localVideoReceived else { return }
                            if self.castToZeeho && self.hadLocalVideoInSession {
                                self.shouldAutoResumeAfterReconnect = true
                                self.lastAutoResumeDropUptime = ProcessInfo.processInfo.systemUptime
                            }
                            self.stop(reason: "CarPlay 连接异常，已自动停止", failed: true)
                        }
                        return
                    }
                } else {
                    fallbackSilent = 0
                }
            }
        }
    }

    /// 裁剪模式与整屏镜像共用 App Group 设置。
    func setCropMode(_ value: String) {
        transcoder.scaleMode = value == "fit" ? .fit : .crop
    }

    /// 运行中切换极核输出（下次启动也会读取同一状态）。
    func setCastToZeeho(_ enabled: Bool) {
        guard castToZeeho != enabled else { return }
        castToZeeho = enabled
        // 叠画数据源保活跟随投屏开关
        Task { @MainActor in BMSStore.shared.setCastKeepAlive(enabled) }
        if !phase.isRunning { return }
        if enabled {
            if zeehoLink == nil && niuLink == nil { installZeehoLink() }
            startDashboardLink()
            // 转码器此前可能被按需解码饿着：先要关键帧才能立刻出画面
            requestKeyFrame()
            appendLog(selectedNiuPreset != nil ? "已开启小牛仪表投屏" : "已开启极核仪表投屏")
        } else {
            dashboardReturnTask?.cancel()
            dashboardReturnTask = nil
            reconnectWork?.cancel()
            reconnectWork = nil
            feederTask?.cancel()
            feederTask = nil
            zeehoLink?.stop()
            zeehoLink = nil
            niuLink?.stop()
            niuLink = nil
            dashboardActive = false
            zeehoStatus = "未启用"
            if case .streaming = phase { setPhase(.localStreaming) }
            appendLog("已关闭仪表投屏，本地 CarPlay 继续运行")
        }
        syncCastIsland()
    }

    // MARK: - 引导与阶段

    /// 本机没有 Wi-Fi IP 时不发 0x4301（空地址 iOS 连不回来，只能干等超时）。
    /// 等 IP 稳定后发起会话，并继续盯 IP 变化（手机切网/重连后 IP 会变，
    /// 会话必须用当前地址重发，否则永远停在"等待控制连接"）。
    private func startBootstrapWhenNetworkReady(with configuration: CPInfo.Configuration,
                                                identity: CPAccessoryIdentity, token: UUID) {
        bootstrapWatchTask?.cancel()
        networkRestartCount = 0
        if !configuration.address.isEmpty {
            startBootstrap(with: configuration, identity: identity, token: token)
            startAddressWatch(initialAddress: configuration.address,
                              configuration: configuration, identity: identity, token: token)
            return
        }
        appendLog("本机还没有 Wi-Fi IP，等待网络就绪…")
        let task = Task { [weak self] in
            var candidate: String?
            var stable = 0
            for _ in 0..<40 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, !Task.isCancelled, self.startToken == token else { return }
                let address = CPMirrorDiagnostics.localIPv4() ?? ""
                if address != candidate { candidate = address; stable = 0 }
                stable += 1
                guard let ip = candidate, !ip.isEmpty, stable >= 2 else { continue }
                await MainActor.run {
                    guard self.startToken == token else { return }
                    var live = configuration
                    live.address = ip
                    self.currentConfiguration = live
                    self.appendLog("本机 IP \(ip)，发起 CarPlay 会话")
                    self.startBootstrap(with: live, identity: identity, token: token)
                    self.startAddressWatch(initialAddress: ip,
                                           configuration: live, identity: identity, token: token)
                }
                return
            }
            await MainActor.run { [weak self] in
                self?.appendLog("20 秒内未获取到本机 Wi-Fi IP，请确认已加入 Wi-Fi 后重试")
            }
        }
        bootstrapWatchTask = task
    }

    /// 会话已发出但画面未通期间，监听本机 IP 变化；只有拿到「另一个非空地址」才重发。
    /// 家里 Wi-Fi 上 0x4301 常让 iOS 短暂重连热点，en0 会空 1–2 秒——当成换网会把
    /// 7000 监听拆掉并改发空地址，控制连接永远回不来。
    private func startAddressWatch(initialAddress: String, configuration: CPInfo.Configuration,
                                   identity: CPAccessoryIdentity, token: UUID) {
        bootstrapWatchTask?.cancel()
        let task = Task { [weak self] in
            var candidate: String?
            var stable = 0
            for _ in 0..<90 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled else { return }
                guard let self, self.startToken == token, !self.localVideoReceived else { return }
                let address = CPMirrorDiagnostics.localIPv4() ?? ""
                if address.isEmpty {
                    candidate = nil
                    stable = 0
                    continue
                }
                if address != candidate { candidate = address; stable = 0 }
                stable += 1
                guard let ip = candidate, ip != initialAddress, stable >= 3 else { continue }
                await MainActor.run {
                    guard self.startToken == token, !self.localVideoReceived,
                          self.networkRestartCount < 2 else { return }
                    self.networkRestartCount += 1
                    self.appendLog("启动期间本机 IP 变化（\(initialAddress) → \(ip)），用新地址重发 CarPlay 会话")
                    var live = configuration
                    live.address = ip
                    self.currentConfiguration = live
                    self.bootstrap?.stop()
                    self.bootstrap = nil
                    self.setPhase(.starting)
                    self.startBootstrap(with: live, identity: identity, token: token)
                    self.startAddressWatch(initialAddress: ip, configuration: live,
                                           identity: identity, token: token)
                }
                return
            }
        }
        bootstrapWatchTask = task
    }

    private func startBootstrap(with configuration: CPInfo.Configuration,
                                identity: CPAccessoryIdentity, token: UUID) {
        let bootstrap = CPBootstrap()
        bootstrap.onLog = { [weak self] in self?.appendLog($0) }
        bootstrap.onStage = { [weak self] stage in
            guard let self, self.startToken == token else { return }
            // 本地画面已通时，不让引导的异步阶段把状态倒退回去。
            if self.localVideoReceived { return }
            switch stage {
            case .transportReady: self.setPhase(.transportReady)
            case .linkConnected: self.setPhase(.linkConnected)
            case .authenticated: self.setPhase(.authenticated)
            case .identified: self.setPhase(.identified)
            case .sessionRequested: self.setPhase(.waitingControl)
            case .controlConnected:
                self.setPhase(.controlConnected)
                // 等本机收到 CarPlay 画面再连仪表。控制一通就开 10922 协商时还没有帧，
                // 仪表会在 10 秒后断链，同时抢握手窗口，表现为本地也不出画。
            case .finished(let message), .failed(let message):
                // 关键：引导失败不等于本地接收失败——接收端继续监听，预览保持可用。
                self.appendLog("本机引导未成功：\(message)（本地接收端仍在运行）")
                self.setPhase(.liveFallback(message))
            default:
                break
            }
        }
        self.bootstrap = bootstrap
        bootstrap.start(configuration: configuration, identity: identity)
        if pendingControlConnected {
            pendingControlConnected = false
            bootstrap.didConnectControl()
        }
    }

    // MARK: - 极核链路与喂帧循环

    private func installZeehoLink() {
        if let niuPreset = selectedNiuPreset {
            installNiuLink(preset: niuPreset)
            return
        }
        let link = ZeehoMirrorLink()
        link.preferredProfile = Self.profile(for: zeehoModelID)
        link.onLog = { [weak self] in self?.appendLog($0) }
        link.onState = { [weak self, weak link] state in
            // 强校验实例身份：旧链路异步排队在主队列的 .closed / .failed 绝不能反杀刚新建的新链路！
            guard let self, let link, self.zeehoLink === link, self.phase.isRunning else { return }
            switch state {
            case .streaming:
                self.zeehoStatus = "投屏中"
                self.dashboardReconnects = 0
                self.dashboardDroppedAtUptime = 0
                self.initiatedByAutoResume = false
                self.shouldAutoResumeAfterReconnect = false
                self.peerExitVerifyTask?.cancel()
                self.peerExitVerifyTask = nil
                self.peerExitVerifyTaskID = nil
                let anchorSSID = MirrorStore.currentSSIDSnapshot()
                    ?? UserDefaults.standard.string(forKey: "cp.wifi.ssid")
                ProjectionResumePolicy.saveIntent(
                    mode: .carPlay,
                    subnet: ProjectionResumePolicy.subnetPrefix(self.localIP),
                    dashboardIP: self.dashboardIP,
                    castToZeeho: true,
                    ssid: anchorSSID
                )
                if self.localVideoReceived { self.setPhase(.streaming) }
            case .ready:
                self.zeehoStatus = "协商完成"
                let size = link.outputSize
                self.transcoder.setOutputSize(width: size.width, height: size.height)
                self.zeehoSpecText = "\(link.negotiatedName) \(size.width)×\(size.height) · H.264"
                self.appendLog("仪表协商 \(link.negotiatedName) \(size.width)×\(size.height)，按仪表尺寸输出")
            case .peerExited:
                // 热点常驻场景下，不能仅靠 Wi-Fi 是否存在或滞后云端状态判断是「关机」还是「按 Back 退回主页」：
                // 统一先收尾仪表通道，延迟 3 秒轻探 10930 端口——
                // 探不通 = 车机确实关机/重启（立即进自动守候）；探得通 = 车机仍在运行（确认为人为按 Back 退出，不抢屏）。
                self.dashboardActive = false
                self.feederTask?.cancel()
                self.feederTask = nil
                self.zeehoLink?.stop()
                self.zeehoLink = nil
                if self.localVideoReceived, self.phase == .streaming {
                    self.setPhase(.localStreaming)
                }
                self.syncCastIsland()
                self.dashboardDroppedAtUptime = ProcessInfo.processInfo.systemUptime
                if !self.dashboardNetworkAlive() {
                    self.appendLog("车机断开投屏且已离开车机网段，进入 90 秒短离车自动续投守候")
                    self.scheduleDashboardReconnect(sawPortDown: true)
                } else {
                    self.zeehoStatus = "检测车机状态中…"
                    self.appendLog("车机断开投屏通道，3 秒后轻探 10930 区分关机重启或按 Back 退出…")
                    self.verifyPeerExitAfterDelay(token: self.startToken)
                }
            case .failed(let reason):
                self.zeehoStatus = "失败：\(reason)"
                // 失败后立即清理旧通道与喂帧任务，并退回本机状态避免界面误报「仪表投屏中」
                self.dashboardActive = false
                self.feederTask?.cancel()
                self.feederTask = nil
                self.zeehoLink?.stop()
                self.zeehoLink = nil
                if self.localVideoReceived, self.phase == .streaming {
                    self.setPhase(.localStreaming)
                }
                self.syncCastIsland()
                self.appendLog("仪表链路失败：\(reason)（本地 CarPlay 不受影响）")
                // 自动重试：车机重启/Wi-Fi 抖动后自动重连
                self.scheduleDashboardReconnect()
            case .closed:
                self.zeehoStatus = "已关闭"
                if self.localVideoReceived, self.phase == .streaming {
                    self.setPhase(.localStreaming)
                }
                self.syncCastIsland()
            default:
                self.zeehoStatus = "连接中"
            }
        }
        zeehoLink = link
    }

    private func installNiuLink(preset: NiuPresetProfile) {
        let link = NiuMirrorLink(profile: preset, targetFPS: preset.fps)
        link.onLog = { [weak self] in self?.appendLog($0) }
        link.onState = { [weak self, weak link] state in
            guard let self, let link, self.niuLink === link, self.phase.isRunning else { return }
            switch state {
            case .ready:
                self.zeehoStatus = "小牛已连接"
                self.zeehoSpecText = "\(preset.name) \(preset.width)×\(preset.height) · TCP 11119"
                self.appendLog("小牛仪表就绪：\(preset.name) \(preset.width)×\(preset.height)（\(preset.framingMode.title)）")
                self.startNiuFeeder(link: link, preset: preset)
            case .streaming:
                self.zeehoStatus = "投屏中"
                self.dashboardReconnects = 0
                self.dashboardDroppedAtUptime = 0
                self.initiatedByAutoResume = false
                self.shouldAutoResumeAfterReconnect = false
                if self.localVideoReceived { self.setPhase(.streaming) }
            case .failed(let reason):
                self.zeehoStatus = "失败：\(reason)"
                self.dashboardActive = false
                self.feederTask?.cancel()
                self.feederTask = nil
                self.niuLink?.stop(sendPeerStop: false)
                self.niuLink = nil
                if self.localVideoReceived, self.phase == .streaming {
                    self.setPhase(.localStreaming)
                }
                self.syncCastIsland()
                self.appendLog("小牛仪表链路失败：\(reason)（本地 CarPlay 不受影响）")
                self.scheduleDashboardReconnect()
            case .closed:
                self.zeehoStatus = "已关闭"
                if self.localVideoReceived, self.phase == .streaming {
                    self.setPhase(.localStreaming)
                }
                self.syncCastIsland()
            default:
                self.zeehoStatus = "连接中"
            }
        }
        niuLink = link
    }

    private func startNiuFeeder(link: NiuMirrorLink, preset: NiuPresetProfile) {
        feederTask?.cancel()
        let task = Task.detached { [weak link, weak self] in
            var first = true
            var sentFrames = 0
            var nextFrameTime: TimeInterval = 0
            let fps = Double(max(10, min(60, preset.fps)))
            while !Task.isCancelled, let link, !link.isClosed, let self {
                autoreleasepool {
                    guard self.transcoder.hasDecodedFrame else {
                        Thread.sleep(forTimeInterval: 0.02)
                        return
                    }
                    let remaining = nextFrameTime - ProcessInfo.processInfo.systemUptime
                    if remaining > 0 {
                        Thread.sleep(forTimeInterval: min(remaining, 0.04))
                        return
                    }
                    nextFrameTime = ProcessInfo.processInfo.systemUptime + 1.0 / fps
                    guard let frame = self.transcoder.encodeLatest(forceKeyframe: first) else {
                        if first { self.requestKeyFrame() }
                        Thread.sleep(forTimeInterval: 0.03)
                        return
                    }
                    link.sendVideoFrame(frame, first: first)
                    self.markDashboardFrame()
                    sentFrames += 1
                    if first {
                        first = false
                        self.appendLog("已向小牛仪表发送首帧（Annex-B IDR）")
                    } else if sentFrames % 180 == 0 {
                        self.appendLog("已向小牛仪表持续送帧 \(sentFrames) 帧")
                    }
                }
            }
        }
        feederTask = task
    }

    private func startDashboardLink() {
        guard castToZeeho else { return }
        guard localVideoReceived else { return }
        if let niuPreset = selectedNiuPreset {
            guard !dashboardActive else { return }
            if niuLink == nil { installNiuLink(preset: niuPreset) }
            guard let link = niuLink else { return }
            dashboardReturnTask?.cancel()
            dashboardReturnTask = nil
            if let latestIP = CPMirrorDiagnostics.localIPv4(), !latestIP.isEmpty {
                localIP = latestIP
            }
            let ipResolution = NiuMirrorProtocol.resolveTargetIP(
                configured: dashboardIP,
                localIP: localIP,
                fallbackGateway: niuPreset.gateway
            )
            if ipResolution.needsManualIP {
                zeehoStatus = "请手填小牛仪表 IP"
                appendLog("当前处于手机个人热点网段（\(localIP)），.1 为手机自身；请在设置中手填小牛仪表分配到的 IPv4 地址")
                if localVideoReceived, phase == .streaming { setPhase(.localStreaming) }
                syncCastIsland()
                return
            }
            let resolvedIP = ipResolution.ip
            dashboardActive = true
            resetDashboardFrameClock()
            zeehoStatus = "连接中"
            let niuBitrate = NiuMirrorProtocol.recommendedBitrate(
                width: niuPreset.width,
                height: niuPreset.height,
                fps: niuPreset.fps
            )
            transcoder.configureOutput(
                width: niuPreset.width,
                height: niuPreset.height,
                fps: Double(niuPreset.fps),
                bitrate: niuBitrate,
                useBaseline: niuPreset.patchSPSLevelIDC != nil
            )
            zeehoSpecText = "\(niuPreset.name) \(niuPreset.width)×\(niuPreset.height) @\(niuPreset.fps)fps · TCP 11119"
            appendLog("开始小牛仪表投屏（\(resolvedIP):\(NiuMirrorProtocol.port)，本机 \(localIP)）")
            stateLock.lock()
            firstFrameSent = false
            stateLock.unlock()
            link.start(targetIP: resolvedIP)
            return
        }
        transcoder.configureCastSettings()
        guard let link = zeehoLink else { return }
        guard !dashboardActive else { return }
        dashboardReturnTask?.cancel()
        dashboardReturnTask = nil
        // 每次拉起仪表前刷新本机 IP：车机重启后 DHCP 分配的地址可能变化
        if let latestIP = CPMirrorDiagnostics.localIPv4(), !latestIP.isEmpty {
            localIP = latestIP
        }
        guard dashboardNetworkAlive() else {
            zeehoStatus = "等待车机开机重连"
            if localVideoReceived, phase == .streaming { setPhase(.localStreaming) }
            syncCastIsland()
            startDashboardReturnWatcher(token: startToken)
            return
        }
        let targetIP = effectiveDashboardIP()
        dashboardActive = true
        resetDashboardFrameClock()
        zeehoStatus = "连接中"
        appendLog("开始极核仪表投屏（\(targetIP)，本机 \(localIP)）")
        stateLock.lock()
        firstFrameSent = false
        stateLock.unlock()
        link.start(localIP: localIP, targetIP: targetIP)
        let task = Task.detached { [weak link, weak self] in
            var first = true
            var sentFrames = 0
            var decodeWait: TimeInterval = 0
            var nextFrameTime: TimeInterval = 0
            while !Task.isCancelled, let link, !link.isClosed, let self {
                // 每帧必须套 autoreleasepool：本任务是长驻阻塞循环（Thread.sleep 节流，
                // 从不 await 挂起），所在协作线程的自动释放池不会排水——每帧产生的
                // CIImage / CMSampleBuffer / CMBlockBuffer 等 ObjC 自释放对象会全部
                // 堆积，实测约 1MB/帧 × 25fps ≈ 24MB/s 持续上涨直到 Jetsam 杀进程
                // （2026-12-01 崩溃日志：1200MB→3020MB，强制回收解码缓存无效）。
                autoreleasepool {
                    // 首帧未解出前不要开送，否则仪表收到空流会一直黑屏。
                    while !Task.isCancelled, !self.transcoder.hasDecodedFrame {
                        Thread.sleep(forTimeInterval: 0.02)
                        decodeWait += 0.02
                        if decodeWait >= 10 {
                            decodeWait = 0
                            self.appendLog("已等待 CarPlay 解码首帧 10 秒仍无输出（预览有画面而转码器未解出帧时投屏不会开始，留意日志中的「解码失败」）")
                        }
                    }
                    guard !Task.isCancelled, !link.isClosed else { return }

                    // 先节流，再等 0x72，读到后同任务立即编码回帧。
                    // 仪表是纯拉帧，绝不主动推流。
                    let fps = max(self.transcoder.fps, 15)
                    let remaining = nextFrameTime - ProcessInfo.processInfo.systemUptime
                    if remaining > 0 {
                        Thread.sleep(forTimeInterval: min(remaining, 0.04))
                        return
                    }
                    guard link.waitForFrameRequest() else {
                        // 视频通道尚未回连时 waitForFrameRequest 返回 false，此时会话并未关闭，
                        // 必须继续等，不能 break —— 否则 feeder 早死，仪表 10 秒无帧就断链。
                        // （link.isClosed 由循环顶部条件复检，无需在此退出）
                        Thread.sleep(forTimeInterval: 0.1)
                        return
                    }
                    nextFrameTime = ProcessInfo.processInfo.systemUptime + 1.0 / fps
                    guard !Task.isCancelled, !link.isClosed else { return }

                    var frame: Data?
                    for _ in 0..<20 {
                        frame = self.transcoder.encodeLatest(forceKeyframe: first)
                        if frame != nil { break }
                        Thread.sleep(forTimeInterval: 0.05)
                    }
                    guard let frame else {
                        self.requestKeyFrame()
                        return
                    }
                    link.sendVideoFrame(frame, first: first)
                    self.markDashboardFrame()
                    sentFrames += 1
                    if sentFrames % 125 == 0 {
                        self.appendLog("已向仪表持续送帧 \(sentFrames) 帧")
                    }
                    if first {
                        first = false
                        self.appendLog("已发送首帧（IDR，带 8 字节前缀）")
                    }
                }
            }
            // 非主动停止的退出 = 链路被对端/网络断开（锁屏被系统收回 socket 最常见）
            // 退避重连，不用用户手动点「重试」
            guard !Task.isCancelled, let self else { return }
            DispatchQueue.main.async { self.dashboardLinkDropped() }
        }
        feederTask = task
    }

    /// 仪表链路异常断开 → 进入防车机卡死冷却 + 守候车机稳定后自动重连。
    private func dashboardLinkDropped() {
        guard phase.isRunning, castToZeeho, dashboardActive else { return }
        dashboardActive = false
        feederTask?.cancel()
        feederTask = nil
        zeehoLink?.stop(sendPeerStop: false)
        zeehoLink = nil
        niuLink?.stop(sendPeerStop: false)
        niuLink = nil
        scheduleDashboardReconnect()
    }

    /// 收到 peerExited 后在 3 秒与 7 秒做两次纯 TCP 10930 轻探（并结合云端锁车态），
    /// 精准区分「车机关机重启（热点常驻不断）」与「用户按 Back 退回主页」。
    private func verifyPeerExitAfterDelay(token: UUID) {
        peerExitVerifyTask?.cancel()
        let taskID = UUID()
        peerExitVerifyTaskID = taskID
        peerExitVerifyTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.peerExitVerifyTaskID == taskID {
                    self.peerExitVerifyTask = nil
                    self.peerExitVerifyTaskID = nil
                }
            }
            let checkpoints: [TimeInterval] = [ProjectionResumePolicy.peerExitVerifyDelaySec, 4.0]
            for waitSec in checkpoints {
                try? await Task.sleep(nanoseconds: UInt64(waitSec * 1_000_000_000))
                guard !Task.isCancelled, let self,
                      self.startToken == token, self.phase.isRunning,
                      self.castToZeeho, !self.dashboardActive else { return }
                let networkAlive = self.dashboardNetworkAlive()
                let ip = self.effectiveDashboardIP()
                var portStillUp = false
                let probePort: UInt16 = self.selectedNiuPreset != nil ? NiuMirrorProtocol.port : ProjectionResumePolicy.defaultDashboardPort
                if networkAlive && !ip.isEmpty {
                    portStillUp = await ProjectionResumePolicy.probeTCPPort(host: ip, port: probePort, timeoutSec: 1.5)
                }
                guard !Task.isCancelled, self.startToken == token, self.phase.isRunning, !self.dashboardActive else { return }
                // 以本地网络与 10930 端口实测为准，不被滞后云端锁车态误导
                if !networkAlive || !portStillUp {
                    self.appendLog("断开复检确认车机关机/重启（目标 \(ip):10930 可达=\(portStillUp)，网络=\(networkAlive)），进入自动续投守候")
                    self.scheduleDashboardReconnect(sawPortDown: true)
                    return
                }
            }
            guard !Task.isCancelled, let self,
                  self.startToken == token, self.phase.isRunning, !self.dashboardActive else { return }
            self.dashboardReconnects = 0
            self.zeehoStatus = "车机已退回主页"
            self.appendLog("断开 7 秒复检 10930 仍在线，确认为车机主动退回主页（不强抢屏幕；点「恢复投屏」可秒连，离车或关机重启后将自动恢复）")
            self.startDashboardReturnWatcher(
                token: token,
                requireExitReset: true,
                minDelaySec: ProjectionResumePolicy.settleAfterPortReadySec(sawPortDown: false),
                initialSawPortDown: false
            )
        }
    }

    /// 排一次三场景自适应自动重连：
    /// - 严格遵守旧会话 11s 回收冷却，防撞卡死；
    /// - 绝不因 6 次耗尽或 Wi-Fi 没断就永久锁死，改由 10930 纯 TCP 轻探活驱动；
    /// - 离车时持有 90s 短保活宽限窗（不立刻杀 CarPlay），90s 内走回来不掏手机即可秒连。
    private func scheduleDashboardReconnect(sawPortDown: Bool = false) {
        guard phase.isRunning, castToZeeho else { return }
        if localVideoReceived, phase == .streaming {
            setPhase(.localStreaming)
        }
        syncCastIsland()
        let now = ProcessInfo.processInfo.systemUptime
        if dashboardDroppedAtUptime == 0 {
            dashboardDroppedAtUptime = now
        }

        let cooldown = ProjectionResumePolicy.effectiveReconnectCooldownSec(
            sawPortDown: sawPortDown,
            attempt: dashboardReconnects
        )
        zeehoStatus = dashboardNetworkAlive() ? "等待车机投屏服务就绪…" : "已离车 · 90 秒内回来自动续投"
        appendLog("仪表链路已断开，\(Int(cooldown)) 秒后起由 10930 轻探活自动续投（端口已掉线=\(sawPortDown ? "是" : "否")）")
        startDashboardReturnWatcher(
            token: startToken,
            requireExitReset: false,
            minDelaySec: cooldown,
            initialSawPortDown: sawPortDown
        )
    }

    /// 三场景自适应守候器：
    /// 1) 场景 1（人没走、Wi-Fi 常驻、车机关机→开机）：直接用纯 TCP 轻探 10930，关机期间不发握手包，端口恢复通畅稳 3s 自动重连；
    /// 2) 场景 2（人离开超宽限窗）：停 CarPlay 与保活省电，并持久化续投意图（24h 有效），回来进 App 自动续投；
    ///    手机仍在车机 /24（人还在车旁）时不释放保活、不限时守候；离网时若有投屏意图则宽限到 15 分钟；
    /// 3) 场景 3（车没关机、人短离车 <90s 回来）：90s 内保持保活，锁屏揣兜回来 2～3s 直接自动重连；
    /// 4) 边界（车机按 Back 退回主页）：`requireExitReset=true` 静默不抢屏，直到离车或后续 10930 下线（关机）才解锁自动续投。
    private func startDashboardReturnWatcher(
        token: UUID,
        requireExitReset: Bool = false,
        minDelaySec: TimeInterval = ProjectionResumePolicy.oldSessionCooldownSec,
        initialSawPortDown: Bool = false
    ) {
        dashboardReturnTask?.cancel()
        let taskID = UUID()
        dashboardReturnTaskID = taskID
        let nowAtStart = ProcessInfo.processInfo.systemUptime
        let baseDrop = dashboardDroppedAtUptime > 0 ? dashboardDroppedAtUptime : nowAtStart
        // 首次断连以断流时刻起算 11s 旧会话冷却；后续失败重试以本次失败时刻起算退避，避免 earliestUptime 落在过去导致 0s 连打
        let earliestUptime = dashboardReconnects == 0
            ? max(nowAtStart, baseDrop + minDelaySec)
            : (nowAtStart + minDelaySec)
        dashboardReturnTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.dashboardReturnTaskID == taskID {
                    self.dashboardReturnTask = nil
                    self.dashboardReturnTaskID = nil
                }
            }
            var sawPortDown = initialSawPortDown
            var waitingForExitReset = requireExitReset
            var portOnlineSince: TimeInterval? = nil
            var awaySinceUptime: TimeInterval? = (self?.dashboardNetworkAlive() ?? false) ? nil : ProcessInfo.processInfo.systemUptime
            var portDownSinceUptime: TimeInterval? = initialSawPortDown ? ProcessInfo.processInfo.systemUptime : nil
            var lastProbeAt: TimeInterval = 0
            var lastLoggedUnreachableTarget = ""

            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self,
                      self.startToken == token, self.phase.isRunning,
                      self.castToZeeho, !self.dashboardActive else { return }

                let now = ProcessInfo.processInfo.systemUptime
                let networkAlive = self.dashboardNetworkAlive()
                let isAppActive = UIApplication.shared.applicationState == .active

                if !networkAlive {
                    portOnlineSince = nil
                    if awaySinceUptime == nil { awaySinceUptime = now }
                    if waitingForExitReset {
                        waitingForExitReset = false
                        self.dashboardReconnects = 0
                        self.appendLog("已离开车机热点，解锁下次回到车旁自动续投")
                    }
                    if self.dashboardReconnects > 0 {
                        self.dashboardReconnects = 0
                    }
                    let awaySec = now - (awaySinceUptime ?? now)
                    if self.zeehoStatus != "已离车 · 90 秒内回来自动续投" {
                        self.zeehoStatus = "已离车 · 90 秒内回来自动续投"
                    }
                    if (self.localVideoReceived || self.hadLocalVideoInSession),
                       ProjectionResumePolicy.shouldReleaseKeepAlive(
                           awayElapsedSec: awaySec,
                           portDownElapsedSec: nil,
                           isAppActive: isAppActive,
                           // 处于投屏状态（有新鲜意图）时把离车宽限放宽到 15 分钟：
                           // 覆盖「车机关机 → 手机掉出热点 → 车机再开机」这段常见间隔，
                           // 期间进程保持存活，车机一开机即可自动重连。
                           hasResumeIntent: ProjectionResumePolicy.loadIntent(for: .carPlay) != nil
                       ) {
                        ProjectionResumePolicy.saveIntent(
                            mode: .carPlay,
                            subnet: ProjectionResumePolicy.subnetPrefix(self.dashboardIP),
                            dashboardIP: self.dashboardIP
                        )
                        self.shouldAutoResumeAfterReconnect = true
                        self.lastAutoResumeDropUptime = baseDrop
                        self.stop(reason: "已离开车机超过保活宽限，投屏已自动暂停（回到车旁连上车机热点会自动恢复）", failed: true)
                        return
                    }
                    continue
                }

                // 手机仍在车机 Wi-Fi 旁
                awaySinceUptime = nil

                // 按 Back 退回主页守候态：静默不抢屏；每 3 秒轻探一次 10930（并结合云端锁车态），防错过车机快速开关机窗口
                if waitingForExitReset {
                    if now - lastProbeAt >= 3.0 {
                        lastProbeAt = now
                        let targetIP = self.effectiveDashboardIP()
                        let probePort = self.activeDashboardPort
                        let stillUp = await ProjectionResumePolicy.probeTCPPort(
                            host: targetIP,
                            port: probePort,
                            timeoutSec: 1.5
                        )
                        guard !Task.isCancelled, self.startToken == token, self.phase.isRunning, !self.dashboardActive else { return }
                        if !stillUp {
                            waitingForExitReset = false
                            sawPortDown = true
                            portDownSinceUptime = now
                            self.dashboardReconnects = 0
                            lastLoggedUnreachableTarget = ""
                            self.zeehoStatus = "车机已关机 · 开机后自动续投"
                            self.appendLog("检测到车机关机（目标 \(targetIP):\(probePort) 无响应），下次开机将自动恢复投屏")
                        }
                    }
                    continue
                }

                // 未到冷却时间前先不发探针，避免干扰旧会话释放
                guard now >= earliestUptime else { continue }

                // 端口尚未确认就绪时按渐进节奏轻探 10930（5s / 12s / 20s）；已就绪等待稳定期时直接计时
                if portOnlineSince == nil {
                    let probeGap = ProjectionResumePolicy.probeIntervalSec(elapsedSinceDrop: max(0, now - baseDrop))
                    if lastProbeAt > 0, now - lastProbeAt < probeGap {
                        // 后台持续车机关机超 90s：停保活省电并落盘续投意图；前台保持守候不中断
                        if let downSince = portDownSinceUptime,
                           (self.localVideoReceived || self.hadLocalVideoInSession),
                           ProjectionResumePolicy.shouldReleaseKeepAlive(
                               awayElapsedSec: nil,
                               portDownElapsedSec: now - downSince,
                               isAppActive: isAppActive,
                               // 手机仍在车机网段 = 人还在车旁：车机关机期间保持保活与守候，
                               // 否则进程被系统挂起后，车机再开机没有任何代码在跑 → 永不重连。
                               onDashboardSubnet: true
                           ) {
                            ProjectionResumePolicy.saveIntent(
                                mode: .carPlay,
                                subnet: ProjectionResumePolicy.subnetPrefix(self.dashboardIP),
                                dashboardIP: self.dashboardIP
                            )
                            self.shouldAutoResumeAfterReconnect = true
                            self.lastAutoResumeDropUptime = baseDrop
                            self.stop(reason: "车机已关机超过 90 秒，投屏已自动暂停（开机打开 App 自动恢复）", failed: true)
                            return
                        }
                        continue
                    }
                    lastProbeAt = now
                    let targetIP = self.effectiveDashboardIP()
                    let probePort = self.activeDashboardPort
                    let portReady = await ProjectionResumePolicy.probeTCPPort(
                        host: targetIP,
                        port: probePort,
                        timeoutSec: 1.5
                    )
                    guard !Task.isCancelled, self.startToken == token, self.phase.isRunning, !self.dashboardActive else { return }
                    if !portReady {
                        self.appendLog("\(probePort) 探活无响应（目标 \(targetIP):\(probePort)），确认车机已关机，暂停投屏并由后台主管守候开机自动重连")
                        self.shouldAutoResumeAfterReconnect = true
                        self.lastAutoResumeDropUptime = baseDrop
                        self.stop(
                            reason: "车机已关机，投屏已暂停（开机后自动重连）",
                            failed: true,
                            keepAliveForAutoResume: true
                        )
                        return
                    }
                    // 若云端明确确认车机仍处于锁车关机态且从未见到 10930 下线（浅休眠残留），暂缓拉起仪表投屏
                    VehiclePowerMonitor.shared.triggerRefreshIfNeeded(minInterval: 4.0)
                    let powerRaw = VehiclePowerMonitor.shared.freshState().rawValue
                    if ProjectionResumePolicy.shouldDeferAutoResumeForPowerOff(
                        vehiclePowerStateRaw: powerRaw,
                        sawPortDown: sawPortDown,
                        isMoving: self.isVehicleMoving()
                    ) {
                        portOnlineSince = nil
                        continue
                    }
                    portDownSinceUptime = nil
                    portOnlineSince = now
                    lastLoggedUnreachableTarget = ""
                    let settleSec = ProjectionResumePolicy.settleAfterPortReadySec(sawPortDown: sawPortDown)
                    self.appendLog("车机投屏服务（\(targetIP):10930）已就绪，\(Int(settleSec)) 秒后自动续投…")
                    self.zeehoStatus = "车机就绪，即将重连…"
                }

                let settleSec = ProjectionResumePolicy.settleAfterPortReadySec(sawPortDown: sawPortDown)
                guard now >= (portOnlineSince ?? now) + settleSec else { continue }
                // 若本机 CarPlay 尚未出首帧，不要提前退出守候器（否则 startDashboardLink 会 guard return 导致守候永久丢失）
                guard self.localVideoReceived else { continue }

                self.dashboardReconnects += 1
                self.appendLog("10930 就绪且冷却已满，发起第 \(self.dashboardReconnects) 次自动续投")
                self.installZeehoLink()
                self.startDashboardLink()
                return
            }
        }
    }

    /// 只拆仪表输出。本机接收端、预览和触控留着。
    private func releaseDashboard(status: String, log: String) {
        peerExitVerifyTask?.cancel()
        peerExitVerifyTask = nil
        reconnectWork?.cancel()
        reconnectWork = nil
        feederTask?.cancel()
        feederTask = nil
        zeehoLink?.stop(sendPeerStop: false)
        zeehoLink = nil
        niuLink?.stop(sendPeerStop: false)
        niuLink = nil
        dashboardActive = false
        zeehoStatus = status
        if localVideoReceived, phase == .streaming {
            setPhase(.localStreaming)
        }
        appendLog(log)
    }

    /// 计算当前 Wi-Fi 网段下的有效车机地址：
    /// 若已配置地址在当前 Wi-Fi `/24` 网段内则直接使用；若配置为默认已知网关（如 192.168.0.1）
    /// 而实际连上的是另一已知车机网关网段（如 26 AE4i Pro+ 的 192.168.49.x），自动适配到 192.168.49.1。
    private func effectiveDashboardIP() -> String {
        let local = CPMirrorDiagnostics.localIPv4() ?? ""
        let liveSubnet = ProjectionResumePolicy.subnetPrefix(local)
        var configured = dashboardIP.trimmingCharacters(in: .whitespacesAndNewlines)
        // 进程级续投可能在本控制器从未 start() 过时就要判定网段（App 从其他标签启动）：
        // 用持久化意图里的车机地址兜底。意图由「手动开始投屏」锚定、「手动停止」清除，24h 有效。
        if configured.isEmpty, let intent = ProjectionResumePolicy.loadIntent(for: .carPlay) {
            configured = intent.dashboardIP.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if selectedNiuPreset != nil {
            let resolved = NiuMirrorProtocol.resolveTargetIP(
                configured: configured,
                localIP: local,
                fallbackGateway: selectedNiuPreset?.gateway ?? "192.168.1.1"
            )
            return resolved.ip
        }
        if !liveSubnet.isEmpty {
            let candidateGateway = liveSubnet + "1"
            if ProjectionResumePolicy.subnetPrefix(configured) == liveSubnet {
                return configured
            }
            if (configured.isEmpty || ZeehoMirrorLink.knownGateways.contains(configured)),
               ZeehoMirrorLink.knownGateways.contains(candidateGateway) {
                return candidateGateway
            }
        }
        return configured
    }

    /// 仪表网段可达性：本机 IPv4 与有效仪表 IP 同 /24 网段才算活着。
    /// 手动填的 dashboardIP 不是点分 IP 时跳过网段比对，只要求本机有 IPv4。
    private func dashboardNetworkAlive() -> Bool {
        guard let local = CPMirrorDiagnostics.localIPv4() else { return false }
        let effective = effectiveDashboardIP()
        let dashParts = effective.split(separator: ".")
        let localParts = local.split(separator: ".")
        guard dashParts.count == 4, localParts.count == 4 else { return true }
        return dashParts[0] == localParts[0]
            && dashParts[1] == localParts[1]
            && dashParts[2] == localParts[2]
    }

    /// 仪表链路失败后的手动重试：重建链路并重新拉起（幂等标记已由失败回调清零）。
    func retryDashboardLink() {
        guard phase.isRunning, castToZeeho else { return }
        appendLog("手动重试极核仪表投屏")
        dashboardReconnects = 0
        dashboardReturnTask?.cancel()
        dashboardReturnTask = nil
        peerExitVerifyTask?.cancel()
        peerExitVerifyTask = nil
        reconnectWork?.cancel()
        reconnectWork = nil
        feederTask?.cancel()
        feederTask = nil
        dashboardActive = false
        zeehoLink?.stop()
        zeehoLink = nil
        niuLink?.stop()
        niuLink = nil
        installZeehoLink()
        startDashboardLink()
    }

    // MARK: - 可操作预览窗口

    /// 预览窗口地址（服务就绪且有本机 IP 时有效）。
    var previewURL: String? {
        guard previewServer.port > 0 else { return nil }
        guard let ip = CPMirrorDiagnostics.localIPv4() else { return nil }
        return "http://\(ip):\(previewServer.port)"
    }

    /// 有观看者连接时按 ~15fps 出 JPEG（没有观看者时完全不消耗 CPU）。
    private var previewPumpTask: Task<Void, Never>?
    /// 投屏期间内存占用采样任务（stop 时取消）
    private var memoryWatchTask: Task<Void, Never>?

    private func startPreviewServer() {
        pip.frameProvider = { [weak self] in self?.transcoder.snapshotForDisplay() }
        // 新解码帧 → 画中画推帧（GCD 主队列后台仍执行，画中画回后台不冻结）
        transcoder.onFrameAvailable = { [weak self] in self?.pip.frameAvailable() }
        pip.onLog = { [weak self] in self?.appendLog($0) }
        pip.onStopped = { [weak self] in
            self?.pipWanted = false
            self?.appendLog("画中画已关闭")
        }
        previewServer.onTouch = { [weak self] id, x, y, down in
            self?.touches([(id: id, x: x, y: y, down: down)])
        }
        previewServer.onLog = { [weak self] in self?.appendLog($0) }
        previewServer.onViewerCountChanged = { [weak self] active in
            self?.setPreviewPumping(active)
        }
        previewServer.start(preferredPort: 8089)
    }

    private func setPreviewPumping(_ active: Bool) {
        guard active else {
            previewPumpTask?.cancel()
            previewPumpTask = nil
            return
        }
        guard previewPumpTask == nil else { return }
        previewPumpTask = Task { [weak self] in
            while !Task.isCancelled {
                if let jpeg = self?.transcoder.jpegLatest() {
                    self?.previewServer.publish(jpeg)
                }
                try? await Task.sleep(nanoseconds: 66_000_000) // ≈15fps
            }
        }
    }

    // MARK: - 预览触控与按键

    private struct TouchSlot {
        let id: Int
        var x: UInt16
        var y: UInt16
    }

    private let slotLock = NSLock()
    private var slots: [TouchSlot?] = [nil, nil] // CarPlay 触控描述符 2 槽
    /// 会话内首条触控只记一次日志（远程排查「点不动」时确认 HID 已回传）
    private var didLogFirstTouch = false

    /// 预览区触摸回调（归一化 0…1 坐标）→ 槽位管理 → HID 报告回传。
    /// 坐标换算：×(尺寸-1) 并取整，落点精确到最末像素。
    ///
    /// ⚠️ 抬起语义：down=false 的点视同「不在集合中」，
    /// 槽位判抬起并回一次 down=false。此前把抬起点又写回槽位并按 down:true
    /// 上报——手指永不抬起，两个槽位各卡死一次后 CarPlay 彻底不再响应触摸。
    func touches(_ points: [(id: Int, x: Double, y: Double, down: Bool)]) {
        guard phase.isRunning else { return }
        let active = points.filter { $0.down }
        var report: [CPInfo.TouchContact] = []
        slotLock.lock()
        // 抬起：槽内 id 不在本次按下集合中
        for index in 0..<slots.count {
            if let slot = slots[index], !active.contains(where: { $0.id == slot.id }) {
                report.append(CPInfo.TouchContact(slot: index, x: slot.x, y: slot.y, down: false))
                slots[index] = nil
            }
        }
        for point in active {
            let x = UInt16(clamping: Int((min(max(point.x, 0), 1) * Double(max(CPDisplayConfig.width - 1, 0))).rounded()))
            let y = UInt16(clamping: Int((min(max(point.y, 0), 1) * Double(max(CPDisplayConfig.height - 1, 0))).rounded()))
            if let index = slots.firstIndex(where: { $0?.id == point.id }) {
                slots[index] = TouchSlot(id: point.id, x: x, y: y)
            } else if let free = slots.firstIndex(where: { $0 == nil }) {
                slots[free] = TouchSlot(id: point.id, x: x, y: y)
            }
        }
        for (index, slot) in slots.enumerated() {
            if let slot {
                report.append(CPInfo.TouchContact(slot: index, x: slot.x, y: slot.y, down: true))
            }
        }
        slotLock.unlock()
        if !didLogFirstTouch, report.contains(where: { $0.down }) {
            didLogFirstTouch = true
            appendLog("已回传首条触控 HID 报告（\(CPDisplayConfig.width)×\(CPDisplayConfig.height) 坐标系）")
        }
        receiver?.touches(report)
    }

    /// 启动系统画中画悬浮窗（需在用户手势里调用）。
    func startPictureInPicture() -> Bool {
        // 先标记想要画中画：转码器解码门控放行，首次启动才拿得到画面
        pipWanted = true
        pip.startFeed()
        requestKeyFrame()
        let started = pip.start()
        appendLog(started ? "已请求画中画悬浮窗，就绪后自动弹出" : "画中画暂未就绪（画面输出后才能启动）")
        return started
    }

    /// 画中画是否已激活（回后台自动启动前先查重）。
    var isPictureInPictureActive: Bool { pip.isActive }

    /// 退后台准备自动画中画：不主动 startPictureInPicture——
    /// 那会和系统 Home 手势转场打架，实测「回后台不弹画中画」的根源之一；
    /// 只标记等待，由系统从内联画面自动接管。全屏页里按 Home 同样生效。
    func prepareBackgroundPiP() {
        guard phase.isRunning, hasVideo else { return }
        pipWanted = true
        pip.startFeed()
        requestKeyFrame()
        pip.setAutomatic(true)
        if !pip.isActive { _ = pip.start() }
    }

    /// 回前台：取消等待系统自动启动的标记。
    func returnedToForeground() {
        pip.returnedToForeground()
    }

    /// 同步「后台自动画中画」策略：允许系统从内联画面自动拉起 + 预热喂帧。
    func syncAutoPictureInPicturePolicy() {
        let enabled = CPDisplayConfig.autoPiPOnBackground
        pip.setAutomatic(enabled && phase.isRunning && hasVideo)
        if enabled, phase.isRunning, hasVideo {
            pip.startFeed()
            requestKeyFrame()
        }
    }

    /// 进后台兜底：自动画中画开着但系统没接管时（如从弹窗页直接退后台），
    /// 主动拉起一次。已在画中画则返回 true 不重复启动。
    @discardableResult
    func handleSceneGoingBackground() -> Bool {
        guard CPDisplayConfig.autoPiPOnBackground else { return false }
        guard phase.isRunning, hasVideo else { return false }
        guard !pip.isActive else { return true }
        pipWanted = true
        syncAutoPictureInPicturePolicy()
        requestKeyFrame()
        let started = pip.start()
        if started { appendLog("后台自动启动画中画") }
        return started
    }

    // MARK: - 锁屏与后台

    /// 后台存续资格：静音音频保活、画中画，或音频正被 Siri/通话借走（借走不等于会话死了）。
    /// 注意画中画不会出现在锁屏上，锁屏真正依赖的是静音音频。
    var canKeepSessionInBackground: Bool {
        CPKeepAlive.shared.isInterrupted
            || CPKeepAlive.shared.isPlaying
            || pip.canKeepSessionInBackground
    }

    /// 短暂失活（Siri、控制中心、来电横幅、锁屏的第一下）不停预览、不拆会话。
    /// 真正进后台才由 enterBackground 处理。这里去抢音频会把 Siri 顶掉并拆掉 CarPlay。
    func willResignActive() {
        guard phase.isRunning else { return }
        if CPKeepAlive.shared.isInterrupted {
            appendLog("[保活] 失活时音频被占用（Siri/通话），投屏保持")
            return
        }
        appendLog("[保活] 短暂失活：\(CPKeepAlive.shared.diagnose())")
    }

    /// 真正进入后台：停本机预览，保活音频继续钉住进程；不因锁屏主动拆 CarPlay。
    func enterBackground() {
        guard phase.isRunning else { return }
        backgroundHoldWork?.cancel()
        if CPKeepAlive.shared.isInterrupted {
            appendLog("[保活] 进后台时 Siri/通话占用音频，投屏保持")
            if !CPDisplayConfig.autoPiPOnBackground {
                pipWanted = false
                pip.stop()
                receiver?.setLocalVideoEnabled(false)
            }
            scheduleBackgroundHold()
            return
        }
        if CPDisplayConfig.autoPiPOnBackground {
            prepareBackgroundPiP()
        } else {
            pipWanted = false
            pip.stop()
            receiver?.setLocalVideoEnabled(false)
            appendLog(castToZeeho
                ? "锁屏/后台：本机预览已暂停，保活音频与仪表输出继续"
                : "锁屏/后台：本机预览已暂停，保活音频继续")
        }
        CPKeepAlive.shared.start()
        if castToZeeho { requestKeyFrame() }
        if canKeepSessionInBackground {
            appendLog("[保活] 已进入后台：\(CPKeepAlive.shared.diagnose())")
            return
        }
        scheduleBackgroundHold()
    }

    /// 给中断通知一个到达窗口，再补激活保活。不再因为暂时没资格就 stop。
    private func scheduleBackgroundHold() {
        backgroundHoldWork?.cancel()
        let token = startToken
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.startToken == token, self.phase.isRunning else { return }
            guard UIApplication.shared.applicationState != .active else { return }
            if CPKeepAlive.shared.isInterrupted || self.canKeepSessionInBackground {
                self.appendLog("[保活] 后台确认会话仍在：\(CPKeepAlive.shared.diagnose())")
                return
            }
            CPKeepAlive.shared.start()
            if CPKeepAlive.shared.isInterrupted || self.canKeepSessionInBackground {
                self.appendLog("[保活] 后台补激活成功：\(CPKeepAlive.shared.diagnose())")
                return
            }
            self.appendLog("[保活] 后台暂未拿到音频资格，会话保持，看门狗继续扶（\(CPKeepAlive.shared.diagnose())）")
        }
        backgroundHoldWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    /// 回前台：恢复本机预览解码与画中画推帧，并要一个关键帧补齐锁屏期间缺的画面。
    func resumeFromBackground() {
        backgroundHoldWork?.cancel()
        backgroundHoldWork = nil
        guard phase.isRunning else { return }
        // 进程可能被挂起过：给健康监护一个宽限，避免刚回前台就把还在路上的帧判成「静默」而误重连
        markCarPlayFrame()
        returnedToForeground()
        receiver?.setLocalVideoEnabled(true)
        CPKeepAlive.shared.start()
        // 系统会在非活跃期间收回常亮申请，回前台按用户设置重新申请
        UIApplication.shared.isIdleTimerDisabled = Self.keepScreenOn
        requestKeyFrame()
        if hasVideo {
            pip.startFeed()
            // 自动接管开关统一由设置决定，回前台不无条件放开
            syncAutoPictureInPicturePolicy()
            pip.sourceMayBeReady()
        }
        if castToZeeho, !dashboardActive, dashboardNetworkAlive() {
            // 若车机是被用户按 Back 主动退回主页，回前台不强抢屏幕
            if zeehoStatus == "车机已退回主页" {
                appendLog("回前台：车机已主动退回主页，等待手动点「恢复投屏」")
            } else if dashboardReturnTask == nil {
                // 统一交给 10930 轻探活守候器（自动遵守 11s 旧会话冷却，不被滞后云端关机态锁死）
                appendLog("回前台：启动 10930 轻探活守候器等待自动恢复仪表投屏")
                startDashboardReturnWatcher(
                    token: startToken,
                    requireExitReset: false,
                    minDelaySec: ProjectionResumePolicy.oldSessionCooldownSec,
                    initialSawPortDown: false
                )
            }
        }
        appendLog("[保活] 回前台：\(CPKeepAlive.shared.diagnose())")
    }

    /// 设置页「后台保活自检」：把音频会话与后台资格写进投屏日志，导出即可对照。
    /// 没在投屏时只读状态，不去抢音频会话（否则会打断用户正在听的音乐）。
    func runKeepAliveCheck() {
        if phase.isRunning { CPKeepAlive.shared.start() }
        appendLog("[保活] 自检：\(CPKeepAlive.shared.diagnose())")
        appendLog("[保活] 后台资格：静音音频 \(CPKeepAlive.shared.isPlaying ? "在播" : "未播")，"
                  + "画中画 \(pip.canKeepSessionInBackground ? "在" : "不在")")
        appendLog("[保活] 锁屏要继续镜像，还须在 iPhone「设置 › 通用 › CarPlay › POLARIS」打开「锁定时允许 CarPlay」")
    }

    /// 显示层/转码器需要重新同步时，请系统立即编码一个关键帧。
    func requestKeyFrame() { receiver?.requestKeyFrame() }

    /// 应用 CarPlay 白天/夜间外观（跟随系统 = 不覆盖，白天/夜间 = 命令覆盖）。
    /// 接收端会记住最新状态并对之后新建的媒体会话自动生效。
    func applyCarPlayAppearance() {
        let appearance = CPDisplayConfig.appearance
        guard appearance != .system else { return }
        receiver?.setNightMode(appearance == .dark)
    }

    // MARK: - 状态

    private func syncCastIsland() {
        let dash = castToZeeho && (dashboardActive || phase == .streaming)
        // 开启了极核仪表投屏但仪表链路已断开（例如车机关机守候中）时，灵动岛不再谎报「CarPlay 投屏中」
        let islandRunning = phase.isRunning && (!castToZeeho || dash)
        let size = "\(CPDisplayConfig.width)×\(CPDisplayConfig.height)"
        CastLiveActivityController.sync(
            hasVideo: hasVideo,
            running: islandRunning,
            dashboard: dash,
            sizeText: size
        )
    }

    private func setPhase(_ value: Phase) {
        // 已停止/失败后，拒绝迟到回调把状态拽回「连接中/已出画」
        // （否则停止页会继续显示加载进度 + 预览黑屏）。
        // 允许 .starting：用户再次点启动要从收尾态进入进度。
        let apply = { [weak self] in
            guard let self else { return }
            if !self.phase.isRunning {
                switch value {
                case .idle, .stopped, .failed, .identityMissing, .starting:
                    break
                default:
                    return
                }
            }
            self.phase = value
            self.syncCastIsland()
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
        // 会话收尾标记：正常停止/失败/缺身份 = 已收尾；其余（运行中）= 未收尾。
        // 进程被击杀时标记停在 false，下次启动据此判定（见 start() 里的检查）
        switch value {
        case .stopped, .failed, .identityMissing:
            UserDefaults.standard.set(true, forKey: "mirror.session.cleanExit")
        default:
            UserDefaults.standard.set(false, forKey: "mirror.session.cleanExit")
        }
    }

    @MainActor
    private func isVehicleMoving() -> Bool {
        if let gps = RideLearningKeepAlive.shared.freshGPSSpeedKmh(), gps >= 2.5 {
            return true
        }
        #if POLARIS_FULL_RUNTIME
        if let ctrl = SharedInstrumentDeviceRuntime.active?.session?.controllerReadings().speed, ctrl >= 1.5 {
            return true
        }
        #endif
        return false
    }

    func appendLog(_ message: String) {
        // 全软件统一诊断日志始终记录 CarPlay 状态与重连排查信息（不依赖调试模式开关）
        PolarisDiagnosticLog.log("CARPLAY", message)
        // 调试模式关闭时不写独立磁盘文件也不刷 UI 内存数组，保持零开销
        guard DebugModeStore.isLoggingEnabled else { return }
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        MirrorLogStore.append(message)
        DispatchQueue.main.async { [weak self] in
            self?.logs.append("[\(stamp)] \(message)")
            if let logs = self?.logs, logs.count > 200 {
                self?.logs.removeFirst(logs.count - 200)
            }
        }
    }
}
