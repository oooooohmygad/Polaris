import Foundation
#if canImport(Network)
import Network
#endif

/// 小牛电动（NIU）Wi-Fi 仪表 H.264 投屏会话（TCP 11119）。
///
/// 使用 `NWConnection` 并显式绑定 Wi-Fi 接口（`requiredInterfaceType = .wifi`、`prohibitedInterfaceTypes = [.cellular]`），
/// 确保 iPhone 在开启蜂窝数据且连入无外网小牛仪表热点时，TCP `11119` 不会误走蜂窝路由或报不可达。
///
/// 生命周期：
/// - 握手：`05 09` → 350ms → `05 07`（严格模式等待 `06 07` 回执；兼容模式可立即起流）
/// - 心跳：推流期间每 2s 发送一次 `05 09`，超 30s 无回包判定断链
/// - 写入：串行队列保证整帧分片不被心跳/停止帧插队，支持逐片发送节流（默认 1ms）
/// - 参数集：`.timestampCountdown` 方言自动将 SPS/PPS 与 IDR 拆为两段独立倒计数序列
/// - 退出：优雅发送一次 `05 08` 并取消连接
final class NiuMirrorLink: @unchecked Sendable {
    enum State: Equatable {
        case idle
        case connecting
        case ready
        case streaming
        case failed(String)
        case closed
    }

    let profile: NiuPresetProfile
    var onLog: ((String) -> Void)?
    var onState: ((State) -> Void)?

    private let stateLock = NSLock()
    private let queue = DispatchQueue(label: "polaris.niu.mirror", qos: .userInitiated)
    private let sendQueue = DispatchQueue(label: "polaris.niu.mirror.send", qos: .userInitiated)

    #if canImport(Network)
    private var connection: NWConnection?
    #endif
    private var rxBuffer = Data()
    private var closed = false
    private var readyEmitted = false
    private var startedStreaming = false
    private var ackReceived = false
    private var heartbeatTimer: DispatchSourceTimer?
    private var ackTimeoutWork: DispatchWorkItem?
    private var lastReplyUptime: TimeInterval = 0

    var isClosed: Bool {
        stateLock.withLock { closed }
    }

    var outputSize: (width: Int, height: Int) {
        (profile.width, profile.height)
    }

    init(profile: NiuPresetProfile) {
        self.profile = profile
    }

    deinit {
        stop(sendPeerStop: false)
    }

    func start(targetIP: String) {
        let host = targetIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            emitFailed("未获取到小牛仪表 IP")
            return
        }
        stateLock.withLock {
            closed = false
            readyEmitted = false
            startedStreaming = false
            ackReceived = false
            rxBuffer.removeAll(keepingCapacity: true)
            lastReplyUptime = ProcessInfo.processInfo.systemUptime
        }
        emitState(.connecting)

