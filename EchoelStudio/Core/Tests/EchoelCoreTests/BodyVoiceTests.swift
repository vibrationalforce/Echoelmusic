import XCTest
@testable import EchoelCore

/// The Body voice (W12): a track the keys play and the body shapes through ordinary routes, silent
/// until switched on, shaped only by what a body source measures.
final class BodyVoiceTests: XCTestCase {
    private func apply(_ commands: [Command], to project: inout Project) throws {
        for command in commands { try command.apply(to: &project) }
    }

    private func switched(_ on: Bool, _ project: inout Project) throws {
        let change = try XCTUnwrap(BodyVoice.switching(on, in: project))
        try apply(change.commands, to: &project)
    }

    func testTheSwitchAddsTheBodyTrackOnceWithItsSoundAndRoutes() throws {
        var project = try StarterProject.empty.project()
        XCTAssertFalse(BodyVoice.isOn(in: project), "silent until switched on")
        XCTAssertNil(BodyVoice.switching(false, in: project), "off is where it stands")
        try switched(true, &project)
        XCTAssertTrue(BodyVoice.isOn(in: project))
        let voice = try XCTUnwrap(BodyVoice.track(in: project))
        XCTAssertEqual(voice.kind, .instrument)
        XCTAssertEqual(voice.instrument.device, .synth)
        XCTAssertEqual(voice.instrument.preset, BodyVoice.presetName)
        let engine = Int(voice.instrument.value(.engine).rounded())
        XCTAssertEqual(SynthParameter.engine.choices[engine], BodyVoice.engineName)
        XCTAssertEqual(voice.instrument.value(.character), BodyVoice.character)
        let routes = project.modRoutes.filter { $0.target.owner == .track(voice.id) }
        XCTAssertEqual(routes.count, BodyVoice.routes.count)
        for route in BodyVoice.routes {
            XCTAssertTrue(routes.contains { $0.source == route.source && $0.target.key == route.parameter.key
                                                && $0.depth == route.depth && $0.polarity == route.polarity && $0.enabled })
        }
        XCTAssertNil(BodyVoice.switching(true, in: project), "on is where it stands")
        XCTAssertEqual(project.tracks.filter { $0.name == BodyVoice.trackName }.count, 1)
    }

    func testOffMutesTheVoiceAndOnBringsItBackWithoutASecondTrack() throws {
        var project = try StarterProject.empty.project()
        try switched(true, &project)
        let routes = project.modRoutes
        try switched(false, &project)
        XCTAssertFalse(BodyVoice.isOn(in: project))
        XCTAssertEqual(BodyVoice.track(in: project)?.mixer.isMuted, true)
        XCTAssertEqual(project.modRoutes, routes, "muted, the voice keeps its routes")
        try switched(true, &project)
        XCTAssertTrue(BodyVoice.isOn(in: project))
        XCTAssertEqual(project.tracks.filter { $0.name == BodyVoice.trackName }.count, 1)
        XCTAssertEqual(project.modRoutes, routes)
    }

    /// Only what a body source measures moves the voice — the pulse, HRV, coherence and the breath
    /// the strap and the camera carry — and every route passes the song's own checks.
    func testEveryRouteFollowsAMeasuredSourceAndPassesTheSongsChecks() throws {
        let measured: Set<ModulationSource> = [.heartRate, .hrv, .coherence, .breath]
        XCTAssertTrue(BodyVoice.routes.allSatisfy { measured.contains($0.source) })
        var project = try StarterProject.empty.project()
        try switched(true, &project)
        XCTAssertNoThrow(try project.validate())
        let targets = Set(project.parameters.map(\.address))
        XCTAssertNoThrow(try Modulation.validate(project.modRoutes, targets: targets))
        let voice = try XCTUnwrap(BodyVoice.track(in: project))
        let vibrato = ParameterAddress(.track(voice.id), SynthParameter.vibrato.key)
        let slow = try Modulation.value(of: vibrato, base: 0, routes: project.modRoutes,
                                        sources: [.heartRate: 0.15], targets: targets)
        let fast = try Modulation.value(of: vibrato, base: 0, routes: project.modRoutes,
                                        sources: [.heartRate: 0.4], targets: targets)
        XCTAssertGreaterThan(fast, slow, "a faster pulse, a deeper vibrato")
        let unmeasured = try Modulation.value(of: vibrato, base: 0, routes: project.modRoutes,
                                              sources: [:], targets: targets)
        XCTAssertEqual(unmeasured, 0, "nothing measured, nothing moves")
    }

