import XCTest
@testable import EchoelCore

final class ShakeTriggerTests: XCTestCase {
    private func reading(_ time: Double, _ acceleration: Double) -> PhoneMotion.Reading {
        .init(seconds: time, roll: time, pitch: time, yawRate: 2, accelerationX: 0,
              accelerationY: acceleration, accelerationZ: 0)
    }

    func testTiltFirstImpactRingingAndRecovery() {
        var trigger = ShakeTrigger()
        let samples = [(0.0, 2.0), (0.02, 0.03), (0.12, 0.02), (0.22, 0.04),
                       (0.24, 0.6), (0.25, 1.7), (0.28, 1.8), (0.32, 0.3),
                       (0.34, 0.03), (0.41, 1.5), (0.5, 0.03), (0.7, 0.02), (0.72, 1.8)]
        let hits = samples.compactMap { t, g in trigger.take(reading(t, g)) ? t : nil }
        XCTAssertEqual(hits, [0.25, 0.72])
    }

    func testSensorGapInvalidValueAndReorderedTimestampRequireNewQuietPeriod() {
        for interruption in [reading(1.2, 1.8), reading(0.19, 1.8), reading(0.21, .nan)] {
            var trigger = ShakeTrigger()
            XCTAssertFalse(trigger.take(reading(0, 0)))
            XCTAssertFalse(trigger.take(reading(0.2, 0)))
            XCTAssertFalse(trigger.take(interruption))
            XCTAssertFalse(trigger.take(reading(1.3, 1.8)))
            XCTAssertFalse(trigger.take(reading(1.4, 0)))
            XCTAssertFalse(trigger.take(reading(1.6, 0)))
            XCTAssertTrue(trigger.take(reading(1.62, 1.6)))
        }
    }

    func testDelayedReadingsCannotSupplyQuietTimeForANewStrike() {
        var trigger = ShakeTrigger()
        XCTAssertFalse(trigger.take(reading(1.00, 0)))
        XCTAssertFalse(trigger.take(reading(1.20, 0)))
        XCTAssertTrue(trigger.take(reading(1.21, 1.8)))

        // The device is moving. Old quiet readings arrive after the strike.
        XCTAssertFalse(trigger.take(reading(1.25, 0.7)))
        XCTAssertFalse(trigger.take(reading(1.01, 0)))
        XCTAssertFalse(trigger.take(reading(1.25, 0)))
        XCTAssertFalse(trigger.take(reading(1.26, 0)))
        XCTAssertFalse(trigger.take(reading(1.28, 1.8)))

        XCTAssertFalse(trigger.take(reading(1.30, 0)))
        XCTAssertFalse(trigger.take(reading(1.50, 0)))
        XCTAssertTrue(trigger.take(reading(1.51, 1.8)))
        XCTAssertFalse(trigger.take(reading(1.52, 1.8)))
    }
}
