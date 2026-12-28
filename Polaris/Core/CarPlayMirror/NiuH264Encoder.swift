import Foundation
#if canImport(VideoToolbox) && canImport(CoreVideo) && canImport(CoreMedia)
import CoreMedia
import CoreVideo
import VideoToolbox

/// 面向小牛 TCP 11119 的低延迟 H.264 Annex-B 编码器（供 Tab 3 原生仪表主题直推使用）。
///
/// 配置对齐实测要求：
/// - 无 B 帧（`AllowFrameReordering = false`）
/// - 实时编码（`RealTime = true`）
/// - GOP = 2s，IDR 关键帧自动前置 SPS/PPS
/// - 自动用 `VTPixelTransferSession` 缩放到目标仪表分辨率（如 800×480 / 800×260 / 800×336 / 480×192）
final class NiuH264Encoder: @unchecked Sendable {
    private let width: Int
    private let height: Int
    private let fps: Int
    private let bitrate: Int
    private let useBaseline: Bool
    private let onFrame: @Sendable (Data, Bool) -> Void
    private let onLog: (@Sendable (String) -> Void)?

    private let lock = NSLock()
    private var session: VTCompressionSession?
    private var transferSession: VTPixelTransferSession?
    private var pool: CVPixelBufferPool?
    private var frameIndex: Int64 = 0
    private var forceNextKeyframe = true
    private var lastKeyframeUptime: TimeInterval = -.infinity
    private var lastRebuildUptime: TimeInterval = -.infinity
    private var lastErrorLogUptime: TimeInterval = -.infinity
    private var rebuilding = false
    private var invalidated = false

    init(
        width: Int,
        height: Int,
        fps: Int = 30,
        bitrate: Int = 3_000_000,
        useBaseline: Bool = false,
        onLog: (@Sendable (String) -> Void)? = nil,
        onFrame: @escaping @Sendable (Data, Bool) -> Void
    ) {
        self.width = max(16, (width + 1) & ~1)
        self.height = max(16, (height + 1) & ~1)
        self.fps = max(10, min(60, fps))
        self.bitrate = max(500_000, min(8_000_000, bitrate))
        self.useBaseline = useBaseline
        self.onLog = onLog
        self.onFrame = onFrame
        setupSessions()
    }

    deinit {
        invalidate()
    }

    func requestKeyframe() {
        lock.withLock { forceNextKeyframe = true }
    }

    func encode(_ input: CVPixelBuffer) {
        lock.lock()
        guard !invalidated else {
            lock.unlock()
            return
        }
        guard let session else {
            let shouldRebuild = !rebuilding && (ProcessInfo.processInfo.systemUptime - lastRebuildUptime >= 0.5)
            lock.unlock()
            if shouldRebuild { rebuildEncoder(reason: "会话为空") }
            return
        }
        let targetBuffer: CVPixelBuffer
        if CVPixelBufferGetWidth(input) == width && CVPixelBufferGetHeight(input) == height {
            targetBuffer = input
        } else if let scaled = scale(input) {
            targetBuffer = scaled
        } else {
            let now = ProcessInfo.processInfo.systemUptime
            let shouldLog = now - lastErrorLogUptime >= 3.0
            if shouldLog { lastErrorLogUptime = now }
            lock.unlock()
            if shouldLog { onLog?("小牛编码缩放失败，等待下一帧重试") }
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let shouldForce = forceNextKeyframe || (now - lastKeyframeUptime >= 2.0)
        if shouldForce {
            forceNextKeyframe = false
            lastKeyframeUptime = now
        }
        let pts = CMTime(value: frameIndex, timescale: CMTimeScale(fps))
        frameIndex += 1
        let frameProps: CFDictionary? = shouldForce
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
            : nil
        lock.unlock()

        let rc = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: targetBuffer,
            presentationTimeStamp: pts,
            duration: CMTime(value: 1, timescale: CMTimeScale(fps)),
            frameProperties: frameProps,
            sourceFrameRefcon: nil,
            infoFlagsOut: nil
        )
        if rc != noErr {
            handleEncodeError(status: rc, phase: "EncodeFrame")
        }
    }

    private func handleEncodeError(status: OSStatus, phase: String) {
        let now = ProcessInfo.processInfo.systemUptime
        let (shouldLog, shouldRebuild) = lock.withLock { () -> (Bool, Bool) in
            guard !invalidated else { return (false, false) }
            let log = now - lastErrorLogUptime >= 2.0
            if log { lastErrorLogUptime = now }
            let rebuild = !rebuilding && (now - lastRebuildUptime >= 0.5)
            return (log, rebuild)
        }
        if shouldLog {
            onLog?("小牛 H.264 编码异常（\(phase) status=\(status)），正在自动重建编码器并补发关键帧")
        }
        if shouldRebuild {
            rebuildEncoder(reason: "\(phase) status=\(status)")
        }
    }

