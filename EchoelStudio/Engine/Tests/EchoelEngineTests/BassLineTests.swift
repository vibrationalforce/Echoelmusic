import EchoelCore
import EchoelDSP
@testable import EchoelKernels
import XCTest
@testable import EchoelEngine

/// The bass presets of EchoelTools A3 and the slide and accent under them (A2), through the engine
/// the app plays: overlapping notes glide, the line does not click, and the export is what plays.
final class BassLineTests: XCTestCase {
    private let rate = 48_000.0
    private let quarter = MusicalTime.ticksPerQuarter
    private let bar = MusicalTime.ticksPerBar(.common)

    /// A line of overlapping notes — each struck before the last lets go — some of them hard.
    private func line(_ preset: String) throws -> Project {
        var project = Project(tempo: 120)
        let track = TrackID(), clip = ClipID()
        try Command.addTrack(id: track, name: "Bass", kind: .instrument, index: nil).apply(to: &project)
        try Command.loadInstrumentPreset(track, name: preset).apply(to: &project)
        try Command.createClip(track: track, id: clip, name: "C", length: 2 * bar).apply(to: &project)
        let pitches = [36, 43, 41, 48, 36, 39, 34, 36]
        let notes = pitches.enumerated().map { (index: Int, pitch: Int) -> Note in
            Note(pitch: pitch, velocity: index % 3 == 0 ? 120 : 80, start: Tick(index) * quarter,
                 length: quarter + quarter / 4)
        }
        try Command.addNotes(clip, notes).apply(to: &project)
        try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        return project
    }

