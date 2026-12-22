import Foundation

/// 保护板 / zx 计量 / 蓝宝计量 共用一套「保护板详情页」。
/// 三类数据源在这里归一成同一个面板模型，页面本身不再关心数据来自哪个协议。
enum BatterySource: Hashable {
    case bms
    case zxMeter
    case blueBabe
    case dlMeter
    case luxingMeter
    case suniuMeter

    var kind: DeviceKind {
        switch self {
        case .bms: return .bms
        case .zxMeter: return .meterZX
        case .blueBabe: return .meterBlueBabe
        case .dlMeter: return .meterDL
        case .luxingMeter: return .meterLuXing
        case .suniuMeter: return .meterSuniu
        }
    }

    /// 页面标题：BMS 就写 BMS，计量模块统一叫计量模块
    var title: String { self == .bms ? "BMS" : "计量模块" }

    var isMeter: Bool { self != .bms }

    /// 单体电压：zx 有保护板帧可读；蓝宝和达锂只给整包数据
    var supportsCells: Bool { self == .bms || self == .zxMeter }

    /// 设备页卡片标题（保留各自名字，避免用户认不出是哪个设备）
    var cardTitle: String { kind.title }
}

// MARK: - 归一化面板数据

struct BatteryPanelData {
    var connected = false
    var isHuangjin = false
    var hasLiveData = true
    var soc: Double = 0
    var flowLabel = "--"
    var remainCapacity: Double = 0
    var fullCapacity: Double = 0
    var typeLabel = "--"
    var cellCount = 0
    var cellVoltages: [Double] = []
    var totalVoltage: Double = 0
    var current: Double = 0
    var power: Int = 0
    var highestCell: Double = 0
    var lowestCell: Double = 0
    var voltageDiff: Double = 0
    var mosTemperature: Int = 0
    var hasMosTemperature = false
    var cellTemperatures: [Int] = []
    var cycleCount = 0
    var soh = 0
    var runningTime: UInt32 = 0
    var dischargeMOS = false
    var chargeMOS = false
    var balancing = false
    /// 保护板告警名；计量模块没有告警位，恒为空
    var alarms: [String] = []
    var rawHex = ""
    /// 计量模块专属参数（序列号/版本/MAC/续航…），进「更多」弹窗
    var extras: [(String, String)] = []

    /// 状态提醒类（充满/放空标志等非故障位）用橙色，其余故障/保护一律红色
    static func isCriticalAlarm(_ name: String) -> Bool {
        let noticeKeywords = ["标志", "SOC低", "储运", "锁状态", "硬件检测"]
        return !noticeKeywords.contains(where: { name.contains($0) })
    }
}

// MARK: - 三类数据源 → 面板数据

extension BatteryPanelData {
    @MainActor
    static func make(source: BatterySource) -> BatteryPanelData {
        var data = BatteryPanelData()
        data.connected = DeviceBLEManager.shared.isConnected(source.kind)
        switch source {
        case .bms: fillFromBMS(&data)
        case .zxMeter: fillFromZX(&data)
        case .blueBabe: fillFromBlueBabe(&data)
        case .dlMeter: fillFromDL(&data)
        case .luxingMeter: fillFromLuXing(&data)
        case .suniuMeter: fillFromSuniu(&data)
        }
        return data
    }

    @MainActor
    private static func fillFromBMS(_ data: inout BatteryPanelData) {
        let store = BMSStore.shared
        data.isHuangjin = DeviceBLEManager.shared.connectedDevice(for: .bms)?.bmsBrand == .huangjin
        if data.isHuangjin {
            data.hasLiveData = store.freshHuangjinRealtime != nil
            if !data.hasLiveData {
                data.flowLabel = store.channelStatus == "黄金锂电读取超时，请重新连接" ? store.channelStatus : "等待有效数据"
                data.typeLabel = "黄金锂电"
                return
            }
        }
        guard let rt = data.isHuangjin ? store.freshHuangjinRealtime : store.realtime else { return }
        data.soc = Double(rt.soc)
        data.flowLabel = rt.flowLabel
        data.remainCapacity = rt.remainingCapacity
        data.fullCapacity = rt.physicalCapacity
        data.typeLabel = rt.typeLabel
        data.cellCount = rt.cellCount
        data.cellVoltages = rt.cellVoltages
        data.totalVoltage = rt.totalVoltage
        data.current = rt.current
        data.power = rt.power
        data.highestCell = rt.highestCell
        data.lowestCell = rt.lowestCell
        data.voltageDiff = rt.voltageDiff
        data.mosTemperature = rt.mosTemperature
        data.hasMosTemperature = rt.hasMosTemperature
        data.cellTemperatures = rt.temperatures
        // 官方公式：循环次数 = ceil(总循环容量Ah ÷ 物理容量Ah)（实测实锤），cycleCapacity 是 Ah 不是次数
        data.cycleCount = rt.cycleCount > 0 ? rt.cycleCount
            : (rt.physicalCapacity > 0 ? Int(ceil(rt.cycleCapacity / rt.physicalCapacity)) : 0)
        data.soh = rt.soh
        data.runningTime = rt.runningTime
        data.dischargeMOS = rt.dischargeMOS == 1
        data.chargeMOS = rt.chargeMOS == 1
        data.balancing = rt.balanceState == 1
        data.rawHex = rt.rawHex
        if !rt.protectNames.isEmpty {
            data.alarms = rt.protectNames
        } else {
            // 告警位先滤掉状态类位（MOS 开/待机/均衡…），否则健康板每帧都报假警
            data.alarms = BMSProtocol.displayWarningNames(rt.warningFlags)
                + BMSProtocol.flagNames(rt.protectFlags, table: BMSProtocol.protectFlags)
        }
    }

