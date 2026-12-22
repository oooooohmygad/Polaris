import Foundation
import CoreBluetooth
import Combine
import OSLog

/// 扫描到的车机候选
struct CarKeyCandidate: Identifiable, Equatable {
    let id: UUID
    let name: String
    let rssi: Int?
    let matchesVehicle: Bool
}

/// 管理蓝牙钥匙的连接与首次登记。重连只恢复已有车辆的会话。
@MainActor
final class CarKeyStore: NSObject, ObservableObject {

    static let shared = CarKeyStore()
    private static let logger = Logger(subsystem: "com.qianxu.jihedrive", category: "BluetoothKey")
    private static let legacyIdentifierKey = "ble.car.preferredIdentifier"
    private static let identifiersByVehicleKey = "ble.car.preferredIdentifiersByVIN"

    enum Phase {
        case idle, scanning, connecting, discovering, authenticating, binding, broadcasting, ready, failed

        var isConnecting: Bool {
            self != .idle && self != .ready && self != .failed
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var connectedName = ""
    @Published private(set) var connectionIssue: String?
    @Published private(set) var failedAfterConnecting = false
    @Published private(set) var candidates: [CarKeyCandidate] = []
    @Published private(set) var connectionLog: [String] = []

    // MARK: - 私有

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var cancellingConnections: Set<UUID> = []
    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var frameStream = CarKeyFrameStream()
    private var notificationCount = 0
    private var decodedFrameCount = 0
    private var realtimeLogCount = 0
    private var scanTimer: DispatchWorkItem?
    private var ackTimer: DispatchWorkItem?
    private var realtimeTimer: DispatchWorkItem?
    private var pendingAck: CarKeyCmd?
    private var pendingAckCompletion: ((Bool) -> Void)?
    private var identity: Data?
    private var lastRealtimeAt: Date?
    private var reconnectID: UUID?
    private var waitingForBluetooth = false
    private var attemptedDirectConnection = false
    private var activeVIN: String?
    private var expectedDeviceName: String?
    private var multimediaDeviceName: String?
    private var migratingLegacyPair = false
    private var reconnectOnPowerOn = false

    private var rememberedVehicleID: UUID? {
        guard let activeVIN else { return nil }
        return Self.rememberedIdentifiers[activeVIN].flatMap { UUID(uuidString: $0) }
    }

    private static var rememberedIdentifiers: [String: String] {
        UserDefaults.standard.dictionary(forKey: identifiersByVehicleKey) as? [String: String] ?? [:]
    }

    var hasRememberedVehicle: Bool { rememberedVehicleID != nil }
    var needsBluetoothPermission: Bool { central.state == .unauthorized }

    private var authMaterial: Data?
    /// 认证物料 key/iv（0x5B 挑战应答用，来自云端 encryptInfo）。
    private var authKey: String?
    private var authIV: String?

    // MARK: - 生命周期

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main, options: [
            "CBCentralManagerOptionShowPowerPromptKey": false
        ])
    }

    private func log(_ text: String) {
        guard DebugModeStore.isLoggingEnabled else { return }
        let time = Date().formatted(.dateTime.hour().minute().second())
        connectionLog.append("[\(time)] \(text)")
        if connectionLog.count > 120 { connectionLog.removeFirst() }
        Self.logger.debug("\(text, privacy: .private)")
    }

    func selectVehicle(vin: String?) {
        let vin = vin?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard activeVIN != vin else { return }
        stop()
        activeVIN = vin
        expectedDeviceName = nil
        multimediaDeviceName = nil
        authMaterial = nil
        authKey = nil
        authIV = nil
    }

