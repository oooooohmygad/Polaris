import AVFoundation
import Foundation
import UIKit

#if !WIDGET_EXTENSION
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

    private(set) var isActive = false
    private var player: AVAudioPlayer?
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
            ensurePlayingIfNeeded()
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
        // CarPlay 投屏已持有后台音频资格，复用即可，不重复创建播放器
        if CPKeepAlive.shared.isRunning {
            player?.stop()
            player = nil
            return
        }
        if player?.isPlaying == true,
           (AVAudioSession.sharedInstance().category == .playback || AVAudioSession.sharedInstance().category == .playAndRecord) {
            return
        }
        let session = AVAudioSession.sharedInstance()
        do {
            if session.category != .playback, session.category != .playAndRecord {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            } else if !session.categoryOptions.contains(.mixWithOthers) {
                try session.setCategory(session.category, mode: session.mode,
                                        options: session.categoryOptions.union(.mixWithOthers))
            }
            try session.setActive(true)
            let p = try player ?? Self.makeSilentPlayer()
            p.numberOfLoops = -1
            // 人耳不可闻（18Hz 极低频非零波形），确保硬件量化后非全零，避免被 iOS 当空静音 30s 挂起
            p.volume = 0.015
            p.prepareToPlay()
            player = p
            if !p.play() {
                player = nil
            }
        } catch {
            player = nil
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
                guard let self, self.isActive else { return }
                // 首页动态视频等组件把音频类别改成 .ambient 会导致锁屏立即断保活：检测到 categoryChange 立刻夺回 .playback
                if let reasonRaw,
                   let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw),
                   reason == .categoryChange {
                    self.player?.stop()
                    self.player = nil
                }
                self.ensurePlayingIfNeeded()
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
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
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
                self.endBackgroundTask()
                if self.isActive { self.ensurePlayingIfNeeded() }
            }
        }
    }

    /// 2 秒 8kHz 单声道 20Hz 极低幅正弦 PCM WAV（16KB 内存，零磁盘 I/O）
    private static func makeSilentPlayer() throws -> AVAudioPlayer {
        let sampleRate = 8000
        let count = sampleRate * 2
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
        let omega = 2.0 * Double.pi * 18.0 / Double(sampleRate)
        for i in 0..<count {
            let sample = Int16((sin(Double(i) * omega) * 40.0).rounded())
            appendLE16(UInt16(bitPattern: sample))
        }
        return try AVAudioPlayer(data: wav, fileTypeHint: AVFileType.wav.rawValue)
    }
}
#endif
