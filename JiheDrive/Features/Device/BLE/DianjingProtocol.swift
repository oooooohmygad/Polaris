import Foundation

// MARK: - 点睛仪表寄存器协议
// 帧头 0xAB / 帧尾 0xBA 的寄存器读写协议。
// 广播名前缀 VTB_EF_，主服务 FF00（写 FF01 / 通知 FF02），OTA 服务 EE00（暂不接入）。
// 帧结构：AB | target(1) | code(1) | lenLo | lenHi | content... | checksum | BA
// checksum = (0xAB + target + code + lenLo + lenHi + Σcontent) & 0xFF

enum DianjingCommand: UInt8 {
    /// 下发设置
    case set = 0
    /// 读取
    case read = 1
    /// 设置成功应答
    case setSuccess = 2
    case setFailed = 3
    /// 读取成功应答
    case readSuccess = 4
    case readFailed = 5
}

/// 寄存器 ID（协议全表的业务子集）
enum DianjingRegister {
    static let language: UInt8 = 0
    /// 时间格式：1=24h 2=12h
    static let timeFormat: UInt8 = 1
    /// 背光：1=低 2=中 3=高
    static let backlight: UInt8 = 2
    /// 表盘样式：SET 3 字节 ASCII（A01~A04/B01~B03/C01/D01/E01）
    static let dialStyle: UInt8 = 4
    /// 样式自动轮切：state 1=轮切 / 2=单屏 + 轮切时间 + 参与主题名（34 字节）
    static let autoStyleSwitch: UInt8 = 7
    /// 电量显示三选一（EF_DISPLAY_OPTION）：1=电量格 2=容量 3=电压
    static let batteryDisplayMode: UInt8 = 6
    /// 磁控开关：1=开 2=关
    static let magneticSwitch: UInt8 = 8
    /// 轮切声音：1=开 2=关
    static let switchSound: UInt8 = 9
    /// 续航里程更新阈值（1~100）
    static let socPercent: UInt8 = 10
    /// 能耗单位：1=Wh/km 2=Ah/km
    static let energyUnit: UInt8 = 11
    static let deviceID: UInt8 = 22
    static let versionMain: UInt8 = 29
    static let versionSub: UInt8 = 30
    static let subModuleBindState: UInt8 = 33
    /// 直读电池信息：串数 + 满电电压
    static let batteryDirect: UInt8 = 97
    static let batteryConnState: UInt8 = 98
    static let speedCalibRatio: UInt8 = 113
    static let speedCalibState: UInt8 = 114
    /// RSSI 信号（2 字节：[来源, 有符号信号值]）
    static let rssi: UInt8 = 194
    /// 清空单次行驶信息：SET 空 content
    static let clearSingleTrip: UInt8 = 192
}

struct DianjingFrame {
    let target: UInt8
    let code: UInt8
    let data: [UInt8]
    let raw: [UInt8]

    /// 是否读取成功应答
    var isReadSuccess: Bool { code == DianjingCommand.readSuccess.rawValue }
    /// 是否设置应答（成功/失败都算）
    var isSetAck: Bool {
        code == DianjingCommand.setSuccess.rawValue || code == DianjingCommand.setFailed.rawValue
    }
}

enum DianjingProtocol {
    /// 组帧：READ 时 content 传空数组，SET 时传数据
    static func frame(target: UInt8, code: DianjingCommand, content: [UInt8] = []) -> Data {
        let length = content.count
        var body: [UInt8] = [
            0xAB,
            target,
            code.rawValue,
            UInt8(length & 0xFF),
            UInt8((length >> 8) & 0xFF)
        ]
        body.append(contentsOf: content)
        var sum: UInt32 = 0
        for byte in body { sum &+= UInt32(byte) }
        let raw: [UInt8] = body + [UInt8(sum & 0xFF), 0xBA]
        return Data(raw)
    }

    /// 读寄存器
    static func readFrame(_ target: UInt8) -> Data {
        frame(target: target, code: .read, content: [])
    }

    /// 写寄存器
    static func setFrame(_ target: UInt8, content: [UInt8]) -> Data {
        frame(target: target, code: .set, content: content)
    }
}

/// 通知分片 → 完整帧。按 0xAB 头 + 0xBA 尾扫描，校验和不过就逐字节后移。
final class DianjingFrameDecoder {
    private var buffer: [UInt8] = []
    private let capacity = 4096

    func feed(_ chunk: Data) -> [DianjingFrame] {
        buffer.append(contentsOf: chunk)
        if buffer.count > capacity { buffer.removeFirst(buffer.count - capacity) }

        var frames: [DianjingFrame] = []
        var index = 0
        while index + 7 <= buffer.count {
            guard buffer[index] == 0xAB else {
                index += 1
                continue
            }
            guard let tail = buffer[index...].firstIndex(of: 0xBA), tail >= index + 6 else {
                // 没等到完整帧尾：若剩余数据过长再丢弃头部，避免缓冲无限增长
                if buffer.count - index > 1024 { index = buffer.count }
                break
            }
            let length = Int(buffer[index + 3]) | (Int(buffer[index + 4]) << 8)
            let total = 7 + length
            guard tail - index + 1 == total else {
                index += 1
                continue
            }
            let slice = Array(buffer[index..<tail])
            let expected = slice.dropLast(2).reduce(0) { $0 &+ UInt32($1) }
            guard UInt8(expected & 0xFF) == buffer[tail - 1] else {
                index += 1
                continue
            }
            let frame = DianjingFrame(
                target: buffer[index + 1],
                code: buffer[index + 2],
                data: length > 0 ? Array(buffer[(index + 5)..<(index + 5 + length)]) : [],
                raw: Array(buffer[index...tail])
            )
            frames.append(frame)
            index = tail + 1
        }
        if index > 0 { buffer.removeFirst(min(index, buffer.count)) }
        return frames
    }
}

// MARK: - 数据字段解析（全部小端，有符号按补码）

extension DianjingProtocol {
    /// 寄存器 97 直读电池信息（3 字节）：串数 + 满电电压 mV
    static func parseBatteryDirect(_ data: [UInt8]) -> (series: Int, fullVoltage: Double)? {
        guard data.count >= 3 else { return nil }
        return (Int(data[0]), Double(u16(data, 1)) / 1000.0)
    }

    /// 寄存器 194 RSSI（2 字节）：[来源(1=仪表电池/2=子模块/3=子模块电池), 有符号信号值]
    static func parseRSSI(_ data: [UInt8]) -> (source: UInt8, rssi: Int)? {
        guard data.count >= 2 else { return nil }
        return (data[0], Int(Int8(bitPattern: data[1])))
    }

    /// ASCII 字符串字段（设备 ID / 版本号）
    static func ascii(_ data: [UInt8]) -> String {
        String(bytes: data.filter { $0 != 0 }, encoding: .ascii) ?? ""
    }

    static func u16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(u16(bytes, offset)) | (UInt32(u16(bytes, offset + 2)) << 16)
    }
}

