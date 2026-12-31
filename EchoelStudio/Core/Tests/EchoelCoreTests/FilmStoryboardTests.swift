import EchoelCore
import XCTest

final class FilmStoryboardTests: XCTestCase {
    private let film = FilmStoryboard(title: "Harbour", continuity: "Warm dusk", shots: [
        .init(title: "Quay", visual: "Wide harbour view", narration: "The water settles.", durationSeconds: 2),
        .init(title: "Ferry", visual: "A ferry passes", narration: "", durationSeconds: 3)
    ])

    private func video(_ seconds: Int) -> MediaFile {
        let id = MediaID()
        return MediaFile(id: id, name: "Picture", path: "Media/\(id).mp4",
            frameCount: Int(MediaFile.videoTimeBase) * seconds, sampleRate: MediaFile.videoTimeBase, kind: .video)
    }

    @MainActor func testFilmPlacesSeparateShotsAcrossTempoChangeAndUndoesTogether() async throws {
        var base = Project(tempo: 120)
        try Command.setTempoChange(at: 1920, bpm: 60).apply(to: &base)
        let store = ProjectStore(project: base)
        let audio = MediaFile(name: "Voice", path: "Media/voice.wav", frameCount: 48_000, sampleRate: 48_000)
        let media: [FilmStoryboard.Media] = [.init(picture: video(2), voice: audio), .init(picture: video(3), voice: nil)]
        let commands = try film.placement(in: base, at: 0, media: media, subtitles: true, score: true)
        XCTAssertEqual(try film.boundaries(in: base, startingAt: 0), [0, 2880, 5760])
        try store.perform(commands, title: "Film")
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
        XCTAssertEqual(reopened.tracks.first(where: { $0.kind == .video })?.regions.map(\.start), [0, 2880])
        XCTAssertEqual(reopened.tracks.first(where: { $0.kind == .audio })?.regions.count, 1)
        XCTAssertEqual(reopened.tracks.first(where: { $0.kind == .instrument })?.placements.count, 2)
        XCTAssertEqual(reopened.subtitles.map(\.text), ["The water settles."])
        XCTAssertEqual(store.undoStack.count, 1)
        store.undo()
        XCTAssertEqual(store.project, base)
    }

    func testRefusesOccupiedCaptionsAndMismatchedMedia() throws {
        var base = Project()
        try Command.placeSubtitles([.init(start: 5, end: 10, text: "Existing cue")]).apply(to: &base)
        let media: [FilmStoryboard.Media] = [.init(picture: video(2), voice: nil), .init(picture: video(3), voice: nil)]
        XCTAssertThrowsError(try film.placement(in: base, at: 0, media: media, subtitles: true, score: false))
        XCTAssertNoThrow(try film.placement(in: base, at: 0, media: media, subtitles: false, score: false))
        XCTAssertThrowsError(try film.placement(in: base, at: 0, media: media.reversed().map { $0 }, subtitles: false, score: false))
    }

    @MainActor func testReuseFootageAndOffsetsSurviveReopen() async throws {
        let file = video(9)
        var original = Project(tempo: 120)
        try Command.addMedia(file).apply(to: &original)
        let media: [FilmStoryboard.Media] = [.init(picture: file, voice: nil, sourceSecond: 6),
                                             .init(picture: file, voice: nil, sourceSecond: 1)]
        let store = ProjectStore(project: original)
        try store.perform(film.placement(in: original, at: 1920, media: media, subtitles: false, score: false), title: "Edit")
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
        let track = try XCTUnwrap(reopened.tracks.first(where: { $0.kind == .video }))
        XCTAssertEqual(reopened.media.count, 1)
        XCTAssertEqual(track.regions.map(\.start), [1920, 5760])
        XCTAssertEqual(track.regions.map(\.offset), [6, 1].map { $0 * Int(MediaFile.videoTimeBase) })
        store.undo()
        XCTAssertEqual(store.project, original)
    }

    func testBoundsAndPortableScriptRoundTrip() throws {
        XCTAssertEqual(try FilmStoryboard.read(JSONEncoder().encode(film)), film)
        XCTAssertThrowsError(try FilmStoryboard.read(Data(repeating: 0, count: 32_769)))
        var wrong = film
        wrong.shots[0].durationSeconds = Int.max
        XCTAssertThrowsError(try wrong.validate())
        wrong.shots = Array(repeating: .init(title: "Shot", visual: "Ferry", narration: "", durationSeconds: 30), count: 5)
        XCTAssertThrowsError(try wrong.validate())
        XCTAssertThrowsError(try film.boundaries(in: Project(), startingAt: MusicalTime.maximumTick))
    }

