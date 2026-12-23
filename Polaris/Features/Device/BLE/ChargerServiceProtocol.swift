import Foundation

/// 充电机 3.0.2 工程参数，按公开的设置块和权限表排列。
struct ChargerServiceParameter: Identifiable {
    let def: ChargerRegDef
    let level: Int
    var id: String { def.key }

    init(_ def: ChargerRegDef, level: Int) {
        self.def = def
        self.level = level
    }

    var options: [String] {
        switch def.key {
        case "reserved31": return ["关闭", "开启"]
        case "canBaudRate": return ["默认", "125 kbit/s", "250 kbit/s", "500 kbit/s", "1 Mbit/s"]
        case "serialPort1BaudRate", "serialPort2BaudRate", "serialPort3BaudRate", "serialPort4BaudRate":
            return ["默认", "9600 bit/s", "19200 bit/s", "115200 bit/s"]
        default: return []
        }
    }
}

extension ChargerRealtimeTable {
    static func serviceParameters(_ block: ChargerSettingsBlock) -> [ChargerServiceParameter] {
        switch block.key {
        case ChargerSettingsBlock.activation.key: return activationParameters
        case ChargerSettingsBlock.calibration.key: return calibrationParameters
        case ChargerSettingsBlock.custom.key: return customParameters
        case ChargerSettingsBlock.factory.key: return factoryParameters
        default: return []
        }
    }

    private static let activationParameters: [ChargerServiceParameter] = [
        .init(ChargerRegDef(0x00EA, 2, 10, "reserved28", "激活电压", "V"), level: 5),
        .init(ChargerRegDef(0x00EC, 2, 100, "reserved29", "激活电流", "A"), level: 1),
        .init(ChargerRegDef(0x00EE, 2, 1, "reserved30", "激活时间", "s"), level: 1),
        .init(ChargerRegDef(0x00F0, 2, 1, "reserved31", "开机激活"), level: 1),
    ]

    private static let calibrationParameters: [ChargerServiceParameter] = [
        .init(ChargerRegDef(0x008A, 2, 10000, "acVoltageCalibration", "AC电压校准"), level: 9),
        .init(ChargerRegDef(0x008C, 2, 10000, "acCurrentCalibration", "AC电流校准"), level: 9),
        .init(ChargerRegDef(0x008E, 2, 10000, "busVoltageCalibration", "母线电压校准"), level: 9),
        .init(ChargerRegDef(0x0090, 2, 10000, "busCurrentCalibration", "母线电流校准"), level: 9),
        .init(ChargerRegDef(0x0092, 2, 10000, "outputVoltageCalibration", "输出电压校准"), level: 9),
        .init(ChargerRegDef(0x0094, 2, 10000, "outputCurrentCalibration", "输出电流校准"), level: 9),
        .init(ChargerRegDef(0x0096, 2, 10000, "portVoltageCalibration", "端口电压校准"), level: 9),
        .init(ChargerRegDef(0x0098, 2, 100, "acCurrentZeroPoint", "AC电流零点", "A"), level: 9),
        .init(ChargerRegDef(0x009A, 2, 100, "pfcCurrentZeroPoint", "PFC电流零点", "A"), level: 9),
        .init(ChargerRegDef(0x009C, 2, 100, "llcCurrentZeroPoint", "LLC电流零点", "A"), level: 9),
        .init(ChargerRegDef(0x009E, 2, 100, signed: true, "portVoltageZeroPoint", "端口电压零点", "V"), level: 9),
    ]

    private static let customParameters: [ChargerServiceParameter] = (1...16).map { (index: Int) -> ChargerServiceParameter in
        let offset = Int(ChargerSettingsBlock.custom.start) + (index - 1) * 2
        let def = ChargerRegDef(offset, 2, 1, "customParameter\(index)", "自定义参数 \(index)")
        return ChargerServiceParameter(def, level: 3)
    }

