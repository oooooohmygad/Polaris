import Foundation
import UIKit
import Network

/// 极核仪表 PXC 投屏会话。
/// 并发模型：
/// 1) 回连接受与逐条连接服务跑在全局并发队列，绝不与会话等待共用一条串行队列；
/// 2) 所有跨线程共享状态由一把 NSCondition 保护，状态变更一律 broadcast；
/// 3) 等协商用 condition.wait(until:)（自动放锁），退出循环后再 checkLocked 复检，
///    失败/关闭绝不会被误报成「协商完成」；
/// 4) 逐帧拉取由喂帧任务在视频通道同步读 0x72（参考实现 readFrameRequest），
///    读到即回帧；视频通道不启动额外读者，首帧带 8 字节前缀。
final class ZeehoMirrorLink {

    // MARK: - 显示档案

    struct DisplayProfile: Equatable {
        let width: Int
        let height: Int
        let name: String
        /// 该车型热点默认网关。用户手填过别的地址时不覆盖。
        let gateway: String

        static let zeeho62 = DisplayProfile(width: 1024, height: 480, name: "极核 6.2 寸", gateway: "192.168.0.1")
        /// 新批次面板上报 1024×488，编码仍用 1024×480（宏块对齐）。
        static let zeeho62New = DisplayProfile(width: 1024, height: 488, name: "极核 6.2 寸(新批次)", gateway: "192.168.0.1")
        /// AE6 上报 1024×484，按原生高度输出，不再压成 480。
        static let zeehoAE6 = DisplayProfile(width: 1024, height: 484, name: "极核 AE6", gateway: "192.168.0.1")
        static let zeehoAE3 = DisplayProfile(width: 1600, height: 770, name: "极核 AE3 5 寸", gateway: "192.168.49.1")
        static let zeehoSEPlus = DisplayProfile(width: 1600, height: 770, name: "极核 SE+ 5/5.5 寸", gateway: "192.168.49.1")
        /// 台铃 4.3 寸（TL-DASH-V2）：与极核同属 PXC 会话，但面板为 480×272。
        static let tailing43 = DisplayProfile(width: 480, height: 272, name: "台铃 4.3 寸", gateway: "192.168.4.1")
        /// 台铃 7 寸：1024×600，走反向 TCP 通道（后续接入）。
        static let tailing7 = DisplayProfile(width: 1024, height: 600, name: "台铃 7 寸", gateway: "192.168.4.1")

        var outputSize: (width: Int, height: Int) {
            if width == 1024 && height == 488 { return (1024, 480) }
            return (width, height)
        }
    }

    static let knownProfiles: [DisplayProfile] = [.zeeho62, .zeeho62New, .zeehoAE6, .zeehoAE3, .zeehoSEPlus, .tailing43, .tailing7]
    /// 各车型出厂网关。当前地址落在这张表里时，换车型可以安全改 IP。
    static let knownGateways: Set<String> = ["192.168.0.1", "192.168.49.1", "192.168.4.1"]

    var preferredProfile: DisplayProfile?

    /// 仪表上报尺寸 → 编码输出。
    /// 1024×480 / 488 出 1024×480；AE6 的 1024×484 保持原高；
    /// 更高清的偶数横屏（如 2048×968）按上报尺寸原样接受。
    static func negotiate(width: Int, height: Int) -> (size: (width: Int, height: Int), name: String)? {
        if width == 1024 {
            switch height {
            case 480: return (DisplayProfile.zeeho62.outputSize, DisplayProfile.zeeho62.name)
            case 488: return (DisplayProfile.zeeho62New.outputSize, DisplayProfile.zeeho62New.name)
            case 484: return (DisplayProfile.zeehoAE6.outputSize, DisplayProfile.zeehoAE6.name)
            default: break
            }
        }
        if width == 1600 && height == 770 {
            return (DisplayProfile.zeehoAE3.outputSize, DisplayProfile.zeehoAE3.name)
        }
        guard (480...2048).contains(width),
              (272...1080).contains(height),
              width >= height,
              width.isMultiple(of: 2),
              height.isMultiple(of: 2) else { return nil }
        let size = (even(width), even(height))
        return (size, "极核仪表 \(size.0)×\(size.1)")
    }

