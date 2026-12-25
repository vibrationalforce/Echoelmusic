import Foundation
import XCTest
@testable import EchoelCore

/// No external traffic. Only the public reader entry point sees the injected replies.
final class StudioProbeTests: XCTestCase {
    private static func reply(_ text: String, _ mime: String = "text/plain") -> StudioProbe.Reply {
        .init(mime: mime, data: Data(text.utf8))
    }

    private static func window(_ sequence: Int) -> StudioProbe.Reply {
        reply("""
        #EXTM3U
        #EXT-X-TARGETDURATION:6
        #EXT-X-MEDIA-SEQUENCE:\(sequence)
        #EXTINF:5.5,
        segment.ts
        """, "application/vnd.apple.mpegurl")
    }

    func testReadAddressNormalizationAndFieldBoundaries() throws {
        let address = try XCTUnwrap(StudioReadSource(" \nhttps://MEDIA.Example.ORG/Sets/Mix_1-2~.m3u8\t"))
        XCTAssertEqual(address.url.absoluteString, "https://media.example.org/Sets/Mix_1-2~.m3u8")
        let root = try XCTUnwrap(StudioReadSource("https://example.org"))
        XCTAssertEqual(root.url.absoluteString, "https://example.org/")
        XCTAssertEqual(StudioReadSource.batch(["", root.url.absoluteString, "  "]), [root])
        XCTAssertNil(StudioReadSource.batch(["", " \n"]))
        XCTAssertNil(StudioReadSource.batch(["https://EXAMPLE.org", "https://example.org/"]))
        XCTAssertNil(StudioReadSource.batch(["https://example.org/", "http://example.org/"]))
        XCTAssertNil(StudioReadSource.batch((1...4).map { "https://example.org/\($0)" }))
        XCTAssertEqual(StudioReadSource.batch(StudioReadSource.testLists)?.count, 3)
        let full = "https://example.org/" + String(repeating: "x", count: 2048 - "https://example.org/".utf8.count)
        XCTAssertNotNil(StudioReadSource(full))
        XCTAssertNil(StudioReadSource(full + "x"))
    }

    func testRejectsCredentialsNonPublicLiteralsAndAmbiguousPaths() {
        let malformed = [
            "http://example.org", "file:///tmp/foo", "https://localhost/", "https://127.0.0.1/",
            "https://[::1]/", "https://127.1/", "https://host.local/", "https://lan.internal/",
            "https://example.org:443/", "https://example.org./", "https://a..org/", "https://-a.org/",
            "https://user:pass@example.org/", "https://xn--example.org/", "https://example.org/ß",
            "https://example.org/path?key=q", "https://example.org/path#f", "https://example.org/a/../b",
            "https://example.org/./x", "https://example.org//x", "https://example.org/%2f",
            "https://example.org/a\\b", "https://example.org/x y", "https://example.org/a\nb",
            "https://" + String(repeating: "x", count: 64) + ".org/"
        ]
        for value in malformed { XCTAssertNil(StudioReadSource(value), value) }
    }

    @MainActor func testInvalidBatchStopsBeforeFetch() async throws {
        let all = try (1...4).map { try XCTUnwrap(StudioReadSource("https://example.org/\($0)")) }
        let first = try XCTUnwrap(all.first)
        for group in [[], [first, first], all] {
            do {
                _ = try await StudioProbe.read(group) { _ in
                    XCTFail("No source in a rejected batch may start")
                    throw StudioProbe.Problem.http
                }
                XCTFail("Accepted invalid batch")
            } catch StudioProbe.Problem.format { }
        }
    }

    @MainActor func testResultsFollowInputWithParallelFetchAndIsolatedFailures() async throws {
        struct Offline: Error {}
        let sources = try XCTUnwrap(StudioReadSource.batch([
            "https://example.org/one", "https://example.org/two", "https://example.org/three"
        ]))
        // Hold the first reply until the third has started. The watchdog only
        // prevents a future serial implementation from hanging the suite.
        let (ready, signal) = AsyncStream<Bool>.makeStream()
        let watchdog = Task {
            try await Task.sleep(for: .seconds(5))
            signal.yield(false)
        }
        defer { watchdog.cancel(); signal.finish() }
        let result = try await StudioProbe.read(sources) { source in
            switch source.url.lastPathComponent {
            case "one":
                var it = ready.makeAsyncIterator()
                guard await it.next() == true else { throw Offline() }
                return Self.reply("Visible")
            case "two": throw StudioProbe.Problem.http
            default:
                signal.yield(true)
                throw Offline()
            }
        }
        XCTAssertEqual(result.map(\.source), sources)
        XCTAssertEqual(result.map(\.problem), [nil, .http, .network])
        XCTAssertEqual(result.map { $0.page?.text }, ["Visible", nil, nil])
        XCTAssertTrue(result.allSatisfy { $0.latencyMS >= 0 && $0.playlist == nil })
    }

