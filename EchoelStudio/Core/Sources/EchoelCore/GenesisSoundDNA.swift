import Foundation

/// A portable control-path recipe for the existing synth per Genesis part.
/// It does not own a voice, render callback, media asset or separate project document.
public struct GenesisSoundDNA: Codable, Equatable, Sendable {
    public struct Tone: Codable, Equatable, Sendable {
        public let preset: String
        public let seed: UInt64
        public let locked: Bool
        /// Bounded offsets relative to the named factory sound, in integer percent.
        public let brightness: Int
        public let release: Int
        public let character: Int

        private func scaled(_ parameter: SynthParameter, _ percent: Int,
                            in values: [String: Double]) -> Double {
            let base = values[parameter.key.rawValue] ?? parameter.songDefault
            return min(max(base * (1 + Double(percent) / 100), parameter.range.lowerBound),
                       parameter.range.upperBound)
        }

        /// Resolve only existing, bounded synth parameter keys. This runs before command validation.
        public var values: [String: Double] {
            var values = (InstrumentPreset.named(preset) ?? .initial).values
            if brightness != 0 { values[SynthParameter.cutoff.key.rawValue] = scaled(.cutoff, brightness, in: values) }
            if release != 0 { values[SynthParameter.release.key.rawValue] = scaled(.release, release, in: values) }
            if character != 0 {
                let key = SynthParameter.character.key.rawValue
                let base = values[key] ?? SynthParameter.character.songDefault
                values[key] = min(max(base + Double(character) / 100, 0), 1)
            }
            return values
        }

        fileprivate func valid(for part: Genesis.Part) -> Bool {
            GenesisSoundDNA.palette(part).contains(preset) && InstrumentPreset.named(preset) != nil
                && seed <= Genesis.maximumSeed && (-30...30).contains(brightness)
                && (-30...30).contains(release) && (-30...30).contains(character)
        }
    }

    private var tones: [String: Tone]
    private static let version = 1

    public init() {
        tones = Dictionary(uniqueKeysWithValues: Genesis.Part.allCases.map { part in
            (part.rawValue, Tone(preset: Genesis.preset(for: part), seed: 0, locked: false,
                                 brightness: 0, release: 0, character: 0))
        })
    }

    public func tone(for part: Genesis.Part) -> Tone {
        tones[part.rawValue] ?? Tone(preset: Genesis.preset(for: part), seed: 0, locked: false,
                                    brightness: 0, release: 0, character: 0)
    }

    // These are Echoelmusic's own existing presets; no external audio or preset data.
    fileprivate static func palette(_ part: Genesis.Part) -> [String] {
        switch part {
        case .chords: ["Soft Keys", "Warm Pad", "Pluck"]
        case .bass: ["Sub Bass", "Reese Bass", "808 Glide", "Pocket Pulse"]
        case .melody: ["Square Lead", "Soft Keys", "Pluck"]
        case .arpeggio: ["Pluck", "Square Lead", "Soft Keys"]
        case .texture: ["Warm Pad", "Cell Texture", "Choir Oo", "Choir Ah"]
        }
    }

    public func locking(_ part: Genesis.Part, _ locked: Bool) -> Self {
        var copy = self
        let a = tone(for: part)
        copy.tones[part.rawValue] = Tone(preset: a.preset, seed: a.seed, locked: locked,
                                         brightness: a.brightness, release: a.release, character: a.character)
        return copy
    }

    public func randomized(entropy: UInt64) -> Self {
        var copy = self
        for part in Genesis.Part.allCases {
            let a = tone(for: part)
            guard !a.locked else { continue }
            let seed = Genesis.derive(entropy, part.salt)
            let choices = Self.palette(part)
            func offset(_ salt: UInt64) -> Int { Int(Genesis.derive(seed, salt) % 61) - 30 }
            copy.tones[part.rawValue] = Tone(preset: choices[Int(seed % UInt64(choices.count))],
                seed: seed, locked: false, brightness: offset(1), release: offset(2), character: offset(3))
        }
        return copy
    }

