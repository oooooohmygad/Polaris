import Foundation

/// 陆行计量模块（EM2APP / EM02 广播）：标准 Modbus FC03 直读，免认证免服务器。
/// 一次一条请求在途：1s 节拍，每拍顺序读完 4 个寄存器块（每块等应答，单块 0.8s 超时跳过），
/// Modbus 从机一次只处理一条请求，不能四块并发连发。
/// 显示原则（用户指令）：陆行没有的数据（SOH / 运行时间 / MOS 开关 / 均衡 / 告警）
/// 一律不显示，不摆 "--" 占位。
@MainActor
final class LuXingMeterStore: ObservableObject {
    static let shared = LuXingMeterStore()

    @Published private(set) var snapshot: MeterSnapshot?
    @Published private(set) var lastError: String?
    @Published private(set) var isPolling = false
    @Published private(set) var logs: [String] = []

    private weak var ble: DeviceBLEManager?
    private let pollLoop = DevicePollLoop()
    private var rxBuffer: [UInt8] = []

    /// 当前在途块期望的应答数据字节数（nil = 没有在途请求）
    private var pending: Int?

    /// 中继板 / 循环次数缓存（15 秒内有效，过期对外直接返回 nil = 不显示）
    private var relayCache: LuXingMeterProtocol.RelayInfo?
    private var relayAt: TimeInterval = -.infinity
    private var cyclesCache: Int?
    private var cyclesAt: TimeInterval = -.infinity

    var relay: LuXingMeterProtocol.RelayInfo? {
        Date().timeIntervalSinceReferenceDate - relayAt <= 15 ? relayCache : nil
    }
    var cycles: Int? {
        Date().timeIntervalSinceReferenceDate - cyclesAt <= 15 ? cyclesCache : nil
    }

    func attach(_ ble: DeviceBLEManager) {
        self.ble = ble
        rxBuffer = []
        appendLog("陆行计量协议就绪（EM2APP · FC03 直读免认证）")
        ble.registerDataHandler("luXingMeter", kind: .meterLuXing) { [weak self] data in
            Task { @MainActor in self?.feed(data) }
        }
    }

    func deactivate() {
        ble?.unregisterDataHandler("luXingMeter")
        stopPolling()
    }

    func startPolling() {
        isPolling = true
        // 统一轮询节拍 1.0s（2026-12-24）：同一拍内顺序读完 4 块，实时数据每拍刷新
        pollLoop.start(interval: { 1.0 }, tick: { [weak self] in
            await self?.pollOnce()
        })
    }

    func stopPolling() {
        pollLoop.stop()
        isPolling = false
    }

    func clearCache() {
        snapshot = nil
        lastError = nil
        logs = []
        rxBuffer = []
        relayCache = nil
        relayAt = -.infinity
        cyclesCache = nil
        cyclesAt = -.infinity
    }

