import Foundation

/// 设备 Store 共用的轮询壳：启停 Task、按秒间隔循环，业务只实现 `tick`。
@MainActor
final class DevicePollLoop {
    private(set) var isRunning = false
    private var task: Task<Void, Never>?

    /// - Parameters:
    ///   - interval: 每次 tick 后的休眠秒数（调用方负责钳制）
    ///   - bootstrap: 首次进入循环前可选准备（如彦阳探测）
    ///   - tick: 单次轮询体
    func start(
        interval: @escaping @MainActor () -> TimeInterval,
        bootstrap: (@MainActor () async -> Void)? = nil,
        tick: @escaping @MainActor () async -> Void
    ) {
        stop()
        isRunning = true
        task = Task { [weak self] in
            if let bootstrap { await bootstrap() }
            while !Task.isCancelled {
                guard let self, self.isRunning else { break }
                await tick()
                let seconds = max(0.15, interval())
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            }
        }
    }

    func stop() {
        isRunning = false
        task?.cancel()
        task = nil
    }
}

/// UserDefaults 持久化的轮询间隔（秒），读写时钳制在 `[min, max]`。
@MainActor
func devicePollInterval(
    key: String,
    default defaultValue: TimeInterval,
    min: TimeInterval = 0.2,
    max: TimeInterval = 10
) -> TimeInterval {
    let stored = UserDefaults.standard.double(forKey: key)
    let value = stored >= min ? stored : defaultValue
    return Swift.min(Swift.max(value, min), max)
}

@MainActor
func setDevicePollInterval(
    _ value: TimeInterval,
    key: String,
    min: TimeInterval = 0.2,
    max: TimeInterval = 10
) -> TimeInterval {
    let clamped = Swift.min(Swift.max(value, min), max)
    UserDefaults.standard.set(clamped, forKey: key)
    return clamped
}
