import XCTest
@testable import EchoelCore

final class PianoRollZoomTests: XCTestCase {
    func testPinchZoomIsContinuousAndHeldInsideThePrecisionRange() {
        XCTAssertEqual(PianoRollZoom.zoomed(2.5, by: 1.2), 3, accuracy: 1e-12)
        XCTAssertEqual(PianoRollZoom.zoomed(3.5, by: 2), PianoRollZoom.range.upperBound)
        XCTAssertEqual(PianoRollZoom.zoomed(3, by: .greatestFiniteMagnitude), PianoRollZoom.range.upperBound)
        XCTAssertEqual(PianoRollZoom.zoomed(1, by: 0.5), PianoRollZoom.range.lowerBound)
        XCTAssertEqual(PianoRollZoom.zoomed(2, by: .nan), 2)
        XCTAssertEqual(PianoRollZoom.zoomed(2, by: 0), 2)
    }

    func testInvalidStoredZoomUsesTheStandardAndValidValuesStayInRange() {
        for invalid in [Double.nan, .infinity, -.infinity] {
            XCTAssertEqual(PianoRollZoom.level(invalid), PianoRollZoom.standard)
        }
        XCTAssertEqual(PianoRollZoom.level(0), PianoRollZoom.range.lowerBound)
        XCTAssertEqual(PianoRollZoom.level(99), PianoRollZoom.range.upperBound)
        XCTAssertEqual(PianoRollZoom.level(3), 3)
    }

    func testPinchReleaseSnapsToTheNearestAccessibleStop() {
        XCTAssertEqual(PianoRollZoom.snapped(2.74), 2.5)
        XCTAssertEqual(PianoRollZoom.snapped(2.76), 3)
        XCTAssertEqual(PianoRollZoom.snapped(.infinity), PianoRollZoom.standard)
    }
}
