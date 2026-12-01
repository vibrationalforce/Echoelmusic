import EchoelCore
@testable import EchoelKernels
import XCTest
@testable import EchoelEngine

/// An instrument in pure Swift: it adds a constant to every block and notes the absolute frame
/// of every message the engine sent it. No Audio Unit, so this runs where AudioToolbox does not.
private final class ConstantInstrument: HostedInstrument, @unchecked Sendable {
    let sampleRate: Double
    let parameterRanges: [UInt64: ClosedRange<Float>] = [7: 20...200]
    private(set) var changes: [Float] = []
    private let level: Float
    private var clock: Int64 = 0
    private var pending: [(offset: Int, status: UInt8, data: UInt8)] = []
    private(set) var heard: [(frame: Int64, status: UInt8, data: UInt8)] = []

    init(level: Float, sampleRate: Double) {
        self.level = level
        self.sampleRate = sampleRate
    }

    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) { changes.append(value) }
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
    let insert: InsertID?
    let parameterRanges: [UInt64: ClosedRange<Float>] = [7: 0...100]
    private(set) var changes: [Float] = []
    private let factor: Float, offset: Float

    init(factor: Float, offset: Float, sampleRate: Double, insert: InsertID? = nil) {
        self.insert = insert
        self.factor = factor
        self.offset = offset
        self.sampleRate = sampleRate
    }

    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) { changes.append(value) }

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

    func testHostedBodyReturnsToAutomationAfterEachDropoutAndNeverReceivesHealthReadings() throws {
        var (song, track) = try pluginSong()
        let target = ParameterAddress.plugin(track, PluginParameter(.instrument, address: 7))
        try Command.setAutomation(target, points: [AutomationPoint(tick: 0, value: 0.25)]).apply(to: &song)
        try Command.setModRoute(ModulationRoute(source: .heartRate, target: target, depth: 1)).apply(to: &song)
        song = try ProjectCodec.decode(ProjectCodec.encode(song))
        let inputs = ModulationInputs(), unit = ConstantInstrument(level: 0, sampleRate: rate)
        let core = engine(song, track: track, unit: unit, modulation: inputs)
        inputs.set(.heartRate, 0.5)
        _ = render(core, frames: 256)
        XCTAssertEqual(unit.changes.last, 65)
        inputs.allowHostedBody(true)
        for _ in 0..<9 {
            inputs.set(.heartRate, 0.5)
            _ = render(core, frames: 256)
            XCTAssertEqual(unit.changes.last, 155)
            inputs.set(.heartRate, nil)
            _ = render(core, frames: 256)
            XCTAssertEqual(unit.changes.last, 65)
        }
        let count = unit.changes.count
        inputs.set(.heartRate, 0.9, mayLeaveDevice: false)
        _ = render(core, frames: 512)
        XCTAssertEqual(unit.changes.count, count)
        core.play()
        inputs.set(.heartRate, 1)
        _ = render(core, frames: 512)
        XCTAssertEqual(unit.changes.last, 200)
        inputs.allowHostedBody(false)
        _ = render(core, frames: 512)
        XCTAssertEqual(unit.changes.last, 65)
        let offline = ConstantInstrument(level: 0, sampleRate: rate)
        let exported = engine(song, track: track, unit: offline)
        exported.play()
        _ = render(exported, frames: 512)
        XCTAssertEqual(offline.changes, [65])
    }

    func testTwoInsertsWithTheSameAddressKeepTheirOwnBaseAndReturnAfterUndo() throws {
        var (song, track) = try pluginSong()
        let trackSlot = InsertID(), masterSlot = InsertID()
        let component = PluginComponent(type: PluginComponent.code("aufx"), subtype: PluginComponent.code("Gain"),
                                        manufacturer: PluginComponent.code("Test"), name: "Gain", manufacturerName: "Test")
        try Command.addInsert(track: track, id: trackSlot, plugin: component, index: nil).apply(to: &song)
        try Command.addMasterInsert(id: masterSlot, plugin: component, index: nil).apply(to: &song)
        let clean = song
        let trackTarget = ParameterAddress.plugin(track, PluginParameter(.insert(trackSlot), address: 7))
        let masterTarget = ParameterAddress(.master, .plugin(PluginParameter(.insert(masterSlot), address: 7)))
        for (target, base) in [(trackTarget, 0.1), (masterTarget, 0.3)] {
            try Command.setAutomation(target, points: [AutomationPoint(tick: 0, value: base)]).apply(to: &song)
            try Command.setModRoute(ModulationRoute(source: .heartRate, target: target, depth: 0.5)).apply(to: &song)
        }
        let inputs = ModulationInputs(), core = EngineCore(sampleRate: rate)
        let first = AffineEffect(factor: 1, offset: 0, sampleRate: rate, insert: trackSlot)
        let second = AffineEffect(factor: 1, offset: 0, sampleRate: rate, insert: masterSlot)
        func publish(_ project: Project, generation: UInt64) {
            core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: [track: 0],
                                        sampleRate: rate, generation: generation, effects: [track: [first]],
                                        masterEffects: [second], modulation: inputs))
        }
        inputs.allowHostedBody(true)
        inputs.set(.heartRate, 1)
        publish(song, generation: 1)
        _ = render(core, frames: 512)
        XCTAssertEqual(try XCTUnwrap(first.changes.last), 60, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(second.changes.last), 80, accuracy: 0.0001)
        publish(clean, generation: 2)
        _ = render(core, frames: 512)
        XCTAssertEqual(try XCTUnwrap(first.changes.last), 10, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(second.changes.last), 30, accuracy: 0.0001)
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
                        inserts: [any HostedProcessor] = [], modulation: ModulationInputs? = nil) -> EngineCore {
        let engine = EngineCore(sampleRate: rate)
        engine.setClickEnabled(false)
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: project)
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                      sampleRate: rate, generation: 1, units: [track: unit], effects: [track: inserts], modulation: modulation))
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
}
