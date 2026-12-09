import Foundation

/// The four-track or five-track Field extension of Idea. A proposed sketch adds ordinary editable MIDI clips to new
/// built-in tracks, with a conservative starting level. The existing checked preview owns the
/// transaction and stale-song guard. No saved format, model, route, tempo or key is changed.
public enum CreativeSketch {
    public enum KeyChoice: String, CaseIterable, Sendable {
        case major = "Major", minor = "Minor"
        var scale: Scale { self == .major ? .major : .minor }
    }

    public enum Failure: String, Error, LocalizedError, Sendable {
        case invalid = "The sketch needs a valid musical context and 1 to 16 bars."
        case capacity = "The sketch needs four free instrument tracks, or five for Field mode."
        case field = "The Field parameters or delay state could not be prepared."
        case meter = "Choose fewer bars: the sketch would cross a meter change or the song limit."
        case harmony = "This scale cannot produce the requested chord sketch."
        public var errorDescription: String? { rawValue }
    }

    /// Ephemeral input from the checked field planner. The document stores only ordinary notes,
    /// track pan and standard delay insert state; no hidden simulator or new format.
    public struct FieldSettings: Equatable, Sendable {
        public let leftSeconds: Double
        public let rightSeconds: Double
        public let targetSeconds: Double
        public let targetInterval: Double
        public init(leftSeconds: Double, rightSeconds: Double, targetSeconds: Double, targetInterval: Double) {
            self.leftSeconds = leftSeconds; self.rightSeconds = rightSeconds
            self.targetSeconds = targetSeconds; self.targetInterval = targetInterval
        }
        var isValid: Bool {
            (0.001...2).contains(leftSeconds) && (0.001...2).contains(rightSeconds)
                && (-0.25...0.25).contains(targetSeconds) && (0...12).contains(targetInterval)
        }
    }

    /// The checked edit and an isolated song. Four ordinary tracks, or five with two Field lead paths.
    public struct Proposal {
        let edit: CreativeSongTool.Preview
        public let isolatedSong: Project
        public var detail: String { edit.detail }
        @MainActor public func apply(to store: ProjectStore) throws { try edit.apply(to: store) }
    }

