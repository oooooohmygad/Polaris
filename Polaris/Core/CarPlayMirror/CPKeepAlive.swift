import AVFoundation
import CryptoKit
import Security
import UIKit

// MARK: - 会话保活（黑屏修复的关键步骤）

/// CarPlay 会话保活：在前台、虚拟 CarPlay 路由被选中**之前**激活音频会话。
/// 用极低频非零波形占用 playback（mixWithOthers），避免系统把全静音当成假后台音频挂起。
/// 锁屏不靠画中画；中断/路由变化只扶音频，不拆投屏。
final class CPKeepAlive {
    static let shared = CPKeepAlive()

    var onLog: ((String) -> Void)?
    private var player: AVAudioPlayer?
    private var watchdog: Timer?
    private var observing = false
    private var running = false
    private let audioStateLock = NSLock()
    private var _holdsSession = false
    /// 是否已成功持有过音频会话：粘性标志，中断/路由抖动期间不会瞬间翻假。
    /// 后台资格判定用它（isRunning），避免一次抖动就把会话判死。
    private(set) var holdsSession: Bool {
        get { audioStateLock.withLock { _holdsSession } }
        set { audioStateLock.withLock { _holdsSession = newValue } }
    }
    /// Siri / 通话正在占用音频。此期间禁止 setActive / 重开静音播放，
    /// 否则会和系统抢会话，CarPlay 控制连接会被拆掉。
    private(set) var isInterrupted = false
    /// 恢复次数：前 3 次逐条记日志，之后每 10 次记一条（防会话抖动刷屏）
    private var restarts = 0
    /// 退后台前的延迟复活：Siri 也会先走 willResignActive，不能立刻抢音频。
    private var resignRevive: DispatchWorkItem?

    private init() {}

    /// 是否持有保活（主线程读，用于「后台有没有资格活着」的判定）。
    var isRunning: Bool { holdsSession }

    /// 静音播放此刻是否真的在跑：只用于自检展示。
    /// 后台资格判定用粘性的 isRunning（见上），一次抖动不算失去资格。
    var isPlaying: Bool { player?.isPlaying == true }

    /// 锁屏/后台判定用的一行快照：类别、模式、选项、路由、静音播放是否在跑。
    /// 只读不改，出事时导出日志就能一眼看出是「保活没生效」还是「会话被系统收回」。
    func diagnose() -> String {
        let session = AVAudioSession.sharedInstance()
        let route = session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
        return "持有 \(holdsSession ? "是" : "否")，中断 \(isInterrupted ? "是" : "否")"
            + "，类别 \(session.category.rawValue)"
            + "，模式 \(session.mode.rawValue)"
            + "，选项 \(session.categoryOptions.rawValue)"
            + "，路由 \(route.isEmpty ? "无" : route)"
            + "，保活播放 \(player?.isPlaying == true ? "在跑" : "已停")"
            + "，复活 \(restarts) 次"
    }

    /// 前台、启动会话前调用；此后中断/切后台由通知自愈。
    /// 主线程调用时同步生效——退后台前的判定要立刻看到真实结果。
    func start() {
        let body = { [weak self] in
            guard let self else { return }
            self.running = true
            self.restarts = 0
            self.observeIfNeeded()
            self.revive("启动")
            self.restartWatchdog()
        }
        if Thread.isMainThread {
            body()
        } else {
            DispatchQueue.main.async(execute: body)
        }
    }

