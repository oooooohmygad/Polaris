import Foundation
import CoreMedia
import CoreVideo
import CoreImage
import ImageIO
import VideoToolbox

/// 视频转码器：任意来源（CarPlay 流）→ 解码 → 缩放 → 按仪表协商规格重编码
/// （默认 1024×480 @25fps / 2.5Mbps / H.264 Baseline，首帧强制 IDR；
/// 极核其他尺寸仪表经 setOutputSize 切换）。
final class CPVideoTranscoder {

    enum ScaleMode {
        case fit    // 完整画面，上下留黑边
        case crop   // 居中裁出横幅窗口填满仪表（竖屏导航信息区）
    }

    private var storedScaleMode: ScaleMode = .fit
    var scaleMode: ScaleMode {
        get {
            encodeLock.lock()
            defer { encodeLock.unlock() }
            return storedScaleMode
        }
        set {
            encodeLock.lock()
            storedScaleMode = newValue
            encodeLock.unlock()
        }
    }
    /// 解码失效时由上层请求系统重发关键帧（恢复闭环）。
    var onKeyframeNeeded: (() -> Void)?
    /// 新解码帧入库后的通知（解码线程调用）：画中画推帧用（display link 回后台会停摆）
    var onFrameAvailable: (() -> Void)?

    // 输出尺寸：默认极核 6.2 寸；媒体协商出其他仪表尺寸时由上层 setOutputSize 切换
    private(set) var width = 1024
    private(set) var height = 480
    /// 帧率/码率/编码档来自 CarPlay 设置（CPDisplayConfig），会话创建时读定
    private(set) var fps: Double = Double(CPDisplayConfig.zeehoFPS.rawValue)
    private(set) var bitrate: Int = CPDisplayConfig.zeehoEffectiveBitrate
    /// H.264 档位：Main 允许 CABAC，同码率文字更干净；Baseline 兼容老解码器
    private(set) var profileLevel: CFString = CPDisplayConfig.zeehoProfile == .main
        ? kVTProfileLevel_H264_Main_AutoLevel
        : kVTProfileLevel_H264_Baseline_AutoLevel

    /// 每次启动 CarPlay 前应用最新设置：编码器即刻废弃，新会话按新参数创建
    func configureCastSettings() {
        encodeLock.lock()
        fps = Double(CPDisplayConfig.zeehoFPS.rawValue)
        bitrate = CPDisplayConfig.zeehoEffectiveBitrate
        profileLevel = CPDisplayConfig.zeehoProfile == .main
            ? kVTProfileLevel_H264_Main_AutoLevel
            : kVTProfileLevel_H264_Baseline_AutoLevel
        // 只摘引用不持锁 Invalidate：VTCompressionSessionInvalidate 会同步等
        // 编码回调收尾，回调要 encodeLock——锁内调用必自锁（与 241 崩溃同款）
        let stale = encoder
        encoder = nil
        encoderParamSets = nil
        encodedResult = nil
        encodeTickets.cancel()
        encodeLock.broadcast()
        encodeLock.unlock()
        discardEncoder(stale)
        MirrorLogStore.append("投屏参数：\(Int(fps))fps · \(bitrate / 1_000_000)Mbps · \(CPDisplayConfig.zeehoProfile.title)")
    }

    /// 按目标协议（如小牛不同分辨率仪表）显式配置输出尺寸、帧率、码率与编码档位。
    func configureOutput(width newWidth: Int, height newHeight: Int,
                         fps newFPS: Double, bitrate newBitrate: Int, useBaseline: Bool) {
        encodeLock.lock()
        let nextProfile: CFString = useBaseline
            ? kVTProfileLevel_H264_Baseline_AutoLevel
            : kVTProfileLevel_H264_High_AutoLevel
        let clampedFPS = max(10.0, min(60.0, newFPS))
        let clampedBitrate = max(500_000, min(8_000_000, newBitrate))
        guard newWidth != width || newHeight != height
                || clampedFPS != fps || clampedBitrate != bitrate
                || profileLevel != nextProfile else {
            encodeLock.unlock()
            return
        }
        width = newWidth
        height = newHeight
        fps = clampedFPS
        bitrate = clampedBitrate
        profileLevel = nextProfile
        let stale = encoder
        encoder = nil
        encoderParamSets = nil
        encodedResult = nil
        encodeTickets.cancel()
        encodeLock.broadcast()
        encodeLock.unlock()
        discardEncoder(stale)
        MirrorLogStore.append("投屏输出参数切换为 \(newWidth)×\(newHeight) @\(Int(clampedFPS))fps · \(String(format: "%.1f", Double(clampedBitrate) / 1_000_000.0))Mbps · \(useBaseline ? "Baseline" : "High")")
    }

