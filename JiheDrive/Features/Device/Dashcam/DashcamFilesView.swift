import SwiftUI
import AVKit

/// 记录仪回放页（参考官方「设备文件」）：
/// 文件列表（Qz: /app/getfilelist JSON / Ly: CGI 3015）→ 卡片行列表 + 分类筛选（全部/视频/照片/紧急）。
/// 点开：.ts 走自研 TS 解封装即时回放，.mp4/.mov 优先 AVPlayer 直读远端（失败回退分块下载），照片直接预览并可存相册。
struct DashcamFileItem: Identifiable, Hashable {
    let name: String
    let path: String
    var folder: String = "loop"
    /// 录像时长（秒，Qz getfilelist duration 字段）
    var duration: Int = 0
    /// 文件大小（字节，Qz getfilelist size 字段）
    var sizeBytes: Int64 = 0
    /// 拍摄时间（Qz getfilelist createtime 字段，解析失败时从文件名推算）
    var createTime: Date?

    var id: String { path }

    var isPhoto: Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg")
    }

    /// 紧急/碰撞录像：官方 kVideoWarningType 对应 emr 目录（QzIC 实锤）
    var isEmergency: Bool { folder == "emr" }

    @MainActor
    var streamURL: URL? {
        if path.lowercased().hasPrefix("http") { return URL(string: path) }
        var clean = path.replacingOccurrences(of: "\\", with: "/")
        // Ly 列表路径带盘符前缀（A:/Novatek/...），换成本机地址
        if let range = clean.range(of: "^[A-Za-z]:", options: .regularExpression) {
            clean = String(clean[range.upperBound...])
        }
        clean = clean.hasPrefix("/") ? String(clean.dropFirst()) : clean
        let host = DashcamStore.shared.host
        guard !host.isEmpty, !clean.isEmpty else { return nil }
        let encoded = clean.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? clean
        return URL(string: "http://\(host)/\(encoded)")
    }

    /// 时长展示：1:23 / 1:02:03
    var durationText: String {
        guard !isPhoto, duration > 0 else { return "" }
        if duration >= 3600 {
            return String(format: "%d:%02d:%02d", duration / 3600, (duration % 3600) / 60, duration % 60)
        }
        return String(format: "%02d:%02d", duration / 60, duration % 60)
    }

    var sizeText: String {
        guard sizeBytes > 0 else { return "" }
        if sizeBytes >= 1_073_741_824 { return String(format: "%.1f GB", Double(sizeBytes) / 1_073_741_824) }
        if sizeBytes >= 1_048_576 { return String(format: "%.1f MB", Double(sizeBytes) / 1_048_576) }
        return String(format: "%.0f KB", Double(sizeBytes) / 1024)
    }

    var timeText: String? {
        guard let createTime else { return nil }
        return Self.timeFormatter.string(from: createTime)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()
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
    @Published private(set) var loadingMore = false
    @Published private(set) var hasMore = false
    @Published private(set) var message = ""

    private let store = DashcamStore.shared
    private var seenPaths = Set<String>()
    /// loop 目录分页游标：官方 getFileList/getMoreFileList 的 start/end 是目录内文件序号，每页 100 条
    ///（QzIC 实锤：首页 start=0&end=99，续页 start=end+1&end=end+101）
    private var loopNextStart = 0
    static let pageSize = 100

    /// 媒体文件路径正则：对 XML（Ly 3015）与非 JSON 响应按子串提取
    private static let mediaPattern = try? NSRegularExpression(
        pattern: "[A-Za-z0-9_\\-./\\\\:]+\\.(?:mp4|mov|ts|jpg|jpeg)",
        options: [.caseInsensitive])

    func load() async {
        guard !loading else { return }
        loading = true
        message = ""
        defer { loading = false }
        var collected: [DashcamFileItem] = []
        var freshSeen = Set<String>()
        var nextStart = 0
        var more = false
        if store.scheme == "Qz", !store.host.isEmpty {
            // 官方 ready2RemoteFile：停录像 → 进回放模式后列表才有效；
            // 整段原子化，防止详情页遗留的停流序列插队退出回放模式
            await store.withQzFileSession {
                // 循环录像分页（官方 100/页）；紧急/照片目录官方直接全量拉（end=99999）
                let loop = await self.fetchQzItems("loop", start: 0, end: DashcamFilesStore.pageSize - 1)
                if loop.count >= DashcamFilesStore.pageSize {
                    nextStart = loop.count
                    more = true
                }
                for item in loop where freshSeen.insert(item.path).inserted {
                    collected.append(item)
                }
                let emr = await self.fetchQzItems("emr", start: 0, end: 99999)
                for item in emr where freshSeen.insert(item.path).inserted {
                    collected.append(item)
                }
                let event = await self.fetchQzItems("event", start: 0, end: 99999)
                for item in event where freshSeen.insert(item.path).inserted {
                    collected.append(item)
                }
                let photo = await self.fetchQzItems("photo", start: 0, end: 99999)
                for item in photo where freshSeen.insert(item.path).inserted {
                    collected.append(item)
                }
            }
        } else {
            let (res, status) = await store.send(3015)
            if !res.ok, res.raw.isEmpty {
                message = "文件列表获取失败（HTTP=\(status)）"
            }
            let lyItems = Self.parsePaths(from: res.raw).map {
                DashcamFileItem(name: Self.lastComponent($0), path: $0, folder: "loop")
            }
            for item in lyItems where freshSeen.insert(item.path).inserted {
                collected.append(item)
            }
        }
        // 拉取完成再整体替换：下拉刷新时旧列表不闪空
        seenPaths = freshSeen
        loopNextStart = nextStart
        hasMore = more
        items = collected.sorted { $0.name > $1.name }
        if items.isEmpty, message.isEmpty {
            message = store.isConnected ? "未在 SD 卡上找到视频/照片文件" : "未连接记录仪"
        }
    }

    /// 上拉加载更多：续拉 loop 目录下一页（官方 getMoreFileList 同款游标）
    func loadMore() async {
        guard hasMore, !loadingMore, !loading, store.scheme == "Qz", !store.host.isEmpty else { return }
        loadingMore = true
        defer { loadingMore = false }
        let start = loopNextStart
        var fresh: [DashcamFileItem] = []
        await store.withQzFileSession {
            fresh = await self.fetchQzItems("loop", start: start, end: start + DashcamFilesStore.pageSize - 1)
        }
        if fresh.count >= DashcamFilesStore.pageSize {
            loopNextStart = start + fresh.count
            hasMore = true
        } else {
            hasMore = false
        }
        for item in fresh where seenPaths.insert(item.path).inserted {
            items.append(item)
        }
        items.sort { $0.name > $1.name }
    }

    private func fetchQzItems(_ folder: String, start: Int, end: Int) async -> [DashcamFileItem] {
        let (ok, body) = await store.rawGet("/app/getfilelist?folder=\(folder)&start=\(start)&end=\(end)", timeout: 20)
        guard ok else { return [] }
        return Self.parseQzJSON(body, folder: folder)
    }

    /// Qz /app/getfilelist 结构化解析（官方 QzIC.handleFileType 同款字段）：
    /// {"result":0,"info":[{"folder":"loop","files":[{"name":"/loop/x.ts","duration":60,"size":...,"createtime":...,"type":...}]}]}
    /// 响应不是 JSON 时退回正则抽路径（老固件兼容）。
    static func parseQzJSON(_ body: String, folder: String) -> [DashcamFileItem] {
        guard let data = body.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return parsePaths(from: body).map {
                DashcamFileItem(name: lastComponent($0), path: $0, folder: folder)
            }
        }
        var groups: [[String: Any]] = []
        if let array = object["info"] as? [[String: Any]] {
            groups = array
        } else if let single = object["info"] as? [String: Any] {
            groups = [single]
        }
        var result: [DashcamFileItem] = []
        for group in groups {
            let groupFolder = (group["folder"] as? String) ?? folder
            guard let files = group["files"] as? [[String: Any]] else { continue }
            for file in files {
                guard let rawPath = file["name"] as? String, !rawPath.isEmpty else { continue }
                var fullPath = rawPath
                // 个别固件 name 只给文件名：补上目录前缀（官方按完整路径直拼 host）
                if !fullPath.hasPrefix("/"), !fullPath.contains(":"), !fullPath.contains("\\") {
                    fullPath = "/\(groupFolder)/\(fullPath)"
                }
                let name = lastComponent(fullPath)
                result.append(DashcamFileItem(
                    name: name,
                    path: fullPath,
                    folder: groupFolder,
                    duration: intValue(file["duration"]),
                    sizeBytes: int64Value(file["size"]),
                    createTime: date(fromEpoch: int64Value(file["createtime"]), name: name)))
            }
        }
        return result
    }

    private static func intValue(_ value: Any?) -> Int {
        if let value = value as? Int { return value }
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text.trimmingCharacters(in: .whitespaces)) ?? 0 }
        return 0
    }

    private static func int64Value(_ value: Any?) -> Int64 {
        if let value = value as? Int64 { return value }
        if let value = value as? Int { return Int64(value) }
        if let number = value as? NSNumber { return number.int64Value }
        if let text = value as? String { return Int64(text.trimmingCharacters(in: .whitespaces)) ?? 0 }
        return 0
    }

    /// 拍摄时间：createtime 兼容秒/毫秒时间戳；无效时从文件名（20251221_153000）推
    static func date(fromEpoch raw: Int64, name: String) -> Date? {
        if raw > 1_000_000_000_000 {
            let date = Date(timeIntervalSince1970: TimeInterval(raw) / 1000)
            if date.timeIntervalSince1970 > 946_684_800 { return date }
        } else if raw > 946_684_800 {
            return Date(timeIntervalSince1970: TimeInterval(raw))
        }
        return dateFromName(name)
    }

    private static let nameDatePattern = try? NSRegularExpression(
        pattern: "(\\d{4})(\\d{2})(\\d{2})[_-]?(\\d{2})(\\d{2})(\\d{2})")

    static func dateFromName(_ name: String) -> Date? {
        guard let regex = nameDatePattern else { return nil }
        let range = NSRange(name.startIndex..., in: name)
        guard let match = regex.firstMatch(in: name, options: [], range: range),
              match.numberOfRanges >= 7,
              let r1 = Range(match.range(at: 1), in: name),
              let r2 = Range(match.range(at: 2), in: name),
              let r3 = Range(match.range(at: 3), in: name),
              let r4 = Range(match.range(at: 4), in: name),
              let r5 = Range(match.range(at: 5), in: name),
              let r6 = Range(match.range(at: 6), in: name) else { return nil }
        var components = DateComponents()
        components.year = Int(name[r1])
        components.month = Int(name[r2])
        components.day = Int(name[r3])
        components.hour = Int(name[r4])
        components.minute = Int(name[r5])
        components.second = Int(name[r6])
        return Calendar(identifier: .gregorian).date(from: components)
    }

    static func lastComponent(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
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
            seenPaths.remove(item.path)
        }
    }
}

