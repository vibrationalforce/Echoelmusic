import XCTest
import EchoelCore

final class SurfaceBarRowsTests: XCTestCase {
    func testEveryCellOwnsOneContinuousSpanWithoutDeadStrips() {
        // Available width excludes the two four-point outer margins.
        for viewWidth in [320, 343.5, 344, 375, 390, 430, 768, 1024] {
            let width = CGFloat(viewWidth) - 8
            let layout = SurfaceBarRows(count: 7, available: width)
            XCTAssertEqual(layout.rows, viewWidth >= 344 ? 1 : 2)
            var cursor = Array(repeating: CGFloat.zero, count: layout.rows)
            for i in 0..<7 {
                let cell = layout.cell(at: i)
                XCTAssertEqual(cell.row, viewWidth >= 344 || i < 4 ? 0 : 1)
                XCTAssertGreaterThanOrEqual(cell.width, 48)
                XCTAssertEqual(cell.leading, cursor[cell.row], accuracy: 0.0001)
                cursor[cell.row] = cell.leading + cell.width
            }
            for end in cursor { XCTAssertEqual(end, width, accuracy: 0.0001) }
        }
    }

    func testLayoutProbesAndResizingDoNotCreateZeroSizedButtons() {
        let proposals: [CGFloat?] = [nil, .infinity, .nan]
        for width in proposals {
            let layout = SurfaceBarRows(count: 7, available: width)
            XCTAssertEqual(layout.width, 336)
            XCTAssertEqual(layout.rows, 1)
        }
        let tiny = SurfaceBarRows(count: 7, available: 0)
        XCTAssertEqual(tiny.rows, 7)
        XCTAssertEqual(tiny.cell(at: 6).width, 48)
        XCTAssertEqual(SurfaceBarRows(count: 0, available: nil).rows, 0)
    }
}
