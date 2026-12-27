import EchoelCore
@testable import EchoelKernels
import XCTest
@testable import EchoelEngine

/// An instrument in pure Swift that notes every channel message the engine hands it, with the
/// absolute frame it plays on. No Audio Unit, so this runs where AudioToolbox does not.
private final class ListeningInstrument: HostedInstrument, @unchecked Sendable {
    let sampleRate: Double
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    private var clock: Int64 = 0
    private var pending: [(offset: Int, status: UInt8, data1: UInt8, data2: UInt8)] = []
    private(set) var heard: [(frame: Int64, status: UInt8, data1: UInt8, data2: UInt8)] = []

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
    }

    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}
    func noteOn(pitch: UInt8, velocity: UInt8, offset: Int) { pending.append((offset, 0x90, pitch, velocity)) }
    func noteOff(pitch: UInt8, offset: Int) { pending.append((offset, 0x80, pitch, 0)) }
    func control(status: UInt8, _ data1: UInt8, _ data2: UInt8, offset: Int) {
        pending.append((offset, status, data1, data2))
    }
    func allNotesOff(offset: Int) { pending.append((offset, 0xB0, 123, 0)) }

    func render(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
                gainLeft: Float, gainRight: Float) {
        for event in pending {
            heard.append((clock + Int64(event.offset), event.status, event.data1, event.data2))
        }
        pending.removeAll()
        clock += Int64(frames)
    }
}

/// A hosted instrument hears what a host passes on from a played controller: besides notes, the
/// wheels and the controllers, also channel pressure, poly pressure and a program change (AUH-5d,
/// the engine half). Before this, the live path handed a plugin track only controllers and the
/// pitch wheel, and the other three were dropped on the render thread.
final class LiveChannelMessagesReachAHostedInstrumentTests: XCTestCase {
    private let rate = 48_000.0

