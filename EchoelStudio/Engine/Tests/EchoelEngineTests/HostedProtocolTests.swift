import EchoelCore
@testable import EchoelKernels
import XCTest
@testable import EchoelEngine

/// An instrument in pure Swift: it adds a constant to every block and notes the absolute frame
/// of every message the engine sent it. No Audio Unit, so this runs where AudioToolbox does not.
private final class ConstantInstrument: HostedInstrument, @unchecked Sendable {
    let sampleRate: Double
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    private let level: Float
    private var clock: Int64 = 0
    private var pending: [(offset: Int, status: UInt8, data: UInt8)] = []
    private(set) var heard: [(frame: Int64, status: UInt8, data: UInt8)] = []

    init(level: Float, sampleRate: Double) {
        self.level = level
        self.sampleRate = sampleRate
    }

    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}
    func noteOn(pitch: UInt8, velocity: UInt8, offset: Int) { pending.append((offset, 0x90, pitch)) }
    func noteOff(pitch: UInt8, offset: Int) { pending.append((offset, 0x80, pitch)) }
    func control(status: UInt8, _ data1: UInt8, _ data2: UInt8, offset: Int) { pending.append((offset, status, data1)) }
    func allNotesOff(offset: Int) { pending.append((offset, 0xB0, 123)) }

    func render(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
                gainLeft: Float, gainRight: Float) {
        for event in pending { heard.append((clock + Int64(event.offset), event.status, event.data)) }
        pending.removeAll()
        for i in 0..<frames {
            left[i] += level * gainLeft
            right[i] += level * gainRight
        }
        clock += Int64(frames)
    }
}

/// An insert in pure Swift: `x · factor + offset` on both channels.
private final class AffineEffect: HostedProcessor, @unchecked Sendable {
    let sampleRate: Double
    let isBypassed = false
    let insert: InsertID? = nil
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    private let factor: Float, offset: Float

    init(factor: Float, offset: Float, sampleRate: Double) {
        self.factor = factor
        self.offset = offset
        self.sampleRate = sampleRate
    }

    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}

    func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        for i in 0..<frames {
            left[i] = left[i] * factor + offset
            right[i] = right[i] * factor + offset
        }
    }
}

/// The engine plays a hosted instrument and its inserts through two protocols, never through the
/// Audio Unit wrapper classes — so anything that conforms plays the same way (S-26, D1).
final class HostedProtocolTests: XCTestCase {
    private let rate = 48_000.0

    /// Pinned lifetime of a hosted object owned only by a snapshot. Exercise the pending, playing
    /// and acknowledged states on separate publisher and renderer threads. This also checks that
    /// shutting down a quiescent core releases its last retained generation.
    func testSnapshotOwnedInstrumentRetiresOnThePublisherAfterRenderAcknowledges() throws {
        let (project, track) = try pluginSong()
        for rate in [44_100.0, 96_000.0] {
            var core: EngineCore? = EngineCore(sampleRate: rate)
            var slots = SlotAssigner(capacity: try XCTUnwrap(core).slotCapacity)
            slots.update(for: project)
            func publish(_ unit: ConstantInstrument?, generation: UInt64) {
                let units: [TrackID: any HostedInstrument] = unit.map { [track: $0] } ?? [:]
                core?.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project,
                    slots: slots.slots, sampleRate: rate, generation: generation, units: units))
            }
            func draw(_ rendering: EngineCore) {
                let finished = DispatchSemaphore(value: 0)
                // The worker releases its borrow before signalling. Its closure may outlive the wait.
                Thread.detachNewThread { [weak rendering] in
                    if let rendering {
                        var left = [Float](repeating: 0, count: 512)
                        var right = left
                        rendering.render(frameCount: left.count, left: &left, right: &right)
                    } else {
                        XCTFail("the publisher must own the engine until the draw completes")
                    }
                    finished.signal()
                }
                XCTAssertEqual(finished.wait(timeout: .now() + 5), .success)
            }

