import Foundation

// MARK: - 蚂蚁充电机协议（协议表 charger 3.0.2）
// - BLE/MQTT/SERIAL 统一 packetConfig：prefix=7EC1 / suffix=AA55 / needCrc=true。
//   帧格式：[0x7E, addr] FUNC(1) REG_L REG_H(小端) LEN(1) DATA... CRC_L CRC_H(小端) [0xAA, 0x55]
//   CRC16-Modbus，范围 = addr + FUNC + REG + LEN + DATA（串联子帧的后续段不含 addr）。
// - 命令表（func → ack）：
//   01 读实时数据（ack 11，148 字节）· 02 读设置参数（ack 12）· 03 读充电器日志（ack 13）
//   04 读芯片 ID（ack 14）· 05 读保护次数（ack 15）· 22 写参数（ack 42）
//   23 校验密码权限（ack 43）· 51 充电器控制（ack 61）· 86 蓝牙请求（ack 96）
//   FF 错误应答：00 成功 / 01 权限不够 / 02 数据小于最小值 / 03 数据大于最大值 / 04 地址超限制 / 05 密码错误
// - 批量读（bulkReadCommands，hex=func+regLE+lenBE）：
//   chargerParamBatchRead=01000094（实时 148B）· powerParam=0200001A · chargeParam=021A0070
//   calibrationParam=028A0020 · systemParam=02AA0040 · otherParam=02EA0012 · customParam=02FC0020
//   factoryParam=021002B6 · protectNum=05000014
// - 寄存器偏移换算规则：协议表 reg 字段是「线上两个字节的原序 hex」，
//   线上寄存器小端 → 偏移 = Int(reg[2..<4] + reg[0..<2], 16)。
//   例：实时表最后一条 "9300" → 偏移 0x93=147，len 1 → 148 字节恰好读完。

/// 充电机命令集中配置
enum ChargerCommandConfig {
    /// 默认通讯地址（帧头第二字节）。充电机 packetConfig prefix=7EC1 → 默认 0xC1。
    /// 设备设置过自定义通讯地址时，可在详情页设置里覆盖。
    static let defaultAddress: UInt8 = 0xC1
    /// 读实时数据功能码（ack = realtimeAckFunc）
    static let realtimeReadFunc: UInt8 = 0x01
    static let realtimeAckFunc: UInt8 = 0x11
    static let realtimeRegister: UInt16 = 0x0000
    static let realtimeReadLength: UInt8 = 0x94
    /// 读设置参数（ack 12）
    static let settingsReadFunc: UInt8 = 0x02
    static let settingsAckFunc: UInt8 = 0x12
    /// 读充电器日志（ack 13，寄存器 = 页码）
    static let logReadFunc: UInt8 = 0x03
    static let logAckFunc: UInt8 = 0x13
    /// 读保护次数（ack 15）
    static let protectNumFunc: UInt8 = 0x05
    static let protectNumAckFunc: UInt8 = 0x15
    /// 写参数（ack 42）
    static let writeFunc: UInt8 = 0x22
    static let writeAckFunc: UInt8 = 0x42
    /// 密码权限校验（ack 43）
    static let authFunc: UInt8 = 0x23
    static let authAckFunc: UInt8 = 0x43
    /// 充电器控制（ack 61）
    static let controlFunc: UInt8 = 0x51
    static let controlAckFunc: UInt8 = 0x61
    /// 错误应答
    static let errorFunc: UInt8 = 0xFF
    /// 历史日志每页条数
    static let historyPageSize: UInt8 = 10
}

struct ChargerFrame {
    let funcCode: UInt8
    /// 寄存器地址（小端解析后）
    let register: UInt16
    let data: [UInt8]
    let raw: [UInt8]
}

enum ChargerProtocol {
    /// 组读/写帧。读帧 LEN=读取长度；写帧 LEN=数据长度。
    /// - Parameter address: 通讯地址（帧头第二字节），默认 0xC1
    static func frame(
        funcCode: UInt8,
        register: UInt16,
        data: [UInt8] = [],
        readLength: UInt8 = 0,
        address: UInt8 = ChargerCommandConfig.defaultAddress
    ) -> Data {
        var body: [UInt8] = [
            address,
            funcCode,
            UInt8(register & 0xFF),
            UInt8((register >> 8) & 0xFF),
            data.isEmpty ? readLength : UInt8(min(data.count, 255))
        ]
        body.append(contentsOf: data)
        // CRC 范围 = addr + FUNC + REG + LEN + DATA（ProtocolBasic.packageCommand：prefix 去掉首字节 0x7E）
        let crc = BMSProtocol.crc16(body)
        // 新引擎 CRC 小端（低字节在前）
        let raw: [UInt8] = [0x7E] + body + [UInt8(crc & 0xFF), UInt8(crc >> 8), 0xAA, 0x55]
        return Data(raw)
    }