/// 系统分享面板的待分享项（sheet(item:) 用）
struct DashcamShareItem: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// 回放列表（卡片行布局：缩略图 + 文件名/时长/大小/时间，上拉自动加载更多）
struct DashcamFilesView: View {
    @StateObject private var files = DashcamFilesStore()
    @StateObject private var thumbs = DashcamThumbnailStore.shared
    @StateObject private var downloads = DashcamDownloadCenter.shared
    @State private var filter: DashcamFileFilter = .all
    @State private var playingItem: DashcamFileItem?
    @State private var deleteTarget: DashcamFileItem?
    @State private var shareItem: DashcamShareItem?

    private let accent = Theme.label

    private var filteredItems: [DashcamFileItem] {
        files.items.filter { filter.matches($0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            filterBar
            content
        }
        .background(Theme.groupedBackground)
        .navigationTitle("设备文件")
        .navigationBarTitleDisplayMode(.inline)
        .task { await files.load() }
        .onAppear { DashcamStore.shared.setFileSession(true) }
        .onDisappear { DashcamStore.shared.setFileSession(false) }
        // 点开文件：推送页面（不用 sheet 弹窗）
        .navigationDestination(item: $playingItem) { item in
            DashcamPlayerView(item: item)
        }
        // 下载完成后的分享面板（存到「文件」/ AirDrop 等）
        .sheet(item: $shareItem) { item in
            DashcamShareSheet(url: item.url)
        }
        // 保存相册 / 转封装结果提示
        .alert(
            "提示",
            isPresented: Binding(
                get: { !downloads.notice.isEmpty },
                set: { if !$0 { downloads.notice = "" } }
            )
        ) {
            Button("好", role: .cancel) {}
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

    // MARK: - 筛选栏

    private var filterBar: some View {
        HStack(spacing: 8) {
            ForEach(DashcamFileFilter.allCases, id: \.self) { option in
                let count = files.items.filter { option.matches($0) }.count
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { filter = option }
                } label: {
                    HStack(spacing: 4) {
                        Text(option.rawValue)
                            .font(.system(size: 13, weight: filter == option ? .bold : .medium))
                        if count > 0 {
                            Text("\(count)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .opacity(filter == option ? 0.85 : 0.45)
                        }
                    }
                    .foregroundStyle(filter == option ? Theme.groupedBackground : Theme.label)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(filter == option ? accent : Theme.surface, in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(
                            Theme.separator.opacity(filter == option ? 0 : 0.25), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    // MARK: - 内容区

    @ViewBuilder
    private var content: some View {
        if files.loading, files.items.isEmpty {
            loadingState
        } else if files.items.isEmpty {
            emptyState
        } else {
            fileList
        }
    }

    private var fileList: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 10) {
                ForEach(filteredItems) { item in
                    rowCell(item: item)
                }
                footer
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 44)
        }
        .refreshable { await files.load() }
    }

    /// 列表尾部：加载中转圈 / 上拉续拉入口（滚到底自动触发）/ 已全部加载
    @ViewBuilder
    private var footer: some View {
        if files.loadingMore {
            HStack(spacing: 8) {
                ProgressView()
                Text("正在加载更多…")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondary)
            }
            .padding(.vertical, 14)
        } else if files.hasMore {
            Button {
                Task { await files.loadMore() }
            } label: {
                Text("上拉加载更多")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Theme.separator.opacity(0.25), lineWidth: 1)
                    )
            }
            .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
            .onAppear {
                // 列表滚到底自动续拉下一页（上拉加载更多）
                Task { await files.loadMore() }
            }
        } else if !filteredItems.isEmpty {
            Text("已加载全部 \(filteredItems.count) 个文件")
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiary)
                .padding(.vertical, 12)
        }
    }

    // MARK: - 列表行

    private func rowCell(item: DashcamFileItem) -> some View {
        Button {
            playingItem = item
        } label: {
            HStack(alignment: .center, spacing: 12) {
                thumbView(item)
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.name)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.label)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 6) {
                        if item.isEmergency {
                            tagBadge("紧急", color: Theme.red)
                        } else if item.isPhoto {
                            tagBadge("照片", color: Theme.brand)
                        }
                        if !item.durationText.isEmpty {
                            Text(item.durationText)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(Theme.secondary)
                        }
                        if !item.sizeText.isEmpty {
                            Text(item.sizeText)
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.secondary)
                        }
                    }
                    if let time = item.timeText {
                        Text(time)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.tertiary)
                    }
                }
                Spacer(minLength: 0)
                trailingState(for: item)
            }
            .padding(10)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Theme.separator.opacity(0.22), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressableStyle(scale: 0.985, brightness: 0))
        .contextMenu {
            downloadMenu(for: item)
            Button(role: .destructive) {
                deleteTarget = item
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    /// 行尾状态：下载中进度 / 已下载绿勾 / 排队 / 转封装中 / 失败红叹号，默认 chevron
    @ViewBuilder
    private func trailingState(for item: DashcamFileItem) -> some View {
        if let state = downloads.state(for: item) {
            switch state {
            case .queued:
                Image(systemName: "clock")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.tertiary)
            case .downloading(let received, let total):
                HStack(spacing: 4) {
                    ProgressView()
                        .controlSize(.mini)
                    if total > 0 {
                        Text("\(Int(Double(received) / Double(total) * 100))%")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.secondary)
                    }
                }
            case .downloaded:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.green)
            case .processing:
                ProgressView()
                    .controlSize(.mini)
            case .failed:
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.red)
            }
        } else if downloads.localURL(for: item) != nil {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(Theme.green)
        } else {
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.tertiary)
        }
    }

    /// 长按菜单的下载/保存/分享项
    @ViewBuilder
    private func downloadMenu(for item: DashcamFileItem) -> some View {
        if let state = downloads.state(for: item) {
            switch state {
            case .queued, .downloading:
                Button(role: .destructive) {
                    downloads.cancel(item)
                } label: {
                    Label("取消下载", systemImage: "xmark.circle")
                }
            case .downloaded, .processing:
                Button {
                    Task { await downloads.saveToAlbum(item) }
                } label: {
                    Label("保存到相册", systemImage: "square.and.arrow.down")
                }
                Button {
                    if let url = downloads.shareURL(for: item) {
                        shareItem = DashcamShareItem(url: url)
                    }
                } label: {
                    Label(item.isPhoto ? "分享" : "分享 / 存到文件", systemImage: "square.and.arrow.up")
                }
            case .failed:
                Button {
                    downloads.enqueue(item)
                } label: {
                    Label("重新下载", systemImage: "arrow.down.circle")
                }
            }
        } else if let local = downloads.localURL(for: item) {
            Button {
                Task { await downloads.saveToAlbum(item) }
            } label: {
                Label("保存到相册", systemImage: "square.and.arrow.down")
            }
            Button {
                shareItem = DashcamShareItem(url: downloads.shareURL(for: item) ?? local)
            } label: {
                Label(item.isPhoto ? "分享" : "分享 / 存到文件", systemImage: "square.and.arrow.up")
            }
        } else {
            Button {
                downloads.enqueue(item)
            } label: {
                Label("下载到本机", systemImage: "arrow.down.circle")
            }
        }
    }

    private func tagBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    private func thumbView(_ item: DashcamFileItem) -> some View {
        ZStack {
            Color.black
            if let image = thumbs.thumbnail(for: item) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if thumbs.loadingKeys.contains(item.name) {
                ProgressView()
                    .tint(.white)
            } else {
                Image(systemName: item.isPhoto ? "photo" : "video.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
            }
            if !item.isPhoto {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 17))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(5)
            }
        }
        .frame(width: 118, height: 66)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - 空态

    private var loadingState: some View {
        VStack(spacing: 10) {
            Spacer()
            ProgressView()
            Text("正在读取 SD 卡文件列表…")
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            ZStack {
                Circle()
                    .fill(Theme.surface)
                    .frame(width: 64, height: 64)
                    .overlay(Circle().strokeBorder(Theme.separator.opacity(0.22), lineWidth: 1))
                Image(systemName: "folder")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
            }
            Text(files.message.isEmpty ? "暂无文件" : files.message)
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
            Button {
                Task { await files.load() }
            } label: {
                Text("重新加载")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.label)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(Theme.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.separator.opacity(0.3), lineWidth: 1))
            }
            .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// 回放页分发：.ts 自研解封装即时回放 / .mp4 直读（失败回退下载）/ 照片直接预览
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

