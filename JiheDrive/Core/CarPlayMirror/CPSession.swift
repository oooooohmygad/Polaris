import Foundation
import Network
import CryptoKit

/// CarPlay 接收端：监听 TCP 7000，处理 iPhone 发起的 RTSP 会话
/// （OPTIONS → /auth-setup → /pair-setup → /pair-verify → SETUP → RECORD → 媒体流）。
/// 视频访问单元通过 onVideo 回调上抛（Annex-B，可直接投给极核仪表）。
final class CPReceiver {
    private let queue = DispatchQueue(label: "jihedrive.cp.receiver")
    private var listener: NWListener?
    private var connections: [UUID: NWConnection] = [:]
    private var sessions: [UUID: SessionState] = [:]
    private var configuration: CPInfo.Configuration = .default(deviceID: "")
    private var identity: CPAccessoryIdentity?
    private var generation = UUID()
    /// `_tds-carkit._tcp` 用 NetService。`_airplay._tcp` 挂在监听器上，跟 7000 端口绑在一起。
    private var discoveryServices: [NetService] = []
    /// 本地网络未授权时，AirPlay 改回独立 NetService，避免把 TCP 监听一起关掉。
    private var airPlayOnListener = true
    /// TCP 已就绪后，后续的 Bonjour/权限错误只记日志，不再杀掉接收端。
    private var tcpReady = false
    // forceKeyFrame 状态：250ms 节流合并多个恢复方，未收到关键帧前每秒重发。
    private var keyframeWantedSince: DispatchTime?
    private var keyframeLastSent: DispatchTime?
    private var keyframeAttempts = 0
    private var keyframeReason = ""
    private var nightMode: Bool?

    var onVideo: ((Data, CPVideoCodec) -> Void)?
    /// 每条媒体连接首帧到达，包含关闭本机预览的后台会话。
    var onVideoStarted: (() -> Void)?
    /// 本机预览专用回调：与 onVideo 同帧，但受背压控制——
    /// 主线程积压时跳到下一个关键帧，避免预览整段冻结（转码/仪表链路不受影响）。
    var onLocalVideo: ((Data, CPVideoCodec) -> Void)?
    var onLog: ((String) -> Void)?
    var onListening: ((UInt16) -> Void)?
    var onControlConnected: (() -> Void)?
    /// 控制连接断开且本会话已经出过画面：CarPlay 侧会话被结束（锁屏被系统收回、
    /// 路由变化、仪表/系统抢占等）。上层据此自动重连，不留「界面显示投屏中、实际已断」的僵尸态。
    var onSessionEnded: (() -> Void)?
    /// CarPlay 主屏「车辆按钮」被点按（iPhone 发来 requestUI）。
    var onCarUIRequested: (() -> Void)?
    var onFailure: ((String) -> Void)?

    // 本机预览背压：主线程在途帧计数；超过上限后丢非关键帧，
    // 收到关键帧且积压回落到一半以下时恢复整流输出。
    private var localInFlight = 0
    private var localSkipping = false
    private let maximumLocalInFlight = 12

    /// 本机预览解码开关 + 会话出画标记（两者都被视频解析线程与接收队列同时访问，
    /// 统一用这把锁保护）。锁屏/后台关掉预览，后台不再跑解码与显示层渲染。
    private let localVideoLock = NSLock()
    private var localVideoOn = true
    private var reportedSessionEnd = false

    private final class SessionState {
        var parser = CPRTSPParser()
        var setup: CPPairSetup?
        var verify: CPPairVerify?
        var cipher: CPControlCipher?
        var authenticated = false
        var media: CPMediaSession?
        var deliveredVideo = false
        var videoInterruption: DispatchWorkItem?
        var peerAddress: String = ""
        init() {
            if let signingKey = try? CPPairingStore.localSigningKey() {
                setup = CPPairSetup(identifier: CPPairingStore.localIdentifier(), signingKey: signingKey)
                verify = CPPairVerify(identifier: CPPairingStore.localIdentifier(), signingKey: signingKey)
            }
        }
    }

    func start(configuration: CPInfo.Configuration, identity: CPAccessoryIdentity) {
        self.configuration = configuration
        self.identity = identity
        queue.async { [weak self] in
            guard let self else { return }
            self.stopOnQueue()
            self.localVideoLock.withLock {
                self.reportedSessionEnd = false
                self.localVideoOn = true
            }
            self.listen(port: configuration.port, identity: identity)
        }
    }

    var port: UInt16 { 7000 }

    func stop() {
        queue.async { [weak self] in self?.stopOnQueue() }
    }

    /// 锁屏/后台暂停本机预览解码：转码器（仪表投屏 / 网页预览 / 画中画推帧）不受影响。
    /// 后台不跑解码与显示层渲染，少一条「被系统判为前台式工作」的罪状。
    func setLocalVideoEnabled(_ enabled: Bool) {
        localVideoLock.withLock {
            localVideoOn = enabled
            if !enabled { localSkipping = false }
        }
        if !enabled {
            queue.async { [weak self] in self?.localInFlight = 0 }
        }
    }

