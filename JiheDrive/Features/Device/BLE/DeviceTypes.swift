import Foundation
import CoreBluetooth
import SwiftUI

// MARK: - 设备分类

enum DeviceKind: String, CaseIterable, Identifiable {
    case bms
    case shilanLight
    /// 蚂蚁充电机（新协议引擎帧，历史数据 FUNC=86）
    case charger
    /// 本富充电器（BF_Charger_ 广播前缀，ESP32 协议：FF11 实时 / FF22 配置 / FF14 高级 / FF29 开关机）
    case chargerBenfu
    /// 点睛仪表（VTB_EF_ 广播前缀，AB/BA 寄存器协议）
    case dianjingMeter
    /// 速牛灯具（5A A5 TLV 帧，按广播名分 5 种传输通道）
    case lamp
    /// 极核记录仪（实验）：WiFi 直连 192.168.1.254 / 192.168.169.1，不走蓝牙
    case dashcam
    /// zx 计量模块（XDWL 电量显示模块，6A A6 协议）
    case meterZX
    /// 蓝宝计量模块（BlueBabe 电量计，FA 50 Modbus 变体协议）
    case meterBlueBabe
    /// 电岭计量模块（dlkjmk 广播，5A A5 + AES；本地 ECDH 握手优先，服务器换密钥兜底）
    case meterDL
    /// 陆行计量模块（EM2APP / EM02 广播，标准 Modbus FC03 直读，免认证免服务器）
    case meterLuXing
    /// 速牛计量模块（SUNIU-Q 广播，FA 50 Modbus 变体协议，表1 实时 + 表2 设备信息）
    case meterSuniu

    /// 计量模块：与保护板互斥（同一时间只允许一方在线）
    static let meterKinds: Set<DeviceKind> = [.meterZX, .meterBlueBabe, .meterDL, .meterLuXing, .meterSuniu]