    /// 实时数据读帧（func 01，寄存器 0x0000，长度 0x94=148 字节，ack=0x11）
    static func realtimeFrame(address: UInt8 = ChargerCommandConfig.defaultAddress) -> Data {
        frame(
            funcCode: ChargerCommandConfig.realtimeReadFunc,
            register: ChargerCommandConfig.realtimeRegister,
            readLength: ChargerCommandConfig.realtimeReadLength,
            address: address
        )
    }

    /// 设置参数块读帧（func 02；ack=0x12）。block 用 ChargerSettingsBlock 定义。
    static func settingsFrame(block: ChargerSettingsBlock, address: UInt8 = ChargerCommandConfig.defaultAddress) -> Data {
        frame(funcCode: ChargerCommandConfig.settingsReadFunc, register: block.start,
              readLength: UInt8(block.length), address: address)
    }

    /// 保护次数读帧（func 05，寄存器 0x0000，长度 0x14=20 字节，ack=0x15）
    static func protectNumFrame(address: UInt8 = ChargerCommandConfig.defaultAddress) -> Data {
        frame(funcCode: ChargerCommandConfig.protectNumFunc, register: 0x0000,
              readLength: 0x14, address: address)
    }

    /// 历史日志读帧（func 03，寄存器 = 页码小端，LEN=0；ack=0x13 返回 8 字节/条记录）
    static func historyFrame(page: Int, address: UInt8 = ChargerCommandConfig.defaultAddress) -> Data {
        frame(funcCode: ChargerCommandConfig.logReadFunc, register: UInt16(page), readLength: 0, address: address)
    }

    /// 旧版兼容：mini 程序 ChargerHistoryTools 曾用 func 0x86（页大小+起始序号）读历史。
    /// 若设备固件走旧命令字，保留这条路径做联调比对。
    static func legacyHistoryFrame(page: Int, pageSize: UInt8, address: UInt8 = ChargerCommandConfig.defaultAddress) -> Data {
        let start = UInt16(page * Int(pageSize) + 1)
        let payload: [UInt8] = [
            pageSize,
            UInt8(start & 0xFF),
            UInt8((start >> 8) & 0xFF)
        ]
        return frame(funcCode: 0x86, register: 0x0000, data: payload, address: address)
    }

    /// 写参数帧（func 22）。value 按寄存器定义缩放（raw = value × range）后小端写入。
    static func writeFrame(register: UInt16, rawValue: UInt64, length: Int,
                           address: UInt8 = ChargerCommandConfig.defaultAddress) -> Data {
        var payload: [UInt8] = []
        for i in 0..<max(0, min(length, 8)) {
            payload.append(UInt8(truncatingIfNeeded: rawValue >> (8 * UInt64(i))))
        }
        return frame(funcCode: ChargerCommandConfig.writeFunc, register: register,
                     data: payload, address: address)
    }

    /// 密码权限校验帧（func 23）。
    /// 1~4 级：8 字节密码（如 "234A0108"）；5 级 / 9 级：12 字节（"236A010C" / "2376010C"）。
    static func authFrame(level: Int, password: String,
                          address: UInt8 = ChargerCommandConfig.defaultAddress) -> Data {
        let targetLen = level >= 5 ? 12 : 8
        let raw = authCodeBytes(from: password) ?? Array(password.utf8.prefix(targetLen))
        let bytes = raw.count >= targetLen ? Array(raw.prefix(targetLen)) : raw + Array(repeating: 0, count: targetLen - raw.count)
        let register: UInt16
        switch level {
        case 1: register = 0x014A   // 线上 reg 字节 4A 01
        case 2: register = 0x0152
        case 3: register = 0x015A
        case 4: register = 0x0162
        case 5: register = 0x016A
        case 9: register = 0x0176   // 9 级（root）
        default: register = 0x014A
        }
        return frame(funcCode: ChargerCommandConfig.authFunc, register: register,
                     data: bytes, address: address)
    }

