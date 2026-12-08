import Foundation

/// Edit the same MIDI notes that the piano roll, playback plan and file exporter use.
public extension StepEditing {
    struct Cell: Hashable, Sendable {
        public let pitch: Int
        public let index: Int
        public init(pitch: Int, index: Int) { self.pitch = pitch; self.index = index }

        public func range(in clip: Clip, step: Tick) -> Range<Tick>? {
            guard Note.pitchRange.contains(pitch), index >= 0, step > 0 else { return nil }
            let (start, overflow) = Tick(index).multipliedReportingOverflow(by: step)
            guard !overflow, start < clip.length else { return nil }
            return start..<(start + min(step, clip.length - start))
        }

        public func hits(in clip: Clip, step: Tick) -> [Note] {
            guard let span = range(in: clip, step: step) else { return [] }
            return clip.notes.filter { $0.pitch == pitch && span.contains($0.start) }
                .sorted { $0.start < $1.start }
        }
    }

    /// Divide a time interval into distinct, positive-length hits. Remainder ticks belong
    /// inside the interval, including the last tick of a partial final step.
    private static func divided(_ span: Range<Tick>, count: Int, template: Note) -> [Note]? {
        let length = span.upperBound - span.lowerBound
        guard (1...16).contains(count), Tick(count) <= length else { return nil }
        let n = Tick(count)
        func boundary(_ i: Tick) -> Tick { span.lowerBound + (length / n) * i + (length % n) * i / n }
        return (0..<count).map { i in
            let start = boundary(Tick(i))
            let duration = boundary(Tick(i + 1)) - start
            return Note(id: i == 0 ? template.id : NoteID(), pitch: template.pitch, velocity: template.velocity,
                        start: start, length: duration,
                        pitchBends: Note.PitchBend.slice(template.pitchBends, from: start - template.start, length: duration))
        }
    }

    static func repeated(_ cell: Cell, count: Int, in clip: Clip, step: Tick) -> [Command]? {
        let hits = cell.hits(in: clip, step: step)
        guard let first = hits.first, let range = cell.range(in: clip, step: step),
              let notes = divided(range, count: count, template: first) else { return nil }
        if hits.count == count && zip(hits, notes).allSatisfy({ $0.start == $1.start && $0.length == $1.length }) { return nil }
        var commands: [Command] = []
        if hits.count > 1 { commands.append(.removeNotes(clip.id, hits.dropFirst().map(\.id))) }
        commands.append(.updateNotes(clip.id, [notes[0]]))
        if notes.count > 1 { commands.append(.addNotes(clip.id, Array(notes.dropFirst()))) }
        return commands
    }

    static func repeated(_ note: Note, count: Int, in clip: Clip) -> [Command]? {
        guard count > 1, note.start >= 0, note.start < clip.length, note.length > 0,
              clip.notes.contains(note) else { return nil }
        let end = note.start + min(note.length, clip.length - note.start)
        guard let notes = divided(note.start..<end, count: count, template: note) else { return nil }
        return [.updateNotes(clip.id, [notes[0]]), .addNotes(clip.id, Array(notes.dropFirst()))]
    }

    /// Shorten or lengthen each onset within its subdivision. Preserve off-grid starts and never
    /// let the gate pass the next onset or the end of the clip.
    static func gate(_ percent: Int, of cell: Cell, in clip: Clip, step: Tick) -> Command? {
        let hits = cell.hits(in: clip, step: step)
        guard (1...100).contains(percent), let range = cell.range(in: clip, step: step) else { return nil }
        var changes: [Note] = []
        for i in hits.indices {
            var note = hits[i]
            let end = i + 1 < hits.count ? hits[i + 1].start : range.upperBound
            let span = max(1, end - note.start)
            let n = Tick(percent)
            let duration = max(1, span / 100 * n + span % 100 * n / 100)
            if note.length != duration { note.length = duration; changes.append(note) }
        }
        return changes.isEmpty ? nil : .updateNotes(clip.id, changes)
    }

    static func velocity(_ value: Int, of cell: Cell, in clip: Clip, step: Tick) -> Command? {
        let hits = cell.hits(in: clip, step: step)
        guard Note.velocityRange.contains(value), hits.contains(where: { $0.velocity != value }) else { return nil }
        return .updateNotes(clip.id, hits.map { var n = $0; n.velocity = value; return n })
    }

    static func pitch(_ value: Int, of cell: Cell, in clip: Clip, step: Tick) -> Command? {
        let hits = cell.hits(in: clip, step: step)
        guard !hits.isEmpty, value != cell.pitch, Note.pitchRange.contains(value),
              Cell(pitch: value, index: cell.index).hits(in: clip, step: step).isEmpty else { return nil }
        return .updateNotes(clip.id, hits.map { var n = $0; n.pitch = value; return n })
    }
}
