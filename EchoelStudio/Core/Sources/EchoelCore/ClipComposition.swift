import Foundation

/// Composition tools for a particular open clip. An editor destination keeps this address even
/// if a different document opens with the same track and clip IDs.
public enum ClipComposition {
    public struct Target: Hashable, Sendable {
        public let track: TrackID
        public let clip: ClipID
        private let storeID: ObjectIdentifier
        public let generation: Int
        public let selection: Set<NoteID>
        public let cell: StepEditing.Cell?
        public let step: Tick

        @MainActor public init(track: TrackID, clip: ClipID, selection: Set<NoteID> = [],
                               cell: StepEditing.Cell? = nil, step: Tick = 0, in store: ProjectStore) {
            self.track = track
            self.clip = clip
            storeID = ObjectIdentifier(store)
            generation = store.documentGeneration
            self.selection = selection
            self.cell = cell
            self.step = step
        }

        @MainActor public func resolve(in store: ProjectStore) -> (Track, Clip)? {
            guard storeID == ObjectIdentifier(store), generation == store.documentGeneration, let track = store.project.track(track),
                  track.kind == .instrument, let index = track.clipIndex(clip) else { return nil }
            let clip = track.clips[index]
            return clip.audio == nil ? (track, clip) : nil
        }
    }

    /// Phrase speed is a tick transform, not a second clock or a new song-file field.
    public enum PhraseSpeed: String, CaseIterable, Sendable {
        case half = "Half time"
        case normal = "Original"
        case double = "Double time"
    }

    public enum Action: Sendable {
        case interferenceAccents(seed: UInt64)
        case continuation(seed: UInt64)
        case phraseVariation(semitones: Int, velocityPercent: Int, reverse: Bool, speed: PhraseSpeed)
        case nextChord(variation: UInt64)
        case pitches(seed: UInt64)
        case chordBass
        case drumLane(index: Int)
    }

    public struct Preview {
        public let edit: CreativeSongTool.Preview
        /// Only the added or changed notes, for the editor's event preview.
        public let notes: [Note]
        public let addsClip: Bool
    }

