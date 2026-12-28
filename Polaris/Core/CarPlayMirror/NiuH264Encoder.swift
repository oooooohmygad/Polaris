import Foundation
#if canImport(VideoToolbox) && canImport(CoreVideo) && canImport(CoreMedia)
import CoreMedia
import CoreVideo
import VideoToolbox

/// 面向小牛 TCP 11119 的低延迟 H.264 Annex-B 编码器（供 Tab 3 原生仪表主题直推使用）。
///
/// 对齐小牛 NX 风速 Pro 5 寸仪表 10 分钟零花屏实测硬约束：
/// - 严格串行单帧同步编码（`encode` → `CompleteFrames` → 输出），杜绝乱序、积压与旧会话串帧
/// - `RealTime = true`、无 B 帧（`AllowFrameReordering = false`）、关闭 OpenGOP、无 AUD（NAL 9）
/// - 默认 H.264 **High** Profile（对齐官方流 High@2.2），GOP = **1 秒**（IDR 前置 SPS/PPS）
/// - 捕获 `infoFlags.contains(.frameDropped)`、编码失败、缩放失败或跳过帧后置 `waitingForIDR = true`：
///   **丢掉任意 P 帧后立即强制下一帧为 IDR，绝不继续向仪表发送断裂参考链的 P 帧（花屏主因）**
/// - 使用 `kVTScalingMode_Letterbox` 等比缩放至目标分辨率 + `420YpCbCr8BiPlanarVideoRange` (NV12)
final class NiuH264Encoder: @unchecked Sendable {
    private let width: Int
    private let height: Int
    private let fps: Int
    private let bitrate: Int
    private let useBaseline: Bool
    private let onFrame: @Sendable (Data, Bool) -> Void
    private let onLog: (@Sendable (String) -> Void)?

    private let encodeQueue = DispatchQueue(label: "polaris.niu.h264.encode", qos: .userInitiated)
    private let stateLock = NSLock()
    private var session: VTCompressionSession?
    private var transferSession: VTPixelTransferSession?
    private var pool: CVPixelBufferPool?
    private var latestInput: CVPixelBuffer?
    private var encodeScheduled = false
    private var frameIndex: Int64 = 0
    private var forceNextKeyframe = true
    private var lastKeyframeUptime: TimeInterval = -.infinity
    private var lastRebuildUptime: TimeInterval = -.infinity
    private var lastErrorLogUptime: TimeInterval = -.infinity
    private var lastDropLogUptime: TimeInterval = -.infinity
    private var droppedSinceLog = 0
    private var invalidated = false
    private var pendingResult: Result<Data, EncodeError>?
    private var pendingIsKeyframe = false
    private var currentGeneration: UInt64 = 0
    private let callbackGenerationLock = NSLock()
    private var callbackActiveGeneration: UInt64 = 0

    private enum EncodeError: Error {
        case status(OSStatus, String)
        case frameDropped
        case missingSampleBuffer
    }

    init(
        width: Int,
        height: Int,
        fps: Int = 15,
        bitrate: Int = 921_600,
        useBaseline: Bool = false,
        onLog: (@Sendable (String) -> Void)? = nil,
        onFrame: @escaping @Sendable (Data, Bool) -> Void
    ) {
        self.width = max(16, (width + 1) & ~1)
        self.height = max(16, (height + 1) & ~1)
        self.fps = max(10, min(60, fps))
        self.bitrate = max(500_000, min(6_000_000, bitrate))
        self.useBaseline = useBaseline
        self.onLog = onLog
        self.onFrame = onFrame
        encodeQueue.sync {
            self.setupSessionsLocked()
        }
    }

    deinit {
        invalidate()
    }

    func requestKeyframe() {
        stateLock.withLock {
            forceNextKeyframe = true
            lastKeyframeUptime = -.infinity
        }
    }

    /// 非阻塞提交最新帧：只保留最新一帧，避免渲染快于发送时堆积旧帧引发背压花屏。
    func encode(_ input: CVPixelBuffer) {
        let shouldSchedule: Bool = stateLock.withLock {
            guard !invalidated else { return false }
            latestInput = input
            if encodeScheduled { return false }
            encodeScheduled = true
            return true
        }
        guard shouldSchedule else { return }

        encodeQueue.async { [weak self] in
            guard let self else { return }
            while true {
                let next: CVPixelBuffer? = self.stateLock.withLock {
                    guard !self.invalidated, let buf = self.latestInput else {
                        self.encodeScheduled = false
                        self.latestInput = nil
                        return nil
                    }
                    self.latestInput = nil
                    return buf
                }
                guard let next else { break }
                autoreleasepool {
                    self.encodeOneSync(next)
                }
            }
        }
    }