    /// A small deterministic change to unlocked sound controls, keeping the instrument type.
    public func evolved() -> Self {
        var copy = self
        for part in Genesis.Part.allCases {
            let a = tone(for: part)
            guard !a.locked else { continue }
            let seed = Genesis.derive(a.seed &+ 1, part.salt)
            func move(_ old: Int, _ salt: UInt64) -> Int {
                min(max(old + Int(Genesis.derive(seed, salt) % 15) - 7, -30), 30)
            }
            copy.tones[part.rawValue] = Tone(preset: a.preset, seed: seed, locked: false,
                brightness: move(a.brightness, 1), release: move(a.release, 2), character: move(a.character, 3))
        }
        return copy
    }

    /// Interpolate the bounded controls; the named preset is discrete (switches at 50%).
    /// This is a new proposal, not a live interpolation on the render thread.
    public func morphed(towards other: Self, amount: Double) -> Self {
        guard amount.isFinite, amount > 0 else { return self }
        let x = min(amount, 1)
        var copy = self
        for part in Genesis.Part.allCases {
            let a = tone(for: part), b = other.tone(for: part)
            guard !a.locked else { continue }
            func blend(_ a: Int, _ b: Int) -> Int { Int((Double(a) + Double(b - a) * x).rounded()) }
            copy.tones[part.rawValue] = Tone(preset: x < 0.5 ? a.preset : b.preset,
                seed: x < 0.5 ? a.seed : b.seed, locked: false, brightness: blend(a.brightness, b.brightness),
                release: blend(a.release, b.release), character: blend(a.character, b.character))
        }
        return copy
    }

    private enum CodingKeys: String, CodingKey { case version, tones }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decode(Int.self, forKey: .version)
        tones = try c.decode([String: Tone].self, forKey: .tones)
        guard version == Self.version, Set(tones.keys) == Set(Genesis.Part.allCases.map(\.rawValue)),
              Genesis.Part.allCases.allSatisfy({ tones[$0.rawValue]?.valid(for: $0) == true }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "Invalid or newer Genesis sound DNA."))
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.version, forKey: .version)
        try c.encode(tones, forKey: .tones)
    }
}

/// A portable recipe file, separate from the versioned song format. The actual committed notes
/// and instrument values still live in the regular song. No external samples or sensor data.
/// The context and meter pin the musical inputs, so importing cannot silently change the result.
public struct GenesisRecipe: Codable, Equatable, Sendable {
    public static let maximumBytes = 32_768
    public let version: Int
    public let dna: GenesisDNA
    public let sound: GenesisSoundDNA
    public let context: MusicalContext
    public let meter: TimeSignature
    public let parts: [Genesis.Part]

    public enum Failure: String, Error, LocalizedError, Sendable {
        case invalid = "Invalid or newer Genesis recipe."
        case size = "Genesis recipe is too large."
        public var errorDescription: String? { rawValue }
    }

    public init(dna: GenesisDNA, sound: GenesisSoundDNA, context: MusicalContext,
                meter: TimeSignature, parts: Set<Genesis.Part>) throws {
        guard context.isValid, context.scale != .chromatic, meter.isValid, !parts.isEmpty else { throw Failure.invalid }
        self.version = 1; self.dna = dna; self.sound = sound; self.context = context; self.meter = meter
        self.parts = Genesis.Part.allCases.filter(parts.contains)
    }

    private enum CodingKeys: String, CodingKey { case version, dna, sound, context, meter, parts }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decode(Int.self, forKey: .version)
        let parts = try c.decode([Genesis.Part].self, forKey: .parts)
        guard version == 1, Set(parts).count == parts.count else { throw Failure.invalid }
        try self.init(dna: c.decode(GenesisDNA.self, forKey: .dna),
                      sound: c.decode(GenesisSoundDNA.self, forKey: .sound),
                      context: c.decode(MusicalContext.self, forKey: .context),
                      meter: c.decode(TimeSignature.self, forKey: .meter), parts: Set(parts))
    }
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let bytes = try encoder.encode(self)
        guard bytes.count <= Self.maximumBytes else { throw Failure.size }
        return bytes
    }
    public static func read(_ bytes: Data) throws -> Self {
        guard bytes.count <= maximumBytes else { throw Failure.size }
        return try JSONDecoder().decode(Self.self, from: bytes)
    }
}
