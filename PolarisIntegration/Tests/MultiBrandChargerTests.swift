import Foundation

@main
struct MultiBrandChargerTests {
    static func main() {
        testBrandDetection()
        testBenfuPassive()
        testLxyPollingAndDecode()
        testMlcBPollingAndDecode()
        testYingmengModbusVersionAndRealtime()
        testHWSmartAuthAndRealtime()
        testCanBluetoothPassive()
        testFullglowRealCaptureAndSetCurrent()
        print("POLARIS multi-brand charger protocol contracts passed")
    }

    private static func approx(_ a: Double, _ b: Double, tol: Double = 0.01) -> Bool {
        abs(a - b) <= tol
    }

    private static func f32Bytes(_ value: Float) -> [UInt8] {
        let bits = value.bitPattern
        return [
            UInt8(bits & 0xFF),
            UInt8((bits >> 8) & 0xFF),
            UInt8((bits >> 16) & 0xFF),
            UInt8((bits >> 24) & 0xFF)
        ]
    }

    private static func testBrandDetection() {
        precondition(ChargerBrand.detect(name: "BF_Charger_123") == .benfu)
        precondition(ChargerBrand.detect(name: "CAN_V133") == .canBluetooth)
        precondition(ChargerBrand.detect(name: "can_lower") == nil)
        precondition(ChargerBrand.detect(name: "LXY-6020") == .lxy)
        precondition(ChargerBrand.detect(name: "MLC-7210") == .mlcB)
        precondition(ChargerBrand.detect(name: "JC-01", serviceUUIDs: ["00010203-0405-0607-0809-0A0B0C0D1910"]) == .yingmeng)
        precondition(ChargerBrand.detect(name: "HW_CHARGER_01") == .hwSmart)
        precondition(ChargerBrand.detect(name: "FULLGLOW") == .fullglow)
        precondition(ChargerBrand.detect(name: "", manufacturerData: Data([0x90, 0x13, 0x01])) == .ant)
        precondition(!ChargerBrand.ant.isReadOnly)
        precondition(!ChargerBrand.fullglow.isReadOnly)
        for brand in ChargerBrand.allCases where brand != .ant && brand != .fullglow {
            precondition(brand.isReadOnly, "\(brand) must stay read-only")
        }
    }

    private static func testBenfuPassive() {
        let session = MultiBrandChargerSession(brand: .benfu)
        precondition(session.nextPollRequest() == nil, "Benfu is passive")
        var frame = [UInt8](repeating: 0, count: 20)
        frame[5] = 1                   // state = 1
        frame[10] = 0x04; frame[11] = 0xB0 // current = 1200 -> 12.00 A
        frame[12] = 0x1E; frame[13] = 0xDC // voltage = 7900 -> 79.00 V
        frame[14] = 0x00; frame[15] = 0x2A // mosTemp = 42 C
        frame[16] = 0x00; frame[17] = 0x23 // radiatorTemp = 35 C
        frame[18] = 0x01; frame[19] = 0xF4 // chargedAh = 500 -> 5.00 Ah
        let events = session.feed(Data(frame), now: 100)
        guard case .telemetry(let r)? = events.first else { fatalError("Expected Benfu telemetry") }
        precondition(approx(r.voltage, 79.0) && approx(r.current, 12.0))
        precondition(r.temperatures == [42, 35] && approx(r.chargedAh ?? 0, 5.0) && r.stateCode == 1)

        // Invalid state > 2 rejected
        frame[5] = 3
        if case .telemetry = session.feed(Data(frame), now: 101).first { fatalError("State 3 must be rejected") }
    }

