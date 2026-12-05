import Foundation

/// What the note editor does to the chosen notes at once (2026-11-27, the professional editing
/// set): move them by a semitone or an octave, copy them right after themselves, and play them
/// legato. Pure: each returns notes for the one door (`updateNotes`, `addNotes`), or nil where the
/// edit cannot be made whole — a note would leave the keyboard or the clip — so the editor says
/// so instead of doing half of it.
public enum NoteSelection {
    /// One absolute velocity for the selection. Only changed notes go through the undoable command.
    public static func velocity(_ value: Int, ids: Set<NoteID>, in clip: Clip) -> Command? {
        guard Note.velocityRange.contains(value) else { return nil }
        var changes: [Note] = []
        for var note in clip.notes where ids.contains(note.id) && note.velocity != value {
            note.velocity = value
            changes.append(note)
        }
        return changes.isEmpty ? nil : .updateNotes(clip.id, changes)
    }

    /// Divide each selected note inside its own duration, as one undoable edit.
    public static func repeated(_ notes: [Note], count: Int, in clip: Clip) -> [Command]? {
        guard !notes.isEmpty, (2...8).contains(count) else { return nil }
        var commands: [Command] = []
        for note in notes {
            guard let edit = StepEditing.repeated(note, count: count, in: clip) else { return nil }
            commands.append(contentsOf: edit)
        }
        return commands
    }

    /// The notes `semitones` higher (lower when negative), each keeping its time and velocity; nil
    /// when any would leave the keyboard, or when there is nothing to move.
    public static func transposed(_ notes: [Note], by semitones: Int) -> [Note]? {
        guard !notes.isEmpty, semitones != 0 else { return nil }
        var moved: [Note] = []
        moved.reserveCapacity(notes.count)
        for note in notes {
            let pitch = note.pitch + semitones
            guard Note.pitchRange.contains(pitch) else { return nil }
            var shifted = note
            shifted.pitch = pitch
            moved.append(shifted)
        }
        return moved
    }

    /// Copies of the notes placed right after them: shifted by the span from the earliest start to
    /// the latest end, so a phrase repeats in time. New ids from `newID`; nil when the copy would
    /// not fit inside the clip, or when there is nothing to copy.
    public static func duplicated(_ notes: [Note], in clip: Clip, newID: () -> NoteID = { NoteID() }) -> [Note]? {
        guard let first = notes.map(\.start).min(), let last = notes.map({ $0.start + $0.length }).max(), last > first else {
            return nil
        }
        let span = last - first
        var copies: [Note] = []
        copies.reserveCapacity(notes.count)
        for note in notes.sorted(by: { ($0.start, $0.pitch) < ($1.start, $1.pitch) }) {
            let start = note.start + span
            guard start < clip.length else { return nil }
            copies.append(Note(id: newID(), pitch: note.pitch, velocity: note.velocity, start: start,
                               length: Swift.min(note.length, clip.length - start)))
        }
        return copies
    }

    /// The notes `ticks` later (earlier when negative), each keeping its pitch, length and
    /// velocity; nil when any would start before the clip, or, moving later, end past its end
    /// (playback cuts a note there, and the editor's own fields keep a note inside), or when there
    /// is nothing to move. A note that already ends past the clip can still move earlier. The
    /// editor's arrow keys move by the magnet's step.
    public static func moved(_ notes: [Note], by ticks: Tick, in clip: Clip) -> [Note]? {
        guard !notes.isEmpty, ticks != 0 else { return nil }
        var moved: [Note] = []
        moved.reserveCapacity(notes.count)
        for note in notes {
            let (start, overflow) = note.start.addingReportingOverflow(ticks)
            // Moving later, the end rule keeps the start inside the clip too; moving earlier, it
            // stays inside because it was.
            guard !overflow, start >= 0 else { return nil }
            guard ticks < 0 || start <= clip.length - note.length else { return nil }
            var shifted = note
            shifted.start = start
            moved.append(shifted)
        }
        return moved
    }

    /// The notes `ticks` longer (shorter when negative), each keeping its start; nil when any would
    /// be left with no length, or, lengthening, end past the clip's end, or when there is nothing
    /// to change. A note that already ends past the clip can still be shortened.
    public static func lengthened(_ notes: [Note], by ticks: Tick, in clip: Clip) -> [Note]? {
        guard !notes.isEmpty, ticks != 0 else { return nil }
        var changed: [Note] = []
        changed.reserveCapacity(notes.count)
        for note in notes {
            let (length, overflow) = note.length.addingReportingOverflow(ticks)
            guard !overflow, length > 0, length <= MusicalTime.maximumTick else { return nil }
            guard ticks < 0 || length <= clip.length - note.start else { return nil }
            var resized = note
            resized.length = length
            changed.append(resized)
        }
        return changed
    }

    /// Copies of copied notes for `clip`, each a new note from `newID`. Into the clip they were
    /// copied from they land right after themselves, as `duplicated` places them; into another
    /// clip at the same places, in time order, each length kept inside the clip. Nil when any would
    /// start at or past the clip's end, or when there is nothing to paste.
    public static func pasted(_ notes: [Note], from source: ClipID, in clip: Clip,
                              newID: () -> NoteID = { NoteID() }) -> [Note]? {
        guard source != clip.id else { return duplicated(notes, in: clip, newID: newID) }
        guard !notes.isEmpty else { return nil }
        var copies: [Note] = []
        copies.reserveCapacity(notes.count)
        for note in notes.sorted(by: { ($0.start, $0.pitch) < ($1.start, $1.pitch) }) {
            guard note.start >= 0, note.start < clip.length else { return nil }
            copies.append(Note(id: newID(), pitch: note.pitch, velocity: note.velocity, start: note.start,
                               length: Swift.min(note.length, clip.length - note.start)))
        }
        return copies
    }

    /// Each note lengthened or shortened to end where the next later start among the chosen notes
    /// begins; notes that start together end together. The last ones keep their length. Only the
    /// notes whose length changes are returned; nil when none would.
    public static func legato(_ notes: [Note]) -> [Note]? {
        let starts = Set(notes.map(\.start)).sorted()
        var changed: [Note] = []
        for note in notes {
            guard let next = starts.first(where: { $0 > note.start }) else { continue }
            let length = next - note.start
            guard length > 0, length != note.length else { continue }
            var joined = note
            joined.length = length
            changed.append(joined)
        }
        return changed.isEmpty ? nil : changed
    }
}
