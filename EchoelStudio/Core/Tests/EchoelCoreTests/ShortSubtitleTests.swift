import XCTest
@testable import EchoelCore

final class ShortSubtitleTests: XCTestCase {
    func testWordsKeepMeasuredPausesAndSharedTiming() throws {
        let words: [Subtitles.Word] = [
            .init(text: "two words", start: 0.4, end: 0.7),
            .init(text: "Go", start: 0, end: 0.2),
            .init(text: " now ", start: 0.2, end: 0.3)
        ]
        let runs = try XCTUnwrap(Subtitles.wordCues(from: words, duration: 1))
        XCTAssertEqual(runs, [
            .init(start: 0, end: 0.2, text: "Go"),
            .init(start: 0.2, end: 0.3, text: "now"),
            .init(start: 0.4, end: 0.7, text: "two words")
        ])
        XCTAssertEqual(Subtitles.cues(from: words).map(\.text), ["Go now two words"])
        let stretched = Subtitles.placed(runs, at: 1, scale: 2, tempoMap: TempoMap(bpm: 120, changes: []))
        XCTAssertEqual(stretched.map(\.start), [1_920, 2_688, 3_456])
        XCTAssertEqual(stretched.map(\.end), [2_688, 3_072, 4_608])
    }

    func testOverlappingMeasurementsKeepTheWordsInOneRunAndRespectThePart() throws {
        let words: [Subtitles.Word] = [
            .init(text: "  ", start: 0, end: 0),
            .init(text: "Grüße", start: -0.001, end: 0.4),
            .init(text: "an", start: 0.3, end: 0.5),
            .init(text: "alle", start: 0.3, end: 0.6)
        ]
        let runs = try XCTUnwrap(Subtitles.wordCues(from: words, duration: 0.55))
        XCTAssertEqual(runs, [.init(start: 0, end: 0.55, text: "Grüße an alle")])
    }

    func testUnusableMeasurementsDoNotProduceHalfATranscript() {
        let good = Subtitles.Word(text: "first", start: 0, end: 0.1)
        let bad: [Subtitles.Word] = [
            .init(text: "lost", start: .nan, end: 0.3),
            .init(text: "lost", start: 0.1, end: .infinity),
            .init(text: "lost", start: 0.2, end: 0.2),
            .init(text: "lost", start: 1.1, end: 1.2),
            .init(text: String(repeating: "x", count: 85), start: 0.2, end: 0.4)
        ]
        for word in bad {
            XCTAssertNil(Subtitles.wordCues(from: [good, word], duration: 1))
        }
        XCTAssertNil(Subtitles.wordCues(from: [good], duration: .nan))
        XCTAssertEqual(Subtitles.wordCues(from: [], duration: 1), [])
        let invalid = Subtitles.TimedText(start: .greatestFiniteMagnitude, end: .greatestFiniteMagnitude, text: "bad")
        XCTAssertTrue(Subtitles.placed([invalid], at: 0, tempoMap: TempoMap(bpm: 120, changes: [])).isEmpty)
    }

    func testWordCountLimitIsAllOrNothing() {
        let words = (0...SubtitleCue.maximumCount).map { index in
            Subtitles.Word(text: "la", start: Double(index) * 0.25, end: Double(index) * 0.25 + 0.2)
        }
        XCTAssertNil(Subtitles.wordCues(from: words, duration: 3_600))
    }

    func testExcerptUsesTheSongClockAtBothEndsAndRenumbers() throws {
        var song = Project(name: "Cut", tempo: 120)
        song.tempoChanges = [TempoChange(tick: 1_920, bpm: 60)]
        song.subtitles = [
            .init(start: 0, end: 960, text: "before"),
            .init(start: 960, end: 1_920, text: "A & <B>"),
            .init(start: 2_400, end: 2_880, text: "C"),
            .init(start: 2_880, end: 3_000, text: "after")
        ]
        let before = try ProjectCodec.encode(song)
        let cut: ClosedRange<Tick> = 960...2_880
        XCTAssertEqual(Subtitles.srt(for: song, within: cut), """
        1
        00:00:00,000 --> 00:00:00,500
        A & ‹B›

        2
        00:00:01,000 --> 00:00:01,500
        C


        """)
        XCTAssertEqual(Subtitles.vtt(for: song, within: cut), """
        WEBVTT

        00:00:00.000 --> 00:00:00.500
        A &amp; &lt;B&gt;

        00:00:01.000 --> 00:00:01.500
        C


        """)
        XCTAssertEqual(try ProjectCodec.encode(song), before)
    }

    func testNoTextCrossesAnExcerptBoundary() {
        var song = Project(name: "Cut", tempo: 120)
        song.subtitles = [
            .init(start: 0, end: 1_000, text: "private lead in"),
            .init(start: 1_200, end: 1_500, text: "approved"),
            .init(start: 1_600, end: 2_000, text: "private outtake")
        ]
        let cut: ClosedRange<Tick> = 960...1_920
        for text in [Subtitles.srt(for: song, within: cut), Subtitles.vtt(for: song, within: cut)] {
            XCTAssertTrue(text.contains("approved"))
            XCTAssertFalse(text.contains("private"))
        }
        for range: ClosedRange<Tick> in [1...800, 0...0, -1...2_000, 0...Tick.max] {
            XCTAssertEqual(Subtitles.srt(for: song, within: range), "")
            XCTAssertEqual(Subtitles.vtt(for: song, within: range), "WEBVTT\n\n")
        }
    }

    func testFractionalOriginRemovedBeforeRoundingAndLastTickStaysInside() {
        var song = Project(name: "Cut", tempo: 120)
        song.subtitles = [
            .init(start: 2, end: 3, text: "first"),
            .init(start: 1_920, end: 1_921, text: "last")
        ]
        let srt = Subtitles.srt(for: song, within: 1...1_921)
        XCTAssertTrue(srt.contains("00:00:00,001 --> 00:00:00,002"), srt)
        XCTAssertTrue(srt.contains("00:00:00,999 --> 00:00:01,000"), srt)
        song.tempo = 240
        XCTAssertEqual(Subtitles.srt(for: song, within: 2...3), "")
    }

    func testWordsSharingOneMillisecondDoNotMoveLaterSpeech() {
        var song = Project(name: "Cut", tempo: 240)
        song.subtitles = [
            .init(start: 0, end: 1, text: "same"),
            .init(start: 1, end: 2, text: "time"),
            .init(start: 4, end: 40, text: "next")
        ]
        let srt = Subtitles.srt(for: song, within: 0...40)
        XCTAssertTrue(srt.contains("00:00:00,000 --> 00:00:00,001\nsame time"), srt)
        XCTAssertTrue(srt.contains("00:00:00,001 --> 00:00:00,010\nnext"), srt)
    }
}