    static func acceptable(width: Int, height: Int) -> Bool {
        negotiate(width: width, height: height) != nil
    }

    static func even(_ value: Int) -> Int { value & ~1 }

    // MARK: - 端口与身份

    struct Ports {
        let control: UInt16
        let auxiliary: UInt16
        let video: UInt16
        let announcement: UInt16

        static let standard = Ports(control: 10922, auxiliary: 10921, video: 10920, announcement: 10930)
        static let legacyAuxiliary: UInt16 = 10711
        static let legacyVideo: UInt16 = 10710
    }

    struct PhoneProfile {
        let packageName: String
        let versionCode: Int
        let model: String
        let systemVersion: String
        let width: Int
        let height: Int

        static func current() -> PhoneProfile {
            let screen = UIScreen.main
            return PhoneProfile(
                packageName: Bundle.main.bundleIdentifier ?? "com.hanlin.polaris",
                versionCode: Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0,
                model: "iPhone",
                systemVersion: UIDevice.current.systemVersion,
                width: Int(screen.bounds.width * screen.scale),
                height: Int(screen.bounds.height * screen.scale))
        }
    }

    enum State: Equatable {
        case idle
        case listening
        case announcing
        case negotiating
        case ready
        case streaming
        /// 车机侧主动退出投屏（例如按下 Back 返回车机主页），旧会话已由车机主动释放
        case peerExited
        case failed(String)
        case closed
    }

    let width = 1024
    let height = 480

    private(set) var outputSize: (width: Int, height: Int) = (1024, 480)
    private(set) var negotiatedName: String = DisplayProfile.zeeho62.name

    // MARK: - 共享状态（全部由 condition 保护）

    private let condition = NSCondition()
    /// 监听回调专用串行队列：NWConnection 的接收缓冲按队列串行访问；
    /// 会话主流程跑在全局并发队列，二者分离，等待协商不会饿死回连回调。
    private let listenerQueue = DispatchQueue(label: "polaris.zeeho.listener", qos: .userInitiated)
    private var closed = true
    private var closeComplete = true
    private var failure: Error?
    private var peerExitedCleanly = false
    private var listeners: [ZeehoMirrorListener] = []
    private var controlChannel: ZeehoMirrorChannel?
    private var auxiliaryChannel: ZeehoMirrorChannel?
    private var videoChannel: ZeehoMirrorChannel?
    private var heartbeat: DispatchSourceTimer?
    private var identity: ZeehoMirrorIdentity.Identity?
    private var huid: String?
    private var signedHUID: Data?
    private var configured = false
    private var mediaStarted = false
    private var mirrorStartSent = false
    private var lastControlActivityUptime: TimeInterval = 0
    private var targetIP: String = ""
    private var localIP: String = ""

    var onState: ((State) -> Void)?
    var onLog: ((String) -> Void)?

    var isClosed: Bool {
        condition.lock()
        defer { condition.unlock() }
        return closed
    }

    var currentState: State = .idle {
        didSet {
            if currentState != oldValue {
                DispatchQueue.main.async { [weak self] in self?.onState?(self?.currentState ?? .idle) }
            }
        }
    }

    // MARK: - 生命周期

