import Foundation

/// A bounded snapshot of a playlist. Never stores or follows URIs from its body.
/// Only complete segments count. LL-HLS parts alone cannot prove progression.
public struct StudioHLS: Sendable {
    public enum State: String, Sendable {
        case initial, progressing, waiting, stalled, ended, reset, master
    }

    private enum Invalid: Error { case playlist }
    private enum Pending { case variant, segment }

    public let lastSequence: Int?
    public let targetDuration: Int?
    public let variantCount: Int
    private let firstSequence: Int
    private let ended: Bool

    private nonisolated init(first: Int, last: Int?, target: Int?, variants: Int, ended: Bool) {
        firstSequence = first
        lastSequence = last
        targetDuration = target
        variantCount = variants
        self.ended = ended
    }

    /// Compare only snapshots of the same source. Pass monotonic seconds since
    /// the first unchanged observation when sampling more than twice.
    public nonisolated func state(since previous: StudioHLS?, elapsed: TimeInterval) -> State {
        if variantCount > 0 { return .master }
        if ended { return .ended }
        guard let old = previous, !old.ended,
              let last = lastSequence, let prior = old.lastSequence,
              let target = targetDuration, let priorTarget = old.targetDuration else {
            return .initial
        }
        if firstSequence < old.firstSequence || last < prior { return .reset }
        if last > prior { return .progressing }
        let threshold = TimeInterval(max(target, priorTarget)) * 2
        return elapsed.isFinite && elapsed >= threshold ? .stalled : .waiting
    }

    public nonisolated static func parse(_ text: String) throws -> StudioHLS {
        guard text.utf8.count <= 256 * 1024, text.hasPrefix("#EXTM3U"),
              text.unicodeScalars.allSatisfy({ scalar in
                  let n = scalar.value
                  return n == 10 || n == 13 || (n >= 32 && !(127...159).contains(n) && n != 0xfeff)
              }) else {
            throw Invalid.playlist
        }
        let lines = text.split { $0 == "\n" || $0 == "\r\n" }
        guard lines.first == "#EXTM3U" else { throw Invalid.playlist }
        var hasVersion = false
        var longest = 0.0
        var sequence: Int?
        var target: Int?
        var segments = 0
        var variants = 0
        var ended = false
        var pending: Pending?
        var masterOnly = false

        for line in lines.dropFirst() {
            guard line.utf8.count <= 16_384, !line.utf8.contains(13) else { throw Invalid.playlist }
            if !line.hasPrefix("#") {
                guard let role = pending, !line.utf8.contains(32) else { throw Invalid.playlist }
                switch role {
                case .segment: segments += 1
                case .variant: variants += 1
                }
                pending = nil
                continue
            }
            let tokens = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            let value: Substring = tokens.count == 2 ? tokens[1] : ""
            switch tokens[0] {
            case "#EXT-X-VERSION":
                guard !hasVersion, let version = integer(value), version > 0 else { throw Invalid.playlist }
                hasVersion = true
            case "#EXT-X-TARGETDURATION":
                guard target == nil, let duration = integer(value), duration > 0 else {
                    throw Invalid.playlist
                }
                target = duration
            case "#EXT-X-MEDIA-SEQUENCE":
                guard sequence == nil, segments == 0, pending == nil,
                      let number = integer(value) else { throw Invalid.playlist }
                sequence = number
            case "#EXTINF":
                guard pending == nil, let comma = value.firstIndex(of: ","),
                      let seconds = segmentDuration(value[..<comma]) else { throw Invalid.playlist }
                longest = max(longest, seconds)
                pending = .segment
            case "#EXT-X-STREAM-INF":
                guard pending == nil, !ended, hasBandwidth(value) else { throw Invalid.playlist }
                pending = .variant
            case "#EXT-X-ENDLIST":
                // RFC 8216 §4.3.3.4 allows this marker anywhere in a media playlist.
                guard tokens.count == 1, !ended else { throw Invalid.playlist }
                ended = true
            case "#EXT-X-MEDIA", "#EXT-X-I-FRAME-STREAM-INF", "#EXT-X-SESSION-DATA", "#EXT-X-SESSION-KEY":
                masterOnly = true
            case "#EXTM3U", "#EXT-X-SKIP", "#EXT-X-GAP":
                // We cannot reconstruct delta windows or infer delivery from a gap.
                throw Invalid.playlist
            default:
                // Unknown extensions remain inert. A malformed sequence header
                // must never silently fall back to the default sequence of zero.
                if line.hasPrefix("#EXTM3U") || line.hasPrefix("#EXT-X-VERSION") ||
                    line.hasPrefix("#EXT-X-GAP") ||
                    line.hasPrefix("#EXT-X-SKIP") || line.hasPrefix("#EXT-X-MEDIA-SEQUENCE") || line.hasPrefix("#EXT-X-ENDLIST") ||
                    line.hasPrefix("#EXT-X-TARGETDURATION") { throw Invalid.playlist }
            }
        }
        guard pending == nil else { throw Invalid.playlist }
        if variants > 0 {
            guard segments == 0, target == nil, sequence == nil, !ended else { throw Invalid.playlist }
            return StudioHLS(first: 0, last: nil, target: nil, variants: variants, ended: false)
        }
        guard !masterOnly, segments > 0, let duration = target,
              longest.rounded() <= Double(duration) else { throw Invalid.playlist }
        let first = sequence ?? 0
        let (last, overflow) = first.addingReportingOverflow(segments - 1)
        guard !overflow else { throw Invalid.playlist }
        return StudioHLS(first: first, last: last, target: duration, variants: 0, ended: ended)
    }

    private nonisolated static func digits(_ value: Substring) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
    }

    private nonisolated static func integer(_ value: Substring) -> Int? {
        guard value.utf8.count <= 20, digits(value) else { return nil }
        return Int(value)
    }

    private nonisolated static func segmentDuration(_ value: Substring) -> Double? {
        guard value.utf8.count <= 32, let duration = Double(value), duration.isFinite, duration > 0,
              value.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).allSatisfy(digits) else {
            return nil
        }
        return duration
    }

    /// Avoid interpreting commas and apparent keys inside quoted CODECS or NAME values.
    private nonisolated static func hasBandwidth(_ attributes: Substring) -> Bool {
        var quoted = false
        var found = false
        let fields = attributes.split(omittingEmptySubsequences: false) { character in
            if character == "\"" { quoted.toggle() }
            return character == "," && !quoted
        }
        guard !quoted else { return false }
        let prefix = "BANDWIDTH="
        for field in fields where field.hasPrefix(prefix) {
            guard !found, let rate = integer(field.dropFirst(prefix.count)), rate > 0 else {
                return false
            }
            found = true
        }
        return found
    }
}