    /// 官方授权码格式：点分十进制 12 字节（服务端 randomAuth9 返回 "n.n.n..."，官方按 "." 拆成 Uint8Array(12)）。
    /// 兼容 24 位 hex；普通 ASCII 密码返回 nil，调用方回落 utf8。
    static func authCodeBytes(from text: String) -> [UInt8]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains(".") {
            let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
            let bytes = parts.compactMap { UInt8($0) }
            guard parts.count == 12, bytes.count == 12 else { return nil }
            return bytes
        }
        if trimmed.count == 24 {
            var bytes: [UInt8] = []
            var index = trimmed.startIndex
            while index < trimmed.endIndex {
                let next = trimmed.index(index, offsetBy: 2)
                guard let byte = UInt8(trimmed[index..<next], radix: 16) else { return nil }
                bytes.append(byte)
                index = next
            }
            return bytes
        }
        return nil
    }

    /// 控制帧（func 51）。template 是协议表的 8 位 hex（func + regLE2 + len2），
    /// 其中 reg 两个字节即线上字节序（如 openCharging="51030000" → reg=0x0003）。
    static func controlFrame(template: String, extra: [UInt8] = [],
                             address: UInt8 = ChargerCommandConfig.defaultAddress) -> Data? {
        let hex = template.filter { !$0.isWhitespace }
        guard hex.count >= 8,
              let funcCode = UInt8(hex.prefix(2), radix: 16),
              let regLo = UInt8(hex[hex.index(hex.startIndex, offsetBy: 2)..<hex.index(hex.startIndex, offsetBy: 4)], radix: 16),
              let regHi = UInt8(hex[hex.index(hex.startIndex, offsetBy: 4)..<hex.index(hex.startIndex, offsetBy: 6)], radix: 16) else { return nil }
        let register = UInt16(regLo) | (UInt16(regHi) << 8)
        var payload = extra
        if payload.isEmpty, hex.count >= 8 {
            // 无 {n} 占位（如 "51030000"）：第 7~8 位是长度字段的重复，DATA 为空
            payload = []
        }
        return frame(funcCode: funcCode, register: register, data: payload, address: address)
    }

    // MARK: - 寄存器解码

    /// 小端解码一个数值。signed 类型（short）按补码处理；uint64 直接返回（≤2^53 时无损）。
    static func decodeValue(_ bytes: [UInt8], offset: Int, length: Int, signed: Bool) -> Double? {
        guard offset >= 0, length > 0, offset + length <= bytes.count else { return nil }
        var raw: UInt64 = 0
        for i in 0..<length { raw |= UInt64(bytes[offset + i]) << (8 * UInt64(i)) }
        if signed {
            switch length {
            case 1: return Double(Int8(truncatingIfNeeded: raw))
            case 2: return Double(Int16(truncatingIfNeeded: raw))
            case 4: return Double(Int32(truncatingIfNeeded: raw))
            case 8: return Double(Int64(bitPattern: raw))
            default: return nil
            }
        }
        return Double(raw)
    }

    /// 寄存器字段解码：raw ÷ range（range=0 视为 1）
    static func decodeField(_ def: ChargerRegDef, in data: [UInt8], baseOffset: Int = 0) -> Double? {
        guard let raw = decodeValue(data, offset: baseOffset + def.offset,
                                    length: def.length, signed: def.signed) else { return nil }
        let range = def.range > 0 ? def.range : 1
        return raw / range
    }
}

// MARK: - 寄存器定义

struct ChargerRegDef {
    /// 数据在响应 payload 中的字节偏移（协议表 reg 字段小端换算）
    let offset: Int
    let length: Int
    let range: Double
    let signed: Bool
    let key: String
    let name: String
    let unit: String

    init(_ offset: Int, _ length: Int, _ range: Double, signed: Bool = false,
         _ key: String, _ name: String, _ unit: String = "") {
        self.offset = offset
        self.length = length
        self.range = range
        self.signed = signed
        self.key = key
        self.name = name
        self.unit = unit
    }
}

/// 充电机寄存器表命名空间
enum ChargerRealtimeTable {}

