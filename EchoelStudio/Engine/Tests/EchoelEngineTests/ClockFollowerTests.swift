import EchoelCore
import XCTest
@testable import EchoelEngine

final class ClockFollowerTests: XCTestCase {
    func testPacketsWithASharedTimestampKeepThePulseCountAndTempo() {
        for bpm in [120.0, 150.0] {
            for batch in [1, 2, 3, 4, 6, 8] {
                var clock = ClockFollower()
                _ = clock.receive(status: 0xFA, at: 0)
                for tick in 0...192 {
                    let at = Double((tick / batch) * batch) * 60 / (bpm * 24)
                    _ = clock.receive(status: 0xF8, at: at)
                    XCTAssertEqual(clock.position(at: at), Double(tick) * Double(ClockFollower.ticksPerPulse))
                    if tick >= 24 { XCTAssertEqual(clock.tempo, bpm) }
                    else { XCTAssertNil(clock.tempo) }
                }
            }
        }
    }

    func testFrozenTimestampsAndTransportBoundariesCannotInventTempo() {
        var clock = ClockFollower()
        for _ in 0..<100 { _ = clock.receive(status: 0xF8, at: 0) }
        _ = clock.receive(status: 0xF8, at: 2)
        XCTAssertNil(clock.tempo)
        _ = clock.receive(status: 0xF8, at: 2)
        _ = clock.receive(status: 0xFC, at: 3)
        _ = clock.receive(status: 0xFB, at: 5)
        for i in 0...24 { _ = clock.receive(status: 0xF8, at: 5 + Double(i) / 48) }
        XCTAssertEqual(clock.tempo, 120)
        _ = clock.receive(status: 0xF8, at: 5.5)
        _ = clock.receive(status: 0xF8, at: 9)
        XCTAssertEqual(clock.tempo, 120)
    }

    func testMPCPhaseAcrossTwoBossaLoopsAndContinue() throws {
        let song = try BossaNovaSession.project()
        XCTAssertEqual(song.timeSignature, TimeSignature(2, 4))
        let songEnd = Swift.max(PlaybackPlan(compiling: song).songEnd, Arranging.placedEnd(of: song))
        let loop = try XCTUnwrap(Arranging.songLoop(songEnd: songEnd, meter: song.meterMap))
        let length = loop.upperBound - loop.lowerBound
        let pulses = Int(length / ClockFollower.ticksPerPulse)
        XCTAssertEqual(loop, 0..<61_440)
        XCTAssertEqual(pulses, 1_536)
        XCTAssertEqual(ClockFollower.phaseGap(clock: 61_439, heard: -1.5, loop: loop), 0.5)
        for tempo in [120.0, 150.0] {
            var follower = ClockFollower()
            let spacing = 60.0 / (tempo * Double(ClockFollower.window))
            _ = follower.receive(status: 0xFA, at: 0)
            for pulse in 0...(2 * pulses) {
                let time = Double(pulse) * spacing
                _ = follower.receive(status: 0xF8, at: time)
                guard pulse == pulses || pulse == 2 * pulses else { continue }
                let clock = try XCTUnwrap(follower.position(at: time))
                XCTAssertEqual(clock, Double(pulse) * Double(ClockFollower.ticksPerPulse))
                XCTAssertEqual(ClockFollower.phaseGap(clock: clock, heard: 0, loop: loop), 0)
                XCTAssertEqual(ClockFollower.phaseGap(clock: clock, heard: -0.5, loop: loop), 0.5)
            }
            let played = ClockFollower.played(song, tempo: follower.tempo)
            XCTAssertEqual(played.tempo, tempo)
            XCTAssertEqual(played.timeSignature, song.timeSignature)
            XCTAssertEqual(song.tempo, 120)
            let stop = Double(2 * pulses + 1) * spacing
            XCTAssertEqual(follower.receive(status: 0xFC, at: stop), .stop)
            XCTAssertEqual(follower.receive(status: 0xFB, at: stop + 2), .resume)
            _ = follower.receive(status: 0xF8, at: stop + 2)
            let clock = try XCTUnwrap(follower.position(at: stop + 2))
            let next = Double(ClockFollower.ticksPerPulse)
            XCTAssertEqual(ClockFollower.phaseGap(clock: clock, heard: next, loop: loop), 0)
        }
    }

