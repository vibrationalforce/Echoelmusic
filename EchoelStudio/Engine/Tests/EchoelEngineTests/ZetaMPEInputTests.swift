import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelEngine

final class ZetaMPEInputTests: XCTestCase {
    typealias Event = ZetaMPEInput.Event

    func testMemberOwnersAndFullBendRangeAreDisjointFromOtherInputs() {
        let owners = (1...15).map { ZetaMember.owner(channel: UInt8($0)) }
        XCTAssertEqual(Set(owners).count, 15)
        XCTAssertTrue(owners.allSatisfy(ZetaMember.isOwner))
        XCTAssertEqual(ZetaMember.owner(channel: 0), 0)
        XCTAssertEqual(ZetaMember.owner(channel: 16), 0)
        let native = UMP.Message(group: 15, channel: 15, .channelPressure(value: 0))
        for value: UInt64 in [0, 2, native.liveNoteOwner(source: (1 << 42) - 1, key: 127), .max] {
            XCTAssertFalse(ZetaMember.isOwner(value))
        }
        XCTAssertEqual(ZetaMember.bendRatio(0), 1 / 16)
        XCTAssertEqual(ZetaMember.bendRatio(UMP.centre32), 1)
        XCTAssertEqual(ZetaMember.bendRatio(.max), 16)
    }

    func testPreStrikeAndLiveExpressionKeepTheScaleLockedPitchAndResetOnRelease() {
        var zone = ZetaMPEInput()
        var events: [Event] = []
        func send(_ status: UInt8, _ a: UInt8, _ b: UInt8 = 0, mapped: UInt8 = 74) {
            zone.receive(.init(status, a, b), mappedPitch: mapped) { events.append($0) }
        }
        send(0xef, 127, 127)
        send(0xdf, 127)
        send(0xbf, 74, 0)
        XCTAssertTrue(events.isEmpty)
        send(0x9f, 60, 110, mapped: 59)
        send(0xef, 0, 0)
        send(0xdf, 0)
        send(0xbf, 74, 64)
        send(0x9f, 60, 0)
        send(0x9f, 61, 110)
        XCTAssertEqual(events, [
            .note(channel: 15, pitch: 59, velocity: 110, record: true),
            .expression(channel: 15, pitch: 59, .pitchBend(.max)),
            .expression(channel: 15, pitch: 59, .pressure(.max)),
            .expression(channel: 15, pitch: 59, .brightness(0)),
            .expression(channel: 15, pitch: 59, .pitchBend(0)),
            .expression(channel: 15, pitch: 59, .pressure(0)),
            .expression(channel: 15, pitch: 59, .brightness(UMP.centre32)),
            .note(channel: 15, pitch: 59, velocity: 0, record: true),
            .note(channel: 15, pitch: 74, velocity: 110, record: true)
        ])
    }

    func testChannelReuseStaleReleaseAndPedalDoNotLeakIntoNextStrike() {
        var zone = ZetaMPEInput()
        var events: [Event] = []
        func send(_ status: UInt8, _ a: UInt8, _ b: UInt8) {
            zone.receive(.init(status, a, b), mappedPitch: a) { events.append($0) }
        }
        send(0x91, 60, 100)
        send(0xb0, 64, 127)
        send(0x81, 60, 40)
        XCTAssertEqual(events.count, 1)
        send(0xe1, 0, 0)
        send(0x91, 61, 100)
        send(0x81, 60, 0)
        send(0xb0, 64, 0)
        send(0xb1, 121, 0)
        send(0x91, 62, 100)
        send(0xb1, 123, 0)
        XCTAssertEqual(events, [
            .note(channel: 1, pitch: 60, velocity: 100, record: true),
            .note(channel: 1, pitch: 60, velocity: 0, record: true, lift: 40),
            .note(channel: 1, pitch: 61, velocity: 100, record: true),
            .expression(channel: 1, pitch: 61, .pitchBend(0)),
            .expression(channel: 1, pitch: 61, .reset),
            .note(channel: 1, pitch: 61, velocity: 0, record: true),
            .note(channel: 1, pitch: 62, velocity: 100, record: true),
            .note(channel: 1, pitch: 62, velocity: 0, record: true)
        ])
    }

