import EchoelEngine
import XCTest

final class StudioInputLeaseTests: XCTestCase {
    func testLiveCheckThroughDrainExcludesAllVoiceClaims() throws {
        var input = StudioInputLease()
        let live = try XCTUnwrap(input.acquire(.liveSet))
        for _ in 0..<4 {
            XCTAssertNil(input.acquire(.voice))
            XCTAssertNil(input.acquire(.liveSet))
            XCTAssertFalse(input.release(.voice, id: live))
            XCTAssertTrue(input.holds(.liveSet, id: live))
        }
        XCTAssertTrue(input.release(.liveSet, id: live))
        XCTAssertNotNil(input.acquire(.voice))
    }

    func testStaleSpeechPermissionCannotReleaseANewerVoiceOrLiveRequest() throws {
        var input = StudioInputLease()
        let first = try XCTUnwrap(input.acquire(.voice))
        XCTAssertNil(input.acquire(.liveSet))
        XCTAssertTrue(input.release(.voice, id: first))
        let second = try XCTUnwrap(input.acquire(.voice))
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(input.release(.voice, id: first))
        XCTAssertTrue(input.holds(.voice, id: second))
        XCTAssertTrue(input.release(.voice, id: second))
        let live = try XCTUnwrap(input.acquire(.liveSet))
        XCTAssertFalse(input.release(.voice, id: second))
        XCTAssertTrue(input.holds(.liveSet, id: live))
    }

    func testInterruptedCheckFreesTheLeaseAndRejectsLatePermission() throws {
        for event: LiveInputChange in [.route, .interruption, .servicesUnavailable, .background] {
            for id: String? in [nil, "Xone"] {
                var input = StudioInputLease()
                let stale = try XCTUnwrap(input.acquire(.liveSet))
                guard event.action(checkedID: id, busy: false) == .discardCheck else {
                    return XCTFail("An interrupted USB check must release the input")
                }
                XCTAssertTrue(input.release(.liveSet, id: stale))
                let voice = try XCTUnwrap(input.acquire(.voice))
                XCTAssertFalse(input.holds(.liveSet, id: stale))
                XCTAssertFalse(input.release(.liveSet, id: stale))
                XCTAssertTrue(input.release(.voice, id: voice))
                let fresh = try XCTUnwrap(input.acquire(.liveSet))
                XCTAssertFalse(input.release(.liveSet, id: stale))
                XCTAssertTrue(input.holds(.liveSet, id: fresh))
            }
        }
    }

    func testOwnInputOpenAndSameRouteCategoryChangesKeepTheCheck() {
        XCTAssertEqual(LiveInputChange.rebuild.action(checkedID: nil, busy: false), .keep)
        XCTAssertEqual(LiveInputChange.rebuild.action(checkedID: "Xone", busy: false), .discardCheck)
        XCTAssertEqual(LiveInputChange.category(usbID: nil).action(checkedID: nil, busy: false), .keep)
        for busy in [true, false] {
            let category = LiveInputChange.category(usbID: "Xone")
            XCTAssertEqual(category.action(checkedID: "Xone", busy: busy), .keep)
            for other: String? in [nil, "Replacement"] {
                let changed = LiveInputChange.category(usbID: other)
                XCTAssertEqual(changed.action(checkedID: "Xone", busy: busy), busy ? .stopAndDrain : .discardCheck)
            }
        }
    }

    func testDisruptionDrainsAnActiveSetButBackgroundAloneKeepsRecording() {
        for event: LiveInputChange in [.route, .interruption, .servicesUnavailable, .rebuild] {
            XCTAssertEqual(event.action(checkedID: "Xone", busy: true), .stopAndDrain)
        }
        XCTAssertEqual(LiveInputChange.background.action(checkedID: "Xone", busy: true), .keep)
        XCTAssertTrue(LiveInputChange.rebuild.deferInputClose)
        XCTAssertTrue(LiveInputChange.servicesUnavailable.deferInputClose)
        XCTAssertTrue(LiveInputChange.interruption.deferInputClose)
        XCTAssertFalse(LiveInputChange.route.deferInputClose)
    }

    func testTwoHourBudgetIncludesReserveAndRechecksAtStart() throws {
        let xone = try LiveSetArchive.Layout(rate: 48_000, inputs: [3, 4, 9, 10, 11, 12], stereo: true)
        XCTAssertEqual(xone.twoHourBytes, 8_294_400_000)
        XCTAssertEqual(xone.twoHourMinimum, 12_000_000_000)
        XCTAssertTrue(xone.canStart(free: 12_000_000_000, requireTwoHours: true))
        XCTAssertFalse(xone.canStart(free: 11_999_999_999, requireTwoHours: true))
        XCTAssertTrue(xone.canStart(free: 900_000_000, requireTwoHours: false))
        XCTAssertFalse(xone.canStart(free: nil, requireTwoHours: false))
        XCTAssertFalse(xone.canStart(free: 1, requireTwoHours: false))
        let large = try LiveSetArchive.Layout(rate: 48_000, inputs: Array(1...12) + [15, 16], stereo: false)
        XCTAssertEqual(large.twoHourMinimum, 25_000_000_000)
        let maximum = try LiveSetArchive.Layout(rate: 192_000, inputs: Array(1...32), stereo: true)
        XCTAssertEqual(maximum.twoHourBytes, 176_947_200_000)
        XCTAssertEqual(maximum.twoHourMinimum, 222_000_000_000)
    }
}