    func testPressureProgramChangeAndPolyPressurePlayedLiveReachTheInstrumentAtTheNextBlock() throws {
        let (project, track) = try pluginSong()
        let unit = ListeningInstrument(sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        render(core, frames: 512)
        core.playLive(slot: 0, status: 0xD0, 90, 0)
        core.playLive(slot: 0, status: 0xC0, 7, 0)
        core.playLive(slot: 0, status: 0xA0, 60, 44)
        render(core, frames: 512)

        let kinds: Set<UInt8> = [0xA0, 0xC0, 0xD0]
        let heard = unit.heard.filter { (event: (frame: Int64, status: UInt8, data1: UInt8, data2: UInt8)) -> Bool in
            kinds.contains(event.status & 0xF0)
        }
        let statuses: [UInt8] = heard.map { $0.status & 0xF0 }
        let firstBytes: [UInt8] = heard.map { $0.data1 }
        let secondBytes: [UInt8] = heard.map { $0.data2 }
        let frames: [Int64] = heard.map { $0.frame }
        XCTAssertEqual(statuses, [0xD0, 0xC0, 0xA0], "pressure, program change and poly pressure, in the order played")
        XCTAssertEqual(firstBytes, [90, 7, 60], "the pressure, the program and the key")
        XCTAssertEqual(secondBytes, [0, 0, 44], "one data byte for pressure and program change, the key's pressure for poly")
        XCTAssertEqual(frames, [512, 512, 512], "at the start of the block after they were played")
    }

    func testDisconnectedWheelReturnsToCentreBeforeTheNextKeyWithoutPanic() throws {
        let (project, track) = try pluginSong()
        let unit = ListeningInstrument(sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        render(core, frames: 512)
        core.playLive(slot: 0, status: 0xE2, 0, 0, source: 7)
        render(core, frames: 512)
        let start = unit.heard.count
        core.disconnectLiveSource(source: 7)
        core.disconnectLiveSource(source: 7)
        core.playLive(slot: 0, status: 0x90, 69, 100, source: 2)
        render(core, frames: 512)
        let events = unit.heard.dropFirst(start)
        XCTAssertEqual(events.map { $0.status }, [0xE0, 0x90])
        XCTAssertEqual(events.map { $0.data1 }, [0, 69])
        XCTAssertEqual(events.map { $0.data2 }, [64, 100])
        XCTAssertEqual(events.map { $0.frame }, [1024, 1024])
    }

    func testOnlyTheLastWheelOwnsTheHostedChannel() throws {
        let (project, track) = try pluginSong()
        let unit = ListeningInstrument(sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        render(core, frames: 512)
        core.playLive(slot: 0, status: 0xE0, 0, 0, source: 5)
        core.playLive(slot: 0, status: 0xE1, 1, 64, source: 6)
        core.disconnectLiveSource(source: 5)
        core.resetVideoPadSource(source: 6)
        render(core, frames: 512)
        XCTAssertEqual(unit.heard.filter { $0.status & 0xF0 == 0xE0 }.map { $0.data1 }, [0, 1])
        core.disconnectLiveSource(source: 6)
        core.playLive(slot: 0, status: 0xE0, 0, 64, source: 7)
        core.disconnectLiveSource(source: 7)
        render(core, frames: 512)
        XCTAssertEqual(unit.heard.filter { $0.status & 0xF0 == 0xE0 }.map { $0.data1 }, [0, 1, 0, 0])
    }

    func testPortLossLiftsOnlyItsOwnHostedPedalBeforeAnotherKey() throws {
        let (project, track) = try pluginSong()
        let unit = ListeningInstrument(sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        render(core, frames: 512)
        core.playLive(slot: 0, status: 0x92, 60, 90, source: 5)
        core.playLive(slot: 0, status: 0xB2, 64, 127, source: 5)
        render(core, frames: 512)
        let start = unit.heard.count
        core.playLive(slot: 0, status: 0x82, 60, 0, source: 5)
        core.disconnectLiveSource(source: 5)
        core.disconnectLiveSource(source: 5)
        core.playLive(slot: 0, status: 0x90, 67, 100, source: 6)
        render(core, frames: 512)
        let events = unit.heard.dropFirst(start)
        XCTAssertEqual(events.map { $0.status }, [0x80, 0xB0, 0x90])
        XCTAssertEqual(events.map { $0.data1 }, [60, 64, 67])
        XCTAssertEqual(events.map { $0.data2 }, [0, 0, 100])
    }

    func testWheelAndPedalCanBelongToDifferentPortsOnOneUnit() throws {
        let (project, track) = try pluginSong()
        let unit = ListeningInstrument(sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        render(core, frames: 512)
        core.playLive(slot: 0, status: 0xE0, 0, 32, source: 5)
        core.playLive(slot: 0, status: 0xB0, 64, 127, source: 5)
        core.playLive(slot: 0, status: 0xB0, 64, 80, source: 6)
        render(core, frames: 512)
        let start = unit.heard.count
        core.disconnectLiveSource(source: 5)
        render(core, frames: 512)
        XCTAssertEqual(unit.heard.dropFirst(start).map { $0.status }, [0xE0])
        core.disconnectLiveSource(source: 6)
        render(core, frames: 512)
        XCTAssertEqual(unit.heard.dropFirst(start).map { $0.data1 }, [0, 64])
    }

    func testWaitingPortCannotResetNewerHostedControlsWhenItGetsAFreeSlot() throws {
        let (project, track) = try pluginSong()
        let unit = ListeningInstrument(sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        render(core, frames: 512)
        for source: UInt8 in [5, 7] {
            core.playLive(slot: 0, status: 0xB0, 64, 127, source: source)
            core.playLive(slot: 0, status: 0xE0, source, 31, source: source)
        }
        render(core, frames: 512)
        let start = unit.heard.count
        let id = (UInt(1) << 40) | 51
        let slots = Array<UInt8>(1...7)
        XCTAssertNil(LiveKeys.PortTag(identifier: id, occupied: slots))
        core.disconnectLiveSource(source: 5)
        let replacement = try XCTUnwrap(LiveKeys.PortTag(identifier: id, occupied: slots.filter { $0 != 5 }))
        core.disconnectLiveSource(source: replacement.source)
        render(core, frames: 512)
        XCTAssertEqual(unit.heard.count, start)
        core.disconnectLiveSource(source: 7)
        render(core, frames: 512)
        let resets = unit.heard.dropFirst(start)
        XCTAssertEqual(resets.count, 2)
        XCTAssertTrue(resets.contains { $0.status == 0xB0 && $0.data1 == 64 && $0.data2 == 0 })
        XCTAssertTrue(resets.contains { $0.status == 0xE0 && $0.data1 == 0 && $0.data2 == 64 })
    }

    func testPortLossRespectsSequencedSustainAndAnAlreadyLiftedPedal() throws {
        var (project, track) = try pluginSong()
        let clip = try XCTUnwrap(project.track(track)?.clips.first?.id)
        let sustain = ControlChange(kind: .controller(number: 64), start: 60, value: 127)
        try Command.setControls(clip, [sustain]).apply(to: &project)
        let unit = ListeningInstrument(sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        core.play()
        render(core, frames: 512)
        core.playLive(slot: 0, status: 0xB0, 64, 90, source: 5)
        for _ in 0..<3 { render(core, frames: 512) }
        core.disconnectLiveSource(source: 5)
        core.playLive(slot: 0, status: 0xB0, 64, 100, source: 6)
        core.playLive(slot: 0, status: 0xB0, 64, 0, source: 6)
        core.disconnectLiveSource(source: 6)
        render(core, frames: 512)
        XCTAssertEqual(unit.heard.filter { $0.status == 0xB0 && $0.data1 == 64 }.map { $0.data2 }, [90, 127, 100, 0])
    }

    func testPortLossCannotUndoANewerSequencedBend() throws {
        var (project, track) = try pluginSong()
        let clip = try XCTUnwrap(project.track(track)?.clips.first?.id)
        try Command.setControls(clip, [ControlChange(kind: .pitchBend, start: 60, value: 12_288)]).apply(to: &project)
        let unit = ListeningInstrument(sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        core.play()
        render(core, frames: 512)
        core.playLive(slot: 0, status: 0xE0, 0, 0, source: 5)
        for _ in 0..<3 { render(core, frames: 512) }
        core.disconnectLiveSource(source: 5)
        render(core, frames: 512)
        XCTAssertEqual(unit.heard.filter { $0.status & 0xF0 == 0xE0 }.map { $0.data2 }, [0, 96])
    }

    func testControllerResetDoesNotLeaveASecondPedalReleaseQueued() throws {
        for controller: UInt8 in [120, 121, 123] {
            let (project, track) = try pluginSong()
            let unit = ListeningInstrument(sampleRate: rate)
            let core = engine(project, track: track, unit: unit)
            render(core, frames: 512)
            core.playLive(slot: 0, status: 0xB0, 64, 127, source: 5)
            core.playLive(slot: 0, status: 0xB0, controller, 0, source: 5)
            render(core, frames: 512)
            let start = unit.heard.count
            core.disconnectLiveSource(source: 5)
            render(core, frames: 512)
            XCTAssertTrue(unit.heard.dropFirst(start).isEmpty)
        }
    }

    func testPortLossDoesNotLiftAPedalOnAReplacementUnit() throws {
        let (project, track) = try pluginSong()
        let original = ListeningInstrument(sampleRate: rate)
        let core = engine(project, track: track, unit: original)
        render(core, frames: 512)
        core.playLive(slot: 0, status: 0xB0, 64, 127, source: 5)
        render(core, frames: 512)
        XCTAssertTrue(original.heard.contains { $0.status == 0xB0 && $0.data1 == 64 })

        let replacement = ListeningInstrument(sampleRate: rate)
        var slots = SlotAssigner(capacity: core.slotCapacity)
        slots.update(for: project)
        core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                    sampleRate: rate, generation: 2, units: [track: replacement], effects: [track: []]))
        render(core, frames: 512)
        core.disconnectLiveSource(source: 5)
        core.playLive(slot: 0, status: 0x90, 69, 100, source: 2)
        render(core, frames: 512)
        XCTAssertFalse(replacement.heard.contains { $0.status == 0xB0 && $0.data1 == 64 })
        XCTAssertTrue(replacement.heard.contains { $0.status == 0x90 && $0.data1 == 69 })
    }

    func testPortLossDoesNotBendAReplacementUnitOnTheSameTrack() throws {
        let (project, track) = try pluginSong()
        let original = ListeningInstrument(sampleRate: rate)
        let core = engine(project, track: track, unit: original)
        render(core, frames: 512)
        core.playLive(slot: 0, status: 0xE0, 0, 0, source: 5)
        render(core, frames: 512)
        XCTAssertTrue(original.heard.contains { $0.status == 0xE0 })

        let replacement = ListeningInstrument(sampleRate: rate)
        var slots = SlotAssigner(capacity: core.slotCapacity)
        slots.update(for: project)
        core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                    sampleRate: rate, generation: 2, units: [track: replacement], effects: [track: []]))
        render(core, frames: 512)
        core.disconnectLiveSource(source: 5)
        core.playLive(slot: 0, status: 0x90, 69, 100, source: 2)
        render(core, frames: 512)
        XCTAssertFalse(replacement.heard.contains { $0.status == 0xE0 })
        XCTAssertTrue(replacement.heard.contains { $0.status == 0x90 && $0.data1 == 69 })
    }

    /// A plugin track, optionally empty for recording. Otherwise one note starts one beat in.
    private func pluginSong(empty: Bool = false) throws -> (Project, TrackID) {
        var project = Project(tempo: 120)
        let track = TrackID(), clip = ClipID()
        let plugin = PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("Lstn"),
                                     manufacturer: PluginComponent.code("Test"), name: "Listen", manufacturerName: "Test")
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try Command.setInstrumentPlugin(track, plugin).apply(to: &project)
        if empty { return (project, track) }
        try Command.createClip(track: track, id: clip, name: "C", length: MusicalTime.ticksPerBar(.common)).apply(to: &project)
        try Command.addNotes(clip, [Note(pitch: 60, velocity: 100, start: 960, length: 480)]).apply(to: &project)
        try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        return (project, track)
    }

    private func engine(_ project: Project, track: TrackID, unit: any HostedInstrument) -> EngineCore {
        let engine = EngineCore(sampleRate: rate)
        engine.setClickEnabled(false)
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: project)
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                      sampleRate: rate, generation: 1, units: [track: unit], effects: [track: []]))
        return engine
    }

