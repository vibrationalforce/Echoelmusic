import Foundation
import XCTest
@testable import EchoelDSP

final class NoteTranscriberTests: XCTestCase {
    private let rate = 48_000.0

    /// A sine at `hertz` for `seconds`, amplitude `level`; `vibratoCents` swings the pitch at 5 Hz.
    private func tone(_ hertz: Double, seconds: Double, level: Double = 0.5, vibratoCents: Double = 0) -> [Float] {
        let count = Int(rate * seconds)
        var phase = 0.0
        var out = [Float](repeating: 0, count: count)
        for index in 0..<count {
            let time = Double(index) / rate
            let cents = vibratoCents * Foundation.sin(2 * Double.pi * 5 * time)
            let now = hertz * Foundation.pow(2, cents / 1_200)
            phase += 2 * Double.pi * now / rate
            out[index] = Float(level * Foundation.sin(phase))
        }
        return out
    }

    private func silence(_ seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(rate * seconds))
    }

    private func midi(_ note: TranscribedNote) -> Int {
        Int((69 + 12 * Foundation.log2(note.hertz / 440)).rounded())
    }

    /// C4 E4 G4, half a second each, a quarter second apart, after a quarter second of silence.
    private var melody: [Float] {
        silence(0.25) + tone(261.63, seconds: 0.5) + silence(0.25) + tone(329.63, seconds: 0.5)
            + silence(0.25) + tone(392.0, seconds: 0.5) + silence(0.25)
    }

    func testAMelodyOfThreeTonesBecomesThreeNotes() throws {
        let heard = try XCTUnwrap(NoteTranscriber.transcribe(melody, sampleRate: rate))
        XCTAssertEqual(heard.notes.map(midi), [60, 64, 67])
        let starts: [Double] = [0.25, 1.0, 1.75]
        for (note, start) in zip(heard.notes, starts) {
            XCTAssertEqual(note.start, start, accuracy: 0.02, "start of \(midi(note))")
            XCTAssertEqual(note.start + note.length, start + 0.5, accuracy: 0.02, "end of \(midi(note))")
            XCTAssertTrue((1...127).contains(note.velocity))
        }
        XCTAssertGreaterThan(heard.voicedShare, 0.8)
    }

    func testSilenceHasNoNotes() throws {
        XCTAssertEqual(try XCTUnwrap(NoteTranscriber.transcribe(silence(1), sampleRate: rate)).notes, [])
        XCTAssertEqual(try XCTUnwrap(NoteTranscriber.transcribe([], sampleRate: rate)).notes, [])
        let quiet = tone(440, seconds: 1, level: 0.0005)
        XCTAssertEqual(try XCTUnwrap(NoteTranscriber.transcribe(quiet, sampleRate: rate)).notes, [], "below −60 dBFS is silence")
    }

    func testVibratoStaysOneNote() throws {
        let sung = silence(0.1) + tone(440, seconds: 1.2, vibratoCents: 30) + silence(0.1)
        let heard = try XCTUnwrap(NoteTranscriber.transcribe(sung, sampleRate: rate))
        XCTAssertEqual(heard.notes.count, 1)
        XCTAssertEqual(heard.notes.first.map(midi), 69)
        XCTAssertEqual(heard.notes.first?.length ?? 0, 1.2, accuracy: 0.04)
    }

    func testTheSameInputGivesTheSameNotes() throws {
        let first = try XCTUnwrap(NoteTranscriber.transcribe(melody, sampleRate: rate))
        let second = try XCTUnwrap(NoteTranscriber.transcribe(melody, sampleRate: rate))
        XCTAssertEqual(first, second)
    }

    func testALouderNoteHasAHigherVelocity() throws {
        let played = silence(0.1) + tone(330, seconds: 0.4, level: 0.05) + silence(0.2) + tone(330, seconds: 0.4, level: 0.6)
        let heard = try XCTUnwrap(NoteTranscriber.transcribe(played, sampleRate: rate))
        XCTAssertEqual(heard.notes.count, 2)
        if heard.notes.count == 2 { XCTAssertLessThan(heard.notes[0].velocity, heard.notes[1].velocity) }
        XCTAssertEqual(NoteTranscriber.velocity(forDecibels: -100), 1)
        XCTAssertEqual(NoteTranscriber.velocity(forDecibels: 0), 127)
        XCTAssertEqual(NoteTranscriber.velocity(forDecibels: .nan), 1)
    }

    func testALegatoStepIsTwoNotes() throws {
        let played = silence(0.1) + tone(261.63, seconds: 0.4) + tone(293.66, seconds: 0.4) + silence(0.1)
        let heard = try XCTUnwrap(NoteTranscriber.transcribe(played, sampleRate: rate))
        XCTAssertEqual(heard.notes.map(midi), [60, 62])
        XCTAssertEqual(heard.notes.last?.start ?? 0, 0.5, accuracy: 0.03)
    }

    func testACancelledReadingReturnsNothing() {
        XCTAssertNil(NoteTranscriber.transcribe(melody, sampleRate: rate, isCancelled: { true }))
    }

    // MARK: what a voice does (counter-checks of the brief)

    /// A tone whose pitch follows `midi(seconds)`, with `partials` and 5 ms ramps at both ends.
    private func line(_ seconds: Double, level: Double = 0.4, partials: [Double] = [1, 0.5, 0.25], ramp: Double = 0.005,
                      midi: (Double) -> Double) -> [Float] {
        var phase = 0.0
        let count = Int((rate * seconds).rounded())
        return (0..<count).map { index in
            let time = Double(index) / rate
            phase += 2 * Double.pi * 440 * Foundation.pow(2, (midi(time) - 69) / 12) / rate
            let edge = ramp > 0 ? Swift.min(1, time / ramp, (seconds - time) / ramp) : 1
            return Float(level * edge * partials.enumerated().reduce(0) { $0 + $1.element * Foundation.sin(phase * Double($1.offset + 1)) })
        }
    }

    private func heard(_ sound: [Float]) throws -> Transcription {
        try XCTUnwrap(NoteTranscriber.transcribe(silence(0.1) + sound + silence(0.1), sampleRate: rate))
    }

    func testHighTonesAreHeardWhereTheySound() throws {
        for pitch in stride(from: 45, through: 108, by: 3) {
            for partials in [[1.0], [1, 0.5, 0.25], [0.2, 1, 0.6, 0.3]] {
                let result = try heard(line(0.4, partials: partials) { _ in Double(pitch) })
                XCTAssertEqual(result.notes.map(midi), [pitch], "\(partials.count) partials")
                XCTAssertEqual(result.notes.first?.isUncertain, false, "\(pitch)")
            }
        }
        for low in [28, 33, 36, 37] {
            XCTAssertTrue(try heard(line(0.6, partials: [1]) { _ in Double(low) }).notes.isEmpty, "below the window there is no note, not a wrong one: \(low)")
        }
    }

    func testAWideVibratoIsOneNoteAndATrillIsMany() throws {
        for depth in [0.5, 0.75, 1.0] {
            for speed in [4.5, 5.5, 6.5] {
                for turn in 0..<4 {
                    for steady in [0, 0.3] {
                        let result = try heard(line(1.5) { time in
                            time < steady ? 69 : 69 + depth * Foundation.sin(2 * Double.pi * (speed * (time - steady) + (steady > 0 ? 0 : Double(turn) / 4)))
                        })
                        XCTAssertEqual(result.notes.map(midi), [69], "\(depth) at \(speed), turn \(turn), steady \(steady)")
                        XCTAssertEqual(result.notes.first?.length ?? 0, 1.5, accuracy: 0.04)
                    }
                }
            }
        }
        for interval in [1.0, 2.0] {
            for speed in [4.0, 5, 6] {
                let result = try heard(line(1.5) { Int($0 * speed * 2) % 2 == 0 ? 69 : 69 + interval })
                XCTAssertGreaterThanOrEqual(result.notes.count, Int(1.5 * speed * 2) - 1, "a trill of \(interval) at \(speed)")
                XCTAssertEqual(Set(result.notes.map(midi)), [69, 69 + Int(interval)])
            }
        }
        let turnOnce = try heard(line(0.9) { $0 < 0.4 ? 60 : $0 < 0.5 ? 61 : 60 })
        XCTAssertEqual(turnOnce.notes.map(midi), [60, 61, 60], "one neighbour note is no vibrato")
    }

    func testASlideIsTimeOfItsTwoNotes() throws {
        for slide in [0.05, 0.1, 0.2, 0.3, 0.4] {
            let result = try heard(line(0.8 + slide) { 60 + 7 * Swift.min(Swift.max(($0 - 0.4) / slide, 0), 1) })
            XCTAssertEqual(result.notes.map(midi), [60, 67], "\(slide) s")
            guard result.notes.count == 2 else { continue }
            XCTAssertEqual(result.notes[0].start + result.notes[0].length, result.notes[1].start, accuracy: 0.03, "no hole")
            XCTAssertEqual(result.notes[1].start, 0.5 + slide / 2, accuracy: 0.04)
            XCTAssertEqual(result.tooShort, 0)
        }
        let scoop = try heard(line(0.6) { 60 - 3 * Swift.max(0, 1 - $0 / 0.1) })
        XCTAssertEqual(scoop.notes.map(midi), [60])
        XCTAssertEqual(scoop.notes.first?.start ?? 0, 0.1, accuracy: 0.03, "the note begins with the voice")
        // A chromatic run is not a slide.
        XCTAssertEqual(try heard(line(0.8) { 60 + Double(Int($0 / 0.1)) }).notes.map(midi), Array(60...67))
    }

    func testShortNotesSungFromBelowAreKept() throws {
        let melody = [60.0, 62, 64, 65].map { pitch in
            line(0.13) { pitch - Swift.max(0, 1 - $0 / 0.05) } + silence(0.12)
        }.reduce([], +)
        let result = try heard(melody)
        XCTAssertEqual(result.notes.map(midi), [60, 62, 64, 65])
        for (index, note) in result.notes.enumerated() {
            XCTAssertEqual(note.start, 0.1 + 0.25 * Double(index), accuracy: 0.015)
            XCTAssertEqual(note.length, 0.13, accuracy: 0.02)
        }
        let rising = try heard(line(0.12) { 60 + $0 / 0.12 })
        XCTAssertEqual(rising.notes.count, 1)
        XCTAssertEqual(rising.notes.first?.isUncertain, true, "its pitch never rests")
    }

    /// A note reached by a glide and left by one the same way rests between them.
    func testALegatoScaleKeepsItsMiddleNotes() throws {
        for (pitches, each, glide) in [([60.0, 62, 64], 0.3, 0.12), ([64, 62, 60], 0.3, 0.12), ([60, 62, 64, 65, 67], 0.2, 0.06),
                                       ([67, 65, 64, 62, 60], 0.2, 0.06), ([60, 64, 67, 72], 0.35, 0.15)] {
            let result = try heard(line(each * Double(pitches.count)) { time in
                let index = Swift.min(Int(time / each), pitches.count - 1), into = time - Double(index) * each
                let before = pitches[Swift.max(0, index - 1)]
                return before + (pitches[index] - before) * Swift.min(1, into / glide)
            })
            XCTAssertEqual(result.notes.map { Double(midi($0)) }, pitches, "\(each) s, glide \(glide)")
            XCTAssertEqual(result.tooShort, 0)
        }
    }

    /// What is too short to be a note beside another one is counted too, a slide is not.
    func testANoteLostInsideALineIsCounted() throws {
        let end = try heard(line(0.45) { $0 < 0.4 ? 60 : 64 })
        XCTAssertEqual(end.notes.map(midi), [60])
        XCTAssertEqual(end.tooShort, 1)
        let between = try heard(line(0.85) { $0 < 0.4 ? 60 : $0 < 0.445 ? 65 : 62 })
        XCTAssertEqual(between.notes.map(midi), [60, 62])
        XCTAssertEqual(between.tooShort, 1)
        let run = [60.0, 62, 64, 65, 67, 65, 64, 62]
        let fast = try heard(line(0.5) { run[Swift.min(Int($0 / 0.0625), 7)] })
        XCTAssertGreaterThanOrEqual(fast.notes.count + fast.tooShort, 7, "\(fast.notes.map(midi)), \(fast.tooShort) counted")
        for wide in [try heard(line(1.5) { 69 + Foundation.sin(2 * Double.pi * 5.5 * $0) }), try heard(line(0.8) { 60 - 3 * Swift.max(0, 1 - $0 / 0.2) })] {
            XCTAssertEqual(wide.tooShort, 0)
        }
    }

    func testASemitoneSungToAndFroIsNotAVibrato() throws {
        let slow = try heard(line(1) { time in
            let step = Int(time / 0.125), into = time - Double(step) * 0.125
            let now = 60.0 + Double(step % 2), before = step == 0 ? 60 : 60.0 + Double((step - 1) % 2)
            return before + (now - before) * Swift.min(1, into / 0.06)
        })
        XCTAssertEqual(slow.notes.map(midi), [60, 61, 60, 61, 60, 61, 60, 61])
        let pickup = try heard(line(1) { $0 < 0.15 ? 60 : 61 + 0.6 * Foundation.sin(2 * Double.pi * 5.5 * ($0 - 0.15)) })
        XCTAssertEqual(pickup.notes.map(midi), [60, 61])
    }

    func testALongSlideIsNoRunOfNotes() throws {
        for slide in [0.6, 0.8, 1.2, 2] {
            let result = try heard(line(0.8 + slide) { 60 + 7 * Swift.min(Swift.max(($0 - 0.4) / slide, 0), 1) })
            XCTAssertEqual(result.notes.map(midi), [60, 67], "\(slide) s")
        }
        let sinking = try heard(line(2) { 64 - 0.5 * $0 })
        XCTAssertEqual(sinking.notes.count, 1, "a voice that sinks by a semitone in two seconds holds one note")
        let scale = try heard(line(1.6) { 60 + Double(Int($0 / 0.2)) })
        XCTAssertEqual(scale.notes.map(midi), Array(60...67))
    }

    /// 50 and 59 ms are no note, 60, 61 and 80 ms are one, wherever they fall in the hops.
    func testTheShortestNoteIsSixtyMilliseconds() throws {
        for ramp in [0, 0.005] {
            for lead in 0..<8 {
                for (length, expected) in [(0.050, 0), (0.059, 0), (0.060, 1), (0.061, 1), (0.080, 1)] {
                    let sound = silence(0.1 + Double(lead) * 0.000_7) + line(length, ramp: ramp) { _ in 64 } + silence(0.2)
                    let result = try XCTUnwrap(NoteTranscriber.transcribe(sound, sampleRate: rate))
                    XCTAssertEqual(result.notes.count, expected, "\(length) s, ramp \(ramp), lead \(lead)")
                    if expected == 0 { XCTAssertEqual(result.tooShort, 1, "it says so") }
                }
            }
        }
    }

    func testARepeatedToneIsStruckTwice() throws {
        let gap = try heard(line(0.3) { _ in 57 } + silence(0.03) + line(0.3) { _ in 57 })
        XCTAssertEqual(gap.notes.map(midi), [57, 57])
        // Plucked again while the string still rings; a tremolo of the same depth is one note.
        for decay in [0.1, 0.4, 0.8] {
            // No gap: the level jumps back up over 5 ms while the string goes on sounding.
            let strikes = line(0.8) { _ in 57 }.enumerated().map { entry in
                let time = Double(entry.offset) / rate, into = time < 0.4 ? time : time - 0.4
                let left = time < 0.4 ? 0 : Foundation.exp(-0.4 / decay) * Swift.max(0, 1 - into / 0.005)
                return entry.element * Float(Swift.max(left, Swift.min(1, time < 0.4 ? 1 : into / 0.005) * Foundation.exp(-into / decay)))
            }
            XCTAssertEqual(try heard(strikes).notes.map(midi), [57, 57], "decay \(decay)")
        }
        for speed in [3.0, 5, 7] {
            let shaken = line(1.2) { _ in 57 }.enumerated().map {
                $0.element * Float(Foundation.pow(10, 3 * Foundation.sin(2 * Double.pi * speed * Double($0.offset) / rate) / 20))
            }
            XCTAssertEqual(try heard(shaken).notes.map(midi), [57], "tremolo at \(speed)")
        }
        let tied = try heard(line(0.6) { _ in 57 })
        XCTAssertEqual(tied.notes.count, 1)
    }

    func testTwoTonesAtOnceAreMarked() throws {
        func chord(_ pitches: [Double]) -> [Float] {
            let voices = pitches.map { pitch in line(0.5, level: 0.25) { _ in pitch } }
            return (0..<voices[0].count).map { index in voices.reduce(0) { $0 + $1[index] } }
        }
        for pitches in [[60.0, 67], [60, 65], [48, 55], [60, 64, 67]] {
            for note in try heard(chord(pitches)).notes where !pitches.contains(Double(midi(note))) {
                XCTAssertTrue(note.isUncertain, "\(pitches) read as \(midi(note))")
            }
        }
    }

    func testTheContourFollowsTheVoice() throws {
        let result = try heard(line(1) { 69 + 0.5 * Foundation.sin(2 * Double.pi * 5 * $0) })
        let note = try XCTUnwrap(result.notes.first)
        let bent = note.contour.map { 12 * Foundation.log2($0.hertz / 440) }
        XCTAssertEqual(bent.max() ?? 0, 0.5, accuracy: 0.12)
        XCTAssertEqual(bent.min() ?? 0, -0.5, accuracy: 0.12)
        for point in note.contour where point.time > 0.05 && point.time < 0.95 {
            XCTAssertEqual(12 * Foundation.log2(point.hertz / 440), 0.5 * Foundation.sin(2 * Double.pi * 5 * point.time), accuracy: 0.15)
        }
        XCTAssertEqual(try XCTUnwrap(NoteTranscriber.transcribe(silence(1), sampleRate: rate)).voicedShare, 0)
    }

    /// Saved songs hear a voice a little below the window as before; a note finder must not name it.
    func testAToneBelowTheWindowKeepsItsReadingForEffectsOnly() {
        for (hertz, leavesEdgeOut, heard) in [(67.0, false, 70.0), (67, true, 0), (75, false, 75), (75, true, 75)] {
            let tracker = PitchTracker(sampleRate: rate, leavesEdgeOut: leavesEdgeOut)
            for sample in tone(hertz, seconds: 0.3) { tracker.push(sample) }
            XCTAssertEqual(tracker.period > 0 ? tracker.frequency : 0, heard, accuracy: 0.4, "\(hertz), \(leavesEdgeOut)")
        }
    }
}
