import XCTest
@testable import EchoelCore

/// An audio clip's loop points: the command that sets which part of the file a pass plays, and
/// the arithmetic the sheet's three fields stand on.
final class LoopPointsTests: XCTestCase {
    private let file = MediaFile(name: "Loop", path: "Media/loop.wav", frameCount: 96_000, sampleRate: 48_000)

    private struct Song {
        var project: Project
        var loop: ClipID
        var notes: ClipID
    }

    /// An audio clip playing the whole two-second file as a one-bar loop, and a note clip.
    private func song() throws -> Song {
        var project = Project(tempo: 120)
        let audio = TrackID(), keys = TrackID(), loop = ClipID(), notes = ClipID()
        try Command.addTrack(id: audio, name: "Audio", kind: .audio, index: nil).apply(to: &project)
        try Command.addTrack(id: keys, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try Command.addMedia(file).apply(to: &project)
        try Command.createAudioClip(track: audio, id: loop, name: "Loop", length: 3_840,
                                    audio: ClipAudio(media: file.id, length: 96_000)).apply(to: &project)
        try Command.createClip(track: keys, id: notes, name: "Keys", length: 3_840).apply(to: &project)
        return Song(project: project, loop: loop, notes: notes)
    }

    func testTheCommandMovesThePartInsideTheFile() throws {
        var s = try song()
        try Command.setClipAudio(s.loop, offset: 24_000, length: 48_000).apply(to: &s.project)
        let clip = try XCTUnwrap(s.project.clip(s.loop))
        XCTAssertEqual(clip.audio, ClipAudio(media: file.id, offset: 24_000, length: 48_000))
        XCTAssertEqual(clip.length, 3_840, "the loop's own length is another command's")

        // The last frame alone, and the whole file again: both ends of what the file holds.
        try Command.setClipAudio(s.loop, offset: 95_999, length: 1).apply(to: &s.project)
        try Command.setClipAudio(s.loop, offset: 0, length: 96_000).apply(to: &s.project)
        XCTAssertEqual(s.project.clip(s.loop)?.audio, ClipAudio(media: file.id, length: 96_000))
    }

    func testAPartOutsideTheFileOrOnANoteClipIsRefusedAndLeavesTheSongAlone() throws {
        var s = try song()
        let before = s.project
        let outside: [(offset: Int, length: Int)] = [(-1, 100), (0, 0), (0, -5), (96_000, 1), (1, 96_000),
                                                     (90_000, 10_000), (0, Int.max), (Int.max, 1)]
        for part in outside {
            XCTAssertThrowsError(try Command.setClipAudio(s.loop, offset: part.offset, length: part.length).apply(to: &s.project),
                                 "\(part)")
        }
        XCTAssertThrowsError(try Command.setClipAudio(s.notes, offset: 0, length: 100).apply(to: &s.project),
                             "a note clip plays no file")
        XCTAssertThrowsError(try Command.setClipAudio(ClipID(), offset: 0, length: 100).apply(to: &s.project))
        XCTAssertEqual(s.project, before)
    }

    func testTheSongStoresThePointsUnderTheKeysItAlwaysHad() throws {
        var s = try song()
        try Command.setClipAudio(s.loop, offset: 24_000, length: 48_000).apply(to: &s.project)
        let data = try ProjectCodec.encode(s.project)
        XCTAssertEqual(try ProjectCodec.decode(data).clip(s.loop), s.project.clip(s.loop))
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("\"offset\":24000") || text.contains("\"offset\" : 24000"), "the key a clip's audio always had")
    }

    func testTheCommandIsInTheCatalog() throws {
        let spec = try XCTUnwrap(CommandCatalog.all.first { $0.name == "clip.audio" })
        XCTAssertEqual(spec.title, "Change Loop Points")
        XCTAssertEqual(spec.parameters.map(\.name), ["clip", "offset", "frames"])
    }

