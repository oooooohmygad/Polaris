import Foundation
import Combine

// MARK: - 本富充电器数据源
//
// ESP32 协议：
// - FF11 实时数据：连接即订阅通知（DeviceBLEManager preferredNotify），轮询兜底读
// - FF12 充电配置读 / FF22 配置写（写后回读校验，对齐官方 writeConfigAndVerify 语义）
// - FF14 高级设置读 / 写（风扇/定时充电/恒功率/满电电压）
// - FF29 电源开关（写后回读校验）· FF18 锁定 · FF19 按键禁用（写后回读校验）
// - FF13 电压校准（写 + 订阅通知等应答，系数 768-1280）
// - FF25 主板 ID 读 / FF23 主板 ID 写
@MainActor
final class BenfuChargerStore: ObservableObject {
    @Published private(set) var realtime: BenfuCharger.Realtime?
    @Published private(set) var config: BenfuCharger.Config?
    @Published private(set) var advanced: BenfuCharger.Advanced?
    /// 电源开关状态（FF29 回读；nil=未读）
    @Published private(set) var powerOn: Bool?
    /// 按键禁用状态（FF19 回读；nil=未读）
    @Published private(set) var keyDisabled: Bool?
    @Published private(set) var mainboardID: String?
    /// 广播解析：协议版本 / 固件串 / 主板 ID（发现阶段缓存，iOS 连接后读不到 advertisementData）
    @Published private(set) var advertising: BenfuCharger.Advertisement?
    @Published private(set) var lastCalib: BenfuCharger.CalibResponse?
    @Published private(set) var isPolling = false
    @Published private(set) var isBusy = false
    @Published private(set) var logs: [String] = []
    /// 控制指令执行结果提示
    @Published private(set) var toast: String?

    /// 轮询间隔（秒）。FF11 本身有通知推送，轮询只是兜底刷新
    @Published var pollInterval: TimeInterval = devicePollInterval(
        key: "device.benfuCharger.pollInterval", default: 2.0
    ) {
        didSet {
            let next = setDevicePollInterval(pollInterval, key: "device.benfuCharger.pollInterval")
            if next != pollInterval { pollInterval = next }
        }
    }

    private weak var ble: DeviceBLEManager?
    private var remoteDevice: CloudBoxDevice?
    private var remoteFrames: AnyCancellable?
    private var connected: Bool {
        if let remoteDevice { return CloudBoxStore.shared.supportsGatt(for: remoteDevice) }
        return ble?.isConnected(.chargerBenfu) == true
    }

    private func write(_ data: Data, characteristic: String) async throws {
        if let remoteDevice {
            try await CloudBoxStore.shared.write(data, to: remoteDevice, characteristic: characteristic)
        } else if let ble {
            try await ble.write(data, kind: .chargerBenfu, characteristicID: characteristic, useResponse: true)
        } else {
            throw DeviceBLEError.notConnected
        }
    }

    private func subscribeCalibration() async throws {
        if let remoteDevice {
            try await CloudBoxStore.shared.subscribe("FF13", on: remoteDevice)
        } else if let ble {
            try await ble.subscribeNotify(kind: .chargerBenfu, characteristicID: "FF13")
        } else {
            throw DeviceBLEError.notConnected
        }
    }
    private let pollLoop = DevicePollLoop()
    /// FF13 校准在途（等待通知应答）
    private var pendingCalib: CheckedContinuation<BenfuCharger.CalibResponse, Error>?
    private var calibNotifySubscribed = false
    private var calibrationID: UUID?
    /// 高级设置帧是否 v1.2（23 字节带满电电压），写入时按此决定是否带 maxVoltage
    private var advancedIsV12 = true
    /// 诊断：FF12 读取失败只记一次日志（轮询会反复重试，避免刷屏）
    private var ff12FailLogged = false
    /// 诊断：首帧 FF11 原始 hex（用于比对独有字段，如温度阶段）
    private var ff11RawLogged = false

