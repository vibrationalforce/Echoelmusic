import CoreMIDI
import Darwin
import EchoelCore
import EchoelEngine
import Foundation
import Observation
import Synchronization
import os

/// Where live MIDI goes: the engine core that is playing and the slot of the track that plays
/// along. Read on the MIDI thread, written on the main thread.
final class LiveRouter: Sendable {
    /// An exact binding prevents a late expression from an old sample, or from a reused
    /// engine slot, affecting the picture or spatial gesture after a replacement.
    /// A rhythm kit remembers the last gesture without publishing a video cursor.
    struct VideoPads: Equatable, Sendable {
        let track: TrackID
        let sample: MediaID
        let count: Int
        let generation: Int

        init?(track: Track?, in project: Project, generation: Int) {
            guard let track,
                  VideoPadPlan.source(for: track, in: project) != nil || WorldKit.isExpressive(track: track, in: project),
                  let id = track.instrument.sample, let pads = track.instrument.slices else { return nil }
            self.track = track.id
            sample = id
            count = pads.count
            self.generation = generation
        }
    }

    /// The frame loop copies a small value. No rendering, dispatch or decoding on a MIDI callback.
    func videoPadSignal() -> VideoPadSignal? {
        target.withLock { $0.videoMonitor?.signal }
    }

    private struct Target: @unchecked Sendable {
        var core: EngineCore?
        var slot: Int?
        var directSynthSlots: Set<Int> = []
        var videoPads: VideoPads?
        var videoMonitor: VideoPadMonitor?
        /// The held keys, each with the slot and the pitch it sounds: a key released after the
        /// live track changed still ends the note it started.
        var keys = LiveKeys()
        /// A pedal can span several tracks. Fold source IDs exactly as LiveKeys and the synth do.
        var pedalDown = [UInt64](repeating: 0, count: LiveKeys.sourceCapacity)
        /// So can a wheel or the pressure.
        var expression = LiveExpression()
        /// What each keyboard announced about its fingers' channels.
        var fingers = MPEPorts()

        /// The name a key is held under. On a finger's channel of an announced zone the key has none
        /// of its own, whatever `native` a MIDI 2.0 message gives it: the finger names the voice. A
        /// key struck before the zone came or went keeps the name it was struck with. Video pads read
        /// the messages themselves, under the names these carry.
        func keyName(source: UInt8, channel: UInt8, key: UInt8, native: UInt64) -> UInt64 {
            guard native != 0, keys.held(source: source, channel: channel, key: key, owner: native) == nil else { return native }
            let isFingers = videoPads == nil && fingers.owner(source: source, channel: channel) != 0
            return isFingers || keys.held(source: source, channel: channel, key: key) != nil ? 0 : native
        }

        /// Whether `channel` holds a key on the built-in synth, on whatever track is live now.
        func holdsVoice(source: UInt8, channel: UInt8) -> Bool {
            fingers.owner(source: source, channel: channel) != 0 && (0...127).contains { key in
                keys.held(source: source, channel: channel, key: key).map { directSynthSlots.contains($0.slot) } == true
            }
        }
    }

    /// Also what keeps the engine's live ring single-producer (`EngineCore.playLive`): the MIDI
    /// input and the keys on the screen (`PlayKeysView`) both push under it. Never taken on the
    /// render thread, which only drains the ring.
    private let target = Mutex(Target())

    /// A note, bend or controller as it was played while a MIDI take records: the output sample
    /// the engine had reached, and the message.
    struct Captured: Sendable {
        let moment: LoopRecording.Moment
        let status: UInt8
        let data1: UInt8
        let data2: UInt8
        var owner: UInt64 = 0
        var noteControl: LoopRecording.NoteControl?
        var source: UInt8 = 0

        var event: LoopRecording.Event {
            .init(moment: moment, status: status, data1: data1, data2: data2, owner: owner, noteControl: noteControl, source: source)
        }
    }

    /// Nil while nothing records. The MIDI thread appends; never the render thread.
    private let capture = Mutex<[Captured]?>(nil)
    private struct OriginalTake: Sendable {
        var captured = MPEPerformance()
        var midi2 = MIDI2Performance()
        let preferredSource: UInt64?
        let origin = mach_absolute_time()
        let framesPerHostTick: Double

        init(preferredSource: UInt64?) {
            self.preferredSource = preferredSource
            var base = mach_timebase_info_data_t()
            mach_timebase_info(&base)
            framesPerHostTick = 48_000e-9 * Double(max(base.numer, 1)) / Double(max(base.denom, 1))
        }
        func frame(at time: UInt64) -> Int64 {
            time > origin ? Int64((Double(time - origin) * framesPerHostTick).rounded()) : 0
        }
    }
    private let performance = Mutex<OriginalTake?>(nil)
    let originalThru = MPELiveThru()
    private let nativeMIDI2Sources = Mutex<Set<UInt64>>([])

    func setNativeMIDI2Sources(_ sources: Set<UInt64>) {
        let removed = nativeMIDI2Sources.withLock { previous in
            let removed = previous.subtracting(sources)
            previous = sources
            return removed
        }
        guard !removed.isEmpty else { return }
        for source in removed { releaseKeys { $0.releaseNext(nativeSource: source) } }
        performance.withLock { take in
            guard let frame = take?.frame(at: mach_absolute_time()) else { return }
            for source in removed { take?.midi2.disconnected(source, at: frame) }
        }
    }

    func recordOriginalMIDI2(source: UInt64, time: UInt64, first: UInt32, second: UInt32) {
        guard nativeMIDI2Sources.withLock({ $0.contains(source) }) else { return }
        performance.withLock { take in
            guard take?.preferredSource == nil,
                  let frame = take?.frame(at: time == 0 ? mach_absolute_time() : time) else { return }
            take?.midi2.receive(source: source, frame: frame, first: first, second: second)
        }
    }

    struct OriginalRecordings: Sendable {
        let midi1: MPEPerformance
        let midi2: MIDI2Performance
        let frames: Int64
    }

    /// The original keeps the wire channels, even when learn consumes a gesture.
    func recordOriginal(source: UInt64, time: UInt64, group: UInt8, status: UInt8, _ first: UInt8, _ second: UInt8) {
        if group == 0 { originalThru.receive(source: source, status: status, first, second) }
        performance.withLock { take in
            guard let frame = take?.frame(at: time == 0 ? mach_absolute_time() : time) else { return }
            if let preferred = take?.preferredSource, preferred != source || group != 0 { return }
            take?.captured.receive(source: source, frame: frame, status: status, first, second)
        }
    }

    func endOriginalSource(_ source: UInt64) {
        performance.withLock { take in
            guard let frame = take?.frame(at: mach_absolute_time()) else { return }
            take?.captured.disconnected(source, at: frame)
            take?.midi2.disconnected(source, at: frame)
        }
    }

    /// Set by the first note this router plays in the run, which goes into the diagnostics log
    /// (`receive`).
    private let playedFirstNote = Atomic<Bool>(false)

    /// `lock` maps each key to the pitch it plays (`LiveKeys.lock(for:instrument:)`); nil plays every
    /// key as itself. A held key keeps the pitch it struck when the lock changes.
    func set(core: EngineCore?, slot: Int?, lock: [UInt8]?, directSynthSlots: Set<Int>, videoPads: VideoPads? = nil) {
        target.withLock { (state: inout Target) in
            // Another core has none of the old one's notes; the same core keeps them to release.
            if state.core !== core {
                // The keyboards stay connected and announce their zones only once.
                let fingers = state.fingers
                state = Target()
                state.fingers = fingers
            }
            state.core = core
            if state.slot != slot || state.videoPads != videoPads {
                state.videoPads = videoPads
                state.videoMonitor = videoPads.map { VideoPadMonitor(count: $0.count) }
            }
            state.slot = slot
            state.directSynthSlots = directSynthSlots
            state.keys.lock = lock
        }
    }

    /// The note editor uses its own holder, in the edited track, at the exact written pitch.
    /// No take is written. Push under the same producer lock as hardware and the on-screen keys.
    func preview(slot: Int?, pitch: UInt8 = 0, velocity: UInt8 = 0) {
        target.withLock { state in
            guard let core = state.core else { return }
            let notes = slot.map { state.keys.preview(pitch: pitch, velocity: velocity, slot: $0) }
                ?? state.keys.endPreview()
            for note in notes { core.playLive(slot: note.slot, status: note.status, note.pitch, note.velocity) }
        }
    }

    /// Main thread: notes played from now on are kept for the take.
    func startCapture(keepingMPE: Bool) {
        target.withLock { _ in
            capture.withLock { $0 = [] }
            performance.withLock { $0 = keepingMPE ? OriginalTake(preferredSource: originalThru.source) : nil }
        }
    }

