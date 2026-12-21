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
