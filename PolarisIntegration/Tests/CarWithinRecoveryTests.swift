import Foundation

@main
enum CarWithinRecoveryTests {
    static func main() {
        // 1. KeyframeRequestSchedule: coalesce within 250ms & cancel deferred send on natural IDR.
        var schedule = KeyframeRequestSchedule()
        precondition(schedule.request(reason: "v1", nowNanoseconds: 1_000_000_000) == .sendNow)
        let attempt = schedule.beginAttempt(nowNanoseconds: 1_000_000_000)
        precondition(attempt?.number == 1)
        precondition(schedule.request(reason: "v2", nowNanoseconds: 1_040_000_000) == .coalesced)
        let arrival = schedule.arrived(nowNanoseconds: 1_070_000_000)
        precondition(arrival?.attempts == 1 && arrival?.elapsedMilliseconds == 70)

        guard case let .sendAfter(_, reqID) = schedule.request(reason: "v1", nowNanoseconds: 1_100_000_000) else {
            fatalError("Expected deferred send within throttle window")
        }
        let natural = schedule.arrived(nowNanoseconds: 1_180_000_000)
        precondition(natural?.attempts == 0)
        precondition(!schedule.consumeScheduledThrottle(requestID: reqID))

        // 2. CodecCooldownRecovery: 0.5s cooldown & scheduled retry after lockscreen decode error.
        var cooldown = CodecCooldownRecovery()
        precondition(cooldown.canRebuild(at: 10.0))
        precondition(cooldown.keyframeAction(at: 10.0) == .requestNow)
        precondition(cooldown.recordFailure(at: 20.0))
        precondition(!cooldown.canRebuild(at: 20.1))
        guard case let .scheduleAfter(delay, token) = cooldown.keyframeAction(at: 20.0) else {
            fatalError("Expected cooldown schedule")
        }
        precondition(abs(delay - 0.52) < 0.001)
        precondition(cooldown.keyframeAction(at: 20.08) == .coalesced)
        precondition(cooldown.fireScheduledKeyframe(token: token, at: 20.52, stillNeeded: true) == .requestNow)

        // 3. PullStallWatchdog: IDR refresh after cooldown & encoder rebuild after 2s drop.
        var watchdog = PullStallWatchdog()
        watchdog.recordDecodedFrame(at: 100.0)
        precondition(watchdog.evaluatePull(at: 100.6, waitingForIDR: true, canRebuildCodec: true)
            == .init(rebuildEncoder: false, requestKeyframe: true))
        precondition(watchdog.evaluatePull(at: 101.2, waitingForIDR: true, canRebuildCodec: true)
            == .init(rebuildEncoder: false, requestKeyframe: false))
        watchdog.recordEncodeOutcome(succeeded: false, at: 102.0)
        precondition(watchdog.evaluatePull(at: 104.0, waitingForIDR: false, canRebuildCodec: true)
            == .init(rebuildEncoder: true, requestKeyframe: false))

        // 4. InstrumentTouchDecoder: clamping, orphan move ignore, 2-slot cap, releaseAll on disconnect.
        precondition(InstrumentTouchDecoder.clampNormalized(-0.2) == 0.0)
        precondition(InstrumentTouchDecoder.clampNormalized(1.8) == 1.0)
        precondition(InstrumentTouchDecoder.clampNormalized(.nan) == nil)

        var decoder = InstrumentTouchDecoder(canvasWidth: 1000, canvasHeight: 500)
        func frame(action: UInt16, x: UInt16, y: UInt16, id: UInt16) -> Data {
            Data([
                UInt8(action & 0xFF), UInt8(action >> 8),
                UInt8(x & 0xFF), UInt8(x >> 8),
                UInt8(y & 0xFF), UInt8(y >> 8),
                UInt8(id & 0xFF), UInt8(id >> 8),
            ])
        }
        // Orphan move ignored
        precondition(decoder.consume(frame(action: 3, x: 500, y: 250, id: 7)).isEmpty)
        // Down clamped beyond canvas edge
        let p1 = decoder.consume(frame(action: 2, x: 1500, y: 250, id: 7))
        precondition(p1 == [InstrumentTouchPoint(id: 7, x: 1.0, y: 0.5, down: true)])
        precondition(decoder.consume(frame(action: 2, x: 200, y: 100, id: 8)).count == 1)
        // Third concurrent touch rejected (CarPlay exposes 2 slots)
        precondition(decoder.consume(frame(action: 2, x: 300, y: 100, id: 9)).isEmpty)
        // Release all emits ups in stable order
        let releases = decoder.releaseAll()
        precondition(releases.map(\.id) == [7, 8] && releases.allSatisfy { !$0.down })
        precondition(decoder.heldPoints.isEmpty)

        print("CarWithin keyframe recovery and instrument touch contracts passed.")
    }
}
