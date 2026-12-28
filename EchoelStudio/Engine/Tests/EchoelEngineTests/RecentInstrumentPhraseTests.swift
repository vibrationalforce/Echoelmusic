import Dispatch
import EchoelCore
@testable import EchoelEngine
import XCTest

final class RecentInstrumentPhraseTests: XCTestCase {
    @MainActor
    func testOptInSourceMatchAndFreezeAcknowledgement() async throws {
        let source = TrackID()
        let phrase = try XCTUnwrap(RecentInstrumentPhrase(source: source, sampleRate: 8_000, seconds: 0.001))
        feed(phrase, track: source, [99])                             // Before opt-in.
        XCTAssertNil(phrase.takeFrozen())
        XCTAssertFalse(phrase.requestFreeze())
        XCTAssertTrue(phrase.arm())
        XCTAssertFalse(phrase.arm())
        feed(phrase, track: TrackID(), [98])                         // Wrong lane.
        feed(phrase, track: source, [1, 2, 3])
        XCTAssertTrue(phrase.requestFreeze())
        XCTAssertEqual(phrase.status, .freezePending)
        feed(phrase, track: source, [97])                            // Not after Keep.
        XCTAssertNil(phrase.takeFrozen())
        phrase.acknowledgeBoundary()                                 // No lane data needed to ack.
        XCTAssertEqual(phrase.status, .frozen)

        let audio = try XCTUnwrap(phrase.takeFrozen())
        XCTAssertEqual(audio.left, [1, 2, 3])
        XCTAssertEqual(audio.right, [-1, -2, -3])
        XCTAssertEqual(audio.sampleRate, 8_000)
        XCTAssertEqual(phrase.status, .finished)
        XCTAssertFalse(phrase.arm())
        XCTAssertNil(phrase.takeFrozen())
    }

    @MainActor
    func testWrappedStereoHistoryStaysOrderedAndDoesNotPad() async throws {
        let source = TrackID()
        let phrase = try XCTUnwrap(RecentInstrumentPhrase(source: source, sampleRate: 8_000, seconds: 0.001))
        XCTAssertEqual(phrase.capacity, 8)
        XCTAssertTrue(phrase.arm())
        feed(phrase, track: source, [1, 2, 3, 4, 5, 6])
        feed(phrase, track: source, [7, 8, 9, 10, 11])
        feed(phrase, track: source, [12, 13])
        XCTAssertTrue(phrase.requestFreeze())
        phrase.acknowledgeBoundary()
        let audio = try XCTUnwrap(phrase.takeFrozen())
        XCTAssertEqual(audio.left, (6...13).map(Float.init))
        XCTAssertEqual(audio.right, (6...13).map { -Float($0) })
    }

    @MainActor
    func testAValidBlockLargerThanTheRingKeepsOnlyItsTail() async throws {
        let source = TrackID()
        let phrase = try XCTUnwrap(RecentInstrumentPhrase(source: source, sampleRate: 8_000, seconds: 0.001))
        XCTAssertTrue(phrase.arm())
        feed(phrase, track: source, [99, 98, 97])
        feed(phrase, track: source, (1...11).map(Float.init))
        feed(phrase, track: source, [12])
        XCTAssertTrue(phrase.requestFreeze())
        phrase.acknowledgeBoundary()
        XCTAssertEqual(phrase.takeFrozen()?.left, (5...12).map(Float.init))
    }

    @MainActor
    func testDiscardWinsBeforeAndAfterFreeze() async throws {
        let source = TrackID()
        for acknowledgeBeforeDiscard in [false, true] {
            let phrase = try XCTUnwrap(RecentInstrumentPhrase(source: source, sampleRate: 8_000, seconds: 0.001))
            XCTAssertTrue(phrase.arm())
            feed(phrase, track: source, [1, 2])
            XCTAssertTrue(phrase.requestFreeze())
            if acknowledgeBeforeDiscard { phrase.acknowledgeBoundary() }
            phrase.discard()
            XCTAssertNil(phrase.takeFrozen())
            phrase.acknowledgeBoundary()
            phrase.finishDiscard()
            XCTAssertEqual(phrase.status, .finished)
            XCTAssertFalse(phrase.arm())
            XCTAssertNil(phrase.takeFrozen())
        }
    }

    @MainActor
    func testInvalidBudgetsAndEmptyWindowFailClosed() async throws {
        let source = TrackID()
        for rate in [-1, .nan, .infinity, 7_999, 192_001] {
            XCTAssertNil(RecentInstrumentPhrase(source: source, sampleRate: rate))
        }
        for seconds in [0, -1, .nan, .infinity, 8.001, 0.00000000001] {
            XCTAssertNil(RecentInstrumentPhrase(source: source, sampleRate: 48_000, seconds: seconds))
        }
        let phrase = try XCTUnwrap(RecentInstrumentPhrase(source: source, sampleRate: 8_000, seconds: 0.001))
        XCTAssertTrue(phrase.arm())
        feed(phrase, track: source, Array(repeating: 1, count: RecentInstrumentPhrase.maximumBlockFrames + 1))
        XCTAssertTrue(phrase.requestFreeze())
        phrase.acknowledgeBoundary()
        XCTAssertNil(phrase.takeFrozen())
        XCTAssertEqual(phrase.status, .finished)
    }

    @MainActor
    func testRenderThreadAcknowledgesAFreezeWithoutExposingALiveBuffer() async throws {
        let source = TrackID()
        let phrase = try XCTUnwrap(RecentInstrumentPhrase(source: source, sampleRate: 8_000, seconds: 0.001))
        XCTAssertTrue(phrase.arm())
        let render = DispatchQueue(label: "test.recent-instrument-phrase")
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            render.async {
                writePhrase(phrase, track: source, [1, 2, 3, 4])
                done.resume()
            }
        }
        XCTAssertTrue(phrase.requestFreeze())
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            render.async {
                phrase.acknowledgeBoundary()
                writePhrase(phrase, track: source, [5])             // Producer cannot write frozen memory.
                done.resume()
            }
        }
        XCTAssertEqual(phrase.takeFrozen()?.left, [1, 2, 3, 4])
    }

    private func feed(_ phrase: RecentInstrumentPhrase, track: TrackID, _ samples: [Float]) {
        writePhrase(phrase, track: track, samples)
    }
}

private func writePhrase(_ phrase: RecentInstrumentPhrase, track: TrackID, _ samples: [Float]) {
    let negative = samples.map { -$0 }
    samples.withUnsafeBufferPointer { left in
        negative.withUnsafeBufferPointer { right in
        guard let l = left.baseAddress, let r = right.baseAddress else { return }
        phrase.append(source: track, left: l, right: r, frames: samples.count)
        }
    }
}
