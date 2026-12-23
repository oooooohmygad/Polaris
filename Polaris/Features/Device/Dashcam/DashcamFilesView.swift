import SwiftUI
import AVKit

/// 记录仪回放页（参考官方「设备文件」）：
/// 文件列表（Qz: /app/getfilelist JSON / Ly: CGI 3015）→ 网格缩略图布局 +
/// 分类筛选（全部/视频/照片/紧急）。点开：.ts 走自研 TS 解封装回放，
/// .mp4/.mov 下载后 AVPlayer，照片直接预览并可存相册。
struct DashcamFileItem: Identifiable, Hashable {
    let name: String
    let path: String
    var folder: String = "loop"
    var sizeBytes: Int64 = 0

    var id: String { path }

    var isPhoto: Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg")
    }

    /// 紧急/碰撞录像（event / emr 目录）
    var isEmergency: Bool { folder == "event" || folder == "emr" }

    @MainActor
    var streamURL: URL? {
        if path.lowercased().hasPrefix("http") { return URL(string: path) }
        let clean = path.hasPrefix("/") ? String(path.dropFirst()) : path
        let host = DashcamStore.shared.host
        guard !host.isEmpty else { return nil }
        return URL(string: "http://\(host)/\(clean)")
    }
}

enum DashcamFileFilter: String, CaseIterable {
    case all = "全部"
    case video = "视频"
    case photo = "照片"
    case emergency = "紧急"

    func matches(_ item: DashcamFileItem) -> Bool {
        switch self {
        case .all: return true
        case .video: return !item.isPhoto
        case .photo: return item.isPhoto
        case .emergency: return item.isEmergency
        }
    }
}

@MainActor
final class DashcamFilesStore: ObservableObject {
    @Published private(set) var items: [DashcamFileItem] = []
    @Published private(set) var loading = false
    @Published private(set) var message = ""

    private let store = DashcamStore.shared
    /// 媒体文件路径正则：对 XML（Ly 3015）与 JSON（Qz getfilelist）都按子串提取
    private static let mediaPattern = try? NSRegularExpression(
        pattern: "[A-Za-z0-9_\\-./\\\\:]+\\.(?:mp4|mov|ts|jpg|jpeg)",
        options: [.caseInsensitive])

    func load() async {
        loading = true
        message = ""
        defer { loading = false }
        var collected: [(path: String, folder: String)] = []
        if store.scheme == "Qz", !store.host.isEmpty {
            // 官方 ready2RemoteFile 序列：停录像 → 进回放模式，列表才有效
            _ = await store.rawPost("/app/setparamvalue?param=rec&value=0")
            _ = await store.rawPost("/app/playback?param=enter")
            // 官方分类：loop=循环录像 event=紧急 emr=碰撞；photo 兜底
            for folder in ["loop", "event", "emr", "photo"] {
                let (ok, body) = await store.rawGet("/app/getfilelist?folder=\(folder)&start=0&end=99999")
                if ok {
                    for path in Self.parsePaths(from: body) {
                        collected.append((path, folder))
                    }
                }
            }
            // 官方 leaveRemoteFile：退出回放与录像模式（回直播时 startLive 会重新 enterrecorder）
            _ = await store.rawPost("/app/playback?param=exit")
            _ = await store.rawPost("/app/exitrecorder")
        } else {
            let (res, status) = await store.send(3015)
            if !res.ok, res.raw.isEmpty {
                message = "文件列表获取失败（HTTP=\(status)）"
            }
            for path in Self.parsePaths(from: res.raw) {
                collected.append((path, "loop"))
            }
        }
        // 去重：同名文件可能出现在多个目录，按路径唯一
        var seen = Set<String>()
        items = collected
            .filter { seen.insert($0.path).inserted }
            .map { path, folder in
                DashcamFileItem(name: path.split(separator: "/").last.map(String.init) ?? path,
                                path: path, folder: folder)
            }
            .sorted { $0.name > $1.name }
        if items.isEmpty, message.isEmpty {
            message = store.isConnected ? "未在 SD 卡上找到视频/照片文件" : "未连接记录仪"
        }
    }

