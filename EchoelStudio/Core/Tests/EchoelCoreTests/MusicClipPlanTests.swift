import Foundation
import XCTest
@testable import EchoelCore

final class MusicClipPlanTests: XCTestCase {
    private typealias Plan = MusicClipPlan
    private let bar: Tick = 3_840 // At 120 BPM in 4/4 a bar lasts two seconds.
    private let request = #"{"kind":"echoel.reel.v1","seconds":15,"frame":"9:16","variants":2}"#

    private func brief(_ count: Int = 1) -> Plan.Brief {
        var value = Plan.Brief()
        value.seconds = 15
        value.variants = count
        return value
    }

    @discardableResult
    private func take(_ seconds: Int, in project: inout Project, start: Tick = 0, skip: Int = 0) throws -> MediaID {
        let track = TrackID(), region = RegionID()
        let name = "Camera \(project.tracks.count + 1)"
        let file = MediaFile(name: name, path: "Media/\(name).mov", frameCount: (seconds + skip) * 48_000,
                             sampleRate: 48_000, kind: .video)
        try Command.addTrack(id: track, name: name, kind: .video, index: nil).apply(to: &project)
        try Command.addMedia(file).apply(to: &project)
        try Command.placeVideo(track: track, id: region, media: file.id, start: start).apply(to: &project)
        if skip > 0 {
            try Command.trimRegion(track: track, region, offset: skip * 48_000, length: seconds * 48_000).apply(to: &project)
        }
        return file.id
    }

    func testAssistantBriefAcceptsOnlyTheSupportedFramesAndDurations() throws {
        for (frame, length) in zip(Plan.Brief.shapes, [15, 30, 60, 90]) {
            let text = request.replacingOccurrences(of: "9:16", with: frame.title)
                .replacingOccurrences(of: "15", with: String(length))
            let value = try Plan.Brief.read(Data(text.utf8))
            XCTAssertEqual(value.frame, frame)
            XCTAssertEqual(value.seconds, length)
            XCTAssertEqual(value.variants, 2)
        }
        var invalid = brief()
        invalid.frame = .spherical
        XCTAssertThrowsError(try Plan.propose(in: Project(), brief: invalid, playhead: 0))
    }

    func testInvalidExtraAndDuplicateFieldsCannotChangeABrief() {
        let stem = String(request.dropLast())
        let bad = [
            stem + #","publish":true}"#, stem + #","variants":1}"#, stem + #","seconds":15}"#,
            request.replacingOccurrences(of: "9:16", with: "360°"),
            request.replacingOccurrences(of: "v1", with: "v2"),
            request.replacingOccurrences(of: "15", with: "42"),
            request.replacingOccurrences(of: ":2}", with: ":4}"),
            request.replacingOccurrences(of: ":2}", with: ":0}"),
            request.replacingOccurrences(of: ":2}", with: ":true}"),
            request + String(repeating: " ", count: Plan.Brief.byteLimit), "{}", ""
        ]
        for text in bad { XCTAssertThrowsError(try Plan.Brief.read(Data(text.utf8)), text) }
    }

    func testDropKeepsOneBarOfBuildUpAheadOfPlayheadAndOtherMarkers() throws {
        var song = Project(tempo: 120)
        try take(70, in: &song)
        song.markers = [.init(tick: bar, name: "Verse"), .init(tick: 12 * bar + 960, name: "Main DROP #2")]
        let clip = try XCTUnwrap(Plan.propose(in: song, brief: brief(), playhead: 0).first)
        XCTAssertEqual(clip.anchor, .marker("Main DROP #2"))
        XCTAssertEqual(clip.firstBar, 12)
        XCTAssertEqual(clip.lastBar, 19)
        XCTAssertEqual(clip.range, 11 * bar ... 19 * bar)
        XCTAssertEqual(clip.seconds, 16)
    }