    /// 蓝牙地址用于匹配广播名。连接和回连使用 Core Bluetooth 的设备标识。
    func updateVehicleInfo(_ info: [String: Any], vin: String) {
        guard WidgetSnapshot.sameVin(vin, activeVIN) else { return }
        let previousName = expectedDeviceName
        if let address = info["bluetoothAddress"] as? String,
           let name = Self.keyDeviceName(from: address) {
            expectedDeviceName = name
        }
        if let multimedia = info["multimediaBluetoothName"] as? String, !multimedia.isEmpty {
            multimediaDeviceName = multimedia
        }
        if previousName != expectedDeviceName, phase == .scanning, reconnectID == nil {
            // 详情晚到时重新收集广播，避免旧筛选漏掉当前车辆。
            scanTimer?.cancel()
            central.stopScan()
            scanForVehicle()
        }
        guard let encryption = info["encryptInfo"] as? [String: Any],
              let key = encryption["key"] as? String, !key.isEmpty,
              let iv = encryption["iv"] as? String, !iv.isEmpty,
              let enc = encryption["encryptValue"] as? String, !enc.isEmpty else {
            authMaterial = nil
            return
        }
        authKey = key
        authIV = iv
        // 0x5A payload（2026-12-21 Z-Link 0.8.23 反汇编实锤）：
        // 官方真实路径 = BikeFrame.encode(0x5A, BikeHandshake.bytesField(1, 物料 protobuf))
        // —— 只发 protobuf 字段 1；官方兜底常量 snapshotFrame = `0A 40 || 64B` 同构印证。
        // encryptValue 是云端预加密的 64 字节凭证（App 侧无任何 AES 加密调用，CCCrypt
        // 仅出现在 reply() 挑战解密），hex 解码后封 field 1 原样下发，勿再拼 key/iv 字符串。
        guard let encBytes = CarKeyProtocol.hexDecode(enc) else {
            log("encryptValue 不是合法 hex（\(enc.count) 字符），认证物料丢弃")
            authMaterial = nil
            return
        }
        authMaterial = CarKeyProtocol.pbBytesField(field: 1, content: encBytes)
    }

