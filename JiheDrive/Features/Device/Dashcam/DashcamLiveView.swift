import SwiftUI
import AVFoundation
import CoreMedia
import CoreVideo

/// 记录仪实时画面预览：解码最新像素缓冲挂到 AVSampleBufferDisplayLayer，
/// CADisplayLink 按帧号去重喂数（与 CPVideoSurface 同链路）。
struct DashcamLiveView: UIViewRepresentable {
    let decoder: DashcamLiveDecoder
    let isLive: Bool

    func makeUIView(context: Context) -> DashcamSurfaceView {
        let view = DashcamSurfaceView()
        view.configure(decoder: decoder)
        return view
    }

    func updateUIView(_ view: DashcamSurfaceView, context: Context) {
        view.setStreaming(isLive)
    }
}

final class DashcamSurfaceView: UIView {
    override static var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    private var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
    private var decoder: DashcamLiveDecoder?
    private var displayLink: CADisplayLink?
    private var lastFrame = -1
    private var hasEnqueuedOnce = false

    func configure(decoder: DashcamLiveDecoder) {
        self.decoder = decoder
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor.black.cgColor
    }

    func setStreaming(_ streaming: Bool) {
        if streaming, displayLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        if !streaming, let link = displayLink {
            link.invalidate()
            displayLink = nil
            lastFrame = -1
            hasEnqueuedOnce = false
            displayLayer.flush()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        displayLayer.frame = bounds
    }

    @objc private func tick() {
        guard let decoder, let snapshot = decoder.snapshot(), snapshot.frame != lastFrame else { return }
        // 显示层还没消化完就跳帧（下一 tick 直接取最新帧），避免 enqueue 积压越排越长
        guard hasEnqueuedOnce == false || displayLayer.isReadyForMoreMediaData else { return }
        lastFrame = snapshot.frame
        // 必须拷贝再入层：VTDecompressionSession 输出缓冲来自内部固定池，
        // 显示层长期扣住不还池子会被耗尽 → 解码停摆/卡顿（与 CarPlay 画中画同坑，CPVideoSurface 实锤注释）。
        guard let buffer = CPVideoSurface.copyPixelBuffer(snapshot.buffer) else { return }
        var format: CMFormatDescription?
        // PTS 用宿主时钟 + DisplayImmediately：每一帧到达即显示，不做时间轴排队（实时流低延迟）
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid)
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: buffer,
            formatDescriptionOut: &format) == noErr, let format else { return }
        var sampleBuffer: CMSampleBuffer?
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
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true)
            as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        displayLayer.enqueue(sample)
        hasEnqueuedOnce = true
        if displayLayer.status == .failed {
            displayLayer.flush()
        }
    }
}
