import XCTest
@testable import EchoelCore

final class PerformanceControlTests: XCTestCase {
    let common = MeterMap(signature: .common)
    let bar = MusicalTime.ticksPerBar(.common)

    func testBarsFiveThroughEightMatchEitherDragAndExcludeNine() throws {
        var selection = ArrangementLoopBars(region: nil, songBars: 16, visibleBars: 24, meter: common)
        selection.setStart(5)
        selection.setEnd(8)
        let ticks = try XCTUnwrap(selection.ticks(in: common))
        XCTAssertEqual(ticks, (4 * bar)..<(8 * bar))
        XCTAssertEqual(ticks, Arranging.loopRegion(from: 8 * bar, to: 4 * bar, meter: common))
        XCTAssertEqual(ticks, Arranging.loopRegion(from: 4 * bar, to: 8 * bar, meter: common))
        XCTAssertEqual(selection.length, 4)
        XCTAssertFalse(ticks.contains(8 * bar))
    }

    func testMeterChangeAndOneBarSelection() throws {
        let meter = MeterMap(signature: .common, changes: [.init(tick: 5 * bar, signature: TimeSignature(7, 8))])
        var selection = ArrangementLoopBars(region: nil, songBars: 1, visibleBars: 10, meter: meter)
        selection.setStart(5)
        XCTAssertEqual(selection.length, 1)
        selection.setLength(4)
        let ticks = try XCTUnwrap(selection.ticks(in: meter))
        XCTAssertEqual(ticks.lowerBound, 4 * bar)
        XCTAssertEqual(ticks.upperBound, 5 * bar + 3 * MusicalTime.ticksPerQuarter * 7 / 2)
        XCTAssertEqual(selection, ArrangementLoopBars(region: ticks, songBars: 1, visibleBars: 10, meter: meter))
        selection.setEnd(.min)
        XCTAssertEqual(selection.end, selection.start)
        selection.setStart(.max)
        selection.setLength(.max)
        XCTAssertEqual(selection.end, 10)
        XCTAssertEqual(selection.length, 1)
    }

    func testTapSelectsAnEmptyBarAndOnlyTogglesInsideTheBand() {
        let band = (4 * bar)..<(8 * bar)
        XCTAssertEqual(ArrangementLoopBars.tap(at: bar, region: nil, meter: common), .select(bar..<(2 * bar)))
        XCTAssertEqual(ArrangementLoopBars.tap(at: 4 * bar, region: band, meter: common), .toggle)
        XCTAssertEqual(ArrangementLoopBars.tap(at: 8 * bar, region: band, meter: common), .select((8 * bar)..<(9 * bar)))
        XCTAssertEqual(ArrangementLoopBars.tap(at: .max, region: band, meter: common), .ignore)
        XCTAssertFalse(TimelineGeometry.mayLocate(recording: true, exporting: false))
        XCTAssertFalse(TimelineGeometry.mayLocate(recording: false, exporting: true))
    }

    func testLoopEditorCannotOverflowAtLastTick() throws {
        var selection = ArrangementLoopBars(region: nil, songBars: .max, visibleBars: .max, meter: common)
        selection.setStart(.max)
        selection.setLength(.max)
        let ticks = try XCTUnwrap(selection.ticks(in: common))
        XCTAssertEqual(ticks.upperBound, MusicalTime.maximumTick)
        XCTAssertFalse(ticks.isEmpty)
    }

    func testPollWithFrameArrivingBetweenReadsDoesNotRestartAHealthySession() {
        var policy = CameraFrameRecovery(startedAt: 0)
        var clock = 10.0
        let decision = policy.poll(lastFrame: {
            clock += 0.001
            return clock
        }, uptime: { clock }, running: true)
        XCTAssertEqual(decision, .wait)
        XCTAssertEqual(policy.attempts, 0)
        // A truly invalid timestamp must not conceal a stalled camera.
        XCTAssertEqual(policy.poll(lastFrame: { 25 }, uptime: { 20 }, running: true), .rebuild)
    }

    func testOldMappingMenuCannotInvertUndoOrRemoveAnEditedRoute() {
        let shown = ModulationRoute(source: .heartRate, target: .masterPan, depth: 0.25)
        XCTAssertTrue(Modulation.isCurrent(shown, in: [shown]))
        XCTAssertFalse(Modulation.isCurrent(shown, in: []))
        var changed = shown
        changed.enabled.toggle()
        XCTAssertFalse(Modulation.isCurrent(shown, in: [changed]))
        changed = shown
        changed.depth *= -1
        XCTAssertFalse(Modulation.isCurrent(shown, in: [changed]))
        changed = shown
        changed.polarity = .bipolar
        XCTAssertFalse(Modulation.isCurrent(shown, in: [changed]))
        changed = shown
        changed.curve = .square
        XCTAssertFalse(Modulation.isCurrent(shown, in: [changed]))
        changed = shown
        changed.target = .masterVolume
        XCTAssertFalse(Modulation.isCurrent(shown, in: [changed]))
    }