    @MainActor
    private static func fillFromZX(_ data: inout BatteryPanelData) {
        let store = ZxMeterStore.shared
        guard let snap = store.snapshot else { return }
        let board = store.bms
        data.soc = Double(snap.soc)
        data.flowLabel = snap.isCharging ? "充电中" : (snap.commOnline ? "通讯中" : "未通讯")
        data.remainCapacity = snap.remainCapacity
        data.fullCapacity = Double(snap.totalCapacity)
        data.typeLabel = snap.carModel.isEmpty ? "zx 计量" : snap.carModel
        data.cellCount = snap.cellCount
        data.totalVoltage = snap.totalVoltage
        data.current = snap.meterCurrent ?? 0
        data.power = Int((snap.meterPower ?? 0).rounded())
        data.cellVoltages = board?.cellVoltages ?? []
        data.highestCell = board?.maxCellVoltage ?? 0
        data.lowestCell = board?.minCellVoltage ?? 0
        data.voltageDiff = board?.diffCellVoltage ?? 0
        data.mosTemperature = board?.mosTemp ?? 0
        data.hasMosTemperature = board != nil
        data.cellTemperatures = board?.cellTemps ?? []
        data.cycleCount = board?.cycles ?? 0
        data.dischargeMOS = board?.dischargeMosOn ?? false
        data.chargeMOS = board?.chargeMosOn ?? false
        data.balancing = false
        data.rawHex = ""
        data.extras = [
            ("固件版本", snap.firmwareVersion.isEmpty ? "--" : snap.firmwareVersion),
            ("软件版本", snap.softwareVersion.isEmpty ? "--" : snap.softwareVersion),
            ("MC 硬件", snap.mcHardware.isEmpty ? "--" : snap.mcHardware),
            ("MC 软件", snap.mcSoftware.isEmpty ? "--" : snap.mcSoftware),
            ("绑定 BMS", snap.protectionBoard.isEmpty ? "--" : snap.protectionBoard),
            ("BMS 名称", snap.bmsName.isEmpty ? "--" : snap.bmsName),
            ("设备 MAC", snap.deviceMac.isEmpty ? "--" : snap.deviceMac),
            ("通讯状态", snap.commOnline ? "在线" : "离线"),
        ]
    }

