import Foundation

@MainActor
final class BMSStore: ObservableObject {
    /// 设备页与 CarPlay 叠画共用同一实例，避免双 handler / 双轮询。
    static let shared = BMSStore()

    @Published private(set) var realtime: BMSRealtime?
    /// 嘉佰达运行履历（0x07/0x08 采集，单轮最多 20 条）
    @Published private(set) var jbdHistory: [JbdHistoryRecord] = []
    @Published private(set) var jbdHistoryTotal: Int?
    @Published private(set) var brand: BMSBrand = .ant
    @Published private(set) var channel: BMSChannel = .ffe1
    @Published private(set) var channelStatus = "尚未检测"
    /// 通道诊断进行中（自动或手动），UI 用它禁用按钮
    @Published private(set) var isDiagnosing = false
    @Published private(set) var lastAck = ""
    @Published private(set) var isPolling = false
    @Published private(set) var logs: [String] = []
    /// 轮询间隔（秒），「我的 → 保护板设置 / 详情页设置」可改，持久化
    @Published var pollInterval: TimeInterval = devicePollInterval(
        key: "device.bms.pollInterval", default: 1.0
    ) {
        didSet {
            let next = setDevicePollInterval(pollInterval, key: "device.bms.pollInterval")
            if next != pollInterval { pollInterval = next }
        }
    }
    /// 读取长度：诊断帧默认 0xF5（245 字节）；帧调试四项均持久化（重装/重启不丢）
    @Published var readLength: UInt8 = {
        let stored = UserDefaults.standard.integer(forKey: "device.bms.readLength")
        return stored != 0 ? UInt8(clamping: stored) : 0xF5
    }() {
        didSet { UserDefaults.standard.set(UInt(readLength), forKey: "device.bms.readLength") }
    }
    @Published var customFuncHex = UserDefaults.standard.string(forKey: "device.bms.customFunc") ?? "01" {
        didSet { UserDefaults.standard.set(customFuncHex, forKey: "device.bms.customFunc") }
    }
    @Published var customAddressHex = UserDefaults.standard.string(forKey: "device.bms.customAddress") ?? "0000" {
        didSet { UserDefaults.standard.set(customAddressHex, forKey: "device.bms.customAddress") }
    }
    @Published var customDataHex = UserDefaults.standard.string(forKey: "device.bms.customData") ?? "" {
        didSet { UserDefaults.standard.set(customDataHex, forKey: "device.bms.customData") }
    }

    private let antDecoder = BMSFrameDecoder()
    private let yanyang = YanyangProtocol()
    private let jikong = JikongProtocol()
    private let jbd = JbdProtocol()
    private let daly = DalyProtocol()
    private weak var ble: DeviceBLEManager?
    private let pollLoop = DevicePollLoop()
    private var realtimeTick = 0
    /// 投屏保活：CarPlay 叠画依赖持续轮询的数据；置位期间 stopPolling 不真正停
    @Published private(set) var castKeepAlive = false
    /// 设备列表 / 保护板详情自己开过轮询。投屏结束只停「仅为投屏拉起」的那次。
    private var interfaceHold = false
    /// 原始通知日志节流：每条 BLE 通知都 appendLog 会把 @Published logs 打成高频变更，
    /// 投屏时 MirrorView/DeviceTabView 会跟着整页重算，主线程被拖死 → 画面卡顿掉帧。
    /// 改成每 5 秒一条摘要（带计数与最近一帧样本），排查「有回包但解析不出」依旧够用。
    private var notifyCount = 0
    private var lastNotifyLogAt = Date.distantPast
    /// 最近一条通知到达时刻：区分「链路活着但解码不出帧」与「链路真静默」。
    /// 前者轮换通道纯属帮倒忙（通道明明在推数据），只该查解码层。
    private var lastNotifyAt = Date.distantPast
    /// 实时帧发布节流：设备可能不管轮询间隔地连续推 0x11。realtime 是 @Published，
    /// 每帧发布都会让投屏页/设备页整棵树重算，投屏期间必须压到 ~3Hz。
    private var lastRealtimeAt = Date.distantPast
    /// 节流窗口内挂起的最新快照 + 到点补发任务
    private var pendingRealtime: BMSRealtime?
    private var realtimeFlushTask: Task<Void, Never>?
    /// 蚂蚁通道自动诊断任务：轮询启动后短时间内无 0x11 实时帧 → 自动轮换 GATT 通道
    private var autoDiagTask: Task<Void, Never>?
    private var lastAutoDiagAt = Date.distantPast
    /// ANT 通讯地址探测：非 nil 表示正在等 0x12/0x02C2 应答
    private var pendingAddressProbe: UInt16?
    /// ANT 通信地址寄存器（func 02 读 / 0x12 应答），默认值 0xA1
    private static let antComAddressRegister: UInt16 = 0x02C2

