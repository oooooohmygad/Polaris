import AVFoundation
import AVKit
import CoreMedia
import CoreVideo
import UIKit

/// 系统画中画悬浮窗：CarPlay 实时画面挂到 AVSampleBufferDisplayLayer，
/// 经 AVPictureInPictureController 变成系统悬浮窗——可拖动、可缩放、
/// 悬浮在任意 App 之上，离开 App / 锁屏都能继续。
/// 注意：画中画是系统窗口，只能观看，无法在其中触控（系统限制）。
final class CPVideoSurface: NSObject {
    let displayLayer = AVSampleBufferDisplayLayer()
    private(set) var lastFrame = -1
    /// AVPictureInPictureController 要求显示层挂在窗口内的视图上，
    /// 否则 isPictureInPicturePossible 永远为 false（画中画「未实现」的根因）。
    /// 这里把层挂到一个屏幕外的 2×2 宿主视图上。
    private var hostView: UIView?

    var hasPicture: Bool { lastFrame >= 0 }

    /// 把显示层挂到 key window 的屏外宿主视图（主线程调用）。
    func attachToWindowIfNeeded() {
        guard hostView == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.first(where: { $0.activationState == .foregroundActive })?.keyWindow
            ?? scenes.first?.keyWindow
            ?? scenes.flatMap({ $0.windows }).first
        guard let window else { return }
        // 系统要求画中画源在窗口里且有实际尺寸。2×2 屏外层永远不会变成可启动。
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 150))
        host.isUserInteractionEnabled = false
        host.alpha = 0.02
        host.layer.addSublayer(displayLayer)
        displayLayer.videoGravity = .resizeAspect
        displayLayer.frame = host.bounds
        window.addSubview(host)
        hostView = host
    }

    func enqueue(pixelBuffer: CVPixelBuffer, frame: Int) {
        guard frame != lastFrame else { return }
        lastFrame = frame
        // 必须拷贝后再入层：传入的缓冲是 VTDecompressionSession 内部固定池的输出，
        // 显示层长期扣住不还，池子会被逐帧耗尽、解码停摆——画中画/预览/仪表投屏
        // 共用同一条解码管线，表现就是「画中画过一会儿连同整条链路一起冻死」。
        guard let buffer = Self.copyPixelBuffer(pixelBuffer) else { return }
        var sampleBuffer: CMSampleBuffer?
        var format: CMFormatDescription?
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid)
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: buffer,
            formatDescriptionOut: &format) == noErr, let format else { return }
        let status = CMSampleBufferCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: buffer,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: format,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer)
        guard status == noErr, let sample = sampleBuffer else { return }
        displayLayer.enqueue(sample)
        if displayLayer.status == .failed {
            displayLayer.flush()
        }
    }

    func reset() {
        lastFrame = -1
        displayLayer.flush()
    }

    /// 逐面拷贝像素缓冲（平面/非平面格式都支持），让解码器缓冲立即归还池子。
    static func copyPixelBuffer(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(source)
        let height = CVPixelBufferGetHeight(source)
        let pixelFormat = CVPixelBufferGetPixelFormatType(source)
        var buffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: pixelFormat,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, pixelFormat,
                                  attributes as CFDictionary, &buffer) == kCVReturnSuccess,
              let buffer else { return nil }
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer {
            CVPixelBufferUnlockBaseAddress(buffer, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
        }
        let sourcePlanes = CVPixelBufferGetPlaneCount(source)
        let targetPlanes = CVPixelBufferGetPlaneCount(buffer)
        if sourcePlanes == 0 || targetPlanes == 0 {
            guard let src = CVPixelBufferGetBaseAddress(source),
                  let dst = CVPixelBufferGetBaseAddress(buffer) else { return nil }
            let srcBPR = CVPixelBufferGetBytesPerRow(source)
            let dstBPR = CVPixelBufferGetBytesPerRow(buffer)
            if srcBPR == dstBPR {
                memcpy(dst, src, srcBPR * height)
            } else {
                for row in 0..<height {
                    memcpy(dst + row * dstBPR, src + row * srcBPR, min(srcBPR, dstBPR))
                }
            }
        } else {
            for plane in 0..<min(sourcePlanes, targetPlanes) {
                guard let src = CVPixelBufferGetBaseAddressOfPlane(source, plane),
                      let dst = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { continue }
                let rows = CVPixelBufferGetHeightOfPlane(source, plane)
                let srcBPR = CVPixelBufferGetBytesPerRowOfPlane(source, plane)
                let dstBPR = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
                if srcBPR == dstBPR {
                    memcpy(dst, src, srcBPR * rows)
                } else {
                    for row in 0..<rows {
                        memcpy(dst + row * dstBPR, src + row * srcBPR, min(srcBPR, dstBPR))
                    }
                }
            }
        }
        return buffer
    }
}