    /// The breath swells the voice's level both ways around where its sound sets it: up with a
    /// breath in, down with a breath out, never to silence, and exactly where it was while no
    /// breath is measured.
    func testTheBreathSwellsTheLevelAroundWhereTheSoundSetsIt() throws {
        var project = try StarterProject.empty.project()
        try switched(true, &project)
        let voice = try XCTUnwrap(BodyVoice.track(in: project))
        let level = ParameterAddress(.track(voice.id), SynthParameter.level.key)
        let descriptor = try XCTUnwrap(project.descriptor(for: level))
        let base = descriptor.normalized(voice.instrument.value(.level))
        let targets = Set(project.parameters.map(\.address))
        func moved(_ sources: [ModulationSource: Double]) throws -> Double {
            try Modulation.value(of: level, base: base, routes: project.modRoutes, sources: sources, targets: targets)
        }
        XCTAssertGreaterThan(try moved([.breath: 1]), base, "the top of a breath in, louder")
        XCTAssertLessThan(try moved([.breath: 0]), base, "the bottom of a breath out, softer")
        XCTAssertGreaterThan(try moved([.breath: 0]), 0, "a swell, not a gate")
        XCTAssertEqual(try moved([.breath: 0.5]), base, accuracy: 1e-12, "half way, where the sound sets it")
        XCTAssertEqual(try moved([:]), base, "no breath measured, the level as it is")
    }

    /// A song whose Body voice was made before the breath had a route keeps the routes it has:
    /// switching the voice off and on adds none.
    func testAVoiceMadeBeforeTheBreathKeepsItsRoutes() throws {
        var project = try StarterProject.empty.project()
        try switched(true, &project)
        let breath = try XCTUnwrap(project.modRoutes.first { $0.source == .breath })
        try Command.removeModRoute(breath.id).apply(to: &project)
        let earlier = project.modRoutes
        try switched(false, &project)
        try switched(true, &project)
        XCTAssertEqual(project.modRoutes, earlier)
        XCTAssertFalse(project.modRoutes.contains { $0.source == .breath })
    }

    func testBreathTextureIsOptInOneUndoAndKeepsExistingBodyRoutes() async throws {
        var song = try StarterProject.empty.project()
        try switched(true, &song)
        let baseline = song
        try await MainActor.run {
            let store = ProjectStore(project: baseline)
            XCTAssertEqual(BodyVoice.breathTextureStatus(in: store.project), .available)
            let command = try XCTUnwrap(BodyVoice.addingBreathTexture(in: store.project))
            XCTAssertEqual(store.project, baseline)
            try store.perform([command], title: "Add Breath Texture")
            let voice = try XCTUnwrap(BodyVoice.track(in: store.project))
            let cutoff = ParameterAddress(.track(voice.id), SynthParameter.cutoff.key)
            let routes = store.project.modRoutes
            let targets = Set(store.project.parameters.map(\.address))
            func filtered(_ breath: Double?) throws -> Double {
                var readings: [ModulationSource: Double] = [.coherence: 0.2]
                readings[.breath] = breath
                return try Modulation.value(of: cutoff, base: 0.4, routes: routes, sources: readings, targets: targets)
            }
            let unmeasured = try filtered(nil)
            XCTAssertEqual(try filtered(.nan), unmeasured)
            XCTAssertEqual(try filtered(0), unmeasured)
            XCTAssertEqual(try filtered(1) - unmeasured, BodyVoice.breathTextureDepth, accuracy: 1e-12)
            XCTAssertLessThan(try filtered(0.5) - unmeasured, BodyVoice.breathTextureDepth / 2)
            XCTAssertEqual(BodyVoice.breathTextureStatus(in: store.project), .alreadyRouted)
            XCTAssertNil(BodyVoice.addingBreathTexture(in: store.project))
            try store.project.validate()
            store.undo()
            XCTAssertEqual(store.project, baseline)
        }
    }