    func attach(_ ble: DeviceBLEManager) {
        self.ble = ble
        advertising = ble.manufacturerData(for: .chargerBenfu).flatMap(BenfuCharger.parseAdvertisement)
        // FF11 实时通知（连接即推送）
        ble.registerDataHandler("benfuChargerRT", kind: .chargerBenfu, charFilter: "FF11") { [weak self] data in
            Task { @MainActor in
                if let rt = BenfuCharger.Realtime.parse(data) { self?.realtime = rt }
            }
        }
        // FF13 校准应答通知
        ble.registerDataHandler("benfuChargerCalib", kind: .chargerBenfu, charFilter: "FF13") { [weak self] data in
            Task { @MainActor in self?.handleCalibNotify(data) }
        }
        appendLog("本富充电器协议：ESP32（FF11 实时 / FF22 配置 / FF14 高级 / FF29 开关机）")
    }

    func attachRemote(_ device: CloudBoxDevice) {
        remoteDevice = device
        let cloud = CloudBoxStore.shared
        cloud.setDetailVisible(true, device: device)
        remoteFrames = cloud.deviceFrames.sink { [weak self] frame in
            guard frame.deviceID == device.id, let characteristic = frame.characteristic else { return }
            self?.ingest(charKey: characteristic, data: frame.bytes)
        }
    }

    func deactivate() {
        if let remoteDevice {
            CloudBoxStore.shared.setDetailVisible(false, device: remoteDevice)
            remoteFrames = nil
        } else {
            ble?.unregisterDataHandler("benfuChargerRT")
            ble?.unregisterDataHandler("benfuChargerCalib")
        }
        pollLoop.stop()
        isPolling = false
        failPendingCalib(DeviceBLEError.cancelled)
    }

    func startPolling() {
        guard !isPolling else { return }
        isPolling = true
        pollLoop.start(
            interval: { [weak self] in self?.pollInterval ?? 2.0 },
            tick: { [weak self] in await self?.pollOnce() }
        )
    }

    func stopPolling() {
        pollLoop.stop()
        isPolling = false
    }

    func clearCache() {
        realtime = nil
        config = nil
        advanced = nil
        powerOn = nil
        keyDisabled = nil
        mainboardID = nil
        lastCalib = nil
        logs = []
        toast = nil
        calibNotifySubscribed = false
        ff12FailLogged = false
        ff11RawLogged = false
        failPendingCalib(DeviceBLEError.cancelled)
    }

    private func pollOnce() async {
        guard connected else { return }
        // FF11 有通知推送，读一次兜底（无通知能力的固件靠这里刷新）
        await tryRead(kind: "FF11")
        // 配置未回读成功时随轮询补读 FF12（读到即止），保证目标功率/设定值尽快上屏
        if config == nil {
            if await tryRead(kind: "FF12") {
                ff12FailLogged = false
            } else if !ff12FailLogged {
                ff12FailLogged = true
                appendLog("FF12 读取失败（特征无 read/notify 属性或无应答，稍后随轮询重试）")
            }
        }
    }

    /// 读并交对应解析器；返回是否成功
    @discardableResult
    private func tryRead(kind: String) async -> Bool {
        guard connected else { return false }
        do {
            let data: Data
            if let remoteDevice {
                data = try await CloudBoxStore.shared.read(kind, from: remoteDevice)
            } else if let ble {
                data = try await ble.readValue(kind: .chargerBenfu, characteristicID: kind, timeout: 3)
            } else {
                return false
            }
            ingest(charKey: kind, data: data)
            return true
        } catch {
            return false
        }
    }

