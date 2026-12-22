import Foundation
import Network

/// 极核记录仪 RTSP 拉流客户端（Novatek 方案：rtsp://192.168.1.254，裸地址无路径）。
/// 走 RTP/AVP/TCP interleaved 通道，H.264 载荷去包化成 Annex-B 访问单元回调上层。
/// 回调全部在内部串行队列触发，上层自行桥主线程。
///
/// 2026-12-21 流畅度优化：入站解析改 [UInt8] 缓冲 + 索引游标（原来每包反复
/// [UInt8](prefix)/Data 切片拷贝）；NWConnection 回调本来就在 queue 上，
/// 去掉回调里多余的 queue.async 二次跳转，收包调度延迟减半。
final class DashcamRTSPClient {

    var onParameterSets: ((_ sps: Data, _ pps: Data) -> Void)?
    var onAccessUnit: ((_ annexB: Data) -> Void)?
    var onLog: ((_ text: String) -> Void)?
    var onError: ((_ text: String) -> Void)?

    private let host: String
    private let queue = DispatchQueue(label: "dashcam.rtsp")
    private var connection: NWConnection?
    private var cseq = 0
    private var session = ""
    /// 请求-响应状态机：OPTIONS → DESCRIBE → SETUP → PLAY → 收流
    private enum Stage { case idle, options, describe, setup, play, streaming }
    private var stage: Stage = .idle
    private(set) var isRunning = false
    /// 诊断：连接是否已 ready、最近一次收到字节的时间（看门狗用）
    private var isReady = false
    private var lastActivityAt = Date()
    // 入站原始字节缓冲（[UInt8] + 游标，避免 Data 切片反复拷贝）
    private var rx: [UInt8] = []
    private var rxPos = 0
    // RTP 去包化
    private var nalBuffer: [Data] = []
    private var fuBuffer: Data?
    private var fuType: UInt8 = 0
    private static let startCode: [UInt8] = [0, 0, 0, 1]

    init(host: String) { self.host = host }

    func start() {
        queue.async { self.startLocked() }
    }

    func stop() {
        queue.async { self.stopLocked(reason: nil) }
    }

    // MARK: - 内部（均在 queue 上执行）

    private func log(_ text: String) {
        onLog?(text)
    }

