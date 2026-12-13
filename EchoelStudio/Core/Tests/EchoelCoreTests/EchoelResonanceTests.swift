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
        XCTAssertNil(tint.update(seconds: 0.25, options: options, access: available, reading: forbidden()))
        options.picture = .wave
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

extension EchoelResonanceTests {
    func testAccompanimentIsPrivateOptInAndResetWhenLeaving() throws {
        var o = R.Options()
        XCTAssertNil(o.accompaniment)
        o.accompaniment = .init(arc: .harp)
        XCTAssertFalse(o.valid)
        o.sound = true
        XCTAssertTrue(o.valid)
        o.accompaniment?.tuning = 399
        XCTAssertNil(R.Run(o, access: available, now: 0, utc: 5))
        o.accompaniment?.tuning = 432
        o.sound = false
        XCTAssertNil(o.accompaniment)
        o.select(.world)
        o.sound = true
        o.accompaniment = .init(arc: .wood, depth: .full, tuning: 442)
        var a = try XCTUnwrap(R.Run(o, access: available, now: 0, utc: 19))
        o.accompaniment = nil
        var b = try XCTUnwrap(R.Run(o, access: available, now: 0, utc: 19))
        XCTAssertEqual(a.delay, b.delay)
        for i in 0...12 {
            XCTAssertEqual(a.advance(access: available, now: Double(i), utc: Double(19 + i)),
                           b.advance(access: available, now: Double(i), utc: Double(19 + i)))
        }
        o.accompaniment = .init(arc: .bells)
        o.select(.transport)
        XCTAssertNil(o.accompaniment)
        o.accompaniment = .init(arc: .harp)
        XCTAssertFalse(o.valid)
        o.sound = true
        XCTAssertFalse(o.valid)
        o.select(.solo)
        XCTAssertEqual(o, R.Options())
    }

    func testArcUsesTransportShapeReturnsAndProtectsBothLanes() async throws {
        try await MainActor.run {
            let store = ProjectStore(), track = TrackID()
            let length = AcousticArc.phrase
            let x = ParameterAddress(.track(track), SynthParameter.morphX.key)
            let y = ParameterAddress(.track(track), SynthParameter.morphY.key)
            try store.perform(.addTrack(id: track, name: "Arcs", kind: .instrument, index: nil))
            XCTAssertNil(AcousticArc.harp.proposal(for: track, in: store.project, at: 0, depth: .full))
            for arc in AcousticArc.allCases {
                try store.perform(.loadInstrumentPreset(track, name: arc.rawValue))
                let before = store.project
                let patch = try XCTUnwrap(arc.settings)
                XCTAssertGreaterThan(patch.value(.acousticDetail), 0)
                XCTAssertTrue(GenesisLandscape.sounds.contains { $0.title == arc.rawValue })
                for tick in [Tick(-1), MusicalTime.maximumTick - 1, Tick.max] {
                    XCTAssertNil(arc.proposal(for: track, in: before, at: tick, depth: .full))
                }
                XCTAssertNil(arc.proposal(for: track, in: before, at: 0, depth: .still))
                let pair = try XCTUnwrap(arc.proposal(for: track, in: before, at: length + 40, depth: .full))
                XCTAssertEqual(pair.count, 2)
                for n in [0, 9, Int.max] {
                    XCTAssertNil(arc.proposal(for: track, in: before, at: 0, depth: .full, cycles: n))
                }
                var repeated = before
                let cycle = try XCTUnwrap(arc.proposal(for: track, in: before, at: 0, depth: .full, cycles: 8))
                for command in cycle { try command.apply(to: &repeated) }
                let line = try XCTUnwrap(repeated.automation(for: x))
                XCTAssertEqual(line.points.count, 513)
                for index in 0...8 {
                    XCTAssertEqual(line.value(at: Tick(index) * length), patch.value(.morphX))
                }
                try store.perform(pair, title: "One gesture")
                let opened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
                XCTAssertEqual(opened, store.project)
                let horizontal = try XCTUnwrap(opened.automation(for: x))
                let vertical = try XCTUnwrap(opened.automation(for: y))
                XCTAssertEqual(horizontal.points.count, 65)
                XCTAssertEqual(horizontal.points.map(\.tick), vertical.points.map(\.tick))
                XCTAssertEqual(horizontal.value(at: 0), patch.value(.morphX))
                XCTAssertEqual(vertical.value(at: length * 3), patch.value(.morphY))
                XCTAssertEqual(try XCTUnwrap(horizontal.value(at: length + length/2)), arc.crest.x, accuracy: 1e-10)
                XCTAssertEqual(try XCTUnwrap(vertical.value(at: length + length/2)), arc.crest.y, accuracy: 1e-10)
                for t in stride(from: length, to: length * 2, by: 37) {
                    let p = AcousticArc.Position(patch.value(.morphX), patch.value(.morphY))
                    let wave = AcousticArc.amplitude(atTick: Double(t))
                    let exact = arc.position(from: p, wave: wave, depth: .full)
                    XCTAssertEqual(try XCTUnwrap(horizontal.value(at: t)), exact.x, accuracy: 0.00061)
                    XCTAssertEqual(try XCTUnwrap(vertical.value(at: t)), exact.y, accuracy: 0.00061)
                }
                XCTAssertNil(arc.proposal(for: track, in: opened, at: 0, depth: .full))
                store.undo()
                XCTAssertEqual(store.project, before)
                for command in pair {
                    var partial = before
                    try command.apply(to: &partial)
                    XCTAssertNil(arc.proposal(for: track, in: partial, at: 0, depth: .full))
                }
            }
        }
    }
}