    func invalidate() {
        let already = stateLock.withLock { () -> Bool in
            if invalidated { return true }
            invalidated = true
            latestInput = nil
            return false
        }
        guard !already else { return }
        encodeQueue.sync {
            self.callbackGenerationLock.withLock { self.callbackActiveGeneration &+= 1 }
            if let s = self.session {
                VTCompressionSessionInvalidate(s)
                self.session = nil
            }
            if let t = self.transferSession {
                VTPixelTransferSessionInvalidate(t)
                self.transferSession = nil
            }
            self.pool = nil
        }
    }

    // MARK: - 串行单帧同步编码

    private func encodeOneSync(_ input: CVPixelBuffer) {
        guard !stateLock.withLock({ invalidated }) else { return }

        if session == nil {
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastRebuildUptime >= 0.5 else {
                markRecoveryKeyframe()
                return
            }
            lastRebuildUptime = now
            let created = createCompressionSession()
            session = created
            if created != nil {
                markRecoveryKeyframe()
                onLog?("小牛 H.264 编码器已重建并将在下一帧补发 IDR")
            } else {
                return
            }
        }
        guard let session else { return }

        let targetBuffer: CVPixelBuffer
        if CVPixelBufferGetWidth(input) == width && CVPixelBufferGetHeight(input) == height {
            targetBuffer = input
        } else if let scaled = scale(input) {
            targetBuffer = scaled
        } else {
            markRecoveryKeyframe()
            logErrorThrottled("小牛编码缩放失败，下一帧强制 IDR 恢复")
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let shouldForce: Bool = stateLock.withLock {
            let force = forceNextKeyframe || (now - lastKeyframeUptime >= 1.0)
            if force {
                forceNextKeyframe = false
                lastKeyframeUptime = now
            }
            return force
        }

        let pts = CMTime(value: frameIndex, timescale: CMTimeScale(fps))
        frameIndex += 1
        let frameProps: CFDictionary? = shouldForce
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
            : nil

        callbackGenerationLock.withLock {
            currentGeneration &+= 1
            callbackActiveGeneration = currentGeneration
            pendingResult = nil
            pendingIsKeyframe = false
        }

        let rc = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: targetBuffer,
            presentationTimeStamp: pts,
            duration: CMTime(value: 1, timescale: CMTimeScale(fps)),
            frameProperties: frameProps,
            sourceFrameRefcon: UnsafeMutableRawPointer(bitPattern: UInt(truncatingIfNeeded: currentGeneration)),
            infoFlagsOut: nil
        )
        guard rc == noErr else {
            handleEncodeFailure(reason: "EncodeFrame status=\(rc)", recreateSession: true)
            return
        }

        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: pts)

        let (result, isKey) = callbackGenerationLock.withLock { () -> (Result<Data, EncodeError>?, Bool) in
            let r = pendingResult
            let k = pendingIsKeyframe
            pendingResult = nil
            pendingIsKeyframe = false
            return (r, k)
        }

