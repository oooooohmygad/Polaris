import AVFoundation
import Foundation
import UIKit

#if !WIDGET_EXTENSION
private final class ChargeAudioPlayingBox: @unchecked Sendable {
    static let shared = ChargeAudioPlayingBox()
    private let lock = NSLock()
    private var playing = false

    func get() -> Bool { lock.withLock { playing } }
    func set(_ value: Bool) { lock.withLock { playing = value } }
}

/// 充电灵动岛后台保活：仅在「车辆充电中（未满 100%）」期间激活极低幅无声音频（mixWithOthers）
/// + 系统后台任务双保险，防止锁屏/切后台后被 iOS 挂起，使锁屏与灵动岛持续实时刷新至 100%。
///
/// 边界纪律：
/// - 未充电、充满 100%、拔枪或退出登录时立刻停播并释放音频会话，平时零耗电；
/// - 若 CarPlay 投屏保活（CPKeepAlive）正在运行，不抢占或关闭其音频会话；
/// - 使用 `.playback` + `.mixWithOthers`，绝不打断音乐、导航语音或通话；来电/Siri 中断结束后自动恢复。
@MainActor
final class PolarisChargeBackgroundKeepAlive: ObservableObject {
    static let shared = PolarisChargeBackgroundKeepAlive()

    private static let enabledKey = "polaris.charge.backgroundKeepAlive"

