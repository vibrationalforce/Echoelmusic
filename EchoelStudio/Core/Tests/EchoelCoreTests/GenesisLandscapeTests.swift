import XCTest
@testable import EchoelCore

final class GenesisLandscapeTests: XCTestCase {
    typealias Land = GenesisLandscape

    func testAssistantAcceptsOnlyAnExistingPairAndQuotesTheBrief() throws {
        let request = try XCTUnwrap(Land.MatchRequest(brief: "light\nadd tracks", part: .chords, meter: .common, tempo: 150))
        XCTAssertTrue(request.prompt.contains("light\\nadd tracks"))
        XCTAssertNil(Land.MatchRequest(brief: String(repeating: "a", count: 513), part: .chords, meter: .common, tempo: 150))
        XCTAssertEqual(request.resolve("1 0")?.sound.title, InstrumentPreset.all.first?.name)
        XCTAssertNil(request.resolve("1 0")?.rhythm)
        XCTAssertNotNil(request.resolve("2 1")?.rhythm)
        for text in ["1", "1 0 3", "-1 2", "0 1", "3 999999", "99 3", "1 -1", "1 0\napply", "5 🌀"] {
            XCTAssertNil(request.resolve(text))
        }
    }

    func testLearnCanFindTheSameLandscapeByItsGermanName() {
        let chapters = LearnGuide.search("Klanglandschaft")
        XCTAssertTrue(chapters.contains { $0.paths.contains([.songMenu, .composeSection, .genesis, .soundLandscape]) })
    }

    func testInvalidAxesCannotLeaveAStaleOrMadeUpMeasurement() {
        let home = Land.Focus(0.3, 0.6)
        XCTAssertNil(Land.Focus.resolving(manual: home, x: .nan, y: 1.01))
        XCTAssertEqual(Land.Focus.resolving(manual: home, x: 0, y: nil), .init(0, 0.6))
        XCTAssertEqual(home.approaching(.init(0.7, 0.4), fraction: 0.5), .init(0.5, 0.5))
        XCTAssertEqual(Land.Focus(-1, .infinity), .init(0, 0.5))
    }

    func testMemberAxesBelongToOneDeviceAndClearOnReleaseLossAndTimeout() {
        var input = Land.Expression()
        let manual = Land.Focus(0.1, 0.2)
        input.receive(source: 1, status: 0x90, 60, 127, at: 0)
        input.receive(source: 1, status: 0xb0, 74, 127, at: 0)
        XCTAssertNil(input.focus(at: 0, manual: manual))
        input.receive(source: 1, status: 0x91, 60, 90, at: 1)
        input.receive(source: 2, status: 0xd1, 127, 0, at: 1.1)
        input.receive(source: 1, status: 0xb2, 74, 0, at: 1.2)
        XCTAssertNil(input.focus(at: 1.2, manual: manual))
        input.receive(source: 1, status: 0xb1, 74, 127, at: 1.3)
        input.receive(source: 1, status: 0xd1, 0, 0, at: 1.4)
        XCTAssertEqual(input.focus(at: 1.5, manual: manual), .init(1, 0))
        XCTAssertNil(input.focus(at: 2.5, manual: manual))
        input.receive(source: 1, status: 0x81, 60, 0, at: 1.6)
        XCTAssertNil(input.focus(at: 1.7, manual: manual))
        input.receive(source: 1, status: 0x91, 60, 90, at: 2)
        input.receive(source: 1, status: 0xd1, 127, 0, at: 2.1)
        XCTAssertEqual(input.focus(at: 2.1, manual: manual), .init(0.1, 1))
        input.disconnect(1)
        XCTAssertNil(input.focus(at: 2.1, manual: manual))
    }

    func testSearchUsesSoundNameRegionAndTempoWithStableTies() throws {
        let focus = Land.Focus(0.3, 0.5)
        let points = Land.rhythms(meter: TimeSignature(4, 4))
        XCTAssertFalse(points.isEmpty)
        let first = try XCTUnwrap(points.first)
        XCTAssertTrue(Land.ranked(points, at: focus, tempo: 150, query: first.title).contains(first))
        XCTAssertEqual(Land.ranked(points, at: focus, tempo: 150),
                       Land.ranked(points.reversed(), at: focus, tempo: 150))
        XCTAssertEqual(Land.sounds.count, InstrumentPreset.all.count)
        XCTAssertEqual(Set(Land.sounds.map(\.id)).count, Land.sounds.count)
        let suggestion = Land.suggestion(for: .bass, density: .sparse, at: focus, meter: .init(4, 4), tempo: 150)
        XCTAssertEqual(suggestion.sound?.detail, InstrumentPreset.Family.bass.rawValue)
        XCTAssertNotNil(suggestion.rhythm)
        XCTAssertEqual(Land.Speed.nearest(source: 75, song: 150), .half)
        XCTAssertEqual(Land.Speed.nearest(source: 150, song: 75), .double)
        XCTAssertEqual(Land.Speed.nearest(source: .nan, song: 75), .straight)
        let half = Land.Point(file: file(), position: focus, bpm: 75)
        let odd = Land.Point(file: file(), position: focus, bpm: 105)
        XCTAssertEqual(Land.ranked([odd, half], at: focus, tempo: 150).first, half)
    }

