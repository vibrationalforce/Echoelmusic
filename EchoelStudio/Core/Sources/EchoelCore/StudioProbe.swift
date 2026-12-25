import Foundation

/// A manually entered read destination. Never initialized from the publisher,
/// project state, a redirect or a link in downloaded content.
public struct StudioReadSource: Hashable, Sendable {
    public let url: URL

    public init?(_ value: String) {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.utf8.count <= 2048, raw.hasPrefix("https://"),
              raw.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        let parts = raw.dropFirst(8).split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard let authority = parts.first, authority.utf8.count <= 253 else { return nil }
        let host = authority.lowercased()
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let tld = labels.last, tld.count >= 2,
              tld.utf8.allSatisfy({ (97...122).contains($0) }),
              !["internal", "local", "onion", "arpa", "lan", "localdomain", "localhost",
                "home", "invalid", "test", "example", "corp"].contains(String(tld)) else { return nil }
        for label in labels {
            guard (1...63).contains(label.utf8.count), !label.hasPrefix("-"), !label.hasSuffix("-"),
                  !label.hasPrefix("xn--"),
                  label.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 })
            else { return nil }
        }
        let path = parts.count == 2 ? String(parts[1]) : ""
        guard !path.hasPrefix("/"), !path.contains("//"),
              path.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                  || (48...57).contains($0) || [45, 46, 47, 95, 126].contains($0) }),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              let result = URL(string: "https://" + host + "/" + path), result.host == host else { return nil }
        url = result
    }

    /// Keep a rejected paste visible and invalid. Never send its prefix or
    /// turn an overlong channel into an optional empty slot.
    public static let tooLong = "Adresse zu lang · Feld leeren oder ersetzen"

    public static func draft(_ text: String) -> String {
        text.utf8.count > 2048 ? tooLong : text
    }

    public static func slots(_ fields: [String]) -> [Int] {
        fields.indices.filter { !fields[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    // The HD shortcut is a single-variant master. Use the actual 1080p media playlist.
    public static let testLists = [
        "https://ireplay.tv/test/rate_5_28.m3u8",
        "https://ireplay.tv/test/rate_0_28.m3u8",
        "https://ireplay.tv/test/iframe_5_28.m3u8"
    ]

    public static func batch(_ fields: [String]) -> [Self]? {
        let entries = slots(fields).map { fields[$0] }
        guard (1...3).contains(entries.count) else { return nil }
        let sources = entries.compactMap { Self($0) }
        return sources.count == entries.count && Set(sources).count == entries.count ? sources : nil
    }
}

/// One bounded, ephemeral observation. The network provider is injected by
/// the iOS app. No publisher, cookies, external scripts or audio objects here.
public struct StudioProbe: Sendable {
    public enum Problem: String, Error, Sendable {
        case network, http, tooLarge, format
    }

    public struct Reply: Sendable {
        public let mime: String
        public let data: Data

        public init(mime: String, data: Data) {
            self.mime = mime.lowercased()
            self.data = data
        }
    }

    public static let limit = 256 * 1024
    public let source: StudioReadSource
    public let playlist: StudioHLS?
    public let page: StudioWebPage?
    public let problem: Problem?
    public let captured: Date
    public let latencyMS: Int
    private let tick: ContinuousClock.Instant

    private init(source: StudioReadSource, start: ContinuousClock.Instant,
                 playlist: StudioHLS? = nil, page: StudioWebPage? = nil, problem: Problem? = nil) {
        self.source = source
        self.playlist = playlist
        self.page = page
        self.problem = problem
        tick = .now
        captured = Date()
        latencyMS = Int(Self.seconds(start.duration(to: tick)) * 1000)
    }

    private static func seconds(_ delta: Duration) -> Double {
        let parts = delta.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    public func interval(since first: Self?) -> Double? {
        guard let first, first.source == source, first.tick <= tick else { return nil }
        return Self.seconds(first.tick.duration(to: tick))
    }

    public func state(since first: Self?) -> StudioHLS.State? {
        let elapsed = interval(since: first)
        return playlist?.state(since: elapsed == nil ? nil : first?.playlist, elapsed: elapsed ?? 0)
    }

    /// A successful request alone says nothing about media progression.
    /// Include channels that stopped returning a playlist in the second round.
    public static func summary(_ samples: [[Self]]) -> String {
        guard (1...2).contains(samples.count), let first = samples.first, !first.isEmpty,
              let last = samples.last, first.map(\.source) == last.map(\.source) else {
            return "Kein vollständiger Vergleich."
        }
        let errors = samples.joined().filter { $0.problem != nil }.count
        let pairs = zip(first, last).filter { $0.0.playlist != nil || $0.1.playlist != nil }
        var result = samples.count == 1 ? "Eine Messung" : "Zwei Messungen"
        if !pairs.isEmpty {
            if samples.count == 1 {
                result += " · HLS ohne Vergleich"
            } else {
                let progress = pairs.filter { $0.1.state(since: $0.0) == .progressing }.count
                result += " · HLS-Fortschritt bei \(progress) von \(pairs.count)"
            }
        }
        return result + " · \(errors) Abruffehler"
    }

    public func containsLink(to target: Self, expecting phrase: String) -> Bool {
        let word = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard source != target.source, !word.isEmpty, word.count <= 96,
              let page, let other = target.page,
              page.links.contains(where: { StudioReadSource($0) == target.source }) else { return false }
        return [other.title, other.summary, other.text].contains { $0.localizedCaseInsensitiveContains(word) }
    }

    private static func parse(_ reply: Reply, for source: StudioReadSource, start: ContinuousClock.Instant) throws -> Self {
        guard reply.data.count <= limit else { throw Problem.tooLarge }
        guard let text = String(data: reply.data, encoding: .utf8), !text.contains("\u{0}") else {
            throw Problem.format
        }
        let separators = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
            .union(CharacterSet(charactersIn: "\u{FEFF}"))
        guard text.rangeOfCharacter(from: separators.inverted) != nil else { throw Problem.format }
        // Never render key addresses or media URIs from a damaged manifest
        // served with a generic content type and without a filename suffix.
        let looksLikeHLS = text.utf8.contains(35) && text.range(
            of: #"(?im)^[\p{Z}\t\x00-\x09\x0B\x0C\x0E-\x1F\x7F-\x9F\uFEFF]*+#(?:EXTM3U|EXT-X-|EXTINF:)"#,
            options: .regularExpression) != nil
        if reply.mime.contains("mpegurl") || source.url.pathExtension.lowercased() == "m3u8"
            || looksLikeHLS {
            guard !reply.data.starts(with: [0xef, 0xbb, 0xbf]),
                  let playlist = try? StudioHLS.parse(text) else { throw Problem.format }
            return Self(source: source, start: start, playlist: playlist)
        }
        guard ["text/plain", "text/markdown", "text/x-markdown", "text/html", "application/xhtml+xml", "application/json"].contains(reply.mime)
                || (reply.mime.hasPrefix("application/") && reply.mime.hasSuffix("+json")),
              let page = try? StudioWebPage.read(text, mime: reply.mime, source: source.url) else {
            throw Problem.format
        }
        return Self(source: source, start: start, page: page)
    }

    public typealias Fetch = @Sendable (StudioReadSource) async throws -> Reply

    public static func read(_ sources: [StudioReadSource], fetch: @escaping Fetch) async throws -> [Self] {
        try Task.checkCancellation()
        guard (1...3).contains(sources.count), Set(sources).count == sources.count else { throw Problem.format }
        return try await withThrowingTaskGroup(of: (Int, Self).self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask(priority: .utility) {
                    try Task.checkCancellation()
                    let start = ContinuousClock.now
                    do {
                        let reply = try await fetch(source)
                        try Task.checkCancellation()
                        return (index, try Self.parse(reply, for: source, start: start))
                    } catch {
                        try Task.checkCancellation()
                        if error is CancellationError { throw CancellationError() }
                        return (index, Self(source: source, start: start, problem: error as? Problem ?? .network))
                    }
                }
            }
            var ordered = [(Int, Self)]()
            for try await item in group { ordered.append(item) }
            try Task.checkCancellation()
            return ordered.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
    }
}
