import EchoelDSP
import XCTest

final class MultibandLimiterTests: XCTestCase {
    func testSilenceAndInvalidSamplesLeaveTheNextImpulsePlayable() {
        let processor = MultibandLimiter(sampleRate: 44_100)
        processor.configure(low: .nan, mid: -120, high: 6, ceiling: -12, release: -.infinity)
        var left: [Float] = [0, .nan, 0, .greatestFiniteMagnitude, 0, 0.8]
        var right = left
        processor.process(left: &left, right: &right, frames: left.count)
        XCTAssertEqual(left[0], 0)
        XCTAssertEqual(left[1], 0)
        XCTAssertEqual(left, right)
        XCTAssertTrue(left.allSatisfy { $0.isFinite && abs($0) <= 0.25120 })
        processor.reset()
        var a: [Float] = [0, 0.1], b = a
        processor.process(left: &a, right: &b, frames: 2)
        XCTAssertEqual(a[0], 0)
        XCTAssertGreaterThan(abs(a[1]), 0.001)
    }
}
