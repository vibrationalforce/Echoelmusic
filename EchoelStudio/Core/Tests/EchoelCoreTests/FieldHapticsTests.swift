import XCTest
@testable import EchoelCore

@MainActor
private final class HapticSink: FieldHapticOutput {
    var available = true
    var failStart = false
    var failPlay = false
    var interruption: (@MainActor @Sendable () -> Void)?
    var pulses: [FieldHapticPulse] = []
    var started = 0
    var stops = 0
    enum Failure: Error { case output }
    func start(interrupted: @escaping @MainActor @Sendable () -> Void) throws {
        started += 1
        interruption = interrupted
        if failStart { throw Failure.output }
    }
    func play(_ pulse: FieldHapticPulse) throws {
        if failPlay { throw Failure.output }
        pulses.append(pulse)
    }
    func stop() { stops += 1 }
}

final class FieldHapticsTests: XCTestCase {
    @MainActor func testOptInAndMuteRouteOnlyToDeviceAndFollowSevenEight() async {
        let sink = HapticSink(), session = FieldHaptics(output: sink)
        let meter = MeterMap(signature: TimeSignature(7, 8))
        let eighth = MusicalTime.ticksPerQuarter / 2
        session.observe(tick: 0, meter: meter, uptime: 0)
        XCTAssertTrue(sink.pulses.isEmpty)
        XCTAssertEqual(sink.started, 0)
        session.setLimit(20)
        session.arm()
        for beat in 0...7 {
            session.observe(tick: Tick(beat) * eighth, meter: meter, uptime: Double(beat))
            session.observe(tick: Tick(beat) * eighth + 1, meter: meter, uptime: Double(beat) + 0.01)
        }
        XCTAssertEqual(sink.pulses.count, 8)
        XCTAssertTrue(sink.pulses.allSatisfy { $0.zone == .localDevice && $0.intensity <= 0.65 })
        XCTAssertEqual(sink.pulses.first?.intensity, 0.65)
        XCTAssertEqual(sink.pulses[1].texture, .rounded)
        XCTAssertEqual(sink.pulses[1].intensity, 0.65 * 0.55)
        XCTAssertEqual(session.last?.position.spoken, "Bar 2, beat 1")
        XCTAssertEqual(session.last?.texture, .crisp)
        session.mute()
        session.observe(tick: 0, meter: meter, uptime: 8)
        XCTAssertEqual(sink.pulses.count, 8)
        XCTAssertEqual(sink.stops, 1)
        XCTAssertNil(session.last)
    }

    @MainActor func testExpressionShapesOnlyARealBeatWithinThePlayersLimit() async {
        let sink = HapticSink(), session = FieldHaptics(output: sink)
        let meter = MeterMap(signature: TimeSignature(7, 8))
        let beat = MusicalTime.ticksPerQuarter / 2
        session.arm()
        let strengths: [Double?] = [nil, .nan, -.infinity, -1, 0, 0.5, 1, 2]
        for (index, value) in strengths.enumerated() {
            session.observe(tick: Tick(index) * beat, meter: meter, uptime: Double(index), strength: value)
        }
        XCTAssertEqual(sink.pulses.map(\.position.beat), [6, 7, 1])
        XCTAssertEqual(sink.pulses.map(\.intensity), [0.3 * 0.55 * 0.5, 0.3 * 0.55, 0.3])
        session.observe(tick: 7 * beat + 1, meter: meter, uptime: 8, strength: 1)
        XCTAssertEqual(sink.pulses.count, 3)
    }

