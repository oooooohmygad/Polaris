import Foundation

/// 点睛仪表数据源：轮询保活 + 连接补读配置。
/// 连接后补读配置寄存器（表盘样式 4 / 电量显示 / 时间格式 / 背光 / 能耗单位 /
/// 磁控 / 轮切声音 / 续航阈值），轮询保活并回读当前样式。
@MainActor
final class DianjingStore: ObservableObject {
    /// 电池直读：串数 + 满电电压 V
    @Published private(set) var batterySeries: Int = 0
    @Published private(set) var batteryFullVoltage: Double = 0
    @Published private(set) var deviceID = ""
    @Published private(set) var rssi: Int = 0
    // MARK: 配置项（连接时补读，SET 后本地乐观更新）
    /// 当前表盘样式（A01~A04/B01~B03/C01/D01/E01）
    @Published private(set) var dialStyle = ""
    // MARK: 样式自动轮切（寄存器 7）
    /// `1`=轮切显示，`2`（或非 1）=单屏显示。
    @Published private(set) var autoStyleState: Int = 2
    /// 是否处于轮切显示
    var isAutoStyleRotating: Bool { autoStyleState == 1 }
    /// 轮切间隔（秒）；官方可选 0/3/5/10/30，0 表示不自动切
    @Published private(set) var autoStyleTime: Int = 0
    /// 参与轮切的主题 ID（A01…E01）
    @Published private(set) var autoStyleStyles: [String] = []
    /// 电量显示模式：1=电量格 2=容量 3=电压
    @Published private(set) var batteryDisplayMode: Int = 1
    /// 时间格式：1=24h 2=12h
    @Published private(set) var timeFormat: Int = 1
    /// 界面语言：1=中文 2=English（寄存器 0）
    @Published private(set) var language: Int = 1
    /// 背光：1=低 2=中 3=高
    @Published private(set) var backlight: Int = 2
    /// 能耗单位：1=Wh/km 2=Ah/km
    @Published private(set) var energyUnit: Int = 1
    @Published private(set) var magneticSwitch = false
    @Published private(set) var switchSound = false
    /// 续航里程更新阈值（1~100）
    @Published private(set) var socThreshold: Int = 0
    @Published private(set) var lastAck = ""
    @Published private(set) var isPolling = false
    @Published private(set) var logs: [String] = []
    /// 轮询间隔（秒）；默认 300ms
    @Published var pollInterval: TimeInterval = devicePollInterval(
        key: "device.dianjing.pollInterval", default: 0.3, min: 0.2, max: 5
    ) {
        didSet {
            let next = setDevicePollInterval(pollInterval, key: "device.dianjing.pollInterval", min: 0.2, max: 5)
            if next != pollInterval { pollInterval = next }
        }
    }
    private let decoder = DianjingFrameDecoder()
    private weak var ble: DeviceBLEManager?
    private let pollLoop = DevicePollLoop()
    private var didBootstrap = false
    /// 写配置进行中：忽略样式/轮切的陈旧 READ，避免勾选被轮询打回
    private var configWriteDepth = 0
    /// 乐观写下的表盘样式；SET 成功或读回一致后清除
    private var pendingDialStyle: String?
    private var dialStyleHoldUntil = Date.distantPast
    /// 乐观写下的轮切配置（寄存器 7）保持窗口；窗口内忽略陈旧 READ，SET ACK 后提前结束
    private var autoStyleHoldUntil = Date.distantPast

    func attach(_ ble: DeviceBLEManager) {
        self.ble = ble
        ble.registerDataHandler("dianjing") { [weak self] data in
            Task { @MainActor in self?.feed(data) }
        }
        appendLog("仪表协议：点睛寄存器协议（FF01/FF02）")
    }

    func deactivate() {
        ble?.unregisterDataHandler("dianjing")
        stopPolling()
    }

    func startPolling() {
        pollLoop.start(
            interval: { [weak self] in self?.pollInterval ?? 0.3 },
            bootstrap: { [weak self] in
                guard let self, !self.didBootstrap else { return }
                self.didBootstrap = true
                await self.bootstrap()
            },
            tick: { [weak self] in await self?.pollOnce() }
        )
        isPolling = true
    }