    func attach(_ ble: DeviceBLEManager) {
        self.ble = ble
        channel = ble.bmsChannel
        // 按已连接设备名判定品牌
        if let name = ble.connectedDevice(for: .bms)?.name,
           let detected = BMSBrand.detect(name: name) {
            brand = detected
        } else if let stored = ble.connectedDevice(for: .bms)?.bmsBrand {
            brand = stored
        } else {
            brand = .ant
        }
        yanyang.reset()
        jikong.reset()
        jbd.reset()
        daly.reset()
        jbdHistory = []
        jbdHistoryTotal = nil
        appendLog("保护板协议：\(brand.title)")
        ble.registerDataHandler("bms") { [weak self] data in
            Task { @MainActor in self?.feed(data) }
        }
    }

    func deactivate() {
        // 详情页退出会走这里。投屏叠画还要这份通知和轮询，拆掉后仪表上的
        // BMS 就停在退出那一帧，只能再点进保护板页才会重新挂上。
        guard !castKeepAlive else { return }
        ble?.unregisterDataHandler("bms")
        pollLoop.stop()
        autoDiagTask?.cancel()
        autoDiagTask = nil
        isPolling = false
    }

    func startPolling() {
        interfaceHold = true
        beginLoop()
    }

    func stopPolling() {
        interfaceHold = false
        // 投屏保活期间不真正停（用户切走设备页/锁屏时叠画数据不能冻结）
        guard !castKeepAlive else { return }
        endLoop()
    }

    /// CarPlay 投屏开关联动：开启时持续轮询喂叠画，关闭后交还设备页管理。
    /// 已经在轮询就接着用，不重新 start（重新 start 会取消当前这次读取）。
    func setCastKeepAlive(_ on: Bool) {
        castKeepAlive = on
        if on {
            if ble == nil { attach(DeviceBLEManager.shared) }
            beginLoop()
        } else if !interfaceHold {
            endLoop()
        }
    }

    /// 投屏保活期间的轮询间隔地板（秒）：主线程被 CarPlay 解码/编码/合成填满，
    /// 1s 一轮的 BLE 轮询只会跟 UI 抢主线程排队。叠画数据 2.5s 刷新一次够用。
    /// interval 闭包每轮循环重读，投屏开/关即时生效，不用重启循环。
    private static let castPollFloor: TimeInterval = 2.5

    private func beginLoop() {
        isPolling = true
        pollLoop.start(
            interval: { [weak self] in
                guard let self else { return 1.0 }
                return self.castKeepAlive
                    ? max(self.pollInterval, Self.castPollFloor)
                    : self.pollInterval
            },
            bootstrap: { [weak self] in
                // 彦阳：启动时先探地址 / 协议标志
                guard let self, self.brand == .yanyang else { return }
                await self.bootstrapYanyang()
            },
            tick: { [weak self] in await self?.pollOnce() }
        )
        scheduleAutoChannelDiagnosis()
    }

    private func endLoop() {
        pollLoop.stop()
        isPolling = false
        autoDiagTask?.cancel()
        autoDiagTask = nil
    }

    /// 清空缓存数据（实时帧/日志），不动用户设置（轮询间隔/通道）
    func clearCache() {
        realtime = nil
        pendingRealtime = nil
        realtimeFlushTask?.cancel()
        realtimeFlushTask = nil
        jbdHistory = []
        jbdHistoryTotal = nil
        lastAck = ""
        channelStatus = "尚未检测"
        logs = []
        realtimeTick = 0
        notifyCount = 0
        lastNotifyLogAt = Date.distantPast
    }

