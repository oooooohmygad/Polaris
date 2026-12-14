import Foundation

@main
struct PanlvWaterCoolerTests {
    static func main() {
        testCapturedQueryFrames()
        testCapturedModeAndFixedSpeedWriteFrames()
        testDecodeCapturedFull24Registers()
        testDecodeFragmentedFullRegistersAndNoise()
        testDecodeCapturedRealtime2RegistersAndAck()
        testRejectCorruptedCRC()
        testEffectiveRPMCalculation()
        print("POLARIS Panlv water cooler protocol contracts passed")
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    private static func data(_ hexString: String) -> Data {
        let tokens = hexString.split(whereSeparator: { $0.isWhitespace })
        return Data(tokens.map { UInt8($0, radix: 16)! })
    }

    private static func testCapturedQueryFrames() {
        precondition(hex(PanlvWaterCoolerProtocol.fullReadFrame) == "01 04 00 00 00 18 F0 00",
                     "Unexpected fullReadFrame: \(hex(PanlvWaterCoolerProtocol.fullReadFrame))")
        precondition(hex(PanlvWaterCoolerProtocol.realtimeReadFrame) == "01 04 00 00 00 02 71 CB",
                     "Unexpected realtimeReadFrame: \(hex(PanlvWaterCoolerProtocol.realtimeReadFrame))")
    }

    private static func testCapturedModeAndFixedSpeedWriteFrames() {
        // Verified byte-for-byte against PANLV_0140BB iOS HCI capture (bluetoothd-hci-latest.pklg)
        precondition(hex(PanlvWaterCoolerProtocol.setModeFrame(.tempControl)) == "01 03 00 02 00 01 25 CA")
        precondition(hex(PanlvWaterCoolerProtocol.setModeFrame(.throttle)) == "01 03 00 02 00 02 65 CB")
        precondition(hex(PanlvWaterCoolerProtocol.setModeFrame(.player)) == "01 03 00 02 00 03 A4 0B")
        precondition(hex(PanlvWaterCoolerProtocol.setModeFrame(.constantSpeed)) == "01 03 00 02 00 00 E4 0A")

        precondition(hex(PanlvWaterCoolerProtocol.setFixedSpeedFrame(0)) == "01 03 00 06 00 00 A5 CB")
        precondition(hex(PanlvWaterCoolerProtocol.setFixedSpeedFrame(100)) == "01 03 00 06 00 64 A4 20")
        // Clamping check
        precondition(hex(PanlvWaterCoolerProtocol.setFixedSpeedFrame(150)) == "01 03 00 06 00 64 A4 20")
        precondition(hex(PanlvWaterCoolerProtocol.setFixedSpeedFrame(-5)) == "01 03 00 06 00 00 A5 CB")
    }

    private static func buildFull24RegisterCapture(
        tempRaw: UInt16 = 219,
        outputPct: UInt16 = 0,
        modeRaw: UInt16 = 1,
        startTemp: UInt16 = 40,
        fullSpeedTemp: UInt16 = 55,
        stopTemp: UInt16 = 35,
        fixedSpeed: UInt16 = 100,
        initialSpeed: UInt16 = 20,
        rpm22: UInt16 = 0,
        rpm23: UInt16 = 0
    ) -> Data {
        var regs = [UInt16](repeating: 0, count: 24)
        regs[0] = tempRaw
        regs[1] = outputPct
        regs[2] = modeRaw
        regs[3] = startTemp
        regs[4] = fullSpeedTemp
        regs[5] = stopTemp
        regs[6] = fixedSpeed
        regs[7] = initialSpeed
        regs[22] = rpm22
        regs[23] = rpm23

        var payload: [UInt8] = [0x01, 0x04, 0x30]
        for r in regs {
            payload.append(UInt8(r >> 8))
            payload.append(UInt8(r & 0xFF))
        }
        let crc = PanlvWaterCoolerProtocol.crc16Modbus(payload[...])
        payload.append(UInt8(crc & 0xFF))
        payload.append(UInt8(crc >> 8))
        return Data(payload)
    }

    private static func testDecodeCapturedFull24Registers() {
        let frame = buildFull24RegisterCapture()
        precondition(frame.count == 53)

        let decoder = PanlvWaterCoolerDecoder()
        let events = decoder.feed(frame)
        precondition(events.count == 1)
        guard case .snapshot(let snap) = events[0] else {
            fatalError("Expected snapshot event")
        }
        precondition(abs(snap.temperatureC - 21.9) < 0.001)
        precondition(snap.outputPercent == 0)
        precondition(snap.mode == .tempControl)
        precondition(snap.startTempC == 40)
        precondition(snap.fullSpeedTempC == 55)
        precondition(snap.stopTempC == 35)
        precondition(snap.fixedSpeedPercent == 100)
        precondition(snap.initialSpeedPercent == 20)
        precondition(snap.reportedRPM == nil)
        precondition(snap.isFullRegisterBlock)
    }

    private static func testDecodeFragmentedFullRegistersAndNoise() {
        let frame = buildFull24RegisterCapture(tempRaw: 224, outputPct: 28, modeRaw: 2, rpm22: 1400, rpm23: 1500)
        let decoder = PanlvWaterCoolerDecoder()

        // Leading AT noise from module boot + 20B / 20B / 13B BLE MTU fragments
        let noise = Data("AT+NAME?\r\n".utf8)
        let chunk1 = noise + frame.subdata(in: 0..<20)
        let chunk2 = frame.subdata(in: 20..<40)
        let chunk3 = frame.subdata(in: 40..<53)

        precondition(decoder.feed(chunk1).isEmpty)
        precondition(decoder.feed(chunk2).isEmpty)
        let events = decoder.feed(chunk3)
        precondition(events.count == 1)
        guard case .snapshot(let snap) = events[0] else {
            fatalError("Expected reassembled snapshot")
        }
        precondition(abs(snap.temperatureC - 22.4) < 0.001)
        precondition(snap.outputPercent == 28)
        precondition(snap.mode == .throttle)
        precondition(snap.reportedRPM == 1450)
    }

    private static func testDecodeCapturedRealtime2RegistersAndAck() {
        let decoder = PanlvWaterCoolerDecoder()

        // "OK" ack (0x4F 0x4B)
        let ackEvents = decoder.feed(data("4F 4B"))
        precondition(ackEvents == [.writeAck])

        // 22.0°C (0x00DC), 28% (0x001C)
        var body1: [UInt8] = [0x01, 0x04, 0x04, 0x00, 0xDC, 0x00, 0x1C]
        let crc1 = PanlvWaterCoolerProtocol.crc16Modbus(body1[...])
        body1.append(UInt8(crc1 & 0xFF))
        body1.append(UInt8(crc1 >> 8))

        // 22.3°C (0x00DF), 100% (0x0064) concatenated back-to-back with "OK"
        var body2: [UInt8] = [0x01, 0x04, 0x04, 0x00, 0xDF, 0x00, 0x64]
        let crc2 = PanlvWaterCoolerProtocol.crc16Modbus(body2[...])
        body2.append(UInt8(crc2 & 0xFF))
        body2.append(UInt8(crc2 >> 8))

        let events = decoder.feed(Data(body1 + [0x4F, 0x4B] + body2))
        precondition(events.count == 3)
        guard case .snapshot(let s1) = events[0],
              case .writeAck = events[1],
              case .snapshot(let s2) = events[2] else {
            fatalError("Expected snapshot, ack, snapshot sequence")
        }
        precondition(abs(s1.temperatureC - 22.0) < 0.001 && s1.outputPercent == 28 && !s1.isFullRegisterBlock)
        precondition(abs(s2.temperatureC - 22.3) < 0.001 && s2.outputPercent == 100 && !s2.isFullRegisterBlock)
    }

    private static func testRejectCorruptedCRC() {
        let decoder = PanlvWaterCoolerDecoder()
        let bad = data("01 04 04 00 DC 00 1C FF FF")
        precondition(decoder.feed(bad).isEmpty)
    }

    private static func testEffectiveRPMCalculation() {
        precondition(PanlvWaterCoolerProtocol.defaultRatedMaxRPM == 17000)
        precondition(PanlvWaterCoolerProtocol.effectiveRPM(outputPercent: 0, ratedMaxRPM: 17000) == 0)
        precondition(PanlvWaterCoolerProtocol.effectiveRPM(outputPercent: 28, ratedMaxRPM: 17000) == 4760)
        precondition(PanlvWaterCoolerProtocol.effectiveRPM(outputPercent: 100, ratedMaxRPM: 17000) == 17000)
        precondition(PanlvWaterCoolerProtocol.effectiveRPM(outputPercent: 28, ratedMaxRPM: 17000, reportedRPM: 1820) == 1820)
    }
}