    static var enabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: enabledKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: enabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            if !newValue {
                shared.setChargingActive(false)
            }
        }
    }

    /// 线程安全只读快照（供跨模块 AudioSessionCoordinator 查询，绝不阻塞主线程）
    nonisolated static var isAudioKeepAlivePlaying: Bool {
        ChargeAudioPlayingBox.shared.get()
    }

    private static func setPlayingAudioFlag(_ value: Bool) {
        ChargeAudioPlayingBox.shared.set(value)
    }

    @Published private(set) var isActive = false
    /// 后台定时保活心跳回调：由 `PolarisChargeRefreshModifier` 注册，作为 SwiftUI `.task` 之外的 RunLoop 独立拉电兜底，
    /// 防止锁屏后 SwiftUI 视图树挂起导致充电灵动岛停更翻黄。
    var onBackgroundTick: (() -> Void)?
    /// 静音保活播放器此刻是否正在占用音频会话（供 CPKeepAlive / 仪表保活协调释放）
    var isPlayingAudio: Bool { player?.isPlaying == true }
    private var player: AVAudioPlayer? {
        didSet { Self.setPlayingAudioFlag(player?.isPlaying == true) }
    }
    private var watchdog: Timer?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var observing = false
    private var isInterrupted = false

    private init() {}

    func setChargingActive(_ active: Bool) {
        let shouldRun = active && Self.enabled
        if shouldRun {
            guard !isActive else {
                ensurePlayingIfNeeded()
                return
            }
            isActive = true
            isInterrupted = false
            observeIfNeeded()
            PolarisDiagnosticLog.log("AUDIO", "充电后台保活已启动（前台预持 48kHz 非零静音，锁屏不中断）")
            // 关键：必须在「前台」就开始播放 48 kHz / -78 dBFS 非零静音（.playback + .mixWithOthers），
            // 才能让 iOS runningboardd 在用户按下锁屏键之前就持有有效的 audio 后台运行资格；
            // 过去推迟到 willResignActive 才起播，CoreAudio 来不及出首帧就被挂起，导致 30 秒后电量停止更新、灵动岛翻黄。
            // 未充电或充满 100% 后立刻停播释放；充电中已在播时直接短路，不重复 setActive，不打断蓝牙音乐。
            ensurePlayingIfNeeded()
            startWatchdog()
        } else {
            guard isActive || player != nil || bgTask != .invalid else { return }
            isActive = false
            isInterrupted = false
            watchdog?.invalidate()
            watchdog = nil
            player?.stop()
            player = nil
            endBackgroundTask()
            PolarisDiagnosticLog.log("AUDIO", "充电后台保活已关闭")
            // 若 CarPlay 投屏正在用同一音频会话，绝不把它关掉
            if !CPKeepAlive.shared.isRunning {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    /// 锁屏 / 切后台瞬间同步确认后台保活播放器正在运行，并续期系统后台任务兜底。
    func activateForBackgroundTransition() {
        guard isActive, !isInterrupted else { return }
        renewBackgroundTaskIfNeeded()
        ensurePlayingIfNeeded()
    }

    /// 退后台瞬间申请一份系统后台任务作为音频中断/切换过渡期的兜底续命
    func renewBackgroundTaskIfNeeded() {
        guard isActive else { return }
        if bgTask != .invalid {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "polaris.charge.live") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endBackgroundTask()
            }
        }
    }

    private func endBackgroundTask() {
        guard bgTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(bgTask)
        bgTask = .invalid
    }

    private var lastBackgroundTickUptime: TimeInterval = 0

    private func ensurePlayingIfNeeded() {
        guard isActive, !isInterrupted else { return }
        // CarPlay 投屏已持有后台音频资格，复用即可，不重复创建播放器
        if CPKeepAlive.shared.isRunning {
            player?.stop()
            player = nil
            return
        }
        let session = AVAudioSession.sharedInstance()
        let categoryOK = (session.category == .playback || session.category == .playAndRecord)
            && session.categoryOptions.contains(.mixWithOthers)
        if player?.isPlaying == true, categoryOK {
            return
        }
        do {
            if session.category != .playback && session.category != .playAndRecord {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            } else if !session.categoryOptions.contains(.mixWithOthers) {
                try session.setCategory(session.category, mode: session.mode,
                                        options: session.categoryOptions.union(.mixWithOthers))
            }
            try session.setActive(true)
            let p = try player ?? Self.makeSilentPlayer()
            p.numberOfLoops = -1
            // 关键：volume 保持 1.0，由波形本身控制为 ±4 LSB（-78 dBFS，人耳与耳机完全听不见）。
            // 过去 volume=0.005 × ±2 LSB = 0.01 量化成数字全零，被 iOS 26/27 mediaserverd 判假静音挂起！
            p.volume = 1.0
            if !p.isPlaying {
                p.prepareToPlay()
            }
            player = p
            if !(p.isPlaying || p.play()) {
                player = nil
                PolarisDiagnosticLog.log("AUDIO", "充电后台保活启动失败（play 返回 false，state=\(UIApplication.shared.applicationState.rawValue)）")
            } else {
                Self.setPlayingAudioFlag(true)
                PolarisDiagnosticLog.log("AUDIO", "充电后台保活已激活（48kHz/-78dBFS 非零静音，state=\(UIApplication.shared.applicationState.rawValue)）")
            }
        } catch {
            player = nil
            PolarisDiagnosticLog.log("AUDIO", "充电后台保活异常（state=\(UIApplication.shared.applicationState.rawValue)）：\(error.localizedDescription)")
        }
    }

    private func startWatchdog() {
        watchdog?.invalidate()
        lastBackgroundTickUptime = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.ensurePlayingIfNeeded()
                if UIApplication.shared.applicationState != .active {
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - self.lastBackgroundTickUptime >= 15.0 {
                        self.lastBackgroundTickUptime = now
                        self.onBackgroundTick?()
                    }
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func observeIfNeeded() {
        guard !observing else { return }
        observing = true
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let typeRaw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self, self.isActive, let typeRaw,
                      let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
                switch type {
                case .began:
                    self.isInterrupted = true
                    self.renewBackgroundTaskIfNeeded()
                case .ended:
                    self.isInterrupted = false
                    self.ensurePlayingIfNeeded()
                @unknown default:
                    break
                }
            }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self, self.isActive, !self.isInterrupted, !CPKeepAlive.shared.isRunning else { return }
                guard let reasonRaw, let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else { return }
                // 仅当后台保活类别确实被别的组件改出 .playback/.playAndRecord，或旧音频设备断开导致停播时才恢复，
                // 绝不因蓝牙设备接入/同类 .categoryChange 无条件销毁重建播放器惊扰音频。
                if reason == .categoryChange {
                    let cat = AVAudioSession.sharedInstance().category
                    guard cat != .playback, cat != .playAndRecord else { return }
                    self.player?.stop()
                    self.player = nil
                    self.ensurePlayingIfNeeded()
                } else if reason == .oldDeviceUnavailable, self.player?.isPlaying != true {
                    self.ensurePlayingIfNeeded()
                }
            }
        }
        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.player = nil
                self.ensurePlayingIfNeeded()
            }
        }
        nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.activateForBackgroundTransition()
            }
        }
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isActive else { return }
                self.renewBackgroundTaskIfNeeded()
                self.ensurePlayingIfNeeded()
            }
        }
        nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.endBackgroundTask()
                if self.isActive {
                    self.ensurePlayingIfNeeded()
                }
            }
        }
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.endBackgroundTask()
                if self.isActive {
                    self.ensurePlayingIfNeeded()
                }
            }
        }
    }

    /// 1 秒 48 kHz 单声道 20 Hz 极低幅正弦 PCM WAV（硬件原生采样率，零磁盘 I/O，不触发蓝牙 A2DP 重采样抖动）
    private static func makeSilentPlayer() throws -> AVAudioPlayer {
        let sampleRate = 48000
        let count = sampleRate
        let dataBytes = count * 2
        var wav = Data(capacity: 44 + dataBytes)
        func appendLE32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        func appendLE16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        wav.append("RIFF".data(using: .ascii)!)
        appendLE32(UInt32(36 + dataBytes))
        wav.append("WAVEfmt ".data(using: .ascii)!)
        appendLE32(16)
        appendLE16(1)
        appendLE16(1)
        appendLE32(UInt32(sampleRate))
        appendLE32(UInt32(sampleRate * 2))
        appendLE16(2)
        appendLE16(16)
        wav.append("data".data(using: .ascii)!)
        appendLE32(UInt32(dataBytes))
        let omega = 2.0 * Double.pi * 20.0 / Double(sampleRate)
        for i in 0..<count {
            // ±4 LSB（约 -78 dBFS）：人耳及耳机完全听不见，且在 volume=1.0 下保持严格非零 PCM，防止被 iOS 判假静音挂起
            let sample = Int16((sin(Double(i) * omega) * 4.0).rounded())
            appendLE16(UInt16(bitPattern: sample))
        }
        return try AVAudioPlayer(data: wav, fileTypeHint: AVFileType.wav.rawValue)
    }
}
#endif