    @MainActor func testChangingTheLimitDuringPlaybackAffectsTheNextPulseWithoutRearming() async {
        let sink = HapticSink(), session = FieldHaptics(output: sink)
        let meter = MeterMap(signature: .common), bar = MusicalTime.ticksPerBar(.common)
        session.setLimit(0.5)
        session.observe(tick: 0, meter: meter, uptime: 0)
        XCTAssertTrue(sink.pulses.isEmpty)
        session.arm()
        session.observe(tick: bar, meter: meter, uptime: 2)
        session.setLimit(0.15)
        session.observe(tick: 2 * bar, meter: meter, uptime: 4)
        session.setLimit(0.4)
        session.observe(tick: 3 * bar, meter: meter, uptime: 6)
        XCTAssertEqual(sink.pulses.map(\.intensity), [0.5, 0.15, 0.4])
        XCTAssertEqual(sink.started, 1)
        session.mute()
        XCTAssertEqual(sink.stops, 1)
        session.setLimit(0.55)
        session.observe(tick: 4 * bar, meter: meter, uptime: 8)
        XCTAssertEqual(sink.pulses.count, 3)
        XCTAssertEqual(session.state, .off)
    }

    @MainActor func testLimitsBadClockSkippedBeatsAndRestart() async {
        let sink = HapticSink(), session = FieldHaptics(output: sink)
        let meter = MeterMap(signature: .common), quarter = MusicalTime.ticksPerQuarter
        session.arm()
        session.observe(tick: -1, meter: meter, uptime: 0)
        session.observe(tick: 0, meter: meter, uptime: .nan)
        session.observe(tick: quarter / 2, meter: meter, uptime: 0.5)
        XCTAssertTrue(sink.pulses.isEmpty)
        session.observe(tick: 2 * quarter, meter: meter, uptime: 1)
        session.observe(tick: 3 * quarter, meter: meter, uptime: 1.01)
        session.transportStopped()
        XCTAssertNil(session.last)
        session.observe(tick: 0, meter: meter, uptime: 1.05)
        XCTAssertEqual(sink.pulses.count, 1)
        session.observe(tick: quarter, meter: meter, uptime: 2)
        XCTAssertEqual(sink.pulses.count, 2)
        for bad in [Double.nan, .infinity, -.infinity, -1, 0] {
            session.setLimit(bad)
            session.arm()
            XCTAssertEqual(session.state, .off)
            XCTAssertEqual(session.limit, 0)
        }
    }

    @MainActor func testRearmingCannotBypassTheOutputRateLimit() async {
        let sink = HapticSink(), session = FieldHaptics(output: sink)
        let meter = MeterMap(signature: .common)
        session.arm()
        session.observe(tick: 0, meter: meter, uptime: 1)
        session.mute()
        session.arm()
        session.observe(tick: 0, meter: meter, uptime: 1.01)
        XCTAssertNil(session.last)
        XCTAssertEqual(sink.pulses.count, 1)
        session.observe(tick: MusicalTime.ticksPerQuarter, meter: meter, uptime: 1.125)
        XCTAssertEqual(sink.pulses.count, 2)
    }

    @MainActor func testUnavailableFailureInterruptionAndExplicitRetry() async {
        let sink = HapticSink(), session = FieldHaptics(output: sink)
        let meter = MeterMap(signature: .common)
        sink.available = false
        session.arm()
        XCTAssertEqual(session.state, .unavailable)
        XCTAssertEqual(sink.started, 0)
        sink.available = true
        sink.failStart = true
        session.arm()
        XCTAssertEqual(session.state, .interrupted)
        sink.failStart = false
        session.arm()
        let stale = sink.interruption
        sink.interruption?()
        XCTAssertEqual(session.state, .interrupted)
        session.arm()
        stale?()
        XCTAssertEqual(session.state, .armed)
        sink.failPlay = true
        session.observe(tick: 0, meter: meter, uptime: 1)
        XCTAssertEqual(session.state, .interrupted)
        XCTAssertNil(session.last)
        XCTAssertTrue(sink.pulses.isEmpty)
        session.arm()
        sink.available = false
        session.observe(tick: 0, meter: meter, uptime: 2)
        XCTAssertEqual(session.state, .unavailable)
    }
}
