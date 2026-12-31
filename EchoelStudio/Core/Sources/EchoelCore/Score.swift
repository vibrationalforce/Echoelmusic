import Foundation

/// The arrangement as written music: bars, staves, voices, note values and ties, for the score view,
/// the printed page and MusicXML. It is derived from the song every time and stored nowhere, so the
/// notes in the clips stay the one source: reading a loosely played part in sixteenths moves no note
/// and changes no sound. Swing is a way of playing and is not written into the values, as in the
/// MIDI file; an arpeggiator is written out, because no player reads it off a held chord.
public struct Score: Equatable, Sendable {
    public enum Failure: Error, Equatable, Sendable {
        /// The song has no instrument track to write.
        case noInstrument
        /// More bars times parts than a page program could open (`maximumBars`).
        case tooLong
    }

    /// The shortest value a loosely played note is read as. A beat whose notes all stand
    /// exactly on finer values or triplets keeps them; beside a loose note only a run of 1/32 or
    /// 1/64 does, and what is read simpler is counted (`simplified`).
    public enum Finest: String, CaseIterable, Sendable {
        case eighth, sixteenth, thirtySecond
        public var ticks: Tick {
            switch self {
            case .eighth: MusicalTime.ticksPerQuarter / 2
            case .sixteenth: MusicalTime.ticksPerQuarter / 4
            case .thirtySecond: MusicalTime.ticksPerQuarter / 8
            }
        }
    }

    /// Bars times parts one score may hold.
    public static let maximumBars = 100_000

    public struct Bar: Equatable, Sendable {
        /// Counted from 0.
        public let index: Int
        public let start: Tick
        public let length: Tick
        public let signature: TimeSignature
        /// Whether the signature stands at this bar: the first one, and every one that changes it.
        public let showsSignature: Bool
        public var end: Tick { start + length }
    }

    public enum Clef: String, CaseIterable, Sendable { case treble, bass, alto, tenor, percussion }

    /// Three notes in the time of two of `value`. `starts` and `ends` mark the bracket.
    public struct Tuplet: Equatable, Sendable {
        public let value: WrittenValue
        public internal(set) var starts: Bool
        public internal(set) var ends: Bool
        public var actual: Int { 3 }
        public var normal: Int { 2 }
    }

    /// One written note head.
    public struct Head: Equatable, Sendable {
        /// The note in its clip; nil for a note the arpeggiator plays.
        public let note: NoteID?
        /// What sounds, whatever the part is transposed by.
        public let sounding: Int
        /// What the player reads.
        public let written: SpelledNote
        public let octave: Int
        public let velocity: Int
        public internal(set) var tiedFromBefore: Bool
        public internal(set) var tiedOn: Bool
        /// Whether the accidental (a natural included) stands before the head in its bar.
        public internal(set) var showsAccidental: Bool
        /// Steps above C of octave 0, where the head stands on the staff.
        public var staffStep: Int { octave * 7 + written.letter.rawValue }
    }

    /// One beam of a note: `hooks…` is a short one that reaches no neighbour.
    public enum Beam: Equatable, Sendable { case begins, goesOn, ends, hooksForward, hooksBack }

    /// A chord, one note, or — without heads — a rest.
    public struct Item: Equatable, Sendable {
        public let start: Tick
        /// How long it lasts in the song's ticks; a triplet eighth is 320.
        public let length: Tick
        /// Nil for the rest that fills a whole bar, in any time signature.
        public let value: WrittenValue?
        public internal(set) var tuplet: Tuplet?
        public internal(set) var heads: [Head]
        /// Its beams from the outermost in; empty for a rest and for a note on its own, which has flags.
        public internal(set) var beams: [Beam] = []
        public var isRest: Bool { heads.isEmpty }
        public var end: Tick { start + length }
    }

    public struct Voice: Equatable, Sendable {
        /// Counted from 0 within the staff; a voice silent for a bar is left out of it, the first never.
        public let index: Int
        public internal(set) var items: [Item]
    }

    public struct Staff: Equatable, Sendable {
        public let clef: Clef
        /// The voices of each bar, as many entries as the score has bars.
        public internal(set) var bars: [[Voice]]
    }

