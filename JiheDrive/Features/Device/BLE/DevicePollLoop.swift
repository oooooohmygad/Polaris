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
        // 已经在跑就不要先停再起。投屏启动会再调一次，原先这里把活着的
        // 轮询 Task 取消掉，新 Task 排在 CarPlay 占满的主线程后面，
        // 保护板数据就冻住，直到进详情页又 start 一次才恢复。
        if isRunning { return }
        isRunning = true
        task = Task { [weak self] in
            if let bootstrap { await bootstrap() }
            while !Task.isCancelled {
                guard let self, self.isRunning else { break }
                // tick 前先让一次调度权：投屏等重负载场景下主线程排队的
                // 渲染/触摸帧先走，轮询不与 UI 抢同一帧。
                // （tick 本体保持 @MainActor 不搬：BLE 委托回调固定在主队列
                // （CBCentralManager queue: .main），write 已是非隔离 async 跑在
                // 协作线程池，tick 里主线程同步段只剩帧构造与 @Published 写，
                // 搬家无收益、动 8 个 store 的隔离标注回归风险大。）
                await Task.yield()
                await tick()
                let seconds = max(0.2, interval())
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
    min: TimeInterval = 0.5,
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
    min: TimeInterval = 0.5,
    max: TimeInterval = 10
) -> TimeInterval {
    let clamped = Swift.min(Swift.max(value, min), max)
    UserDefaults.standard.set(clamped, forKey: key)
    return clamped
}