    func testTheStartKeepsThePartInsideTheFile() throws {
        let s = try song()
        var points = try XCTUnwrap(LoopPoints(try XCTUnwrap(s.project.clip(s.loop))))
        XCTAssertEqual(points.offset, 0)
        XCTAssertEqual(points.frames, 96_000)
        XCTAssertEqual(points.length, 3_840)

        points.setFrames(24_000, fileFrames: 96_000)
        points.setStart(48_000, fileFrames: 96_000)
        XCTAssertEqual(points.frames, 24_000, "the part keeps its length where the file has that much left")
        points.setStart(90_000, fileFrames: 96_000)
        XCTAssertEqual(points.frames, 6_000, "and ends with the file where it has not")
        points.setStart(500_000, fileFrames: 96_000)
        XCTAssertEqual(points.offset, 95_999, "the last frame is the latest start")
        XCTAssertEqual(points.frames, 1)
        points.setStart(-7, fileFrames: 96_000)
        XCTAssertEqual(points.offset, 0)
        XCTAssertEqual(points.frames, 24_000, "back from the end, the part has its chosen length again")
        points.setStart(48_000, fileFrames: 96_000)
        XCTAssertEqual(points.frames, 24_000)
        points.setStart(0, fileFrames: 96_000)

        points.setFrames(0, fileFrames: 96_000)
        XCTAssertEqual(points.frames, 1, "a pass plays at least one frame")
        points.setFrames(Int.max, fileFrames: 96_000)
        XCTAssertEqual(points.frames, 96_000)
        points.setLength(0)
        XCTAssertEqual(points.length, 1)
        points.setLength(Tick.max)
        XCTAssertEqual(points.length, MusicalTime.maximumTick)

        // A file that lost its frames changes nothing rather than dividing the part by nothing.
        let kept = points
        points.setStart(10, fileFrames: 0)
        points.setFrames(10, fileFrames: 0)
        XCTAssertEqual(points, kept)
        XCTAssertNil(LoopPoints(try XCTUnwrap(s.project.clip(s.notes))), "a note clip has no loop points")
    }

    func testOnlyWhatChangedBecomesACommandAndEveryResultIsOneTheSongTakes() throws {
        var s = try song()
        let clip = try XCTUnwrap(s.project.clip(s.loop))
        var points = try XCTUnwrap(LoopPoints(clip))
        XCTAssertEqual(points.commands(for: clip), [], "nothing touched, nothing to do")

        points.setLength(2_880)
        XCTAssertEqual(points.commands(for: clip), [.setClipLength(s.loop, length: 2_880)])
        points.setStart(12_000, fileFrames: file.frameCount)
        points.setFrames(36_000, fileFrames: file.frameCount)
        XCTAssertEqual(points.commands(for: clip), [.setClipAudio(s.loop, offset: 12_000, length: 36_000),
                                                    .setClipLength(s.loop, length: 2_880)])
        XCTAssertEqual(points.commands(for: try XCTUnwrap(s.project.clip(s.notes))), [])

        // Whatever the fields were pushed to, the song takes the result.
        for start in [-5, 0, 1, 47_999, 95_999, 96_000, 1_000_000] {
            for count in [-1, 0, 1, 48_000, 96_000, Int.max] {
                var pushed = try XCTUnwrap(LoopPoints(clip))
                pushed.setFrames(count, fileFrames: file.frameCount)
                pushed.setStart(start, fileFrames: file.frameCount)
                var copy = s.project
                for command in pushed.commands(for: clip) {
                    XCTAssertNoThrow(try command.apply(to: &copy), "start \(start), frames \(count)")
                }
            }
        }
        for command in points.commands(for: clip) { try command.apply(to: &s.project) }
        XCTAssertEqual(LoopPoints(try XCTUnwrap(s.project.clip(s.loop))), points)
    }

