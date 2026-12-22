import Foundation
import CoreMedia
import CoreVideo
import VideoToolbox

/// 极核记录仪实时画面 H.264 解码器：Annex-B 访问单元 → VideoToolbox → 最新像素缓冲。
/// 写法对齐 CPVideoTranscoder：decoderSpecification（单数）、不挂全局回调、
/// 解码输出走 DecodeFrame completionHandler（iOS 17+ 非可选闭包）。
final class DashcamLiveDecoder {

    private let decodeQueue = DispatchQueue(label: "dashcam.decode")
    private var decoder: VTDecompressionSession?
    private var decoderFormat: CMVideoFormatDescription?
    private var sps: Data?
    private var pps: Data?
    private var formatDirty = false
    private var preferHardwareDecode = true
    private var hardwareDecodeFailures = 0
    private var lastFailureAt: TimeInterval = -1000

    private let bufferLock = NSLock()
    private var latestBuffer: CVPixelBuffer?
    private var frameCounter = 0
    // 解码帧率统计（在 store() 里随解码完成累计，主线程定时读，免去逐帧跳主线程）
    private var fpsFrames = 0
    private var fpsWindowStart = ProcessInfo.processInfo.systemUptime
    private var fpsValue: Double = 0

    private(set) var width = 0
    private(set) var height = 0

    /// 最近 2 秒窗口的真实解码帧率（无新解码帧会回落为 0）
    func currentFPS() -> Double {
        bufferLock.lock()
        defer { bufferLock.unlock() }
        return fpsValue
    }

    /// SDP 参数集先到（拉流开始时设备未必立刻发 SPS/PPS 帧）
    func setParameterSets(sps: Data, pps: Data) {
        decodeQueue.async { [weak self] in
            guard let self else { return }
            if self.sps != sps || self.pps != pps {
                self.sps = sps
                self.pps = pps
                self.formatDirty = true
            }
        }
    }

    func feed(annexB accessUnit: Data) {
        decodeQueue.async { [weak self] in
            guard let self else { return }
            self.decodeAnnexB(accessUnit)
        }
    }

    /// 最新解码帧与递增帧号（预览层去重用）
    func snapshot() -> (buffer: CVPixelBuffer, frame: Int)? {
        bufferLock.lock()
        defer { bufferLock.unlock() }
        guard let buffer = latestBuffer else { return nil }
        return (buffer, frameCounter)
    }

    func invalidate() {
        decodeQueue.async { [weak self] in
            guard let self else { return }
            if let decoder = self.decoder { VTDecompressionSessionInvalidate(decoder) }
            self.decoder = nil
            self.decoderFormat = nil
            self.sps = nil
            self.pps = nil
            self.formatDirty = true
            self.bufferLock.lock()
            self.latestBuffer = nil
            self.fpsFrames = 0
            self.fpsValue = 0
            self.fpsWindowStart = ProcessInfo.processInfo.systemUptime
            self.bufferLock.unlock()
        }
    }

    // MARK: - 内部（均在 decodeQueue）