    func testBreathTextureDoesNotReplaceDisabledArtistMappingOrMakeATrack() throws {
        var project = try StarterProject.empty.project()
        XCTAssertEqual(BodyVoice.breathTextureStatus(in: project), .noSynthVoice)
        XCTAssertNil(BodyVoice.addingBreathTexture(in: project))
        try switched(true, &project)
        let voice = try XCTUnwrap(BodyVoice.track(in: project))
        let custom = ModulationRoute(source: .breath, target: ParameterAddress(.track(voice.id), SynthParameter.cutoff.key),
                                     depth: -0.5, polarity: .bipolar, enabled: false)
        try Command.setModRoute(custom).apply(to: &project)
        XCTAssertEqual(BodyVoice.breathTextureStatus(in: project), .alreadyRouted)
        XCTAssertNil(BodyVoice.addingBreathTexture(in: project))
        XCTAssertEqual(project.modRoutes.first(where: { $0.id == custom.id }), custom)
    }

    func testTextureReturnsToStoredCutoffOnExpiredReadingAndRecoversOnFreshInput() throws {
        var project = try StarterProject.empty.project()
        try switched(true, &project)
        try XCTUnwrap(BodyVoice.addingBreathTexture(in: project)).apply(to: &project)
        let voice = try XCTUnwrap(BodyVoice.track(in: project))
        let cutoff = ParameterAddress(.track(voice.id), SynthParameter.cutoff.key)
        let targets = Set(project.parameters.map(\.address))
        var signal = BodyChannel(maximumAgeMilliseconds: 500, minimumQuality: 0.7)
        _ = try signal.step(.start(.ble, .granted), at: 0)
        let epoch = signal.epoch
        func sample(_ value: Double, quality: Double, time: Int64) -> BodyChannel.Event {
            .sample(.init(source: .ble, epoch: epoch, sequence: time,
                          capturedMilliseconds: time, value: value, quality: quality))
        }
        func moved(_ reading: Double?) throws -> Double {
            try Modulation.value(of: cutoff, base: 0.4, routes: project.modRoutes,
                                 sources: reading.map { [.breath: $0] } ?? [:], targets: targets)
        }
        XCTAssertEqual(try moved(signal.step(sample(1, quality: 0.3, time: 100), at: 100).value), 0.4)
        XCTAssertGreaterThan(try moved(signal.step(sample(1, quality: 0.9, time: 200), at: 200).value), 0.4)
        XCTAssertEqual(try moved(signal.freshValue(at: 701)), 0.4)
        XCTAssertEqual(try moved(signal.step(.tick, at: 701).value), 0.4)
        XCTAssertGreaterThan(try moved(signal.step(sample(1, quality: 0.9, time: 702), at: 702).value), 0.4)
    }

    func testAFullSongHasNoRoomForTheVoice() throws {
        var project = Project()
        for index in 0..<Track.limit(for: .instrument) {
            try Command.addTrack(id: TrackID(), name: "Track \(index + 1)", kind: .instrument, index: nil)
                .apply(to: &project)
        }
        XCTAssertFalse(BodyVoice.hasRoom(in: project))
        let change = try XCTUnwrap(BodyVoice.switching(true, in: project))
        var draft = project
        XCTAssertThrowsError(try apply(change.commands, to: &draft))
        XCTAssertTrue(BodyVoice.hasRoom(in: try StarterProject.empty.project()))
    }
}