    private static func keyDeviceName(from address: String) -> String? {
        let hex = address.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: "")
            .uppercased()
        guard hex.utf8.count == 12, hex.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }),
              hex != "000000000000", hex != "FFFFFFFFFFFF" else { return nil }
        return "CFMOTO-\(hex.suffix(4))"
    }

    // MARK: - 连接流程

    func reconnectRememberedVehicle() {
        guard phase == .idle || phase == .failed else { return }
        if hasRememberedVehicle {
            start()
        } else if expectedDeviceName != nil,
                  let legacy = UserDefaults.standard.string(forKey: Self.legacyIdentifierKey),
                  let identifier = UUID(uuidString: legacy) {
            // 旧版只记了一个 UUID，只有广播名也匹配当前车辆时才迁移。
            startConnection(reconnectID: identifier, migratingLegacyPair: true)
        }
    }

    func start(pairNewKey: Bool = false) {
        guard activeVIN != nil else { return }
        startConnection(reconnectID: pairNewKey ? nil : rememberedVehicleID)
    }

    private func startConnection(reconnectID: UUID?, migratingLegacyPair: Bool = false) {
        guard phase == .idle || phase == .failed else { return }
        if phase == .failed { stop() }
        self.reconnectID = reconnectID
        self.migratingLegacyPair = migratingLegacyPair
        phase = .connecting
        log(reconnectID == nil ? "开始查找车辆以配对" : "开始回连已配对车辆")
        if central.state == .unknown || central.state == .resetting {
            waitingForBluetooth = true
            log("等待 iPhone 蓝牙就绪")
            let timer = DispatchWorkItem { [weak self] in
                guard let self, self.waitingForBluetooth else { return }
                self.failConnection("蓝牙暂时不可用，请稍后重试。")
            }
            ackTimer = timer
            DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: timer)
        } else {
            startWhenBluetoothIsReady()
        }
    }

    private func startWhenBluetoothIsReady() {
        waitingForBluetooth = false
        ackTimer?.cancel()
        ackTimer = nil
        guard central.state == .poweredOn else {
            let message: String
            switch central.state {
            case .unauthorized: message = "请在 App 设置中允许使用蓝牙。"
            case .poweredOff: message = "请在 iPhone 设置中开启蓝牙。"
            default: message = "蓝牙暂时不可用，请稍后重试。"
            }
            failConnection(message)
            return
        }

        if let reconnectID,
           let known = systemConnectedVehicle(id: reconnectID)
                ?? central.retrievePeripherals(withIdentifiers: [reconnectID]).first,
           !migratingLegacyPair || isExpectedDevice(known.name) {
            attemptedDirectConnection = true
            connect(known)
            return
        }
        scanForVehicle()
    }

    private func systemConnectedVehicle(id: UUID) -> CBPeripheral? {
        central.retrieveConnectedPeripherals(withServices: [CBUUID(string: CarKeyGATT.controlService)])
            .first { $0.identifier == id }
    }

    private func scanForVehicle() {
        phase = .scanning
        log("开始扫描车辆广播")
        discoveredPeripherals.removeAll()
        if reconnectID == nil {
            let connected = central.retrieveConnectedPeripherals(withServices: [CBUUID(string: CarKeyGATT.controlService)])
            for device in connected { discoveredPeripherals[device.identifier] = device }
            candidates = connected.map {
                CarKeyCandidate(id: $0.identifier, name: $0.name ?? "车机", rssi: nil,
                                matchesVehicle: isExpectedDevice($0.name))
            }
        }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        let timer = DispatchWorkItem { [weak self] in
            guard let self, self.phase == .scanning else { return }
            self.central.stopScan()
            self.scanTimer = nil
            if let id = self.reconnectID, let device = self.systemConnectedVehicle(id: id),
               !self.migratingLegacyPair || self.isExpectedDevice(device.name) {
                self.connect(device)
                return
            }
            if self.candidates.isEmpty {
                let target = self.reconnectID == nil ? "附近车辆" : "上次配对的车辆"
                self.failConnection("没有找到\(target)的蓝牙信号。请靠近车辆后重试。")
            } else {
                self.log("扫描结束，找到 \(self.candidates.count) 个候选设备")
            }
        }
        scanTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timer)
    }

    /// 用户从扫描列表点选一台车机建链
    func connectCandidate(id: UUID) {
        guard phase == .scanning, reconnectID == nil else { return }
        guard let p = discoveredPeripherals[id], let candidate = candidates.first(where: { $0.id == id }) else {
            failConnection("扫描结果已更新，请重新查找车辆。")
            return
        }
        connect(p, name: candidate.name)
    }

    func stop() {
        let hadAttempt = phase.isConnecting || phase == .ready
        scanTimer?.cancel(); scanTimer = nil
        ackTimer?.cancel(); ackTimer = nil
        realtimeTimer?.cancel(); realtimeTimer = nil
        if central.state == .poweredOn { central.stopScan() }
        if let peripheral, central.state == .poweredOn, peripheral.state != .disconnected,
           cancellingConnections.insert(peripheral.identifier).inserted {
            central.cancelPeripheralConnection(peripheral)
        }
        peripheral = nil
        discoveredPeripherals.removeAll()
        waitingForBluetooth = false
        reconnectID = nil
        migratingLegacyPair = false
        attemptedDirectConnection = false
        candidates.removeAll()
        connectedName = ""
        connectionIssue = nil
        failedAfterConnecting = false
        reconnectOnPowerOn = false
        writeChar = nil
        notifyChar = nil
        frameStream = CarKeyFrameStream()
        notificationCount = 0
        realtimeLogCount = 0
        decodedFrameCount = 0
        pendingAck = nil
        pendingAckCompletion = nil
        lastRealtimeAt = nil
        phase = .idle
        if hadAttempt { log("本次连接已结束") }
    }

    private func failConnection(_ message: String, diagnostic: String? = nil) {
        let reachedKeyService = phase.isConnecting && phase != .scanning && phase != .connecting
        let searchFor = attemptedDirectConnection && central.state == .poweredOn ? reconnectID : nil
        let wasMigrating = migratingLegacyPair
        log("连接异常：\(message)")
        if let diagnostic, diagnostic != message { log("系统信息：\(diagnostic)") }
        stop()
        if let searchFor {
            log("直接回连未完成，改为扫描车辆")
            reconnectID = searchFor
            migratingLegacyPair = wasMigrating
            scanForVehicle()
        } else {
            connectionIssue = message
            failedAfterConnecting = reachedKeyService
            phase = .failed
        }
    }

    private func isExpectedDevice(_ name: String?) -> Bool {
        guard let expectedDeviceName, let name else { return false }
        return name.caseInsensitiveCompare(expectedDeviceName) == .orderedSame
    }

    private func rememberConnectedVehicle() {
        guard let activeVIN, let peripheral else { return }
        var identifiers = Self.rememberedIdentifiers
        identifiers[activeVIN] = peripheral.identifier.uuidString
        UserDefaults.standard.set(identifiers, forKey: Self.identifiersByVehicleKey)
        if UserDefaults.standard.string(forKey: Self.legacyIdentifierKey)
            .flatMap({ UUID(uuidString: $0) }) == peripheral.identifier {
            UserDefaults.standard.removeObject(forKey: Self.legacyIdentifierKey)
        }
    }

    private func connect(_ p: CBPeripheral, name: String? = nil) {
        guard central.state == .poweredOn else {
            failConnection("蓝牙已关闭，请开启后重试。")
            return
        }
        scanTimer?.cancel(); scanTimer = nil
        central.stopScan()
        connectedName = name ?? p.name ?? "车机"
        phase = .connecting
        peripheral = p
        discoveredPeripherals.removeAll()
        candidates.removeAll()
        p.delegate = self
        let timer = DispatchWorkItem { [weak self] in
            guard let self, self.phase == .connecting, self.peripheral === p else { return }
            self.failConnection("iPhone 连接车辆蓝牙超时。请靠近车辆后重试。")
        }
        ackTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timer)
        // 系统已有链路时，当前 App 仍需请求本地连接并等待 didConnect。
        if !cancellingConnections.contains(p.identifier) {
            log("向 iPhone 发起车辆蓝牙连接")
            central.connect(p, options: nil)
        } else {
            log("等待上一轮连接退出")
        }
    }

    private func finishCancellation(of device: CBPeripheral) -> Bool {
        guard cancellingConnections.remove(device.identifier) != nil else { return false }
        if phase == .connecting, let pending = peripheral, pending.identifier == device.identifier,
           central.state == .poweredOn {
            log("上一轮连接已退出，开始回连")
            central.connect(pending, options: nil)
        }
        return true
    }

    private func discoverKeyService(on peripheral: CBPeripheral) {
        ackTimer?.cancel()
        phase = .discovering
        log("iPhone 已建立蓝牙连接，正在读取钥匙服务")
        let timer = DispatchWorkItem { [weak self] in
            guard let self, self.phase == .discovering else { return }
            self.failConnection("读取蓝牙钥匙服务超时。若 iPhone 显示了配对请求，请确认后重试。")
        }
        ackTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timer)
        peripheral.discoverServices([CBUUID(string: CarKeyGATT.controlService)])
    }

    // MARK: - 会话与钥匙登记

    private func authenticate() {
        guard peripheral != nil else { return }
        guard let material = authMaterial else {
            log("当前未取得车辆认证信息")
            continueAfterAuthentication()
            return
        }
        phase = .authenticating
        send(.authRequest, payload: material)
        log("→ 0x5A 认证请求（payload \(material.count)B hex=\(material.hexString)），等 0x5D…")
        waitAck(.authOK, timeout: 8) { [weak self] ok in
            guard let self else { return }
            if ok {
                self.log("← 0x5D 认证通过")
            } else {
                let hasUnrecognizedData = self.frameStream.discardedBytes > 0 || self.frameStream.bufferedBytes > 0
                let message = hasUnrecognizedData
                    ? "蓝牙已连接，但未能读取完整的钥匙认证回复。"
                    : "蓝牙已连接，车辆未确认本次钥匙认证。"
                self.failConnection(message, diagnostic: self.receiveSummary)
                return
            }
            self.continueAfterAuthentication()
        }
    }

    private func continueAfterAuthentication() {
        if reconnectID != nil {
            finish()
        } else {
            beginBind()
        }
    }

    private func beginBind() {
        guard let peripheral else { return }
        phase = .binding
        let id = identity ?? CarKeyProtocol.loadOrCreateIdentity()
        identity = id
        send(.bindKey, payload: id)
        log("→ 0x77 登记蓝牙钥匙（identity \(id.count) 字节）")
        waitAck(.bindAck, timeout: 8) { [weak self] ok in
            guard let self else { return }
            if ok {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self, self.phase == .binding, self.peripheral === peripheral else { return }
                    self.beginHID()
                }
            } else {
                self.failConnection("车辆没有确认钥匙设置，请重试配对。",
                                    diagnostic: "钥匙设置超时，车辆没有返回登记确认。")
            }
        }
    }

    private func beginHID() {
        guard peripheral != nil else { return }
        phase = .broadcasting
        send(.switchHID, payload: CarKeyProtocol.hidBroadcastPayload())
        log("→ 0x78 请求切 HID 广播（broadcast_type=2）")
        waitAck(.hidAck, timeout: 6) { [weak self] ok in
            guard let self else { return }
            if ok {
                self.log("← 0xF8 HID 广播已启用（靠近自动解锁可用）")
                self.rememberConnectedVehicle()
                self.finish()
            } else {
                self.failConnection("车辆未确认感应钥匙配对。若 iPhone 弹出配对请求，请确认后重试。")
            }
        }
    }

    private func finish() {
        if migratingLegacyPair { rememberConnectedVehicle() }
        phase = .ready
        log("车辆蓝牙会话已连接")
        send(.realtimeRequest)
        startRealtimeWatchdog()
    }

    private func startRealtimeWatchdog() {
        realtimeTimer?.cancel()
        let timer = DispatchWorkItem { [weak self] in
            guard let self, self.phase == .ready else { return }
            if let last = self.lastRealtimeAt, Date().timeIntervalSince(last) < 6 {
                self.realtimeTimer?.cancel()
                return
            }
            self.log("30 秒没实时数据，重发 0x7C")
            self.send(.realtimeRequest)
            self.startRealtimeWatchdog()
        }
        realtimeTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: timer)
    }

    // MARK: - 控车

    /// 便捷开机等控车命令：payload 由真机抓包确认后传入。
    /// 未认证时写会被车机以 ATT insufficient encryption 拒绝（Z-Link 日志实证）。
    func sendVehicleCommand(payload: Data) {
        guard phase == .ready else {
            log("钥匙未连接，控车请求未发送")
            return
        }
        // 控车命令帧的 cmd 需真机抓 0x8A 关联命令确认；此处先用 0x8A 的配对写帧通道，
        // 明文 payload 透传，便于真机日志里比对车机回执。
        let frame = CarKeyProtocol.encode(cmd: CarKeyCmd.vehicleEcho.rawValue, payload: payload)
        writeRaw(frame)
        log("→ 控车命令（payload \(payload.count) 字节），等 0x8A 回执")
    }

    // MARK: - 收发

    private func send(_ cmd: CarKeyCmd, payload: Data = Data()) {
        let frame = CarKeyProtocol.encode(cmd: cmd.rawValue, payload: payload)
        writeRaw(frame)
    }

    private func writeRaw(_ frame: Data) {
        guard let peripheral, let writeChar else {
            log("无写入通道，帧丢弃")
            return
        }
        peripheral.writeValue(frame, for: writeChar, type: .withResponse)
    }

    private func waitAck(_ cmd: CarKeyCmd, timeout: TimeInterval, completion: @escaping (Bool) -> Void) {
        ackTimer?.cancel()
        pendingAck = cmd
        pendingAckCompletion = completion
        let timer = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.pendingAck == cmd {
                self.pendingAck = nil
                let done = self.pendingAckCompletion
                self.pendingAckCompletion = nil
                done?(false)
            }
        }
        ackTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: timer)
    }

    private func handleFrame(_ frame: CarKeyFrame) {
        if frame.rawCmd == .realtimeStream {
            lastRealtimeAt = Date()
            // 实时流是 protobuf（字段 1/2/4 字符串、5/6/8 整数，字段 8 映射状态名）。
            // 前几帧 + 每 30 帧采样打印，用于真机比对「锁车 vs 解锁」哪个字段变化。
            realtimeLogCount += 1
            if realtimeLogCount <= 3 || realtimeLogCount % 30 == 0 {
                log("← 0xFD 实时流 #\(realtimeLogCount) \(CarKeyProtocol.parseRealtimeFields(frame.payload))")
            }
        }
        if frame.rawCmd == .vehicleEcho {
            let text = String(data: frame.payload, encoding: .utf8)
            log("← 0x8A 回读 \(frame.payload.count)B hex=\(frame.payload.hexString) utf8=\(text ?? "-")")
        }
        if phase == .authenticating, frame.rawCmd == .authChallenge {
            handleAuthChallenge(frame.payload)
            return
        }
        guard let pending = pendingAck, pending.rawValue == frame.cmd else { return }
        ackTimer?.cancel()
        ackTimer = nil
        pendingAck = nil
        let done = pendingAckCompletion
        pendingAckCompletion = nil
        let accepted = pending != .hidAck || frame.payload.first != 17
        done?(accepted)
    }

    /// 0x5B 密文挑战 → 0x5C 应答（2026-12-21 Z-Link 0.8.23 handle(frame:)@0x10010cb48 +
    /// reply(toChallenge:key:iv:)@0x1000f80e0 全反汇编实锤：0x5B payload 先按 protobuf
    /// 解码取 field1 = 挑战，解密矩阵命中后 0x5C payload = pbBytesField(1, 明文)）。
    private func handleAuthChallenge(_ challenge: Data) {
        log("← 0x5B 挑战 \(challenge.count)B hex=\(challenge.hexString)")
        guard let key = authKey, let iv = authIV else {
            log("  缺 key/iv 认证物料，无法应答")
            return
        }
        guard let hit = CarKeyAuth.reply(toPayload: challenge, key: key, iv: iv) else {
            log("  解密矩阵全败（key \(key.count) 字符 / iv \(iv.count) 字符）")
            return
        }
        log("  解密命中[\(hit.note)] 明文 \(hit.plain.count)B hex=\(hit.plain.hexString)")
        log("  → 0x5C payload=field1 封装 \(hit.framePayload.count)B hex=\(hit.framePayload.hexString)")
        send(.authResponse, payload: hit.framePayload)
    }

    private var receiveSummary: String {
        var text = "收到 \(notificationCount) 次蓝牙通知，解析 \(decodedFrameCount) 帧，"
        + "校验失败 \(frameStream.invalidFrames) 次，丢弃 \(frameStream.discardedBytes) 字节，"
        + "尚有 \(frameStream.bufferedBytes) 字节待拼接"
        if let hex = frameStream.lastInvalidFrameHex {
            text += "；首个无效帧 hex=\(hex)"
        }
        return text
    }
}