/// 实时数据表（reportDefine[11]，62 条；batch read 01000094 → 148 字节全覆盖）
/// 实时帧 0x11 全字段，顺序即协议顺序。
extension ChargerRealtimeTable {
    static let realtime: [ChargerRegDef] = [
        ChargerRegDef(0x00, 1, 1, "currentAuthRead", "当前权限"),
        ChargerRegDef(0x01, 1, 1, "workingStatusRead", "工作状态"),
        ChargerRegDef(0x04, 8, 1, "protectionFlagRead", "保护表示位"),
        ChargerRegDef(0x0C, 8, 1, "promptFlagRead", "提示标识位"),
        ChargerRegDef(0x14, 8, 1, "pushFlagRead", "推送标识位"),
        ChargerRegDef(0x1C, 2, 10, "inputVoltageRead", "输入电压", "V"),
        ChargerRegDef(0x1E, 2, 100, "inputCurrentRead", "输入电流", "A"),
        ChargerRegDef(0x20, 2, 10, "inputFrequencyRead", "输入频率", "Hz"),
        ChargerRegDef(0x22, 2, 1, "inputPowerRead", "输入功率", "W"),
        ChargerRegDef(0x24, 2, 100, "powerFactorRead", "功率因素", "PF"),
        ChargerRegDef(0x26, 2, 100, "thdRead", "THD", "%"),
        ChargerRegDef(0x28, 2, 1, "setPowerRead", "设定功率", "W"),
        ChargerRegDef(0x2E, 2, 10, "busVoltageRead", "母线电压", "V"),
        ChargerRegDef(0x30, 2, 10, "outputVoltageRead", "输出电压", "V"),
        ChargerRegDef(0x32, 2, 100, "outputCurrentRead", "输出电流", "A"),
        ChargerRegDef(0x34, 2, 1, "outputPowerRead", "输出功率", "W"),
        ChargerRegDef(0x36, 2, 10, signed: true, "portVoltageRead", "端口电压", "V"),
        ChargerRegDef(0x38, 2, 1, "lineResistanceRead", "线路内阻", "Ω"),
        ChargerRegDef(0x3A, 2, 1, "chargingModeRead", "充电模式"),
        ChargerRegDef(0x3C, 2, 1, "workStageRead", "工作阶段"),
        ChargerRegDef(0x40, 2, 1, signed: true, "ambientTemperatureRead", "环境温度", "℃"),
        ChargerRegDef(0x42, 2, 1, signed: true, "shellTemperatureRead", "外壳温度", "℃"),
        ChargerRegDef(0x44, 2, 1, signed: true, "transformerTemperatureRead", "变压器温度", "℃"),
        ChargerRegDef(0x46, 2, 1, signed: true, "llcmosTemperatureRead", "LLCMOS温度", "℃"),
        ChargerRegDef(0x48, 2, 1, signed: true, "pfcmosTemperatureRead", "PFCMOS温度", "℃"),
        ChargerRegDef(0x4A, 2, 1, signed: true, "rectifierBridgeTemperatureRead", "整流桥温度", "℃"),
        ChargerRegDef(0x50, 4, 1, "cumulativeWorkingTimeRead", "累计工作时间", "S"),
        ChargerRegDef(0x54, 4, 1, "cumulativeChargingTimeRead", "累计充电时间", "S"),
        ChargerRegDef(0x58, 4, 1000, "cumulativeChargingCapacityRead", "累计充电容量", "Ah"),
        ChargerRegDef(0x5C, 4, 1, "thisWorkingTimeRead", "本次工作时间", "S"),
        ChargerRegDef(0x60, 4, 1, "thisChargingTimeRead", "本次充电时间", "S"),
        ChargerRegDef(0x64, 4, 1000, "thisChargingCapacityRead", "本次充电容量", "Ah"),
        ChargerRegDef(0x68, 2, 1, "fanSpeedRead", "风扇转速", "RPM"),
        ChargerRegDef(0x6A, 2, 10, "llcFrequencyRead", "LLC频率", "KHz"),
        ChargerRegDef(0x6C, 2, 1, "workingEfficiencyRead", "工作效率", "%"),
        ChargerRegDef(0x6E, 2, 1000, "maxVoltageRead", "最高单体电压", "V"),
        ChargerRegDef(0x70, 2, 1000, "minVoltageRead", "最低单体电压", "V"),
        ChargerRegDef(0x72, 2, 10, "batteryVoltageRead", "电池电压", "V"),
        ChargerRegDef(0x74, 2, 10, signed: true, "batteryCurrentRead", "电池电流", "A"),
        ChargerRegDef(0x76, 2, 1, signed: true, "batteryTemperatureRead", "电池温度", "℃"),
        ChargerRegDef(0x78, 2, 1, "batteryHighestCellRead", "电池最高单体", "C"),
        ChargerRegDef(0x7A, 2, 1, "batteryLowestCellRead", "电池最低单体", "C"),
        ChargerRegDef(0x7C, 2, 1, "batterySOCRead", "电池SOC", "%"),
        ChargerRegDef(0x7E, 2, 10, "requestCurrentRead", "请求电流", "A"),
        ChargerRegDef(0x80, 2, 10, "requestVoltageRead", "请求电压", "V"),
        ChargerRegDef(0x82, 2, 1, "controlStatusRead", "控制状态"),
        ChargerRegDef(0x84, 2, 1, "baterryNumRead", "电池串数", "C"),
        ChargerRegDef(0x86, 2, 1, "chargeTimeRead", "剩余充电时间", "min"),
        ChargerRegDef(0x88, 1, 1, "bsStateRead", "电池状态"),
        ChargerRegDef(0x8A, 2, 1, "bsType", "电芯类型"),
        ChargerRegDef(0x8C, 2, 10, "currentSetVol", "电源模式设置电压", "V"),
        ChargerRegDef(0x8E, 2, 100, "currentSetCurrent", "电源模式设置电流", "A"),
        ChargerRegDef(0x90, 2, 1, "delayChargerTime", "延时充电倒计时", "min"),
        ChargerRegDef(0x92, 1, 1, "setMode", "设置模式"),
        ChargerRegDef(0x93, 1, 1, "checkSelfFlag", "自检标识"),
    ]
}

