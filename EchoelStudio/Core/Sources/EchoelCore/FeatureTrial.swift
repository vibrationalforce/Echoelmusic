import Foundation

/// A musician's observations, separate from the published evidence and the song.
/// The app stores a single build. Old observations never carry over to a new binary.
public struct FeatureTrial: Sendable {
    public enum Result: String, Codable, CaseIterable, Sendable {
        case untested = "Unchecked"
        case works = "Worked for me"
        case failed = "Issue found"
        case blocked = "Could not test"
    }

    private struct Record: Codable {
        let version: String
        let build: String
        var results: [String: Result]
    }

    public let version: String
    public let build: String
    private var results: [String: Result] = [:]
    private static let ids = Set(StudioFeatureIndex.entries.filter(\.canTryOnPhone).map(\.id))

    public init(version: String, build: String, saved: Data = Data()) {
        self.version = version
        self.build = build
        guard canSave, saved.count <= 32_768,
              let record = try? JSONDecoder().decode(Record.self, from: saved),
              record.version == version, record.build == build else { return }
        results = record.results.filter { Self.ids.contains($0.key) && $0.value != .untested }
    }

    public var canSave: Bool {
        [version, build].allSatisfy { field in
            !field.isEmpty && field.utf8.count <= 32 &&
                field.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { part in
                    !part.isEmpty && part.utf8.allSatisfy { (48...57).contains($0) }
                }
        }
    }

    public func result(for id: String) -> Result { results[id] ?? .untested }

    public mutating func record(_ result: Result, for id: String) {
        guard canSave, Self.ids.contains(id) else { return }
        results[id] = result == .untested ? nil : result
    }

    public func saved() -> Data? {
        guard canSave else { return nil }
        return try? JSONEncoder().encode(Record(version: version, build: build, results: results))
    }

    public var summary: String {
        let worked = results.values.filter { $0 == .works }.count
        let issues = results.values.filter { $0 == .failed }.count
        let blocked = results.values.filter { $0 == .blocked }.count
        return "\(worked) worked · \(issues) issues · \(blocked) blocked · \(Self.ids.count - results.count) unchecked"
    }

    /// The report includes only the build, public feature IDs and musician-selected results.
    public var report: String? {
        guard canSave, !results.isEmpty else { return nil }
        let lines = results.keys.sorted().map { "\($0) · \(result(for: $0).rawValue)" }
        return (["Echoelmusic \(version) (\(build)) · Personal checks", summary] + lines).joined(separator: "\n")
    }
}

public extension StudioFeature {
    /// Scope of *personal* checks. Desktop-only work, infrastructure and proposals
    /// stay searchable but cannot receive a phone result. Retain all public IDs.
    var canTryOnPhone: Bool {
        guard status != "Proposed or on hold" else { return false }
        switch id {
        case "ST-042", "ST-060", "ST-062", "ST-077", "ST-098", "ST-099", "ST-100",
             "ST-101", "ST-102", "ST-105", "ST-119", "ST-120", "ST-147", "ST-188",
             "ST-189", "ST-193", "ST-194", "ST-195", "ST-196": return false
        default: return true
        }
    }

    var rehearsal: String? {
        switch id {
        case "ST-014": return "Use two scenes with the same clip. Remove one slot with VoiceOver. Confirm the other still plays, then undo."
        case "ST-015": return "Try a short USB take first. Stop Live Set, wait for file closure, then play each saved channel back separately."
        case "ST-019": return "In Arrange, loop bars 5 to 8. Count four full bars. Move the end by one bar and undo. Reopen the song."
        case "ST-023": return "Open a copy. Move a clip, undo, redo, save, close and reopen. Check both the clip and its audio."
        case "ST-061", "ST-114", "ST-151": return "Use a single external clock. Send Start, Stop and Continue. Check the playhead and listen for doubled beats."
        case "ST-103", "ST-104": return "Pair a Watch. Send Play once, then Stop once. Compare both displays with the actual transport after each tap."
        case "ST-131": return "Compare a sustained A4 in the hosted instrument with its standalone sound at the same tuning. Stop and start again."
        case "ST-141": return "In Flow, lose the pulse signal and restore it. Check that the tempo waits for five seconds of stable input before following again."
        case "ST-164": return "Audition two different files, cancel, then reopen the sampler. Check for stray playback and an unchanged original sample."
        case "ST-183": return "At 120 BPM with note values on, set Delay to a quarter note. Swipe up and down with VoiceOver. Check each adjacent value and undo."
        default: return nil
        }
    }
}
