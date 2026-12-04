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
}
