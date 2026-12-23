import Foundation

// MARK: - 充电机实时快照（协议 3.0.2：func 01 读 148 字节，ack 0x11）

/// 实时快照：全部寄存器解码进字典 + 位标志原样保存。
/// 兼容字段（voltage/chargerCurrent/power/soc…）供 DeviceTabView 摘要磁贴复用。
struct ChargerRealtime {
    /// key → 已缩放数值（raw ÷ range）
    var values: [String: Double] = [:]
    /// 保护表示位（uint64，offset 0x04）
    var protectFlags: UInt64 = 0
    /// 提示标识位（uint64，offset 0x0C）
    var promptFlags: UInt64 = 0
    /// 推送标识位（uint64，offset 0x14）
    var pushFlags: UInt64 = 0
    var parsed = false
    var rawHex = ""
    var updatedAt = Date()

    func value(_ key: String) -> Double? { values[key] }

    // MARK: 便捷访问器（key 与 ChargerRealtimeTable.realtime 的 fieldName 一致）

    var currentAuth: Int { Int(values["currentAuthRead"] ?? 0) }
    var workingStatus: Int { Int(values["workingStatusRead"] ?? 0) }
    var inputVoltage: Double { values["inputVoltageRead"] ?? 0 }
    var inputCurrent: Double { values["inputCurrentRead"] ?? 0 }
    var inputPower: Double { values["inputPowerRead"] ?? 0 }
    var busVoltage: Double { values["busVoltageRead"] ?? 0 }
    var outputVoltage: Double { values["outputVoltageRead"] ?? 0 }
    var outputCurrent: Double { values["outputCurrentRead"] ?? 0 }
    var outputPower: Double { values["outputPowerRead"] ?? 0 }
    var portVoltage: Double { values["portVoltageRead"] ?? 0 }
    var chargingMode: Int { Int(values["chargingModeRead"] ?? 0) }
    var workStage: Int { Int(values["workStageRead"] ?? 0) }
    var setPower: Double { values["setPowerRead"] ?? 0 }
    var requestVoltage: Double { values["requestVoltageRead"] ?? 0 }
    var requestCurrent: Double { values["requestCurrentRead"] ?? 0 }
    var controlStatus: Int { Int(values["controlStatusRead"] ?? 0) }
    var setMode: Int { Int(values["setMode"] ?? 0) }
    var checkSelfFlag: Int { Int(values["checkSelfFlag"] ?? 0) }

    // MARK: 兼容旧 UI（DeviceTabView 摘要磁贴 / 旧字段）

    /// 电池电压（兼容旧字段名）
    var voltage: Double { values["batteryVoltageRead"] ?? 0 }
    /// 电池电流
    var current: Double { values["batteryCurrentRead"] ?? 0 }
    /// 实时输出功率（W）
    var power: Int { Int(values["outputPowerRead"] ?? 0) }
    var soc: Int { Int(values["batterySOCRead"] ?? 0) }
    /// 兼容旧字段：MOS 温度 → LLC MOS
    var mosTemperature: Int { Int(values["llcmosTemperatureRead"] ?? 0) }
    /// 兼容旧字段：电芯温度 → 电池温度
    var cellTemperature: Int { Int(values["batteryTemperatureRead"] ?? 0) }
    /// 兼容旧字段：充电机输出电压
    var chargerVoltage: Double { outputVoltage }
    /// 兼容旧字段：充电机输出电流
    var chargerCurrent: Double { outputCurrent }

    /// 是否在充电（输出电流 > 0.1A）
    var isCharging: Bool { outputCurrent > 0.1 }

    /// 从 ack 0x11 的 148 字节 payload 解码全部寄存器
    static func parse(_ data: [UInt8]) -> ChargerRealtime {
        var snapshot = ChargerRealtime()
        snapshot.rawHex = data.map { String(format: "%02X", $0) }.joined()
        for def in ChargerRealtimeTable.realtime {
            // uint64 位标志位单独保存
            if def.key == "protectionFlagRead" || def.key == "promptFlagRead" || def.key == "pushFlagRead" {
                guard def.offset + def.length <= data.count else { continue }
                var raw: UInt64 = 0
                for i in 0..<def.length { raw |= UInt64(data[def.offset + i]) << (8 * UInt64(i)) }
                switch def.key {
                case "protectionFlagRead": snapshot.protectFlags = raw
                case "promptFlagRead": snapshot.promptFlags = raw
                case "pushFlagRead": snapshot.pushFlags = raw
                default: break
                }
                continue
            }
            if let value = ChargerProtocol.decodeField(def, in: data) {
                snapshot.values[def.key] = value
            }
        }
        snapshot.parsed = !snapshot.values.isEmpty
        snapshot.updatedAt = Date()
        return snapshot
    }

    /// 旧兼容入口：与 parse(_:) 等价
    static func from(data: [UInt8]) -> ChargerRealtime? { parse(data) }

