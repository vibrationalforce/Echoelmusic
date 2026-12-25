import XCTest
@testable import EchoelCore

final class StudioHLSTests: XCTestCase {
    private let header = "#EXTM3U\n#EXT-X-TARGETDURATION:6\n"
    private let part = "#EXTINF:5.25,\nchunk.m4s\n"
    private let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=200,CODECS=\"a,b\"\nlow.m3u8\n"

    private func sample(_ first: Int, count: Int = 2, ended: Bool = false) throws -> StudioHLS {
        try StudioHLS.parse(header + "#EXT-X-MEDIA-SEQUENCE:\(first)\n"
            + String(repeating: part, count: count) + (ended ? "#EXT-X-ENDLIST" : ""))
    }

    func testRealisticMediaHasOnlyAWindowAndNoSignedURLs() throws {
        let input = header + "#EXT-X-VERSION:7\n#EXT-X-KEY:METHOD=AES-128,URI=\"secret.key\"\n"
            + "#EXT-X-MAP:URI=\"init.m4s\"\n#EXTINF:5.1,Title\n#EXT-X-BYTERANGE:17@0\n"
            + "fragment.m4s?token=hidden\n#EXT-X-DISCONTINUITY\n" + part
            + "#EXT-X-PART:DURATION=0.25,URI=\"unfinished.m4s\"\n"
        let snapshot = try StudioHLS.parse(input.replacingOccurrences(of: "\n", with: "\r\n"))
        XCTAssertEqual(snapshot.lastSequence, 1)
        XCTAssertEqual(snapshot.targetDuration, 6)
        XCTAssertEqual(snapshot.variantCount, 0)
        XCTAssertEqual(snapshot.state(since: nil, elapsed: 0), .initial)
        for secret in ["secret.key", "fragment.m4s", "hidden", "init.m4s", "unfinished.m4s"] {
            XCTAssertFalse(String(reflecting: snapshot).contains(secret))
        }
    }

    func testSlidingWindowAndGrowingPlaylist() throws {
        let first = try sample(40)
        XCTAssertEqual(first.lastSequence, 41)
        XCTAssertEqual(try sample(41).state(since: first, elapsed: 15), .progressing)
        XCTAssertEqual(try sample(40, count: 3).state(since: first, elapsed: 15), .progressing)
        XCTAssertEqual(try sample(41, count: 1).state(since: first, elapsed: 15), .stalled)
        XCTAssertEqual(try sample(39, count: 5).state(since: first, elapsed: 15), .reset)
        XCTAssertEqual(try sample(40, count: 1).state(since: first, elapsed: 15), .reset)
    }

    func testStallUsesLongerTargetAndFiniteMonotonicTime() throws {
        let first = try StudioHLS.parse(header + part)
        let second = try StudioHLS.parse("#EXTM3U\n#EXT-X-TARGETDURATION:10\n" + part)
        for delta in [Double.nan, .infinity, -1, 0, 15, 19.999] {
            XCTAssertEqual(second.state(since: first, elapsed: delta), .waiting)
            XCTAssertEqual(first.state(since: second, elapsed: delta), .waiting)
        }
        XCTAssertEqual(first.state(since: second, elapsed: 20), .stalled)
        XCTAssertEqual(second.state(since: first, elapsed: 20), .stalled)
    }

    func testTerminalAndMasterListsAreNotTreatedAsLive() throws {
        let live = try sample(12)
        let vod = try sample(12, ended: true)
        let variants = try StudioHLS.parse(master + "#EXT-X-STREAM-INF:CODECS=\"x,y\",BANDWIDTH=400\nhigh.m3u8")
        XCTAssertEqual(variants.variantCount, 2)
        XCTAssertNil(variants.lastSequence)
        XCTAssertNil(variants.targetDuration)
        XCTAssertEqual(variants.state(since: live, elapsed: 15), .master)
        XCTAssertEqual(vod.state(since: live, elapsed: 15), .ended)
        XCTAssertEqual(vod.state(since: nil, elapsed: 0), .ended)
        XCTAssertEqual(live.state(since: vod, elapsed: 15), .initial)
        XCTAssertEqual(live.state(since: variants, elapsed: 15), .initial)
    }

