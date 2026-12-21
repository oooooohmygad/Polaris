import Foundation

enum BMSBrand: String {
    case ant, yanyang, jikong, jbd, huangjin, daly
}

enum BMSProtocol {
    static func crc16(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ 0xA001
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }
}

struct BMSRealtime {
    var brand: BMSBrand = .ant
    var auth: UInt8 = 0
    var state: UInt8 = 0
    var cellCount: Int = 0
    var temperatureCount: Int = 0
    var protectFlags: UInt64 = 0
    var warningFlags: UInt64 = 0
    var pushFlags: UInt64 = 0
    var cellVoltages: [Double] = []
    var cellBalance: [Int] = []
    var temperatures: [Int] = []
    var mosTemperature: Int = 0
    var hasMosTemperature: Bool = false
    var balanceTemperature: Int = 0
    var totalVoltage: Double = 0
    var current: Double = 0
    var soc: Int = 0
    var soh: Int = 0
    var dischargeMOS: UInt8 = 0
    var chargeMOS: UInt8 = 0
    var balanceState: UInt8 = 0
    var bmsType: UInt8 = 0
    var physicalCapacity: Double = 0
    var remainingCapacity: Double = 0
    var cycleCapacity: Double = 0
    var power: Int = 0
    var runningTime: UInt32 = 0
    var highestCell: Double = 0
    var highestCellIndex: UInt16 = 0
    var lowestCell: Double = 0
    var lowestCellIndex: UInt16 = 0
    var voltageDiff: Double = 0
    var averageCell: Double = 0
    var chargeRemainingMinutes: UInt16 = 0
    var dischargeRemainingMinutes: UInt16 = 0
    var highSpeedCurrent: Double = 0
    var chargerVoltage: Double = 0
    var chargerCurrent: Double = 0
    var chargerState: UInt16 = 0
    var batteryType: UInt16 = 0
    var batteryTypeLabel = ""
    var protectNames: [String] = []
    var cycleCount: Int = 0
    var rawHex = ""
    var flowOverride = ""
}

@main
struct BMSProtocolRecoveryTests {
    static func main() {
        testYanyangLongFrameFragmentationAndCRC()
        testDalyBogusHeaderDoesNotStall()
        testJbdCellsMergePreservesBasicTelemetry()
        print("POLARIS BMS protocol recovery contracts passed")
    }

    private static func makeYanyangFrame(addr: UInt8, payload: [UInt8]) -> [UInt8] {
        var bytes: [UInt8] = [addr, 0x03, UInt8(payload.count)] + payload
        let crc = BMSProtocol.crc16(bytes)
        bytes.append(UInt8(crc & 0xFF))
        bytes.append(UInt8(crc >> 8))
        return bytes
    }

    /// 彦阳 75 字节（REQ1: 3+70+2）帧按 20 字节分片到达时，不得在 65-74 字节处被截断，
    /// 且荷载中的伪 `0x03` 字节因未过 CRC16 校验不得污染 `saAddress`。
    private static func testYanyangLongFrameFragmentationAndCRC() {
        let yy = YanyangProtocol()
        // 构造含随机 0x03 的 70 字节 REQ1 荷载（cellCount=20, type=0, totalVoltage=72000mV=0x00011940）
        var payload70 = [UInt8](repeating: 0, count: 70)
        payload70[0] = 20
        payload70[1] = 0
        payload70[2] = 0x40; payload70[3] = 0x19; payload70[4] = 0x01; payload70[5] = 0x00
        // offset 10..12: 故意放一个看似合法的伪子帧 [0x77, 0x03, 0x04, ...] 但 CRC 错误
        payload70[10] = 0x77; payload70[11] = 0x03; payload70[12] = 0x04
        let frame75 = makeYanyangFrame(addr: 0x01, payload: payload70)
        precondition(frame75.count == 75)

        // 先喂垃圾字节 + 伪 0x03（错误 CRC），saAddress 必须仍为 1
        let bogus = Data([0x99, 0x03, 0x04, 0x11, 0x22, 0x33, 0x44, 0x00, 0x00])
        _ = yy.onNotify(bogus)
        precondition(yy.saAddress == 1, "Invalid CRC must never corrupt Yanyang saAddress")

        // 20 字节分片喂入 75 字节合法帧（20 -> 40 -> 60 -> 75，穿过旧 64 字节截断线）
        var last: BMSRealtime?
        for offset in stride(from: 0, to: frame75.count, by: 20) {
            let end = min(offset + 20, frame75.count)
            if let snap = yy.onNotify(Data(frame75[offset..<end])) {
                last = snap
            }
        }
        precondition(yy.saAddress == 1)
        precondition(last != nil && abs((last?.totalVoltage ?? 0) - 72.0) < 0.01)

        // reset() 必须把 saAddress 恢复为 1
        let altFrame = makeYanyangFrame(addr: 0x02, payload: payload70)
        _ = yy.onNotify(Data(altFrame))
        precondition(yy.saAddress == 2)
        yy.reset()
        precondition(yy.saAddress == 1)
    }

