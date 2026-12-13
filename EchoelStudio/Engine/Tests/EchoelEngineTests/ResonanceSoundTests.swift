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