    private func live(_ project: Project, frames: Int, block: Int) -> [Float] {
        let core = EngineCore(sampleRate: rate)
        core.setClickEnabled(false)
        var slots = SlotAssigner(capacity: core.slotCapacity)
        slots.update(for: project)
        core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                    sampleRate: rate, generation: 1))
        core.play()
        var left = [Float](repeating: 0, count: frames), right = [Float](repeating: 0, count: frames)
        var start = 0
        while start < frames {
            let n = Swift.min(block, frames - start)
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                    core.render(frameCount: n, left: lp + start, right: rp + start)
                }
            }
            start += n
        }
        return left
    }

    func testTheBassPresetsExistAndTheGlideHasSlideAndAccent() throws {
        let glide = try XCTUnwrap(InstrumentPreset.named("808 Glide"))
        XCTAssertGreaterThan(glide.values[SynthParameter.slide.key.rawValue] ?? 0, 0)
        XCTAssertGreaterThan(glide.values[SynthParameter.accent.key.rawValue] ?? 0, 0)
        XCTAssertNotNil(InstrumentPreset.named("Reese Bass"))
    }

    func testPocketPulseSoftensEachDetachedSixteenthInTheOfflineMix() throws {
        let preset = try XCTUnwrap(InstrumentPreset.named("Pocket Pulse"))
        XCTAssertEqual(preset.family, .bass)
        let track = TrackID(), clip = ClipID()
        var project = Project(tempo: 150)
        try Command.addTrack(id: track, name: "Bass", kind: .instrument, index: nil).apply(to: &project)
        try Command.loadInstrumentPreset(track, name: preset.name).apply(to: &project)
        let sixteenth = quarter / 4
        try Command.createClip(track: track, id: clip, name: "Line", length: quarter).apply(to: &project)
        let notes = [36, 43, 39, 41].enumerated().map { index, pitch in
            Note(pitch: pitch, velocity: 110, start: Tick(index) * sixteenth, length: sixteenth / 2)
        }
        try Command.addNotes(clip, notes).apply(to: &project)
        try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &project)

        func samples(softness: Double) throws -> [Float] {
            var take = project
            let address = ParameterAddress(.track(track), SynthParameter.onsetSoftness.key)
            try XCTUnwrap(Command.setParameter(address, to: softness)).apply(to: &take)
            XCTAssertEqual(take.track(track)?.instrument.preset, "Pocket Pulse")
            return OfflineRender.render(take, sampleRate: rate, tailSeconds: 0, ringOutSeconds: 0).left
        }
        let hard = try samples(softness: 0), soft = try samples(softness: 1)
        let framesPerSixteenth = 4_800  // 150 BPM at 48 kHz
        for index in notes.indices {
            let start = index * framesPerSixteenth
            let attack = (start + 1)..<(start + 384)  // first 8 ms
            let held = (start + 960)..<(start + 1_920)  // 20–40 ms, before note-off
            guard held.upperBound <= min(hard.count, soft.count) else { return XCTFail("Missing hit \(index)") }
            func attackEnergy(_ pcm: [Float]) -> Double {
                attack.reduce(0) { sum, frame in
                    let delta = Double(pcm[frame] - pcm[frame - 1])
                    return sum + delta * delta
                }
            }
            let reference = attackEnergy(hard)
            XCTAssertGreaterThan(reference, 0)
            XCTAssertLessThan(attackEnergy(soft), reference * 0.98, "hit \(index)")
            XCTAssertTrue(hard[held].contains { abs($0) > 0.001 })
            XCTAssertTrue(soft[held].elementsEqual(hard[held]), "the held sound survives on hit \(index)")
        }
    }

    func testAcidOverlapTiesButTouchingNotesAttackAndMIDIStaysBalanced() throws {
        func take(_ firstLength: Tick, slide: Double = 0.065) throws -> Project {
            var project = Project(tempo: 150)
            let track = TrackID(), clip = ClipID()
            try Command.addTrack(id: track, name: "Bass", kind: .instrument, index: nil).apply(to: &project)
            try Command.loadInstrumentPreset(track, name: "Echoel Acid").apply(to: &project)
            try Command.setInstrumentParameter(track, key: SynthParameter.slide.key.rawValue, value: slide).apply(to: &project)
            try Command.createClip(track: track, id: clip, name: "Gate", length: bar).apply(to: &project)
            var notes = [Note(pitch: 36, velocity: 86, start: 0, length: firstLength)]
            if firstLength < quarter {
                notes.append(Note(pitch: 36, velocity: 86, start: quarter / 2, length: quarter / 2))
            }
            try Command.addNotes(clip, notes).apply(to: &project)
            try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
            return project
        }
        let tied = try take(quarter * 3 / 4)
        let lane = try XCTUnwrap(PlaybackPlan(compiling: tied).tracks.first)
        for events in [lane.events, try XCTUnwrap(lane.clips.first).events] {
            XCTAssertEqual(events.map(\.kind), [.noteOn(velocity: 86), .noteOff, .noteOn(velocity: 86), .noteOff])
            XCTAssertEqual(events.map(\.continuesIntoOverlap), [false, true, false, false])
        }
        let reference = live(try take(quarter), frames: 28_800, block: 256)
        let played = live(tied, frames: reference.count, block: 333)
        XCTAssertTrue(played == reference, "a tied pitch holds through the first physical note-off")
        XCTAssertTrue(played[15_000..<18_000].contains { abs($0) > 0.001 })
        XCTAssertTrue(played.suffix(4_000).allSatisfy { abs($0) < 1e-6 })
        let separate = live(try take(quarter / 2), frames: reference.count, block: 256)
        XCTAssertFalse(separate == reference)
        let disabled = live(try take(quarter * 3 / 4, slide: 0), frames: reference.count, block: 256)
        XCTAssertTrue(disabled == separate)
    }

    func testJoiningClipsAndReopeningKeepsAcidTiesAndNewAttacksDistinct() throws {
        for overlap: Tick in [0, 1, quarter / 4] {
            var song = Project(tempo: 150)
            let track = TrackID(), clip = ClipID(), merged = ClipID()
            let first = PlacementID(), second = PlacementID()
            try Command.addTrack(id: track, name: "Bass", kind: .instrument, index: nil).apply(to: &song)
            try Command.loadInstrumentPreset(track, name: "Echoel Acid").apply(to: &song)
            try Command.createClip(track: track, id: clip, name: "Gate", length: bar).apply(to: &song)
            let note = Note(pitch: 36, velocity: 86, start: 0, length: quarter / 2 + overlap)
            try Command.addNotes(clip, [note]).apply(to: &song)
            try Command.placeClip(track: track, id: first, clip: clip, start: 0).apply(to: &song)
            try Command.placeClip(track: track, id: second, clip: clip, start: quarter / 2).apply(to: &song)
            let before = live(song, frames: 28_800, block: 256)
            try Command.consolidatePlacements(track: track, [second, first], clip: merged).apply(to: &song)
            let reopened = try ProjectCodec.decode(ProjectCodec.encode(song))
            let lane = try XCTUnwrap(PlaybackPlan(compiling: reopened).tracks.first)
            XCTAssertEqual(lane.events.filter(\.continuesIntoOverlap).count, overlap > 0 ? 1 : 0)
            XCTAssertEqual(lane.events, try XCTUnwrap(lane.clips.first).events)
            XCTAssertTrue(before == live(reopened, frames: before.count, block: 333))
        }
    }

    func testABassLinePlaysTheSameLiveAndInTheExport() throws {
        for preset in ["808 Glide", "Reese Bass", "Pocket Pulse", "Echoel Acid"] {
            let project = try line(preset)
            let export = OfflineRender.render(project, sampleRate: rate, tailSeconds: 0.5, ringOutSeconds: 0)
            let played = live(project, frames: export.frameCount, block: 333)
            for i in 0..<export.frameCount where abs(export.left[i] - played[i]) > 1e-6 {
                return XCTFail("\(preset): sample \(i) differs: \(export.left[i]) vs \(played[i])")
            }
        }
    }

    func testABassLineDoesNotClick() throws {
        for preset in ["808 Glide", "Reese Bass", "Pocket Pulse", "Echoel Acid"] {
            let out = live(try line(preset), frames: 96_000, block: 256)
            XCTAssertGreaterThan(out.map { abs($0) }.max() ?? 0, 0.02, preset)
            let clicks = ClickDetector().clicks(in: out)
            XCTAssertEqual(clicks, [], "\(preset): " + clicks.prefix(4).map(\.description).joined(separator: "; "))
        }
    }
}