    /// 按特征键分派原始数据（读回与通知共用）
    private func ingest(charKey: String, data: Data) {
        switch charKey {
        case "FF11":
            if let rt = BenfuCharger.Realtime.parse(data) { realtime = rt }
            if !ff11RawLogged {
                ff11RawLogged = true
                appendLog("FF11 原始帧（\(data.count) 字节）：\(data.hexString)")
            }
        case "FF12":
            if let cfg = BenfuCharger.Config.parse(data) {
                config = cfg
                ff12FailLogged = false
                appendLog("FF12 配置已读取")
            } else {
                appendLog("FF12 配置解析失败（长度 \(data.count)）：\(data.hexString)")
            }
        case "FF14":
            if let adv = BenfuCharger.Advanced.parse(data) {
                advanced = adv
                advancedIsV12 = adv.isV12
                appendLog("FF14 高级设置已读取\(adv.isV12 ? "（v1.2 含满电电压）" : "")")
            } else {
                appendLog("FF14 高级设置解析失败（长度 \(data.count)）")
            }
        case "FF29":
            if let on = BenfuCharger.parseOpcodeResponse(data) { powerOn = on }
        case "FF19":
            if let disabled = BenfuCharger.parseKeyState(data) { keyDisabled = disabled }
        case "FF25":
            if let id = BenfuCharger.parseMainboardID(data) {
                mainboardID = id
                appendLog("FF25 主板ID：\(id)")
            }
        case "FF13":
            handleCalibNotify(data)
        default:
            break
        }
    }

    private func handleCalibNotify(_ data: Data) {
        guard let response = BenfuCharger.CalibResponse.parse(data) else {
            appendLog("FF13 校准应答解析失败")
            return
        }
        lastCalib = response
        pendingCalib?.resume(returning: response)
        pendingCalib = nil
        calibrationID = nil
    }

    private func failPendingCalib(_ error: Error) {
        pendingCalib?.resume(throwing: error)
        pendingCalib = nil
        calibrationID = nil
    }

    // MARK: 读取

    func refreshAll() async {
        guard connected else {
            toast = "请先连接设备"
            return
        }
        isBusy = true
        defer { isBusy = false }
        await tryRead(kind: "FF12")
        try? await Task.sleep(nanoseconds: 150_000_000)
        await tryRead(kind: "FF14")
        try? await Task.sleep(nanoseconds: 150_000_000)
        await tryRead(kind: "FF29")
        try? await Task.sleep(nanoseconds: 150_000_000)
        await tryRead(kind: "FF19")
        try? await Task.sleep(nanoseconds: 150_000_000)
        await tryRead(kind: "FF25")
    }

    // MARK: FF22 充电配置写（写后 1s 回读校验）

    func applyConfig(voltage: Double, current: Double,
                     forceActive: Bool, equalize: Bool,
                     eqVoltage: Double, eqCurrent: Double) async {
        guard connected else {
            toast = "请先连接设备"
            return
        }
        guard config != nil else {
            toast = "请先读取配置"
            return
        }
        let voltageRaw = UInt16(max(0, min(65535, round(voltage * 100))))
        let currentRaw = UInt16(max(0, min(65535, round(current * 100))))
        var aux: UInt8 = 0
        if forceActive { aux |= 0x01 }
        if equalize { aux |= 0x02 }
        let eqVRaw = UInt16(max(0, min(65535, round(eqVoltage * 100))))
        let eqCRaw = UInt16(max(0, min(65535, round(eqCurrent * 100))))
        let frame = BenfuCharger.writeConfigFrame(
            voltageRaw: voltageRaw, currentRaw: currentRaw, auxMode: aux,
            eqVoltageRaw: eqVRaw, eqCurrentRaw: eqCRaw
        )
        isBusy = true
        defer { isBusy = false }
        do {
            try await write(frame, characteristic: "FF22")
            appendLog("FF22 配置写入：\(frame.hexString)")
            // 对齐官方 writeConfigAndVerify：写后等 3s 回读比对
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await tryRead(kind: "FF12")
            if let new = config,
               abs(new.targetVoltage - voltage) <= 0.01,
               abs(new.targetCurrent - current) <= 0.01,
               new.auxMode == aux,
               abs(new.equalizationVoltage - eqVoltage) <= 0.01,
               abs(new.equalizationCurrent - eqCurrent) <= 0.01 {
                toast = "配置写入成功"
            } else {
                toast = "写入已发送，回读未确认（请重试或重连）"
            }
        } catch {
            toast = "写入失败：\(error.localizedDescription)"
            appendLog("FF22 写入失败：\(error.localizedDescription)")
        }
    }

