import Foundation

/// A take is just one local draft. Neither microphone audio nor text is part of the project.
public struct VoiceTone: Equatable, Sendable {
    public let pitch: Int
    public let velocity: Int
    public let start: Double
    public let duration: Double

    public init(pitch: Int, velocity: Int, start: Double, duration: Double) {
        self.pitch = pitch
        self.velocity = velocity
        self.start = start
        self.duration = duration
    }
}

/// The same bounded proposal is used for spoken, typed and model-assisted requests.
public struct VoiceCue: Equatable, Sendable {
    public var music = VoiceComposition(parts: [])
    public var scene = VoiceScene()
    public var hummedBass = false
    public var trackNumber: Int?
    public init() {}

    public struct Proposal {
        public let edit: CreativeSongTool.Preview
        public let audition: Project?
        public let scene: VoiceScene
        public let target: TrackID?
    }

    /// The new melody receives the scene first. With no melody use the first new melodic part,
    /// then the selected track. A numbered destination explicitly overrides the default.
    @MainActor public func preview(in store: ProjectStore, selected: TrackID?, bar: Int,
                                   tones: [VoiceTone], snap: Bool) throws -> Proposal {
        let project = store.project
        guard (1...9_999).contains(bar), (1...32).contains(music.bars) else {
            throw AgentError.invalid("Choose a valid start bar and a length of 1–32 bars.")
        }
        let start = project.meterMap.tick(ofBar: Int64(bar - 1))
        guard (0..<MusicalTime.maximumTick).contains(start) else {
            throw AgentError.invalid("Choose an earlier start bar.")
        }
        var commands: [Command] = []
        var rows: [String] = []
        var target = selected
        var arrangement = music
        if hummedBass {
            guard !tones.isEmpty else { throw AgentError.invalid("Hum a melody first, then use it as bass.") }
            arrangement.parts.remove(.bass)
        }
        if !arrangement.parts.isEmpty {
            let plan = try arrangement.build(in: project, startBar: bar)
            commands = plan.commands
            target = plan.target
            rows.append(plan.detail)
        } else {
            guard arrangement.chords.isEmpty else { throw AgentError.invalid("Choose a part to play the chords.") }
            if let bpm = arrangement.bpm {
                guard bpm.isFinite, Tempo.range.contains(bpm) else { throw AgentError.invalid("Check the tempo.") }
                commands.append(.setTempo(bpm: bpm))
                rows.append("Song base tempo from bar 1 · \(bpm) BPM. Later tempo changes stay in place.")
            }
        }

        var staged = project
        for command in commands { try command.apply(to: &staged) }
        if !tones.isEmpty {
            let line = try melody(tones, in: staged, start: start, snap: snap)
            for command in line.commands { try command.apply(to: &staged) }
            target = line.track
            commands += line.commands
            rows.append("\(line.name) · \(line.count) MIDI notes from bar \(bar)" + (snap ? " · 1/16 grid" : " · original timing"))
        }
        if let n = trackNumber {
            guard scene.needsTrack, (1...EchoelAIWire.maximumTracks).contains(n), n <= project.tracks.count else {
                throw AgentError.invalid("Choose an existing track number for the position or filter.")
            }
            target = project.tracks[n - 1].id
        }
        if scene.needsTrack, let target, let index = staged.trackIndex(target) {
            rows.append("Target · \(index + 1) · \(staged.tracks[index].name)")
        }
        let extra = try scene.commands(in: staged, track: target)
        if !scene.isEmpty { rows.append(scene.detail) }
        guard !commands.isEmpty || !scene.isEmpty else {
            throw AgentError.invalid("Describe a part or a scene, or hum a melody.")
        }
        let edit = try CreativeSongTool.Preview(commands + extra, title: "Voice & Melody",
            detail: rows.joined(separator: "\n"), store: store)
        let added = Array(staged.tracks.dropFirst(project.tracks.count))
        return Proposal(edit: edit, audition: Self.isolate(added, from: staged, start: start),
                        scene: scene, target: target)
    }