    func testPreviousBreakDoesNotConsumeADropOnItsExclusiveEnd() throws {
        var song = Project(tempo: 120)
        try take(32, in: &song)
        song.markers = [.init(tick: 0, name: "Break"), .init(tick: 8 * bar, name: "Drop")]
        let clips = try Plan.propose(in: song, brief: brief(2), playhead: 0)
        XCTAssertEqual(clips.map(\.anchor), [.marker("Break"), .marker("Drop")])
        XCTAssertEqual(clips.map(\.range), [0 ... 8 * bar, 8 * bar ... 16 * bar])
    }

    func testVariantsAreDisjointRepeatableAndLeaveTheProjectUnchanged() throws {
        var song = Project(tempo: 120)
        try take(90, in: &song)
        let before = try ProjectCodec.encode(song)
        for count in 1...3 {
            let clips = try Plan.propose(in: song, brief: brief(count), playhead: 8 * bar + 1)
            XCTAssertEqual(clips.count, count)
            XCTAssertEqual(clips.first?.anchor, .playhead)
            XCTAssertEqual(clips, try Plan.propose(in: song, brief: brief(count), playhead: 8 * bar + 1))
            let ordered = clips.sorted { $0.firstBar < $1.firstBar }
            for (a, b) in zip(ordered, ordered.dropFirst()) {
                XCTAssertLessThanOrEqual(a.range.upperBound, b.range.lowerBound)
            }
        }
        XCTAssertEqual(try ProjectCodec.encode(song), before)
    }

    func testSpokenPhraseAtEndChoosesTheOtherBarLineAndNeverCutsACue() throws {
        var song = Project(tempo: 120)
        try take(48, in: &song)
        song.subtitles = [.init(start: 0, end: 7 * bar, text: "whole"),
                          .init(start: 8 * bar - 300, end: 8 * bar + 400, text: "across the cut")]
        let clips = try Plan.propose(in: song, brief: brief(3), playhead: 0)
        XCTAssertEqual(clips.first?.seconds, 14)
        XCTAssertEqual(clips.first?.cues, 1)
        for clip in clips {
            for cue in song.subtitles {
                for edge in [clip.range.lowerBound, clip.range.upperBound] {
                    XCTAssertFalse(cue.start < edge && edge < cue.end)
                }
            }
        }
    }

    func testTempoRampAndMeterChangeUseRealElapsedTime() throws {
        var song = Project(tempo: 120)
        song.tempoChanges = [.init(tick: 2 * bar, bpm: 60, curve: .linear)]
        song.timeSignatureChanges = [.init(tick: 2 * bar, signature: TimeSignature(3, 4))]
        try take(30, in: &song)
        let clip = try XCTUnwrap(Plan.propose(in: song, brief: brief(), playhead: 0).first)
        XCTAssertEqual(clip.lastBar, 5)
        XCTAssertEqual(clip.range.upperBound, 2 * bar + 3 * 2_880)
        XCTAssertEqual(clip.seconds, 8 * log(2.0) + 9, accuracy: 1e-8)
    }

    func testEmptyMutedAndShortMaterialCannotCreatePhantomShots() throws {
        var song = Project(tempo: 120)
        XCTAssertTrue(try Plan.propose(in: song, brief: brief(), playhead: 0).isEmpty)
        let muted = try take(80, in: &song)
        let track = try XCTUnwrap(song.tracks.first)
        try Command.setMute(track.id, true).apply(to: &song)
        try take(12, in: &song)
        let hits = [muted: Hits.FileHits(sounds: [2], cuts: [4])]
        XCTAssertTrue(try Plan.propose(in: song, brief: brief(), playhead: 0, hits: hits).isEmpty)
    }

    func testPictureGapsAreNeverSplicedOutOrFilled() throws {
        var song = Project(tempo: 120)
        try take(8, in: &song)
        try take(8, in: &song, start: 5 * bar)
        XCTAssertTrue(try Plan.propose(in: song, brief: brief(), playhead: 0).isEmpty)
        try take(14, in: &song, start: 12 * bar)
        let clips = try Plan.propose(in: song, brief: brief(3), playhead: 0)
        XCTAssertEqual(clips.map(\.range), [12 * bar ... 19 * bar])
        XCTAssertEqual(clips.first?.anchor, .footage)
    }