    private var isLocalVideoEnabled: Bool { localVideoLock.withLock { localVideoOn } }

    private func markDeliveredVideo() {
        localVideoLock.withLock {
            reportedSessionEnd = false
        }
    }

    /// 控制连接断开且本会话出过画面 → 上抛一次「会话已结束」。
    /// 主动 stop() 会换 generation，旧连接的回调在这里被挡掉，不会误报。
    private func reportSessionEnd(generation: UUID, endedState: SessionState) {
        guard self.generation == generation, endedState.deliveredVideo,
              !sessions.values.contains(where: { $0 !== endedState && $0.deliveredVideo && $0.media != nil }) else { return }
        endedState.deliveredVideo = false
        let first: Bool = localVideoLock.withLock {
            guard !reportedSessionEnd else { return false }
            reportedSessionEnd = true
            return true
        }
        guard first else { return }
        log("CarPlay 会话已结束（视频或控制连接断开）")
        DispatchQueue.main.async { [weak self] in self?.onSessionEnded?() }
    }

    // MARK: - 预览触控转发（到活跃媒体会话）

    func touches(_ contacts: [CPInfo.TouchContact]) {
        queue.async { [weak self] in
            guard let media = self?.sessions.values.first(where: { $0.media != nil })?.media else { return }
            media.touch(contacts)
        }
    }

    /// 请求 iPhone 立即编码一个关键帧（解码/转码恢复用）。
    /// CarPlay 只在流开始时发一个关键帧，此后所有解码恢复都依赖该命令；
    /// 250ms 节流合并并发恢复方，每秒重试最多 8 次，之后等待自然关键帧。
    func requestKeyFrame(reason: String = "恢复") {
        queue.async { [weak self] in self?.requestKeyFrameOnQueue(reason: reason) }
    }

    private func requestKeyFrameOnQueue(reason: String) {
        let now = DispatchTime.now()
        if keyframeWantedSince == nil {
            keyframeWantedSince = now
            keyframeAttempts = 0
            keyframeReason = reason
        }
        if let last = keyframeLastSent, now.uptimeNanoseconds - last.uptimeNanoseconds < 250_000_000 { return }
        sendKeyFrameRequest()
    }