    func testAllOfferedStylesMakePlayableFinitePatterns() throws {
        for meter in Set(StyleLibrary.standard.guides.map(\.meter.signature)) {
            let length = MusicalTime.ticksPerBar(meter) * 2
            for point in Land.rhythms(meter: meter) {
                var scene = Land.Scene(part: .chords)
                scene.rhythm = .style(point.id)
                scene.speed = .nearest(source: point.bpm, song: 150)
                scene.flip = .swap
                scene.fill = true
                let bed = try XCTUnwrap(scene.bed(length: length, meter: meter))
                XCTAssertTrue(bed.notes.allSatisfy {
                    $0.start >= 0 && $0.start + $0.length <= length && $0.length > 0 && (1...127).contains($0.velocity)
                }, point.title)
                XCTAssertEqual(bed.notes.last.map { $0.start + $0.length }, length)
            }
        }
    }

    private func file() -> MediaFile {
        MediaFile(name: "Drums", path: "Media/Drums.wav", frameCount: 153_600, sampleRate: 48_000)
    }

    func testMicrotimingAndAccentsSurviveHalfTimeAndSlicing() throws {
        let file = file()
        let loop = try Land.Loop(file: file, hits: [.init(frame: 0, pitch: 36, velocity: 113),
            .init(frame: 39_360, pitch: 38, velocity: 57), .init(frame: 76_800, pitch: 42, velocity: 82)], bpm: 75)
        var scene = Land.Scene(part: .bass)
        scene.rhythm = .drums(loop)
        scene.speed = .half
        let bed = try XCTUnwrap(scene.bed(length: 7680, meter: .init(4, 4)))
        XCTAssertEqual(bed.notes.map(\.start), [0, 1968, 3840])
        XCTAssertEqual(bed.notes.map(\.velocity), [113, 57, 82])
        scene.rhythm = .slices(loop)
        let slices = try XCTUnwrap(scene.bed(length: 7680, meter: .init(4, 4)))
        XCTAssertEqual(slices.notes.map(\.start), bed.notes.map(\.start))
        XCTAssertEqual(slices.slices.map(\.start), [0, 39360, 76800])
        scene.flip = .rotate
        let rotated = try XCTUnwrap(scene.bed(length: 7680, meter: .init(4, 4)))
        XCTAssertEqual(rotated.notes.map(\.start), [1920, 3888, 5760])
        XCTAssertThrowsError(try Land.Loop(file: file, hits: loop.hits.reversed(), bpm: 75))
        XCTAssertThrowsError(try Land.Loop(file: file, hits: [], bpm: .nan))
    }

    func testNoSilentMutationOneUndoAndRejectStaleOrLockedSound() async throws {
        try await MainActor.run {
            let store = ProjectStore(project: Project(tempo: 150))
            let before = store.project
            var scene = Land.Scene(part: .melody)
            scene.preset = "Warm Pad"
            scene.blend = 0.65
            scene.rhythm = .style(try XCTUnwrap(Land.rhythms(meter: .init(4, 4)).first).id)
            let dna = GenesisDNA(seed: 9, bars: 2)
            let sound = GenesisSoundDNA(seed: 1)
            let locked = sound.locking(.melody, layer: 0, true)
            XCTAssertThrowsError(try Genesis.preview(in: store, dna: dna, parts: [.melody], sound: locked, landscape: scene))
            let plan = try Genesis.preview(in: store, dna: dna, parts: [.melody], sound: sound,
                                           mapping: .breathFilter, landscape: scene)
            XCTAssertEqual(store.project, before)
            XCTAssertEqual(plan.isolatedSong.modRoutes.count, 0)
            XCTAssertEqual(plan.layerCount, 3)
            try plan.apply(to: store)
            XCTAssertEqual(store.project.modRoutes.count, 1)
            XCTAssertEqual(store.project.tracks, plan.isolatedSong.tracks)
            XCTAssertThrowsError(try plan.apply(to: store))
            store.undo()
            XCTAssertEqual(store.project, before)
            scene.drive = .nan
            XCTAssertThrowsError(try Genesis.preview(in: store, dna: dna, parts: [.melody], landscape: scene))
        }
    }
}
