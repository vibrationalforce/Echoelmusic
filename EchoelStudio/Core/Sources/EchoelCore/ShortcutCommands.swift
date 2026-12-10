import Foundation

/// The song edits Siri, Shortcuts, Spotlight and the Action button may ask for (PRO-W1): the safe
/// subset of the command catalog — nothing that deletes, nothing that reaches a file or the
/// network. Each builds ordinary commands from what a spoken request carries (a tempo, a kind of
/// track, a key), validated like every edit, for the app to perform through the one door as ONE
/// undo step. The app's intents add the transport, scene launch and stem export, which are not
/// song edits. Nothing here knows about App Intents.
public enum ShortcutCommands {
    /// The kinds of track a spoken request can add.
    public enum TrackChoice: String, CaseIterable, Sendable {
        case instrument, drums, audio, video

        /// The name a new track of the kind takes before a number: "Drums 2".
        public var baseName: String {
            switch self {
            case .instrument: "Instrument"
            case .drums: "Drums"
            case .audio: "Audio"
            case .video: "Video"
            }
        }
    }

    public enum Failure: Error, Equatable, Sendable, CustomStringConvertible {
        case invalid(String)
        case noScene(number: Int, count: Int)

        public var description: String {
            switch self {
            case .invalid(let reason): reason
            case let .noScene(number, count):
                count == 0 ? "The song has no scenes." : "There is no scene \(number); the song has \(count)."
            }
        }
    }

    /// The song's tempo, 20–999 BPM.
    public static func setTempo(_ bpm: Double, in project: Project) throws -> [Command] {
        try agent(.setTempo(bpm: bpm), in: project)
    }

    /// A new track of `choice`, named `name` or "<Kind> <n>" — a drum track with its kit and a
    /// one-bar beat at bar 1, as the assistant adds one.
    public static func addTrack(_ choice: TrackChoice, name: String? = nil, in project: Project) throws -> [Command] {
        let given = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = given.isEmpty ? defaultName(for: choice, in: project) : given
        let kind: TrackKind = choice == .video ? .video : choice == .audio ? .audio : .instrument
        guard project.canAddTrack(kind) else {
            throw Failure.invalid("The song holds at most \(Track.limit(for: kind)) tracks of this kind.")
        }
        if choice == .video {
            return [.addTrack(id: TrackID(), name: title, kind: .video, index: nil)]
        }
        return try agent(.addTrack(name: title, kind: choice.rawValue, sound: nil), in: project)
    }

    /// The song's key: a root 0 (C) … 11 (B) and a scale. Nothing to do is an error the request says.
    public static func setKey(root: Int, scale: Scale, in project: Project) throws -> [Command] {
        guard MusicalContext.rootRange.contains(root) else { throw Failure.invalid("A key root is 0 (C) to 11 (B).") }
        guard scale != .chromatic else { return [.setScale(.chromatic)] }
        var commands: [Command] = []
        if project.context.root != root { commands.append(.setKeyRoot(root)) }
        if project.context.scale != scale || project.context.unrecognizedScale != nil { commands.append(.setScale(scale)) }
        guard !commands.isEmpty else { throw Failure.invalid("The song is already in \(project.context.title).") }
        return commands
    }

    /// Mutes `track`, or unmutes it when it is muted. Built by the assistant's own mix action, so a
    /// spoken request and EchoelAI refuse the same things; `muted` is what the track will be.
    public static func toggleMute(_ track: TrackID, in project: Project) throws -> (commands: [Command], muted: Bool) {
        guard let index = project.tracks.firstIndex(where: { $0.id == track }) else {
            throw Failure.invalid("That track is no longer in the open song.")
        }
        let muted = !project.tracks[index].mixer.isMuted
        // By number: the one reference `AgentTools.track` resolves without asking which one.
        let commands = try agent(.mix(track: String(index + 1), volumeDB: nil, pan: nil, mute: muted, solo: nil),
                                 in: project)
        return (commands, muted)
    }

    /// One sentence for Siri to say when a request is not done, never the type's own dump. A
    /// refusal the song gives reads as it does in the studio (`CommandError.sentence`).
    public static func sentence(for error: any Error) -> String {
        switch error {
        case let failure as Failure: failure.description
        case let refused as CommandError: refused.sentence
        case let agent as AgentError: agent.description
        default: "Not done: the song did not take that."
        }
    }

    /// The tracks a spoken or typed request may mean, for Siri to offer: the track with that number
    /// (1-based), else every track whose name contains the words, ignoring case. Any number is safe,
    /// however large or negative; one with no track is matched as text.
    public static func tracks(matching request: String, in project: Project) -> [Track] {
        let wanted = request.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // `number >= 1` before `number - 1`: "-9223372036854775808" would overflow it (as in `AgentTools.track`).
        if let number = Int(wanted), number >= 1, number <= project.tracks.count {
            return [project.tracks[number - 1]]
        }
        guard !wanted.isEmpty else { return project.tracks }
        return project.tracks.filter { $0.name.lowercased().contains(wanted) }
    }

    /// The scene a spoken number names, 1-based in the session's order.
    public static func scene(number: Int, in project: Project) throws -> SceneID {
        guard number >= 1, number <= project.scenes.count else {
            throw Failure.noScene(number: number, count: project.scenes.count)
        }
        return project.scenes[number - 1].id
    }

    /// "<Kind> <n>", the first number no track of the song carries.
    public static func defaultName(for choice: TrackChoice, in project: Project) -> String {
        Names.firstFree(choice.baseName, taken: project.tracks.map(\.name))
    }

    private static func agent(_ action: AgentAction, in project: Project) throws -> [Command] {
        do {
            return try AgentTools.commands(for: action, in: project)
        } catch let error as AgentError {
            throw Failure.invalid(error.description)
        }
    }
}