    private static let factoryParameters: [ChargerServiceParameter] = [
        .init(ChargerRegDef(0x0250, 2, 1, "serialPort1BaudRate", "串口1波特率"), level: 1),
        .init(ChargerRegDef(0x0252, 2, 1, "serialPort2BaudRate", "串口2波特率"), level: 1),
        .init(ChargerRegDef(0x0254, 2, 1, "serialPort3BaudRate", "串口3波特率"), level: 1),
        .init(ChargerRegDef(0x0256, 2, 1, "serialPort4BaudRate", "串口4波特率"), level: 1),
        .init(ChargerRegDef(0x0258, 2, 1, "canBaudRate", "CAN波特率"), level: 1),
        .init(ChargerRegDef(0x025E, 2, 1, "reserved38", "厂家最大功率", "W"), level: 9),
        .init(ChargerRegDef(0x0260, 2, 10, "reserved39", "厂家最低电压", "V"), level: 9),
        .init(ChargerRegDef(0x0262, 2, 10, "reserved40", "厂家最高电压", "V"), level: 9),
        .init(ChargerRegDef(0x0264, 2, 100, "reserved41", "厂家最大电流", "A"), level: 9),
        .init(ChargerRegDef(0x0266, 2, 10, "reserved42", "电源模式最低电压", "V"), level: 1),
        .init(ChargerRegDef(0x0268, 2, 10, "reserved43", "电源模式最高电压", "V"), level: 1),
        .init(ChargerRegDef(0x02C0, 2, 1, "modbusCommunicationAddress", "MODBUS通信地址"), level: 5),
        .init(ChargerRegDef(0x02C2, 2, 1, "antCommunicationAddress", "ANT通信地址"), level: 9),
        .init(ChargerRegDef(0x02C8, 2, 10000, "factAcVoltageCalibration", "AC电压校准"), level: 9),
        .init(ChargerRegDef(0x02CA, 2, 10000, "factAcCurrentCalibration", "AC电流校准"), level: 9),
        .init(ChargerRegDef(0x02CC, 2, 10000, "factBusVoltageCalibration", "母线电压校准"), level: 9),
        .init(ChargerRegDef(0x02CE, 2, 10000, "factBusCurrentCalibration", "母线电流校准"), level: 9),
        .init(ChargerRegDef(0x02D0, 2, 10000, "factOutputVoltageCalibration", "输出电压校准"), level: 9),
        .init(ChargerRegDef(0x02D2, 2, 10000, "factOutputCurrentCalibration", "输出电流校准"), level: 9),
        .init(ChargerRegDef(0x02D4, 2, 100, "factAcCurrentZeroPoint", "AC电流零点", "A"), level: 9),
        .init(ChargerRegDef(0x02D6, 2, 100, "factPfcCurrentZeroPoint", "PFC电流零点", "A"), level: 9),
        .init(ChargerRegDef(0x02D8, 2, 100, "factLlcCurrentZeroPoint", "LLC电流零点", "A"), level: 9),
        .init(ChargerRegDef(0x02DA, 2, 100, signed: true, "factPortVoltageZeroPoint", "端口电压零点", "V"), level: 9),
        .init(ChargerRegDef(0x02DC, 2, 10000, "factPortVoltageCalibration", "端口电压校准"), level: 9),
    ]
}

extension ChargerProtocol {
    static let bluetoothParametersRegister: UInt16 = 0xF006
    static let bluetoothParametersLength = 0x5A
    static let bluetoothNameRegister: UInt16 = 0xF036
    static let bluetoothPairingCodeRegister: UInt16 = 0xF058
    static let bluetoothPeerRegister: UInt16 = 0xF05A
    static let bluetoothSaveRegister: UInt16 = 0xF100
    static let bluetoothRestartRegister: UInt16 = 0xF101
    static let bluetoothResetLinkRegister: UInt16 = 0xF108
    static let bluetoothReply: UInt8 = 0x96

    static func bluetoothFrame(register: UInt16, data: [UInt8] = [], address: UInt8) -> Data {
        frame(funcCode: 0x86, register: register, data: data, address: address)
    }