    func testSelectedLoopKeepsTheIntroLinearAndWrapsSongPositionAndPhase() {
        let loop: Range<Tick> = 3_840..<5_760
        XCTAssertEqual(ClockFollower.songTick(1_920, loop: loop), 1_920)
        XCTAssertEqual(ClockFollower.songTick(5_760, loop: loop), 3_840)
        XCTAssertEqual(ClockFollower.songTick(7_920, loop: loop), 4_080)
        XCTAssertEqual(ClockFollower.songTick(7_920, loop: nil), 7_920)
        XCTAssertEqual(ClockFollower.phaseGap(clock: 3_000, heard: 1_080, loop: loop), 1_920)
        XCTAssertEqual(ClockFollower.phaseGap(clock: 3_840, heard: 1_920, loop: loop), 1_920)
        XCTAssertEqual(ClockFollower.phaseGap(clock: 5_759, heard: 3_841, loop: loop), -2)
        XCTAssertEqual(ClockFollower.phaseGap(clock: 5_761, heard: 5_759, loop: loop), 2)
        XCTAssertEqual(ClockFollower.phaseGap(clock: 5_761, heard: 3_839, loop: loop), 2)
        XCTAssertEqual(ClockFollower.phaseGap(clock: 5_760, heard: 3_840, loop: nil), 1_920)
        XCTAssertEqual(ClockFollower.phaseGap(clock: 5_760, heard: 3_840, loop: 0..<0), 1_920)
    }

    func testTheTempoComesFromAQuarterOfPulsesAndIgnoresJitterAndPauses() {
        var follower = ClockFollower()
        let spacing = 0.5 / 24                         // 120 BPM
        var time = 0.0
        for n in 0..<24 {
            _ = follower.receive(status: 0xF8, at: time)
            time += spacing + (n % 2 == 0 ? 0.0004 : -0.0004)
        }
        XCTAssertNil(follower.tempo, "not before a full quarter of intervals")
        _ = follower.receive(status: 0xF8, at: time)
        XCTAssertEqual(follower.tempo ?? 0, 120, accuracy: 0.05)

        time += 3                                      // the sender paused
        _ = follower.receive(status: 0xF8, at: time)
        XCTAssertEqual(follower.tempo ?? 0, 120, accuracy: 0.05, "a pause is not a slow beat")
    }

    func testASenderThatReallySlowsDownIsFollowedAndNotTakenForAPause() {
        var follower = ClockFollower()
        var time = 0.0
        for _ in 0...24 {
            _ = follower.receive(status: 0xF8, at: time)
            time += 60 / (200 * 24)
        }
        XCTAssertEqual(follower.tempo ?? 0, 200, accuracy: 0.05)
        for _ in 0...30 {
            time += 60 / (45 * 24)                     // more than four times slower
            _ = follower.receive(status: 0xF8, at: time)
        }
        XCTAssertEqual(follower.tempo ?? 0, 45, accuracy: 0.05)
    }

    func testTransportMessagesBecomeActions() {
        var follower = ClockFollower()
        XCTAssertEqual(follower.receive(status: 0xFA, at: 0), .start)
        XCTAssertEqual(follower.receive(status: 0xFC, at: 1), .stop)
        XCTAssertEqual(follower.receive(status: 0xF2, 16, 1, at: 1), .position(16 + 128))
        XCTAssertEqual(follower.receive(status: 0xFB, at: 2), .resume)
        XCTAssertNil(follower.receive(status: 0xFE, at: 2), "active sensing is not transport")
    }