    @MainActor func testTaskCancellationWinsEvenWhenFetchReturnsData() async throws {
        let source = try XCTUnwrap(StudioReadSource("https://example.org/watch"))
        do {
            _ = try await StudioProbe.read([source]) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return Self.reply("Stale")
            }
            XCTFail("Cancelled child must invalidate the round")
        } catch is CancellationError { }
    }

    @MainActor func testCancellationFromOneProviderDiscardsSiblingResults() async throws {
        let sources = try XCTUnwrap(StudioReadSource.batch(["https://example.org/a", "https://example.org/b"]))
        do {
            _ = try await StudioProbe.read(sources) { source in
                if source.url.lastPathComponent == "b" { throw CancellationError() }
                return Self.reply("Successful sibling")
            }
            XCTFail("Partial round should not be published")
        } catch is CancellationError { }
    }

    @MainActor func testSequenceComparisonRequiresTheSameAddressAndUsableWindow() async throws {
        let a = try XCTUnwrap(StudioReadSource("https://example.org/a"))
        let b = try XCTUnwrap(StudioReadSource("https://example.org/b.m3u8"))
        let initial = try await StudioProbe.read([a, b]) { source in Self.window(source == a ? 12 : 40) }
        let next = try await StudioProbe.read([b, a]) { source in Self.window(source == a ? 13 : 39) }
        let oldA = try XCTUnwrap(initial.first), oldB = try XCTUnwrap(initial.last)
        let newA = try XCTUnwrap(next.last), newB = try XCTUnwrap(next.first)
        XCTAssertEqual(newA.state(since: nil), .initial)
        XCTAssertEqual(newA.state(since: oldA), .progressing)
        XCTAssertEqual(newB.state(since: oldB), .reset)
        XCTAssertEqual(newB.state(since: oldA), .initial)
        XCTAssertNil(newB.interval(since: oldA))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(newB.interval(since: oldB)), 0)
        let failed = try await StudioProbe.read([b]) { _ in Self.reply("<p>Offline</p>", "text/html") }
        let failure = try XCTUnwrap(failed.first)
        XCTAssertEqual(failure.problem, .format)
        XCTAssertNil(failure.state(since: oldB))
        XCTAssertNil(failure.page)
        let recovered = try await StudioProbe.read([b]) { _ in Self.window(41) }
        XCTAssertEqual(recovered.first?.state(since: failure), .initial)
    }

    @MainActor func testNavigationRequiresARealLinkAndVisibleTargetContent() async throws {
        let sources = try XCTUnwrap(StudioReadSource.batch([
            "https://example.org/studio/start", "https://example.org/studio/set", "https://example.org/other"
        ]))
        let items = try await StudioProbe.read(sources) { source in
            if source.url.lastPathComponent == "start" {
                return Self.reply("""
                <a href="./set">Open</a><a href="./start">Self</a>
                <script><a href="/other">Injected</a></script>
                """, "TEXT/HTML")
            }
            return Self.reply("""
            <title>New Set</title><meta name="description" content="At the harbour">
            <h1>Friday</h1><script>HiddenPhrase</script>
            """, "text/html")
        }
        XCTAssertEqual(items.count, 3)
        guard items.count == 3 else { return }
        let start = items[0], target = items[1], unlinked = items[2]
        for word in ["new set", "  harbour\n", "Friday"] {
            XCTAssertTrue(start.containsLink(to: target, expecting: word), word)
        }
        for word in ["", " \t", "HiddenPhrase", "Open", "Absent"] {
            XCTAssertFalse(start.containsLink(to: target, expecting: word), word)
        }
        XCTAssertFalse(start.containsLink(to: start, expecting: "Open"))
        XCTAssertFalse(start.containsLink(to: unlinked, expecting: "Friday"))
        XCTAssertFalse(target.containsLink(to: start, expecting: "Open"))
    }

    @MainActor func testRejectsInvalidBytesMimeAndOversizeBeforePageDisplay() async throws {
        let source = try XCTUnwrap(StudioReadSource("https://example.org/preview"))
        let invalid: [StudioProbe.Reply] = [
            .init(mime: "text/plain", data: Data([0xC0, 0x80])), Self.reply("a\u{0}b"), Self.reply("  \n"),
            Self.reply("not JSON", "application/json"), Self.reply("[]", "application/vnd.github+json"),
            Self.reply("binary", "image/png"), Self.reply("#EXTM3U\n"), Self.reply("bad", "audio/mpegurl")
        ]
        for reply in invalid {
            let result = try await StudioProbe.read([source]) { _ in reply }
            let item = try XCTUnwrap(result.first)
            XCTAssertEqual(item.problem, .format)
            XCTAssertNil(item.page)
            XCTAssertNil(item.playlist)
        }
        let oversized = StudioProbe.Reply(mime: "text/plain", data: Data(repeating: 0, count: StudioProbe.limit + 1))
        let refused = try await StudioProbe.read([source]) { _ in oversized }
        XCTAssertEqual(refused.first?.problem, .tooLarge)
        let json = #"{"full_name":"studio/live","license":{"spdx_id":"MIT"}}"#
        let padded = json + String(repeating: " ", count: StudioProbe.limit - json.utf8.count)
        let accepted = try await StudioProbe.read([source]) { _ in Self.reply(padded, "application/vnd.github+json") }
        XCTAssertEqual(accepted.first?.page?.licenses, ["MIT"])
    }

    func testInvalidPasteCannotSilentlyDropOrTruncateAChannel() {
        let good = "https://example.org/a"
        let second = "https://example.org/b"
        let atLimit = second + String(repeating: "a", count: 2048 - second.utf8.count)
        XCTAssertEqual(StudioReadSource.draft(atLimit), atLimit)
        for suffix in ["c", "ß", "\n"] {
            let bad = StudioReadSource.draft(atLimit + suffix)
            XCTAssertFalse(bad.isEmpty)
            XCTAssertNil(StudioReadSource.batch([good, "", bad]))
        }
        XCTAssertEqual(StudioReadSource.slots([" ", good, second]), [1, 2])
        XCTAssertEqual(StudioReadSource.batch([good, "", second])?.count, 2)
    }

    @MainActor func testSummaryRequiresEvidenceOfProgressForEachChannel() async throws {
        let sources = try XCTUnwrap(StudioReadSource.batch(StudioReadSource.testLists))
        let first = try await StudioProbe.read(sources) { _ in Self.window(8) }
        let same = try await StudioProbe.read(sources) { _ in Self.window(8) }
        let next = try await StudioProbe.read(sources) { source in
            if source == sources[1] { throw StudioProbe.Problem.http }
            return Self.window(source == sources[0] ? 9 : 7)
        }
        // A single-variant master still says nothing about segment progress.
        XCTAssertEqual(sources.first?.url.lastPathComponent, "rate_5_28.m3u8")
        let withMaster = try await StudioProbe.read(sources) { source in
            if source != sources[0] { return Self.window(9) }
            let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=7700000\nrate_5_28.m3u8\n"
            return StudioProbe.Reply(mime: "application/vnd.apple.mpegurl", data: Data(master.utf8))
        }
        XCTAssertEqual(withMaster[0].state(since: first[0]), .master)
        XCTAssertTrue(StudioProbe.summary([first, withMaster]).contains("2 von 3"))
        XCTAssertTrue(StudioProbe.summary([first]).contains("ohne Vergleich"))
        XCTAssertTrue(StudioProbe.summary([first, same]).contains("0 von 3"))
        XCTAssertTrue(StudioProbe.summary([first, next]).contains("1 von 3 · 1 Abruffehler"))
        XCTAssertEqual(StudioProbe.summary([first, Array(next.reversed())]), "Kein vollständiger Vergleich.")
    }

    @MainActor func testDisguisedPlaylistNeverAppearsAsReadableText() async throws {
        let source = try XCTUnwrap(StudioReadSource("https://example.org/index"))
        for prefix in [" ", "\r\n", "\u{feff}", " \u{feff}\n", "banner\n", "\u{1b}"] {
            let items = try await StudioProbe.read([source]) { _ in
                Self.reply(prefix + "#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXTINF:1,\nhidden.ts")
            }
            XCTAssertEqual(items.first?.problem, .format)
            XCTAssertNil(items.first?.page)
        }
    }
}
