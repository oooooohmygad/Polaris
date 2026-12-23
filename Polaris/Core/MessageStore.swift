import Foundation
import UserNotifications
import SwiftUI
import UIKit

/// 消息收件箱：list_v2 拉取、未读角标、本地通知。前台约 30s 轮询（车辆页节拍驱动），
/// 退后台宽限 2 分钟 + BGAppRefresh 机会性唤醒。时机纪律：新消息都弹横幅但只推
/// 30 分钟内到达的（通知中心时间戳=弹出时刻，防错位）；收件箱打开期间静默；并发刷新合流。
@MainActor
final class MessageStore: ObservableObject {
    static let shared = MessageStore()

    @Published private(set) var items: [InboxMessage] = []
    @Published private(set) var loading = false
    @Published var error: String?

    private let seenKey = "jihe.message.seen.ids"
    private let seededKey = "jihe.message.seeded"
    /// 收件箱可见期间静默（MessageInboxView 开关）
    var inboxVisible = false
    /// 防并发重复刷新：进行中的任务 + 合流期间是否有调用方要求弹通知
    private var inFlight: Task<Void, Never>?
    private var inFlightNotify = false
    /// 横幅新鲜窗口：超过它的「新 seen」消息只算角标，避免通知中心时间戳（=弹出时刻）与消息内容错位
    private static let notifyWindow: TimeInterval = 30 * 60
    /// 上次刷新完成时间：10 秒内不再重复刷（开场触发点太多的兜底）
    private var lastRefreshCompletedAt: Date?

    /// 首次拉取把历史消息并入 seen 的标记要跨进程存活：
    /// 后台 BGTask 唤醒是新进程，不持久化的话每次后台拉取都会全量 seed、永远不弹通知
    private var seeded: Bool {
        get { UserDefaults.standard.bool(forKey: seededKey) }
        set { UserDefaults.standard.set(newValue, forKey: seededKey) }
    }

    private init() {}

    /// 列表拉空时用 allUnRead；有列表则以列表里的未读为准（点开一条只改本地）
    private var remoteUnread: Int?
    var unreadCount: Int {
        let local = items.filter(\.unread).count
        if items.isEmpty, let remoteUnread { return remoteUnread }
        return local
    }

    /// 并发刷新合流：进行中时后到的调用方等同一份结果；
    /// 有任何一方要求弹通知，本轮就按「要通知」处理（在通知判定点读 inFlightNotify）。
    /// 最小间隔：开场多个触发点（task/scenePhase/进页/节拍）先后各刷一遍，
    /// 10 秒内已刷过且不在途就跳过（收件箱下拉刷新 force=true 不受限）。
    func refresh(notifyNew: Bool = true, force: Bool = false) async {
        if let running = inFlight {
            if notifyNew { inFlightNotify = true }
            await running.value
            return
        }
        if !force, let last = lastRefreshCompletedAt,
           Date().timeIntervalSince(last) < 10 {
            return
        }
        inFlightNotify = notifyNew
        let task = Task { [weak self] in _ = await self?.performRefresh() }
        inFlight = task
        await task.value
        inFlight = nil
        lastRefreshCompletedAt = Date()
    }

    private func performRefresh() async {
        guard ZeehoClient.shared.isLoggedIn else {
            items = []
            remoteUnread = nil
            return
        }
        loading = true
        error = nil
        defer { loading = false }

        await hydrateUserId()

        var collected: [InboxMessage] = []
        var lastFail: String?
        // 冷启动先用本地缓存占位：列表是纯内存态，重新进 App 若拉取失败不该闪成空
        if items.isEmpty, let cached = Self.loadArchive(), !cached.isEmpty {
            items = cached
        }
        let uid = ZeehoClient.shared.userId
        let listed = await collectPages(userId: uid)
        switch listed {
        case .success(let list):
            collected = list
        case .cancelled:
            return
        case .failure(let message):
            lastFail = message
        }
        remoteUnread = await fetchUnreadCount()
        var unique: [String: InboxMessage] = [:]
        for item in collected { unique[item.id] = item }
        // 排序用解析后的真实时间：timeText 可能是 ISO/带时区/格式不一的字符串，直接比会排错
        let sorted = unique.values.sorted { lhs, rhs in
            if let l = lhs.timeDate, let r = rhs.timeDate { return l > r }
            if lhs.timeDate != rhs.timeDate { return lhs.timeDate != nil }
            if lhs.timeText == rhs.timeText { return lhs.id > rhs.id }
            return lhs.timeText > rhs.timeText
        }
        let localRead = readLocal()
        if sorted.isEmpty, lastFail != nil, !items.isEmpty {
            // 拉取失败且本地有缓存：沿用缓存，不清空（修「重新进来消息就丢」）
            error = lastFail
            applyBadge()
            if !seeded {
                seedSeen(readIDs().union(items.map(\.id)))
                seeded = true
            } else if inFlightNotify {
                await notifyFresh(items)
            }
            return
        }
        items = sorted.map { item in
            var copy = item
            if localRead.contains(item.id) { copy.unread = false }
            return copy
        }
        Self.saveArchive(items)

        if items.isEmpty, let lastFail {
            error = lastFail
        }

        if !seeded {
            // 首次拉取：所有消息直接记入 seen（含历史未读），只算角标、不弹通知。
            // 之前只 seed 已读项，历史未读每次冷启动都会被当成新消息再弹一遍。
            seedSeen(readIDs().union(items.map(\.id)))
            seeded = true
        } else if inFlightNotify {
            await notifyFresh(items)
        }
        applyBadge()
    }

