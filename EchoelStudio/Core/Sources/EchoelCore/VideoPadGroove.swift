import Foundation

/// A proposal for an existing pad clip. Only notes change. The same clip continues to drive
/// the sampler, the arranged picture and all linked placements. No extra playback clock.
public enum VideoPadGroove {
    public enum Repeat: String, CaseIterable, Sendable {
        case off = "Off"
        case eighth = "1/8"
        case triplet = "1/8 triplet"
        case sixteenth = "1/16"
        case thirtySecond = "1/32"

        var step: Tick? {
            switch self {
            case .off: nil
            case .eighth: MusicalTime.ticksPerQuarter / 2
            case .triplet: MusicalTime.ticksPerQuarter / 3
            case .sixteenth: MusicalTime.ticksPerQuarter / 4
            case .thirtySecond: MusicalTime.ticksPerQuarter / 8
            }
        }
    }

    public struct Options: Equatable, Sendable {
        /// Zero-based pad indices. Excluded as both sources and destinations.
        public var locked: Set<Int> = []
        public var shuffle = true
        public var repeats: Repeat = .off
        public var velocitySpread = 10
        public var seed = 1

        public init() {}
    }

    public struct Proposal {
        public let edit: CreativeSongTool.Preview
        /// Bounded dry A/B auditions of this clip, starting at its first placement's tempo.
        public let original: Project
        public let variation: Project
        public let swingOrigin: Tick
        public let sample: MediaID
        public let options: Options
    }

    @MainActor public static func preview(track id: TrackID, clip clipID: ClipID, options: Options,
                                           in store: ProjectStore) throws -> Proposal {
        let project = store.project
        guard let track = project.track(id), let movie = VideoPadPlan.source(for: track, in: project),
              let pads = track.instrument.slices, let sample = track.instrument.sample,
              let file = project.mediaFile(sample),
              let clip = track.clips.first(where: { $0.id == clipID }), clip.audio == nil,
              (1...512).contains(clip.notes.count), clip.controls.count <= 4096 else {
            throw AgentError.invalid("Choose a video pad clip with 1–512 notes and up to 4096 controllers.")
        }
        try Command.validateLength(clip.length)
        guard (0...32).contains(options.velocitySpread), (0...999_999).contains(options.seed),
              options.locked.allSatisfy({ pads.indices.contains($0) }) else {
            throw AgentError.invalid("The pad bank or variation settings changed. Choose the pads again.")
        }
        var events = clip.controls.count
        for note in clip.notes {
            events += note.pitchBends?.count ?? 0
            guard events <= 8192 else { throw AgentError.invalid("Split this dense performance before varying it.") }
            try Command.validate(note, in: clip)
        }
        for control in clip.controls { try Command.validate(control, in: clip) }

        let playable = pads.indices.filter { !options.locked.contains($0) }.map { $0 + SampleSlice.firstNote }
        var random = SplitMix64(seed: UInt64(options.seed))
        var shuffled = playable
        // A single cycle changes every movable pad while keeping unisons, chords and
        // repeated motifs intact. No two source pads are collapsed onto the same pitch.
        if options.shuffle && shuffled.count > 1 {
            for i in stride(from: shuffled.count - 1, through: 1, by: -1) {
                shuffled.swapAt(i, Int(random.next() % UInt64(i)))
            }
        }
        let destinations = Dictionary(uniqueKeysWithValues: zip(playable, shuffled))
        var next: [Int: Tick] = [:]
        var edits: [Note] = []
        var extra: [Note] = []
        for note in clip.notes.sorted(by: Command.noteOrder).reversed() {
            guard let pitch = destinations[note.pitch] else { continue }
            let available = min(note.length, (next[note.pitch] ?? clip.length) - note.start)
            next[note.pitch] = note.start
            let velocity = min(127, max(1, note.velocity + Int(random.offset(within: Tick(options.velocitySpread)))))
            var first = note
            first.pitch = pitch
            first.velocity = velocity
            // Ratchets subdivide a held note, never extend it into a rest or the next
            // strike. Carry the note-relative MPE bend across each cut, including step holds.
            if let step = options.repeats.step, available >= step * 2 {
                let attacks = min(4, Int(available / step))
                first.length = step
                for index in 1..<attacks {
                    let offset = Tick(index) * step
                    let length = index == attacks - 1 ? available - offset : step
                    let bends = Note.PitchBend.slice(note.pitchBends, from: offset, length: length)
                    extra.append(Note(pitch: pitch, velocity: max(1, velocity - 8 * index),
                                      start: note.start + offset, length: length, pitchBends: bends))
                }
            }
            if first != note { edits.append(first) }
        }
        var commands: [Command] = []
        if !edits.isEmpty { commands.append(.updateNotes(clipID, edits)) }
        if !extra.isEmpty { commands.append(.addNotes(clipID, extra)) }
        guard !commands.isEmpty else {
            throw AgentError.invalid("No change. Unlock pads, adjust velocity or choose a shorter repeat.")
        }

        let links = track.uses(of: clipID)
        let scope = links > 1 ? "All \(links) uses of \(clip.name) will change." : "Edits \(clip.name)."
        let detail = "\(edits.count) changed hits, \(extra.count) repeats. " + scope
        let edit = try CreativeSongTool.Preview(commands, title: "Vary Video Pads", detail: detail, store: store)
        let origin = track.placements.filter { $0.clip == clipID }.map(\.start).min() ?? 0
        try Command.validateStart(origin)
        let isolated = Track(id: id, name: track.name, kind: .instrument, clips: [clip],
                             placements: [Placement(clip: clipID, start: 0)], instrument: track.instrument)
        let changes = project.tempoChanges.filter { $0.tick > origin }.map {
            TempoChange(tick: $0.tick - origin, bpm: $0.bpm, curve: $0.curve)
        }
        let original = Project(tempo: project.tempoMap.bpm(at: origin), tempoChanges: changes,
                               tracks: [isolated], media: [file, movie], context: project.context)
        var variation = original
        for command in commands { try command.apply(to: &variation) }
        return Proposal(edit: edit, original: original, variation: variation, swingOrigin: origin, sample: sample, options: options)
    }
}