    // MARK: FF14 高级设置写（写后回读校验）

    func applyAdvanced(fanPercent: Int, timerEnabled: Bool,
                       startEpoch: UInt32, stopEpoch: UInt32,
                       constantPower: Bool, constantPowerW: Int,
                       limitCurrent: Double, fullVoltage: Double?) async {
        guard connected else {
            toast = "请先连接设备"
            return
        }
        let frame = BenfuCharger.advancedFrame(
            fanPercent: fanPercent,
            timerEnabled: timerEnabled,
            timestamp: UInt32(Date().timeIntervalSince1970),
            startDelay: startEpoch,
            stopDelay: stopEpoch,
            constantPower: constantPower,
            constantPowerW: UInt16(max(0, min(65535, constantPowerW))),
            limitCurrentRaw: UInt16(max(0, min(65535, round(limitCurrent * 100)))),
            maxVoltageRaw: fullVoltage.map { UInt16(max(0, min(65535, round($0 * 100)))) },
            isV12: advancedIsV12
        )
        isBusy = true
        defer { isBusy = false }
        do {
            try await write(frame, characteristic: "FF14")
            appendLog("FF14 高级设置写入：\(frame.hexString)")
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await tryRead(kind: "FF14")
            if let new = advanced,
               new.fanPercent == fanPercent,
               new.timerEnabled == timerEnabled,
               new.constantPower == constantPower {
                toast = "高级设置写入成功"
            } else {
                toast = "写入已发送，回读未确认"
            }
        } catch {
            toast = "写入失败：\(error.localizedDescription)"
            appendLog("FF14 写入失败：\(error.localizedDescription)")
        }
    }

    // MARK: FF14 风扇单独调节

    /// 风扇独立调节：FF14 是整帧写入（含定时/恒功率字段），必须携带当前已回读的
    /// 高级设置值下发，否则会把设备端定时充电/恒功率配置冲成默认值。
    /// 回读未完成时先读一次 FF14 再写。
    func setFan(_ percent: Int) async {
        guard connected else {
            toast = "请先连接设备"
            return
        }
        if advanced == nil {
            await tryRead(kind: "FF14")
        }
        let adv = advanced
        await applyAdvanced(
            fanPercent: percent,
            timerEnabled: adv?.timerEnabled ?? false,
            startEpoch: adv?.startDelay ?? 0,
            stopEpoch: adv?.stopDelay ?? 0,
            constantPower: adv?.constantPower ?? false,
            constantPowerW: adv?.constantPowerW ?? 0,
            limitCurrent: adv?.limitCurrent ?? 0,
            fullVoltage: adv?.maxVoltage
        )
    }

    // MARK: FF29 电源开关（写后回读校验）

    func setPower(on: Bool) async {
        guard connected else {
            toast = "请先连接设备"
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            try await write(BenfuCharger.opcodeFrame(on: on), characteristic: "FF29")
            appendLog("FF29 电源 \(on ? "开机" : "关机") 已发送")
            try? await Task.sleep(nanoseconds: 600_000_000)
            await tryRead(kind: "FF29")
            if let state = powerOn {
                toast = state == on ? (on ? "已开机" : "已关机") : "开关状态未确认，请重试"
            } else {
                toast = on ? "开机指令已发送" : "关机指令已发送"
            }
        } catch {
            toast = "开关指令失败：\(error.localizedDescription)"
        }
    }

    // MARK: FF18 锁定 / 解锁（无独立回读特征，状态看 FF11 实时帧 isLocked）

    func setLock(_ locked: Bool) async {
        guard connected else {
            toast = "请先连接设备"
            return
        }
        do {
            try await write(BenfuCharger.opcodeFrame(on: !locked), characteristic: "FF18")
            appendLog("FF18 \(locked ? "锁定" : "解锁") 已发送")
            toast = locked ? "锁定指令已发送" : "解锁指令已发送"
        } catch {
            toast = "指令失败：\(error.localizedDescription)"
        }
    }

