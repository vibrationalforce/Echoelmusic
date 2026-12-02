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

    /// Device check 4 of build 10095 without fingers: horizontal, vertical and diagonal pinches,
    /// each opening and closing far past the limits, in all four editors. The axis the fingers did
    /// not move keeps its scale and its scroll, and a moved axis stops at the editor's limit. Where
    /// the content is laid out at the scale itself (Arrange, Notes, Session), the point of the music
    /// under the fingers stays under them, below a fixed header; the step grid's cell gap gives it a
    /// ratio of its own, which the app computes and no test here reaches.
    func testEveryPinchDirectionKeepsTheMusicUnderTheFingersInAllFourEditors() {
        let start = CanvasZoom.Scale(x: 1.5, y: 1.5)
        let span = CanvasZoom.Scale(x: 120, y: 90)   // finger distance on each axis at touch-down
        let fingerX = 70.0, fingerY = 140.0, scrollX = 900.0, scrollY = 400.0, header = 28.0
        // Ten times the span opens past every upper limit; a tenth closes past every lower one.
        let pinches: [(name: String, to: CanvasZoom.Scale)] = [
            ("horizontal open", .init(x: 1_200, y: 91)), ("horizontal close", .init(x: 12, y: 89)),
            ("vertical open", .init(x: 121, y: 900)), ("vertical close", .init(x: 119, y: 9)),
            ("diagonal open", .init(x: 1_200, y: 900)), ("diagonal close", .init(x: 12, y: 9))
        ]
        func expected(_ value: Double, _ factor: Double, _ range: ClosedRange<Double>) -> Double {
            factor == 1 ? value : (factor > 1 ? range.upperBound : range.lowerBound)
        }
        for editor in [CanvasZoom.arrange, .notes, .steps, .session] {
            for pinch in pinches {
                let label = "\(editor), \(pinch.name)"
                let factor = CanvasZoom.factors(from: span, to: pinch.to)
                let next = editor.scaled(start, by: factor)
                XCTAssertEqual(next.x, expected(start.x, factor.x, editor.xRange), label)
                XCTAssertEqual(next.y, expected(start.y, factor.y, editor.yRange), label)
                let x = CanvasZoom.offset(start: scrollX, finger: fingerX, fixed: 0, ratio: next.x / start.x)
                let y = CanvasZoom.offset(start: scrollY, finger: fingerY, fixed: header, ratio: next.y / start.y)
                XCTAssertEqual((x + fingerX) / next.x, (scrollX + fingerX) / start.x, accuracy: 1e-9, label)
                XCTAssertEqual((y + fingerY - header) / next.y, (scrollY + fingerY - header) / start.y,
                               accuracy: 1e-9, label)
                if factor.x == 1 { XCTAssertEqual(x, scrollX, label) }
                if factor.y == 1 { XCTAssertEqual(y, scrollY, label) }
            }
        }
    }

    func testTouchAnchorSurvivesZoomAtANonzeroOffsetAndFixedHeader() {
        XCTAssertEqual(CanvasZoom.offset(start: 200, finger: 30, fixed: 10, ratio: 2), 420)
        XCTAssertEqual(CanvasZoom.offset(start: 0, finger: 5, fixed: 10, ratio: 3), 0)
    }
}