    public struct Part: Equatable, Sendable {
        public let track: TrackID
        public let name: String
        public let isPercussion: Bool
        /// Semitones from the written to the sounding note: −2 for a B♭ clarinet.
        public let transposition: Int
        /// The key the player reads.
        public let key: KeySignature
        public let staves: [Staff]
        /// Notes read on a simpler value than they were played on. The song keeps them as played.
        public let roundedNotes: Int
        /// Notes no written octave holds, below C0 or above G9 as written; they are not on the page.
        public let tooLow: Int
        public let tooHigh: Int
        /// Drum strokes read on the same place as another of the same drum; the page shows one.
        public let mergedStrokes: Int
    }

    public let title: String
    public let bars: [Bar]
    public let parts: [Part]
    public let finest: Finest

    /// How many notes stand on the page simpler than they are played; nil for none.
    public var simplified: String? {
        let sum = parts.reduce(0) { $0 + $1.roundedNotes }
        return sum == 0 ? nil : sum == 1 ? "One note is written simpler than played." : "\(sum) notes are written simpler than played."
    }

    /// What the parts play and the page does not show, one line each; empty when it shows all of it.
    public var missing: [String] {
        func line(_ count: (Part) -> Int, _ one: String, _ many: String) -> String? {
            let sum = parts.reduce(0) { $0 + count($1) }
            return sum == 0 ? nil : sum == 1 ? one : many.replacingOccurrences(of: "%", with: "\(sum)")
        }
        return [
            line(\.tooLow, "One note below C0 is not written.", "% notes below C0 are not written."),
            line(\.tooHigh, "One note above G9 is not written.", "% notes above G9 are not written."),
            line(\.mergedStrokes, "One drum stroke falls together with another and is not written. Choose a shorter note.",
                 "% drum strokes fall together with others and are not written. Choose a shorter note."),
        ].compactMap { $0 }
    }

    /// Writes the instrument tracks of `project` — one part when `track` names it — each as its own
    /// settings ask (`Track.notation`), by default at concert pitch with the clefs its range needs.
    public init(_ project: Project, track only: TrackID? = nil, finest: Finest = .sixteenth,
                checkpoint: () throws -> Void = {}) throws {
        let instruments = project.tracks.filter { $0.kind == .instrument }
        let tracks = instruments.filter { only == nil || $0.id == only }
        guard !tracks.isEmpty else { throw Failure.noInstrument }
        let meter = project.meterMap
        // Every part, also one on its own, has the bars of the whole score, counted from the notes as
        // they are read: a stroke just before the last line belongs to the bar after it.
        var end: Tick = 0
        var read: [TrackID: (notes: [Played], rounded: Int)] = [:]
        for track in instruments {
            try checkpoint()
            let part = ScoreRhythm.read(Self.played(track, meter: meter), meter: meter, finest: finest,
                                        percussion: track.instrument.device == .drums)
            end = part.notes.reduce(end) { Swift.max($0, $1.end) }
            if only == nil || track.id == only { read[track.id] = part }
        }
        bars = try Self.bars(until: end, meter: meter, parts: tracks.count)
        title = project.name
        self.finest = finest
        var written: [Part] = []
        for track in tracks {
            try checkpoint()
            written.append(try Self.part(track, reading: read[track.id] ?? ([], 0), context: project.context, meter: meter, bars: bars,
                                         notation: track.notation ?? PartNotation(), checkpoint: checkpoint))
        }
        parts = written
    }

    // MARK: - Bars

    private static func bars(until end: Tick, meter: MeterMap, parts: Int) throws -> [Bar] {
        let count = end > 0 ? meter.bar(at: end - 1) + 1 : 1
        guard count * Int64(parts) <= Int64(maximumBars) else { throw Failure.tooLong }
        var bars: [Bar] = []
        bars.reserveCapacity(Int(count))
        for index in 0..<count {
            let start = meter.tick(ofBar: index)
            let signature = meter.signature(at: start)
            bars.append(Bar(index: Int(index), start: start, length: meter.ticksPerBar(at: start), signature: signature,
                            showsSignature: bars.last.map { $0.signature != signature } ?? true))
        }
        return bars
    }

