import Foundation
#if canImport(Network)
import Network
#endif

/// 小牛电动（NIU）Wi-Fi 仪表 H.264 投屏会话（TCP 11119）。
///
/// 使用 `NWConnection` 并显式绑定 Wi-Fi 接口（`requiredInterfaceType = .wifi`、`prohibitedInterfaceTypes = [.cellular]`），
/// 确保 iPhone 在开启蜂窝数据且连入无外网小牛仪表热点时，TCP `11119` 不会误走蜂窝路由或报不可达。
///
/// 握手策略：
/// - `.doubleStart`（NX 风速 Pro 2026，实测对齐 CarWithin #326/#412）：
///   `05 09` → 350ms → `05 07`（1/2）→ 等待 `06 07` → 220ms → `05 07`（2/2）→ 开始推流
/// - `.strict`：
///   `05 09` → 350ms → `05 07` → 等待 `06 07` → 开始推流
/// - `.compatible`：
///   `05 09` → 350ms → `05 07` → 立即推流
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
    let targetFPS: Int
    private var effectiveSPSLevel: UInt8? {
        NiuMirrorProtocol.effectiveSPSLevelIDC(
            width: profile.width,
            height: profile.height,
            fps: targetFPS,
            preferredLevel: profile.patchSPSLevelIDC
        )
    }
    var onLog: ((String) -> Void)?
    var onState: ((State) -> Void)?
    var onStatus: ((String) -> Void)?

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
    private var waitingForIDR = true
    private var ackReceived = false
    private var framesSent = 0
    private var maxFrameBytesSeen = 0
    private var lastStatsLogUptime: TimeInterval = 0
    private var heartbeatsReceived = 0
    private var lastRawHexLogged = ""
    private var currentStatus = "未启动"
    private var heartbeatTimer: DispatchSourceTimer?
    private var ackTimeoutWork: DispatchWorkItem?
    private var connectTimeoutWork: DispatchWorkItem?
    private var lastReplyUptime: TimeInterval = 0
    private var lastVideoWriteUptime: TimeInterval = 0

    var isClosed: Bool {
        stateLock.withLock { closed }
    }

    var isReady: Bool {
        stateLock.withLock { readyEmitted && !closed }
    }

    var statusText: String {
        stateLock.withLock { currentStatus }
    }

    var outputSize: (width: Int, height: Int) {
        (profile.width, profile.height)
    }

    init(profile: NiuPresetProfile, targetFPS: Int? = nil) {
        self.profile = profile
        self.targetFPS = max(10, min(60, targetFPS ?? profile.fps))
    }

    deinit {
        stop(sendPeerStop: false)
    }

    func start(targetIP: String) {
        let host = targetIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            updateStatus("未获取到小牛仪表 IP")
            emitFailed("未获取到小牛仪表 IP")
            return
        }
        stateLock.withLock {
            closed = false
            readyEmitted = false
            startedStreaming = false
            waitingForIDR = true
            ackReceived = false
            framesSent = 0
            maxFrameBytesSeen = 0
            heartbeatsReceived = 0
            lastRawHexLogged = ""
            rxBuffer.removeAll(keepingCapacity: true)
            let now = ProcessInfo.processInfo.systemUptime
            lastReplyUptime = now
            lastVideoWriteUptime = now
            lastStatsLogUptime = now
        }
        let policyLabel: String = {
            switch profile.startupPolicy {
            case .doubleStart: return "双启动 05/07×2"
            case .strict: return "严格等 06/07"
            case .compatible: return "兼容启动"
            }
        }()
        updateStatus("正在连接 \(host):\(NiuMirrorProtocol.port)…")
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
        log("连接小牛仪表 \(host):\(NiuMirrorProtocol.port)（\(profile.name)，\(profile.width)×\(profile.height)@\(targetFPS)fps，\(profile.framingMode.title)，\(policyLabel)，\(profile.useCRC16 ? "CRC16" : "0000校验")\(effectiveSPSLevel.map { "，SPS=\($0)" } ?? "")）")

        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self, let conn else { return }
            let isCurrent = self.stateLock.withLock { self.connection === conn && !self.closed }
            guard isCurrent else { return }
            switch state {
            case .ready:
                self.connectTimeoutWork?.cancel()
                self.connectTimeoutWork = nil
                self.handleConnected(conn)
            case .waiting(let error):
                self.updateStatus("等待 Wi-Fi：\(error.localizedDescription)")
                self.log("小牛 TCP 等待网络就绪：\(error.localizedDescription)")
                if case .posix(let code) = error, code == .ECONNREFUSED {
                    self.scheduleRefusedTimeout(conn)
                }
            case .failed(let error):
                self.connectTimeoutWork?.cancel()
                self.connectTimeoutWork = nil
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

    func sendVideoFrame(_ rawAccessUnit: Data, first: Bool) {
        guard !isClosed, !rawAccessUnit.isEmpty else { return }
        guard isReady else { return }

        // 剥离 AUD（9）与厂商 SEI（6），并确保首帧及任何恢复帧必须为含 SPS(7)+PPS(8)+IDR(5) 的完整关键帧，
        // 绝不把失去参考链的 P 帧送入仪表解码器（花屏主因）。
        let sanitized = NiuMirrorProtocol.stripAUDAndSEI(rawAccessUnit)
        let isFullIDR = NiuMirrorProtocol.containsNAL(type: 7, in: sanitized)
            && NiuMirrorProtocol.containsNAL(type: 8, in: sanitized)
            && NiuMirrorProtocol.containsNAL(type: 5, in: sanitized)
        let mustWaitIDR = stateLock.withLock { waitingForIDR }
        if mustWaitIDR && !isFullIDR {
            return
        }

        let accessUnit: Data = {
            if let level = effectiveSPSLevel {
                return NiuMirrorProtocol.patchSPSLevel(sanitized, levelIDC: level)
            }
            return sanitized
        }()

        let units: [Data] = {
            if profile.framingMode == .timestampCountdown {
                var split = NiuMirrorProtocol.splitParameterSets(accessUnit)
                if split.count == 2 && profile.startupPolicy == .doubleStart {
                    split[0] = NiuMirrorProtocol.padParameterSet(split[0], minimumBytes: 30)
                }
                return split
            }
            return [accessUnit]
        }()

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
                let (sentCount, shouldLogStats, peakBytes, hbRx) = stateLock.withLock { () -> (Int, Bool, Int, Int) in
                    framesSent += 1
                    waitingForIDR = false
                    let now = ProcessInfo.processInfo.systemUptime
                    lastVideoWriteUptime = now
                    if accessUnit.count > maxFrameBytesSeen { maxFrameBytesSeen = accessUnit.count }
                    let logDue = now - lastStatsLogUptime >= 10.0
                    let peak = maxFrameBytesSeen
                    if logDue {
                        lastStatsLogUptime = now
                        maxFrameBytesSeen = 0
                    }
                    return (framesSent, logDue, peak, heartbeatsReceived)
                }
                if first || sentCount == 1 {
                    let notify = stateLock.withLock { () -> Bool in
                        guard !startedStreaming, !closed else { return false }
                        startedStreaming = true
                        return true
                    }
                    if notify {
                        updateStatus("小牛投屏中（首帧已写入）")
                        log("小牛仪表首帧已写入（\(accessUnit.count) B，\(packets.count) 分片，\(units.count) 段，\(profile.framingMode.title)）")
                        emitState(.streaming)
                    }
                } else {
                    if sentCount == 15 || sentCount % 30 == 0 {
                        updateStatus("小牛投屏中（已发 \(sentCount) 帧）")
                    }
                    if shouldLogStats {
                        log("小牛推流统计：累计 \(sentCount) 帧，近 10s 单帧峰值 \(peakBytes) B，收到心跳 \(hbRx) 次")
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
        connectTimeoutWork?.cancel()
        connectTimeoutWork = nil
        ackTimeoutWork?.cancel()
        ackTimeoutWork = nil
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
        guard let conn else { return }
        if sendPeerStop {
            let sent = stateLock.withLock { framesSent }
            let hbRx = stateLock.withLock { heartbeatsReceived }
            log("主动停止小牛投屏，已发 05/08 结束指令（累计写入 \(sent) 帧，收到心跳 \(hbRx) 次）")
            sendQueue.async {
                conn.send(content: NiuMirrorProtocol.stopFrame, completion: .contentProcessed { _ in
                    conn.cancel()
                })
            }
        } else {
            conn.cancel()
        }
        updateStatus("已停止")
        emitState(.closed)
        #endif
    }

    // MARK: - 连接握手与接收

    #if canImport(Network)
    private func handleConnected(_ conn: NWConnection) {
        updateStatus("TCP 11119 已连，握手中…")
        log("小牛 TCP 11119 已连接，发送 05/09 预握手…")
        startReceiving(conn)
        sendQueue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            do {
                try self.sendRawSync(NiuMirrorProtocol.handshakeFrame, timeout: 2.0)
                Thread.sleep(forTimeInterval: 0.35)
                guard !self.isClosed else { return }
                try self.sendRawSync(NiuMirrorProtocol.startFrame, timeout: 2.0)
                self.log("已发送 05/07 启动指令（1/\(self.profile.startupPolicy == .doubleStart ? 2 : 1)）")
            } catch {
                if !self.isClosed {
                    self.failAndClose("握手发送失败：\(error.localizedDescription)")
                }
                return
            }

            switch self.profile.startupPolicy {
            case .strict, .doubleStart:
                self.updateStatus("等待小牛仪表 06/07 确认…")
                let work = DispatchWorkItem { [weak self] in
                    guard let self, !self.isClosed else { return }
                    let acked = self.stateLock.withLock { self.ackReceived }
                    if !acked {
                        let rxHex = self.stateLock.withLock { self.lastRawHexLogged }
                        self.log("小牛仪表 8 秒内未回复 06/07（已收原始回包：\(rxHex.isEmpty ? "无数据" : rxHex)）")
                        self.failAndClose("未收到 06/07 启动确认")
                    }
                }
                self.stateLock.withLock { self.ackTimeoutWork = work }
                self.queue.asyncAfter(deadline: .now() + 8.0, execute: work)
            case .compatible:
                self.promoteToReady(conn)
            }
        }
    }

    private func finishStartAfterAck(_ conn: NWConnection) {
        if profile.startupPolicy == .doubleStart {
            sendQueue.async { [weak self] in
                guard let self, !self.isClosed else { return }
                Thread.sleep(forTimeInterval: 0.22)
                guard !self.isClosed else { return }
                do {
                    try self.sendRawSync(NiuMirrorProtocol.startFrame, timeout: 2.0)
                    self.log("已发送 05/07 启动指令（2/2，doubleStart 完成）")
                } catch {
                    if !self.isClosed {
                        self.failAndClose("二次启动发送失败：\(error.localizedDescription)")
                    }
                    return
                }
                self.promoteToReady(conn)
            }
        } else {
            promoteToReady(conn)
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
        // 即使预设关闭了推流期主动心跳（如 NX 风速 Pro），也启用「视频空闲保活」：
        // 前台正常出帧时不发 05/09；若切后台等原因导致 >3s 无视频帧写入，自动补发 05/09 防止仪表超时断线。
        startHeartbeat(conn, idleOnly: !profile.sendPeriodicHeartbeat)
        updateStatus("已连接，等待画面首帧…")
        emitState(.ready)
    }

    private func scheduleRefusedTimeout(_ conn: NWConnection) {
        let alreadyScheduled = stateLock.withLock { connectTimeoutWork != nil }
        guard !alreadyScheduled else { return }
        let work = DispatchWorkItem { [weak self, weak conn] in
            guard let self, conn != nil, !self.isClosed else { return }
            let isCurrent = self.stateLock.withLock { self.connection === conn }
            guard isCurrent else { return }
            self.failAndClose("仪表 TCP 11119 拒绝连接（可能正在重置，请稍候 3 秒重试）")
        }
        stateLock.withLock { connectTimeoutWork = work }
        queue.asyncAfter(deadline: .now() + 3.0, execute: work)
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
            if !ackReceived && lastRawHexLogged.count < 160 {
                let hex = chunk.prefix(32).map { String(format: "%02X", $0) }.joined(separator: " ")
                lastRawHexLogged = lastRawHexLogged.isEmpty ? hex : "\(lastRawHexLogged) | \(hex)"
            }
            rxBuffer.append(chunk)
            while rxBuffer.count >= 7 {
                let bytes = [UInt8](rxBuffer)
                guard let headerIdx = (0..<(bytes.count - 1)).first(where: { bytes[$0] == 0x5A && bytes[$0 + 1] == 0xA5 }) else {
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
                let firstAck = stateLock.withLock { () -> Bool in
                    if ackReceived { return false }
                    ackReceived = true
                    return true
                }
                log("收到小牛启动确认 06/07（status=\(String(format: "0x%02X", status))）")
                if firstAck {
                    ackTimeoutWork?.cancel()
                    ackTimeoutWork = nil
                    finishStartAfterAck(conn)
                }
            case .stopAck(let status):
                log("收到小牛结束确认 06/08（status=\(String(format: "0x%02X", status))）")
            case .heartbeat:
                let count = stateLock.withLock { () -> Int in
                    heartbeatsReceived += 1
                    return heartbeatsReceived
                }
                if count == 1 || count % 15 == 0 {
                    log("收到小牛仪表心跳 06/09（累计 \(count) 次）")
                }
            case .other(let cmd, let payload):
                log("收到小牛回包 cmd=\(String(format: "0x%04X", cmd)) len=\(payload.count)")
            }
        }
    }

    private func startHeartbeat(_ conn: NWConnection, idleOnly: Bool = false) {
        heartbeatTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2.0, repeating: 2.0)
        timer.setEventHandler { [weak self, weak conn] in
            guard let self, conn != nil, !self.isClosed else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let (replyElapsed, writeElapsed) = self.stateLock.withLock {
                (now - self.lastReplyUptime, now - self.lastVideoWriteUptime)
            }
            if !idleOnly && replyElapsed > 30.0 {
                self.log("小牛仪表心跳超时（>30s 无有效回包）")
                self.failAndClose("心跳超时")
                return
            }
            if idleOnly && writeElapsed < 3.0 {
                return
            }
            if idleOnly {
                self.log("小牛视频已空闲 \(String(format: "%.1f", writeElapsed))s，补发 05/09 保活心跳防仪表断线")
            }
            self.sendQueue.async {
                guard !self.isClosed else { return }
                do {
                    try self.sendRawSync(NiuMirrorProtocol.handshakeFrame, timeout: 1.5)
                } catch {
                    if !self.isClosed {
                        self.failAndClose("心跳发送失败：\(error.localizedDescription)")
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
        if shouldEmit {
            updateStatus("已关闭")
            emitState(.closed)
        }
    }

    private func failAndClose(_ reason: String) {
        let conn: NWConnection? = stateLock.withLock {
            if closed { return nil }
            closed = true
            let current = connection
            connection = nil
            return current
        }
        connectTimeoutWork?.cancel()
        connectTimeoutWork = nil
        ackTimeoutWork?.cancel()
        ackTimeoutWork = nil
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
        conn?.cancel()
        if conn != nil {
            let sent = stateLock.withLock { framesSent }
            let hbRx = stateLock.withLock { heartbeatsReceived }
            log("小牛链路断开：\(reason)（已写入 \(sent) 帧，收到心跳 \(hbRx) 次）")
            updateStatus("失败：\(reason)")
            emitFailed(reason)
        }
    }
    #endif

    private func updateStatus(_ text: String) {
        stateLock.withLock { currentStatus = text }
        DispatchQueue.main.async { [weak self] in self?.onStatus?(text) }
    }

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
