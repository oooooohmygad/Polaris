import Foundation
import CryptoKit

// MARK: - 版本清单（Gitee Releases：ChenYuLong6/jihe-drive-releases）

/// 版本信息来自 Gitee Release（GitHub 源已下线）：GET {api}/releases/latest（匿名可读），
/// tag 格式 v<版本>-b<构建>、比较只看 build；Release body 末尾有机器可读 SHA256/size
/// 元数据（缺失时退化为 ZIP 头 + 字节数校验），IPA 取附件 browser_download_url。
struct AppUpdateManifest: Codable, Equatable {
    let schemaVersion: Int
    let product: String
    let version: String
    let build: Int
    let minimumOSVersion: String
    let ipaName: String
    let size: Int64
    let sha256: String
    let notes: String
    let publishedAt: String?
    /// IPA 附件直链（Gitee 的 browser_download_url；下载优先用这个，
    /// 另有 latest 固定名直链由 tag 构造兜底）
    let assetURL: String?

    var isValid: Bool {
        guard schemaVersion == 1, product == "JiheDrive", build > 0 else { return false }
        guard !version.isEmpty, !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard ipaName.lowercased().hasSuffix(".ipa"), !ipaName.contains("/"), !ipaName.contains("\\") else { return false }
        guard size > 0, size <= 500 * 1024 * 1024 else { return false }
        // SHA 由 gh_release.py 写进 Release body；旧 Release 没有时为全 0，
        // 全 0 表示「无 SHA 元数据」，下载校验退化为 ZIP 头 + 字节数
        guard sha256.count == 64,
              sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return false }
        return true
    }

    /// 全 0 = Release body 未携带 SHA 元数据
    var hasDigest: Bool { !sha256.allSatisfy { $0 == "0" } }
}

/// Release API 载荷（Gitee API v5，字段与 GitHub 对齐；只取需要的字段）
private struct ReleasePayload: Decodable {
    let tagName: String
    let body: String?
    let publishedAt: String?
    let assets: [Asset]

    struct Asset: Decodable {
        let name: String
        /// Gitee assets 只回 name + browser_download_url（无 size），
        /// 缺失时从 body 的机器可读元数据解析
        let size: Int64?
        let browserDownloadURL: String

        enum CodingKeys: String, CodingKey {
            case name, size
            case browserDownloadURL = "browser_download_url"
        }
    }

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case body
        case publishedAt = "published_at"
        case assets
    }
}

// MARK: - 更新源（唯一：Gitee）

// MARK: - 检查节奏（24h 一次自动检查；失败 15 分钟后重试；可忽略某版本）

struct AppUpdatePolicy {
    static let interval: TimeInterval = 24 * 60 * 60
    private let prefix = "app.update.policy."
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func shouldAutoCheck(now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        let retry = defaults.double(forKey: prefix + "retry")
        let snooze = defaults.double(forKey: prefix + "snooze")
        let checked = defaults.double(forKey: prefix + "checked")
        return now >= retry && now >= snooze && (now < checked || now - checked >= Self.interval)
    }
    func recordSuccess(now: TimeInterval = Date().timeIntervalSince1970) {
        defaults.set(now, forKey: prefix + "checked")
        defaults.removeObject(forKey: prefix + "retry")
    }
    func recordFailure(now: TimeInterval = Date().timeIntervalSince1970) {
        defaults.set(now + 15 * 60, forKey: prefix + "retry")
    }
    func snooze(now: TimeInterval = Date().timeIntervalSince1970) {
        defaults.set(now + Self.interval, forKey: prefix + "snooze")
    }
    func ignore(build: Int) {
        defaults.set(String(build), forKey: prefix + "ignoredBuild")
    }
    func isIgnored(build: Int) -> Bool {
        defaults.string(forKey: prefix + "ignoredBuild") == String(build)
    }
}

// MARK: - 更新服务

