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
    @StateObject private var downloads = DashcamDownloadCenter.shared
    @State private var filter: DashcamFileFilter = .all
    @State private var playingItem: DashcamFileItem?
    @State private var deleteTarget: DashcamFileItem?
    @State private var shareItem: DashcamShareItem?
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
        .sheet(item: $shareItem) { item in
            DashcamShareSheet(url: item.url)
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { !downloads.notice.isEmpty },
                set: { if !$0 { downloads.notice = "" } }
            )
        ) {
            Button("好", role: .cancel) { downloads.notice = "" }
        } message: {
            Text(downloads.notice)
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
            if downloads.localURL(for: item) != nil {
                Button {
                    Task { await downloads.saveToAlbum(item) }
                } label: {
                    Label("保存到相册", systemImage: "photo.on.rectangle")
                }
                if let share = downloads.shareURL(for: item) {
                    Button {
                        shareItem = DashcamShareItem(url: share)
                    } label: {
                        Label("分享 / 存到文件", systemImage: "square.and.arrow.up")
                    }
                }
            } else if case .downloading = downloads.state(for: item) {
                Button {
                    downloads.cancel(item)
                } label: {
                    Label("取消下载", systemImage: "xmark.circle")
                }
            } else if case .queued = downloads.state(for: item) {
                Button {
                    downloads.cancel(item)
                } label: {
                    Label("取消排队", systemImage: "xmark.circle")
                }
            } else {
                Button {
                    downloads.enqueue(item)
                } label: {
                    Label("下载到本地", systemImage: "arrow.down.circle")
                }
            }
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
            if case .downloading(let received, let total) = downloads.state(for: item) {
                let text = total > 0 ? "\(min(100, Int(Double(received) / Double(total) * 100)))%" : "\(max(1, received / 1024))KB"
                Text(text)
                    .scaledFont(11, weight: .bold, design: .monospaced)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.65), in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(6)
            } else if downloads.localURL(for: item) != nil {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(AppleProColors.charge)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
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

/// 分享面板 Identifiable 包装
private struct DashcamShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

/// 回放页：.ts 自研解封装回放 / .mp4 下载后 AVPlayer / 照片直接预览
struct DashcamPlayerView: View {
    let item: DashcamFileItem
    @StateObject private var downloads = DashcamDownloadCenter.shared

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
        .alert(
            "提示",
            isPresented: Binding(
                get: { !downloads.notice.isEmpty },
                set: { if !$0 { downloads.notice = "" } }
            )
        ) {
            Button("好", role: .cancel) { downloads.notice = "" }
        } message: {
            Text(downloads.notice)
        }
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

/// .ts 回放：自研解封装，边下边解边播 + 全屏 + 下载/相册/分享
struct DashcamTSPlayerView: View {
    let item: DashcamFileItem
    @StateObject private var playback = DashcamTSPlayback()
    @StateObject private var downloads = DashcamDownloadCenter.shared
    @State private var showFullscreen = false
    @State private var shareItem: DashcamShareItem?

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
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        DashcamFullscreenOrientation.expandButton(isFullscreen: false) {
                            showFullscreen = true
                        }
                        .disabled(!playback.started)
                    }
                }
                .padding(8)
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
                Button {
                    if downloads.localURL(for: item) != nil {
                        Task { await downloads.saveToAlbum(item) }
                    } else {
                        downloads.enqueue(item)
                    }
                } label: {
                    Label(downloads.localURL(for: item) != nil ? "存相册" : "下载",
                          systemImage: "square.and.arrow.down")
                        .scaledFont(12, weight: .semibold)
                        .foregroundStyle(Theme.brand)
                        .frame(minHeight: 44)
                }
                if let share = downloads.shareURL(for: item) {
                    Button {
                        shareItem = DashcamShareItem(url: share)
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.brand)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("分享视频")
                }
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
        .fullScreenCover(isPresented: $showFullscreen) {
            DashcamTSFullscreenView(playback: playback)
        }
        .sheet(item: $shareItem) { target in
            DashcamShareSheet(url: target.url)
        }
    }

    fileprivate static func timeString(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

/// .ts 回放全屏（横屏黑底）：共享 playback 对象
struct DashcamTSFullscreenView: View {
    @ObservedObject var playback: DashcamTSPlayback

    var body: some View {
        DashcamFullscreenScaffold {
            DashcamLiveView(decoder: playback.decoder, isLive: playback.started)
        } controls: {
            HStack(spacing: 14) {
                Button {
                    playback.togglePause()
                } label: {
                    Image(systemName: playback.playing ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(playback.playing ? "暂停播放" : "继续播放")
                Text("已播 \(DashcamTSPlayerView.timeString(playback.elapsed))")
                    .scaledFont(12, weight: .semibold, design: .monospaced)
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
            }
        }
    }
}

/// .mp4/.mov：AVPlayer 直读远端或 DashcamHTTPChunkStream 分块下载到本地后播放 + 全屏/相册/分享
struct DashcamDownloadPlayer: View {
    let item: DashcamFileItem
    @StateObject private var downloads = DashcamDownloadCenter.shared
    @State private var player: AVPlayer?
    @State private var progress: Double = 0
    @State private var error: String?
    @State private var localURL: URL?
    @State private var showFullscreen = false
    @State private var shareItem: DashcamShareItem?
    @State private var stream: DashcamHTTPChunkStream?

    var body: some View {
        VStack(spacing: 14) {
            if let player {
                VideoPlayer(player: player)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        DashcamFullscreenOrientation.expandButton(isFullscreen: false) {
                            showFullscreen = true
                        }
                        .padding(8)
                    }
                    .padding(.horizontal, 14)
                HStack(spacing: 12) {
                    Button {
                        if downloads.localURL(for: item) != nil {
                            Task { await downloads.saveToAlbum(item) }
                        } else if let localURL {
                            Task {
                                let err = await DashcamPhotoSaver.saveMedia(localURL)
                                downloads.notice = err ?? "已保存到相册"
                            }
                        } else {
                            downloads.enqueue(item)
                        }
                    } label: {
                        Label("保存到相册", systemImage: "square.and.arrow.down")
                            .scaledFont(13, weight: .semibold)
                            .foregroundStyle(AppleProColors.onAction)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 44)
                            .background(Theme.brand, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    if let target = localURL ?? downloads.shareURL(for: item) {
                        Button {
                            shareItem = DashcamShareItem(url: target)
                        } label: {
                            Label("分享", systemImage: "square.and.arrow.up")
                                .scaledFont(13, weight: .semibold)
                                .foregroundStyle(Theme.brand)
                                .padding(.horizontal, 16)
                                .frame(minHeight: 44)
                                .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }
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
            stream?.cancel()
            stream = nil
            player?.pause()
            if let localURL {
                try? FileManager.default.removeItem(at: localURL)
            }
        }
        .fullScreenCover(isPresented: $showFullscreen) {
            if let player {
                VideoPlayer(player: player)
                    .background(Color.black.ignoresSafeArea())
                    .overlay(alignment: .topLeading) {
                        Button {
                            showFullscreen = false
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .background(Color.black.opacity(0.5), in: Circle())
                        }
                        .buttonStyle(PressableStyle(scale: 0.9, brightness: 0))
                        .accessibilityLabel("关闭全屏")
                        .padding(12)
                    }
                    .onAppear { DashcamFullscreenOrientation.setLandscape(true) }
                    .onDisappear { DashcamFullscreenOrientation.setLandscape(false) }
            }
        }
        .sheet(item: $shareItem) { target in
            DashcamShareSheet(url: target.url)
        }
    }

    @MainActor
    private func downloadAndPlay() async {
        guard let url = item.streamURL else {
            error = "无效的文件地址"
            return
        }
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent("dashcam-" + item.name)
        try? FileManager.default.removeItem(at: target)
        let httpStream = DashcamHTTPChunkStream()
        self.stream = httpStream
        let expected = item.sizeBytes
        FileManager.default.createFile(atPath: target.path, contents: nil)
        guard let output = try? FileHandle(forWritingTo: target) else {
            error = "无法创建临时文件"
            self.stream = nil
            return
        }
        defer {
            try? output.close()
            self.stream = nil
        }
        do {
            let status = try await httpStream.open(url: url, timeout: 30)
            guard status == 200 else {
                httpStream.cancel()
                error = "设备返回 HTTP \(status)"
                return
            }
            var received: Int64 = 0
            while let chunk = try await httpStream.nextChunk() {
                if Task.isCancelled { httpStream.cancel(); return }
                try output.write(contentsOf: chunk)
                received += Int64(chunk.count)
                if expected > 0 {
                    progress = min(1.0, Double(received) / Double(expected))
                }
            }
            guard received > 0 else {
                error = "下载未完成"
                return
            }
        } catch {
            httpStream.cancel()
            self.error = "下载失败：\(error.localizedDescription)"
            return
        }
        localURL = target
        let avPlayer = AVPlayer(url: target)
        player = avPlayer
        avPlayer.play()
    }
}