    /// Main thread: what the running take has kept from `index` on, for its safety copy. Only the
    /// new part is copied under the lock the MIDI thread takes.
    func captured(from index: Int) -> [Captured] {
        capture.withLock { events in
            guard let events, index < events.count else { return [] }
            return Array(events[index...])
        }
    }

    /// Main thread: the notes played since `startCapture`, and capturing stops.
    func stopCapture() -> (events: [Captured], performance: OriginalRecordings?) {
        target.withLock { _ in
            let played = capture.withLock { events in
                defer { events = nil }
                return events ?? []
            }
            let original = performance.withLock { take in
                defer { take = nil }
                return take.map { OriginalRecordings(midi1: $0.captured, midi2: $0.midi2, frames: $0.frame(at: mach_absolute_time())) }
            }
            return (played, original)
        }
    }

    /// Resolve the physical key through the same scale lock and track selection as its strike.
    /// The render thread checks the owner again because its voice may since have been stolen.
    func applyToHeldKey(_ expression: EngineCore.NoteExpression, source: UInt8, channel: UInt8, key: UInt8, owner: UInt64) -> Bool {
        target.withLock { state in
            let name = state.keyName(source: source, channel: channel, key: key, native: owner)
            guard let core = state.core, let held = state.keys.held(source: source, channel: channel, key: key, owner: name),
                  state.directSynthSlots.contains(held.slot) else { return false }
            let owner = name == 0 ? state.fingers.owner(source: source, channel: channel) : name
            core.applyLiveNoteExpression(expression, slot: held.slot, pitch: held.pitch, owner: owner)
            if held.slot == state.slot {
                state.videoMonitor?.express(expression, pitch: held.pitch, owner: owner)
            }
            let control: LoopRecording.NoteControl
            switch expression {
            case .pitchBend(let value): control = .bend(value)
            case .reset: control = .bend(0x8000_0000)
            case .detach: control = .detach
            default: return true
            }
            capture.withLock { events in
                events?.append(Captured(moment: core.midiMoment, status: 0, data1: held.pitch,
                                        data2: 0, owner: owner, noteControl: control, source: source))
            }
            return true
        }
    }

    /// The MIDI thread, or the main thread for the keys on the screen. The decision, the push into
    /// the engine's ring and the take's copy happen under ONE lock: decided under one lock and
    /// pushed under another, a release decided first could reach the ring after a later press,
    /// and the note would hang (review of the screen keys, 2026-10-25). The push is a lock-free
    /// ring write, never a wait on the render thread.
    ///
    /// `source` tells two keyboards apart (`LiveKeys`, Codex handover S5): two holding one key end
    /// its note only when both let go. The take keeps what was HEARD — the merged notes the engine
    /// got, a second press as an off and an on — never one voice per keyboard.
    func receive(source: UInt8 = LiveKeys.defaultSource, status: UInt8, _ data1: UInt8, _ data2: UInt8, noteOwner: UInt64 = 0) {
        var struck = false
        target.withLock { (state: inout Target) in
            var onset: UInt64 = 0
            let channel = status & 0x0F
            // A zone counts from its announcement on, also while no engine or track takes the notes.
            let reading = state.fingers.receive(source: source, status: status, data1, data2)
            let noteOwner = state.keyName(source: source, channel: channel, key: data1, native: noteOwner)
            guard let core = state.core else { return }
            // The built-in synth hears a finger as one note. Video pads read the member channels
            // themselves, and every other instrument takes the messages as they are.
            let direct = state.videoPads == nil && state.slot.map(state.directSynthSlots.contains) == true
            if state.videoPads == nil {
                switch reading {
                case .ordinary: break
                case .parameter: if direct { return }
                case .finger(let change):
                    // A held note goes on following its finger after another track became the live one.
                    guard direct || state.holdsVoice(source: source, channel: channel) else { break }
                    express(change, source: source, channel: channel, in: state, core: core)
                    // Coming to rest, a wheel or pressure reaches the instruments it had moved as a whole.
                    var others = state.expression.others(source: source, status: status, data1, data2, slot: nil)
                    while others != 0 {
                        let other = others.trailingZeroBitCount
                        others &= others - 1
                        core.playLive(slot: other, status: status, data1, data2, source: source)
                    }
                    return
                }
            }
            let decided = Self.decide(&state, source: source, status: status, data1, data2, owner: noteOwner)
            // The voice carries its finger's name; the key is held under the one it came with.
            let finger = direct && noteOwner == 0 ? state.fingers.owner(source: source, channel: status & 0x0F) : 0
            let voiceOwner = finger != 0 ? finger : noteOwner
            let kind = status & 0xF0
            let isNote = kind == 0x80 || kind == 0x90
            if isNote {
                // A note plays as the held keys decide, and the take keeps what was heard.
                for note in decided.notes {
                    core.playLive(slot: note.slot, status: note.status, note.pitch, note.velocity,
                                  noteOwner: note.velocity > 0 ? voiceOwner : 0, source: source)
                    if note.slot == state.slot {
                        state.videoMonitor?.receive(source: source, status: note.status, note.pitch, note.velocity, owner: voiceOwner)
                    }
                }
                struck = decided.notes.contains { $0.velocity > 0 }
                if struck, finger != 0 { onset = finger }
            } else if kind == 0xA0 {
                // Poly pressure reaches the note its key sounds: under a key lock the pitch its press
                // latched, in the slot the press went to, whatever is live now. A key that is up
                // presses on the live slot, at the pitch the key would sound. Takes keep no pressure.
                if let held = state.keys.held(source: source, channel: status & 0x0F, key: data1, owner: noteOwner) {
                    core.playLive(slot: held.slot, status: status, held.pitch, data2, source: source)
                    if held.slot == state.slot {
                        state.videoMonitor?.receive(source: source, status: status, held.pitch, data2)
                    }
                } else if let slot = decided.slot {
                    core.playLive(slot: slot, status: status, state.keys.pitch(forKey: data1), data2, source: source)
                }
                return
            } else {
                if let slot = decided.slot {
                    core.playLive(slot: slot, status: status, data1, data2, source: source)
                    state.videoMonitor?.receive(source: source, status: status, data1, data2)
                }
                var others = decided.alsoReleased
                while others != 0 {
                    let other = others.trailingZeroBitCount
                    others &= others - 1
                    core.playLive(slot: other, status: status, data1, data2, source: source)
                }
                guard decided.slot != nil, kind == 0xB0 || kind == 0xE0 else { return }
            }
            capture.withLock { events in
                guard events != nil else { return }
                let moment = core.midiMoment
                if isNote {
                    for note in decided.notes {
                        events?.append(Captured(moment: moment, status: note.status, data1: note.pitch, data2: note.velocity, owner: voiceOwner, source: source))
                    }
                } else {
                    events?.append(Captured(moment: moment, status: status, data1: data1, data2: data2, source: source))
                }
            }
            if onset != 0 {
                state.fingers.onset(source: source, channel: status & 0x0F) { change in
                    express(change, source: source, channel: status & 0x0F, key: data1, in: state, core: core)
                }
            }
        }
        // The run's first note goes to the diagnostics log from the main actor, once: no file write
        // on the MIDI thread, and one hop for the run, not one per note.
        if struck, !playedFirstNote.exchange(true, ordering: .relaxed) {
            Task { @MainActor in DiagnosticLog.app.milestone(DiagnosticReport.Event.firstNote) }
        }
    }

    /// One finger's bend, pressure or slide, to the notes its channel holds on the built-in synth,
    /// or only to `key`, and the bend into the take. Under `target`'s lock.
    private func express(_ change: MPEPorts.Expression, source: UInt8, channel: UInt8, key: UInt8? = nil,
                         in state: Target, core: EngineCore) {
        let owner = state.fingers.owner(source: source, channel: channel)
        guard owner != 0 else { return }
        for key in key.map({ $0...$0 }) ?? 0...127 {
            guard let held = state.keys.held(source: source, channel: channel, key: key),
                  state.directSynthSlots.contains(held.slot) else { continue }
            core.applyLiveNoteExpression(change.voice, slot: held.slot, pitch: held.pitch, owner: owner)
            guard let control = change.take else { continue }
            capture.withLock { events in
                events?.append(Captured(moment: core.midiMoment, status: 0, data1: held.pitch, data2: 0,
                                        owner: owner, noteControl: control, source: source))
            }
        }
    }