    /// 达锂遇到伪 `0xA5`（第 4 字节 length > 64）时必须丢弃该伪头继续解析后续真实帧，绝不卡死 40 秒。
    private static func testDalyBogusHeaderDoesNotStall() {
        let daly = DalyProtocol()
        // 伪帧头: A5 01 90 FF（length = 255 > 64）
        let bogus: [UInt8] = [0xA5, 0x01, 0x90, 0xFF, 0x11]
        // 真实 0x90 总览帧: 72.0V (720 = 0x02D0), 电流 0A (30000 = 0x7530), SOC 88%
        var valid: [UInt8] = [0xA5, 0x01, 0x90, 0x08, 0x02, 0xD0, 0x00, 0x00, 0x75, 0x30, 0x58, 0x00]
        let sum = valid.reduce(0) { ($0 + Int($1)) & 0xFF }
        valid.append(UInt8(sum))

        let snap = daly.onNotify(Data(bogus + valid))
        precondition(snap != nil, "Daly must discard bogus 0xA5 (length > 64) and decode following valid frame")
        precondition(abs((snap?.totalVoltage ?? 0) - 72.0) < 0.01 && snap?.soc == 88)
    }

    private static func makeJbdFrame(cmd: UInt8, data: [UInt8]) -> Data {
        var bytes: [UInt8] = [0xDD, cmd, 0x00, UInt8(data.count)] + data
        let sum = bytes[2...].reduce(0) { $0 + Int($1) } & 0xFFFF
        let crc = UInt16((0xFFFF &- sum) & 0xFFFF)
        bytes.append(UInt8(crc >> 8))
        bytes.append(UInt8(crc & 0xFF))
        bytes.append(0x77)
        return Data(bytes)
    }

    /// 嘉佰达 0x04 单体帧必须合并到最近一次 0x03 总览中，不能把总压/SOC 冲成 0V / 0%。
    private static func testJbdCellsMergePreservesBasicTelemetry() {
        let jbd = JbdProtocol()
        // 0x03 总览（23 + 4 字节，2 个 NTC：首路 MOS=36°C，次路电芯=25°C）: 72.00V, SOC=85%, 2 串
        var basic = [UInt8](repeating: 0, count: 27)
        basic[0] = 0x20; basic[1] = 0x1C
        basic[19] = 85
        basic[20] = 0x03
        basic[21] = 2
        basic[22] = 2
        // 36°C -> (36 + 273.1) * 10 = 3091 = 0x0C13 LE -> 13 0C
        basic[23] = 0x13; basic[24] = 0x0C
        // 25°C -> (25 + 273.1) * 10 = 2981 = 0x0BA5 LE -> A5 0B
        basic[25] = 0xA5; basic[26] = 0x0B
        let rt1 = jbd.onNotify(makeJbdFrame(cmd: 0x03, data: basic))
        precondition(rt1 != nil && abs((rt1?.totalVoltage ?? 0) - 72.0) < 0.01 && rt1?.soc == 85)
        precondition(rt1?.hasMosTemperature == true && rt1?.mosTemperature == 36, "JBD multi-NTC must expose first NTC as MOS temp")
        precondition(rt1?.temperatures == [25], "JBD multi-NTC must keep remaining probes as cell temperatures")

        // 0x04 单体: 3.600V (0x0E10 LE), 3.610V (0x0E1A LE)
        let cells: [UInt8] = [0x10, 0x0E, 0x1A, 0x0E]
        let rt2 = jbd.onNotify(makeJbdFrame(cmd: 0x04, data: cells))
        precondition(rt2 != nil, "JBD 0x04 must emit merged snapshot once 0x03 basic is known")
        precondition(abs((rt2?.totalVoltage ?? 0) - 72.0) < 0.01 && rt2?.soc == 85, "JBD 0x04 must not wipe totalVoltage/SOC")
        precondition(rt2?.hasMosTemperature == true && rt2?.mosTemperature == 36, "JBD 0x04 merge must preserve MOS temp")
        precondition(rt2?.cellVoltages.count == 2)
    }
}