    /// 充电器组：蚂蚁 + 本富（两套独立协议，UI 合并成一张卡，连接后按广播名自动分流）
    static let chargerKinds: Set<DeviceKind> = [.charger, .chargerBenfu]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bms: return "保护板"
        case .shilanLight: return "石栏"
        case .charger: return "充电器"
        case .chargerBenfu: return "本富充电"
        case .dianjingMeter: return "点睛仪表"
        case .lamp: return "速牛灯具"
        case .dashcam: return "记录仪"
        case .meterZX: return "zx计量"
        case .meterBlueBabe: return "蓝宝计量"
        case .meterDL: return "电岭计量"
        case .meterLuXing: return "陆行计量"
        case .meterSuniu: return "速牛计量"
        }
    }

    var shortTitle: String {
        switch self {
        case .bms: return "保护板"
        case .shilanLight: return "石栏"
        case .charger: return "充电器"
        case .chargerBenfu: return "本富充电"
        case .dianjingMeter: return "点睛仪表"
        case .lamp: return "速牛灯具"
        case .dashcam: return "记录仪"
        case .meterZX: return "zx计量"
        case .meterBlueBabe: return "蓝宝计量"
        case .meterDL: return "电岭计量"
        case .meterLuXing: return "陆行计量"
        case .meterSuniu: return "速牛计量"
        }
    }

    var detail: String {
        switch self {
        case .bms: return "蚂蚁 / 彦阳 / 极空 / 嘉佰达 / 达锂"
        case .shilanLight: return "石栏协议"
        case .charger: return "蚂蚁充电机"
        case .chargerBenfu: return "本富充电器"
        case .dianjingMeter: return "点睛仪表"
        case .lamp: return "速牛灯具"
        case .dashcam: return "WiFi 直连"
        case .meterZX: return "XDWL 电量显示"
        case .meterBlueBabe: return "BlueBabe 电量计"
        case .meterDL: return "电岭电量计"
        case .meterLuXing: return "EM2APP / EM02 电量计"
        case .meterSuniu: return "SUNIU-Q 电量计"
        }
    }

    /// 开机自动回连策略。点睛仪表 / 速牛灯具默认不自动回连，
    /// 但仍保存名称记忆，设备页点名称会定向扫描并重连。
    var autoReconnectByDefault: Bool {
        switch self {
        case .dianjingMeter, .lamp: return false
        default: return true
        }
    }

    var icon: String {
        switch self {
        case .bms: return "battery.100.bolt"
        case .shilanLight: return "headlight.high.beam"
        case .charger: return "powerplug.fill"
        case .chargerBenfu: return "bolt.fill"
        case .dianjingMeter: return "speedometer"
        case .lamp: return "lightbulb.fill"
        case .dashcam: return "videocam.fill"
        case .meterZX: return "gauge"
        case .meterBlueBabe: return "cpu.fill"
        case .meterDL: return "dial.medium"
        case .meterLuXing: return "gauge.with.needle"
        case .meterSuniu: return "gauge.high"
        }
    }

    /// 设备页主推：保护板 + 石栏 + 充电机 + 仪表 + 灯具 + 记录仪 + 计量模块
    static let primaryKinds: [DeviceKind] = [.bms, .shilanLight, .charger, .chargerBenfu, .dianjingMeter, .lamp, .dashcam, .meterZX, .meterBlueBabe, .meterDL, .meterLuXing, .meterSuniu]

    /// 蓝牙扫描筛选里出现的类型（记录仪走 WiFi 直连，不进蓝牙扫描）
    static let scannableKinds: [DeviceKind] = [.bms, .shilanLight, .charger, .chargerBenfu, .dianjingMeter, .lamp, .meterZX, .meterBlueBabe, .meterDL, .meterLuXing, .meterSuniu]

    /// 各设备类主题色（设备卡 / 扫描列表共用一套视觉语言）
    var accent: Color {
        switch self {
        case .bms: return .green
        case .shilanLight: return .teal
        case .charger: return .orange
        case .chargerBenfu: return .blue
        case .dianjingMeter: return .indigo
        case .lamp: return Color(hex: 0xF59E0B)
        case .dashcam: return Color(hex: 0x8B5CF6)
        case .meterZX: return Color(hex: 0x2BD1A0)
        case .meterBlueBabe: return Color(hex: 0xF2730C)
        case .meterDL: return Color(hex: 0x3B82F6)
        case .meterLuXing: return Color(hex: 0x8B5CF6)
        case .meterSuniu: return Color(hex: 0xF02020)
        }
    }

    /// 蚂蚁广播数据设备类型：
    /// 原始 hex 可能带 FFFF 前缀，之后前两字节小端交换 = 类型码：
    /// 1388=保护板 / 1389=显示器 / 1390=充电机 / 1391=DTU。
    /// iOS 端 CBAdvertisementDataManufacturerDataKey 已把厂商 ID 拆出，
    /// 拿到的 data 通常直接以 9013... 开头；两种形态都兼容。
    static func classify(manufacturerData: Data?) -> DeviceKind? {
        if BMSBrand.looksLikeJikong(manufacturerData: manufacturerData) { return .bms }
        // 本富充电器：厂商段 AA 55 魔数 + 协议版本 + 固件 + 主板ID + CRC16-8005，
        // CRC 命中才判（广播名缺失时兜底识别）
        if let data = manufacturerData, BenfuCharger.parseAdvertisement(data) != nil { return .chargerBenfu }
        guard let data = manufacturerData, data.count >= 2 else { return nil }
        let bytes = [UInt8](data)
        let offset = (bytes[0] == 0xFF && bytes[1] == 0xFF) ? 2 : 0
        guard bytes.count >= offset + 2 else { return nil }
        let typeCode = String(format: "%02X%02X", bytes[offset + 1], bytes[offset])
        switch typeCode {
        case "1388": return .bms
        case "1390": return .charger
        default: return nil
        }
    }

    /// 广播名 / 服务 UUID / 广播数据分类；无法识别则返回 nil（扫描时直接丢弃）
    static func classify(name: String, serviceUUIDs: [CBUUID]?, manufacturerData: Data? = nil) -> DeviceKind? {
        // 蚂蚁系设备优先按广播数据类型码识别（1388=保护板 / 1390=充电机），
        // 充电机广播名多为空，名字规则根本兜不住
        if let mfrKind = classify(manufacturerData: manufacturerData) { return mfrKind }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let upper = trimmed.uppercased()
        // 本富充电器：BF_Charger_ 广播前缀（须在通用 CHARGER 关键字之前判，避免被蚂蚁分支抢占）
        if upper.hasPrefix("BF_CHARGER_") { return .chargerBenfu }
        // 电岭计量：厂商标记 dlkjmk（名字经常是空的或随意）；也认 DL-BMS 名字前缀和「电岭」别名
        if DLMeterProtocol.isDLAdvertisement(manufacturerData) || upper.contains("DLKJMK")
            || trimmed.contains("达锂计量") || trimmed.contains("电岭") || upper.hasPrefix("DL-BMS") {
            return .meterDL
        }
        // 陆行计量模块：EM2APP 广播前缀（carwithin BMSFamily.identify 同款规则）
        if upper.hasPrefix("EM2APP") { return .meterLuXing }
        // 速牛计量模块：SUNIU-Q 广播前缀（速牛灯具同品牌，须在灯具目录识别之前判）
        if upper.contains("SUNIU-Q") { return .meterSuniu }
        // 蓝宝计量模块：BlueBabe 广播名
        if upper.contains("BLUEBABE") || trimmed.contains("蓝宝") { return .meterBlueBabe }
        // zx 计量模块：扫描白名单 ["XDWL", "Simple", "XL", "Simpler"]
        // Simpler-FF07 等 Simple/Simpler 系列必须放行；XL 只认名字前两位
        if upper.contains("XDWL") || upper.contains("SIMPLE") || upper.hasPrefix("XL") { return .meterZX }
        // 石栏：NB- / SL-
        if upper.contains("NB-") || upper.contains("SL-") { return .shilanLight }
        // 点睛仪表：VTB_EF_ 广播前缀
        if upper.hasPrefix("VTB_EF_") { return .dianjingMeter }
        // 充电机：广播名带 CHARGER / 充电 字样（须在 BMS 之前判，避免 ANT 前缀抢占）
        if upper.contains("CHARGER") || trimmed.contains("充电") { return .charger }
        if BMSBrand.detect(name: trimmed, manufacturerData: manufacturerData, serviceUUIDs: serviceUUIDs) != nil {
            return .bms
        }
        // 灯具：产品目录确认制——广播名能最长前缀命中速牛产品目录
        // （369 个前缀）才判为灯具。不能用 LampTransport.detect
        // 兜底判灯：它的 2760/旧认证分支会把任何 ≥7 位无空格名字瞎识别成灯具。
        // 目录未收录的设备仍可在扫描列表里手动按灯具打开。
        if !trimmed.contains(" "), LampCatalog.match(for: trimmed) != nil { return .lamp }
        return nil
    }
}

