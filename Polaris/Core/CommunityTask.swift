import Foundation

/// 社区任务：发帖 → 点赞 → 分享 → 删帖（每天一发，已发过不补发）。
/// 取帖不看内容不看日期：兜底取「我的文章」第一条（firstListPost），
/// 点赞/分享不依赖内容字段（旧版按内容匹配的路径会落空跳过整链）。
/// 双闸：「发帖闸」靠服务端事实兜住；「全链闸」在点赞/分享齐 + 无欠删帖后落，
/// 中途失败不落闸、下次刷新自动补跑。删帖只删任务文案帖或本次新发帖，绝不误删手动内容；
/// 主链成功后顺带清理同文案旧帖（每天最多 5 条）。
enum CommunityTask {
    private static let base = "/v1.0/social/cfmotoserversocial"
    private static let mine = "/v1.0/mine/cfmotoservermine"
    private static let lock = CommunityTaskLock()

    // MARK: - 自动任务偏好（App / 小组件共用，只用 Foundation）

    private static let autoEnabledKey = "jihe.task.auto.enabled"
    private static let postContentKey = "jihe.task.post.content"
    /// 未自定义时的兜底文案
    static let defaultPostContent = "生尽欢，死无憾。"

    /// 自动任务总开关：自动补签 + 社区任务自动执行。默认开启（对齐历史行为：签到一直随刷新自动补）。
    /// 必须进 App Group：小组件是独立进程，读不到 App 的 UserDefaults.standard。
    /// 只写在 App 里时，小组件每次刷新都看到「没有这个键」并按默认开启去签到。
    static var autoEnabled: Bool {
        get {
            let suite = UserDefaults(suiteName: WidgetSnapshot.suiteName)
            if suite?.object(forKey: autoEnabledKey) != nil {
                return suite?.bool(forKey: autoEnabledKey) ?? true
            }
            // 旧版本只写在 App 沙盒。读到明确值就迁进 App Group，小组件下次刷新才能停下来。
            // 没有存过的默认值不要写回去，否则小组件会先把 true 写进共享区，盖掉用户的关闭。
            if UserDefaults.standard.object(forKey: autoEnabledKey) != nil {
                let value = UserDefaults.standard.bool(forKey: autoEnabledKey)
                suite?.set(value, forKey: autoEnabledKey)
                suite?.synchronize()
                return value
            }
            return true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: autoEnabledKey)
            let suite = UserDefaults(suiteName: WidgetSnapshot.suiteName)
            suite?.set(newValue, forKey: autoEnabledKey)
            suite?.synchronize()
        }
    }

    /// 实际发帖内容：自定义优先，为空回落默认。
    /// 必须同步进 App Group：小组件是独立进程，读不到 App 的 UserDefaults.standard，
    /// 否则自定义文案后小组件判断「今日社区是否完成」仍按默认文案找残留帖。
    static var postContent: String {
        let suite = UserDefaults(suiteName: WidgetSnapshot.suiteName)
        var raw = suite?.string(forKey: postContentKey)
        if raw == nil, let legacy = UserDefaults.standard.string(forKey: postContentKey) {
            suite?.set(legacy, forKey: postContentKey)
            suite?.synchronize()
            raw = legacy
        }
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? defaultPostContent : trimmed
    }

    /// 保存自定义帖子内容；空文本视为清除自定义
    static func setPostContent(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let suite = UserDefaults(suiteName: WidgetSnapshot.suiteName)
        if trimmed.isEmpty {
            UserDefaults.standard.removeObject(forKey: postContentKey)
            suite?.removeObject(forKey: postContentKey)
        } else {
            UserDefaults.standard.set(trimmed, forKey: postContentKey)
            suite?.set(trimmed, forKey: postContentKey)
        }
        suite?.synchronize()
    }

    /// 清除自定义，恢复默认文案
    static func resetPostContent() {
        UserDefaults.standard.removeObject(forKey: postContentKey)
        let suite = UserDefaults(suiteName: WidgetSnapshot.suiteName)
        suite?.removeObject(forKey: postContentKey)
        suite?.synchronize()
    }

    static func todayKey() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    static func isDoneToday(userId: String?) -> Bool {
        guard let userId, !userId.isEmpty else { return false }
        let key = markKey(userId)
        if UserDefaults.standard.bool(forKey: key) { return true }
        return UserDefaults(suiteName: WidgetSnapshot.suiteName)?.bool(forKey: key) ?? false
    }

    static func markDone(userId: String) {
        let key = markKey(userId)
        UserDefaults.standard.set(true, forKey: key)
        let defaults = UserDefaults(suiteName: WidgetSnapshot.suiteName)
        defaults?.set(true, forKey: key)
        defaults?.synchronize()
    }

    /// 今日社区是否完成：全链完成标记 → 积分已齐且今日无任务帖残留。
    /// 「今天发过帖」不再当完成——发帖成功但删帖没走完的帖子要靠后续触发补删。
    static func resolveDone(userId: String) async -> Bool {
        if isDoneToday(userId: userId) { return true }
        if await doneFromIntegral(userId: userId) {
            if await findTaskPost(userId: userId) == nil {
                markDone(userId: userId)
                return true
            }
            // 有残留任务帖：不放行，让后续触发补跑删帖链
            return false
        }
        return false
    }

    static func dayKey(_ raw: String) -> String? {
        let normalized = raw
            .replacingOccurrences(of: ".", with: "-")
            .replacingOccurrences(of: "/", with: "-")
        guard let match = normalized.range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression) else {
            return nil
        }
        return String(normalized[match])
    }

    private static func markKey(_ userId: String) -> String {
        "jihe.community.done.\(userId).\(todayKey())"
    }

    struct Result: Sendable {
        var success: Bool
        var summary: String
    }

    /// 今日任务帖定位结果。
    /// 点赞/分享用 postId；删帖用 articleId（mineArticleInfo 列表项里两者是不同字段，
    /// 拿 postId 去删会「找不到文章」（实锤）。
    /// contentMatched=false 表示定位到的不是任务文案帖（多半是手动发的内容）：
    /// 点赞/分享照做（每日积分不看帖子内容），删帖由调用方把关——绝不误删手动帖。
    struct TaskPost {
        let postId: String
        let articleId: String
        let contentMatched: Bool
    }

    /// 点赞/分享的 ID：postId 优先（实测顺序）
    private static func postID(_ item: [String: Any]) -> String? {
        for key in ["postId", "postid", "uuid", "tuuid", "id", "articleId", "articleID"] {
            let text = "\(item[key] ?? "")".trimmingCharacters(in: .whitespaces)
            if !text.isEmpty, text != "<null>" { return text }
        }
        return nil
    }

    /// 删帖的 ID：articleId 优先（实测顺序），缺失回落 postId
    private static func deleteID(_ item: [String: Any]) -> String? {
        for key in ["articleId", "articleID", "tuuid", "uuid", "postId", "postid", "id"] {
            let text = "\(item[key] ?? "")".trimmingCharacters(in: .whitespaces)
            if !text.isEmpty, text != "<null>" { return text }
        }
        return nil
    }

    /// 从一条列表项/发帖响应提取任务帖（postId + articleId 成对）
    private static func taskPost(from item: [String: Any], contentMatched: Bool = true) -> TaskPost? {
        guard let postId = postID(item) else { return nil }
        return TaskPost(postId: postId, articleId: deleteID(item) ?? postId, contentMatched: contentMatched)
    }

    /// 发帖响应 data 解析（响应 data 内第一个文章对象即帖子 ID）：
    /// 数组取第一条，单对象直接用
    private static func taskPost(fromAny data: Any?) -> TaskPost? {
        if let arr = data as? [[String: Any]] {
            return arr.first.flatMap { taskPost(from: $0) }
        }
        if let map = data as? [String: Any] {
            return taskPost(from: map)
        }
        return nil
    }

    static func run(userId: String, auto: Bool = false) async -> Result {
        if auto && !autoEnabled {
            return Result(success: false, summary: "自动任务已关闭")
        }
        // 自动补跑节流：任务链失败后闸门不落，前台刷新（60s/充电 10s 一拍）会反复全量补跑，
        // 每次都是一整套带 token 的发帖/查帖/点赞/分享/删帖/积分请求——高频重试已实测触发
        // 账号维度风控（430，之后所有带 token 的数据接口全部被拒、页面全空）。
        // 自动路径失败退避 10 分钟、今日失败满 3 次当天不再自动跑；手动执行不受限。
        if auto {
            guard autoRunAllowed(userId: userId) else {
                return Result(success: false, summary: "自动补跑已退避：今日失败过多或距上次尝试过近，稍后手动重试")
            }
        }
        let result = await lock.run {
            await runLocked(userId: userId)
        }
        if auto {
            recordAutoAttempt(userId: userId, success: result.success)
        }
        return result
    }

    // MARK: - 自动补跑节流

    private struct ThrottleEntry: Codable {
        var day: String
        var failures: Int
        var lastAttempt: Date?
    }

    private static let throttleKey = "jihe.community.auto.throttle"
    private static let backoffInterval: TimeInterval = 10 * 60
    private static let maxAutoFailures = 3

    private static func throttleMap() -> [String: ThrottleEntry] {
        guard let data = UserDefaults.standard.data(forKey: throttleKey),
              let map = try? JSONDecoder().decode([String: ThrottleEntry].self, from: data) else {
            return [:]
        }
        return map
    }

    /// 该账号当前是否允许自动补跑（隔天重置；手动路径不调用此判断）
    static func autoRunAllowed(userId: String) -> Bool {
        guard let entry = throttleMap()[userId], entry.day == todayKey() else { return true }
        if entry.failures >= maxAutoFailures { return false }
        if let last = entry.lastAttempt, Date().timeIntervalSince(last) < backoffInterval {
            return false
        }
        return true
    }

    private static func recordAutoAttempt(userId: String, success: Bool) {
        var map = throttleMap()
        var entry = map[userId] ?? ThrottleEntry(day: todayKey(), failures: 0, lastAttempt: nil)
        if entry.day != todayKey() {
            entry = ThrottleEntry(day: todayKey(), failures: 0, lastAttempt: nil)
        }
        entry.lastAttempt = Date()
        entry.failures = success ? 0 : entry.failures + 1
        map[userId] = entry
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: throttleKey)
        }
    }

    private static func runLocked(userId: String) async -> Result {
        if isDoneToday(userId: userId) {
            return Result(success: true, summary: "今日社区已完成")
        }
        var steps: [String] = []
        do {
            // 先查今天的任务帖（上次删帖失败残留的），有就直接补跑点赞/分享/删帖
            var task: TaskPost? = await findTaskPost(userId: userId)
            var created = false
            if task == nil {
                let create = try await ZeehoClient.shared.post(
                    "\(base)/commonArticle",
                    body: ["postcontent": postContent]
                )
                let createCode = ZeehoClient.codeString(create["code"])
                let createMsg = "\(create["msg"] ?? create["message"] ?? "")"
                let createOK = createCode == "10000"
                let createAlready = createMsg.contains("重复")
                    || createMsg.contains("上限")
                    || createMsg.contains("已发")
                    || createMsg.contains("已完成")
                    || createMsg.contains("频繁")
                    || createMsg.contains("过多")
                    || createMsg.contains("次数")
                if createOK {
                    created = true
                    steps.append("发帖:OK")
                    // 取帖对齐已验证链路，但顺序按 iOS 实测调整：
                    // ① 发帖响应 data（实测带帖子 ID，最精确）②「我的文章」第一条兜底
                    // （mineArticles 列表第一条：不看内容不看日期）。
                    // 旧版两条路之后还要过「内容匹配」闸，mineArticleInfo 内容字段名没实锤过，
                    // 匹配落空 → 「查帖:未找到」→ 点赞/分享/删帖整链没跑（用户实测）。
                    task = taskPost(fromAny: create["data"])
                    if task == nil {
                        task = await firstListPost(userId: userId)
                    }
                } else if createAlready {
                    // 服务端判今日不能再发（今天已有帖子，可能是手动发的）：
                    // 旧版在这里 markDone 直接返回，点赞/分享分永远拿不到——
                    // 现在拿已有帖子补跑点赞/分享（积分不看内容），删帖由 contentMatched 把关
                    steps.append("发帖:已做")
                    await stepDelay()
                    task = await firstListPost(userId: userId)
                } else {
                    // 发帖失败：不落闸门，下次刷新重试
                    steps.append("发帖:FAIL")
                    return Result(success: false, summary: steps.joined(separator: " | "))
                }
            }

            // 兜底重查：列表索引延迟时 500ms/1s/2s 三轮（我的动态 → 社区动态 → 我的动态第一条）
            if task == nil {
                task = await waitForTaskPost(userId: userId)
            }

            guard let post = task else {
                // 帖子发了但查不到：不落闸门，下次刷新补跑点赞/分享/删帖
                steps.append("查帖:未找到")
                return Result(success: false, summary: steps.joined(separator: " | "))
            }

            await stepDelay()
            let liked = await likePost(post.postId)
            steps.append(liked ? "点赞:OK" : "点赞:FAIL")

            await stepDelay()
            let shared = await sharePost(post.postId)
            steps.append(shared ? "分享:OK" : "分享:FAIL")

            // 删帖：只删任务文案帖（contentMatched）或本次刚发的任务帖（created）；
            // 定位到的是手动发的内容时跳过，绝不误删
            var deleted = true
            if post.contentMatched || created {
                await stepDelay()
                deleted = await deletePost(post.articleId)
                steps.append(deleted ? "删除:OK" : "删除:FAIL")
            } else {
                steps.append("删除:跳过")
            }

            guard liked, shared else {
                return Result(success: false, summary: steps.joined(separator: " | "))
            }
            if (post.contentMatched || created) && !deleted {
                // 该删的没删成：不落闸门，下次自动补删
                return Result(success: false, summary: steps.joined(separator: " | "))
            }
            // 点赞/分享齐了且没有欠着的删帖（目标是非任务帖跳过删帖也算齐）→ 落闸
            markDone(userId: userId)
            await sweepLeftovers(userId: userId)
            return Result(success: true, summary: steps.joined(separator: " | "))
        } catch {
            steps.append(error.localizedDescription)
            return Result(success: false, summary: steps.joined(separator: " | "))
        }
    }

    // MARK: - 帖子定位

    /// 帖子正文文本：字段名实测 postcontent 优先
    private static func postText(_ item: [String: Any]) -> String {
        "\(item["postcontent"] ?? item["content"] ?? item["postContent"] ?? "")"
    }

    /// 「我的文章」里定位今天的任务帖（两级匹配，都要求内容含任务文案）：
    /// - 严格：createDate 是今天 + 内容含任务文案；
    /// - 宽松：内容含任务文案即认，不看日期；
    /// 内容匹配不上时由 firstListPost（列表第一条，不看内容）兜底——见 runLocked。
    static func findTaskPost(userId: String) async -> TaskPost? {
        guard let res = try? await ZeehoClient.shared.get(
            "\(base)/community/mineArticleInfo",
            query: ["userId": userId, "page": "1", "pageSize": "10"]
        ) else { return nil }
        let items = articleList(res["data"])
        for item in items {
            let when = "\(item["createDate"] ?? item["createTime"] ?? item["updateDate"] ?? "")"
            guard dayKey(when) == todayKey() else { continue }
            guard postText(item).contains(postContent) else { continue }
            return taskPost(from: item)
        }
        // 宽松回落：日期字段对不上时，内容含任务文案的也认（列表默认按时间倒序，第一条就是刚发的）
        for item in items {
            guard postText(item).contains(postContent) else { continue }
            return taskPost(from: item)
        }
        return nil
    }

    /// 「我的文章」第一条兜底（mineArticles 列表第一条，实测跑通）：
    /// 列表按时间倒序，刚发的帖子就是第一条，不看内容不看日期。
    /// contentMatched 只标记这条是否恰好是任务文案，供删帖把关用。
    private static func firstListPost(userId: String) async -> TaskPost? {
        guard let res = try? await ZeehoClient.shared.get(
            "\(base)/community/mineArticleInfo",
            query: ["userId": userId, "page": "1", "pageSize": "10"]
        ) else { return nil }
        guard let first = articleList(res["data"]).first else { return nil }
        return taskPost(from: first, contentMatched: postText(first).contains(postContent))
    }

    /// 社区动态兜底（feed + ownPostId）：
    /// 我的动态里拿不到 ID 时，从 feed 按 userId 找自己的帖子（不看内容）。
    private static func feedTaskPost(userId: String) async -> TaskPost? {
        guard let res = try? await ZeehoClient.shared.get(
            "\(base)/community/qbTzInfoNewV2",
            query: ["page": "1", "pageSize": "20", "postModule": "2", "slidingType": "1"]
        ) else { return nil }
        for item in articleList(res["data"]) {
            let uid = "\(item["userId"] ?? item["createBy"] ?? item["uid"] ?? "")"
            guard uid == userId else { continue }
            return taskPost(from: item, contentMatched: postText(item).contains(postContent))
        }
        return nil
    }

    /// 发帖后列表索引有延迟：500ms/1s/2s 三次重查（我的动态 → 社区动态 → 我的动态第一条都试）
    private static func waitForTaskPost(userId: String) async -> TaskPost? {
        let delays: [UInt64] = [500_000_000, 1_000_000_000, 2_000_000_000]
        for delay in delays {
            try? await Task.sleep(nanoseconds: delay)
            if let post = await findTaskPost(userId: userId) { return post }
            if let post = await feedTaskPost(userId: userId) { return post }
            if let post = await firstListPost(userId: userId) { return post }
        }
        return nil
    }

    /// 历史残留清理：内容匹配任务文案的旧帖（每天最多清 5 条，best effort）
    private static func sweepLeftovers(userId: String) async {
        guard let res = try? await ZeehoClient.shared.get(
            "\(base)/community/mineArticleInfo",
            query: ["userId": userId, "page": "1", "pageSize": "30"]
        ) else { return }
        var removed = 0
        for item in articleList(res["data"]) {
            guard removed < 5 else { break }
            let text = "\(item["postcontent"] ?? item["content"] ?? item["postContent"] ?? "")"
            guard text.contains(postContent) else { continue }
            let when = "\(item["createDate"] ?? item["createTime"] ?? item["updateDate"] ?? "")"
            guard dayKey(when) != todayKey() else { continue }  // 今天的已在主链处理
            guard let post = taskPost(from: item) else { continue }
            if await deletePost(post.articleId) {
                removed += 1
                await stepDelay()
            }
        }
    }

    private static func accepted(_ res: [String: Any], already: [String]) -> Bool {
        let code = ZeehoClient.codeString(res["code"])
        if code == "10000" { return true }
        let message = "\(res["message"] ?? res["msg"] ?? "")"
        return already.contains(where: { message.contains($0) })
    }

    /// 点赞：postId + kindFlag 0；失败再带 tuuid。
    private static func likePost(_ articleId: String) async -> Bool {
        let already = ["已点", "重复", "已赞"]
        if let res = try? await ZeehoClient.shared.post(
            "\(base)/socialCommu/likeFavoriteInfo",
            body: ["postId": articleId, "kindFlag": "0"]
        ), accepted(res, already: already) {
            return true
        }
        if let res = try? await ZeehoClient.shared.post(
            "\(base)/socialCommu/likeFavoriteInfo",
            body: ["postId": articleId, "tuuid": articleId, "kindFlag": "0"]
        ), accepted(res, already: already) {
            return true
        }
        return false
    }

    /// 分享计数 PUT 带 `{}` body（实测实锤，空 body 服务端会拒），再打积分接口。
    private static func sharePost(_ postId: String) async -> Bool {
        let already = ["已分享", "重复", "上限"]
        let share = try? await ZeehoClient.shared.put("\(base)/article/share/\(postId)", body: [:])
        let shareOK = share.map { accepted($0, already: already) } ?? false
        let bonus = try? await ZeehoClient.shared.get("\(mine)/integral/adjustByShare")
        let bonusOK = bonus.map { accepted($0, already: already + ["分享"]) } ?? false
        return shareOK || bonusOK
    }

    /// 删帖：postType=0 才是普通帖子；=1 是活动帖，网关判 30121 permit error（实测实锤）
    private static func deletePost(_ articleId: String) async -> Bool {
        let already = ["已删", "不存在", "找不到"]
        if let res = try? await ZeehoClient.shared.delete(
            "\(base)/commonArticle/deleteArticle",
            query: ["articleId": articleId, "postType": "0"]
        ), accepted(res, already: already) {
            return true
        }
        return false
    }

    /// 列表解析（data 可能是数组、{list}/{records}/{rows}/{result}
    /// 包一层，甚至只有一条记录时直接回单个帖子对象（兜底行为）
    private static func articleList(_ data: Any?) -> [[String: Any]] {
        if let arr = data as? [[String: Any]] { return arr }
        if let map = data as? [String: Any] {
            for key in ["list", "records", "rows", "data", "result"] {
                if let arr = map[key] as? [[String: Any]] { return arr }
            }
            if postID(map) != nil { return [map] }  // 单对象兜底：能取到 ID 就当一条记录
        }
        return []
    }

    // MARK: - 步骤节奏

    /// 步骤间隔随机化 900–1600ms（对齐每日实跑的参考实现）：固定 300ms 的机械节奏
    /// 是被频控识别的典型特征；waitForTaskPost 的索引重查间隔不在此列（那是等服务端）
    private static func stepDelay() async {
        let ms = UInt64.random(in: 900...1600) * 1_000_000
        try? await Task.sleep(nanoseconds: ms)
    }

    // MARK: - 积分层面判定

    /// 每日社区任务三项的 code（2026-12-09 getByUserId 实测：1023 每日首次发帖 /
    /// 1024 分享内容 / 1026 点赞内容）。code 匹配优先，名字匹配兜底防服务端改文案。
    private static let dailyTaskCodes: [String: String] = [
        "1023": "post", "1024": "share", "1026": "like"
    ]

    /// getByUserId（ZhTaskRes.ps0003_01_002_VOList）单行任务解析结果。
    /// done 语义：completeFlag 非 null 即已完成过（已完成行恒 "0" 且 createDate=完成时间，
    /// 未完成行为 null），不是 "1" 才算完成。
    struct TaskItem {
        let name: String
        let code: String
        let remarks: String
        let points: Int
        let isDaily: Bool          // integralType == "3"（每日任务）
        let isDone: Bool           // completeFlag 非 null
        let completedDay: String?  // createDate 归一化成 yyyy-MM-dd
        let quotaUsed: Int?
        let quotaMax: Int?

        /// 是否今天已完成：完成标记（或配额打满）且时间落在今天。
        /// completedDay 为 nil 时放行——一次性任务（注册/首绑）只有历史日期，
        /// 每日任务没做过的话行本身没有完成事实。
        var doneToday: Bool {
            let dayOK = completedDay == nil || completedDay == todayKey()
            if isDone, dayOK { return true }
            if let used = quotaUsed, let cap = quotaMax, cap > 0, used >= cap, dayOK { return true }
            return false
        }
    }

    /// 逐项识别社区任务完成状态（签到/发帖/点赞/分享/推荐注册等全量规则行）
    static func taskItems(userId: String) async -> [TaskItem] {
        guard let res = try? await ZeehoClient.shared.get(
            "\(mine)/integral/getByUserId",
            query: ["userId": userId, "page": "1", "pageSize": "30"]
        ) else { return [] }
        return integralList(res["data"]).map { row in
            let remarks = "\(row["remarks"] ?? "")"
            let quota = parseQuota(remarks)
            let created = dayKey("\(row["createDate"] ?? row["updateDate"] ?? row["createTime"] ?? "")")
            let flag = row["completeFlag"]
            return TaskItem(
                name: "\(row["name"] ?? row["integralName"] ?? row["ruleName"] ?? row["title"] ?? "")",
                code: "\(row["code"] ?? "")",
                remarks: remarks,
                points: Int(Vehicle.doubleValue(row["integralNumber"]) ?? 0),
                isDaily: "\(row["integralType"] ?? "")" == "3",
                isDone: flag != nil && !(flag is NSNull),
                completedDay: created,
                quotaUsed: quota?.used,
                quotaMax: quota?.cap
            )
        }
    }

    static func doneFromIntegral(userId: String) async -> Bool {
        var post = false, like = false, share = false
        for item in await taskItems(userId: userId) where item.doneToday {
            if let role = dailyTaskCodes[item.code] {
                if role == "post" { post = true }
                else if role == "share" { share = true }
                else { like = true }
                continue
            }
            if (item.name + item.remarks).contains("社区任务") { return true }
            if item.name.contains("发帖") || item.name.contains("帖子") || item.name.contains("发布") { post = true }
            else if item.name.contains("点赞") { like = true }
            else if item.name.contains("分享") { share = true }
        }
        // 三类都齐才算完成（实测判定）：post || (like && share) 会把
        // 「发帖成功但分享失败」误判成完成，分享分没领到就落闸
        return post && like && share
    }

    /// remarks 形如「每日上限1次  (1/1)」→（已用, 上限）；无配额段返回 nil
    private static func parseQuota(_ remarks: String) -> (used: Int, cap: Int)? {
        guard let match = remarks.range(of: #"\(\s*(\d+)\s*/\s*(\d+)\s*\)"#, options: .regularExpression) else {
            return nil
        }
        let inner = String(remarks[match]).filter { $0.isNumber || $0 == "/" }
        let parts = inner.split(separator: "/")
        guard parts.count == 2, let used = Int(parts[0]), let cap = Int(parts[1]), cap > 0 else {
            return nil
        }
        return (used, cap)
    }

    private static func integralList(_ data: Any?) -> [[String: Any]] {
        if let list = data as? [[String: Any]] { return list }
        guard let map = data as? [String: Any] else { return [] }
        // 官方字段：任务规则列表挂在 ps0003_01_002_VOList（2026-12-09 实测）
        if let list = map["ps0003_01_002_VOList"] as? [[String: Any]] { return list }
        if let list = map["list"] as? [[String: Any]] { return list }
        for value in map.values {
            guard let list = value as? [[String: Any]], let first = list.first else { continue }
            if first["integralNumber"] != nil || first["remarks"] != nil || first["integralType"] != nil {
                return list
            }
        }
        return []
    }
}

/// 串行执行发帖，避免小组件刷新和页面同步同时 create
private actor CommunityTaskLock {
    func run(_ body: @Sendable () async -> CommunityTask.Result) async -> CommunityTask.Result {
        await body()
    }
}
