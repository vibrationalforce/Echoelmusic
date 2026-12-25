import Foundation

/// A measurement, never a release approval. No URL, raw HTML, cookies, keys,
/// media URIs, device names, model identifiers or song data in the receipt.
public struct StudioReadReport: Encodable, Sendable {
    public struct Row: Encodable, Sendable {
        public let channel: Int
        public let captured: Date
        public let elapsedMS: Int?
        public let latencyMS: Int
        public let outcome: String
        public let sequence: Int?
        public let targetSeconds: Int?
        public let variants: Int?
        public let page: Extract?
    }

    /// The optional separate export contains public metadata and price hints.
    public struct Extract: Encodable, Sendable {
        public let title: String
        public let summary: String
        public let issues: [String]
        public let prices: [String]
        public let licenses: [String]
        public let links: Int
    }

    public let kind = "echoel.studio.read.v1"
    public let device: String
    public let system: String
    public let build: String
    public let preset: String
    public let rounds: [[Row]]

    public init?(samples: [[StudioProbe]], device: String, system: String, build: String, includeExtracts: Bool) {
        guard (1...2).contains(samples.count), let first = samples.first, (1...3).contains(first.count),
              Set(first.map(\.source)).count == first.count,
              samples.allSatisfy({ $0.map(\.source) == first.map(\.source) }) else { return nil }
        if samples.count == 2 {
            for (a, b) in zip(first, samples[1]) {
                guard let interval = b.interval(since: a), interval > 0 else { return nil }
            }
        }
        self.device = device
        self.system = system
        self.build = build
        preset = first.map { $0.source.url.absoluteString } == StudioReadSource.testLists ? "ireplay-ladder" : "manual"
        rounds = samples.enumerated().map { round, observations in
            observations.enumerated().map { index, sample in
                let base = round == 0 ? nil : first[index]
                let extracted = sample.page.map {
                    Extract(title: $0.title, summary: $0.summary, issues: $0.issues,
                            prices: $0.prices, licenses: $0.licenses, links: $0.links.count)
                }
                return Row(channel: index + 1, captured: sample.captured,
                           elapsedMS: sample.interval(since: base).map { Int($0 * 1000) },
                           latencyMS: sample.latencyMS,
                           outcome: sample.problem?.rawValue ?? sample.state(since: base)?.rawValue ?? "page",
                           sequence: sample.playlist?.lastSequence,
                           targetSeconds: sample.playlist?.targetDuration,
                           variants: sample.playlist?.variantCount, page: includeExtracts ? extracted : nil)
            }
        }
    }

    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}

public extension StudioProbe {
    /// Compare only equal stated periods and unambiguous currencies. A price
    /// range is not evidence that the underlying offers have the same terms.
    static func comparisons(_ channels: [StudioProbe]) -> [String] {
        var groups = [String: [StudioReadSource: [Decimal]]]()
        for channel in channels {
            for hint in channel.page?.prices ?? [] {
                let parts = hint.split(separator: " ")
                guard parts.count == 4, ["EUR", "USD", "GBP", "CHF"].contains(String(parts[0])),
                      parts[2] == "/", ["Jahr", "Monat", "einmalig"].contains(String(parts[3])),
                      let amount = Decimal(string: String(parts[1]), locale: Locale(identifier: "en_US_POSIX"))
                else { continue }
                let key = "\(parts[0]) / \(parts[3])"
                groups[key, default: [:]][channel.source, default: []].append(amount)
            }
        }
        return groups.keys.sorted().compactMap { key in
            guard let records = groups[key], records.count > 1 else { return nil }
            let values = records.values.flatMap { $0 }
            guard let low = values.min(), let high = values.max() else { return nil }
            return "\(key) · \(low) – \(high) · Δ \(high - low)"
        }
    }
}