    @MainActor
    private static func fillFromBlueBabe(_ data: inout BatteryPanelData) {
        let store = BlueBabeMeterStore.shared
        guard let t1 = store.table1 else { return }
        let t2 = store.table2
        data.soc = t1.meterSOC ?? 0
        data.flowLabel = t1.batteryStatus ?? "--"
        data.remainCapacity = t1.remainCapacity ?? 0
        data.fullCapacity = t2?.batteryCapacity ?? 0
        data.typeLabel = t2?.batteryType ?? "蓝宝计量"
        data.cellCount = t2?.batterySeriesCount ?? 0
        data.totalVoltage = t1.totalVoltage ?? 0
        data.current = t1.meterCurrent ?? 0
        data.power = Int((t1.meterPower ?? 0).rounded())
        data.highestCell = t1.highestCellVoltage ?? 0
        data.lowestCell = t1.lowestCellVoltage ?? 0
        data.voltageDiff = t1.voltageDiff ?? 0
        data.mosTemperature = Int((t1.meterTemperature ?? 0).rounded())
        data.hasMosTemperature = t1.meterTemperature != nil
        data.cellTemperatures = t1.meterTemperature.map { [Int($0.rounded())] } ?? []
        data.cycleCount = t2?.batteryCycleCount ?? 0
        data.chargeMOS = (t1.batteryStatus ?? "").contains("充")
        data.dischargeMOS = (t1.batteryStatus ?? "").contains("放")
        data.balancing = false
        data.rawHex = ""
        data.extras = [
            ("序列号", t2?.serialNumber ?? "--"),
            ("硬件版本", t2?.hardwareVersion ?? "--"),
            ("软件版本", t2?.softwareVersion ?? "--"),
            ("设备编码", t2?.deviceCode ?? "--"),
            ("设备 MAC", t1.deviceMac ?? "--"),
            ("电芯并数", t2?.batteryParallelCount.map { String($0) } ?? "--"),
            ("剩余续航", t1.remainingMileage.map { String(format: "%.0f km", $0) } ?? "--"),
            ("回充能量", t1.recoveredEnergy.map { String(format: "%.0f Wh", $0) } ?? "--"),
            ("充电电量", t1.chargeEnergy.map { String(format: "%.0f Wh", $0) } ?? "--"),
            ("放电电量", t1.dischargeEnergy.map { String(format: "%.0f Wh", $0) } ?? "--"),
            ("板端同步 SOC", t1.boardSyncedSoc.map { String(format: "%.1f%%", $0) } ?? "--"),
            ("OCV SOC", t1.ocvSoc.map { String(format: "%.1f%%", $0) } ?? "--"),
        ]
    }

    @MainActor
    private static func fillFromDL(_ data: inout BatteryPanelData) {
        let store = DLMeterStore.shared
        let snap = store.snapshot
        data.soc = snap?.soc ?? 0
        data.flowLabel = snap?.statusText ?? "--"
        data.remainCapacity = snap?.remainCapacity ?? 0
        data.fullCapacity = store.params[0x0A]?.number ?? 0
        data.typeLabel = batteryType(store.params[0x0C]?.number ?? nil)
        data.cellCount = snap?.cellCount ?? 0
        data.totalVoltage = snap?.totalVoltage ?? 0
        data.current = snap?.current ?? 0
        data.power = Int((snap?.power ?? 0).rounded())
        data.mosTemperature = Int((snap?.temperature ?? 0).rounded())
        data.hasMosTemperature = snap?.temperature != nil
        if let temperature = snap?.temperature {
            data.cellTemperatures = [Int(temperature.rounded())]
        }
        data.cycleCount = Int(store.params[0x0B]?.number ?? 0)
        data.chargeMOS = (store.params[0x16]?.number ?? 0) > 0.05
        data.dischargeMOS = (store.params[0x15]?.number ?? 0) > 0.05
        let phaseText: String = {
            switch store.phase {
            case .idle: return "等待握手"
            case .handshaking: return "正在协商密钥"
            case .ready: return "已就绪"
            case .failed(let text): return text
            }
        }()
        data.extras = [
            ("连接进度", phaseText),
            ("原理图", store.schematicName.isEmpty ? "--" : store.schematicName),
            ("硬件版本", store.hardwareVersion.isEmpty ? "--" : store.hardwareVersion),
            ("软件版本", store.softwareVersion.isEmpty ? "--" : store.softwareVersion),
            ("平均电压", format(store.params[0x13]?.number ?? nil, "%.3f V")),
            ("放电电流", format(store.params[0x15]?.number ?? nil, "%.1f A")),
            ("充电电流", format(store.params[0x16]?.number ?? nil, "%.1f A")),
            ("循环次数", format(store.params[0x0B]?.number ?? nil, "%.0f")),
        ]
    }

    @MainActor
    private static func fillFromLuXing(_ data: inout BatteryPanelData) {
        let store = LuXingMeterStore.shared
        let snap = store.snapshot
        data.soc = snap?.soc ?? 0
        data.flowLabel = snap?.statusText ?? "--"
        data.remainCapacity = snap?.remainCapacity ?? 0
        data.typeLabel = "陆行电量计"
        data.cellCount = snap?.cellCount ?? 0
        data.totalVoltage = snap?.totalVoltage ?? 0
        data.current = snap?.current ?? 0
        data.power = Int((snap?.power ?? 0).rounded())
        data.voltageDiff = snap?.voltageDiff ?? 0
        data.highestCell = snap?.highestCell ?? 0
        data.lowestCell = snap?.lowestCell ?? 0
        if let temperature = snap?.temperature {
            data.mosTemperature = Int(temperature.rounded())
            data.hasMosTemperature = true
            data.cellTemperatures = [Int(temperature.rounded())]
        }
        data.cycleCount = store.cycles ?? 0
        data.chargeMOS = (snap?.current ?? 0) > 0.3
        data.dischargeMOS = (snap?.current ?? 0) < -0.3
        data.extras = [
            ("协议", "陆行 EM2APP / EM02 · FC03 · CRC16"),
            ("剩余容量口径", "计算值：SOC × 额定容量，非直接测量"),
        ]
        if let cycles = store.cycles { data.extras.append(("循环次数", "\(cycles)")) }
        if let relay = store.relay {
            data.extras.append(("中继绑定", relay.bound ? "已绑定" : "未绑定"))
            data.extras.append(("中继连接", relay.connected ? "已连接" : "未连接"))
            data.extras.append(("中继品牌", relay.vendor))
            if !relay.name.isEmpty { data.extras.append(("中继名称", relay.name)) }
            if !relay.mac.isEmpty { data.extras.append(("中继 MAC", relay.mac)) }
        }
    }