    /// 将多品牌只读遥测结果映射为统一快照，复用设备列表摘要与详情 Hero 视图
    static func from(reading: ChargerTelemetryReading) -> ChargerRealtime {
        var snapshot = ChargerRealtime()
        snapshot.values["outputVoltageRead"] = reading.voltage
        snapshot.values["batteryVoltageRead"] = reading.voltage
        snapshot.values["outputCurrentRead"] = reading.current
        snapshot.values["batteryCurrentRead"] = reading.current
        snapshot.values["outputPowerRead"] = reading.effectivePower
        if let firstTemp = reading.temperatures.first {
            snapshot.values["llcmosTemperatureRead"] = firstTemp
        }
        if reading.temperatures.count > 1 {
            snapshot.values["batteryTemperatureRead"] = reading.temperatures[1]
        }
        if let ah = reading.chargedAh {
            snapshot.values["chargedAhRead"] = ah
        }
        if let state = reading.stateCode {
            snapshot.values["workingStatusRead"] = Double(state)
        }
        if let fg = reading.fullglow {
            snapshot.values["inputVoltageRead"] = fg.inputVoltage
            snapshot.values["inputCurrentRead"] = fg.inputCurrent
            snapshot.values["inputPowerRead"] = fg.inputVoltage * fg.inputCurrent
            snapshot.values["busVoltageRead"] = fg.pfcBusVoltage
            snapshot.values["portVoltageRead"] = fg.internalVoltage
            snapshot.values["requestVoltageRead"] = fg.demandVoltage
            snapshot.values["requestCurrentRead"] = fg.demandCurrent
        }
        snapshot.rawHex = reading.rawHex
        snapshot.parsed = true
        snapshot.updatedAt = Date()
        return snapshot
    }
}

// MARK: - 设置参数快照（func 02 批量读，ack 0x12）

/// 电源参数（相对块起点偏移解码）
struct ChargerPowerSettings {
    var values: [String: Double] = [:]
    var rawHex = ""
    var updatedAt = Date()

    func value(_ key: String) -> Double? { values[key] }

    static func parse(_ data: [UInt8]) -> ChargerPowerSettings {
        var result = ChargerPowerSettings()
        result.rawHex = data.map { String(format: "%02X", $0) }.joined()
        for def in ChargerRealtimeTable.powerParams {
            if let value = ChargerProtocol.decodeField(def, in: data) {
                result.values[def.key] = value
            }
        }
        result.updatedAt = Date()
        return result
    }
}

/// 盲充参数组快照（组 1/2/3 + 单体组）
struct ChargerStageSettings {
    /// groupId → [key: value]
    var groups: [Int: [String: Double]] = [:]
    var updatedAt = Date()

    func value(_ group: Int, _ key: String) -> Double? { groups[group]?[key] }

    static func parse(_ data: [UInt8], blockStart: UInt16) -> ChargerStageSettings {
        var result = ChargerStageSettings()
        // 块起点（0x1A）相对寄存器 0 的偏移：解码时 baseOffset = -(blockStart)
        let base = -Int(blockStart)
        for group in ChargerStageParamGroup.all {
            var values: [String: Double] = [:]
            for def in group.defs {
                if let value = ChargerProtocol.decodeField(def, in: data, baseOffset: base) {
                    values[def.key] = value
                }
            }
            result.groups[group.index] = values
        }
        // 模式/设置/关机电流也在 charge 块里
        result.groups[-1] = [
            "chargingMode": ChargerProtocol.decodeField(ChargerRealtimeTable.chargingModeDef, in: data, baseOffset: base) ?? 0,
            "chargingSetting": ChargerProtocol.decodeField(ChargerRealtimeTable.chargingSettingDef, in: data, baseOffset: base) ?? 0,
            "closeCurrent": ChargerProtocol.decodeField(ChargerRealtimeTable.closeCurrentDef, in: data, baseOffset: base) ?? 0,
        ]
        result.updatedAt = Date()
        return result
    }
}

// MARK: - 数据源

/// 蚂蚁充电机数据源（协议 3.0.2）：
/// - 轮询 func 01（148B 实时块，ack 11）
/// - 设置块 func 02（电源/充电/校准/系统，ack 12）
/// - 写参数 func 22（ack 42）· 密码 func 23（ack 43）· 控制 func 51（ack 61）
/// - 历史日志 func 03（ack 13）· 保护次数 func 05（ack 15）· 错误应答 FF
@MainActor
final class ChargerStore: ObservableObject {
    private static let selectedBrandKey = "device.charger.selectedBrand"
    private static let hwCredentialKey = "device.charger.hwCredential"
    private static let fullglowPasswordKey = "device.charger.fullglowPassword"