    private static func testLxyPollingAndDecode() {
        let session = MultiBrandChargerSession(brand: .lxy)
        let req = session.nextPollRequest()
        precondition(req?.data == Data([0x5E, 0x5E, 0x02, 0x04, 0x06]))

        var frame = [UInt8](repeating: 0, count: 20)
        frame[0] = 0x5E; frame[1] = 0x5E
        frame[2] = 17                  // totalLen = 17 + 3 = 20
        frame[3] = 0x84
        frame[7] = 0x03; frame[8] = 0x16 // 790 -> 79.0 V
        frame[9] = 0x00; frame[10] = 0x64 // 100 -> 10.0 A
        frame[14] = 38; frame[15] = 41
        frame[19] = frame.prefix(19).reduce(0) { $0 ^ $1 }

        // Feed fragmented in two BLE packets
        precondition(session.feed(Data(frame.prefix(8)), now: 100).isEmpty)
        let events = session.feed(Data(frame.dropFirst(8)), now: 100.2)
        guard case .telemetry(let r)? = events.first else { fatalError("Expected LXY telemetry") }
        precondition(approx(r.voltage, 79.0) && approx(r.current, 10.0) && r.temperatures == [38, 41])

        // Corrupted checksum rejected
        frame[19] ^= 0x01
        if case .telemetry = session.feed(Data(frame), now: 101).first { fatalError("Bad XOR must be rejected") }
    }

    private static func testMlcBPollingAndDecode() {
        let session = MultiBrandChargerSession(brand: .mlcB)
        precondition(session.nextPollRequest()?.data == Data([0x5E, 0x5E, 0x02, 0x04, 0x06]))

        var frame = [UInt8](repeating: 0, count: 27)
        frame[0] = 0x5E; frame[1] = 0x5E
        frame[2] = 24                  // totalLen = 27
        frame[3] = 0x84
        frame[4] = 0x1E; frame[5] = 0xA0 // 7840 -> 78.40 V
        frame[6] = 0x05; frame[7] = 0xDC // 1500 -> 15.00 A
        frame[26] = frame.prefix(26).reduce(0) { $0 ^ $1 }
        let events = session.feed(Data(frame), now: 100)
        guard case .telemetry(let r)? = events.first else { fatalError("Expected MLC-B telemetry") }
        precondition(approx(r.voltage, 78.4) && approx(r.current, 15.0))

        // Error frame 0x42 (len 6)
        var err: [UInt8] = [0x5E, 0x5E, 0x03, 0x42, 0x01, 0x00]
        err[5] = err.prefix(5).reduce(0) { $0 ^ $1 }
        guard case .deviceError? = session.feed(Data(err), now: 101).first else {
            fatalError("Expected MLC error frame")
        }
    }

    private static func testYingmengModbusVersionAndRealtime() {
        let session = MultiBrandChargerSession(brand: .yingmeng)
        // Step 1: version query must match exact hex 0103001A0003240C
        let verReq = session.nextPollRequest()
        precondition(verReq?.data == Data([0x01, 0x03, 0x00, 0x1A, 0x00, 0x03, 0x24, 0x0C]))

        // Device responds with v3 marker 0x0202 (514)
        var verResp: [UInt8] = [0x01, 0x03, 0x06, 0x02, 0x02, 0x00, 0x00, 0x00, 0x00]
        let verCRC = MultiBrandChargerSession.crc16Modbus(verResp)
        verResp.append(UInt8(verCRC & 0xFF))
        verResp.append(UInt8(verCRC >> 8))
        let verEvents = session.feed(Data(verResp), now: 100)
        precondition(verEvents == [.versionDetected(3)] && session.yingmengVersion == 3)

        // Step 2: realtime query for v3 must match exact hex 0103000000230413
        let rtReq = session.nextPollRequest()
        precondition(rtReq?.data == Data([0x01, 0x03, 0x00, 0x00, 0x00, 0x23, 0x04, 0x13]))

        // Device responds with 70 bytes (35 registers): voltage = 83.2V (832), current = 8.50A (850)
        var rtResp: [UInt8] = [0x01, 0x03, 70] + [UInt8](repeating: 0, count: 70)
        rtResp[3] = 0x03; rtResp[4] = 0x40 // 832 -> 83.2 V
        rtResp[5] = 0x03; rtResp[6] = 0x52 // 850 -> 8.50 A
        let rtCRC = MultiBrandChargerSession.crc16Modbus(rtResp)
        rtResp.append(UInt8(rtCRC & 0xFF))
        rtResp.append(UInt8(rtCRC >> 8))
        let rtEvents = session.feed(Data(rtResp), now: 102)
        guard case .telemetry(let r)? = rtEvents.first else { fatalError("Expected Yingmeng telemetry") }
        precondition(approx(r.voltage, 83.2) && approx(r.current, 8.5))
    }