    func stopPolling() {
        pollLoop.stop()
        isPolling = false
    }

    /// 清空缓存数据（设备信息/日志），下次连接重新补读配置
    func clearCache() {
        batterySeries = 0
        batteryFullVoltage = 0
        deviceID = ""
        lastAck = ""
        logs = []
        didBootstrap = false
        pendingDialStyle = nil
        dialStyleHoldUntil = .distantPast
        autoStyleHoldUntil = .distantPast
        configWriteDepth = 0
    }

    /// 连接后补读电池/设备信息/配置
    private func bootstrap() async {
        guard let ble, ble.isConnected(.dianjingMeter) else { return }
        let targets: [UInt8] = [
            DianjingRegister.batteryDirect,
            DianjingRegister.deviceID,
            DianjingRegister.dialStyle,
            DianjingRegister.autoStyleSwitch,
            DianjingRegister.batteryDisplayMode,
            DianjingRegister.timeFormat,
            DianjingRegister.backlight,
            DianjingRegister.energyUnit,
            DianjingRegister.magneticSwitch,
            DianjingRegister.switchSound,
            DianjingRegister.socPercent,
            DianjingRegister.language
        ]
        for target in targets {
            do {
                try await ble.write(DianjingProtocol.readFrame(target), kind: .dianjingMeter)
                try? await Task.sleep(nanoseconds: 80_000_000)
            } catch {
                appendLog("读寄存器 \(target) 失败：\(error.localizedDescription)")
            }
        }
    }

    /// 轮询改为低频保活 + 周期回读当前表盘样式/配置
    private func pollOnce() async {
        guard let ble, ble.isConnected(.dianjingMeter) else { return }
        do {
            try await ble.write(DianjingProtocol.readFrame(DianjingRegister.dialStyle), kind: .dianjingMeter)
        } catch {
            appendLog("读取失败：\(error.localizedDescription)")
        }
    }