/// 照片：远端直显 + 保存相册（Qz 先进回放模式再下载，避免 AsyncImage 抢跑拿空图）
struct DashcamPhotoPlayer: View {
    let item: DashcamFileItem
    @State private var image: UIImage?
    @State private var loadError: String?
    @State private var saveState = ""

    var body: some View {
        VStack(spacing: 12) {
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                } else if let loadError {
                    VStack(spacing: 8) {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.system(size: 34))
                        Text(loadError)
                            .font(.system(size: 12))
                    }
                    .foregroundStyle(Theme.secondary)
                } else {
                    ProgressView("加载中…")
                }
            }
            .frame(maxHeight: 420)
            .padding(.horizontal, 14)
            Button {
                savePhoto()
            } label: {
                Label("保存到相册", systemImage: "square.and.arrow.down")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(image == nil ? Theme.surfaceAlt : Theme.brand,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .disabled(image == nil)
            .padding(.horizontal, 14)
            if !saveState.isEmpty {
                Text(saveState)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.brand)
            }
            Spacer()
        }
        .padding(.top, 16)
        .task {
            // 设备 HTTP 单连接：进播放器前把排队/在途的缩略图下载全取消，给文件流让路
            DashcamThumbnailStore.shared.cancelPending()
            DashcamStore.shared.setFileSession(true)
            await loadPhoto()
        }
        .onDisappear {
            DashcamStore.shared.setFileSession(false)
        }
    }

    private func loadPhoto() async {
        await DashcamStore.shared.beginQzPlayback()
        defer { Task { await DashcamStore.shared.endQzPlayback() } }
        guard let data = await DashcamStore.shared.downloadFileData(path: item.path, timeout: 60) else {
            loadError = "下载失败：设备无响应或路径无效"
            return
        }
        guard let decoded = UIImage(data: data) else {
            loadError = "下载失败：不是有效图片"
            return
        }
        image = decoded
    }

    private func savePhoto() {
        guard let image else { return }
        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
        saveState = "已保存到相册"
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            saveState = ""
        }
    }
}