/// 设置参数块（func 02 批量读；offset 为相对「寄存器 0x0000」的全局偏移）
struct ChargerSettingsBlock {
    let key: String
    let title: String
    /// 起始寄存器（小端值）
    let start: UInt16
    /// 读取字节数
    let length: Int

    /// powerParam=0200001A：电源参数（输出电压/保护/限流/限功率）
    static let power = ChargerSettingsBlock(key: "powerParam", title: "电源参数", start: 0x0000, length: 0x1A)
    /// chargeParam=021A0070：充电参数（模式/三段五段/盲充 1-3 + 单体组）
    static let charge = ChargerSettingsBlock(key: "chargeParam", title: "充电参数", start: 0x001A, length: 0x70)
    /// calibrationParam=028A0020：校准参数
    static let calibration = ChargerSettingsBlock(key: "calibrationParam", title: "校准参数", start: 0x008A, length: 0x20)
    /// systemParam=02AA0040：系统参数
    static let system = ChargerSettingsBlock(key: "systemParam", title: "系统参数", start: 0x00AA, length: 0x40)
    /// otherParam=02EA0012：电池激活参数
    static let activation = ChargerSettingsBlock(key: "otherParam", title: "电池激活参数", start: 0x00EA, length: 0x12)
    /// customParam=02FC0020：自定义参数
    static let custom = ChargerSettingsBlock(key: "customParam", title: "自定义参数", start: 0x00FC, length: 0x20)
    /// factoryParam=021002B6：设备与厂家参数
    static let factory = ChargerSettingsBlock(key: "factoryParam", title: "设备与厂家参数", start: 0x0210, length: 0xB6)
}

/// 电源参数段（reportDefine[12] off 0..0x19，13 × uint16）
extension ChargerRealtimeTable {
    static let powerParams: [ChargerRegDef] = [
        ChargerRegDef(0x00, 2, 10, "outputVoltage", "输出电压", "V"),
        ChargerRegDef(0x02, 2, 10, "outputOverVoltageProtection", "输出过压保护", "V"),
        ChargerRegDef(0x04, 2, 10, "outputUnderVoltageProtection", "输出欠压保护", "V"),
        ChargerRegDef(0x06, 2, 100, "outputCurrentLimit", "输出限流", "A"),
        ChargerRegDef(0x08, 2, 100, "outputOverCurrentProtection", "输出过流保护", "A"),
        ChargerRegDef(0x0A, 2, 1, "outputOverCurrentDelay", "输出过流延时", "20us"),
        ChargerRegDef(0x0C, 2, 1, "outputPowerLimit", "输出限功率", "W"),
        ChargerRegDef(0x0E, 2, 1, "outputOverPowerProtection", "输出过功率保护", "W"),
        ChargerRegDef(0x10, 2, 1, "outputOverPowerDelay", "输出过功率延时", "20us"),
    ]
}

/// 盲充参数组（reportDefine[12]；组 1/2/3 为整车模式，组 4 为单体模式）
struct ChargerStageParamGroup {
    let index: Int
    let title: String
    let defs: [ChargerRegDef]
}

extension ChargerStageParamGroup {
    /// 每组 12 个字段，组内相对偏移 0/2/4/5/6/8/10/12/14/16/18/20（组1 起点 30，组2 56，组3 82，单体组 112）
    static func group(_ index: Int, title: String, base: Int) -> ChargerStageParamGroup {
        ChargerStageParamGroup(index: index, title: title, defs: [
            ChargerRegDef(base + 0, 2, 10, "quickVoltage\(index)", "快充模式电压", "V"),
            ChargerRegDef(base + 2, 2, 1, "quickCurrent\(index)", "最大功率", "W"),
            ChargerRegDef(base + 4, 1, 1, "chargeConfig\(index)", "充电配置"),
            ChargerRegDef(base + 5, 1, 1, "constantVoltage\(index)", "复充次数"),
            ChargerRegDef(base + 6, 2, 100, "stopCurrent\(index)", "停止电流", "A"),
            ChargerRegDef(base + 8, 2, 10, "constantCurrent2Voltage\(index)", "恒流2电压", "V"),
            ChargerRegDef(base + 10, 2, 100, "constantCurrent2Current\(index)", "恒流2电流", "A"),
            ChargerRegDef(base + 12, 2, 10, "fastChargeVoltage\(index)", "快充电压", "V"),
            ChargerRegDef(base + 14, 2, 100, "fastChargeCurrent\(index)", "快充电流", "A"),
            ChargerRegDef(base + 16, 2, 10, "constantCurrent1Voltage\(index)", "恒流1电压", "V"),
            ChargerRegDef(base + 18, 2, 100, "constantCurrent1Current\(index)", "恒流1电流", "A"),
            ChargerRegDef(base + 20, 2, 10, "prechargeVoltage\(index)", "预充电压", "V"),
            ChargerRegDef(base + 22, 2, 100, "prechargeCurrent\(index)", "预充电流", "A"),
            ChargerRegDef(base + 24, 2, 1, "maxStartupTime\(index)", "最大开机时间", "S"),
        ])
    }