    private func decodeAnnexB(_ accessUnit: Data) {
        var picture: [Data] = []
        let bytes = [UInt8](accessUnit)
        // 收集起始码位置（3 字节 00 00 01 / 4 字节 00 00 00 01）
        var starts: [(pos: Int, sc: Int)] = []
        var index = 0
        while index + 2 < bytes.count {
            if bytes[index] == 0, bytes[index + 1] == 0 {
                if bytes[index + 2] == 1 {
                    starts.append((index + 3, 3))
                    index += 3
                    continue
                }
                if index + 3 < bytes.count, bytes[index + 2] == 0, bytes[index + 3] == 1 {
                    starts.append((index + 4, 4))
                    index += 4
                    continue
                }
            }
            index += 1
        }
        guard !starts.isEmpty else { return }
        for (ordinal, start) in starts.enumerated() {
            // NAL 数据止于下一个起始码的开头
            let begin = start.pos
            let end = ordinal + 1 < starts.count ? starts[ordinal + 1].pos - starts[ordinal + 1].sc : bytes.count
            guard begin < end else { continue }
            let nal = Data(bytes[begin..<end])
            let nalType = nal.first! & 0x1F
            switch nalType {
            case 7: if sps != nal { sps = nal; formatDirty = true }
            case 8: if pps != nal { pps = nal; formatDirty = true }
            default: picture.append(nal)
            }
        }
        guard sps != nil, pps != nil, !picture.isEmpty else { return }
        if decoder == nil || formatDirty {
            guard buildDecoder() else { return }
        }
        guard let decoder, let format = decoderFormat else { return }
        // Annex-B → AVCC（4 字节长度前缀）
        var avcc = Data()
        for unit in picture {
            var length = UInt32(unit.count).bigEndian
            withUnsafeBytes(of: &length) { avcc.append(contentsOf: $0) }
            avcc.append(unit)
        }
        var blockBuffer: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count,
            blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: avcc.count, flags: 0, blockBufferOut: &blockBuffer)
        guard createStatus == kCMBlockBufferNoErr, let blockBuffer else { return }
        let fillStatus = avcc.withUnsafeBytes { pointer in
            CMBlockBufferReplaceDataBytes(with: pointer.baseAddress!, blockBuffer: blockBuffer,
                                          offsetIntoDestination: 0, dataLength: avcc.count)
        }
        guard fillStatus == kCMBlockBufferNoErr else { return }
        var sampleBuffer: CMSampleBuffer?
        var sampleSize = avcc.count
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 25),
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
        // kVTDecodeFrame_EnableAsynchronousDecompression = 1 << 0
        let infoFlags = VTDecodeFrameFlags(rawValue: 1 << 0)
        var flagsOut = VTDecodeInfoFlags()
        let status = VTDecompressionSessionDecodeFrame(
            decoder,
            sampleBuffer: sample,
            flags: infoFlags,
            infoFlagsOut: &flagsOut,
            completionHandler: { [weak self] status, _, imageBuffer, _, _, _ in
                guard let self else { return }
                guard status == noErr, let imageBuffer else {
                    self.handleDecodeFailure(status)
                    return
                }
                self.store(imageBuffer: imageBuffer)
            })
        if status != noErr {
            handleDecodeFailure(status)
        }
    }

    private func buildDecoder() -> Bool {
        formatDirty = false
        guard let sps, let pps else { return false }
        if let old = decoder { VTDecompressionSessionInvalidate(old); self.decoder = nil }
        var format: CMVideoFormatDescription?
        var sets: [UnsafePointer<UInt8>] = []
        var sizes: [Int] = []
        for payload in [sps, pps] {
            let length = payload.count
            let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: length)
            payload.copyBytes(to: pointer, count: length)
            sets.append(UnsafePointer(pointer))
            sizes.append(length)
        }
        let status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
            allocator: kCFAllocatorDefault,
            parameterSetCount: sets.count,
            parameterSetPointers: &sets,
            parameterSetSizes: &sizes,
            nalUnitHeaderLength: 4,
            formatDescriptionOut: &format)
        for pointer in sets { UnsafeMutablePointer(mutating: pointer).deallocate() }
        guard status == noErr, let format else { return false }
        decoderFormat = format
        width = Int(CMVideoFormatDescriptionGetDimensions(format).width)
        height = Int(CMVideoFormatDescriptionGetDimensions(format).height)
        // 输出 420v，与解码器输入同格式，省掉转换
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
        }
        guard decodeStatus == noErr, let session else { return false }
        self.decoder = session
        return true
    }

    private func handleDecodeFailure(_ status: OSStatus) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastFailureAt >= 0.5 else { return }
        lastFailureAt = now
        hardwareDecodeFailures += 1
        if preferHardwareDecode, hardwareDecodeFailures >= 3 {
            // 硬解连续失败（锁屏/切后台被回收的典型表现）降级软解
            preferHardwareDecode = false
        }
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
        decoder = nil
        formatDirty = true
    }

    private func store(imageBuffer: CVBuffer) {
        bufferLock.lock()
        latestBuffer = imageBuffer as CVPixelBuffer
        frameCounter &+= 1
        fpsFrames += 1
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - fpsWindowStart
        if elapsed >= 2 {
            fpsValue = Double(fpsFrames) / elapsed
            fpsFrames = 0
            fpsWindowStart = now
        }
        bufferLock.unlock()
    }
}