    func testOnlyVisibleEventsInsideASlippedTakeCanAnchorAClip() throws {
        var song = Project(tempo: 120)
        let camera = try take(40, in: &song, start: 3 * bar, skip: 8)
        let hits = [camera: Hits.FileHits(sounds: [1, 16.3], cuts: [5, 48])]
        let clips = try Plan.propose(in: song, brief: brief(), playhead: 0, hits: hits)
        XCTAssertEqual(clips.first?.anchor, .onset)
        XCTAssertEqual(clips.first?.range.lowerBound, 7 * bar)
    }

    func testCoveredTakeDoesNotContributeHitsOrExtraShots() throws {
        var song = Project(tempo: 120)
        let top = try take(20, in: &song)
        let below = try take(44, in: &song)
        let hits = [top: Hits.FileHits(sounds: [1], cuts: []), below: Hits.FileHits(sounds: [2], cuts: [4])]
        let clips = try Plan.propose(in: song, brief: brief(2), playhead: .max, hits: hits)
        XCTAssertEqual(clips.map(\.anchor), [.pictureCut, .onset])
        XCTAssertEqual(clips.map(\.firstBar), [11, 1])
        XCTAssertEqual(clips.map(\.shots), [1, 1])
    }

    // MARK: - Words in subtitles

    /// Fifteen seconds, starting where the words are.
    private func search(_ count: Int = 1) -> Plan.Brief {
        var value = brief(count)
        value.searchesCaptions = true
        return value
    }

    func testACaptionBriefSwitchesTheSearchOnAndCannotCarryTheWords() throws {
        XCTAssertFalse(try Plan.Brief.read(Data(request.utf8)).searchesCaptions)
        let captions = request.replacingOccurrences(of: "echoel.reel.v1", with: "echoel.reel.captions.v1")
        let value = try Plan.Brief.read(Data(captions.utf8))
        XCTAssertTrue(value.searchesCaptions)
        XCTAssertEqual([value.seconds, value.variants], [15, 2])
        XCTAssertEqual(value.frame, .vertical)
        for bad in [captions.dropLast() + #","words":"water"}"#, captions.replacingOccurrences(of: "captions.v1", with: "captions.v2")] {
            XCTAssertThrowsError(try Plan.Brief.read(Data(String(bad).utf8)), String(bad))
        }
    }

    func testAPhraseRunningOnIntoTheNextSubtitleIsShownWhole() throws {
        var song = Project(tempo: 120)
        try take(120, in: &song)
        song.markers = [.init(tick: 4 * bar, name: "Drop")]
        song.subtitles = [.init(start: 0, end: bar, text: "Water, at first"),
                          .init(start: 20 * bar + 960, end: 21 * bar, text: "and then into the"),
                          .init(start: 21 * bar, end: 22 * bar, text: "WATER again")]
        let clips = try Plan.propose(in: song, brief: search(3), words: "into the water", playhead: 0)
        XCTAssertEqual(clips.map(\.range), [20 * bar ... 28 * bar])
        XCTAssertEqual(clips.first?.anchor, .caption("and then into the WATER again"))
        XCTAssertEqual(clips.first?.cues, 2)
    }