    // MARK: - What a part plays

    /// One note in song time.
    struct Played {
        var start: Tick
        var end: Tick
        let pitch: Int
        let velocity: Int
        let note: NoteID?
    }

    /// The notes the arrangement plays, as the engine finds them. Two notes of one pitch at the same
    /// time, as two MPE fingers play them, both stay: they are two notes on paper. Only an exact copy,
    /// which two placements on one spot make, is written once.
    static func played(_ track: Track, meter: MeterMap) -> [Played] {
        if let arpeggio = track.playingArpeggio {
            return PlaybackPlan.arpeggiate(PlaybackPlan.noteIntervals(of: track), arpeggio, meter: meter)
                .map { Played(start: $0.start, end: $0.end, pitch: $0.pitch, velocity: $0.velocity, note: nil) }
        }
        var seen: Set<Copy> = []
        return PlaybackPlan.placedNotes(of: track).compactMap { placed in
            let interval = placed.interval
            guard interval.end > interval.start,
                  seen.insert(Copy(start: interval.start, end: interval.end, pitch: interval.pitch,
                                   bends: (interval.bends ?? []).flatMap { [$0.offset, Tick($0.value), Tick($0.range ?? 0)] })).inserted else { return nil }
            return Played(start: interval.start, end: interval.end, pitch: interval.pitch, velocity: interval.velocity, note: placed.note)
        }
    }

    private struct Copy: Hashable {
        let start: Tick, end: Tick, pitch: Int, bends: [Tick]
    }

    // MARK: - One part

    private static func part(_ track: Track, reading: (notes: [Played], rounded: Int), context: MusicalContext, meter: MeterMap, bars: [Bar],
                             notation: PartNotation, checkpoint: () throws -> Void) throws -> Part {
        let percussion = track.instrument.device == .drums
        let transposition = percussion ? 0 : notation.transposition
        let key = percussion ? KeySignature(fifths: 0, mode: nil, spelling: KeySpelling(MusicalContext()))
            : KeySignature(context, transposition: transposition)
        let (notes, rounded) = reading
        var heads: [(note: Played, head: Head)] = []
        heads.reserveCapacity(notes.count)
        var tooLow = 0
        for note in notes {
            guard let head = head(for: note, key: key, transposition: transposition, percussion: percussion) else {
                if note.pitch - transposition < 60 { tooLow += 1 }
                continue
            }
            heads.append((note, head))
        }
        let clefs = percussion ? [Clef.percussion] : notation.clefs(for: heads.map { $0.note.pitch - transposition })
        var staves: [Staff] = []
        for (index, clef) in clefs.enumerated() {
            try checkpoint()
            // A second staff takes everything below middle C, as piano music is written.
            let own = clefs.count == 1 ? heads : heads.filter { ($0.note.pitch - transposition < 60) == (index == 1) }
            var staff = Staff(clef: clef, bars: ScoreRhythm.write(own, bars: bars, meter: meter, percussion: percussion))
            if !percussion { key.markAccidentals(in: &staff.bars) }
            staves.append(staff)
        }
        return Part(track: track.id, name: track.name, isPercussion: percussion, transposition: transposition, key: key,
                    staves: staves, roundedNotes: rounded, tooLow: tooLow, tooHigh: notes.count - heads.count - tooLow,
                    mergedStrokes: percussion ? ScoreRhythm.mergedStrokes(notes) : 0)
    }

    private static func head(for note: Played, key: KeySignature, transposition: Int, percussion: Bool) -> Head? {
        let (spelled, octave): (SpelledNote, Int)
        if percussion {
            let place = PercussionPlace.of(note.pitch)
            (spelled, octave) = (SpelledNote(place.letter), place.octave)
        } else {
            guard let written = key.write(note.pitch - transposition) else { return nil }
            (spelled, octave) = written
        }
        return Head(note: note.note, sounding: note.pitch, written: spelled, octave: octave, velocity: note.velocity,
                    tiedFromBefore: false, tiedOn: false, showsAccidental: false)
    }
}