    /// Follow Song Tempo in the sheet: turned on with no tempo known it takes the song's, a typed
    /// tempo is held to the range, off keeps the tempo, and only what changed becomes the one warp
    /// command, which the song takes.
    func testFollowingTheTempoIsOneCommandAndTakesTheSongsTempoWhenNoneIsKnown() throws {
        var s = try song()
        var clip = try XCTUnwrap(s.project.clip(s.loop))
        var points = try XCTUnwrap(LoopPoints(clip))
        XCTAssertNil(points.nativeBPM)
        XCTAssertFalse(points.followsTempo)
        XCTAssertEqual(points.countingBPM(songBPM: 120), 120)
        points.setFollowsTempo(false, songBPM: 120)
        XCTAssertEqual(points.commands(for: clip), [], "off with no tempo: nothing to do")
        var undone = points
        undone.setFollowsTempo(true, songBPM: 120)
        undone.setFollowsTempo(false, songBPM: 120)
        XCTAssertEqual(undone.commands(for: clip), [], "on and off again: no guessed tempo stored, no undo step")

        points.setFollowsTempo(true, songBPM: 120)
        XCTAssertEqual(points.nativeBPM, 120, "none known: the song's")
        XCTAssertEqual(points.commands(for: clip), [.setClipWarp(s.loop, nativeBPM: 120, followsTempo: true)])
        points.setNativeBPM(96)
        XCTAssertEqual(points.countingBPM(songBPM: 120), 96, "a following part lasts its beats at the file's tempo")
        for command in points.commands(for: clip) { try command.apply(to: &s.project) }
        clip = try XCTUnwrap(s.project.clip(s.loop))
        XCTAssertEqual(clip.audio?.warpBPM, 96)
        XCTAssertEqual(LoopPoints(clip), points, "the song took what the sheet showed")
        XCTAssertEqual(points.commands(for: clip), [])

        points.setFollowsTempo(false, songBPM: 120)
        XCTAssertEqual(points.nativeBPM, 96, "off keeps the tempo for switching back on")
        XCTAssertEqual(points.commands(for: clip), [.setClipWarp(s.loop, nativeBPM: 96, followsTempo: false)])
        XCTAssertEqual(points.countingBPM(songBPM: 120), 120)
        points.setFollowsTempo(true, songBPM: 140)
        XCTAssertEqual(points.nativeBPM, 96, "back on with the tempo it had")

        points.setNativeBPM(5_000)
        XCTAssertEqual(points.nativeBPM, 999)
        points.setNativeBPM(3)
        XCTAssertEqual(points.nativeBPM, 20)
        for wrong in [Double.nan, .infinity, -.infinity] {
            points.setNativeBPM(wrong)
            XCTAssertEqual(points.nativeBPM, 20, "\(wrong) changes nothing")
        }
        var known = try XCTUnwrap(LoopPoints(clip))
        known.setFollowsTempo(true, songBPM: .nan)
        XCTAssertEqual(known.nativeBPM, 96, "a known tempo is kept whatever the song's")
    }

    /// A tempo that differs from the stored one becomes the warp command unless it is a guess the
    /// clip leaves unfollowed: a following clip given a new tempo; a clip that does not follow,
    /// whose stored tempo was changed while it followed for a moment; and a clip with none stored,
    /// whose song-tempo guess was typed over before Follow went off again. Only the guess left
    /// alone is dropped.
    func testATempoThatIsNotAnUntouchedGuessIsStored() throws {
        var s = try song()
        try Command.setClipWarp(s.loop, nativeBPM: 100, followsTempo: true).apply(to: &s.project)
        var clip = try XCTUnwrap(s.project.clip(s.loop))
        var points = try XCTUnwrap(LoopPoints(clip))
        points.setNativeBPM(96)
        XCTAssertEqual(points.commands(for: clip), [.setClipWarp(s.loop, nativeBPM: 96, followsTempo: true)], "following")

        try Command.setClipWarp(s.loop, nativeBPM: 90, followsTempo: false).apply(to: &s.project)
        clip = try XCTUnwrap(s.project.clip(s.loop))
        points = try XCTUnwrap(LoopPoints(clip))
        points.setFollowsTempo(true, songBPM: 120)
        XCTAssertEqual(points.nativeBPM, 90, "the stored tempo, no guess")
        points.setNativeBPM(100)
        points.setFollowsTempo(false, songBPM: 120)
        XCTAssertEqual(points.commands(for: clip), [.setClipWarp(s.loop, nativeBPM: 100, followsTempo: false)],
                       "not following, a stored tempo changed")

        let fresh = try song()
        let plain = try XCTUnwrap(fresh.project.clip(fresh.loop))
        XCTAssertNil(plain.audio?.nativeBPM)
        var typed = try XCTUnwrap(LoopPoints(plain))
        typed.setFollowsTempo(true, songBPM: 120)
        typed.setNativeBPM(100)
        typed.setFollowsTempo(false, songBPM: 120)
        XCTAssertEqual(typed.commands(for: plain), [.setClipWarp(plain.id, nativeBPM: 100, followsTempo: false)],
                       "the typed tempo is kept for switching back on")
        var left = try XCTUnwrap(LoopPoints(plain))
        left.setFollowsTempo(true, songBPM: 120)
        left.setFollowsTempo(false, songBPM: 120)
        XCTAssertEqual(left.commands(for: plain), [], "the guess left alone is not")
    }