    func testTheFollowerKnowsWhereTheSendersSongStands() {
        var follower = ClockFollower()
        let spacing = 0.5 / 24
        XCTAssertNil(follower.position(at: 0), "nothing before a start")
        _ = follower.receive(status: 0xFA, at: 0)
        XCTAssertNil(follower.position(at: 0), "nor before the first pulse")
        var time = 0.01
        for _ in 0..<48 {                               // two quarters
            _ = follower.receive(status: 0xF8, at: time)
            time += spacing
        }
        let lastPulse = time - spacing
        let tick = Double(ClockFollower.ticksPerPulse)
        XCTAssertEqual(follower.position(at: lastPulse) ?? -1, 47 * tick, accuracy: 1e-9,
                       "the first pulse after a start is the top of the song")
        XCTAssertEqual(follower.position(at: lastPulse + spacing / 2) ?? -1, 47.5 * tick, accuracy: 0.01,
                       "between pulses it carries on at the tempo")
        XCTAssertEqual(follower.position(at: lastPulse + 10) ?? -1, 48 * tick, accuracy: 1e-9,
                       "but never more than one pulse past the last")

        _ = follower.receive(status: 0xFC, at: time)
        XCTAssertNil(follower.position(at: time), "stopped")
        _ = follower.receive(status: 0xFB, at: time)
        _ = follower.receive(status: 0xF8, at: time + 0.01)
        XCTAssertEqual(follower.position(at: time + 0.01) ?? -1, 48 * tick, accuracy: 1e-9, "continue goes on from the stop")

        _ = follower.receive(status: 0xFC, at: time + 1)
        _ = follower.receive(status: 0xF2, 8, 0, at: time + 1)    // sixteenth 8 = beat 3
        _ = follower.receive(status: 0xFB, at: time + 1)
        _ = follower.receive(status: 0xF8, at: time + 1.01)
        XCTAssertEqual(follower.position(at: time + 1.01) ?? -1, Double(2 * MusicalTime.ticksPerQuarter), accuracy: 1e-9,
                       "a song position is where the next pulse stands")
    }

    /// While a clock is followed, what the engine plays is the clock's tempo and none of the
    /// song's tempo changes — the map every placement and automation point is computed from.
    func testThePlayedSongCarriesTheClocksTempoAndNoneOfItsOwnChanges() throws {
        var song = Project(tempo: 100)
        try Command.setTempoChange(at: 3_840, bpm: 140).apply(to: &song)
        XCTAssertEqual(song.tempoMap.segments.count, 2)

        let played = ClockFollower.played(song, tempo: 123.45)
        XCTAssertEqual(played.tempo, 123.45)
        XCTAssertEqual(played.tempoChanges, [])
        XCTAssertEqual(played.tempoMap.segments.count, 1, "the clock is the one tempo")
        XCTAssertEqual(played.tempoMap.bpm(at: 7_680), 123.45, "also past the song's own change")
        XCTAssertEqual(song.tempo, 100, "the song itself is not written")
        XCTAssertEqual(song.tempoChanges.count, 1)

        // A ramp is the song's own change too: the clock — or Flow's pulse tempo — never glides
        // along it, and the pulse never reaches the song's ramp (law T2).
        try Command.setTempoCurve(at: 3_840, curve: .linear).apply(to: &song)
        XCTAssertTrue(song.tempoMap.hasRamps)
        let flow = ClockFollower.played(song, tempo: 77)
        XCTAssertFalse(flow.tempoMap.hasRamps)
        XCTAssertEqual(flow.tempoMap.bpm(at: 1_920), 77, "also inside the song's own ramp")
        XCTAssertEqual(song.tempoChanges.first?.curve, .linear, "the song keeps its ramp underneath")

        // A jam host's signature is the one meter; a MIDI clock carries none and keeps the song's.
        try Command.setTimeSignatureChange(at: 3_840, TimeSignature(3, 4)).apply(to: &song)
        XCTAssertTrue(ClockFollower.played(song, tempo: 90, signature: TimeSignature(5, 4)).meterMap.isConstant)
        XCTAssertFalse(ClockFollower.played(song, tempo: 90).meterMap.isConstant)

        let unknown = ClockFollower.played(song, tempo: nil)
        XCTAssertEqual(unknown.tempo, 100, "until the clock's tempo is known, the song's own tempo")
        XCTAssertEqual(unknown.tempoChanges, [], "but never its changes, which would run it off the clock")
        XCTAssertEqual(ClockFollower.played(song, tempo: .nan).tempo, 100)
        XCTAssertEqual(ClockFollower.played(song, tempo: .infinity).tempo, 100)
        XCTAssertEqual(ClockFollower.played(song, tempo: 1).tempo, Tempo.range.lowerBound)
        XCTAssertEqual(ClockFollower.played(song, tempo: 5_000).tempo, Tempo.range.upperBound)
    }

