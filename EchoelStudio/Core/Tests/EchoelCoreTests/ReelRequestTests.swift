import XCTest
import EchoelCore

final class ReelRequestTests: XCTestCase {
    func testGermanVoiceCueAndEnglishTypedDirections() throws {
        let voice = try XCTUnwrap(ReelRequest.parse("Schneide zwei Reels auf jedem Beat ohne Lyrics"))
        XCTAssertEqual(voice.variants, 2)
        XCTAssertEqual(voice.pace, .beat)
        XCTAssertFalse(voice.lyrics)
        let typed = try XCTUnwrap(ReelRequest.parse("Make an Instagram Reel with 3 variants every half-bar, hook “Night Bus”"))
        XCTAssertEqual(typed.variants, 3)
        XCTAssertEqual(typed.pace, .halfBar)
        XCTAssertEqual(typed.hook, "Night Bus")
        XCTAssertTrue(typed.lyrics)
    }

    func testVariantCountIsSeparateFromPaceAndTempo() throws {
        for cue in ["Ein Reel bei 150 BPM, alle zwei Takte", "One Reel every 2 bars", "YouTube Short every other bar"] {
            let request = try XCTUnwrap(ReelRequest.parse(cue))
            XCTAssertEqual(request.variants, 1)
            XCTAssertEqual(request.pace, .twoBars)
        }
        XCTAssertEqual(ReelRequest.parse("Zwei Varianten für ein Reel")?.variants, 2)
        XCTAssertEqual(ReelRequest.parse("Beat Reels"), ReelRequest())
        XCTAssertEqual(ReelRequest.parse("Cut 12 Shorts")?.variants, 3)
    }

    func testMontageRequiresAnExplicitPictureRequestAndASeparateBarCount() throws {
        let spoken = try XCTUnwrap(ReelRequest.parse("Zwei Reels über sechzehn Takte mit Video aus Arrange, alle zwei Takte"))
        XCTAssertEqual(spoken.bars, 16)
        XCTAssertEqual(spoken.variants, 2)
        XCTAssertTrue(spoken.useVideo)
        XCTAssertEqual(spoken.pace, .twoBars)
        let typed = try XCTUnwrap(ReelRequest.parse("Make two 4-bar Reels using arranged video"))
        XCTAssertEqual(typed.variants, 2)
        XCTAssertEqual(typed.bars, 4)
        XCTAssertTrue(typed.useVideo)
        XCTAssertEqual(ReelRequest.parse("Acht Takte, drei Reels als Videomontage")?.useVideo, true)
        XCTAssertEqual(ReelRequest.parse("Reels über vier Takte, nur Field")?.bars, 4)
        XCTAssertEqual(ReelRequest.parse("Reel ohne Video, Hook „Montage“")?.useVideo, false)
        XCTAssertEqual(ReelRequest.parse("Reels, Field only, no montage")?.useVideo, false)
        XCTAssertEqual(ReelRequest.parse("Reel every 4 bars")?.bars, 8)
    }

    func testQuotedCopyCannotActAsSettingsOrRouteSongEdits() throws {
        let cue = try XCTUnwrap(ReelRequest.parse("2 Reels, Hook „No Lyrics — Every Beat, 3 Variants“"))
        XCTAssertEqual(cue.hook, "No Lyrics — Every Beat, 3 Variants")
        XCTAssertTrue(cue.lyrics)
        XCTAssertEqual(cue.variants, 2)
        XCTAssertEqual(cue.pace, .bar)
        XCTAssertNil(ReelRequest.parse("Rename track 1 to \"Film Reels\""))
        XCTAssertNil(ReelRequest.parse("Turn up tape reel saturation"))
        XCTAssertNil(ReelRequest.parse("Set drum tempo to 150 BPM"))
        XCTAssertNil(ReelRequest.parse("Reeling bass and drums"))
    }

    func testLongDirectionsAndUnfinishedHooksStayOutOfTheOverlay() throws {
        let oversized = String(repeating: "A", count: EchoelAIWire.maximumRequestBytes)
        XCTAssertNil(ReelRequest.parse("Reels " + oversized))
        let copy = String(repeating: "ä", count: 72)
        XCTAssertEqual(ReelRequest.parse("Reel, hook \"\(copy)\"")?.hook, copy)
        XCTAssertEqual(ReelRequest.parse("Reel, hook \"\(copy)x\"")?.hook, "")
        XCTAssertEqual(ReelRequest.parse("Reel, hook \"unfinished")?.hook, "")
        let joined = "e" + String(repeating: "\u{301}", count: 288)
        XCTAssertEqual(ReelRequest.parse("Reels hook «\(joined)»")?.hook, "")
    }
}
