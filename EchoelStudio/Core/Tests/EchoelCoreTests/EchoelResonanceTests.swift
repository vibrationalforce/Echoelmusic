import XCTest
import EchoelCore

final class EchoelResonanceTests: XCTestCase {
    typealias R = EchoelResonance
    private var available: R.Access {
        var a = R.Access()
        a.foreground = true
        a.sharing = false
        a.capturing = false
        return a
    }

    func testFailClosedAndResetWhenCrossingBoundary() throws {
        var options = R.Options()
        XCTAssertFalse(options.sound || options.pulseColour)
        XCTAssertEqual(options.pace, .free)
        XCTAssertFalse(R.Access().allows(options))
        options.sound = true
        options.pulseColour = true
        options.pace = .short
        options.select(.world)
        XCTAssertFalse(options.sound || options.pulseColour)
        XCTAssertEqual(options.pace, .free)
        options.pulseColour = true
        XCTAssertNil(R.Run(options, access: available, now: 0, utc: 10))
        options.pulseColour = false
        options.pace = .short
        XCTAssertFalse(options.valid)
        options.select(.transport)
        options.pace = .long
        XCTAssertFalse(options.valid)
    }

    func testClockUsesCommonGridAcrossTimeZonesAndDifferentDeviceUptimes() throws {
        var options = R.Options()
        options.select(.world)
        options.pace = .long
        var a = try XCTUnwrap(R.Run(options, access: available, now: 7, utc: 1_800_000_008))
        var b = try XCTUnwrap(R.Run(options, access: available, now: 309, utc: 1_800_000_009))
        XCTAssertEqual(a.delay, 2)
        XCTAssertEqual(b.delay, 1)
        _ = a.advance(access: available, now: 8, utc: 1_800_000_009)
        for t in 0...120 {
            let time = 1_800_000_009 + Double(t)
            let x = a.advance(access: available, now: 8 + Double(t), utc: time)
            let y = b.advance(access: available, now: 309 + Double(t), utc: time)
            XCTAssertEqual(x, y)
            guard case .show(let frame) = x else { return XCTFail("Missing frame") }
            if t == 0 { XCTAssertEqual(frame.cue, .waiting) }
            if t == 1 { XCTAssertEqual(frame.cue, .breatheIn) }
            if t == 5 { XCTAssertEqual(frame.cue, .breatheOut) }
        }
        XCTAssertEqual(a.advance(access: available, now: 129, utc: 1_800_000_130), .finished)
        XCTAssertEqual(a.advance(access: available, now: 129, utc: 1_800_000_130), .interrupted)
    }

    func testRejectJumpsLossOfVisibilityAndEgressWithoutAutomaticRestart() throws {
        var options = R.Options()
        options.select(.world)
        for bad in [Double.nan, .infinity, -1, 1e15] {
            XCTAssertNil(R.Run(options, access: available, now: 0, utc: bad))
            XCTAssertNil(R.Run(options, access: available, now: bad, utc: 100))
        }
        for (now, utc) in [(0.2, 101.0), (0.25, Double.nan), (-1, 99), (1.01, 101.01)] {
            var run = try XCTUnwrap(R.Run(options, access: available, now: 0, utc: 100))
            XCTAssertEqual(run.advance(access: available, now: now, utc: utc), .interrupted)
        }
        for key in [\R.Access.capturing, \.sharing, \.foreground, \.linked, \.playing] {
            var access = available
            var run = try XCTUnwrap(R.Run(options, access: access, now: 0, utc: 10))
            access[keyPath: key].toggle()
            XCTAssertEqual(run.advance(access: access, now: 0.1, utc: 10.1), .interrupted)
            XCTAssertEqual(run.advance(access: available, now: 0.2, utc: 10.2), .interrupted)
        }
    }

    func testTransportReadsMusicalPositionOnlyAndNeverPacesBreath() throws {
        var options = R.Options()
        options.select(.transport)
        var a = available
        a.linked = true
        a.playing = true
        XCTAssertFalse(a.allows(options))
        a.clockReady = true
        var run = try XCTUnwrap(R.Run(options, access: a, now: 0, utc: .nan))
        for beat in 0...48 {
            let result = run.advance(access: a, now: Double(beat)/4, utc: .nan, heardTick: Double(960 * beat))
            guard case .show(let f) = result else { return XCTFail("Missing frame") }
            XCTAssertEqual(f.cue, beat % 16 < 8 ? .firstHalf : .secondHalf)
            if beat % 16 == 0 { XCTAssertEqual(f.amplitude, 0) }
            if beat % 16 == 8 { XCTAssertEqual(f.amplitude, 1) }
        }
        XCTAssertEqual(run.advance(access: a, now: 12.1, utc: 0, heardTick: .nan), .interrupted)
    }

    func testNoHoldsAndNoNonFiniteOutput() throws {
        for pace in R.Pace.allCases {
            XCTAssertEqual(pace.amplitude(at: .nan), 0)
            XCTAssertEqual(pace.amplitude(at: .infinity), 0)
            XCTAssertEqual(pace.amplitude(at: pace.period), 0)
            for x in 0..<1000 {
                let t = pace.period * Double(x) / 1000
                let v = pace.amplitude(at: t)
                XCTAssertTrue((0...1).contains(v))
                let next = pace.amplitude(at: t + pace.period / 1000)
                if t < (pace == .short ? 3 : 4) - 0.01 { XCTAssertGreaterThan(next, v) }
                if t >= (pace == .short ? 3 : 4) { XCTAssertLessThan(next, v) }
            }
        }
    }

    func testOptInReadsOnlyTrustedSourceAndDropsImmediatelyOnExpiry() throws {
        var tint = R.Tint()
        var options = R.Options()
        func forbidden() -> FlowTempo.LivePulse? { XCTFail("Unexpected sensor read"); return nil }
        XCTAssertNil(tint.update(seconds: 0.25, options: options, access: available, reading: forbidden()))
        options.pulseColour = true
        var source = BodyChannel()
        _ = try source.step(.start(.ble, .granted), at: 0)
        var result: Double?
        for n in 0...24 {
            let t = Int64(n * 250)
            let sample = BodyChannel.Sample(source: .ble, epoch: source.epoch, sequence: Int64(n),
                                            capturedMilliseconds: t, value: 0.25, quality: 1)
            _ = try source.step(.sample(sample), at: t)
            result = tint.update(seconds: 0.25, options: options, access: available,
                                 reading: FlowTempo.LivePulse(from: source, at: t))
            if n < 20 { XCTAssertNil(result) }
        }
        XCTAssertNotNil(result)
        XCTAssertNil(tint.update(seconds: 0.25, options: options, access: available,
                                 reading: FlowTempo.LivePulse(from: source, at: 10_000)))
        var blocked = available
        blocked.sharing = true
        XCTAssertNil(tint.update(seconds: 0.25, options: options, access: blocked, reading: forbidden()))
        options.select(.world)
        XCTAssertNil(tint.update(seconds: 0.25, options: options, access: available, reading: forbidden()))
    }
}
