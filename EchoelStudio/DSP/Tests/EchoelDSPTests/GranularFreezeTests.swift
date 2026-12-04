import EchoelDSP
import XCTest

final class GranularFreezeTests: XCTestCase {
    func testAnEmptyFreezeTakesNoInputAndCanBeRefilled() {
        let grain = Granulator(sampleRate: 8_000, settings: .init(size: 0.02, position: 0, spray: 0, spread: 0, mix: 1))
        func play(_ value: Float) -> [Float] {
            var a = Array(repeating: value, count: 1600), b = a
            grain.process(left: &a, right: &b, frames: 1600)
            return a
        }
        grain.isFrozen = true
        XCTAssertTrue(play(1).allSatisfy { $0 == 0 })
        grain.isFrozen = false
        XCTAssertEqual(play(-0.25).last ?? 0, -0.25, accuracy: 0.01)
        grain.isFrozen = true
        XCTAssertEqual(play(1).last ?? 0, -0.25, accuracy: 0.01)
    }
}
