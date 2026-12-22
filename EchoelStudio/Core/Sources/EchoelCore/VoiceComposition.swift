import Foundation

/// A proposal for ordinary, editable arrangement clips. No microphone, model or device access.
/// The caller previews these commands together with any routing changes, then performs them once.
public struct VoiceComposition: Sendable, Equatable {
    public enum Part: String, CaseIterable, Hashable, Sendable {
        // Prefer a synth as the target of a follow-up filter or position request.
        case chords, bass, arp, drums
    }

    public enum Style: String, CaseIterable, Sendable {
        case straight, techno, disco
    }

    /// One symbol per bar, cycled if shorter than the phrase. Repeat a name to hold it for two bars.
    /// Empty asks Studio's Idea engine for diatonic material. Explicit chords may leave the scale.
    public var chords: [String]
    public var bars: Int
    public var bpm: Double?
    public var parts: Set<Part>
    public var style: Style

    public init(chords: [String] = [], bars: Int = 4, bpm: Double? = nil,
                parts: Set<Part> = [.chords], style: Style = .straight) {
        self.chords = chords
        self.bars = bars
        self.bpm = bpm
        self.parts = parts
        self.style = style
    }

    /// Canonicalize a complete symbol or a single spoken chord. B is international B, H its
    /// German alias. Never discard an unknown extension or silently substitute a major chord.
    public static func chordSymbol(_ token: String) -> String? { parse(token)?.symbol }

