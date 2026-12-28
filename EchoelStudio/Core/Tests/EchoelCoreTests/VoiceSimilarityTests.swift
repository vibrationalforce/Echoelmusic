import Foundation
import XCTest
@testable import EchoelCore

final class VoiceSimilarityTests: XCTestCase {
    // Synthetic vowels only. Parity fixtures in pilot/voice-similarity.test.mjs.
    func vowel(_ hz: Double = 140, _ rate: Int = 48_000, gain: Double = 0.14,
               bright: Bool = false) -> [Float] {
        (0..<rate).map { (index: Int) -> Float in
            let t = Double(index) / Double(rate)
            let x = 2 * Double.pi * hz * t + 0.22 * sin(16 * t)
            let harmonics = (bright ? 1.4 : 0.35) * sin(3 * x) + (bright ? 1.0 : 0.18) * sin(7 * x)
            return Float(gain * (sin(x) + harmonics))
        }
    }

    func testThreeCompatibleExamplesAcrossRateLevelAndBufferBoundariesThenOneUseAndForget() {
        var voice = VoiceSimilarity()
        XCTAssertFalse(voice.matches())
        for (hz, rate) in [(140.0, 48_000), (138.0, 44_100), (144.0, 16_000)] {
            let pcm = vowel(hz, rate)
            for start in stride(from: 0, to: pcm.count, by: 257) {
                voice.append(Array(pcm[start..<min(pcm.count, start + 257)]), sampleRate: Double(rate))
            }
            XCTAssertGreaterThan(voice.level, 0)
            XCTAssertLessThanOrEqual(voice.level, 1)
            XCTAssertTrue(voice.enroll())
            XCTAssertEqual(voice.level, 0)
            XCTAssertFalse(voice.enroll())
            XCTAssertEqual(voice.ready, voice.count == 3)
        }
        XCTAssertEqual(voice.count, 3)
        voice.append(vowel(142, 44_100, gain: 0.035), sampleRate: 44_100)
        XCTAssertTrue(voice.matches())
        XCTAssertFalse(voice.matches())
        for pcm in [vowel(210), vowel(bright: true)] {
            voice.append(pcm, sampleRate: 48_000)
            XCTAssertFalse(voice.matches())
        }
        voice.append(vowel(), sampleRate: 48_000)
        voice.resetInput()
        XCTAssertFalse(voice.matches())
        XCTAssertTrue(voice.ready)
        voice.append(vowel(), sampleRate: 48_000)
        XCTAssertFalse(voice.enroll())
        voice.forget()
        XCTAssertEqual(voice.count, 0)
        XCTAssertFalse(voice.enroll())
        XCTAssertFalse(voice.ready)
    }

    func testRejectInconsistentShortUnvoicedClippedAndInvalidExamples() {
        var voice = VoiceSimilarity()
        voice.append(vowel(), sampleRate: 48_000)
        XCTAssertTrue(voice.enroll())
        var seed: UInt32 = 5
        let noise = (0..<48_000).map { _ -> Float in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Float((Double(seed) / 4_294_967_296 - 0.5) * 0.2)
        }
        let sine = (0..<48_000).map { (i: Int) -> Float in
            Float(0.1 * sin(Double(i) * 2 * Double.pi * 140 / 48_000))
        }
        let clipped: [Float] = vowel().map { $0 > 0 ? 1 : -1 }
        for pcm in [vowel(210), vowel(bright: true), [Float](repeating: 0, count: 48_000),
                    Array(vowel().prefix(12_000)), [Float](repeating: 0.25, count: 48_000),
                    vowel(gain: 0.001), clipped, noise, sine] {
            voice.append(pcm, sampleRate: 48_000)
            XCTAssertFalse(voice.enroll())
        }
        for rate in [44_100.0, Double.nan, Double.infinity, -1, 123, 1e9] {
            voice.append(vowel(), sampleRate: 48_000)
            voice.append([0], sampleRate: rate)
            XCTAssertFalse(voice.enroll())
        }
        voice.append(vowel(), sampleRate: 48_000)
        voice.append([.nan], sampleRate: 48_000)
        XCTAssertFalse(voice.enroll())
        XCTAssertEqual(voice.count, 1)
    }

    func testOneIsolatedPeakIsIndependentOfBufferSizeAndMixedVoicesAreRefused() {
        var voice = VoiceSimilarity()
        var pcm = vowel()
        pcm[0] = 1
        voice.append(pcm, sampleRate: 48_000)
        XCTAssertTrue(voice.enroll())
        voice.append([1], sampleRate: 48_000)
        voice.append(Array(pcm.dropFirst()), sampleRate: 48_000)
        XCTAssertTrue(voice.enroll())
        voice.append(Array(pcm.prefix(24_000)), sampleRate: 48_000)
        voice.append(Array(vowel(210).suffix(24_000)), sampleRate: 48_000)
        XCTAssertFalse(voice.enroll())
        for i in 0..<96 { pcm[i] = 1 }
        voice.append(pcm, sampleRate: 48_000)
        XCTAssertFalse(voice.enroll())
        XCTAssertEqual(voice.count, 2)
    }
}
