import Foundation

/// The musician chooses the operation and supplies its arguments. The same checked planners are
/// used by Studio's other command surfaces. A preview has no side effects and expires on edits.
public enum CreativeSongTool: String, CaseIterable, Sendable {
    case tempo = "Tempo setzen", addTrack = "Spur hinzufügen", renameTrack = "Spur umbenennen"
    case removeTrack = "Spur entfernen", sound = "Synthklang wählen", percussion = "Drum-Pattern setzen"
    case notes = "Noten schreiben", mix = "Spur mischen", addEffect = "Effekt hinzufügen", removeEffect = "Effekt entfernen"
    case repeatClip = "Clip wiederholen", automate = "Automation zeichnen", key = "Tonart setzen"
    case parameter = "Parameter setzen", rhythm = "Euklidischen Rhythmus setzen", chords = "Passende Akkorde anzeigen"

    public enum Field: String, Hashable, Sendable {
        case bpm = "BPM", track = "Spur", name = "Name", kind = "Spurtyp", sound = "Klang"
        case drum = "Trommel", pattern = "Schritte", bar = "Starttakt", bars = "Takte", notes = "Ton, Schlag und Dauer"
        case replace = "Vorhandene Noten ersetzen", volume = "Pegel in dB", pan = "Panorama", mute = "Stumm", solo = "Solo"
        case effect = "Effekt", times = "Wiederholungen", parameter = "Parameter", endBar = "Zieltakt"
        case from = "Startwert", to = "Zielwert", curve = "Krümmung", root = "Grundton", scale = "Skala"
        case value = "Wert", hits = "Schläge", steps = "Anzahl Schritte", rotation = "Versatz"
    }

    public var fields: [Field] {
        switch self {
        case .tempo: [.bpm]
        case .addTrack: [.name, .kind, .sound]
        case .renameTrack: [.track, .name]
        case .removeTrack: [.track]
        case .sound: [.track, .sound]
        case .percussion: [.track, .drum, .pattern, .bar, .bars]
        case .notes: [.track, .notes, .bar, .bars, .replace]
        case .mix: [.track, .volume, .pan, .mute, .solo]
        case .addEffect, .removeEffect: [.track, .effect]
        case .repeatClip: [.track, .bar, .times]
        case .automate: [.track, .parameter, .bar, .endBar, .from, .to, .curve]
        case .key: [.root, .scale]
        case .parameter: [.track, .parameter, .value]
        case .rhythm: [.track, .drum, .hits, .steps, .rotation, .bar, .bars]
        case .chords: [.track, .bar]
        }
    }

    public struct Preview {
        public let detail: String
        public let changesSong: Bool
        private let commands: [Command]
        private let title: String
        private let generation: Int
        private let original: Project

        @MainActor fileprivate init(_ plan: [Command], title: String, detail: String, store: ProjectStore) throws {
            var candidate = store.project
            for command in plan { try command.apply(to: &candidate) }
            self.detail = detail
            self.title = title
            self.commands = plan
            original = store.project
            generation = store.documentGeneration
            changesSong = candidate != original
        }

        @MainActor public func apply(to store: ProjectStore) throws {
            guard generation == store.documentGeneration, original == store.project else {
                throw AgentError.invalid("Der Song wurde geändert. Erstelle einen neuen Vorschlag.")
            }
            guard changesSong else { return }
            try store.perform(commands, title: title)
        }
    }

    @MainActor public func preview(_ entries: [Field: String], in store: ProjectStore) throws -> Preview {
        func text(_ key: Field) -> String { (entries[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func integer(_ key: Field) throws -> Int {
            guard let number = Int(text(key)), (-1_000_000...1_000_000).contains(number) else {
                throw AgentError.invalid("Ungültige ganze Zahl für „" + key.rawValue + "“.")
            }
            return number
        }
        func number(_ key: Field) throws -> Double {
            guard let n = Double(text(key).replacingOccurrences(of: ",", with: ".")), n.isFinite else {
                throw AgentError.invalid("Ungültige Zahl für „" + key.rawValue + "“.")
            }
            return n
        }
        func flag(_ field: Field) throws -> Bool? {
            switch text(field) {
            case "": return nil
            case "on": return true
            case "off": return false
            default: throw AgentError.invalid("Ungültige Auswahl für „" + field.rawValue + "“.")
            }
        }
        let track = text(.track)
        let action: AgentAction
        switch self {
        case .tempo: action = try .setTempo(bpm: number(.bpm))
        case .addTrack: action = .addTrack(name: text(.name), kind: text(.kind), sound: text(.sound).isEmpty ? nil : text(.sound))
        case .renameTrack: action = .renameTrack(track: track, name: text(.name))
        case .removeTrack: action = .removeTrack(track: track)
        case .sound: action = .setSound(track: track, sound: text(.sound))
        case .percussion: action = try .drumPattern(track: track, drum: text(.drum), steps: text(.pattern), bar: integer(.bar), bars: integer(.bars))
        case .notes: action = try .writeNotes(track: track, notes: text(.notes), bar: integer(.bar), bars: integer(.bars), replace: flag(.replace) ?? false)
        case .mix:
            action = try .mix(track: track, volumeDB: text(.volume).isEmpty ? nil : number(.volume),
                              pan: text(.pan).isEmpty ? nil : number(.pan), mute: flag(.mute), solo: flag(.solo))
        case .addEffect: action = .addEffect(track: track, effect: text(.effect))
        case .removeEffect: action = .removeEffect(track: track, effect: text(.effect))
        case .repeatClip: action = try .repeatClip(track: track, bar: integer(.bar), times: integer(.times))
        case .automate: action = try .automate(track: track, parameter: text(.parameter), fromBar: integer(.bar),
                                             toBar: integer(.endBar), from: number(.from), to: number(.to), curve: number(.curve))
        case .key: action = .setKey(root: text(.root), scale: text(.scale))
        case .parameter: action = try .setParameter(track: track, parameter: text(.parameter), value: number(.value))
        case .rhythm: action = try .euclideanRhythm(track: track, drum: text(.drum), hits: integer(.hits), steps: integer(.steps),
                                                  rotation: integer(.rotation), bar: integer(.bar), bars: integer(.bars))
        case .chords:
            let result = try AgentTools.chordSuggestions(track: track, bar: integer(.bar), in: store.project)
            return try Preview([], title: rawValue, detail: result, store: store)
        }
        let plan = try AgentTools.plan(for: action, in: store.project)
        let arguments = fields.compactMap { key -> String? in
            let value = text(key)
            guard !value.isEmpty else { return nil }
            let label = key == .track ? (store.project.tracks.enumerated().first { String($0.offset + 1) == value }?.element.name ?? value) : value
            return key.rawValue + " " + label
        }.joined(separator: " · ")
        let detail = [rawValue, arguments, plan.remark].compactMap { $0 }.joined(separator: "\n")
        return try Preview(plan.commands, title: rawValue, detail: detail, store: store)
    }
}
