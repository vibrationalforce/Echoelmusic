import Foundation
import XCTest
@testable import EchoelCore

final class StudioReadBoardTests: XCTestCase {
    private static let addresses = ["https://example.org/a.m3u8", "https://example.org/b.m3u8", "https://example.org/c"]

    private static func board(chosen: [Int] = [0, 1, 2]) -> StudioReadBoard {
        var board = StudioReadBoard()
        for (index, address) in addresses.enumerated() { board.setAddress(address, channel: index) }
        for index in chosen { board.setChosen(true, channel: index) }
        return board
    }

    private static func probe(_ source: StudioReadSource, sequence: Int? = 5) async throws -> StudioProbe {
        let read = try await StudioProbe.read([source]) { _ in
            guard let sequence else { throw StudioProbe.Problem.network }
            if source.url.pathExtension != "m3u8" { return .init(mime: "text/plain", data: Data("Programm".utf8)) }
            let body = "#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXT-X-MEDIA-SEQUENCE:\(sequence)\n#EXTINF:4,\na.ts\n"
            return .init(mime: "audio/mpegurl", data: Data(body.utf8))
        }
        return try XCTUnwrap(read.first)
    }

    func testNothingStartsWithoutAChoice() throws {
        var board = Self.board(chosen: [])
        XCTAssertEqual(board.ready, [])
        XCTAssertNil(board.begin(0, rounds: 1), "an entered address is not yet a choice")
        board.setChosen(true, channel: 1)
        XCTAssertEqual(board.ready, [1])
        XCTAssertNil(board.begin(0, rounds: 1))
        XCTAssertNil(board.begin(1, rounds: 0))
        XCTAssertNil(board.begin(1, rounds: 3))
        XCTAssertNil(board.begin(7, rounds: 1))
        XCTAssertNotNil(board.begin(1, rounds: 1))
        XCTAssertNil(board.begin(1, rounds: 1), "a running channel does not start twice")
    }

    func testEachAddressSaysWhyItCannotBeRead() {
        var board = Self.board()
        XCTAssertNil(board.refusal(2))
        board.setAddress("  ", channel: 0)
        XCTAssertEqual(board.refusal(0), .empty)
        board.setAddress("http://192.168.0.1/", channel: 0)
        XCTAssertEqual(board.refusal(0), .notPublic)
        board.setAddress("https://example.org/" + String(repeating: "a", count: 2048), channel: 0)
        XCTAssertEqual(board.refusal(0), .tooLong)
        board.setChosen(true, channel: 0)
        XCTAssertFalse(board.channels[0].isChosen)
        board.setAddress("https://EXAMPLE.org/b.m3u8", channel: 0)
        XCTAssertNil(board.refusal(0))
        XCTAssertEqual(board.refusal(1), .sameAs(channel: 0))
        XCTAssertEqual(board.ready, [2], "an earlier duplicate takes the later channel out")
        XCTAssertEqual(board.refusal(9), .empty)
    }

    @MainActor func testTheSameAddressBelongsToTheChannelThatReadIt() async throws {
        var board = StudioReadBoard()
        board.setAddress(Self.addresses[0], channel: 1)
        board.setChosen(true, channel: 1)
        let ticket = try XCTUnwrap(board.begin(1, rounds: 1))
        board.setAddress(Self.addresses[0], channel: 0)
        board.setChosen(true, channel: 0)
        XCTAssertEqual(board.refusal(0), .sameAs(channel: 1), "it is being read one row below")
        XCTAssertNil(board.begin(0, rounds: 1), "no second request for the same address")
        XCTAssertNil(board.refusal(1))
        let sample = try await Self.probe(ticket.source)
        XCTAssertTrue(board.record(sample, for: ticket))
        XCTAssertEqual(board.refusal(0), .sameAs(channel: 1))
        XCTAssertNotNil(StudioReadReport(channels: board.samples, device: "fixture", system: "test", build: "0",
                                         includeExtracts: false), "the result can still be saved")
        board.reset(1)
        XCTAssertNil(board.refusal(0), "the address is free again")
    }

