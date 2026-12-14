import Foundation

/// Explicitly saved/opened generator recipe. The editable notes, mixer and synth values remain
/// in the canonical song. This file is provenance for regeneration, not another song format.
/// The original key/meter is retained so a recipe is not silently reinterpreted when reopened.
public struct GenesisRecipe: Codable, Equatable, Sendable {
    public static let currentVersion = 2
    private static let originalVersion = 1
    public static let maximumBytes = 65_536
    public let version: Int
    public let dna: GenesisDNA
    public let sound: GenesisSoundDNA?
    public let parts: [Genesis.Part]
    public let context: MusicalContext
    public let meter: TimeSignature
    public let mappingName: String?
    private let phraseToneName: Genesis.PhraseTone?
    public var phraseTone: Genesis.PhraseTone { phraseToneName ?? .pure }
    public var mapping: MappingPreset? { mappingName.flatMap(MappingPreset.init(rawValue:)) }

    public init(request: Genesis.GenerationRequest, sound: GenesisSoundDNA?, parts: Set<Genesis.Part>,
                mapping: MappingPreset? = nil, phraseTone: Genesis.PhraseTone = .pure) throws {
        // Pure has precisely the old behavior and stays readable by v1 Genesis builds. Older
        // readers reject a Lift recipe rather than silently produce the wrong sound.
        version = phraseTone == .pure ? Self.originalVersion : Self.currentVersion
        phraseToneName = phraseTone == .pure ? nil : phraseTone
        dna = request.dna
        self.sound = sound
        self.parts = Genesis.Part.allCases.filter(parts.contains)
        context = request.context
        meter = request.meter
        mappingName = mapping?.rawValue
        try validate()
    }

    public func matches(_ request: Genesis.GenerationRequest) -> Bool {
        context == request.context && meter == request.meter
    }

    public func validate() throws {
        let formatMatches = (version == Self.originalVersion && phraseToneName == nil)
            || (version == Self.currentVersion && phraseToneName == .lift && sound != nil)
        guard formatMatches, context.isValid, context.scale != .chromatic, meter.isValid,
              !parts.isEmpty, parts == Genesis.Part.allCases.filter(Set(parts).contains),
              mappingName == nil || mapping != nil else { throw Genesis.Failure.recipe }
    }

    public func data() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let bytes = try encoder.encode(self)
        guard bytes.count <= Self.maximumBytes else { throw Genesis.Failure.recipe }
        return bytes
    }

    public static func read(_ bytes: Data) throws -> Self {
        guard !bytes.isEmpty, bytes.count <= maximumBytes else { throw Genesis.Failure.recipe }
        let result = try JSONDecoder().decode(Self.self, from: bytes)
        try result.validate()
        return result
    }
}