    private func feed(_ data: Data) {
        for frame in decoder.feed(data) {
            switch frame.target {
            case DianjingRegister.batteryDirect:
                if let battery = DianjingProtocol.parseBatteryDirect(frame.data) {
                    batterySeries = battery.series
                    batteryFullVoltage = battery.fullVoltage
                }
            case DianjingRegister.deviceID:
                deviceID = DianjingProtocol.ascii(frame.data)
            case DianjingRegister.dialStyle:
                if frame.isSetAck {
                    let ok = frame.code == DianjingCommand.setSuccess.rawValue
                    lastAck = ok ? "设置成功" : "设置失败"
                    appendLog("寄存器 \(frame.target) 应答：\(lastAck)")
                    if ok {
                        applyDialStyleRead(pendingDialStyle ?? dialStyle, fromSetAck: true)
                    } else {
                        // 设置失败：立即放弃乐观值，跟随设备实况回读，不等窗口过期
                        pendingDialStyle = nil
                        dialStyleHoldUntil = .distantPast
                    }
                    break
                }
                // 清洗尾部空白/不可见字符，否则选中主题无法高亮
                let raw = DianjingProtocol.ascii(frame.data)
                    .filter { $0.isLetter || $0.isNumber }
                    .uppercased()
                applyDialStyleRead(raw, fromSetAck: false)
            case DianjingRegister.autoStyleSwitch:
                if frame.isSetAck {
                    lastAck = frame.code == DianjingCommand.setSuccess.rawValue
                        ? "设置成功" : "设置失败"
                    appendLog("寄存器 \(frame.target) 应答：\(lastAck)")
                    // ACK 已回：提前结束保持窗口（失败时实况读回也立即生效）
                    autoStyleHoldUntil = .distantPast
                    break
                }
                // 布局：[状态, 主题数, 时间低, 时间高, 主题名ASCII×3…]；3 字节均非 0 才算主题名
                // 写配置/保持窗口内跳过 READ，避免刚下发的轮切状态又被旧包打回
                guard configWriteDepth == 0, Date() >= autoStyleHoldUntil else { break }
                let d = frame.data
                if d.count >= 4 {
                    autoStyleState = Int(d[0])
                    autoStyleTime = Int(d[2]) | (Int(d[3]) << 8)
                    var styles: [String] = []
                    var pos = 4
                    while pos + 3 <= d.count {
                        let b0 = d[pos], b1 = d[pos + 1], b2 = d[pos + 2]
                        pos += 3
                        guard b0 != 0, b1 != 0, b2 != 0 else { continue }
                        if let name = String(bytes: [b0, b1, b2], encoding: .ascii)?
                            .trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                            styles.append(name.uppercased())
                        }
                    }
                    autoStyleStyles = styles
                }
            case DianjingRegister.batteryDisplayMode:
                batteryDisplayMode = Int(frame.data.first ?? 1)
            case DianjingRegister.timeFormat:
                timeFormat = Int(frame.data.first ?? 1)
            case DianjingRegister.backlight:
                backlight = Int(frame.data.first ?? 2)
            case DianjingRegister.energyUnit:
                energyUnit = Int(frame.data.first ?? 1)
            case DianjingRegister.magneticSwitch:
                magneticSwitch = frame.data.first == 1
            case DianjingRegister.switchSound:
                switchSound = frame.data.first == 1
            case DianjingRegister.socPercent:
                socThreshold = Int(frame.data.first ?? 0)
            case DianjingRegister.rssi:
                if let rssi = DianjingProtocol.parseRSSI(frame.data) { self.rssi = rssi.rssi }
            default:
                if frame.isSetAck {
                    lastAck = frame.code == DianjingCommand.setSuccess.rawValue
                        ? "设置成功" : "设置失败"
                    appendLog("寄存器 \(frame.target) 应答：\(lastAck)")
                } else if frame.isReadSuccess {
                    appendLog("寄存器 \(frame.target) 返回 \(frame.data.count) 字节")
                }
            }
        }
    }

    // MARK: - 配置下发（官方 handleSetStyle / openStyleAuto）

    /// 读回 / SET 成功时更新表盘样式；写过程中只接受与乐观值一致的读回。
    private func applyDialStyleRead(_ raw: String, fromSetAck: Bool) {
        guard !raw.isEmpty else { return }
        if fromSetAck {
            dialStyle = raw
            pendingDialStyle = nil
            dialStyleHoldUntil = .distantPast
            return
        }
        let holding = configWriteDepth > 0 || Date() < dialStyleHoldUntil
        if holding {
            if let pending = pendingDialStyle, raw == pending {
                dialStyle = raw
                pendingDialStyle = nil
                dialStyleHoldUntil = .distantPast
            }
            return
        }
        // 保持窗口已过仍没等到 ACK：放弃乐观值，跟随设备实况
        pendingDialStyle = nil
        dialStyle = raw
    }

    /// 单屏切主题：重发电量显示 → 寄存器 7 置单屏 → 写表盘样式。
    func setDialStyle(_ id: String) async {
        let normalized = id.uppercased()
        let bytes = Array(normalized.utf8.prefix(3))
        guard bytes.count == 3 else { return }
        pendingDialStyle = normalized
        dialStyle = normalized
        autoStyleState = 2
        dialStyleHoldUntil = Date().addingTimeInterval(2.5)
        let display = max(1, min(3, batteryDisplayMode))
        await sendSet(DianjingRegister.batteryDisplayMode, content: [UInt8(display)])
        // 退出轮切后再下发主题，否则仪表仍按轮切列表切走
        await writeAutoStyleSwitch(
            state: 2,
            time: autoStyleTime,
            styles: autoStyleStyles.isEmpty ? [normalized] : autoStyleStyles
        )
        await sendSet(DianjingRegister.dialStyle, content: bytes)
    }

    /// 开启轮切显示：重发电量显示 + 寄存器 7 `state=1`
    func enableAutoStyleRotation(time: Int, styles: [String]) async {
        let display = max(1, min(3, batteryDisplayMode))
        await sendSet(DianjingRegister.batteryDisplayMode, content: [UInt8(display)])
        await writeAutoStyleSwitch(state: 1, time: time, styles: styles)
    }

    /// 样式自动轮切（寄存器 7）字节布局：
    /// [状态, 主题数, 时间低, 时间高, 主题名ASCII×3字节×N 补零到30]
    /// - Parameter state: 1=轮切显示 2=单屏显示
    func setAutoStyleSwitch(state: Int, time: Int, styles: [String]) async {
        await writeAutoStyleSwitch(state: state, time: time, styles: styles)
    }

    private func writeAutoStyleSwitch(state: Int, time: Int, styles: [String]) async {
        let clampedState = state == 1 ? 1 : 2
        let chosen = Array(styles.prefix(10).map { $0.uppercased() })
        var bytes: [UInt8] = [UInt8(clampedState), UInt8(chosen.count)]
        let t = min(65_535, max(0, time))
        bytes += [UInt8(t & 0xFF), UInt8((t >> 8) & 0xFF)]
        var packed: [UInt8] = []
        for style in chosen {
            let chunk = Array(style.utf8.prefix(3))
            packed += chunk
            while packed.count % 3 != 0 { packed.append(0) }
        }
        while packed.count < 30 { packed.append(0) }
        bytes += packed
        // 乐观值与保持窗口先落地再发 SET：await 挂起期间 feed 可能先收到陈旧 READ
        autoStyleState = clampedState
        autoStyleTime = t
        autoStyleStyles = chosen
        autoStyleHoldUntil = Date().addingTimeInterval(2.5)
        await sendSet(DianjingRegister.autoStyleSwitch, content: bytes)
    }

    /// 电量显示三选一：1=电量格 2=容量 3=电压
    func setBatteryDisplay(_ mode: Int) async {
        await sendSet(DianjingRegister.batteryDisplayMode, content: [UInt8(mode)])
        batteryDisplayMode = mode
    }

    /// 时间格式：1=24h 2=12h
    func setTimeFormat(_ value: Int) async {
        await sendSet(DianjingRegister.timeFormat, content: [UInt8(value)])
        timeFormat = value
    }

    /// 界面语言：1=中文 2=English（寄存器 0）
    func setLanguage(_ value: Int) async {
        await sendSet(DianjingRegister.language, content: [UInt8(max(1, min(2, value)))])
        language = max(1, min(2, value))
    }

    /// 清零单次里程（寄存器 192，写任意载荷触发）
    func clearSingleTrip() async {
        await sendSet(DianjingRegister.clearSingleTrip, content: [1])
    }

    /// 背光：1=低 2=中 3=高
    func setBacklight(_ value: Int) async {
        await sendSet(DianjingRegister.backlight, content: [UInt8(value)])
        backlight = value
    }

    /// 能耗单位：1=Wh/km 2=Ah/km
    func setEnergyUnit(_ value: Int) async {
        await sendSet(DianjingRegister.energyUnit, content: [UInt8(value)])
        energyUnit = value
    }

    /// 开关类寄存器（磁控/轮切声音）：1=开 2=关
    func setSwitch(_ register: UInt8, on: Bool) async {
        await sendSet(register, content: [on ? 1 : 2])
        if register == DianjingRegister.magneticSwitch {
            magneticSwitch = on
        } else if register == DianjingRegister.switchSound {
            switchSound = on
        }
    }

    /// 续航里程更新阈值（1~100）
    func setSocThreshold(_ value: Int) async {
        let clamped = min(100, max(1, value))
        await sendSet(DianjingRegister.socPercent, content: [UInt8(clamped)])
        socThreshold = clamped
    }

    private func sendSet(_ target: UInt8, content: [UInt8]) async {
        guard let ble, ble.isConnected(.dianjingMeter) else { return }
        configWriteDepth += 1
        defer { configWriteDepth -= 1 }
        do {
            try await ble.write(DianjingProtocol.setFrame(target, content: content), kind: .dianjingMeter)
            appendLog("SET 寄存器 \(target)：\(content.map { String(format: "%02X", $0) }.joined())")
        } catch {
            appendLog("写入失败：\(error.localizedDescription)")
        }
    }

    private func appendLog(_ text: String) {
        // 调试模式关闭时直接丢弃：高频日志的字符串格式化开销平时不发生
        guard DebugModeStore.isLoggingEnabled else { return }
        logs.append(text)
        if logs.count > 60 { logs.removeFirst(logs.count - 60) }
    }
}