/// 应用内在线更新（Gitee Releases 源）：拉 latest 解析 tag v<版本>-b<构建>，build 大于
/// CFBundleVersion 即有新版；流式下载 IPA（进度/大小/SHA-256 可选/ZIP 头校验）。
/// 未签名 IPA 不能 itms-services 直装，下载后分享给签名工具安装。
@MainActor
final class AppUpdateService: ObservableObject {
    static let shared = AppUpdateService()

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate(local: Int, remote: Int)
        case available(AppUpdateManifest)
        case downloading(progress: Double, received: Int64, total: Int64)
        case downloaded(fileURL: URL, manifest: AppUpdateManifest)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var currentManifest: AppUpdateManifest?
    /// 历史版本列表（Gitee Releases 最近若干条，newest 在前；加载失败静默为空）
    @Published private(set) var history: [AppUpdateManifest] = []
    /// 自动检查发现新版时置 true，RootView 据此弹更新页（手动检查不打扰）
    @Published var offerSheet = false

    private var downloadTask: Task<Void, Never>?
    private var pendingManifest: AppUpdateManifest?
    private let policy = AppUpdatePolicy()
    /// 「我的」页入口卡自动检查的节流时间戳（内存即可，进程重启归零多查一次无妨）
    private var lastCardCheckAt: TimeInterval = 0

    private init() {}

    // MARK: 配置

    /// Gitee 下载仓库（owner/repo，公开）。默认 ChenYuLong6/jihe-drive-releases；
    /// 存 UserDefaults，无需重新编译（无 UI 入口，仅调试时外部改）。
    nonisolated static var giteeRepo: String {
        get {
            let stored = UserDefaults.standard.string(forKey: "app.update.gitee.repo")?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return stored.isEmpty ? "ChenYuLong6/jihe-drive-releases" : stored
        }
        set { UserDefaults.standard.set(newValue, forKey: "app.update.gitee.repo") }
    }

    /// 检查源 API 根（Gitee API v5，公开仓库匿名可读）
    nonisolated private static var giteeAPIBase: String {
        "https://gitee.com/api/v5/repos/\(giteeRepo)"
    }