    /// A stored tempo the clip cannot follow is shown as none and the clip as not following, as
    /// the engine plays it; Done leaves the song alone until a tempo is chosen.
    func testAStoredTempoTheClipCannotFollowIsShownAsNone() throws {
        let json = "{\"media\": \"\(file.id)\", \"offset\": 0, \"length\": 96000, \"nativeBPM\": 5000, \"followsTempo\": true}"
        let clip = Clip(name: "Loop", length: 3_840, audio: try JSONDecoder().decode(ClipAudio.self, from: Data(json.utf8)))
        var points = try XCTUnwrap(LoopPoints(clip))
        XCTAssertNil(points.nativeBPM)
        XCTAssertFalse(points.followsTempo)
        XCTAssertEqual(points.commands(for: clip), [])
        points.setFollowsTempo(true, songBPM: 110)
        XCTAssertEqual(points.commands(for: clip), [.setClipWarp(clip.id, nativeBPM: 110, followsTempo: true)])
        var unknown = try XCTUnwrap(LoopPoints(clip))
        unknown.setFollowsTempo(true, songBPM: .nan)
        XCTAssertEqual(unknown.nativeBPM, Tempo.defaultBPM, "a song tempo that is no number: the default")
    }

    func testStartPartAndLoopAreOneUndoStep() async throws {
        let s = try song()
        let loop = s.loop, frameCount = file.frameCount
        try await MainActor.run {
            let store = ProjectStore(project: s.project)
            let clip = try XCTUnwrap(store.project.clip(loop))
            var points = try XCTUnwrap(LoopPoints(clip))
            points.setStart(24_000, fileFrames: frameCount)
            points.setFrames(36_000, fileFrames: frameCount)
            points.setLength(2_880)
            try store.perform(points.commands(for: clip), title: "Change Loop Points")
            XCTAssertEqual(store.project.clip(loop)?.audio?.offset, 24_000)
            XCTAssertEqual(store.project.clip(loop)?.length, 2_880)
            XCTAssertEqual(store.undoTitle, "Change Loop Points")
            store.undo()
            XCTAssertEqual(store.project, s.project, "one undo takes all three back")
            XCTAssertFalse(store.canUndo)
        }
    }

    func testTheFieldsShowMillisecondsAndHundredthsOfABeat() throws {
        XCTAssertEqual(LoopPoints.milliseconds(24_000, rate: 48_000), 500)
        XCTAssertEqual(LoopPoints.frames(milliseconds: 500, rate: 48_000), 24_000)
        XCTAssertEqual(LoopPoints.frames(milliseconds: 1, rate: 44_100), 44, "44.1 frames round to the nearest")
        XCTAssertEqual(LoopPoints.milliseconds(44, rate: 44_100), 1)
        XCTAssertEqual(LoopPoints.hundredthBeats(960), 100)
        XCTAssertEqual(LoopPoints.hundredthBeats(2_880), 300)
        XCTAssertEqual(LoopPoints.ticks(hundredthBeats: 300), 2_880)
        XCTAssertEqual(LoopPoints.ticks(hundredthBeats: 25), 240, "a sixteenth")
        XCTAssertEqual(LoopPoints.ticks(hundredthBeats: 0), 1, "a loop is at least one tick")
        XCTAssertEqual(LoopPoints.ticks(hundredthBeats: Int.min), 1, "however far below zero")
        XCTAssertEqual(LoopPoints.ticks(hundredthBeats: Int.max), MusicalTime.maximumTick)
        for rate in [0, -1, Double.nan, Double.infinity] {
            XCTAssertEqual(LoopPoints.milliseconds(24_000, rate: rate), 0)
            XCTAssertEqual(LoopPoints.frames(milliseconds: 500, rate: rate), 0)
        }
        XCTAssertEqual(LoopPoints.frames(milliseconds: -3, rate: 48_000), 0)

        // Three beats of a file at 120 BPM are a second and a half.
        let s = try song()
        var points = try XCTUnwrap(LoopPoints(try XCTUnwrap(s.project.clip(s.loop))))
        points.setFrames(72_000, fileFrames: file.frameCount)
        XCTAssertEqual(try XCTUnwrap(points.beats(rate: 48_000, bpm: 120)), 3, accuracy: 1e-9)
        XCTAssertNil(points.beats(rate: 0, bpm: 120))
        XCTAssertNil(points.beats(rate: 48_000, bpm: .nan))
    }

