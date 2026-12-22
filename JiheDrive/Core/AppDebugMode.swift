import Foundation
import Combine

private enum AppDebugDefaults {
    static let key = "app.debugMode"
}

/// 全局调试模式：默认关。关闭时各模块不写通信/投屏日志，降低开销。
@MainActor
final class DebugModeStore: ObservableObject {
    static let shared = DebugModeStore()

    @Published var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: AppDebugDefaults.key) }
    }

    /// 任意线程可读（日志写入路径用）；与 `isEnabled` 同源 UserDefaults。
    nonisolated static var isLoggingEnabled: Bool {
        UserDefaults.standard.bool(forKey: AppDebugDefaults.key)
    }

    private init() {
        isEnabled = UserDefaults.standard.bool(forKey: AppDebugDefaults.key)
    }

    func toggle() {
        isEnabled.toggle()
    }
}