    // MARK: FF19 按键禁用（写后回读校验）

    func setKeyDisabled(_ disabled: Bool) async {
        guard connected else {
            toast = "请先连接设备"
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            try await write(BenfuCharger.keyFrame(disabled: disabled), characteristic: "FF19")
            appendLog("FF19 按键\(disabled ? "禁用" : "启用") 已发送")
            try? await Task.sleep(nanoseconds: 600_000_000)
            await tryRead(kind: "FF19")
            if let state = keyDisabled {
                toast = state == disabled ? (disabled ? "按键已禁用" : "按键已启用") : "状态未确认，请重试"
            } else {
                toast = "指令已发送"
            }
        } catch {
            toast = "指令失败：\(error.localizedDescription)"
        }
    }

    // MARK: FF13 电压校准（写 + 订阅通知等应答）

    func calibrate(direction: BenfuCharger.CalibrationDirection) async {
        guard connected else {
            toast = "请先连接设备"
            return
        }
        guard !isBusy, pendingCalib == nil else {
            toast = "校准正在进行"
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            if !calibNotifySubscribed {
                try await subscribeCalibration()
                calibNotifySubscribed = true
            }
            let frame = BenfuCharger.calibFrame(direction: direction)
            let id = UUID()
            let response: BenfuCharger.CalibResponse = try await withCheckedThrowingContinuation { cont in
                pendingCalib = cont
                calibrationID = id
                Task { [weak self] in
                    guard let self, self.calibrationID == id else { return }
                    do {
                        try await self.write(frame, characteristic: "FF13")
                        self.appendLog("FF13 校准 \(direction == .increase ? "上调" : "下调")：\(frame.hexString)")
                    } catch {
                        if self.calibrationID == id { self.failPendingCalib(error) }
                        return
                    }
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if self.calibrationID == id { self.failPendingCalib(DeviceBLEError.timeout) }
                }
            }
            lastCalib = response
            switch response.status {
            case .success: toast = "校准成功，系数 \(response.coefficient)"
            case .upperLimit: toast = "校准已达上限（系数 \(response.coefficient)）"
            case .lowerLimit: toast = "校准已达下限（系数 \(response.coefficient)）"
            }
        } catch DeviceBLEError.timeout {
            toast = "等待校准确认超时"
        } catch {
            toast = "校准失败：\(error.localizedDescription)"
        }
    }

    // MARK: FF25/FF23 主板 ID

    func readMainboardID() async {
        guard connected else {
            toast = "请先连接设备"
            return
        }
        await tryRead(kind: "FF25")
        if mainboardID == nil { toast = "主板 ID 读取失败" }
    }

    func writeMainboardID(_ hex: String) async {
        guard connected else {
            toast = "请先连接设备"
            return
        }
        guard let frame = BenfuCharger.mainboardFrame(hexID: hex) else {
            toast = "十六进制格式不正确"
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            try await write(frame, characteristic: "FF23")
            appendLog("FF23 主板ID写入：\(frame.hexString)")
            // 对齐官方语义：写入后最长 12s 轮询 FF25 验证
            var confirmed = false
            for _ in 0..<6 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await tryRead(kind: "FF25")
                if let id = mainboardID,
                   id == hex.replacingOccurrences(of: " ", with: "").uppercased() {
                    confirmed = true
                    break
                }
            }
            toast = confirmed ? "主板 ID 写入成功" : "写入已发送，验证未通过"
        } catch {
            toast = "写入失败：\(error.localizedDescription)"
        }
    }

    // MARK: 日志

    private func appendLog(_ text: String) {
        guard DebugModeStore.isLoggingEnabled else { return }
        logs.append(text)
        if logs.count > 60 { logs.removeFirst(logs.count - 60) }
    }

    func clearToast() {
        toast = nil
    }
}