    /// Rebase only the generated built-in parts. No project sends, input, modulation, plugin or media.
    private static func isolate(_ tracks: [Track], from song: Project, start: Tick) -> Project? {
        var parts = tracks
        for index in parts.indices {
            guard parts[index].placements.count == 1, parts[index].placements.first?.start == start else { return nil }
            parts[index].placements[0].start = 0
        }
        return isolated(parts, from: song, start: start)
    }

    /// `parts`, already placed at tick 0, in a song with the tempo, meter and tuning `song` has from
    /// `start` on.
    static func isolated(_ parts: [Track], from song: Project, start: Tick) -> Project? {
        guard !parts.isEmpty else { return nil }
        let later = song.tempoChanges.filter { $0.tick > start }.map {
            TempoChange(tick: $0.tick - start, bpm: $0.bpm, curve: $0.curve)
        }
        let meters = song.timeSignatureChanges.filter { $0.tick > start }.map {
            TimeSignatureChange(tick: $0.tick - start, signature: $0.signature)
        }
        return Project(name: "Voice Preview", tempo: song.tempoMap.bpm(at: start), tempoChanges: later,
                       timeSignature: song.meterMap.signature(at: start), tracks: parts,
                       master: MixerStrip(volumeDB: -6), context: song.context, timeSignatureChanges: meters)
    }

    private func melody(_ tones: [VoiceTone], in song: Project, start: Tick, snap: Bool) throws
        -> (commands: [Command], track: TrackID, name: String, count: Int) {
        guard tones.count <= 3_000, song.canAddTrack(.instrument) else {
            throw AgentError.invalid("Use a shorter melody and leave one instrument slot free.")
        }
        let map = song.tempoMap
        let origin = map.seconds(at: start)
        let grid = MusicalTime.ticksPerQuarter / 4
        func offset(_ seconds: Double) -> Tick {
            let raw = MusicalTime.integer(map.position(atSeconds: origin + seconds).rounded()) - start
            return snap ? ((raw + grid / 2) / grid) * grid : raw
        }
        var notes: [Note] = []
        var previous = 0.0
        // Transpose the whole phrase by octaves, preserving its intervals.
        var shift = 0
        if hummedBass, let low = tones.map(\.pitch).min(), (0...127).contains(low) {
            while low + shift >= 40 { shift -= 12 }
            while low + shift < 28 { shift += 12 }
        }
        for tone in tones {
            guard Note.pitchRange.contains(tone.pitch), Note.pitchRange.contains(tone.pitch + shift),
                  Note.velocityRange.contains(tone.velocity),
                  tone.start.isFinite, tone.duration.isFinite, tone.start >= previous,
                  tone.duration > 0, tone.start + tone.duration <= 60.001 else {
                throw AgentError.invalid("This take has invalid pitches or timing. Hum again.")
            }
            previous = tone.start
            let from = offset(tone.start)
            let to = max(from + (snap ? grid : 1), offset(tone.start + tone.duration))
            guard from >= 0, to <= MusicalTime.maximumTick - start else {
                throw AgentError.invalid("This melody would extend beyond the song.")
            }
            if let last = notes.last {
                if last.start == from { continue }
                if last.start + last.length > from { notes[notes.count - 1].length = from - last.start }
            }
            notes.append(Note(pitch: tone.pitch + shift, velocity: tone.velocity, start: from, length: to - from))
        }
        guard let last = notes.last else { throw AgentError.invalid("No stable notes. Hum one line at a time.") }
        let name = song.uniqueTrackName(hummedBass ? "Hummed Bass" : "Hummed Lead")
        let track = TrackID(), clip = ClipID()
        let commands: [Command] = [
            .addTrack(id: track, name: name, kind: .instrument, index: nil),
            .loadInstrumentPreset(track, name: hummedBass ? "Sub Bass" : "Soft Keys"),
            .setVolume(.track(track), db: -18),
            .createClip(track: track, id: clip, name: name, length: last.start + last.length),
            .addNotes(clip, notes),
            .placeClip(track: track, id: PlacementID(), clip: clip, start: start)
        ]
        return (commands, track, name, notes.count)
    }
}