    static let stage1 = group(1, title: "盲充参数 1", base: 30)
    static let stage2 = group(2, title: "盲充参数 2", base: 56)
    static let stage3 = group(3, title: "盲充参数 3", base: 82)
    /// 单体组（蓝牙单体模式）在协议表里字段名带「单体」前缀，range 与整车组不同（电压 /100）
    static let monomer = ChargerStageParamGroup(index: 4, title: "单体参数（蓝牙单体模式）", defs: [
        ChargerRegDef(112, 1, 1, "chargeConfig4", "充电配置"),
        ChargerRegDef(113, 1, 1, "constantVoltage4", "复充次数"),
        ChargerRegDef(114, 2, 100, "stopCurrent4", "单体停止电流", "A"),
        ChargerRegDef(116, 2, 100, "constantCurrent2Voltage4", "单体恒流2电压", "V"),
        ChargerRegDef(118, 2, 100, "constantCurrent2Current4", "单体恒流2电流", "A"),
        ChargerRegDef(120, 2, 100, "fastChargeVoltage4", "单体快充电压", "V"),
        ChargerRegDef(122, 2, 100, "fastChargeCurrent4", "单体快充电流", "A"),
        ChargerRegDef(124, 2, 100, "constantCurrent1Voltage4", "单体恒流1电压", "V"),
        ChargerRegDef(126, 2, 100, "constantCurrent1Current4", "单体恒流1电流", "A"),
        ChargerRegDef(128, 2, 100, "prechargeVoltage4", "单体预充电压", "V"),
        ChargerRegDef(130, 2, 100, "prechargeCurrent4", "单体预充电流", "A"),
        ChargerRegDef(132, 2, 1, "maxStartupTime4", "最大开机时间", "S"),
    ])

    static let all: [ChargerStageParamGroup] = [.stage1, .stage2, .stage3, .monomer]
}

/// 充电模式 / 充电设置寄存器（写参数用，func 22）
extension ChargerRealtimeTable {
    /// chargingMode=221A0002（offset 26，level 5）
    static let chargingModeDef = ChargerRegDef(26, 2, 1, "chargingMode", "充电模式")
    /// chargingSetting=221C0002（offset 28，level 5；三段/五段）
    static let chargingSettingDef = ChargerRegDef(28, 2, 1, "chargingSetting", "充电设置")
    /// closeCurrent=021C...（offset 136，range /100，A）
    static let closeCurrentDef = ChargerRegDef(136, 2, 100, "closeCurrent", "关机电流", "A")
}

/// 充电器控制动作（sendCommands func 51 全表摘录；level 为所需权限等级）
enum ChargerControlAction: String, CaseIterable, Identifiable {
    case openCharging
    case closeCharging
    case openOutput
    case closeOutput
    case saveApplication
    case faultClear
    case restartPower
    case restoreFactorySettings
    case activeBs
    case setVoltage
    case setCurrent
    case checkSelf

    var id: String { rawValue }

    /// 协议表 hex 模板（func + regLE + len；{n} 表示带 n 字节数据）
    var template: String {
        switch self {
        case .openCharging: return "51030000"
        case .closeCharging: return "51020000"
        case .openOutput: return "51040000"
        case .closeOutput: return "51050000"
        case .saveApplication: return "51000000"
        case .faultClear: return "51210000"
        case .restartPower: return "510D0000"
        case .restoreFactorySettings: return "510E0000"
        case .activeBs: return "511F0000"
        case .setVoltage: return "51220002"
        case .setCurrent: return "51230002"
        case .checkSelf: return "51320000"
        }
    }

