/// Stage independent pitch bends for a held chord on the canonical note model.
/// This is an edit-time operation, not a live input handler or an MPE export.
public struct ChordPitchBend: Sendable {
    public struct Voice: Sendable {
        public let noteID: NoteID
        public let points: [Note.PitchBend]

        public init(noteID: NoteID, points: [Note.PitchBend]) {
            self.noteID = noteID
            self.points = points
        }
    }

    public enum Rejection: Error, Equatable {
        case invalidSelection, ambiguousUnison, noChange, staleClip
    }

    private let source: Clip
    public let notes: [Note]

    public init(source: Clip, voices: [Voice]) throws {
        guard source.audio == nil, (2...16).contains(voices.count),
              Set(voices.map(\.noteID)).count == voices.count,
              voices.allSatisfy({ (1...128).contains($0.points.count) }) else {
            throw Rejection.invalidSelection
        }
        let selected = Set(voices.map(\.noteID))
        let originals = source.notes.filter { selected.contains($0.id) }
        guard originals.count == voices.count, Set(originals.map(\.id)).count == voices.count else {
            throw Rejection.invalidSelection
        }
        for note in originals {
            try Command.validate(note, in: source)
            guard note.length <= source.length - note.start else { throw Rejection.invalidSelection }
        }
        guard let latestStart = originals.map(\.start).max(),
              let earliestEnd = originals.map({ $0.start + $0.length }).min(),
              latestStart < earliestEnd else { throw Rejection.invalidSelection }
        // On this path the bend event addresses a pitch. Do not silently bend a
        // second strike at the same pitch, even if it wasn't part of the selection.
        for note in originals {
            if source.notes.contains(where: {
                $0.id != note.id && $0.pitch == note.pitch && $0.start < note.start + note.length &&
                $0.length > note.start - $0.start
            }) { throw Rejection.ambiguousUnison }
        }
        let byID = Dictionary(uniqueKeysWithValues: voices.map { ($0.noteID, $0.points) })
        let replacements = try originals.map { original in
            var note = original
            note.pitchBends = byID[original.id]
            try Command.validate(note, in: source)
            return note
        }
        guard replacements != originals else { throw Rejection.noChange }
        self.source = source
        self.notes = replacements
    }

    /// Requires the clip used to stage the gesture to be current; one grouped Undo.
    @MainActor public func apply(to trackID: TrackID, in store: ProjectStore) throws {
        guard let track = store.project.track(trackID), track.kind == .instrument,
              track.clips.first(where: { $0.id == source.id }) == source else {
            throw Rejection.staleClip
        }
        try store.perform([.updateNotes(source.id, notes)], title: "Edit chord pitch bends")
    }
}