    private func sendKeyFrameRequest() {
        guard keyframeWantedSince != nil else { return }
        guard let media = sessions.values.first(where: { $0.media?.hasEventChannel == true })?.media else { return }
        keyframeAttempts += 1
        keyframeLastSent = .now()
        guard media.requestKeyFrame() else { return }
        if keyframeAttempts == 1 { log("已请求关键帧（\(keyframeReason)）") }
        guard keyframeAttempts < 8 else {
            log("iPhone 未响应关键帧请求（已重试 8 次），等待自然关键帧")
            keyframeWantedSince = nil
            return
        }
        let generation = self.generation
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.generation == generation, self.keyframeWantedSince != nil else { return }
            self.sendKeyFrameRequest()
        }
    }

    /// 收到随机访问单元时清空关键帧等待状态（接收线程调用，queue-confined）。
    private func clearKeyframeWanting() {
        guard let since = keyframeWantedSince else { return }
        keyframeWantedSince = nil
        let ms = (DispatchTime.now().uptimeNanoseconds - since.uptimeNanoseconds) / 1_000_000
        log("关键帧已到达（\(ms) ms，\(keyframeAttempts) 次请求）")
    }

    /// 夜间模式：记住最新状态，事件通道就绪后立即下发（含之后新建的会话）。
    func setNightMode(_ night: Bool) {
        queue.async { [weak self] in
            guard let self, self.nightMode != night else { return }
            self.nightMode = night
            self.sessions.values.forEach { $0.media?.setNightMode(night) }
        }
    }

    private func stopOnQueue() {
        generation = UUID()
        tcpReady = false
        listener?.cancel()
        listener = nil
        DispatchQueue.main.async { [weak self] in
            self?.discoveryServices.forEach { $0.stop() }
            self?.discoveryServices.removeAll()
        }
        sessions.values.forEach { $0.media?.stop() }
        sessions.removeAll()
        connections.values.forEach { $0.cancel() }
        connections.removeAll()
        keyframeWantedSince = nil
        keyframeLastSent = nil
        keyframeAttempts = 0
        localInFlight = 0
        localSkipping = false
    }

    /// port 为 nil 时使用系统分配的临时端口：7000 被占用时自动回退，
    /// 实际端口经 onListening 回写引导会话的 StartSession 消息。
    private func listen(port: UInt16?, identity: CPAccessoryIdentity) {
        let generation = self.generation
        do {
            // 默认 TCP，不打开 peer-to-peer。AirPlay 服务挂在这个监听器上。
            let candidate = try NWListener(using: .tcp,
                                           on: port.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any)
            if airPlayOnListener {
                candidate.service = NWListener.Service(
                    name: configuration.name,
                    type: "_airplay._tcp",
                    txtRecord: NWTXTRecord(Self.airPlayTXT(configuration)))
                candidate.serviceRegistrationUpdateHandler = { [weak self] change in
                    self?.log("Bonjour 注册状态：\(change)")
                }
            }
            candidate.stateUpdateHandler = { [weak self, weak candidate] state in
                guard let self, let candidate,
                      self.generation == generation, self.listener === candidate else { return }
                switch state {
                case .ready:
                    guard let actualPort = candidate.port?.rawValue else {
                        self.fail("监听器未获得端口")
                        return
                    }
                    self.tcpReady = true
                    self.log("CarPlay 控制监听器已在端口 \(actualPort) 就绪")
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.publishDiscovery(port: actualPort)
                        self.onListening?(actualPort)
                    }
                case .failed(let error):
                    if let port, case .posix(.EADDRINUSE) = error {
                        self.log("端口 \(port) 已被占用，正在申请可用端口")
                        candidate.cancel()
                        self.listener = nil
                        self.tcpReady = false
                        self.listen(port: nil, identity: identity)
                    } else if !self.tcpReady, self.airPlayOnListener, Self.localNetworkDenied(error) {
                        self.airPlayOnListener = false
                        self.log("本地网络未授权，AirPlay 改为独立发布，TCP 继续监听")
                        candidate.cancel()
                        self.listener = nil
                        self.listen(port: port, identity: identity)
                    } else if self.tcpReady {
                        // TCP 已在听：Bonjour/权限类失败不能掐死接收端，否则 0x4301 发出去也没人接
                        self.log("发现服务/网络权限告警（TCP \(candidate.port?.rawValue ?? 0) 仍在监听）：\(error.localizedDescription)")
                    } else {
                        self.fail("监听器失败：\(error.localizedDescription)")
                    }
                default:
                    break
                }
            }
            candidate.newConnectionHandler = { [weak self, weak candidate] connection in
                guard let self, self.generation == generation, self.listener === candidate,
                      self.connections.count < 8 else {
                    connection.cancel()
                    return
                }
                let id = UUID()
                self.connections[id] = connection
                let state = SessionState()
                self.sessions[id] = state
                if state.setup == nil || state.verify == nil {
                    self.log("警告：配对签名密钥不可用，pair-setup/pair-verify 将失败")
                }
                if case .hostPort(let host, _) = connection.endpoint {
                    state.peerAddress = "\(host)"
                }
                connection.stateUpdateHandler = { [weak self, weak connection] update in
                    guard let self, let connection else { return }
                    switch update {
                    case .ready:
                        self.log("iPhone 已建立 CarPlay 控制连接\(state.peerAddress.isEmpty ? "" : "（\(state.peerAddress)）")")
                        DispatchQueue.main.async { [weak self] in self?.onControlConnected?() }
                        self.receive(connection, id: id, state: state)
                    case .waiting(let error):
                        self.log("控制连接等待中：\(error.localizedDescription)")
                    case .failed(let error):
                        self.log("控制连接失败：\(error.localizedDescription)")
                        state.videoInterruption?.cancel()
                        state.media?.stop()
                        self.sessions.removeValue(forKey: id)
                        self.connections.removeValue(forKey: id)
                        self.reportSessionEnd(generation: generation, endedState: state)
                    case .cancelled:
                        state.videoInterruption?.cancel()
                        state.media?.stop()
                        self.sessions.removeValue(forKey: id)
                        self.connections.removeValue(forKey: id)
                        self.reportSessionEnd(generation: generation, endedState: state)
                    default:
                        break
                    }
                }
                connection.start(queue: self.queue)
            }
            listener = candidate
            candidate.start(queue: queue)
        } catch let error as NWError {
            if let port, case .posix(.EADDRINUSE) = error {
                log("端口 \(port) 已被占用，正在申请可用端口")
                listen(port: nil, identity: identity)
            } else {
                fail("无法创建监听器：\(error.localizedDescription)")
            }
        } catch {
            fail("无法创建监听器：\(error.localizedDescription)")
        }
    }

    private func receive(_ connection: NWConnection, id: UUID, state: SessionState) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32768) { [weak self] data, _, complete, error in
            guard let self, self.connections[id] != nil else { return }
            do {
                if let data, !data.isEmpty {
                    var input = data
                    while true {
                        let plaintext = try state.cipher?.receive(input) ?? input
                        guard let request = try state.parser.append(plaintext, maximumRequests: 1).first else { break }
                        self.log("\(request.method) \(request.target.prefix(100))")
                        let response = try self.respond(request, state: state)
                        let encoded = response.encoded(for: request)
                        let wire = try state.cipher?.encrypt(encoded) ?? encoded
                        connection.send(content: wire, completion: .contentProcessed { [weak self] error in
                            if let error {
                                self?.log("控制通道写入失败：\(error.localizedDescription)")
                                connection.cancel()
                            }
                        })
                        input = Data()
                        if state.cipher == nil, let keys = state.verify?.keys {
                            // pair-verify 的 M4 是明文；后续字节用协商出的记录密钥
                            state.cipher = CPControlCipher(readKey: keys.read, writeKey: keys.write)
                            input = state.parser.takeBufferedData()
                            self.log("Pair-Verify 通过，控制通道已加密")
                        }
                    }
                }
                if complete || error != nil {
                    connection.cancel()
                    self.connections.removeValue(forKey: id)
                } else {
                    self.receive(connection, id: id, state: state)
                }
            } catch {
                self.log("控制连接终止：\(error)")
                connection.cancel()
                self.connections.removeValue(forKey: id)
            }
        }
    }

    private func respond(_ request: CPRTSPRequest, state: SessionState) throws -> CPRTSPResponse {
        switch (request.method, request.target.components(separatedBy: "?")[0]) {
        case ("OPTIONS", _):
            return CPRTSPResponse()
        case ("SETUP", _):
            guard state.cipher != nil, state.authenticated, let secret = state.verify?.mediaSecret else {
                throw CPError.rejected("在配件会话通过验证前收到 SETUP")
            }
            if state.media == nil {
                state.deliveredVideo = false
                let media = CPMediaSession(queue: queue, secret: secret, peerAddress: state.peerAddress)
                media.onLog = { [weak self] in self?.log($0) }
                let generation = self.generation
                media.onVideoStopped = { [weak self, weak state] in
                    guard let self, let state, state.deliveredVideo else { return }
                    state.videoInterruption?.cancel()
                    let work = DispatchWorkItem { [weak self, weak state] in
                        guard let self, let state else { return }
                        state.videoInterruption = nil
                        self.reportSessionEnd(generation: generation, endedState: state)
                    }
                    state.videoInterruption = work
                    self.queue.asyncAfter(deadline: .now() + 4, execute: work)
                }
                media.onVideo = { [weak self, weak state] data, codec in
                    guard let self, let state else { return }
                    state.videoInterruption?.cancel()
                    state.videoInterruption = nil
                    let keyframe = CPAnnexB.containsRandomAccess(data)
                    if keyframe { self.clearKeyframeWanting() }
                    if !state.deliveredVideo {
                        state.deliveredVideo = true
                        self.markDeliveredVideo()
                        DispatchQueue.main.async { [weak self] in self?.onVideoStarted?() }
                    }
                    // 全量帧：转码器 / 极核仪表链路依赖连续解码，不能跳帧
                    self.onVideo?(data, codec)
                    // 锁屏/后台关掉本机预览：解码与显示层渲染全停，仪表链路照常
                    guard self.isLocalVideoEnabled else {
                        self.localSkipping = false
                        return
                    }
                    // 本机预览走背压：积压时丢弃到下一个关键帧，防止越拖越卡
                    if self.localSkipping {
                        guard keyframe, self.localInFlight < self.maximumLocalInFlight / 2 else { return }
                        self.localSkipping = false
                    } else if self.localInFlight >= self.maximumLocalInFlight, !keyframe {
                        self.localSkipping = true
                        self.requestKeyFrameOnQueue(reason: "本机预览积压")
                        return
                    }
                    self.localInFlight += 1
                    DispatchQueue.main.async { [weak self] in
                        self?.onLocalVideo?(data, codec)
                        self?.queue.async { [weak self] in
                            guard let self else { return }
                            self.localInFlight = max(0, self.localInFlight - 1)
                        }
                    }
                }
                if let nightMode { media.setNightMode(nightMode) }
                state.media = media
            }
            return CPRTSPResponse(body: try state.media!.setup(request.body),
                                  contentType: "application/x-apple-binary-plist")
        case ("RECORD", _):
            guard state.media != nil else { throw CPError.malformed("在 SETUP 前收到 RECORD") }
            log("已接受 RECORD，等待 CarPlay 视频")
            return CPRTSPResponse()
        case ("POST", "/pair-setup"):
            guard state.cipher == nil, let setup = state.setup else {
                throw CPError.malformed("pair-setup 不可用")
            }
            let body = try setup.handle(request.body)
            if setup.complete { log("Pair-Setup 完成，控制端已保存") }
            return CPRTSPResponse(body: body, contentType: "application/pairing+tlv8")
        case ("POST", "/pair-verify"):
            guard state.cipher == nil, let verify = state.verify else {
                throw CPError.malformed("pair-verify 不可用")
            }
            return CPRTSPResponse(body: try verify.handle(request.body), contentType: "application/pairing+tlv8")
        case ("GET", "/info"), ("POST", "/info"):
            let info = CPInfo.build(configuration)
            log("GET /info 画面 \(configuration.width)×\(configuration.height)@\(CPInfo.sanitizedFPS(configuration.maxFPS))")
            return CPRTSPResponse(
                body: try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0),
                contentType: "application/x-apple-binary-plist")
        case ("POST", "/auth-setup"):
            guard let identity else { throw CPError.malformed("缺少配件身份") }
            let body = try CPMFiSAP.respond(to: request.body, identity: identity)
            state.authenticated = true
            log("已生成 MFi 认证响应")
            return CPRTSPResponse(body: body)
        case ("POST", "/feedback"):
            return CPRTSPResponse()
        case ("POST", "/command"):
            guard state.cipher != nil else { throw CPError.rejected("验证完成前收到 command") }
            if let command = try? PropertyListSerialization.propertyList(from: request.body, format: nil) as? [String: Any] {
                let type = command["type"] as? String ?? "未知"
                let fields = command.keys.sorted().joined(separator: ", ")
                log("CarPlay 命令：\(type)；字段：\(fields)")
                // 车辆按钮点按：iPhone 发 requestUI（videoplayback 是停驻播放器，忽略）
                if type == "requestUI" {
                    let url = (command["params"] as? [String: Any])?["url"] as? String
                    if url == nil || !(url?.hasPrefix("videoplayback") ?? false) {
                        DispatchQueue.main.async { [weak self] in self?.onCarUIRequested?() }
                    }
                }
                // 呼叫 Siri / 借走音频：必须回 modesChanged，否则 iPhone 会拆掉整个会话。
                if type == "changeModes" {
                    state.media?.acceptModeChange(command["params"] as? [String: Any])
                }
            }
            return CPRTSPResponse()
        case ("TEARDOWN", _):
            // 按流拆除：只停被指定的流。空 TEARDOWN 不再拆掉整段媒体，
            // 否则事件通道被掐后 iPhone 不会再发 type 110，本地和仪表都没画面。
            if try state.media?.teardown(request.body) == true { state.media = nil }
            return CPRTSPResponse()
        default:
            log("未实现：\(request.method) \(request.target.prefix(80))")
            return CPRTSPResponse(status: 501, reason: "Not Implemented")
        }
    }

    /// 独立发布 Bonjour，不绑 NWListener——授权失败也不会关掉 7000。
    /// 家里 Wi-Fi 上 iPhone 回连会找 `_airplay._tcp`（deviceid 与 StartSession 一致）。
    private func publishDiscovery(port: UInt16) {
        discoveryServices.forEach { $0.stop() }
        discoveryServices.removeAll()

        let name = configuration.name
        let deviceID = configuration.deviceID
        let tds = NetService(domain: "local.", type: "_tds-carkit._tcp",
                             name: name, port: Int32(port))
        tds.setTXTRecord(NetService.data(fromTXTRecord: [
            "app": Data("TDSCarKit".utf8),
            "deviceid": Data(deviceID.utf8),
        ]))
        tds.publish()
        discoveryServices.append(tds)

        if !airPlayOnListener {
            let records = Self.airPlayTXT(configuration).mapValues { Data($0.utf8) }
            let airplay = NetService(domain: "local.", type: "_airplay._tcp",
                                     name: name, port: Int32(port))
            airplay.setTXTRecord(NetService.data(fromTXTRecord: records))
            airplay.publish()
            discoveryServices.append(airplay)
        }
        log("正在通过 _airplay._tcp / _tds-carkit._tcp 发布 \(name) @ \(port)")
    }

    /// `_airplay._tcp` 文本记录：deviceid 必须和 StartSession 相同。
    private static func airPlayTXT(_ configuration: CPInfo.Configuration) -> [String: String] {
        var txt = [
            "deviceid": configuration.deviceID,
            "features": "0x5A7FFFF7,0x1E",
            "flags": "0x4",
            "model": "JiheDrive1,1",
            "srcvers": "509.11",
            "protovers": "1.1",
            "vv": "2",
            "pi": CPAirPlayIdentity.identifier,
        ]
        if let pk = CPAirPlayIdentity.publicKeyHex {
            txt["pk"] = pk
        }
        return txt
    }

    private static func localNetworkDenied(_ error: NWError) -> Bool {
        let text = String(describing: error)
        return text.contains("-65555") || text.contains("NoAuth")
    }

    private func fail(_ message: String) {
        log(message)
        stopOnQueue()
        DispatchQueue.main.async { [weak self] in self?.onFailure?(message) }
    }

    private func log(_ message: String) {
        DispatchQueue.main.async { [weak self] in self?.onLog?(message) }
    }
}

