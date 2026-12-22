import XCTest
@testable import EchoelCore

final class ADMObjectOutputTests: XCTestCase {
    private let a = ADMObject.track(index: 1, pan: -1, level: 0.5)
    private let b = ADMObject.track(index: 2, pan: 1, level: 1)
    private let mute = OSCMessage("/adm/obj/1/gain", [0])
    private var output = ADMObjectOutput()

    private func tick(_ objects: [ADMObject], capacity: Int = 64, restate: Bool = false) -> [OSCMessage] {
        var accepted: [OSCMessage] = []
        output.update(objects, restate: restate) { message in
            guard accepted.count < capacity else { return false }
            accepted.append(message)
            return true
        }
        return accepted
    }

    func testRemovedTrackRetriesMuteUntilAdmittedEvenWithAnEmptySong() {
        XCTAssertEqual(tick([a]), a.messages)
        XCTAssertEqual(tick([], capacity: 0), [])
        XCTAssertEqual(tick([], capacity: 0), [])
        XCTAssertEqual(tick([]), [mute])
        XCTAssertEqual(tick([], restate: true), [])
    }

    func testRetireBeforeReplacementsCanFillTheQueue() {
        XCTAssertEqual(tick([a]), a.messages)
        XCTAssertEqual(tick([b], capacity: 1), [mute])
        XCTAssertEqual(tick([b]), b.messages)
        XCTAssertEqual(tick([b]), [])
    }

    func testReturningIndexCancelsAnUnsentMute() {
        XCTAssertEqual(tick([a]), a.messages)
        XCTAssertEqual(tick([], capacity: 0), [])
        let replacement = ADMObject.track(index: 1, pan: 0.25, level: 0.75)
        XCTAssertEqual(tick([replacement]), replacement.messages)
        XCTAssertEqual(tick([replacement]), [])
    }

    func testPartialBatchSendsOnlyMissingGainWithTheNewestValue() {
        XCTAssertEqual(tick([a], capacity: 1), [a.positionMessage])
        let louder = ADMObject.track(index: 1, pan: -1, level: 1)
        XCTAssertEqual(tick([louder]), [louder.gainMessage])
        XCTAssertEqual(tick([louder]), [])
    }

    func testRejectedPositionIsRecomputedFromTheCurrentSong() {
        XCTAssertEqual(tick([a]), a.messages)
        let old = ADMObject.track(index: 1, pan: 0.5, level: 0.5)
        let latest = ADMObject.track(index: 1, pan: 0, level: 0.5)
        XCTAssertEqual(tick([old], capacity: 0), [])
        XCTAssertEqual(tick([latest]), [latest.positionMessage])
        XCTAssertEqual(tick([latest]), [])
    }

    func testInterruptedRestatementRetriesUnchangedLeaves() {
        XCTAssertEqual(tick([a, b]), a.messages + b.messages)
        XCTAssertEqual(tick([a, b], capacity: 1, restate: true), [a.positionMessage])
        XCTAssertEqual(tick([a, b]), [a.gainMessage] + b.messages)
        XCTAssertEqual(tick([a, b]), [])
    }

    func testThirtyTwoTrackChangeFitsAcrossTwoTicksWithoutLosingAMute() {
        let old = (1...32).map { ADMObject.track(index: $0, pan: -1, level: 1) }
        let next = (33...64).map { ADMObject.track(index: $0, pan: 1, level: 1) }
        XCTAssertEqual(tick(old), old.flatMap(\.messages))
        let silences = old.map { OSCMessage("/adm/obj/\($0.index)/gain", [0]) }
        XCTAssertEqual(tick(next), silences + next.prefix(16).flatMap(\.messages))
        XCTAssertEqual(tick(next), next.suffix(16).flatMap(\.messages))
        XCTAssertEqual(tick(next), [])
    }

    func testUnchangedPositionIsRetriedAfterRefusalUntilItWasAdmitted() {
        XCTAssertEqual(tick([a]), a.messages)
        let moved = ADMObject.track(index: 1, pan: 0.25, level: 0.5)
        XCTAssertEqual(tick([moved], capacity: 0), [])
        XCTAssertEqual(tick([moved]), [moved.positionMessage])
        XCTAssertEqual(tick([moved]), [])
    }

    func testRejectedRestatementDoesNotForgetAPendingRemoval() {
        XCTAssertEqual(tick([a, b]), a.messages + b.messages)
        XCTAssertEqual(tick([b], capacity: 0, restate: true), [])
        XCTAssertEqual(tick([b]), [mute] + b.messages)
    }

    func testNewReceiverDoesNotInheritThePreviousReceiversMutes() {
        XCTAssertEqual(tick([a]), a.messages)
        XCTAssertEqual(tick([], capacity: 0), [])
        output = ADMObjectOutput()
        XCTAssertEqual(tick([b]), b.messages)
    }
}
