import Foundation

/// 速牛灯具数据源：按传输通道组帧（标准 5A A5 / UQ / 紧凑）。
/// 仅保留通用 RGB 调试：颜色（80）/ 亮度（81）/ 模式速度（82）/ 灯效模式（85）。
/// 产品与模式库来自速调试目录（LampCatalog + LampModeLibrary），每产品不同。
@MainActor
final class LampStore: ObservableObject {
    @Published private(set) var transport: LampTransport?
    /// 产品目录识别出的产品名（如「极核AE4/5前位置灯二代」），未命中为 nil
    @Published private(set) var catalogProductName: String?
    /// 目录产品 ID（模式库按此取该产品的模式列表）
    @Published private(set) var catalogProductId: Int?
    /// 该产品的模式库列表（每产品不同）
    @Published private(set) var libraryModes: [LampLibraryMode] = []
    @Published private(set) var lastError = ""
    @Published private(set) var logs: [String] = []
    @Published var customCommandHex = ""
    // MARK: 设备回显状态（从灯具回包 TLV 解析；未上报时为 nil）
    /// 设备回报的 RGB 颜色
    @Published private(set) var deviceColor: LampRGBState?
    /// 设备回报的亮度（0–255）
    @Published private(set) var deviceBrightness: Int?
    /// 设备回报的模式速度（0–255）
    @Published private(set) var deviceSpeed: Int?
    /// 设备回报的当前灯效模式号（1–106）
    @Published private(set) var deviceMode: Int?
    /// 最近一次下发被设备确认的命令（回显"已生效"徽标用）
    @Published private(set) var lastAckedCommand: UInt8?
    /// 回显来源：nil=无 / "设备回报" / "上次下发（本地记忆）"
    @Published private(set) var echoSource: String?
    /// 灯具认证状态（FFE2 通知里的 GAUT/NAUT ASCII 推送，官方 App 同款判定）：
    /// GAUT=已被官方 App 激活/绑定（只认 SM4 加密指令，明文帧会被静默忽略）；
    /// NAUT=未认证（明文透传可用）。「连上调不了」时的首要线索。
    @Published private(set) var authStatusText: String?
    /// 指令已发出但 1.5s 内无任何设备回报的行内提示
    @Published private(set) var unconfirmedHint: String?
    private var echoCounter = 0
    private var ackWatchdog: Task<Void, Never>?

    private let decoder = LampFrameDecoder()
    private weak var ble: DeviceBLEManager?
    private var serial: UInt16 = 0
    /// 回执等待锁：上一条指令未完成前不再下发
    private var commandBusy = false

    // MARK: 就绪门控（loading）
    // 速调试同款规则（SETTLE_MS=3500）：灯具连接后 BLE 模块需要约 3.5s 握手，
    // 期间指令会被静默忽略——「连上就调=丢帧、等几秒再调=正常」的根因之一。
    /// 就绪阶段：idle=未连接 / settling=模块握手中（UI 显示 loading 并禁用调节）/ ready=可调节
    @Published private(set) var readyPhase: ReadyPhase = .idle
    /// 主灯指令成功后的镜像出口：群控模式下由页面转发同一帧给 LampGroupStore 广播
    var mirrorSink: ((Data) -> Void)?
    private var settleTask: Task<Void, Never>?

    enum ReadyPhase: Equatable {
        case idle, settling, ready
        var title: String {
            switch self {
            case .idle: return "未连接"
            case .settling: return "模块就绪中"
            case .ready: return "已就绪"
            }
        }
    }

    /// 可调节 = 已连接 + 通道已识别 + 模块握手完成
    var canControl: Bool {
        readyPhase == .ready && transport != nil && ble?.isConnected(.lamp) == true
    }

