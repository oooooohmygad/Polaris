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
final class PolarisChargeBackgroundKeepAlive {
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

    private(set) var isActive = false
    /// 静音保活播放器此刻是否正在占用音频会话（供 CPKeepAlive / 仪表保活协调释放）
    var isPlayingAudio: Bool { player?.isPlaying == true }
    private var player: AVAudioPlayer? {
        didSet { Self.setPlayingAudioFlag(player?.isPlaying == true) }
    }
    private var watchdog: Timer?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var resignRevive: DispatchWorkItem?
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
            // 前台期间 SwiftUI 轮询天然运行，绝不在前台启动静音播放器占用蓝牙 A2DP 音频通道；
            // 仅在已经处于非前台（退后台/锁屏）时立刻启动保活，否则等 willResignActive / didEnterBackground 接管。
            if UIApplication.shared.applicationState != .active {
                ensurePlayingIfNeeded()
            }
            startWatchdog()
        } else {
            guard isActive || player != nil || bgTask != .invalid else { return }
            isActive = false
            isInterrupted = false
            resignRevive?.cancel()
            resignRevive = nil
            watchdog?.invalidate()
            watchdog = nil
            player?.stop()
            player = nil
            endBackgroundTask()
            // 若 CarPlay 投屏正在用同一音频会话，绝不把它关掉
            if !CPKeepAlive.shared.isRunning {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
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

    private func ensurePlayingIfNeeded() {
        guard isActive, !isInterrupted else { return }
        // 前台不需要音频保活：停掉静音播放并释放音频会话（CarPlay 保活在跑时不动它），
        // 避免程序打开期间长期占着蓝牙耳机/车机 A2DP 音频通路造成干扰或抢焦点。
        if UIApplication.shared.applicationState == .active {
            stopPlayerOnly()
            return
        }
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
            // 48 kHz 硬件原生采样率 + 极低幅非零波形，既不被当全零静音挂起，又不引起蓝牙音频重采样干扰
            p.volume = 0.005
            if !p.isPlaying {
                p.prepareToPlay()
            }
            player = p
            if !(p.isPlaying || p.play()) {
                player = nil
                PolarisDiagnosticLog.log("AUDIO", "充电后台保活启动失败")
            } else {
                Self.setPlayingAudioFlag(true)
                PolarisDiagnosticLog.log("AUDIO", "充电后台保活已激活（48kHz 静音）")
            }
        } catch {
            player = nil
            PolarisDiagnosticLog.log("AUDIO", "充电后台保活异常：\(error.localizedDescription)")
        }
    }

    private func stopPlayerOnly() {
        let hadPlayer = player != nil
        player?.stop()
        player = nil
        if hadPlayer {
            PolarisDiagnosticLog.log("AUDIO", "充电后台保活已暂停（回前台释放音频通道）")
        }
        if hadPlayer, !CPKeepAlive.shared.isRunning {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func startWatchdog() {
        watchdog?.invalidate()
        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.ensurePlayingIfNeeded()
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
                guard let self, self.isActive, !self.isInterrupted else { return }
                guard UIApplication.shared.applicationState != .active, !CPKeepAlive.shared.isRunning else { return }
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
            Task { @MainActor [weak self] in
                guard let self, self.isActive, !self.isInterrupted else { return }
                self.renewBackgroundTaskIfNeeded()
                self.resignRevive?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.isActive, !self.isInterrupted else { return }
                        self.ensurePlayingIfNeeded()
                    }
                }
                self.resignRevive = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
            }
        }
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.resignRevive?.cancel()
                self.resignRevive = nil
                self.renewBackgroundTaskIfNeeded()
                self.ensurePlayingIfNeeded()
            }
        }
        nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.resignRevive?.cancel()
                self.resignRevive = nil
                self.endBackgroundTask()
                self.stopPlayerOnly()
            }
        }
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.resignRevive?.cancel()
                self.resignRevive = nil
                self.endBackgroundTask()
                self.stopPlayerOnly()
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
            let sample = Int16((sin(Double(i) * omega) * 2.0).rounded())
            appendLE16(UInt16(bitPattern: sample))
        }
        return try AVAudioPlayer(data: wav, fileTypeHint: AVFileType.wav.rawValue)
    }
}
#endif