    private func pollOnce() async {
        guard let ble, ble.isConnected(.meterLuXing) else { return }
        // 一拍内按顺序读完 4 块：每块发出后等它的应答再发下一块。
        // 不能四块一起连发——Modbus 从机单请求串行处理，一次只应答一条（同速牛 b475 实锤）。
        let cycleStart = Date().timeIntervalSinceReferenceDate
        let cycleDeadline = cycleStart + 1.2
        for block in LuXingMeterProtocol.blocks {
            guard isPolling, !Task.isCancelled, ble.isConnected(.meterLuXing) else { return }
            guard Date().timeIntervalSinceReferenceDate < cycleDeadline else { return }
            rxBuffer = []
            pending = block.bytes
            do {
                try await ble.write(LuXingMeterProtocol.readFrame(address: block.address, registers: block.registers),
                                    kind: .meterLuXing)
            } catch {
                pending = nil
                lastError = error.localizedDescription
                appendLog("发送失败：\(error.localizedDescription)")
                return
            }
            // 等应答：正常几十 ms 回来；单块最多等 0.8s，整拍最多 1.2s
            let deadline = min(Date().timeIntervalSinceReferenceDate + 0.8, cycleDeadline)
            while pending != nil, !Task.isCancelled, isPolling,
                  Date().timeIntervalSinceReferenceDate < deadline {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            if pending != nil {
                pending = nil
                rxBuffer = []
                lastError = "陆行读取超时（\(block.bytes) 字节块无应答），已跳过"
            }
        }
    }

    private func feed(_ data: Data) {
        rxBuffer += [UInt8](data)
        if rxBuffer.count > 4096 { rxBuffer.removeFirst(rxBuffer.count - 4096) }
        let now = Date().timeIntervalSinceReferenceDate
        for frame in LuXingMeterProtocol.extractFrames(from: &rxBuffer) {
            // 只处理在途请求的应答：上一块超时后迟到的旧应答直接丢弃（对齐参考实现 pending 语义）
            guard let expected = pending else { continue }
            if frame.exception {
                complete()
                lastError = "陆行读取异常（码 \(frame.data.first ?? 0)）"
                appendLog(lastError!)
                continue
            }
            guard frame.data.count == expected else { continue }
            handleBlock(frame.data, now: now)
        }
    }

    private func handleBlock(_ d: [UInt8], now: TimeInterval) {
        complete()
        switch d.count {
        case 178:
            // 设备信息块：只用于确认通信，不解码（参考实现同款）
            lastError = nil
        case 90:
            if let info = LuXingMeterProtocol.decodeRelay(d) {
                relayCache = info
                relayAt = now
            }
            lastError = nil
        case 96:
            cyclesCache = LuXingMeterProtocol.decodeCycles(d)
            cyclesAt = now
            lastError = nil
        case 108:
            guard let rt = LuXingMeterProtocol.decodeRealtime(d) else {
                lastError = "陆行 EM02 实时布局不兼容，已丢弃本帧"
                appendLog(lastError!)
                return
            }
            lastError = nil
            publish(rt)
        default:
            break
        }
    }

    /// 收到有效帧：结束在途状态；超时类的临时报错随之清除
    private func complete() {
        pending = nil
        if let text = lastError, text.hasPrefix("陆行读取超时") { lastError = nil }
    }

    private func publish(_ rt: LuXingMeterProtocol.Realtime) {
        let current = rt.current ?? 0
        // 陆行原厂符号：正=充电，负=放电
        let status: String
        if current > 0.3 { status = "充电中" }
        else if current < -0.3 { status = "放电中" }
        else { status = "待机" }
        var extras: [(String, String)] = [
            ("协议", "陆行 EM2APP / EM02 · FC03 · CRC16"),
            ("剩余容量口径", "计算值：SOC × 额定容量，非直接测量"),
        ]
        if let cycles { extras.append(("循环次数", "\(cycles)")) }
        if let relay {
            extras.append(("中继绑定", relay.bound ? "已绑定" : "未绑定"))
            extras.append(("中继连接", relay.connected ? "已连接" : "未连接"))
            extras.append(("中继品牌", relay.vendor))
            if !relay.name.isEmpty { extras.append(("中继名称", relay.name)) }
            if !relay.mac.isEmpty { extras.append(("中继 MAC", relay.mac)) }
        }
        snapshot = MeterSnapshot(
            id: "luxing",
            source: .luxing,
            soc: rt.soc,
            totalVoltage: rt.voltage,
            current: current,
            power: rt.power,
            temperature: rt.mosTemperature ?? rt.temperatures.first,
            cellCount: rt.cellVoltages.isEmpty ? nil : rt.cellVoltages.count,
            remainCapacity: rt.remaining,
            remainMileage: nil,
            statusText: status,
            updatedAt: Date(),
            voltageDiff: rt.voltageDiff,
            highestCell: rt.highestCell,
            lowestCell: rt.lowestCell
        )
        appendLog("实时：\(status) \(String(format: "%.2f V", rt.voltage ?? 0)) \(String(format: "%.2f A", current)) SOC \(Int(rt.soc ?? 0))%")
    }

    private func appendLog(_ text: String) {
        guard DebugModeStore.isLoggingEnabled else { return }
        logs.append("\(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)) \(text)")
        if logs.count > 40 { logs.removeFirst(logs.count - 40) }
    }
}