    /// A jam's host owns the time signature too (W16): the engine plays it in place of the song's,
    /// and the song keeps its own underneath. A MIDI clock passes none.
    func testAJamHostsTimeSignatureIsPlayedAndTheSongKeepsItsOwn() throws {
        var song = Project(tempo: 100)
        try Command.setTimeSignature(TimeSignature(3, 4)).apply(to: &song)
        let played = ClockFollower.played(song, tempo: 100.25, signature: TimeSignature(6, 8))
        XCTAssertEqual(played.timeSignature, TimeSignature(6, 8))
        XCTAssertEqual(played.tempo, 100.25)
        XCTAssertEqual(song.timeSignature, TimeSignature(3, 4), "the song itself is not written")
        XCTAssertEqual(ClockFollower.played(song, tempo: 100).timeSignature, TimeSignature(3, 4), "a MIDI clock carries none")
        XCTAssertEqual(ClockFollower.played(song, tempo: 100, signature: TimeSignature(0, 4)).timeSignature,
                       TimeSignature(3, 4), "one no song can have is not played")
    }

    func testASteadySenderStampedInWholeMillisecondsReadsAsOneTempo() {
        // Nanoseconds between two pulses; the 120 and 150 BPM senders' crystals are 50 millionths slow.
        for (bpm, spacing) in [(120, 20_834_375), (128, 19_531_250), (150, 16_667_500)] {
            var follower = ClockFollower()
            _ = follower.receive(status: 0xFA, at: 0)
            var readings = Set<Double>()
            // One minute of pulses, each stamped at the next whole millisecond. The first eight beats may settle the reading.
            for pulse in 0...(bpm * ClockFollower.window) {
                let milliseconds = (pulse * spacing + 999_999) / 1_000_000
                _ = follower.receive(status: 0xF8, at: Double(milliseconds) / 1_000)
                if pulse >= 8 * ClockFollower.window, let tempo = follower.tempo { readings.insert(tempo) }
            }
            XCTAssertEqual(readings.count, 1, "a steady \(bpm) BPM sender reads \(readings.sorted())")
        }
    }

    /// The pulses of a sender whose tempo is each of `tempos` for so many of them, and the tempos read after each.
    private func read(_ tempos: [(bpm: Double, pulses: Int)], late: (Int) -> Double = { _ in 0 }) -> (follower: ClockFollower, readings: [Double?]) {
        var follower = ClockFollower(), time = 0.0, pulse = 0, readings: [Double?] = []
        for (bpm, pulses) in tempos {
            for _ in 0..<pulses {
                _ = follower.receive(status: 0xF8, at: time + late(pulse))
                readings.append(follower.tempo)
                time += 60 / (bpm * Double(ClockFollower.window))
                pulse += 1
            }
        }
        return (follower, readings)
    }

    func testANewTempoIsReadFromItsOwnPulsesAlone() {
        for (from, to) in [(120.0, 90.0), (90, 140), (120, 124), (120, 121), (174, 87)] {
            let run = read([(from, 240), (to, 49)])
            XCTAssertEqual(Set(run.readings[24..<240]), [from], "\(from) to \(to)")
            // The first pulse at the new spacing is number 241. No reading between the two tempos is ever given.
            XCTAssertEqual(Set(run.readings[241...]).subtracting([from, to]), [], "\(from) to \(to)")
            XCTAssertEqual(run.follower.tempo, to, "two quarter notes later at the latest")
        }
    }

    func testALatePulseIsNoChangeOfTempo() {
        // Twelve milliseconds late, more than half the way to the next pulse: alone, and two in a row.
        for late in [Set([100]), [100, 101]] {
            let run = read([(120, 400)], late: { late.contains($0) ? 0.012 : 0 })
            XCTAssertEqual(Set(run.readings[24...]), [120], "\(late.count) late")
        }
    }

