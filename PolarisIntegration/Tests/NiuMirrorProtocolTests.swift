import Foundation

@main
struct NiuMirrorProtocolTests {
    static func main() {
        testControlFrameCRC16MatchesOfficialCaptures()
        testCountdownFragmentationAndZeroChecksum()
        testTimestampCountdownFragmentation()
        testTimestampOffsetFragmentation()
        testReplyParser()
        testPresetProfiles()
        testSplitParameterSets()
        testPatchSPSLevelAndPadParameterSet()
        testEffectiveSPSLevelBitrateAndIPResolution()
        testStripAUDAndContainsNAL()
        print("POLARIS NIU mirror protocol contracts passed")
    }

    private static func testControlFrameCRC16MatchesOfficialCaptures() {
        for (name, frame) in [
            ("handshake", NiuMirrorProtocol.handshakeFrame),
            ("start", NiuMirrorProtocol.startFrame),
            ("stop", NiuMirrorProtocol.stopFrame),
        ] {
            let bytes = [UInt8](frame)
            precondition(bytes.first == 0x5A && bytes[1] == 0xA5 && bytes.last == 0x96, "\(name) framing mismatch")
            let body = Data(bytes.dropLast(3))
            let expectedCRC = (UInt16(bytes[bytes.count - 3]) << 8) | UInt16(bytes[bytes.count - 2])
            let actualCRC = NiuMirrorProtocol.crc16(body)
            precondition(actualCRC == expectedCRC, "\(name) CRC16 mismatch: got \(String(format: "%04X", actualCRC)), expected \(String(format: "%04X", expectedCRC))")
        }
    }

    private static func testCountdownFragmentationAndZeroChecksum() {
        let sample = Data((0..<9000).map { UInt8($0 & 0xFF) })
        let crcPackets = NiuMirrorProtocol.videoPackets(accessUnit: sample, mode: .countdown, useCRC16: true)
        precondition(crcPackets.count == 3, "9000 bytes must split into 3 chunks of <=4096")

        let expectedRemainders: [UInt16] = [2, 1, 0]
        let expectedChunks = [4096, 4096, 808]
        for (i, packet) in crcPackets.enumerated() {
            let b = [UInt8](packet)
            precondition(b[0] == 0x5A && b[1] == 0xA5 && b.last == 0x96)
            let lenField = (Int(b[2]) << 8) | Int(b[3])
            precondition(lenField == expectedChunks[i] + 16)
            precondition(b[4] == 0x03 && b[5] == 0x05)
            let total = (Int(b[12]) << 16) | (Int(b[13]) << 8) | Int(b[14])
            precondition(total == sample.count)
            let rem = (UInt16(b[15]) << 8) | UInt16(b[16])
            precondition(rem == expectedRemainders[i])
            let body = Data(b.dropLast(3))
            let crc = (UInt16(b[b.count - 3]) << 8) | UInt16(b[b.count - 2])
            precondition(crc == NiuMirrorProtocol.crc16(body))
        }

        let zeroPackets = NiuMirrorProtocol.videoPackets(accessUnit: sample, mode: .countdown, useCRC16: false)
        precondition(zeroPackets.count == 3)
        for packet in zeroPackets {
            let b = [UInt8](packet)
            precondition(b[b.count - 3] == 0 && b[b.count - 2] == 0 && b.last == 0x96)
        }
    }

    private static func testTimestampCountdownFragmentation() {
        let sample = Data(repeating: 0xAA, count: 5000)
        let ts: UInt64 = 1_760_000_123
        let packets = NiuMirrorProtocol.videoPackets(accessUnit: sample, mode: .timestampCountdown, useCRC16: false, timestamp: ts)
        precondition(packets.count == 2)
        for (i, packet) in packets.enumerated() {
            let b = [UInt8](packet)
            precondition(b[0] == 0x5A && b[1] == 0xA5 && b[4] == 0x03 && b[5] == 0x05 && b.last == 0x96)
            precondition(Int(b[6]) == i)
            let packetTS = (UInt32(b[7]) << 24) | (UInt32(b[8]) << 16) | (UInt32(b[9]) << 8) | UInt32(b[10])
            precondition(packetTS == UInt32(ts))
            let rem = (UInt16(b[15]) << 8) | UInt16(b[16])
            precondition(rem == UInt16(1 - i))
            // Mandatory CRC16 even if caller passed useCRC16: false
            let crc = (UInt16(b[b.count - 3]) << 8) | UInt16(b[b.count - 2])
            precondition(crc == NiuMirrorProtocol.crc16(Data(b.dropLast(3))))
        }
    }

