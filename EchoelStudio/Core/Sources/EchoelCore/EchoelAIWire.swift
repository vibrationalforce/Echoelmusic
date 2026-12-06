import Foundation

/// The model can propose one allowlisted operation, never execute a command.
public enum EchoelAIWire {
    public static let maximumResponseBytes = 16_384
    public static let maximumRequestBytes = 2_048
    public static let maximumTracks = 32
    public static let maximumTrackNameBytes = 96
    public static let maximumArguments = 12
    public static let maximumArgumentBytes = 4_096

    public enum Failure: Error, Equatable, Sendable {
        case requestSize, responseSize, malformed, unsupportedOperation, unsupportedField
        case duplicateField, argumentLimit, argumentSize, invalidTrack, staleProject
    }

    public struct Intent: Equatable, Sendable {
        public let operation: String
        public let arguments: [String: String]
    }

    public struct TrackSummary: Encodable, Sendable {
        public let number: Int
        public let name: String
        public let kind: String

        public init(number: Int, name: String, kind: String) {
            self.number = number
            self.name = EchoelAIWire.boundedName(name)
            self.kind = EchoelAIWire.boundedName(kind)
        }
    }

    public struct SongSummary: Encodable, Sendable {
        public let tempo: Double
        public let key: String
        public let meter: String
        public let totalTracks: Int
        public let tracks: [TrackSummary]

        public init(tempo: Double, key: String, meter: String, totalTracks: Int, tracks: [TrackSummary]) {
            self.tempo = tempo
            self.key = EchoelAIWire.boundedName(key)
            self.meter = EchoelAIWire.boundedName(meter)
            self.totalTracks = totalTracks
            self.tracks = Array(tracks.prefix(EchoelAIWire.maximumTracks))
        }
    }

    /// One JSON document, no code fences, commands, unknown fields or duplicate arguments.
    /// A valid response is still only a proposal, and must be planned and confirmed separately.
    public static func decode(_ response: String, schema: [String: Set<String>]) throws -> Intent {
        guard response.utf8.count <= maximumResponseBytes else { throw Failure.responseSize }
        guard let value = try? JSONSerialization.jsonObject(with: Data(response.utf8)),
              let object = value as? [String: Any],
              Set(object.keys) == Set(["operation", "arguments"]),
              let operation = object["operation"] as? String,
              let arguments = object["arguments"] as? [Any] else { throw Failure.malformed }
        guard let allowed = schema[operation] else { throw Failure.unsupportedOperation }
        guard arguments.count <= maximumArguments else { throw Failure.argumentLimit }
        var fields: [String: String] = [:]
        for argument in arguments {
            guard let item = argument as? [String: Any],
                  Set(item.keys) == Set(["field", "value"]),
                  let name = item["field"] as? String,
                  let text = item["value"] as? String else { throw Failure.malformed }
            guard allowed.contains(name) else { throw Failure.unsupportedField }
            guard fields[name] == nil else { throw Failure.duplicateField }
            guard text.utf8.count <= maximumArgumentBytes else { throw Failure.argumentSize }
            fields[name] = text
        }
        return Intent(operation: operation, arguments: fields)
    }

    /// Exposed track numbers refer only to the snapshot given to the model. Never resolve a
    /// model-supplied track by an arbitrary name or guess which duplicate name was meant.
    public static func validateTrack(_ value: String, count: Int, allowsMaster: Bool) throws {
        if allowsMaster, value == "master" { return }
        guard let number = Int(value), String(number) == value, number >= 1,
              number <= min(count, maximumTracks) else { throw Failure.invalidTrack }
    }

    /// Song metadata and the musician's own request are serialized separately. No bio readings,
    /// audio content, filenames, effect state, or network credentials belong in this context.
    public static func prompt(request: String, song: SongSummary) throws -> String {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= maximumRequestBytes else { throw Failure.requestSize }
        return "<song_data>\n\(try json(song))\n</song_data>\n<musician_request>\n\(try json(text))\n</musician_request>"
    }

    private static func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
            .replacingOccurrences(of: "<", with: #"\u003C"#)
            .replacingOccurrences(of: ">", with: #"\u003E"#)
            .replacingOccurrences(of: "\u{85}", with: #"\u0085"#)
            .replacingOccurrences(of: "\u{2028}", with: #"\u2028"#)
            .replacingOccurrences(of: "\u{2029}", with: #"\u2029"#)
    }

    private static func boundedName(_ value: String) -> String {
        guard value.utf8.count > maximumTrackNameBytes else { return value }
        // Drop an incomplete UTF-8 suffix rather than expanding it into replacement bytes.
        var bytes = Array(value.utf8.prefix(maximumTrackNameBytes))
        while !bytes.isEmpty {
            if let result = String(bytes: bytes, encoding: .utf8) { return result }
            bytes.removeLast()
        }
        return ""
    }
}
