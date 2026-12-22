import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import Photos
import SwiftUI
import UIKit

/// 记录仪文件下载中心（视频/照片离线下载到本机）：
/// - 设备 HTTP 单连接：下载任务排队串行，逐个执行
/// - 下载走官方回放模式（beginQzPlayback）+ HTTP 串行闸，与回放/列表加载同一纪律；
///   下载期间暂停缩略图与状态轮询，别在单连接服务上插队
/// - 下载结果是设备原件（保留原文件名，.ts 仍是 .ts）；
///   「保存到相册」时 .ts 用 DashcamTSRemuxer 无重编码转封装成 .mp4 再入库（相册只认 MP4/MOV）
@MainActor
final class DashcamDownloadCenter: ObservableObject {
    static let shared = DashcamDownloadCenter()

    enum JobState: Equatable {
        case queued
        case downloading(received: Int64, total: Int64)
        case downloaded(URL)
        case processing(String)
        case failed(String)
    }

    @Published private(set) var jobs: [String: JobState] = [:] // key: item.path
    /// 操作结果提示（保存相册/转封装结果），由页面 alert 消费
    @Published var notice = ""

    private var queue: [DashcamFileItem] = []
    private var workerBusy = false
    private var currentStream: DashcamHTTPChunkStream?
    private var cancelRequested = Set<String>()

