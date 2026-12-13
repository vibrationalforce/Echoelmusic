import Foundation
import XCTest

@testable import EchoelCore

final class ReleaseBoundaryTests: XCTestCase {
  func testAccessibleEditorAndPointerAgainstIndependentDurations() throws {
    let first = MusicalTime.ticksPerBar(.common)
    for sig in [TimeSignature(3, 4), TimeSignature(7, 8), TimeSignature(5, 4)] {
      let other = MusicalTime.ticksPerBar(sig)
      let meter = MeterMap(signature: .common, changes: [.init(tick: first * 5, signature: sig)])
      func edge(_ index: Int64) -> Tick { min(index, 5) * first + max(0, index - 5) * other }
      for start in Int64(1)...32 {
        for end in start...32 {
          var value = ArrangementLoopBars(region: nil, songBars: 32, visibleBars: 32, meter: meter)
          value.setStart(start)
          value.setLength(end + 1 - start)
          let expected = edge(start - 1)..<edge(end)
          XCTAssertEqual(value.ticks(in: meter), expected)
          XCTAssertEqual(
            Arranging.loopRegion(from: expected.upperBound, to: expected.lowerBound, meter: meter),
            expected)
          XCTAssertEqual(
            Arranging.loopRegion(from: expected.lowerBound, to: expected.upperBound, meter: meter),
            expected)
          let reopened = ArrangementLoopBars(
            region: expected, songBars: 32, visibleBars: 32, meter: meter)
          XCTAssertEqual(reopened, value)
        }
      }
    }
  }

  func testSpatialRoundtripAtEdgeAndInvalidCoordinates() throws {
    let origin = SpatialPosition(azimuth: 43, elevation: 12, distance: 0.72)
    for degree in stride(from: -180, through: 180, by: 5) {
      for height in stride(from: -90, through: 90, by: 5) {
        for d in [0.0, 0.07, 0.5, 1.0] {
          let p = SpatialPosition(azimuth: Double(degree), elevation: Double(height), distance: d)
          let point = SpatialPlacement.point(for: p)
          let result = try XCTUnwrap(SpatialPlacement.position(at: point, previous: origin))
          let q = SpatialPlacement.point(for: result)
          XCTAssertEqual(point.x, q.x, accuracy: 0.000002)
          XCTAssertEqual(point.y, q.y, accuracy: 0.000002)
          XCTAssertEqual(point.z, q.z, accuracy: 0.000002)
          if abs(height) == 90 || d == 0 { XCTAssertEqual(result.azimuth, origin.azimuth) }
        }
      }
    }
    for f in [Float.nan, Float.infinity, -Float.infinity] {
      XCTAssertNil(SpatialPlacement.position(at: .init(f, 0, 0), previous: origin))
      XCTAssertNil(SpatialPlacement.position(at: .init(0, f, 0), previous: origin))
      XCTAssertNil(SpatialPlacement.position(at: .init(0, 0, f), previous: origin))
    }
  }
}
