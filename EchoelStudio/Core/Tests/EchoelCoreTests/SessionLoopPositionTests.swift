import XCTest
@testable import EchoelCore

final class SessionLoopPositionTests: XCTestCase {
    let q = MusicalTime.ticksPerQuarter
    let common = MeterMap(signature: .common)

    func testIndependentLengthsAndOriginsIncludingRelaunch() throws {
        let now = Double(13 * q) + 0.25
        let a = try XCTUnwrap(SessionLoopPosition(heard: now, origin: q, length: 4 * q, meter: common))
        let b = try XCTUnwrap(SessionLoopPosition(heard: now, origin: 2 * q, length: 8 * q, meter: common))
        XCTAssertEqual(a.fraction, 0.25 / Double(4 * q), accuracy: 1e-12)
        XCTAssertEqual(b.fraction, (Double(3 * q) + 0.25) / Double(8 * q), accuracy: 1e-12)
        XCTAssertEqual(b.beat, 4)
        XCTAssertEqual(b.bars, 2)
        XCTAssertEqual(SessionLoopPosition(heard: now, origin: 13 * q, length: 8 * q, meter: common)?.beat, 1)
    }

    func testSeekBeforeOriginAndExactWrapMirrorTheRenderer() throws {
        let last = try XCTUnwrap(SessionLoopPosition(heard: 959.5, origin: q, length: 4 * q, meter: common))
        XCTAssertEqual(last.beat, 4)
        XCTAssertGreaterThan(last.fraction, 0.999)
        XCTAssertEqual(SessionLoopPosition(heard: 0, origin: 8 * q, length: 4 * q, meter: common)?.fraction, 0)
        XCTAssertEqual(SessionLoopPosition(heard: 4 * 960, origin: 0, length: 4 * q, meter: common)?.bar, 1)
    }

    func testBossaAndMeterChangesCountOnlyBarsTouchedByClip() throws {
        let meter = MeterMap(signature: TimeSignature(2, 4),
                             changes: [TimeSignatureChange(tick: 2 * q, signature: TimeSignature(3, 8))])
        let p = try XCTUnwrap(SessionLoopPosition(heard: Double(3 * q), origin: 0, length: 3 * q + 1, meter: meter))
        XCTAssertEqual(p.bar, 2)
        XCTAssertEqual(p.beat, 3)
        XCTAssertEqual(p.bars, 2)
        XCTAssertEqual(SessionLoopPosition(heard: 0, origin: 0, length: 2 * q, meter: meter)?.bars, 1)
    }

    func testInvalidAnchorsAndLengthsAreNotDrawn() {
        for bad in [Double.nan, .infinity, -.infinity] {
            XCTAssertNil(SessionLoopPosition(heard: bad, origin: q, length: q, meter: common))
        }
        for bad in [Tick.min, -1, 0, .max] {
            XCTAssertNil(SessionLoopPosition(heard: 0, origin: 0, length: bad, meter: common))
        }
    }
}
