import Foundation
import CoreBluetooth

/// 灯具群控：独立轻量 BLE 链路（自持 CBCentralManager），与主灯（DeviceBLEManager）并行工作。
/// 多台速牛灯具「同色同模式」同步下发：主灯每条指令成功后经 LampStore.mirrorSink 转发到这里，
/// 同一帧广播给所有「已同步」的群控灯。
/// 通道识别（LampTransport）/ 帧协议（LampProtocol）/ 3.5s 模块握手（速调试 SETTLE_MS 同款）与主灯同一套规则。
@MainActor
final class LampGroupStore: NSObject, ObservableObject {

    enum Phase: Equatable {
        case connecting, settling, ready, failed
        var title: String {
            switch self {
            case .connecting: return "连接中"
            case .settling: return "就绪中"
            case .ready: return "已同步"
            case .failed: return "已断开"
            }
        }
    }

    struct GroupLamp: Identifiable {
        let id: UUID
        var name: String
        var transport: LampTransport?
        var productId: Int?
        var phase: Phase = .connecting
        var error: String = ""
        /// 灯具回包回显（同主灯 TLV 规则）
        var echoColor: LampRGBState?
        var echoMode: Int?
        var echoBrightness: Int?
    }

    struct Candidate: Identifiable, Equatable {
        let id: UUID
        /// 蓝牙广播名，连接和通道识别仍用它
        var name: String
        /// 产品目录名，列表上显示这个
        var productName: String
        var rssi: Int
    }

    @Published private(set) var lamps: [GroupLamp] = []
    @Published private(set) var candidates: [Candidate] = []
    @Published private(set) var isScanning = false
    @Published private(set) var powerReady = false

    /// 主灯外设 UUID：扫描列表排除（主灯走 DeviceBLEManager，不重复连接）
    var excludedIDs: Set<UUID> = []

    var readyCount: Int { lamps.filter { $0.phase == .ready }.count }

    private var central: CBCentralManager?
    private var pendingScan = false
    private var scanTimeoutTask: Task<Void, Never>?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var advNames: [UUID: String] = [:]
    private var writeChars: [UUID: CBCharacteristic] = [:]
    private var notifyChars: [UUID: CBCharacteristic] = [:]
    private var decoders: [UUID: LampFrameDecoder] = [:]
    private var writeQueues: [UUID: [Data]] = [:]
    private var writingIDs: Set<UUID> = []
    private var writeTimeouts: [UUID: DispatchWorkItem] = [:]
    private var settleTasks: [UUID: Task<Void, Never>] = [:]
    /// 第一次连接等 MTU 稳定后再开始 3.5s 握手（与主灯同一原因）
    private var linkTasks: [UUID: DispatchWorkItem] = [:]
    private var mtuWatch: [UUID: (baseline: Int, checks: Int)] = [:]
    /// 补订通知失败不再拆掉这盏灯（第一次订阅已经成功）
    private var groupRepair: Set<UUID> = []

    // MARK: - 扫描