    func testSwipesPreserveSubMillisecondAndSubBeatOffsetsThroughCommands() throws {
        var s = try song()
        try Command.setClipAudio(s.loop, offset: 12_345, length: 24_001).apply(to: &s.project)
        try Command.setClipLength(s.loop, length: 961).apply(to: &s.project)
        try Command.setClipWarp(s.loop, nativeBPM: 123.4567, followsTempo: true).apply(to: &s.project)
        let clip = try XCTUnwrap(s.project.clip(s.loop))
        var points = try XCTUnwrap(LoopPoints(clip))
        let fields: [LoopPoints.Adjustment] = [.start, .frames, .length, .nativeBPM]
        for field in fields {
            points.adjust(field, increment: true, fileFrames: file.frameCount, rate: file.sampleRate)
        }
        XCTAssertEqual(points.offset, 12_825)
        XCTAssertEqual(points.frames, 24_481)
        XCTAssertEqual(points.length, 1_921)
        XCTAssertEqual(points.nativeBPM, 124.4567)
        for command in points.commands(for: clip) { try command.apply(to: &s.project) }
        let saved = try XCTUnwrap(s.project.clip(s.loop))
        var reopened = try XCTUnwrap(LoopPoints(saved))
        XCTAssertEqual(reopened, points)
        for field in fields.reversed() {
            reopened.adjust(field, increment: false, fileFrames: file.frameCount, rate: file.sampleRate)
        }
        XCTAssertEqual(reopened.commands(for: clip), [], "opposite swipes leave no edit")
    }

    func testSwipesAtFileEndKeepTheRequestedPartAndRespectTheSampleRate() throws {
        let s = try song()
        let clip = try XCTUnwrap(s.project.clip(s.loop))
        var points = try XCTUnwrap(LoopPoints(clip))
        points.adjust(.start, increment: true, fileFrames: 96_000, rate: 44_100)
        XCTAssertEqual(points.offset, 441)
        XCTAssertEqual(points.frames, 95_559)
        points.adjust(.frames, increment: true, fileFrames: 96_000, rate: 44_100)
        points.adjust(.start, increment: false, fileFrames: 96_000, rate: 44_100)
        XCTAssertEqual(points.commands(for: clip), [])
        for rate in [0, -1, Double.nan, Double.infinity] {
            points.adjust(.start, increment: true, fileFrames: 96_000, rate: rate)
            points.adjust(.frames, increment: false, fileFrames: 96_000, rate: rate)
        }
        XCTAssertEqual(points.commands(for: clip), [])
        points.adjust(.start, increment: true, fileFrames: 96_000, rate: .greatestFiniteMagnitude)
        XCTAssertEqual(points.offset, 95_999)
        XCTAssertEqual(points.frames, 1)
        points.adjust(.frames, increment: false, fileFrames: 96_000, rate: 48_000)
        points.adjust(.start, increment: false, fileFrames: 96_000, rate: .greatestFiniteMagnitude)
        XCTAssertEqual(points.commands(for: clip), [])
    }

    func testLoopSwipeLimitsAndUnchangedGuessedTempo() throws {
        let s = try song()
        let clip = try XCTUnwrap(s.project.clip(s.loop))
        var points = try XCTUnwrap(LoopPoints(clip))
        points.setFollowsTempo(true, songBPM: AudioRegion.nativeBPMRange.upperBound)
        points.adjust(.nativeBPM, increment: true, fileFrames: 96_000, rate: 48_000)
        points.setFollowsTempo(false, songBPM: 120)
        XCTAssertEqual(points.commands(for: clip), [])
        points.setLength(1)
        points.adjust(.length, increment: false, fileFrames: 96_000, rate: 48_000)
        XCTAssertEqual(points.length, 1)
        points.adjust(.length, increment: true, fileFrames: 96_000, rate: 48_000)
        XCTAssertEqual(points.length, 961)
        let limit = 256 * MusicalTime.ticksPerQuarter
        points.setLength(limit - 1)
        points.adjust(.length, increment: true, fileFrames: 96_000, rate: 48_000)
        XCTAssertEqual(points.length, limit)
        points.setLength(limit + 123)
        points.adjust(.length, increment: true, fileFrames: 96_000, rate: 48_000)
        XCTAssertEqual(points.length, limit + 123)
    }
}
