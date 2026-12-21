import EchoelCore
import Foundation
import XCTest

final class FilmSoundExchangeTests: XCTestCase {
    private typealias Exchange = FilmSoundExchange

    func testEarshotFractionalFramesAndStableOrdering() throws {
        let data = Data("""
        {"fps":30,"total":150,"events":[
          {"f":45,"kind":"bell","weight":2},
          {"f":7.5,"kind":"key","id":"intro"},
          {"f":7.5,"kind":"land","pan":0.2}
        ]}
        """.utf8)
        let cues = try Exchange.read(data)
        XCTAssertEqual(cues.map(\.seconds), [0.25, 0.25, 1.5])
        XCTAssertEqual(cues.map(\.kind), [.click, .hit, .chime])
        XCTAssertEqual(cues.map(\.strength), [0.5, 0.5, 0.5])
        let defaultRate = Data(#"{"events":[{"kind":"riser","f":90}]}"#.utf8)
        XCTAssertEqual(try Exchange.read(defaultRate).first?.seconds, 1.5)
    }

    func testRealSFXResolvedTypedAndSuggestedCuesReadOnlyMoments() throws {
        let data = Data("""
        {"video":"untrusted.mov","cues":[
          {"t":0.95,"frame":30,"pick":{"role":"whoosh"},"gain_db":9},
          {"t":2,"role":"sub_drop","file":"../../private.wav","id":142},
          {"t":3,"uisfx":"toggle-on","pack":"studio"}
        ]}
        """.utf8)
        let cues = try Exchange.read(data)
        XCTAssertEqual(cues.map(\.seconds), [0.95, 2, 3])
        XCTAssertEqual(cues.map(\.kind), [.whoosh, .hit, .click])
        let typed = Data(#"[{"t":1,"type":"riser"},{"t":2,"type":"success"}]"#.utf8)
        XCTAssertEqual(try Exchange.read(typed).map(\.kind), [.rise, .chime])
        let exported = try Exchange.realSFX(cues)
        let rendered = String(decoding: exported, as: UTF8.self)
        for field in ["video", "file", "private.wav", "gain_db", "pack"] {
            XCTAssertFalse(rendered.contains(field))
        }
    }

    func testBothFormatsPreserveTimesStrengthsAndAllRoles() throws {
        let cues = FilmSoundKind.allCases.enumerated().map { index, kind in
            FilmPictureCue(seconds: Double(index) * 0.123, kind: kind, strength: 0.25)
        } + [FilmPictureCue(seconds: 3_600, kind: .rise, strength: 1)]
        let fps = 30_000.0 / 1_001.0
        let earshot = try Exchange.earshot(cues, fps: fps)
        let real = try Exchange.realSFX(cues)
        for data in [earshot, real] {
            let decoded = try Exchange.read(data)
            XCTAssertEqual(decoded.map(\.kind), cues.map(\.kind))
            XCTAssertEqual(decoded.map(\.strength), cues.map(\.strength))
            for (original, copy) in zip(cues, decoded) {
                XCTAssertEqual(original.seconds, copy.seconds, accuracy: 1e-10)
            }
        }
        let first = try XCTUnwrap(JSONSerialization.jsonObject(with: earshot) as? [String: Any])
        let events = try XCTUnwrap(first["events"] as? [[String: Any]])
        XCTAssertEqual(events.last?["kind"] as? String, "riser")
        XCTAssertEqual(first["total"] as? Double, ceil(3_602 * fps))
        let second = try XCTUnwrap(JSONSerialization.jsonObject(with: real) as? [String: Any])
        let marks = try XCTUnwrap(second["cues"] as? [[String: Any]])
        XCTAssertEqual((marks.last?["pick"] as? [String: String])?["role"], "riser")
        XCTAssertEqual(second["duration"] as? Double, 3_602)
    }

    func testRefusesWholeInvalidSheetBeforePreview() throws {
        for bad in [
            "[]", "{}", #"{"events":[],"cues":[]}"#,
            #"{"fps":0,"events":[{"f":1,"kind":"hit"}]}"#,
            #"{"events":[{"f":1,"t":1,"kind":"hit"}]}"#,
            #"[{"t":false,"role":"hit"}]"#,
            #"[{"t":3600.01,"role":"hit"}]"#,
            #"[{"t":0,"role":"click"},{"t":1,"role":"unknown"}]"#,
            #"[{"t":1,"role":"click","echoel_strength":-0.1}]"#,
            #"[{"t":0,"file":"sample.wav"}]"#
        ] {
            XCTAssertThrowsError(try Exchange.read(Data(bad.utf8)))
        }
        let mark = #"{"t":0,"role":"hit"}"#
        let many = "[" + Array(repeating: mark, count: 25).joined(separator: ",") + "]"
        XCTAssertThrowsError(try Exchange.read(Data(many.utf8)))
        var oversized = Data("[\(mark)]".utf8)
        oversized.append(Data(repeating: 32, count: 65_537 - oversized.count))
        XCTAssertThrowsError(try Exchange.read(oversized))
        let cue = FilmPictureCue(seconds: 1, kind: .click, strength: 0.4)
        XCTAssertThrowsError(try Exchange.realSFX(Array(repeating: cue, count: 25)))
        XCTAssertThrowsError(try Exchange.earshot([cue], fps: .infinity))
        XCTAssertThrowsError(try Exchange.realSFX([.init(seconds: .nan, kind: .click, strength: 1)]))
        XCTAssertThrowsError(try Exchange.realSFX([.init(seconds: 1, kind: .hit, strength: 1.1)]))
    }
}
