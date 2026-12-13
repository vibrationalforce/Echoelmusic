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

    func testDrawnLoopKeepsBarNumbersThroughMeterEditAndUndo() throws {
        let span = (2 * bar)..<(4 * bar)
        let triple = MeterMap(signature: TimeSignature(3, 4))
        let mixed = MeterMap(signature: .common, changes: [.init(tick: 3 * bar, signature: TimeSignature(7, 8))])
        for meter in [triple, mixed, common] {
            let changed = try XCTUnwrap(ArrangementLoopBars.rebase(span, from: common, to: meter))
            XCTAssertEqual(changed.lowerBound, meter.tick(ofBar: 2))
            XCTAssertEqual(changed.upperBound, meter.tick(ofBar: 4))
            let editor = ArrangementLoopBars(region: changed, songBars: 16, visibleBars: 24, meter: meter)
            XCTAssertEqual(editor.start, 3)
            XCTAssertEqual(editor.end, 4)
            XCTAssertEqual(editor.ticks(in: meter), changed)
            XCTAssertEqual(ArrangementLoopBars.rebase(changed, from: meter, to: common), span)
        }
        XCTAssertNil(ArrangementLoopBars.rebase(0..<0, from: common, to: triple))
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

    func testOnlyNewSamplesUpdateTheDisplayedRateAndBeatHistory() throws {
        for source in [BodyChannel.Source.ble, .camera, .health] {
            var channel = BodyChannel(maximumAgeMilliseconds: 10)
            let start = try channel.step(.start(source, .granted), at: 0)
            XCTAssertFalse(start.acceptedSample)
            var sample = BodyChannel.Sample(source: source, epoch: start.epoch, sequence: 1,
                                             capturedMilliseconds: 2, value: 0.25, quality: 1)
            XCTAssertTrue(try channel.step(.sample(sample), at: 2).acceptedSample)
            sample.sequence = 2
            sample.value = 0.99
            let duplicate = try channel.step(.sample(sample), at: 3)
            XCTAssertEqual(duplicate.outcome, .ignoredOrder)
            XCTAssertEqual(duplicate.value, 0.25)
            XCTAssertFalse(duplicate.acceptedSample)
            XCTAssertFalse(try channel.step(.tick, at: 4).acceptedSample)
            sample.capturedMilliseconds = 1
            XCTAssertFalse(try channel.step(.sample(sample), at: 5).acceptedSample)
            XCTAssertNil(try channel.step(.tick, at: 13).value)
            sample.capturedMilliseconds = 14
            XCTAssertTrue(try channel.step(.sample(sample), at: 14).acceptedSample)
            _ = try channel.step(.stop, at: 15)
            _ = try channel.step(.start(source, .granted), at: 16)
            XCTAssertFalse(try channel.step(.sample(sample), at: 17).acceptedSample)
            XCTAssertNil(channel.value)
        }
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

    func testLoopStripReadsDrawnBarLinesAtEveryZoomAndStopsAtTheLastVisibleBar() throws {
        let meter = MeterMap(signature: .common, changes: [.init(tick: 5 * bar, signature: TimeSignature(7, 8))])
        // Independent expected positions. Avoid a chain of overloaded generic operations.
        var edges: [Tick] = [0]
        var end: Tick = 0
        for index in 0..<32 {
            let duration: Tick = index < 5 ? bar : 3_360
            end += duration
            edges.append(end)
        }
        for zoom in [0.25, 0.3, 0.7, 1, 1.1, 1.7, 2.1, 7.99, 8] {
            let scale = ArrangeZoom.ticksPerPoint(zoom, meter: meter)
            func tick(_ x: Double) throws -> Tick {
                try XCTUnwrap(ArrangementLoopBars.stripTick(at: x, ticksPerPoint: scale, endTick: end))
            }
            for edge in edges.dropLast() {
                let x = TimelineGeometry.x(ofTick: edge, ticksPerPoint: scale)
                XCTAssertEqual(try tick(x), edge)
                if edge > 0 {
                    XCTAssertEqual(try tick(x.nextDown), edge - 1)
                    XCTAssertEqual(try tick(x - 0.25 / scale), edge - 1)
                    XCTAssertEqual(try tick(x.nextUp), edge)
                    XCTAssertEqual(Arranging.loopRegion(from: 0, to: try tick(x), meter: meter), 0..<edge)
                }
            }
            let right = TimelineGeometry.x(ofTick: end, ticksPerPoint: scale)
            for x in [right, right + 100] {
                let last = try tick(x)
                XCTAssertEqual(ArrangementLoopBars.tap(at: last, region: nil, meter: meter), .select(edges[31]..<end))
                let first = try tick(-100)
                XCTAssertEqual(Arranging.loopRegion(from: first, to: last, meter: meter), 0..<end)
                XCTAssertEqual(Arranging.loopRegion(from: last, to: first, meter: meter), 0..<end)
            }
        }
        XCTAssertNil(ArrangementLoopBars.stripTick(at: .infinity, ticksPerPoint: 1, endTick: end))
        XCTAssertNil(ArrangementLoopBars.stripTick(at: 0, ticksPerPoint: .infinity, endTick: end))
        XCTAssertEqual(ArrangementLoopBars.stripTick(at: .greatestFiniteMagnitude, ticksPerPoint: 2, endTick: end), end - 1)
        XCTAssertNil(ArrangementLoopBars.stripTick(at: .nan, ticksPerPoint: 1, endTick: end))
        XCTAssertNil(ArrangementLoopBars.stripTick(at: 10, ticksPerPoint: 0, endTick: end))
        XCTAssertNil(ArrangementLoopBars.stripTick(at: 10, ticksPerPoint: 1, endTick: 0))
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

    func testDirectMappingSurvivesReopenAndUndoesAsOneEdit() async throws {
        try await MainActor.run {
            var song = Project()
            let id = TrackID()
            try Command.addTrack(id: id, name: "Lead", kind: .instrument, index: nil).apply(to: &song)
            let store = ProjectStore(project: song)
            let target = ParameterAddress(.track(id), SynthParameter.cutoff.key)
            let generation = store.documentGeneration
            for source in [ModulationSource.heartRate, .hrv, .coherence, .breath] {
                let route = try XCTUnwrap(Modulation.newRoute(source, to: target, in: store, generation: generation))
                XCTAssertEqual(route.source, source)
                XCTAssertEqual(route.target, target)
                XCTAssertEqual(route.depth, 0.25)
                try store.perform([.setModRoute(route)], title: "Modulate")
                XCTAssertNil(Modulation.newRoute(source, to: target, in: store, generation: generation))
                XCTAssertEqual(store.project.value(of: target), song.value(of: target))
                XCTAssertEqual(store.undoStack.count, 1)
                let reopened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
                XCTAssertEqual(reopened.modRoutes, [route])
                store.undo()
                XCTAssertEqual(store.project, song)
            }
            store.open(song)
            XCTAssertNil(Modulation.newRoute(.heartRate, to: target, in: store, generation: generation))
            XCTAssertFalse(store.canUndo)
        }
    }

    func testPendingDepthAndRemoveCannotChangeAReopenedSongOrRestoreAnOldRoute() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let route = ModulationRoute(source: .breath, target: .masterPan, depth: 0.25)
            try store.perform(.setModRoute(route))
            let pending = ModulationRouteSelection(route, generation: store.documentGeneration)
            let saved = try ProjectCodec.encode(store.project)

            let format = ModulationRouteSelection.depthFormat
            var entry = format.entry(for: -1...1)
            entry.setNegative(true)
            entry.type(3)
            entry.type(7)
            entry.typeDecimal()
            entry.type(5)
            let depth = format.parameter(fromDisplay: entry.value(else: 25))
            try pending.edit(in: store) { $0.depth = depth }
            let edited = store.project
            XCTAssertEqual(edited.modRoutes.first?.depth, -0.375)
            XCTAssertThrowsError(try pending.remove(from: store))
            XCTAssertThrowsError(try pending.edit(in: store) { $0.enabled = false })
            XCTAssertEqual(store.project, edited)
            XCTAssertEqual(store.undoStack.count, 2)

            store.undo()
            XCTAssertEqual(store.project.modRoutes, [route])
            try pending.remove(from: store)
            XCTAssertThrowsError(try pending.edit(in: store) { $0.depth = 0.5 })
            XCTAssertTrue(store.project.modRoutes.isEmpty)
            store.undo()
            XCTAssertEqual(store.project.modRoutes, [route])

            // Same saved route, same ID and fields, different open document.
            try store.open(ProjectCodec.decode(saved))
            XCTAssertThrowsError(try pending.edit(in: store) { $0.depth = -1 })
            XCTAssertThrowsError(try pending.remove(from: store))
            XCTAssertEqual(store.project.modRoutes, [route])
            XCTAssertFalse(store.canUndo)
            let fresh = ModulationRouteSelection(route, generation: store.documentGeneration)
            try fresh.edit(in: store) { $0.depth = -0.375 }
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(store.project)), edited)
        }
    }

    func testDirectMappingChecksThePlayingDeviceAndActualSendsAtTheTap() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let generation = store.documentGeneration
            let id = TrackID(), bus = TrackID()
            try store.perform(.addTrack(id: id, name: "Synth", kind: .instrument, index: nil))
            try store.perform(.addTrack(id: bus, name: "Return", kind: .returnTrack, index: nil))
            let filter = ParameterAddress(.track(id), SynthParameter.cutoff.key)
            let send = ParameterAddress.send(id, to: bus)
            XCTAssertNil(Modulation.newRoute(.heartRate, to: .tempo, in: store, generation: generation))
            XCTAssertNil(Modulation.newRoute(.heartRate, to: send, in: store, generation: generation))
            try store.perform(.setSend(track: id, to: bus, db: -12))
            for target in [filter, send, .volume(id), .pan(id), .masterVolume, .masterPan] {
                XCTAssertNotNil(Modulation.newRoute(.heartRate, to: target, in: store, generation: generation))
            }
            try store.perform(.setInstrumentDevice(id, .drums))
            try store.perform(.setSend(track: id, to: bus, db: nil))
            XCTAssertNil(Modulation.newRoute(.heartRate, to: filter, in: store, generation: generation))
            XCTAssertNil(Modulation.newRoute(.heartRate, to: send, in: store, generation: generation))
        }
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
