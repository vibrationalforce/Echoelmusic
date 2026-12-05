import XCTest
@testable import EchoelCore

final class InterferencePulseTests: XCTestCase {
    func testInterferenceExchangesBrightAndDarkOutcomesAfterAHalfTurn() {
        let bright = InterferencePulse.probabilities(first: .pi / 2, second: .pi / 2, phase: 0)
        let dark = InterferencePulse.probabilities(first: .pi / 2, second: .pi / 2, phase: .pi)
        for i in 0..<4 {
            XCTAssertEqual(bright[i], i.isMultiple(of: 2) ? 0.5 : 0, accuracy: 1e-14)
            XCTAssertEqual(dark[i], i.isMultiple(of: 2) ? 0 : 0.5, accuracy: 1e-14)
        }
    }

    func testProbabilitiesMatchAnIndependentStateVectorAndConserveMass() {
        // Independent two-qubit state-vector simulation, q0 the least significant bit.
        let reference = [0.316441953, 0.0659595057, 0.434040457, 0.183558017]
        let actual = InterferencePulse.probabilities(first: 2.17, second: 0.78 + 0.51 * cos(.pi / 4), phase: 0.84)
        for i in reference.indices { XCTAssertEqual(actual[i], reference[i], accuracy: 2e-7) }
        for i in 0..<64 {
            let phase = Double(i) * .pi / 16
            let weights = InterferencePulse.probabilities(first: sin(phase), second: cos(phase / 2), phase: phase)
            var sum = 0.0
            for i in 0..<4 {
                XCTAssertGreaterThanOrEqual(weights[i], -1e-15)
                sum += weights[i]
            }
            XCTAssertEqual(sum, 1, accuracy: 1e-14)
        }
    }

    func testProposalPreviewMatchesTheFirstBarAndTheBassKeepsItsFigure() throws {
        let context = MusicalContext(root: 0, scale: .major)
        for meter in [TimeSignature(1, 32), TimeSignature(7, 8), .common] {
            var request = IdeaEngine.Request(context: context, meter: meter, bars: 8, seed: 0)
            let held = IdeaEngine.propose(request)
            XCTAssertTrue(held.firstBarPulses.isEmpty)
            request.bass = true
            let heldWithBass = IdeaEngine.propose(request)
            request.interferencePulse = true
            let pulsedWithBass = IdeaEngine.propose(request)
            request.bass = false
            let pulsed = IdeaEngine.propose(request)
            XCTAssertEqual(pulsed, IdeaEngine.propose(request))
            XCTAssertEqual(pulsed.chords, held.chords)
            XCTAssertEqual(pulsed.notes.count, held.notes.count * 4)
            XCTAssertEqual(pulsed.length, held.length)
            XCTAssertEqual(pulsedWithBass.notes.filter { !pulsed.notes.contains($0) },
                           heldWithBass.notes.filter { !held.notes.contains($0) })
            let preview = pulsed.firstBarPulses
            XCTAssertEqual(preview.map(\.velocity), [90, 61, 89, 49])
            XCTAssertEqual(preview, pulsedWithBass.firstBarPulses)
            let slot = MusicalTime.ticksPerBar(meter) / 4
            for (index, note) in preview.enumerated() {
                XCTAssertEqual(note.start, Tick(index) * slot)
                XCTAssertEqual(note.length, slot * 3 / 4)
                let strike = pulsed.notes.filter { $0.start == note.start }
                XCTAssertTrue(strike.contains(note))
                XCTAssertTrue(strike.allSatisfy { $0.velocity == note.velocity })
            }
            XCTAssertTrue(pulsed.notes.allSatisfy { (48...108).contains($0.velocity) && $0.start + $0.length <= pulsed.length })
            let nextBar = try XCTUnwrap(pulsed.notes.first { $0.start == slot * 4 })
            XCTAssertNotEqual(nextBar.velocity, preview.first?.velocity)
            request.seed = .max
            XCTAssertNotEqual(IdeaEngine.propose(request).firstBarPulses, preview)
            request.context.scale = .chromatic
            XCTAssertTrue(IdeaEngine.propose(request).firstBarPulses.isEmpty)
        }
    }

    func testAcceptWritesOrdinaryVelocitiesAndUndoRestoresTheSong() async throws {
        try await MainActor.run {
            var project = Project()
            let keys = TrackID()
            try Command.addTrack(id: keys, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
            let store = ProjectStore(project: project)
            let request = IdeaEngine.Request(context: MusicalContext(root: 0, scale: .major), meter: .common,
                                             bars: 2, seed: 7, interferencePulse: true)
            let proposal = IdeaEngine.propose(request)
            XCTAssertEqual(store.project, project)
            try store.perform(proposal.commands(on: keys, in: project), title: "Idea")
            let saved = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            let clip = try XCTUnwrap(saved.track(keys)?.clips.first)
            XCTAssertEqual(clip.notes.map(\.velocity), proposal.notes.map(\.velocity))
            let events = try XCTUnwrap(PlaybackPlan(compiling: saved).tracks.first { $0.track == keys }).events
            for pulse in proposal.firstBarPulses {
                let attack = events.first { $0.pitch == UInt8(pulse.pitch) && $0.tick == pulse.start }
                XCTAssertEqual(attack?.kind, .noteOn(velocity: UInt8(pulse.velocity)))
                let release = events.first { $0.pitch == UInt8(pulse.pitch) && $0.tick == pulse.start + pulse.length }
                XCTAssertEqual(release?.kind, .noteOff)
            }
            XCTAssertEqual(store.undoStack.count, 1)
            store.undo()
            XCTAssertEqual(store.project, project)
        }
    }
}
