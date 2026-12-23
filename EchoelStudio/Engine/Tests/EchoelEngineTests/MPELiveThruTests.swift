import Synchronization
import XCTest
@testable import EchoelEngine

final class MPELiveThruTests: XCTestCase {
    private typealias Note = MPEZone.Message

    func testTwoEqualKeysReachTheChosenPortWithIndependentPressureBendSlideAndRelease() {
        let received = Mutex<[Note]>([])
        let route = MPELiveThru()
        let port: UInt64 = 0x10000000001, other: UInt64 = 0x20000000001
        route.receive(source: port, status: 0x91, 60, 100)
        route.arm(source: port) { messages in received.withLock { $0 += messages } }
        let played = [Note(0x91, 60, 101), Note(0x92, 60, 73), Note(0xe1, 35, 77), Note(0xe2, 9, 40),
                      Note(0xd1, 34), Note(0xd2, 85), Note(0xb1, 74, 19), Note(0xb2, 74, 102),
                      Note(0x81, 60, 22), Note(0xd2, 51), Note(0x82, 60, 13)]
        for note in played {
            route.receive(source: other, status: note.status, note.data1, note.data2)
            route.receive(source: port, status: note.status, note.data1, note.data2)
        }
        route.receive(source: port, status: 0xf8, 0, 0)
        route.receive(source: port, status: 0x90, 60, 127)
        XCTAssertEqual(received.withLock { $0 }, played)
        route.disarm()
        XCTAssertNil(route.source)
        let afterStop = received.withLock { $0 }
        route.receive(source: port, status: 0x91, 60, 127)
        XCTAssertEqual(received.withLock { $0 }, afterStop)
    }

    func testChangingOrStoppingAConnectionReleasesOnlyItsHeldMemberAndPedal() {
        let first = Mutex<[Note]>([]), second = Mutex<[Note]>([])
        let route = MPELiveThru()
        route.arm(source: 1) { messages in first.withLock { $0 += messages } }
        route.receive(source: 1, status: 0x91, 60, 100)
        route.receive(source: 1, status: 0x92, 60, 100)
        route.receive(source: 1, status: 0xb0, 64, 127)
        route.receive(source: 1, status: 0x91, 60, 0)
        route.arm(source: 2) { messages in second.withLock { $0 += messages } }
        let cleanup = first.withLock { Array($0.dropFirst(4)) }
        XCTAssertTrue(cleanup.contains(Note(0x82, 60, 0)))
        XCTAssertFalse(cleanup.contains(Note(0x81, 60, 0)))
        XCTAssertTrue(cleanup.contains(Note(0xb0, 64, 0)))
        XCTAssertTrue(cleanup.contains(Note(0xb2, 120, 0)))
        route.receive(source: 1, status: 0x93, 60, 100)
        XCTAssertTrue(second.withLock { $0.isEmpty })
        route.receive(source: 2, status: 0x93, 61, 100)
        route.disarm()
        XCTAssertTrue(second.withLock { $0.contains(Note(0x83, 61, 0)) })
    }

    func testAnUnpluggedReceiverRetainsItsCleanupAndRemainsDisarmed() {
        let received = Mutex<[Note]>([])
        let route = MPELiveThru()
        route.arm(source: 1) { batch in received.withLock { $0 += batch } }
        route.receive(source: 1, status: 0x9f, 33, 99)
        let pending = route.disarm(deliver: false)
        XCTAssertEqual(received.withLock { $0 }, [Note(0x9f, 33, 99)])
        XCTAssertEqual(pending.first, Note(0x8f, 33, 0))
        XCTAssertTrue(pending.contains(Note(0xbf, 120, 0)))
        XCTAssertTrue(route.disarm().isEmpty)
        route.receive(source: 1, status: 0x9f, 33, 99)
        XCTAssertEqual(received.withLock { $0.count }, 1)
    }
}

extension MPELiveThruTests {
    func testLiveAndDeferredCleanupLiftSostenutoAndHoldTwoOnlyOnUsedChannels() {
        for deliver in [true, false] {
            let route = MPELiveThru()
            let received = Mutex<[Note]>([])
            route.arm(source: 1) { messages in received.withLock { $0 += messages } }
            route.receive(source: 1, status: 0xb0, 66, 127)
            route.receive(source: 1, status: 0xbf, 69, 127)
            route.receive(source: 2, status: 0xb1, 69, 127)
            let cleanup = route.disarm(deliver: deliver)
            XCTAssertEqual(Set(cleanup.map(\.channel)), [0, 15])
            for status: UInt8 in [0xb0, 0xbf] {
                for pedal: UInt8 in [64, 66, 69] {
                    XCTAssertEqual(cleanup.filter { $0 == Note(status, pedal, 0) }.count, 1)
                }
            }
            XCTAssertEqual(received.withLock { Array($0.dropFirst(2)) }, deliver ? cleanup : [])
            XCTAssertTrue(route.disarm().isEmpty)
        }
    }
}