/// How one part is read: what it is transposed by and which clefs it stands in.
public struct PartNotation: Codable, Equatable, Hashable, Sendable {
    public enum Staves: String, Codable, CaseIterable, Sendable {
        /// The clefs the range of the notes needs, two staves where it needs both.
        case automatic, treble, bass, alto, tenor, grand
    }

    /// Semitones from the written to the sounding note: a B♭ clarinet reads D4 where C4 sounds, −2.
    public var transposition: Int
    /// The clefs; a name of a later build is kept and written as `automatic`.
    public var staves: Staves {
        get { Staves(rawValue: stavesName) ?? .automatic }
        set { stavesName = newValue.rawValue }
    }
    private var stavesName: String

    public static let transpositionRange = -36...36

    public init(transposition: Int = 0, staves: Staves = .automatic) {
        self.transposition = transposition
        stavesName = staves.rawValue
    }

    private enum CodingKeys: String, CodingKey {
        case transposition
        case stavesName = "staves"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        transposition = try c.decodeIfPresent(Int.self, forKey: .transposition) ?? 0
        stavesName = try c.decodeIfPresent(String.self, forKey: .stavesName) ?? Staves.automatic.rawValue
    }

    /// Why these settings cannot be stored, or nil.
    public var problem: String? {
        if !Self.transpositionRange.contains(transposition) { return "transposition must be within −36…36 semitones" }
        return stavesName.isEmpty || stavesName.count > 32 ? "staves need a name" : nil
    }

    /// The clefs for notes written at `pitches`.
    func clefs(for pitches: [Int]) -> [Score.Clef] {
        switch staves {
        case .treble: return [.treble]
        case .bass: return [.bass]
        case .alto: return [.alto]
        case .tenor: return [.tenor]
        case .grand: return [.treble, .bass]
        case .automatic:
            guard !pitches.isEmpty else { return [.treble] }
            let sorted = pitches.sorted()
            // Below F3 a treble clef needs four ledger lines, above G4 a bass clef does.
            if sorted[0] < 53, sorted[sorted.count - 1] > 67 { return [.treble, .bass] }
            return [sorted[sorted.count / 2] >= 57 ? .treble : .bass]
        }
    }
}

/// A key signature and how its notes are written.
public struct KeySignature: Equatable, Sendable {
    /// Sharps (+) or flats (−) at the clef, −7 … 7.
    public let fifths: Int
    /// The scale's name where the signature alone does not tell it; nil without a key.
    public let mode: Scale?
    public let spelling: KeySpelling

    init(fifths: Int, mode: Scale?, spelling: KeySpelling) {
        self.fifths = fifths
        self.mode = mode
        self.spelling = spelling
    }

    /// The song's key as a part transposed by `transposition` reads it: C major is D major on a B♭ clarinet.
    public init(_ context: MusicalContext, transposition: Int = 0) {
        var read = context
        read.root = (((context.root - transposition) % 12) + 12) % 12
        spelling = MusicalContext.rootRange.contains(context.root) ? read.spelling : context.spelling
        guard let tonic = spelling.tonic else {
            (fifths, mode) = (0, nil)
            return
        }
        // A mode of the major scale has its own signature; any other scale is written under the
        // major or minor signature of its tonic, its other tones as accidentals.
        let ownMode = Self.offsets[spelling.scale] != nil
        let written = ownMode ? spelling.scale : (spelling.scale.hasMinorTonality ? .minor : .major)
        let count = Self.fifths(of: tonic) + (Self.offsets[written] ?? 0)
        guard (-7...7).contains(count) else {
            (fifths, mode) = (0, nil)
            return
        }
        (fifths, mode) = (count, written)
    }

    /// How many fifths above the major scale each mode's signature lies.
    private static let offsets: [Scale: Int] = [
        .major: 0, .lydian: 1, .mixolydian: -1, .dorian: -2, .minor: -3, .phrygian: -4, .locrian: -5,
    ]

    private static func fifths(of note: SpelledNote) -> Int {
        [0, 2, 4, -1, 1, 3, 5][note.letter.rawValue] + 7 * note.accidental
    }

