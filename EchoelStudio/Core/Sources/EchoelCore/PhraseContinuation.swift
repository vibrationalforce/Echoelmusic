/// A first-order pitch model fitted to one MIDI clip when its musician requests a variation.
/// Each observed transition gets one entry. A repeated transition is sampled more frequently.
public enum PhraseContinuation {
    public static let noteCounts = 3...512

    private struct Transition {
        let next: Note
        let interval: Tick
    }

    @MainActor public static func preview(track trackID: TrackID, clip clipID: ClipID, seed: UInt64,
                                          in store: ProjectStore) throws -> CreativeSongTool.Preview {
        try proposal(track: trackID, clip: clipID, seed: seed, in: store).edit
    }

    @MainActor static func proposal(track trackID: TrackID, clip clipID: ClipID, seed: UInt64,
                                    in store: ProjectStore) throws -> (edit: CreativeSongTool.Preview, notes: [Note]) {
        guard let track = store.project.tracks.first(where: { $0.id == trackID }), track.kind == .instrument,
              let source = track.clips.first(where: { $0.id == clipID }), source.audio == nil,
              noteCounts.contains(source.notes.count), (1...MusicalTime.maximumTick).contains(source.length) else {
            throw AgentError.invalid("Choose a monophonic MIDI clip with 3 to 512 notes.")
        }
        let notes = source.notes.sorted { $0.start < $1.start }
        var previousEnd: Tick = 0
        for note in notes {
            guard Note.pitchRange.contains(note.pitch), Note.velocityRange.contains(note.velocity),
                  note.start >= previousEnd, note.start < source.length, note.length > 0,
                  note.length <= source.length - note.start else {
                throw AgentError.invalid("The source notes must play one at a time and fit inside the clip.")
            }
            previousEnd = note.start + note.length
        }
        var transitions: [Int: [Transition]] = [:]
        for (index, note) in notes.enumerated() {
            let wraps = index + 1 == notes.count
            let next = notes[wraps ? 0 : index + 1]
            let interval = wraps ? source.length - note.start + next.start : next.start - note.start
            transitions[note.pitch, default: []].append(Transition(next: next, interval: interval))
        }

        var random = SplitMix64(seed: seed)
        func draw(after pitch: Int) throws -> Transition {
            // Every destination also occurs as a source because the training phrase closes a loop.
            guard let choices = transitions[pitch], !choices.isEmpty else {
                throw AgentError.invalid("The phrase has no matching note transition.")
            }
            return choices[Int(random.next() % UInt64(choices.count))]
        }
        var onset = notes[0].start
        var current = try draw(after: notes[notes.count - 1].pitch).next
        var generated: [Note] = []
        while onset < source.length && generated.count < notes.count {
            let step = try draw(after: current.pitch)
            let remaining = source.length - onset
            generated.append(Note(pitch: current.pitch, velocity: current.velocity, start: onset,
                                  length: min(current.length, step.interval, remaining)))
            onset += min(step.interval, remaining)
            current = step.next
        }

        var insertion: Tick = 0
        for placement in track.placements {
            guard let placed = track.clips.first(where: { $0.id == placement.clip }),
                  (0...MusicalTime.maximumTick).contains(placement.start),
                  placed.length > 0, placed.length <= MusicalTime.maximumTick - placement.start else {
                throw AgentError.invalid("A clip placement on this track is invalid.")
            }
            insertion = max(insertion, placement.start + placed.length)
        }
        guard insertion <= MusicalTime.maximumTick - source.length else {
            throw AgentError.invalid("Another clip will not fit at the end of this track.")
        }
        let id = ClipID()
        let title = "Phrase continuation"
        let meter = store.project.meterMap
        let excerpt = generated.prefix(8).map { note in
            let tick = insertion + note.start
            let bar = meter.bar(at: tick) + 1
            let beat = (tick - meter.barStart(at: tick)) / meter.ticksPerBeat(at: tick) + 1
            let offset = tick - meter.beatStart(at: tick)
            let subdivision = offset == 0 ? "" : "+\(offset) ticks"
            return "\(NoteEditing.name(of: note.pitch)) at \(bar).\(beat)\(subdivision)"
        }.joined(separator: ", ")
        let detail = "New clip at tick \(insertion) on \(track.name), using \(generated.count) notes learned from \(source.name). "
            + excerpt + (generated.count > 8 ? ", …" : "")
        let edit = try CreativeSongTool.Preview([
            .createClip(track: trackID, id: id, name: title, length: source.length),
            .addNotes(id, generated),
            .placeClip(track: trackID, id: PlacementID(), clip: id, start: insertion)
        ], title: title, detail: detail, store: store)
        return (edit, generated)
    }
}