    private static func testTimestampOffsetFragmentation() {
        let sample = Data(repeating: 0x55, count: 4500)
        let packets = NiuMirrorProtocol.videoPackets(accessUnit: sample, mode: .timestampOffset, timestamp: 12_345)
        precondition(packets.count == 2)
        let p0 = [UInt8](packets[0])
        let p1 = [UInt8](packets[1])
        precondition(p0[10] == 0x4C && p1[10] == 0x4C)
        let off0 = (UInt32(p0[15]) << 24) | (UInt32(p0[16]) << 16) | (UInt32(p0[17]) << 8) | UInt32(p0[18])
        let off1 = (UInt32(p1[15]) << 24) | (UInt32(p1[16]) << 16) | (UInt32(p1[17]) << 8) | UInt32(p1[18])
        precondition(off0 == 0 && off1 == 4096)
    }

    private static func testReplyParser() {
        let ack = NiuMirrorProtocol.parseReply(header: Data([0x5A, 0xA5, 0x00, 0x04]), payload: Data([0x06, 0x07, 0x00, 0x96]))
        precondition(ack == .startAck(status: 0))

        let stop = NiuMirrorProtocol.parseReply(header: Data([0x5A, 0xA5, 0x00, 0x04]), payload: Data([0x06, 0x08, 0x00, 0x96]))
        precondition(stop == .stopAck(status: 0))

        let hb = NiuMirrorProtocol.parseReply(header: Data([0x5A, 0xA5, 0x00, 0x03]), payload: Data([0x06, 0x09, 0x96]))
        precondition(hb == .heartbeat)

        // Reject bad tail or header
        precondition(NiuMirrorProtocol.parseReply(header: Data([0x5A, 0xA5, 0x00, 0x03]), payload: Data([0x06, 0x09, 0x00])) == nil)
        precondition(NiuMirrorProtocol.parseReply(header: Data([0x00, 0x00, 0x00, 0x03]), payload: Data([0x06, 0x09, 0x96])) == nil)
    }

    private static func testPresetProfiles() {
        precondition(NiuMirrorProtocol.presets.count == 8)
        let nxt = NiuMirrorProtocol.presetProfile(forTargetID: "niuNXTHyper2024")!
        precondition(nxt.width == 800 && nxt.height == 260 && nxt.fps == 30 && nxt.framingMode == .countdown && nxt.useCRC16 && nxt.sendPeriodicHeartbeat)
        let nxWind = NiuMirrorProtocol.presetProfile(forTargetID: "niuNXWindPro2026")!
        precondition(nxWind.width == 800 && nxWind.height == 480 && nxWind.fps == 15 && nxWind.startupPolicy == .doubleStart && !nxWind.useCRC16 && nxWind.patchSPSLevelIDC == 22 && !nxWind.sendPeriodicHeartbeat)
        let nx25 = NiuMirrorProtocol.presetProfile(forTargetID: "niuNXPro2025")!
        precondition(nx25.width == 800 && nx25.height == 336 && !nx25.sendPeriodicHeartbeat)
        let u3 = NiuMirrorProtocol.presetProfile(forTargetID: "niuU3Pro2026")!
        precondition(u3.width == 480 && u3.height == 192 && u3.framingMode == .timestampCountdown && !u3.sendPeriodicHeartbeat)
    }

    private static func testSplitParameterSets() {
        // 4-byte Annex-B SPS(7) + PPS(8) + IDR(5)
        let sps = Data([0x00, 0x00, 0x00, 0x01, 0x67, 0x64, 0x00, 0x1F])
        let pps = Data([0x00, 0x00, 0x00, 0x01, 0x68, 0xEE, 0x3C, 0x80])
        let idr = Data([0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84, 0x21])
        let parts = NiuMirrorProtocol.splitParameterSets(sps + pps + idr)
        precondition(parts.count == 2)
        precondition(parts[0] == sps + pps)
        precondition(parts[1] == idr)

        // Non-IDR P-frame stays intact
        let pFrame = Data([0x00, 0x00, 0x01, 0x41, 0x9A, 0x22])
        let intact = NiuMirrorProtocol.splitParameterSets(pFrame)
        precondition(intact.count == 1 && intact[0] == pFrame)
    }

    private static func testPatchSPSLevelAndPadParameterSet() {
        let sps = Data([0x00, 0x00, 0x00, 0x01, 0x67, 0x64, 0x00, 0x1F, 0xAC])
        let pps = Data([0x00, 0x00, 0x00, 0x01, 0x68, 0xEE, 0x3C, 0x80])
        let patched = NiuMirrorProtocol.patchSPSLevel(sps + pps, levelIDC: 22)
        let bytes = [UInt8](patched)
        precondition(bytes[7] == 22, "SPS level_idc must be patched to 22 (2.2)")
        precondition(bytes[8] == 0xAC, "Trailing SPS bytes must stay untouched")
        precondition(Data(bytes.suffix(pps.count)) == pps)

        let shortParam = Data(repeating: 0x01, count: 18)
        let padded = NiuMirrorProtocol.padParameterSet(shortParam, minimumBytes: 30)
        precondition(padded.count == 30)
        precondition(padded.prefix(18) == shortParam)
        precondition(padded.suffix(12) == Data(repeating: 0, count: 12))

        let longParam = Data(repeating: 0x02, count: 40)
        precondition(NiuMirrorProtocol.padParameterSet(longParam, minimumBytes: 30) == longParam)
    }

