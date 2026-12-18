import Foundation

/// Genesis: chords, bass, melody, arpeggio and texture for the song's key, made on the device from
/// numbers alone. No model, no network, no file, nothing on the render thread. A `GenesisDNA` names
/// everything a result depends on — a seed per part, how far each part has evolved, which parts are
/// locked, an optional morph — so the same DNA gives the same notes on every device, and a DNA saved
/// today gives the same notes tomorrow.
///
/// How a result is made. The chord progression is the Idea engine's (`IdeaEngine.propose`): one
/// chord a bar, all in the scale, the tonic first, a turn back on the last bar of four or more.
/// Every other part is written bar by bar against that bar's chord, each bar from its own seed, so a
/// part can change one bar without moving the others. Bass from the chord's root, melody from chord
/// tones on strong steps and scale tones between, arpeggio from the voiced chord, texture as a held
/// chord above. Every note lies in the scale and inside its bar.
///
/// The four moves, each a pure function of the DNA:
/// - **Randomize** gives every unlocked part a new seed from the entropy the caller passes in (the
///   app draws it; the DNA records the result, so the result is reproducible afterwards).
/// - **Evolve** changes one bar of every unlocked part, the same bar in every part, so the chord of
///   that bar and the notes over it change together and every other bar stays as it was.
/// - **Lock** keeps a part's notes exactly. A locked part also keeps the chords it was written
///   against, so locking the bass and randomizing the chords leaves the bass untouched. A locked
///   part never morphs: locking a part while a morph is on returns it to its own notes. Unlocking
///   gives the part the evolve count the free parts share, so evolve keeps moving one bar.
/// - **Morph** blends towards a second DNA bar by bar: at 0 nothing comes from the target, at 1 every
///   bar of every unlocked part does, and the bars taken grow with the amount, never shrink. Only
///   the target's seeds and evolve steps count; its bars and density do not, the DNA's own do.
///
/// Every unlocked part is written against the chords that sound in its bar: the target's in a bar
/// the chords take from the target, the DNA's own everywhere else, and the DNA's own in every bar
/// while the chords are locked.
///
/// `variants(of:context:meter:)` offers eight distinct results at most, the first always the DNA
/// without its morph; locked parts are the same in all of them.
public enum Genesis {
    /// A part Genesis writes. New parts only at the end: stored DNA names parts by `rawValue`.
    public enum Part: String, CaseIterable, Codable, Sendable {
        case chords, bass, melody, arpeggio, texture

        /// The name the app shows and the clip carries.
        public var title: String {
            switch self {
            case .chords: "Chords"
            case .bass: "Bass"
            case .melody: "Melody"
            case .arpeggio: "Arpeggio"
            case .texture: "Texture"
            }
        }

        /// A constant per part, so one root seed gives each part a seed of its own.
        var salt: UInt64 {
            switch self {
            case .chords: 0x43_48_4F_52
            case .bass: 0x42_41_53_53
            case .melody: 0x4D_45_4C_4F
            case .arpeggio: 0x41_52_50_47
            case .texture: 0x54_45_58_54
            }
        }
    }

    /// How busy the parts play.
    public enum Density: String, CaseIterable, Codable, Sendable {
        case sparse, balanced, driving

        public var title: String {
            switch self {
            case .sparse: "Sparse"
            case .balanced: "Balanced"
            case .driving: "Driving"
            }
        }
    }

    /// One note of a result, before it has an id: where it starts, in ticks from the first bar.
    public struct Event: Equatable, Hashable, Sendable {
        public let pitch: Int
        public let velocity: Int
        public let start: Tick
        public let length: Tick
    }

    /// A result: the progression and the notes of each part. A value; nothing is written until
    /// `commands(placing:on:in:)` goes through the door.
    public struct Score: Equatable, Sendable {
        /// The chords of the DNA's own progression, one a bar (the chords part's, before a morph).
        public let chords: [ChordSuggest.Chord]
        public let parts: [Part: [Event]]
        /// The result's length in ticks: its bars in the meter it was made in.
        public let length: Tick
        /// Why a result holds no notes; empty when it holds some.
        public let remarks: [IdeaEngine.Remark]