// MARK: - CBCentralManagerDelegate

// Central 和它创建的 peripheral 都从初始化时指定的主队列回调。
extension CarKeyStore: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            switch central.state {
            case .poweredOn:
                if waitingForBluetooth {
                    startWhenBluetoothIsReady()
                } else if reconnectOnPowerOn {
                    reconnectOnPowerOn = false
                    reconnectRememberedVehicle()
                }
            case .unknown:
                break
            default:
                cancellingConnections.removeAll()
                if waitingForBluetooth, central.state != .resetting {
                    startWhenBluetoothIsReady()
                } else if !waitingForBluetooth, phase.isConnecting || phase == .ready {
                    let shouldReconnect = hasRememberedVehicle
                        && (central.state == .poweredOff || central.state == .resetting)
                    let message = central.state == .poweredOff
                        ? "请在 iPhone 设置中开启蓝牙。" : "蓝牙暂时不可用，请稍后重试。"
                    failConnection(message)
                    reconnectOnPowerOn = shouldReconnect
                }
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue != false else { return }
        let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let hasKeyService = services.contains(CBUUID(string: CarKeyGATT.controlService))
        let name = advertisedName ?? peripheral.name ?? "车机"
        MainActor.assumeIsolated {
            guard self.phase == .scanning else { return }
            let matches = self.isExpectedDevice(name)
            if let reconnectID = self.reconnectID {
                if peripheral.identifier == reconnectID, !self.migratingLegacyPair || matches {
                    self.connect(peripheral)
                }
                return
            }
            let knownMediaDevice = self.multimediaDeviceName?.caseInsensitiveCompare(name) == .orderedSame
            let legacyName = self.expectedDeviceName == nil && !knownMediaDevice
                && name.localizedCaseInsensitiveContains(CarKeyGATT.advertisePrefix)
            guard matches || hasKeyService || legacyName else { return }
            self.discoveredPeripherals[peripheral.identifier] = peripheral
            let candidate = CarKeyCandidate(id: peripheral.identifier, name: name, rssi: RSSI.intValue,
                                            matchesVehicle: matches)
            if let idx = self.candidates.firstIndex(where: { $0.id == peripheral.identifier }) {
                self.candidates[idx] = candidate
            } else {
                self.candidates.append(candidate)
            }
            self.candidates.sort {
                if $0.matchesVehicle != $1.matchesVehicle { return $0.matchesVehicle }
                return ($0.rssi ?? Int.min) > ($1.rssi ?? Int.min)
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard phase == .connecting, self.peripheral === peripheral,
                  !cancellingConnections.contains(peripheral.identifier) else { return }
            discoverKeyService(on: peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard !finishCancellation(of: peripheral), phase == .connecting,
                  self.peripheral === peripheral, peripheral.state == .disconnected else { return }
            self.peripheral = nil
            let systemError = error.map { $0 as NSError }
            let message: String
            switch (error as? CBError)?.code {
            case .encryptionTimedOut:
                message = "iPhone 与车机的蓝牙加密握手超时，请等待片刻再重连。"
            case .peerRemovedPairingInformation:
                message = "车机已清除配对信息。请在 iPhone 蓝牙设置中忽略这台车机，再重新配对。"
            default:
                message = "车辆未能建立蓝牙连接，请靠近车辆后重试。"
            }
            let diagnostic = systemError.map { "\($0.domain) \($0.code) · \($0.localizedDescription)" }
            failConnection(message, diagnostic: diagnostic)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard !finishCancellation(of: peripheral), self.peripheral === peripheral else { return }
            guard phase != .connecting || peripheral.state == .disconnected else { return }
            self.peripheral = nil
            if phase == .ready, let id = rememberedVehicleID, id == peripheral.identifier {
                log("车辆蓝牙断开，开始自动回连")
                if let error { log("系统信息：\(error.localizedDescription)") }
                stop()
                startConnection(reconnectID: id)
                return
            }
            failConnection("车辆蓝牙连接已断开，请靠近车辆后重试。",
                           diagnostic: error?.localizedDescription)
        }
    }
}

// MARK: - CBPeripheralDelegate

extension CarKeyStore: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard self.phase == .discovering, self.peripheral === peripheral else { return }
            if let error {
                self.failConnection("无法读取车辆的蓝牙服务，请重试。", diagnostic: error.localizedDescription)
                return
            }
            let target = peripheral.services?.first {
                $0.uuid.uuidString.uppercased() == CarKeyGATT.controlService.uppercased()
            }
            guard let service = target else {
                self.failConnection("已连接到\(self.connectedName)。该设备当前未提供蓝牙钥匙服务，请重新扫描。")
                return
            }
            self.log("找到 B354 车控服务，发现特征…")
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard self.phase == .discovering, self.peripheral === peripheral,
                  service.uuid == CBUUID(string: CarKeyGATT.controlService) else { return }
            if let error {
                self.failConnection("无法读取车辆的蓝牙钥匙服务，请重试。", diagnostic: error.localizedDescription)
                return
            }
            let chars = service.characteristics ?? []
            // 反汇编实锤：写=B356、通知=B357；找不到再按属性兜底
            self.writeChar = chars.first { $0.uuid == CBUUID(string: CarKeyGATT.writeChar) }
                ?? chars.first { $0.properties.contains(.write) }
            self.notifyChar = chars.first { $0.uuid == CBUUID(string: CarKeyGATT.notifyChar) }
                ?? chars.first { $0.properties.contains(.notify) }
                ?? chars.first { $0.properties.contains(.indicate) }
            guard self.writeChar != nil, let notify = self.notifyChar else {
                self.failConnection("车辆的蓝牙钥匙服务暂不可用，请重试。")
                return
            }
            self.log("已找到钥匙通信通道，正在订阅车辆回复")
            peripheral.setNotifyValue(true, for: notify)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard self.phase == .discovering, self.peripheral === peripheral,
                  self.notifyChar === characteristic else { return }
            guard error == nil, characteristic.isNotifying else {
                self.failConnection("车辆没有完成蓝牙连接，请重试。", diagnostic: error?.localizedDescription)
                return
            }
            self.ackTimer?.cancel()
            self.ackTimer = nil
            self.attemptedDirectConnection = false
            self.log("已订阅车辆回复")
            // 官方在 adoptControlChannel（写+通知通道确立）时就 rememberTarget，
        // 不等五步走完（Z-Link 0.8.23 反汇编实锤：0x100115e08）。
            // 否则认证失败一次就永远记不住，每次进页面都要重新扫描。
            self.rememberConnectedVehicle()
            self.authenticate()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let error else { return }
        MainActor.assumeIsolated {
            guard self.peripheral === peripheral, self.writeChar === characteristic,
                  self.pendingAck != nil else { return }
            self.failConnection("车辆拒绝了钥匙请求。若 iPhone 弹出配对请求，请确认后重试。",
                                diagnostic: error.localizedDescription)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard self.peripheral === peripheral, self.notifyChar === characteristic else { return }
            if let error {
                self.log("读特征失败：\(error.localizedDescription)")
                return
            }
            guard let value = characteristic.value, !value.isEmpty else { return }
            self.notificationCount += 1
            let firstDiscard = self.frameStream.discardedBytes == 0
            let frames = self.frameStream.append(value)
            self.decodedFrameCount += frames.count
            if firstDiscard, self.frameStream.discardedBytes > 0 {
                self.log("收到无法按当前协议解析的蓝牙数据。\(self.receiveSummary)")
            }
            for frame in frames {
                guard self.peripheral === peripheral else { break }
                self.handleFrame(frame)
            }
        }
    }
}