    func testAnUnevenSenderStillReadsAsOneTempo() {
        // Pulses up to four milliseconds early or late, always in the same order: a quarter note measures 118 to 122 BPM.
        var state: UInt64 = 1
        let shift = (0..<4_000).map { (_: Int) -> Double in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Double(state >> 40) / Double(1 << 24) - 0.5) * 0.008
        }
        let run = read([(120, 4_000)], late: { shift[$0] })
        let readings = run.readings[192...].compactMap { $0 }
        XCTAssertLessThanOrEqual(Set(readings).count, 3, "in a minute and a half: \(Set(readings).sorted())")
        for reading in Set(readings) { XCTAssertEqual(reading, 120, accuracy: 0.25) }
    }

    func testTheFollowerSaysOnceThatTheSenderMovedToAnotherTempo() {
        var steady = read([(120, 400)]).follower
        XCTAssertFalse(steady.hasTurned(), "the first tempo is no change")
        var early = read([(120, 240), (100, 20)]).follower
        XCTAssertFalse(early.hasTurned(), "not before the new tempo has stood for a quarter note")
        var moved = read([(120, 240), (100, 30)]).follower
        XCTAssertTrue(moved.hasTurned())
        XCTAssertFalse(moved.hasTurned(), "once")
        // Four times slower is taken for a pause at first, and is a change all the same.
        var slow = read([(200, 240), (45, 60)]).follower
        XCTAssertEqual(slow.tempo, 45)
        XCTAssertTrue(slow.hasTurned())
    }
}

extension ClockFollowerTests {
    func testStopBeforeFirstQuarterDoesNotMeasureThePauseAsTempo() {
        var clock = ClockFollower()
        _ = clock.receive(status: 0xFA, at: 0)
        for pulse in 0..<24 { _ = clock.receive(status: 0xF8, at: Double(pulse) / 48) }
        XCTAssertNil(clock.tempo)
        XCTAssertEqual(clock.receive(status: 0xFC, at: 0.5), .stop)
        // The interface starts sending clock again in Stop, before Continue.
        _ = clock.receive(status: 0xF8, at: 10)
        XCTAssertNil(clock.tempo)
        for pulse in 1..<24 { _ = clock.receive(status: 0xF8, at: 10 + Double(pulse) / 60) }
        XCTAssertNil(clock.tempo)
        _ = clock.receive(status: 0xF8, at: 10.4)
        XCTAssertEqual(clock.tempo, 150)
        XCTAssertFalse(clock.isRunning)
        XCTAssertNil(clock.position(at: 10.4))
        XCTAssertEqual(clock.receive(status: 0xFB, at: 11), .resume)
        _ = clock.receive(status: 0xF8, at: 11)
        XCTAssertEqual(clock.position(at: 11), Double(MusicalTime.ticksPerQuarter))
        XCTAssertEqual(clock.tempo, 150)
    }

    func testStartAndContinueNeedFreshIntervalsWhenTheTempoIsNotYetKnown() {
        for command: UInt8 in [0xFA, 0xFB] {
            var clock = ClockFollower()
            for pulse in 0..<24 { _ = clock.receive(status: 0xF8, at: Double(pulse) / 48) }
            _ = clock.receive(status: command, at: 2)
            for pulse in 0..<24 { _ = clock.receive(status: 0xF8, at: 2 + Double(pulse) / 60) }
            XCTAssertNil(clock.tempo)
            _ = clock.receive(status: 0xF8, at: 2.4)
            XCTAssertEqual(clock.tempo, 150)
        }
    }

    func testSeparatePausesCannotCombineIntoASlowdown() {
        var clock = ClockFollower()
        _ = clock.receive(status: 0xFA, at: 0)
        for pulse in 0...24 { _ = clock.receive(status: 0xF8, at: Double(pulse) / 60) }
        XCTAssertEqual(clock.tempo, 150)
        for beat in 1...3 {
            let time = Double(beat) * 0.1 + 0.4
            _ = clock.receive(status: 0xFC, at: time - 0.08)
            _ = clock.receive(status: 0xF8, at: time)
            XCTAssertEqual(clock.tempo, 150)
            XCTAssertFalse(clock.isRunning)
        }
    }
}
