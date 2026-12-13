import EchoelCore
import XCTest

final class StudioDisplayPolicyTests: XCTestCase {
    typealias Policy = StudioDisplayPolicy

    func testContentLevelsAreBoundedAndIndependentOfBlackCover() {
        let levels = [100, 80, 60, 45, 30]
        XCTAssertEqual(Policy.levels, levels)
        for level in 30...100 {
            XCTAssertEqual(Policy.shade(level: level, covered: false), Double(100 - level) / 100, accuracy: 1e-12)
            XCTAssertEqual(Policy.shade(level: level, covered: true), 1)
        }
        for bad in [Int.min, -1, 0, 29, 101, Int.max] {
            XCTAssertEqual(Policy.level(bad), 100)
            XCTAssertEqual(Policy.shade(level: bad, covered: false), 0)
            XCTAssertEqual(Policy.shade(level: bad, covered: true), 1)
        }
    }

    func testDimFlashingLightsOrManualStopAlwaysWinsIncludingExternalOutput() {
        for mask in 0..<32 {
            let low = mask & 1 != 0, still = mask & 2 != 0, system = mask & 4 != 0
            let local = mask & 8 != 0, external = mask & 16 != 0
            let choice = Policy.preview(low: low, still: still, system: system, localCover: local, external: external)
            if still || system {
                XCTAssertEqual(choice, .still)
            } else if external || !local {
                XCTAssertEqual(choice, low ? .lowFlicker : .adaptive)
            } else {
                XCTAssertEqual(choice, .still)
            }
        }
    }

    func testListeningAndRestoringNeverChangesTheOtherWindow() {
        var instrument = Policy.Cover.open
        let stage = Policy.Cover.open
        instrument.reveal()
        XCTAssertFalse(instrument.interceptsTouches)
        for _ in 0..<10 {
            instrument.listen()
            instrument.listen()
            instrument.didReveal()
            XCTAssertTrue(instrument.hidesPicture)
            XCTAssertTrue(instrument.interceptsTouches)
            instrument.reveal()
            instrument.reveal()
            instrument.listen()
            XCTAssertFalse(instrument.hidesPicture)
            XCTAssertTrue(instrument.interceptsTouches)
            instrument.didReveal()
            XCTAssertFalse(instrument.interceptsTouches)
            XCTAssertEqual(instrument, .open)
            XCTAssertFalse(stage.hidesPicture)
        }
    }
}