    /// Main thread: `source` went away (unplugged, its app quit). Its held keys end — a note
    /// another keyboard still holds keeps sounding — and a take records the offs, as it would
    /// the keyboard's own (Codex handover S5).
    func releaseSource(_ source: UInt8, original: UInt64?) {
        // Both holder types must enqueue their final key-ups under the actual
        // monitor number, before its pedal and wheel retire in the same ring.
        releaseKeys(disconnecting: source) { keys in
            if let output = keys.releaseNext(source: source) { return output }
            guard let original else { return nil }
            return keys.releaseNext(nativeSource: original)
        }
    }

    private func releaseKeys(disconnecting source: UInt8? = nil, _ next: (inout LiveKeys) -> LiveKeys.Output?) {
        target.withLock { (state: inout Target) in
            let core = state.core
            let moment = core?.midiMoment ?? .init(sample: 0, played: 0)
            while let output = next(&state.keys) {
                guard let core else { continue }
                for note in output {
                    core.playLive(slot: note.slot, status: note.status, note.pitch, note.velocity, source: source ?? 0)
                    if note.slot == state.slot {
                        state.videoMonitor?.receive(source: source ?? 0, status: note.status, note.pitch, note.velocity)
                    }
                }
                capture.withLock { events in
                    guard events != nil else { return }
                    for note in output {
                        events?.append(Captured(moment: moment, status: note.status, data1: note.pitch, data2: note.velocity, source: source ?? 0))
                    }
                }
            }
            if let source {
                // A port can have left expression on several tracks. Order one reset after its
                // releases and before any reconnect, even with no track in focus and no held key.
                state.pedalDown[Int(source) % LiveKeys.sourceCapacity] = 0
                state.expression.disconnect(source)
                state.fingers.disconnect(source)
                state.videoMonitor?.disconnect(source)
                core?.disconnectLiveSource(source: source)
                capture.withLock { events in
                    events?.append(Captured(moment: moment, status: 0, data1: 0, data2: 0,
                                            noteControl: .videoPadDisconnect, source: source))
                }
            }
        }
    }

    /// What a message does to the held keys: the notes to play, the slot it goes to, and the
    /// slots a lifted pedal releases besides.
    private static func decide(_ state: inout Target, source: UInt8, status: UInt8, _ data1: UInt8, _ data2: UInt8, owner: UInt64)
        -> (slot: Int?, alsoReleased: UInt64, notes: LiveKeys.Output) {
        let kind = status & 0xF0
        let channel = status & 0x0F
        // A release ends what its press started, in the slot it went to, also while the song
        // has no live track: dropped here, the key would stay latched and later hold another
        // key's note on (review 2026-10-22).
        if kind == 0x80 || (kind == 0x90 && data2 == 0) {
            return (state.slot, 0, state.keys.release(source: source, channel: channel, key: data1, owner: owner))
        }
        // A lift still reaches this source's old tracks when nothing is currently selected.
        if kind == 0xB0, data1 == 64 {
            let index = Int(source) % LiveKeys.sourceCapacity
            let bit: UInt64
            if let slot = state.slot, (0..<UInt64.bitWidth).contains(slot) {
                bit = 1 << slot
            } else {
                bit = 0
            }
            if data2 >= 64 {
                state.pedalDown[index] |= bit
                return (state.slot, 0, LiveKeys.Output())
            }
            let others = state.pedalDown[index] & ~bit
            state.pedalDown[index] = 0
            return (state.slot, others, LiveKeys.Output())
        }
        // The return of a wheel or of the pressure reaches the tracks it had moved before the played one changed.
        let others = state.expression.others(source: source, status: status, data1, data2, slot: state.slot)
        guard let slot = state.slot else { return (nil, others, LiveKeys.Output()) }
        switch kind {
        case 0x90:
            return (slot, 0, state.keys.press(source: source, channel: channel, key: data1, velocity: data2, slot: slot, owner: owner))
        case 0xB0 where data1 == 120 || data1 == 123:
            // All sound off and all notes off end the slot's notes without their releases.
            state.keys.reset(slot: slot)
        default:
            break
        }
        return (slot, others, LiveKeys.Output())
    }
}

/// Controller moves waiting for the main thread: the latest value per control, and at most one
/// hop to the main actor in flight however fast a knob turns.
final class ControlInbox: Sendable {
    /// The latest value per control as 0 … 1: a 7-bit value over 127, a MIDI 2.0 controller at
    /// its full 32 bits.
    private let latest = Mutex<[MIDIControl: Double]>([:])
    private let scheduled = Atomic<Bool>(false)

    /// MIDI thread. True when the main thread must be asked to drain.
    func post(_ control: MIDIControl, normalized value: Double) -> Bool {
        latest.withLock { $0[control] = value }
        return !scheduled.exchange(true, ordering: .acquiringAndReleasing)
    }

    /// The controls the song maps to a parameter. Those move only their parameter; every other
    /// controller also plays the live instrument (S-16b).
    private let mapped = Mutex<Set<MIDIControl>>([])

    /// Main thread, whenever the song's mappings may have changed.
    func setMapped(_ controls: Set<MIDIControl>) {
        mapped.withLock { $0 = controls }
    }

    /// MIDI thread.
    func isMapped(_ control: MIDIControl) -> Bool {
        mapped.withLock { $0.contains(control) }
    }

    /// MIDI Learn is on. A controller then waits for its mapping and plays nothing: a hosted
    /// plugin that answered it by moving one of its own parameters would make that parameter the
    /// learn target, and the knob would end up on the plugin instead (review 2026-10-20).
    private let learning = Atomic<Bool>(false)

    /// Main thread.
    func setLearning(_ on: Bool) {
        learning.store(on, ordering: .releasing)
    }

    var learningParameters: Bool { learning.load(ordering: .acquiring) }

    /// MIDI thread: whether a controller also plays the live instrument. The sustain pedal
    /// always does, since it holds the notes being played. While learning, a pedal — sustain,
    /// sostenuto, soft, hold 2 — plays only when it is let go, so one held from before can still
    /// release what it holds (review 2026-10-21).
    func playsLive(_ control: MIDIControl, value: UInt8) -> Bool {
        let isLearning = learning.load(ordering: .acquiring)
        switch control.number {
        case 64: return !isLearning || value < 64
        case 66, 67, 69: return isLearning ? value < 64 : !isMapped(control)
        default: return !isLearning && !isMapped(control)
        }
    }

    /// MIDI thread: whether another channel message reaches the live instrument. Always, except
    /// while learning: then notes pass, and what returns a held control to rest — the pitch wheel
    /// at its centre, pressure at zero — so nothing stays bent or pressed when learning ends. The
    /// rest are held back: a hosted plugin answering a bend, pressure or a program change by
    /// moving one of its parameters would take the learn target just as a knob would.
    func playsLive(status: UInt8, _ data1: UInt8, _ data2: UInt8) -> Bool {
        guard learning.load(ordering: .acquiring) else { return true }
        switch status & 0xF0 {
        // Notes, and the controllers that only ever stop or reset things — All Sound Off, Reset
        // All Controllers, All Notes Off: no learn target is at stake, and a panic must work.
        case 0x80, 0x90, 0xB0: return true
        // The wheel at rest: its centre, 8192, give or take what a spring or a dead band leaves.
        case 0xE0: return abs((Int(data2) << 7 | Int(data1)) - 8192) <= 128
        case 0xD0: return data1 == 0
        case 0xA0: return data2 == 0
        default: return false
        }
    }

    /// During learn, only returns to neutral reach a sounding note.
    func playsLive(_ expression: EngineCore.NoteExpression) -> Bool {
        guard learning.load(ordering: .acquiring) else { return true }
        switch expression {
        case .pitchBend(let value), .brightness(let value):
            return abs(Int(UMP.scaleDown(value, from: 32, to: 14)) - 8192) <= 128
        case .bend(let semitones): return abs(semitones) < 0.1
        case .pressure(let value): return UMP.scaleDown(value, from: 32, to: 7) == 0
        case .reset, .detach: return true
        }
    }

    /// Main thread.
    func take() -> [MIDIControl: Double] {
        scheduled.store(false, ordering: .releasing)
        return latest.withLock { values in
            defer { values.removeAll(keepingCapacity: true) }
            return values
        }
    }
}

/// Clock and transport messages from the followed source, waiting for the main thread, each
/// with the host time it arrived. At most one hop to the main actor in flight.
final class ClockInbox: Sendable {
    struct Message: Sendable {
        var generation: UInt64 = 0
        var status: UInt8
        var data1: UInt8
        var data2: UInt8
        var hostTime: UInt64
    }

    /// The connection tag of the source to follow; 0 follows none.
    let followed = Atomic<Int>(0)
    let generation = Atomic<UInt64>(0)

