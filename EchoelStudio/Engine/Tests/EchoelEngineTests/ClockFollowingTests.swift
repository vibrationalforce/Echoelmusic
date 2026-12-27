import EchoelCore
import XCTest
@testable import EchoelEngine

/// The real engine on an external MIDI clock, kept in tempo and in phase with the rhythm of `MIDIInput`: a tempo handed
/// on at most twice a second, a look at the phase four times a second. The sender's crystal runs apart from ours, and
/// its pulses come a little early or late. Measured is the click in the rendered sound against the sender's own beats.
/// No device in here: no USB, no busy main thread, no change of the output.
final class ClockFollowingTests: XCTestCase {
    private let rate = 48_000.0, frames = 1_024
    /// From the output to the speaker.
    private let latency = 0.02

    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Follows a sender for `length` seconds in a song written at another tempo; with `turn` it moves to another tempo at
    /// that pulse. How far each click is heard after the sender's beat (negative: before it), for the beats inside
    /// `windows`, when the song jumped, and how many tempos the engine was given.
    private func follow(_ bpm: Double, crystal: Double, songTempo: Double, length: Double, windows: [Range<Double>],
                        turn: (pulse: Int, bpm: Double)? = nil)
        -> (offsets: [(time: Double, late: Double)], jumps: [Double], tempos: Int) {
        let song = Project(tempo: songTempo), core = EngineCore(sampleRate: rate)
        var generation: UInt64 = 0
        func publish(_ tempo: Double?) {
            let played = ClockFollower.played(song, tempo: tempo)
            var slots = SlotAssigner(capacity: core.slotCapacity)
            slots.update(for: played)
            generation += 1
            core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: played), project: played, slots: slots.slots,
                                        sampleRate: rate, generation: generation))
        }
        publish(nil)
        core.setClickEnabled(true)
        core.play()
        let quarter = Double(ClockFollower.window), block = Double(frames) / rate
        /// When the sender's own pulse is due, before it comes a little early or late.
        func due(_ pulse: Int) -> Double {
            let first = 60 / bpm * (1 + crystal) / quarter
            guard let turn, pulse > turn.pulse else { return Double(pulse) * first }
            return Double(turn.pulse) * first + Double(pulse - turn.pulse) * 60 / turn.bpm * (1 + crystal) / quarter
        }
        /// The sender's beat nearest to `time`.
        func beat(near time: Double) -> Double {
            var number = 0
            while due((number + 1) * ClockFollower.window) <= time { number += 1 }
            let before = due(number * ClockFollower.window), after = due((number + 1) * ClockFollower.window)
            return time - before < after - time ? before : after
        }
        var dice = Dice(state: 7), follower = ClockFollower(), phase = PhaseLock()
        _ = follower.receive(status: 0xFA, at: -0.001)
        var given: Double?, tempoGiven = -1.0, looked = -1.0, needsLock = true
        var pulses = 0, arrives = 0.0, blocks = 0, silent = 0, tempos = 0
        var offsets: [(time: Double, late: Double)] = [], jumps: [Double] = []
        var left = [Float](repeating: 0, count: frames), right = left
        while Double(blocks) * block < length {
            let now = Double(blocks) * block
            while arrives <= now {
                _ = follower.receive(status: 0xF8, at: arrives)
                pulses += 1
                arrives = due(pulses) + Double.random(in: -0.0005...0.0005, using: &dice)
            }
            if let tempo = follower.tempo, now - tempoGiven >= 0.5, given.map({ abs($0 - tempo) >= 0.01 }) ?? true {
                tempoGiven = now
                given = tempo
                tempos += 1
                publish(tempo)
            }
            if now - looked >= 0.25, let clock = follower.position(at: now), let tempo = follower.tempo, let given,
               let anchor = core.timelineAnchor() {
                // The host clock starts a second early, so that no buffer plays at zero (no host time).
                let elapsed = now + 1 - Double(anchor.hostTime) / 1e9
                let heard = anchor.onLine(samplesAfterBuffer: (elapsed - latency) * rate - Double(anchor.frames))
                if ClockFollower.plays(given, samplesPerTick: heard.samplesPerTick, sampleRate: rate) {
                    looked = now
                    let gap = ClockFollower.phaseGap(clock: clock, heard: heard.tick, loop: nil)
                    let error = -gap * 60 / (tempo * Double(MusicalTime.ticksPerQuarter))
                    let correction: PhaseLock.Correction
                    if needsLock {
                        needsLock = false
                        correction = abs(error) > PhaseLock.deadband ? .relock : .none
                    } else if abs(given - tempo) < 0.01, follower.hasTurned(), abs(error) > PhaseLock.turnThreshold {
                        correction = .relock
                    } else {
                        correction = phase.correct(error: error)
                    }
                    switch correction {
                    case .none: break
                    case .nudge(let seconds): core.nudge(bySamples: Int64((seconds * rate).rounded()))
                    case .relock:
                        core.jump(bySamples: Int64((gap * heard.samplesPerTick).rounded()))
                        phase.reset()
                        looked = now + 0.25
                        jumps.append(now)
                    }
                }
            }
            // What is rendered now reaches the output one buffer later.
            let plays = now + block
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let a = l.baseAddress, let b = r.baseAddress else { return }
                    core.render(frameCount: frames, left: a, right: b, hostTime: UInt64(((plays + 1) * 1e9).rounded()))
                }
            }
            blocks += 1
            guard windows.contains(where: { ($0.lowerBound - 1..<$0.upperBound + 1).contains(now) }) else { silent = 0; continue }
            left.withUnsafeBufferPointer { sound in
                for frame in 0..<frames {
                    guard abs(sound[frame]) > 1e-4 else { silent += 1; continue }
                    // The first sound after a tenth of a second of silence is a click.
                    if silent > Int(rate / 10) {
                        let heard = plays + latency + Double(frame) / rate, nearest = beat(near: heard)
                        if windows.contains(where: { $0.contains(nearest) }) { offsets.append((nearest, heard - nearest)) }
                    }
                    silent = 0
                }
            }
        }
        return (offsets, jumps, tempos)
    }

    /// Two measurements of ten seconds, the second at the end of half an hour.
    func testTheClickStaysOnTheClockForHalfAnHour() {
        for (bpm, crystal) in [(120.0, 1e-4), (150, -1e-4)] {
            let (offsets, jumps, tempos) = follow(bpm, crystal: crystal, songTempo: 100, length: 1_800, windows: [2.1..<12.1, 1_789..<1_799])
            let first = offsets.filter { $0.time < 100 }.map(\.late), last = offsets.filter { $0.time > 100 }.map(\.late)
            for (part, clicks) in [("first", first), ("last", last)] {
                XCTAssertEqual(Double(clicks.count), 10 * bpm / 60, accuracy: 1, "\(bpm) \(part)")
                for late in clicks { XCTAssertEqual(late, 0, accuracy: 0.005, "\(bpm) \(part)") }
            }
            let mean = { (all: [Double]) in all.reduce(0, +) / Double(Swift.max(all.count, 1)) }
            XCTAssertEqual(mean(last), mean(first), accuracy: 0.005, "\(bpm): drift")
            XCTAssertEqual(jumps.count, 1, "\(bpm): only the first lock jumps, \(jumps)")
            // Each tempo compiles the song and stretches its loops again. A steady clock is worth a handful in half an hour.
            XCTAssertLessThanOrEqual(tempos, 6, "\(bpm)")
        }
    }

    /// The sender moves to another tempo while the song plays, at eight moments of the app's half second. Two seconds later
    /// the click is on its beat again, after at most two jumps: one from far off, one onto the beat.
    func testTheClickIsBackOnTheBeatTwoSecondsAfterTheSenderChangesTempo() {
        for (from, to) in [(120.0, 90.0), (90, 140), (100, 160), (150, 120), (120, 124), (120, 121)] {
            for step in 0..<8 {
                let pulse = Int(6 * from / 60 * 24) + step * 3, turn = Double(pulse) * 60 / from / 24
                let run = follow(from, crystal: 5e-5, songTempo: from, length: turn + 6, windows: [turn + 2..<turn + 5], turn: (pulse, to))
                XCTAssertGreaterThan(run.offsets.count, 3)
                for click in run.offsets { XCTAssertEqual(click.late, 0, accuracy: 0.005, "\(from) to \(to), pulse \(pulse), at \(click.time - turn) s") }
                XCTAssertLessThanOrEqual(run.jumps.filter { $0 > turn }.count, 2, "\(from) to \(to), pulse \(pulse)")
            }
        }
    }

    /// The song and the clock differ in tempo when the clock starts, and the first lock still lands on it.
    func testTheFirstLockLandsOnTheClockWhateverTheSongsTempo() {
        for songTempo in [60.0, 100, 119, 160, 200] {
            for bpm in [120.0, 150] {
                let (offsets, jumps, _) = follow(bpm, crystal: 5e-5, songTempo: songTempo, length: 8, windows: [1..<7])
                XCTAssertEqual(Double(offsets.count), 6 * bpm / 60, accuracy: 1, "\(songTempo) to \(bpm)")
                for click in offsets { XCTAssertEqual(click.late, 0, accuracy: 0.005, "\(songTempo) to \(bpm) at \(click.time) s") }
                XCTAssertEqual(jumps.count, 1, "\(songTempo) to \(bpm): \(jumps)")
            }
        }
    }

    func testABufferPlaysOnlyAtTheTempoItWasRenderedIn() {
        XCTAssertTrue(ClockFollower.plays(120, samplesPerTick: 25, sampleRate: 48_000))
        XCTAssertFalse(ClockFollower.plays(120, samplesPerTick: 30, sampleRate: 48_000), "still at 100 BPM")
        XCTAssertFalse(ClockFollower.plays(121, samplesPerTick: 25, sampleRate: 48_000))
        for (tempo, rate) in [(0.0, 48_000.0), (.nan, 48_000), (.infinity, 48_000), (120, 0), (120, .nan)] {
            XCTAssertFalse(ClockFollower.plays(tempo, samplesPerTick: 25, sampleRate: rate), "\(tempo), \(rate)")
        }
        XCTAssertFalse(ClockFollower.plays(120, samplesPerTick: .nan, sampleRate: 48_000))
    }
}