    var title: String {
        switch self {
        case .openCharging: return "打开充电"
        case .closeCharging: return "关闭充电"
        case .openOutput: return "打开输出"
        case .closeOutput: return "关闭输出"
        case .saveApplication: return "保存应用"
        case .faultClear: return "故障清除"
        case .restartPower: return "重启电源"
        case .restoreFactorySettings: return "恢复出厂设置"
        case .activeBs: return "激活电池"
        case .setVoltage: return "设置电源电压"
        case .setCurrent: return "设置电源电流"
        case .checkSelf: return "开启自检"
        }
    }

    /// 所需权限等级（协议表 level 字段）
    var requiredLevel: Int {
        switch self {
        case .openOutput, .closeOutput: return 9
        case .saveApplication, .setVoltage, .setCurrent, .checkSelf: return 5
        case .restartPower, .restoreFactorySettings: return 3
        default: return 1
        }
    }

    /// 是否需要二次确认
    var destructive: Bool {
        switch self {
        case .restartPower, .restoreFactorySettings, .closeCharging, .closeOutput: return true
        default: return false
        }
    }
}

/// 错误应答码（reportDefine[FF]）
enum ChargerErrorCode {
    static let table: [UInt8: String] = [
        0x00: "成功",
        0x01: "权限不够",
        0x02: "数据小于最小值",
        0x03: "数据大于最大值",
        0x04: "地址超限制",
        0x05: "密码错误",
        0x06: "固件升级成功",
        0x07: "GPRS固件升级成功",
    ]
}

// MARK: - 通知分帧解码器

/// 通知分片 → 子帧列表。头部 [0x7E, addr] 扫描，单包内按 FUNC+REG+LEN+CRC 串联子帧逐个解析，
/// 全部子帧 CRC 校验通过且以 0xAA 0x55 收尾才算完整包；失败则逐字节后移。
final class ChargerFrameDecoder {
    private var buffer: [UInt8] = []
    private let capacity = 4096

    /// 解析结果：半包等后续数据 / 校验不符逐字节后移 / 成功
    private enum ParseOutcome {
        case incomplete
        case invalid
        case success([ChargerFrame], Int)
    }

    func feed(_ chunk: Data) -> [ChargerFrame] {
        buffer.append(contentsOf: chunk)
        if buffer.count > capacity { buffer.removeFirst(buffer.count - capacity) }

        var frames: [ChargerFrame] = []
        var index = 0
        while index + 10 <= buffer.count {
            guard buffer[index] == 0x7E else {
                index += 1
                continue
            }
            switch Self.parsePacket(Array(buffer[index...])) {
            case .incomplete:
                // 等下一次 feed 拼包，保留从 index 起的数据
                if index > 0 { buffer.removeFirst(index) }
                return frames
            case .invalid:
                index += 1
            case .success(let parsed, let consumed):
                frames.append(contentsOf: parsed)
                index += consumed
            }
        }
        if index > 0 { buffer.removeFirst(min(index, buffer.count)) }
        return frames
    }

    /// 尝试解析一个完整包（可能含多个串联子帧）
    private static func parsePacket(_ bytes: [UInt8]) -> ParseOutcome {
        guard bytes.count >= 3 else { return .incomplete }
        let address = bytes[1]
        guard address != 0x7E, address != 0xAA, address != 0x55 else { return .invalid }

        var offset = 2
        var frames: [ChargerFrame] = []
        var firstSubframe = true
        while true {
            // 子帧：FUNC(1) + REG(2) + LEN(1) + DATA + CRC(2)，尾部再 2 字节 AA55
            guard offset + 6 <= bytes.count else { return .incomplete }
            let funcCode = bytes[offset]
            let register = UInt16(bytes[offset + 1]) | (UInt16(bytes[offset + 2]) << 8)
            let length = Int(bytes[offset + 3])
            let dataEnd = offset + 4 + length
            guard dataEnd + 2 <= bytes.count else { return .incomplete }

            let crcLow = UInt16(bytes[dataEnd])
            let crcHigh = UInt16(bytes[dataEnd + 1])
            let expected = crcLow | (crcHigh << 8)

            var crcRange: [UInt8] = [address]
            crcRange.append(contentsOf: bytes[offset..<dataEnd])
            if !firstSubframe { crcRange.removeFirst() } // 后续子帧 CRC 不含 addr 字节
            guard Int(BMSProtocol.crc16(crcRange)) == expected else { return .invalid }

            frames.append(ChargerFrame(
                funcCode: funcCode,
                register: register,
                data: Array(bytes[(offset + 4)..<dataEnd]),
                raw: []
            ))
            firstSubframe = false

            let next = dataEnd + 2
            guard next + 2 <= bytes.count else { return .incomplete }
            guard bytes[next] == 0xAA, bytes[next + 1] == 0x55 else {
                // 不是帧尾 → 同包还有下一个子帧，继续解析
                offset = next
                continue
            }
            return .success(frames, next + 2)
        }
    }
}