        public var isEmpty: Bool { parts.values.allSatisfy(\.isEmpty) }

        public func events(_ part: Part) -> [Event] { parts[part] ?? [] }
    }

    /// The most bars a result holds.
    public static let maximumBars = IdeaEngine.maximumBars
    /// The most evolve steps a part records.
    public static let maximumEvolution = 64
    /// Seeds stay in 0 … `UInt32.max`, as the arpeggiator's do, so a saved number reads back exactly
    /// in every JSON reader.
    public static let maximumSeed = UInt64(UInt32.max)

    // MARK: - Making a result

    /// The result `dna` names, in `context`'s key and scale, counted in `meter`. The same arguments
    /// always give the same result.
    public static func compose(_ dna: GenesisDNA, context: MusicalContext, meter: TimeSignature) -> Score {
        var cache = Cache()
        return compose(dna, context: context, meter: meter, cache: &cache)
    }

    /// Progressions and voicings already worked out, per harmony, for one key, meter and length.
    struct Cache {
        var progressions: [GenesisDNA.Harmony: [ChordSuggest.Chord]] = [:]
        var voicings: [GenesisDNA.Harmony: [[Int]]] = [:]
    }

    static func compose(_ dna: GenesisDNA, context: MusicalContext, meter: TimeSignature, cache: inout Cache) -> Score {
        let bars = min(max(dna.bars, 1), maximumBars)
        // Checked before anything divides by the meter: a denominator of 0 would stop the app.
        guard meter.isValid else { return Score(chords: [], parts: [:], length: 0, remarks: [.tooFewChords]) }
        let barTicks = MusicalTime.ticksPerBar(meter)
        guard barTicks > 0 else { return Score(chords: [], parts: [:], length: 0, remarks: [.tooFewChords]) }
        guard context.scale != .chromatic else { return Score(chords: [], parts: [:], length: 0, remarks: [.noKey]) }
        let ownHarmony = dna.harmony(for: .chords)
        let own = progression(ownHarmony, bars: bars, context: context, meter: meter, cache: &cache)
        guard own.count == bars else { return Score(chords: [], parts: [:], length: 0, remarks: [.tooFewChords]) }

        var parts: [Part: [Event]] = [:]
        let morphBars = dna.morph.map { morph in Set(morphOrder(dna, morph, bars: bars).prefix(morph.barCount(of: bars))) } ?? []
        // The chords that sound in a bar: the target's where the unlocked chords take the bar from it.
        let targetChords = dna.parts[.chords]?.locked == false ? dna.morph?.target[.chords].map(GenesisDNA.Harmony.init) : nil
        func sounding(_ bar: Int) -> GenesisDNA.Harmony {
            if let targetChords, morphBars.contains(bar) { return targetChords }
            return ownHarmony
        }
        for part in Part.allCases {
            guard let state = dna.parts[part] else { continue }
            var events: [Event] = []
            for bar in 0..<bars {
                let source: GenesisDNA.PartState
                let harmony: GenesisDNA.Harmony
                if state.locked {
                    source = state
                    harmony = dna.harmony(for: part)
                } else {
                    let target = morphBars.contains(bar) ? dna.morph?.target[part] : nil
                    source = target ?? state
                    harmony = sounding(bar)
                }
                let chords = progression(harmony, bars: bars, context: context, meter: meter, cache: &cache)
                let voiced = voicings(harmony, bars: bars, context: context, meter: meter, cache: &cache)
                guard bar < chords.count, bar < voiced.count else { continue }
                let seed = barSeed(source.seed, evolution: source.evolution, bar: bar, bars: bars)
                let start = Tick(bar) * barTicks
                let written = write(part, bar: bar, chord: chords[bar], voiced: voiced[bar], seed: seed,
                                    density: dna.density, context: context, meter: meter, barTicks: barTicks)
                events.append(contentsOf: written.map { Event(pitch: $0.pitch, velocity: $0.velocity,
                                                              start: start + $0.start, length: $0.length) })
            }
            events.sort { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
            parts[part] = events
        }
        return Score(chords: own, parts: parts, length: Tick(bars) * barTicks, remarks: [])
    }

    /// One distinct result and the DNA that names it.
    public struct Variant: Equatable, Sendable {
        public let dna: GenesisDNA
        public let score: Score
    }

    /// Up to eight distinct results around `dna`: the first is `dna` without its morph, the others
    /// give every unlocked part another seed. Locked parts sound the same in all. With every part
    /// locked there is one. Called from the control path, never the render thread.
    public static func variants(of dna: GenesisDNA, context: MusicalContext, meter: TimeSignature) -> [Variant] {
        var cache = Cache()
        let base = dna.withoutMorph
        let unlocked = Part.allCases.filter { base.parts[$0]?.locked == false }
        let count = unlocked.isEmpty ? 1 : BoundedVariations.maximumChoices
        let choices = BoundedVariations.collect(startingAt: 0, count: count, propose: { offset -> Variant? in
            let candidate = offset == 0 ? base : base.reseeded(by: offset)
            let score = compose(candidate, context: context, meter: meter, cache: &cache)
            return score.isEmpty ? nil : Variant(dna: candidate, score: score)
        }, equivalent: { $0.score.parts == $1.score.parts })
        return choices.map(\.value)
    }

    // MARK: - Commands

    /// The commands that write `score` into the song: for each part that has a track, a new clip
    /// named after the part, placed on one shared bar line after everything those tracks' arrangements
    /// hold, so the parts line up and cover nothing already in the song. The bar line is the song's
    /// own (`Project.meterMap`), also after a change of time signature; the notes stay counted in
    /// the meter the score was made in, so make it in the meter that plays there. Two parts sent to
    /// one track sound there together. One undo step when sent through the door together. Empty for
    /// an empty score; a part whose track is missing or not an instrument track is left out.
    public static func commands(placing score: Score, on tracks: [Part: TrackID], in project: Project) -> [Command] {
        guard !score.isEmpty, score.length > 0 else { return [] }
        let targets = Part.allCases.compactMap { part -> (Part, Track)? in
            guard let id = tracks[part], let track = project.track(id), track.kind == .instrument,
                  !score.events(part).isEmpty else { return nil }
            return (part, track)
        }
        guard !targets.isEmpty else { return [] }
        var end: Tick = 0
        for (_, track) in targets {
            for placement in track.placements {
                guard let clip = track.clips.first(where: { $0.id == placement.clip }) else { continue }
                end = max(end, placement.start + clip.length)
            }
        }
        let start = project.meterMap.nextBarLine(atOrAfter: end)
        var commands: [Command] = []
        var taken: [TrackID: [String]] = [:]
        for (part, track) in targets {
            let clip = ClipID()
            let names = taken[track.id] ?? track.clips.map(\.name)
            let name = Names.unique("Genesis \(part.title)", taken: names)
            taken[track.id] = names + [name]
            let notes = score.events(part).map { Note(pitch: $0.pitch, velocity: $0.velocity, start: $0.start, length: $0.length) }
            commands.append(.createClip(track: track.id, id: clip, name: name, length: score.length))
            commands.append(.addNotes(clip, notes))
            commands.append(.placeClip(track: track.id, id: PlacementID(), clip: clip, start: start))
        }
        return commands
    }

    // MARK: - Seeds

    /// A seed in 0 … `maximumSeed` drawn from `value` and `salt`.
    static func derive(_ value: UInt64, _ salt: UInt64) -> UInt64 {
        ArpPattern.mix(value ^ (salt &* 0x9E37_79B9_7F4A_7C15)) & maximumSeed
    }

    /// The seed one bar of a part is written from. Each evolve step `k` gives bar `evolvedBar(k)` a
    /// new seed, so step `n + 1` differs from step `n` in one bar at most.
    static func barSeed(_ seed: UInt64, evolution: Int, bar: Int, bars: Int) -> UInt64 {
        var value = ArpPattern.mix(seed &+ UInt64(bar) &* 0xD1B5_4A32_D192_ED03)
        guard evolution > 0, bars > 0 else { return value }
        for step in 1...min(evolution, maximumEvolution) where evolvedBar(step: step, bars: bars) == bar {
            value = ArpPattern.mix(value ^ (UInt64(step) &* 0xA24B_AED4_963E_E407))
        }
        return value
    }

    /// The bar evolve step `step` changes. The same for every part and every seed, so one step moves
    /// the chord of a bar and the notes over it together, and no other bar.
    static func evolvedBar(step: Int, bars: Int) -> Int {
        Int(ArpPattern.mix(UInt64(step) &* 0x9FB2_1C65_1E98_DF25) % UInt64(max(bars, 1)))
    }

    /// The bars of a morph in the order they move to the target. Fixed by the two DNAs' chord seeds,
    /// so a larger amount takes a superset of a smaller one's bars.
    static func morphOrder(_ dna: GenesisDNA, _ morph: GenesisDNA.Morph, bars: Int) -> [Int] {
        let salt = (dna.parts[.chords]?.seed ?? 0) ^ ((morph.target[.chords]?.seed ?? 0) << 32)
        return (0..<bars).sorted { a, b in
            let ka = ArpPattern.mix(salt ^ UInt64(a)), kb = ArpPattern.mix(salt ^ UInt64(b))
            return ka == kb ? a < b : ka < kb
        }
    }

    // MARK: - Progression

    /// The chord of each bar for a harmony: the Idea engine's progression for its seed, each evolve
    /// step putting the chord of one bar from another seed's progression in its place.
    static func progression(_ harmony: GenesisDNA.Harmony, bars: Int, context: MusicalContext, meter: TimeSignature,
                            cache: inout Cache) -> [ChordSuggest.Chord] {
        if let known = cache.progressions[harmony], known.count == bars { return known }
        func idea(_ seed: UInt64) -> [ChordSuggest.Chord] {
            IdeaEngine.propose(IdeaEngine.Request(context: context, meter: meter, bars: bars, seed: seed)).chords
        }
        var chords = idea(harmony.seed)
        if chords.count == bars, harmony.evolution > 0 {
            for step in 1...min(harmony.evolution, maximumEvolution) {
                let bar = evolvedBar(step: step, bars: bars)
                let other = idea(derive(harmony.seed, UInt64(step)))
                if bar < other.count { chords[bar] = other[bar] }
            }
        }
        cache.progressions[harmony] = chords
        return chords
    }

    /// Each bar's chord voiced close to the bar before as the harmony's unevolved progression voices
    /// it, as the Idea engine voices its chords. Anchored there rather than on the evolved bar before,
    /// so an evolve step that changes one chord changes the voicing of that bar alone.
    static func voicings(_ harmony: GenesisDNA.Harmony, bars: Int, context: MusicalContext, meter: TimeSignature,
                         cache: inout Cache) -> [[Int]] {
        if let known = cache.voicings[harmony], known.count == bars { return known }
        let chords = progression(harmony, bars: bars, context: context, meter: meter, cache: &cache)
        let base = harmony.evolution == 0 ? chords
            : progression(GenesisDNA.Harmony(seed: harmony.seed, evolution: 0), bars: bars, context: context, meter: meter, cache: &cache)
        var anchors: [[Int]] = []
        var previous: [Int] = []
        for chord in base {
            previous = ChordSuggest.voicing(of: chord, after: previous)
            anchors.append(previous)
        }
        let voiced = chords.indices.map { bar in
            ChordSuggest.voicing(of: chords[bar], after: bar > 0 && bar - 1 < anchors.count ? anchors[bar - 1] : [])
        }
        cache.voicings[harmony] = voiced
        return voiced
    }

    // MARK: - Writing one bar

    /// The notes of one part in one bar, their starts counted from the bar line.
    static func write(_ part: Part, bar: Int, chord: ChordSuggest.Chord, voiced: [Int], seed: UInt64,
                      density: Density, context: MusicalContext, meter: TimeSignature, barTicks: Tick) -> [Event] {
        var random = SplitMix64(seed: seed)
        let beats = max(meter.numerator, 1)
        let beat = barTicks / Tick(beats)
        guard beat > 0, !voiced.isEmpty else { return [] }
        let classes = chord.pitchClasses.map(ChordSuggest.pitchClass)
        guard let root = classes.first else { return [] }
        func roll(_ percent: UInt64) -> Bool { random.next() % 100 < percent }
        func event(_ pitch: Int, _ velocity: Int, _ start: Tick, _ length: Tick) -> Event? {
            let end = min(start + length, barTicks)
            guard start >= 0, start < barTicks, end > start, Note.pitchRange.contains(pitch), context.contains(pitch)
            else { return nil }
            return Event(pitch: pitch, velocity: min(max(velocity, Note.velocityRange.lowerBound), Note.velocityRange.upperBound),
                         start: start, length: end - start)
        }

        switch part {
        case .chords:
            let strikes: Int
            switch density {
            case .sparse: strikes = 1
            case .balanced: strikes = beats >= 4 && beats % 2 == 0 ? 2 : 1
            case .driving: strikes = beats
            }
            let slot = barTicks / Tick(strikes)
            var out: [Event] = []
            for index in 0..<strikes {
                // A driving bar may rest on an off-beat strike, as the seed decides.
                if density == .driving, index > 0, index % 2 == 1, roll(30) { continue }
                let velocity = (index == 0 ? 84 : 72) + Int(random.next() % 6)
                let length = density == .driving ? slot * 3 / 4 : slot
                out += voiced.compactMap { event($0, velocity, Tick(index) * slot, length) }
            }
            return out

        case .bass:
            let steps = beats * 2
            let step = barTicks / Tick(steps)
            let chance: UInt64 = density == .sparse ? 15 : (density == .balanced ? 35 : 60)
            var onsets = [0]
            for index in 1..<steps where roll(index % 2 == 0 ? chance + 15 : chance) { onsets.append(index) }
            let low = 36 + root
            let fifth = classes.contains(ChordSuggest.pitchClass(root + 7)) ? low + 7 : low
            var out: [Event] = []
            for (index, onset) in onsets.enumerated() {
                let next = index + 1 < onsets.count ? onsets[index + 1] : steps
                let pick = index == 0 ? 0 : random.next() % 4
                let pitch = pick == 1 ? fifth : (pick == 2 ? low + 12 : low)
                let length = Tick(next - onset) * step * 9 / 10
                if let note = event(pitch, onset % 2 == 0 ? 100 : 88, Tick(onset) * step, max(length, 1)) { out.append(note) }
            }
            return out

        case .melody:
            let steps = beats * 2
            let step = barTicks / Tick(steps)
            let chance: UInt64 = density == .sparse ? 25 : (density == .balanced ? 45 : 65)
            let lowest = 67, highest = 84
            let scale = (lowest...highest).filter(context.contains)
            let tones = scale.filter { classes.contains(ChordSuggest.pitchClass($0)) }
            guard !scale.isEmpty, !tones.isEmpty else { return [] }
            var previous = tones[Int(random.next() % UInt64(tones.count))]
            var onsets: [Int] = []
            for index in 0..<steps where roll(index == 0 ? 80 : (index % 2 == 0 ? chance + 10 : chance)) { onsets.append(index) }
            var out: [Event] = []
            for (index, onset) in onsets.enumerated() {
                let strong = onset % 2 == 0
                let pool = strong ? tones : scale
                let moves = [-4, -3, -2, -1, 1, 2, 3, 4]
                let target = previous + moves[Int(random.next() % UInt64(moves.count))]
                guard let pitch = pool.min(by: { a, b in
                    let da = abs(a - target), db = abs(b - target)
                    return da == db ? a < b : da < db
                }) else { continue }
                let next = index + 1 < onsets.count ? onsets[index + 1] : steps
                let length = Tick(next - onset) * step * 4 / 5
                if let note = event(pitch, (strong ? 86 : 74) + Int(random.next() % 8), Tick(onset) * step, max(length, 1)) {
                    out.append(note)
                    previous = pitch
                }
            }
            return out

        case .arpeggio:
            let perBeat = density == .sparse ? 2 : 4
            let steps = beats * perBeat
            let step = barTicks / Tick(steps)
            guard step > 0 else { return [] }
            let octaves = 1 + Int(random.next() % 2)
            let base = voiced.map { $0 < 60 ? $0 + 12 : $0 }.sorted()
            var ladder: [Int] = []
            for octave in 0..<octaves { ladder += base.map { $0 + 12 * octave } }
            ladder = ladder.filter { Note.pitchRange.contains($0) }
            guard !ladder.isEmpty else { return [] }
            let order: [Int]
            switch random.next() % 4 {
            case 0: order = ladder
            case 1: order = ladder.reversed()
            case 2: order = ladder + ladder.dropFirst().dropLast().reversed()
            default:
                var shuffled = ladder
                for index in stride(from: shuffled.count - 1, to: 0, by: -1) {
                    shuffled.swapAt(index, Int(random.next() % UInt64(index + 1)))
                }
                order = shuffled
            }
            return (0..<steps).compactMap { index in
                event(order[index % order.count], index % perBeat == 0 ? 90 : 70 + Int(random.next() % 10),
                      Tick(index) * step, step * 3 / 4)
            }

        case .texture:
            let lifted = voiced.map { pitch -> Int in
                var p = pitch
                while p < 72 { p += 12 }
                return p
            }
            let open = random.next() % 2 == 0
            let pitches = Array(Set(lifted.enumerated().map { index, pitch in open && index == 1 ? pitch + 12 : pitch })).sorted()
            let strikes = density == .driving ? 2 : 1
            let slot = barTicks / Tick(strikes)
            var out: [Event] = []
            for index in 0..<strikes {
                let velocity = 52 + Int(random.next() % 12)
                out += pitches.compactMap { event($0, velocity, Tick(index) * slot, slot) }
            }
            return out
        }
    }
}

/// Everything a Genesis result depends on besides the song's key and meter: a value the app can
/// keep, send and store. Seeds stay in 0 … `Genesis.maximumSeed`.
public struct GenesisDNA: Codable, Equatable, Hashable, Sendable {
    /// The chords a part is written against: the chords part's seed and how far it had evolved.
    public struct Harmony: Codable, Equatable, Hashable, Sendable {
        public internal(set) var seed: UInt64
        public internal(set) var evolution: Int