extension Data {
    var hexString: String { map { String(format: "%02X", $0) }.joined() }
}

extension Array where Element == UInt8 {
    var hexString: String { map { String(format: "%02X", $0) }.joined() }
}

/// 白名单外的广播设备（多为改过名的设备）：扫描列表展示，用户可手动选类型后连接
struct UnrecognizedDevice: Identifiable {
    let id: UUID
    var name: String
    var rssi: Int
}

struct BLEDevice: Identifiable, Hashable {
    let id: UUID
    var name: String
    var rssi: Int
    var kind: DeviceKind
    /// 保护板协议品牌；非 BMS 为 nil
    var bmsBrand: BMSBrand? = nil
    /// 灯具传输通道；非灯具为 nil
    var lampTransport: LampTransport? = nil

    var displayName: String { name.isEmpty ? "未命名设备" : name }
}

enum DeviceBLEError: LocalizedError {
    case bluetoothOff
    case timeout
    case notConnected
    case characteristicMissing
    case cancelled
    case invalidFrame(String)
    case invalidHex

    var errorDescription: String? {
        switch self {
        case .bluetoothOff: return "蓝牙未开启，请在系统设置中打开蓝牙"
        case .timeout: return "蓝牙操作超时"
        case .notConnected: return "设备未连接"
        case .characteristicMissing: return "设备服务或特征不匹配"
        case .cancelled: return "操作已取消"
        case .invalidFrame(let text): return "数据帧无效：\(text)"
        case .invalidHex: return "十六进制格式不正确"
        }
    }
}

/// 蚂蚁 BMS 的三组通信通道
enum BMSChannel: String, CaseIterable, Identifiable {
    case ffe1
    case fff3fff4
    case fff5fff6

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ffe1: return "默认通道 FFE1"
        case .fff3fff4: return "备用通道 A（FFF3/FFF4）"
        case .fff5fff6: return "备用通道 B（FFF5/FFF6）"
        }
    }

    var writeID: String {
        switch self {
        case .ffe1: return "FFE1"
        case .fff3fff4: return "FFF3"
        case .fff5fff6: return "FFF5"
        }
    }

    var notifyID: String {
        switch self {
        case .ffe1: return "FFE1"
        case .fff3fff4: return "FFF4"
        case .fff5fff6: return "FFF6"
        }
    }
}

/// 石栏大灯记忆：用户调好高度后命名保存（本地持久化），列表与详情页共用
struct HeadlightMemoryItem: Codable, Equatable, Identifiable {
    var name: String
    var percent: Int
    var id: String { "\(name)-\(percent)" }
}

enum HeadlightMemory {
    static let key = "device.headlight.memory.items"

    static func load() -> [HeadlightMemoryItem] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let items = try? JSONDecoder().decode([HeadlightMemoryItem].self, from: data) else { return [] }
        return items
    }

    static func save(_ items: [HeadlightMemoryItem]) {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    /// 添加/按名覆盖（同名更新高度），按高度排序
    static func add(name: String, percent: Int) -> [HeadlightMemoryItem] {
        var items = load()
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = clean.isEmpty ? "记忆 \(items.count + 1)" : clean
        let clamped = min(100, max(0, percent))
        items.removeAll { $0.name == finalName }
        items.append(HeadlightMemoryItem(name: finalName, percent: clamped))
        items.sort { $0.percent < $1.percent }
        save(items)
        return items
    }

    static func remove(_ item: HeadlightMemoryItem) -> [HeadlightMemoryItem] {
        var items = load()
        items.removeAll { $0 == item }
        save(items)
        return items
    }
}
