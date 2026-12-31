import Foundation
import XCTest
@testable import EchoelDSP

final class HumTrackerTests: XCTestCase {
    private let rate = 48_000.0

    private func tone(_ hertz: Double, _ seconds: Double, at sampleRate: Double = 48_000,
                      level: Double = 0.4, vibrato: Double = 0) -> [Float] {
        var phase = 0.0
        var output = [Float](repeating: 0, count: Int((seconds * sampleRate).rounded()))
        for index in output.indices {
            let time = Double(index) / sampleRate
            let cents = vibrato * Foundation.sin(10 * Double.pi * time)
            let tuned = hertz * Foundation.pow(2, cents / 1_200)
            phase += 2 * Double.pi * tuned / sampleRate
            let wave = Foundation.sin(phase) + 0.25 * Foundation.sin(2 * phase)
            output[index] = Float(level * wave)
        }
        return output
    }

    private func silence(_ seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int((seconds * rate).rounded()))
    }

    func testLiveAttackReleaseAndFlushAreSeparateFromTheUIClock() throws {
        let tracker = HumTracker(sampleRate: rate)
        let opening = tone(220, 0.09)
        tracker.append(Array(opening.prefix(720)))
        XCTAssertNil(tracker.currentPitch)
        tracker.append(Array(opening.dropFirst(720)))
        XCTAssertEqual(tracker.currentPitch, 57)
        tracker.append(silence(0.09))
        XCTAssertNil(tracker.currentPitch)
        tracker.append(tone(330, 0.141))
        XCTAssertEqual(tracker.currentPitch, 64)

        let heard = tracker.finish()
        XCTAssertNil(tracker.currentPitch)
        XCTAssertEqual(heard.map(\.pitch), [57, 64])
        let tail = try XCTUnwrap(heard.last)
        XCTAssertEqual(tail.startSeconds + tail.durationSeconds, 0.321, accuracy: 1 / rate)
        tracker.append(tone(440, 0.12))
        XCTAssertNil(tracker.currentPitch)
        XCTAssertEqual(tracker.finish(), heard)
    }

    func testLegatoKeepsOrderAndTimingAtCommonInterfaceRates() throws {
        for sampleRate in [16_000.0, 44_100, 48_000, 96_000] {
            let tracker = HumTracker(sampleRate: sampleRate)
            tracker.append(tone(261.63, 0.18, at: sampleRate))
            tracker.append(tone(293.66, 0.19, at: sampleRate))
            tracker.append(tone(329.63, 0.2, at: sampleRate))
            let notes = tracker.finish()
            XCTAssertEqual(notes.map(\.pitch), [60, 62, 64])
            for (note, time) in zip(notes, [0.0, 0.18, 0.37]) {
                XCTAssertEqual(note.startSeconds, time, accuracy: 0.025)
                XCTAssertGreaterThan(note.durationSeconds, 0)
            }
            for (left, right) in zip(notes, notes.dropFirst()) {
                XCTAssertLessThanOrEqual(left.startSeconds + left.durationSeconds,
                                         right.startSeconds + 1 / sampleRate)
            }
        }
    }

    func testChunkBoundariesCannotChangeNoteTimingOrVelocity() throws {
        let soft = tone(220, 0.16, level: 0.05)
        let loud = tone(220, 0.16, level: 0.6)
        let audio = silence(0.1) + soft + silence(0.12) + loud + silence(0.12)
        let whole = HumTracker(sampleRate: rate)
        whole.append(audio)
        let chunked = HumTracker(sampleRate: rate)
        for start in stride(from: 0, to: audio.count, by: 1_121) {
            chunked.append(Array(audio[start..<Swift.min(audio.count, start + 1_121)]))
        }
        let notes = chunked.finish()
        XCTAssertEqual(notes, whole.finish())
        XCTAssertEqual(notes.map(\.pitch), [57, 57])
        let first = try XCTUnwrap(notes.first)
        let last = try XCTUnwrap(notes.last)
        XCTAssertEqual(first.startSeconds, 0.1, accuracy: 0.012)
        XCTAssertEqual(first.durationSeconds, 0.16, accuracy: 0.012)
        XCTAssertEqual(last.startSeconds, 0.38, accuracy: 0.012)
        XCTAssertLessThan(first.velocity, last.velocity)
        XCTAssertTrue(notes.allSatisfy { (1...127).contains($0.velocity) })
    }

    func testVibratoAndProjectConcertPitch() {
        let sung = tone(415.3, 0.4, vibrato: 36)
        let historical = HumTracker(sampleRate: rate, concertA: 415.3)
        historical.append(sung)
        XCTAssertEqual(historical.finish().map(\.pitch), [69])
        let standard = HumTracker(sampleRate: rate)
        standard.append(sung)
        XCTAssertEqual(standard.finish().map(\.pitch), [68])
    }

    func testTimeLimitReleasesAHeldNoteAndRejectsLateAudio() throws {
        let inputRate = 8_000.0
        let tracker = HumTracker(sampleRate: inputRate)
        let duration = HumTracker.maximumSeconds
        let remaining = Int(inputRate * (duration - 0.25))
        tracker.append([Float](repeating: 0, count: remaining))
        let held = tone(220, 0.375, at: inputRate)
        tracker.append(Array(held.prefix(1_000)))
        XCTAssertEqual(tracker.currentPitch, 57)
        tracker.append(Array(held.dropFirst(1_000)))
        XCTAssertNil(tracker.currentPitch)
        tracker.append(tone(440, 0.1, at: inputRate))
        let notes = tracker.finish()
        let tail = try XCTUnwrap(notes.last)
        XCTAssertEqual(tail.startSeconds + tail.durationSeconds, duration, accuracy: 1 / inputRate)
        XCTAssertTrue(notes.allSatisfy { $0.pitch == 57 })
    }

    func testSilenceInvalidInputAndBriefTransientProduceNoNote() {
        let tracker = HumTracker(sampleRate: rate)
        tracker.append([.nan, .infinity, -.infinity])
        tracker.append(silence(0.08))
        tracker.append(tone(440, 0.15, level: 0.004))
        tracker.append([Float](repeating: 0.2, count: 4_800))
        tracker.append(silence(0.1))
        tracker.append(tone(120, 0.02))
        tracker.append(silence(0.1))
        tracker.append(tone(60, 0.2))
        XCTAssertTrue(tracker.finish().isEmpty)

        for sampleRate in [Double.nan, .infinity, -.infinity, 0, 1, 1e15] {
            let invalid = HumTracker(sampleRate: sampleRate)
            invalid.append(tone(440, 0.1))
            XCTAssertTrue(invalid.finish().isEmpty)
        }
    }

    /// Live humming: a voice with vibrato, or a little sharp, holds one note; the next key is a new one.
    func testAVoiceIsMeasuredFromItsOwnMiddle() {
        func take(_ seconds: Double, _ midi: (Double) -> Double) -> [HumNote] {
            let tracker = HumTracker(sampleRate: 48_000)
            var phase = 0.0
            tracker.append((0..<Int(48_000 * seconds)).map { index in
                phase += 2 * Double.pi * 440 * Foundation.pow(2, (midi(Double(index) / 48_000) - 69) / 12) / 48_000
                return Float(0.3 * (Foundation.sin(phase) + 0.4 * Foundation.sin(2 * phase)))
            })
            return tracker.finish()
        }
        func hum(_ seconds: Double, _ midi: (Double) -> Double) -> [Int] { take(seconds, midi).map(\.pitch) }
        let turn = 2 * Double.pi * 5.5
        XCTAssertEqual(hum(1.5) { $0 < 0.2 ? 69 : 69 + 0.8 * Foundation.sin(turn * ($0 - 0.2)) }, [69])
        // A voice that starts at the top of its swing sounds the upper key first: live, nothing
        // after it is known yet. It settles within half a swing.
        for start in [0.0, 0.25, 0.5, 0.75] {
            for (middle, depth) in [(69.0, 0.8), (69.4, 0.4)] {
                let notes = take(1.5) { middle + depth * Foundation.sin(turn * $0 + 2 * Double.pi * start) }
                XCTAssertLessThanOrEqual(notes.count, 2, "\(middle) ± \(depth) from \(start): \(notes.map(\.pitch))")
                XCTAssertGreaterThan(notes.last?.durationSeconds ?? 0, 1.25)
                XCTAssertTrue((69...70).contains(notes.last?.pitch ?? 0))
            }
        }
        XCTAssertEqual(hum(1.2) { 68.7 + 0.3 * Foundation.sin(turn * $0) }, [69])
        XCTAssertEqual(hum(0.8) { 60 + Double(Int($0 / 0.2)) }, [60, 61, 62, 63], "a semitone is a new note")
        XCTAssertEqual(hum(0.8) { 60.3 + 2 * Double(Int($0 / 0.2)) }, [60, 62, 64, 66])
        // A step sung a little narrow rests nearer the next key, and that is the key.
        XCTAssertEqual(hum(1) { $0 < 0.5 ? 60 : 60.9 }, [60, 61])
        XCTAssertEqual(hum(1) { $0 < 0.5 ? 61 : 60.12 }, [61, 60])
        let scale = [60, 62, 64, 64.9, 67, 69, 71, 71.9]
        XCTAssertEqual(hum(1.6) { scale[Swift.min(Int($0 / 0.2), 7)] }, [60, 62, 64, 65, 67, 69, 71, 72])
        let steps = take(1) { $0 < 0.5 ? 60 : 60.9 }
        XCTAssertEqual(steps.last?.startSeconds ?? 0, 0.5, accuracy: 0.03, "it starts where the voice went there")
    }
}