    @MainActor public static func preview(_ action: Action, style: StyleGuide?, target: Target,
                                          in store: ProjectStore) throws -> Preview {
        guard let (track, clip) = target.resolve(in: store) else {
            throw AgentError.invalid("This note clip is no longer open.")
        }
        let map = store.project.clipMeter(clip.id)
        let selected = clip.notes.filter { target.selection.contains($0.id) }
        guard selected.count == target.selection.count else {
            throw AgentError.invalid("The note selection changed. Reopen Composition Tools from the editor.")
        }
        let cellRange = target.cell?.range(in: clip, step: target.step)
        guard target.cell == nil || cellRange != nil else {
            throw AgentError.invalid("The selected step is outside this clip.")
        }
        let scopedNotes = target.cell?.hits(in: clip, step: target.step) ?? (selected.isEmpty ? clip.notes : selected)
        let title: String
        let detail: String
        let notes: [Note]
        let command: Command
        switch action {
        case let .interferenceAccents(seed):
            var accents: [Int: [Int]] = [:]
            notes = scopedNotes.compactMap { note in
                let bar = Int(map.bar(at: note.start) % 64)
                let values = accents[bar] ?? InterferencePulse.velocities(seed: seed, bar: bar)
                accents[bar] = values
                let length = MusicalTime.ticksPerBar(map.signature(at: note.start))
                let offset = note.start - map.barStart(at: note.start)
                let velocity = values[Int(min(3, offset * 4 / length))]
                guard note.velocity != velocity else { return nil }
                var changed = note
                changed.velocity = velocity
                return changed
            }
            guard !notes.isEmpty else {
                throw AgentError.invalid("No velocity changes in this selection. Choose notes or preview another variation.")
            }
            title = "Interference Accents"
            detail = "Simulated two-qubit accents · seed \(seed % 64). Change \(notes.count) velocities using four pulse positions per bar."
            command = .updateNotes(clip.id, notes)
        case let .phraseVariation(semitones, velocityPercent, reverse, speed):
            return try previewPhraseVariation(track: track, clip: clip, semitones: semitones,
                                              velocityPercent: velocityPercent, reverse: reverse,
                                              speed: speed, in: store)
        case let .continuation(seed):
            let proposal = try PhraseContinuation.proposal(track: track.id, clip: clip.id, seed: seed, in: store)
            return Preview(edit: proposal.edit, notes: proposal.notes, addsClip: true)
        case let .drumLane(index):
            guard let style, let drums = style.drums, drums.lanes.indices.contains(index),
                  let sourcePitch = drums.lanes[index].note else {
                throw AgentError.invalid("Choose a style with a MIDI drum lane.")
            }
            let lane = drums.lanes[index]
            let pitch = target.cell?.pitch ?? sourcePitch
            let anchor = cellRange?.lowerBound ?? 0
            let hits = try AgentTools.pattern(lane.steps)
            let end = min(clip.length, anchor + Tick(hits.count) * drums.step.ticks)
            guard map.signature(at: anchor) == style.meter.signature,
                  !map.segments.contains(where: { $0.startTick > anchor && $0.startTick < end && $0.signature != style.meter.signature }) else {
                throw AgentError.invalid("This pattern needs \(style.meter.signature.numerator)/\(style.meter.signature.denominator) throughout its span. Choose a style in this clip's meter.")
            }
            let existing = clip.notes.filter { $0.pitch == pitch }
            notes = hits.enumerated().compactMap { index, velocity in
                let start = anchor + Tick(index) * drums.step.ticks
                let finish = min(start + drums.step.ticks, end)
                guard let velocity, start < finish,
                      !existing.contains(where: { $0.start < finish && $0.start + $0.length > start }) else { return nil }
                return Note(pitch: pitch, velocity: velocity, start: start, length: finish - start)
            }
            guard !notes.isEmpty else { throw AgentError.invalid("This lane has no empty hits to add within the clip.") }
            title = "Add Style Drum Lane"
            detail = "\(style.name) · \(lane.name) (MIDI \(pitch)). Add \(notes.count) hits from tick \(anchor), using the style's \(drums.step.rawValue) grid. Occupied hits stay as played."
            command = .addNotes(clip.id, notes)
        case let .nextChord(variation):
            let context = try pitchContext(style, in: store.project)
            let position = ChordSuggest.position(in: clip, context: context)
            let choices = ChordSuggest.ranked(after: position.previous, sounding: position.sounding, in: context)
                .filter { !$0.borrowed }
            guard !choices.isEmpty else { throw AgentError.invalid("Choose a style or song scale with playable chords.") }
            let chord = choices[Int(variation % UInt64(choices.count))]
            let length = MusicalTime.ticksPerBar(map.signature(at: position.start))
            guard let added = ChordSuggest.insert(chord, in: clip, context: context, length: length),
                  case let .addNotes(_, newNotes) = added else {
                throw AgentError.invalid("No room after the last note. Lengthen the clip or choose a different tool.")
            }
            title = "Add Next Chord"
            detail = "\(context.title) · Add \(chord.name) at tick \(position.start), after the existing notes."
            notes = newNotes
            command = added
        case let .pitches(seed):
            let context = try pitchContext(style, in: store.project)
            guard let rolled = NoteDice.rolled(scopedNotes, part: .pitch, seed: seed, context: context,
                                               step: 1, in: clip) else {
                throw AgentError.invalid("This clip needs notes whose pitches can vary.")
            }
            notes = zip(scopedNotes, rolled).compactMap { before, after in before == after ? nil : after }
            title = "Vary Clip Pitches"
            detail = "\(context.title) · Change \(notes.count) pitches. Timing, velocity and expression stay as played."
            command = .updateNotes(clip.id, notes)
        case .chordBass:
            let context = try pitchContext(style, in: store.project)
            notes = bassNotes(in: clip, context: context, onsets: Set(scopedNotes.map(\.start)))
            guard !notes.isEmpty else {
                throw AgentError.invalid("The clip needs simultaneous triads in this scale with space for a lower root.")
            }
            title = "Bass from Clip Chords"
            detail = "\(context.title) · Add \(notes.count) bass roots at the onsets of recognized triads. Each root uses the chord's strongest velocity."
            command = .addNotes(clip.id, notes)
        }
        let placements = track.placements.filter { $0.clip == clip.id }.count
        let slots = track.slots.filter { $0.clip == clip.id }.count
        let uses = placements + slots > 1 ? "\nLinked uses · \(placements) arrangement placements, \(slots) scene slots." : ""
        return try Preview(edit: CreativeSongTool.Preview([command], title: title, detail: detail + uses, store: store),
                           notes: notes, addsClip: false)
    }