        switch result {
        case .success(let annexB):
            if isKey {
                stateLock.withLock { lastKeyframeUptime = now }
            }
            if !stateLock.withLock({ invalidated }) {
                onFrame(annexB, isKey)
            }
        case .failure(.frameDropped), .none:
            // 参考链已断：下一帧必须强制 IDR，绝不发送失去参考的 P 帧
            markRecoveryKeyframe()
            logDropThrottled()
        case .failure(.status(let status, let phase)):
            handleEncodeFailure(reason: "\(phase) status=\(status)", recreateSession: true)
        case .failure(.missingSampleBuffer):
            markRecoveryKeyframe()
            logErrorThrottled("小牛 H.264 编码回调缺少有效数据，下一帧补发 IDR")
        }
    }

    private func handleEncodeFailure(reason: String, recreateSession: Bool) {
        markRecoveryKeyframe()
        logErrorThrottled("小牛 H.264 编码异常（\(reason)），正在重建编码器并补发 IDR")
        guard recreateSession else { return }
        callbackGenerationLock.withLock { callbackActiveGeneration &+= 1 }
        if let old = session {
            VTCompressionSessionInvalidate(old)
            session = nil
        }
        lastRebuildUptime = ProcessInfo.processInfo.systemUptime
        if !stateLock.withLock({ invalidated }) {
            let recreated = createCompressionSession()
            session = recreated
            if recreated != nil {
                onLog?("小牛 H.264 编码器已重建完成（\(reason)）")
            }
        }
    }

    private func markRecoveryKeyframe() {
        stateLock.withLock {
            forceNextKeyframe = true
            lastKeyframeUptime = -.infinity
        }
    }

    private func logErrorThrottled(_ message: String) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastErrorLogUptime >= 2.0 else { return }
        lastErrorLogUptime = now
        onLog?(message)
    }

    private func logDropThrottled() {
        droppedSinceLog += 1
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastDropLogUptime >= 5.0 else { return }
        let count = droppedSinceLog
        droppedSinceLog = 0
        lastDropLogUptime = now
        onLog?("小牛 H.264 编码器主动丢帧 \(count) 次，已自动强制补发 IDR 防花屏")
    }

    // MARK: - 会话与缩放池

    private func setupSessionsLocked() {
        session = createCompressionSession()

        var transfer: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &transfer)
        if let transfer {
            VTSessionSetProperty(
                transfer,
                key: kVTPixelTransferPropertyKey_ScalingMode,
                value: kVTScalingMode_Letterbox
            )
        }
        transferSession = transfer

        var createdPool: CVPixelBufferPool?
        let poolAttrs: [String: Any] = [
            // 对齐官方 yuv420p (NV12)，降低带宽与硬件色彩转换开销
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, poolAttrs as CFDictionary, &createdPool)
        pool = createdPool
    }

    private func createCompressionSession() -> VTCompressionSession? {
        var created: VTCompressionSession?
        let callback: VTCompressionOutputCallback = { outputRefcon, sourceFrameRefcon, status, infoFlags, sampleBuffer in
            guard let outputRefcon else { return }
            let encoder = Unmanaged<NiuH264Encoder>.fromOpaque(outputRefcon).takeUnretainedValue()
            let frameGen = UInt64(UInt(bitPattern: sourceFrameRefcon))
            encoder.handleEncodedCallback(generation: frameGen, status: status, infoFlags: infoFlags, sampleBuffer: sampleBuffer)
        }

        let imageAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:],
        ]
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: imageAttrs as CFDictionary,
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
        // 尽量关闭 OpenGOP，避免跨 GOP 参考导致花屏
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AllowOpenGOP, value: kCFBooleanFalse)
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
        // 1 秒一个 IDR，确保丢包或抖动后最长 1 秒内必然完全恢复
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: fps as CFNumber)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 1.0 as CFNumber)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue)
        let prepStatus = VTCompressionSessionPrepareToEncodeFrames(created)
        guard prepStatus == noErr else {
            VTCompressionSessionInvalidate(created)
            onLog?("小牛 H.264 编码会话预热失败（status=\(prepStatus)）")
            return nil
        }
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

    private func handleEncodedCallback(
        generation: UInt64,
        status: OSStatus,
        infoFlags: VTEncodeInfoFlags,
        sampleBuffer: CMSampleBuffer?
    ) {
        let isCurrent = callbackGenerationLock.withLock { generation == callbackActiveGeneration }
        guard isCurrent else { return }

        guard status == noErr else {
            callbackGenerationLock.withLock { pendingResult = .failure(.status(status, "Callback")) }
            return
        }
        if infoFlags.contains(.frameDropped) || sampleBuffer == nil {
            callbackGenerationLock.withLock { pendingResult = .failure(.frameDropped) }
            return
        }
        guard let sampleBuffer, CMSampleBufferDataIsReady(sampleBuffer) else {
            callbackGenerationLock.withLock { pendingResult = .failure(.missingSampleBuffer) }
            return
        }

        let isKeyframe: Bool = {
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
                  let first = attachments.first else { return false }
            let notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
            return !notSync
        }()

        guard let annexB = Self.buildAnnexB(from: sampleBuffer, isKeyframe: isKeyframe), !annexB.isEmpty else {
            callbackGenerationLock.withLock { pendingResult = .failure(.missingSampleBuffer) }
            return
        }
        let cleaned = NiuMirrorProtocol.stripAUD(annexB)
        let verifiedKeyframe = isKeyframe && NiuMirrorProtocol.containsNAL(type: 5, in: cleaned)
        callbackGenerationLock.withLock {
            pendingIsKeyframe = verifiedKeyframe
            pendingResult = .success(cleaned)
        }
    }

    private static func buildAnnexB(from sampleBuffer: CMSampleBuffer, isKeyframe: Bool) -> Data? {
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

        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        var totalLength = 0
        var dataPtr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(
            block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLength, dataPointerOut: &dataPtr
        ) == kCMBlockBufferNoErr, let dataPtr, totalLength > 4 else { return nil }

        var offset = 0
        while offset + 4 <= totalLength {
            var nalLengthBE: UInt32 = 0
            memcpy(&nalLengthBE, dataPtr.advanced(by: offset), 4)
            let nalLength = Int(CFSwapInt32BigToHost(nalLengthBE))
            offset += 4
            guard nalLength > 0, offset + nalLength <= totalLength else { break }
            let raw = UnsafeRawPointer(dataPtr.advanced(by: offset)).assumingMemoryBound(to: UInt8.self)
            // 剔除 AUD (NAL type 9)
            if (raw[0] & 0x1F) == 9 {
                offset += nalLength
                continue
            }
            output.append(startCode)
            output.append(raw, count: nalLength)
            offset += nalLength
        }
        return output
    }
}
#endif