    /// 当前启用的充电机协议品牌（默认蚂蚁，连接时按设备品牌同步，也可手动切换）
    @Published var activeBrand: ChargerBrand = {
        if let raw = UserDefaults.standard.string(forKey: "device.charger.selectedBrand"),
           let saved = ChargerBrand(rawValue: raw) {
            return saved
        }
        return .ant
    }() {
        didSet {
            UserDefaults.standard.set(activeBrand.rawValue, forKey: Self.selectedBrandKey)
            if oldValue != activeBrand {
                rebuildBrandSession()
            }
        }
    }
    /// HW 智能充电器鉴权密码（仅在选用 HW 智能协议时用于 MD5 大写鉴权）
    @Published var hwCredential: String = UserDefaults.standard.string(forKey: "device.charger.hwCredential") ?? "" {
        didSet {
            UserDefaults.standard.set(hwCredential, forKey: Self.hwCredentialKey)
            multiSession?.setCredential(hwCredential)
        }
    }
    /// 富格快充（FULLGLOW）本地记忆的 6 位设备密码（与设备 72B 帧 bytes[7..9] BCD 密码比对，校验通过后自动记住免重输）
    @Published var fullglowPassword: String = UserDefaults.standard.string(forKey: "device.charger.fullglowPassword") ?? "" {
        didSet {
            UserDefaults.standard.set(fullglowPassword, forKey: Self.fullglowPasswordKey)
        }
    }
    @Published private(set) var fullglowPasswordError: String? = nil
    @Published private(set) var multiReading: ChargerTelemetryReading?
    /// 富格快充（FULLGLOW）专属 72B 实时遥测快照
    var fullglow: FullglowChargerTelemetry? { multiReading?.fullglow }
    /// 富格快充控制是否已通过密码校验（密码全 0 表示未设密；已设密须与设备帧 bytes[7..9] 一致）
    var isFullglowUnlocked: Bool {
        guard let fg = fullglow else { return false }
        if fg.devicePassword == "000000" { return true }
        return fullglowPassword == fg.devicePassword
    }
    @Published private(set) var brandStatusText = ""
    @Published private(set) var realtime: ChargerRealtime?
    @Published private(set) var powerSettings: ChargerPowerSettings?
    @Published private(set) var stageSettings: ChargerStageSettings?
    @Published private(set) var protectCounts: [String: Double] = [:]
    @Published private(set) var historyRecords: [ChargerHistoryRecord] = []
    @Published private(set) var historyStatus = "尚未读取"
    @Published private(set) var lastAck = ""
    @Published private(set) var isPolling = false
    @Published private(set) var logs: [String] = []
    /// 控制指令执行结果提示（成功/失败都更新）
    @Published private(set) var controlToast: String?
    /// 密码校验结果
    @Published private(set) var authError: String?
    /// 当前权限等级（实时帧 reg 0x00，0~9）
    var currentAuth: Int { realtime?.currentAuth ?? 0 }
    /// 设置块读取中
    @Published private(set) var isReadingSettings = false

    /// 轮询间隔（秒），默认 0.5s 保证实时响应
    @Published var pollInterval: TimeInterval = {
        let key = "device.charger.pollInterval"
        let migratedKey = "device.charger.pollInterval.fastDefaultV2"
        if !UserDefaults.standard.bool(forKey: migratedKey) {
            UserDefaults.standard.set(true, forKey: migratedKey)
            let existing = UserDefaults.standard.double(forKey: key)
            if existing <= 0 || abs(existing - 1.0) < 0.001 {
                UserDefaults.standard.set(0.5, forKey: key)
            }
        }
        return devicePollInterval(key: key, default: 0.5, min: 0.2)
    }() {
        didSet {
            let next = setDevicePollInterval(pollInterval, key: "device.charger.pollInterval", min: 0.2)
            if next != pollInterval { pollInterval = next }
        }
    }
    /// 自定义通讯地址（帧头第二字节），空串 = 默认 0xC1
    @Published var customAddressHex = ""
    @Published var customFuncHex = "01"
    @Published var customRegisterHex = "0000"
    @Published var customDataHex = ""

    private let decoder = ChargerFrameDecoder()
    private var multiSession: MultiBrandChargerSession?
    private var fullglowHandshakeSent = false
    private weak var ble: DeviceBLEManager?
    private let pollLoop = DevicePollLoop()
    /// 待接收的设置块（发送顺序对应，ack 0x12 时按 key 归位）
    private var pendingSettingsBlocks: [ChargerSettingsBlock] = []
    /// 待写入的参数（ack 0x42 时提示结果）
    private var pendingWriteName: String?
    /// 待执行的控制动作（ack 0x61 时提示结果）
    private var pendingControl: ChargerControlAction?
    /// 待校验的密码等级（ack 0x43 时提示结果）
    private var pendingAuthLevel: Int?

    /// 当前通讯地址：自定义优先，回落默认
    var address: UInt8 {
        UInt8(customAddressHex.filter { !$0.isWhitespace }, radix: 16) ?? ChargerCommandConfig.defaultAddress
    }

    func attach(_ ble: DeviceBLEManager) {
        self.ble = ble
        if let connectedBrand = ble.connectedDevice(for: .charger)?.chargerBrand,
           connectedBrand != activeBrand {
            activeBrand = connectedBrand
        } else if activeBrand != .ant, multiSession?.brand != activeBrand {
            rebuildBrandSession()
        }
        ble.registerDataHandler("charger") { [weak self] data in
            Task { @MainActor in self?.feed(data) }
        }
        if activeBrand == .ant {
            appendLog("充电机协议：蚂蚁 3.0.2（帧头 7E\(String(format: "%02X", address)) / CRC 小端）")
        } else {
            appendLog("充电机协议：\(activeBrand.title)（\(activeBrand.protocolSummary)）")
        }
    }

    /// 切换充电器品牌协议（若已连接则同步重配蓝牙通知/写入特征并重建解码会话）
    func selectBrand(_ brand: ChargerBrand) {
        activeBrand = brand
        if let ble, ble.isConnected(.charger) {
            ble.updateChargerBrand(brand)
        }
    }