    /// A phrase variation is a new ordinary MIDI clip, not an instrument-specific private format.
    /// Playback, MIDI export, session slots, project save/reopen and Undo all see the same notes.
    /// The original never changes. Work occurs on the main actor, never the render callback.
    @MainActor private static func previewPhraseVariation(
        track: Track, clip: Clip, semitones: Int, velocityPercent: Int, reverse: Bool,
        speed: PhraseSpeed, in store: ProjectStore
    ) throws -> Preview {
        guard !clip.notes.isEmpty else { throw AgentError.invalid("Record a MIDI phrase first.") }
        guard (-24...24).contains(semitones), (25...200).contains(velocityPercent) else {
            throw AgentError.invalid("Choose a transposition within two octaves and a velocity of 25–200%.")
        }
        // The MIDI note selects a pad or a specific slice. Pitch transposition would play
        // another drum or another slice, not transpose its sound.
        if (track.instrument.device == .drums ||
            (track.instrument.device == .sampler && track.instrument.slices != nil)) && semitones != 0 {
            throw AgentError.invalid("Drum and sliced-sample phrases keep their pad notes. Set transpose to zero.")
        }
        // A reversed CC/pedal stream changes state semantics, including sustain at the seam.
        // Do not quietly bake a broken performance; note-relative pitch curves are handled below.
        guard !reverse || clip.controls.isEmpty else {
            throw AgentError.invalid("Reverse a phrase without MIDI controllers or sustain. Remove those events first.")
        }
        guard clip.length > 0, clip.length <= MusicalTime.maximumTick else {
            throw AgentError.invalid("The phrase length is invalid.")
        }

        let length: Tick
        switch speed {
        case .normal: length = clip.length
        case .half:
            guard clip.length <= MusicalTime.maximumTick / 2 else {
                throw AgentError.invalid("Half-time phrase would exceed the song's maximum length.")
            }
            length = clip.length * 2
        case .double: length = clip.length / 2 + clip.length % 2
        }
        // Floor starts and ceil ends so an accelerated one-tick note is never silently lost.
        func floorTick(_ tick: Tick) -> Tick {
            switch speed {
            case .normal: tick
            case .half: tick * 2
            case .double: tick / 2
            }
        }
        func ceilTick(_ tick: Tick) -> Tick {
            switch speed {
            case .normal: tick
            case .half: tick * 2
            case .double: tick / 2 + tick % 2
            }
        }
        var rendered: [Note] = []
        rendered.reserveCapacity(clip.notes.count)
        for note in clip.notes {
            guard note.start >= 0, note.start < clip.length,
                  note.length > 0, note.length <= clip.length - note.start else {
                throw AgentError.invalid("A source note crosses the phrase loop boundary. Trim it before varying the phrase.")
            }
            let pitch = note.pitch + semitones
            guard Note.pitchRange.contains(pitch) else {
                throw AgentError.invalid("Transposition would put a note outside MIDI pitches 0–127.")
            }
            let sourceStart = reverse ? clip.length - note.start - note.length : note.start
            let start = floorTick(sourceStart)
            let duration = ceilTick(sourceStart + note.length) - start
            let velocity = min(127, max(1, (note.velocity * velocityPercent + 50) / 100))

            // A note-relative MIDI 2 pitch curve is a held step function. Reverse its
            // segments exactly in source ticks before scaling; never reverse the sample audio.
            var sourceBends = note.pitchBends ?? []
            if reverse, let bends = note.pitchBends, let final = bends.last {
                sourceBends = [.init(offset: 0, value: final.value, range: final.range)]
                for index in bends.indices.reversed() where bends[index].offset > 0 {
                    let before = index == bends.startIndex ? .init(offset: 0, value: 0x8000_0000, range: bends[index].range) : bends[index - 1]
                    sourceBends.append(.init(offset: note.length - bends[index].offset, value: before.value, range: before.range))
                }
            }
            var newBends: [Note.PitchBend] = []
            for point in sourceBends {
                let offset = floorTick(sourceStart + point.offset) - start
                guard offset >= 0, offset < duration else { continue }
                if newBends.last?.offset == offset {
                    newBends[newBends.count - 1] = .init(offset: offset, value: point.value, range: point.range)
                } else {
                    newBends.append(.init(offset: offset, value: point.value, range: point.range))
                }
            }
            rendered.append(Note(pitch: pitch, velocity: velocity, start: start, length: duration,
                                 pitchBends: newBends.isEmpty ? nil : newBends))
        }
        rendered.sort { $0.start == $1.start ? $0.pitch < $1.pitch : $0.start < $1.start }
        let controls = clip.controls.map {
            ControlChange(kind: $0.kind, start: floorTick($0.start), value: $0.value)
        }

        var placementStart: Tick = 0
        for placement in track.placements {
            guard let placed = track.clips.first(where: { $0.id == placement.clip }),
                  placement.start >= 0, placement.start <= MusicalTime.maximumTick,
                  placed.length > 0, placed.length <= MusicalTime.maximumTick - placement.start else {
                throw AgentError.invalid("A placed clip on this track has invalid timing.")
            }
            placementStart = max(placementStart, placement.start + placed.length)
        }
        guard placementStart <= MusicalTime.maximumTick - length else {
            throw AgentError.invalid("There is no room after this track's last clip for the phrase.")
        }
        let id = ClipID()
        let title = "Phrase Variation"
        let name = Names.unique(title, taken: track.clips.map(\.name))
        var commands: [Command] = [
            .createClip(track: track.id, id: id, name: name, length: length),
            .addNotes(id, rendered)
        ]
        if !controls.isEmpty { commands.append(.setControls(id, controls)) }
        commands.append(.placeClip(track: track.id, id: PlacementID(), clip: id, start: placementStart))
        let detail = "\(clip.name) → \(name) at tick \(placementStart). "
            + "\(rendered.count) notes · \(speed.rawValue) · transpose \(semitones) st · "
            + "velocity \(velocityPercent)% · \(reverse ? "reversed note order" : "forward"). "
            + "Original clip remains unchanged; export and playback use these same MIDI events."
        let edit = try CreativeSongTool.Preview(commands, title: title, detail: detail, store: store)
        return Preview(edit: edit, notes: rendered, addsClip: true)
    }

