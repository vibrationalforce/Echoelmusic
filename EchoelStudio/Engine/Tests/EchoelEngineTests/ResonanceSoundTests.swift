import EchoelCore
import EchoelEngine
import XCTest

final class ResonanceSoundTests: XCTestCase {
    func testDecodePCMAndCheckBoundsEnvelopeAndLoopSeam() {
        for pace in EchoelResonance.Pace.allCases {
            let bytes = [UInt8](ResonanceSound.loop(pace))
            let frames = ResonanceSound.rate * Int(pace.period)
            XCTAssertEqual(bytes.count, 44 + 4 * frames)
            guard bytes.count == 44 + 4 * frames else { continue }
            func word(_ i: Int) -> Int {
                Int(Int16(bitPattern: UInt16(bytes[i]) | (UInt16(bytes[i + 1]) << 8)))
            }
            XCTAssertEqual(word(22), 2)
            XCTAssertEqual(word(24), 24_000)
            XCTAssertEqual(word(34), 16)
            for channel in [44, 46] {
                var peak = 0
                var start = 0
                var crest = 0
                let rise = (pace == .short ? 3 : 4) * ResonanceSound.rate
                for n in 0..<frames {
                    let sample = abs(word(channel + n * 4))
                    peak = max(peak, sample)
                    if n < 6_000 { start += sample }
                    if n >= rise && n < rise + 6_000 { crest += sample }
                }
                XCTAssertGreaterThan(peak, 1_000)
                XCTAssertLessThan(peak, 3_500)
                XCTAssertGreaterThan(crest, 3 * start)
                XCTAssertLessThan(abs(word(channel) - word(channel + 4 * (frames - 1))), 75)
            }
        }
    }
}

extension ResonanceSoundTests {
    func testAcousticLoopHasBoundedStereoAndSilentSeam() throws {
        for (arc, pace) in [(AcousticArc.harp, EchoelResonance.Pace.short), (.bronze, .long),
                            (.wood, .free), (.bells, .short)] {
            let sound = EchoelResonance.Accompaniment(arc: arc, depth: .full, tuning: 432)
            let data = try XCTUnwrap(ResonanceSound.prepare(pace, music: sound))
            let bytes = [UInt8](data)
            let frames = ResonanceSound.rate * Int(pace.period)
            guard bytes.count == 44 + 4 * frames else { XCTFail("Incorrect WAV size"); continue }
            func word(_ i: Int) -> Int {
                Int(Int16(bitPattern: UInt16(bytes[i]) | (UInt16(bytes[i + 1]) << 8)))
            }
            XCTAssertEqual(word(22), 2)
            XCTAssertEqual(word(24), 24_000)
            XCTAssertEqual(word(34), 16)
            var mono = 0, side = 0, peak = 0
            for i in 0..<frames {
                let l = word(44 + 4*i), r = word(46 + 4*i)
                mono += abs(l + r)
                side += abs(l - r)
                peak = max(peak, abs(l), abs(r))
                if i < 32 || i + 8 >= frames {
                    XCTAssertLessThanOrEqual(abs(l) + abs(r), 2)
                }
            }
            XCTAssertGreaterThan(peak, 800)
            XCTAssertLessThanOrEqual(peak, 2557)
            XCTAssertGreaterThan(side, frames)
            XCTAssertGreaterThan(mono, side * 2)
        }
    }

    func testBoundariesAndChoiceOnlyClock() throws {
        let pace = EchoelResonance.Pace.short
        XCTAssertNil(ResonanceSound.prepare(pace, music: .init(arc: .harp, tuning: 481)))
        XCTAssertEqual(ResonanceSound.prepare(pace, music: nil), ResonanceSound.loop(pace))
        let fixed = EchoelResonance.Accompaniment(arc: .wood, depth: .still)
        let a = try XCTUnwrap(ResonanceSound.prepare(pace, music: fixed))
        XCTAssertEqual(ResonanceSound.prepare(pace, music: fixed), a)
        XCTAssertNotEqual(ResonanceSound.prepare(pace, music: .init(arc: .wood, depth: .full)), a)
        XCTAssertNotEqual(ResonanceSound.prepare(pace, music: .init(arc: .wood, depth: .still, tuning: 432)), a)
    }
}
