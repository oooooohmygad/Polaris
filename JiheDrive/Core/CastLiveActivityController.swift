import ActivityKit
import Foundation

#if !WIDGET_EXTENSION
enum CastLiveActivityController {
    private static var lastPushKey = ""
    private static var startedAt: Date?
    private static var currentActivity: Activity<CastActivityAttributes>?

    /// App 活着时续期。进程终止后由系统标记活动过期，下次启动结束旧活动。
    private static var keepAliveTask: Task<Void, Never>?
    private static let renewInterval: TimeInterval = 8
    private static let staleAfter: TimeInterval = 18

    static func endAll() {
        lastPushKey = ""
        startedAt = nil
        stopKeepAlive()
        currentActivity = nil
        for activity in Activity<CastActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    static func sync(hasVideo: Bool, running: Bool, dashboard: Bool, sizeText: String) {
        let work = {
            let live = hasVideo && running
            if !live {
                endAll()
                return
            }
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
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
            if let activity = currentActivity {
                guard key != lastPushKey else { return }
                lastPushKey = key
                Task { await activity.update(content) }
            } else {
                lastPushKey = key
                let attributes = CastActivityAttributes(sessionID: UUID().uuidString)
                currentActivity = try? Activity.request(attributes: attributes, content: content, pushType: nil)
            }
            if let activity = currentActivity { startKeepAlive(for: activity) }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    /// 活动存在期间周期续期 staleDate；内容去重只挡「内容更新」，不挡续期。
    private static func startKeepAlive(for activity: Activity<CastActivityAttributes>) {
        guard keepAliveTask == nil else { return }
        keepAliveTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(renewInterval * 1_000_000_000))
                guard !Task.isCancelled, currentActivity?.id == activity.id else { return }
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