    static func parsePaths(from text: String) -> [String] {
        guard let regex = mediaPattern else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        let matches = regex.matches(in: text, options: [], range: range)
        var results: [String] = []
        for match in matches {
            guard let matchRange = Range(match.range, in: text) else { continue }
            let raw = String(text[matchRange])
            // 排除 URL 的 host 段（http://192.168.169.1/... 会把 192.168.169.1/ 一起抓进来）
            var path = raw
            if let schemeRange = raw.range(of: "://") {
                path = String(raw[schemeRange.upperBound...])
                if let slash = path.firstIndex(of: "/") { path = String(path[slash...]) }
            }
            path = path.trimmingCharacters(in: CharacterSet(charactersIn: "\"' \t\\"))
            guard !path.isEmpty else { continue }
            results.append(path)
        }
        return results
    }

    func delete(_ item: DashcamFileItem) async {
        let ok = await store.deleteFile(item.path)
        if ok {
            items.removeAll { $0.id == item.id }
        }
    }
}

/// 回放列表（网格缩略图布局，参考官方「设备文件」页）
struct DashcamFilesView: View {
    @StateObject private var files = DashcamFilesStore()
    @StateObject private var thumbs = DashcamThumbnailStore.shared
    @State private var filter: DashcamFileFilter = .all
    @State private var playingItem: DashcamFileItem?
    @State private var deleteTarget: DashcamFileItem?
    @Environment(\.dismiss) private var dismiss