        /// Values out of range are brought into it: the seed into 0 … `Genesis.maximumSeed`, the steps
        /// into 0 … `Genesis.maximumEvolution`.
        public init(seed: UInt64, evolution: Int) {
            self.seed = min(seed, Genesis.maximumSeed)
            self.evolution = min(max(evolution, 0), Genesis.maximumEvolution)
        }

        init(_ state: PartState) { self.init(seed: state.seed, evolution: state.evolution) }
    }

    /// One part's seed, evolve steps and lock.
    public struct PartState: Codable, Equatable, Hashable, Sendable {
        public internal(set) var seed: UInt64
        public internal(set) var evolution: Int
        public internal(set) var locked: Bool
        /// The chords a locked part keeps; nil while it follows the chords part, and always nil for
        /// the chords part itself.
        public internal(set) var harmony: Harmony?

        /// Values out of range are brought into it, as `Harmony.init` does.
        public init(seed: UInt64, evolution: Int = 0, locked: Bool = false, harmony: Harmony? = nil) {
            self.seed = min(seed, Genesis.maximumSeed)
            self.evolution = min(max(evolution, 0), Genesis.maximumEvolution)
            self.locked = locked
            self.harmony = harmony
        }

        /// Whether the state fits `part`: a locked part other than the chords names its chords, and
        /// no other state does.
        func fits(_ part: Genesis.Part) -> Bool {
            (locked && part != .chords) == (harmony != nil)
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            seed = try c.decode(UInt64.self, forKey: .seed)
            evolution = try c.decode(Int.self, forKey: .evolution)
            locked = try c.decode(Bool.self, forKey: .locked)
            harmony = try c.decodeIfPresent(Harmony.self, forKey: .harmony)
            let harmonyValid = harmony.map { $0.seed <= Genesis.maximumSeed && (0...Genesis.maximumEvolution).contains($0.evolution) } ?? true
            guard seed <= Genesis.maximumSeed, (0...Genesis.maximumEvolution).contains(evolution), harmonyValid else {
                throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "A Genesis part is out of range."))
            }
        }
    }

    /// A blend towards `target`'s parts: `amount` 0 takes no bar from it, 1 takes every bar.
    public struct Morph: Codable, Equatable, Hashable, Sendable {
        /// The target's parts; only their seeds and evolve steps count.
        public internal(set) var target: [Genesis.Part: PartState]
        public internal(set) var amount: Double

        public init(target: [Genesis.Part: PartState], amount: Double) {
            self.target = target
            self.amount = amount.isFinite ? min(max(amount, 0), 1) : 0
        }

        /// How many of `bars` bars come from the target.
        func barCount(of bars: Int) -> Int { Int((amount * Double(bars)).rounded()) }

        enum CodingKeys: String, CodingKey { case target, amount }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(GenesisDNA.keyed(target), forKey: .target)
            try c.encode(amount, forKey: .amount)
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            target = GenesisDNA.parts(from: try c.decode([String: PartState].self, forKey: .target))
            amount = try c.decode(Double.self, forKey: .amount)
            guard amount.isFinite, (0...1).contains(amount) else {
                throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "A morph amount lies in 0 … 1."))
            }
        }
    }

    /// The DNA's own format; a newer one is refused rather than half read.
    public static let currentVersion = 1

    public internal(set) var bars: Int
    public internal(set) var density: Genesis.Density
    public internal(set) var parts: [Genesis.Part: PartState]
    public internal(set) var morph: Morph?

    /// A DNA whose parts all draw their seeds from `seed`.
    public init(seed: UInt64, bars: Int = 4, density: Genesis.Density = .balanced) {
        self.bars = min(max(bars, 1), Genesis.maximumBars)
        self.density = density
        var parts: [Genesis.Part: PartState] = [:]
        for part in Genesis.Part.allCases { parts[part] = PartState(seed: Genesis.derive(seed, part.salt)) }
        self.parts = parts
        morph = nil
    }

    /// The chords `part` is written against.
    func harmony(for part: Genesis.Part) -> Harmony {
        if let state = parts[part], state.locked, let pinned = state.harmony { return pinned }
        return parts[.chords].map(Harmony.init) ?? Harmony(seed: 0, evolution: 0)
    }

    var withoutMorph: GenesisDNA {
        var copy = self
        copy.morph = nil
        return copy
    }

    // MARK: - The four moves

    /// Locks or unlocks `part`. A locked part keeps its notes through randomize, evolve, variants
    /// and morph; it also keeps the chords it sounds against now. A locked part never morphs, so
    /// locking a part while a morph is on gives it back its own notes in the bars the morph took.
    /// An unlocked part takes up the evolve count the other free parts share, as if it had evolved
    /// with them, so the next evolve changes the same one bar in it as in them.
    public func locking(_ part: Genesis.Part, _ locked: Bool) -> GenesisDNA {
        var copy = self
        guard var state = copy.parts[part], state.locked != locked else { return copy }
        state.locked = locked
        state.harmony = locked && part != .chords ? harmony(for: .chords) : nil
        if !locked, let shared = freeEvolution { state.evolution = shared }
        copy.parts[part] = state
        return copy
    }

    /// The evolve count every unlocked part shares: evolve, randomize and unlock keep it one number,
    /// and a stored DNA where it is not is refused. Nil while every part is locked.
    var freeEvolution: Int? {
        Genesis.Part.allCases.compactMap({ parts[$0] }).first(where: { !$0.locked })?.evolution
    }

    /// Every unlocked part gets a new seed drawn from `entropy`, and its evolve steps start over.
    /// The caller draws the entropy; the returned DNA records the result.
    public func randomized(entropy: UInt64) -> GenesisDNA {
        var copy = withoutMorph
        for part in Genesis.Part.allCases {
            guard let state = copy.parts[part], !state.locked else { continue }
            copy.parts[part] = PartState(seed: Genesis.derive(entropy, part.salt))
        }
        return copy
    }

    /// Every unlocked part changes one more bar, the same bar in every one, because they share one
    /// evolve count.
    public func evolved() -> GenesisDNA {
        var copy = self
        for part in Genesis.Part.allCases {
            guard var state = copy.parts[part], !state.locked else { continue }
            state.evolution = min(state.evolution + 1, Genesis.maximumEvolution)
            copy.parts[part] = state
        }
        return copy
    }

    /// A blend towards `other`'s parts by `amount` (0 … 1). `other`'s bars and density are not taken.
    public func morphing(towards other: GenesisDNA, amount: Double) -> GenesisDNA {
        var copy = self
        copy.morph = Morph(target: other.parts, amount: amount)
        return copy
    }

    /// The DNA of variant `offset`: each unlocked part another seed, locked parts unchanged.
    func reseeded(by offset: UInt64) -> GenesisDNA {
        var copy = self
        for part in Genesis.Part.allCases {
            guard let state = copy.parts[part], !state.locked else { continue }
            copy.parts[part] = PartState(seed: Genesis.derive(state.seed ^ (offset &* 0x5851_F42D_4C95_7F2D), part.salt),
                                         evolution: state.evolution)
        }
        return copy
    }

    // MARK: - Storing

    enum CodingKeys: String, CodingKey { case version, bars, density, parts, morph }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .version)
        try c.encode(bars, forKey: .bars)
        try c.encode(density, forKey: .density)
        try c.encode(Self.keyed(parts), forKey: .parts)
        try c.encodeIfPresent(morph, forKey: .morph)
    }

    /// Reads a stored DNA. A newer version, a missing part, a value out of range, a lock without its
    /// chords or free parts that differ in their evolve count is refused; a part this build does
    /// not know is skipped.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decode(Int.self, forKey: .version)
        guard version <= Self.currentVersion, version >= 1 else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "This Genesis DNA comes from a newer version."))
        }
        bars = try c.decode(Int.self, forKey: .bars)
        density = try c.decode(Genesis.Density.self, forKey: .density)
        parts = Self.parts(from: try c.decode([String: PartState].self, forKey: .parts))
        morph = try c.decodeIfPresent(Morph.self, forKey: .morph)
        guard (1...Genesis.maximumBars).contains(bars), Set(parts.keys) == Set(Genesis.Part.allCases) else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "A Genesis DNA names every part and 1 … 16 bars."))
        }
        guard parts.allSatisfy({ $0.value.fits($0.key) }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "A locked Genesis part names the chords it keeps."))
        }
        guard Set(parts.values.filter({ !$0.locked }).map(\.evolution)).count <= 1 else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "The free Genesis parts share one evolve count."))
        }
    }

    static func keyed(_ parts: [Genesis.Part: PartState]) -> [String: PartState] {
        Dictionary(uniqueKeysWithValues: parts.map { ($0.key.rawValue, $0.value) })
    }

    static func parts(from keyed: [String: PartState]) -> [Genesis.Part: PartState] {
        var parts: [Genesis.Part: PartState] = [:]
        for (key, value) in keyed { if let part = Genesis.Part(rawValue: key) { parts[part] = value } }
        return parts
    }
}
