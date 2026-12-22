import CoreImage
import CoreVideo
import Darwin
import QuartzCore
import ReplayKit

/// 屏幕广播扩展：抓整屏 → 裁剪缩放成 1024×480 BGRA → 经 App Group socket 送主 App → 仪表投屏链路。
/// 手机上打开高德地图（或任意导航 App）导航，本扩展把屏幕画面持续送进 JiheDrive 的仪表通道。
final class SampleHandler: RPBroadcastSampleHandler {
    private let ciContext = CIContext()
    private var socketFD: Int32 = -1
    private var lastPTS = 0.0
    /// 主 App 的中继服务可能比广播稍晚就绪，给 10 秒重连窗口。
    private var connectDeadline = 0.0
    private var connectFailureReported = false

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        connectDeadline = CACurrentMediaTime() + 10
        connectFailureReported = false
        connectSocketIfNeeded()
    }

    override func broadcastFinished() {
        closeSocket()
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video, CMSampleBufferDataIsReady(sampleBuffer),
              let src = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        guard pts.isFinite, pts - lastPTS >= 0.1 else { return } // 仪表地图 10fps 足够，省电省带宽
        lastPTS = pts

        if socketFD < 0 {
            if CACurrentMediaTime() >= connectDeadline {
                if !connectFailureReported {
                    connectFailureReported = true
                    finishBroadcastWithError(relayError("没有连上 JiheDrive：请先在 App 的导航页开启投屏，再开始屏幕广播"))
                }
                return
            }
            connectSocketIfNeeded()
            guard socketFD >= 0 else { return }
        }

        guard let frame = render(src) else { return }
        send(frame, ptsMs: UInt64(max(pts, 0) * 1000))
    }

    // MARK: - 连接

    private func connectSocketIfNeeded() {
        guard socketFD < 0 else { return }
        guard let path = NavRelay.socketPath else {
            finishBroadcastWithError(relayError("无法访问共享目录：请确认 JiheDrive 与仪表投屏扩展的 App Group 配置一致"))
            return
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        path.withCString { p in
            withUnsafeMutableBytes(of: &addr.sun_path) { dest in
                _ = memcpy(dest.baseAddress, p, min(strlen(p), dest.count))
            }
        }
        let result = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result == 0 {
            socketFD = fd
        } else {
            close(fd)
        }
    }

    private func closeSocket() {
        let fd = socketFD
        socketFD = -1
        if fd >= 0 { close(fd) }
    }

    // MARK: - 画面

    /// 按仪表比例 1024:480 裁剪（居中/偏上可配），缩放后渲染进标准 BGRA 像素缓冲。
    private func render(_ src: CVPixelBuffer) -> CVPixelBuffer? {
        let image = CIImage(cvPixelBuffer: src)
        let extent = image.extent
        guard extent.width >= 16, extent.height >= 16 else { return nil }
        let aspect = CGFloat(NavRelay.outputWidth) / CGFloat(NavRelay.outputHeight)
        var cropWidth = extent.width
        var cropHeight = cropWidth / aspect
        if cropHeight > extent.height {
            cropHeight = extent.height
            cropWidth = cropHeight * aspect
        }
        let originX = extent.midX - cropWidth / 2
        let originY = NavRelay.cropMode == "top"
            ? extent.maxY - cropHeight
            : extent.midY - cropHeight / 2
        let cropped = image.cropped(to: CGRect(x: originX, y: originY, width: cropWidth, height: cropHeight))
        let scaled = cropped.transformed(by: CGAffineTransform(translationX: -originX, y: -originY)
            .scaledBy(x: CGFloat(NavRelay.outputWidth) / cropWidth,
                      y: CGFloat(NavRelay.outputHeight) / cropHeight))

        var out: CVPixelBuffer?
        let options = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]] as CFDictionary
        guard CVPixelBufferCreate(nil, NavRelay.outputWidth, NavRelay.outputHeight,
                                  kCVPixelFormatType_32BGRA, options, &out) == kCVReturnSuccess,
              let buffer = out else { return nil }
        ciContext.render(scaled, to: buffer)
        return buffer
    }

    // MARK: - 发送

    private func send(_ buffer: CVPixelBuffer, ptsMs: UInt64) {
        guard socketFD >= 0 else { return }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let payloadSize = stride * height
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }

        let header = NavRelay.encodeHeader(width: NavRelay.outputWidth, height: NavRelay.outputHeight,
                                           bytesPerRow: stride, payloadSize: payloadSize, ptsMs: ptsMs)
        var ok = header.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            guard let p = raw.baseAddress else { return false }
            return sendAll(p, raw.count)
        }
        if ok {
            ok = sendAll(base, payloadSize)
        }
        if !ok { closeSocket() }
    }

    private func sendAll(_ pointer: UnsafeRawPointer, _ count: Int) -> Bool {
        var offset = 0
        while offset < count {
            let n = Darwin.send(socketFD, pointer.advanced(by: offset), count - offset, 0)
            if n > 0 {
                offset += n
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }

    private func relayError(_ message: String) -> NSError {
        // finishBroadcastWithError 只把 NSLocalizedFailureReasonErrorKey 展示给用户
        NSError(domain: "jihedrive.navrelay", code: 1,
                userInfo: [NSLocalizedFailureReasonErrorKey: message])
    }
}
