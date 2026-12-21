import Foundation

/// A Freesound MP3 preview indexed by Openverse. Metadata is a lead to check
/// at the source, not a rights clearance. Only validated records can be created.
public struct OpenverseRecording: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let creator: String
    public let sourceURL: URL
    public let downloadURL: URL
    /// Openverse returns milliseconds. The decoder independently enforces the limit.
    public let durationMS: Int?
    private static let deed = "https://creativecommons.org/publicdomain/zero/1.0/"

    public var attribution: String {
        "\(title) — \(creator) · Freesound MP3 preview \(sourceURL.absoluteString) · CC0 1.0 \(Self.deed) · Openverse \(id)"
    }

    public static let searchLimit = 512 * 1024
    public static let previewLimit = 2 * 1024 * 1024

    /// A single, manually submitted search. Never send the project or a prompt as context.
    public static func searchURL(for query: String) -> URL? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...160).contains(term.utf8.count),
              term.rangeOfCharacter(from: .controlCharacters) == nil,
              var components = URLComponents(string: "https://api.openverse.org/v1/audio/") else { return nil }
        components.queryItems = [
            URLQueryItem(name: "q", value: term),
            URLQueryItem(name: "source", value: "freesound"),
            URLQueryItem(name: "license", value: "cc0"),
            URLQueryItem(name: "mature", value: "false"),
            URLQueryItem(name: "page_size", value: "20")
        ]
        // A literal plus in a sound name must survive form decoding on the server.
        let encoded = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        components.percentEncodedQuery = encoded
        return components.url
    }

    public static func results(from data: Data) throws -> [Self] {
        guard data.count <= searchLimit else { throw Failure.response }
        guard let page = try? JSONDecoder().decode(Page.self, from: data) else { throw Failure.response }
        var seen = Set<String>()
        var items: [Self] = []
        for element in page.results.prefix(20) {
            if let row = element.row, let item = Self(row), seen.insert(item.id).inserted {
                items.append(item)
            }
        }
        return items
    }

    public enum Failure: String, LocalizedError {
        case query = "Enter a short sound search without line breaks (up to 160 UTF-8 bytes)."
        case throttled = "The search limit has been reached. Try later or choose a local sound."
        case response = "The service did not return a usable response. Try a different sound or use a local file."
        case tooLarge = "The result exceeded the transfer limit. Choose a shorter sound."
        public var errorDescription: String? { rawValue }
    }

    private struct Page: Decodable { let results: [Element] }
    private struct Element: Decodable {
        let row: Row?
        init(from decoder: Decoder) throws { row = try? Row(from: decoder) }
    }
    private struct Row: Decodable {
        let id: UUID
        let title, creator, source, license, license_version, license_url: String
        let foreign_landing_url, url: String
        let mature: Bool
        let duration: Int?
    }

    private init?(_ row: Row) {
        // Skip known overlong results before contacting the preview host. Older
        // exported result sets may omit this field or report null.
        if let duration = row.duration, !(1...8_000).contains(duration) { return nil }
        guard row.source == "freesound", !row.mature,
              row.license == "cc0", row.license_version == "1.0", row.license_url == Self.deed,
              let name = Self.label(row.title), let author = Self.label(row.creator),
              row.foreign_landing_url.utf8.count <= 512, row.url.utf8.count <= 256,
              row.foreign_landing_url.range(
                of: #"\Ahttps://freesound\.org/people/[A-Za-z0-9._-]+/sounds/[0-9]+/?\z"#,
                options: .regularExpression) != nil,
              row.url.range(
                of: #"\Ahttps://cdn\.freesound\.org/previews/[0-9]+/[0-9]+_[0-9]+-(hq|lq)\.mp3\z"#,
                options: .regularExpression) != nil,
              let page = URL(string: row.foreign_landing_url), let media = URL(string: row.url),
              page.pathComponents.count >= 5,
              page.pathComponents[2] != ".", page.pathComponents[2] != "..",
              media.lastPathComponent.hasPrefix(page.lastPathComponent + "_") else { return nil }
        id = row.id.uuidString.lowercased()
        title = name
        creator = author
        sourceURL = page
        downloadURL = media
        durationMS = row.duration
    }

    private static func label(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...512).contains(trimmed.utf8.count),
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil,
              trimmed.rangeOfCharacter(from: .newlines) == nil else { return nil }
        return trimmed
    }
}
