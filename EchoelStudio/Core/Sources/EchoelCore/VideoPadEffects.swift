import Foundation

/// Recipes only. Every stage becomes a normal, independently editable Studio insert.
/// The playhead tempo and tuning are sampled once. No new state travels in the document.
public enum VideoPadEffects: String, CaseIterable, Sendable {
    case dub = "Dub Drift"
    case glass = "Tuned Glass"
    case mist = "Octave Mist"
    case relay = "Broken Relay"

    public struct Stage: Sendable, Identifiable {
        public let id = InsertID()
        public let effect: StandardEffect
        /// Native units at full macro depth. The macro only touches Mix.
        public let settings: [String: Float]

        public func mix(at depth: Double) -> Float {
            guard depth.isFinite else { return 0 }
            return Float(min(1, max(0, depth))) * (settings["mix"] ?? 0)
        }

        fileprivate init(_ effect: StandardEffect, _ settings: [String: Float]) {
            self.effect = effect
            self.settings = settings
        }
    }

    public static let initialDepth = 0.6

    public func stages(in song: Project, at tick: Tick) throws -> [Stage] {
        guard (0...MusicalTime.maximumTick).contains(tick), Tempo.range.contains(song.tempo),
              song.context.isValid else {
            throw CommandError.invalidValue(parameter: "Video pad effects", reason: "Check the tempo and tuning.")
        }
        let bpm = song.tempoMap.bpm(at: tick)
        guard Tempo.range.contains(bpm) else {
            throw CommandError.invalidValue(parameter: "Video pad effects", reason: "Check the playhead tempo.")
        }
        let quarter = Float(60 / bpm)
        switch self {
        case .dub:
            // Below 22.5 BPM use the next octave of the rhythm for the two-second delay line.
            let delay = quarter * 0.75
            return [
                Stage(.delay, ["time": delay > 2 ? delay / 2 : delay, "feedback": 0.37, "damping": 3_400,
                               "pingPong": 1, "mix": 0.32]),
                Stage(.reverb, ["size": 0.63, "decay": 1.65, "damping": 4_250, "predelay": 0.021, "mix": 0.14])
            ]
        case .glass:
            let grid = FieldGrid(context: song.context, device: .sampler)
            let root = Float(grid.hertz(ofPitch: 48 + song.context.root))
            return [
                Stage(.ringModulator, ["frequency": root, "mix": 0.23]),
                Stage(.chorus, ["rate": 0.22, "depth": 0.32, "mix": 0.21])
            ]
        case .mist:
            return [
                Stage(.granular, ["size": min(0.18, max(0.04, quarter / 4)), "pitch": 12,
                                  "density": 0.42, "position": quarter / 2, "spray": 0.034, "spread": 0.74, "mix": 0.27]),
                Stage(.reverb, ["size": 0.84, "decay": 3.4, "damping": 5_800, "predelay": 0.039, "mix": 0.19])
            ]
        case .relay:
            return [
                Stage(.phaser, ["rate": 1 / (4 * quarter), "feedback": 0.17, "depth": 0.59, "mix": 0.26]),
                Stage(.delay, ["time": quarter / 3, "feedback": 0.21, "damping": 5_600, "pingPong": 1, "mix": 0.24])
            ]
        }
    }

    /// Check the exact source at activation. Prepare both binary states before publishing
    /// either insert and append even if an earlier insert uses the same component.
    @MainActor @discardableResult
    public func append(to track: TrackID, sample: MediaID, at tick: Tick, in store: ProjectStore,
                       encode: ([String: Float], StandardEffect) -> Data?) throws -> [Stage] {
        let song = store.project
        guard let current = song.track(track), current.instrument.sample == sample,
              VideoPadPlan.source(for: current, in: song) != nil else {
            throw CommandError.invalidValue(parameter: "Video pad effects", reason: "Choose the video sampler again.")
        }
        let rack = try stages(in: song, at: tick)
        guard current.inserts.count + rack.count <= Insert.maximumPerTrack else {
            throw CommandError.invalidValue(parameter: "Video pad effects", reason: "Free two insert slots first.")
        }
        var commands: [Command] = []
        for stage in rack {
            var values = stage.settings
            values["mix"] = stage.mix(at: Self.initialDepth)
            guard let state = encode(values, stage.effect), !state.isEmpty else {
                throw CommandError.invalidValue(parameter: "Video pad effects", reason: "Could not prepare the settings.")
            }
            commands.append(.addInsert(track: track, id: stage.id, plugin: stage.effect.component, index: nil))
            commands.append(.setInsertState(track: track, stage.id, state))
        }
        try store.perform(commands, title: "Add " + rawValue)
        return rack
    }
}