    static var installedBuild: Int {
        Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0
    }
    static var installedVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-"
    }

    // MARK: 检查

    /// 启动自动检查：受 24h 节奏 + 忽略版本约束，发现新版弹全局更新页
    func autoCheckIfNeeded() async {
        guard policy.shouldAutoCheck() else { return }
        await performCheck(manual: false)
    }

    /// 手动检查（无条件，结果在更新页里展示，不弹全局页）
    func manualCheck() async {
        await performCheck(manual: true)
    }

    /// 「我的」页入口卡出现时的自动检查：5 分钟节流；
    /// 只在空闲/已最新/失败状态触发，发现新版本与下载中不打断。
    func cardAutoCheckIfNeeded() async {
        switch phase {
        case .idle, .upToDate, .failed:
            let now = Date().timeIntervalSince1970
            guard now - lastCardCheckAt >= 300 else { return }
            lastCardCheckAt = now
            await manualCheck()
        default:
            break
        }
    }

    private func performCheck(manual: Bool) async {
        // 下载中不打断；已知新版时手动检查改为重新校验清单
        if case .downloading = phase { return }
        phase = .checking
        do {
            let manifest = try await Self.fetchLatest()
            policy.recordSuccess()
            if manifest.build > Self.installedBuild {
                currentManifest = manifest
                phase = .available(manifest)
                // 自动检查且用户没忽略过这个版本 → 弹全局更新页；手动检查不打扰
                if !manual, !policy.isIgnored(build: manifest.build) {
                    offerSheet = true
                    await notifyUpdate(manifest)
                }
            } else {
                currentManifest = nil
                phase = .upToDate(local: Self.installedBuild, remote: manifest.build)
            }
        } catch let error as AppUpdateError {
            policy.recordFailure()
            phase = .failed(error.localizedDescription)
        } catch {
            policy.recordFailure()
            phase = .failed("连接版本服务失败：\(error.localizedDescription)")
        }
    }

    /// 同一个构建号只通知一次。人在前台时横幅和更新页一起出现。
    private func notifyUpdate(_ manifest: AppUpdateManifest) async {
        let key = "notice.update.build"
        guard UserDefaults.standard.integer(forKey: key) != manifest.build else { return }
        UserDefaults.standard.set(manifest.build, forKey: key)
        let line = manifest.notes
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
            .map { String($0.prefix(80)) }
        let body = line.map { "\(manifest.version)（\(manifest.build)）\n\($0)" }
            ?? "\(manifest.version)（\(manifest.build)）可以更新"
        await LocalNotice.post(id: "update-\(manifest.build)", title: "发现新版本", body: body)
    }

    // MARK: Release → 清单

    /// 拉取 latest Release 并解析为清单
    nonisolated private static func fetchLatest() async throws -> AppUpdateManifest {
        var request = URLRequest(url: URL(string: giteeAPIBase.appending("/releases/latest"))!,
                                 cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 15)
        request.setValue("JiheDrive-iOS", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AppUpdateError.invalid("响应异常")
        }
        guard http.statusCode == 200 else {
            throw AppUpdateError.invalid("版本服务返回 \(http.statusCode)")
        }
        guard data.count <= 512 * 1024 else {
            throw AppUpdateError.invalid("版本信息异常")
        }
        return try manifest(fromReleaseJSON: data)
    }

    /// Gitee Release JSON → AppUpdateManifest
    nonisolated private static func manifest(fromReleaseJSON data: Data) throws -> AppUpdateManifest {
        try manifest(from: JSONDecoder().decode(ReleasePayload.self, from: data))
    }

    /// Release → AppUpdateManifest。
    /// tag 必须是 v<版本>-b<构建>；SHA 从 body 的元数据注释解析（缺失退化为全 0）。
    nonisolated private static func manifest(from payload: ReleasePayload) throws -> AppUpdateManifest {
        let tag = payload.tagName.trimmingCharacters(in: .whitespaces)

        guard tag.hasPrefix("v"), let bRange = tag.range(of: "-b") else {
            throw AppUpdateError.invalid("Release tag 格式无法识别（\(tag)）")
        }
        let version = String(tag[tag.index(after: tag.startIndex)..<bRange.lowerBound])
        guard let build = Int(tag[bRange.upperBound...]), build > 0 else {
            throw AppUpdateError.invalid("Release tag 缺构建号（\(tag)）")
        }
        guard let asset = payload.assets.first(where: { $0.name.lowercased().hasSuffix(".ipa") }) else {
            throw AppUpdateError.invalid("Release 缺 IPA 附件")
        }

        let body = payload.body ?? ""
        // SHA256 元数据行（gh_release.py 写入）
        var sha = String(repeating: "0", count: 64)
        if let range = body.range(of: #"SHA256:\s*([0-9a-fA-F]{64})"#,
                                  options: .regularExpression) {
            let hex = body[range].replacingOccurrences(
                of: #"(?i)sha256:\s*"#, with: "", options: .regularExpression)
            let cleaned = hex.trimmingCharacters(in: .whitespaces).lowercased()
            if cleaned.count == 64 { sha = cleaned }
        }
        // Gitee 的 assets 不带 size：从 body 元数据解析（gh_release.py / gitee_release.py 写入）
        var size = asset.size ?? 0
        if size == 0, let range = body.range(of: #"size:\s*(\d+)"#,
                                             options: .regularExpression) {
            let text = body[range].replacingOccurrences(of: "size:", with: "")
                .trimmingCharacters(in: .whitespaces)
            size = Int64(text) ?? 0
        }
        // 展示用 notes：剥掉机器可读元数据注释
        var notes = body
        if let range = notes.range(of: #"<!--\s*JiheDrive build metadata[\s\S]*?-->"#,
                                   options: .regularExpression) {
            notes.removeSubrange(range)
        }
        notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)

        let manifest = AppUpdateManifest(
            schemaVersion: 1,
            product: "JiheDrive",
            version: version,
            build: build,
            minimumOSVersion: "-",
            ipaName: asset.name,
            size: size,
            sha256: sha,
            notes: notes,
            publishedAt: payload.publishedAt,
            assetURL: asset.browserDownloadURL)
        guard manifest.isValid else {
            throw AppUpdateError.invalid("版本信息无效（\(tag)）")
        }
        return manifest
    }

    // MARK: 历史版本

    /// 拉取历史版本（Gitee 最近 15 条；失败静默；每次进入更新页都刷新）
    func loadHistory() async {
        var request = URLRequest(url: URL(string: Self.giteeAPIBase.appending("/releases?per_page=15"))!,
                                 cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 12)
        request.setValue("JiheDrive-iOS", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  data.count <= 512 * 1024 else { return }
            let payloads = try JSONDecoder().decode([ReleasePayload].self, from: data)
            history = payloads.compactMap { try? Self.manifest(from: $0) }
                .sorted { $0.build > $1.build }
        } catch {
            // 历史列表拉不到不影响检查/下载，静默即可
        }
    }

    // MARK: 下载

    /// 下载地址（唯一：Gitee）：检查源附件直链最优先，
    /// 同 tag 固定路径直链由 manifest 直接构造兜底。
    private func mirrorURLs(for manifest: AppUpdateManifest) -> [URL] {
        let tag = "v\(manifest.version)-b\(manifest.build)"
        let gitee = URL(string: "https://gitee.com/\(Self.giteeRepo)/releases/download/\(tag)/\(manifest.ipaName)")
        var urls: [URL] = []
        if let primary = manifest.assetURL.flatMap(URL.init(string:)) {
            urls.append(primary)
        }
        if let gitee { urls.append(gitee) }
        var seen = Set<String>()
        return urls.filter { seen.insert($0.absoluteString).inserted }
    }

    func startDownload() {
        guard case .available(let manifest) = phase, downloadTask == nil else { return }
        pendingManifest = manifest
        phase = .downloading(progress: 0, received: 0, total: manifest.size)
        downloadTask = Task { [weak self] in
            await self?.performDownload(manifest: manifest)
            self?.downloadTask = nil
        }
    }
    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        AppUpdateDownloader.shared.cancel()
        if case .downloading = phase {
            phase = pendingManifest.map { Phase.available($0) } ?? .idle
        }
    }

    /// 删除已下载的安装包
    func clearDownload() {
        guard case .downloaded(let url, let manifest) = phase else { return }
        try? FileManager.default.removeItem(at: url)
        phase = .available(manifest)
    }

    /// 下载：按 mirrorURLs 顺序尝试，附件直链失败自动换固定路径直链；
    /// 用户取消则直接回退到可用状态。
    private func performDownload(manifest: AppUpdateManifest) async {
        let mirrors = mirrorURLs(for: manifest)
        var lastError: Error?
        for url in mirrors {
            do {
                let file = try await AppUpdateDownloader.shared.download(url: url) { [weak self] received, total in
                    let expected = total > 0 ? total : manifest.size
                    Task { @MainActor in
                        guard let self, case .downloading = self.phase else { return }
                        self.phase = .downloading(
                            progress: expected > 0 ? min(1, Double(received) / Double(expected)) : 0,
                            received: received,
                            total: expected)
                    }
                }
                let target = try await Task.detached(priority: .utility) {
                    try Self.verifyAndStore(file, manifest: manifest)
                }.value
                phase = .downloaded(fileURL: target, manifest: manifest)
                return
            } catch is CancellationError {
                phase = pendingManifest.map { Phase.available($0) } ?? .idle
                return
            } catch {
                lastError = error
                // 当前镜像失败：继续试下一个镜像
            }
        }
        phase = .failed(lastError?.localizedDescription ?? "所有镜像均下载失败")
    }

    /// 校验：ZIP 头 / 字节数 / SHA-256（Release 无 SHA 元数据时跳过哈希比对），
    /// 通过后落到 Documents/updates
    nonisolated private static func verifyAndStore(_ file: URL,
                                                   manifest: AppUpdateManifest) throws -> URL {
        defer { try? FileManager.default.removeItem(at: file) }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var digest = SHA256()
        var total: Int64 = 0
        var magicChecked = false
        while true {
            let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            if !magicChecked {
                guard chunk.starts(with: [0x50, 0x4B, 0x03, 0x04]) else {
                    throw AppUpdateError.invalid("文件不是有效的 IPA 包")
                }
                magicChecked = true
            }
            digest.update(data: chunk)
            total += Int64(chunk.count)
        }
        guard magicChecked else { throw AppUpdateError.invalid("下载内容为空") }
        guard total == manifest.size else { throw AppUpdateError.sizeMismatch }
        if manifest.hasDigest {
            let actual = digest.finalize().map { String(format: "%02x", $0) }.joined()
            guard actual == manifest.sha256 else { throw AppUpdateError.checksum }
        }
        // 落到 Documents/updates，分享面板与「文件」App 都能取到
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("updates", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(manifest.ipaName)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: file, to: target)
        return target
    }
}

enum AppUpdateError: LocalizedError {
    case invalid(String)
    case checksum
    case sizeMismatch

    var errorDescription: String? {
        switch self {
        case .invalid(let what): return what
        case .checksum: return "文件校验失败，请重新下载"
        case .sizeMismatch: return "下载文件大小异常，请重新下载"
        }
    }
}