// MARK: - 媒体会话（事件通道 / 时钟同步 / 视频流）

final class CPMediaSession {
    private let queue: DispatchQueue
    /// 视频解密/分帧专用队列：触控 HID 命令走会话队列，绝不等视频解密（操作丝滑的关键）
    private let videoParseQueue = DispatchQueue(label: "cp.media.videoParse", qos: .userInitiated)
    private let secret: SymmetricKey
    private let peerAddress: String
    private var eventListener: CPMediaTCPListener?
    private var videoListener: CPMediaTCPListener?
    private var event: CPMediaTCPConnection?
    private var video: CPMediaTCPConnection?
    private var timing: CPMediaTiming?
    private var eventCipher: CPControlCipher?
    private var eventParser = CPRTSPParser(allowResponses: true)
    private var screen: CPScreenStream?
    private var cseq = 0
    private var videoPackets = 0
    private var videoBytes = 0
    private var pendingNightMode: Bool?
    /// 上一轮 changeModes 里 Siri 是否在说话/识别。结束时补关键帧，避免画面停在借走前。
    private var siriActive = false

    var onLog: ((String) -> Void)?
    var onVideo: ((Data, CPVideoCodec) -> Void)?
    var onVideoStopped: (() -> Void)?

    private func log(_ message: String) {
        DispatchQueue.main.async { [weak self] in self?.onLog?(message) }
    }