    /// 停止投屏时调用：停播放与看门狗，释放音频会话。
    func stop() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.running = false
            self.holdsSession = false
            self.isInterrupted = false
            self.resignRevive?.cancel()
            self.resignRevive = nil
            self.watchdog?.invalidate()
            self.watchdog = nil
            self.player?.stop()
            self.player = nil
            // 若充电后台保活正在用同一音频会话，绝不关掉它；无其他保活时才释放给其他蓝牙/音乐应用
            #if !WIDGET_EXTENSION
            let chargePlaying = MainActor.assumeIsolated {
                PolarisChargeBackgroundKeepAlive.shared.isPlayingAudio
            }
            #else
            let chargePlaying = false
            #endif
            if !chargePlaying {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    /// 重新激活（切前台/中断结束/路由变化/类别被改时调用）。
    private func revive(_ reason: String) {
        guard running, !isInterrupted else { return }
        let session = AVAudioSession.sharedInstance()
        if player?.isPlaying == true,
           (session.category == .playback || session.category == .playAndRecord),
           session.categoryOptions.contains(.mixWithOthers) {
            holdsSession = true
            return
        }
        restarts += 1
        let ok = play()
        if restarts <= 3 || restarts % 10 == 0 {
            let msg = ok ? "CarPlay 后台保活已恢复（\(reason)，第 \(restarts) 次）"
                         : "CarPlay 后台保活恢复失败（\(reason)）"
            PolarisDiagnosticLog.log("AUDIO", msg)
            onLog?(ok ? "后台保持已恢复（\(reason)，第 \(restarts) 次）"
                      : "后台保持恢复失败（\(reason)）")
        }
    }

    /// 激活会话并确保保活播放器在跑。
    /// 已经在播且类别/选项正确时直接短路，避免重复 setActive(true) 惊扰蓝牙 A2DP 音频设备。
    private func play() -> Bool {
        let session = AVAudioSession.sharedInstance()
        let categoryOK = (session.category == .playback || session.category == .playAndRecord)
            && session.categoryOptions.contains(.mixWithOthers)
        if player?.isPlaying == true, categoryOK {
            holdsSession = true
            return true
        }
        do {
            if session.category != .playback && session.category != .playAndRecord {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            } else if !session.categoryOptions.contains(.mixWithOthers) {
                try session.setCategory(session.category, mode: session.mode,
                                        options: session.categoryOptions.union(.mixWithOthers))
            }
            try session.setActive(true)
            let player = try self.player ?? Self.makePlayer()
            player.numberOfLoops = -1
            // volume=1.0 配合 ±4 LSB（-78 dBFS），保持非零 PCM 防 iOS 26/27 假静音挂起，同时完全不可闻
            player.volume = 1.0
            if !player.isPlaying {
                player.prepareToPlay()
            }
            self.player = player
            guard player.isPlaying || player.play() else {
                self.player = nil
                return false
            }
            self.holdsSession = true
            return true
        } catch {
            PolarisDiagnosticLog.log("AUDIO", "CarPlay 后台保活激活失败：\(error.localizedDescription)")
            onLog?("后台保活激活失败：\(error.localizedDescription)")
            return false
        }
    }

    /// 48 kHz（iOS 与蓝牙 A2DP 硬件原生采样率）/ 20 Hz 极低振幅正弦，人耳听不见。
    /// 使用 48 kHz 避免系统音频管线做 8 kHz→48 kHz 连续重采样干扰蓝牙音频；非零波形防止被当假静音挂起。
    private static func makePlayer() throws -> AVAudioPlayer {
        let sampleRate: UInt32 = 48000
        let samples = 48000
        var wav = Data()
        wav.reserveCapacity(44 + samples * 2)
        func ascii(_ s: String) { wav.append(contentsOf: s.utf8) }
        func le32(_ v: UInt32) {
            var x = v.littleEndian
            withUnsafeBytes(of: &x) { wav.append(contentsOf: $0) }
        }
        func le16(_ v: UInt16) {
            var x = v.littleEndian
            withUnsafeBytes(of: &x) { wav.append(contentsOf: $0) }
        }
        ascii("RIFF")
        le32(UInt32(36 + samples * 2))
        ascii("WAVE")
        ascii("fmt ")
        le32(16)
        le16(1)
        le16(1)
        le32(sampleRate)
        le32(sampleRate * 2)
        le16(2)
        le16(16)
        ascii("data")
        le32(UInt32(samples * 2))
        let step = 2.0 * Double.pi * 20.0 / Double(sampleRate)
        for i in 0..<samples {
            let amp = Int16((sin(step * Double(i)) * 4.0).rounded())
            le16(UInt16(bitPattern: amp))
        }
        return try AVAudioPlayer(data: wav)
    }

    private func restartWatchdog() {
        watchdog?.invalidate()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, self.running, !self.isInterrupted, self.player?.isPlaying != true else { return }
            self.revive("检测到保活播放已停止")
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func observeIfNeeded() {
        guard !observing else { return }
        observing = true
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.resignRevive?.cancel()
            // 等一拍再清「被占用」：Siri 收起时 becomeActive 可能比中断结束早到，
            // 立刻 setActive 又会把音频抢回来。仍在前台才当作中断已经结束。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, self.running else { return }
                guard UIApplication.shared.applicationState == .active else { return }
                if self.isInterrupted {
                    self.isInterrupted = false
                    self.onLog?("回到前台，按中断已结束恢复保活")
                }
                self.revive("回到前台")
            }
        }
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            // Siri、控制中心、来电横幅都会先失活。立刻 setActive 会把音频从 Siri 手里抢走，
            // iPhone 随即拆掉 CarPlay。等一小段：真进后台再扶；中断开始了就放弃。
            guard let self else { return }
            self.resignRevive?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.running, !self.isInterrupted else { return }
                guard UIApplication.shared.applicationState != .active else { return }
                self.revive("即将退后台")
            }
            self.resignRevive = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            // 已进入后台再补一次：resign 阶段激活偶发失败（会话忙），这是挂起前最后的机会。
            // 音频正被 Siri/通话占用时不抢。
            guard let self, self.running, !self.isInterrupted, self.player?.isPlaying != true else { return }
            self.revive("已进入后台")
        }
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let self,
                  let value = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: value) else { return }
            if type == .began {
                self.resignRevive?.cancel()
                self.isInterrupted = true
                self.player?.pause()
                self.onLog?("音频被占用（Siri/通话），暂停保活，不结束投屏")
                return
            }
            guard type == .ended else { return }
            self.isInterrupted = false
            // Siri 经常不带 shouldResume。结束就恢复；若系统立刻又开始下一次中断，began 会拦住。
            self.revive("音频中断结束")
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, !self.isInterrupted,
                  let value = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: value) else { return }
            // 类别被别的组件改掉（如背景视频设 .ambient）是锁屏断连的元凶：立刻改回来
            if reason == .categoryChange {
                let session = AVAudioSession.sharedInstance()
                if session.category != .playback, session.category != .playAndRecord {
                    self.revive("会话类别被改成 \(session.category.rawValue)，夺回 playback")
                }
                return
            }
            if reason == .oldDeviceUnavailable || reason == .routeConfigurationChange {
                guard self.player?.isPlaying != true else { return }
                self.revive("音频路由变化")
            }
        }
        center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.player = nil
            self.revive("系统媒体服务重置")
        }
    }
}