    func testDelayedCameraDrainUsesElapsedTimeAndFrozenFramesDoNotCoachPlacement() {
        var cadence = CameraFrameCadence(startedAt: 10)
        cadence.record(count: 45, lastFrame: 12.99, at: 13)
        XCTAssertEqual(cadence.rate, 15, accuracy: 1e-8)
        XCTAssertFalse(cadence.waitingForFrames)
        cadence.record(count: 0, lastFrame: nil, at: 14.1)
        XCTAssertEqual(cadence.rate, 0)
        XCTAssertTrue(cadence.waitingForFrames)
        cadence.record(count: 1, lastFrame: 12.99, at: 14.2)
        XCTAssertTrue(cadence.waitingForFrames)
        cadence.record(count: 1, lastFrame: 20, at: 14.3)
        XCTAssertTrue(cadence.waitingForFrames)
        cadence.record(count: 14, lastFrame: 15.29, at: 15.3)
        XCTAssertFalse(cadence.warmingUp)
        XCTAssertFalse(cadence.waitingForFrames)
        XCTAssertEqual(cadence.rate, 14, accuracy: 1e-8)
    }

    func testGlideDeadlineForEachSignalBetweenProducerTicks() throws {
        for source in [BodyChannel.Source.ble, .camera, .health] {
            let age: Int64 = source == .health ? HealthPulse.freshMilliseconds : 3_000
            var channel = BodyChannel(maximumAgeMilliseconds: age)
            _ = try channel.step(.start(source, .granted), at: 0)
            _ = try channel.step(.sample(.init(source: source, epoch: channel.epoch, sequence: 1,
                                             capturedMilliseconds: 10, value: 0.25, quality: 1)), at: 11)
            XCTAssertEqual(channel.freshValue(at: 10 + age), 0.25)
            XCTAssertNil(channel.freshValue(at: 11 + age))
            XCTAssertEqual(channel.state, .valid)
        }
    }

    func testNoFrameCannotResetRestartBudgetAndFailureOccursOnce() {
        var policy = CameraFrameRecovery(startedAt: 0)
        for attempt in 1...6 {
            let time = Double(attempt * 6)
            XCTAssertEqual(policy.check(at: time, lastFrame: nil, running: true), .rebuild)
            policy.resumed(at: time)
            XCTAssertEqual(policy.check(at: time + 2, lastFrame: nil, running: true), .wait)
            XCTAssertEqual(policy.check(at: time + 4, lastFrame: time - 1, running: true), .wait)
            XCTAssertEqual(policy.attempts, attempt)
        }
        XCTAssertEqual(policy.check(at: 42, lastFrame: nil, running: true), .stop)
        XCTAssertEqual(policy.check(at: 50, lastFrame: nil, running: true), .wait)
    }

    func testOnlyAdvancingUsableFramesResetTheBudget() {
        var policy = CameraFrameRecovery(startedAt: 20)
        XCTAssertEqual(policy.check(at: 21, lastFrame: nil, running: true, runtimeError: true), .rebuild)
        policy.resumed(at: 22)
        XCTAssertEqual(policy.check(at: 23, lastFrame: 22.9, running: false), .wait)
        for now in [24.0, 26.0] { XCTAssertEqual(policy.check(at: now, lastFrame: 23.9, running: true), .wait) }
        XCTAssertEqual(policy.attempts, 1)
        XCTAssertEqual(policy.check(at: 28, lastFrame: 27.9, running: true), .wait)
        XCTAssertEqual(policy.attempts, 1)
        XCTAssertEqual(policy.check(at: 30, lastFrame: 29.9, running: true), .wait)
        XCTAssertEqual(policy.attempts, 0)
    }

    func testRuntimeErrorsShareTheSameCeilingAndInvalidFramesAreIgnored() {
        var policy = CameraFrameRecovery(startedAt: 0)
        for n in 1...6 {
            let now = 6 * Double(n)
            XCTAssertEqual(policy.check(at: now, lastFrame: now + 1, running: true, runtimeError: true), .rebuild)
            policy.resumed(at: now)
            XCTAssertEqual(policy.check(at: now + 1, lastFrame: .nan, running: true, runtimeError: true), .wait)
        }
        XCTAssertEqual(policy.check(at: 42, lastFrame: .infinity, running: true), .stop)
    }

    func testBodyRouteEditRetainsIdentityAndMissingPulseIsNeutral() throws {
        var song = Project()
        let target = ParameterAddress.masterPan
        XCTAssertEqual(Modulation.pair(.heartRate, to: target, in: song.modRoutes), .available)
        var route = ModulationRoute(source: .heartRate, target: target, depth: 0.25, polarity: .bipolar)
        try Command.setModRoute(route).apply(to: &song)
        route.depth = -0.5
        try Command.setModRoute(route).apply(to: &song)
        XCTAssertEqual(Modulation.pair(.heartRate, to: target, in: song.modRoutes), .existing([route]))
        let base = 0.42
        func value(_ sources: [ModulationSource: Double]) throws -> Double {
            try Modulation.value(of: target, base: base, routes: song.modRoutes, sources: sources, targets: [target])
        }
        XCTAssertEqual(try value([:]), base)
        XCTAssertNotEqual(try value([.heartRate: 0.8]), base)
        XCTAssertEqual(try value([:]), base)
        try Command.removeModRoute(route.id).apply(to: &song)
        XCTAssertEqual(try value([.heartRate: 0.8]), base)
    }

    func testAFullSongStillAllowsEditingExistingAndDisabledPairs() {
        let routes = (0..<Modulation.routeLimit).map { _ in
            ModulationRoute(source: .breath, target: .masterPan, depth: 0.1, enabled: false)
        }
        XCTAssertEqual(Modulation.pair(.breath, to: .masterPan, in: routes), .existing(routes))
        XCTAssertEqual(Modulation.pair(.hrv, to: .masterPan, in: routes), .full)
    }
}