    func testMissingWordsGiveNoClipAtAllInsteadOfAnotherOne() throws {
        var song = Project(tempo: 120)
        let camera = try take(120, in: &song)
        song.markers = [.init(tick: 4 * bar, name: "Drop")]
        song.subtitles = [.init(start: 2 * bar, end: 3 * bar, text: "the water settles")]
        let hits = [camera: Hits.FileHits(sounds: [1], cuts: [9])]
        for words in ["fire", "water the", "settles water", "the water settles down", "wat", "waters"] {
            XCTAssertEqual(try Plan.propose(in: song, brief: search(3), words: words, playhead: 0, hits: hits), [], words)
            XCTAssertTrue(Plan.captionMatches(in: song, words: words).isEmpty, words)
        }
        for words in ["", "  ", "?!…"] {
            XCTAssertThrowsError(try Plan.propose(in: song, brief: search(3), words: words, playhead: 0, hits: hits), words)
        }
        XCTAssertEqual(try Plan.propose(in: song, brief: brief(), words: "fire", playhead: 0, hits: hits).count, 1,
                       "words are read only when the search is on")
    }

    func testWordsAreFoundWholeWhateverTheirCaseAccentsAndPunctuation() {
        var song = Project(tempo: 120)
        func found(_ words: String, in text: String) -> Int {
            song.subtitles = [.init(start: 0, end: bar, text: text)]
            return Plan.captionMatches(in: song, words: words).count
        }
        XCTAssertEqual(found("don't stop", in: "Oh — Don’t… STOP!"), 1)
        XCTAssertEqual(found("hatte ich", in: "„Hätte ich“, sagt er."), 1)
        XCTAssertEqual(found("strasse", in: "Auf der Straße"), 1)
        XCTAssertEqual(found("acqua", in: "all’ombra dell'acqua"), 1)
        XCTAssertEqual(found("wasser", in: "Der Wasserfall"), 0)
        XCTAssertEqual(found("水の音", in: "静かな水の音がする"), 1)
        XCTAssertEqual(found("la la", in: "la la la"), 2)
        XCTAssertEqual(found("take 9", in: "Take 99"), 0)
    }

    func testAHitNearTheEndStartsEarlierSoTheWordsStayIn() throws {
        var song = Project(tempo: 120)
        try take(40, in: &song)
        song.subtitles = [.init(start: 18 * bar + 100, end: 19 * bar + 200, text: "last words")]
        let clip = try XCTUnwrap(Plan.propose(in: song, brief: search(), words: "last words", playhead: 0).first)
        XCTAssertEqual(clip.range, 13 * bar ... 20 * bar)
        XCTAssertEqual(clip.cues, 1)
    }

    func testTheStartNeverCutsTheSubtitleBeforeTheWords() throws {
        var song = Project(tempo: 120)
        try take(60, in: &song)
        song.subtitles = [.init(start: 9 * bar + 1_900, end: 10 * bar + 600, text: "A line across the bar"),
                          .init(start: 10 * bar + 700, end: 11 * bar, text: "then the hook")]
        let clip = try XCTUnwrap(Plan.propose(in: song, brief: search(), words: "the hook", playhead: 0).first)
        XCTAssertEqual(clip.range.lowerBound, 9 * bar)
        XCTAssertEqual(clip.cues, 2)
    }

    func testAClipNeverEndsBetweenTheWords() throws {
        var song = Project(tempo: 120)
        try take(60, in: &song)
        song.subtitles = [.init(start: 0, end: 8 * bar, text: "a long line into"),
                          .init(start: 8 * bar, end: 9 * bar, text: "the water")]
        XCTAssertEqual(try Plan.propose(in: song, brief: search(), words: "into the", playhead: 0), [],
                       "eight bars would stop after the first of the two words")
        var longer = search()
        longer.seconds = 30
        XCTAssertEqual(try Plan.propose(in: song, brief: longer, words: "into the", playhead: 0).map(\.range), [0 ... 15 * bar])
    }

    func testHitsCloseTogetherShareAClipAndLaterOnesGetTheirOwn() throws {
        var song = Project(tempo: 120)
        try take(120, in: &song)
        song.subtitles = [2, 4, 30, 50].map { .init(start: $0 * bar + 10, end: $0 * bar + 900, text: "deep water") }
        let clips = try Plan.propose(in: song, brief: search(3), words: "deep water", playhead: 0)
        XCTAssertEqual(clips.map(\.firstBar), [3, 31, 51])
        XCTAssertEqual(clips.map(\.cues), [2, 1, 1])
        XCTAssertEqual(Plan.captionMatches(in: song, words: "deep water").count, 4)
        XCTAssertEqual(try Plan.propose(in: song, brief: search(2), words: "deep water", playhead: 0).count, 2)
    }

