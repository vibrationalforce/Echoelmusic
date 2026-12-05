import EchoelCore
import EchoelKernels
import XCTest
@testable import EchoelEngine

/// An insert that reads a level, as Echoel's Envelope Follower does: `level` is what it read last.
private final class LevelInsert: HostedProcessor, @unchecked Sendable {
    let sampleRate: Double
    let isBypassed: Bool
    let insert: InsertID? = nil
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    var measures = false
    var level: Double?
    init(sampleRate: Double, level: Double?, isBypassed: Bool = false) {
        self.sampleRate = sampleRate
        self.level = level
        self.isBypassed = isBypassed
    }
    var modulationLevel: Double? { level }
    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}
    func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        if measures {
            for index in 0..<frames { level = max(level ?? 0, Double(abs(left[index]))) }
        }
    }
}

/// A route moves a track's or the master's fader and pan as a lane does (W2 E2/E3): exactly the
/// stored value while the source is absent, along the control's travel while it is measured,
/// and in an offline render, which passes no inputs, only the song clock (`lfo.1`) moves it.
final class MixModulationTests: XCTestCase {
    private let rate = 48_000.0

    private func song(_ routes: (TrackID) -> [ModulationRoute]) throws -> (Project, TrackID) {
        var project = Project()
        let keys = TrackID()
        try Command.addTrack(id: keys, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        for route in routes(keys) { try Command.setModRoute(route).apply(to: &project) }
        return (project, keys)
    }

    private func snapshot(_ project: Project, inputs: ModulationInputs?, effects: [TrackID: [any HostedProcessor]] = [:],
                          masterEffects: [any HostedProcessor] = []) -> EngineSnapshot {
        var slots = SlotAssigner(capacity: EngineCore(sampleRate: rate).slotCapacity)
        slots.update(for: project)
        return EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                              sampleRate: rate, generation: 1, effects: effects, masterEffects: masterEffects,
                              modulation: inputs)
    }

    func testTheEnvelopeFollowerMovesTheFaderLiveAndInAnExport() throws {
        let (project, keys) = try song { [ModulationRoute(source: .envelope1, target: .volume($0), depth: -1)] }
        let follower = LevelInsert(sampleRate: rate, level: 0)
        // An export passes no inputs: the follower reads the sound, so it moves the fader there too.
        for inputs in [ModulationInputs(), nil] {
            let lane = try XCTUnwrap(snapshot(project, inputs: inputs, effects: [keys: [follower]]).lanes.first)
            let mix = try XCTUnwrap(lane.mix, "a route from the follower moves the track's gains")
            follower.level = 0
            XCTAssertEqual(mix.gains(at: 0).0, lane.gainLeft, accuracy: 1e-6, "silence leaves the fader")
            follower.level = 1
            XCTAssertEqual(mix.gains(at: 0).0, 0, accuracy: 1e-6, "a full level, full depth down, closes it")
            follower.level = .nan
            XCTAssertEqual(mix.gains(at: 0).0, lane.gainLeft, accuracy: 1e-6, "a level that is no number adds nothing")
        }
    }

    func testWithoutAFollowerTheRouteDoesNotCompile() throws {
        let (project, keys) = try song { [ModulationRoute(source: .envelope1, target: .volume($0), depth: -1)] }
        XCTAssertNil(snapshot(project, inputs: ModulationInputs()).lanes.first?.mix)
        // A bypassed follower is skipped by the engine, so its level would stand still: it reads nothing.
        let bypassed = LevelInsert(sampleRate: rate, level: 1, isBypassed: true)
        XCTAssertNil(snapshot(project, inputs: ModulationInputs(), effects: [keys: [bypassed]]).lanes.first?.mix)
        // Any other insert reads no level.
        let other = LevelInsert(sampleRate: rate, level: nil)
        XCTAssertNil(snapshot(project, inputs: ModulationInputs(), effects: [keys: [other]]).lanes.first?.mix)
    }

