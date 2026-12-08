import Foundation

/// Existing, individually attributable MIDI 1.0 performance points, indexed by the encoded take.
/// Member number, note-on event and note-off determine ownership; the piano-roll pitch alone
/// cannot distinguish a unison. Setup points and expression inherited by a different voice are
/// left untouched.
public struct MPEPointEdit: Sendable {
    public enum Dimension: String, CaseIterable, Sendable {
        case bend = "Pitch bend", pressure = "Pressure", slide = "Slide · CC74"
        public var maximum: Int { self == .bend ? 16_383 : 127 }
    }
    public struct Point: Identifiable, Sendable {
        public let id: Int
        public let seconds: Double
        public let dimension: Dimension
        public let value: Int
    }
    public struct Voice: Identifiable, Sendable {
        public let id: Int
        public let channel: Int
        public let pitch: Int
        public let seconds: Double
        public fileprivate(set) var points: [Point]
    }
    public let original: Data
    public let voices: [Voice]
    public let protectedPointCount: Int

    public init(_ data: Data) throws {
        let events = try MPEPerformance.messages(in: data)
        original = data
        // A channel value is latched. It is editable only if changing it cannot carry into
        // another strike before this dimension is set again.
        var inherited = Set<Int>(), futureStrike = Array(repeating: Set<Dimension>(), count: 16)
        for event in events.reversed() {
            let channel = Int(event.status & 15)
            if event.status & 0xf0 == 0x90 && event.second > 0 {
                futureStrike[channel] = Set(Dimension.allCases)
            } else if let kind = Self.dimension(event) {
                if futureStrike[channel].contains(kind) { inherited.insert(event.statusOffset) }
                futureStrike[channel].remove(kind)
            }
        }
        var voices: [Voice] = []
        struct Held { var index: Int; var count: Int }
        var active = Array(repeating: [UInt8: Held](), count: 16)
        var pedals = Array(repeating: Set<UInt8>(), count: 16)
        var rpnMSB = [UInt8](repeating: 127, count: 16), rpnLSB = rpnMSB
        var members = 15, excluded = 0
        var upperZone = false
        for event in events {
            let channel = Int(event.status & 15), kind = event.status & 0xf0
            if kind == 0xb0 {
                switch event.first {
                case 101: rpnMSB[channel] = event.second
                case 100: rpnLSB[channel] = event.second
                case 98, 99: rpnMSB[channel] = 127; rpnLSB[channel] = 127
                case 6 where rpnMSB[channel] == 0 && rpnLSB[channel] == 6:
                    if channel == 0 { members = min(15, Int(event.second)); active = Array(repeating: [:], count: 16) }
                    if channel == 15 { upperZone = event.second != 0; active = Array(repeating: [:], count: 16) }
                case 64, 66, 69:
                    if event.second >= 64 { pedals[channel].insert(event.first) } else { pedals[channel].remove(event.first) }
                case 120, 123:
                    if channel == 0 { active = Array(repeating: [:], count: 16) } else { active[channel] = [:] }
                case 121: pedals[channel].removeAll()
                default: break
                }
            }
            if kind == 0x90, event.second > 0 {
                let index = voices.count
                voices.append(Voice(id: event.statusOffset, channel: channel + 1, pitch: Int(event.first),
                                    seconds: event.seconds, points: []))
                if var old = active[channel][event.first] {
                    old.count += 1
                    old.index = -1
                    active[channel][event.first] = old
                } else { active[channel][event.first] = Held(index: index, count: 1) }
            } else if kind == 0x80 || (kind == 0x90 && event.second == 0) {
                // After duplicate same-member strikes, a note-off has no voice ID. Preserve
                // ambiguity until the final matching release, then start cleanly on the next note.
                if var held = active[channel][event.first] {
                    held.count -= 1
                    active[channel][event.first] = held.count == 0 ? nil : held
                }
            } else if let dimension = Self.dimension(event) {
                guard channel > 0, channel <= members, !upperZone, pedals[0].isEmpty, pedals[channel].isEmpty,
                      active[channel].count == 1, let sounding = active[channel].values.first,
                      sounding.count == 1, sounding.index >= 0,
                      !inherited.contains(event.statusOffset) else { excluded += 1; continue }
                let value = dimension == .bend ? Int(event.first) + Int(event.second) * 128 :
                    (dimension == .pressure ? Int(event.first) : Int(event.second))
                voices[sounding.index].points.append(Point(id: event.statusOffset, seconds: event.seconds, dimension: dimension, value: value))
            }
        }
        self.voices = voices.filter { !$0.points.isEmpty }
        protectedPointCount = excluded
    }