    private func rebuildBrandSession() {
        realtime = nil
        multiReading = nil
        fullglowHandshakeSent = false
        lastAck = ""
        if activeBrand == .ant {
            multiSession = nil
            brandStatusText = ""
        } else {
            multiSession = MultiBrandChargerSession(brand: activeBrand, credential: hwCredential)
            if activeBrand == .fullglow {
                brandStatusText = "富格快充被动监听中 · 支持需求电流设定"
            } else if activeBrand.isPassive {
                brandStatusText = "被动监听中 · 等待设备主动上报"
            } else if activeBrand.requiresCredential && hwCredential.isEmpty {
                brandStatusText = "请先输入 HW 智能设备密码以发起只读鉴权"
            } else {
                brandStatusText = "只读轮询待命"
            }
        }
    }

    func deactivate() {
        ble?.unregisterDataHandler("charger")
        pollLoop.stop()
        isPolling = false
        fullglowHandshakeSent = false
    }

    func startPolling() {
        isPolling = true
        if activeBrand == .fullglow {
            pollLoop.stop()
            brandStatusText = "富格快充实时监听中"
            Task { [weak self] in await self?.sendFullglowHandshakeIfNeeded() }
            return
        }
        if activeBrand.isPassive {
            pollLoop.stop()
            brandStatusText = "被动监听中 · 零发送只读"
            return
        }
        pollLoop.start(
            interval: { [weak self] in
                guard let self else { return 1.0 }
                return self.activeBrand == .yingmeng ? max(self.pollInterval, 2.0) : self.pollInterval
            },
            tick: { [weak self] in await self?.pollOnce() }
        )
    }

    func stopPolling() {
        pollLoop.stop()
        isPolling = false
    }

    /// 清空缓存数据（实时帧/设置/历史记录/日志），不动轮询间隔等用户设置
    func clearCache() {
        realtime = nil
        multiReading = nil
        multiSession?.reset()
        powerSettings = nil
        stageSettings = nil
        protectCounts = [:]
        historyRecords = []
        historyStatus = "尚未读取"
        lastAck = ""
        logs = []
    }

    private func pollOnce() async {
        guard let ble, ble.isConnected(.charger) else { return }
        if activeBrand == .ant {
            do {
                try await ble.write(ChargerProtocol.realtimeFrame(address: address), kind: .charger)
            } catch {
                appendLog("读取失败：\(error.localizedDescription)")
            }
            return
        }
        if activeBrand.isPassive { return }
        if multiSession?.brand != activeBrand { rebuildBrandSession() }
        if activeBrand.requiresCredential && hwCredential.isEmpty {
            brandStatusText = "请先输入设备密码再开始读取"
            return
        }
        guard let req = multiSession?.nextPollRequest() else { return }
        do {
            try await ble.write(
                req.data,
                kind: .charger,
                useResponse: activeBrand.prefersWriteWithResponse,
                maxChunkBytes: activeBrand.writeChunkBytes
            )
            appendLog("只读查询 [\(req.tag)]：\(req.data.hexString)")
        } catch {
            brandStatusText = "发送失败：\(error.localizedDescription)"
            appendLog("只读查询失败 [\(req.tag)]：\(error.localizedDescription)")
        }
    }

    /// HW 智能充电器：更新密码并立即发起一次只读鉴权
    func submitHWCredential(_ password: String) async {
        hwCredential = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hwCredential.isEmpty else {
            brandStatusText = "密码不能为空"
            return
        }
        if multiSession?.brand != .hwSmart { rebuildBrandSession() }
        multiSession?.setCredential(hwCredential)
        brandStatusText = "正在校验密码…"
        await pollOnce()
    }

    /// 富格快充（FULLGLOW）：校验 6 位设备密码（匹配 72B 帧 bytes[7..9] BCD 密码），通过后本机持久化记住
    @discardableResult
    func verifyFullglowPassword(_ input: String) -> Bool {
        let cleaned = input.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let fg = fullglow else {
            fullglowPasswordError = "请等待设备上报实时数据后再校验"
            return false
        }
        guard cleaned == fg.devicePassword else {
            fullglowPasswordError = "密码不正确，请检查设备密码"
            controlToast = "密码错误"
            return false
        }
        fullglowPassword = cleaned
        fullglowPasswordError = nil
        controlToast = "密码验证通过，已解锁控制"
        Task { [weak self] in await self?.sendFullglowUnlockConfirm() }
        return true
    }

    /// 富格快充（FULLGLOW）：发送已实机抓包验证的初始化握手帧（0xEB）
    func sendFullglowHandshakeIfNeeded() async {
        guard activeBrand == .fullglow, !fullglowHandshakeSent,
              let ble, ble.isConnected(.charger) else { return }
        fullglowHandshakeSent = true
        do {
            let initFrame = MultiBrandChargerSession.fullglowHandshakeFrame()
            try await ble.write(initFrame, kind: .charger, useResponse: true)
            appendLog("富格握手 [0xEB]：\(initFrame.hexString)")
        } catch {
            fullglowHandshakeSent = false
            appendLog("富格握手失败：\(error.localizedDescription)")
        }
    }

    private func sendFullglowUnlockConfirm() async {
        guard activeBrand == .fullglow, let ble, ble.isConnected(.charger) else { return }
        await sendFullglowHandshakeIfNeeded()
        do {
            let unlockFrame = MultiBrandChargerSession.fullglowUnlockFrame()
            try await ble.write(unlockFrame, kind: .charger, useResponse: true)
            appendLog("富格解锁确认 [0x02]：\(unlockFrame.hexString)")
        } catch {
            appendLog("富格解锁确认失败：\(error.localizedDescription)")
        }
    }