    func open(_ item: InboxMessage) {
        markRead(item.id)
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index].unread = false
        }
        applyBadge()
        Task { await readOne(item) }
    }

    /// 当前分类全部已读：GET read?messageKind=
    func markRead(kind: Int) async {
        let unread = items.filter { $0.kind == kind && $0.unread }
        guard !unread.isEmpty else { return }
        for item in unread {
            markRead(item.id)
            if let index = items.firstIndex(where: { $0.id == item.id }) {
                items[index].unread = false
            }
        }
        Self.saveArchive(items)
        applyBadge()
        _ = await accepted(try? await ZeehoClient.shared.get(
            "/v1.0/mine/cfmotoservermine/app/Message/read",
            query: ["messageKind": "\(kind)"]
        ))
    }

    /// 全部已读：按当前已加载消息涉及的分类调用 `markRead(kind:)`
    func markAllRead() async {
        let kinds = Set(items.filter(\.unread).map(\.kind)).sorted()
        for kind in kinds {
            await markRead(kind: kind)
        }
    }

    /// 清空当前分类：官方没有批量删除，逐条 GET delete?messageKind&messageId
    func delete(kind: Int) async {
        let targets = items.filter { $0.kind == kind }
        guard !targets.isEmpty else { return }
        var removed = Set<String>()
        for item in targets {
            if await accepted(try? await ZeehoClient.shared.get(
                "/v1.0/mine/cfmotoservermine/app/Message/delete",
                query: ["messageKind": "\(kind)", "messageId": item.id]
            )) { removed.insert(item.id) }
        }
        guard !removed.isEmpty else {
            error = "清除失败，请稍后重试"
            return
        }
        items.removeAll { removed.contains($0.id) }
        error = nil
        Self.saveArchive(items)
        applyBadge()
    }

    /// 清空全部消息：按分类逐批调用 `delete(kind:)`
    func deleteAll() async {
        let kinds = Set(items.map(\.kind)).sorted()
        for kind in kinds {
            await delete(kind: kind)
        }
    }

    private func readOne(_ item: InboxMessage) async {
        let kind = item.kind > 0 ? item.kind : 1
        _ = await accepted(try? await ZeehoClient.shared.get(
            "/v1.0/mine/cfmotoservermine/app/Message/read",
            query: ["messageKind": "\(kind)", "messageId": item.id]
        ))
    }

    func requestPermission() async {
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        }
    }

    // MARK: - Network

    private enum FetchResult {
        case success([InboxMessage])
        case cancelled
        case failure(String)
    }

    private func hydrateUserId() async {
        if let uid = ZeehoClient.shared.userId, !uid.isEmpty { return }
        guard let res = try? await ZeehoClient.shared.get(
            "/v1.0/mine/cfmotoservermine/baseInfo",
            query: ["server_name": "SMART"]
        ) else { return }
        let data = res["data"] as? [String: Any]
        let uid = "\(data?["id"] ?? data?["userId"] ?? "")"
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !uid.isEmpty, uid != "<null>" {
            ZeehoClient.shared.userId = uid
        }
    }

    /// 1 活动 / 2 车辆 / 3 系统 / 4 互动。每类按页拉，单类最多 5 页。
    private func collectPages(userId: String?) async -> FetchResult {
        var collected: [InboxMessage] = []
        var lastFail: String?
        var any = false
        for kind in [1, 2, 3, 4] {
            if Task.isCancelled { return .cancelled }
            var page = 1
            while page <= 5 {
                switch await fetchPage(kind: kind, userId: userId, page: page) {
                case .success(let list):
                    any = true
                    collected.append(contentsOf: list.map { item in
                        var copy = item
                        copy.kind = kind
                        copy.kindLabel = InboxMessage.label(for: kind)
                        return copy
                    })
                    if list.count < 20 { page = 6 }
                case .cancelled:
                    return .cancelled
                case .failure(let message):
                    lastFail = message
                    page = 6
                }
                page += 1
            }
        }
        if any { return .success(collected) }
        return .failure(lastFail ?? "消息加载失败")
    }

    private func fetchPage(kind: Int, userId: String?, page: Int) async -> FetchResult {
        var query = [
            "page": "\(page)",
            "pageSize": "20",
            "messageKind": "\(kind)"
        ]
        if let userId, !userId.isEmpty { query["userId"] = userId }
        do {
            let res = try await ZeehoClient.shared.get(
                "/v1.0/mine/cfmotoservermine/app/Message/list",
                query: query
            )
            let code = ZeehoClient.codeString(res["code"])
            if !code.isEmpty, code != "10000" {
                return .failure(ZeehoClient.errorText(res) ?? "消息加载失败 (\(code))")
            }
            return .success(InboxMessage.parseList(res))
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    private func fetchUnreadCount() async -> Int? {
        guard let res = try? await ZeehoClient.shared.get(
            "/v1.0/mine/cfmotoservermine/app/Message/allUnRead"
        ) else { return nil }
        let code = ZeehoClient.codeString(res["code"])
        guard code.isEmpty || code == "10000" else { return nil }
        return Self.unreadNumber(res["data"])
    }

    private static func unreadNumber(_ data: Any?) -> Int? {
        if let number = data as? NSNumber { return number.intValue }
        if let text = data as? String, let number = Int(text) { return number }
        guard let map = data as? [String: Any] else { return nil }
        for key in ["count", "unRead", "unread", "allUnRead", "num", "total"] {
            if let number = map[key] as? NSNumber { return number.intValue }
            if let text = map[key] as? String, let number = Int(text) { return number }
        }
        return nil
    }

    private func accepted(_ response: [String: Any]?) async -> Bool {
        guard let response else { return false }
        let code = ZeehoClient.codeString(response["code"])
        guard code.isEmpty || code == "10000" else { return false }
        applyBadge()
        return true
    }

    // MARK: - Seen / notify

    private func notifyFresh(_ list: [InboxMessage]) async {
        // 收件箱打开期间完全静默：人正盯着消息列表，横幅多余；
        // fresh id 照样落 seen，关掉收件箱后不会再补弹
        if inboxVisible {
            seedSeen(readIDs().union(list.map(\.id)))
            return
        }
        let seen = readIDs()
        let fresh = list.filter { !seen.contains($0.id) }
        guard !fresh.isEmpty else { return }
        // 先同步落 seen（MainActor 上无挂起点，原子），再做异步的通知设置检查：
        // 并发刷新抓同一批消息也只会有一条抢先落坑，不会重复弹
        seedSeen(seen.union(fresh.map(\.id)))
        let now = Date()
        // 只推 30 分钟内到达的：轮询/后台唤醒偶尔补到更早的消息，
        // 弹出来通知中心时间戳（=现在）和内容对不上；更早的走角标
        let incoming = fresh.filter { item in
            guard item.unread, !item.isSocial else { return false }
            if let date = item.timeDate { return now.timeIntervalSince(date) <= Self.notifyWindow }
            return true
        }
        guard !incoming.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            return
        }
        let notify = Array(incoming.prefix(3))
        for item in notify {
            let content = UNMutableNotificationContent()
            content.title = item.title
            content.body = item.content.isEmpty ? item.kindLabel : item.content
            content.sound = .default
            content.badge = NSNumber(value: unreadCount)
            let request = UNNotificationRequest(
                identifier: "msg-\(item.id)",
                content: content,
                trigger: nil
            )
            try? await center.add(request)
        }
    }

    private func applyBadge() {
        let count = unreadCount
        UNUserNotificationCenter.current().setBadgeCount(count) { _ in }
        UIApplication.shared.applicationIconBadgeNumber = count
    }

    private func seedSeen(_ ids: some Collection<String>) {
        UserDefaults.standard.set(Array(Set(ids)), forKey: seenKey)
    }

    // MARK: - 本地归档（列表是纯内存态：冷启动/拉取失败时兜底展示，修「重新进来消息就丢」）

    private static let archiveKey = "jihe.message.archive.v1"
    private static let archiveLimit = 100

    /// InboxMessage 的 Codable 投影（InboxMessage 本体保持非 Codable）
    private struct MessageArchive: Codable {
        var id: String
        var title: String
        var content: String
        var timeText: String
        var timeInterval: Date?
        var kind: Int
        var rawType: Int
        var kindLabel: String
        var unread: Bool
        var imageURL: URL?
        var jumpURL: URL?
        var carInfo: String
        var addressText: String
        var coordinate: String
        var actorName: String
        var actorAvatar: URL?
        var quote: String
        var actionText: String
        var verified: Bool

        init(_ m: InboxMessage) {
            id = m.id
            title = m.title
            content = m.content
            timeText = m.timeText
            timeInterval = m.timeDate
            kind = m.kind
            rawType = m.rawType
            kindLabel = m.kindLabel
            unread = m.unread
            imageURL = m.imageURL
            jumpURL = m.jumpURL
            carInfo = m.carInfo
            addressText = m.addressText
            coordinate = m.coordinate
            actorName = m.actorName
            actorAvatar = m.actorAvatar
            quote = m.quote
            actionText = m.actionText
            verified = m.verified
        }

        var message: InboxMessage {
            InboxMessage(
                id: id, title: title, content: content, timeText: timeText, timeDate: timeInterval,
                kind: kind, rawType: rawType, kindLabel: kindLabel, unread: unread,
                imageURL: imageURL, jumpURL: jumpURL, carInfo: carInfo, addressText: addressText,
                coordinate: coordinate, actorName: actorName, actorAvatar: actorAvatar,
                quote: quote, actionText: actionText, verified: verified
            )
        }
    }

    private static func saveArchive(_ list: [InboxMessage]) {
        guard !list.isEmpty else { return }
        let archives = list.prefix(archiveLimit).map(MessageArchive.init)
        guard let data = try? JSONEncoder().encode(archives) else { return }
        UserDefaults.standard.set(data, forKey: archiveKey)
    }

    private static func loadArchive() -> [InboxMessage]? {
        guard let data = UserDefaults.standard.data(forKey: archiveKey),
              let archives = try? JSONDecoder().decode([MessageArchive].self, from: data) else {
            return nil
        }
        return archives.map(\.message)
    }

    private func readIDs() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: seenKey) ?? [])
    }

    private func markRead(_ id: String) {
        var ids = readIDs()
        ids.insert(id)
        seedSeen(ids)
        var local = readLocal()
        local.insert(id)
        UserDefaults.standard.set(Array(local), forKey: "jihe.message.local.read")
    }

    private func readLocal() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: "jihe.message.local.read") ?? [])
    }

    // MARK: - 退后台宽限轮询

    /// BGAppRefresh 是机会性调度（15 分钟起步、不保证频率），刚退后台的窗口期靠
    /// beginBackgroundTask 自己续命：最多 2 分钟内每 30 秒拉一次收件箱，
    /// 把「锁屏前一瞬到的消息」接住；系统掐时间（通常 ~30s）时 expiration 兜底收尾。
    private var graceTask: Task<Void, Never>?
    private var graceBgHandle: UIBackgroundTaskIdentifier = .invalid
    private static let graceWindow: TimeInterval = 120
    private static let graceInterval: UInt64 = 30_000_000_000

    func startGracePolling() {
        guard graceTask == nil else { return }
        graceBgHandle = UIApplication.shared.beginBackgroundTask(withName: "message-grace-poll") {
            // 系统后台配额耗尽：先合规 end 再停轮询（expiration 任意线程回调，主 Actor 收尾，
            // 同 AppModel 充电续命的写法）
            DispatchQueue.main.async { self.stopGracePolling() }
        }
        graceTask = Task { [weak self] in
            let deadline = Date().addingTimeInterval(Self.graceWindow)
            while !Task.isCancelled, Date() < deadline {
                try? await Task.sleep(nanoseconds: Self.graceInterval)
                guard !Task.isCancelled else { break }
                await MessageStore.shared.refresh(notifyNew: true)
            }
            self?.stopGracePolling()
        }
    }

    func stopGracePolling() {
        graceTask?.cancel()
        graceTask = nil
        if graceBgHandle != .invalid {
            UIApplication.shared.endBackgroundTask(graceBgHandle)
            graceBgHandle = .invalid
        }
    }
}