    /// Reject old Start, Locate and Stop packets, even when they were already in the callback.
    func select(_ tag: Int) {
        followed.store(0, ordering: .releasing)
        _ = generation.add(1, ordering: .acquiringAndReleasing)
        followed.store(tag, ordering: .releasing)
    }
    private let waiting = Mutex<[Message]>([])
    private let scheduled = Atomic<Bool>(false)

    /// MIDI thread. True when the main thread must be asked to drain.
    func post(_ message: Message) -> Bool {
        waiting.withLock { $0.append(message) }
        return !scheduled.exchange(true, ordering: .acquiringAndReleasing)
    }

    /// Main thread.
    func take() -> [Message] {
        scheduled.store(false, ordering: .releasing)
        return waiting.withLock { messages in
            defer { messages.removeAll(keepingCapacity: true) }
            return messages
        }
    }
}

/// MIDI 2.0 messages the 7-bit engine has no counterpart for (`UMP.Message.midi1` is nil, or a
/// note attribute): counted so none is dropped without a trace. At most one hop in flight.
final class UnheardInbox: Sendable {
    private let count = Atomic<Int>(0)
    private let scheduled = Atomic<Bool>(false)

    /// MIDI thread. True when the main thread must be asked to read the count.
    func post() -> Bool {
        _ = count.add(1, ordering: .relaxed)
        return !scheduled.exchange(true, ordering: .acquiringAndReleasing)
    }

    /// Main thread.
    func take() -> Int {
        scheduled.store(false, ordering: .releasing)
        return count.load(ordering: .relaxed)
    }

    /// Main thread.
    func reset() { count.store(0, ordering: .relaxed) }
}

/// Messages from grid controllers (a Launchpad), waiting for the main thread. Their sources
/// are known by connection tag; nothing from them is played or learned.
final class GridInbox: Sendable {
    private let tags = Mutex<Set<Int>>([])
    private let waiting = Mutex<[Launchpad.Press]>([])
    private let scheduled = Atomic<Bool>(false)

    func setTags(_ new: Set<Int>) { tags.withLock { $0 = new } }

    /// MIDI thread.
    func isGrid(_ tag: Int) -> Bool { tags.withLock { $0.contains(tag) } }

    /// MIDI thread. True when the main thread must be asked to drain.
    func post(_ press: Launchpad.Press) -> Bool {
        waiting.withLock { $0.append(press) }
        return !scheduled.exchange(true, ordering: .acquiringAndReleasing)
    }

    /// Main thread.
    func take() -> [Launchpad.Press] {
        scheduled.store(false, ordering: .releasing)
        return waiting.withLock { presses in
            defer { presses.removeAll(keepingCapacity: true) }
            return presses
        }
    }
}

/// Discover USB, Bluetooth, network and virtual sources. Give each admitted endpoint
/// its own live slot. Report extra inputs, then retry them when a slot is released.
@MainActor
@Observable
final class MIDIInput {
    struct Source: Identifiable, Hashable {
        let id: MIDIUniqueID
        let name: String
    }

    private(set) var sourceNames: [String] = []
    private(set) var sources: [Source] = []
    private(set) var mpeInputs: [MPEHardwareEndpoint] = []
    private(set) var waitingInputs: [String] = []
    private(set) var failedInputs: [String] = []
    var inputWarning: String? {
        lastError ?? LiveKeys.PortTag.warning(waiting: waitingInputs.count, failed: failedInputs.count)
    }
    /// The source whose MIDI clock drives tempo and transport; kept on this device.
    private(set) var followedSource: MIDIUniqueID?
    /// The tempo the followed clock runs at, once known.
    private(set) var clockTempo: Double?
    private(set) var isExternalTransportFollower = false
    private(set) var usesLocalClock = false

    /// A session-only bridge shares the transport without subscribing to any hardware endpoint.
    /// The sentinel only marks the existing external tempo controls; inbox routing is closed.
    func setLocalClock(_ enabled: Bool) {
        guard usesLocalClock != enabled else { return }
        if enabled {
            guard !engine.isPlaying, engine.hasRecordingIntent?() != true,
                  !engine.followsExternalClock, followedSource == nil else { return }
            follow(MIDIUniqueID.min, exclusive: true, local: true)
        } else {
            follow(nil)
        }
    }

    /// The bridge is responsible for filtering packets from its own session before delivery.
    func receiveLocalClock(_ messages: [ClockInbox.Message]) {
        guard usesLocalClock, !messages.isEmpty else { return }
        let generation = clockInbox.generation.load(ordering: .acquiring)
        for var message in messages {
            message.generation = generation
            if message.hostTime == 0 { message.hostTime = mach_absolute_time() }
            _ = clockInbox.post(message)
        }
        drainClock()
    }
    private(set) var transportState: ExternalTransportWatch.State = .waiting
    @ObservationIgnored private var transportWatch = ExternalTransportWatch()
    @ObservationIgnored private var transportTimer: Task<Void, Never>?
    private static let exclusiveKey = "midi.clockIn.exclusiveSource"

    var transportSources: [Source] {
        sources.filter { source in
            !gridInbox.isGrid(Self.tag(source.id)) && originalSources.values.contains(UInt64(Self.tag(source.id)))
        }
    }

    /// The cabling is up to the musician. Never guess which of a router's DIN ports carries clock.
    func followExternalTransport(_ source: MIDIUniqueID) {
        guard !usesLocalClock, !engine.isPlaying, engine.hasRecordingIntent?() != true,
              !(engine.followsExternalClock && followedSource == nil),
              transportSources.contains(where: { $0.id == source }) else { return }
        follow(source, exclusive: true)
    }