// MARK: - AirPlay 身份（Bonjour 发布用）

/// `_airplay._tcp` TXT 记录需要的 pi/pk：pi 为持久 UUID，
/// pk 为 Ed25519 公钥（十六进制），私钥存 Keychain。
enum CPAirPlayIdentity {
    private static let keyService = "com.hanlin.polaris.airplay.identity.v1"
    private static let piKey = "cp.airplay.pi"

    static var identifier: String {
        let defaults = UserDefaults.standard
        if let existing = defaults.string(forKey: piKey) { return existing }
        let value = UUID().uuidString
        defaults.set(value, forKey: piKey)
        return value
    }

    /// Ed25519 公钥的十六进制（32 字节 → 64 字符）。
    static var publicKeyHex: String? {
        guard let key = signingKey() else { return nil }
        return key.rawRepresentation.map { String(format: "%02x", $0) }.joined()
    }

    private static func signingKey() -> Curve25519.Signing.PrivateKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keyService,
            kSecAttrAccount as String: "ed25519",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data {
            return try? Curve25519.Signing.PrivateKey(rawRepresentation: data)
        }
        guard let key = try? Curve25519.Signing.PrivateKey() else { return nil }
        let raw = key.rawRepresentation
        var add = query
        add[kSecReturnData as String] = false
        add.removeValue(forKey: kSecReturnData as String)
        add.removeValue(forKey: kSecMatchLimit as String)
        add[kSecValueData as String] = raw
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        if SecItemAdd(add as CFDictionary, nil) != errSecSuccess { return nil }
        return key
    }
}
