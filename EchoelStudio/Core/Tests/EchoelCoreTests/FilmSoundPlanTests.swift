import EchoelCore
import XCTest

final class FilmSoundPlanTests: XCTestCase {
    private let file = MediaFile(name: "Wind", path: "Media/wind.wav", frameCount: 48_000, sampleRate: 48_000)
    private func event(_ time: Double, _ anchor: Double = 0.28, kind: FilmSoundKind = .whoosh) -> FilmSoundPlan.Event {
        .init(cue: .init(seconds: time, kind: kind, strength: 1), file: file, anchor: anchor, peak: 0.5)
    }

    @MainActor func testTimedAcrossTempoChangeUndoReopenAndReuse() async throws {
        var song = Project(tempo: 150)
        try Command.setTempoChange(at: 1920, bpm: 73).apply(to: &song)
        try Command.addMedia(file).apply(to: &song)
        try Command.placeSubtitles([.init(start: 0, end: 100, text: "Harbour")]).apply(to: &song)
        let events = [event(0.03), event(1.46), event(5.1001001, kind: .chime)]
        let plan = try FilmSoundPlan.arrange(events, in: song, targetDB: -18, protectCaptions: true, beatGrid: false)
        XCTAssertEqual(plan[0].offset, 12_000)
        XCTAssertEqual(plan[0].gainDB, plan[1].gainDB - 6, accuracy: 1e-10)
        for item in plan {
            let actual = song.tempoMap.seconds(at: item.start) + 0.28 - Double(item.offset) / file.sampleRate
            XCTAssertEqual(actual, item.cue.seconds, accuracy: 1 / file.sampleRate)
        }
        let store = ProjectStore(project: song)
        try store.perform(FilmSoundPlan.commands(plan, in: song, spatial: true), title: "Sound effects")
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
        XCTAssertEqual(reopened.media.count, 1)
        XCTAssertEqual(reopened.tracks.filter { $0.spatialObject != nil }.count, 2)
        XCTAssertEqual(reopened.tracks.flatMap(\.regions).count, 3)
        XCTAssertEqual(store.undoStack.count, 1)
        store.undo()
        XCTAssertEqual(store.project, song)
    }

    func testAddingOneSourceOnceAndKeepingOverlapBelowCeiling() throws {
        var song = Project(tempo: 120)
        let plan = try FilmSoundPlan.arrange(Array(repeating: event(0.24), count: 8), in: song,
                                             targetDB: -9, protectCaptions: false, beatGrid: true)
        XCTAssertEqual(plan[0].cue.seconds, 0.25, accuracy: 1e-8)
        XCTAssertLessThanOrEqual(plan.reduce(0.0) { $0 + 0.5 * pow(10, $1.gainDB / 20) }, 0.708)
        for command in try FilmSoundPlan.commands(plan, in: song, spatial: false) { try command.apply(to: &song) }
        XCTAssertEqual(song.media, [file])
        XCTAssertEqual(song.tracks.flatMap(\.regions).count, 8)
    }

    func testRejectsDamagedOrUnboundedPlans() {
        for events in [[], [event(-1)], [event(.infinity)], [event(1, .nan)], [event(1, 1)],
                       Array(repeating: event(1), count: 25)] {
            XCTAssertThrowsError(try FilmSoundPlan.arrange(events, in: Project(), targetDB: -12,
                                                           protectCaptions: false, beatGrid: false))
        }
    }
}