    private static func testHWSmartAuthAndRealtime() {
        let session = MultiBrandChargerSession(brand: .hwSmart, credential: "123456")
        let authReq = session.nextPollRequest()
        guard let authBytes = authReq?.data else { fatalError("Expected HW Smart auth frame") }
        precondition(authBytes.count == 36 && authBytes[0] == 0x23 && authBytes[1] == 0x02)
        // MD5("123456") uppercase = E10ADC3949BA59ABBE56E057F20F883E
        let md5ASCII = String(bytes: authBytes[2..<34], encoding: .ascii)
        precondition(md5ASCII == "E10ADC3949BA59ABBE56E057F20F883E")
        let expectedSum = authBytes[1..<35].reduce(UInt8(0)) { $0 &+ $1 }
        precondition(authBytes[35] == expectedSum)

        // Auth OK response: [0x03, 0x02, 0x01, 0x03]
        let ackEvents = session.feed(Data([0x03, 0x02, 0x01, 0x03]), now: 100)
        precondition(ackEvents == [.authenticated] && session.hwAuthenticated)

        // Next request is 02 06 06
        precondition(session.nextPollRequest()?.data == Data([0x02, 0x06, 0x06]))

        // Build 49-byte telemetry response
        var payload = [UInt8](repeating: 0, count: 46)
        payload.replaceSubrange(12..<16, with: f32Bytes(36.5))   // temp 1
        payload.replaceSubrange(16..<20, with: f32Bytes(-999))   // temp 2 absent
        payload.replaceSubrange(20..<24, with: f32Bytes(81.6))   // voltage
        payload.replaceSubrange(24..<28, with: f32Bytes(11.25))  // current
        payload[36] = 1                                          // state = 1
        payload.replaceSubrange(37..<41, with: f32Bytes(12.4))   // chargedAh
        var resp: [UInt8] = [48, 0x06] + payload
        let sum = resp[1..<48].reduce(UInt8(0)) { $0 &+ $1 }
        resp.append(sum)

        // Feed fragmented in 20B chunks
        precondition(session.feed(Data(resp[0..<20]), now: 101).isEmpty)
        precondition(session.feed(Data(resp[20..<40]), now: 101.05).isEmpty)
        let events = session.feed(Data(resp[40..<49]), now: 101.1)
        guard case .telemetry(let r)? = events.first else { fatalError("Expected HW Smart telemetry") }
        precondition(approx(r.voltage, 81.6) && approx(r.current, 11.25))
        precondition(r.temperatures.count == 1 && approx(r.temperatures[0], 36.5))
        precondition(approx(r.chargedAh ?? 0, 12.4) && r.stateCode == 1)
    }

    private static func testCanBluetoothPassive() {
        let session = MultiBrandChargerSession(brand: .canBluetooth)
        precondition(session.nextPollRequest() == nil, "CAN_v133 is passive")
        var frame: [UInt8] = [0xFA]
        frame.append(contentsOf: f32Bytes(76.8))
        frame.append(contentsOf: f32Bytes(9.5))
        frame.append(contentsOf: f32Bytes(729.6))
        frame.append(contentsOf: f32Bytes(0))
        frame.append(contentsOf: f32Bytes(0))
        frame.append(contentsOf: f32Bytes(0))
        precondition(frame.count == 25)
        let events = session.feed(Data(frame), now: 100)
        guard case .telemetry(let r)? = events.first else { fatalError("Expected CAN_v133 telemetry") }
        precondition(approx(r.voltage, 76.8) && approx(r.current, 9.5) && approx(r.effectivePower, 729.6))
    }

