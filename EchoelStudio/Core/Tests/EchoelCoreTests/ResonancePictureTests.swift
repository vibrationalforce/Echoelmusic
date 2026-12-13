import EchoelCore
import XCTest

final class ResonancePictureTests: XCTestCase {
    typealias R = EchoelResonance

    func testStillAndTextNeverMoveOrReadPulse() {
        var o = R.Options()
        XCTAssertEqual(o.picture, .still)
        for choice in R.Picture.allCases {
            o.picture = choice
            o.pulseColour = choice == .wave
            var image = R.PictureState(o, reduced: choice == .wave)
            let initial = image
            XCTAssertFalse(image.acceptsPulse)
            for value in [0.0, 1, 0.5, .nan, .infinity] {
                image.advance(amplitude: value, pulse: value, seconds: 1)
                XCTAssertEqual(image, initial)
            }
        }
        o.picture = .text
        XCTAssertFalse(o.pulseColour)
        o.pulseColour = true
        XCTAssertFalse(o.valid)
        o.select(.transport)
        XCTAssertEqual(o.picture, .still)
        XCTAssertFalse(o.pulseColour)
        XCTAssertTrue(o.valid)
    }

    func testOctaveFoldingAndWebReferenceColours() {
        let codes = [[84,88,219], [154,84,89], [127,84,175], [154,84,89]]
        for (reference, code) in zip(R.Reference.allCases, codes) {
            let c = reference.colour
            XCTAssertEqual(c.luminance, 0.14, accuracy: 1e-10)
            XCTAssertLessThan(c.red / (c.red + c.green + c.blue), 0.8)
            XCTAssertEqual([c.encoded.red, c.encoded.green, c.encoded.blue].map { Int(($0 * 255).rounded()) }, code)
        }
        XCTAssertEqual(R.Reference.lowA.colour, R.Reference.highA.colour)
        XCTAssertEqual(R.Reference.highA.label, "440 Hz · +40 octaves · ≈ 620 nm")
    }

    func testTransportSeeksPulseLossAndNoCatchUpAfterStall() {
        var o = R.Options()
        o.picture = .wave
        o.pulseColour = true
        for reference in R.Reference.allCases {
            o.reference = reference
            var image = R.PictureState(o, reduced: false)
            XCTAssertTrue(image.acceptsPulse)
            for i in 0..<900 {
                let previous = image
                let seconds = [0.05, 0.01, 0.8, 0.0, -1.0, .nan][i % 6]
                let bound = seconds.isFinite ? min(0.1, max(0, seconds)) : 0
                let pulse: Double? = i % 7 == 0 ? nil : (i % 3 == 0 ? 1 : 0)
                image.advance(amplitude: i.isMultiple(of: 2) ? 0 : 1, pulse: pulse, seconds: seconds)
                XCTAssertEqual(image.colour.luminance, 0.14, accuracy: 1e-10)
                XCTAssertLessThanOrEqual(abs(image.scale - previous.scale), 0.35 * bound + 1e-12)
                for key in [\ToneLight.RGB.red, \.green, \.blue] {
                    let change = image.colour[keyPath: key] - previous.colour[keyPath: key]
                    XCTAssertLessThanOrEqual(abs(change), 0.08 * bound + 1e-12)
                }
            }
            XCTAssertNotEqual(image.colour, reference.colour)
            for _ in 0..<100 { image.advance(amplitude: 0, pulse: nil, seconds: 0.1) }
            XCTAssertEqual(image.colour, reference.colour)
            image.hold()
            XCTAssertFalse(image.acceptsPulse)
            let held = image
            image.advance(amplitude: 1, pulse: 1, seconds: 20)
            XCTAssertEqual(image, held)
        }
    }
}
