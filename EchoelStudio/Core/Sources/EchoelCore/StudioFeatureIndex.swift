import Foundation

/// A read-only view of the public matrix. It has no project data, device readings or network access.
public struct StudioFeature: Decodable, Identifiable, Sendable {
    public struct Check: Decodable, Sendable {
        public let label: String
        public let value: String
    }

    public let id: String
    public let group: String
    public let domain: String
    public let title: String
    public let german: String
    public let status: String
    public let note: String?
    public let checks: [Check]

    /// Link to the actual instructions, never to an unimplemented control.
    public var chapter: LearnChapter? {
        guard canTryOnPhone else { return nil }
        let key: String
        switch id {
        case "ST-001", "ST-002", "ST-008", "ST-131", "ST-135": key = "sound"
        case "ST-005", "ST-025", "ST-149": key = "drums"
        case "ST-006", "ST-007", "ST-010", "ST-011", "ST-020", "ST-168": key = "effects"
        case "ST-014": key = "session"
        case "ST-015", "ST-017": key = "firstTrack"
        case "ST-016", "ST-155", "ST-156": key = "comping"
        case "ST-018", "ST-019", "ST-161": key = "sixteenBars"
        case "ST-021", "ST-041", "ST-075", "ST-083", "ST-095", "ST-096", "ST-171", "ST-174": key = "export"
        case "ST-026", "ST-027", "ST-028", "ST-029", "ST-033", "ST-034": key = "body"
        case "ST-057": key = "jam"
        case "ST-040", "ST-116", "ST-177": key = "light"
        case "ST-045", "ST-126", "ST-137", "ST-172": key = "field"
        case "ST-139", "ST-144", "ST-145", "ST-146": key = "keyAndStyle"
        case "ST-141": key = "instrumentBody"
        case "ST-178": key = "siri"
        default: return nil
        }
        return LearnGuide.chapters.first { $0.id == key }
    }
}

public enum StudioFeatureIndex {
    public static let date = snapshot
    public static let entries: [StudioFeature] = (try? JSONDecoder().decode(
        [StudioFeature].self, from: Data(catalog.utf8))) ?? []

    public static let groups: [String] = {
        var seen = Set<String>()
        return entries.map(\.group).filter { seen.insert($0).inserted }
    }()

    private static func folded(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "de_DE"))
    }

    // Only built when Learn needs a search. Never touched by the audio engine.
    private static let searchKeys = entries.map {
        folded([$0.id, $0.title, $0.german, $0.group, $0.domain, $0.status, $0.note ?? ""].joined(separator: " "))
    }

    public static func search(_ query: String) -> [StudioFeature] {
        let words = folded(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return entries }
        return zip(entries, searchKeys).compactMap { item, key in
            words.allSatisfy { key.contains($0) } ? item : nil
        }
    }
}
