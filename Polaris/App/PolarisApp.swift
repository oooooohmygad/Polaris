import SwiftUI
#if POLARIS_FULL_RUNTIME
import Darwin
#endif
import UserNotifications

@main
struct PolarisApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        PolarisStorageMigration.migrateIfNeeded()
        #if POLARIS_FULL_RUNTIME
        // Preserve the original instrument App startup protection against
        // socket peer disconnects; network APIs still report write errors.
        signal(SIGPIPE, SIG_IGN)
        #endif
        ResourceCache.bootstrap()
        CPAccessoryIdentity.prepareImportDirectory()
        UNUserNotificationCenter.current().delegate = NotificationGate.shared
        // 后台消息刷新任务（BGAppRefreshTask，免 entitlement）
        MessageBackgroundRefresh.register()
        // 崩溃留痕：异常退出写 crash-report.txt，下次启动并入投屏日志
        MirrorCrashCatcher.install()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .background(BrandLaunchProbe().frame(width: 0, height: 0))
        }
    }
}

/// 方向门控：普通页面默认竖屏；CarPlay 保留原有手动方向，原生仪表可随设备旋转。
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientationMask: UIInterfaceOrientationMask = .portrait

    #if POLARIS_FULL_RUNTIME
    // Independent of CarPlay's existing explicit fullscreen direction mask.
    private static var instrumentRotationAllowed = false

    @MainActor
    static func setInstrumentRotationAllowed(_ allowed: Bool) {
        guard instrumentRotationAllowed != allowed else { return }
        instrumentRotationAllowed = allowed
        // Don't override the existing CarPlay explicit landscape selection.
        guard orientationMask == .portrait else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive })
                ?? scenes.first(where: { $0.activationState == .foregroundInactive }) else { return }
        if let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController {
            var current: UIViewController? = root
            while let controller = current {
                controller.setNeedsUpdateOfSupportedInterfaceOrientations()
                current = controller.presentedViewController
            }
        }
        // Opening the instrument permits normal system rotation, without
        // forcing landscape. Returning to the portrait-only host restores it.
        if !allowed && scene.interfaceOrientation.isLandscape {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
        }
    }
    #endif

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        #if POLARIS_FULL_RUNTIME
        if Self.instrumentRotationAllowed && Self.orientationMask == .portrait {
            return .allButUpsideDown
        }
        #endif
        return Self.orientationMask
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