    func startScan() {
        ensureCentral()
        guard let central else { return }
        guard central.state == .poweredOn else {
            pendingScan = true
            return
        }
        pendingScan = false
        candidates = []
        isScanning = true
        central.scanForPeripherals(withServices: nil, options: nil)
        scanTimeoutTask?.cancel()
        scanTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled else { return }
            self?.stopScan()
        }
    }

    func stopScan() {
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil
        guard let central, central.state == .poweredOn else {
            isScanning = false
            return
        }
        if isScanning { central.stopScan() }
        isScanning = false
    }

    private func ensureCentral() {
        guard central == nil else { return }
        central = CBCentralManager(
            delegate: self,
            queue: .main,
            options: ["CBCentralManagerOptionShowPowerPromptKey": false]
        )
    }

    // MARK: - 连接管理

    func connect(_ candidate: Candidate) {
        ensureCentral()
        guard let central, central.state == .poweredOn, let p = peripherals[candidate.id] else { return }
        guard !lamps.contains(where: { $0.id == candidate.id }) else { return }
        stopScan()
        lamps.append(GroupLamp(
            id: candidate.id,
            name: candidate.productName,
            transport: LampTransport.detect(name: candidate.name),
            productId: LampCatalog.match(for: candidate.name)?.productId
        ))
        central.connect(p)
    }

    func remove(_ id: UUID) {
        settleTasks[id]?.cancel()
        settleTasks[id] = nil
        linkTasks[id]?.cancel()
        linkTasks[id] = nil
        mtuWatch[id] = nil
        groupRepair.remove(id)
        writeTimeouts[id]?.cancel()
        writeTimeouts[id] = nil
        writeQueues[id] = nil
        writingIDs.remove(id)
        peripherals[id] = nil
        writeChars[id] = nil
        notifyChars[id] = nil
        decoders[id] = nil
        if let central, central.state == .poweredOn,
           let p = central.retrievePeripherals(withIdentifiers: [id]).first {
            central.cancelPeripheralConnection(p)
        }
        lamps.removeAll { $0.id == id }
    }

    func removeAll() {
        for lamp in lamps { remove(lamp.id) }
    }

    // MARK: - 同步下发

    /// 主灯同帧广播：仅转发给「已同步」的群控灯。
    /// 前位置灯二代只认标准校验。主灯是 logo 等 UQ 灯时帧是 UQ 校验，原样转发会被前位置灯丢掉。
    func broadcast(_ data: Data) {
        for lamp in lamps where lamp.phase == .ready {
            let frame: Data
            if let productId = lamp.productId, LampProtocol.frontPositionGen2IDs.contains(productId) {
                frame = LampProtocol.withStandardChecksum(data)
            } else {
                frame = data
            }
            enqueue(lamp.id, frame)
        }
    }

    private func enqueue(_ id: UUID, _ data: Data) {
        writeQueues[id, default: []].append(data)
        pump(id)
    }

    /// 每灯串行写队列：带响应写等 didWrite 回调推进，无响应写直接推进
    private func pump(_ id: UUID) {
        guard !writingIDs.contains(id),
              let queue = writeQueues[id], !queue.isEmpty,
              let p = peripherals[id], p.state == .connected,
              let char = writeChars[id] else { return }
        let frame = writeQueues[id]!.removeFirst()
        // UQ/紧凑无响应写（同主灯规则）；特征只声明无响应属性时也走无响应
        let transport = lamps.first { $0.id == id }?.transport
        let transparent = transport == .uq || transport == .compact
        let useNoResponse = char.properties.contains(.writeWithoutResponse)
            && (transparent || !char.properties.contains(.write))
            || (transparent && char.properties.isEmpty)
        let type: CBCharacteristicWriteType = useNoResponse ? .withoutResponse : .withResponse
        writingIDs.insert(id)
        if type == .withResponse { armWriteTimeout(id) }
        p.writeValue(frame, for: char, type: type)
        if type == .withoutResponse { finishWrite(id) }
    }

    private func armWriteTimeout(_ id: UUID) {
        writeTimeouts[id]?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.finishWrite(id) }
        }
        writeTimeouts[id] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: item)
    }

    private func finishWrite(_ id: UUID) {
        writeTimeouts[id]?.cancel()
        writeTimeouts[id] = nil
        writingIDs.remove(id)
        pump(id)
    }

    private func failLamp(_ id: UUID, _ message: String) {
        settleTasks[id]?.cancel()
        settleTasks[id] = nil
        linkTasks[id]?.cancel()
        linkTasks[id] = nil
        mtuWatch[id] = nil
        groupRepair.remove(id)
        if let index = lamps.firstIndex(where: { $0.id == id }) {
            lamps[index].phase = .failed
            lamps[index].error = message
        }
    }

    /// 订阅之后先等 MTU。第一次连接的交换会复位模块，3.5s 要从交换结束再算。
    private func beginLampLink(_ id: UUID) {
        guard let peripheral = peripherals[id], peripheral.state == .connected else {
            armSettle(id)
            return
        }
        let baseline = peripheral.maximumWriteValueLength(for: .withoutResponse)
        if baseline > 20 {
            resubscribeGroup(id)
            return
        }
        mtuWatch[id] = (baseline, 0)
        scheduleGroupMtu(id)
    }

    private func scheduleGroupMtu(_ id: UUID) {
        let item = DispatchWorkItem { [weak self] in
            self?.pollGroupMtu(id)
        }
        linkTasks[id] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    private func pollGroupMtu(_ id: UUID) {
        guard var watch = mtuWatch[id],
              let peripheral = peripherals[id], peripheral.state == .connected,
              lamps.contains(where: { $0.id == id && $0.phase == .settling }) else { return }
        let now = peripheral.maximumWriteValueLength(for: .withoutResponse)
        watch.checks += 1
        if now != watch.baseline && now > 0 {
            mtuWatch[id] = nil
            let wait = DispatchWorkItem { [weak self] in self?.resubscribeGroup(id) }
            linkTasks[id] = wait
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: wait)
            return
        }
        if watch.checks >= 6 {
            mtuWatch[id] = nil
            resubscribeGroup(id)
            return
        }
        mtuWatch[id] = watch
        scheduleGroupMtu(id)
    }

    private func resubscribeGroup(_ id: UUID) {
        linkTasks[id]?.cancel()
        linkTasks[id] = nil
        mtuWatch[id] = nil
        if let notify = notifyChars[id], let peripheral = peripherals[id], peripheral.state == .connected {
            groupRepair.insert(id)
            peripheral.setNotifyValue(true, for: notify)
        }
        armSettle(id)
    }

    /// 3.5s 模块握手（速调试 SETTLE_MS=3500 同款）：就绪前广播帧会被灯具忽略
    private func armSettle(_ id: UUID) {
        settleTasks[id]?.cancel()
        settleTasks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, let self else { return }
            guard let index = self.lamps.firstIndex(where: { $0.id == id }),
                  self.lamps[index].phase == .settling else { return }
            self.lamps[index].phase = .ready
        }
    }

    /// 回包 TLV → 群控灯回显（颜色 02/80 / 亮度 03/81 / 模式 08/85）
    private func applyEcho(_ id: UUID, command: UInt8, data: [UInt8]) {
        guard let index = lamps.firstIndex(where: { $0.id == id }) else { return }
        switch command {
        case 0x02, 0x80 where data.count >= 3:
            if data.count >= 3 {
                lamps[index].echoColor = LampRGBState(r: Int(data[0]), g: Int(data[1]), b: Int(data[2]))
            }
        case 0x03, 0x81 where data.count >= 1:
            if data.count >= 1 { lamps[index].echoBrightness = Int(data[0]) }
        case 0x08, 0x85 where data.count >= 1:
            if data.count >= 1 { lamps[index].echoMode = Int(data[0]) }
        default:
            break
        }
    }

    /// 传输通道对应的特征 UUID（与 DeviceBLEManager.activeWriteCharacteristic 同一套）
    private func preferredCharIDs(for transport: LampTransport?) -> (write: String, notify: String?) {
        switch transport {
        case .gattFFF0:
            return ("FFF2", "FFF1")
        case .gatt2760:
            return ("00002760-08C2-11E1-9073-0E8AC72E0001", "00002760-08C2-11E1-9073-0E8AC72E0002")
        default:
            return ("FFE1", "FFE2")
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension LampGroupStore: CBCentralManagerDelegate {

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            let poweredOn = central.state == .poweredOn
            self.powerReady = poweredOn
            if poweredOn {
                if self.pendingScan { self.startScan() }
            } else {
                self.pendingScan = false
                self.isScanning = false
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        Task { @MainActor in
            let id = peripheral.identifier
            self.peripherals[id] = peripheral
            let advName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
            if !advName.isEmpty { self.advNames[id] = advName }
            // 只收产品目录能对上的速牛灯。通道规则会把任意 7 位名字收进来，这里不要。
            guard let name = self.advNames[id], !name.isEmpty,
                  let match = LampCatalog.match(for: name),
                  !self.excludedIDs.contains(id),
                  !self.lamps.contains(where: { $0.id == id }) else { return }
            let candidate = Candidate(id: id, name: name, productName: match.productName, rssi: RSSI.intValue)
            if let index = self.candidates.firstIndex(where: { $0.id == id }) {
                self.candidates[index] = candidate
            } else {
                self.candidates.append(candidate)
                if self.candidates.count > 30 { self.candidates.removeFirst(self.candidates.count - 30) }
            }
            self.candidates.sort { $0.rssi > $1.rssi }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            peripheral.delegate = self
            peripheral.discoverServices(nil)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            self.failLamp(peripheral.identifier, error?.localizedDescription ?? "连接失败")
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            self.failLamp(peripheral.identifier, "连接已断开")
        }
    }
}

// MARK: - CBPeripheralDelegate

extension LampGroupStore: CBPeripheralDelegate {

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            guard let services = peripheral.services else { return }
            for service in services { peripheral.discoverCharacteristics(nil, for: service) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor in
            let id = peripheral.identifier
            guard self.writeChars[id] == nil else { return }
            guard let index = self.lamps.firstIndex(where: { $0.id == id }) else { return }
            let chars = service.characteristics ?? []
            let (preferredWrite, preferredNotify) = self.preferredCharIDs(for: self.lamps[index].transport)
            var write = chars.first { DeviceBLEManager.shortUUIDKey($0.uuid) == preferredWrite }
            var notify = preferredNotify.flatMap { pn in
                chars.first { DeviceBLEManager.shortUUIDKey($0.uuid) == pn }
            }
            if write == nil {
                write = chars.first { $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse) }
            }
            if notify == nil {
                notify = chars.first { $0.properties.contains(.notify) || $0.properties.contains(.indicate) }
            }
            guard let writeChar = write else {
                self.failLamp(id, "未找到写入特征")
                return
            }
            self.writeChars[id] = writeChar
            self.notifyChars[id] = notify
            self.decoders[id] = LampFrameDecoder()
            self.lamps[index].phase = .settling
            if let notifyChar = notify {
                peripheral.setNotifyValue(true, for: notifyChar)
            }
            self.beginLampLink(id)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor in
            guard let error else { return }
            if self.groupRepair.contains(peripheral.identifier) { return }
            self.failLamp(peripheral.identifier, "订阅通知失败：\(error.localizedDescription)")
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, value: Data?) {
        guard let value else { return }
        Task { @MainActor in
            let id = peripheral.identifier
            guard let decoder = self.decoders[id] else { return }
            for frame in decoder.feed(value) {
                switch frame.kind {
                case .standard(_, _, let fields):
                    for field in fields { self.applyEcho(id, command: field.command, data: field.data) }
                case .compact(let command, let payload):
                    self.applyEcho(id, command: command, data: payload)
                }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor in
            let id = peripheral.identifier
            if let error {
                self.failLamp(id, "写入失败：\(error.localizedDescription)")
            }
            self.finishWrite(id)
        }
    }
}