    private func writeFullglowFrame(_ frame: Data, tag: String, successToast: String) async {
        guard activeBrand == .fullglow else { return }
        guard let ble, ble.isConnected(.charger) else {
            controlToast = "请先连接富格快充"
            return
        }
        guard isFullglowUnlocked else {
            controlToast = "请先输入设备密码解锁控制"
            return
        }
        await sendFullglowHandshakeIfNeeded()
        do {
            try await ble.write(frame, kind: .charger, useResponse: true)
            controlToast = successToast
            appendLog("富格写入 [\(tag)]：\(frame.hexString)")
        } catch {
            controlToast = "\(tag)失败：\(error.localizedDescription)"
            appendLog("富格写入失败 [\(tag)]：\(error.localizedDescription)")
        }
    }

    /// 富格快充（FULLGLOW）：设定需求电压（实机抓包验证：FFE2 cmd 0xF3, val = round(V × 100)）
    func setFullglowVoltage(_ volts: Double) async {
        let range = fullglow?.validVoltageRange ?? (66.0...101.0)
        guard let frame = MultiBrandChargerSession.fullglowSetVoltageFrame(volts: volts, allowedRange: range) else {
            controlToast = String(format: "电压须在 %.0f ~ %.0f V 之间", range.lowerBound, range.upperBound)
            return
        }
        await writeFullglowFrame(
            frame,
            tag: String(format: "0xF3 %.2fV", volts),
            successToast: String(format: "已设定需求电压 %.1f V", volts)
        )
    }

    /// 富格快充（FULLGLOW）：设定需求电流（实机抓包验证：FFE2 cmd 0xF4, val = round(A × 100)）
    func setFullglowCurrent(_ amps: Double) async {
        let range = fullglow?.validCurrentRange ?? (2.0...60.0)
        guard let frame = MultiBrandChargerSession.fullglowSetCurrentFrame(amps: amps, allowedRange: range) else {
            controlToast = String(format: "电流须在 %.0f ~ %.0f A 之间", range.lowerBound, range.upperBound)
            return
        }
        await writeFullglowFrame(
            frame,
            tag: String(format: "0xF4 %.2fA", amps),
            successToast: String(format: "已设定需求电流 %.1f A", amps)
        )
    }

    /// 富格快充：充满关机（cmd 0xE1）
    func setFullglowAutoShutdown(_ enabled: Bool) async {
        await writeFullglowFrame(
            MultiBrandChargerSession.fullglowSetAutoShutdownFrame(enabled),
            tag: "0xE1 充满关机=\(enabled ? 1 : 0)",
            successToast: enabled ? "已开启充满关机" : "已关闭充满关机"
        )
    }

    /// 富格快充：夜间模式（cmd 0xF2）
    func setFullglowNightMode(_ enabled: Bool) async {
        await writeFullglowFrame(
            MultiBrandChargerSession.fullglowSetNightModeFrame(enabled),
            tag: "0xF2 夜间模式=\(enabled ? 1 : 0)",
            successToast: enabled ? "已开启夜间模式" : "已关闭夜间模式"
        )
    }

    /// 富格快充：强制输出（cmd 0xF7）
    func setFullglowForceOutput(_ enabled: Bool) async {
        await writeFullglowFrame(
            MultiBrandChargerSession.fullglowSetForceOutputFrame(enabled),
            tag: "0xF7 强制输出=\(enabled ? 1 : 0)",
            successToast: enabled ? "已开启强制输出" : "已关闭强制输出"
        )
    }

    /// 富格快充：充电动图开关（cmd 0xFB，回显 byte[41]）
    func setFullglowChargingAnimation(_ enabled: Bool) async {
        await writeFullglowFrame(
            MultiBrandChargerSession.fullglowSetChargingAnimationFrame(enabled),
            tag: "0xFB 充电动图=\(enabled ? 1 : 0)",
            successToast: enabled ? "已开启充电动图" : "已关闭充电动图"
        )
    }

    // MARK: - 帧分发