    private static func testEffectiveSPSLevelBitrateAndIPResolution() {
        // 800x480 = 1500 macroblocks; Level 2.2 caps at 40,500 MB/s (27 fps)
        precondition(NiuMirrorProtocol.effectiveSPSLevelIDC(width: 800, height: 480, fps: 13, preferredLevel: 22) == 22)
        precondition(NiuMirrorProtocol.effectiveSPSLevelIDC(width: 800, height: 480, fps: 25, preferredLevel: 22) == 22)
        precondition(NiuMirrorProtocol.effectiveSPSLevelIDC(width: 800, height: 480, fps: 27, preferredLevel: 22) == 22)
        precondition(NiuMirrorProtocol.effectiveSPSLevelIDC(width: 800, height: 480, fps: 30, preferredLevel: 22) == 30)
        precondition(NiuMirrorProtocol.effectiveSPSLevelIDC(width: 800, height: 480, fps: 60, preferredLevel: 22) == 30)
        precondition(NiuMirrorProtocol.effectiveSPSLevelIDC(width: 800, height: 260, fps: 30, preferredLevel: nil) == nil)

        // 0.40 bpp bitrate clamped 1.0-6.0 Mbps
        let nxBitrate = NiuMirrorProtocol.recommendedBitrate(width: 800, height: 480, fps: 15)
        precondition(nxBitrate == 2_304_000)
        precondition(NiuMirrorProtocol.recommendedBitrate(width: 480, height: 192, fps: 10) == 1_000_000)
        precondition(NiuMirrorProtocol.recommendedBitrate(width: 1920, height: 1080, fps: 60) == 6_000_000)

        // Dashboard AP vs phone hotspot vs manual LAN IP
        let ap = NiuMirrorProtocol.resolveTargetIP(configured: "192.168.0.1", localIP: "192.168.1.2")
        precondition(ap.ip == "192.168.1.1" && !ap.needsManualIP)
        let hotspotAuto = NiuMirrorProtocol.resolveTargetIP(configured: "192.168.1.1", localIP: "172.20.10.1")
        precondition(hotspotAuto.ip.isEmpty && hotspotAuto.needsManualIP)
        let hotspotSelf = NiuMirrorProtocol.resolveTargetIP(configured: "172.20.10.1", localIP: "172.20.10.1")
        precondition(hotspotSelf.ip.isEmpty && hotspotSelf.needsManualIP)
        let hotspotManual = NiuMirrorProtocol.resolveTargetIP(configured: "172.20.10.4", localIP: "172.20.10.1")
        precondition(hotspotManual.ip == "172.20.10.4" && !hotspotManual.needsManualIP)
        let lanManual = NiuMirrorProtocol.resolveTargetIP(configured: "192.168.31.88", localIP: "192.168.31.5")
        precondition(lanManual.ip == "192.168.31.88" && !lanManual.needsManualIP)
    }

    private static func testStripAUDAndContainsNAL() {
        let aud = Data([0x00, 0x00, 0x00, 0x01, 0x09, 0xF0])
        let sei = Data([0x00, 0x00, 0x00, 0x01, 0x06, 0x05, 0x01, 0x80])
        let sps = Data([0x00, 0x00, 0x00, 0x01, 0x67, 0x64, 0x00, 0x1E])
        let pps = Data([0x00, 0x00, 0x00, 0x01, 0x68, 0xEE, 0x3C, 0x80])
        let idr = Data([0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84])
        let merged = aud + sei + sps + pps + idr
        precondition(NiuMirrorProtocol.containsNAL(type: 9, in: merged))
        precondition(NiuMirrorProtocol.containsNAL(type: 6, in: merged))
        let strippedAUD = NiuMirrorProtocol.stripAUD(merged)
        precondition(strippedAUD == sei + sps + pps + idr)
        let strippedBoth = NiuMirrorProtocol.stripAUDAndSEI(merged)
        precondition(strippedBoth == sps + pps + idr)
        precondition(!NiuMirrorProtocol.containsNAL(type: 9, in: strippedBoth))
        precondition(!NiuMirrorProtocol.containsNAL(type: 6, in: strippedBoth))
        precondition(NiuMirrorProtocol.containsNAL(type: 7, in: strippedBoth))
        precondition(NiuMirrorProtocol.containsNAL(type: 8, in: strippedBoth))
        precondition(NiuMirrorProtocol.containsNAL(type: 5, in: strippedBoth))
    }
}
