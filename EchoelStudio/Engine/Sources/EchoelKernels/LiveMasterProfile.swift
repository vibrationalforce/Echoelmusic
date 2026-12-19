import EchoelCore
import Foundation

/// A soundcheck operation. The regular master insert processes the main stereo bus in place.
/// No meter, monitor route, track, recording arm or gain is changed by a background task.
public enum LiveMasterProfile: String, CaseIterable, Sendable {
    case clean = "Clean · −2 dBFS"
    case glue = "Gentle glue · −2 dBFS"
    case truePeak = "True peak · −1 dBTP"

    public var effect: StandardEffect {
        self == .truePeak ? .deepmaster : .deepmasterLive
    }

    /// The live settings avoid extra drive or makeup. At 150 BPM a sixteenth takes 100 ms.
    /// The sidechain filter keeps the kick's sub from dominating the compressor.
    var adjustments: [String: Float] {
        switch self {
        case .clean:
            ["ceiling": -2, "limiterRelease": 0.1]
        case .glue:
            ["ceiling": -2, "limiterRelease": 0.1, "glueThreshold": -14, "glueRatio": 1.5,
             "glueDetectorHighPass": 90, "glueAttack": 0.03, "glueRelease": 0.2,
             "glueKnee": 6, "glueMix": 0.5]
        case .truePeak:
            ["ceiling": -1, "limiterRelease": 0.12, "lookahead": 0.005]
        }
    }

    /// Restore every control (including solo, linked drive and vinyl) from the right kernel's
    /// parameter table. Deepmaster Live omits lookahead and shifts subsequent addresses.
    public var state: Data? {
        let changes = adjustments
        let rows = EffectKernel.parameters(for: effect)
        let values = Dictionary(uniqueKeysWithValues: rows.map { row in
            (row.identifier, changes[row.identifier] ?? row.defaultValue)
        })
        return StandardEffectSettings.state(values, for: effect)
    }

    /// Keep unrelated processing in order. Retain the alternate kernel's settings and ID so
    /// switching latency modes never deletes a user's parameters or creates a second limiter.
    @MainActor
    public func apply(in store: ProjectStore) throws -> InsertID {
        guard let state else {
            throw CommandError.invalidValue(parameter: "profile", reason: "cannot encode the master settings")
        }
        let chain = store.project.masterInserts
        let masters = chain.filter {
            let kind = StandardEffect(component: $0.plugin)
            return kind == .deepmaster || kind == .deepmasterLive
        }
        let matching = masters.filter { StandardEffect(component: $0.plugin) == effect }
        guard matching.count <= 1 else {
            throw CommandError.invalidValue(parameter: "master", reason: "keep one insert of this type before choosing a profile")
        }
        let id = matching.first?.id ?? InsertID()
        var commands: [Command] = []
        for other in masters where other.id != id && !other.isBypassed {
            commands.append(.setMasterInsertBypass(other.id, true))
        }
        if let prior = matching.first {
            if prior.id != chain.last?.id { commands.append(.moveMasterInsert(id, toIndex: chain.count - 1)) }
            if prior.isBypassed { commands.append(.setMasterInsertBypass(id, false)) }
        } else {
            commands.append(.addMasterInsert(id: id, plugin: effect.component, index: nil))
        }
        commands.append(.setMasterInsertState(id, state))
        try store.perform(commands, title: "Live Master · " + rawValue)
        return id
    }
}
