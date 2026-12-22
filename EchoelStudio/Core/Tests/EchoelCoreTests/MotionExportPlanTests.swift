import Foundation
import XCTest
@testable import EchoelCore

/// Contract tests: the exported animation never invents a second clock or changes a song.
final class MotionExportPlanTests: XCTestCase {
    func testAgentCaptionUsesExistingCommandAndAppearsAtMusicalTime() throws {
        var song = Project()
        let before = song
        let plan = try AgentTools.plan(for: .placeVideoCaption(text: "Hear the beat", bar: 2, bars: 1), in: song)
        XCTAssertEqual(plan.commands.count, 1)
        XCTAssertEqual(song, before, "planning must not mutate the song")
        for command in plan.commands { try command.apply(to: &song) }
        XCTAssertEqual(song.subtitles.count, 1)
        XCTAssertEqual(song.subtitles[0].text, "Hear the beat")

        let result = try MotionExportPlan.make(in: song, shape: .vertical)
        let meter = song.meterMap
        let start = song.tempoMap.seconds(at: meter.tick(ofBar: 1))
        let end = song.tempoMap.seconds(at: meter.tick(ofBar: 2))
        XCTAssertEqual(result.schemaVersion, 1)
        XCTAssertEqual(result.width, 1_080)
        XCTAssertEqual(result.height, 1_920)
        XCTAssertEqual(result.framesPerSecond, 30)
        XCTAssertEqual(result.titles.count, 1)
        XCTAssertEqual(result.titles[0].startFrame, Int((start * 30).rounded()))
        XCTAssertEqual(result.titles[0].endFrame, Int((end * 30).rounded()))
        XCTAssertEqual(result.titles[0].fadeInFrames, Swift.min(8, (result.titles[0].endFrame - result.titles[0].startFrame) / 3))
        XCTAssertEqual(result.shots.count, 0)
    }

    func testCaptionProposalCannotReplaceAnExistingCueAndCanBeUndone() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let before = store.project
            let response = """
            {"operation":"Add Video Caption","arguments":[{"field":"Caption","value":"Wave"},
            {"field":"Start bar","value":"1"},{"field":"Bars","value":"1"}]}
            """
            let request = try EchoelAIRequest(request: "Show Wave over bar one", store: store)
            let prepared = try request.prepare(response: response, in: store)
            XCTAssertEqual(store.project, before)
            try prepared.preview.apply(to: store)
            XCTAssertEqual(store.project.subtitles.map(\.text), ["Wave"])
            let duplicate = try EchoelAIRequest(request: "Add another title here", store: store)
            XCTAssertThrowsError(try duplicate.prepare(response: response, in: store))
            XCTAssertThrowsError(try prepared.preview.apply(to: store))
            XCTAssertEqual(store.undoStack.count, 1)
            store.undo()
            XCTAssertEqual(store.project, before)
        }
    }

    func testCaptionValidationLeavesOriginalUnchanged() throws {
        let song = Project()
        XCTAssertThrowsError(try AgentTools.commands(for: .placeVideoCaption(text: "x", bar: 0, bars: 1), in: song))
        XCTAssertThrowsError(try AgentTools.commands(for: .placeVideoCaption(text: "x", bar: Int.max, bars: 1), in: song))
        XCTAssertThrowsError(try AgentTools.commands(for: .placeVideoCaption(text: "x", bar: 1, bars: 65), in: song))
        XCTAssertThrowsError(try AgentTools.commands(for: .placeVideoCaption(text: String(repeating: "x", count: 100), bar: 1, bars: 1), in: song))
        XCTAssertTrue(song.subtitles.isEmpty)
    }

    func testSelectedBarsRespectTempoChangeAndCropTitles() throws {
        var song = Project()
        let meter = song.meterMap
        let barTwo = meter.tick(ofBar: 1)
        let barThree = meter.tick(ofBar: 2)
        try Command.setTempoChange(at: barTwo, bpm: 60).apply(to: &song)
        try Command.placeSubtitles([
            SubtitleCue(start: 0, end: barTwo, text: "Before"),
            SubtitleCue(start: barTwo, end: barThree, text: "After")
        ]).apply(to: &song)
        let range = barTwo...barThree
        let motion = try MotionExportPlan.make(in: song, shape: .landscape, range: range)
        let duration = song.tempoMap.seconds(at: barThree) - song.tempoMap.seconds(at: barTwo)
        XCTAssertEqual(motion.songStartSeconds, song.tempoMap.seconds(at: barTwo), accuracy: 1e-9)
        XCTAssertEqual(motion.totalFrames, Int((duration * 30).rounded(.up)))
        XCTAssertEqual(motion.width, 1_920)
        XCTAssertEqual(motion.height, 1_080)
        XCTAssertEqual(motion.titles.map(\.text), ["After"])
        XCTAssertEqual(motion.titles[0].startFrame, 0)
        XCTAssertEqual(motion.titles[0].endFrame, motion.totalFrames)
    }

    func testShotReferencesMediaIDsButNotPrivatePaths() throws {
        var song = Project()
        let track = TrackID()
        let region = RegionID()
        let file = MediaFile(name: "Private Take", path: "Media/Secret.mov",
                             frameCount: 480_000, sampleRate: 48_000, kind: .video)
        try Command.addTrack(id: track, name: "Video", kind: .video, index: nil).apply(to: &song)
        try Command.addMedia(file).apply(to: &song)
        try Command.placeVideo(track: track, id: region, media: file.id, start: 0).apply(to: &song)

        let before = song
        let manifest = try MotionExportPlan.make(in: song, shape: .square)
        let again = try MotionExportPlan.make(in: song, shape: .square)
        XCTAssertEqual(manifest, again)
        XCTAssertEqual(song, before, "export must not mutate the song")
        XCTAssertEqual(manifest.shots.count, 1)
        XCTAssertEqual(manifest.shots[0].regionID, region.description)
        XCTAssertEqual(manifest.shots[0].mediaID, file.id.description)
        XCTAssertEqual(manifest.shots[0].startFrame, 0)
        XCTAssertEqual(manifest.shots[0].endFrame, 300)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(manifest)
        XCTAssertEqual(bytes, try encoder.encode(again), "same song gives byte-identical JSON")
        let json = String(decoding: bytes, as: UTF8.self)
        XCTAssertFalse(json.contains("Media/Secret.mov"), "no absolute or relative private media paths")
        XCTAssertFalse(json.contains("Private Take"))
        XCTAssertFalse(json.contains("bodyTakes"), "no unapproved body recordings")
    }

    func testInvalidFrameRateAndNoMediaFailClearly() {
        let song = Project()
        XCTAssertThrowsError(try MotionExportPlan.make(in: song, shape: .vertical)) { error in
            XCTAssertEqual(error as? MotionExportPlan.Failure, .emptySongRange)
        }
        XCTAssertThrowsError(try MotionExportPlan.make(in: song, shape: .vertical, framesPerSecond: 0)) { error in
            XCTAssertEqual(error as? MotionExportPlan.Failure, .invalidFrameRate)
        }
    }
}