    @MainActor
    private static func fillFromSuniu(_ data: inout BatteryPanelData) {
        let store = SuniuMeterStore.shared
        guard let t1 = store.table1 else { return }
        let t2 = store.table2
        data.soc = t1.soc
        data.flowLabel = t1.batteryStatus
        data.remainCapacity = t1.remainCapacityAh
        data.fullCapacity = t2?.batteryCapacityAh ?? 0
        data.typeLabel = t2?.batteryType ?? "速牛电量计"
        data.cellCount = t2?.batterySeriesCount ?? 0
        data.totalVoltage = t1.totalVoltage
        data.current = t1.totalCurrent
        data.power = t1.realtimePower
        data.highestCell = t1.highestCell
        data.lowestCell = t1.lowestCell
        data.voltageDiff = t1.voltageDiff
        data.mosTemperature = t1.temperature
        data.hasMosTemperature = true
        data.cellTemperatures = [t1.temperature]
        data.cycleCount = t2?.cycleCount ?? 0
        data.chargeMOS = t1.isCharging
        data.dischargeMOS = t1.isDischarging
        data.extras = [
            ("序列号", t2?.serialNumber.isEmpty == false ? t2!.serialNumber : "--"),
            ("硬件版本", t2?.hardwareVersion.isEmpty == false ? t2!.hardwareVersion : "--"),
            ("软件版本", t2?.softwareVersion.isEmpty == false ? t2!.softwareVersion : "--"),
            ("MCU 版本", t1.mcuVersion.isEmpty ? "--" : t1.mcuVersion),
            ("设备 MAC", t1.deviceMac.isEmpty ? "--" : t1.deviceMac),
            ("电池类型", t2?.batteryType ?? "--"),
            ("电池串数", (t2?.batterySeriesCount ?? 0) > 0 ? "\(t2!.batterySeriesCount) 串" : "--"),
            ("电池容量", t2.flatMap { $0.batteryCapacityAh > 0 ? String(format: "%.1f Ah", $0.batteryCapacityAh) : nil } ?? "--"),
            ("绑定保护板", boardTypeText(t1.boardType)),
            ("绑定设备", t1.boundName.isEmpty ? (t1.boundMac.isEmpty ? "--" : t1.boundMac) : t1.boundName),
            ("剩余续航", t1.remainMileage > 0 ? "\(t1.remainMileage) km" : "--"),
            ("充电电量", String(format: "%.0f Wh", t1.chargeEnergy)),
            ("放电电量", String(format: "%.0f Wh", t1.dischargeEnergy)),
            ("回充能量", String(format: "%.0f Wh", t1.recoveredEnergy)),
            ("百公里耗能", t2.flatMap { $0.consumptionPer100km > 0 ? String(format: "%.2f kWh", $0.consumptionPer100km) : nil } ?? "--"),
            ("匹配码", store.matchCodeText),
        ]
    }

    private static func boardTypeText(_ code: Int) -> String {
        switch code {
        case 1: return "蚂蚁保护板"
        case 2: return "彦阳保护板"
        case 3: return "极空保护板"
        case 4: return "嘉佰达保护板"
        case 5: return "达锂保护板"
        default: return code > 0 ? "协议 \(code)" : "--"
        }
    }

    private static func format(_ value: Double?, _ pattern: String) -> String {
        guard let value else { return "--" }
        return String(format: pattern, value)
    }

    private static func batteryType(_ raw: Double?) -> String {
        switch Int(raw ?? -1) {
        case 0: return "三元锂"
        case 1: return "磷酸铁锂"
        case 2: return "铅酸"
        default: return "达锂计量"
        }
    }
}