    private func feed(_ data: Data) {
        if activeBrand != .ant {
            if multiSession?.brand != activeBrand { rebuildBrandSession() }
            guard let session = multiSession else { return }
            let events = session.feed(data)
            for event in events {
                switch event {
                case .telemetry(let reading):
                    multiReading = reading
                    realtime = ChargerRealtime.from(reading: reading)
                    brandStatusText = reading.detail.isEmpty ? "已收到只读遥测" : reading.detail
                    lastAck = "\(reading.brand.shortTitle) · \(data.count)B"
                case .versionDetected(let ver):
                    brandStatusText = "已识别 Modbus v\(ver)，下拍读取实时寄存器"
                    appendLog("极冲/英盟协议版本：v\(ver)")
                case .authenticated:
                    brandStatusText = "HW 智能鉴权通过，开始只读轮询"
                    appendLog("HW 智能鉴权通过")
                case .authRejected:
                    brandStatusText = "HW 智能鉴权被拒绝，请检查密码"
                    controlToast = "密码校验被设备拒绝"
                    appendLog("HW 智能鉴权被拒绝")
                case .deviceError(let msg):
                    brandStatusText = msg
                    appendLog("设备错误：\(msg)")
                case .diagnostic(let msg):
                    appendLog("解析诊断：\(msg)（raw=\(data.hexString)）")
                }
            }
            return
        }

        for frame in decoder.feed(data) {
            switch frame.funcCode {
            case ChargerCommandConfig.realtimeAckFunc:
                realtime = ChargerRealtime.parse(frame.data)
            case ChargerCommandConfig.settingsAckFunc:
                handleSettingsAck(frame)
            case ChargerCommandConfig.logAckFunc:
                let records = ChargerProtocol.parseHistoryRecords(frame.data)
                if records.isEmpty {
                    historyStatus = historyRecords.isEmpty ? "无更多记录" : "读取完成 · \(historyRecords.count) 条"
                } else {
                    historyRecords.append(contentsOf: records)
                    historyStatus = "已读取 \(historyRecords.count) 条"
                }
            case ChargerCommandConfig.protectNumAckFunc:
                handleProtectNumAck(frame)
            case ChargerCommandConfig.writeAckFunc:
                handleWriteAck(frame)
            case ChargerCommandConfig.authAckFunc:
                handleAuthAck(frame)
            case ChargerCommandConfig.controlAckFunc:
                handleControlAck(frame)
            case ChargerCommandConfig.errorFunc:
                handleErrorAck(frame)
            case 0x86:
                // 旧版历史命令（mini 程序 ChargerHistoryTools 路径），保留兼容
                let records = ChargerProtocol.parseHistoryRecords(frame.data)
                if !records.isEmpty {
                    historyRecords.append(contentsOf: records)
                    historyStatus = "已读取 \(historyRecords.count) 条"
                }
            default:
                appendLog("收到功能码 0x\(String(format: "%02X", frame.funcCode))，寄存器 \(frame.register)，\(frame.data.count) 字节")
            }
            lastAck = String(format: "0x%02X · %d 字节", frame.funcCode, frame.data.count)
        }
    }

    /// ack 0x12：按发送顺序归位设置块
    private func handleSettingsAck(_ frame: ChargerFrame) {
        guard let block = pendingSettingsBlocks.first else {
            appendLog("收到设置应答但无待归位块（\(frame.data.count) 字节）")
            return
        }
        pendingSettingsBlocks.removeFirst()
        switch block.key {
        case ChargerSettingsBlock.power.key:
            powerSettings = ChargerPowerSettings.parse(frame.data)
        case ChargerSettingsBlock.charge.key:
            stageSettings = ChargerStageSettings.parse(frame.data, blockStart: block.start)
        default:
            appendLog("设置块 \(block.title)：\(frame.data.count) 字节（仅诊断）")
        }
        appendLog("设置块 \(block.title) 已更新（\(frame.data.count) 字节）")
    }

    /// ack 0x15：保护次数（10 × uint16）
    private func handleProtectNumAck(_ frame: ChargerFrame) {
        let defs: [(Int, String, String)] = [
            (0, "powerOnTimes", "上电次数"),
            (2, "loadMutationTimes", "负载突变次数"),
            (4, "chargingTimes", "充电次数"),
            (6, "overTemperatureProtectionTimes", "过温保护次数"),
            (8, "resonantChamberOvercurrentTimes", "谐振腔过流次数"),
            (10, "internalCommunicationErrorTimes", "内部通信错误次数"),
            (12, "shortCircuitProtectionTimes", "短路保护次数"),
            (14, "manualRestartTimes", "手动重启次数"),
            (16, "watchdogResetTimes", "看门狗复位次数"),
            (18, "abnormalRestartTimes", "异常重启次数"),
        ]
        var result: [String: Double] = [:]
        for (offset, key, _) in defs {
            if let value = ChargerProtocol.decodeValue(frame.data, offset: offset, length: 2, signed: false) {
                result[key] = value
            }
        }
        protectCounts = result
        appendLog("保护次数已更新（\(result.count) 项）")
    }

    /// ack 0x42：写参数结果（首字节 00=成功，其余见 ChargerErrorCode）
    private func handleWriteAck(_ frame: ChargerFrame) {
        let name = pendingWriteName ?? "参数"
        pendingWriteName = nil
        if let first = frame.data.first {
            if first == 0 {
                controlToast = "\(name) 写入成功"
                appendLog("写参数成功：\(name)")
                // 写成功后回读刷新
                Task { await readSettings(blocks: [.power, .charge]) }
            } else {
                let reason = ChargerErrorCode.table[first] ?? String(format: "错误码 0x%02X", first)
                controlToast = "\(name) 写入失败：\(reason)"
                appendLog("写参数失败：\(name) → \(reason)")
            }
        }
    }

    /// ack 0x43：密码校验结果
    private func handleAuthAck(_ frame: ChargerFrame) {
        let level = pendingAuthLevel ?? 0
        pendingAuthLevel = nil
        if let first = frame.data.first, first == 0 {
            authError = nil
            controlToast = "权限校验通过（\(level) 级）"
            appendLog("密码校验通过（\(level) 级）")
        } else {
            let reason = frame.data.first.flatMap { ChargerErrorCode.table[$0] } ?? "密码错误"
            authError = reason
            appendLog("密码校验失败：\(reason)")
        }
    }