    func testDisconnectAndManagerPanicReleaseAllMembersWithoutResettingOtherKeys() {
        for panic: UInt8? in [nil, 120, 123] {
            var zone = ZetaMPEInput()
            var events: [Event] = []
            func send(_ status: UInt8, _ a: UInt8, _ b: UInt8) {
                zone.receive(.init(status, a, b), mappedPitch: a) { events.append($0) }
            }
            send(0x91, 60, 100)
            send(0x92, 60, 80)
            send(0xb0, 64, 127)
            send(0x82, 60, 0)
            send(0xe3, 0, 0)
            events.removeAll()
            if let panic { send(0xb0, panic, 0) } else { zone.reset { events.append($0) } }
            send(0x93, 56, 80)
            send(0x83, 56, 0)
            var expected: [Event] = [
                .note(channel: 1, pitch: 60, velocity: 0, record: false),
                .note(channel: 2, pitch: 60, velocity: 0, record: true)
            ]
            if panic == 120 { expected.append(.silence(channel: 0)) }
            XCTAssertEqual(events, expected + [
                .note(channel: 3, pitch: 56, velocity: 80, record: true),
                .note(channel: 3, pitch: 56, velocity: 0, record: true)
            ])
            XCTAssertFalse(zone.receive(.init(0x90, 60, 100), mappedPitch: 60) { _ in XCTFail() })
            XCTAssertFalse(zone.receive(.init(0xb2, 1, 100), mappedPitch: 1) { _ in XCTFail() })
        }
    }

    func testManagerAndMemberBendsCombineAndReturnToRest() {
        var zone = ZetaMPEInput()
        var events: [Event] = []
        func send(_ status: UInt8, _ a: UInt8, _ b: UInt8) {
            zone.receive(.init(status, a, b), mappedPitch: a) { events.append($0) }
        }
        send(0xe0, 0, 0)
        send(0x91, 69, 100)
        send(0xe1, 0, 0)
        send(0xb0, 121, 0)
        guard case let .expression(_, _, .pitchBend(first)) = events.dropFirst().first else {
            return XCTFail("Missing manager bend at strike")
        }
        XCTAssertEqual(ZetaMember.bendRatio(first), 0.8908987, accuracy: 1e-6)
        XCTAssertEqual(events.dropFirst(2).first, .expression(channel: 1, pitch: 69, .pitchBend(0)))
        XCTAssertEqual(events.last, .expression(channel: 1, pitch: 69, .reset))
    }

    func testAllSoundOffCutsReleasedTailsOnlyOnTheAddressedMemberOrZone() throws {
        var zone = ZetaMPEInput()
        let engine = try zetaEngine(release: 5)
        func send(_ status: UInt8, _ a: UInt8, _ b: UInt8) {
            zone.receive(.init(status, a, b), mappedPitch: a) { $0.send(to: engine, slot: 0) }
        }
        func tone() -> Float {
            var left = [Float](repeating: 0, count: 512)
            var right = left
            engine.render(frameCount: 512, left: &left, right: &right)
            return engine.zetaReading(slot: 0)?.frequency ?? 0
        }
        _ = tone()
        send(0x91, 69, 92)
        send(0x92, 81, 92)
        XCTAssertEqual(tone(), 880, accuracy: 0.1)
        send(0xb0, 123, 0)
        XCTAssertEqual(tone(), 880, accuracy: 0.1, "CC123 leaves a tail")
        send(0xb2, 120, 0)
        XCTAssertEqual(tone(), 440, accuracy: 0.1, "only channel 3 loses its tail")
        send(0xb0, 120, 0)
        XCTAssertEqual(tone(), 0, "manager CC120 cuts all member tails")
        engine.playLive(slot: 0, status: 0x90, 57, 92)
        send(0x91, 69, 92)
        XCTAssertEqual(tone(), 440, accuracy: 0.1)
        send(0xb0, 120, 0)
        XCTAssertEqual(tone(), 220, accuracy: 0.1, "the ordinary voice survives")
    }

