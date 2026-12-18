import XCTest
@testable import EchoelCore

final class WorldKitTests: XCTestCase {
    private static func kit() throws -> WorldKit {
        let voices = (0..<8).map { [Float](repeating: 0.13, count: 100 + $0) }
        return try WorldKit(samples: voices)
    }

    private static func pattern() -> Clip {
        let hits = (0..<8).map { (index: Int) -> Note in
            Note(pitch: 60 + index, velocity: 95 + index, start: Tick(index * 240), length: 180)
        }
        return Clip(name: "Eight strokes", length: 3_360, notes: hits)
    }

    private static func install(_ clip: Clip, id: TrackID, effects: Bool = true) throws -> [Command] {
        let kit = try Self.kit()
        let media = MediaID()
        let file = MediaFile(id: media, name: "Strokes", path: WorldKit.path(audio: media), frameCount: kit.samples.count,
                             sampleRate: WorldKit.sampleRate)
        return try WorldKit.commands(file: file, slices: kit.slices, clip: clip, at: 960, track: id,
                                     body: effects, spatial: effects, expression: effects)
    }

    func testUnequalVoiceLengthsBecomeExactFrameOffsetsAndRejectBrokenBanks() throws {
        let bank = try Self.kit()
        XCTAssertEqual(bank.slices.map(\.start), [0, 100, 201, 303, 406, 510, 615, 721])
        XCTAssertEqual(bank.samples.count, 828)
        XCTAssertThrowsError(try WorldKit(samples: []))
        for bad: [Float] in [[], [.nan], [0, .infinity], [1.01], [0, 0]] {
            var voices = [[Float]](repeating: [0.2, 0.1], count: 8)
            voices[2] = bad
            XCTAssertThrowsError(try WorldKit(samples: voices))
        }
    }

    @MainActor func testInstallIsOneUndoAndReopensWithExpressionAndMotionAtTheChosenTick() async throws {
        let existing = Track(name: "Keep me", kind: .instrument)
        let before = Project(tempo: 150, tracks: [existing])
        let store = ProjectStore(project: before)
        let id = TrackID(), source = Self.pattern()
        try store.perform(Self.install(source, id: id), title: "Keep")
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
        XCTAssertEqual(reopened, store.project)
        XCTAssertEqual(reopened.tracks.first, existing)
        XCTAssertEqual(reopened.timeSignature, .common)
        XCTAssertEqual(reopened.tempo, 150)
        let track = try XCTUnwrap(reopened.track(id))
        let clip = try XCTUnwrap(track.clips.first)
        XCTAssertEqual(clip.id, source.id)
        XCTAssertEqual(clip.length, source.length)
        XCTAssertEqual(clip.notes.map(\.pitch), Array(36...43))
        XCTAssertEqual(clip.notes.map(\.velocity), source.notes.map(\.velocity))
        XCTAssertEqual(clip.notes.map(\.start), source.notes.map(\.start))
        XCTAssertEqual(track.instrument.device, .sampler)
        XCTAssertTrue(WorldKit.isExpressive(track: track, in: reopened))
        var unrelated = reopened
        unrelated.media[0].path = WorldKit.path(audio: MediaID())
        XCTAssertFalse(WorldKit.isExpressive(track: track, in: unrelated))
        XCTAssertEqual(track.instrument.sample, reopened.media.first?.id)
        XCTAssertEqual(track.instrument.slices, try Self.kit().slices)
        XCTAssertEqual(track.instrument.values[SynthParameter.samplerMode.key.rawValue], 1)
        XCTAssertEqual(track.placements.first?.start, 960)
        let lane = try XCTUnwrap(PlaybackPlan(compiling: reopened).tracks.first { $0.track == id })
        XCTAssertEqual(lane.events.first?.tick, 960)
        XCTAssertTrue(lane.events.contains { if case .notePitchBend = $0.kind { return true }; return false })
        XCTAssertNil(clip.notes.first(where: { $0.pitch == 41 })?.pitchBends)
        let first = try XCTUnwrap(clip.notes.first?.pitchBends)
        XCTAssertGreaterThan(try XCTUnwrap(first.first?.value), 0x8000_0000)
        XCTAssertEqual(first.last?.value, 0x8000_0000)
        let home = reopened.spatialPosition(of: track, at: 960)
        XCTAssertNotNil(track.spatialObject)
        XCTAssertNotEqual(reopened.spatialPosition(of: track, at: 1_800), home)
        XCTAssertEqual(reopened.spatialPosition(of: track, at: 4_320), home)
        XCTAssertEqual(reopened.automation(for: .pan(id))?.value(at: 4_320), 0)
        let route = try XCTUnwrap(reopened.modRoutes.first)
        XCTAssertEqual(route.source, .breath)
        XCTAssertEqual(route.target, .volume(id))
        let target = try XCTUnwrap(reopened.descriptor(for: route.target))
        let base = target.normalized(track.mixer.volumeDB)
        let missing = try Modulation.value(of: route.target, base: base, routes: reopened.modRoutes,
                                           sources: [:], targets: [route.target])
        let full = try Modulation.value(of: route.target, base: base, routes: reopened.modRoutes,
                                        sources: [.breath: 1], targets: [route.target])
        XCTAssertEqual(missing, base)
        XCTAssertGreaterThan(full, base)
        XCTAssertLessThan(target.value(forNormalized: full), 0)
        XCTAssertTrue(reopened.bodyTakes.isEmpty)
        store.undo()
        XCTAssertEqual(store.project, before)
        XCTAssertFalse(store.canUndo)
        store.redo()
        XCTAssertEqual(store.project, reopened)
    }

