import EchoelCore
import EchoelDSP
import EchoelEngine
import Foundation
import XCTest

final class VideoPadAnalysisReaderTests: XCTestCase {
    private func tone(_ notes: [Int], at a4: Double = 440) -> [Float] {
        var samples = [Float](repeating: 0, count: 48_000)
        for (index, note) in notes.enumerated() {
            let step = 2 * Double.pi * ToneLight.hertz(ofPitch: note, concertPitch: a4) / 48_000
            let gain = 0.3 / (1 + Double(index) * 0.3)
            for i in samples.indices {
                samples[i] += Float(gain * sin(step * Double(i)))
            }
        }
        return samples
    }

    func testTonalReadingFollowsTheChosenConcertPitchAndMonoFold() throws {
        for (notes, root, scale, a4) in [([60, 64, 67], 0, Scale.major, 415.0), ([66, 69, 73], 6, Scale.minor, 466.0)] {
            let mono = tone(notes, at: a4)
            let right = [Float](repeating: 0, count: mono.count)
            let buffer = try XCTUnwrap(SampleBuffer(left: mono, right: right, sampleRate: 48_000))
            let reading = try XCTUnwrap(VideoPadAnalysisReader.read(buffer, concertPitch: a4, beatsPerBar: 4))
            XCTAssertNil(reading.tempo)
            let fit = try XCTUnwrap(reading.key)
            XCTAssertFalse(fit.isUnsure)
            XCTAssertEqual(fit.best.key, KeyFinder.Key(root: root, scale: scale))
            XCTAssertEqual(reading, VideoPadAnalysisReader.read(buffer, concertPitch: a4, beatsPerBar: 4))
        }
    }

    func testPulseOnlyHasNoKeyAndHasAnOctaveChoice() throws {
        var clicks = [Float](repeating: 0, count: 16 * 19_200)
        for index in stride(from: 0, to: clicks.count, by: 19_200) { clicks[index] = 0.8 }
        let buffer = try XCTUnwrap(SampleBuffer(samples: clicks, sampleRate: 48_000))
        let reading = try XCTUnwrap(VideoPadAnalysisReader.read(buffer, concertPitch: 440, beatsPerBar: 4))
        XCTAssertNil(reading.key)
        let tempo = try XCTUnwrap(reading.tempo)
        XCTAssertEqual(tempo.bpm, 150, accuracy: 0.01)
        XCTAssertEqual(tempo.octaveAlternativeBPM, 75, accuracy: 0.01)
        XCTAssertTrue(tempo.isKnown)
    }

    func testSilenceCancellationNoiseAndSingleNotesDoNotBecomeKeys() throws {
        let chord = tone([60, 64, 67])
        let cancelled = try XCTUnwrap(SampleBuffer(left: chord, right: chord.map { -$0 }, sampleRate: 48_000))
        let empty = try XCTUnwrap(VideoPadAnalysisReader.read(cancelled, concertPitch: 440, beatsPerBar: 4))
        XCTAssertNil(empty.tempo)
        XCTAssertNil(empty.key)
        var state: UInt32 = 37
        let noise = chord.map { _ -> Float in
            state = state &* 1_664_525 &+ 1_013_904_223
            return Float(state) / Float(UInt32.max) - 0.5
        }
        for signal in [noise, tone([57]), tone([57, 64]), Array(chord.prefix(32)), chord.map { $0 * 0.0001 }] {
            let buffer = try XCTUnwrap(SampleBuffer(samples: signal, sampleRate: 48_000))
            let reading = try XCTUnwrap(VideoPadAnalysisReader.read(buffer, concertPitch: 440, beatsPerBar: 4))
            XCTAssertNil(reading.key)
        }
    }

    func testBadRatesBadTuningAndCancellationDiscardTheWholeProposal() throws {
        let samples = tone([57, 60, 64])
        let otherRate = try XCTUnwrap(SampleBuffer(samples: samples, sampleRate: 44_100))
        let buffer = try XCTUnwrap(SampleBuffer(samples: samples, sampleRate: 48_000))
        XCTAssertNil(VideoPadAnalysisReader.read(otherRate, concertPitch: 440, beatsPerBar: 4))
        XCTAssertNil(VideoPadAnalysisReader.read(buffer, concertPitch: .nan, beatsPerBar: 4))
        XCTAssertNil(VideoPadAnalysisReader.read(buffer, concertPitch: 440, beatsPerBar: .infinity))
        var checks = 0
        XCTAssertNil(VideoPadAnalysisReader.read(buffer, concertPitch: 440, beatsPerBar: 4) {
            checks += 1
            return checks >= 7
        })
        XCTAssertGreaterThanOrEqual(checks, 7)
    }
}