    func testFastLiftShortensOnlyItsTailAfterPedalUpAndDoesNotStick() throws {
        var zone = ZetaMPEInput()
        let engine = try zetaEngine(release: 0.4)
        func send(_ status: UInt8, _ a: UInt8, _ b: UInt8) {
            zone.receive(.init(status, a, b), mappedPitch: a) { $0.send(to: engine, slot: 0) }
        }
        func tone(after blocks: Int) -> Float {
            var left = [Float](repeating: 0, count: 240)
            var right = left
            for _ in 0..<blocks { engine.render(frameCount: 240, left: &left, right: &right) }
            return engine.zetaReading(slot: 0)?.frequency ?? 0
        }
        _ = tone(after: 1)
        send(0x91, 69, 92)
        send(0x92, 81, 92)
        send(0xb0, 64, 127)
        XCTAssertEqual(tone(after: 8), 880, accuracy: 0.1)
        send(0x81, 69, 0)
        send(0x82, 81, 127)
        XCTAssertEqual(tone(after: 30), 880, accuracy: 0.1)
        send(0xb0, 64, 0)
        XCTAssertEqual(tone(after: 30), 440, accuracy: 0.1)
        XCTAssertEqual(tone(after: 60), 0)
        send(0x92, 81, 92)
        _ = tone(after: 8)
        send(0x92, 81, 0)
        XCTAssertEqual(tone(after: 30), 880, accuracy: 0.1)
    }

    private func zetaEngine(release: Double) throws -> EngineCore {
        var project = Project(tempo: 120)
        let id = TrackID()
        try Command.addTrack(id: id, name: "Zeta", kind: .instrument, index: nil).apply(to: &project)
        let settings: [(SynthParameter, Double)] = [
            (.engine, Double(SynthParameter.zetaEngineIndex)), (.character, 1), (.sustain, 1),
            (.attack, 0.001), (.release, release), (.filterAmount, 0), (.cutoff, 12_000)
        ]
        for (parameter, value) in settings {
            try Command.setInstrumentParameter(id, key: parameter.key.rawValue, value: value).apply(to: &project)
        }
        let engine = EngineCore(sampleRate: 48_000)
        engine.setClickEnabled(false)
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project,
                                      slots: [id: 0], sampleRate: 48_000, generation: 1))
        return engine
    }

    func testTwoSeaboardMembersSoundAUnisonThenGlideAndReleaseIndependentlyInZeta() throws {
        let engine = try zetaEngine(release: 0.005)
        var zone = ZetaMPEInput()
        func send(_ status: UInt8, _ a: UInt8, _ b: UInt8) {
            zone.receive(.init(status, a, b), mappedPitch: a) { $0.send(to: engine, slot: 0) }
        }
        func rendered() -> [Float] {
            var left = [Float](repeating: 0, count: 16_384)
            var right = left
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let a = l.baseAddress, let b = r.baseAddress else { return }
                    for i in stride(from: 0, to: l.count, by: 256) {
                        engine.render(frameCount: 256, left: a + i, right: b + i)
                    }
                }
            }
            return Array(left.suffix(8_192))
        }
        func strength(_ samples: [Float], at hz: Double) -> Double {
            var x = 0.0, y = 0.0
            let step = 2 * Double.pi * hz / 48_000
            for (i, sample) in samples.enumerated() {
                x += Double(sample) * cos(Double(i) * step)
                y += Double(sample) * sin(Double(i) * step)
            }
            return hypot(x, y) * 2 / Double(samples.count)
        }
        _ = rendered()
        send(0x91, 69, 92)
        send(0x92, 69, 92)
        send(0xe2, 0, 48) // −12 semitones
        let together = rendered()
        let fixed = strength(together, at: 440)
        let moved = strength(together, at: 220)
        XCTAssertGreaterThan(fixed, 0.003)
        XCTAssertGreaterThan(moved, 0.003)
        send(0x81, 69, 0)
        let held = rendered()
        XCTAssertGreaterThan(strength(held, at: 220), 0.7 * moved)
        XCTAssertLessThan(strength(held, at: 440), 0.06 * fixed)
        zone.reset { $0.send(to: engine, slot: 0) }
        XCTAssertLessThan(rendered().map { abs($0) }.max() ?? 1, 1e-5)
    }
}
