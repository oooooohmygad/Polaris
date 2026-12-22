import SwiftUI
import UserNotifications

@main
struct JiheDriveApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        ResourceCache.bootstrap()
        UNUserNotificationCenter.current().delegate = NotificationGate.shared
        // 崩溃留痕：异常退出写 crash-report.txt，下次启动并入投屏日志
        MirrorCrashCatcher.install()
        CastLiveActivityController.endAll()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

/// 方向门控：全 App 默认竖屏；CarPlay 全屏呈现期间放行横屏（由 fullscreen 开关切换）
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientationMask: UIInterfaceOrientationMask = .portrait

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        Self.orientationMask
    }

    /// 后台下载把 App 唤醒来送事件：接住系统给的 completionHandler，
    /// 等 URLSession 的事件都送完（urlSessionDidFinishEvents）再回调，否则会被扣后台配额。
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        AppUpdateDownloader.backgroundCompletion = completionHandler
        AppUpdateDownloader.shared.attachBackgroundSession()
    }

    /// 后台消息刷新的 handler 必须在启动完成前注册，否则 BGTaskScheduler 直接拒绝
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        MessageBackgroundRefresh.register()
        return true
    }
}

/// 前台也弹出横幅，否则人在 App 里时新消息没提示
final class NotificationGate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationGate()

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .badge, .list]
    }
}
