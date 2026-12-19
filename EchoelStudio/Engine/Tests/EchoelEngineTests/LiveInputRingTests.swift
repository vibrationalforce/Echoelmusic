import Dispatch
import XCTest
@testable import EchoelEngine

final class LiveInputRingTests: XCTestCase {
    private func append(_ ring: LiveInputRing, first: Int, frames: Int, width: Int) {
        var input = [Float](repeating: 0, count: width * frames)
        for i in 0..<frames {
            for c in 0..<width { input[i * width + c] = Float((first + i) * 100 + c) }
        }
        input.withUnsafeBufferPointer { block in
            guard let p = block.baseAddress else { return XCTFail("Missing fixture") }
            ring.append(frames: frames) { lane in
                guard lane < width else { return nil }
                return .init(first: p + lane, stride: width, frames: frames)
            }
        }
    }

    private func drain(_ ring: LiveInputRing, frames: Int) -> [Float] {
        var output = [Float](repeating: 0, count: ring.channelCount * frames)
        let n = output.withUnsafeMutableBufferPointer { block in
            block.baseAddress.map { ring.read(into: $0, maxFrames: frames) } ?? 0
        }
        return Array(output.prefix(n * ring.channelCount))
    }

    func testInvalidReservationAndDuplicateOrMissingRoutesAreRejected() {
        for channels in [[], [-1], [64], [0, 0], Array(0...32)] {
            XCTAssertNil(LiveInputRing(channels: channels, capacityFrames: 8))
        }
        for capacity in [-1, 0, Int.max, 524_289] {
            XCTAssertNil(LiveInputRing(channels: Array(0..<32), capacityFrames: capacity))
        }
    }

    func testHardwareOrderAndInterleavedWrapAtFullWidth() throws {
        let lanes = Array((0..<32).reversed())
        let ring = try XCTUnwrap(LiveInputRing(channels: lanes, capacityFrames: 5))
        append(ring, first: 0, frames: 4, width: 32)
        var actual = drain(ring, frames: 3)
        append(ring, first: 4, frames: 4, width: 32)
        ring.stop()
        XCTAssertFalse(ring.isFinished)
        actual += drain(ring, frames: 8)
        XCTAssertEqual(actual, (0..<8).flatMap { i in lanes.map { Float(i * 100 + $0) } })
        XCTAssertTrue(ring.isFinished)
        XCTAssertEqual(ring.totalFrames, 8)
        XCTAssertNil(ring.fault)
    }

    func testPlanarMixAndFirstHardwareInputRemainAligned() throws {
        let ring = try XCTUnwrap(LiveInputRing(channels: [14, 15, 0], capacityFrames: 3))
        [Float(1), 2, 3, 10, 20, 30, -1, -2, -3].withUnsafeBufferPointer { data in
            guard let p = data.baseAddress else { return XCTFail("Missing fixture") }
            ring.append(frames: 3) { lane in
                let offset = lane == 14 ? 0 : (lane == 15 ? 3 : 6)
                return .init(first: p + offset, stride: 1, frames: 3)
            }
        }
        XCTAssertEqual(drain(ring, frames: 3), [1, 10, -1, 2, 20, -2, 3, 30, -3])
        XCTAssertFalse(ring.isFinished)
        ring.stop()
        XCTAssertTrue(ring.isFinished)
    }

    func testFaultDiscardsEntireUnpublishedBlockAndNeverResumes() throws {
        for mode in 0...5 {
            let ring = try XCTUnwrap(LiveInputRing(channels: [0, 1], capacityFrames: 3))
            append(ring, first: 0, frames: 1, width: 2)
            [Float(1), 2, 3, .nan].withUnsafeBufferPointer { block in
                guard let p = block.baseAddress else { return XCTFail("Missing fixture") }
                ring.append(frames: mode == 0 ? 3 : 2) { c in
                    if c == 0 { return .init(first: p, stride: 2, frames: 2) }
                    switch mode {
                    case 1: return nil
                    case 2: return .init(first: p, stride: 1, frames: 1)
                    case 3: return .init(first: p, stride: 0, frames: 2)
                    case 4: return .init(first: p, stride: Int.max, frames: 2)
                    default: return .init(first: p + 1, stride: 2, frames: 2)
                    }
                }
            }
            append(ring, first: 10, frames: 1, width: 2)
            let expected: LiveInputRing.Fault = mode == 0 ? .overflow : (mode == 5 ? .nonFinite : .invalidInput)
            XCTAssertEqual(ring.fault, expected)
            XCTAssertEqual(ring.totalFrames, 1)
            XCTAssertTrue(ring.isStopped)
            XCTAssertEqual(drain(ring, frames: 3), [0, 1])
            XCTAssertTrue(ring.isFinished)
        }
    }

    @MainActor
    func testForwardGapOrClockResetStopsEveryTrackEvenAcrossAnUntimestampedBlock() async throws {
        for next: Int64 in [9, 10, 11, 12, 14] {
            let tap = LiveInputTap()
            let ring = try XCTUnwrap(LiveInputRing(channels: [0, 3], capacityFrames: 8))
            XCTAssertTrue(tap.start(ring))
            [Float(1), 2, 3, 4].withUnsafeBufferPointer { block in
                guard let p = block.baseAddress else { return XCTFail("Missing fixture") }
                for time: Int64? in [10, nil, next, next + 1] {
                    tap.append(frames: 1, sampleTime: time) { lane in
                        .init(first: p + lane, stride: 4, frames: 1)
                    }
                }
            }
            tap.stop()
            if next == 12 {
                XCTAssertNil(ring.fault)
                XCTAssertEqual(ring.totalFrames, 4)
            } else {
                XCTAssertEqual(ring.fault, .discontinuity)
                XCTAssertEqual(drain(ring, frames: 4), [1, 4, 1, 4])
                XCTAssertTrue(ring.isFinished)
            }
        }
    }

    @MainActor
    func testTapStopDuringBorrowPreservesFinalBlockAndRejectsEarlyReplacement() async throws {
        let tap = LiveInputTap()
        let old = try XCTUnwrap(LiveInputRing(channels: [0], capacityFrames: 1))
        let next = try XCTUnwrap(LiveInputRing(channels: [0], capacityFrames: 1))
        tap.append(frames: 1) { _ in XCTFail("Inactive tap resolved an input"); return nil }
        XCTAssertTrue(tap.start(old))
        XCTAssertFalse(tap.start(next))
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            defer { done.signal() }
            [Float(0.5)].withUnsafeBufferPointer { block in
                guard let p = block.baseAddress else { return }
                tap.append(frames: 1) { _ in
                    entered.signal()
                    guard release.wait(timeout: .now() + 5) == .success else { return nil }
                    return .init(first: p, stride: 1, frames: 1)
                }
            }
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        tap.stop()
        tap.stop()
        XCTAssertFalse(old.isFinished)
        XCTAssertFalse(tap.start(next))
        release.signal()
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(drain(old, frames: 1), [0.5])
        XCTAssertTrue(old.isFinished)
        XCTAssertTrue(tap.start(next))
        tap.stop()
        XCTAssertTrue(next.isFinished)
        XCTAssertFalse(tap.start(old))
    }
}