    func testTheFirstFollowerInSongOrderIsTheOneRead() throws {
        var (project, keys) = try song { _ in [ModulationRoute(source: .envelope1, target: .masterVolume, depth: -1)] }
        let bass = TrackID()
        try Command.addTrack(id: bass, name: "Bass", kind: .instrument, index: nil).apply(to: &project)
        let first = LevelInsert(sampleRate: rate, level: 1)
        let second = LevelInsert(sampleRate: rate, level: 0)
        let master = LevelInsert(sampleRate: rate, level: 0)
        let routes = try XCTUnwrap(MixModulation(.masterVolume, in: project, inputs: nil, follower: first))
        XCTAssertLessThan(routes.value(0), -100, "a full level, full depth down, takes the master to the fader's floor")
        let picked = snapshot(project, inputs: nil, effects: [bass: [second], keys: [LevelInsert(sampleRate: rate, level: nil), first]],
                              masterEffects: [master])
        XCTAssertTrue(picked.lanes.first?.mix?.master?.volumeRoutes?.follower === first, "the Keys track comes first, its second insert reads")
        let onlyMaster = snapshot(project, inputs: nil, masterEffects: [master])
        XCTAssertTrue(onlyMaster.lanes.first?.mix?.master?.volumeRoutes?.follower === master, "with no track's follower, the master's")
    }

    func testCapacityDropsInaudibleFollowerAndFallsBackToMaster() throws {
        let (project, keys) = try song { _ in [ModulationRoute(source: .envelope1, target: .masterVolume, depth: -1)] }
        let track = LevelInsert(sampleRate: rate, level: 1), master = LevelInsert(sampleRate: rate, level: 0.1)
        let full = snapshot(project, inputs: nil, effects: [keys: [track]], masterEffects: [master])
        XCTAssertTrue(full.limited(toSlots: 0).selectedFollower === master)
        XCTAssertTrue(full.selectedFollower === track)
        XCTAssertFalse(snapshot(project, inputs: nil, effects: [keys: [track]]).limited(toSlots: 0).readsFollower)
    }