    static func settingText(_ data: [UInt8], offset: Int, length: Int) -> String? {
        guard offset >= 0, offset + length <= data.count else { return nil }
        let bytes = data[offset..<(offset + length)].prefix { $0 != 0 && $0 != 0xFF }
        let value = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

struct ChargerBluetoothSettings {
    let hardware: String?
    let firmware: String?
    let name: String?
    let mac: String?
    let pairingCode: UInt16
    let pairedBMS: String?

    static func parse(_ data: [UInt8]) -> ChargerBluetoothSettings? {
        guard data.count == ChargerProtocol.bluetoothParametersLength else { return nil }
        func mac(_ start: Int) -> String? {
            let bytes = data[start..<(start + 6)]
            guard bytes.contains(where: { $0 != 0 }), bytes.contains(where: { $0 != 0xFF }) else { return nil }
            return bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
        }
        return ChargerBluetoothSettings(
            hardware: ChargerProtocol.settingText(data, offset: 0, length: 16),
            firmware: ChargerProtocol.settingText(data, offset: 16, length: 16),
            name: ChargerProtocol.settingText(data, offset: 0x30, length: 20),
            mac: mac(0x44),
            pairingCode: ChargerProtocol.u16(data, 0x52),
            pairedBMS: mac(0x54)
        )
    }
}

/// 0x13 系统事件和 0x96 历史采样使用不同的记录结构。
struct ChargerSystemLog: Identifiable {
    struct Metric {
        let name: String
        let value: Double
        let unit: String
    }

    let id: UInt16
    let uptime: UInt32
    let event: String
    let metrics: [Metric]

    static func parse(register: UInt16, data: [UInt8]) -> ChargerSystemLog? {
        guard !data.isEmpty, data.count >= 8 else { return nil }
        let count = Int(data[2])
        guard data.count >= 8 + count * 4 else { return nil }
        let uptime = UInt32(ChargerProtocol.u16(data, 4)) | (UInt32(ChargerProtocol.u16(data, 6)) << 16)
        let eventCode = data[3]
        var metrics: [Metric] = []
        for index in 0..<count {
            let offset = 8 + index * 4
            let code = data[offset]
            let raw = ChargerProtocol.u16(data, offset + 2)
            let value = data[offset + 1] == 0x80 ? Double(Int16(bitPattern: raw)) : Double(raw)
            let definition = metricNames[code] ?? ("数据项 \(code)", 1, "")
            metrics.append(Metric(name: definition.0, value: value / definition.1, unit: definition.2))
        }
        return ChargerSystemLog(id: register, uptime: uptime, event: eventNames[eventCode] ?? "事件 \(eventCode)", metrics: metrics)
    }

    private static let eventNames: [UInt8: String] = [
        85: "验证9级权限",
        87: "恢复参数设置",
        88: "恢复厂家设置参数",
        89: "恢复厂家参数",
        180: "母线输出过压(PFC输出)",
        181: "母线输出欠压(PFC输出)",
        182: "PFC过流保护(PFC输入电流(连续触发比较器))",
        183: "交流输入过流(PFC输入电流)",
        184: "交流输入过压(交流输入电压)",
        185: "交流输入欠压(交流输入电压)",
        186: "PFC过温(MOS,电感)",
        187: "交流频率高(频率高于20%)",
        188: "交流频率低(频率低于20%)",
        189: "输入缺相(三相系统)",
        190: "输入不平衡(三相系统)",
        191: "母线纹波过高(电容失效导致纹波异常)",
        192: "LLC过温(MOS,变压器)",
        193: "负载突变保护(检测到输出电压突然升高)",
        194: "电池反接保护",
        195: "输出欠压保护",
        196: "输出短路保护(LLC输出)",
        197: "输出过流保护(LLC输出)",
        198: "输出过压保护",
        199: "输出欠压保护",
        200: "谐振腔过流(谐振电压过压)",
        201: "LLC输入过流保护",
        202: "漏电保护",
        203: "系统错误",
        204: "内部通信保护(电压电流采样SPI通信)",
        205: "散热故障",
        206: "风扇故障",
        207: "环境温度高",
        208: "辅助电源异常",
        209: "升级固件(当固件丢失时候, boot发出)",
        210: "自检失败",
        211: "电源启动",
        212: "电池接入",
        213: "电池拔出",
        214: "充电保护",
        215: "开始充电",
        216: "充电中",
        217: "充电中断",
        218: "充电结束",
        219: "不充电原因",
    ]

    private static let metricNames: [UInt8: (String, Double, String)] = [
        0: ("PFC MOS温度", 1, "℃"),
        1: ("LLC电感温度", 1, "℃"),
        2: ("LLC二极管温度", 1, "℃"),
        3: ("交流输入电压", 10, "V"),
        4: ("交流输入电流", 100, "A"),
        5: ("母线输出电压", 10, "V"),
        6: ("母线输出电流", 100, "A"),
        7: ("输出电压", 10, "V"),
        8: ("输出电流", 100, "A"),
        9: ("端口电压", 10, "V"),
        10: ("交流输入频率", 10, "Hz"),
        11: ("Can波特率", 1, "Khz"),
        13: ("设置电压", 10, "V"),
        14: ("设置电流", 100, "A"),
        15: ("最大充电时间", 1, "分钟"),
        18: ("单次充电时间", 1, "分钟"),
        19: ("单次充电容量", 10, "Ah"),
        22: ("协议版本", 1, "-"),
        23: ("使能充电", 1, "-"),
    ]
}