    private static func dimension(_ event: MPEPerformance.Message) -> Dimension? {
        switch event.status & 0xf0 {
        case 0xe0: .bend
        case 0xd0: .pressure
        case 0xb0 where event.first == 74: .slide
        default: nil
        }
    }

    /// Change data bytes only. Exact delta times, message order, member, all resets, EOT and
    /// the unedited note's expression retain their original encoding.
    public func edited(voiceID: Int, pointID: Int, value: Int) throws -> Data {
        guard let point = voices.first(where: { $0.id == voiceID })?.points.first(where: { $0.id == pointID }),
              (0...point.dimension.maximum).contains(value), value != point.value else { throw CocoaError(.fileWriteInvalidFileName) }
        var output = original
        let offset = output.startIndex + pointID
        switch point.dimension {
        case .bend:
            output[offset + 1] = UInt8(value & 127)
            output[offset + 2] = UInt8(value >> 7)
        case .pressure: output[offset + 1] = UInt8(value)
        case .slide: output[offset + 2] = UInt8(value)
        }
        return output
    }

    public static func boundedRead(_ file: URL) throws -> Data {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard file.isFileURL, values.isRegularFile == true, let size = values.fileSize,
              size <= MPEPerformance.maximumBytes else { throw CocoaError(.fileReadCorruptFile) }
        return try Data(contentsOf: file)
    }
}

extension MPEPointEdit {
    public enum SaveError: LocalizedError {
        case changed, occupied
        public var errorDescription: String? {
            switch self {
            case .changed: "The source clip or its MPE recording changed. Reopen the editor."
            case .occupied: "The new clip already has a performance file."
            }
        }
    }

    /// Stage the variation's independent file, then add its unplaced notes/controls in one undo
    /// step. Undo removes its visible clip. Redo can still find the private file. Song sharing
    /// includes sidecars only for clips in the current project.
    @MainActor public func saveVariation(voiceID: Int, pointID: Int, value: Int, track: TrackID, source: Clip,
                                         in package: URL, store: ProjectStore, id: ClipID = ClipID()) throws -> ClipID {
        guard source.audio == nil, let owner = store.project.track(track), owner.kind == .instrument,
              owner.clips.first(where: { $0.id == source.id }) == source,
              let oldFile = MPEPerformance.url(for: source.id, in: package),
              try Self.boundedRead(oldFile) == original else { throw SaveError.changed }
        guard store.project.clip(id) == nil, let newFile = MPEPerformance.url(for: id, in: package) else { throw SaveError.occupied }
        let bytes = try edited(voiceID: voiceID, pointID: pointID, value: value)
        let notes = source.notes.map { note in
            var copy = note
            copy.id = NoteID()
            return copy
        }
        let controls = source.controls.map { ControlChange(kind: $0.kind, start: $0.start, value: $0.value) }
        let name = Names.unique(Names.derived(source.name, suffix: " · MPE edit"), taken: owner.clips.map(\.name))
        var commands: [Command] = [.createClip(track: track, id: id, name: name, length: source.length)]
        if !notes.isEmpty { commands.append(.addNotes(id, notes)) }
        if !controls.isEmpty { commands.append(.setControls(id, controls)) }
        try FileManager.default.createDirectory(at: newFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard !FileManager.default.fileExists(atPath: newFile.path) else { throw SaveError.occupied }
        let temporary = newFile.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try bytes.write(to: temporary, options: .withoutOverwriting)
        // Move a complete file inside the same directory; an existing destination is refused.
        try FileManager.default.moveItem(at: temporary, to: newFile)
        do { try store.perform(commands, title: "Create MPE variation") }
        catch { try? FileManager.default.removeItem(at: newFile); throw error }
        return id
    }
}
