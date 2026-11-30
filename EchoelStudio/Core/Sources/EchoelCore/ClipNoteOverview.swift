/// A MIDI placement in clip-local coordinates. Higher pitches are higher in the picture.
public struct ClipNoteOverview: Sendable {
    /// Coordinates and extent as fractions of the clip, independent of any drawing framework.
    public struct Mark: Sendable {
        public let x: Double
        public let y: Double
        public let width: Double
        public let height: Double
    }

    public let marks: [Mark]

    public init(notes: [Note], length: Tick) {
        guard length > 0 else { marks = []; return }
        let visible = notes.filter {
            $0.start >= 0 && $0.start < length && $0.length > 0 && Note.pitchRange.contains($0.pitch)
        }
        guard let low = visible.min(by: { $0.pitch < $1.pitch })?.pitch,
              let high = visible.max(by: { $0.pitch < $1.pitch })?.pitch else { marks = []; return }
        // Keep a repeated drum hit or a single pitch legible as a thin line in the middle.
        let rows = Double(max(8, high - low + 1))
        let padding = (rows - Double(high - low + 1)) / 2
        let span = Double(length)
        marks = visible.map { note in
            Mark(x: Double(note.start) / span, y: (padding + Double(high - note.pitch)) / rows,
                   width: Double(min(note.length, length - note.start)) / span, height: 1 / rows)
        }
    }
}
