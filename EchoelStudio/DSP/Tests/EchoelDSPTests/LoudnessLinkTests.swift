import XCTest
@testable import EchoelDSP

final class LoudnessLinkTests: XCTestCase {
    func testFractionalTargetAndBoundedResponse() {
        for rate in [44100.0, 48000, 96000, 192000] {
            var c = LoudnessLink()
            c.prepare(rate: rate)
            XCTAssertTrue(c.setTarget(-8.125))
            XCTAssertEqual(c.tickDB(), 0)
            XCTAssertFalse(c.calibrate(outputLUFS: -90, measuredGainDB: 0, response: 1))
            XCTAssertFalse(c.calibrated)
            XCTAssertTrue(c.calibrate(outputLUFS: -12.3, measuredGainDB: 0, response: 1))
            XCTAssertEqual(c.requested, 4.175, accuracy: 1e-12)
            let first = c.tickDB()
            XCTAssertGreaterThan(first, 0)
            XCTAssertLessThan(first, c.requested)
            for _ in 1..<Int(rate * 0.1) {
                let previous = c.current
                let current = c.tickDB()
                XCTAssertGreaterThanOrEqual(current, previous)
                XCTAssertLessThanOrEqual(current, c.requested)
            }
            XCTAssertLessThan(abs(c.current - c.requested), 0.03)
            XCTAssertTrue(c.setTarget(-20.125))
            XCTAssertEqual(c.requested, -7.825, accuracy: 1e-12)
            let previous = c.current
            XCTAssertLessThan(c.tickDB(), previous)
            for _ in 0..<Int(rate * 0.1) { _ = c.tickDB() }
            c.invalidate()
            let held = c.current
            c.setTarget(-5)
            XCTAssertEqual(c.tickDB(), held)
            XCTAssertFalse(c.setTarget(.nan))
            XCTAssertTrue(c.calibrate(outputLUFS: -50, measuredGainDB: 0, response: 0.01))
            XCTAssertTrue(c.rangeLimited)
            XCTAssertEqual(c.requested, 18)
            XCTAssertTrue(c.calibrate(outputLUFS: -7, measuredGainDB: 0, response: 1))
            c.setTarget(-100)
            XCTAssertEqual(c.target, -30)
            XCTAssertEqual(c.requested, -23)
            XCTAssertTrue(c.calibrate(outputLUFS: -5, measuredGainDB: 0, response: 0.1))
            XCTAssertTrue(c.rangeLimited)
            XCTAssertEqual(c.requested, -24)
            XCTAssertFalse(c.calibrate(outputLUFS: -10, measuredGainDB: 99, response: 1))
            XCTAssertFalse(c.calibrated)
        }
    }
}