    private static func parse(_ token: String) -> (symbol: String, root: Int, quality: ChordSuggest.Quality)? {
        guard token.utf8.count <= 64 else { return nil }
        let compact = token.filter { !$0.isWhitespace }
        guard let letter = compact.first?.uppercased(),
              var pitch = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11, "H": 11][letter] else { return nil }
        var name = letter == "H" ? "B" : letter
        var tail = String(compact.dropFirst())
        let lower = tail.lowercased()
        if let sharp = ["#", "♯", "sharp", "is"].first(where: { lower.hasPrefix($0) }) {
            pitch += 1
            name += "#"
            tail.removeFirst(sharp.count)
        } else if let flat = ["b", "♭", "flat", "es"].first(where: { lower.hasPrefix($0) }) {
            pitch -= 1
            name += "b"
            tail.removeFirst(flat.count)
        } else if (letter == "A" || letter == "E"), lower.hasPrefix("s"), !lower.hasPrefix("sus"),
                  !lower.hasPrefix("seven"), !lower.hasPrefix("sieben") {
            pitch -= 1
            name += "b"
            tail.removeFirst()
        }
        let spoken = tail.lowercased().replacingOccurrences(of: "seventh", with: "7")
            .replacingOccurrences(of: "seven", with: "7").replacingOccurrences(of: "sieben", with: "7")
        let suffix: String
        switch spoken {
        case "m", "minor", "min", "moll", "-moll", "-": suffix = tail == "M" ? "" : "m"
        case "m7", "minor7", "min7", "moll7", "-moll7", "-7": suffix = tail == "M7" ? "maj7" : "m7"
        case "major", "maj", "dur", "-dur": suffix = ""
        case "major7", "dur7", "-dur7", "δ7": suffix = "maj7"
        case "dominant7": suffix = "7"
        case "dim", "diminished": suffix = "°"
        case "dim7", "diminished7": suffix = "°7"
        case "aug", "augmented": suffix = "+"
        case "m7b5": suffix = "ø7"
        default: suffix = spoken
        }
        guard let quality = ChordSuggest.Quality.allCases.first(where: { $0.symbol == suffix }) else { return nil }
        return (name + quality.symbol, ChordSuggest.pitchClass(pitch), quality)
    }

    /// The public ruler starts at 1. Each bar follows its own meter, including signature changes.
    public func build(in project: Project, startBar: Int = 1) throws
        -> (commands: [Command], target: TrackID, detail: String) {
        guard (1...32).contains(bars), (1...9_999).contains(startBar), chords.count <= bars, !parts.isEmpty,
              project.context.isValid, project.timeSignature.isValid else {
            throw AgentError.invalid("Choose a part and 1–32 bars, with at most one chord per bar.")
        }
        guard project.tracks.filter({ $0.kind == .instrument }).count <= Track.limit(for: .instrument) - parts.count else {
            throw AgentError.invalid("This idea needs \(parts.count) free instrument tracks.")
        }
        let map = project.meterMap
        let first = Int64(startBar - 1)
        let start = map.tick(ofBar: first)
        let end = map.tick(ofBar: first + Int64(bars))
        guard start >= 0, end > start, end <= MusicalTime.maximumTick else {
            throw AgentError.invalid("These bars would extend past the song limit.")
        }

        var commands: [Command] = []
        var rows = ["\(style.rawValue.capitalized) · Bars \(startBar)–\(startBar + bars - 1)"]
        if let bpm {
            guard bpm.isFinite, Tempo.range.contains(bpm) else { throw AgentError.invalid("Check the tempo.") }
            if bpm != project.tempo {
                commands.append(.setTempo(bpm: bpm))
                rows.append("Song base tempo from bar 1 · \(project.tempo) → \(bpm) BPM")
            }
            if !project.tempoChanges.isEmpty { rows.append("Existing tempo changes and ramps stay in place.") }
        }
        let harmony = try progression(in: project.context, meter: map.signature(at: start), rows: &rows)
        var notes: [Part: [Note]] = [:]
        var voices: [Int] = []
        for bar in 0..<bars {
            let at = map.tick(ofBar: first + Int64(bar))
            let signature = map.signature(at: at)
            let chord = harmony.isEmpty ? nil : harmony[bar % harmony.count]
            if let chord {
                voices = ChordSuggest.voicing(of: chord, after: voices).map(ChordRow.folded).sorted()
            }
            appendBar(bar, at: at - start, signature: signature, voices: voices,
                      root: chord?.pitchClasses.first, notes: &notes)
        }

        var taken = project.tracks.map(\.name)
        var target: TrackID?
        for part in Part.allCases where parts.contains(part) {
            guard let events = notes[part], !events.isEmpty else { throw AgentError.invalid("No notes for this part.") }
            let name = Names.unique("Voice " + part.rawValue.capitalized, taken: taken)
            taken.append(name)
            let track = TrackID(), clip = ClipID()
            if target == nil { target = track }
            let preset: String?
            switch part {
            case .chords: preset = style == .techno ? "Pluck" : "Soft Keys"
            case .bass: preset = style == .techno ? "Pocket Pulse" : "Sub Bass"
            case .arp: preset = "Pluck"
            case .drums: preset = nil
            }
            commands.append(.addTrack(id: track, name: name, kind: .instrument, index: nil))
            if let preset {
                commands.append(.loadInstrumentPreset(track, name: preset))
            } else {
                commands.append(.setInstrumentDevice(track, .drums))
            }
            commands += [.setVolume(.track(track), db: part == .arp ? -22 : -18),
                         .createClip(track: track, id: clip, name: name, length: end - start),
                         .addNotes(clip, events),
                         .placeClip(track: track, id: PlacementID(), clip: clip, start: start)]
            rows.append("\(name) · \(preset ?? "Drum kit") · \(events.count) MIDI notes")
        }
        guard let target else { throw AgentError.invalid("Choose a part.") }
        return (commands, target, rows.joined(separator: "\n"))
    }

    private func progression(in context: MusicalContext, meter: TimeSignature, rows: inout [String]) throws
        -> [ChordSuggest.Chord] {
        if parts == [.drums] {
            guard chords.isEmpty else { throw AgentError.invalid("Add a pitched part to play those chords.") }
            return []
        }
        if chords.isEmpty {
            var key = context
            if key.scale == .chromatic {
                key.scale = style == .techno ? .minor : .major
                rows.append("Using \(key.title) for these clips only. The song key stays unchanged.")
            }
            let count = min(4, bars)
            let result = IdeaEngine.propose(.init(context: key, meter: meter, bars: count))
            guard result.chords.count == count else {
                throw AgentError.invalid("Choose a different scale or specify chord names.")
            }
            rows.append(result.chords.map(\.name).joined(separator: " · ") + (bars > count ? " ↻" : ""))
            return result.chords
        }
        let key = KeySpelling(context)
        var names: [String] = []
        var sequence: [ChordSuggest.Chord] = []
        for (index, token) in chords.enumerated() {
            guard let parsed = Self.parse(token) else {
                throw AgentError.invalid("Check chord \(index + 1). Try Dm7, Fmaj7 or G.")
            }
            let classes = parsed.quality.intervals.map { ($0 + parsed.root) % 12 }
            names.append(parsed.symbol)
            let borrowed = classes.contains { !context.contains($0) }
            let function = ChordSuggest.function(interval: parsed.root - context.root)
            let degree = context.scale.intervals.sorted().firstIndex(of: ChordSuggest.pitchClass(parsed.root - context.root)) ?? 0
            sequence.append(.init(rootDegree: degree, alterations: Array(repeating: 0, count: classes.count),
                                  function: function, borrowed: borrowed, pitchClasses: classes, spelledIn: key))
        }
        rows.append(names.joined(separator: " · ") + (bars > chords.count ? " ↻" : ""))
        if sequence.contains(where: { $0.borrowed }) {
            rows.append("The named chords include notes outside the song scale.")
        }
        return sequence
    }

    /// Use integer subdivisions of each beat. Expressive accents remain editable velocities.
    /// Swing, concert pitch and tuning belong to playback and are never baked in a second time.
    private func appendBar(_ bar: Int, at start: Tick, signature: TimeSignature,
                           voices: [Int], root: Int?, notes: inout [Part: [Note]]) {
        let beat = MusicalTime.ticksPerBeat(signature)
        let half = beat / 2, step = beat / 4
        let beats = signature.numerator
        func put(_ part: Part, _ pitch: Int, _ velocity: Int, at tick: Tick, for length: Tick) {
            notes[part, default: []].append(Note(pitch: pitch, velocity: velocity, start: tick, length: length))
        }
        for index in 0..<beats {
            let down = start + Tick(index) * beat
            let off = down + half
            let backbeat = !index.isMultiple(of: 2)
            let turn = index == beats - 1 && bar % 4 == 3
            if parts.contains(.drums) {
                if style != .straight || !backbeat { put(.drums, 36, index == 0 ? 108 : 97, at: down, for: step) }
                if backbeat { put(.drums, style == .straight ? 38 : 39, 90, at: down, for: step) }
                put(.drums, 42, backbeat ? 58 : 66, at: down, for: step)
                put(.drums, style == .straight ? 42 : 46, turn ? 80 : 68, at: off, for: step)
                if turn && style != .straight { put(.drums, 38, 63, at: off + step, for: step) }
            }
            guard let root, !voices.isEmpty else { continue }
            if parts.contains(.chords) {
                for pitch in voices {
                    switch style {
                    case .straight:
                        if index == 0 { put(.chords, pitch, 78, at: down, for: Tick(beats) * beat - step) }
                    case .disco:
                        put(.chords, pitch, backbeat ? 84 : 73, at: backbeat ? off + step : off, for: step)
                    case .techno:
                        if !backbeat || turn { put(.chords, pitch, turn ? 68 : 79, at: down + step, for: half) }
                    }
                }
            }
            if parts.contains(.bass) {
                let low = 36 + root
                switch style {
                case .straight: put(.bass, low, index == 0 ? 94 : 80, at: down, for: beat - step)
                case .disco:
                    put(.bass, low, 96, at: down, for: half - step / 2)
                    put(.bass, low + 12, backbeat ? 86 : 73, at: off, for: step)
                case .techno:
                    put(.bass, low, backbeat ? 83 : 98, at: off, for: step)
                    if backbeat { put(.bass, turn ? low + 12 : low, 68, at: off + step, for: step / 2) }
                }
            }
            if parts.contains(.arp) {
                let count = style == .techno ? 4 : 2
                let spacing = beat / Tick(count)
                for sub in 0..<count {
                    let phase = (index * count + sub + (style == .techno ? bar : 0)) % voices.count
                    let voice = style == .disco && backbeat ? voices.count - 1 - phase : phase
                    let velocity = sub == 0 ? 83 : (sub == 2 ? 72 : 62)
                    put(.arp, voices[voice] + 12, velocity, at: down + Tick(sub) * spacing, for: spacing * 2 / 3)
                }
            }
        }
    }
}
