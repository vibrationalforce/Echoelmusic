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

    /// Device check 5 of build 10095 (and question 3 of 10096) with the motor simulated: the limit
    /// turned down and up while the song plays reaches the very next pulse, on the downbeat and
    /// between, never past the ceiling, and without restarting the output. Mute stops it at once,
    /// and a later turn of the limit wakes nothing.
    @MainActor func testTurningTheLimitDuringPlaybackReachesTheNextPulseAndMuteEndsIt() async {
        let sink = HapticSink(), session = FieldHaptics(output: sink)
        let meter = MeterMap(signature: .common), quarter = MusicalTime.ticksPerQuarter
        session.setLimit(0.4)
        session.arm()
        let turns: [(limit: Double, beat: Tick)] = [(0.4, 0), (0.1, 1), (0.6, 2), (0.9, 4), (0.25, 5)]
        for turn in turns {
            session.setLimit(turn.limit)
            session.observe(tick: turn.beat * quarter, meter: meter, uptime: Double(turn.beat) / 2)
        }
        XCTAssertEqual(sink.pulses.map(\.intensity), [0.4, 0.1 * 0.55, 0.6 * 0.55, 0.65, 0.25 * 0.55])
        XCTAssertEqual(sink.pulses.map(\.texture), [.crisp, .rounded, .rounded, .crisp, .rounded])
        XCTAssertEqual(sink.started, 1, "the output started once, at the opt-in")
        XCTAssertEqual(sink.stops, 0)

        session.mute()
        XCTAssertEqual(sink.stops, 1, "mute stops the output at once")
        session.setLimit(0.5)
        session.observe(tick: 6 * quarter, meter: meter, uptime: 3)
        session.observe(tick: 8 * quarter, meter: meter, uptime: 4)
        XCTAssertEqual(sink.pulses.count, 5, "a turn of the limit after mute wakes nothing")
        XCTAssertEqual(sink.started, 1)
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