    private let accent = AppleProColors.action
    private var filteredItems: [DashcamFileItem] {
        files.items.filter { filter.matches($0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            filterBar
            if files.items.isEmpty {
                emptyState
            } else {
                fileGrid
            }
        }
        .background(Theme.groupedBackground)
        .navigationTitle("设备文件")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("刷新") { Task { await files.load() } }
                    .scaledFont(14, weight: .semibold)
                    .foregroundStyle(accent)
                    .disabled(files.loading)
            }
        }
        .task { await files.load() }
        .sheet(item: $playingItem) { item in
            NavigationStack { DashcamPlayerView(item: item) }
        }
        .confirmationDialog(
            "删除 \(deleteTarget?.name ?? "")？",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let target = deleteTarget {
                    Task { await files.delete(target) }
                }
                deleteTarget = nil
            }
            Button("取消", role: .cancel) { deleteTarget = nil }
        } message: {
            Text("文件将从记录仪 SD 卡上永久删除")
        }
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            ForEach(DashcamFileFilter.allCases, id: \.self) { option in
                Button {
                    filter = option
                } label: {
                    Text(option.rawValue)
                        .scaledFont(13, weight: filter == option ? .bold : .medium)
                        .appleProSelection(filter == option)
                }
                .accessibilityAddTraits(filter == option ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var fileGrid: some View {
        ScrollView(showsIndicators: false) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 10)], spacing: 14) {
                ForEach(filteredItems) { item in
                    gridCell(item: item)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 40)
        }
    }

    private func gridCell(item: DashcamFileItem) -> some View {
        Button {
            playingItem = item
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                thumbView(item)
                Text(item.name)
                    .scaledFont(11, weight: .medium, design: .monospaced)
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .buttonStyle(PressableStyle(scale: 0.94, brightness: 0))
        .contextMenu {
            Button(role: .destructive) {
                deleteTarget = item
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func thumbView(_ item: DashcamFileItem) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.black)
                .aspectRatio(16 / 9, contentMode: .fit)
            if let image = thumbs.thumbnail(for: item) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            } else if thumbs.loadingKeys.contains(item.name) {
                ProgressView()
                    .tint(.white)
            } else {
                Image(systemName: item.isPhoto ? "photo" : "video.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(item.isPhoto ? Theme.brand : accent)
            }
            // 角标：紧急左上红标 / 视频右下播放标
            if item.isEmergency {
                Text("紧急")
                    .scaledFont(11, weight: .bold)
                    .foregroundStyle(AppleProColors.onAction)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(AppleProColors.danger, in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(6)
            }
            if !item.isPhoto {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(6)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: files.loading ? "arrow.triangle.2.circlepath" : "folder")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(files.loading ? accent : Theme.secondary)
            Text(files.loading ? "正在读取 SD 卡文件列表…" : (files.message.isEmpty ? "暂无文件" : files.message))
                .scaledFont(13)
                .foregroundStyle(Theme.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// 回放页：.ts 自研解封装回放 / .mp4 下载后 AVPlayer / 照片直接预览
struct DashcamPlayerView: View {
    let item: DashcamFileItem

    var body: some View {
        Group {
            if item.isPhoto {
                DashcamPhotoPlayer(item: item)
            } else if item.name.lowercased().hasSuffix(".ts") {
                DashcamTSPlayerView(item: item)
            } else {
                DashcamDownloadPlayer(item: item)
            }
        }
        .background(Theme.groupedBackground)
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 照片：远端直显 + 保存相册
struct DashcamPhotoPlayer: View {
    let item: DashcamFileItem
    @State private var saveState = ""

    var body: some View {
        VStack(spacing: 12) {
            AsyncImage(url: item.streamURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                case .failure:
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 34))
                        .foregroundStyle(Theme.secondary)
                default:
                    ProgressView("加载中…")
                }
            }
            .frame(maxHeight: 420)
            .padding(.horizontal, 14)
            Button {
                savePhoto()
            } label: {
                Label("保存到相册", systemImage: "square.and.arrow.down")
                    .scaledFont(14, weight: .bold)
                    .foregroundStyle(AppleProColors.onAction)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
                    .background(Theme.brand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .padding(.horizontal, 14)
            if !saveState.isEmpty {
                Text(saveState)
                    .scaledFont(12)
                    .foregroundStyle(Theme.brand)
            }
            Spacer()
        }
        .padding(.top, 16)
    }

    @MainActor
    private func savePhoto() {
        guard let url = item.streamURL else { return }
        saveState = "下载中…"
        Task {
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 60
                let (data, _) = try await URLSession.shared.data(for: request)
                guard let image = UIImage(data: data) else {
                    saveState = "下载失败：不是有效图片"
                    return
                }
                UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                saveState = "已保存到相册"
            } catch {
                saveState = "下载失败：\(error.localizedDescription)"
            }
        }
    }
}

/// .ts 回放：自研解封装，边下边解边播
struct DashcamTSPlayerView: View {
    let item: DashcamFileItem
    @StateObject private var playback = DashcamTSPlayback()

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.black)
                    .aspectRatio(16 / 9, contentMode: .fit)
                DashcamLiveView(decoder: playback.decoder, isLive: playback.started && playback.playing)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                if !playback.started, playback.error == nil {
                    ProgressView("连接设备拉流…")
                        .tint(.white)
                }
                if let error = playback.error {
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 24))
                        Text(error)
                            .scaledFont(12)
                            .multilineTextAlignment(.center)
                    }
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(20)
                }
            }
            .padding(.horizontal, 14)

            HStack(spacing: 14) {
                Button {
                    playback.togglePause()
                } label: {
                    Image(systemName: playback.playing ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(Theme.label)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(playback.playing ? "暂停播放" : "继续播放")
                .disabled(playback.error != nil || !playback.started)
                VStack(alignment: .leading, spacing: 2) {
                    Text("已播 \(Self.timeString(playback.elapsed))")
                        .scaledFont(13, weight: .semibold, design: .monospaced)
                        .foregroundStyle(Theme.label)
                    Text("已缓冲 \(Self.timeString(playback.buffered))")
                        .scaledFont(11, design: .monospaced)
                        .foregroundStyle(Theme.tertiary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)

            Text("边下边播（约实时速度），暂不支持拖动进度")
                .scaledFont(11)
                .foregroundStyle(Theme.tertiary)
                .padding(.horizontal, 14)
            Spacer()
        }
        .padding(.top, 16)
        .onAppear {
            if let url = item.streamURL {
                playback.start(url: url)
            } else {
                playback.error = "无效的文件地址"
            }
        }
        .onDisappear {
            playback.stop()
        }
    }

    private static func timeString(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

/// .mp4/.mov：下载到本地临时文件后 AVPlayer 播放（可拖动，带下载进度）
struct DashcamDownloadPlayer: View {
    let item: DashcamFileItem
    @State private var player: AVPlayer?
    @State private var progress: Double = 0
    @State private var error: String?
    @State private var localURL: URL?

    var body: some View {
        VStack(spacing: 14) {
            if let player {
                VideoPlayer(player: player)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.horizontal, 14)
            } else if let error {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 30))
                        .foregroundStyle(AppleProColors.warning)
                    Text(error)
                        .scaledFont(12)
                        .multilineTextAlignment(.center)
                }
                .padding(20)
            } else {
                VStack(spacing: 10) {
                    ProgressView(value: progress)
                        .padding(.horizontal, 40)
                    Text("下载中 \(Int(progress * 100))%")
                        .scaledFont(12, design: .monospaced)
                        .foregroundStyle(Theme.secondary)
                }
                .padding(.top, 120)
            }
            Spacer()
        }
        .padding(.top, 16)
        .task {
            await downloadAndPlay()
        }
        .onDisappear {
            player?.pause()
            if let localURL {
                try? FileManager.default.removeItem(at: localURL)
            }
        }
    }

    @MainActor
    private func downloadAndPlay() async {
        guard let url = item.streamURL else {
            error = "无效的文件地址"
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent("dashcam-" + item.name)
        let downloader = DashcamDownloadDelegate(destination: target) { fraction in
            Task { @MainActor in progress = fraction }
        }
        do {
            let fileURL = try await downloader.download(request)
            localURL = fileURL
            let avPlayer = AVPlayer(url: fileURL)
            player = avPlayer
            avPlayer.play()
        } catch let downloadError as DashcamDownloadError {
            self.error = downloadError.errorDescription ?? "下载失败"
        } catch {
            self.error = "下载失败：\(error.localizedDescription)"
        }
    }
}

/// mp4 下载错误（文案与原先的内联提示保持一致）。
private enum DashcamDownloadError: LocalizedError {
    case httpStatus(Int)
    case incomplete

    var errorDescription: String? {
        switch self {
        case .httpStatus(let code): return "设备返回 HTTP \(code)"
        case .incomplete: return "下载未完成"
        }
    }
}

/// 把下载字节写盘交给 URLSession 的后台 delegate 线程：主线程只接收按 1% 节流的进度，
/// 不再逐字节 `write` / 逐字节刷新 `@State`。
private final class DashcamDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let destination: URL
    private let onProgress: (Double) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var result: Result<URL, Error>?
    private var lastPercent = -1
    private var session: URLSession?
    private var task: URLSessionDownloadTask?

    init(destination: URL, onProgress: @escaping (Double) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
    }

    func download(_ request: URLRequest) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                self.continuation = continuation
                let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
                self.session = session
                let task = session.downloadTask(with: request)
                self.task = task
                task.resume()
                if Task.isCancelled { task.cancel() }
            }
        } onCancel: {
            task?.cancel()
        }
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        let percent = min(100, Int(fraction * 100))
        guard percent != lastPercent else { return }
        lastPercent = percent
        onProgress(fraction)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            result = .failure(DashcamDownloadError.httpStatus(http.statusCode))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            result = .success(destination)
        } catch {
            result = .failure(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        guard let continuation else { return }
        self.continuation = nil
        if let error {
            continuation.resume(throwing: error)
        } else if let result {
            continuation.resume(with: result)
        } else {
            continuation.resume(throwing: DashcamDownloadError.incomplete)
        }
    }
}
