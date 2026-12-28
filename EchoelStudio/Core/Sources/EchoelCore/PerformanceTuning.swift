import Foundation

/// A proposal for a local performance. It cannot change the song, its clock, its connections,
/// or any body access. Sharing the same six fields between peers needs no model or external URL.
public struct TuningRequest: Equatable, Sendable, Codable {
    public enum Mapping: String, Codable, Sendable { case keys, degrees }
    public enum Failure: Error { case invalid }
    public static let systems = ["edo12", "edo19", "edo24", "edo31", "bohlen-pierce"]
    public let kind: String
    public let tuning: String
    public let concertPitch: Double
    public let mapping: Mapping
    public let adaptive: Bool
    public let jam: Bool

    public init(tuning: String, concertPitch: Double, mapping: Mapping = .degrees,
                adaptive: Bool = false, jam: Bool = false) throws {
        self.kind = "echoel.tuning.v1"
        self.tuning = tuning
        self.concertPitch = concertPitch
        self.mapping = mapping
        self.adaptive = adaptive
        self.jam = jam
        guard isValid else { throw Failure.invalid }
    }

    public var isValid: Bool {
        kind == "echoel.tuning.v1" && Self.systems.contains(tuning)
            && MusicalContext.concertPitchRange.contains(concertPitch)
            && (concertPitch * 100).rounded() / 100 == concertPitch
            && (tuning != "bohlen-pierce" || (mapping == .degrees && !adaptive))
    }

    public static func read(_ data: Data) throws -> Self {
        // This is a flat ASCII vocabulary. Reject duplicate or extra fields before the decoder
        // can collapse duplicate keys. No supported key or value requires a colon or an escape.
        guard data.count <= EchoelAIWire.maximumRequestBytes, !data.contains(92),
              data.lazy.filter({ $0 == 58 }).count == 6,
              let value = try? JSONDecoder().decode(Self.self, from: data), value.isValid else {
            throw Failure.invalid
        }
        return value
    }

    public func file() throws -> TuningFile {
        guard isValid else { throw Failure.invalid }
        let system = TuningSystem.named(tuning)
        let linear = try TuningFile(system: system, referenceHz: concertPitch)
        guard mapping == .keys else { return linear }
        let n = system.degreesCents.count
        let steps = (0..<12).map { Int((Double($0 * n) / 12 - 0.5).rounded(.up)) }
        let fields = ["12", "0", "127", "69", "69", String(concertPitch), String(n)] + steps.map(String.init)
        return try TuningFile(scl: linear.scl, kbm: fields.joined(separator: "\n"))
    }
}

/// A session override. Prepare the 128-key map once on the control thread. Pitches are absolute
/// fractional MIDI numbers, so neither the clock nor an existing song temperament is applied twice.
public struct PerformanceTuning: Sendable, Equatable {
    public let file: TuningFile
    public let request: TuningRequest?
    public let adaptive: Bool
    private let pitches: [Double?]
    private let pure: [Double]

    public init(_ request: TuningRequest) throws {
        try self.init(file: request.file(), adaptive: request.adaptive, request: request)
    }

    public init(importing file: TuningFile, adaptive: Bool = false) throws {
        try self.init(file: file, adaptive: adaptive, request: nil)
    }

    private init(file: TuningFile, adaptive: Bool, request: TuningRequest?) throws {
        guard !adaptive || abs(file.system.periodCents - 1200) < 1e-8 else { throw TuningRequest.Failure.invalid }
        self.file = file
        self.adaptive = adaptive
        self.request = request
        let targets = (0...127).map { key -> Double? in
            guard let hz = file.frequency(midi: key), (4...20_000).contains(hz) else { return nil }
            return 69 + 12 * log2(hz / 440)
        }
        guard targets[file.referenceNote] != nil else { throw TuningRequest.Failure.invalid }
        pitches = targets
        let ratios: [Double] = [1, 16/15, 9/8, 6/5, 5/4, 4/3, 45/32, 3/2, 8/5, 5/3, 9/5, 15/8]
        pure = ratios.map { 12 * log2($0) }
    }

    /// The reference is the lowest other held key on this instrument, at its latched pitch.
    /// No glide or retuning of a held note. A deliberate micro-interval is never forced outside
    /// a quarter semitone of its target. A KBM gap stays silent.
    public func pitch(key: Int, anchor: Double? = nil) -> Double? {
        guard pitches.indices.contains(key), let nominal = pitches[key] else { return nil }
        guard adaptive, let anchor, anchor.isFinite, (-15...140).contains(anchor) else { return nominal }
        let interval = Int((nominal - anchor).rounded())
        let index = (interval % 12 + 12) % 12
        let adjusted = anchor + Double(interval - index) + pure[index]
        return abs(adjusted - nominal) <= 0.25 ? adjusted : nominal
    }
}

extension InstrumentSettings {
    public var canPlayDegrees: Bool {
        device == .synth || (device == .sampler && (slices?.isEmpty ?? true))
    }
}