    private static func pitchContext(_ style: StyleGuide?, in project: Project) throws -> MusicalContext {
        var context = project.context
        if let style {
            guard let scale = style.scales.compactMap(Scale.init(rawValue:)).first else {
                throw AgentError.invalid("This style has no available scale. Choose another style or use the song key.")
            }
            context.scale = scale
        }
        return context
    }

    /// Exact simultaneous triads, including inversions. Skip dyads, ambiguous chord shapes and
    /// registers without space for a root below the lowest sounding voice.
    private static func bassNotes(in clip: Clip, context: MusicalContext, onsets: Set<Tick>) -> [Note] {
        let byShape = Dictionary(grouping: ChordSuggest.candidates(in: context).filter { !$0.borrowed }) {
            Set($0.pitchClasses)
        }
        let groups = Dictionary(grouping: clip.notes, by: \.start)
        let starts = groups.keys.sorted()
        var result: [Note] = []
        var soundingUntil: [Int: Tick] = [:]
        for (index, start) in starts.enumerated() {
            guard let group = groups[start] else { continue }
            for note in group {
                soundingUntil[note.pitch] = max(soundingUntil[note.pitch] ?? 0, start + note.length)
            }
            guard onsets.contains(start), let chords = byShape[Set(group.map { $0.pitch % 12 })], chords.count == 1,
                  let root = chords.first?.pitchClasses.first, let low = group.map(\.pitch).min(),
                  let velocity = group.map(\.velocity).max(), let shortest = group.map(\.length).min() else { continue }
            // Put the root in the octave starting at C2, folding down where the chord is lower.
            var pitch = 36 + root
            while pitch >= low { pitch -= 12 }
            guard pitch >= 0, soundingUntil[pitch, default: 0] <= start,
                  !group.contains(where: { $0.pitch % 12 == root && $0.pitch < 48 }) else { continue }
            let next = index + 1 < starts.count ? starts[index + 1] : clip.length
            let length = min(shortest, next - start)
            if length > 0 { result.append(Note(pitch: pitch, velocity: velocity, start: start, length: length)) }
        }
        return result
    }
}
