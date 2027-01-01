import Foundation
import XCTest
@testable import EchoelCore

final class StudioReadReportTests: XCTestCase {
    private static func report(_ samples: [[StudioProbe]], extracts: Bool = false) -> StudioReadReport? {
        StudioReadReport(samples: samples, device: "fixture", system: "test", build: "0", includeExtracts: extracts)
    }

    private static func sample(_ sources: [StudioReadSource], sequence: Int) async throws -> [StudioProbe] {
        try await StudioProbe.read(sources) { source in
            if source.url.pathExtension == "m3u8" {
                let body = """
                #EXTM3U
                #EXT-X-TARGETDURATION:4
                #EXT-X-MEDIA-SEQUENCE:\(sequence)
                #EXTINF:4,
                chunk.ts?signature=neverExport
                """
                return .init(mime: "audio/mpegurl", data: Data(body.utf8))
            }
            let body = """
            <title>FixtureTitle</title><meta name="description" content="FixtureSummary">
            <h1>Preview</h1><a href="/privatePath">Info</a><script>hiddenData</script>
            """
            return .init(mime: "text/html", data: Data(body.utf8))
        }
    }

    @MainActor func testDefaultReceiptOmitsAddressesSegmentsAndPageData() async throws {
        let sources = try XCTUnwrap(StudioReadSource.batch(["https://example.org/a.m3u8", "https://example.org/b"]))
        let first = try await Self.sample(sources, sequence: 10)
        let second = try await Self.sample(sources, sequence: 14)
        let receipt = try XCTUnwrap(Self.report([first, second]))
        XCTAssertEqual(receipt.preset, "manual")
        XCTAssertEqual(receipt.rounds.map { $0.map(\.outcome) }, [["initial", "page"], ["progressing", "page"]])
        XCTAssertEqual(receipt.rounds.last?.map(\.channel), [1, 2])
        XCTAssertEqual(receipt.rounds.last?.first?.sequence, 14)
        XCTAssertNil(receipt.rounds.first?.first?.elapsedMS)
        XCTAssertNotNil(receipt.rounds.last?.first?.elapsedMS)
        let summary = String(decoding: try receipt.json(), as: UTF8.self)
        let separate = try XCTUnwrap(Self.report([first], extracts: true))
        let details = String(decoding: try separate.json(), as: UTF8.self)
        for marker in ["FixtureTitle", "FixtureSummary"] {
            XCTAssertFalse(summary.contains(marker))
            XCTAssertTrue(details.contains(marker))
        }
        XCTAssertEqual(separate.rounds.first?.last?.page?.links, 1)
        for marker in ["example.org", "privatePath", "hiddenData", "chunk.ts", "neverExport"] {
            XCTAssertFalse(summary.contains(marker))
            XCTAssertFalse(details.contains(marker))
        }
    }

    @MainActor func testRoundAlignmentIsStrict() async throws {
        let sources = try XCTUnwrap(StudioReadSource.batch(StudioReadSource.testLists))
        let first = try await Self.sample(sources, sequence: 2)
        let second = try await Self.sample(sources, sequence: 3)
        let single = try XCTUnwrap(first.first)
        XCTAssertEqual(Self.report([first, second])?.preset, "ireplay-ladder")
        XCTAssertNil(Self.report([]))
        XCTAssertNil(Self.report([[]]))
        XCTAssertNil(Self.report([[single, single]]))
        XCTAssertNil(Self.report([first, first]))
        XCTAssertNil(Self.report([first, second, first]))
        XCTAssertNil(Self.report([second, first]))
        XCTAssertNil(Self.report([first, Array(second.reversed())]))
        XCTAssertNil(Self.report([first, Array(second.dropLast())]))
    }

    @MainActor func testAChannelKeepsItsNumberWhenItsNeighbourWasStopped() async throws {
        let sources = try XCTUnwrap(StudioReadSource.batch(StudioReadSource.testLists))
        let first = try await Self.sample(sources, sequence: 2)
        let second = try await Self.sample(sources, sequence: 3)
        let mixed: [[StudioProbe]] = [[], [first[1]], [first[2], second[2]]]
        let receipt = try XCTUnwrap(StudioReadReport(channels: mixed, device: "fixture", system: "test", build: "0",
                                                     includeExtracts: false))
        XCTAssertEqual(receipt.rounds.map { $0.map(\.channel) }, [[2, 3], [3]])
        XCTAssertEqual(receipt.rounds.last?.first?.outcome, "progressing")
        XCTAssertEqual(receipt.preset, "manual")
        let refused: [[[StudioProbe]]] = [[[], []], [[first[0]], [first[0]]], [[first[0], second[1]]],
                                          [[second[0], first[0]]]]
        for wrong in refused {
            XCTAssertNil(StudioReadReport(channels: wrong, device: "fixture", system: "test", build: "0",
                                          includeExtracts: false))
        }
    }

    @MainActor func testOnlyMatchingCurrencyAndPeriodFromDistinctSourcesCompare() async throws {
        let sources = try XCTUnwrap(StudioReadSource.batch(["https://example.org/one", "https://example.org/two"]))
        let pages = try await StudioProbe.read(sources) { source in
            let body = source.url.lastPathComponent == "one"
                ? "EUR 12 / Monat, EUR 10 / Monat, USD 15 / Jahr, $90 / Monat, GBP 20"
                : "EUR 17 / Monat, USD 14 / Monat, $80 / Monat, GBP 25"
            return .init(mime: "text/plain", data: Data(body.utf8))
        }
        let first = try XCTUnwrap(pages.first)
        XCTAssertTrue(StudioProbe.comparisons([first, first]).isEmpty)
        let result = StudioProbe.comparisons(pages)
        XCTAssertEqual(result, ["EUR / Monat · 10 – 17 · Δ 7"])
        XCTAssertEqual(result, StudioProbe.comparisons(Array(pages.reversed())))
    }
}