    /// 启动会话。参考实现里 start 只初始化状态并起监听，绝不做异步 stop ——
    /// 否则 stop 闭包执行时会把刚置好的 closed 又改回 true。
    func start(localIP: String, targetIP: String) {
        condition.lock()
        guard closed else { condition.unlock(); return }
        self.localIP = localIP
        self.targetIP = targetIP
        outputSize = (1024, 480)
        negotiatedName = Self.DisplayProfile.zeeho62.name
        closed = false
        closeComplete = false
        failure = nil
        peerExitedCleanly = false
        mirrorStartSent = false
        lastControlActivityUptime = 0
        condition.unlock()
        currentState = .listening
        report("正在监听仪表回连端口…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.runSession() }
    }

    func stop() { close() }

    /// 幂等关闭：重复调用会等前一次 close 真正完成，避免调用方以为关完了其实还在收尾。
    private func close() {
        condition.lock()
        if closed {
            while !closeComplete { condition.wait() }
            condition.unlock()
            return
        }
        closed = true
        let listenersNow = listeners
        let control = controlChannel
        let auxiliary = auxiliaryChannel
        let video = videoChannel
        let shouldNotify = failure == nil && !peerExitedCleanly && mirrorStartSent
        listeners.removeAll()
        controlChannel = nil
        auxiliaryChannel = nil
        videoChannel = nil
        huid = nil
        signedHUID = nil
        configured = false
        mediaStarted = false
        mirrorStartSent = false
        lastControlActivityUptime = 0
        // 唤醒所有等协商的线程，避免它们空等到超时
        condition.broadcast()
        condition.unlock()

        heartbeat?.cancel()
        heartbeat = nil

        // 发送停止通知不能占住调用线程（stop 常从 UI 线程调用），异步发出去
        if shouldNotify, let control,
           let payload = try? ZeehoMirrorFrame.json(["control": 0]),
           let frame = try? ZeehoMirrorFrame.encodeControl(command: 0x20590, identifier: UInt32.max,
                                                           payload: payload) {
            Task.detached { [weak self] in
                _ = try? await control.write(frame)
                self?.log("已通知仪表停止投屏（0x20590 control=0）")
            }
        }
        for listener in listenersNow { listener.stop() }
        control?.close()
        auxiliary?.close()
        video?.close()

        condition.lock()
        closeComplete = true
        let finalFailure = failure
        let exitedByPeer = peerExitedCleanly
        condition.broadcast()
        condition.unlock()
        // 区分车机主动退出（按 Back 返回主页）与异常失联，方便上层采取不同重连策略
        if exitedByPeer {
            currentState = .peerExited
        } else if let finalFailure {
            currentState = .failed(finalFailure.localizedDescription)
        } else {
            currentState = .closed
        }
    }

    deinit {
        // deinit 不调用 close()：不等待、不发通知，直接释放资源
        condition.lock()
        closed = true
        closeComplete = true
        let listenersNow = listeners
        let channels = [controlChannel, auxiliaryChannel, videoChannel].compactMap { $0 }
        listeners.removeAll()
        controlChannel = nil
        auxiliaryChannel = nil
        videoChannel = nil
        condition.broadcast()
        condition.unlock()
        heartbeat?.cancel()
        heartbeat = nil
        for listener in listenersNow { listener.stop() }
        for channel in channels { channel.close() }
    }

    private func fail(_ error: Error) {
        condition.lock()
        // 已建立投屏后收到对端优雅关闭（TCP FIN），判定为车机主动退出投屏（如按下 Back）
        let isGracefulPeerClose: Bool = {
            guard mirrorStartSent, case ZeehoMirrorChannel.ChannelError.closed("连接") = error else { return false }
            return true
        }()
        let shouldFinish = !closed && failure == nil && !peerExitedCleanly
        if shouldFinish {
            if isGracefulPeerClose {
                peerExitedCleanly = true
            } else {
                failure = error
            }
        }
        condition.unlock()
        if shouldFinish {
            if isGracefulPeerClose {
                log("车机主动关闭投屏通道（可能已按 Back 返回车机主页）")
            } else {
                log("极核投屏失败：\(error.localizedDescription)")
            }
            close()
        }
    }

    private func finishPeerExit(_ reason: String) {
        condition.lock()
        let shouldFinish = !closed && failure == nil && !peerExitedCleanly
        if shouldFinish { peerExitedCleanly = true }
        condition.unlock()
        if shouldFinish {
            log(reason)
            close()
        }
    }

    /// 等待循环退出后必须复检：closed / failure 都算失败，绝不当成协商成功。
    private func checkLocked() throws {
        if let failure { throw failure }
        if closed { throw CPError.closed("会话已关闭") }
    }

    private func report(_ message: String) { log(message) }

    private func log(_ message: String) {
        DispatchQueue.main.async { [weak self] in self?.onLog?(message) }
    }

    // MARK: - 会话主流程（全局并发队列，不占回连回调的队列）

    private func runSession() {
        do {
            let identity = try ZeehoMirrorIdentity.load()
            condition.lock()
            self.identity = identity
            condition.unlock()

            // 先全部监听，再请求仪表反向连接
            for port in [Ports.standard.control, Ports.standard.auxiliary, Ports.standard.video,
                         Ports.legacyAuxiliary, Ports.legacyVideo] {
                // 回连回调走独立串行队列（不与主流程共用），主流程在全局队列等待不会饿死它
                let listener = ZeehoMirrorListener(queue: listenerQueue)
                try listener.start(port: port) { [weak self] channel in
                    self?.accept(channel, port: port)
                }
                condition.lock()
                guard !closed else {
                    condition.unlock()
                    listener.stop()
                    throw CPError.closed("会话已关闭")
                }
                self.listeners.append(listener)
                condition.unlock()
            }
            log("已监听 \(localIP):\(Ports.standard.control)/\(Ports.standard.auxiliary)/\(Ports.standard.video)/\(Ports.legacyAuxiliary)/\(Ports.legacyVideo)")

            currentState = .announcing

            // 只发一次探测，
            // phoneType=iOS + 自家包名（Bundle.main.bundleIdentifier），直连仪表 10930。
            // 不再做 mDNS 4 秒发现、4 组包名试探、/24 全段扫描——这些是早期猜测，
            // 实测自家包名 12ms 即通过，其余分支只会拖慢握手。
            let probePort = Ports.standard.announcement
            let ownPackage = Bundle.main.bundleIdentifier ?? "com.hanlin.polaris"
            let probeBody = try ZeehoMirrorFrame.json([
                "packageName": ownPackage,
                "phoneType": "iOS",
            ])
            let request = try ZeehoMirrorFrame.encodeControl(command: 0x70000010, payload: probeBody)
            let announcement = try awaitConnect(host: targetIP, port: probePort,
                                                name: "仪表公告通道")
            let sentAt = Date()
            try awaitWrite(announcement, request)
            log("已发送投屏探测（\(request.count) 字节 · iOS+自家包名），等待仪表同意…")
            // 实测应答帧读法易误判，但仪表已接受并回连；以控制通道回连为准。
            var replied = false
            if let reply = try? ZeehoMirrorFrame.decodeControl({ count in
                try awaitRead(announcement, count: count, timeout: 1)
            }), reply.command == 0x70000011,
               (try? ZeehoMirrorFrame.object(reply.payload)["status"] as? Bool) == true {
                replied = true
                log("仪表回执同意（\(Int(Date().timeIntervalSince(sentAt) * 1000))ms）")
            }
            announcement.close()
            let waitUntil = Date().addingTimeInterval(3)
            var connected = false
            while Date() < waitUntil {
                condition.lock()
                connected = controlChannel != nil
                condition.unlock()
                if connected || isClosed { break }
                Thread.sleep(forTimeInterval: 0.05)
            }
            guard replied || connected else {
                throw CPError.timeout("仪表未响应投屏探测。请确认仪表停在「手机互联/投屏」等待页；仍失败请退出投屏页重进或重启仪表后再试")
            }
            log("探测通过（\(replied ? "回执+回连" : "以回连为准")），等待媒体协商…")
            currentState = .negotiating
            log("仪表已接受请求，等待其回连与协商…")

            // 等待方式：wait(until:) 会释放锁，让回连/身份/开流回调能进来写状态并 broadcast
            let deadline = Date().addingTimeInterval(20)
            condition.lock()
            while !closed && failure == nil && (signedHUID == nil || videoChannel == nil || !mediaStarted) {
                if !condition.wait(until: deadline) {
                    condition.unlock()
                    throw CPError.timeout("媒体会话未就绪（请退出官方投屏后重新打开仪表投屏）")
                }
            }
            do {
                try checkLocked()
            } catch {
                condition.unlock()
                throw error
            }
            condition.unlock()

            currentState = .ready
            log("媒体协商完成，等待仪表逐帧请求")
        } catch {
            fail(error)
        }
    }

    private final class ResultBox<Value> {
        var value: Result<Value, Error>?
    }

    private func awaitConnect(host: String, port: UInt16, name: String) throws -> ZeehoMirrorChannel {
        log("正在连接\(name) \(host):\(port)…")
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox<ZeehoMirrorChannel>()
        Task.detached {
            do {
                let channel = try await ZeehoMirrorChannel.connect(host: host, port: port, name: name)
                box.value = .success(channel)
            } catch {
                box.value = .failure(error)
            }
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + 6) == .timedOut {
            throw CPError.timeout("连接\(name)超时——请确认仪表已开启投屏/互联功能")
        }
        switch box.value! {
        case .success(let channel):
            log("\(name)已连接")
            return channel
        case .failure(let error): throw error
        }
    }

    private func awaitRead(_ channel: ZeehoMirrorChannel, count: Int,
                           timeout: TimeInterval = 5, waitForFirstByte: Bool = false) throws -> Data {
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox<Data>()
        Task.detached {
            do {
                let data = try await channel.readExactly(count, timeout: timeout,
                                                         waitForFirstByte: waitForFirstByte)
                box.value = .success(data)
            } catch {
                box.value = .failure(error)
            }
            semaphore.signal()
        }
        semaphore.wait()
        switch box.value! {
        case .success(let data): return data
        case .failure(let error): throw error
        }
    }

    private func awaitWrite(_ channel: ZeehoMirrorChannel, _ data: Data) throws {
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox<Void>()
        Task.detached {
            do {
                try await channel.write(data)
                box.value = .success(())
            } catch {
                box.value = .failure(error)
            }
            semaphore.signal()
        }
        // 半开 TCP 套接字发送缓冲满时必须限时退出，防止喂帧线程永久卡死
        if semaphore.wait(timeout: .now() + 5.0) == .timedOut {
            let err = CPError.timeout("视频通道写入超时")
            fail(err)
            throw err
        }
        switch box.value! {
        case .success: break
        case .failure(let error): throw error
        }
    }

    // MARK: - 仪表回连处理

    private func accept(_ channel: ZeehoMirrorChannel, port: UInt16) {
        condition.lock()
        guard !closed else {
            condition.unlock()
            channel.close()
            return
        }
        switch port {
        case Ports.standard.control:
            if controlChannel == nil { controlChannel = channel }
            condition.broadcast()
            condition.unlock()
            handleControl(channel)
        case Ports.standard.auxiliary, Ports.legacyAuxiliary:
            if auxiliaryChannel == nil { auxiliaryChannel = channel }
            condition.broadcast()
            condition.unlock()
            handleAuxiliary(channel, port: port)
        default:
            // 视频口回连只保存 channel，绝不启动读取循环。
            // 0x72 由喂帧任务在同一条通道上同步读、随即回帧；这里若另起读者会抢帧，
            // 导致喂帧任务永远看不到 0x72、仪表 10 秒无画面后断链。
            if videoChannel == nil {
                videoChannel = channel
            } else {
                channel.close()
                condition.unlock()
                return
            }
            condition.broadcast()
            condition.unlock()
        }
        log("仪表已回连 TCP\(port)")
    }

    private func handleControl(_ channel: ZeehoMirrorChannel) {
        Task.detached { [weak self] in
            guard let self else { return }
            do {
                while !self.isClosed {
                    // 长驻循环逐条排水（awaitRead 走阻塞信号量桥，挂起点少）
                    let request = try autoreleasepool {
                        try ZeehoMirrorFrame.decodeControl { count in
                            try self.awaitRead(channel, count: count, waitForFirstByte: true)
                        }
                    }
                    self.condition.lock()
                    self.lastControlActivityUptime = ProcessInfo.processInfo.systemUptime
                    self.condition.unlock()
                    try await self.dispatchControl(request, channel: channel)
                }
            } catch {
                self.fail(error)
            }
        }
    }

    private func dispatchControl(_ request: ZeehoMirrorFrame.Control, channel: ZeehoMirrorChannel) async throws {
        var payload = Data()
        switch request.command {
        case 0x10000, 0x10740, 0x10040, 0x70000000:
            break
        case 0x20000:
            try await replyControl(request, channel: channel, payload: Data())
            try await startMirrorSession(on: channel)
            return
        case 0x10690, 0x10780:
            break
        case 0x103e0:
            let object = try? ZeehoMirrorFrame.object(request.payload)
            let sn = (object?["sn"]).map { "\($0)" } ?? ""
            log("仪表请求序列号校验（sn=\(sn)），已回执")
            try await replyControl(request, channel: channel, payload: Data())
            return
        case 0x10010:
            let object = try ZeehoMirrorFrame.object(request.payload)
            guard let name = object["HUName"] as? String, !name.isEmpty, name.utf8.count <= 128,
                  let huid = object["HUID"] as? String, !huid.isEmpty else {
                throw CPError.malformed("仪表设备资料不完整")
            }
            condition.lock()
            guard let identity else { condition.unlock(); throw CPError.closed("本机身份未就绪") }
            condition.unlock()
            let signature = try ZeehoMirrorIdentity.signHUID(identity, huid)
            let whitelistPackage = "com.motexaqixing.app.beta"
            payload = try await ZeehoMirrorFrame.json([
                "pxcVersion": "1.0.2",
                "phoneUUID": identity.phoneID,
                "phoneBrand": "Apple",
                "phoneModel": "iPhone",
                "phoneOsVersion": UIDevice.current.systemVersion,
                "phoneOs": "iOS",
                "package": whitelistPackage,
                "packageName": whitelistPackage,
                "versionCode": Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0,
                "token": 0,
                "pubkey": try ZeehoMirrorIdentity.publicKeyDER(identity).base64EncodedString(),
                "encryptedHUID": signature.base64EncodedString(),
                "bluetoothName": "",
                "supportH264IFrame": true,
                "supportFunction": 128,
                "mirrorRequestReconnect": true,
            ])
            try await replyControl(request, channel: channel, payload: payload)
            condition.lock()
            self.huid = huid
            self.signedHUID = signature
            condition.broadcast()
            condition.unlock()
            log("仪表报告 HUName=\(name)，已回应本机 RSA2048 身份")
            return
        case 0x10450:
            let time = Int64(Date().timeIntervalSince1970 * 1_000)
            payload = try ZeehoMirrorFrame.json([
                "time": time,
                "currentTime": time + Int64(TimeZone.current.secondsFromGMT()) * 1_000,
                "currentTimeZone": TimeZone.current.identifier,
            ])
        case 0x20590:
            let object = try? ZeehoMirrorFrame.object(request.payload)
            let ctrl = (object?["control"] as? Int) ?? ((object?["control"] as? NSNumber)?.intValue)
            try? await replyControl(request, channel: channel, payload: Data())
            if ctrl == 0 {
                finishPeerExit("车机通知退出投屏（0x20590 control=0，已返回车机主页）")
            }
            return
        case 0x80000010:
            return
        case 0x20021, 0x20031, 0x204c1, 0x20491, 0x20051, 0x20591, 0x205a1, 0x70000001:
            return
        default:
            log("极核扩展通知 0x\(String(request.command, radix: 16))（\(request.payload.count) 字节），已回复接收确认")
            try await channel.write(try ZeehoMirrorFrame.encodeControl(
                command: request.command &+ 1, identifier: request.identifier, payload: Data()))
            return
        }
        try await replyControl(request, channel: channel, payload: payload)
    }

    private func replyControl(_ request: ZeehoMirrorFrame.Control, channel: ZeehoMirrorChannel,
                              payload: Data) async throws {
        let reply = try ZeehoMirrorFrame.encodeControl(command: request.command &+ 1,
                                                       identifier: request.identifier, payload: payload)
        try await channel.write(reply)
    }

    private func sendControl(_ channel: ZeehoMirrorChannel, command: UInt32, identifier: UInt32,
                             object: [String: Any]) async throws {
        let payload = try ZeehoMirrorFrame.json(object)
        try await channel.write(try ZeehoMirrorFrame.encodeControl(command: command,
                                                                   identifier: identifier, payload: payload))
    }

    private static func phoneDisplay(mode: Int) -> [String: Any] {
        let screen = UIScreen.main
        let width = Int(screen.bounds.width * screen.scale)
        let height = Int(screen.bounds.height * screen.scale)
        return ["displayRotation": 0,
                "width": mode == 2 ? min(width, height) : width,
                "height": mode == 2 ? max(width, height) : height,
                "enableAccessibility": false,
                "enableAOAHid": false,
                "mode": mode]
    }

    private func startMirrorSession(on channel: ZeehoMirrorChannel) async throws {
        condition.lock()
        guard !mirrorStartSent else { condition.unlock(); return }
        mirrorStartSent = true
        condition.unlock()
        try await sendControl(channel, command: 0x204c0, identifier: 1, object: ["state": 0, "msg": ""])
        try await sendControl(channel, command: 0x20020, identifier: 2, object: Self.phoneDisplay(mode: 2))
        try await sendControl(channel, command: 0x20030, identifier: 3, object: Self.phoneDisplay(mode: 1))
        try await channel.write(try ZeehoMirrorFrame.encodeControl(command: 0x20050, identifier: 4))
        try await sendControl(channel, command: 0x205a0, identifier: 5, object: ["isMaskVisible": false])
        try await sendControl(channel, command: 0x20590, identifier: 6, object: ["control": 1])
        condition.lock()
        lastControlActivityUptime = ProcessInfo.processInfo.systemUptime
        condition.unlock()
        log("已发送开始投屏通知（0x20590 control=1），每 2 秒心跳保活")
        startHeartbeat(channel)
    }

    private func startHeartbeat(_ channel: ZeehoMirrorChannel) {
        heartbeat?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "polaris.zeeho.heartbeat"))
        var identifier: UInt32 = 7
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self, !self.isClosed else { return }
            self.condition.lock()
            let lastRx = self.lastControlActivityUptime
            self.condition.unlock()
            if lastRx > 0, ProcessInfo.processInfo.systemUptime - lastRx >= 8 {
                self.fail(CPError.timeout("仪表心跳无响应，车机可能已关机"))
                return
            }
            let current = identifier
            identifier &+= 1
            Task.detached { [weak self] in
                guard let self else { return }
                do {
                    try await channel.write(try ZeehoMirrorFrame.encodeControl(
                        command: 0x70000000, identifier: current))
                } catch {
                    self.log("会话心跳发送失败：\(error.localizedDescription)")
                    self.fail(error)
                }
            }
        }
        timer.resume()
        heartbeat = timer
    }

    // MARK: - 媒体通道

    private func handleAuxiliary(_ channel: ZeehoMirrorChannel, port: UInt16) {
        Task.detached { [weak self] in
            guard let self else { return }
            do {
                while !self.isClosed {
                    let request = try ZeehoMirrorFrame.decodeAuxiliary { count in
                        try self.awaitRead(channel, count: count, waitForFirstByte: true)
                    }
                    try await self.dispatchAuxiliary(request, channel: channel, port: port)
                }
            } catch {
                self.fail(error)
            }
        }
    }

    private func dispatchAuxiliary(_ request: ZeehoMirrorFrame.Auxiliary, channel: ZeehoMirrorChannel,
                                   port: UInt16) async throws {
        var payload = Data()
        let response: UInt16
        switch request.command {
        case 0x10:
            guard request.payload.count >= 4 else { throw CPError.malformed("媒体配置载荷不足 4 字节") }
            let width = request.payload.uint16LE(0)
            let height = request.payload.uint16LE(2)
            guard let negotiated = Self.negotiate(width: Int(width), height: Int(height)) else {
                throw CPError.rejected("仪表媒体尺寸 \(width)×\(height) 与极核配置不符")
            }
            let output: (width: Int, height: Int)
            let name: String
            condition.lock()
            let preferred = preferredProfile
            condition.unlock()
            if let preferred {
                // 用户明确选了车型就按选择的编码尺寸输出。
                output = preferred.outputSize
                name = preferred.name
                if preferred.outputSize != negotiated.size {
                    log("按所选车型 \(preferred.name) 输出 \(output.width)×\(output.height)（仪表上报 \(width)×\(height) → 自动会是 \(negotiated.size.width)×\(negotiated.size.height)）")
                }
            } else {
                output = negotiated.size
                name = negotiated.name
            }
            let encoder: UInt32 = request.payload.count >= 12 ? request.payload.uint32LE(8) : 2
            ZeehoMirrorFrame.appendLE(&payload, encoder == 0 ? UInt32(2) : encoder)
            ZeehoMirrorFrame.appendLE(&payload, UInt16(output.width))
            ZeehoMirrorFrame.appendLE(&payload, UInt16(output.height))
            response = 0x11
            condition.lock()
            configured = true
            outputSize = output
            negotiatedName = name
            condition.broadcast()
            condition.unlock()
            log("媒体配置已接受：仪表面板 \(width)×\(height)，投屏输出 \(name) \(output.width)×\(output.height) H.264")
        case 0x70:
            condition.lock()
            guard configured else {
                condition.unlock()
                throw CPError.rejected("仪表在配置完成前请求媒体启动")
            }
            mediaStarted = true
            condition.broadcast()
            condition.unlock()
            try await channel.write(try ZeehoMirrorFrame.encodeAuxiliary(command: 0x71, token: request.token))
            log("仪表要求开流，已回 0x71（等待仪表逐帧拉取）")
            return
        case 0x72:
            // 参考实现里 0x72 只从视频通道来，由喂帧任务直接读，不会走到这里。
            // 若媒体通道意外收到，记录但不置位，避免与视频通道的读者竞争。
            log("媒体通道 TCP\(port) 收到 0x72（预期来自视频通道）")
            return
        case 0x40:
            response = 0x41
        case 0x30:
            ZeehoMirrorFrame.appendLE(&payload, UInt32(5002))
            ZeehoMirrorFrame.appendLE(&payload, UInt32(1))
            response = 0x31
        case 0x60:
            payload = try ZeehoMirrorFrame.json(["supportFunction": 0])
            response = 0x61
        case 0x20:
            // 屏幕事件（0x0412 主页 / 0x0414 返回等）：AE5 实测不上报把手按键，
            // 此通道无消费方，静默忽略即可；与参考实现一致不回 ACK（避免往返循环）。
            return
        default:
            response = 0x7f02
            log("媒体控制通道暂不支持 0x\(String(request.command, radix: 16))")
        }
        try await channel.write(try ZeehoMirrorFrame.encodeAuxiliary(command: response, token: request.token,
                                                                     payload: payload))
    }

    // MARK: - 视频发送

    /// 喂帧任务直接在视频通道同步读 0x72 空帧，
    /// 读到即回一帧，全程同一任务，不与任何其他读者竞争这条通道。
    /// 返回 nil 表示会话已关闭或通道超时，上层据此退出。
    func waitForFrameRequest(timeout: TimeInterval = 5) -> Bool {
        condition.lock()
        let channel = videoChannel
        let open = !closed && failure == nil
        condition.unlock()
        guard open, let channel else { return false }
        do {
            let request = try ZeehoMirrorFrame.decodeAuxiliary { count in
                try self.awaitRead(channel, count: count, timeout: timeout, waitForFirstByte: false)
            }
            guard request.command == 0x72, request.payload.isEmpty else {
                log("视频通道收到非预期命令 0x\(String(request.command, radix: 16))（\(request.payload.count) 字节）")
                return false
            }
            return true
        } catch {
            fail(error)
            return false
        }
    }

    func sendVideoFrame(_ accessUnit: Data, first: Bool) {
        condition.lock()
        guard let channel = videoChannel, !closed else { condition.unlock(); return }
        condition.unlock()
        do {
            let packet = try ZeehoMirrorFrame.encodeVideo(accessUnit, includePrefix: first)
            try awaitWrite(channel, packet)
            condition.lock()
            if currentState != .streaming { currentState = .streaming }
            condition.unlock()
        } catch {
            fail(error)
        }
    }
}