    @MainActor func testStoppingResettingAndFailingStayInTheirChannel() async throws {
        var board = Self.board()
        let tickets = board.ready.compactMap { board.begin($0, rounds: 2) }
        XCTAssertEqual(tickets.count, 3)
        for ticket in tickets {
            let sample = try await Self.probe(ticket.source, sequence: ticket.channel == 2 ? nil : 5)
            XCTAssertTrue(board.record(sample, for: ticket))
        }
        XCTAssertEqual(board.channels.map(\.phase), [.pausing, .pausing, .pausing])
        board.stop(0)
        XCTAssertEqual(board.channels[0].samples.count, 1, "the finished round stays")
        XCTAssertEqual(board.running, [1, 2])
        XCTAssertFalse(board.resume(tickets[0]))
        XCTAssertTrue(board.resume(tickets[1]))
        XCTAssertEqual(board.channels[1].phase, .reading(round: 2))
        let moved = try await Self.probe(tickets[1].source, sequence: 6)
        XCTAssertTrue(board.record(moved, for: tickets[1]))
        XCTAssertEqual(board.channels[1].phase, .finished)
        board.reset(2)
        XCTAssertTrue(board.channels[2].isBlank)
        XCTAssertEqual(board.running, [])
        XCTAssertEqual(board.summary, "2 Quellen gelesen · HLS-Fortschritt bei 1 von 1 · 1 HLS ohne Vergleich · 0 Abruffehler · 1 gestoppt")
    }

    @MainActor func testALateAnswerNeverReachesANewerRunOrAnotherAddress() async throws {
        var board = Self.board()
        let old = try XCTUnwrap(board.begin(0, rounds: 1))
        let late = try await Self.probe(old.source)
        board.stop(0)
        XCTAssertFalse(board.record(late, for: old))
        let new = try XCTUnwrap(board.begin(0, rounds: 1))
        XCTAssertFalse(board.record(late, for: old))
        board.abandon(old)
        XCTAssertTrue(board.holds(new), "the old run's end does not stop the new one")
        let other = try await Self.probe(try XCTUnwrap(board.source(1)))
        XCTAssertFalse(board.record(other, for: new))
        board.setAddress("https://example.org/other", channel: 0)
        XCTAssertFalse(board.holds(new))
        XCTAssertFalse(board.record(late, for: new))
        XCTAssertFalse(board.channels[0].isChosen, "the choice was for the old address")
        XCTAssertTrue(board.channels[0].samples.isEmpty)
        board.reset(5)
        board.stop(-1)
        board.setAddress("x", channel: 3)
        XCTAssertEqual(board.channels.count, StudioReadBoard.count)
    }

    @MainActor func testReadingOneAgainKeepsTheOtherResults() async throws {
        var board = Self.board()
        for index in board.ready {
            let ticket = try XCTUnwrap(board.begin(index, rounds: 1))
            let sample = try await Self.probe(ticket.source, sequence: index == 1 ? nil : 8)
            XCTAssertTrue(board.record(sample, for: ticket))
        }
        XCTAssertEqual(board.channels[1].latest?.problem, .network)
        XCTAssertEqual(board.summary, "3 Quellen gelesen · 1 HLS ohne Vergleich · 1 Abruffehler")
        let again = try XCTUnwrap(board.begin(1, rounds: 1))
        XCTAssertEqual(board.samples.map(\.count), [1, 0, 1])
        let recovered = try await Self.probe(again.source, sequence: 9)
        XCTAssertTrue(board.record(recovered, for: again))
        XCTAssertEqual(board.summary, "3 Quellen gelesen · 2 HLS ohne Vergleich · 0 Abruffehler")
    }

    /// A single-variant master answers every request and still proves no movement.
    @MainActor func testSummaryCountsOnlyProvenMovement() async throws {
        var board = Self.board(chosen: [0, 1])
        for index in [0, 1] {
            let ticket = try XCTUnwrap(board.begin(index, rounds: 2))
            let first = try await Self.probe(ticket.source, sequence: 8)
            XCTAssertTrue(board.record(first, for: ticket))
            XCTAssertTrue(board.resume(ticket))
            let second = try await Self.probe(ticket.source, sequence: index == 0 ? 8 : 7)
            XCTAssertTrue(board.record(second, for: ticket))
        }
        XCTAssertTrue(board.summary.contains("HLS-Fortschritt bei 0 von 2"), board.summary)
        XCTAssertEqual(StudioReadBoard().summary, "Noch nichts gelesen.")
        var stopped = Self.board(chosen: [0])
        XCTAssertNotNil(stopped.begin(0, rounds: 2))
        stopped.stop(0)
        XCTAssertEqual(stopped.summary, "Gestoppt. Keine Ergebnisse.")
        XCTAssertEqual(stopped.ready, [0], "a stopped channel can start again")
    }
}