    init(queue: DispatchQueue, secret: SymmetricKey, peerAddress: String) {
        self.queue = queue
        self.secret = secret
        self.peerAddress = peerAddress
    }

    /// 二进制 plist 的数组经常是 [Any]/NSDictionary，直接 as? [[String: Any]] 会失败，
    /// 视频 SETUP 会被当成「无 streams 的初始 SETUP」，iPhone 拿不到 dataPort 就 TEARDOWN。
    private static func plistDictionaries(_ value: Any?) -> [[String: Any]] {
        if let typed = value as? [[String: Any]] { return typed }
        if let array = value as? [Any] {
            return array.compactMap { $0 as? [String: Any] }
        }
        return []
    }

    /// 处理 SETUP：无 streams 字段 = 初始 SETUP（事件+时钟），有 = 具体媒体流。
    /// 同一包里既有 timingPort 又有 streams 时两段都回。
    func setup(_ data: Data) throws -> Data {
        guard let values = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw CPError.malformed("SETUP 属性列表")
        }
        log("SETUP 字段：\(values.keys.sorted().joined(separator: ","))")
        var response: [String: Any] = [:]
        if eventListener == nil {
            let timingPort = (values["timingPort"] as? NSNumber)?.intValue
                ?? values["timingPort"] as? Int ?? 0
            guard (0...65535).contains(timingPort) else { throw CPError.malformed("时钟同步端口") }
            timing = try CPMediaTiming(queue: queue, peerAddress: peerAddress, peerPort: UInt16(timingPort))
            let listener = try CPMediaTCPListener(queue: queue, peerAddress: peerAddress)
            eventListener = listener
            listener.onConnection = { [weak self] connection in self?.acceptEvent(connection) }
            response = ["eventPort": listener.port, "timingPort": timing!.port, "enabledFeatures": ["viewAreas"]]
            log("事件/时钟监听器已就绪：\(listener.port)/\(timing!.port)")
        }
        let streams = Self.plistDictionaries(values["streams"])
        if !streams.isEmpty {
            let types = streams.compactMap { stream -> Int? in
                (stream["type"] as? NSNumber)?.intValue ?? stream["type"] as? Int
            }
            log("SETUP 媒体流类型：\(types.isEmpty ? "空" : types.map(String.init).joined(separator: ","))")
            var replies: [[String: Any]] = []
            for stream in streams {
                let type = (stream["type"] as? NSNumber)?.intValue ?? stream["type"] as? Int
                guard let type else { throw CPError.malformed("媒体流类型") }
                // 音频流（100/101/102）不支持：音频留在 iPhone 本机
                guard type == 110 else {
                    log("跳过媒体流类型 \(type)（音频留在手机）")
                    continue
                }
                let connectionID = (stream["streamConnectionID"] as? NSNumber)?.uint64Value
                    ?? (stream["streamConnectionID"] as? Int).map(UInt64.init)
                    ?? stream["streamConnectionID"] as? UInt64
                    ?? 0
                guard eventListener != nil else { throw CPError.malformed("初始 SETUP 前请求了屏幕流") }
                video?.stop()
                video = nil
                videoListener?.stop()
                screen = CPScreenStream(secret: secret, connectionID: connectionID)
                videoPackets = 0
                videoBytes = 0
                let listener = try CPMediaTCPListener(queue: queue, peerAddress: peerAddress)
                videoListener = listener
                listener.onConnection = { [weak self] connection in
                    guard let self, self.video == nil else {
                        connection.stop()
                        return
                    }
                    self.video = connection
                    self.log("视频 TCP 通道已连接")
                    connection.onBytes = { [weak self, weak connection] bytes in
                        guard let self, let screen = self.screen else { return }
                        // 解密/分帧挪出会话队列：视频帧大且密，排在它后面的
                        // 触控 HID 命令会多等几毫秒——手指一动就发涩
                        self.videoParseQueue.async {
                            do {
                                let units = try screen.append(bytes)
                                let codec = screen.codec
                                self.queue.async {
                                    guard let connection, self.video === connection else { return }
                                    self.videoBytes += bytes.count
                                    for unit in units {
                                        self.videoPackets += 1
                                        if self.videoPackets <= 2 {
                                            self.log("已解码 \(codec.displayName) 访问单元 \(self.videoPackets)（\(unit.count) 字节）")
                                        }
                                        self.onVideo?(unit, codec)
                                    }
                                }
                            } catch {
                                // 与原行为一致：视频数据被拒 → 停掉这条视频连接
                                self.queue.async {
                                    self.log("视频数据被拒绝：\(error)")
                                    connection?.stop()
                                    connection?.onClose?()
                                }
                            }
                        }
                    }
                    connection.onClose = { [weak self, weak connection] in
                        guard let self, let connection, self.video === connection else { return }
                        self.video = nil
                        self.log("视频通道已关闭")
                        self.onVideoStopped?()
                    }
                    connection.start()
                    self.recoverFirstVideoUnit(on: connection, attempt: 1)
                }
                replies.append(["type": 110, "dataPort": listener.port])
                log("视频监听器已在端口 \(listener.port) 就绪")
            }
            response["streams"] = replies
        } else if response.isEmpty, let eventListener, let timing {
            response = ["eventPort": eventListener.port, "timingPort": timing.port, "enabledFeatures": ["viewAreas"]]
        }
        return try PropertyListSerialization.data(fromPropertyList: response, format: .binary, options: 0)
    }

    private func acceptEvent(_ connection: CPMediaTCPConnection) {
        guard event == nil else {
            connection.stop()
            return
        }
        event = connection
        eventCipher = CPControlCipher(
            readKey: CPPairVerify.derive(secret, salt: "Events-Salt", info: "Events-Read-Encryption-Key"),
            writeKey: CPPairVerify.derive(secret, salt: "Events-Salt", info: "Events-Write-Encryption-Key"))
        log("加密事件通道已连接")
        connection.onBytes = { [weak self, weak connection] bytes in
            guard let self, let connection, let cipher = self.eventCipher else { return }
            for request in try self.eventParser.append(cipher.receive(bytes)) {
                if request.method.hasPrefix("RTSP/") || request.method.hasPrefix("HTTP/") {
                    // 我方命令的响应；仅失败值得记录
                    if request.target != "200" {
                        self.log("iPhone 拒绝了事件命令（状态 \(request.target)，CSeq \(request.headers["cseq"] ?? "?")）")
                    }
                    continue
                }
                if request.method == "POST", request.target == "/command" {
                    self.noteIncomingCommand(request.body)
                }
                try connection.send(cipher.encrypt(CPRTSPResponse().encoded(for: request)))
            }
        }
        connection.onClose = { [weak self] in
            self?.event = nil
            self?.eventCipher = nil
            self?.log("事件通道已关闭")
        }
        connection.start()
        flushNightMode()
    }

    var hasEventChannel: Bool { event != nil && eventCipher != nil }

    /// 控制通道或事件通道收到 changeModes：回 modesChanged，会话继续。
    func acceptModeChange(_ params: [String: Any]?) {
        queue.async { [weak self] in
            self?.applyModeChange(params)
        }
    }

    private func noteIncomingCommand(_ body: Data) {
        guard let command = try? PropertyListSerialization.propertyList(from: body, format: nil) as? [String: Any],
              let type = command["type"] as? String else { return }
        log("事件命令：\(type)")
        guard type == "changeModes" else { return }
        applyModeChange(command["params"] as? [String: Any])
    }

    /// speechMode：1 说话、2 识别。回显 iPhone 要的状态，不拆视频。
    private func applyModeChange(_ params: [String: Any]?) {
        let speech = Self.speechMode(in: params)
        let speaking = speech == 1 || speech == 2
        var echoed: [String: Any] = [:]
        if let states = params?["appStates"] { echoed["appStates"] = states }
        if let resources = params?["resources"] { echoed["resources"] = resources }
        if echoed.isEmpty {
            echoed["appStates"] = [["appStateID": 1, "speechMode": speech ?? 0]]
        }
        _ = sendCommand(["type": "modesChanged", "params": echoed], label: "模式确认")
        if speaking, !siriActive {
            siriActive = true
            log("Siri 占用中，投屏会话保持")
        } else if !speaking, siriActive {
            siriActive = false
            log("Siri 已结束，请求关键帧恢复画面")
            _ = requestKeyFrame()
        }
    }

    private static func speechMode(in params: [String: Any]?) -> Int? {
        guard let states = params?["appStates"] as? [[String: Any]] else { return nil }
        for state in states {
            let rawID = state["appStateID"]
            let id = (rawID as? NSNumber)?.intValue ?? rawID as? Int
            guard id == 1 else { continue }
            let rawMode = state["speechMode"]
            return (rawMode as? NSNumber)?.intValue ?? rawMode as? Int
        }
        return nil
    }

    /// 事件通道就绪前的夜间模式先暂存，就绪后立即下发。
    func setNightMode(_ night: Bool) {
        pendingNightMode = night
        flushNightMode()
    }

    private func flushNightMode() {
        guard let night = pendingNightMode, hasEventChannel else { return }
        if sendCommand(["type": "setNightMode", "params": ["nightMode": night]], label: "夜间模式") {
            pendingNightMode = nil
            log("已通知 iPhone 切换为\(night ? "夜间" : "白天")外观")
        }
    }

    /// 视频通道连上但迟迟没有访问单元时：请求关键帧并输出诊断
    /// （区分「字节没来」和「字节来了但解不出」）。
    private func recoverFirstVideoUnit(on connection: CPMediaTCPConnection, attempt: Int) {
        queue.asyncAfter(deadline: .now() + (attempt == 1 ? 2 : 3)) { [weak self, weak connection] in
            guard let self, let connection, self.video === connection, self.videoPackets == 0 else { return }
            let sent = self.requestKeyFrame()
            self.log("等待首帧：视频 TCP 已读 \(self.videoBytes) 字节，第 \(attempt) 次关键帧请求\(sent ? "已发送" : "未发送")")
            if attempt < 2 { self.recoverFirstVideoUnit(on: connection, attempt: attempt + 1) }
        }
    }

    /// 请求 iPhone 立即编码一个关键帧。
    func requestKeyFrame() -> Bool {
        sendCommand(["type": "forceKeyFrame"], label: "关键帧请求")
    }

    // MARK: - HID 触控与按键（预览区操作回传）

    /// 全量多点触控状态：每个槽都上报，缺失槽上报抬起。
    func touch(_ contacts: [CPInfo.TouchContact]) {
        sendHID(CPInfo.HID.touch, CPInfo.touchReport(contacts), label: "触控")
    }

    /// 媒体键/旋钮按键转发已删除：音量键与车把按键控制 CarPlay 的通道整体下线，
    /// HID 只保留触控回传。

    private func sendHID(_ uuid: String, _ report: Data, label: String) -> Bool {
        sendCommand(["type": "hidSendReport", "uuid": uuid, "hidReport": report], label: label)
    }

    private func sendCommand(_ command: [String: Any], label: String) -> Bool {
        guard let event, let eventCipher else { return false }
        do {
            let body = try PropertyListSerialization.data(fromPropertyList: command, format: .binary, options: 0)
            cseq += 1
            let header = "POST /command RTSP/1.0\r\nContent-Type: application/x-apple-binary-plist\r\n"
                + "Content-Length: \(body.count)\r\nCSeq: \(cseq)\r\n\r\n"
            try event.send(eventCipher.encrypt(Data(header.utf8) + body))
            return true
        } catch {
            log("\(label)写入失败：\(error)")
            event.stop()
            return false
        }
    }

    /// 按流拆除：body 带 streams 时只停指定流（返回 false，会话保留）。
    /// 空 body / 无 streams：只停视频，保留事件+时钟——iPhone 常在 RECORD 后发一次
    /// 空 TEARDOWN 再 SETUP type 110；整会话 stop 会让后续视频永远发不出来。
    func teardown(_ body: Data) throws -> Bool {
        guard !body.isEmpty,
              let values = try PropertyListSerialization.propertyList(from: body, format: nil) as? [String: Any],
              let streams = values["streams"] as? [[String: Any]] else {
            log("TEARDOWN 未指定流，仅停视频、保留事件通道")
            video?.stop()
            video = nil
            videoListener?.stop()
            videoListener = nil
            screen = nil
            onVideoStopped?()
            return false
        }
        let types = streams.compactMap { stream -> Int? in
            (stream["type"] as? NSNumber)?.intValue ?? stream["type"] as? Int
        }
        log("TEARDOWN 流类型：\(types.map(String.init).joined(separator: ","))")
        for stream in streams {
            guard let type = stream["type"] as? NSNumber else { continue }
            if type.intValue == 110 {
                video?.stop()
                video = nil
                videoListener?.stop()
                videoListener = nil
                screen = nil
                onVideoStopped?()
            }
        }
        return false
    }

    func stop() {
        eventListener?.stop()
        videoListener?.stop()
        event?.stop()
        video?.stop()
        timing?.stop()
        eventListener = nil
        videoListener = nil
        event = nil
        video = nil
        timing = nil
        screen = nil
        eventCipher = nil
    }

    deinit { stop() }
}
