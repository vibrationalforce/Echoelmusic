import XCTest
@testable import EchoelEngine

final class PluginLoadFailureTests: XCTestCase {
    func testSameSlotCanRecoverAtPreviousRateAfterAnUnsupportedRoute() {
        let slot = 4
        let synth = "External synth"
        let preset = [UInt8(0x20), 0x41, 0x02]
        let store = [slot: preset]
        var blocked: [Int: PluginLoadFailure<String>] = [:]
        func request(at rate: Double) -> [UInt8]? {
            if blocked[slot]?.blocks(synth, at: rate) == true { return nil }
            blocked[slot] = nil
            return store[slot]
        }

        XCTAssertEqual(request(at: 48_000), preset)
        XCTAssertEqual(request(at: 32_000), preset)
        blocked[slot] = .init(component: synth, formatRate: 32_000)
        XCTAssertNil(request(at: 32_000), "Repeated sync must not retry at the rejected rate")
        XCTAssertEqual(request(at: 48_000), preset, "The same slot must reload with its preset")
        XCTAssertNil(blocked[slot])
    }

    func testInstantiationAndCrashFailuresStayBlockedAcrossRoutes() {
        let fault = PluginLoadFailure(component: "External synth")
        for rate in [48_000.0, 32_000, 44_100, 48_000] {
            XCTAssertTrue(fault.blocks("External synth", at: rate))
            XCTAssertFalse(fault.blocks("Replacement synth", at: rate))
        }
    }

    func testClearingAFailedRateNoticeDoesNotClearAnotherSlotsFailure() {
        var notice = PluginReloadNotice<Int, String>()
        notice.stopped(4, name: "First", component: "a", cause: .rate)
        notice.failed(4, reason: "First cannot play at 32 kHz.")
        notice.refused(5, name: "Second", reason: "Second reached the crash limit.")
        notice.forget(4)
        notice.stopped(4, name: "First", component: "a", cause: .rate)
        notice.loaded(4)
        XCTAssertEqual(notice.text, "Second reached the crash limit.")
    }
}
