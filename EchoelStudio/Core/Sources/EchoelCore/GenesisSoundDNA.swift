import Foundation

/// Versioned, control-path recipe for the sound of the existing Genesis tracks. No audio,
/// file access, model inference, random entropy or render-thread work lives here.
public struct GenesisSoundDNA: Codable, Equatable, Sendable {
    public struct State: Codable, Equatable, Sendable {
        public let seed: UInt64
        public let evolution: Int
        public let locked: Bool
    }

    public struct Timbre: Equatable, Sendable {
        public let brightness: Double
        public let character: Double
        public let resonance: Double
        public let textureSeed: UInt64
    }

    public static let currentVersion = 2
    private var states: [String: State]
    private var target: [String: State]?
    public private(set) var morphPercent: Int

    public static func layerCount(for part: Genesis.Part) -> Int {
        switch part {
        case .chords, .melody, .texture: 2
        case .bass, .arpeggio: 1
        }
    }

    private static func key(_ part: Genesis.Part, _ layer: Int) -> String {
        "\(part.rawValue).\(layer)"
    }

    private static var keys: [String] {
        Genesis.Part.allCases.flatMap { part in
            (0..<layerCount(for: part)).map { key(part, $0) }
        }
    }

    public init(seed: UInt64) {
        states = [:]
        for part in Genesis.Part.allCases {
            for layer in 0..<Self.layerCount(for: part) {
                let value = Genesis.derive(seed, part.salt &+ UInt64(layer) &+ 0x534F_554E_44)
                states[Self.key(part, layer)] = State(seed: value, evolution: 0, locked: false)
            }
        }
        target = nil
        morphPercent = 0
    }

    public func state(for part: Genesis.Part, layer: Int) -> State? {
        states[Self.key(part, layer)]
    }

    /// Each layer can keep its own sound even when the musical part is changed. Locking during
    /// a morph keeps the base layer, not a transient interpolated state.
    public func locking(_ part: Genesis.Part, layer: Int, _ locked: Bool) -> Self {
        var copy = self
        let key = Self.key(part, layer)
        guard let old = states[key] else { return copy }
        copy.states[key] = State(seed: old.seed, evolution: old.evolution, locked: locked)
        return copy
    }

    public var withoutMorph: Self {
        var copy = self
        copy.target = nil
        copy.morphPercent = 0
        return copy
    }

    public func randomized(entropy: UInt64) -> Self {
        var copy = withoutMorph
        let fresh = Self(seed: entropy)
        for key in Self.keys where states[key]?.locked == false {
            copy.states[key] = fresh.states[key]
        }
        return copy
    }

    public func evolved() -> Self {
        var copy = self
        for key in Self.keys {
            guard let old = states[key], !old.locked else { continue }
            copy.states[key] = State(seed: old.seed, evolution: min(old.evolution + 1, Genesis.maximumEvolution), locked: false)
        }
        return copy
    }

    public func morphing(towards other: Self, percent: Int) -> Self {
        var copy = withoutMorph
        copy.target = other.states
        copy.morphPercent = min(max(percent, 0), 100)
        return copy
    }

    /// The stored target remains available after opening a recipe, even at zero percent.
    public var hasMorphTarget: Bool { target != nil }

    /// Adjust the existing target without replacing its seeds, evolution or locks.
    public func withMorphPercent(_ percent: Int) -> Self {
        guard hasMorphTarget else { return self }
        var copy = self
        copy.morphPercent = min(max(percent, 0), 100)
        return copy
    }

    private static func timbre(_ state: State) -> Timbre {
        let seed = Genesis.derive(state.seed, UInt64(state.evolution) &+ 0x4556_4F4C_5645)
        func unit(_ salt: UInt64) -> Double {
            Double(Genesis.derive(seed, salt)) / Double(Genesis.maximumSeed)
        }
        return Timbre(brightness: unit(1), character: unit(2), resonance: unit(3),
                      textureSeed: Genesis.derive(seed, 4) % 10_000)
    }

    public func timbre(for part: Genesis.Part, layer: Int) -> Timbre? {
        let key = Self.key(part, layer)
        guard let state = states[key] else { return nil }
        let base = Self.timbre(state)
        guard !state.locked, morphPercent > 0, let next = target?[key] else { return base }
        let end = Self.timbre(next)
        if morphPercent == 100 { return end }
        let amount = Double(morphPercent) / 100
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * amount }
        return Timbre(brightness: mix(base.brightness, end.brightness),
                      character: mix(base.character, end.character),
                      resonance: mix(base.resonance, end.resonance),
                      textureSeed: morphPercent < 50 ? base.textureSeed : end.textureSeed)
    }

    private enum CodingKeys: String, CodingKey { case version, states, target, morphPercent, tones }

    enum FormatFailure: LocalizedError {
        case legacyTones, mixed, unsupported
        var errorDescription: String? {
            switch self {
            case .legacyTones: "This recipe uses the earlier five-part Sound DNA draft. Open it in its original draft; converting it would change the sound."
            case .mixed: "This recipe mixes incompatible Sound DNA formats."
            case .unsupported: "This recipe uses an unsupported Sound DNA version."
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .version)
        try c.encode(states, forKey: .states)
        try c.encodeIfPresent(target, forKey: .target)
        try c.encode(morphPercent, forKey: .morphPercent)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decode(Int.self, forKey: .version)
        if c.contains(.tones) {
            if c.contains(.states) || c.contains(.target) || c.contains(.morphPercent) {
                throw FormatFailure.mixed
            }
            if version == 1 { throw FormatFailure.legacyTones }
            throw FormatFailure.unsupported
        }
        guard version == 1 || version == Self.currentVersion else {
            throw FormatFailure.unsupported
        }
        states = try c.decode([String: State].self, forKey: .states)
        target = try c.decodeIfPresent([String: State].self, forKey: .target)
        morphPercent = try c.decode(Int.self, forKey: .morphPercent)
        func valid(_ values: [String: State]) -> Bool {
            Set(values.keys) == Set(Self.keys) && values.values.allSatisfy {
                $0.seed <= Genesis.maximumSeed && (0...Genesis.maximumEvolution).contains($0.evolution)
            }
        }
        guard valid(states), target.map(valid) ?? true,
              (0...100).contains(morphPercent), target != nil || morphPercent == 0 else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "Invalid Genesis Sound DNA."))
        }
    }
}