/// 画中画控制器 + 喂帧循环。手动启动需在用户手势调用栈里调用 start()。
/// 退后台自动画中画：不主动 startPictureInPicture（那会和系统
/// Home 手势转场打架，实测失败率高），而是画面就绪后 setAutomatic(true)，
/// 退后台只 awaitAutomaticStart() 标记等待，由系统从内联画面自动接管。
final class CPPictureInPicture: NSObject, AVPictureInPictureSampleBufferPlaybackDelegate {
    let surface = CPVideoSurface()
    private var controller: AVPictureInPictureController?
    /// 直接读系统实时状态，避免 delegate 时序漏判导致重复启动
    var isActive: Bool { controller?.isPictureInPictureActive == true }
    /// 手动/自动启动后系统尚未落地的窗口期，用于判断后台存续资格
    private(set) var isStarting = false
    /// 推帧开关：startFeed 后每个新解码帧经 frameAvailable 推入显示层
    private var feeding = false
    /// 合并令牌：主队列里已有待处理推帧时不再排队（去抖，速率跟随解码帧率）
    private var pushPending = false
    /// 就绪观察（绝不阻塞等待）
    private var possibleObservation: NSKeyValueObservation?
    /// 手动启动等待系统放行中
    private var waitingForReadiness = false
    /// 退后台后等待系统自动开启画中画
    private var awaitingSystemStart = false
    /// 是否接受系统回调里的启动（stop 后置 false，防止已停止还会弹窗）
    private var acceptsStarts = true
    private var startDeadline: DispatchWorkItem?
    /// 当前当作「内联画面」的预览层。系统从这块可见画面切画中画。
    private weak var inlineLayer: AVSampleBufferDisplayLayer?

    var onLog: ((String) -> Void)?
    var onStopped: (() -> Void)?
    /// 帧来源（推帧时在主队列调用）：返回最新解码帧与递增帧号。
    var frameProvider: (() -> (buffer: CVPixelBuffer, frame: Int)?)?

    /// 退后台能否继续存活（画中画在启动/活跃/等待系统接管任一阶段都算）。
    var canKeepSessionInBackground: Bool { isStarting || isActive || awaitingSystemStart }

