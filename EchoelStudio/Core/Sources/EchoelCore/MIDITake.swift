/// Notes played live while recording, collected into what becomes one clip. Note-on and
/// note-off arrive with the song position they were played at; a key still held when the take
/// stops ends there, a key struck again while it sounds ends the earlier note first. The wheel
/// and the controllers played along are kept with them.
///
/// A note ended on the tick it began, and struck again on that same tick, is not kept: two keys
/// that the scale lock maps to one pitch, pressed in one buffer, arrive as on, off, on at one
/// position, and the one-tick remnant would take the held note's place in playback. A note
/// played and released on one tick and not struck again stays, one tick long.
public struct MIDITake: Sendable {
    private struct Held: Sendable {
        let start: Tick
        let velocity: Int
        var owner: UInt64
        var bends: [Note.PitchBend] = []
    }
    private var open: [Int: Held] = [:]
    /// By pitch: where in `notes` the last note ended on its own start tick, until the pitch is
    /// struck or released again.
    private var remnants: [Int: Int] = [:]
    private(set) var notes: [Note] = []
    private(set) var controls: [ControlChange] = []

    public init() {}

    public var isEmpty: Bool { notes.isEmpty && open.isEmpty && controls.isEmpty }

    /// A pitch bend (0…16383) or a controller (0…119); anything else is not kept.
    public mutating func control(_ kind: ControlChange.Kind, value: Int, at tick: Tick) {
        let change = ControlChange(kind: kind, start: Swift.max(0, tick), value: value)
        guard change.isValid else { return }
        controls.append(change)
    }

    public mutating func noteOn(pitch: Int, velocity: Int, at tick: Tick, owner: UInt64 = 0) {
        guard Note.pitchRange.contains(pitch) else { return }
        guard velocity > 0 else { return noteOff(pitch: pitch, at: tick) }
        if open[pitch] != nil { noteOff(pitch: pitch, at: tick) }
        let start = Swift.max(0, tick)
        if let remnant = remnants.removeValue(forKey: pitch), remnant < notes.count, notes[remnant].start == start {
            notes.remove(at: remnant)
            remnants = remnants.mapValues { $0 > remnant ? $0 - 1 : $0 }
        }
        open[pitch] = Held(start: start, velocity: Swift.min(velocity, Note.velocityRange.upperBound), owner: owner)
    }

    /// `range` is the semitones of full scale where the player states them (`Note.PitchBend.range`).
    public mutating func noteBend(pitch: Int, owner: UInt64, value: UInt32, range: Int? = nil, at tick: Tick) {
        guard owner != 0, let start = open[pitch]?.start, open[pitch]?.owner == owner, tick >= start else { return }
        let offset = tick - start
        if let last = open[pitch]?.bends.last {
            guard offset >= last.offset else { return }
            if last.offset == offset { open[pitch]?.bends.removeLast() }
        }
        let last = open[pitch]?.bends.last
        if value != (last?.value ?? 0x8000_0000) || (value != 0x8000_0000 && range != last?.range) {
            open[pitch]?.bends.append(Note.PitchBend(offset: offset, value: value, range: range))
        }
    }

    public mutating func detachNote(pitch: Int, owner: UInt64) {
        if open[pitch]?.owner == owner { open[pitch]?.owner = 0 }
    }

    public mutating func noteOff(pitch: Int, at tick: Tick) {
        guard let held = open.removeValue(forKey: pitch) else { return }
        remnants[pitch] = tick <= held.start ? notes.count : nil
        let length = Swift.max(1, tick - held.start)
        let bends = held.bends.prefix { $0.offset < length }
        notes.append(Note(pitch: pitch, velocity: held.velocity, start: held.start, length: length,
                          pitchBends: bends.isEmpty ? nil : Array(bends)))
    }

    /// End the keys still down when the instrument receives All Notes Off or the take stops.
    public mutating func allNotesOff(at tick: Tick) {
        for pitch in open.keys.sorted() { noteOff(pitch: pitch, at: tick) }
    }

    /// What the take becomes: a clip placed on the bar line at or before the take's first note,
    /// as long as whole bars reaching past its last; the notes and controls in clip time. Nil
    /// when no note was played. Keys still held end at `end`. A wheel or pedal moved before the
    /// clip begins is set at its start, to the value it had then; a move after its end is dropped.
    public func clip(endingAt end: Tick, bar: Tick) -> (start: Tick, length: Tick, notes: [Note], controls: [ControlChange])? {
        var take = self
        take.allNotesOff(at: end)
        guard bar > 0, let first = take.notes.map(\.start).min() else { return nil }
        let start = first / bar * bar
        let last = take.notes.map { $0.start + $0.length }.max() ?? first
        let length = Swift.min(Swift.max(bar, (last - start + bar - 1) / bar * bar), MusicalTime.maximumTick)
        let notes = take.notes
            .sorted { $0.start != $1.start ? $0.start < $1.start : $0.pitch < $1.pitch }
            .map { note in
                var placed = note
                placed.start -= start
                return placed
            }
        return (start, length, notes, Self.controls(take.controls, from: start, length: length))
    }

    /// The same on the bar lines of the song's meter: bars of whatever length lie under the take.
    public func clip(endingAt end: Tick, meter: MeterMap) -> (start: Tick, length: Tick, notes: [Note], controls: [ControlChange])? {
        var take = self
        take.allNotesOff(at: end)
        guard let first = take.notes.map(\.start).min() else { return nil }
        let start = meter.barStart(at: first)
        let last = take.notes.map { $0.start + $0.length }.max() ?? first
        let length = Swift.min(Swift.max(meter.ticksPerBar(at: start), meter.nextBarLine(atOrAfter: last) - start),
                               MusicalTime.maximumTick)
        let notes = take.notes
            .sorted { $0.start != $1.start ? $0.start < $1.start : $0.pitch < $1.pitch }
            .map { note in
                var placed = note
                placed.start -= start
                return placed
            }
        return (start, length, notes, Self.controls(take.controls, from: start, length: length))
    }

    static func controls(_ played: [ControlChange], from start: Tick, length: Tick) -> [ControlChange] {
        let ordered = played.enumerated()
            .sorted { $0.element.start != $1.element.start ? $0.element.start < $1.element.start : $0.offset < $1.offset }
            .map(\.element)
        var before: [ControlChange.Kind: Int] = [:]
        var kinds: [ControlChange.Kind] = []
        var inside: [ControlChange] = []
        for change in ordered {
            if change.start < start {
                if before[change.kind] == nil { kinds.append(change.kind) }
                before[change.kind] = change.value
            } else if change.start - start < length {
                inside.append(ControlChange(kind: change.kind, start: change.start - start, value: change.value))
            }
        }
        let carried = kinds.compactMap { kind in before[kind].map { ControlChange(kind: kind, start: 0, value: $0) } }
        return carried + inside
    }
}