            var unit: ConstantInstrument? = ConstantInstrument(level: 0, sampleRate: rate)
            weak var skipped = unit
            publish(unit, generation: 1)
            unit = nil
            XCTAssertNotNil(skipped)
            unit = ConstantInstrument(level: 0, sampleRate: rate)
            weak var playing = unit
            publish(unit, generation: 2)
            unit = nil
            XCTAssertNil(skipped, "the publisher immediately withdraws a snapshot never taken")
            draw(try XCTUnwrap(core))
            publish(nil, generation: 3)
            XCTAssertNotNil(playing, "the old snapshot can still be read")
            draw(try XCTUnwrap(core))
            XCTAssertNotNil(playing, "acknowledgement on the render thread must not free the unit")
            unit = ConstantInstrument(level: 0, sampleRate: rate)
            weak var last = unit
            publish(unit, generation: 4)
            unit = nil
            XCTAssertNil(playing, "the next publication reclaims the retired generation")
            draw(try XCTUnwrap(core))
            XCTAssertNotNil(last)
            core = nil
            XCTAssertNil(last, "a quiescent core gives up the last generation at teardown")
        }
    }

    /// The clip ended long before the wrap. A hosted synth has no keys to retire and needs no
    /// channel-wide panic when the next pass begins, even inside a split hardware buffer.
    func testPluginReceivesNoWrapPanicAfterThePreviousNoteAlreadyEnded() throws {
        let (project, track) = try pluginSong()
        let unit = ConstantInstrument(level: 0, sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        core.setLoop(0..<MusicalTime.ticksPerBar(.common))
        core.play()
        _ = render(core, frames: 96_000 + 1_024, block: 512)
        let notes = unit.heard.filter { $0.status == 0x90 || $0.status == 0x80 }
        XCTAssertEqual(notes.map(\.status), [0x90, 0x80], "one note, ended long before the loop's end")
        XCTAssertEqual(notes.map(\.frame), [24_000, 36_000])
        let allOff: [Int64] = unit.heard.filter { $0.status == 0xB0 && $0.data == 123 }.map { $0.frame }
        XCTAssertFalse(allOff.contains(96_000), "the wrap has no keys to release: \(allOff)")
    }

    /// Sunrizer device report: the notes remain in the editor, but the first chord falls silent
    /// after pass one. At each downbeat the host must retire the previous keys before the new
    /// chord, without sending a channel-wide kill alongside those attacks.
    func testPluginReceivesEveryOpeningChordWithoutAChannelPanicOnTheDownbeat() throws {
        let bar = MusicalTime.ticksPerBar(.common)
        let opening = [60, 64, 67].map { Note(pitch: $0, start: 0, length: 240) }
        let last = [60, 71].map { Note(pitch: $0, start: bar - 240, length: 480) }
        let (project, track) = try pluginSong(notes: opening + last)
        let unit = ConstantInstrument(level: 0, sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        core.setLoop(0..<bar)
        _ = render(core, frames: 128)
        core.play()
        _ = render(core, frames: 3 * 96_000 + 512, block: 511)
        for pass in 1...3 {
            let frame = Int64(128 + pass * 96_000)
            let due = unit.heard.filter { $0.frame == frame }
            XCTAssertEqual(due.filter { $0.status == 0x90 }.map(\.data), [60, 64, 67])
            XCTAssertEqual(due.filter { $0.status == 0x80 }.map(\.data), [60, 71])
            XCTAssertFalse(due.contains { $0.status == 0xB0 && $0.data == 123 })
            let lastRelease = try XCTUnwrap(due.lastIndex { $0.status == 0x80 })
            let firstAttack = try XCTUnwrap(due.firstIndex { $0.status == 0x90 })
            XCTAssertLessThan(lastRelease, firstAttack)
        }
        core.stop()
        _ = render(core, frames: 256)
        XCTAssertTrue(unit.heard.contains { $0.frame >= 128 + 3 * 96_000 + 512 && $0.status == 0xB0 && $0.data == 123 })
    }

    func testHostedLoopStillClearsAnUntrackedPedalState() throws {
        let bar = MusicalTime.ticksPerBar(.common)
        let (project, track) = try pluginSong()
        let unit = ConstantInstrument(level: 0, sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        core.setLoop(0..<bar)
        core.play()
        _ = render(core, frames: 512)
        core.playLive(slot: 0, status: 0xB0, 64, 127)
        _ = render(core, frames: 96_000)
        XCTAssertTrue(unit.heard.contains { $0.frame == 96_000 && $0.status == 0xB0 && $0.data == 123 })
    }

    /// With a key held live, the wrap tells a plugin the note-off of its clip's crossing note on
    /// the wrap's sample instead of all notes off, and does not let go of the key; Stop still sends
    /// all notes off. The clip's note 62 runs from tick 3,600 (sample 90,000) across the loop's end
    /// at 96,000.
    func testAConformingInstrumentHearsItsClipsNoteOffAtTheWrapAndNoAllNotesOffWhileAKeyIsHeldLive() throws {
        let bar = MusicalTime.ticksPerBar(.common)
        let (project, track) = try pluginSong(notes: [Note(pitch: 62, velocity: 100, start: bar - 240, length: 960)])
        let unit = ConstantInstrument(level: 0, sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        core.setLoop(0..<bar)
        core.play()
        _ = render(core, frames: 512, block: 512)
        core.playLive(slot: 0, status: 0x90, 64, 90)
        _ = render(core, frames: 96_000, block: 512)
        XCTAssertTrue(unit.heard.contains { $0.frame == 96_000 && $0.status == 0x80 && $0.data == 62 },
                      "the clip's note ends on the wrap's sample")
        // The first block took the snapshot, whose new track let go of what it held (frame 0).
        XCTAssertFalse(unit.heard.contains { $0.frame >= 512 && $0.status == 0xB0 && $0.data == 123 },
                       "no all notes off while the key is held")
        XCTAssertFalse(unit.heard.contains { $0.status == 0x80 && $0.data == 64 }, "the key is not let go")
        core.stop()
        _ = render(core, frames: 1_024, block: 512)
        XCTAssertTrue(unit.heard.contains { $0.frame >= 96_512 && $0.status == 0xB0 && $0.data == 123 },
                      "Stop still ends everything")
    }

    /// A plugin track with one note, one beat in for half a beat: frames 24,000 to 36,000.
    private func pluginSong(notes: [Note] = [Note(pitch: 60, velocity: 100, start: 960, length: 480)]) throws -> (Project, TrackID) {
        var project = Project(tempo: 120)
        let track = TrackID(), clip = ClipID()
        let plugin = PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("Pure"),
                                     manufacturer: PluginComponent.code("Test"), name: "Pure", manufacturerName: "Test")
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try Command.setInstrumentPlugin(track, plugin).apply(to: &project)
        try Command.createClip(track: track, id: clip, name: "C", length: 4 * MusicalTime.ticksPerBar(.common)).apply(to: &project)
        try Command.addNotes(clip, notes).apply(to: &project)
        try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        return (project, track)
    }

    private func engine(_ project: Project, track: TrackID, unit: any HostedInstrument,
                        inserts: [any HostedProcessor] = []) -> EngineCore {
        let engine = EngineCore(sampleRate: rate)
        engine.setClickEnabled(false)
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: project)
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                      sampleRate: rate, generation: 1, units: [track: unit], effects: [track: inserts]))
        return engine
    }

    private func render(_ engine: EngineCore, frames: Int, block: Int = 256) -> [Float] {
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        var start = 0
        while start < frames {
            let n = Swift.min(block, frames - start)
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                    engine.render(frameCount: n, left: lp + start, right: rp + start)
                }
            }
            start += n
        }
        return left
    }

    func testAConformingInstrumentHearsEachNoteOnItsFrameWhateverTheBlockSize() throws {
        let (project, track) = try pluginSong()
        for block in [64, 700, 4_096] {
            let unit = ConstantInstrument(level: 0, sampleRate: rate)
            let core = engine(project, track: track, unit: unit)
            core.play()
            _ = render(core, frames: 48_000, block: block)
            let notes = unit.heard.filter { $0.status == 0x90 || $0.status == 0x80 }
            XCTAssertEqual(notes.map(\.frame), [24_000, 36_000], "block \(block)")
            XCTAssertEqual(notes.map(\.status), [0x90, 0x80], "block \(block)")
        }
    }

    func testAConformingInstrumentHearsAllNotesOffOnStopAndALiveControllerAtTheBlockStart() throws {
        let (project, track) = try pluginSong()
        let unit = ConstantInstrument(level: 0, sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        core.play()
        _ = render(core, frames: 26_000, block: 512)
        core.stop()
        _ = render(core, frames: 1_024, block: 512)
        XCTAssertTrue(unit.heard.contains { $0.status == 0xB0 && $0.data == 123 }, "all notes off after stop")

        let before = unit.heard.count
        core.playLive(slot: 0, status: 0xB0, 1, 64)
        _ = render(core, frames: 512, block: 512)
        let fresh = Array(unit.heard.dropFirst(before))
        let live: [Int64] = fresh.filter { $0.status == 0xB0 && $0.data == 1 }.map { $0.frame }
        let nextBlock: Int64 = 26_000 + 1_024
        XCTAssertEqual(live, [nextBlock], "the wheel at the start of the next block")
    }

    /// A clip launched inside a block silences the plugin at the bar, not at the block's start:
    /// a note played just before the bar in the same block is ended by the launch instead of
    /// droning on with no note-off to come (audit 2026-10-23).
    func testALaunchInsideABlockSilencesThePluginAtTheBarAfterANoteJustAhead() throws {
        let bar = MusicalTime.ticksPerBar(.common)
        var project = Project(tempo: 120)
        let track = TrackID(), arranged = ClipID(), loop = ClipID()
        let plugin = PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("Pure"),
                                     manufacturer: PluginComponent.code("Test"), name: "Pure", manufacturerName: "Test")
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try Command.setInstrumentPlugin(track, plugin).apply(to: &project)
        try Command.createClip(track: track, id: arranged, name: "A", length: 2 * bar).apply(to: &project)
        // Four ticks — 100 frames — before bar 2, held across it.
        try Command.addNotes(arranged, [Note(pitch: 62, velocity: 100, start: bar - 4, length: 480)]).apply(to: &project)
        try Command.placeClip(track: track, id: PlacementID(), clip: arranged, start: 0).apply(to: &project)
        try Command.createClip(track: track, id: loop, name: "L", length: bar).apply(to: &project)
        try Command.addNotes(loop, [Note(pitch: 60, velocity: 100, start: 960, length: 480)]).apply(to: &project)

        let unit = ConstantInstrument(level: 0, sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        core.play()
        _ = render(core, frames: 4_096, block: 4_096)
        core.launch(slot: 0, .launch(loop))
        // Up to the block that holds both the note at 95 900 and the bar at 96 000.
        _ = render(core, frames: 98_304 - 4_096, block: 4_096)

        let noteOn = try XCTUnwrap(unit.heard.first { $0.status == 0x90 && $0.data == 62 }?.frame)
        XCTAssertEqual(noteOn, 95_900)
        let allOff: [Int64] = unit.heard.filter { $0.status == 0xB0 && $0.data == 123 }.map { $0.frame }
        XCTAssertEqual(allOff.last, 96_000, "the launch ends what sounds at the bar, after the note just ahead of it")
    }

    func testInsertsProcessTheInstrumentsBusInTheirOrder() throws {
        let (project, track) = try pluginSong()
        let gain = Float(0.5).squareRoot()   // centre pan at 0 dB
        let doubleThenLift: [any HostedProcessor] = [AffineEffect(factor: 2, offset: 0, sampleRate: rate),
                                                    AffineEffect(factor: 1, offset: 0.1, sampleRate: rate)]
        let out = render(engine(project, track: track, unit: ConstantInstrument(level: 0.5, sampleRate: rate),
                                inserts: doubleThenLift), frames: 1_024)
        XCTAssertEqual(out[100], (0.5 * 2 + 0.1) * gain, accuracy: 1e-5)
        let lifted = render(engine(project, track: track, unit: ConstantInstrument(level: 0.5, sampleRate: rate),
                                   inserts: doubleThenLift.reversed()), frames: 1_024)
        XCTAssertEqual(lifted[100], (0.5 + 0.1) * 2 * gain, accuracy: 1e-5)
    }

    /// A plugin that plays a pattern of its own while the song runs needs no note from the song. It is heard in the
    /// mix, so the stem export must hold it too: the stems add up to the mix.
    func testAPluginThatPlaysItsOwnPatternWithoutNotesHasAStem() throws {
        final class OwnPattern: HostedInstrument, @unchecked Sendable {
            let sampleRate: Double = 48_000
            let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
            private var playing = false
            private var phase = 0
            func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}
            func noteOn(pitch: UInt8, velocity: UInt8, offset: Int) {}
            func noteOff(pitch: UInt8, offset: Int) {}
            func control(status: UInt8, _ data1: UInt8, _ data2: UInt8, offset: Int) {}
            func allNotesOff(offset: Int) {}
            func follow(_ transport: HostTransport) { playing = transport.isPlaying }
            func render(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
                        gainLeft: Float, gainRight: Float) {
                guard playing else { return }
                for i in 0..<frames {
                    let value: Float = (phase / 50) % 2 == 0 ? 0.25 : -0.25
                    left[i] += value * gainLeft
                    right[i] += value * gainRight
                    phase += 1
                }
            }
        }
        var project = Project(tempo: 120)
        let lead = TrackID(), clip = ClipID(), machine = TrackID()
        let plugin = PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("Pure"),
                                     manufacturer: PluginComponent.code("Test"), name: "Pure", manufacturerName: "Test")
        try Command.addTrack(id: lead, name: "Lead", kind: .instrument, index: nil).apply(to: &project)
        try Command.createClip(track: lead, id: clip, name: "Lead", length: MusicalTime.ticksPerBar(.common)).apply(to: &project)
        try Command.addNotes(clip, [Note(pitch: 60, start: 0, length: 480)]).apply(to: &project)
        try Command.placeClip(track: lead, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        try Command.addTrack(id: machine, name: "Machine", kind: .instrument, index: nil).apply(to: &project)
        try Command.setInstrumentPlugin(machine, plugin).apply(to: &project)

        let mix = OfflineRender.render(project, tailSeconds: 0, ringOutSeconds: 0, units: [machine: OwnPattern()])
        let alone = OfflineRender.render(project, units: [machine: OwnPattern()], isolating: machine, frameCount: mix.frameCount)
        XCTAssertGreaterThan(alone.peak, 0.1, "the plugin is heard in the mix")
        XCTAssertTrue(OfflineRender.stems(of: project).contains { $0.track == machine },
                      "heard in the mix, but the stem export leaves it out")
    }
}
