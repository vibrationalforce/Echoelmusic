import XCTest
@testable import EchoelCore

final class ArrangeContactsTests: XCTestCase {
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
}