        #if canImport(Network)
        guard let port = NWEndpoint.Port(rawValue: NiuMirrorProtocol.port) else {
            emitFailed("小牛端口无效")
            return
        }
        let params = NWParameters.tcp
        params.requiredInterfaceType = .wifi
        params.prohibitedInterfaceTypes = [.cellular]
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
            tcp.connectionTimeout = 4
        }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: port, using: params)
        stateLock.withLock { connection = conn }
        log("连接小牛仪表 \(host):\(NiuMirrorProtocol.port)（\(profile.name)，\(profile.framingMode.title)，\(profile.startupPolicy == .strict ? "严格确认" : "兼容启动")，\(profile.useCRC16 ? "CRC16" : "0000校验")）")

        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self, let conn else { return }
            let isCurrent = self.stateLock.withLock { self.connection === conn && !self.closed }
            guard isCurrent else { return }
            switch state {
            case .ready:
                self.handleConnected(conn)
            case .waiting(let error):
                self.log("小牛 TCP 等待网络就绪：\(error.localizedDescription)")
            case .failed(let error):
                self.failAndClose("TCP 连接失败：\(error.localizedDescription)")
            case .cancelled:
                self.closeSilently()
            default:
                break
            }
        }
        conn.start(queue: queue)
        #else
        emitFailed("当前平台不支持 Network TCP")
        #endif
    }

    func sendVideoFrame(_ accessUnit: Data, first: Bool) {
        guard !isClosed, !accessUnit.isEmpty else { return }
        let isReady = stateLock.withLock { readyEmitted && !closed }
        guard isReady else { return }

        let units: [Data] = (profile.framingMode == .timestampCountdown)
            ? NiuMirrorProtocol.splitParameterSets(accessUnit)
            : [accessUnit]

        let timestamp: UInt64 = {
            switch profile.framingMode {
            case .countdown: return 0
            case .timestampCountdown: return UInt64(Date().timeIntervalSince1970)
            case .timestampOffset: return UInt64(Date().timeIntervalSince1970 * 1000)
            }
        }()

        let packets = units.flatMap {
            NiuMirrorProtocol.videoPackets(
                accessUnit: $0,
                mode: profile.framingMode,
                useCRC16: profile.useCRC16,
                timestamp: timestamp
            )
        }
        guard !packets.isEmpty else { return }

        let delaySec = Double(max(0, profile.fragmentDelayMs)) / 1000.0
        sendQueue.sync {
            guard !isClosed else { return }
            do {
                for packet in packets {
                    guard !isClosed else { return }
                    try sendRawSync(packet, timeout: 2.0)
                    if delaySec > 0 && packets.count > 1 {
                        Thread.sleep(forTimeInterval: delaySec)
                    }
                }
                if first {
                    let notify = stateLock.withLock { () -> Bool in
                        guard !startedStreaming, !closed else { return false }
                        startedStreaming = true
                        return true
                    }
                    if notify {
                        log("小牛仪表首帧已写入（\(accessUnit.count) B，\(packets.count) 分片，\(units.count) 段，\(profile.framingMode.title)）")
                        emitState(.streaming)
                    }
                }
            } catch {
                if !isClosed {
                    log("小牛视频写入失败：\(error.localizedDescription)")
                    failAndClose("写入中断")
                }
            }
        }
    }

    func stop(sendPeerStop: Bool = true) {
        #if canImport(Network)
        let conn: NWConnection? = stateLock.withLock {
            if closed { return nil }
            closed = true
            let current = connection
            connection = nil
            return current
        }
        ackTimeoutWork?.cancel()
        ackTimeoutWork = nil
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
        guard let conn else { return }
        if sendPeerStop {
            sendQueue.async {
                conn.send(content: NiuMirrorProtocol.stopFrame, completion: .contentProcessed { _ in
                    conn.cancel()
                })
            }
        } else {
            conn.cancel()
        }
        emitState(.closed)
        #endif
    }

    // MARK: - 连接握手与接收

    #if canImport(Network)
    private func handleConnected(_ conn: NWConnection) {
        log("小牛 TCP 11119 已连接，发送 05/09 握手…")
        startReceiving(conn)
        sendQueue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            do {
                try self.sendRawSync(NiuMirrorProtocol.handshakeFrame, timeout: 2.0)
                Thread.sleep(forTimeInterval: 0.35)
                guard !self.isClosed else { return }
                try self.sendRawSync(NiuMirrorProtocol.startFrame, timeout: 2.0)
                self.log("已发送 05/07 启动指令（策略：\(self.profile.startupPolicy == .strict ? "严格等待 06/07" : "兼容直接起流")）")
            } catch {
                if !self.isClosed {
                    self.failAndClose("握手发送失败：\(error.localizedDescription)")
                }
                return
            }

            if self.profile.startupPolicy == .strict {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, !self.isClosed else { return }
                    let acked = self.stateLock.withLock { self.ackReceived }
                    if !acked {
                        self.log("小牛仪表 8 秒内未回复 06/07 启动确认（请检查仪表热点/固件模式或尝试切换兼容启动车型）")
                        self.failAndClose("未收到 06/07 启动确认")
                    }
                }
                self.stateLock.withLock { self.ackTimeoutWork = work }
                self.queue.asyncAfter(deadline: .now() + 8.0, execute: work)
            } else {
                self.promoteToReady(conn)
            }
        }
    }

    private func promoteToReady(_ conn: NWConnection) {
        let shouldEmit = stateLock.withLock { () -> Bool in
            guard connection === conn, !closed, !readyEmitted else { return false }
            readyEmitted = true
            lastReplyUptime = ProcessInfo.processInfo.systemUptime
            return true
        }
        guard shouldEmit else { return }
        ackTimeoutWork?.cancel()
        ackTimeoutWork = nil
        startHeartbeat(conn)
        emitState(.ready)
    }

    private func startReceiving(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self, weak conn] data, _, isComplete, error in
            guard let self, let conn else { return }
            let isCurrent = self.stateLock.withLock { self.connection === conn && !self.closed }
            guard isCurrent else { return }
            if let data, !data.isEmpty {
                self.consumeReplies(data, on: conn)
            }
            if let error {
                self.failAndClose("接收中断：\(error.localizedDescription)")
                return
            }
            if isComplete {
                self.failAndClose("仪表主动断开连接")
                return
            }
            self.startReceiving(conn)
        }
    }

    private func consumeReplies(_ chunk: Data, on conn: NWConnection) {
        var replies: [NiuMirrorProtocol.Reply] = []
        stateLock.withLock {
            rxBuffer.append(chunk)
            while rxBuffer.count >= 7 {
                let bytes = [UInt8](rxBuffer)
                guard let headerIdx = (0..<(bytes.count - 1)).first(where: { bytes[$0] == 0x5A && bytes[$0 + 1] == 0xA5 }) else {
                    // 保留最后一个字节，防止跨包拆分 5A A5
                    rxBuffer = Data(bytes.suffix(1))
                    break
                }
                if headerIdx > 0 {
                    rxBuffer.removeFirst(headerIdx)
                    continue
                }
                let length = (Int(bytes[2]) << 8) | Int(bytes[3])
                guard length >= 3, length <= NiuMirrorProtocol.maxReplyLength else {
                    rxBuffer.removeFirst(2)
                    continue
                }
                guard bytes.count >= 4 + length else { break }
                let header = Data(bytes[0..<4])
                let payload = Data(bytes[4..<(4 + length)])
                rxBuffer.removeFirst(4 + length)
                if let reply = NiuMirrorProtocol.parseReply(header: header, payload: payload) {
                    replies.append(reply)
                    lastReplyUptime = ProcessInfo.processInfo.systemUptime
                }
            }
        }

        for reply in replies {
            switch reply {
            case .startAck(let status):
                log("收到小牛启动确认 06/07（status=\(String(format: "0x%02X", status))）")
                stateLock.withLock { ackReceived = true }
                promoteToReady(conn)
            case .stopAck(let status):
                log("收到小牛结束确认 06/08（status=\(String(format: "0x%02X", status))）")
            case .heartbeat:
                break
            case .other(let cmd, let payload):
                log("收到小牛回包 cmd=\(String(format: "0x%04X", cmd)) len=\(payload.count)")
            }
        }
    }

    private func startHeartbeat(_ conn: NWConnection) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2.0, repeating: 2.0)
        timer.setEventHandler { [weak self, weak conn] in
            guard let self, let conn, !self.isClosed else { return }
            let elapsed = ProcessInfo.processInfo.systemUptime - self.stateLock.withLock { self.lastReplyUptime }
            if elapsed > 30.0 {
                self.log("小牛仪表心跳超时（>30s 无有效回包）")
                self.failAndClose("心跳超时")
                return
            }
            self.sendQueue.async {
                guard !self.isClosed else { return }
                do {
                    try self.sendRawSync(NiuMirrorProtocol.handshakeFrame, timeout: 1.5)
                } catch {
                    if !self.isClosed {
                        self.failAndClose("心跳发送失败")
                    }
                }
            }
        }
        heartbeatTimer = timer
        timer.resume()
    }

    private func sendRawSync(_ data: Data, timeout: TimeInterval) throws {
        guard let conn = stateLock.withLock({ closed ? nil : connection }) else {
            throw NSError(domain: "NiuMirrorLink", code: -1, userInfo: [NSLocalizedDescriptionKey: "连接已关闭"])
        }
        let sem = DispatchSemaphore(value: 0)
        var sendError: Error?
        conn.send(content: data, completion: .contentProcessed { err in
            sendError = err
            sem.signal()
        })
        if sem.wait(timeout: .now() + timeout) == .timedOut {
            throw NSError(domain: "NiuMirrorLink", code: -2, userInfo: [NSLocalizedDescriptionKey: "写入超时"])
        }
        if let sendError { throw sendError }
    }

    private func closeSilently() {
        let shouldEmit = stateLock.withLock { () -> Bool in
            if closed { return false }
            closed = true
            connection = nil
            return true
        }
        ackTimeoutWork?.cancel()
        ackTimeoutWork = nil
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
        if shouldEmit { emitState(.closed) }
    }

    private func failAndClose(_ reason: String) {
        let conn: NWConnection? = stateLock.withLock {
            if closed { return nil }
            closed = true
            let current = connection
            connection = nil
            return current
        }
        ackTimeoutWork?.cancel()
        ackTimeoutWork = nil
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
        conn?.cancel()
        if conn != nil {
            emitFailed(reason)
        }
    }
    #endif

    private func emitState(_ state: State) {
        DispatchQueue.main.async { [weak self] in self?.onState?(state) }
    }

    private func emitFailed(_ reason: String) {
        DispatchQueue.main.async { [weak self] in self?.onState?(.failed(reason)) }
    }

    private func log(_ message: String) {
        DispatchQueue.main.async { [weak self] in self?.onLog?(message) }
    }
}
