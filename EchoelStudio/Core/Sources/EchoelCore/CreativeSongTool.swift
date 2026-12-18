import Foundation

/// The musician chooses the operation and supplies its arguments. The same checked planners are
/// used by Studio's other command surfaces. A preview has no side effects and expires on edits.
public enum CreativeSongTool: String, CaseIterable, Sendable {
    case tempo = "Set Tempo", addTrack = "Add Track", renameTrack = "Rename Track"
    case removeTrack = "Remove Track", sound = "Choose Synth Sound", percussion = "Set Drum Pattern"
    case notes = "Write Notes", mix = "Mix Track", addEffect = "Add Effect", removeEffect = "Remove Effect"
    case repeatClip = "Repeat Clip", automate = "Draw Automation", key = "Set Key"
    case parameter = "Set Parameter", rhythm = "Set Euclidean Rhythm", chords = "Suggest Chords"
    /// Only typed by the musician. Deliberately absent from the model's wire schema.
    case tuning = "Tune by Request"

    public enum Field: String, Hashable, Sendable {
        case bpm = "BPM", track = "Track", name = "Name", kind = "Track type", sound = "Sound"
        case drum = "Drum", pattern = "Step pattern", bar = "Start bar", bars = "Bars", notes = "Pitch, beat and length"
        case replace = "Replace existing notes", volume = "Level in dB", pan = "Pan", mute = "Mute", solo = "Solo"
        case effect = "Effect", times = "Repeats", parameter = "Parameter", endBar = "End bar"
        case from = "Start value", to = "End value", curve = "Curve", root = "Root", scale = "Scale"
        case value = "Value", hits = "Hits", steps = "Steps", rotation = "Rotation"
        case tuningRequest = "Tuning request"
    }

    /// The form and language view must warn about the same removals and replacements.
    public func requiresConfirmation(for preview: Preview, entries: [Field: String]) -> Bool {
        preview.removesNotes || self == .removeTrack || self == .removeEffect
            || self == .percussion || self == .automate
            || (self == .notes && entries[.replace]?.trimmingCharacters(in: .whitespacesAndNewlines) == "on")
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
        case .tuning: [.tuningRequest]
        }
    }

    public struct Preview {
        public let detail: String
        public let changesSong: Bool
        /// True when applying this checked plan removes existing notes.
        var removesNotes: Bool {
            commands.contains { command in
                guard case let .removeNotes(_, notes) = command else { return false }
                return !notes.isEmpty
            }
        }

        let commands: [Command]
        private let title: String
        private weak var source: ProjectStore?
        private let generation: Int
        private let original: Project

        @MainActor init(_ plan: [Command], title: String, detail: String, store: ProjectStore) throws {
            var candidate = store.project
            for command in plan { try command.apply(to: &candidate) }
            self.detail = detail
            self.title = title
            self.commands = plan
            source = store
            original = store.project
            generation = store.documentGeneration
            changesSong = candidate != original
        }

        @MainActor public func apply(to store: ProjectStore) throws {
            guard source === store, generation == store.documentGeneration, original == store.project else {
                throw AgentError.invalid("The song changed. Create a new preview.")
            }
            guard changesSong else { return }
            try store.perform(commands, title: title)
        }
    }

    @MainActor public func preview(_ entries: [Field: String], in store: ProjectStore) throws -> Preview {
        func text(_ key: Field) -> String { (entries[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func integer(_ key: Field) throws -> Int {
            guard let number = Int(text(key)), (-1_000_000...1_000_000).contains(number) else {
                throw AgentError.invalid("Enter a whole number for “" + key.rawValue + "”.")
            }
            return number
        }
        func number(_ key: Field) throws -> Double {
            guard let n = Double(text(key).replacingOccurrences(of: ",", with: ".")), n.isFinite else {
                throw AgentError.invalid("Enter a number for “" + key.rawValue + "”.")
            }
            return n
        }
        func flag(_ field: Field) throws -> Bool? {
            switch text(field) {
            case "": return nil
            case "on": return true
            case "off": return false
            default: throw AgentError.invalid("Choose a valid setting for “" + field.rawValue + "”.")
            }
        }
        let track = text(.track)
        let action: AgentAction
        switch self {
        case .tuning:
            guard let result = try EchoelAIRequest.localTuning(text(.tuningRequest), in: store) else {
                throw AgentError.invalid(EchoelAIRequest.tuningExamples)
            }
            return result.preview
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
        var editDetail: [String] = []
        var editedClips = Set<ClipID>()
        for command in plan.commands {
            switch command {
            case let .removeNotes(clip, notes):
                editedClips.insert(clip)
                editDetail.append("Notes removed · " + String(notes.count))
            case let .addNotes(clip, notes):
                editedClips.insert(clip)
                editDetail.append("Notes added · " + String(notes.count))
            case let .removeTrack(id):
                if let target = store.project.tracks.first(where: { $0.id == id }) {
                    editDetail.append("Remove the entire track, including its clips (\(target.clips.count)) and regions (\(target.regions.count)).")
                }
            default: break
            }
        }
        for track in store.project.tracks where !editedClips.isEmpty {
            for clip in track.clips where editedClips.contains(clip.id) {
                let placements = track.placements.filter { $0.clip == clip.id }.count
                let slots = track.slots.filter { $0.clip == clip.id }.count
                if placements + slots > 1 {
                    editDetail.append("Changing “\(clip.name)” affects all its uses. Arrangement placements · \(placements). Scene slots · \(slots).")
                }
            }
        }
        let detail = ([rawValue, arguments] + editDetail + [plan.remark].compactMap { $0 }).joined(separator: "\n")
        return try Preview(plan.commands, title: rawValue, detail: detail, store: store)
    }
}

extension CreativeSongTool {
    /// An explicitly requested source clip for trying phrase continuation in an empty arrangement.
    /// The new track is isolated from existing clips and uses exactly the first bar of the song.
    @MainActor public static func examplePhrase(in store: ProjectStore) throws -> Preview {
        let song = store.project
        let track = TrackID(), clip = ClipID()
        let name = song.uniqueTrackName("Example Phrase")
        let length = song.meterMap.tick(ofBar: 1)
        let pitches = [48, 55, 60, 55, 48, 55, 58, 55]
        let step = length / Tick(pitches.count)
        let notes = pitches.enumerated().map { index, pitch in
            Note(pitch: pitch, velocity: 72, start: Tick(index) * step, length: step * 3 / 4)
        }
        let commands: [Command] = [
            .addTrack(id: track, name: name, kind: .instrument, index: nil),
            .setVolume(.track(track), db: -10),
            .createClip(track: track, id: clip, name: name, length: length),
            .addNotes(clip, notes),
            .placeClip(track: track, id: PlacementID(), clip: clip, start: 0)
        ]
        return try Preview(commands, title: "Example Phrase", detail: "New synth track “\(name)” · bar 1 · 8 notes", store: store)
    }
}