    /// ack 0x61：控制结果（数据按动作序号归位，首字节 00=成功）
    private func handleControlAck(_ frame: ChargerFrame) {
        guard let action = pendingControl else {
            appendLog("控制应答：\(frame.data.map { String(format: "%02X", $0) }.joined())")
            return
        }
        pendingControl = nil
        // 协议表 reportDefine[61]：offset 0=保存应用 2=关闭充电 3=打开充电 4=打开输出 5=关闭输出…
        // 本命令只回一个结果，取首字节
        if let first = frame.data.first, frame.data.count > 0 {
            if first == 0 {
                controlToast = "\(action.title) 已执行"
                appendLog("控制成功：\(action.title)")
            } else {
                let reason = ChargerErrorCode.table[first] ?? String(format: "错误码 0x%02X", first)
                controlToast = "\(action.title) 失败：\(reason)"
                appendLog("控制失败：\(action.title) → \(reason)")
            }
        } else {
            controlToast = "\(action.title) 已发送"
        }
    }

    /// ack 0xFF：错误应答
    private func handleErrorAck(_ frame: ChargerFrame) {
        guard let first = frame.data.first else { return }
        let reason = ChargerErrorCode.table[first] ?? String(format: "错误码 0x%02X", first)
        controlToast = "设备拒绝：\(reason)"
        appendLog("错误应答：\(reason)")
    }

    // MARK: - 设置参数读取

    /// 顺序读取设置块（块间留间隔等应答归位）
    func readSettings(blocks: [ChargerSettingsBlock] = [.power, .charge]) async {
        guard let ble, ble.isConnected(.charger) else {
            controlToast = "请先连接设备"
            return
        }
        isReadingSettings = true
        defer { isReadingSettings = false }
        pendingSettingsBlocks = []
        for block in blocks {
            pendingSettingsBlocks.append(block)
            do {
                try await ble.write(ChargerProtocol.settingsFrame(block: block, address: address), kind: .charger)
                try? await Task.sleep(nanoseconds: 350_000_000)
            } catch {
                appendLog("读取设置块失败：\(error.localizedDescription)")
                pendingSettingsBlocks.removeAll { $0.key == block.key }
                return
            }
        }
    }

    // MARK: - 写参数（func 22）

