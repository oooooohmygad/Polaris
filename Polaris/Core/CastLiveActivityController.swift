import ActivityKit
import Foundation

#if !WIDGET_EXTENSION
enum CastLiveActivityController {
    private static var lastPushKey = ""
    private static var startedAt: Date?

    /// 保活循环：投屏中每 15s 原样续期一次（只刷新 staleDate，不改内容）。
    /// App 被清理 → 循环随进程死亡 → staleDate（30s）过期后系统把活动标 stale，
    /// Widget 端 isStale 显示「投屏已断开」，不再误报投屏中。
    private static var keepAliveTask: Task<Void, Never>?
    private static let renewInterval: TimeInterval = 15
    private static let staleAfter: TimeInterval = 30

    /// 独立于投屏控制器存活探测：由 CPMirrorController 注册，返回「投屏是否真的还在」。
    /// 灵动岛续期循环每 15s 问一次，连续 `islandDeadStreakThreshold` 拍（30s）判定已死就结束活动。
    /// 车机断电/离网后 Wi-Fi 消失、`localIPv4()` 为空，即使后台 @MainActor 看门狗任务被节流，
    /// 进程级循环仍能在 30s 内结束灵动岛（问题 4），不依赖 controller 是否被释放。
    private static var livenessProbe: (() -> Bool)?
    private static var deadStreak = 0

    static func setLivenessProbe(_ probe: @escaping () -> Bool) {
        livenessProbe = probe
    }

    static func sync(hasVideo: Bool, running: Bool, dashboard: Bool, sizeText: String) {
        let work = {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            let live = hasVideo && running
            if !live {
                lastPushKey = ""
                startedAt = nil
                deadStreak = 0
                stopKeepAlive()
                for activity in Activity<CastActivityAttributes>.activities {
                    Task { await activity.end(nil, dismissalPolicy: .immediate) }
                }
                return
            }
            if startedAt == nil { startedAt = Date() }
            let detail = dashboard ? "本机 + 仪表" : "本机 CarPlay"
            let title = dashboard ? "仪表投屏中" : "CarPlay 投屏中"
            let size = sizeText.isEmpty ? "CarPlay" : sizeText
            let key = "\(detail)|\(size)"
            let state = CastActivityAttributes.ContentState(
                title: title,
                detail: detail,
                sizeText: size,
                dashboard: dashboard,
                startedAt: startedAt ?? Date()
            )
            let content = ActivityContent(
                state: state,
                staleDate: Date().addingTimeInterval(staleAfter)
            )
            if let activity = Activity<CastActivityAttributes>.activities.first {
                guard key != lastPushKey else { return }
                lastPushKey = key
                Task { await activity.update(content) }
            } else {
                lastPushKey = key
                let attributes = CastActivityAttributes(sessionID: "carplay")
                _ = try? Activity.request(attributes: attributes, content: content, pushType: nil)
            }
            deadStreak = 0
            startKeepAlive()
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    /// 活动存在期间周期续期 staleDate；内容去重只挡「内容更新」，不挡续期。
    /// 每拍先问存活探针：投屏控制器已判死（或进程被回收、探针不再回报）时，
    /// 连续 `islandDeadStreakThreshold` 拍结束活动，避免后台「一直显示投屏中」（问题 4）。
    private static func startKeepAlive() {
        guard keepAliveTask == nil else { return }
        keepAliveTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(renewInterval * 1_000_000_000))
                guard !Task.isCancelled else { break }
                guard let activity = Activity<CastActivityAttributes>.activities.first else {
                    deadStreak = 0
                    break
                }
                if let probe = livenessProbe, !probe() {
                    deadStreak += 1
                    if ProjectionResumePolicy.shouldEndCastIsland(deadStreak: deadStreak) {
                        stopKeepAlive()
                        for act in Activity<CastActivityAttributes>.activities {
                            Task { await act.end(nil, dismissalPolicy: .immediate) }
                        }
                        break
                    }
                    // 只判死、不续期：这一拍内活动进入 stale 窗口，下一拍仍确认才真正结束
                    continue
                }
                deadStreak = 0
                let renewed = ActivityContent(
                    state: activity.content.state,
                    staleDate: Date().addingTimeInterval(staleAfter)
                )
                await activity.update(renewed)
            }
        }
    }

    private static func stopKeepAlive() {
        keepAliveTask?.cancel()
        keepAliveTask = nil
    }
}
#endif