    private func rebuildEncoder(reason: String) {
        let oldSession = lock.withLock { () -> VTCompressionSession? in
            guard !invalidated, !rebuilding else { return nil }
            rebuilding = true
            lastRebuildUptime = ProcessInfo.processInfo.systemUptime
            let stale = session
            session = nil
            return stale
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if let oldSession {
                VTCompressionSessionInvalidate(oldSession)
            }
            guard let self else { return }
            let stillActive = self.lock.withLock { !self.invalidated }
            guard stillActive else { return }
            let created = self.createCompressionSession()
            self.lock.withLock {
                if !self.invalidated {
                    self.session = created
                    self.forceNextKeyframe = true
                    self.lastKeyframeUptime = -.infinity
                }
                self.rebuilding = false
            }
            if created != nil {
                self.onLog?("小牛 H.264 编码器已自动重建（原因：\(reason)）")
            }
        }
    }

    func invalidate() {
        lock.lock()
        guard !invalidated else {
            lock.unlock()
            return
        }
        invalidated = true
        let s = session
        let t = transferSession
        session = nil
        transferSession = nil
        pool = nil
        lock.unlock()

        if let s {
            VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(s)
        }
        if let t {
            VTPixelTransferSessionInvalidate(t)
        }
    }

    private func setupSessions() {
        let created = createCompressionSession()

        var transfer: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &transfer)
        if let transfer {
            VTSessionSetProperty(
                transfer,
                key: kVTPixelTransferPropertyKey_ScalingMode,
                value: kVTScalingMode_Letterbox
            )
        }

        var createdPool: CVPixelBufferPool?
        let poolAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, poolAttrs as CFDictionary, &createdPool)

        lock.withLock {
            session = created
            transferSession = transfer
            pool = createdPool
        }
    }

    private func createCompressionSession() -> VTCompressionSession? {
        var created: VTCompressionSession?
        let callback: VTCompressionOutputCallback = { outputRefcon, _, status, _, sampleBuffer in
            guard let outputRefcon else { return }
            let encoder = Unmanaged<NiuH264Encoder>.fromOpaque(outputRefcon).takeUnretainedValue()
            guard status == noErr,
                  let sampleBuffer,
                  CMSampleBufferDataIsReady(sampleBuffer) else {
                encoder.handleEncodeError(status: status, phase: "Callback")
                return
            }
            encoder.handleEncodedSample(sampleBuffer)
        }

        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: callback,
            refcon: Unmanaged.passUnretained(self).toOpaque(),
            compressionSessionOut: &created
        )
        guard status == noErr, let created else {
            onLog?("小牛 H.264 编码会话创建失败（status=\(status)）")
            return nil
        }

        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(
            created,
            key: kVTCompressionPropertyKey_ProfileLevel,
            value: useBaseline ? kVTProfileLevel_H264_Baseline_AutoLevel : kVTProfileLevel_H264_High_AutoLevel
        )
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        let byteLimit = max(1, bitrate * 3 / 2 / 8)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_DataRateLimits, value: [byteLimit, 1] as CFArray)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: 0 as CFNumber)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: (fps * 2) as CFNumber)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 2.0 as CFNumber)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue)
        VTCompressionSessionPrepareToEncodeFrames(created)
        return created
    }

    private func scale(_ input: CVPixelBuffer) -> CVPixelBuffer? {
        guard let transferSession, let pool else { return nil }
        var dst: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &dst) == kCVReturnSuccess,
              let out = dst else { return nil }
        let rc = VTPixelTransferSessionTransferImage(transferSession, from: input, to: out)
        return rc == noErr ? out : nil
    }

    private func handleEncodedSample(_ sampleBuffer: CMSampleBuffer) {
        let isKeyframe: Bool = {
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
                  let first = attachments.first else { return true }
            let notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
            return !notSync
        }()

        var output = Data()
        let startCode = Data([0x00, 0x00, 0x00, 0x01])

        if isKeyframe, let format = CMSampleBufferGetFormatDescription(sampleBuffer) {
            var paramCount = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                format, parameterSetIndex: 0,
                parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                parameterSetCountOut: &paramCount, nalUnitHeaderLengthOut: nil
            )
            for idx in 0..<paramCount {
                var ptr: UnsafePointer<UInt8>?
                var size = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: idx,
                    parameterSetPointerOut: &ptr, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
                ) == noErr, let ptr, size > 0 {
                    output.append(startCode)
                    output.append(ptr, count: size)
                }
            }
        }

        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var totalLength = 0
        var dataPtr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(
            block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLength, dataPointerOut: &dataPtr
        ) == kCMBlockBufferNoErr, let dataPtr, totalLength > 4 else { return }

        var offset = 0
        while offset + 4 <= totalLength {
            var nalLengthBE: UInt32 = 0
            memcpy(&nalLengthBE, dataPtr.advanced(by: offset), 4)
            let nalLength = Int(CFSwapInt32BigToHost(nalLengthBE))
            offset += 4
            guard nalLength > 0, offset + nalLength <= totalLength else { break }
            let raw = UnsafeRawPointer(dataPtr.advanced(by: offset)).assumingMemoryBound(to: UInt8.self)
            output.append(startCode)
            output.append(raw, count: nalLength)
            offset += nalLength
        }

        guard !output.isEmpty else { return }
        onFrame(output, isKeyframe)
    }
}
#endif