    private static func hexData(_ hex: String) -> Data {
        var bytes: [UInt8] = []
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            bytes.append(UInt8(hex[idx..<next], radix: 16)!)
            idx = next
        }
        return Data(bytes)
    }

    private static func testFullglowRealCaptureAndSetCurrent() {
        let session = MultiBrandChargerSession(brand: .fullglow)
        precondition(session.nextPollRequest() == nil, "FULLGLOW telemetry is passive")
        precondition(ChargerBrand.fullglow.serviceID == "FFE0")
        precondition(ChargerBrand.fullglow.notifyID == "FFE1")
        precondition(ChargerBrand.fullglow.writeID == "FFE2")
        precondition(ChargerBrand.fullglow.prefersWriteWithResponse)

        // 忽略 9B "FULLGLOW\0" 心跳
        precondition(session.feed(hexData("46554c4c474c4f5700"), now: 100).isEmpty)

        // 实机抓包帧 1：待机（电池未连接，需求 84V/10A，输入 223.8V/0.1A，21°C/21°C，允许 66~101V / 2~60A）
        let standbyHex = "fe000020d003e890435802000000003d0508be0001017f3d01090000030000000001210000209e01f401006401140019c8277400c81770001b5823f0000000000000000000000000"
        let standbyEvents = session.feed(hexData(standbyHex), now: 101)
        guard case .telemetry(let r1)? = standbyEvents.first, let fg1 = r1.fullglow else {
            fatalError("Expected FULLGLOW standby telemetry")
        }
        precondition(!fg1.batteryConnected)
        precondition(fg1.devicePassword == "904358")
        precondition(fg1.autoShutdownOnFull && !fg1.nightMode && !fg1.forceOutput && fg1.chargingAnimationEnabled)
        precondition(approx(fg1.demandVoltage, 84.0) && approx(fg1.demandCurrent, 10.0))
        precondition(fg1.outputStateCode == 2 && fg1.outputStateText == "待机")
        precondition(approx(fg1.outputVoltage, 0.0) && approx(fg1.outputCurrent, 0.0))
        precondition(approx(fg1.inputVoltage, 223.8) && approx(fg1.inputCurrent, 0.1))
        precondition(approx(fg1.workTempC, 21.0) && approx(fg1.inputTempC, 21.0))
        precondition(approx(fg1.minVoltage, 66.0) && approx(fg1.maxVoltage, 101.0))
        precondition(approx(fg1.minCurrent, 2.0) && approx(fg1.maxCurrent, 60.0))

        // 实机抓包帧 2：13A 充电中（81.41V / 12.87A，内部 81.70V，输入 221.1V / 5.2A，22°C/21°C，已充 0.12Ah）
        let chargingHex = "fe010020d00514904358051fcd05073e0508a3003401c13d000900000500011fea01210000209e01f401006401140019c8277400c81770001b5823f00000000c0000000000000000"
        // 测试低 MTU 分片重组
        let chargingData = hexData(chargingHex)
        precondition(session.feed(chargingData.prefix(20), now: 102).isEmpty)
        let chargingEvents = session.feed(chargingData.dropFirst(20), now: 102.05)
        guard case .telemetry(let r2)? = chargingEvents.first, let fg2 = r2.fullglow else {
            fatalError("Expected FULLGLOW charging telemetry")
        }
        precondition(fg2.batteryConnected && fg2.outputStateCode == 5 && fg2.outputStateText == "充电中")
        precondition(fg2.devicePassword == "904358")
        precondition(approx(fg2.demandVoltage, 84.0) && approx(fg2.demandCurrent, 13.0))
        precondition(approx(fg2.outputVoltage, 81.41) && approx(fg2.outputCurrent, 12.87))
        precondition(approx(fg2.internalVoltage, 81.70))
        precondition(approx(fg2.inputVoltage, 221.1) && approx(fg2.inputCurrent, 5.2))
        precondition(approx(fg2.pfcBusVoltage, 449.0))
        precondition(approx(fg2.workTempC, 22.0) && approx(fg2.inputTempC, 21.0))
        precondition(approx(fg2.chargedAh, 0.12))

        // 校验全部写帧与两次实机抓包逐字节完全一致
        precondition(MultiBrandChargerSession.fullglowHandshakeFrame() == hexData("ef470f0f060f1919eb000074345957215cdd3a16"))
        precondition(MultiBrandChargerSession.fullglowUnlockFrame() == hexData("ef470f0f060f191902000174345957215cdd3a16"))
        precondition(MultiBrandChargerSession.fullglowSetVoltageFrame(volts: 80.0) == hexData("ef470f0f060f1919f31f4074345957215cdd3a16"))
        precondition(MultiBrandChargerSession.fullglowSetVoltageFrame(volts: 66.0) == hexData("ef470f0f060f1919f319c874345957215cdd3a16"))
        precondition(MultiBrandChargerSession.fullglowSetVoltageFrame(volts: 100.0) == hexData("ef470f0f060f1919f3271074345957215cdd3a16"))
        precondition(MultiBrandChargerSession.fullglowSetVoltageFrame(volts: 65.9) == nil)
        precondition(MultiBrandChargerSession.fullglowSetVoltageFrame(volts: 101.1) == nil)
        precondition(MultiBrandChargerSession.fullglowSetVoltageFrame(volts: 101.0) != nil)
        precondition(MultiBrandChargerSession.fullglowSetCurrentFrame(amps: 10.0) == hexData("ef470f0f060f1919f403e874345957215cdd3a16"))
        precondition(MultiBrandChargerSession.fullglowSetCurrentFrame(amps: 8.0) == hexData("ef470f0f060f1919f4032074345957215cdd3a16"))
        precondition(MultiBrandChargerSession.fullglowSetCurrentFrame(amps: 12.0) == hexData("ef470f0f060f1919f404b074345957215cdd3a16"))
        precondition(MultiBrandChargerSession.fullglowSetCurrentFrame(amps: 13.0) == hexData("ef470f0f060f1919f4051474345957215cdd3a16"))
        precondition(MultiBrandChargerSession.fullglowSetCurrentFrame(amps: 2.0) != nil)
        precondition(MultiBrandChargerSession.fullglowSetCurrentFrame(amps: 60.0) != nil)
        precondition(MultiBrandChargerSession.fullglowSetCurrentFrame(amps: 1.9) == nil)
        precondition(MultiBrandChargerSession.fullglowSetCurrentFrame(amps: 60.1) == nil)
        precondition(MultiBrandChargerSession.fullglowSetAutoShutdownFrame(false) == hexData("ef470f0f060f1919e1000074345957215cdd3a16"))
        precondition(MultiBrandChargerSession.fullglowSetAutoShutdownFrame(true) == hexData("ef470f0f060f1919e1000174345957215cdd3a16"))
        precondition(MultiBrandChargerSession.fullglowSetNightModeFrame(true) == hexData("ef470f0f060f1919f2000174345957215cdd3a16"))
        precondition(MultiBrandChargerSession.fullglowSetNightModeFrame(false) == hexData("ef470f0f060f1919f2000074345957215cdd3a16"))
        precondition(MultiBrandChargerSession.fullglowSetForceOutputFrame(true) == hexData("ef470f0f060f1919f7000174345957215cdd3a16"))
        precondition(MultiBrandChargerSession.fullglowSetForceOutputFrame(false) == hexData("ef470f0f060f1919f7000074345957215cdd3a16"))
        precondition(MultiBrandChargerSession.fullglowSetChargingAnimationFrame(false) == hexData("ef470f0f060f1919fb000074345957215cdd3a16"))
        precondition(MultiBrandChargerSession.fullglowSetChargingAnimationFrame(true) == hexData("ef470f0f060f1919fb000174345957215cdd3a16"))
    }
}
