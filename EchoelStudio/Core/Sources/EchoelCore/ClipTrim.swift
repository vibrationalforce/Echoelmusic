/// Events outside the current MIDI clip window. Their signed start is relative to that window,
/// so extending either edge reveals the original IDs, velocities, durations and controller data.
struct TrimmedEvents: Codable, Equatable, Sendable {
    var notes: [Note]
    var controls: [ControlChange]
    /// Synthetic values at tick zero that carry a controller across a trimmed left edge.
    var carried: [ControlChange]
}

extension Clip {
    mutating func resize(to newLength: Tick, shiftingStartBy shift: Tick) throws {
        if shift == 0, newLength == length { return }
        if audio != nil {
            guard shift == 0 else { throw CommandError.invalidValue(parameter: "start", reason: "a MIDI clip is required") }
            length = newLength
            return
        }
        let window = 0..<newLength
        var keptNotes: [Note] = [], hiddenNotes: [Note] = []
        var keptControls: [ControlChange] = [], hiddenControls: [ControlChange] = []
        for var note in notes + (trimmedEvents?.notes ?? []) {
            note.start -= shift
            if window.contains(note.start) { keptNotes.append(note) } else { hiddenNotes.append(note) }
        }
        let carry = Dictionary(uniqueKeysWithValues: (trimmedEvents?.carried ?? []).map { ($0.id, $0) })
        let original = controls.filter { carry[$0.id] != $0 } + (trimmedEvents?.controls ?? [])
        for var control in original {
            control.start -= shift
            if window.contains(control.start) { keptControls.append(control) } else { hiddenControls.append(control) }
        }
        let bounds = -MusicalTime.maximumTick...MusicalTime.maximumTick
        guard hiddenNotes.allSatisfy({ bounds.contains($0.start) }), hiddenControls.allSatisfy({ bounds.contains($0.start) }) else {
            throw CommandError.invalidValue(parameter: "start", reason: "hidden events would exceed the song limits")
        }
        let sortedHidden = hiddenControls.sorted { $0.start < $1.start }
        var kinds = Set(keptControls.filter { $0.start == 0 }.map(\.kind))
        var carried: [ControlChange] = []
        for control in sortedHidden.reversed() where control.start < 0 && kinds.insert(control.kind).inserted {
            // Keep the carried ID on a right trim or a second left trim of the same held value.
            let previous = trimmedEvents?.carried.first { $0.kind == control.kind && $0.value == control.value && controls.contains($0) }
            carried.append(previous ?? ControlChange(kind: control.kind, start: 0, value: control.value))
        }
        length = newLength
        notes = keptNotes.sorted(by: Command.noteOrder)
        controls = (carried + keptControls).sorted { $0.start < $1.start }
        trimmedEvents = hiddenNotes.isEmpty && sortedHidden.isEmpty ? nil :
            TrimmedEvents(notes: hiddenNotes.sorted(by: Command.noteOrder), controls: sortedHidden, carried: carried)
    }

    func validateTrimmedEvents() throws {
        guard let hidden = trimmedEvents else { return }
        let allNotes = notes.map(\.id) + hidden.notes.map(\.id)
        let allControls = controls.map(\.id) + hidden.controls.map(\.id)
        let bounds = -MusicalTime.maximumTick...MusicalTime.maximumTick
        func outside(_ start: Tick) -> Bool { bounds.contains(start) && !(0..<length).contains(start) }
        guard audio == nil, Set(allNotes).count == allNotes.count, Set(allControls).count == allControls.count,
              Set(hidden.carried.map(\.id)).count == hidden.carried.count,
              hidden.carried.allSatisfy({ $0.start == 0 && $0.isValid }),
              hidden.notes.allSatisfy({ outside($0.start) && Note.pitchRange.contains($0.pitch) && Note.velocityRange.contains($0.velocity) && (1...MusicalTime.maximumTick).contains($0.length) }),
              hidden.controls.allSatisfy({ outside($0.start) && $0.isValid }) else {
            throw CommandError.invalidValue(parameter: "trimmedEvents", reason: "invalid hidden MIDI events")
        }
    }
}