    @MainActor public static func preview(in store: ProjectStore, bars: Int, seed: UInt64,
                                          feel: CreativePhrase.Feel, fallback: KeyChoice,
                                          interferencePulse: Bool = false, field: FieldSettings? = nil,
                                          encodeDelay: ((Double) -> Data?)? = nil) throws -> Proposal {
        let project = store.project
        guard (1...16).contains(bars), project.context.isValid else { throw Failure.invalid }
        let trackCount = field == nil ? 4 : 5
        guard project.tracks.filter({ $0.kind == .instrument }).count <= Track.limit(for: .instrument) - trackCount else {
            throw Failure.capacity
        }
        var context = project.context
        // The chromatic song remains chromatic. The explicitly displayed key shapes this sketch only.
        if context.scale == .chromatic { context.scale = fallback.scale }
        let meter = project.meterMap
        let start = meter.nextBarLine(atOrAfter: Arranging.placedEnd(of: project))
        guard (0...MusicalTime.maximumTick).contains(start) else { throw Failure.meter }
        let signature = meter.signature(at: start)
        guard signature.isValid else { throw Failure.invalid }
        let length = Tick(bars) * MusicalTime.ticksPerBar(signature)
        guard length > 0, length <= MusicalTime.maximumTick - start,
              !meter.segments.contains(where: { $0.startTick > start && $0.startTick < start + length }) else {
            throw Failure.meter
        }
        let harmony = IdeaEngine.propose(.init(context: context, meter: signature, bars: bars, seed: seed,
                                               bass: false, interferencePulse: interferencePulse))
        let classes = (0...11).filter(context.contains)
        guard harmony.chords.count == bars, harmony.length == length, !harmony.isEmpty,
              let phrase = CreativePhrase.make(chords: harmony.chords.map(\.pitchClasses), scale: classes,
                                               meter: signature, seed: seed, feel: feel), phrase.length == length else {
            throw Failure.harmony
        }
        let chordNotes = harmony.notes.map { Note(pitch: $0.pitch, velocity: $0.velocity, start: $0.start, length: $0.length) }
        func notes(_ events: [CreativePhrase.Event]) -> [Note] {
            events.map { Note(pitch: $0.pitch, velocity: $0.velocity, start: $0.start, length: $0.length) }
        }
        typealias Part = (name: String, preset: String?, db: Double, notes: [Note], pan: Double, delay: Data?)
        var parts: [Part] = [
            ("Sketch Keys", "Soft Keys", -18, chordNotes, 0, nil),
            ("Sketch Bass", "Sub Bass", -18, notes(phrase.bass), 0, nil),
        ]
        var fieldDetail: String?
        if let field {
            guard field.isValid, let encodeDelay,
                  let left = encodeDelay(field.leftSeconds), let right = encodeDelay(field.rightSeconds),
                  !left.isEmpty, !right.isEmpty,
                  let refined = CreativeFieldMotif.refine(phrase.melody, chords: harmony.chords.map(\.pitchClasses),
                    scale: classes, meter: signature, seed: seed, targetInterval: field.targetInterval) else { throw Failure.field }
            // Two independent instrument tracks with identical MIDI pitches/timing but distinct IDs.
            // This is an editable approximation of a common source, not a measured binaural room.
            parts.append(("Field Left", "Square Lead", -27, notes(refined.notes), -1, left))
            parts.append(("Field Right", "Square Lead", -27, notes(refined.notes), 1, right))
            let difference = field.leftSeconds - field.rightSeconds
            // Both paths are fully wet delays: the lead sounds after the beat by the nearer path's
            // travel time. Say so rather than compensating behind the musician's back.
            let lag = Swift.min(field.leftSeconds, field.rightSeconds)
            fieldDetail = String(format: "Field: target %.2f ms · model %.2f ms · residual %.2f ms. The lead sounds %.1f ms after the beat (travel time). Mean melody interval %.2f / %.2f semitones. Two independently editable synth paths, not measured acoustics.",
                                 1000 * field.targetSeconds, 1000 * difference,
                                 1000 * abs(difference - field.targetSeconds), 1000 * lag,
                                 refined.meanInterval, field.targetInterval)
        } else {
            parts.append(("Sketch Lead", "Square Lead", -21, notes(phrase.melody), 0, nil))
        }
        parts.append(("Sketch Drums", nil, -18, notes(phrase.drums), 0, nil))
        var taken = project.tracks.map(\.name)
        var commands: [Command] = []
        // Rebase the tempo map at the placement, including ramps that cross the start or end.
        let laterTempos = project.tempoChanges.filter { $0.tick > start }.map {
            TempoChange(tick: $0.tick - start, bpm: $0.bpm, curve: $0.curve)
        }
        var isolated = Project(name: "Sketch Preview", tempo: project.tempoMap.bpm(at: start),
                               tempoChanges: laterTempos, timeSignature: signature,
                               master: MixerStrip(volumeDB: -6), context: project.context)
        var details = ["\(context.title) · \(feel.rawValue) · \(bars) bars · starting at bar \(meter.bar(at: start) + 1)",
                       harmony.chords.map(\.name).joined(separator: " · ")]
        if let fieldDetail { details.append(fieldDetail) }
        if project.context.scale == .chromatic { details.append("This sketch uses the displayed key; the song's key stays unchanged.") }
        for part in parts {
            let track = TrackID(), clip = ClipID()
            let name = Names.unique(part.name, taken: taken)
            taken.append(name)
            var common: [Command] = [.addTrack(id: track, name: name, kind: .instrument, index: nil)]
            if let preset = part.preset {
                common.append(.loadInstrumentPreset(track, name: preset))
            } else {
                common.append(.setInstrumentDevice(track, .drums))
            }
            common += [.setVolume(.track(track), db: part.db), .setPan(.track(track), pan: part.pan),
                       .createClip(track: track, id: clip, name: "Sketch", length: length), .addNotes(clip, part.notes)]
            if let state = part.delay {
                let insert = InsertID()
                common += [.addInsert(track: track, id: insert, plugin: StandardEffect.delay.component, index: nil),
                           .setInsertState(track: track, insert, state)]
            }
            let placement = PlacementID()
            commands += common + [.placeClip(track: track, id: placement, clip: clip, start: start)]
            for command in common + [.placeClip(track: track, id: placement, clip: clip, start: 0)] {
                try command.apply(to: &isolated)
            }
            details.append("\(name): \(part.notes.count) MIDI notes")
        }
        let edit = try CreativeSongTool.Preview(commands, title: field == nil ? "Four-Track Sketch" : "Field Sketch", detail: details.joined(separator: "\n"), store: store)
        return Proposal(edit: edit, isolatedSong: isolated)
    }
}
