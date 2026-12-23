import Foundation
import CoreVideo
import CoreImage
import UIKit

/// MPEG-TS 解封装（记录仪 .ts 录像）：188 字节包 → 抓视频流 PES →
/// Annex-B 访问单元（带 PTS）。不解析 PAT/PMT，直接认 PES 流 ID 0xE0 锁视频 PID，
/// 音频流忽略。录像中每帧一个 PES，PUSI 即帧边界。
final class DashcamTSParser {

    struct AccessUnit {
        let annexB: Data
        let ptsSeconds: Double
    }

    private var buffer = Data()
    private var videoPID: UInt16?
    private var pending: Data?
    private var pendingPTS: Double = 0
    private(set) var firstPTS: Double?
    private(set) var lastPTS: Double?

    /// 喂入任意长度数据，返回切出的完整访问单元（最后一个可能还未收尾，留到下次）
    func feed(_ data: Data) -> [AccessUnit] {
        buffer.append(data)
        var result: [AccessUnit] = []
        while buffer.count >= 188 {
            let bytes = [UInt8](buffer.prefix(188))
            guard bytes[0] == 0x47 else {
                // 失步：跳到下一个 0x47
                guard let index = buffer.firstIndex(of: 0x47), buffer.distance(from: buffer.startIndex, to: index) < 4096 else {
                    buffer.removeAll(keepingCapacity: true)
                    return result
                }
                buffer.removeSubrange(buffer.startIndex..<index)
                continue
            }
            if let au = processPacket(bytes) { result.append(au) }
            buffer.removeFirst(188)
        }
        return result
    }

    /// 流结束：冲出最后一个未收尾的访问单元
    func finish() -> [AccessUnit] {
        flushPending().map { [$0] } ?? []
    }

    func reset() {
        buffer.removeAll(keepingCapacity: true)
        videoPID = nil
        pending = nil
        pendingPTS = 0
        firstPTS = nil
        lastPTS = nil
    }

    // MARK: - 内部

    private func processPacket(_ p: [UInt8]) -> AccessUnit? {
        let pusi = (p[1] & 0x40) != 0
        let pid = (UInt16(p[1] & 0x1F) << 8) | UInt16(p[2])
        let afc = (p[3] >> 4) & 0x03
        var offset = 4
        if afc & 0x02 != 0 {
            let adaptationLength = Int(p[4])
            offset = 5 + adaptationLength
        }
        guard afc & 0x01 != 0, offset < 188 else { return nil }
        if let locked = videoPID {
            guard pid == locked else { return nil }
        }
        let payload = Array(p[offset...])

        if pusi {
            // 新 PES：00 00 01 [stream_id] [长度2B] [flags2B] [header_len]
            guard payload.count >= 9 else { return nil }
            guard payload[0] == 0, payload[1] == 0, payload[2] == 1,
                  payload[3] & 0xF0 == 0xE0, payload[6] >> 6 == 0b10 else {
                return nil // PSI 或非视频流
            }
            let flushed = flushPending()
            if videoPID == nil { videoPID = pid }
            if let pts = Self.parsePTS(payload) { pendingPTS = Double(pts) }
            let headerLength = Int(payload[8])
            let dataStart = 9 + headerLength
            if dataStart < payload.count {
                pending = Data(payload[dataStart...])
            } else {
                pending = Data() // 载荷全在后续包里
            }
            return flushed
        } else {
            guard videoPID == pid, pending != nil else { return nil }
            pending?.append(contentsOf: payload)
            return nil
        }
    }

    private func flushPending() -> AccessUnit? {
        guard let data = pending, !data.isEmpty else {
            pending = nil
            return nil
        }
        pending = nil
        if firstPTS == nil { firstPTS = pendingPTS }
        lastPTS = pendingPTS
        return AccessUnit(annexB: data, ptsSeconds: pendingPTS / 90_000.0)
    }

    /// PES 头里的 33bit PTS（前 3bit + 15bit + 15bit）
    private static func parsePTS(_ payload: [UInt8]) -> UInt64? {
        let flags = payload[7]
        guard (flags >> 6) & 0x03 != 0, payload.count >= 14 else { return nil }
        let b = payload[9...13]
        let pts = (UInt64(b[b.startIndex] >> 1) & 0x07) << 30
            | UInt64(b[b.startIndex + 1]) << 22
            | UInt64(b[b.startIndex + 2] & 0xFE) << 14
            | UInt64(b[b.startIndex + 3]) << 7
            | UInt64(b[b.startIndex + 4] & 0xFE) >> 1
        return pts
    }
}

// MARK: - 缩略图提取

enum DashcamThumbnail {

    /// 从 .ts 数据前部解出首帧（录像起始必有 SPS/PPS + IDR）
    static func extract(from data: Data) -> UIImage? {
        let parser = DashcamTSParser()
        let decoder = DashcamLiveDecoder()
        defer { decoder.invalidate() }
        for au in parser.feed(data) {
            decoder.feed(annexB: au.annexB)
        }
        // VideoToolbox 异步解码：轮询等首帧
        for _ in 0..<50 {
            if let (buffer, _) = decoder.snapshot() {
                let ciImage = CIImage(cvPixelBuffer: buffer)
                let context = CIContext(options: [.cacheIntermediates: false])
                let extent = ciImage.extent.integral
                guard let cgImage = context.createCGImage(ciImage, from: extent) else { return nil }
                return UIImage(cgImage: cgImage)
            }
            Thread.sleep(forTimeInterval: 0.03)
        }
        return nil
    }
}

/// 文件缩略图仓库：内存 + 磁盘缓存，懒加载生成
@MainActor
final class DashcamThumbnailStore: ObservableObject {
    static let shared = DashcamThumbnailStore()

