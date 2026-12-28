import EchoelCore
import XCTest

final class FilmBriefDraftTests: XCTestCase {
    func testReplacementConsentBelongsToOneDocumentAndOneEdit() {
        let fresh = FilmBriefDraft.initialStoryboard
        let picture = URL(fileURLWithPath: "/tmp/shot.png")
        let take = MediaID()
        func snapshot(document: Int = 1, board: FilmStoryboard = FilmBriefDraft.initialStoryboard,
                      brief: String = "River", pictures: [Int: URL] = [:],
                      takes: [Int: MediaID] = [:], offsets: [Int: Int] = [:]) -> FilmBriefDraft.Snapshot {
            .init(document: document, board: board, brief: brief, pictures: pictures, takes: takes, offsets: offsets)
        }
        let start = snapshot()
        XCTAssertTrue(start.canFillAutomatically)
        XCTAssertNotEqual(start, snapshot(document: 2))
        XCTAssertNotEqual(start, snapshot(brief: "Harbor"))
        var edited = fresh
        edited.shots[0].narration = "Dawn"
        for change in [snapshot(board: edited), snapshot(pictures: [0: picture]),
                       snapshot(takes: [0: take]), snapshot(offsets: [0: 1])] {
            XCTAssertNotEqual(start, change)
            XCTAssertFalse(change.canFillAutomatically)
        }
        let confirmed = snapshot(pictures: [0: picture], takes: [1: take], offsets: [1: 2])
        XCTAssertEqual(confirmed, snapshot(pictures: [0: picture], takes: [1: take], offsets: [1: 2]))
        XCTAssertNotEqual(confirmed, snapshot(pictures: [0: picture], takes: [1: take], offsets: [1: 3]))
        XCTAssertNotEqual(confirmed, snapshot(pictures: [0: picture], takes: [1: MediaID()], offsets: [1: 2]))
    }

    func testAutomaticTextFallbackOnlyReplacesAnUntouchedBoardWithoutMedia() throws {
        let fresh = FilmBriefDraft.initialStoryboard
        XCTAssertTrue(FilmBriefDraft.canUseTextFallback(over: fresh, hasAttachments: false))
        XCTAssertFalse(FilmBriefDraft.canUseTextFallback(over: fresh, hasAttachments: true))
        var edited = fresh
        edited.shots[0].durationSeconds += 1
        XCTAssertFalse(FilmBriefDraft.canUseTextFallback(over: edited, hasAttachments: false))
        let manual = try FilmBriefDraft.make(from: "Rain over the harbor.")
        XCTAssertFalse(FilmBriefDraft.canUseTextFallback(over: manual.storyboard, hasAttachments: false))
        XCTAssertEqual(manual.storyboard.shots[0].visual, "Rain over the harbor.")
    }

    private func checkRoundTrip(_ brief: String) throws -> [FilmStoryboard.Shot] {
        let draft = try FilmBriefDraft.make(from: brief)
        XCTAssertEqual(draft.origin, .typedText)
        try draft.storyboard.validate()
        let reopened = try FilmStoryboard.read(JSONEncoder().encode(draft.storyboard))
        XCTAssertEqual(Array(reopened.shots.map(\.visual).joined().utf8), Array(brief.utf8))
        XCTAssertTrue(reopened.shots.allSatisfy { $0.narration.isEmpty && $0.durationSeconds == 5 })
        XCTAssertEqual(try FilmBriefDraft.make(from: brief), draft)
        return reopened.shots
    }

    func testLinesPreserveGermanWordsAndOriginalUnicodeBytes() throws {
        let text = "  Über dem Hafen. Die Möwe kreist.\r\n\r\nNebel, e\u{301} und „Licht!“ 🎬\t"
        let shots = try checkRoundTrip(text)
        XCTAssertEqual(shots.count, 2)
        XCTAssertEqual(shots[0].title, "Über dem Hafen. Die Möwe kreist.")
        XCTAssertEqual(shots[1].title, "Nebel, e\u{301} und „Licht!“ 🎬")
        XCTAssertEqual(try checkRoundTrip("A gull at the quay.\nThe ferry reaches the pier.").count, 2)
    }

    func testSentencesKeepQuotesAndDecimalPoints() throws {
        let shots = try checkRoundTrip("„Mit 2.5 km beginnt es!“ Dann Stille…  Und zurück?")
        XCTAssertEqual(shots.map(\.title), ["„Mit 2.5 km beginnt es!“", "Dann Stille…", "Und zurück?"])
    }

    func testManyLinesAndLongUnicodeDirectionsFitWithoutDiscardingMaterial() throws {
        let many = (1...12).map { "Einstellung \($0)." }.joined(separator: "\n")
        XCTAssertEqual(try checkRoundTrip(many).count, 8)
        let unicode = String(repeating: "🌊", count: 1_200)
        let long = try checkRoundTrip(unicode)
        XCTAssertEqual(long.count, 6)
        XCTAssertTrue(long.allSatisfy { $0.visual.utf8.count == 800 && $0.title.utf8.count <= 120 })
        let spaced = "A\n" + String(repeating: " ", count: 1_000) + "B"
        XCTAssertEqual(try checkRoundTrip(spaced).count, 2)
    }

    func testRejectsEmptyOversizeAndIndivisibleGraphemesExplicitly() throws {
        func expect(_ brief: String, _ failure: FilmBriefDraft.Failure) {
            XCTAssertThrowsError(try FilmBriefDraft.make(from: brief)) { XCTAssertEqual($0 as? FilmBriefDraft.Failure, failure) }
        }
        expect(" \t\r\n", .empty)
        expect(String(repeating: "a", count: 1_201), .length)
        expect("a" + String(repeating: "\u{0301}", count: 401), .layout)
        expect(String(repeating: " ", count: 6_500) + "X", .layout)
    }

    func testCancelledTaskDoesNotCreateADraft() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try FilmBriefDraft.make(from: "Eine Brücke im Abendlicht.")
        }
        do {
            _ = try await task.value
            XCTFail("A cancelled draft must stop")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }
}