    /// 写单个寄存器。value 为已缩放显示值（内部 × range 转回 raw）。
    /// - Parameters:
    ///   - def: 寄存器定义（offset 即寄存器地址）
    ///   - value: 用户输入的显示值
    ///   - name: 提示用名称
    func writeParameter(_ def: ChargerRegDef, value: Double, name: String) async {
        guard let ble, ble.isConnected(.charger) else {
            controlToast = "请先连接设备"
            return
        }
        guard currentAuth >= 1 else {
            controlToast = "权限不足：请先在权限卡通过密码校验"
            return
        }
        let scaled = value * (def.range > 0 ? def.range : 1)
        guard scaled >= 0, scaled < 65536, def.length <= 4 else {
            controlToast = "\(name)：数值超范围"
            return
        }
        pendingWriteName = name
        let frame = ChargerProtocol.writeFrame(register: UInt16(def.offset), rawValue: UInt64(scaled), length: def.length, address: address)
        do {
            try await ble.write(frame, kind: .charger)
            appendLog("写参数 \(name)：\(frame.hexString)")
        } catch {
            pendingWriteName = nil
            appendLog("写参数失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 密码权限（func 23）

    /// 校验密码（1~4 级 8 字节，5/9 级 12 字节）
    func authenticate(level: Int, password: String) async {
        guard let ble, ble.isConnected(.charger) else {
            authError = "请先连接设备"
            return
        }
        let trimmed = password.trimmingCharacters(in: .whitespaces)
        let required = level >= 5 ? 12 : 8
        guard trimmed.count <= required, !trimmed.isEmpty else {
            authError = "密码长度需 1~\(required) 字符"
            return
        }
        pendingAuthLevel = level
        authError = nil
        let frame = ChargerProtocol.authFrame(level: level, password: trimmed, address: address)
        do {
            try await ble.write(frame, kind: .charger)
            appendLog("密码校验（\(level) 级）：\(frame.hexString)")
        } catch {
            pendingAuthLevel = nil
            authError = error.localizedDescription
        }
    }

    // MARK: - 控制（func 51）

    /// 执行控制动作。setVoltage/setCurrent 需带数值（已缩放 raw）。
    func performControl(_ action: ChargerControlAction, rawValue: UInt64? = nil) async {
        guard let ble, ble.isConnected(.charger) else {
            controlToast = "请先连接设备"
            return
        }
        guard currentAuth >= action.requiredLevel else {
            controlToast = "\(action.title) 需要 \(action.requiredLevel) 级权限（当前 \(currentAuth) 级），请先校验密码"
            return
        }
        var extra: [UInt8] = []
        if action == .setVoltage || action == .setCurrent {
            guard let rawValue else {
                controlToast = "缺少数值"
                return
            }
            extra = [UInt8(truncatingIfNeeded: rawValue), UInt8(truncatingIfNeeded: rawValue >> 8)]
        }
        guard let frame = ChargerProtocol.controlFrame(template: action.template, extra: extra, address: address) else {
            controlToast = "指令模板错误"
            return
        }
        pendingControl = action
        do {
            try await ble.write(frame, kind: .charger)
            appendLog("控制 \(action.title)：\(frame.hexString)")
        } catch {
            pendingControl = nil
            appendLog("控制发送失败：\(error.localizedDescription)")
        }
    }

    /// 电源模式设置电压/电流（func 51 22/23，level 5，range 分别 /10 V、/100 A）
    func setPowerOutput(voltage: Double?, current: Double?) async {
        if let voltage {
            await performControl(.setVoltage, rawValue: UInt64(max(0, voltage * 10)))
        }
        if let current {
            await performControl(.setCurrent, rawValue: UInt64(max(0, current * 100)))
        }
    }

    // MARK: - 历史数据

    /// 按页拉取历史监控数据（func 03，寄存器 = 页码；ack 13 返回 8 字节/条）
    func fetchHistory(pages: Int = 3) async {
        guard let ble, ble.isConnected(.charger) else {
            historyStatus = "请先连接设备"
            return
        }
        historyRecords.removeAll()
        historyStatus = "读取中…"
        for page in 0..<max(1, pages) {
            guard !Task.isCancelled else { return }
            do {
                try await ble.write(ChargerProtocol.historyFrame(page: page, address: address), kind: .charger)
                // 页间留间隔，等设备返回再翻页
                try? await Task.sleep(nanoseconds: 300_000_000)
            } catch {
                historyStatus = "读取失败：\(error.localizedDescription)"
                appendLog("历史数据读取失败：\(error.localizedDescription)")
                return
            }
        }
        // 兜底：固件若走旧命令字（mini 程序 ChargerHistoryTools 的 func 86），再发旧帧比对
        do {
            try await ble.write(ChargerProtocol.legacyHistoryFrame(page: 0, pageSize: ChargerCommandConfig.historyPageSize, address: address), kind: .charger)
        } catch {
            appendLog("旧版历史帧发送失败：\(error.localizedDescription)")
        }
    }

    /// 最近一条保护标志位（历史记录或实时帧）
    var latestProtectionFlags: UInt64? {
        if case .protection(let flags)? = historyRecords.last(where: {
            if case .protection = $0 { return true }
            return false
        }) { return flags }
        if let rt = realtime, rt.protectFlags != 0 { return rt.protectFlags }
        return nil
    }

    // MARK: - 调试

    /// 自定义帧：FUNC / 寄存器 / 数据（寄存器小端由协议层统一处理）
    func sendCustomCommand() async {
        guard let ble, ble.isConnected(.charger) else { return }
        let data = Self.bytes(from: customDataHex)
        guard let funcCode = UInt8(customFuncHex.filter { !$0.isWhitespace }, radix: 16),
              let register = UInt16(customRegisterHex.filter { !$0.isWhitespace }, radix: 16) else {
            appendLog("十六进制格式不正确")
            return
        }
        let frame = ChargerProtocol.frame(funcCode: funcCode, register: register, data: data, readLength: data.isEmpty ? 0x94 : 0, address: address)
        do {
            try await ble.write(frame, kind: .charger)
            lastAck = "已发送，等待应答"
            appendLog("自定义指令：\(frame.hexString)")
        } catch {
            appendLog("发送失败：\(error.localizedDescription)")
        }
    }

    private static func bytes(from hex: String) -> [UInt8] {
        let cleaned = hex.filter { !$0.isWhitespace }
        guard cleaned.count % 2 == 0 else { return [] }
        if cleaned.isEmpty { return [] }
        var result: [UInt8] = []
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            guard let value = UInt8(cleaned[index..<next], radix: 16) else { return [] }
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

    /// UI toast 用完后清除
    func clearToast() {
        controlToast = nil
    }

    var isChargerConnected: Bool { ble?.isConnected(.charger) == true }

    /// 写入任意原始字节（用于 gbk-char 盲充组别名等 16 字节长字段）
    func writeRawParameter(register: UInt16, bytes: [UInt8], name: String) async {
        guard let ble, ble.isConnected(.charger) else {
            controlToast = "请先连接设备"
            return
        }
        pendingWriteName = name
        let frame = ChargerProtocol.frame(funcCode: 0x22, register: register, data: bytes, address: address)
        do {
            try await ble.write(frame, kind: .charger)
            appendLog("写入 \(name)：\(frame.hexString)")
        } catch {
            pendingWriteName = nil
            controlToast = "写入失败：\(error.localizedDescription)"
            appendLog("写入 \(name) 失败：\(error.localizedDescription)")
        }
    }

    /// 写入已解析的授权码字节（例如云端下发的 9 级 12 字节授权码）
    func writeAuthCodeBytes(_ bytes: [UInt8], level: Int) async {
        guard let ble, ble.isConnected(.charger) else {
            authError = "请先连接设备"
            return
        }
        let register: UInt16
        switch level {
        case 5: register = 0x016A
        case 9: register = 0x0176
        default: register = 0x014A
        }
        pendingAuthLevel = level
        authError = nil
        let frame = ChargerProtocol.frame(funcCode: ChargerCommandConfig.authFunc, register: register, data: bytes, address: address)
        do {
            try await ble.write(frame, kind: .charger)
            appendLog("云端授权校验（\(level) 级）：\(frame.hexString)")
        } catch {
            pendingAuthLevel = nil
            authError = error.localizedDescription
        }
    }
}