    private let dir: URL = {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let url = base.appendingPathComponent("dashcam-downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    func state(for item: DashcamFileItem) -> JobState? { jobs[item.path] }

    /// 已落盘到本机的文件（重启 App 后按磁盘现状识别）
    func localURL(for item: DashcamFileItem) -> URL? {
        if let state = jobs[item.path] {
            switch state {
            case .downloaded(let url):
                if FileManager.default.fileExists(atPath: url.path) { return url }
            default:
                break
            }
        }
        let existing = dir.appendingPathComponent(item.name)
        if FileManager.default.fileExists(atPath: existing.path) { return existing }
        return nil
    }

    /// 分享用地址：.ts 若已转封装过 mp4 优先给 mp4（通用播放器可直接播）
    func shareURL(for item: DashcamFileItem) -> URL? {
        guard let local = localURL(for: item) else { return nil }
        if item.name.lowercased().hasSuffix(".ts") {
            let mp4 = local.deletingPathExtension().appendingPathExtension("mp4")
            if FileManager.default.fileExists(atPath: mp4.path) { return mp4 }
        }
        return local
    }

    func enqueue(_ item: DashcamFileItem) {
        if let state = jobs[item.path] {
            switch state {
            case .queued, .downloading, .downloaded, .processing:
                return
            case .failed:
                break
            }
        }
        if let existing = localURL(for: item) {
            jobs[item.path] = .downloaded(existing)
            return
        }
        cancelRequested.remove(item.path)
        jobs[item.path] = .queued
        queue.append(item)
        Task { await processQueue() }
    }

    func cancel(_ item: DashcamFileItem) {
        cancelRequested.insert(item.path)
        queue.removeAll { $0.path == item.path }
        if let state = jobs[item.path] {
            switch state {
            case .queued:
                jobs[item.path] = nil
                cancelRequested.remove(item.path)
            case .downloading:
                currentStream?.cancel()
            default:
                break
            }
        }
    }

    /// 保存到相册：mp4/mov 直接入库；.ts 先无重编码转封装成 .mp4 再入库
    func saveToAlbum(_ item: DashcamFileItem) async {
        guard let local = localURL(for: item) else {
            notice = "请先下载该文件"
            return
        }
        var videoURL = local
        if item.name.lowercased().hasSuffix(".ts") {
            let mp4 = local.deletingPathExtension().appendingPathExtension("mp4")
            if !FileManager.default.fileExists(atPath: mp4.path) {
                jobs[item.path] = .processing("正在转封装为 MP4…")
                do {
                    let ts = local
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        DispatchQueue.global(qos: .userInitiated).async {
                            do {
                                try DashcamTSRemuxer.remux(tsURL: ts, mp4URL: mp4)
                                continuation.resume()
                            } catch {
                                continuation.resume(throwing: error)
                            }
                        }
                    }
                } catch {
                    jobs[item.path] = .downloaded(local)
                    notice = "转封装失败：\(error.localizedDescription)（仍可通过「分享」保存原文件）"
                    return
                }
            }
            videoURL = mp4
        }
        jobs[item.path] = .processing("正在写入相册…")
        let errorText = await DashcamPhotoSaver.saveMedia(videoURL)
        jobs[item.path] = .downloaded(local)
        notice = errorText ?? "已保存到相册"
    }

    // MARK: - 队列

    private func processQueue() async {
        guard !workerBusy else { return }
        workerBusy = true
        defer { workerBusy = false }
        while !queue.isEmpty {
            let item = queue.removeFirst()
            await runDownload(item)
        }
    }

    private func runDownload(_ item: DashcamFileItem) async {
        guard let url = item.streamURL else {
            jobs[item.path] = .failed("无效的文件地址")
            return
        }
        let store = DashcamStore.shared
        // 设备单连接：缩略图排队全取消，给下载让路
        DashcamThumbnailStore.shared.cancelPending()
        jobs[item.path] = .downloading(received: 0, total: item.sizeBytes)
        // 进回放模式（Qz 要求文件下载在回放模式；Ly 免认证直读）→ 下载 → 退出回放
        await store.beginQzPlayback()
        store.setFileSession(true)
        let stream = DashcamHTTPChunkStream()
        currentStream = stream
        let target = dir.appendingPathComponent(item.name)
        var finalState: JobState = .failed("下载未完成")
        do {
            try await store.withCGIGate {
                let status = try await stream.open(url: url, timeout: 30)
                guard status == 200 else {
                    finalState = .failed("设备返回 HTTP \(status)")
                    stream.cancel()
                    return
                }
                try? FileManager.default.removeItem(at: target)
                FileManager.default.createFile(atPath: target.path, contents: nil)
                let handle = try FileHandle(forWritingTo: target)
                defer { try? handle.close() }
                var received: Int64 = 0
                var lastUpdate = Date.distantPast
                while let chunk = try await stream.nextChunk() {
                    if Task.isCancelled { stream.cancel(); break }
                    try handle.write(contentsOf: chunk)
                    received += Int64(chunk.count)
                    if Date().timeIntervalSince(lastUpdate) > 0.15 {
                        lastUpdate = Date()
                        self.jobs[item.path] = .downloading(received: received, total: item.sizeBytes)
                    }
                }
                if received == 0 {
                    finalState = .failed("未收到数据（设备未响应或文件路径无效）")
                } else {
                    finalState = .downloaded(target)
                }
            }
        } catch {
            stream.cancel()
            finalState = .failed("下载失败：\(error.localizedDescription)")
        }
        currentStream = nil
        store.setFileSession(false)
        await store.endQzPlayback()
        if cancelRequested.remove(item.path) != nil {
            try? FileManager.default.removeItem(at: target)
            jobs[item.path] = nil
            return
        }
        if case .failed = finalState {
            try? FileManager.default.removeItem(at: target)
        }
        jobs[item.path] = finalState
    }
}

/// 相册写入（仅申请「添加」权限；按扩展名区分视频/照片直接入库）
enum DashcamPhotoSaver {
    /// 返回 nil = 成功；返回 String = 失败原因
    static func saveMedia(_ url: URL) async -> String? {
        let status: PHAuthorizationStatus = await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                continuation.resume(returning: status)
            }
        }
        guard status == .authorized || status == .limited else {
            return "未授权访问相册，请在 系统设置→本 App→照片 里允许「添加照片」"
        }
        let lower = url.lastPathComponent.lowercased()
        let isPhoto = lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg")
        do {
            let success: Bool = try await withCheckedThrowingContinuation { continuation in
                PHPhotoLibrary.shared().performChanges({
                    if isPhoto {
                        PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
                    } else {
                        PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                    }
                }, completionHandler: { ok, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: ok)
                    }
                })
            }
            return success ? nil : "保存到相册失败"
        } catch {
            return "保存到相册失败：\(error.localizedDescription)"
        }
    }
}