    private func startTransportWatch() {
        transportTimer?.cancel()
        transportTimer = nil
        guard isExternalTransportFollower else { return }
        transportTimer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self, self.isExternalTransportFollower, !Task.isCancelled else { return }
                if self.discardClockIfHeld() { continue }
                let seconds = Double(mach_absolute_time()) * Double(self.timebase.numer) / Double(self.timebase.denom) / 1e9
                self.expireClock(at: seconds)
            }
        }
    }

    private func resetClockTracking() {
        follower = ClockFollower()
        phase.reset()
        needsLock = false
        lastTempoWrite = 0
        lastPhaseCheck = 0
        clockTempo = nil
    }

    private func expireClock(at time: Double) {
        if transportWatch.check(at: time) {
            // Preserve the last playback tempo. The existing transport and independent audio
            // capture keep running, with no jump across the unobserved gap.
            resetClockTracking()
            transportState = transportWatch.state
        }
    }
    private(set) var lastError: String?
    /// MIDI Learn: while on, the next control that moves is mapped to `learnTarget`.
    private(set) var isLearning = false
    private(set) var learnTarget: ParameterAddress?
    /// The control that moved last, for the learn banner.
    private(set) var lastControl: MIDIControl?
    private(set) var learningScene: SceneID?
    private(set) var sceneBindings: [SceneMIDIButtons.Binding] = []
    @ObservationIgnored private let sceneInbox = SceneMIDIInbox()
    private static let sceneButtonsKey = "midi.sceneButtons"
    /// MIDI over the network (RTP-MIDI): a Mac's Audio MIDI Setup, another iPad, any rtpMIDI host
    /// on Windows. While on, the session is one more source and destination like a cable, for the
    /// hosts in its contact list only (`NetworkMIDIAccess`).
    private(set) var networkEnabled = false
    /// The hosts Network MIDI lets in (the session's contact list), for the Song menu.
    private(set) var networkContacts: [NetworkMIDIAccess.Host] = []
    /// Hosts connected now that are not in the contact list (one removed while it was connected):
    /// the Song menu offers to allow them.
    private(set) var networkStrangers: [NetworkMIDIAccess.Host] = []
    /// True for the minute after "Let a New Host Connect": any host may connect, and joins the list.
    private(set) var networkPairing = false
    /// MIDI 2.0 (UMP) in: the input port speaks the MIDI 2.0 protocol, so a MIDI 2.0 controller's
    /// 16-bit velocities, 32-bit controllers and per-note bends arrive at full resolution. Off by
    /// default; CoreMIDI translates a MIDI 1.0 source either way. Kept on this device.
    private(set) var midi2Enabled = false
    /// MIDI 2.0 messages since it was switched on that the engine cannot hear (see `UnheardInbox`).
    private(set) var unheardCount = 0

    @ObservationIgnored private var client = MIDIClientRef()
    @ObservationIgnored private var port = MIDIPortRef()
    /// Every connected source, with the live-keys source number its packets carry.
    @ObservationIgnored private var connected: [MIDIEndpointRef: UInt8] = [:]
    @ObservationIgnored private var originalSources: [MIDIEndpointRef: UInt64] = [:]
    @ObservationIgnored private let router: LiveRouter
    @ObservationIgnored private let store: ProjectStore
    @ObservationIgnored private let inbox = ControlInbox()
    @ObservationIgnored private let clockInbox = ClockInbox()
    @ObservationIgnored private let gridInbox = GridInbox()
    @ObservationIgnored private let unheardInbox = UnheardInbox()
    /// Called on the main thread for each press on a grid controller.
    @ObservationIgnored var onGridPress: ((Launchpad.Press) -> Void)?
    @ObservationIgnored private var follower = ClockFollower()
    @ObservationIgnored private var phase = PhaseLock()
    @ObservationIgnored private var lastPhaseCheck: Double = 0
    /// Set by a start, continue or song position: the first measurement after it jumps straight
    /// onto the clock instead of nudging the start-up gap away over many seconds.
    @ObservationIgnored private var needsLock = false
    @ObservationIgnored private var lastTempoWrite: UInt64 = 0
    @ObservationIgnored private let engine: AudioEngine
    @ObservationIgnored private let writer: ParameterWriter
    private static let followKey = "midi.clockIn.source"
    private static let networkKey = "midi.network"
    private static let midi2Key = "midi.ump.in"
    @ObservationIgnored private let timebase: (numer: UInt32, denom: UInt32) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (Swift.max(info.numer, 1), Swift.max(info.denom, 1))
    }()
    @ObservationIgnored private var gestureEnd: Task<Void, Never>?
    /// The network session's connections change without any MIDI setup change.
    @ObservationIgnored private var networkObserver: NSObjectProtocol?
    /// Its contact list changes on its own too (another app, Audio MIDI Setup on a Mac).
    @ObservationIgnored private var contactsObserver: NSObjectProtocol?
    /// Ends the pairing window.
    @ObservationIgnored private var pairingEnd: Task<Void, Never>?
    /// While pairing: who was connected when the window opened, and whom the musician removed
    /// during it. Neither joins the contact list on the window's account.
    @ObservationIgnored private var pairingPassedOver: [NetworkMIDIAccess.Host] = []
    /// The hosts connected when the network session last changed (`releaseKeysOfGoneHosts`).
    @ObservationIgnored private var linkedHosts: [NetworkMIDIAccess.Host] = []
    private static let pairingSeconds = 60
    @ObservationIgnored private let log = Logger(subsystem: "com.echoelmusic.studio", category: "midi")

    init(router: LiveRouter, store: ProjectStore, engine: AudioEngine, writer: ParameterWriter) {
        self.router = router
        self.store = store
        self.engine = engine
        self.writer = writer
        if let data = UserDefaults.standard.data(forKey: Self.sceneButtonsKey),
           let bindings = try? JSONDecoder().decode([SceneMIDIButtons.Binding].self, from: data) {
            sceneInbox.restore(bindings)
            sceneBindings = sceneInbox.bindings
        }
        midi2Enabled = UserDefaults.standard.bool(forKey: Self.midi2Key)
        if let stored = UserDefaults.standard.object(forKey: Self.followKey) as? Int {
            followedSource = MIDIUniqueID(truncatingIfNeeded: stored)
            if let exclusive = UserDefaults.standard.object(forKey: Self.exclusiveKey) as? Int, stored == exclusive {
                isExternalTransportFollower = true
                engine.clock.suspendForExternalTransport(true)
            }
        }
    }

    /// Follow this source's MIDI clock, or none.
    func follow(_ source: MIDIUniqueID?) {
        follow(source, exclusive: false)
    }

    private func follow(_ source: MIDIUniqueID?, exclusive: Bool, local: Bool = false) {
        clockInbox.select(0)
        usesLocalClock = local
        followedSource = source
        isExternalTransportFollower = exclusive
        engine.clock.suspendForExternalTransport(exclusive)
        if let source, exclusive, !local {
            UserDefaults.standard.set(Int(source), forKey: Self.exclusiveKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.exclusiveKey)
        }
        transportWatch = ExternalTransportWatch()
        transportState = .waiting
        startTransportWatch()
        resetClockTracking()
        engine.externalTempo = nil
        engine.followsExternalClock = source != nil
        if let source, !local { UserDefaults.standard.set(Int(source), forKey: Self.followKey) } else {
            UserDefaults.standard.removeObject(forKey: Self.followKey)
        }
        applyClockSource()
        store.endGesture()
    }

    /// Tells the engine whether the followed source is connected, after a choice and whenever the
    /// sources change. The network session stays listed while it is on, with nobody connected; it
    /// counts only with a connection, so an empty session does not keep the engine up.
    private func applyClockSource() {
        if usesLocalClock {
            engine.clockSourceConnected = true
            return
        }
        let connectedNow = followedSource.map { id in
            transportSources.contains { $0.id == id }
                && (id != Self.networkSourceID || !MIDINetworkSession.default().connections().isEmpty)
        } ?? false
        let tag = connectedNow ? (followedSource.map(Self.tag) ?? 0) : 0
        if clockInbox.followed.load(ordering: .acquiring) != tag { clockInbox.select(tag) }
        engine.clockSourceConnected = connectedNow
        if isExternalTransportFollower {
            if connectedNow {
                transportWatch.reconnected()
            } else {
                transportWatch.disconnected()
                resetClockTracking()
            }
            if transportState != transportWatch.state { transportState = transportWatch.state }
        }
    }

    /// The unique ID of the network session's source.
    private static var networkSourceID: MIDIUniqueID? {
        let endpoint = MIDINetworkSession.default().sourceEndpoint()
        var id: MIDIUniqueID = 0
        guard endpoint != 0, MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &id) == noErr else { return nil }
        return id
    }

    /// The sources that are grid controllers; their messages go to `onGridPress` only.
    func setGridSources(_ ids: Set<MIDIUniqueID>) {
        gridInbox.setTags(Set(ids.map(Self.tag)))
        applyClockSource()
        if let pair = engine.mpe.livePair, ids.contains(pair.input.id) { engine.mpe.stopLiveThru() }
    }

    func canMonitor(_ input: MPEHardwareEndpoint) -> Bool {
        !midi2Enabled && !gridInbox.isGrid(Self.tag(input.id)) && mpeInputs.contains(input)
    }

    /// Identifies the existing Network MIDI port without enabling it or opening a connection.
    static var networkDestinationEndpoint: MIDIEndpointRef { MIDINetworkSession.default().destinationEndpoint() }

    func monitor(_ input: MPEHardwareEndpoint, on output: MPEHardwareEndpoint) {
        guard canMonitor(input), let tag = originalSources[input.endpoint] else { return }
        engine.mpe.monitor(input, source: tag, on: output, thru: router.originalThru)
    }

    private func drainGrid() {
        for press in gridInbox.take() { onGridPress?(press) }
    }

    /// A non-zero connection tag for a source.
    nonisolated private static func tag(_ id: MIDIUniqueID) -> Int { Int(UInt32(bitPattern: id)) | 1 << 40 }

    /// Drop any pending Start or Song Position during an audio hold. A local Play
    /// clears the hold but cannot supply the leader's missing position.
    private func discardClockIfHeld() -> Bool {
        guard engine.externalTransportHeld else { return false }
        resetClockTracking()
        if isExternalTransportFollower {
            transportWatch.invalidateAnchor()
            if transportState != transportWatch.state { transportState = transportWatch.state }
        }
        return true
    }

    /// Main thread: the followed clock's messages since the last drain, through the follower.
    private func drainClock() {
        let messages = clockInbox.take()
        guard !discardClockIfHeld() else { return }
        let generation = clockInbox.generation.load(ordering: .acquiring)
        for message in messages where message.generation == generation {
            // An audio rebuild inside play() can itself raise the hold.
            guard !discardClockIfHeld() else { return }
            let time = Double(message.hostTime) * Double(timebase.numer) / Double(timebase.denom) / 1e9
            if isExternalTransportFollower {
                expireClock(at: time)
                guard transportWatch.accepts(message.status, at: time) else { continue }
            }
            guard let action = follower.receive(status: message.status, message.data1, message.data2, at: time) else {
                continue
            }
            phase.reset()
            needsLock = action != .stop
            switch action {
            case .start:
                engine.clockWillMovePlayhead()
                engine.seek(toTick: 0)
                engine.play()
            case .resume:
                engine.play()
            case .stop:
                engine.pauseFromOutside(nil)
                store.endGesture()
            case .position(let sixteenths):
                engine.clockWillMovePlayhead()
                let tick = Tick(sixteenths) * MusicalTime.ticksPerQuarter / 4
                engine.seek(toTick: ClockFollower.songTick(tick, loop: engine.activeLoop))
            }
        }
        guard !discardClockIfHeld() else { return }
        if isExternalTransportFollower {
            if follower.tempo != nil { transportWatch.measuredTempo() }
            if transportState != transportWatch.state { transportState = transportWatch.state }
        }
        applyClockTempo()
        keepInPhase()
    }

    /// Four times a second: how far the song is heard ahead of or behind the clock, and the
    /// correction for it — a nudge of a fraction of a millisecond, or a jump when it is far off.
    private func keepInPhase() {
        let host = mach_absolute_time()
        let now = Double(host) * Double(timebase.numer) / Double(timebase.denom) / 1e9
        guard now - lastPhaseCheck >= 0.25, let theirs = follower.position(at: now), let tempo = follower.tempo,
              let heard = engine.heardPosition(atHostTime: host) else { return }
        // A tempo just handed to the engine plays from its next buffer on: look again with the next pulse.
        guard let given = engine.externalTempo, let rate = engine.sampleRate,
              ClockFollower.plays(given, samplesPerTick: heard.samplesPerTick, sampleRate: rate) else { return }
        lastPhaseCheck = now
        let gap = ClockFollower.phaseGap(clock: theirs, heard: heard.tick, loop: engine.activeLoop)
        let secondsPerTick = 60 / (tempo * Double(MusicalTime.ticksPerQuarter))
        if needsLock {
            needsLock = false
            if abs(gap * secondsPerTick) > PhaseLock.deadband { relock(by: gap, heard.samplesPerTick, at: now) }
            return
        }
        // The sender moved to another tempo, and the song plays at it now: land on its beat.
        if abs(given - tempo) < 0.01, follower.hasTurned(), abs(gap * secondsPerTick) > PhaseLock.turnThreshold {
            relock(by: gap, heard.samplesPerTick, at: now)
            return
        }
        switch phase.correct(error: -gap * secondsPerTick) {
        case .none: break
        case .nudge(let seconds): engine.nudge(seconds: seconds)
        case .relock: relock(by: gap, heard.samplesPerTick, at: now)
        }
    }

    /// A jump onto the clock. The next check waits an extra quarter second, so it cannot measure
    /// a buffer rendered before the jump and jump a second time.
    private func relock(by ticks: Double, _ samplesPerTick: Double, at now: Double) {
        engine.relock(byTicks: ticks, samplesPerTick: samplesPerTick)
        phase.reset()
        lastPhaseCheck = now + 0.25
    }

    /// The clock's tempo to the engine, twice a second at most and only when it moved. Never into
    /// the song: a tempo write there would close the open undo step of any other edit and clear
    /// the redo stack each time the clock drifted.
    private func applyClockTempo() {
        guard let tempo = follower.tempo else { return }
        clockTempo = tempo
        let now = mach_absolute_time()
        let halfSecond = UInt64(5e8 * Double(timebase.denom) / Double(timebase.numer))
        // To the follower's own hundredth: a coarser step would leave a steady drift for the
        // phase lock to chase.
        if let played = engine.externalTempo, abs(played - tempo) < 0.01 { return }
        guard now &- lastTempoWrite >= halfSecond else { return }
        lastTempoWrite = now
        engine.externalTempo = tempo
    }

    func setLearning(_ on: Bool) {
        if on { learnScene(nil) }
        isLearning = on
        learnTarget = nil
        inbox.setLearning(on)
    }

    func learnScene(_ scene: SceneID?) {
        if scene != nil { setLearning(false) }
        learningScene = scene
        sceneInbox.learn(scene)
    }

    func forgetScene(_ scene: SceneID) {
        sceneInbox.forget(scene)
        if learningScene == scene { learningScene = nil }
        saveSceneButtons()
    }

    private func saveSceneButtons() {
        sceneBindings = sceneInbox.bindings
        if let data = try? JSONEncoder().encode(sceneBindings) {
            UserDefaults.standard.set(data, forKey: Self.sceneButtonsKey)
        }
    }

    /// While learning: the parameter the next moved control will move.
    func choose(_ target: ParameterAddress) {
        guard isLearning else { return }
        learnTarget = target
    }

    func forget(_ target: ParameterAddress) {
        for mapping in store.project.midiMappings where mapping.target == target {
            try? store.perform(.unmapMIDI(mapping.control))
        }
    }

    func mapping(for target: ParameterAddress) -> MIDIControl? {
        store.project.midiMappings.first { $0.target == target }?.control
    }

    /// Main thread: applies every control that moved since the last drain.
    private func drainControls() {
        let sceneBatch = sceneInbox.take()
        if sceneBatch.changed {
            learningScene = sceneBatch.learning
            saveSceneButtons()
        }
        for scene in sceneBatch.launches where store.project.scenes.contains(where: { $0.id == scene }) {
            engine.launch(scene, in: store.project)
        }
        let movements = inbox.take()
        guard !movements.isEmpty else { return }
        for (control, value) in movements {
            lastControl = control
            if isLearning {
                if let target = learnTarget {
                    try? store.perform(.mapMIDI(control, target))
                    learnTarget = nil
                }
                continue
            }
            for mapping in store.project.midiMappings where mapping.control == control {
                guard let descriptor = store.project.descriptor(for: mapping.target) else { continue }
                // One undo step per turn of the knob: the step closes when it rests. With
                // automation write armed, the turn is written into the lane.
                writer.set(mapping.target, to: descriptor.movedValue(forNormalized: value),
                           coalescingKey: "midi.\(control.description)")
            }
        }
        gestureEnd?.cancel()
        gestureEnd = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.writer.endGesture()
        }
    }

    /// Main thread: called on every change to the song, so a newly learned control stops playing
    /// the instrument and a removed mapping lets it play again.
    func projectChanged(_ project: Project) {
        let controls = Set(project.midiMappings.map(\.control))
        inbox.setMapped(controls)
        let scenes = Set(project.scenes.map(\.id))
        if let learningScene, !scenes.contains(learningScene) { learnScene(nil) }
        sceneInbox.project(scenes: scenes, parameters: controls)
    }

    func start() {
        guard client == 0 else { return }
        projectChanged(store.project)
        let status = MIDIClientCreateWithBlock("Echoelmusic" as CFString, &client) { @Sendable notification in
            let change = notification.pointee.messageID
            guard change == .msgSetupChanged || change == .msgPropertyChanged else { return }
            Task { @MainActor [weak self] in self?.connectSources() }
        }
        guard status == noErr else { return fail("client", status) }
        guard makePort() else { return }
        startTransportWatch()
        engine.followsExternalClock = followedSource != nil
        networkObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name(MIDINetworkNotificationSessionDidChange), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.networkSessionChanged() }
        }
        contactsObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name(MIDINetworkNotificationContactsDidChange), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshNetworkHosts() }
        }
        if UserDefaults.standard.bool(forKey: Self.networkKey) { setNetwork(true) }
        connectSources()
    }

    /// The input port, in the protocol the switch chose. True when it exists.
    private func makePort() -> Bool {
        let router = self.router, inbox = self.inbox, clockInbox = self.clockInbox, gridInbox = self.gridInbox
        let unheard = self.unheardInbox, sceneButtons = self.sceneInbox
        let midiProtocol: MIDIProtocolID = midi2Enabled ? ._2_0 : ._1_0
        let portStatus = MIDIInputPortCreateWithProtocol(client, "Echoelmusic In" as CFString, midiProtocol, &port) {
            @Sendable [weak self] list, tag in
            let generation = clockInbox.generation.load(ordering: .acquiring)
            let followed = clockInbox.followed.load(ordering: .acquiring)
            let connection = LiveKeys.PortTag(encoded: UInt(bitPattern: tag))
            let endpointTag = Int(bitPattern: connection.identifier)
            let fromFollowed = followed != 0 && endpointTag == followed
            if gridInbox.isGrid(endpointTag) {
                guard Self.receiveGrid(list, inbox: gridInbox) else { return }
                Task { @MainActor in self?.drainGrid() }
                return
            }
            let (controls, clock, unheardMoved) = Self.receive(list, router: router, inbox: inbox,
                                                               clock: fromFollowed ? clockInbox : nil, generation: generation,
                                                               unheard: unheard, source: connection.source,
                                                               sceneButtons: sceneButtons, originalSource: UInt64(connection.identifier))
            // One hop: two tasks would each send the captured `self` across actors.
            guard controls || clock || unheardMoved else { return }
            Task { @MainActor in
                if controls { self?.drainControls() }
                if clock { self?.drainClock() }
                if unheardMoved { self?.drainUnheard() }
            }
        }
        guard portStatus == noErr else {
            port = MIDIPortRef()
            fail("port", portStatus)
            return false
        }
        lastError = nil
        return true
    }

    /// Switches MIDI 2.0 (UMP) in on or off: the port is made again in the other protocol and
    /// every source reconnected. The keys held on the old port end first, so nothing hangs.
    func setMIDI2(_ on: Bool) {
        guard on != midi2Enabled else { return }
        engine.mpe.stopLiveThru()
        midi2Enabled = on
        UserDefaults.standard.set(on, forKey: Self.midi2Key)
        unheardInbox.reset()
        unheardCount = 0
        log.info("midi: MIDI 2.0 in \(on ? "on" : "off", privacy: .public)")
        guard client != 0 else { return }
        for source in sources { sceneInbox.disconnect(source.id) }
        for (endpoint, number) in connected {
            router.releaseSource(number, original: originalSources[endpoint])
        }
        for source in originalSources.values { router.endOriginalSource(source) }
        originalSources = [:]
        connected = [:]
        if port != 0 {
            MIDIPortDispose(port)
            port = MIDIPortRef()
        }
        guard makePort() else { return }
        connectSources()
    }

    private func drainUnheard() {
        unheardCount = unheardInbox.take()
    }

    /// Turns the network session on or off. Off by default: turning it on is what asks for
    /// local-network access, so it happens when the musician asks for it, not at launch.
    func setNetwork(_ on: Bool) {
        let session = MIDINetworkSession.default()
        if on {
            // Only known hosts may connect, never anyone on the Wi-Fi: whoever is connected already
            // joins the contact list first, so switching on never cuts a host off silently.
            keepConnectedHosts(session)
        } else {
            pairingEnd?.cancel()
            pairingEnd = nil
            networkPairing = false
            pairingPassedOver = []
        }
        networkEnabled = on
        applyNetworkPolicy(session)
        session.isEnabled = on
        UserDefaults.standard.set(on, forKey: Self.networkKey)
        applyClockSource()
        refreshNetworkHosts()
        log.info("midi: network \(on ? "on" : "off", privacy: .public) as \(session.networkName, privacy: .private)")
    }

    /// Opens the door to a new host for a minute, because the musician asked: whoever connects
    /// meanwhile joins the contact list, then only the list may connect again.
    func pairNetworkHost() {
        guard networkEnabled else { return }
        let session = MIDINetworkSession.default()
        if !networkPairing {
            // Whoever is connected already was not let in by this window: a stranger stays one
            // (the musician can allow it by name), so a removed host is not taken back.
            pairingPassedOver = session.connections().map { Self.accessHost($0.host) }
        }
        networkPairing = true
        applyNetworkPolicy(session)
        pairingEnd?.cancel()
        pairingEnd = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.pairingSeconds))
            guard !Task.isCancelled else { return }
            self?.endNetworkPairing()
        }
    }

    /// Closes the door again: only the hosts in the contact list may connect.
    func endNetworkPairing() {
        pairingEnd?.cancel()
        pairingEnd = nil
        guard networkPairing else { return }
        let session = MIDINetworkSession.default()
        keepConnectedHosts(session, passedOver: pairingPassedOver)
        networkPairing = false
        pairingPassedOver = []
        applyNetworkPolicy(session)
        refreshNetworkHosts()
    }

    /// The session's policy for the switch and the pairing window.
    private func applyNetworkPolicy(_ session: MIDINetworkSession) {
        switch NetworkMIDIAccess.policy(networkOn: networkEnabled, pairing: networkPairing) {
        case .noOne: session.connectionPolicy = .noOne
        case .contactsOnly: session.connectionPolicy = .hostsInContactList
        case .anyone: session.connectionPolicy = .anyone
        }
    }

    /// Every connected host that is not a contact yet becomes one, except those passed over.
    private func keepConnectedHosts(_ session: MIDINetworkSession, passedOver: [NetworkMIDIAccess.Host] = []) {
        let contacts = session.contacts().map(Self.accessHost)
        let linked = session.connections().map(\.host)
        for index in NetworkMIDIAccess.contactsToAdd(connected: linked.map(Self.accessHost), contacts: contacts,
                                                     passedOver: passedOver)
            where index < linked.count {
            _ = session.addContact(linked[index])
        }
    }

    /// Who is connected changed: the clock source may have come or gone, and while pairing the
    /// host that just connected joins the contact list.
    private func networkSessionChanged() {
        releaseKeysOfGoneHosts()
        applyClockSource()
        if networkPairing { keepConnectedHosts(MIDINetworkSession.default(), passedOver: pairingPassedOver) }
        refreshNetworkHosts()
    }

    /// The network session is one source for all its hosts and stays when a host goes, so nothing else ends the keys
    /// that host held. Which host held which key the packets do not say: another host's held keys end with them.
    private func releaseKeysOfGoneHosts() {
        let session = MIDINetworkSession.default()
        let linked = session.connections().map { Self.accessHost($0.host) }
        let gone = linkedHosts.contains { host in !linked.contains { $0.isSame(as: host) } }
        linkedHosts = linked
        let endpoint = session.sourceEndpoint()
        guard gone, let number = connected[endpoint] else { return }
        let original = originalSources[endpoint]
        router.releaseSource(number, original: original)
        // A take's original hears nothing more of a source that ended: not while another host still plays.
        if linked.isEmpty, let original { router.endOriginalSource(original) }
    }

    /// Lets a connected host in from now on: it joins the contact list.
    func allowNetworkHost(_ host: NetworkMIDIAccess.Host) {
        let session = MIDINetworkSession.default()
        guard let match = session.connections().map(\.host).first(where: { Self.accessHost($0).isSame(as: host) })
        else { return }
        _ = session.addContact(match)
        refreshNetworkHosts()
    }

    /// Takes a host off the contact list and ends its connection: it stops playing now and can
    /// no longer connect. An open pairing window does not take it back.
    func removeNetworkHost(_ host: NetworkMIDIAccess.Host) {
        let session = MIDINetworkSession.default()
        for contact in session.contacts() where Self.accessHost(contact).isSame(as: host) {
            _ = session.removeContact(contact)
        }
        for connection in session.connections() where Self.accessHost(connection.host).isSame(as: host) {
            _ = session.removeConnection(connection)
        }
        releaseKeysOfGoneHosts()
        if networkPairing { pairingPassedOver.append(host) }
        refreshNetworkHosts()
    }

    /// Reads the contact list and who is connected outside it, sorted by title for the menu.
    private func refreshNetworkHosts() {
        guard networkEnabled else {
            networkContacts = []
            networkStrangers = []
            return
        }
        let session = MIDINetworkSession.default()
        let contacts = session.contacts().map(Self.accessHost)
        let linked = session.connections().map { Self.accessHost($0.host) }
        let strangers = NetworkMIDIAccess.contactsToAdd(connected: linked, contacts: contacts)
            .filter { $0 < linked.count }
            .map { linked[$0] }
        networkContacts = contacts.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        networkStrangers = strangers.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// A CoreMIDI network host as the access policy reads it.
    private static func accessHost(_ host: MIDINetworkHost) -> NetworkMIDIAccess.Host {
        // Optional on purpose: the SDK has typed these both ways, and either converts.
        let name: String? = host.name, address: String? = host.address, service: String? = host.netServiceName
        return NetworkMIDIAccess.Host(name: name ?? "", address: address ?? "", port: Int(host.port), service: service ?? "")
    }

    private func fail(_ step: String, _ status: OSStatus) {
        log.error("midi: \(step, privacy: .public) failed \(status, privacy: .public)")
        waitingInputs = []
        failedInputs = []
        mpeInputs = []
        lastError = "MIDI is not available (\(status))."
        applyClockSource()
    }

    /// MTC chase has a separate input port and can still use the full discovery list.
    /// Only admitted endpoints may drive live keys, expression, scenes and MIDI Clock.
    private func connectSources() {
        guard port != 0 else { return }
        var names: [String] = []
        var found: [Source] = []
        var hardware: [MPEHardwareEndpoint] = []
        var waiting: [String] = []
        var failed: [String] = []
        let endpoints = (0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) }
            .filter { $0 != 0 && !engine.mpe.ownsVirtualSource($0) }
        let seen = Set(endpoints)
        // Release the old port before its monitor number can be reused in this scan.
        for (source, number) in connected where !seen.contains(source) {
            connected[source] = nil
            let original = originalSources.removeValue(forKey: source)
            router.releaseSource(number, original: original)
            if let original { router.endOriginalSource(original) }
        }
        var nativeMIDI2 = Set<UInt64>()
        for (index, source) in endpoints.enumerated() {
            var id: MIDIUniqueID = 0
            let hasID = MIDIObjectGetIntegerProperty(source, kMIDIPropertyUniqueID, &id) == noErr
            var name: Unmanaged<CFString>?
            let title = MIDIObjectGetStringProperty(source, kMIDIPropertyDisplayName, &name) == noErr
                ? (name?.takeRetainedValue() as String?) : nil
            if let title { names.append(title) }
            let label = title ?? "MIDI In \(index + 1)"
            if hasID { found.append(Source(id: id, name: label)) }
            // The tag tells the receive block which source a packet came from.
            let number = hasID ? Self.tag(id) : (Int(source) | 1 << 41)
            // An endpoint can gain a readable ID after connection. The old callback still
            // carries its first tag. Never advertise the new ID as live until both agree.
            if let slot = connected[source], originalSources[source] != UInt64(number) {
                guard MIDIPortDisconnectSource(port, source) == noErr else {
                    failed.append(label)
                    continue
                }
                connected[source] = nil
                let old = originalSources.removeValue(forKey: source)
                router.releaseSource(slot, original: old)
                if let old { router.endOriginalSource(old) }
            }
            if connected[source] == nil {
                guard let connection = LiveKeys.PortTag(identifier: UInt(number), occupied: connected.values) else {
                    waiting.append(label)
                    continue
                }
                let tag = UnsafeMutableRawPointer(bitPattern: connection.encoded)
                guard MIDIPortConnectSource(port, source, tag) == noErr else {
                    failed.append(label)
                    continue
                }
                connected[source] = connection.source
                originalSources[source] = UInt64(number)
            }
            if midi2Enabled, MIDIMPEOutput.isMIDI2(source) {
                nativeMIDI2.insert(UInt64(number))
            }
            if hasID, source != MIDINetworkSession.default().sourceEndpoint(),
               let input = MPEHardwareEndpoint(source, id: id, name: label) { hardware.append(input) }
        }
        router.setNativeMIDI2Sources(nativeMIDI2)
        let present = Set(found.map(\.id))
        for source in sources where !present.contains(source.id) { sceneInbox.disconnect(source.id) }
        sourceNames = names
        sources = found
        waitingInputs = waiting
        failedInputs = failed
        mpeInputs = hardware
        if let pair = engine.mpe.livePair, !hardware.contains(pair.input) { engine.mpe.stopLiveThru() }
        applyClockSource()
    }

    /// MIDI thread: a grid controller's presses. True when some are waiting for the main thread.
    nonisolated private static func receiveGrid(_ list: UnsafePointer<MIDIEventList>, inbox: GridInbox) -> Bool {
        var drain = false
        for packet in list.unsafeSequence() {
            let words = Array(MIDIEventPacket.WordCollection(packet))
            var i = 0
            while i < words.count {
                let word = words[i], type = word >> 28
                if type == 0x2 {
                    let press = Launchpad.press(status: UInt8((word >> 16) & 0xFF), UInt8((word >> 8) & 0x7F), UInt8(word & 0x7F))
                    if let press, inbox.post(press) { drain = true }
                } else if type == 0x4, i + 1 < words.count, let message = UMP.Message(word, words[i + 1]) {
                    // A grid on the MIDI 2.0 port: its presses scaled to the bytes it means.
                    for byte in message.liveMIDI1 ?? [] {
                        if let press = Launchpad.press(status: byte.status, byte.data1, byte.data2), inbox.post(press) { drain = true }
                    }
                }
                i += UMP.wordCount(messageType: type)
            }
        }
        return drain
    }

    /// MIDI thread: MIDI 1.0 channel voice messages in Universal MIDI Packets (message type 2).
    /// True when controller moves are waiting for the main thread.
    nonisolated private static func receive(_ list: UnsafePointer<MIDIEventList>, router: LiveRouter,
                                            inbox: ControlInbox, clock: ClockInbox?, generation: UInt64,
                                            unheard: UnheardInbox,
                                            source: UInt8, sceneButtons: SceneMIDIInbox,
                                            originalSource: UInt64) -> (Bool, Bool, Bool) {
        // Only stable CoreMIDI unique IDs can be restored after reopening the app.
        let endpoint = originalSource & (1 << 40) != 0 ? Int32(truncatingIfNeeded: originalSource) : nil
        var drain = false
        var drainClock = false
        var drainUnheard = false
        /// One MIDI 1.0 channel message into the controls or the live instrument; `normalized` is
        /// a controller's value at its full resolution.
        func play(_ status: UInt8, _ data1: UInt8, _ data2: UInt8, normalized: Double, owner: UInt64 = 0) {
            // All Sound Off, Reset All Controllers and All Notes Off are never learned.
            if status & 0xF0 == 0xB0, data1 != 120, data1 != 121, data1 != 123 {
                let control = MIDIControl(channel: status & 0x0F, number: data1)
                if let endpoint {
                    let button = SceneMIDIButtons.Button(source: endpoint, control: control)
                    if inbox.learningParameters {
                        sceneButtons.followParameterLearn(button, normalized: normalized)
                    } else {
                        let result = sceneButtons.post(button, normalized: normalized)
                        if result.consumed {
                            if result.schedule { drain = true }
                            return
                        }
                    }
                }
                if inbox.post(control, normalized: normalized) { drain = true }
                // A controller the song does not map plays the live instrument — the mod
                // wheel, expression, a filter knob — and a take records it. The sustain
                // pedal always plays: it holds the live instrument's notes (S-16b).
                if inbox.playsLive(control, value: data2) { router.receive(source: source, status: status, data1, data2) }
            } else if inbox.playsLive(status: status, data1, data2) {
                router.receive(source: source, status: status, data1, data2, noteOwner: owner)
            }
        }
        for packet in list.unsafeSequence() {
            let words = Array(MIDIEventPacket.WordCollection(packet))
            var i = 0
            while i < words.count {
                let word = words[i]
                let type = word >> 28
                if type == 0x1, let clock {
                    // System real-time and song position: the followed clock.
                    let status = UInt8((word >> 16) & 0xFF)
                    if [0xF8, 0xFA, 0xFB, 0xFC, 0xF2].contains(status) {
                        let stamp = packet.pointee.timeStamp
                        let message = ClockInbox.Message(generation: generation, status: status, data1: UInt8((word >> 8) & 0x7F),
                                                         data2: UInt8(word & 0x7F),
                                                         hostTime: stamp == 0 ? mach_absolute_time() : stamp)
                        if clock.post(message) { drainClock = true }
                    }
                } else if type == 0x2 {
                    let status = UInt8((word >> 16) & 0xFF), data1 = UInt8((word >> 8) & 0x7F), data2 = UInt8(word & 0x7F)
                    router.recordOriginal(source: originalSource, time: packet.pointee.timeStamp,
                                          group: UInt8((word >> 24) & 15), status: status, data1, data2)
                    play(status, data1, data2, normalized: Double(data2) / 127)
                } else if type == 0x4, i + 1 < words.count, let message = UMP.Message(word, words[i + 1]) {
                    router.recordOriginalMIDI2(source: originalSource, time: packet.pointee.timeStamp,
                                               first: word, second: words[i + 1])
                    if let addressed = message.noteExpression {
                        let owner = message.liveNoteOwner(source: originalSource, key: addressed.key)
                        if inbox.playsLive(addressed.expression),
                           !router.applyToHeldKey(addressed.expression, source: source, channel: message.channel,
                                                  key: addressed.key, owner: owner) {
                            switch addressed.expression {
                            case .pressure:
                                // A hosted unit still receives its normal MIDI 1 poly-pressure event.
                                if let byte = message.liveMIDI1?.first {
                                    play(byte.status, byte.data1, byte.data2, normalized: Double(byte.data2) / 127, owner: owner)
                                }
                            case .pitchBend, .bend, .brightness:
                                if unheard.post() { drainUnheard = true }
                            case .reset, .detach: break
                            }
                        }
                    } else if case .perNoteManagement = message.kind {
                        // Neither flag set: the message has no effect.
                    } else if let bytes = message.liveMIDI1 {
                        let normalized = message.normalizedControl
                        for byte in bytes {
                            let owner = message.liveNoteOwner(source: originalSource, key: byte.data1)
                            play(byte.status, byte.data1, byte.data2, normalized: normalized ?? Double(byte.data2) / 127, owner: owner)
                        }
                        if message.hasUnheardAttribute, unheard.post() { drainUnheard = true }
                    } else if unheard.post() {
                        drainUnheard = true
                    }
                }
                // Message length by type (M2-104-UM): 0–2 one word, 3–4 two, 5 four, and so on.
                i += UMP.wordCount(messageType: type)
            }
        }
        return (drain, drainClock, drainUnheard)
    }
}
