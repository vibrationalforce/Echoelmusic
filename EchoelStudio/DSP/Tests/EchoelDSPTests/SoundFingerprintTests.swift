import XCTest
@testable import EchoelDSP

final class SoundFingerprintTests: XCTestCase {
    private func tone(_ hz: Double, gain: Double = 1, rate: Double = 48_000) -> [Float] {
        (0..<Int(rate / 4)).map { Float(gain * sin(2 * Double.pi * hz * Double($0) / rate)) }
    }

    private func measure(_ samples: [Float], rate: Double = 48_000, channels: Int = 1) -> SoundFingerprint? {
        samples.withUnsafeBufferPointer { SoundFingerprint.measure(frames: $0, channels: channels, sampleRate: rate) }
    }

    func testLevelIndependentAndLowVersusBrightRanking() throws {
        let low = try XCTUnwrap(measure(tone(100)))
        let quieter = try XCTUnwrap(measure(tone(100, gain: 0.125)))
        let nearby = try XCTUnwrap(measure(tone(120)))
        let bright = try XCTUnwrap(measure(tone(6_000)))
        XCTAssertLessThan(low.distance(to: quieter), 0.000_001)
        XCTAssertLessThan(low.distance(to: nearby), low.distance(to: bright))
        XCTAssertEqual(low.distance(to: low), 0)
        XCTAssertEqual(low.distance(to: bright), bright.distance(to: low))
        XCTAssertEqual(low.bands.reduce(0, +), 1, accuracy: 1e-12)
        XCTAssertGreaterThan(low.bands[0], bright.bands[0])
    }

    func testStereoOppositeSidesAreNotSilence() throws {
        let mono = tone(440)
        let antiPhase = mono.flatMap { [$0, -$0] }
        let reference = try XCTUnwrap(measure(mono))
        let measured = try XCTUnwrap(measure(antiPhase, channels: 2))
        XCTAssertLessThan(reference.distance(to: measured), 1e-10)
    }

    func testDifferentRatesAndSilenceAndCancellation() throws {
        let a = try XCTUnwrap(measure(tone(700)))
        let b = try XCTUnwrap(measure(tone(700, rate: 96_000), rate: 96_000))
        let c = try XCTUnwrap(measure(tone(6_000)))
        XCTAssertLessThan(a.distance(to: b), a.distance(to: c))
        XCTAssertNil(measure(Array(repeating: 0, count: 48_000)))
        XCTAssertNil(measure([.nan, .infinity, -.infinity]))
        XCTAssertNil(measure([1, 2], rate: 0))
        XCTAssertNil(measure([1, 2], channels: 0))
        XCTAssertNil(tone(100).withUnsafeBufferPointer {
            SoundFingerprint.measure(frames: $0, channels: 1, sampleRate: 48_000, isCancelled: { true })
        })
    }

    func testOpeningIsBoundedAndDistancesStayFinite() throws {
        let opening = tone(350) + Array(repeating: Float(0), count: 96_000 - 12_000)
        let a = try XCTUnwrap(measure(opening))
        let b = try XCTUnwrap(measure(opening + tone(9_000)))
        XCTAssertEqual(a, b)
        XCTAssertTrue((0...1).contains(a.distance(to: b)))
        XCTAssertTrue((0...1).contains(a.crest))
    }
}
