import Foundation

/// Convert the existing captured reading into the host BMS model. No BLE ownership,
/// polling, persistence or direction inference belongs in this mapping.
enum PolarisHuangjinTelemetryAdapter {
    static func snapshot(_ value: HuangjinProtocol.Reading) -> BMSRealtime {
        var snap = BMSRealtime()
        snap.brand = .huangjin
        snap.totalVoltage = value.voltage
        snap.current = value.current
        snap.power = Int((value.voltage * value.current).rounded())
        snap.soc = value.soc
        snap.remainingCapacity = value.remaining
        snap.physicalCapacity = value.capacity
        snap.cycleCount = value.cycles
        snap.cellCount = value.cellCount
        snap.cellVoltages = value.cells
        // 黄金锂电 DD03 帧多路 NTC（实测 3 路）：首路为板载 MOS 温度，其余为电芯温度探头
        if value.temperatures.count >= 2 {
            snap.mosTemperature = value.temperatures[0]
            snap.hasMosTemperature = true
            snap.temperatures = Array(value.temperatures.dropFirst())
        } else {
            snap.temperatures = value.temperatures
            snap.hasMosTemperature = false
        }
        snap.temperatureCount = snap.temperatures.count
        snap.chargeMOS = value.mos & 1 != 0 ? 1 : 0
        snap.dischargeMOS = value.mos & 2 != 0 ? 1 : 0
        snap.balanceState = value.balance != 0 ? 1 : 0
        snap.protectFlags = UInt64(value.protection)
        snap.protectNames = (0..<16).filter { value.protection & (UInt16(1) << $0) != 0 }.map { "保护位 \($0)" }
        snap.batteryTypeLabel = "黄金锂电 · 固件 " + value.firmware
        snap.flowOverride = "方向待确认"
        if let high = value.cells.max(), let low = value.cells.min() {
            snap.highestCell = high
            snap.lowestCell = low
            snap.voltageDiff = high - low
            snap.averageCell = value.cells.reduce(0, +) / Double(value.cells.count)
            snap.highestCellIndex = UInt16((value.cells.firstIndex(of: high) ?? 0) + 1)
            snap.lowestCellIndex = UInt16((value.cells.firstIndex(of: low) ?? 0) + 1)
        }
        return snap
    }
}