    private func bootstrapYanyang() async {
        guard let ble, ble.isConnected(.bms) else { return }
        do {
            try await ble.write(yanyang.requestSaAddress(), kind: .bms)
            try? await Task.sleep(nanoseconds: 120_000_000)
            try await ble.write(yanyang.requestProtoFlag(), kind: .bms)
            appendLog("彦阳：已发送地址/协议探测")
        } catch {
            appendLog("彦阳探测失败：\(error.localizedDescription)")
        }
    }

    private func pollOnce() async {
        guard let ble, ble.isConnected(.bms) else { return }
        switch brand {
        case .ant:
            // 通道探测帧，设备回 0x11 实时推送
            let frame = BMSProtocol.frame(funcCode: 0x01, address: 0x0000, readLength: readLength)
            do {
                try await ble.write(frame, kind: .bms)
            } catch {
                appendLog("读取失败：\(error.localizedDescription)")
            }
        case .yanyang:
            for req in yanyang.pollRequests() {
                guard !Task.isCancelled else { return }
                do {
                    try await ble.write(req, kind: .bms)
                    // 应答按长度认帧不配对请求，无需逐条等：20ms 只防个别固件吞背靠背请求。
                    // 带应答写时 await 已隔开节奏，80ms 纯浪费（每 tick 平白多烧 320ms）。
                    try? await Task.sleep(nanoseconds: 20_000_000)
                } catch {
                    appendLog("彦阳轮询失败：\(error.localizedDescription)")
                    break
                }
            }
        case .jikong:
            do {
                try await ble.write(jikong.pollRequest(), kind: .bms)
            } catch {
                appendLog("极空轮询失败：\(error.localizedDescription)")
            }
        case .jbd:
            do {
                try await ble.write(jbd.pollRequest(), kind: .bms)
            } catch {
                appendLog("嘉佰达轮询失败：\(error.localizedDescription)")
            }
        case .daly:
            do {
                try await ble.write(daly.pollRequest(), kind: .bms)
            } catch {
                appendLog("达锂轮询失败：\(error.localizedDescription)")
            }
        }
    }

    private func feed(_ data: Data) {
        // 原始通知日志：5 秒一条摘要（含计数 + 最近一帧样本），供「发送有、无回包」排查。
        // 不再逐条入库——每条都写会让 @Published logs 高频变更，投屏期间拖垮主线程。
        notifyCount += 1
        lastNotifyAt = Date()
        let now = Date()
        if now.timeIntervalSince(lastNotifyLogAt) >= 5 {
            lastNotifyLogAt = now
            // 嘉佰达诊断挂协议层拒绝计数；蚂蚁挂帧解码计数
            let stats: String
            if brand == .jbd {
                stats = jbd.rejectSummary()
                jbd.resetRejectStats()
            } else {
                stats = antDecoder.rejectSummary()
                antDecoder.resetStats()
            }
            // 全帧落日志（400 hex ≈ 200 字节，盖住 178 字节实时帧）：容量字段在帧内
            // 98-110、电池型号在 142-144，旧 prefix(64) 只够帧头，这两个字段永远抓不到
            appendLog("通知 ×\(notifyCount)，最近 \(data.count) 字节：\(data.hexString.prefix(400))\(stats)")
            // 拒绝计数随摘要清零：它是本窗口的体检指标。不清零会一直累计，
            // 日志永远挂着开连那几次拒绝（本次排障就被恒定的「尾不匹配4/CRC错8」
            // 带偏过——稳态其实一帧没拒，帧全在解析层丢的）
            notifyCount = 0
        }
        switch brand {
        case .ant:
            for frame in antDecoder.feed(data) {
                switch frame.funcCode {
                case 0x11:
                    if var parsed = BMSProtocol.parseRealtime(frame.data) {
                        parsed.brand = .ant
                        publishRealtime(parsed)
                        realtimeTick += 1
                        if channelStatus != "实时通信正常" { channelStatus = "实时通信正常" }
                    }
                case 0x12:
                    // 参数读应答：目前只接 ANT 通讯地址探测（0x02C2）
                    if frame.address == Self.antComAddressRegister, frame.data.count >= 2 {
                        pendingAddressProbe = UInt16(frame.data[0]) | (UInt16(frame.data[1]) << 8)
                    }
                case 0x61:
                    lastAck = BMSProtocol.ackMessage(frame.data)
                    appendLog("控制应答：\(lastAck)")
                default:
                    appendLog("收到功能码 0x\(String(format: "%02X", frame.funcCode))，\(frame.data.count) 字节")
                }
            }
        case .yanyang:
            if let snap = yanyang.onNotify(data) {
                publishRealtime(snap)
                realtimeTick += 1
                if channelStatus != "实时通信正常" { channelStatus = "实时通信正常" }
            }
        case .jikong:
            if let snap = jikong.onNotify(data) {
                publishRealtime(snap)
                realtimeTick += 1
                if channelStatus != "实时通信正常" { channelStatus = "实时通信正常" }
            }
        case .jbd:
            if let snap = jbd.onNotify(data) {
                publishRealtime(snap)
                realtimeTick += 1
                if channelStatus != "实时通信正常" { channelStatus = "实时通信正常" }
            }
            if jbd.historyDirty {
                jbd.historyDirty = false
                jbdHistory = jbd.history
                jbdHistoryTotal = jbd.historyTotal
            }
        case .daly:
            if let snap = daly.onNotify(data) {
                publishRealtime(snap)
                realtimeTick += 1
                if channelStatus != "实时通信正常" { channelStatus = "实时通信正常" }
            }
        }
    }

