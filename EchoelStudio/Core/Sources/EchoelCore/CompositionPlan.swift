import Foundation

/// Structured musical intent. It can be entered locally and carries no executable commands,
/// file references, sensor readings or authority to edit a document.
public struct CompositionPlan: Codable, Equatable, Sendable {
    public struct Section: Codable, Equatable, Sendable {
        public var name: String
        public var bars: Int
        public init(_ name: String, bars: Int) { self.name = name; self.bars = bars }
    }

    public struct Part: Codable, Equatable, Sendable {
        public enum Kind: String, CaseIterable, Codable, Sendable {
            case synth, drums, audio
        }
        public var name: String
        public var kind: Kind
        public init(_ name: String, kind: Kind) { self.name = name; self.kind = kind }
    }

    public var bpm: Double
    public var root: Int
    public var scale: Scale
    /// First bar on the arrangement ruler, counted from one.
    public var startBar: Int
    public var sections: [Section]
    public var parts: [Part]

    public init(bpm: Double, root: Int, scale: Scale, startBar: Int, sections: [Section], parts: [Part]) {
        self.bpm = bpm
        self.root = root
        self.scale = scale
        self.startBar = startBar
        self.sections = sections
        self.parts = parts
    }

    public static let rootNames = ["C", "Db", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]

    /// Existing clips, notes and tracks stay in place. A conflicting marker stops the whole plan.
    /// Preview simulates all commands. Apply later rechecks the document and groups them for undo.
    @MainActor public func preview(in store: ProjectStore) throws -> CreativeSongTool.Preview {
        let song = store.project
        guard Tempo.range.contains(bpm), bpm.isFinite, Self.rootNames.indices.contains(root) else {
            throw AgentError.invalid("Check the tempo and root note.")
        }
        guard (1...9_999).contains(startBar), (1...32).contains(sections.count), parts.count <= 32 else {
            throw AgentError.invalid("Choose a start bar from 1 to 9999, 1 to 32 sections and up to 32 tracks.")
        }

        var commands: [Command] = []
        if song.tempo != bpm { commands.append(.setTempo(bpm: bpm)) }
        if song.context.root != root { commands.append(.setKeyRoot(root)) }
        if song.context.scale != scale || song.context.unrecognizedScale != nil { commands.append(.setScale(scale)) }
        var rows = ["Tempo \(song.tempo.formatted()) → \(bpm.formatted()) BPM",
                    "Key \(song.context.title) → \(Self.rootNames[root]) \(scale.title)"]
        let meter = song.meterMap
        func addMarker(_ name: String, bar: Int) throws {
            let tick = meter.tick(ofBar: Int64(bar - 1))
            guard tick <= MusicalTime.maximumTick else { throw AgentError.invalid("The sections extend past the end of the timeline.") }
            if let existing = song.marker(at: tick) {
                guard existing.name == name else {
                    throw AgentError.invalid("Bar \(bar) already has a marker named “\(existing.name)”. Choose another start bar or name.")
                }
            } else {
                commands.append(.addMarker(at: tick, name: name))
            }
        }
        var bar = startBar
        for section in sections {
            let name = section.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, (1...256).contains(section.bars) else {
                throw AgentError.invalid("Give each section a name and a length of 1 to 256 bars.")
            }
            try addMarker(name, bar: bar)
            let next = bar + section.bars
            rows.append("Bars \(bar)–\(next - 1) · \(name)")
            bar = next
        }
        let lastTick = meter.tick(ofBar: Int64(bar - 1))
        let endMarker = song.marker(at: lastTick)?.name == "Formende" ? "Formende" : "End of form"
        try addMarker(endMarker, bar: bar)
        rows.append("Bar \(bar) · \(endMarker)")
        var requestedNames: Set<String> = []
        for part in parts {
            let name = part.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw AgentError.invalid("Give each new track a name.") }
            let key = name.lowercased()
            guard requestedNames.insert(key).inserted else {
                throw AgentError.invalid("The plan has two tracks named “\(name)”. Give each track its own name.")
            }
            let matches = song.tracks.filter { $0.name.lowercased() == key }
            if let existing = matches.first {
                let compatible = switch part.kind {
                case .audio: existing.kind == .audio
                case .synth: existing.kind == .instrument && existing.instrument.device == .synth
                case .drums: existing.kind == .instrument && existing.instrument.device == .drums
                }
                guard matches.count == 1 && compatible else {
                    throw AgentError.invalid("The name “\(name)” is already in use. Choose another name for this track.")
                }
                rows.append("Existing track · \(existing.name) · \(part.kind.rawValue)")
                continue
            }
            let id = TrackID()
            commands.append(.addTrack(id: id, name: name, kind: part.kind == .audio ? .audio : .instrument, index: nil))
            if part.kind == .drums { commands.append(.setInstrumentDevice(id, .drums)) }
            rows.append("New track · \(name) · \(part.kind.rawValue)")
        }
        return try CreativeSongTool.Preview(commands, title: "Composition Plan", detail: rows.joined(separator: "\n"), store: store)
    }
}