    func testOfflineMasterSidechainPreservesSamplesOfTheIsolatedPart() throws {
        var (project, keys) = try song { _ in [ModulationRoute(source: .envelope1, target: .masterVolume, depth: -1)] }
        let clip = ClipID()
        try Command.createClip(track: keys, id: clip, name: "Note", length: 3840).apply(to: &project)
        try Command.addNotes(clip, [Note(pitch: 60, start: 0, length: 960)]).apply(to: &project)
        try Command.placeClip(track: keys, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        let meter = LevelInsert(sampleRate: rate, level: 0)
        meter.measures = true
        let sidechain = try XCTUnwrap(OfflineMasterFollower(project: project, sampleRate: rate, samples: [:],
                                                            units: [:], effects: [:], master: [meter]))
        var a = [Float](repeating: 0.3, count: 100), b = [Float](repeating: -0.5, count: 100)
        a.withUnsafeMutableBufferPointer { l in b.withUnsafeMutableBufferPointer { r in
            if let x = l.baseAddress, let y = r.baseAddress { for _ in 0..<48 { sidechain.process(frames: 100, left: x, right: y) } }
        } }
        XCTAssertEqual(a, Array(repeating: 0.3, count: 100))
        XCTAssertEqual(b, Array(repeating: -0.5, count: 100))
        XCTAssertGreaterThan(sidechain.modulationLevel ?? 0, 0.001)
    }

    func testAnAbsentSourceLeavesTheFaderWhereItIs() throws {
        let (project, _) = try song { [ModulationRoute(source: .heartRate, target: .volume($0), depth: -1)] }
        let lane = try XCTUnwrap(snapshot(project, inputs: ModulationInputs()).lanes.first)
        let mix = try XCTUnwrap(lane.mix, "a route moves the track's gains")
        let (left, right) = mix.gains(at: 0)
        XCTAssertEqual(left, lane.gainLeft, accuracy: 1e-6)
        XCTAssertEqual(right, lane.gainRight, accuracy: 1e-6)
    }

    func testAMeasuredSourceMovesTheFaderAlongItsTravel() throws {
        let (project, _) = try song { [ModulationRoute(source: .heartRate, target: .volume($0), depth: -1)] }
        let inputs = ModulationInputs()
        let lane = try XCTUnwrap(snapshot(project, inputs: inputs).lanes.first)
        let mix = try XCTUnwrap(lane.mix)
        inputs.set(.heartRate, 1)
        XCTAssertEqual(mix.gains(at: 0).0, 0, accuracy: 1e-6, "full depth down closes the fader")
        inputs.set(.heartRate, 0.5)
        let half = mix.gains(at: 0).0
        XCTAssertGreaterThan(half, 0)
        XCTAssertLessThan(half, lane.gainLeft, "half the source, part of the way down")
        inputs.set(.heartRate, nil)
        XCTAssertEqual(mix.gains(at: 0).0, lane.gainLeft, accuracy: 1e-6, "absent again, back where it was")
    }

    func testABipolarRouteSwingsThePanBothWays() throws {
        let (project, _) = try song { [ModulationRoute(source: .breath, target: .pan($0), depth: 0.5, polarity: .bipolar)] }
        let inputs = ModulationInputs()
        let mix = try XCTUnwrap(snapshot(project, inputs: inputs).lanes.first?.mix)
        inputs.set(.breath, 1)
        let (rightLeft, rightRight) = mix.gains(at: 0)
        XCTAssertGreaterThan(rightRight, rightLeft, "breath in pans right")
        inputs.set(.breath, 0)
        let (leftLeft, leftRight) = mix.gains(at: 0)
        XCTAssertGreaterThan(leftLeft, leftRight, "breath out pans left")
    }

    func testAMasterRouteMovesEveryTrackThroughTheMaster() throws {
        let (project, _) = try song { _ in [ModulationRoute(source: .coherence, target: .masterVolume, depth: -1)] }
        let inputs = ModulationInputs()
        let mix = try XCTUnwrap(snapshot(project, inputs: inputs).lanes.first?.mix, "the master's route moves the track too")
        inputs.set(.coherence, 1)
        XCTAssertEqual(mix.gains(at: 0).0, 0, accuracy: 1e-6)
    }

    /// A route on a send moves what the track feeds its return, and nothing else; absent, the
    /// send is exactly its stored level.
    func testARouteOnASendMovesWhatTheReturnGets() throws {
        var (project, keys) = try song { _ in [] }
        let room = TrackID()
        try Command.addTrack(id: room, name: "Room", kind: .returnTrack, index: nil).apply(to: &project)
        try Command.setSend(track: keys, to: room, db: -12).apply(to: &project)
        try Command.setModRoute(ModulationRoute(source: .heartRate, target: .send(keys, to: room), depth: 1))
            .apply(to: &project)
        let inputs = ModulationInputs()
        let lane = try XCTUnwrap(snapshot(project, inputs: inputs).lanes.first { $0.sends.count == 1 })
        let tap = try XCTUnwrap(lane.sends.first)
        let moving = try XCTUnwrap(tap.moving, "a route makes the send move")
        XCTAssertEqual(moving.gains(at: 0).0, tap.gainLeft, accuracy: 1e-6, "absent: the stored level")
        inputs.set(.heartRate, 1)
        XCTAssertGreaterThan(moving.gains(at: 0).0, tap.gainLeft * 1.5, "measured: full depth opens the send")
        XCTAssertNil(lane.mix, "the track's own fader does not move")
        XCTAssertNil(snapshot(project, inputs: nil).lanes.first { $0.sends.count == 1 }?.sends.first?.moving,
                     "an offline render keeps the stored level")
    }

    /// The tempo is no route's to move (the root law's T2): a body route on it compiles to nothing
    /// the clock reads, so the breath at its fullest leaves the song's tempo where it is.
    func testABodyRouteOnTheTempoLeavesTheClockAlone() throws {
        let (project, _) = try song { _ in [ModulationRoute(source: .breath, target: .tempo, depth: 1)] }
        let inputs = ModulationInputs()
        inputs.set(.breath, 1)
        let breathing = snapshot(project, inputs: inputs)
        let song = TimeConversion(tempoMap: project.tempoMap, sampleRate: rate)
        XCTAssertEqual(breathing.time.samplesPerTick(at: 0), song.samplesPerTick(at: 0))
        XCTAssertEqual(breathing.time.samplesPerTick(at: 96_000), song.samplesPerTick(at: 96_000))
        XCTAssertNil(breathing.lanes.first?.mix, "and no fader moves in its place")
        XCTAssertTrue(breathing.lanes.first?.patchRoutes.isEmpty ?? true)
    }

    /// An offline render never reads a live sensor: without inputs no body route moves anything.
    func testWithoutInputsNoBodyRouteMovesAnything() throws {
        let (project, _) = try song { [ModulationRoute(source: .heartRate, target: .volume($0), depth: -1)] }
        XCTAssertNil(snapshot(project, inputs: nil).lanes.first?.mix)
    }

    /// A route on a synth value compiles to the lane's patch routes, with the row's index, and
    /// moves the value along the row's travel; the lane's automation, if any, is its base.
    func testARouteOnASynthValueBecomesAPatchRoute() throws {
        let cutoff = SynthParameter.cutoff.key
        var (project, keys) = try song { [ModulationRoute(source: .heartRate, target: ParameterAddress(.track($0), cutoff),
                                                          depth: 1)] }
        try Command.setAutomation(ParameterAddress(.track(keys), cutoff), points: [AutomationPoint(tick: 0, value: 400)])
            .apply(to: &project)
        let inputs = ModulationInputs()
        let built = snapshot(project, inputs: inputs)
        XCTAssertTrue(built.modulatesPatches)
        let lane = try XCTUnwrap(built.lanes.first)
        let route = try XCTUnwrap(lane.patchRoutes.first)
        XCTAssertEqual(route.index, InstrumentDevice.synth.parameters.firstIndex { $0.key == cutoff })
        XCTAssertNotNil(route.lane, "the automated cutoff is the route's base")
        XCTAssertEqual(route.routes.value(400), 400, accuracy: 1e-9, "no pulse, the lane's value")
        inputs.set(.heartRate, 1)
        XCTAssertGreaterThan(route.routes.value(400), 400, "the pulse opens the filter")
        XCTAssertNil(snapshot(project, inputs: nil).lanes.first?.patchRoutes.first, "an offline render compiles none")
    }

    /// `lfo.1` reads the song position, not a sensor: it compiles without inputs (an export) and
    /// moves the pan with the bar, while a body route beside it still compiles only live.
    func testASongLFORouteMovesThePanWithTheBarEvenWithoutInputs() throws {
        let (project, _) = try song { [ModulationRoute(source: .lfo1, target: .pan($0), depth: 1, polarity: .bipolar),
                                       ModulationRoute(source: .heartRate, target: .volume($0), depth: -1)] }
        let offline = try XCTUnwrap(snapshot(project, inputs: nil).lanes.first)
        let mix = try XCTUnwrap(offline.mix, "the song clock moves the pan in an export too")
        XCTAssertNil(mix.volumeRoutes, "the heart rate does not reach an export")
        let routes = try XCTUnwrap(mix.panRoutes)
        XCTAssertTrue(routes.followsSongClock)
        XCTAssertEqual(routes.value(0, at: 0), 0, accuracy: 1e-9, "on the bar line, centred")
        XCTAssertEqual(routes.value(0, at: 960), 1, accuracy: 1e-9, "a quarter in, hard right")
        XCTAssertEqual(routes.value(0, at: 2_880), -1, accuracy: 1e-9, "three quarters in, hard left")
        XCTAssertEqual(routes.value(0.25, at: nil), 0.25, "with the song standing, nothing is added")
    }

    /// `weave.1` reads the song position and the key, like `lfo.1`: it compiles without inputs and
    /// moves the pan by each bar's value, held through the bar once it has glided in.
    func testABarWeaveRouteMovesThePanByEachBarsValueEvenWithoutInputs() throws {
        var (project, _) = try song { [ModulationRoute(source: .weave1, target: .pan($0), depth: 1)] }
        project.context = MusicalContext(root: 0, scale: .major)
        let offline = try XCTUnwrap(snapshot(project, inputs: nil).lanes.first)
        let routes = try XCTUnwrap(offline.mix?.panRoutes, "the song clock moves the pan in an export too")
        XCTAssertTrue(routes.followsSongClock)
        let seed = BarWeave.seed(keyMask: BarWeave.keyMask(project.context))
        let first = Double(BarWeave.row(0, seed: seed).nonzeroBitCount) / Double(BarWeave.width)
        let second = Double(BarWeave.row(1, seed: seed).nonzeroBitCount) / Double(BarWeave.width)
        // Unipolar on a pan of −1 … 1: the share of the pan's travel, from centre.
        XCTAssertEqual(routes.value(0, at: 0), 2 * first, accuracy: 1e-9)
        XCTAssertEqual(routes.value(0, at: 3_000), 2 * first, accuracy: 1e-9, "held through the bar")
        XCTAssertEqual(routes.value(0, at: 3_840), 2 * first, accuracy: 1e-9, "the next bar starts from it")
        XCTAssertEqual(routes.value(0, at: 3_840 + 480), 2 * second, accuracy: 1e-9, "and has its own an eighth in")
        XCTAssertEqual(routes.value(0.25, at: nil), 0.25, "with the song standing, nothing is added")
    }

    func testADisabledRouteMovesNothing() throws {
        let (project, _) = try song { [ModulationRoute(source: .heartRate, target: .volume($0), depth: -1, enabled: false)] }
        XCTAssertNil(snapshot(project, inputs: ModulationInputs()).lanes.first?.mix)
    }
}
