import Foundation

/// Build a chord on a played step, including its retriggers. A preview owns a checked edit
/// for the exact song and store it came from. There is no second sequencer or chord track.
public enum StepChord {
    /// These two revoicings keep the selected root at its original pitch.
    public enum Voicing: CaseIterable, Sendable {
        case close, open, dropTwo

        public var title: String { kind?.title ?? "Close" }

        fileprivate var kind: ChordVoicing.Kind? {
            switch self {
            case .close: nil
            case .open: .open
            case .dropTwo: .dropTwo
            }
        }
    }

    public struct Preview {
        public let edit: CreativeSongTool.Preview
        public let quality: ChordSuggest.Quality
        public let voicing: Voicing
        public let additions: [Note]
        public let pitches: [Int]
        public let velocity: Int
    }

    public static func supports(_ track: Track) -> Bool {
        track.kind == .instrument && track.instrument.device != .drums &&
            track.instrument.device != .unrecognized &&
            !(track.instrument.device == .sampler && track.instrument.slices != nil)
    }

    @MainActor public static func preview(_ quality: ChordSuggest.Quality,
                                          voicing: Voicing = .close, target: ClipComposition.Target,
                                          in store: ProjectStore) throws -> Preview {
        guard let (track, clip) = target.resolve(in: store), supports(track), let cell = target.cell else {
            throw AgentError.invalid("Choose a step on a melodic instrument.")
        }
        let roots = cell.hits(in: clip, step: target.step)
        guard let first = roots.first else { throw AgentError.invalid("Choose a step with a note.") }
        guard roots.count <= 16 else { throw AgentError.invalid("Choose a finer step size for these hits.") }
        var pitches = quality.intervals.map { cell.pitch + $0 }
        if let kind = voicing.kind {
            let stack = pitches.map { pitch in
                var voice = first
                voice.pitch = pitch
                return voice
            }
            guard let move = ChordVoicing.move(in: stack, kind: kind) else {
                throw AgentError.invalid("This voicing needs more notes.")
            }
            pitches[move.index] += move.shift
            pitches.sort()
        }
        guard pitches.allSatisfy(Note.pitchRange.contains) else {
            throw AgentError.invalid("Choose a different root or voicing to stay in MIDI range.")
        }

        // Match the exact onset and dynamics. When a pitch is already sounding, leave it
        // alone. A later note of that pitch or another root bounds the new voice's gate.
        var notes: [Note] = []
        for pitch in pitches where pitch != cell.pitch {
            let existing = clip.notes.filter { $0.pitch == pitch }
            for (index, root) in roots.enumerated() {
                let start = root.start
                let limit = index + 1 < roots.count ? roots[index + 1].start : clip.length
                var length = min(root.length, limit - start)
                for other in existing {
                    if other.start > start {
                        length = min(length, other.start - start)
                    } else if other.length > start - other.start {
                        length = 0
                        break
                    }
                }
                guard length > 0 else { continue }
                let bends = Note.PitchBend.slice(root.pitchBends, from: 0, length: length)
                notes.append(Note(pitch: pitch, velocity: root.velocity, start: start, length: length,
                                  pitchBends: bends))
            }
        }
        guard !notes.isEmpty else { throw AgentError.invalid("These chord tones are already present.") }
        let detail = "Add \(notes.count) note\(notes.count == 1 ? "" : "s") to step \(cell.index + 1). Existing notes stay as played."
        let edit = try CreativeSongTool.Preview([.addNotes(clip.id, notes)], title: "Add Step Chord",
                                                detail: detail, store: store)
        return Preview(edit: edit, quality: quality, voicing: voicing, additions: notes,
                       pitches: pitches, velocity: first.velocity)
    }
}