    private func startLocked() {
        guard !isRunning else { return }
        isRunning = true
        isReady = false
        lastActivityAt = Date()
        rx.removeAll(keepingCapacity: true)
        rxPos = 0
        stage = .idle
        cseq = 0
        session = ""
        nalBuffer = []
        fuBuffer = nil
        let connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: 554,
            using: .tcp)
        self.connection = connection
        // 回调在 connection.start(queue: queue) 指定的串行队列上触发，直接操作状态即可
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.isReady = true
                self.lastActivityAt = Date()
                self.log("RTSP 已连上 \(self.host):554")
                self.sendRequestLocked("OPTIONS")
                self.receiveLoop()
            case .waiting(let error):
                // 无线网络弱或路由未就绪时会长时间停在 waiting，之前这里静默无日志
                if self.isRunning {
                    self.log("RTSP 连接等待中（8s 未 ready 将判超时）：\(error)")
                }
            case .failed(let error):
                if self.isRunning {
                    self.onError?("RTSP 连接失败：\(error.localizedDescription)")
                }
                self.stopLocked(reason: nil)
            default:
                break
            }
        }
        connection.start(queue: queue)
        scheduleWatchdogsLocked()
    }

    /// 两个看门狗：连接 8s 未 ready；ready 后由循环巡检盯「12s 无任何字节」
    /// （设备被切到别的模式/流被固件掐断时往往无字节也无报错，之前只巡检一次会永远挂着）。
    private func scheduleWatchdogsLocked() {
        queue.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.isRunning, !self.isReady else { return }
            self.onError?("RTSP 连接超时：8s 未连上 \(self.host):554（设备没开直播流或 554 端口不通）")
            self.stopLocked(reason: nil)
        }
        scheduleIdleWatchdogLocked()
    }

    /// 收流空闲看门狗：每 10s 巡检一次，跑着就续期，断流即报错退出（上层可重试）
    private func scheduleIdleWatchdogLocked() {
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.isRunning, self.isReady else { return }
            let idle = Date().timeIntervalSince(self.lastActivityAt)
            if idle > 12 {
                self.onError?("RTSP 无响应：\(Int(idle))s 未收到任何字节（直播流被切走或设备假死）")
                self.stopLocked(reason: nil)
            } else {
                self.scheduleIdleWatchdogLocked()
            }
        }
    }

    private func stopLocked(reason: String?) {
        guard isRunning else { return }
        isRunning = false
        stage = .idle
        connection?.cancel()
        connection = nil
        rx.removeAll(keepingCapacity: true)
        rxPos = 0
        nalBuffer = []
        fuBuffer = nil
        if let reason { log("RTSP 停止：\(reason)") }
    }

    private func sendRequestLocked(_ method: String) {
        guard let connection, isRunning else { return }
        cseq += 1
        var text = "\(method) rtsp://\(host) RTSP/1.0\r\nCSeq: \(cseq)\r\n"
        switch method {
        case "OPTIONS":
            break
        case "DESCRIBE":
            text += "Accept: application/sdp\r\n"
        case "SETUP":
            text += "Transport: RTP/AVP/TCP;interleaved=0-1\r\n"
            if !session.isEmpty { text += "Session: \(session)\r\n" }
        case "PLAY":
            text += "Session: \(session)\r\n"
        default:
            break
        }
        text += "User-Agent: JiheDrive\r\n\r\n"
        // OPTIONS 阶段先置位：响应到达时 handleResponse 才能按状态机推进
        if method == "OPTIONS" { stage = .options }
        connection.send(content: text.data(using: .utf8),
                        completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if let error {
                if self.isRunning {
                    self.onError?("RTSP \(method) 发送失败：\(error)")
                }
                self.stopLocked(reason: nil)
            } else {
                self.log("→ \(method)")
            }
        })
    }

    private func receiveLoop() {
        guard let connection, isRunning else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] content, _, isComplete, error in
            guard let self else { return }
            guard self.isRunning else { return }
            if let error {
                self.onError?("RTSP 读取失败：\(error)")
                self.stopLocked(reason: nil)
                return
            }
            if isComplete {
                self.onError?("RTSP 连接被设备关闭")
                self.stopLocked(reason: nil)
                return
            }
            if let content, !content.isEmpty {
                self.lastActivityAt = Date()
                // 整块字节一次 append 进缓冲（Data 即 UInt8 序列），解析按索引原地切片
                self.rx.append(contentsOf: content)
                self.parseInboundLocked()
            }
            self.receiveLoop()
        }
    }

    /// 解析入站缓冲：RTSP 响应文本（"RTSP/" 开头）与 $ 通道头 RTP 包混排
    private func parseInboundLocked() {
        let total = rx.count
        while rxPos < total {
            let remaining = total - rxPos
            if remaining >= 4,
               rx[rxPos] == 0x52, rx[rxPos + 1] == 0x54, rx[rxPos + 2] == 0x53, rx[rxPos + 3] == 0x50 {
                // "RTSP" 开头：完整响应文本（\r\n\r\n 结尾）
                guard let next = findResponseEndLocked() else { break }
                let response = String(decoding: rx[rxPos..<next], as: UTF8.self)
                rxPos = next
                handleResponse(response)
                continue
            }
            if rx[rxPos] == 0x24 {
                // $ 通道字节 + 1 字节通道 + 2 字节长度
                guard remaining >= 4 else { break }
                let length = (Int(rx[rxPos + 2]) << 8) | Int(rx[rxPos + 3])
                guard remaining >= 4 + length else { break }
                handleRTPLocked(start: rxPos + 4, end: rxPos + 4 + length)
                rxPos += 4 + length
                continue
            }
            // 未知数据（理论不应出现）：丢一个字节防卡死
            rxPos += 1
        }
        // 消费完回收；剩半包移到头部（数据量小，O(n) 可接受）
        if rxPos >= rx.count {
            rx.removeAll(keepingCapacity: true)
            rxPos = 0
        } else if rxPos > 8192 {
            rx.removeFirst(rxPos)
            rxPos = 0
        }
    }

    /// 找一段完整 RTSP 响应文本（\r\n\r\n 结尾），返回结尾后绝对下标
    private func findResponseEndLocked() -> Int? {
        let limit = rx.count - 4
        guard limit >= rxPos else { return nil }
        var i = rxPos
        while i <= limit {
            if rx[i] == 0x0D, rx[i + 1] == 0x0A, rx[i + 2] == 0x0D, rx[i + 3] == 0x0A {
                return i + 4
            }
            i += 1
        }
        return nil
    }

    private func handleResponse(_ text: String) {
        let lines = text.components(separatedBy: "\r\n")
        let statusLine = lines.first ?? ""
        guard statusLine.contains("200") else {
            log("← \(statusLine)")
            if stage == .describe || stage == .setup || stage == .play {
                onError?("设备拒绝 RTSP \(stage)（\(statusLine)）")
                stopLocked(reason: nil)
            }
            return
        }
        switch stage {
        case .options:
            stage = .describe
            sendRequestLocked("DESCRIBE")
        case .describe:
            // SDP：sprop-parameter-sets 解出 SPS/PPS（base64）
            for line in lines where line.contains("sprop-parameter-sets:") {
                let payload = line.components(separatedBy: "sprop-parameter-sets:").last ?? ""
                let parts = payload.trimmingCharacters(in: .whitespaces)
                    .components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count >= 2,
                   let sps = Data(base64Encoded: parts[0]),
                   let pps = Data(base64Encoded: parts[1]) {
                    onParameterSets?(sps, pps)
                    log("SDP 参数集就绪 SPS=\(sps.count)B PPS=\(pps.count)B")
                }
            }
            stage = .setup
            sendRequestLocked("SETUP")
        case .setup:
            for line in lines where line.lowercased().hasPrefix("session:") {
                session = line.components(separatedBy: ":").last?
                    .trimmingCharacters(in: .whitespaces) ?? ""
                if let semi = session.firstIndex(of: ";") {
                    session = String(session[..<semi])
                }
            }
            stage = .play
            sendRequestLocked("PLAY")
        case .play:
            stage = .streaming
            log("收流开始")
        default:
            break
        }
    }

    // MARK: - RTP / H.264 去包化（全程在 rx 上按索引取，只对 NAL 自身做一次 Data 拷贝）

    private func handleRTPLocked(start: Int, end: Int) {
        let length = end - start
        guard length > 12 else { return }
        let b0 = rx[start]
        guard (b0 >> 6) == 2 else { return }
        let marker = (rx[start + 1] & 0x80) != 0
        let csrcCount = Int(b0 & 0x0F)
        var offset = 12 + csrcCount * 4
        if (b0 & 0x10) != 0 {
            guard length >= offset + 4 else { return }
            let extLength = (Int(rx[start + offset + 2]) << 8) | Int(rx[start + offset + 3])
            offset += 4 + extLength * 4
        }
        guard offset < length else { return }
        depacketizeLocked(start: start + offset, end: end, marker: marker)
    }

    /// RFC 3984：STAP-A(24) / FU-A(28) / 单 NAL；RTP marker 位 = 帧结束
    private func depacketizeLocked(start: Int, end: Int, marker: Bool) {
        guard start < end else { return }
        let first = rx[start]
        let nalType = first & 0x1F
        switch nalType {
        case 24:
            // STAP-A：多个 [2 字节长度][NAL]
            var i = start + 1
            while i + 2 <= end {
                let size = (Int(rx[i]) << 8) | Int(rx[i + 1])
                i += 2
                guard i + size <= end else { break }
                nalBuffer.append(Data(rx[i..<i + size]))
                i += size
            }
            if marker { flushAccessUnit() }
        case 28:
            // FU-A：分片 NAL
            guard end - start > 2 else { return }
            let fuIndicator = rx[start]
            let fuHeader = rx[start + 1]
            let startBit = (fuHeader & 0x80) != 0
            let endBit = (fuHeader & 0x40) != 0
            let realType = fuHeader & 0x1F
            if startBit {
                fuType = realType
                // 重组 NAL 头：F/NRI 来自 FU indicator，类型来自 FU header
                fuBuffer = Data([(fuIndicator & 0xE0) | realType])
            }
            fuBuffer?.append(contentsOf: rx[(start + 2)..<end])
            if endBit, let nal = fuBuffer {
                nalBuffer.append(nal)
                fuBuffer = nil
            }
            if marker { flushAccessUnit() }
        case 1...23:
            nalBuffer.append(Data(rx[start..<end]))
            if marker { flushAccessUnit() }
        default:
            break
        }
    }

    private func flushAccessUnit() {
        guard !nalBuffer.isEmpty else { return }
        var annexB = Data(capacity: nalBuffer.reduce(0) { $0 + $1.count + 4 })
        for nal in nalBuffer {
            annexB.append(contentsOf: Self.startCode)
            annexB.append(nal)
        }
        nalBuffer.removeAll(keepingCapacity: true)
        fuBuffer = nil
        onAccessUnit?(annexB)
    }
}
