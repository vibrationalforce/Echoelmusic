import Observation

/// An optional manual mode for a Studio synth track. Construct this on the editor's
/// main actor. It owns no audio, sensors or model and never writes a proposal automatically.
@MainActor
@Observable
public final class CreativeFilterMode {
    public enum Direction: Sendable { case darker, brighter }

    public enum Problem: Error, Equatable { case noSynth, atLimit, noProposal, outdated }

    public struct Proposal: Equatable, Sendable {
        public let fromHz: Double
        public let toHz: Double
        fileprivate let documentGeneration: Int
    }

    private let store: ProjectStore
    private let trackID: TrackID
    private var pending: Proposal?

    public var proposal: Proposal? {
        guard let pending, isCurrent(pending) else { return nil }
        return pending
    }

    private func isCurrent(_ proposal: Proposal) -> Bool {
        store.documentGeneration == proposal.documentGeneration && cutoff == proposal.fromHz
    }

    public init(store: ProjectStore, track: TrackID) {
        self.store = store
        trackID = track
    }

    private var synth: Track? {
        store.project.tracks.first { $0.id == trackID && $0.kind == .instrument && $0.instrument.device == .synth }
    }

    public var trackName: String? { synth?.name }
    public var cutoff: Double? { synth?.instrument.value(.cutoff) }

    /// One octave at a time, bounded by the actual parameter range.
    public func propose(_ direction: Direction) throws {
        pending = nil
        guard let from = cutoff else { throw Problem.noSynth }
        let range = SynthParameter.cutoff.range
        let target = direction == .brighter ? from * 2 : from / 2
        let to = min(range.upperBound, max(range.lowerBound, target))
        guard range.contains(from), from != to else { throw Problem.atLimit }
        pending = Proposal(fromHz: from, toHz: to, documentGeneration: store.documentGeneration)
    }

    public func discard() { pending = nil }

    /// Reject a changed cutoff, deleted target, changed device or reopened song.
    /// The stable TrackID also survives renames and reordering.
    public func apply() throws {
        guard let proposal = pending else { throw Problem.noProposal }
        pending = nil
        guard isCurrent(proposal) else { throw Problem.outdated }
        // The UI's target is a known ID. A track name or ordinal could address a different track.
        let command = Command.setInstrumentParameter(trackID, key: SynthParameter.cutoff.key.rawValue, value: proposal.toHz)
        try store.perform(command)
    }
}

extension CreativeFilterMode {
    /// Explicit, additive example. It changes no existing track, routing, tempo or playback state.
    /// The four notes, clip, arrangement placement and session slot share a single undo step.
    public static func addExample(to store: ProjectStore) throws -> TrackID {
        let track = TrackID(), clip = ClipID()
        let beat = MusicalTime.ticksPerQuarter
        let pitches = [48, 55, 60, 55]
        let notes = pitches.enumerated().map { index, pitch in
            Note(pitch: pitch, velocity: 72, start: Tick(index) * beat, length: beat * 3 / 4)
        }
        var commands: [Command] = [
            .addTrack(id: track, name: "Handfilter", kind: .instrument, index: nil),
            .setVolume(.track(track), db: -10),
            .setInstrumentParameter(track, key: SynthParameter.cutoff.key.rawValue, value: 500),
            .createClip(track: track, id: clip, name: "Filterphrase", length: 4 * beat),
            .addNotes(clip, notes),
            .placeClip(track: track, id: PlacementID(), clip: clip, start: 0)
        ]
        let scene = store.project.scenes.first?.id ?? SceneID()
        if store.project.scenes.isEmpty { commands.append(.addScene(id: scene, name: "Handfilter", index: nil)) }
        commands.append(.setSlot(track: track, scene: scene, clip: clip))
        try store.perform(commands, title: "Handfilter-Beispiel")
        return track
    }
}