// MARK: - 历史监控数据记录（测试样例 4001980800000000…）

/// 历史记录 8 字节/条，低 4 bit = dataType：
/// 0=测量（输入/输出电压电流） 1=保护标志位（64bit 右移 4 位） 2=阶段变化（充电阶段/工作状态）
enum ChargerHistoryRecord: Equatable, Identifiable {
    case measure(inputCurrent: Double, inputVoltage: Double, outputVoltage: Double, outputCurrent: Double)
    case protection(flags: UInt64)
    case stageChange(chargeStage: UInt8, workStatus: UInt8)

    var id: String {
        switch self {
        case .measure(let i, let iv, let ov, let oc): return "m-\(i)-\(iv)-\(ov)-\(oc)"
        case .protection(let flags): return "p-\(flags)"
        case .stageChange(let a, let b): return "s-\(a)-\(b)"
        }
    }
}

extension ChargerProtocol {
    static func parseHistoryRecords(_ data: [UInt8]) -> [ChargerHistoryRecord] {
        var records: [ChargerHistoryRecord] = []
        var offset = 0
        while offset + 8 <= data.count {
            let s = Array(data[offset..<(offset + 8)])
            offset += 8
            let dataType = Int(s[0] & 0x0F)
            switch dataType {
            case 0:
                // readShort(s,0) >> 4：低 4 bit 是 dataType，剩余位是带符号电流
                let rawCurrent = Int16(bitPattern: u16(s, 0))
                records.append(.measure(
                    inputCurrent: Double(rawCurrent >> 4) / 10.0,
                    inputVoltage: Double(i16(s, 2)) / 10.0,
                    outputVoltage: Double(i16(s, 4)) / 10.0,
                    outputCurrent: Double(i16(s, 6)) / 10.0
                ))
            case 1:
                // 64bit 小端 → 右移 4 位（readLongRightShift4）
                var flags: UInt64 = 0
                for (i, byte) in s.enumerated() { flags |= UInt64(byte) << (8 * UInt64(i)) }
                records.append(.protection(flags: flags >> 4))
            case 2:
                records.append(.stageChange(chargeStage: s[1], workStatus: s[2]))
            default:
                continue
            }
        }
        return records
    }

    static func u16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    static func i16(_ bytes: [UInt8], _ offset: Int) -> Int16 {
        Int16(bitPattern: u16(bytes, offset))
    }
}

// MARK: - 保护/提示标志位文案
// 提示/保护位表顺序按协议 i18n 条目排列；位序如对不上可用联调日志校准。

extension ChargerHistoryRecord {
    static let protectionFlags: [String] = [
        "母线输出过压(PFC输出)", "母线输出欠压(PFC输出)", "PFC过流保护", "交流输入过流",
        "交流输入过压", "交流输入欠压", "PFC过温(MOS,电感)", "交流频率高",
        "交流频率低", "输入缺相(三相)", "输入不平衡(三相)", "母线纹波过高",
        "保留位", "LLC过温(MOS,变压器)", "负载突变保护", "电池反接保护",
        "输出欠压保护1", "输出短路保护(LLC输出)", "输出过流保护(LLC输出)", "输出过压保护",
        "输出欠压保护2", "谐振腔过流", "LLC输入过流保护", "LLC输出过功率保护",
        "漏电保护", "系统错误", "保留位", "内部通信保护",
        "散热故障", "风扇故障", "环境温度高", "辅助电源异常",
        "升级固件", "自检失败"
    ]

    /// 提示标识位（promptFlags，uint64）：充电过程状态提示
    static let promptFlags: [String] = [
        "继电器短路", "继电器断路", "通讯参数错误", "复充电流减半",
        "复充前回电压", "复充中", "小于停止电流", "大于充电时间",
        "充电线断开", "电池连接错误", "满压充过", "PFC启动错误",
        "输入继电器保护", "输出继电器保护"
    ]

    var protectionNames: [String] {
        guard case .protection(let flags) = self else { return [] }
        return BMSProtocol.flagNames(flags, table: Self.protectionFlags)
    }
}

extension ChargerRealtime {
    /// 保护位触发的名称列表
    var protectionNames: [String] {
        protectFlags == 0 ? [] : BMSProtocol.flagNames(protectFlags, table: ChargerHistoryRecord.protectionFlags)
    }

    /// 提示位触发的名称列表
    var promptNames: [String] {
        promptFlags == 0 ? [] : BMSProtocol.flagNames(promptFlags, table: ChargerHistoryRecord.promptFlags)
    }
}