/// .ts 回放：自研解封装，边收边解即时播（分块流 + PTS 节拍）
struct DashcamTSPlayerView: View {
    let item: DashcamFileItem
    @StateObject private var playback = DashcamTSPlayback()
    @State private var showFullscreen = false

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.black)
                    .aspectRatio(16 / 9, contentMode: .fit)
                // isLive 不含 playing：暂停时冻结最后一帧（置 false 会 flush 层导致黑屏）
                DashcamLiveView(decoder: playback.decoder, isLive: playback.started)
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
                            .font(.system(size: 12))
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
                }
                .disabled(playback.error != nil || !playback.started)
                VStack(alignment: .leading, spacing: 2) {
                    Text("已播 \(Self.timeString(playback.elapsed))")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.label)
                    Text("已缓冲 \(Self.timeString(playback.buffered))")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.tertiary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)

            Text("即点即播（边收边解，约实时速度）· 暂不支持拖动进度")
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiary)
                .padding(.horizontal, 14)
            Spacer()
        }
        .padding(.top, 16)
        .onAppear {
            // 拉文件流期间也算文件会话（暂停状态轮询，别插队打断下载）
            DashcamStore.shared.setFileSession(true)
            // 设备 HTTP 单连接：缩略图下载全取消，别跟视频流抢
            DashcamThumbnailStore.shared.cancelPending()
            guard let url = item.streamURL else {
                playback.error = "无效的文件地址"
                return
            }
            // Qz：拉文件流前先切回放模式（与列表同款前置）；Ly 免认证直读
            Task {
                await DashcamStore.shared.beginQzPlayback()
                playback.start(url: url)
            }
        }
        .onDisappear {
            playback.stop()
            DashcamStore.shared.setFileSession(false)
            Task { await DashcamStore.shared.endQzPlayback() }
        }
        // .ts 回放全屏：共享同一个 DashcamTSPlayback，边收边播不中断
        .fullScreenCover(isPresented: $showFullscreen) {
            DashcamTSFullscreenView(playback: playback)
        }
    }

    fileprivate static func timeString(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

/// .ts 回放全屏（横屏黑底）：与列表页共享 playback 对象，底部保留暂停/进度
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
                }
                .disabled(playback.error != nil || !playback.started)
                Text("已播 \(DashcamTSPlayerView.timeString(playback.elapsed))")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                Text("缓冲 \(DashcamTSPlayerView.timeString(playback.buffered))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.6))
                Spacer()
            }
        }
    }
}

