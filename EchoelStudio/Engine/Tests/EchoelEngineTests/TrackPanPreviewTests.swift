import EchoelCore
import EchoelEngine
import XCTest

final class TrackPanPreviewTests: XCTestCase {
    func testPanExerciseIsReachableBySearchAndFromTheMixerEntry() throws {
        let lesson = try XCTUnwrap(StudioFeatureIndex.entries.first { $0.id == "ST-020" }?.chapter)
        XCTAssertTrue(LearnGuide.search("stereo pan").contains(lesson))
        XCTAssertTrue(LearnGuide.search("Stereopanorama").contains(lesson))
        XCTAssertTrue(lesson.paths.contains([.mixer]))
    }

    func testCenterEdgesAndHalfwayAreConstantPower() {
        let cases: [(pan: Double, left: Double)] = [
            (-1, 1), (-0.5, 0.85355339), (0, 0.5), (0.5, 0.14644661), (1, 0),
        ]
        for sample in cases {
            let split = TrackPanPreview(pan: sample.pan)
            XCTAssertEqual(split.leftPower, sample.left, accuracy: 1e-6)
            XCTAssertEqual(split.rightPower, 1 - sample.left, accuracy: 1e-6)
        }
    }

    func testEverySliderStepIsBoundedAndMovesPowerToTheRight() {
        var previous = -1.0
        for step in -20...20 {
            let split = TrackPanPreview(pan: Double(step) / 20)
            XCTAssertTrue((0...1).contains(split.leftPower))
            XCTAssertTrue((0...1).contains(split.rightPower))
            XCTAssertGreaterThan(split.rightPower, previous)
            XCTAssertEqual(split.leftPower + split.rightPower, 1, accuracy: 1e-6)
            previous = split.rightPower
        }
    }

    func testBadValuesFollowTheMixersLimits() {
        for pan in [Double.nan, .infinity, -.infinity] {
            let split = TrackPanPreview(pan: pan)
            XCTAssertEqual(split.leftPower, 0.5, accuracy: 1e-6)
            XCTAssertEqual(split.rightPower, 0.5, accuracy: 1e-6)
        }
        XCTAssertEqual(TrackPanPreview(pan: -2).leftPower, 1, accuracy: 1e-6)
        XCTAssertEqual(TrackPanPreview(pan: 2).rightPower, 1, accuracy: 1e-6)
    }
}