    @Published private(set) var thumbs: [String: UIImage] = [:] // key: 文件名
    @Published private(set) var loadingKeys: Set<String> = []

    private var tasks: [String: Task<Void, Never>] = [:]
    private let cacheDir: URL? = {
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("dashcam-thumbs", isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// 返回缓存缩略图；没有则触发异步生成（照片直接下全图，视频只拉文件头）
    func thumbnail(for item: DashcamFileItem) -> UIImage? {
        if let image = thumbs[item.name] { return image }
        if let dir = cacheDir {
            let file = dir.appendingPathComponent(item.name + ".jpg")
            if let image = UIImage(contentsOfFile: file.path) {
                thumbs[item.name] = image
                return image
            }
        }
        requestGenerate(item)
        return nil
    }

    /// 播放器/下载开始时调用：排队/在途的缩略图下载全部取消，给文件流让路
    func cancelPending() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        loadingKeys.removeAll()
    }

    private func requestGenerate(_ item: DashcamFileItem) {
        guard tasks[item.name] == nil, let url = item.streamURL else { return }
        loadingKeys.insert(item.name)
        let name = item.name
        let isPhoto = item.isPhoto
        tasks[name] = Task {
            defer {
                tasks.removeValue(forKey: name)
                loadingKeys.remove(name)
            }
            let image: UIImage?
            if isPhoto {
                image = await Self.downloadImage(url: url)
            } else {
                image = await Self.extractVideoThumb(url: url)
            }
            if let image {
                thumbs[name] = image
                if let dir = self.cacheDir, let jpeg = image.jpegData(compressionQuality: 0.6) {
                    try? jpeg.write(to: dir.appendingPathComponent(name + ".jpg"))
                }
            }
        }
    }

    private static func downloadImage(url: URL) async -> UIImage? {
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return UIImage(data: data)
    }

    /// 视频：只读流的前 3MB（够含 SPS/PPS+IDR），取消后续下载
    private static func extractVideoThumb(url: URL) async -> UIImage? {
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            var received = Data()
            var decoded: UIImage?
            for try await chunk in bytes {
                received.append(chunk)
                if received.count >= 3_000_000 { break }
            }
            let payload = received
            decoded = await Task.detached(priority: .userInitiated) {
                DashcamThumbnail.extract(from: payload)
            }.value
            return decoded
        } catch {
            return nil
        }
    }
}

// MARK: - .ts 回放（下载流式解封装 + PTS 节拍喂解码器）

/// .ts 录像回放：边下边解边播（1x，按 PTS 节拍），支持暂停/继续。
/// 不做拖动（固件 TS 只有片头 IDR，seek 无法就近重同步）。
@MainActor
final class DashcamTSPlayback: ObservableObject {

    @Published private(set) var elapsed: Double = 0
    @Published private(set) var buffered: Double = 0
    @Published private(set) var playing = false
    @Published private(set) var started = false
    @Published var error: String?

    let decoder = DashcamLiveDecoder()
    private var task: Task<Void, Never>?
    private var paused = false
    /// PTS 锚点对应的墙上时钟（暂停恢复时平移）
    private var wallStart: Date?
    private var pausedSince: Date?

    func start(url: URL) {
        guard task == nil else { return }
        playing = true
        task = Task { [weak self] in
            await self?.run(url: url)
        }
    }

    func togglePause() {
        if paused {
            if let since = pausedSince {
                wallStart = wallStart?.addingTimeInterval(Date().timeIntervalSince(since))
                pausedSince = nil
            }
            paused = false
        } else {
            pausedSince = Date()
            paused = true
        }
        playing = !paused
    }

    func stop() {
        task?.cancel()
        task = nil
        decoder.invalidate()
    }

    private func run(url: URL) async {
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                error = "设备返回 HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)"
                playing = false
                return
            }
            started = true
            var parser = DashcamTSParser()
            var anchorPTS: Double?
            var lastShownSecond = -1
            // URLSession.bytes 逐字节吐 UInt8，攒成 Data 后再按 188 包切片
            var chunkBuf = Data()
            for try await byte in bytes {
                // 暂停 = 停止读取（TCP 背压让设备停发）；时间锚点在恢复时由 togglePause 平移
                while paused, !Task.isCancelled {
                    try await Task.sleep(nanoseconds: 120_000_000)
                }
                if Task.isCancelled { return }
                chunkBuf.append(byte)
                guard chunkBuf.count >= 188 * 16 else { continue }
                let aus = parser.feed(chunkBuf)
                chunkBuf.removeAll(keepingCapacity: true)
                for au in aus {
                    if anchorPTS == nil {
                        anchorPTS = au.ptsSeconds
                        wallStart = Date()
                    }
                    guard let anchor = anchorPTS, let wallAnchor = wallStart else { continue }
                    buffered = max(0, au.ptsSeconds - anchor)
                    // 按 PTS 节拍喂帧：PTS 落点未到就睡
                    let target = wallAnchor.addingTimeInterval(au.ptsSeconds - anchor)
                    let wait = target.timeIntervalSinceNow
                    if wait > 0.005 {
                        try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                    }
                    decoder.feed(annexB: au.annexB)
                    let shown = floor(au.ptsSeconds - anchor)
                    if shown != Double(lastShownSecond) {
                        lastShownSecond = Int(shown)
                        elapsed = shown
                    }
                }
                if Task.isCancelled { return }
            }
            if !chunkBuf.isEmpty {
                for au in parser.feed(chunkBuf) {
                    decoder.feed(annexB: au.annexB)
                }
            }
            for au in parser.finish() {
                decoder.feed(annexB: au.annexB)
            }
            playing = false
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
            playing = false
        }
    }
}
