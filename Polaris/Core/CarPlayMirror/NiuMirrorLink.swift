import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// 小牛电动（NIU）Wi-Fi 仪表 H.264 投屏会话（TCP 11119）。
///
/// 独立管理单条 TCP 连接生命周期：
/// - 握手：`05 09` → 350ms → `05 07`（严格模式等待 `06 07` 回执；兼容模式可立即起流）
/// - 心跳：推流期间每 2s 发送一次 `05 09`
/// - 写入：串行写锁保证整帧分片不被心跳或结束帧插队，支持逐片发送节流（默认 1ms）
/// - 退出：优雅发送一次 `05 08` 并关闭 socket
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
    private let writeLock = NSLock()
    private let queue = DispatchQueue(label: "polaris.niu.mirror", qos: .userInitiated)
    private var fd: Int32 = -1
    private var closed = false
    private var startedStreaming = false
    private var heartbeatWork: DispatchSourceTimer?
    private var lastReplyUptime: TimeInterval = 0
    private var readerThread: Thread?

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
        stateLock.withLock {
            closed = false
            startedStreaming = false
            lastReplyUptime = ProcessInfo.processInfo.systemUptime
        }
        emitState(.connecting)
        let host = targetIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            emitFailed("未获取到小牛仪表 IP")
            return
        }
        queue.async { [weak self] in
            self?.runConnect(host: host)
        }
    }

    func sendVideoFrame(_ accessUnit: Data, first: Bool) {
        guard !isClosed, !accessUnit.isEmpty else { return }
        let timestamp: UInt64 = {
            switch profile.framingMode {
            case .countdown: return 0
            case .timestampCountdown: return UInt64(Date().timeIntervalSince1970)
            case .timestampOffset: return UInt64(Date().timeIntervalSince1970 * 1000)
            }
        }()
        let packets = NiuMirrorProtocol.videoPackets(
            accessUnit: accessUnit,
            mode: profile.framingMode,
            useCRC16: profile.useCRC16,
            timestamp: timestamp
        )
        guard !packets.isEmpty else { return }

        let delaySec = Double(max(0, profile.fragmentDelayMs)) / 1000.0
        writeLock.lock()
        defer { writeLock.unlock() }
        let currentFD = stateLock.withLock { closed ? -1 : fd }
        guard currentFD >= 0 else { return }
        do {
            for packet in packets {
                guard !isClosed else { return }
                try BSDSocket.write(fd: currentFD, data: packet)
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
                    log("小牛仪表首帧已写入（\(accessUnit.count) B，\(packets.count) 分片，\(profile.framingMode.title)）")
                    emitState(.streaming)
                }
            }
        } catch {
            log("小牛视频写入失败：\(error.localizedDescription)")
            failAndClose("写入中断")
        }
    }

    func stop(sendPeerStop: Bool = true) {
        let sockToClose: Int32 = stateLock.withLock {
            if closed { return -1 }
            closed = true
            let current = fd
            fd = -1
            return current
        }
        heartbeatWork?.cancel()
        heartbeatWork = nil
        guard sockToClose >= 0 else { return }

        if sendPeerStop {
            writeLock.lock()
            _ = try? BSDSocket.write(fd: sockToClose, data: NiuMirrorProtocol.stopFrame)
            writeLock.unlock()
        }
        #if canImport(Darwin)
        Darwin.shutdown(sockToClose, SHUT_RDWR)
        Darwin.close(sockToClose)
        #endif
        emitState(.closed)
    }

    // MARK: - 内部连接与回包读取

    private func runConnect(host: String) {
        do {
            log("连接小牛仪表 \(host):\(NiuMirrorProtocol.port)（\(profile.name)，\(profile.framingMode.title)）")
            let socketFD = try BSDSocket.connect(host: host, port: NiuMirrorProtocol.port, timeout: 4.0)
            guard !isClosed else {
                #if canImport(Darwin)
                Darwin.close(socketFD)
                #endif
                return
            }
            // 读超时设为 8s 便于握手等待与后台心跳检测
            #if canImport(Darwin)
            var rcv = timeval(tv_sec: 8, tv_usec: 0)
            setsockopt(socketFD, SOL_SOCKET, SO_RCVTIMEO, &rcv, socklen_t(MemoryLayout<timeval>.size))
            var snd = timeval(tv_sec: 2, tv_usec: 0)
            setsockopt(socketFD, SOL_SOCKET, SO_SNDTIMEO, &snd, socklen_t(MemoryLayout<timeval>.size))
            var noSigPipe: Int32 = 1
            setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            #endif

            stateLock.withLock { fd = socketFD }

            try writeControl(socketFD, NiuMirrorProtocol.handshakeFrame)
            Thread.sleep(forTimeInterval: 0.35)
            guard !isClosed else { return }
            try writeControl(socketFD, NiuMirrorProtocol.startFrame)

            if profile.startupPolicy == .strict {
                log("等待小牛仪表 06/07 启动确认…")
                let deadline = ProcessInfo.processInfo.systemUptime + 8.0
                var acked = false
                while !isClosed && ProcessInfo.processInfo.systemUptime < deadline {
                    if let reply = try readOneReply(fd: socketFD) {
                        stateLock.withLock { lastReplyUptime = ProcessInfo.processInfo.systemUptime }
                        if reply.isStartSuccess {
                            acked = true
                            break
                        }
                    }
                }
                guard acked else {
                    if !isClosed { failAndClose("未收到小牛仪表启动确认（06/07）") }
                    return
                }
                log("小牛仪表启动确认通过（06/07）")
            } else {
                log("小牛仪表兼容启动已发 05/09 → 05/07，开始准备推流")
            }

            guard !isClosed else { return }
            startReader(socketFD)
            startHeartbeat(socketFD)
            emitState(.ready)
        } catch {
            if !isClosed {
                failAndClose(error.localizedDescription)
            }
        }
    }

    private func writeControl(_ socketFD: Int32, _ data: Data) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        try BSDSocket.write(fd: socketFD, data: data)
    }

    private func startHeartbeat(_ socketFD: Int32) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2.0, repeating: 2.0)
        timer.setEventHandler { [weak self] in
            guard let self, !self.isClosed else { return }
            let elapsed = ProcessInfo.processInfo.systemUptime - self.stateLock.withLock { self.lastReplyUptime }
            if elapsed > 30.0 {
                self.log("小牛仪表心跳超时（>30s 无有效回包）")
                self.failAndClose("心跳超时")
                return
            }
            do {
                try self.writeControl(socketFD, NiuMirrorProtocol.handshakeFrame)
            } catch {
                if !self.isClosed {
                    self.failAndClose("心跳发送失败")
                }
            }
        }
        heartbeatWork = timer
        timer.resume()
    }

    private func startReader(_ socketFD: Int32) {
        let thread = Thread { [weak self] in
            while let self, !self.isClosed {
                do {
                    if let reply = try self.readOneReply(fd: socketFD) {
                        self.stateLock.withLock { self.lastReplyUptime = ProcessInfo.processInfo.systemUptime }
                        if case .stopAck = reply {
                            self.log("收到小牛仪表结束确认（06/08）")
                            break
                        }
                    }
                } catch {
                    if !self.isClosed {
                        // SO_RCVTIMEO 到期仅表示该周期暂无回包，由心跳超时兜底判定断链
                        #if canImport(Darwin)
                        if errno == EAGAIN || errno == EWOULDBLOCK { continue }
                        #endif
                        self.failAndClose("仪表连接已断开")
                    }
                    break
                }
            }
        }
        thread.name = "Polaris.NiuMirrorReader"
        thread.start()
        readerThread = thread
    }

    private func readOneReply(fd: Int32) throws -> NiuMirrorProtocol.Reply? {
        #if canImport(Darwin)
        var prev: UInt8 = 0
        var scanned = 0
        while scanned < 8192 {
            var byte: UInt8 = 0
            let got = Darwin.recv(fd, &byte, 1, 0)
            if got <= 0 {
                throw MotorcycleProtocolError.socket("recv errno=\(errno)")
            }
            if prev == 0x5A && byte == 0xA5 {
                let lenBytes = try BSDSocket.read(fd: fd, count: 2, timeout: 2.0)
                let header = Data([0x5A, 0xA5]) + lenBytes
                let length = (Int(lenBytes[0]) << 8) | Int(lenBytes[1])
                guard length >= 3, length <= NiuMirrorProtocol.maxReplyLength else { return nil }
                let payload = try BSDSocket.read(fd: fd, count: length, timeout: 2.0)
                return NiuMirrorProtocol.parseReply(header: header, payload: payload)
            }
            prev = byte
            scanned += 1
        }
        return nil
        #else
        return nil
        #endif
    }

    private func failAndClose(_ reason: String) {
        let shouldNotify = stateLock.withLock { () -> Bool in
            if closed { return false }
            closed = true
            let current = fd
            fd = -1
            #if canImport(Darwin)
            if current >= 0 {
                Darwin.shutdown(current, SHUT_RDWR)
                Darwin.close(current)
            }
            #endif
            return true
        }
        heartbeatWork?.cancel()
        heartbeatWork = nil
        if shouldNotify {
            emitFailed(reason)
        }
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
