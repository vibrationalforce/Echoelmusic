import XCTest
@testable import EchoelCore

final class CanvasZoomTests: XCTestCase {
    func testHorizontalVerticalAndDiagonalAreIndependent() {
        let start = CanvasZoom.Scale(x: 80, y: 60)
        XCTAssertEqual(CanvasZoom.factors(from: start, to: .init(x: 160, y: 61)), .init(x: 2, y: 1))
        XCTAssertEqual(CanvasZoom.factors(from: start, to: .init(x: 81, y: 30)), .init(x: 1, y: 0.5))
        XCTAssertEqual(CanvasZoom.factors(from: start, to: .init(x: 120, y: 30)), .init(x: 1.5, y: 0.5))
    }

    func testNearlyCoincidentAxisDoesNotJumpOrDivideByZero() {
        XCTAssertEqual(CanvasZoom.factors(from: .init(x: 0, y: 90), to: .init(x: 2, y: 45)), .init(x: 1, y: 0.5))
        XCTAssertEqual(CanvasZoom.factors(from: .init(x: 120, y: 3), to: .init(x: 60, y: 70)), .init(x: 0.5, y: 1))
    }

    func testLimitsAndOldPreferences() {
        XCTAssertEqual(CanvasZoom.notes.stored(x: nil, y: 2), .init(x: 1.5, y: 2))
        XCTAssertEqual(CanvasZoom.notes.stored(x: nil, y: nil), .init(x: 1.75, y: 2.5))
        XCTAssertEqual(CanvasZoom.arrange.stored(x: 2, y: nil), .init(x: 2, y: 1))
        XCTAssertEqual(CanvasZoom.steps.stored(x: .infinity, y: .nan), .init(x: 1, y: 1))
        XCTAssertEqual(CanvasZoom.session.scaled(.init(x: 1, y: 1), by: .init(x: 2, y: 1)), .init(x: 2, y: 1))
        let limited = CanvasZoom.notes.scaled(.init(x: 1.5, y: 2), by: .init(x: 100, y: 0.01))
        XCTAssertEqual(limited.x, CanvasZoom.notes.xRange.upperBound)
        XCTAssertEqual(limited.y, CanvasZoom.notes.yRange.lowerBound)
    }

    func testPinchesKeepTheContentAnchorAtTheClampedScaleInAllFourEditors() {
        let start = CanvasZoom.Scale(x: 2, y: 2)
        let span = CanvasZoom.Scale(x: 100, y: 100)
        // Horizontal expansion, vertical contraction, then diagonal contraction/expansion.
        let gestures = [CanvasZoom.Scale(x: 1000, y: 101), .init(x: 99, y: 20), .init(x: 25, y: 250)]
        let cases: [(CanvasZoom, [CanvasZoom.Scale])] = [
            (.arrange, [.init(x: 8, y: 2), .init(x: 2, y: 0.75), .init(x: 0.5, y: 3)]),
            (.notes,   [.init(x: 6, y: 2), .init(x: 2, y: 1),    .init(x: 0.5, y: 3.5)]),
            (.steps,   [.init(x: 3, y: 2), .init(x: 2, y: 0.75), .init(x: 0.75, y: 3)]),
            (.session, [.init(x: 3, y: 2), .init(x: 2, y: 0.8),  .init(x: 0.8, y: 3)])
        ]
        for (editor, targets) in cases {
            for (gesture, target) in zip(gestures, targets) {
                let next = editor.scaled(start, by: CanvasZoom.factors(from: span, to: gesture))
                XCTAssertEqual(next, target, "\(editor), span \(gesture)")
                // At scroll (500, 300) the fingers are at viewport (80, 60), with a 20-pt header.
                let x = CanvasZoom.offset(start: 500, finger: 80, fixed: 0, ratio: next.x / start.x)
                let y = CanvasZoom.offset(start: 300, finger: 60, fixed: 20, ratio: next.y / start.y)
                XCTAssertEqual((x + 80) / next.x, 290, accuracy: 1e-9, "\(editor) column")
                XCTAssertEqual((y + 60 - 20) / next.y, 170, accuracy: 1e-9, "\(editor) row")
            }
        }
    }

    func testTouchAnchorSurvivesZoomAtANonzeroOffsetAndFixedHeader() {
        XCTAssertEqual(CanvasZoom.offset(start: 200, finger: 30, fixed: 10, ratio: 2), 420)
        XCTAssertEqual(CanvasZoom.offset(start: 0, finger: 5, fixed: 10, ratio: 3), 0)
    }
}