    func testReuseNeedsNoNewFileAndLeavesTheEditedKitAndSongClockAlone() throws {
        var song = Project()
        let id = TrackID(), source = Self.pattern()
        for change in try Self.install(source, id: id, effects: false) { try change.apply(to: &song) }
        XCTAssertEqual(song.formatVersion, Project.baselineFormatVersion)
        XCTAssertTrue(song.modRoutes.isEmpty)
        XCTAssertTrue(song.automation.isEmpty)
        let track = try XCTUnwrap(song.track(id))
        let end: Tick = 960 + source.length
        XCTAssertThrowsError(try WorldKit.append(clip: source, at: end - 1, to: track, expression: false))
        XCTAssertThrowsError(try WorldKit.append(clip: source, at: .max, to: track, expression: false))
        let changes = try WorldKit.append(clip: source, at: end, to: track, expression: true)
        for change in changes { try change.apply(to: &song) }
        let edited = try XCTUnwrap(song.track(id))
        XCTAssertEqual(edited.instrument, track.instrument)
        XCTAssertEqual(edited.clips.count, 2)
        XCTAssertNotEqual(edited.clips.last?.id, source.id)
        XCTAssertEqual(edited.placements.last?.start, end)
        XCTAssertEqual(song.media.count, 1)
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(song)), song)
    }

    func testBadInputCannotAliasToTheWrongPadOrUseAMissingVoice() throws {
        var bad = Self.pattern()
        bad.notes[0].pitch = Int.min
        XCTAssertThrowsError(try WorldKit.padClip(bad, expression: true))
        let media = MediaID()
        let file = MediaFile(id: media, name: "Kit", path: WorldKit.path(audio: media), frameCount: 721, sampleRate: 48_000)
        let bank = try Self.kit()
        XCTAssertThrowsError(try WorldKit.commands(file: file, slices: bank.slices, clip: Self.pattern(), at: 0,
                                                   track: TrackID(), body: true, spatial: true, expression: true))
        XCTAssertFalse(WorldKit.canAppend(to: Track(name: "Existing synth", kind: .instrument)))
    }

    @MainActor func testFullRoutingTableRollsBackTrackClipMediaAndAutomationTogether() async throws {
        let routes = (0..<Modulation.routeLimit).map { _ in
            ModulationRoute(source: .lfo1, target: .masterPan, depth: 0.01)
        }
        let before = Project(modRoutes: routes)
        let store = ProjectStore(project: before)
        let changes = try Self.install(Self.pattern(), id: TrackID())
        XCTAssertThrowsError(try store.perform(changes, title: "Install"))
        XCTAssertEqual(store.project, before)
        XCTAssertFalse(store.canUndo)
    }
}