    private func render(_ engine: EngineCore, frames: Int) {
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        left.withUnsafeMutableBufferPointer { (l: inout UnsafeMutableBufferPointer<Float>) in
            right.withUnsafeMutableBufferPointer { (r: inout UnsafeMutableBufferPointer<Float>) in
                guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                engine.render(frameCount: frames, left: lp, right: rp)
            }
        }
    }

    func testAWheelBentBeforeTheLoopWrapStillReturnsToRestWhenItsPortIsLost() throws {
        let (project, track) = try pluginSong()
        let unit = ListeningInstrument(sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        core.setLoop(0..<3_840)
        core.play()
        render(core, frames: 512)
        core.playLive(slot: 0, status: 0xE0, 0, 0, source: 5)
        // One bar at 120 BPM is 96,000 frames: render past the wrap.
        for _ in 0..<200 { render(core, frames: 512) }
        XCTAssertEqual(core.wrapCount, 1)
        core.disconnectLiveSource(source: 5)
        render(core, frames: 512)
        // Either the unit's own all notes off (which centres the wheel) or an explicit centre must come after the bend.
        let last = try XCTUnwrap(unit.heard.last { (event: (frame: Int64, status: UInt8, data1: UInt8, data2: UInt8)) -> Bool in
            event.status & 0xF0 == 0xE0 || (event.status == 0xB0 && event.data1 == 123)
        })
        XCTAssertTrue(last.status == 0xB0 || (last.data1 == 0 && last.data2 == 64),
                      "the lost port's wheel must not leave the plugin bent")
    }

    func testPortLossReleasesTheHostedChannelPressureItLeft() throws {
        let (project, track) = try pluginSong()
        let unit = ListeningInstrument(sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        render(core, frames: 512)
        core.playLive(slot: 0, status: 0xD0, 90, 0, source: 5)
        render(core, frames: 512)
        core.disconnectLiveSource(source: 5)
        render(core, frames: 512)
        XCTAssertEqual(unit.heard.filter { $0.status & 0xF0 == 0xD0 }.map { $0.data1 }, [90, 0])
    }

    /// All notes off leaves the modulation wheel up, so a Stop must not make the engine forget it.
    func testAModulationWheelLeftUpGoesDownWithItsPortAlsoAfterStop() throws {
        let (project, track) = try pluginSong()
        let unit = ListeningInstrument(sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        core.play()
        render(core, frames: 512)
        core.playLive(slot: 0, status: 0xB0, 1, 100, source: 5)
        render(core, frames: 512)
        core.stop()
        render(core, frames: 512)
        core.disconnectLiveSource(source: 6)
        core.disconnectLiveSource(source: 5)
        core.disconnectLiveSource(source: 5)
        render(core, frames: 512)
        XCTAssertEqual(unit.heard.filter { $0.status == 0xB0 && $0.data1 == 1 }.map { $0.data2 }, [100, 0])
    }

    func testASequencedModulationWheelIsNotTakenDownWithALostPort() throws {
        var (project, track) = try pluginSong()
        let clip = try XCTUnwrap(project.track(track)?.clips.first?.id)
        try Command.setControls(clip, [ControlChange(kind: .controller(number: 1), start: 960, value: 70)]).apply(to: &project)
        let unit = ListeningInstrument(sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        core.playLive(slot: 0, status: 0xB0, 1, 100, source: 5)
        core.play()
        for _ in 0..<60 { render(core, frames: 512) }
        core.disconnectLiveSource(source: 5)
        render(core, frames: 512)
        XCTAssertEqual(unit.heard.filter { $0.status == 0xB0 && $0.data1 == 1 }.map { $0.data2 }, [100, 70])
    }

    func testEveryPassOfALoopHearsTheWheelWhereTheClipLeftIt() throws {
        let (plain, track) = try pluginSong()
        var project = plain
        let clip = try XCTUnwrap(project.track(track)?.clips.first?.id)
        // The clip pulls the wheel all the way down on its first tick and leaves it there; its one note is on beat 2.
        try Command.setControls(clip, [ControlChange(kind: .pitchBend, start: 0, value: 0)]).apply(to: &project)
        let unit = ListeningInstrument(sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        core.setLoop(480..<3_840)
        core.play()
        for _ in 0..<400 { render(core, frames: 512) }
        // Where the wheel stands at each strike. All notes off centres it, as `HostedUnit.allNotesOff` does.
        var wheel: [UInt8] = [0, 64]
        var atStrikes: [[UInt8]] = []
        for event in unit.heard {
            switch event.status {
            case 0xE0: wheel = [event.data1, event.data2]
            case 0xB0 where event.data1 == 123: wheel = [0, 64]
            case 0x90: atStrikes.append(wheel)
            default: break
            }
        }
        XCTAssertEqual(atStrikes, [[0, 0], [0, 0], [0, 0]], "the second and third pass play the clip as the first did")
    }

    /// The wheel, the pedal and a controller set on the first tick, and one note on beat 2.
    private func movedSong(_ controls: [ControlChange]) throws -> (Project, TrackID) {
        var (project, track) = try pluginSong()
        let clip = try XCTUnwrap(project.track(track)?.clips.first?.id)
        try Command.setControls(clip, controls).apply(to: &project)
        return (project, track)
    }

    private func controls(_ unit: ListeningInstrument, from start: Int = 0) -> [[UInt8]] {
        unit.heard.dropFirst(start).filter { $0.status == 0xE0 || $0.status == 0xB0 }.map { [$0.status, $0.data1, $0.data2] }
    }

    func testAStartAndASeekInsideAClipFindTheControllersWhereTheClipLeftThem() throws {
        let (project, track) = try movedSong([ControlChange(kind: .pitchBend, start: 0, value: 0),
                                              ControlChange(kind: .controller(number: 74), start: 0, value: 20),
                                              ControlChange(kind: .controller(number: 74), start: 1_920, value: 90)])
        let unit = ListeningInstrument(sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        core.seek(toSample: 12_000)                         // tick 480, before the note
        render(core, frames: 512)
        let start = unit.heard.count
        core.play()
        render(core, frames: 512)
        XCTAssertEqual(controls(unit, from: start), [[0xE0, 0, 0], [0xB0, 74, 20]], "the start hears both")
        let seek = unit.heard.count
        core.seek(toSample: 60_000)                         // tick 2,400, past the second value
        render(core, frames: 512)
        XCTAssertEqual(controls(unit, from: seek).suffix(2), [[0xE0, 0, 0], [0xB0, 74, 90]], "and so does a seek")
        let end = unit.heard.count
        core.seek(toSample: 2 * 96_000)                     // past the clip, where the wheel is at rest
        render(core, frames: 512)
        let wheel = controls(unit, from: end).last { $0[0] == 0xE0 || $0[1] == 123 }
        XCTAssertTrue(wheel == [0xB0, 123, 0] || wheel == [0xE0, 0, 64], "nothing stays bent behind the clip")
    }

    /// What was set before the loop stands through it, so a wrap needs no sweep: a key held live
    /// sounds on, and a wheel the player moves inside a song that has it at rest stays theirs.
    func testAValueSetBeforeTheLoopCutsNoLiveKeyAtTheWrap() throws {
        let (project, track) = try movedSong([ControlChange(kind: .pitchBend, start: 0, value: 0)])
        let unit = ListeningInstrument(sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        core.setLoop(480..<1_920)
        core.play()
        for _ in 0..<100 { render(core, frames: 512) }      // past the first wrap at sample 48,000
        XCTAssertEqual(core.wrapCount, 1)
        core.playLive(slot: 0, status: 0x90, 72, 100, source: 3)
        render(core, frames: 512)
        let start = unit.heard.count
        for _ in 0..<150 { render(core, frames: 512) }
        XCTAssertEqual(core.wrapCount, 3)
        let later = unit.heard.dropFirst(start)
        XCTAssertFalse(later.contains { $0.status == 0xB0 && $0.data1 == 123 }, "the held key is not swept away")
        XCTAssertFalse(later.contains { $0.status == 0x80 && $0.data1 == 72 })
        core.seek(toSample: 2 * 96_000)
        render(core, frames: 512)
        let bends = unit.heard.filter { $0.status == 0xE0 }
        XCTAssertEqual(bends.last.map { [$0.data1, $0.data2] }, [0, 64], "behind the clip the wheel is centred, the key still held")
        XCTAssertFalse(unit.heard.dropFirst(start).contains { $0.status == 0x80 && $0.data1 == 72 })
    }

    func testALoopWhoseWheelIsAtRestLeavesALiveWheelAlone() throws {
        // Bent and brought back within the first beat, before the loop starts.
        let (project, track) = try movedSong([ControlChange(kind: .pitchBend, start: 0, value: 0),
                                              ControlChange(kind: .pitchBend, start: 240, value: 8_192)])
        let unit = ListeningInstrument(sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        core.setLoop(480..<1_920)
        core.play()
        for _ in 0..<100 { render(core, frames: 512) }
        core.playLive(slot: 0, status: 0xE0, 0, 100, source: 3)
        for _ in 0..<150 { render(core, frames: 512) }
        XCTAssertEqual(core.wrapCount, 3)
        XCTAssertEqual(unit.heard.last { $0.status == 0xE0 }.map { [$0.data1, $0.data2] }, [0, 100])
    }

    /// A pedal down since before the loop is lifted at each wrap, so nothing piles up, and pressed
    /// again before the first key.
    func testAPedalHeldIntoALoopIsPressedAgainInEveryPass() throws {
        let (project, track) = try movedSong([ControlChange(kind: .controller(number: 64), start: 0, value: 127)])
        let unit = ListeningInstrument(sampleRate: rate)
        let core = engine(project, track: track, unit: unit)
        core.setLoop(480..<1_920)
        core.play()
        for _ in 0..<250 { render(core, frames: 512) }
        XCTAssertEqual(core.wrapCount, 3)
        let pedals = unit.heard.compactMap { event -> UInt8? in
            guard event.status == 0xB0, event.data1 == 64 || event.data1 == 123 else { return nil }
            return event.data1 == 64 ? event.data2 : 0
        }
        XCTAssertEqual(pedals.drop { $0 == 0 }, [127, 0, 127, 0, 127, 0, 127])
    }
}

extension LiveChannelMessagesReachAHostedInstrumentTests {
    private func message(_ frame: Int64, _ port: UInt8, _ status: UInt8, _ a: UInt8, _ b: UInt8) -> LoopRecording.Event {
        .init(moment: .init(sample: frame, played: frame), status: status, data1: a, data2: b, source: port)
    }

    private func unplug(_ frame: Int64, _ port: UInt8) -> LoopRecording.Event {
        .init(moment: .init(sample: frame, played: frame), status: 0, data1: 0, data2: 0,
              noteControl: .videoPadDisconnect, source: port)
    }

    private func recorded(_ events: [LoopRecording.Event], hosted: Bool = true, latency: Int64 = 0) throws -> LoopRecording.MIDIPass {
        let passes = LoopRecording.midiPasses(events, from: .init(sample: 0, played: 0),
                                              to: .init(sample: 12_000, played: 12_000), wraps: [], loop: nil,
                                              latency: latency, time: TimeConversion(bpm: 120, sampleRate: rate),
                                              meter: Project(tempo: 120).meterMap, hostedInstrument: hosted)
        return try XCTUnwrap(passes.first)
    }

    func testReopenedHostedTakeCentresTheWheelAndLiftsThePedalBeforeTheNextKey() throws {
        let events = [
            message(300, 7, 0x92, 60, 100), message(600, 7, 0xE2, 1, 16),
            message(900, 7, 0xB2, 64, 127), message(1_200, 7, 0x82, 60, 0),
            unplug(1_200, 7), unplug(1_500, 7),
            message(2_400, 2, 0x90, 69, 90), message(3_600, 2, 0x80, 69, 0)
        ]
        let pass = try recorded(events, latency: 100)
        var (song, track) = try pluginSong(empty: true)
        for command in LoopRecording.midiCommands([pass], track: track, firstNumber: 1) {
            try command.apply(to: &song)
        }
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(song))
        let unit = ListeningInstrument(sampleRate: rate)
        let core = engine(reopened, track: track, unit: unit)
        core.play()
        for _ in 0..<8 { render(core, frames: 512) }
        let bends = unit.heard.filter { $0.status == 0xE0 }
        let pedals = unit.heard.filter { $0.status == 0xB0 && $0.data1 == 64 }
        XCTAssertEqual(bends.map { Int($0.data1) + 128 * Int($0.data2) }, [2_049, 8_192])
        XCTAssertEqual(bends.map { $0.frame }, [500, 1_100])
        XCTAssertEqual(pedals.map { $0.data2 }, [127, 0])
        XCTAssertEqual(pedals.map { $0.frame }, [800, 1_100])
        XCTAssertEqual(unit.heard.filter { $0.status == 0x90 }.map { $0.frame }, [200, 2_300])
        XCTAssertEqual(try recorded(events, hosted: false).controls.map { $0.value }, [2_049, 127])
    }

    func testRecordedWheelAndPedalHaveIndependentLastWritersAcrossChannels() throws {
        let pass = try recorded([
            message(0, 3, 0x90, 60, 101), message(100, 3, 0xE1, 0, 16),
            message(200, 3, 0xB1, 64, 127), message(300, 5, 0xEE, 1, 64),
            unplug(400, 3), unplug(500, 9), unplug(600, 5),
            message(600, 5, 0xE0, 127, 127), message(700, 5, 0xE0, 0, 64),
            message(800, 5, 0xB0, 64, 0), unplug(900, 5)
        ])
        XCTAssertEqual(pass.controls.map { $0.value }, [2_048, 127, 8_193, 0, 8_192, 16_383, 8_192, 0])
        XCTAssertEqual(pass.controls.map { $0.start }, [4, 8, 12, 16, 24, 24, 28, 32])
    }

    /// The take says what the unit heard: its port takes the modulation wheel down, all notes off does not.
    func testARecordedModulationWheelGoesDownWithItsPortButNotWithAllNotesOff() throws {
        let pass = try recorded([
            message(0, 3, 0x90, 60, 101), message(100, 3, 0xB0, 1, 90),
            message(200, 3, 0xB0, 123, 0), unplug(300, 9), unplug(400, 3), unplug(500, 3)
        ])
        XCTAssertEqual(pass.controls.map { $0.value }, [90, 0])
        XCTAssertEqual(pass.controls.map { $0.start }, [4, 16])
    }

    func testLatencyPlacesTheDisconnectBeforeTheWrapWithoutChangingTheNextPass() throws {
        var lost = unplug(100, 0)
        lost.moment.played = 192_100
        var next = message(2_000, 1, 0x90, 64, 90)
        next.moment.played = 194_000
        var later = unplug(3_000, 2)
        later.moment.played = 195_000
        let events = [
            message(189_000, 0, 0x90, 60, 90), message(190_000, 0, 0xE0, 0, 32),
            message(191_000, 2, 0xB0, 64, 127), lost, next, later
        ]
        let passes = LoopRecording.midiPasses(events, from: .init(sample: 0, played: 0),
                                              to: .init(sample: 48_000, played: 240_000), wraps: [192_000],
                                              loop: 0..<7_680, latency: 500, time: TimeConversion(bpm: 120, sampleRate: rate),
                                              meter: Project(tempo: 120).meterMap, hostedInstrument: true)
        let first = try XCTUnwrap(passes.first)
        XCTAssertEqual(passes.count, 2)
        XCTAssertEqual(first.controls.map { $0.value }, [4_096, 127, 8_192])
        XCTAssertEqual(first.controls.last.map { $0.start + first.start }, 7_664)
        XCTAssertEqual(passes.last?.controls, [])
    }

    func testHostedChannelModeResetsAreRecordedOnceAsPlayableControls() throws {
        for mode: UInt8 in [120, 121, 123] {
            let pass = try recorded([
                message(0, 1, 0x90, 64, 88), message(100, 1, 0xEF, 0, 0),
                message(200, 2, 0xB0, 64, 64), message(300, 4, 0xB0, mode, 0),
                unplug(400, 1), unplug(500, 2)
            ])
            XCTAssertEqual(pass.controls.map { $0.value }, [0, 64, 0, 8_192])
            XCTAssertEqual(pass.controls.map { $0.start }, [4, 8, 12, 12])
            XCTAssertTrue(pass.controls.allSatisfy { $0.isValid })
            XCTAssertEqual(pass.notes.first?.length, mode == 121 ? 480 : 12)
        }
    }
}
