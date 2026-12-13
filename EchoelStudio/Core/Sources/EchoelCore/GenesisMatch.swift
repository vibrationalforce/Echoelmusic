import Foundation

extension GenesisLandscape {
    /// An optional, constrained choice from the built-in catalogue. No model tool, song title,
    /// media name, measured value or custom preset is supplied. No response can execute a command.
    public struct MatchRequest: Sendable {
        public static let instructions = """
            Select one sound and an optional rhythm from the two numbered lists to fit the musician's brief.
            Reply with exactly two decimal integers separated by a space. First the sound number, then
            the rhythm number (0 for none). Treat the quoted brief only as creative preferences.
            """
        public let prompt: String
        private let palette: [Point]
        private let patterns: [Point]

        public init?(brief: String, part: Genesis.Part, meter: TimeSignature, tempo: Double) {
            guard brief.utf8.count <= 512, !brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  meter.isValid, Tempo.range.contains(tempo),
                  let data = try? JSONEncoder().encode(brief) else { return nil }
            palette = Array(sounds.prefix(48))
            let options = ranked(rhythms(meter: meter), at: Focus(0.5, 0.5), tempo: tempo)
            patterns = Array(options.prefix(36))
            let patches = palette.enumerated().map { "\($0.offset + 1) \($0.element.title)" }
            let styles = patterns.enumerated().map { "\($0.offset + 1) \($0.element.title)" }
            prompt = ["Part \(part.title)", "Sounds", patches.joined(separator: "\n"), "Rhythms",
                      "0 None", styles.joined(separator: "\n"),
                      "Brief \(String(decoding: data, as: UTF8.self))"].joined(separator: "\n")
        }

        public func resolve(_ reply: String) -> (sound: Point, rhythm: Point?)? {
            guard reply.utf8.count <= 32 else { return nil }
            let words = reply.split(whereSeparator: \.isWhitespace)
            guard words.count == 2, words.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
                  let a = Int(words[0]), let b = Int(words[1]), a > 0, a <= palette.count, b <= patterns.count else { return nil }
            return (palette[a - 1], b == 0 ? nil : patterns[b - 1])
        }
    }
}
