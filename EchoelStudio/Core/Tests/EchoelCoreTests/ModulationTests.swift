import XCTest
import Foundation
@testable import EchoelCore

/// The G-A modulation vectors (`.claude/skills/g-a-body-modulation/references/FIXTURES.json`, group
/// `modulation`), generated from that file so none is copied by hand. Wave W2: the arithmetic only,
/// nothing is stored in a song yet.
final class ModulationTests: XCTestCase {
    private func address(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws -> ParameterAddress {
        try XCTUnwrap(ParameterAddress(text: text), "address \(text)", file: file, line: line)
    }

    private func route(_ id: String, _ source: ModulationSource, _ target: String, _ depth: Double,
                       _ curve: ModulationRoute.Curve, _ polarity: ModulationRoute.Polarity,
                       _ enabled: Bool) throws -> ModulationRoute {
        ModulationRoute(id: try XCTUnwrap(UUID(uuidString: id)), source: source, target: try address(target),
                        depth: depth, curve: curve, polarity: polarity, enabled: enabled)
    }

    /// 0.5 + 0.2*0.75 - 0.1*0.5 = 0.6; stable id order.
    func testM01TwoRoutes() throws {
        let routes = [
            try route("00000000-0000-0000-0000-000000000002", .macro1, "master/mixer.pan", -0.1, .linear, .unipolar, true),
            try route("00000000-0000-0000-0000-000000000001", .heartRate, "master/mixer.pan", 0.2, .linear, .unipolar, true),
        ]
        let sources: [ModulationSource: Double] = [.heartRate: 0.75, .macro1: 0.5]
        let targets: Set<ParameterAddress> = [try address("master/mixer.pan")]
        XCTAssertEqual(try Modulation.value(of: try address("master/mixer.pan"), base: 0.5, automation: nil, routes: routes, sources: sources, targets: targets), 0.6, accuracy: 1e-12)
    }

    /// Absent source contributes zero, never a centered substitute.
    func testM02MissingNeutral() throws {
        let routes = [
            try route("00000000-0000-0000-0000-000000000001", .heartRate, "master/mixer.pan", 0.2, .linear, .unipolar, true),
        ]
        let sources: [ModulationSource: Double] = [:]
        let targets: Set<ParameterAddress> = [try address("master/mixer.pan")]
        XCTAssertEqual(try Modulation.value(of: try address("master/mixer.pan"), base: 0.5, automation: nil, routes: routes, sources: sources, targets: targets), 0.5, accuracy: 1e-12)
    }

    /// 2*0.5-1 = 0.
    func testM03BipolarMidpoint() throws {
        let routes = [
            try route("00000000-0000-0000-0000-000000000001", .heartRate, "master/mixer.pan", 0.2, .linear, .bipolar, true),
        ]
        let sources: [ModulationSource: Double] = [.heartRate: 0.5]
        let targets: Set<ParameterAddress> = [try address("master/mixer.pan")]
        XCTAssertEqual(try Modulation.value(of: try address("master/mixer.pan"), base: 0.5, automation: nil, routes: routes, sources: sources, targets: targets), 0.5, accuracy: 1e-12)
    }

    /// x=.25 -> signed square(-.5)=-.25; .5-.1=.4.
    func testM04SignedSquare() throws {
        let routes = [
            try route("00000000-0000-0000-0000-000000000001", .heartRate, "master/mixer.pan", 0.4, .square, .bipolar, true),
        ]
        let sources: [ModulationSource: Double] = [.heartRate: 0.25]
        let targets: Set<ParameterAddress> = [try address("master/mixer.pan")]
        XCTAssertEqual(try Modulation.value(of: try address("master/mixer.pan"), base: 0.5, automation: nil, routes: routes, sources: sources, targets: targets), 0.4, accuracy: 1e-12)
    }

    /// Automation .3 replaces base .5; .3+.2*.75=.45.
    func testM05Automation() throws {
        let routes = [
            try route("00000000-0000-0000-0000-000000000001", .heartRate, "master/mixer.pan", 0.2, .linear, .unipolar, true),
        ]
        let sources: [ModulationSource: Double] = [.heartRate: 0.75]
        let targets: Set<ParameterAddress> = [try address("master/mixer.pan")]
        XCTAssertEqual(try Modulation.value(of: try address("master/mixer.pan"), base: 0.5, automation: 0.3, routes: routes, sources: sources, targets: targets), 0.45, accuracy: 1e-12)
    }

    /// 1.0+.75 -> 1.0.
    func testM06UpperClamp() throws {
        let routes = [
            try route("00000000-0000-0000-0000-000000000001", .heartRate, "master/mixer.pan", 1.0, .linear, .unipolar, true),
        ]
        let sources: [ModulationSource: Double] = [.heartRate: 0.75]
        let targets: Set<ParameterAddress> = [try address("master/mixer.pan")]
        XCTAssertEqual(try Modulation.value(of: try address("master/mixer.pan"), base: 1.0, automation: nil, routes: routes, sources: sources, targets: targets), 1.0, accuracy: 1e-12)
    }

    /// .1-.75 -> 0.
    func testM07LowerClamp() throws {
        let routes = [
            try route("00000000-0000-0000-0000-000000000001", .heartRate, "master/mixer.pan", -1.0, .linear, .unipolar, true),
        ]
        let sources: [ModulationSource: Double] = [.heartRate: 0.75]
        let targets: Set<ParameterAddress> = [try address("master/mixer.pan")]
        XCTAssertEqual(try Modulation.value(of: try address("master/mixer.pan"), base: 0.1, automation: nil, routes: routes, sources: sources, targets: targets), 0.0, accuracy: 1e-12)
    }

    /// Disabled route has zero contribution.
    func testM08Disabled() throws {
        let routes = [
            try route("00000000-0000-0000-0000-000000000001", .heartRate, "master/mixer.pan", 0.2, .linear, .unipolar, false),
        ]
        let sources: [ModulationSource: Double] = [.heartRate: 0.75]
        let targets: Set<ParameterAddress> = [try address("master/mixer.pan")]
        XCTAssertEqual(try Modulation.value(of: try address("master/mixer.pan"), base: 0.5, automation: nil, routes: routes, sources: sources, targets: targets), 0.5, accuracy: 1e-12)
    }

    /// Out-of-domain live source is absent, not clamped into expressive maximum.
    func testM09InvalidLiveValue() throws {
        let routes = [
            try route("00000000-0000-0000-0000-000000000001", .heartRate, "master/mixer.pan", 0.2, .linear, .unipolar, true),
        ]
        let sources: [ModulationSource: Double] = [.heartRate: 2.0]
        let targets: Set<ParameterAddress> = [try address("master/mixer.pan")]
        XCTAssertEqual(try Modulation.value(of: try address("master/mixer.pan"), base: 0.5, automation: nil, routes: routes, sources: sources, targets: targets), 0.5, accuracy: 1e-12)
    }

    /// Duplicate route ids reject atomically.
    func testM10DuplicateUuid() throws {
        let routes = [
            try route("00000000-0000-0000-0000-000000000001", .heartRate, "master/mixer.pan", 0.2, .linear, .unipolar, true),
            try route("00000000-0000-0000-0000-000000000001", .heartRate, "master/mixer.pan", 0.2, .linear, .unipolar, true),
        ]
        let sources: [ModulationSource: Double] = [.heartRate: 0.75]
        let targets: Set<ParameterAddress> = [try address("master/mixer.pan")]
        XCTAssertThrowsError(try Modulation.value(of: try address("master/mixer.pan"), base: 0.5, automation: nil, routes: routes, sources: sources, targets: targets)) { error in
            XCTAssertEqual(error as? Modulation.Failure, .duplicateID)
        }
    }

    /// Targets must resolve through production descriptor registry (the fixture's "track/missing" id is not a UUID, so an unregistered track stands in).
    func testM11UnknownTarget() throws {
        let routes = [
            try route("00000000-0000-0000-0000-000000000001", .heartRate, "track/00000000-0000-0000-0000-0000000000ff/synth.cutoff", 0.2, .linear, .unipolar, true),
        ]
        let sources: [ModulationSource: Double] = [.heartRate: 0.75]
        let targets: Set<ParameterAddress> = [try address("master/mixer.pan")]
        XCTAssertThrowsError(try Modulation.value(of: try address("master/mixer.pan"), base: 0.5, automation: nil, routes: routes, sources: sources, targets: targets)) { error in
            XCTAssertEqual(error as? Modulation.Failure, .target)
        }
    }

    /// Depth outside [-1,1] rejects rather than changes document.
    func testM12BadDepth() throws {
        let routes = [
            try route("00000000-0000-0000-0000-000000000001", .heartRate, "master/mixer.pan", 1.01, .linear, .unipolar, true),
        ]
        let sources: [ModulationSource: Double] = [.heartRate: 0.75]
        let targets: Set<ParameterAddress> = [try address("master/mixer.pan")]
        XCTAssertThrowsError(try Modulation.value(of: try address("master/mixer.pan"), base: 0.5, automation: nil, routes: routes, sources: sources, targets: targets)) { error in
            XCTAssertEqual(error as? Modulation.Failure, .depth)
        }
    }

    /// Unknown semantics refuse route.
    func testM13UnknownCurve() {
        XCTAssertNil(ModulationRoute.Curve(rawValue: "magic"))
    }

    /// Bad base cannot silently become zero.
    func testM14BadBase() throws {
        let routes = [
            try route("00000000-0000-0000-0000-000000000001", .heartRate, "master/mixer.pan", 0.2, .linear, .unipolar, true),
        ]
        let sources: [ModulationSource: Double] = [.heartRate: 0.75]
        let targets: Set<ParameterAddress> = [try address("master/mixer.pan")]
        XCTAssertThrowsError(try Modulation.value(of: try address("master/mixer.pan"), base: Double.nan, automation: nil, routes: routes, sources: sources, targets: targets)) { error in
            XCTAssertEqual(error as? Modulation.Failure, .base)
        }
    }

    /// Missing producers are not inferred from a name.
    func testM15UnknownSource() {
        XCTAssertNil(ModulationSource(rawValue: "eeg"))
    }

    /// 0.5-.4*.75=.2.
    func testM16NegativeDepth() throws {
        let routes = [
            try route("00000000-0000-0000-0000-000000000001", .heartRate, "master/mixer.pan", -0.4, .linear, .unipolar, true),
        ]
        let sources: [ModulationSource: Double] = [.heartRate: 0.75]
        let targets: Set<ParameterAddress> = [try address("master/mixer.pan")]
        XCTAssertEqual(try Modulation.value(of: try address("master/mixer.pan"), base: 0.5, automation: nil, routes: routes, sources: sources, targets: targets), 0.2, accuracy: 1e-12)
    }

    /// Missing source is not bipolar zero input; it has no contribution.
    func testM17MissingBipolarNeutral() throws {
        let routes = [
            try route("00000000-0000-0000-0000-000000000001", .heartRate, "master/mixer.pan", 0.2, .linear, .bipolar, true),
        ]
        let sources: [ModulationSource: Double] = [:]
        let targets: Set<ParameterAddress> = [try address("master/mixer.pan")]
        XCTAssertEqual(try Modulation.value(of: try address("master/mixer.pan"), base: 0.5, automation: nil, routes: routes, sources: sources, targets: targets), 0.5, accuracy: 1e-12)
    }

    /// 0.9+0.75-0.75=.9; per-route clipping would give .25.
    func testM18ClampOnce() throws {
        let routes = [
            try route("00000000-0000-0000-0000-000000000001", .heartRate, "master/mixer.pan", 1.0, .linear, .unipolar, true),
            try route("00000000-0000-0000-0000-000000000002", .heartRate, "master/mixer.pan", -1.0, .linear, .unipolar, true),
        ]
        let sources: [ModulationSource: Double] = [.heartRate: 0.75]
        let targets: Set<ParameterAddress> = [try address("master/mixer.pan")]
        XCTAssertEqual(try Modulation.value(of: try address("master/mixer.pan"), base: 0.9, automation: nil, routes: routes, sources: sources, targets: targets), 0.9, accuracy: 1e-12)
    }

    /// The two commands are the one door to the song's routes: add, replace by id, remove, and
    /// every refusal leaves the song as it was.
    func testTheRouteCommandsAddReplaceAndRemove() throws {
        var song = Project()
        let keys = TrackID()
        try Command.addTrack(id: keys, name: "Keys", kind: .instrument, index: nil).apply(to: &song)
        var route = ModulationRoute(source: .heartRate, target: .volume(keys), depth: 0.4)
        try Command.setModRoute(route).apply(to: &song)
        route.depth = -0.2
        route.polarity = .bipolar
        try Command.setModRoute(route).apply(to: &song)
        XCTAssertEqual(song.modRoutes, [route], "the same id replaces, never adds")
        XCTAssertNoThrow(try song.validate())

        let before = song
        for refused: Command in [.setModRoute(ModulationRoute(source: .hrv, target: .volume(TrackID()), depth: 0.1)),
                                 .setModRoute(ModulationRoute(source: .hrv, target: .masterPan, depth: 1.5)),
                                 .setModRoute(ModulationRoute(source: .hrv, target: .masterPan, depth: .infinity)),
                                 .removeModRoute(UUID())] {
            XCTAssertThrowsError(try refused.apply(to: &song))
            XCTAssertEqual(song, before, "a refused route leaves the song as it was")
        }
        for _ in 1..<Modulation.routeLimit {
            try Command.setModRoute(ModulationRoute(source: .macro1, target: .masterPan, depth: 0.1)).apply(to: &song)
        }
        XCTAssertThrowsError(try Command.setModRoute(ModulationRoute(source: .macro1, target: .masterPan, depth: 0.1))
            .apply(to: &song), "the 65th route")
        try Command.removeModRoute(route.id).apply(to: &song)
        XCTAssertEqual(song.modRoutes.count, Modulation.routeLimit - 1)
        XCTAssertFalse(song.modRoutes.contains { $0.id == route.id })
    }

    func testTiltPanIsCenteredAndAddsOneUndoableRoute() async throws {
        try await MainActor.run {
            var song = Project()
            let track = TrackID()
            try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &song)
            let store = ProjectStore(project: song)
            let route = try XCTUnwrap(song.newTiltPanRoute(on: track))
            try store.perform(.setModRoute(route))
            XCTAssertNil(store.project.newTiltPanRoute(on: track))
            XCTAssertEqual(store.project.modRoutes, [route])
            XCTAssertEqual(store.undoStack.count, 1)
            for (reading, expected): (Double?, Double) in [(nil, 0.6), (0.5, 0.6), (0, 0.35), (1, 0.85)] {
                let sources: [ModulationSource: Double] = reading.map { [.motionTiltX: $0] } ?? [:]
                let value = try Modulation.value(of: .pan(track), base: 0.6, routes: store.project.modRoutes,
                                                 sources: sources, targets: [.pan(track)])
                XCTAssertEqual(value, expected, accuracy: 1e-12)
            }
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(store.project)).modRoutes, [route])
            store.undo()
            XCTAssertEqual(store.project, song)
        }
    }

    func testTiltPanKeepsAnExistingPairIncludingANewerCurve() throws {
        var song = Project()
        let track = TrackID(), other = TrackID(), video = TrackID()
        try Command.addTrack(id: track, name: "Bass", kind: .audio, index: nil).apply(to: &song)
        try Command.addTrack(id: other, name: "Keys", kind: .instrument, index: nil).apply(to: &song)
        try Command.addTrack(id: video, name: "Picture", kind: .video, index: nil).apply(to: &song)
        let custom = ModulationRoute(source: .motionTiltX, target: .pan(track), depth: -0.75,
                                     curve: .square, polarity: .unipolar, enabled: false)
        try Command.setModRoute(custom).apply(to: &song)
        XCTAssertNil(song.newTiltPanRoute(on: track))
        XCTAssertEqual(song.modRoutes, [custom])
        XCTAssertNotNil(song.newTiltPanRoute(on: other))
        XCTAssertNil(song.newTiltPanRoute(on: video))
        XCTAssertNil(song.newTiltPanRoute(on: TrackID()))

        let text = try XCTUnwrap(String(data: ProjectCodec.encode(song), encoding: .utf8))
        let newer = try ProjectCodec.decode(Data(text.replacingOccurrences(of: "\"square\"", with: "\"futureCurve\"").utf8))
        XCTAssertEqual(newer.keptRouteCount, 1)
        XCTAssertNil(newer.newTiltPanRoute(on: track))
        XCTAssertNotNil(newer.newTiltPanRoute(on: other))
    }

    /// The limit counts every route, disabled ones too: one more refuses the list.
    func testTheRouteLimitCountsDisabledRoutes() throws {
        let pan = try address("master/mixer.pan")
        let routes = (0...Modulation.routeLimit).map { (_: Int) -> ModulationRoute in
            ModulationRoute(source: .macro1, target: pan, depth: 0.1, enabled: false)
        }
        XCTAssertThrowsError(try Modulation.validate(routes, targets: [pan])) { error in
            XCTAssertEqual(error as? Modulation.Failure, .routeLimit)
        }
        XCTAssertEqual(try Modulation.validate(Array(routes.dropLast()), targets: [pan]).count, Modulation.routeLimit)
    }

    /// `lfo.1` is a sine over each bar, read from the song position: 0.5 on the bar line, 1 a
    /// quarter of the way through, 0 at three quarters; a 3/4 bar is shorter, and so is its period.
    func testTheSongLFOIsASineOverEachBarOfTheMeter() throws {
        let threeFour = TimeSignatureChange(tick: 3_840, signature: TimeSignature(3, 4))
        let meter = MeterMap(signature: .common, changes: [threeFour])
        func lfo(_ tick: Double) throws -> Double { try XCTUnwrap(Modulation.songLFO(at: tick, meter: meter)) }
        XCTAssertEqual(try lfo(0), 0.5, accuracy: 1e-12)
        XCTAssertEqual(try lfo(960), 1, accuracy: 1e-12, "a quarter of a 4/4 bar")
        XCTAssertEqual(try lfo(1_920), 0.5, accuracy: 1e-12)
        XCTAssertEqual(try lfo(2_880), 0, accuracy: 1e-12)
        XCTAssertEqual(try lfo(3_840), 0.5, accuracy: 1e-12, "the next bar line")
        XCTAssertEqual(try lfo(3_840 + 720), 1, accuracy: 1e-12, "a quarter of the 3/4 bar")
        XCTAssertEqual(try lfo(3_840 + 2_880), 0.5, accuracy: 1e-12, "its bar line")
        XCTAssertEqual(try lfo(480.5), 0.5 + 0.5 * sin(2 * Double.pi * 480.5 / 3_840), accuracy: 1e-12,
                       "a position between ticks keeps its fraction")
        XCTAssertNil(Modulation.songLFO(at: .nan, meter: meter))
        XCTAssertNil(Modulation.songLFO(at: .infinity, meter: meter))
        XCTAssertNil(Modulation.songLFO(at: 1e300, meter: meter))
    }

    /// `weave.1` holds one value through each bar of the meter — the share of the lit cells in the
    /// Weave's row for that bar — after gliding into it over the bar's first eighth; a 3/4 bar is a
    /// bar too, and the first bar starts at its own value.
    func testTheSongWeaveIsTheShareOfLitCellsOfEachBarsRow() throws {
        let threeFour = TimeSignatureChange(tick: 3_840, signature: TimeSignature(3, 4))
        let meter = MeterMap(signature: .common, changes: [threeFour])
        let seed = BarWeave.seed(keyMask: BarWeave.keyMask(MusicalContext(root: 0, scale: .major)))
        func weave(_ tick: Double) throws -> Double { try XCTUnwrap(Modulation.songWeave(at: tick, meter: meter, seed: seed)) }
        func share(_ bar: Int64) -> Double { Double(BarWeave.row(bar, seed: seed).nonzeroBitCount) / Double(BarWeave.width) }
        XCTAssertEqual(try weave(0), 7.0 / 61, accuracy: 1e-12, "bar 1 is the key: seven of 61 cells")
        XCTAssertEqual(try weave(3_839.5), 7.0 / 61, accuracy: 1e-12, "the same to the bar's end")
        XCTAssertEqual(try weave(3_840), share(0), accuracy: 1e-12, "on the bar line it starts from the last bar's")
        XCTAssertEqual(try weave(3_840 + 180), (share(0) + share(1)) / 2, accuracy: 1e-12,
                       "half way through the glide, half way between (an eighth of a 3/4 bar is 360 ticks)")
        XCTAssertEqual(try weave(3_840 + 360), share(1), accuracy: 1e-12, "then the bar's own")
        XCTAssertEqual(try weave(3_840 + 2_879), share(1), accuracy: 1e-12, "held to the bar's end")
        XCTAssertEqual(try weave(3_840 + 2_880 + 360), share(2), accuracy: 1e-12, "a 3/4 bar later")
        var last = try weave(3_840)
        for step in 1...360 {
            let now = try weave(3_840 + Double(step))
            XCTAssertLessThanOrEqual(Swift.abs(now - last), Swift.abs(share(1) - share(0)) * 1.5 / 360 + 1e-12, "no jump")
            last = now
        }
        for bar in Int64(0)..<200 {
            let reading = share(bar)
            XCTAssertTrue((0...1).contains(reading))
            XCTAssertGreaterThan(reading, 0, "a weave never dies out")
        }
        XCTAssertNotEqual(share(1), share(0), "it moves")
        XCTAssertNil(Modulation.songWeave(at: .nan, meter: meter, seed: seed))
        XCTAssertNil(Modulation.songWeave(at: 1e300, meter: meter, seed: seed))
    }
}