/// TS → MP4 转封装（H.264 直通不重编码）。
/// AVFoundation 不能把裸 .ts 存进相册，但 AVAssetWriter passthrough 能写 H.264 MP4：
/// 把 DashcamTSParser 解出的访问单元（Annex-B）转 AVCC 后原样写入，几秒即完成。
enum DashcamTSRemuxer {

    enum RemuxError: LocalizedError {
        case noFormatDescription
        case writerFailed(String)

        var errorDescription: String? {
            switch self {
            case .noFormatDescription: return "没找到 SPS/PPS 参数集，无法转封装"
            case .writerFailed(let reason): return reason
            }
        }
    }

    static func remux(tsURL: URL, mp4URL: URL) throws {
        try? FileManager.default.removeItem(at: mp4URL)
        let writer = try AVAssetWriter(outputURL: mp4URL, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else {
            throw RemuxError.writerFailed("无法添加视频轨道")
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw RemuxError.writerFailed(writer.error?.localizedDescription ?? "写入器启动失败")
        }
        writer.startSession(atSourceTime: .zero)

        let handle = try FileHandle(forReadingFrom: tsURL)
        defer { try? handle.close() }
        var parser = DashcamTSParser()
        var sps: Data?
        var pps: Data?
        var format: CMVideoFormatDescription?
        var pending: (avcc: Data, pts: Double)?
        var firstPTS: Double?

        func process(_ aus: [DashcamTSParser.AccessUnit]) throws {
            for au in aus {
                let units = nalUnits(from: au.annexB)
                for unit in units {
                    if unit.type == 7 {
                        sps = unit.payload
                    } else if unit.type == 8 {
                        pps = unit.payload
                    }
                }
                if format == nil, let sps, let pps {
                    format = makeFormat(sps: sps, pps: pps)
                }
                guard let format, let avcc = makeAVCC(from: units) else { continue }
                if firstPTS == nil { firstPTS = au.ptsSeconds }
                if let previous = pending {
                    let start = max(0, previous.pts - (firstPTS ?? 0))
                    let duration = max(0.001, au.ptsSeconds - previous.pts)
                    try appendSample(previous.avcc, pts: start, duration: duration,
                                     format: format, to: input, writer: writer)
                }
                pending = (avcc, au.ptsSeconds)
            }
        }

        while true {
            guard let data = try handle.read(upToCount: 512 * 1024), !data.isEmpty else { break }
            try process(parser.feed(data))
        }
        try process(parser.finish())
        if let format, let previous = pending {
            let start = max(0, previous.pts - (firstPTS ?? 0))
            try appendSample(previous.avcc, pts: start, duration: 1.0 / 25.0,
                             format: format, to: input, writer: writer)
        }

        guard format != nil else { throw RemuxError.noFormatDescription }
        guard writer.status == .writing else {
            throw RemuxError.writerFailed(writer.error?.localizedDescription ?? "写入中断")
        }
        input.markAsFinished()
        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting { semaphore.signal() }
        semaphore.wait()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: mp4URL)
            throw RemuxError.writerFailed(writer.error?.localizedDescription ?? "转封装失败")
        }
    }

    private static func appendSample(_ avcc: Data, pts: Double, duration: Double,
                                     format: CMVideoFormatDescription,
                                     to input: AVAssetWriterInput, writer: AVAssetWriter) throws {
        while !input.isReadyForMoreMediaData {
            if writer.status == .failed || writer.status == .cancelled {
                throw RemuxError.writerFailed(writer.error?.localizedDescription ?? "写入器中断")
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        var blockBuffer: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count,
            blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: avcc.count, flags: 0,
            blockBufferOut: &blockBuffer) == kCMBlockBufferNoErr, let blockBuffer else {
            throw RemuxError.writerFailed("样本缓冲创建失败")
        }
        let fill = avcc.withUnsafeBytes { pointer in
            CMBlockBufferReplaceDataBytes(with: pointer.baseAddress!, blockBuffer: blockBuffer,
                                          offsetIntoDestination: 0, dataLength: avcc.count)
        }
        guard fill == kCMBlockBufferNoErr else {
            throw RemuxError.writerFailed("样本数据写入失败")
        }
        let scale = 90_000
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: CMTimeValue(max(1, duration * Double(scale))), timescale: CMTimeScale(scale)),
            presentationTimeStamp: CMTime(value: CMTimeValue(max(0, pts * Double(scale))), timescale: CMTimeScale(scale)),
            decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        var sampleSize = avcc.count
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault,
                                        dataBuffer: blockBuffer,
                                        formatDescription: format,
                                        sampleCount: 1,
                                        sampleTimingEntryCount: 1,
                                        sampleTimingArray: &timing,
                                        sampleSizeEntryCount: 1,
                                        sampleSizeArray: &sampleSize,
                                        sampleBufferOut: &sampleBuffer) == noErr,
              let sample = sampleBuffer else {
            throw RemuxError.writerFailed("CMSampleBuffer 创建失败")
        }
        if !input.append(sample) {
            throw RemuxError.writerFailed(writer.error?.localizedDescription ?? "样本追加失败")
        }
    }

    private static func nalUnits(from annexB: Data) -> [(type: UInt8, payload: Data)] {
        let bytes = [UInt8](annexB)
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
        var units: [(type: UInt8, payload: Data)] = []
        for (ordinal, start) in starts.enumerated() {
            let begin = start.pos
            let end = ordinal + 1 < starts.count ? starts[ordinal + 1].pos - starts[ordinal + 1].sc : bytes.count
            guard begin < end else { continue }
            let payload = Data(bytes[begin..<end])
            guard let first = payload.first else { continue }
            units.append((first & 0x1F, payload))
        }
        return units
    }

    private static func makeFormat(sps: Data, pps: Data) -> CMVideoFormatDescription? {
        var format: CMVideoFormatDescription?
        var sets: [UnsafePointer<UInt8>] = []
        var sizes: [Int] = []
        for payload in [sps, pps] {
            let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: payload.count)
            payload.copyBytes(to: pointer, count: payload.count)
            sets.append(UnsafePointer(pointer))
            sizes.append(payload.count)
        }
        let status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
            allocator: kCFAllocatorDefault,
            parameterSetCount: sets.count,
            parameterSetPointers: &sets,
            parameterSetSizes: &sizes,
            nalUnitHeaderLength: 4,
            formatDescriptionOut: &format)
        for pointer in sets {
            UnsafeMutablePointer(mutating: pointer).deallocate()
        }
        return status == noErr ? format : nil
    }

    /// Annex-B NAL 列表 → AVCC（4 字节长度前缀）；参数集/分隔符（7/8/9）不写入样本
    private static func makeAVCC(from units: [(type: UInt8, payload: Data)]) -> Data? {
        var avcc = Data()
        for unit in units where unit.type != 7 && unit.type != 8 && unit.type != 9 {
            var length = UInt32(unit.payload.count).bigEndian
            withUnsafeBytes(of: &length) { avcc.append(contentsOf: $0) }
            avcc.append(unit.payload)
        }
        return avcc.isEmpty ? nil : avcc
    }
}

/// 系统分享面板（存到「文件」/ AirDrop / 微信等）
struct DashcamShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