    func testWordsWithoutPictureGiveNoClip() throws {
        var song = Project(tempo: 120)
        try take(20, in: &song)
        song.subtitles = [.init(start: 30 * bar, end: 31 * bar, text: "only heard")]
        XCTAssertEqual(try Plan.propose(in: song, brief: search(), words: "only heard", playhead: 0), [])
        XCTAssertEqual(Plan.captionMatches(in: song, words: "only heard").map(\.start), [30 * bar],
                       "the words are there, so the reason is another one")
    }

    func testTheReasonForNoClipNamesWhatIsMissing() throws {
        var song = Project(tempo: 120)
        XCTAssertTrue(Plan.reasonForNone(in: song, brief: brief()).contains("unmuted video"))
        XCTAssertTrue(Plan.reasonForNone(in: song, brief: search(), words: "sea").contains("no subtitles yet"))
        song.subtitles = [.init(start: 0, end: bar, text: "By the sea")]
        XCTAssertTrue(Plan.reasonForNone(in: song, brief: search(), words: "fire").contains("No subtitle says"))
        let unseen = Plan.reasonForNone(in: song, brief: search(), words: "SEA")
        XCTAssertTrue(unseen.contains("“By the sea”"), unseen)
    }

    /// Whatever the song looks like: each clip shows the words whole and cuts no subtitle.
    func testEveryClipFoundByWordsShowsThemWhole() throws {
        var random = SplitMix(seed: 2_026)
        var clipsSeen = 0
        for round in 0..<300 {
            var song = Project(tempo: [87, 120, 133.7, 174][random.next(4)])
            if random.next(2) == 0 { song.timeSignatureChanges = [.init(tick: 8 * bar, signature: TimeSignature(3, 4))] }
            if random.next(2) == 0 { song.tempoChanges = [.init(tick: 6 * bar, bpm: 96, curve: .linear)] }
            try take(20 + random.next(100), in: &song)
            var at: Tick = Tick(random.next(8_000)), cues: [SubtitleCue] = []
            while cues.count < 40 {
                let length = Tick(300 + random.next(6_000))
                let words = (0...random.next(3)).map { _ in ["deep", "water", "light", "sound"][random.next(4)] }
                cues.append(.init(start: at, end: at + length, text: words.joined(separator: " ")))
                at += length + Tick(random.next(5_000))
            }
            song.subtitles = cues
            let clips = try Plan.propose(in: song, brief: search(3), words: "deep water", playhead: 0)
            clipsSeen += clips.count
            for clip in clips {
                let shown = cues.filter { clip.range.lowerBound <= $0.start && $0.end <= clip.range.upperBound }
                XCTAssertTrue(shown.map(\.text).joined(separator: " ").contains("deep water"), "\(round)")
                for cue in cues {
                    for edge in [clip.range.lowerBound, clip.range.upperBound] {
                        XCTAssertFalse(cue.start < edge && edge < cue.end, "\(round)")
                    }
                }
            }
        }
        XCTAssertGreaterThan(clipsSeen, 300, "the songs must give the rule something to check")
    }

    private struct SplitMix {
        private var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next(_ bound: Int) -> Int {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Int((z ^ (z >> 31)) % UInt64(bound))
        }
    }

    func testCancelledTaskNeverReturnsAProposal() async throws {
        var song = Project(tempo: 120)
        try take(70, in: &song)
        let task = Task { [song] in
            withUnsafeCurrentTask { $0?.cancel() }
            return try Plan.propose(in: song, brief: Plan.Brief(), playhead: 0)
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled clip planning returned a result")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }
}
