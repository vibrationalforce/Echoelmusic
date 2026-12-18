import XCTest
@testable import EchoelCore

final class VideoPadEffectsTests: XCTestCase {
    private func song() throws -> (Project, TrackID) {
        var song = Project(tempo: 150)
        let video = MediaFile(name: "Room", path: "Media/Room.mov", frameCount: 48_000,
                              sampleRate: 48_000, kind: .video)
        try Command.addMedia(video).apply(to: &song)
        let id = MediaID()
        let audio = MediaFile(id: id, name: "Room", path: VideoPadPlan.path(source: video.id, audio: id),
                              frameCount: 48_000, sampleRate: 48_000)
        let plan = try XCTUnwrap(VideoPadPlan.Pending(source: video, track: nil, in: song, documentGeneration: 0))
        let commands = try XCTUnwrap(plan.commands(in: song, documentGeneration: 0, audio: audio,
                                                    slices: [SampleSlice(start: 0)]))
        for command in commands { try command.apply(to: &song) }
        return (song, plan.trackID)
    }

    func testDubUsesPlayheadTempoAndGlassUsesSongPitch() throws {
        var song = Project(tempo: 150, tempoChanges: [.init(tick: 960, bpm: 120)])
        song.context = MusicalContext(root: 9, concertPitch: 432)
        let dub = VideoPadEffects.dub
        let first = try dub.stages(in: song, at: 0)
        let next = try dub.stages(in: song, at: 960)
        XCTAssertEqual(first.first?.settings["time"], 0.3)
        XCTAssertEqual(next.first?.settings["time"], 0.375)
        let glass = try VideoPadEffects.glass.stages(in: song, at: 0)
        XCTAssertEqual(glass.first?.settings["frequency"], 216)
        song.tempo = .nan
        XCTAssertThrowsError(try dub.stages(in: song, at: 0))
        XCTAssertThrowsError(try dub.stages(in: Project(), at: .min))
    }

    func testDepthKeepsDryPathAndDoesNotRaiseFeedback() throws {
        for style in VideoPadEffects.allCases {
            for tempo in [Tempo.range.lowerBound, 150, Tempo.range.upperBound] {
                let stages = try style.stages(in: Project(tempo: tempo), at: 0)
                XCTAssertEqual(stages.count, 2)
                var dry: Float = 1
                for stage in stages {
                    XCTAssertEqual(stage.mix(at: 0), 0)
                    XCTAssertEqual(stage.mix(at: .nan), 0)
                    XCTAssertEqual(stage.mix(at: 3), stage.mix(at: 1))
                    XCTAssertEqual(stage.mix(at: 0.5), 0.5 * stage.mix(at: 1))
                    XCTAssertLessThanOrEqual(stage.settings["feedback"] ?? 0, 0.4)
                    dry *= 1 - stage.mix(at: 1)
                }
                XCTAssertGreaterThan(dry, 0.5)
            }
        }
    }

    func testAppendUndoReloadAndRefusalLeaveEarlierInsertAlone() async throws {
        let (base, track) = try song()
        var song = base
        let first = InsertID()
        try Command.addInsert(track: track, id: first, plugin: StandardEffect.delay.component, index: nil).apply(to: &song)
        try Command.setInsertBypass(track: track, first, true).apply(to: &song)
        let original = song
        try await MainActor.run {
            let store = ProjectStore(project: original)
            let sample = try XCTUnwrap(original.track(track)?.instrument.sample)
            func encode(_ values: [String: Float], _ effect: StandardEffect) -> Data? {
                try? JSONEncoder().encode(values)
            }
            let style = VideoPadEffects.dub
            XCTAssertThrowsError(try style.append(to: track, sample: sample, at: 0, in: store) { values, effect in
                effect == .reverb ? nil : encode(values, effect)
            })
            XCTAssertThrowsError(try style.append(to: track, sample: MediaID(), at: 0, in: store, encode: encode))
            XCTAssertEqual(store.project, original)
            XCTAssertFalse(store.canUndo)
            let rack = try style.append(to: track, sample: sample, at: 0, in: store, encode: encode)
            XCTAssertEqual(store.undoStack.count, 1)
            let reopened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            let inserts = try XCTUnwrap(reopened.track(track)?.inserts)
            XCTAssertEqual(inserts.first, original.track(track)?.inserts.first)
            XCTAssertEqual(inserts.dropFirst().map(\.id), rack.map(\.id))
            XCTAssertEqual(rack.map(\.effect), [.delay, .reverb])
            XCTAssertTrue(inserts.dropFirst().allSatisfy { $0.state != nil })
            store.undo()
            XCTAssertEqual(store.project, original)
            store.redo()
            XCTAssertEqual(store.project, reopened)
            for _ in inserts.count..<(Insert.maximumPerTrack - 1) {
                try store.perform(.addInsert(track: track, id: InsertID(), plugin: StandardEffect.chorus.component, index: nil))
            }
            let before = store.project
            XCTAssertThrowsError(try style.append(to: track, sample: sample, at: 0, in: store, encode: encode))
            XCTAssertEqual(store.project, before)
        }
    }
}
