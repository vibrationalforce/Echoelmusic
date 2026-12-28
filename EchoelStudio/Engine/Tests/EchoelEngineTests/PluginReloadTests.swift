import EchoelCore
import Foundation
import XCTest
@testable import EchoelEngine

final class PluginReloadTests: XCTestCase {
    private let unit = PluginReload(slot: 4, document: 1, loadNumber: 8)

    func testFailedLoadCanBeRetriedWithoutSettings() {
        let missing = PluginReload(slot: 4, document: 1, loadNumber: nil)
        XCTAssertEqual(missing.decision(stored: true, capture: nil, confirming: nil), .reload)
    }

    func testReloadNeedsTheCurrentCaptureEvenWhenStoreReturnedTrue() {
        XCTAssertEqual(unit.decision(stored: true, capture: nil, confirming: nil), .keep)
        XCTAssertEqual(unit.decision(stored: true, capture: .unchanged, confirming: nil), .reload)
        XCTAssertEqual(unit.decision(stored: true, capture: .changed(Data([7])), confirming: nil), .reload)
    }

    func testUnreadableSettingsNeedAnExplicitSecondTapOnThisUnit() {
        for failure in [PluginStateCapture.unavailable, .notSerializable, .tooLarge(byteCount: 9_000_000)] {
            XCTAssertEqual(unit.decision(stored: true, capture: failure, confirming: nil), .confirmLoss)
            XCTAssertEqual(unit.decision(stored: true, capture: failure, confirming: unit), .reload)
        }
    }

    func testARejectedSaveKeepsTheUnitEvenOnTheSecondTap() {
        let changed = PluginStateCapture.changed(Data([7]))
        XCTAssertEqual(unit.decision(stored: false, capture: changed, confirming: nil), .keep)
        XCTAssertEqual(unit.decision(stored: false, capture: changed, confirming: unit), .keep)
        XCTAssertEqual(unit.decision(stored: true, capture: nil, confirming: unit), .keep)
    }

    func testConfirmationCannotFollowASlotSongOrUnitChange() {
        for other in [PluginReload(slot: 5, document: 1, loadNumber: 8),
                      PluginReload(slot: 4, document: 2, loadNumber: 8),
                      PluginReload(slot: 4, document: 1, loadNumber: 9)] {
            XCTAssertEqual(other.decision(stored: true, capture: .unavailable, confirming: unit), .keep)
        }
    }
}
