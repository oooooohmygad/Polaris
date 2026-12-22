import BackgroundTasks
import Foundation

/// 后台消息刷新：BGAppRefreshTask（免 entitlement，免费签名侧载可用）。
/// iOS 按用户使用习惯机会性调度（earliestBeginDate 15 分钟起步，不保证准时），
/// 到手后拉一次收件箱，新消息发本地通知——锁屏也能弹，
/// 缓解「消息只能打开 App 才能收到」。真正实时推送仍需 APNs（付费开发者账号）。
enum MessageBackgroundRefresh {
    static let taskId = "com.qianxu.jihedrive.messagerefresh"

    /// App 进后台时提交一次请求
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: taskId)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// 必须在 didFinishLaunching 返回前注册；系统唤醒后拉消息 + 发通知。
    /// launchHandler 是非隔离闭包：MainActor 工作全部进 Task，expiration 只 cancel——
    /// 取消会顺着 ZeehoClient 的 CancellationError 让刷新提前返回，完成后统一 setTaskCompleted。
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskId, using: nil) { task in
            let work = Task { @MainActor in
                await MessageStore.shared.refresh(notifyNew: true)
                schedule()  // 按系统约定，handler 里排下一次
                task.setTaskCompleted(success: !Task.isCancelled)
            }
            task.expirationHandler = {
                work.cancel()
            }
        }
    }
}