    func testEarlyEndMarkerAppliesToTheEntirePlaylist() throws {
        let ended = try StudioHLS.parse("#EXTM3U\n#EXT-X-ENDLIST\n#EXT-X-VERSION:7\n"
            + "#EXT-X-TARGETDURATION:6\n#EXT-X-MEDIA-SEQUENCE:800\n" + part + part)
        XCTAssertEqual(ended.lastSequence, 801)
        XCTAssertEqual(ended.state(since: try sample(790), elapsed: 15), .ended)
        XCTAssertThrowsError(try StudioHLS.parse(header + "#EXT-X-ENDLIST\n" + part + "#EXT-X-ENDLIST"))
    }

    func testTargetBoundsVersionAndControlCharacters() throws {
        let input = header + "#EXT-X-VERSION:6\n#EXTINF:6.49,\nframe.m4s\n"
        XCTAssertEqual(try StudioHLS.parse(input).lastSequence, 0)
        XCTAssertThrowsError(try StudioHLS.parse(input + "#EXTINF:6.51,\nnext.m4s\n"))
        for line in ["#EXT-X-VERSION:6", "#EXT-X-VERSION:7", "#EXT-X-VERSION :2", "#EXT-X-SKIP :2", "#\u{85}", "#\u{feff}"] {
            XCTAssertThrowsError(try StudioHLS.parse(input + line))
        }
    }

    func testMissingSegmentsCannotCountAsProgress() throws {
        for marker in ["#EXT-X-GAP", "#EXT-X-GAP:1", "#EXT-X-GAP "] {
            let input = header + "#EXT-X-MEDIA-SEQUENCE:1\n" + part + marker + "\n" + part
            XCTAssertThrowsError(try StudioHLS.parse(input))
        }
        XCTAssertEqual(try sample(1).lastSequence, 2)
    }

    func testIntegerBoundariesNeverWrap() throws {
        XCTAssertEqual(try sample(Int.max, count: 1).lastSequence, Int.max)
        XCTAssertThrowsError(try sample(Int.max))
        for value in ["-1", "+1", "", "2.0", "5a", "١", "18446744073709551616"] {
            XCTAssertThrowsError(try StudioHLS.parse(header + "#EXT-X-MEDIA-SEQUENCE:\(value)\n" + part))
        }
        let maxTarget = try StudioHLS.parse("#EXTM3U\n#EXT-X-TARGETDURATION:\(Int.max)\n" + part)
        XCTAssertEqual(maxTarget.state(since: maxTarget, elapsed: 20), .waiting)
    }

    func testRejectsIncompleteAmbiguousAndDeltaLists() {
        let invalid = [
            "", "\n" + header + part, "#EXTM3U\n" + part, header, header + "only.ts",
            header + part + "#EXTINF:1,", header + "#EXTINF:1,\n" + part,
            header + part + "#EXT-X-MEDIA-SEQUENCE:0", header + "#EXT-X-MEDIA-SEQUENCE :0\n" + part,
            header + "#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-MEDIA-SEQUENCE:1\n" + part,
            header + "#EXT-X-TARGETDURATION:6\n" + part, header + "#EXT-X-ENDLIST\n",
            header + part + "#EXT-X-ENDLIST\n#EXT-X-ENDLIST",
            header + "#EXT-X-SKIP:SKIPPED-SEGMENTS=3\n" + part, master + part,
            master + "#EXT-X-ENDLIST", master + "#EXT-X-STREAM-INF:BANDWIDTH=300",
            "#EXTM3U\n#EXT-X-STREAM-INF:CODECS=\"a,BANDWIDTH=5,b\"\nx",
            "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=5,BANDWIDTH=6\nx",
            "#EXTM3U\n#EXT-X-TARGETDURATION:0\n" + part
        ]
        for (index, input) in invalid.enumerated() {
            XCTAssertThrowsError(try StudioHLS.parse(input), "Invalid fixture \(index)")
        }
        for duration in ["", "-1", "nan", "inf", "0", "1.2.3", "3e2", ".4", "1."] {
            XCTAssertThrowsError(try StudioHLS.parse(header + "#EXTINF:\(duration),\nx.ts"))
        }
    }

    func testRejectsExcessiveAndControlCharacterInput() {
        for suffix in ["#bad\u{0}", "#bad\rline", "#" + String(repeating: "x", count: 16_384),
                       String(repeating: "#\n", count: 131_072)] {
            XCTAssertThrowsError(try StudioHLS.parse(header + part + suffix))
        }
    }
}
