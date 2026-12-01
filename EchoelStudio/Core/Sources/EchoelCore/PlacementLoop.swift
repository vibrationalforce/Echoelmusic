extension Placement {
    /// Bounds the work compiled from a tiny source and a long timeline span.
    public static let maximumPasses: Tick = 256

    func validateLoop(period: Tick) throws {
        guard let span = loopSpan else { return }
        guard period > 0, span > 0, span <= MusicalTime.maximumTick - start,
              (span - 1) / period < Self.maximumPasses else {
            throw CommandError.invalidValue(parameter: "clipLoop", reason: "a loop must fit the timeline and 256 source passes")
        }
    }

    /// Compiled outside the audio callback. The last pass may be partial.
    func forEachPass(of clip: Clip, _ body: (Tick, Tick) -> Void) {
        let span = loopSpan ?? clip.length
        guard clip.length > 0, span > 0 else { return }
        var heard: Tick = 0
        for _ in 0..<Self.maximumPasses {
            guard heard < span else { break }
            let duration = min(clip.length, span - heard)
            body(start + heard, duration)
            heard += duration
        }
    }

    /// Split, consolidate and interchange export need an ordinary finite clip.
    func materialized(_ source: Clip) -> Clip {
        guard let span = loopSpan, span != source.length else { return source }
        var result = Clip(id: source.id, name: source.name, length: span)
        forEachPass(of: source) { passStart, duration in
            let offset = passStart - start
            for var note in source.notes where note.start < duration {
                if offset > 0 { note.id = NoteID() }
                note.length = min(note.length, duration - note.start)
                note.start += offset
                result.notes.append(note)
            }
            let events = source.controls.filter { $0.start < duration }
            for var control in events {
                if offset > 0 { control.id = ControlID() }
                control.start += offset
                result.controls.append(control)
            }
            if offset + duration < span {
                var kinds = Set<ControlChange.Kind>()
                for control in events where kinds.insert(control.kind).inserted {
                    if let rest = control.rest {
                        result.controls.append(ControlChange(kind: control.kind, start: offset + duration, value: rest))
                    }
                }
            }
        }
        return result
    }
}
