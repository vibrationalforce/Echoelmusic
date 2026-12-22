import EchoelEngine
import XCTest

final class ClockDeliveryTests: XCTestCase {
    private struct Packet: Equatable {
        let endpoint: UInt32
        let word: UInt32
        let time: UInt64

        init(_ endpoint: UInt32, _ word: UInt32, _ time: UInt64) {
            self.endpoint = endpoint
            self.word = word
            self.time = time
        }
    }

    private final class Sink {
        var packets: [Packet] = []
        var failing: UInt32?
        func send(_ endpoint: UInt32, _ word: UInt32, _ time: UInt64) -> Bool {
            guard endpoint != failing else { return false }
            packets.append(Packet(endpoint, word, time))
            return true
        }
    }

    func testDeselectOneThenLastSendsOneStopEachAndLeavesRemainingDevicePlaying() {
        var route = ClockDelivery()
        let sink = Sink()
        route.select([4, 8], now: 1, send: sink.send)
        route.deliver(word: 0x10FA0000, at: 20, now: 2, send: sink.send)
        route.deliver(word: 0x10F80000, at: 40, now: 3, send: sink.send)
        sink.packets.removeAll()
        route.select([8], now: 4, send: sink.send)
        route.select([8], now: 5, send: sink.send)
        route.deliver(word: 0x10F80000, at: 55, now: 6, send: sink.send)
        route.select([], now: 60, send: sink.send)
        route.select([], now: 70, send: sink.send)
        XCTAssertEqual(sink.packets, [Packet(4, 0x10FC0000, 40), Packet(8, 0x10F80000, 55),
                                      Packet(8, 0x10FC0000, 0)])
    }

    func testFailedStartOrUnownedClockDoesNotStopSomeoneElsesTransport() {
        var route = ClockDelivery()
        let sink = Sink()
        sink.failing = 4
        route.select([4, 8], now: 0, send: sink.send)
        route.deliver(word: 0x10FB0000, at: 5, now: 1, send: sink.send)
        sink.failing = nil
        route.deliver(word: 0x10F80000, at: 6, now: 2, send: sink.send)
        sink.packets.removeAll()
        route.endStream(now: 9, send: sink.send)
        route.endStream(now: 10, send: sink.send)
        route.select([], now: 11, send: sink.send)
        XCTAssertEqual(sink.packets, [Packet(8, 0x10FC0000, 0)])
    }

    func testLatencyDecreaseAndImmediateReselectionCannotReversePacketTimes() {
        var route = ClockDelivery()
        let sink = Sink()
        route.select([4], now: 1, send: sink.send)
        route.deliver(word: 0x10FA0000, at: 200, now: 2, send: sink.send)
        route.deliver(word: 0x10FC0000, at: 20, now: 3, send: sink.send)
        route.select([], now: 4, send: sink.send)
        route.select([4], now: 5, send: sink.send)
        route.deliver(word: 0x10F20F00, at: 0, now: 6, send: sink.send)
        route.deliver(word: 0x10FB0000, at: 0, now: 7, send: sink.send)
        route.endStream(now: 8, send: sink.send)
        XCTAssertEqual(sink.packets.map(\.time), [200, 200, 200, 200, 200])
        XCTAssertEqual(sink.packets.map(\.word), [0x10FA0000, 0x10FC0000, 0x10F20F00, 0x10FB0000, 0x10FC0000])
    }

    func testRejectedStopIsRetriedOnlyForThatOutputBeforeRestart() {
        var route = ClockDelivery()
        let sink = Sink()
        route.select([4, 8], now: 1, send: sink.send)
        route.deliver(word: 0x10FA0000, at: 40, now: 2, send: sink.send)
        sink.packets.removeAll()
        var attempts: [Packet] = []
        route.deliver(word: 0x10FC0000, at: 10, now: 3) { endpoint, word, time in
            attempts.append(Packet(endpoint, word, time))
            guard attempts.count > 1 else { return false }
            return sink.send(endpoint, word, time)
        }
        let first = Packet(4, 0x10FC0000, 40)
        let second = Packet(8, 0x10FC0000, 40)
        XCTAssertEqual(attempts, [first, first, second])
        route.deliver(word: 0x10FB0000, at: 20, now: 4, send: sink.send)
        XCTAssertEqual(sink.packets, [first, second, Packet(4, 0x10FB0000, 40), Packet(8, 0x10FB0000, 40)])
    }

    func testFailedStreamCloseIsBoundedAndKeepsOwnershipOnlyWhileSelected() {
        var route = ClockDelivery()
        let sink = Sink()
        route.select([4, 8], now: 1, send: sink.send)
        route.deliver(word: 0x10FB0000, at: 60, now: 2, send: sink.send)
        sink.packets.removeAll()
        var failures: [Packet] = []
        route.endStream(now: 3) { endpoint, word, time in
            failures.append(Packet(endpoint, word, time))
            return false
        }
        let first = Packet(4, 0x10FC0000, 60)
        let second = Packet(8, 0x10FC0000, 60)
        XCTAssertEqual(failures, [first, first, second, second])
        sink.failing = 4
        route.select([8], now: 4, send: sink.send)
        sink.failing = nil
        route.select([4, 8], now: 5, send: sink.send)
        route.endStream(now: 6, send: sink.send)
        route.endStream(now: 7, send: sink.send)
        XCTAssertEqual(sink.packets, [second])
    }
}