    /// What the signature raises or lowers `letter` by.
    public func alteration(of letter: NoteLetter) -> Int {
        let place = [1, 3, 5, 0, 2, 4, 6][letter.rawValue] // F C G D A E B
        if fifths > 0 { return place < fifths ? 1 : 0 }
        return 6 - place < -fifths ? -1 : 0
    }

    /// The note a player reads for the written pitch `midi`, nil below octave 0 or above MIDI's range.
    func write(_ midi: Int) -> (SpelledNote, Int)? {
        guard midi >= 12, midi <= 127 else { return nil }
        let spelled = spelling.note(midi)
        let octave = (midi - spelled.letter.naturalPitchClass - spelled.accidental) / 12 - 1
        // C0 as the seventh of C♯ major would be B♯ of an octave no notation program has.
        if midi - spelled.letter.naturalPitchClass - spelled.accidental < 12 { return (SpelledNote.common[midi % 12], 0) }
        return (spelled, octave)
    }

    /// An accidental stands where a head differs from the signature or from what stood on its line
    /// earlier in the bar; a note tied over the bar line carries none and sets none.
    func markAccidentals(in bars: inout [[Score.Voice]]) {
        for bar in bars.indices {
            var places: [(start: Tick, voice: Int, item: Int)] = []
            for (voice, content) in bars[bar].enumerated() {
                for (item, one) in content.items.enumerated() where !one.isRest { places.append((one.start, voice, item)) }
            }
            places.sort { ($0.start, $0.voice) < ($1.start, $1.voice) }
            var standing: [Int: Int] = [:]
            for place in places {
                for head in bars[bar][place.voice].items[place.item].heads.indices {
                    let one = bars[bar][place.voice].items[place.item].heads[head]
                    guard !one.tiedFromBefore else { continue }
                    let shown = one.written.accidental != standing[one.staffStep] ?? alteration(of: one.written.letter)
                    bars[bar][place.voice].items[place.item].heads[head].showsAccidental = shown
                    standing[one.staffStep] = one.written.accidental
                }
            }
        }
    }
}

/// Where a drum stands on a five-line staff, and with which head, for the General MIDI drum notes.
public struct PercussionPlace: Equatable, Sendable {
    public enum Mark: String, Sendable { case normal, cross, circledCross, diamond, triangle }
    public let letter: NoteLetter
    public let octave: Int
    public let mark: Mark
    public let name: String

    /// The bass drum and the hi-hat's pedal are played by the feet and written stems down, as a second voice.
    public static func isFoot(_ pitch: Int) -> Bool { pitch == 35 || pitch == 36 || pitch == 44 }

    public static func of(_ pitch: Int) -> PercussionPlace {
        func at(_ letter: NoteLetter, _ octave: Int, _ mark: Mark, _ name: String) -> PercussionPlace {
            PercussionPlace(letter: letter, octave: octave, mark: mark, name: name)
        }
        switch pitch {
        case 35, 36: return at(.f, 4, .normal, "Bass Drum")
        case 37: return at(.c, 5, .cross, "Side Stick")
        case 38, 40: return at(.c, 5, .normal, "Snare Drum")
        case 39: return at(.b, 4, .cross, "Hand Clap")
        case 41, 43: return at(.a, 4, .normal, "Floor Tom")
        case 45, 47: return at(.d, 5, .normal, "Low Tom")
        case 48, 50: return at(.e, 5, .normal, "High Tom")
        case 42: return at(.g, 5, .cross, "Closed Hi-Hat")
        case 44: return at(.d, 4, .cross, "Pedal Hi-Hat")
        case 46: return at(.g, 5, .circledCross, "Open Hi-Hat")
        case 49, 52, 55, 57: return at(.a, 5, .cross, "Crash Cymbal")
        case 51, 59: return at(.f, 5, .cross, "Ride Cymbal")
        case 53: return at(.f, 5, .diamond, "Ride Bell")
        case 54: return at(.b, 5, .cross, "Tambourine")
        case 56: return at(.e, 5, .triangle, "Cowbell")
        default: return at(.b, 4, .triangle, "Percussion \(pitch)")
        }
    }
}