/// .mp4/.mov：AVPlayer 直读远端流（边缓冲边播）；设备不支持 Range / 直读失败时
/// 回退分块下载到本地临时文件再播（用 DashcamHTTPChunkStream 分块写盘，不再逐字节写）。
struct DashcamDownloadPlayer: View {
    let item: DashcamFileItem
    @State private var player: AVPlayer?
    @State private var statusText = ""
    @State private var error: String?
    @State private var localURL: URL?
    @State private var showFullscreen = false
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
            } else if let error {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 30))
                        .foregroundStyle(Theme.orange)
                    Text(error)
                        .font(.system(size: 12))
                        .multilineTextAlignment(.center)
                }
                .padding(20)
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(statusText.isEmpty ? "正在连接文件流…" : statusText)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.secondary)
                }
                .padding(.top, 120)
            }
            Spacer()
        }
        .padding(.top, 16)
        .task {
            DashcamStore.shared.setFileSession(true)
            // 设备 HTTP 单连接：缩略图下载全取消，别跟文件流抢
            DashcamThumbnailStore.shared.cancelPending()
            // Qz：拉文件流前先切回放模式（Ly 免认证直读）
            await DashcamStore.shared.beginQzPlayback()
            await prepare()
        }
        .onDisappear {
            stream?.cancel()
            stream = nil
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            if let localURL {
                try? FileManager.default.removeItem(at: localURL)
            }
            DashcamStore.shared.setFileSession(false)
            Task { await DashcamStore.shared.endQzPlayback() }
        }
        // mp4 全屏：同一个 AVPlayer，AVKit 控制条在全屏里照常可用，左上 ✕ 退出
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
                                .frame(width: 34, height: 34)
                                .background(Color.black.opacity(0.5), in: Circle())
                        }
                        .buttonStyle(PressableStyle(scale: 0.9, brightness: 0))
                        .padding(12)
                    }
                    .onAppear { DashcamFullscreenOrientation.setLandscape(true) }
                    .onDisappear { DashcamFullscreenOrientation.setLandscape(false) }
            }
        }
    }

    /// 直读优先：AVPlayer 直接播远端 URL（就绪即出画面，不落盘）；
    /// 6s 内没就绪或失败 → 释放直连，回退分块下载到本地再播
    private func prepare() async {
        guard let url = item.streamURL else {
            error = "无效的文件地址"
            return
        }
        statusText = "正在直读文件流…"
        let remoteItem = AVPlayerItem(url: url)
        let remotePlayer = AVPlayer(playerItem: remoteItem)
        var ready = false
        for _ in 0..<24 {
            if remoteItem.status == .readyToPlay {
                ready = true
                break
            }
            if remoteItem.status == .failed { break }
            if Task.isCancelled {
                remotePlayer.replaceCurrentItem(with: nil)
                return
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        if ready, !Task.isCancelled {
            player = remotePlayer
            remotePlayer.play()
            return
        }
        // 直读失败：先断开 AVPlayer 的连接再回退（设备多为单连接 HTTP）
        remotePlayer.replaceCurrentItem(with: nil)
        await downloadAndPlay(url: url)
    }

    private func downloadAndPlay(url: URL) async {
        let store = DashcamStore.shared
        let stream = DashcamHTTPChunkStream()
        self.stream = stream
        statusText = "正在下载…"
        do {
            try await store.withCGIGate {
                let status = try await stream.open(url: url, timeout: 30)
                guard status == 200 else {
                    self.error = "设备返回 HTTP \(status)"
                    stream.cancel()
                    return
                }
                let target = FileManager.default.temporaryDirectory
                    .appendingPathComponent("dashcam-" + item.name)
                try? FileManager.default.removeItem(at: target)
                FileManager.default.createFile(atPath: target.path, contents: nil)
                let handle = try FileHandle(forWritingTo: target)
                defer { try? handle.close() }
                var received: Int64 = 0
                var lastUpdate = Date.distantPast
                while let chunk = try await stream.nextChunk() {
                    if Task.isCancelled { stream.cancel(); return }
                    try handle.write(contentsOf: chunk)
                    received += Int64(chunk.count)
                    if Date().timeIntervalSince(lastUpdate) > 0.25 {
                        lastUpdate = Date()
                        self.statusText = "正在下载 \(Self.sizeText(received))…"
                    }
                }
                if Task.isCancelled { return }
                self.localURL = target
                let avPlayer = AVPlayer(url: target)
                self.player = avPlayer
                avPlayer.play()
                self.stream = nil
            }
        } catch {
            stream.cancel()
            guard !Task.isCancelled else { return }
            self.error = "下载失败：\(error.localizedDescription)"
        }
    }

    private static func sizeText(_ bytes: Int64) -> String {
        if bytes >= 1_073_741_824 { return String(format: "%.2f GB", Double(bytes) / 1_073_741_824) }
        if bytes >= 1_048_576 { return String(format: "%.1f MB", Double(bytes) / 1_048_576) }
        return String(format: "%.0f KB", Double(bytes) / 1024)
    }
}
