import Foundation

/// A single, revocable approval for Voice & Melody. The caller only receives display data,
/// never a second way to apply the underlying song preview. Nothing is persisted here.
@MainActor
public final class VoiceReview {
    public enum Quick {
        case renderLoad
        case review(VoiceReview)
    }

    struct MixerChange {
        let id: TrackID
        let mute: Bool
        let enabled: Bool

        func matches(_ project: Project) -> Bool {
            guard let track = project.track(id) else { return false }
            return (mute ? track.mixer.isMuted : track.mixer.isSoloed) == enabled
        }
    }

    private var edit: CreativeSongTool.Preview?
    private let change: MixerChange?
    let deadline: ContinuousClock.Instant?
    public let detail: String
    public let changesSong: Bool

    public convenience init(_ preview: CreativeSongTool.Preview) {
        self.init(preview, change: nil)
    }

    init(_ preview: CreativeSongTool.Preview, change: MixerChange?) {
        self.edit = preview
        self.change = change
        detail = preview.detail
        changesSong = preview.changesSong
        deadline = change == nil ? nil : ContinuousClock.now.advanced(by: .seconds(60))
    }

    public func cancel() { edit = nil }

    public func apply(to store: ProjectStore) throws {
        try apply(to: store, at: .now)
    }

    func apply(to store: ProjectStore, at now: ContinuousClock.Instant) throws {
        guard let edit else { throw AgentError.invalid("This preview is closed. Review the request again.") }
        cancel() // Consume even a failed attempt. Undo and delayed callbacks cannot replay it.
        if let deadline, now >= deadline {
            throw AgentError.invalid("This mixer preview expired. Preview it again before applying.")
        }
        guard change == nil || changesSong else { throw AgentError.invalid("This setting is already active.") }
        guard !changesSong || store.undoLimit > 0 else {
            throw AgentError.invalid("Undo is unavailable. The song was left unchanged.")
        }
        if let change {
            // Check the precise operation, track identity and value, including any extra
            // commands, before the document or either history stack can change.
            let expected: Command = change.mute ? .setMute(change.id, change.enabled) : .setSolo(change.id, change.enabled)
            guard edit.commands == [expected] else { throw AgentError.invalid("This preview does not match the request.") }
        }
        let before = store.project
        try edit.apply(to: store) // Rechecks the original store, document generation and song.
        if changesSong {
            guard let step = store.undoStack.last, step.before == before,
                  step.after == store.project, store.project != before else {
                throw AgentError.invalid("Could not verify the undo step. Check the song before continuing.")
            }
            if let change, !change.matches(store.project) {
                // Both snapshots prove this is our own step. Never undo someone else's edit.
                store.undo()
                guard store.project == before else {
                    throw AgentError.invalid("Could not restore the mix. Check the song before continuing.")
                }
                throw AgentError.invalid("The result did not match the request. The previous mix was restored.")
            }
        }
    }

    /// Only complete, explicitly numbered commands can request a mixer preview. Unknown
    /// words around a control must never become a different edit in the musical parser.
    /// A nil result leaves ordinary musical cues and their existing planners untouched.
    public static func quick(_ request: String, in store: ProjectStore, hasHum: Bool) throws -> Quick? {
        guard request.utf8.count <= EchoelAIWire.maximumRequestBytes else { throw EchoelAIWire.Failure.requestSize }
        var text = request.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.last == "." { text.removeLast() }
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        switch words.joined(separator: " ") {
        case "renderlast", "render last", "zeige die renderlast", "zeige mir die aktuelle renderlast",
             "wie hoch ist die renderlast?", "wie hoch ist die renderlast",
             "render load", "show render load", "show me the current render load":
            return .renderLoad
        default: break
        }
        let reserved = ["mute", "unmute", "stumm", "solo", "unsolo", "renderlast", "render"]
        guard text.split(whereSeparator: { !$0.isLetter }).contains(where: { reserved.contains(String($0)) })
        else { return nil }
        guard !hasHum else { throw AgentError.invalid("Review or discard the hummed melody first.") }
        let invalid = AgentError.invalid("Use one command, such as “Mute track 2”, “Track 2 solo off” or “Render load”.")
        guard (3...4).contains(words.count) else { throw invalid }
        let number: String
        let mute: Bool
        let enabled: Bool
        if words.count == 3, words[1] == "track", ["mute", "unmute", "solo", "unsolo"].contains(words[0]) {
            number = words[2]
            mute = words[0] == "mute" || words[0] == "unmute"
            enabled = words[0] == "mute" || words[0] == "solo"
        } else {
            number = words[1]
            switch words[0] {
            case "spur":
                switch words.dropFirst(2).joined(separator: " ") {
                case "stumm", "stumm an": (mute, enabled) = (true, true)
                case "stumm aus": (mute, enabled) = (true, false)
                case "solo", "solo an": (mute, enabled) = (false, true)
                case "solo aus": (mute, enabled) = (false, false)
                default: throw invalid
                }
            case "track":
                guard words.count == 4, ["mute", "solo"].contains(words[2]),
                      ["on", "off"].contains(words[3]) else { throw invalid }
                mute = words[2] == "mute"
                enabled = words[3] == "on"
            default: throw invalid
            }
        }
        let reference = VoiceCue.spokenNumbers[number].map(String.init) ?? number
        do {
            try EchoelAIWire.validateTrack(reference, count: store.project.tracks.count, allowsMaster: false)
        } catch {
            throw AgentError.invalid("Choose an existing track by number from 1 to \(EchoelAIWire.maximumTracks).")
        }
        guard let n = Int(reference) else { throw invalid }
        let track = store.project.tracks[n - 1]
        guard track.kind != .video else { throw AgentError.invalid("Choose an audio, instrument or return track.") }
        let action = AgentAction.mix(track: reference, volumeDB: nil, pan: nil,
                                     mute: mute ? enabled : nil, solo: mute ? nil : enabled)
        let commands = try AgentTools.commands(for: action, in: store.project)
        let change = MixerChange(id: track.id, mute: mute, enabled: enabled)
        let title = "Track \(n) · \(mute ? "Mute" : "Solo") \(enabled ? "on" : "off")"
        let detail = title + (change.matches(store.project) ? " · Already set." : " · Review within 60 seconds.")
        let preview = try CreativeSongTool.Preview(commands, title: title, detail: detail, store: store)
        return .review(VoiceReview(preview, change: change))
    }
}