    /// 按协商结果切换输出尺寸（如极核其他尺寸仪表）。下一次编码前生效，
    /// 旧编码器即刻废弃，新会话按新尺寸创建。
    func setOutputSize(width newWidth: Int, height newHeight: Int) {
        encodeLock.lock()
        guard newWidth != width || newHeight != height else {
            encodeLock.unlock()
            return
        }
        width = newWidth
        height = newHeight
        let stale = encoder
        encoder = nil
        encoderParamSets = nil
        encodedResult = nil
        encodeTickets.cancel()
        encodeLock.broadcast()
        encodeLock.unlock()
        discardEncoder(stale)
        MirrorLogStore.append("投屏输出尺寸切换为 \(newWidth)×\(newHeight)")
    }

    /// Retire off the main thread after the actual in-flight encode call exits.
    /// Do not use a guessed delay, and never hold encodeLock during VT callbacks.
    private let encoderRetirementQueue = DispatchQueue(label: "cp.transcode.encoder.retire", qos: .userInitiated)

    private func discardEncoder(_ session: VTCompressionSession?) {
        guard let session else { return }
        encoderRetirementQueue.async { [self] in
            encodeSubmissionLock.lock()
            defer { encodeSubmissionLock.unlock() }
            // The callback's unretained self stays valid until all callbacks drain.
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
    }

    // 解码状态
    private let decodeQueue = DispatchQueue(label: "cp.transcode.decode")
    private var decoder: VTDecompressionSession?
    private var decoderFormat: CMVideoFormatDescription?
    private var vps: Data?
    private var sps: Data?
    private var pps: Data?
    private var formatDirty = false
    /// 优先硬解（又快又省电）；硬解会话创建/解码连续失败时自动降级软解。
    /// 之所以以前一律软解：锁屏/切后台硬解可能被系统回收后停摆——用失败降级兜住这个坑。
    private var preferHardwareDecode = true
    private var hardwareDecodeFailures = 0

    // 最新画面
    private let bufferLock = NSLock()
    private var latestBuffer: CVPixelBuffer?
    private var bufferFresh = false
    private var frameCounter = 0
    // Single-entry JPEG cache; never retain an unbounded history of decoded frames.
    // The browser output cadence stays unchanged, but repeated content avoids CI/JPEG work.
    private let jpegLock = NSLock()
    private var cachedJPEG: (key: DashboardPreviewJPEGIdentity, data: Data)?

    // 编码状态
    private let encodeLock = NSCondition()
    // A reconnect can overlap the previous feeder's final call. Only one submission
    // may own the callback mailbox and the mutable scaled slots at a time.
    private let encodeSubmissionLock = NSLock()
    private var encodeTickets = DashboardEncodeTickets()
    private var encoder: VTCompressionSession?
    private var encoderParamSets: [Data]?
    private var encodedResult: Result<Data, Error>?
    // 缩放走 GPU：软渲染下每帧整幅 CI 缩放会吃掉几十毫秒，直接导致录屏掉帧发卡。
    // Swift static initialization is synchronized; decoder, preview and encoder
    // share a thread-safe CIContext instead of racing the instance lazy initializer.
    private var compositor: CIContext { PolarisProjectionRenderResources.compositor }
    private var codecRecovery = CodecCooldownRecovery()
    // Separate bounded pools for instrument encoding and PiP composition.
    // Core Video reuses a buffer only after its previous consumer releases it.
    private let scaledPool = PolarisRenderBufferPool()
    private let overlayPool = PolarisRenderBufferPool()

    // MARK: - 输入：CarPlay Annex-B 访问单元

    // 解码背压（gateClosed/dropUntilKey）：
    // 串行解码队列积压超阈值后只放行关键帧作重新同步锚点，其余丢弃。
    // 没有这道闸，解码跟不上时（硬解被锁屏回收/软解偏慢）队列每秒堆积
    // 数 MB 压缩帧，几分钟内内存超限被系统直接杀——正是「投屏一会闪退且
    // 无崩溃日志」的元凶（Jetsam 不进崩溃报告）。正常追得上时零丢帧。
    private let backlogLock = NSLock()
    private var decodeBacklog = DashboardDecodeBacklog(limit: 45)

    func appendAnnexB(_ accessUnit: Data, codec: CPVideoCodec = .h264) {
        backlogLock.lock()
        defer { backlogLock.unlock() }
        guard let generation = decodeBacklog.admit(isKeyframe: {
            let units = (try? CPAnnexB.units(in: accessUnit)) ?? []
            return units.contains { codec.isRandomAccess($0) }
        }) else { return }
        // Enqueue under the same lock as reset so new-generation work cannot
        // overtake decoder teardown.
        decodeQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.backlogLock.lock()
                self.decodeBacklog.finish()
                self.backlogLock.unlock()
            }
            guard self.isDecodeGenerationCurrent(generation) else { return }
            autoreleasepool {
                self.decodeAnnexB(accessUnit, codec: codec, generation: generation)
            }
        }
    }

    private func isDecodeGenerationCurrent(_ generation: UInt) -> Bool {
        backlogLock.lock()
        defer { backlogLock.unlock() }
        return decodeBacklog.accepts(generation)
    }

    // MARK: - 输出：拉帧时同步重编码

    /// 编码最新画面；首帧（或强制）带 IDR。返回 Annex-B 访问单元。
    /// 输出回调异步到达：通过条件变量等待回调，保留原有约 200ms 的等待上限。
    func encodeLatest(forceKeyframe: Bool) -> Data? {
        guard encodeSubmissionLock.try() else { return nil }
        defer { encodeSubmissionLock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        guard codecRecovery.canRebuild(at: now) else { return nil }
        bufferLock.lock()
        let image = latestBuffer
        bufferLock.unlock()
        guard let image else { return nil }

        // ensureEncoder 需在锁内；EncodeFrame/CompleteFrames 可能在当前线程同步触发
        // handleEncoded 回调（回调本身要 encodeLock），所以必须在锁外调用，
        // 否则自锁挂死喂帧线程，进而让 stop() 等锁触发看门狗。
        encodeLock.lock()
        let session: VTCompressionSession
        let force: Bool
        let ticket: UInt
        let targetWidth: Int
        let targetHeight: Int
        let targetFPS: Double
        let targetScaleMode: ScaleMode
        do {
            session = try ensureEncoder()
            targetWidth = width
            targetHeight = height
            targetFPS = fps
            targetScaleMode = storedScaleMode
            force = forceKeyframe || encoderParamSets == nil
            encodedResult = nil
            ticket = encodeTickets.begin()
        } catch {
            encodeLock.unlock()
            invalidateEncoder()
            codecRecovery.recordFailure(at: ProcessInfo.processInfo.systemUptime)
            MirrorLogStore.append("重编码失败：\(error.localizedDescription)")
            return nil
        }
        encodeLock.unlock()
        defer {
            encodeLock.lock()
            if encodeTickets.accepts(ticket) {
                encodeTickets.cancel()
                encodedResult = nil
            }
            encodeLock.unlock()
        }

        let scaled: CVPixelBuffer
        do {
            scaled = try fittedBuffer(image, width: targetWidth, height: targetHeight,
                                      scaleMode: targetScaleMode)
        } catch {
            return nil
        }
        encodeLock.lock()
        let stillCurrent = encodeTickets.accepts(ticket)
        encodeLock.unlock()
        guard stillCurrent else { return nil }
        let presentation = CMTime(seconds: now, preferredTimescale: 1_000)
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: scaled,
            presentationTimeStamp: presentation,
            duration: CMTime(value: 1, timescale: CMTimeScale(targetFPS)),
            frameProperties: force
                ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
                : nil,
            // Opaque integer only; VideoToolbox returns it unchanged. Never dereference.
            sourceFrameRefcon: UnsafeMutableRawPointer(bitPattern: ticket),
            infoFlagsOut: nil)
        guard status == noErr else {
            codecRecovery.recordFailure(at: ProcessInfo.processInfo.systemUptime)
            // 锁屏/后台期间系统常回收硬件 VTCompressionSession（kVTInvalidSessionErr = -12903）；
            // 必须立即销毁失效编码器，否则重连后复用到死 session 会一直黑屏死循环。
            invalidateEncoder()
            return nil
        }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: presentation)

        // Callback or invalidation wakes the waiter. NSCondition releases its lock
        // while waiting; synchronous callbacks already delivered are also handled.
        let deadline = Date().addingTimeInterval(0.2)
        encodeLock.lock()
        while encodeTickets.accepts(ticket), encodedResult == nil {
            if !encodeLock.wait(until: deadline) { break }
        }
        let result = encodeTickets.accepts(ticket) ? encodedResult : nil
        encodeLock.unlock()
        switch result {
        case .success(let data): return data
        case .failure:
            codecRecovery.recordFailure(at: ProcessInfo.processInfo.systemUptime)
            invalidateEncoder()
            return nil
        case nil: return nil
        }
    }

    /// 是否已有可供重编码的解码帧。喂帧循环在首帧到达前不要消耗仪表的 0x72 拉帧请求。
    var hasDecodedFrame: Bool {
        bufferLock.lock()
        defer { bufferLock.unlock() }
        return latestBuffer != nil
    }

    /// 预览用：取最新解码帧（buffer 与递增帧号；帧号用于预览层去重）。
    /// 若开启 BMS 叠画，返回合成后的缓冲副本（画中画也能看到）。
    func snapshotForDisplay() -> (buffer: CVPixelBuffer, frame: Int)? {
        bufferLock.lock()
        let source = latestBuffer
        let frame = frameCounter
        bufferLock.unlock()
        guard let source else { return nil }
        if let composed = bufferWithBurnIn(source) {
            return (composed, frame)
        }
        return (source, frame)
    }

    /// 可操作预览窗口用：最新解码帧转 JPEG（内嵌预览页的 MJPEG 流）。
    func jpegLatest(quality: CGFloat = 0.6) -> Data? {
        // Serialize the optional browser JPEG path only, not the decoder or instrument encoder.
        jpegLock.lock()
        defer { jpegLock.unlock() }
        bufferLock.lock()
        let image = latestBuffer
        let frame = frameCounter
        bufferLock.unlock()
        guard let image else {
            cachedJPEG = nil
            return nil
        }
        let overlay = BMSOverlayBurnIn.shared.currentSnapshot()
        let key = DashboardPreviewJPEGIdentity(frame: frame, overlayRevision: overlay?.revision,
                                               quality: Double(quality))
        if let cachedJPEG, cachedJPEG.key == key { return cachedJPEG.data }
        var ciImage = CIImage(cvPixelBuffer: image)
        ciImage = Self.burnIn(ciImage,
                              snapshot: overlay,
                              canvasWidth: ciImage.extent.width,
                              canvasHeight: ciImage.extent.height)
        let extent = ciImage.extent.integral
        guard let cgImage = compositor.createCGImage(ciImage, from: extent) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, cgImage,
                                   [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let data = output as Data
        cachedJPEG = (key, data)
        return data
    }

    /// BMS 叠画烧进像素缓冲（没有叠画时返回 nil，调用方用原缓冲）。
    /// Core Video 池复用已释放的缓冲，避免覆盖其他消费者仍持有的画面。
    private func bufferWithBurnIn(_ image: CVPixelBuffer) -> CVPixelBuffer? {
        let snap = BMSOverlayBurnIn.shared.currentSnapshot()
        guard snap != nil else { return nil }
        let w = CVPixelBufferGetWidth(image)
        let h = CVPixelBufferGetHeight(image)
        guard let buffer = try? overlayPool.acquire(width: w, height: h) else { return nil }
        var composed = CIImage(cvPixelBuffer: image)
        composed = Self.burnIn(composed, snapshot: snap,
                               canvasWidth: CGFloat(w), canvasHeight: CGFloat(h))
        compositor.render(
            composed,
            to: buffer,
            bounds: CGRect(x: 0, y: 0, width: w, height: h),
            colorSpace: PolarisProjectionRenderResources.colorSpace)
        return buffer
    }

    func invalidate() {
        backlogLock.lock()
        enqueueDecodeResetLocked()
        backlogLock.unlock()
        invalidateEncoder()
    }

    /// Caller holds backlogLock. Retire callbacks immediately and put teardown
    /// before every newly admitted generation in the serial queue.
    private func enqueueDecodeResetLocked() {
        decodeBacklog.reset()
        bufferLock.lock()
        latestBuffer = nil
        bufferFresh = false
        bufferLock.unlock()
        decodeQueue.async { [weak self] in
            guard let self else { return }
            if let decoder = self.decoder { VTDecompressionSessionInvalidate(decoder) }
            self.decoder = nil
            self.decoderFormat = nil
            self.vps = nil
            self.sps = nil
            self.pps = nil
            self.inputCodec = .h264
            self.formatDirty = true
            // Never acquire the JPEG lock while holding bufferLock.
            self.jpegLock.lock()
            self.cachedJPEG = nil
            self.jpegLock.unlock()
            self.scaledPool.reset()
            self.overlayPool.reset()
        }
    }

    // MARK: - 解码

    /// 当前解码编码（CarPlay 可能给 H.264 或 H.265；输出给极核始终重编码为 H.264）
    private var inputCodec: CPVideoCodec = .h264

    private func decodeAnnexB(_ accessUnit: Data, codec: CPVideoCodec, generation: UInt) {
        if codec != inputCodec {
            inputCodec = codec
            vps = nil; sps = nil; pps = nil
            formatDirty = true
            if let old = decoder { VTDecompressionSessionInvalidate(old); decoder = nil }
            MirrorLogStore.append("转码器输入编码切换为 \(codec.displayName)")
        }
        guard let units = try? CPAnnexB.units(in: accessUnit) else { return }
        var picture: [Data] = []
        for unit in units {
            switch codecRole(unit, codec: codec) {
            case .vps: if vps != unit { vps = unit; formatDirty = true }
            case .sps: if sps != unit { sps = unit; formatDirty = true }
            case .pps: if pps != unit { pps = unit; formatDirty = true }
            case nil: picture.append(unit)
            }
        }
        // H.265 需要 VPS+SPS+PPS；H.264 只要 SPS+PPS
        let paramsReady = sps != nil && pps != nil && (codec == .h264 || vps != nil)
        guard !picture.isEmpty, paramsReady else { return }
        if decoder == nil || formatDirty {
            guard buildDecoder(codec: codec) else { return }
        }
        guard let decoder, let format = decoderFormat else { return }
        // Annex-B → AVCC/HVCC（4 字节长度前缀）打包为 CMSampleBuffer
        var avcc = Data()
        for unit in picture {
            avcc.putBE32(UInt32(unit.count))
            avcc.append(unit)
        }
        var blockBuffer: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count,
            blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: avcc.count, flags: 0, blockBufferOut: &blockBuffer)
        guard createStatus == kCMBlockBufferNoErr, let blockBuffer else { return }
        let fillStatus = avcc.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!, blockBuffer: blockBuffer,
                                          offsetIntoDestination: 0, dataLength: avcc.count)
        }
        guard fillStatus == kCMBlockBufferNoErr else { return }
        var sampleBuffer: CMSampleBuffer?
        var sampleSize = avcc.count
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(fps)),
            presentationTimeStamp: CMTime(seconds: ProcessInfo.processInfo.systemUptime,
                                          preferredTimescale: 1_000),
            decodeTimeStamp: .invalid)
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault,
                                        dataBuffer: blockBuffer,
                                        formatDescription: format,
                                        sampleCount: 1,
                                        sampleTimingEntryCount: 1,
                                        sampleTimingArray: &timing,
                                        sampleSizeEntryCount: 1,
                                        sampleSizeArray: &sampleSize,
                                        sampleBufferOut: &sampleBuffer) == noErr,
              let sample = sampleBuffer else { return }
        guard isDecodeGenerationCurrent(generation) else { return }
        decode(sampleBuffer: sample, format: format, generation: generation)
    }

    private enum CodecRole { case vps, sps, pps }

    private func codecRole(_ unit: Data, codec: CPVideoCodec) -> CodecRole? {
        switch codec.parameterSet(unit) {
        case .vps: return .vps
        case .sps: return .sps
        case .pps: return .pps
        case nil: return nil
        }
    }

    private func buildDecoder(codec: CPVideoCodec) -> Bool {
        formatDirty = false
        guard let sps, let pps else { return false }
        if codec == .h265, vps == nil { return false }
        if let old = decoder { VTDecompressionSessionInvalidate(old); self.decoder = nil }
        var format: CMVideoFormatDescription?
        var sets: [UnsafePointer<UInt8>] = []
        var sizes: [Int] = []
        let payloads: [Data] = codec == .h265 ? [vps!, sps, pps] : [sps, pps]
        for payload in payloads {
            let length = payload.count
            let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: length)
            payload.copyBytes(to: pointer, count: length)
            sets.append(UnsafePointer(pointer))
            sizes.append(length)
        }
        let status: OSStatus
        if codec == .h265 {
            status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: sets.count,
                parameterSetPointers: &sets,
                parameterSetSizes: &sizes,
                nalUnitHeaderLength: 4,
                extensions: nil,
                formatDescriptionOut: &format)
        } else {
            status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: sets.count,
                parameterSetPointers: &sets,
                parameterSetSizes: &sizes,
                nalUnitHeaderLength: 4,
                formatDescriptionOut: &format)
        }
        for pointer in sets { UnsafeMutablePointer(mutating: pointer).deallocate() }
        guard status == noErr, let format else {
            MirrorLogStore.append("构建 \(codec.displayName) 解码描述失败（\(status)）")
            return false
        }
        decoderFormat = format
        // 解码输出经逐帧 completionHandler 回来，会话不挂全局回调。
        // 像素格式用 420v（编码器输入也是 420v），省掉 BGRA 互转。
        let attributes = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary

        func makeSession(enableHardware: Bool) -> (OSStatus, VTDecompressionSession?) {
            var session: VTDecompressionSession?
            let spec = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder:
                            enableHardware] as CFDictionary
            let status = VTDecompressionSessionCreate(
                allocator: kCFAllocatorDefault,
                formatDescription: format,
                decoderSpecification: spec,
                imageBufferAttributes: attributes,
                decompressionSessionOut: &session)
            return (status, session)
        }

        var (decodeStatus, session) = makeSession(enableHardware: preferHardwareDecode)
        if decodeStatus != noErr, preferHardwareDecode {
            preferHardwareDecode = false
            (decodeStatus, session) = makeSession(enableHardware: false)
            MirrorLogStore.append("硬解会话创建失败（\(decodeStatus)），改用软解")
        }
        guard decodeStatus == noErr, let session else {
            MirrorLogStore.append("创建解码会话失败（\(decodeStatus)）")
            return false
        }
        self.decoder = session
        return true
    }

    private func decode(sampleBuffer: CMSampleBuffer, format: CMVideoFormatDescription, generation: UInt) {
        guard let decoder = self.decoder else { return }
        // kVTDecodeFrame_EnableAsynchronousDecompression = 1 << 0
        let infoFlags = VTDecodeFrameFlags(rawValue: 1 << 0)
        var flagsOut = VTDecodeInfoFlags()
        let status = VTDecompressionSessionDecodeFrame(
            decoder,
            sampleBuffer: sampleBuffer,
            flags: infoFlags,
            infoFlagsOut: &flagsOut,
            completionHandler: { [weak self] status, _, imageBuffer, _, _, _ in
                guard let self else { return }
                guard status == noErr, let imageBuffer else {
                    self.handleDecodeFailure(status, generation: generation)
                    return
                }
                self.store(imageBuffer: imageBuffer, generation: generation)
            })
        if status != noErr {
            handleDecodeFailure(status, generation: generation)
        }
    }

    private func handleDecodeFailure(_ status: OSStatus, generation: UInt) {
        let now = ProcessInfo.processInfo.systemUptime
        backlogLock.lock()
        guard decodeBacklog.accepts(generation), codecRecovery.canRebuild(at: now) else {
            backlogLock.unlock()
            return
        }
        let shouldLogFailure = codecRecovery.recordFailure(at: now)
        // 硬解连续失败（锁屏/切后台被回收的典型表现）就永久降到软解，避免反复黑屏
        hardwareDecodeFailures += 1
        if preferHardwareDecode, hardwareDecodeFailures >= 3 {
            preferHardwareDecode = false
            MirrorLogStore.append("硬解连续失败，降级软解")
        }
        enqueueDecodeResetLocked()
        backlogLock.unlock()
        if shouldLogFailure {
            MirrorLogStore.append("解码失败（\(status)），进入 0.5s 冷却并等待关键帧重建")
        }
        invalidateEncoder()
        onKeyframeNeeded?()
    }

    private func store(imageBuffer: CVBuffer, generation: UInt) {
        // Retiring a generation and publishing its last frame are mutually exclusive.
        backlogLock.lock()
        guard decodeBacklog.accepts(generation) else {
            backlogLock.unlock()
            return
        }
        codecRecovery.markRecovered()
        bufferLock.lock()
        latestBuffer = imageBuffer as CVPixelBuffer
        bufferFresh = true
        frameCounter &+= 1
        bufferLock.unlock()
        backlogLock.unlock()
        onFrameAvailable?()
    }

    // MARK: - 缩放

    private func fittedBuffer(_ image: CVPixelBuffer, width: Int, height: Int,
                              scaleMode: ScaleMode) throws -> CVPixelBuffer {
        let sourceWidth = CVPixelBufferGetWidth(image)
        let sourceHeight = CVPixelBufferGetHeight(image)
        let snap = BMSOverlayBurnIn.shared.currentSnapshot()
        let speedSnap = SpeedOverlayBurnIn.shared.currentSnapshot()
        // 尺寸已匹配且无叠画：直接复用原缓冲，避免多余 GPU 拷贝
        if sourceWidth == width, sourceHeight == height, snap == nil, speedSnap == nil {
            return image
        }
        let buffer = try scaledPool.acquire(width: width, height: height)
        let source = CIImage(cvPixelBuffer: image)
        let transformed: CIImage
        if sourceWidth == width, sourceHeight == height {
            transformed = source
        } else {
            switch scaleMode {
            case .fit:
                let scale = min(CGFloat(width) / source.extent.width,
                                CGFloat(height) / source.extent.height)
                let scaled = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                transformed = scaled.transformed(by: CGAffineTransform(
                    translationX: (CGFloat(width) - scaled.extent.width) / 2,
                    y: (CGFloat(height) - scaled.extent.height) / 2))
            case .crop:
                // 居中裁出与仪表同比例的横幅窗口再缩放（竖屏导航信息区）。
                // 窗口偏上（0.65 而非 0.5 居中）：CarPlay 源画面底部是 dock/地图品牌
                // 白条区，居中裁会把白条放大成投屏画面底部的「空白」，偏上跳过它。
                let targetRatio = CGFloat(width) / CGFloat(height)
                let cropHeight = min(CGFloat(sourceHeight), CGFloat(sourceWidth) / targetRatio)
                let cropWidth = cropHeight * targetRatio
                let originX = (source.extent.width - cropWidth) / 2
                let originY = (source.extent.height - cropHeight) * 0.65
                let cropped = source.cropped(to: CGRect(x: originX, y: originY,
                                                        width: cropWidth, height: cropHeight))
                let scale = CGFloat(width) / cropWidth
                transformed = cropped.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
        }
        // 画面先落在黑底上，再统一烧进 BMS 叠画
        var composed = transformed.composited(over: PolarisProjectionRenderResources.blackCanvas)
        composed = Self.burnIn(composed, snapshot: snap,
                               canvasWidth: CGFloat(width), canvasHeight: CGFloat(height))
        compositor.render(composed,
                          to: buffer,
                          bounds: CGRect(x: 0, y: 0, width: width, height: height),
                          colorSpace: PolarisProjectionRenderResources.colorSpace)
        return buffer
    }

    /// 统一烧入管线（仪表投屏 / 画中画 / 网页预览共用）：BMS 卡片 + 速度浮窗。
    static func burnIn(_ base: CIImage,
                       snapshot: BMSOverlayBurnIn.Snapshot?,
                       canvasWidth: CGFloat, canvasHeight: CGFloat) -> CIImage {
        var composed = base
        if let snapshot {
            composed = BMSOverlayBurnIn.composite(base: composed, canvasWidth: canvasWidth,
                                                  canvasHeight: canvasHeight, snapshot: snapshot)
        }
        return SpeedOverlayBurnIn.composite(base: composed, canvasWidth: canvasWidth, canvasHeight: canvasHeight)
    }

    // MARK: - 编码

    private func ensureEncoder() throws -> VTCompressionSession {
        if let encoder { return encoder }
        var session: VTCompressionSession?
        let refcon = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        let callback: VTCompressionOutputCallback = { refCon, sourceFrameRefCon, status, flags, sampleBuffer in
            guard let refCon, let sourceFrameRefCon else { return }
            Unmanaged<CPVideoTranscoder>.fromOpaque(refCon).takeUnretainedValue()
                .handleEncoded(ticket: UInt(bitPattern: sourceFrameRefCon), status: status,
                               sampleBuffer: sampleBuffer, flags: flags)
        }
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            // 硬件加速编码器由系统按 RealTime 属性自动选择（规格常量在扩展内 17.4 才可用）
            encoderSpecification: nil,
            imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: callback,
            refcon: refcon,
            compressionSessionOut: &session)
        guard status == noErr, let session else {
            throw CPError.malformed("创建编码会话失败（\(status)）")
        }
        // 压缩属性须在创建后通过 VTSessionSetProperties 设置
        // DataRateLimits：1 秒窗口 1.5 倍码率上限，
        // 防止 RealTime 下编码器把瞬时码率压扁导致画面发糊
        let byteLimit = max(1, bitrate * 3 / 2 / 8)
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_ProfileLevel: profileLevel,
            kVTCompressionPropertyKey_AverageBitRate: bitrate,
            kVTCompressionPropertyKey_ExpectedFrameRate: fps,
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            // 质量优先：不牺牲画质换编码速度（仪表帧率低，压力可控）
            kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality: false,
            kVTCompressionPropertyKey_MaxFrameDelayCount: 0,
            // 每秒一个 IDR：仪表/浏览器中途接入或丢帧后可快速重新同步。
            kVTCompressionPropertyKey_MaxKeyFrameInterval: Int32(fps),
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 1,
            kVTCompressionPropertyKey_DataRateLimits: [byteLimit, 1] as CFArray,
        ]
        guard VTSessionSetProperties(session, propertyDictionary: properties as CFDictionary) == noErr,
              VTCompressionSessionPrepareToEncodeFrames(session) == noErr else {
            VTCompressionSessionInvalidate(session)
            throw CPError.malformed("编码会话配置失败")
        }
        encoder = session
        encoderParamSets = nil
        return session
    }

    private func invalidateEncoder() {
        // 不能在主线程同步等 encodeLock：喂帧线程可能正持锁做
        // VTCompressionSessionEncodeFrame，VideoToolbox 同步回调会让主线程卡死，
        // 触发 iOS scene-update 看门狗（0x8BADF00D）。
        // 只清引用，实际 Invalidate 异步执行。
        encodeLock.lock()
        let session = encoder
        encoder = nil
        encoderParamSets = nil
        encodedResult = nil
        encodeTickets.cancel()
        encodeLock.broadcast()
        encodeLock.unlock()
        discardEncoder(session)
    }

    private func handleEncoded(ticket: UInt, status: OSStatus, sampleBuffer: CMSampleBuffer?, flags: VTEncodeInfoFlags) {
        encodeLock.lock()
        defer { encodeLock.unlock() }
        guard encodeTickets.accepts(ticket), encodedResult == nil else { return }
        defer { encodeLock.broadcast() }
        guard status == noErr, let sampleBuffer else {
            encodedResult = .failure(CPError.malformed("编码回调无有效帧（\(status)）"))
            return
        }
        do {
            let data = try Self.annexB(fromEncoded: sampleBuffer, cachedParamSets: &encoderParamSets)
            encodedResult = .success(data)
        } catch {
            encodedResult = .failure(error)
        }
    }

    /// 编码输出 → Annex-B 访问单元（IDR 前置 SPS/PPS）。
    private static func annexB(fromEncoded sampleBuffer: CMSampleBuffer,
                               cachedParamSets: inout [Data]?) throws -> Data {
        guard let format = CMSampleBufferGetFormatDescription(sampleBuffer) else {
            throw CPError.malformed("编码输出缺格式描述")
        }
        let isKeyframe: Bool
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first {
            isKeyframe = (first[kCMSampleAttachmentKey_DependsOnOthers] as? Bool) == false
        } else {
            isKeyframe = false
        }
        var output = Data()
        if isKeyframe {
            // 从编码器格式描述取 SPS/PPS（数量可能随会话变化）
            var sets: [Data] = []
            var index: Int = 0
            while true {
                var size = 0
                var headerLength: Int32 = 0
                var pointer: UnsafePointer<UInt8>?
                guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: index,
                    parameterSetPointerOut: &pointer,
                    parameterSetSizeOut: &size,
                    parameterSetCountOut: nil,
                    nalUnitHeaderLengthOut: &headerLength) == noErr,
                    let pointer, size > 0 else { break }
                sets.append(Data(bytes: pointer, count: size))
                index += 1
            }
            if sets.count >= 2 { cachedParamSets = sets }
            for set in cachedParamSets ?? sets {
                output.append(contentsOf: [0, 0, 0, 1])
                output.append(set)
            }
        }
        // 载荷：AVCC → Annex-B
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else {
            throw CPError.malformed("编码输出缺数据块")
        }
        let total = CMBlockBufferGetDataLength(block)
        var bytes = Data(count: total)
        let copied = bytes.withUnsafeMutableBytes { pointer in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: total,
                                       destination: pointer.baseAddress!)
        }
        guard copied == kCMBlockBufferNoErr else { throw CPError.malformed("编码输出读取失败") }
        var offset = 0
        while offset + 4 <= total {
            let length = Int(bytes.be32(offset))
            offset += 4
            guard length > 0, offset + length <= total else { throw CPError.malformed("编码 NAL 长度") }
            output.append(contentsOf: [0, 0, 0, 1])
            output.append(bytes.dropFirst(offset).prefix(length))
            offset += length
        }
        return output
    }
}