    override init() {
        super.init()
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            onLog?("此系统不支持画中画")
            return
        }
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: surface.displayLayer,
            playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.requiresLinearPlayback = true
        controller.delegate = self
        self.controller = controller
        // 就绪即驱动挂起的启动请求（系统允许 / 首帧渲染两个时机都监听）
        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in self?.sourceMayBeReady() }
        }
        if #available(iOS 17.4, *) {
            NotificationCenter.default.addObserver(self, selector: #selector(displayReadinessChanged),
                name: Notification.Name("AVSampleBufferDisplayLayerReadyForDisplayDidChange"),
                object: surface.displayLayer)
        }
    }

    @objc private func displayReadinessChanged() {
        DispatchQueue.main.async { [weak self] in self?.sourceMayBeReady() }
    }

    // MARK: - 自动画中画

    /// 动态开关「回后台自动从内联画面切画中画」。开启前先备好音频会话——
    /// 没有播放类会话，系统转场时即使放行也会立刻回收。
    func setAutomatic(_ enabled: Bool) {
        if enabled { acceptsStarts = true }
        guard let controller,
              controller.canStartPictureInPictureAutomaticallyFromInline != enabled else { return }
        if enabled { prepareAudioSession() }
        controller.canStartPictureInPictureAutomaticallyFromInline = enabled
    }

    /// 把画中画源换成屏幕上正在显示的预览层。
    /// 源必须是可见的内联画面，回桌面时系统才会把它收成画中画。
    func adoptInline(_ layer: AVSampleBufferDisplayLayer) {
        guard !isActive, !isStarting, inlineLayer !== layer, let controller else { return }
        inlineLayer = layer
        controller.contentSource = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: layer,
            playbackDelegate: self)
        possibleObservation?.invalidate()
        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in self?.sourceMayBeReady() }
        }
    }

    /// 退后台时调用：只登记等待，绝不主动 startPictureInPicture——
    /// iOS 自己拥有 Home 手势转场，由系统从内联画面自动启动。
    func awaitAutomaticStart() {
        guard let controller,
              controller.canStartPictureInPictureAutomaticallyFromInline,
              !isStarting, !isActive, !awaitingSystemStart,
              surface.hasPicture else { return }
        waitingForReadiness = false
        awaitingSystemStart = true
        setStartDeadline(after: 4, message: "iOS 未自动开启画中画（检查系统 设置 → 通用 → 画中画）")
    }

    /// 回前台时调用：取消等待系统自动启动的标记。
    func returnedToForeground() {
        guard awaitingSystemStart else { return }
        awaitingSystemStart = false
        cancelStartDeadline()
    }

    /// 系统允许且画面就绪时真正发起启动（仅前台；后台发起会被拒）。
    func sourceMayBeReady() {
        let state = UIApplication.shared.applicationState
        guard waitingForReadiness, let controller, controller.isPictureInPicturePossible,
              state != .background else { return }
        waitingForReadiness = false
        isStarting = true
        setStartDeadline(after: 4, message: "系统画中画 4 秒内没有启动")
        controller.startPictureInPicture()
    }

    private func setStartDeadline(after delay: TimeInterval, message: String) {
        cancelStartDeadline()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isActive else { return }
            self.clearStartState()
            self.onLog?(message)
        }
        startDeadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelStartDeadline() {
        startDeadline?.cancel()
        startDeadline = nil
    }

    private func clearStartState() {
        waitingForReadiness = false
        awaitingSystemStart = false
        isStarting = false
        cancelStartDeadline()
    }

    // MARK: - 喂帧

    /// 有解码画面后开启推帧（画中画就绪的前提）。
    /// 不用 CADisplayLink：回后台主线程 runloop 挂起、display link 停摆，画面冻结——
    /// 改由转码器解码回调经 frameAvailable 推帧（GCD 主队列后台仍会执行）。
    func startFeed() {
        guard !feeding else { return }
        feeding = true
        DispatchQueue.main.async { [weak self] in
            // 显示层必须已挂在窗口上，PiP 才可能启动
            self?.surface.attachToWindowIfNeeded()
        }
    }

    func stopFeed() {
        feeding = false
    }

    /// 转码器每收到一个新解码帧回调一次（解码线程）。合并去抖后推最新帧入显示层。
    func frameAvailable() {
        guard feeding, !pushPending else { return }
        pushPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pushPending = false
            guard self.feeding, let snapshot = self.frameProvider?() else { return }
            self.surface.enqueue(pixelBuffer: snapshot.buffer, frame: snapshot.frame)
        }
    }

    // MARK: - 手动启动 / 停止

    /// 启动画中画悬浮窗（需在用户手势里调用）。就绪时立即启动；
    /// 未就绪挂起请求由 KVO/就绪通知驱动，绝不阻塞主线程。
    @discardableResult
    func start() -> Bool {
        guard controller != nil else {
            onLog?("此系统不支持画中画")
            return false
        }
        guard !isActive, !isStarting, !waitingForReadiness else { return true }
        acceptsStarts = true
        prepareAudioSession()
        waitingForReadiness = true
        setStartDeadline(after: 6, message: "画中画未就绪：系统尚未允许启动或首帧未渲染")
        sourceMayBeReady()
        return true
    }

    func stop() {
        acceptsStarts = false
        setAutomatic(false)
        clearStartState()
        controller?.stopPictureInPicture()
        stopFeed()
        surface.reset()
    }

    /// 无声也要有播放类音频会话，画中画才能在离开 App 后保持。
    /// 类别已是 playback 时不重设、也不重复 setActive（避免切换 .moviePlayback 触发 AirPods 空间音频与路由抖动）。
    private func prepareAudioSession() {
        let session = AVAudioSession.sharedInstance()
        let alreadyPlayback = (session.category == .playback || session.category == .playAndRecord)
            && session.categoryOptions.contains(.mixWithOthers)
        if !alreadyPlayback {
            try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        }
        if !CPKeepAlive.shared.isPlaying {
            try? session.setActive(true)
        }
    }

    // MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

    /// 画中画窗内的播放/暂停按钮：暂停 = 停止喂数（画面冻结在最后一帧），恢复 = 继续实时流
    private var playbackPaused = false

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    setPlaying playing: Bool) {
        // 窗内播放/暂停按钮只控制本地画面展示状态，不再转发任何 CarPlay 按键
        playbackPaused = !playing
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        playbackPaused
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    skipByInterval skipInterval: CMTime,
                                    completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}

extension CPPictureInPicture: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        guard acceptsStarts else { return }
        waitingForReadiness = false
        awaitingSystemStart = false
        isStarting = true
        setStartDeadline(after: 4, message: "系统画中画 4 秒内没有启动")
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        clearStartState()
        guard acceptsStarts else {
            pictureInPictureController.stopPictureInPicture()
            return
        }
        onLog?("系统画中画已开启")
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        clearStartState()
        guard acceptsStarts else { return }
        onLog?("系统画中画启动失败：\(error.localizedDescription)")
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        clearStartState()
        guard acceptsStarts else { return }
        onStopped?()
    }
}