    /// 实时帧节流发布：首帧立即上屏；0.2s 窗口内的帧不丢——挂起最新一帧，
    /// 到点补发（旧版窗口内直接丢弃，轮询调快 UI 也不动）。永远只发最新快照。
    private func publishRealtime(_ snap: BMSRealtime) {
        pendingRealtime = snap
        flushPendingRealtime()
    }

    private func flushPendingRealtime() {
        guard let snap = pendingRealtime else { return }
        let now = Date()
        guard realtime == nil || now.timeIntervalSince(lastRealtimeAt) >= 0.2 else {
            if realtimeFlushTask == nil {
                realtimeFlushTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    guard let self, !Task.isCancelled else { return }
                    self.realtimeFlushTask = nil
                    self.flushPendingRealtime()
                }
            }
            return
        }
        realtimeFlushTask?.cancel()
        realtimeFlushTask = nil
        pendingRealtime = nil
        lastRealtimeAt = now
        realtime = snap
    }

    func diagnoseChannels() async {
        guard brand == .ant else {
            channelStatus = "彦阳固定 FFE1/FFE2，无需通道诊断"
            return
        }
        guard !isDiagnosing else { return }
        guard let ble, ble.isConnected(.bms) else {
            channelStatus = "请先连接设备"
            return
        }
        isDiagnosing = true
        defer { isDiagnosing = false }
        stopPolling()
        defer { startPolling() }

        for option in BMSChannel.allCases {
            channelStatus = "检测中：\(option.title)"
            do {
                try await ble.selectBMSChannel(option)
                let probe = BMSProtocol.frame(funcCode: 0x01, address: 0x0000, readLength: 0xF5)
                try await ble.write(probe, kind: .bms)
            } catch {
                appendLog("\(option.title) 探测失败：\(error.localizedDescription)")
                continue
            }
            if await waitForRealtime(seconds: 1.5) {
                channel = option
                channelStatus = "可用：\(option.title)"
                appendLog("通道诊断命中 \(option.title)")
                return
            }
            appendLog("\(option.title) 未收到实时数据")
        }
        channelStatus = "所有通道均无法通信"
        // 恢复默认通道：地址探测与后续轮询都落在 FFE1，避免停在无回应的备通道上
        do { try await ble.selectBMSChannel(.ffe1) } catch {
            appendLog("恢复默认通道失败：\(error.localizedDescription)")
        }
        await probeAntComAddress()
    }

    /// 蚂蚁固件分三组 GATT 通道（FFE1 / FFF3-FFF4 / FFF5-FFF6），官方 App 在默认通道
    /// 收不到实时帧时会自动轮换。这里对齐：轮询启动 4 秒仍无 0x11 → 自动跑一次通道诊断。
    /// 60 秒节流，避免「地址被改」这类全通道失败场景反复断订/重订。
    private func scheduleAutoChannelDiagnosis() {
        guard brand == .ant else { return }
        autoDiagTask?.cancel()
        autoDiagTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.maybeAutoDiagnoseChannel()
        }
    }

    private func maybeAutoDiagnoseChannel() async {
        guard !Task.isCancelled else { return }
        // 投屏时主线程很忙，4 秒收不到帧多半是排队不是掉线。
        // 这时去换 GATT 通道会把还活着的通知订阅读掉，叠画就卡住。
        guard !castKeepAlive else { return }
        // 已通（实时正常/诊断命中）或已判死因（通讯地址异常）都不再自动重试；
        // 地址异常的板子重试必然全失败，只留日志提示
        let isAlive = channelStatus == "实时通信正常" || channelStatus.hasPrefix("可用：")
        let isAddressDead = channelStatus.hasPrefix("通讯地址异常")
        guard !isAlive, !isAddressDead else { return }
        guard Date().timeIntervalSince(lastAutoDiagAt) >= 60 else { return }
        // 通知仍在流入 = 链路活着，无实时帧是解码层问题，轮换通道只会帮倒忙
        // （实测：蚂蚁板根本没有 FFF3-FFF6 备用服务，瞎切只会「特征不匹配」刷屏甚至掉线）
        if Date().timeIntervalSince(lastNotifyAt) < 3 {
            lastAutoDiagAt = Date()
            appendLog("4 秒无实时帧，但通道仍有数据流入（解码层问题），不轮换通道")
            return
        }
        lastAutoDiagAt = Date()
        appendLog("4 秒无实时帧且通道静默，自动轮换通道诊断")
        await diagnoseChannels()
    }

    /// 读 ANT 通信地址（func 02 @ 0x02C2，应答 0x12）。默认 0xA1；
    /// 地址被改过的板子对 0xA1 寻址一概不应答，是「连接正常但读不到数」的第二种实锤场景。
    private func probeAntComAddress() async {
        guard let ble, ble.isConnected(.bms) else { return }
        pendingAddressProbe = nil
        let frame = BMSProtocol.frame(funcCode: 0x02, address: Self.antComAddressRegister, readLength: 0x02)
        do {
            try await ble.write(frame, kind: .bms)
        } catch {
            appendLog("通讯地址探测发送失败：\(error.localizedDescription)")
            return
        }
        for _ in 0..<15 {
            if pendingAddressProbe != nil { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard let value = pendingAddressProbe else {
            appendLog("通讯地址探测无应答")
            return
        }
        let low = UInt8(value & 0xFF)
        if low != 0xA1 {
            channelStatus = String(format: "通讯地址异常（0x%02X），请在官方 App 恢复 A1", low)
        }
        appendLog(String(format: "ANT 通讯地址 = 0x%02X（默认 A1）", low))
    }

    private func waitForRealtime(seconds: Double) async -> Bool {
        let start = realtimeTick
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if realtimeTick > start { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    func sendCustomCommand() async {
        guard brand == .ant else {
            appendLog("自定义指令目前仅支持蚂蚁协议")
            return
        }
        guard let ble, ble.isConnected(.bms) else { return }
        guard let funcCode = Self.bytes(from: customFuncHex)?.first,
              let addressBytes = Self.bytes(from: customAddressHex),
              let dataBytes = Self.bytes(from: customDataHex) else {
            appendLog("十六进制格式不正确")
            return
        }
        let address: UInt16 = addressBytes.count >= 2
            ? UInt16(addressBytes[0]) | (UInt16(addressBytes[1]) << 8)
            : UInt16(addressBytes.first ?? 0)
        let frame = BMSProtocol.frame(funcCode: funcCode, address: address, data: dataBytes)
        do {
            try await ble.write(frame, kind: .bms)
            lastAck = "已发送，等待应答"
            appendLog("自定义指令：\(frame.hexString)")
        } catch {
            appendLog("发送失败：\(error.localizedDescription)")
        }
    }

    private static func bytes(from hex: String) -> [UInt8]? {
        let cleaned = hex.filter { !$0.isWhitespace }
        guard cleaned.count % 2 == 0 else { return nil }
        var result: [UInt8] = []
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            guard let value = UInt8(cleaned[index..<next], radix: 16) else { return nil }
            result.append(value)
            index = next
        }
        return result
    }

    private func appendLog(_ text: String) {
        // 调试模式关闭时直接丢弃：高频日志的字符串格式化开销平时不发生
        guard DebugModeStore.isLoggingEnabled else { return }
        logs.append(text)
        if logs.count > 60 { logs.removeFirst(logs.count - 60) }
    }
}
