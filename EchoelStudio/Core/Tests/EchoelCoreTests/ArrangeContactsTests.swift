import XCTest
@testable import EchoelCore

final class ArrangeContactsTests: XCTestCase {
    func testScrollAcrossRulerLoopAndTakeRowsNeverBecomesATapOrEdit() {
        for sign in [-1.0, 1.0] {
            for dx in [0.0, 2, 6, 12, 49] {
                XCTAssertEqual(ArrangeGesture(dx: sign * dx, dy: sign * 80), .scroll)
                XCTAssertEqual(ArrangeGesture(dx: sign * dx, dy: -sign * 80), .scroll)
            }
            XCTAssertEqual(ArrangeGesture(dx: sign * 5.9, dy: -6), .tap)
            XCTAssertEqual(ArrangeGesture(dx: sign * 6, dy: 2), .horizontal)
            XCTAssertEqual(ArrangeGesture(dx: sign * 100, dy: -70), .horizontal)
        }
        XCTAssertEqual(ArrangeGesture(dx: .nan, dy: 1), .scroll)
        XCTAssertEqual(ArrangeGesture(dx: 4, dy: .infinity), .scroll)
    }

    @MainActor func testPinchVetoSurvivesBothLiftsAndRecognizerReset() async {
        let touches = ArrangeContacts()
        touches.began(1)
        XCTAssertFalse(touches.blocksEdits)
        touches.began(1)
        XCTAssertTrue(touches.blocksEdits)
        touches.ended(1)
        XCTAssertTrue(touches.blocksEdits)
        touches.ended(1)
        touches.resetContacts()
        XCTAssertTrue(touches.blocksEdits)
        touches.began(1)
        XCTAssertFalse(touches.blocksEdits)
        touches.ended(1)
        XCTAssertFalse(touches.blocksEdits)
    }

    @MainActor func testSimultaneousTouchesAndSystemCancellationVetoTheEdit() async {
        let touches = ArrangeContacts()
        touches.began(2)
        touches.ended(2)
        XCTAssertTrue(touches.blocksEdits)
        touches.began(1)
        touches.ended(1, cancelled: true)
        XCTAssertTrue(touches.blocksEdits)
    }

    @MainActor func testExplicitClipActionsAfterPinchOrCancellationKeepTheLateDragBlocked() async {
        for cancelled in [false, true] {
            let contacts = ArrangeContacts()
            contacts.began(1)
            XCTAssertFalse(contacts.canAppendClip(editable: true, accessibilityAction: true))
            if !cancelled {
                contacts.began(1)
                XCTAssertFalse(contacts.canAppendClip(editable: true, accessibilityAction: true))
                contacts.ended(1)
                XCTAssertFalse(contacts.canAppendClip(editable: true, accessibilityAction: true))
            }
            contacts.ended(1, cancelled: cancelled)
            contacts.resetContacts()
            XCTAssertTrue(contacts.canAppendClip(editable: true, accessibilityAction: true))
            XCTAssertTrue(contacts.blocksEdits)
            XCTAssertFalse(contacts.canAppendClip(editable: true, accessibilityAction: false))
            for action in [true, false] {
                XCTAssertFalse(contacts.canAppendClip(editable: false, accessibilityAction: action))
            }
            contacts.began(1)
            XCTAssertTrue(contacts.canAppendClip(editable: true, accessibilityAction: false))
            contacts.ended(1)
        }
    }
}