    func testVoxelMaterialIsExplicitPerShotAndReopensAtTheSameFrame() throws {
        var board = film
        let material = FieldVoxelMaterial(surface: .copper, mixPercent: 70)
        board.shots[0].voxelMaterial = material
        let reopened = try FilmStoryboard.read(JSONEncoder().encode(board))
        XCTAssertEqual(reopened, board)
        let shot = reopened.shots[0]
        XCTAssertEqual(shot.visualSeed, 16_527_837_527_806_149_168)
        let frame = try XCTUnwrap(shot.voxelFrame(at: 47))
        XCTAssertEqual(frame.primary, .voxel)
        XCTAssertEqual(frame, FieldVoxel.studioFrame(seed: shot.visualSeed, frame: 47, fps: 24, material: material))
        XCTAssertNil(shot.voxelFrame(at: -1))
        XCTAssertNil(shot.voxelFrame(at: 48))
        XCTAssertNil(reopened.shots[1].voxelFrame(at: 0))
        board.shots[0].durationSeconds += 1
        board.shots[0].narration = "An extended voice take."
        XCTAssertEqual(board.shots[0].voxelFrame(at: 47), frame)
        board.shots[0].visual += " in winter"
        XCTAssertNotEqual(board.shots[0].visualSeed, shot.visualSeed)
        board.shots[0].voxelMaterial = nil
        XCTAssertNil(board.shots[0].voxelFrame(at: 0))
    }

    func testOldScriptsDoNotOptIntoVoxelsByKeywordAndInvalidMaterialIsRejected() throws {
        let legacy = #"{"title":"Test","continuity":"","shots":[{"title":"Port","visual":"Voxel coast","narration":"","durationSeconds":1}]}"#
        let old = try FilmStoryboard.read(Data(legacy.utf8))
        XCTAssertNil(old.shots[0].voxelMaterial)
        XCTAssertNil(old.shots[0].voxelFrame(at: 0))
        let data = try JSONEncoder().encode(old.shots[0])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["voxelMaterial"])
        for material in [#"{"surface":"unknown","mixPercent":70}"#, #"{"surface":"copper","mixPercent":101}"#] {
            let invalid = legacy.replacingOccurrences(of: #""visual":"#, with: #""voxelMaterial":\#(material),"visual":"#)
            XCTAssertThrowsError(try FilmStoryboard.read(Data(invalid.utf8)))
        }
    }

    /// Exercise the same one-second edit as the Apple decoder probe, including the loop seam.
    /// This samples the Swift projection directly. The Apple probe measures the encoded movie.
    func testMovingVoxelShotOnTheFlashGridAcrossARepeat() throws {
        let shot = FilmStoryboard.Shot(title: "Quay", visual: "Hold on the quay", narration: "Low tide.",
                                       durationSeconds: 1, voxelMaterial: .init(surface: .copper, mixPercent: 70))
        let side = VideoFlashCells.pixelsPerSide
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        var frames: [VideoFlashCells] = []
        func byte(_ value: Double) -> UInt8 { UInt8(clamping: Int((value * 255).rounded())) }
        for index in 0..<24 {
            let shown = try XCTUnwrap(shot.voxelFrame(at: index)).voxel
            for y in 0..<side {
                let v = 1 - (Double(y) + 0.5) / Double(side)
                for x in 0..<side {
                    let u = (Double(x) + 0.5) / Double(side)
                    let colour = FieldVoxel.colour(u: u, v: v, aspect: 16.0 / 9, shown: shown).encoded
                    let offset = 4 * (y * side + x)
                    pixels[offset] = byte(colour.blue)
                    pixels[offset + 1] = byte(colour.green)
                    pixels[offset + 2] = byte(colour.red)
                }
            }
            var cells = VideoFlashCells()
            XCTAssertTrue(pixels.withUnsafeBytes { cells.measure(bgra: $0, width: side, height: side, bytesPerRow: 4 * side) })
            frames.append(cells)
        }
        XCTAssertTrue(zip(frames[0].luminance, frames[23].luminance).contains { abs($0.0 - $0.1) > 0.001 })
        var gate = VideoFlashLimit()
        for i in 0..<48 {
            XCTAssertEqual(gate.next(time: Double(i) / 24, frame: frames[i % 24], blended: false), 1)
        }
    }
}