    /// 连接建立（或进页时已连接）后启动 3.5s 模块握手等待
    func armSettleIfNeeded() {
        guard ble?.isConnected(.lamp) == true else { return }
        guard readyPhase == .idle else { return }
        readyPhase = .settling
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, let self else { return }
            guard self.readyPhase == .settling else { return }
            self.readyPhase = .ready
            self.appendLog("灯具模块就绪（3.5s 握手完成），开放调节")
        }
    }

    /// 主灯断开时回落到未就绪，重连后再重新握手
    func connectionLost() {
        settleTask?.cancel()
        settleTask = nil
        readyPhase = .idle
    }

    func attach(_ ble: DeviceBLEManager) {
        self.ble = ble
        transport = ble.connectedDevice(for: .lamp)?.lampTransport ?? LampTransport.detect(name: ble.connectedDevice(for: .lamp)?.name ?? "")
        // 产品识别（速调试同款目录机制）：最长前缀匹配 → 产品名 + 产品 ID
        if let name = ble.connectedDevice(for: .lamp)?.name, let matched = LampCatalog.match(for: name) {
            catalogProductName = matched.productName
            catalogProductId = matched.productId
            libraryModes = LampModeLibrary.modes(for: matched.productId)
            appendLog("已按产品目录识别：\(matched.productName)（模式 \(libraryModes.count) 个）")
        } else {
            catalogProductName = nil
            catalogProductId = nil
            libraryModes = []
        }
        serial = 0
        commandBusy = false
        authStatusText = nil
        unconfirmedHint = nil
        echoCounter = 0
        ackWatchdog?.cancel()
        ackWatchdog = nil
        restoreEchoCache()
        ble.registerDataHandler("lamp") { [weak self] data in
            Task { @MainActor in self?.feed(data) }
        }
        // 连接期代收的认证状态推送回放：GAUT/NAUT 在订阅完成瞬间到达，
        // 那时本 handler 还没注册（DeviceBLEManager 已代收），这里补给页面
        if let push = ble.lampAuthPush(for: .lamp) {
            applyAuthPush(push, replayed: true)
        }
        if LampProtocol.frontPositionGen2IDs.contains(catalogProductId ?? -1), transport == .uq {
            appendLog("灯具通道：UQ 名，前位置灯二代改用标准帧（UQ 校验灯具不回）")
        } else {
            appendLog("灯具通道：\(transport?.title ?? "未识别")")
        }
        // 页面往返不重复握手：armSettleIfNeeded 只在 idle（首次连接）时启动 3.5s 等待
        armSettleIfNeeded()
    }

    func deactivate() {
        ble?.unregisterDataHandler("lamp")
        ackWatchdog?.cancel()
        ackWatchdog = nil
        // 不在此处回落就绪态：灯具连接仍在，页面往返不重复握手；
        // 真正断开由视图 onChange(connected) 调 connectionLost() 回落
    }

    /// 清空缓存数据（日志/错误），不动产品识别结果
    func clearCache() {
        logs = []
        lastError = ""
        commandBusy = false
        unconfirmedHint = nil
    }

    // MARK: - 组帧下发

    private func send(parent: UInt8, command: UInt8, payload: [UInt8], genericMapped: Bool = false, label: String, channel: Int? = nil) async {
        guard let ble, ble.isConnected(.lamp) else { return }
        guard let transport else {
            lastError = "未识别灯具通道，请在扫描列表手动按灯具打开"
            return
        }
        // 模块握手未完成时不下发：速调试 SETTLE_MS=3500 同款规则，
        // 就绪前指令会被灯具静默忽略（loading 门控的第二道保险）
        guard readyPhase == .ready else {
            lastError = "灯具模块就绪中，请稍候约 3.5 秒再调节"
            return
        }
        // 上一条还在等写回执时短暂等待（最长 1.2s）而不是直接拒绝——
        // 直接拒绝会让滑块/模式「有时能调有时不能调」
        if commandBusy {
            let deadline = Date().addingTimeInterval(1.2)
            while commandBusy && Date() < deadline {
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
            guard !commandBusy else {
                lastError = "设备未就绪，请稍后操作"
                return
            }
        }
        serial &+= 1
        let frame: Data
        switch transport {
        case .uq:
            // UQ：有通道时命令码置 01，载荷变 [通道, 事件命令, 数据长度, 数据…]
            let wire = genericMapped ? (LampProtocol.genericCommand(command, transport: transport) ?? command) : command
            // 极核 AE4/5 前位置灯二代广播名是 KV + NWC3154/3400/3430。
            // KVNWC 会被收成 UQ，校验跳过命令字节；这款灯认的是标准校验，UQ 帧会被丢掉、1.5s 无回报。
            if LampProtocol.frontPositionGen2IDs.contains(catalogProductId ?? -1) {
                frame = LampProtocol.frame(
                    parent: parent,
                    command: wire,
                    payload: payload,
                    serial: serial,
                    partition: channel.map { [UInt8(max(0, min(255, $0)))] }
                )
            } else {
                frame = LampProtocol.uqFrame(
                    command: wire,
                    payload: payload,
                    serial: serial,
                    channel: channel.map { [UInt8(max(0, min(255, $0)))] }
                )
            }
        case .compact:
            guard let wire = genericMapped ? LampProtocol.genericCommand(command, transport: transport) : command else {
                lastError = "该设备尚未适配此功能"
                return
            }
            frame = LampProtocol.compactFrame(command: wire, payload: payload)
        default:
            // 标准帧：通道以分区 TLV（command 01）附加在控制 TLV 之前
            let wire = genericMapped ? (LampProtocol.genericCommand(command, transport: transport) ?? command) : command
            frame = LampProtocol.frame(
                parent: parent,
                command: wire,
                payload: payload,
                serial: serial,
                partition: channel.map { [UInt8(max(0, min(255, $0)))] }
            )
        }
        commandBusy = true
        defer { commandBusy = false }
        do {
            // UQ/紧凑通道按官方实现走无响应写（速调试 WRITE_TYPE_NO_RESPONSE +
            // Flutter「固件透传模块按 writeWithoutResponse 处理」同款）；
            // 强制带响应写在只声明无响应属性的特征上会整帧失败。
            // DeviceBLEManager 自适应：特征无 writeWithoutResponse 属性时自动回退带响应。
            let useResponseWrite = !(transport == .uq || transport == .compact)
            do {
                try await ble.write(frame, kind: .lamp, useResponse: useResponseWrite)
            } catch {
                try await ble.write(frame, kind: .lamp, useResponse: useResponseWrite)
            }
            appendLog("\(label)：\(frame.hexString)")
            lastError = ""
            startAckWatchdog()
            // 群控镜像：同一帧同步给所有已就绪的群控灯
            mirrorSink?(frame)
        } catch {
            lastError = error.localizedDescription
            appendLog("发送失败：\(error.localizedDescription)")
        }
    }

    /// 指令写出去但 1.5 秒内灯没有任何回报：多半是灯不认明文帧（已认证 GAUT 状态）
    /// 或通道/帧型不匹配——给行内提示而不是静默，让「连上调不了」看得到方向
    private func startAckWatchdog() {
        ackWatchdog?.cancel()
        let baseline = echoCounter
        ackWatchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self else { return }
            guard self.echoCounter == baseline else { return }
            self.unconfirmedHint = "指令已发出，灯具无回报确认——帧已按该灯具认的校验发出，若无效看上方认证状态：GAUT=只收加密指令（用官方 App 解绑/恢复出厂可退回明文透传）"
            appendLog("指令 1.5s 无回报（可能 GAUT 加密状态或帧型不匹配）")
        }
    }

    // MARK: - 对外操作

    /// RGB 颜色（通用命令 80）
    func setColor(red: Int, green: Int, blue: Int) async {
        let payload = [UInt8(max(0, min(255, red))), UInt8(max(0, min(255, green))), UInt8(max(0, min(255, blue)))]
        await send(parent: 2, command: LampProtocol.GenericCommand.rgbColor,
                   payload: payload, genericMapped: true, label: "设置 RGB 颜色")
        recordLocalEcho(command: LampProtocol.GenericCommand.rgbColor, payload: payload)
    }

    /// 通用控制：亮度（81）/ 模式速度（82）
    func setGeneric(_ command: UInt8, value: Int) async {
        let payload = [UInt8(max(0, min(255, value)))]
        await send(parent: 2, command: command, payload: payload, genericMapped: true,
                   label: command == LampProtocol.GenericCommand.brightness ? "设置灯光亮度" : "设置模式速度")
        recordLocalEcho(command: command, payload: payload)
    }

    /// 灯效模式选择（原命令 85 → 普通协议 08 / 紧凑 93）。
    /// - Parameter channel: 行车 0 / 开机 1 / 转向 2 / 急刹 3，按分区帧下发
    func setMode(_ mode: Int, channel: Int? = nil) async {
        let payload = [UInt8(max(1, min(0x6A, mode)))]
        await send(parent: 2, command: LampProtocol.GenericCommand.mode,
                   payload: payload, genericMapped: true, label: "设置灯效模式", channel: channel)
        recordLocalEcho(command: LampProtocol.GenericCommand.mode, payload: payload)
    }

    /// 应用模式库中的一条模式（每产品独立数据）：模式号走通用命令，
    /// 分组映射到通道 TLV（开机/转向/急刹）。UQ 通道的行车组直发命令——
    /// UQ 实测分区帧（wireCommand 01）灯具不响应，而直发命令帧与
    /// 颜色/亮度同构（已验证可用），行车又是默认通道；其他通道保持分区帧。
    func applyLibraryMode(_ mode: LampLibraryMode) async {
        guard let number = mode.number, number > 0, number <= 0x6A else {
            lastError = "模式号 \(mode.no) 超出设备支持范围（1–106）"
            return
        }
        let channel = mode.channel
        let wireChannel: Int?
        if transport == .uq, channel == .driving {
            wireChannel = nil
        } else {
            wireChannel = channel?.rawValue
        }
        await setMode(number, channel: wireChannel)
    }

    /// 调试面板：按当前通道组帧发送任意 HEX 载荷
    func sendCustom(parent: UInt8, command: UInt8, payload: [UInt8]) async {
        await send(parent: parent, command: command, payload: payload, label: "自定义指令")
    }

    // MARK: - 回包处理

    private func feed(_ data: Data) {
        // GAUT/NAUT 是灯具主动推送的认证状态 ASCII（官方 App 同款判定），不是 5A A5/A1 帧，
        // 帧解析器会静默丢弃——先识别再进帧解析。「有时连上调不了」时这里直接给出原因。
        if let text = String(data: data, encoding: .ascii), text.contains("GAUT") || text.contains("NAUT") {
            applyAuthPush(text)
        }
        for frame in decoder.feed(data) {
            switch frame.kind {
            case .standard(_, let serial, let fields):
                appendLog("回包 serial=\(serial)：\(fields.map { "0x\(String(format: "%02X", $0.command))(\($0.data.count)B)" }.joined(separator: " "))")
                for field in fields { applyEcho(command: field.command, data: field.data) }
            case .compact(let command, let payload):
                appendLog("紧凑回包 0x\(String(format: "%02X", command))：\(payload.map { String(format: "%02X", $0) }.joined())")
                applyEcho(command: command, data: payload)
            }
        }
    }

    /// GAUT/NAUT 认证状态 → 状态条 + 日志。replayed=true 表示推送在连接期已由
    /// DeviceBLEManager 代收、进详情页时补放（不是此刻实时到达的）。
    private func applyAuthPush(_ text: String, replayed: Bool = false) {
        let prefix = replayed ? "连接期推送" : "灯具上报"
        if text.contains("GAUT") {
            authStatusText = "灯具已认证（GAUT）——被官方 App 激活过的灯只收加密指令，明文调节会被忽略"
            appendLog("\(prefix)：GAUT（已认证，明文指令会被静默忽略）")
        } else if text.contains("NAUT") {
            authStatusText = "灯具未认证（NAUT）——明文透传可用，正常调节"
            appendLog("\(prefix)：NAUT（未认证，透传可用）")
        }
    }

    /// 回包 TLV → 设备状态回显：颜色(02)/亮度(03)/速度(04)/模式(08 或原命令 85)
    private func applyEcho(command: UInt8, data: [UInt8]) {
        echoCounter &+= 1
        unconfirmedHint = nil
        switch command {
        case 0x02, 0x80 where data.count >= 3:
            if data.count >= 3 {
                deviceColor = LampRGBState(r: Int(data[0]), g: Int(data[1]), b: Int(data[2]))
                lastAckedCommand = command
                echoSource = "设备回报"
                persistEcho()
            }
        case 0x03, 0x81 where data.count >= 1:
            if data.count >= 1 {
                deviceBrightness = Int(data[0])
                lastAckedCommand = command
                echoSource = "设备回报"
                persistEcho()
            }
        case 0x04, 0x82 where data.count >= 1:
            if data.count >= 1 {
                deviceSpeed = Int(data[0])
                lastAckedCommand = command
                echoSource = "设备回报"
                persistEcho()
            }
        case 0x08, 0x85 where data.count >= 1:
            if data.count >= 1 {
                deviceMode = Int(data[0])
                lastAckedCommand = command
                echoSource = "设备回报"
                persistEcho()
            }
        default:
            break
        }
    }

    // MARK: - 本地回显记忆
    // 灯具协议没有已知的"读取当前设置"命令（参考实现也只有设置回包），
    // 回显按两级兜底：设备回报 > 本地记忆（上次下发值，重进详情页时恢复）。

    private struct LampEchoCache: Codable {
        /// 旧版缓存没有该字段，解码失败自动作废重写
        var hasColor: Bool
        var r: Int
        var g: Int
        var b: Int
        var brightness: Int
        var speed: Int
        var mode: Int
    }

    private var echoCacheKey: String {
        let name = ble?.connectedDevice(for: .lamp)?.name ?? "unknown"
        return "device.lamp.echo.\(name)"
    }

    /// 下发成功后乐观更新回显（设备不回包时也有值可显示）
    private func recordLocalEcho(command: UInt8, payload: [UInt8]) {
        guard lastError.isEmpty else { return }
        switch command {
        case LampProtocol.GenericCommand.rgbColor where payload.count >= 3:
            deviceColor = LampRGBState(r: Int(payload[0]), g: Int(payload[1]), b: Int(payload[2]))
        case LampProtocol.GenericCommand.brightness where payload.count >= 1:
            deviceBrightness = Int(payload[0])
        case LampProtocol.GenericCommand.modeSpeed where payload.count >= 1:
            deviceSpeed = Int(payload[0])
        case LampProtocol.GenericCommand.mode where payload.count >= 1:
            deviceMode = Int(payload[0])
        default:
            return
        }
        echoSource = "上次下发（本地记忆）"
        persistEcho()
    }

    private func persistEcho() {
        // 亮度/速度=0 是合法值（全暗/停转），不再以 >0 为门槛——
        // 只调亮度不调颜色的场景此前完全不会落档
        let cache = LampEchoCache(
            hasColor: deviceColor != nil,
            r: deviceColor?.r ?? 0,
            g: deviceColor?.g ?? 0,
            b: deviceColor?.b ?? 0,
            brightness: deviceBrightness ?? 0,
            speed: deviceSpeed ?? 0,
            mode: deviceMode ?? 0)
        if let data = try? JSONEncoder().encode(cache) {
            UserDefaults.standard.set(data, forKey: echoCacheKey)
        }
    }

    private func restoreEchoCache() {
        guard let data = UserDefaults.standard.data(forKey: echoCacheKey),
              let cache = try? JSONDecoder().decode(LampEchoCache.self, from: data) else { return }
        if cache.hasColor {
            deviceColor = LampRGBState(r: cache.r, g: cache.g, b: cache.b)
        }
        deviceBrightness = cache.brightness
        deviceSpeed = cache.speed
        if cache.mode > 0 { deviceMode = cache.mode }
        echoSource = "上次下发（本地记忆）"
        appendLog("已恢复上次灯光设置（本地记忆）")
    }

    private func appendLog(_ text: String) {
        // 调试模式关闭时直接丢弃：高频日志的字符串格式化开销平时不发生
        guard DebugModeStore.isLoggingEnabled else { return }
        logs.append(text)
        if logs.count > 60 { logs.removeFirst(logs.count - 60) }
    }
}

// MARK: - 回显数据模型

/// 灯具 RGB 回显（结构体满足 onChange 的 Equatable 约束，元组不满足）
struct LampRGBState: Equatable {
    let r: Int
    let g: Int
    let b: Int

    var hexText: String { String(format: "%02X%02X%02X", r, g, b) }
}
