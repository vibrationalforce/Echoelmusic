import Foundation

/// Generates a proposal in an effect's native units. The caller supplies the effect's
/// published rows and state encoder so the document layer needs no DSP or host catalogue.
public enum EffectPresetGenerator {
    public struct Parameter: Sendable {
        public let identifier: String
        public let range: ClosedRange<Float>
        public let stepped: Bool

        /// Set `stepped` for switches and indexed choices.
        public init(_ identifier: String, _ range: ClosedRange<Float>, stepped: Bool = false) {
            self.identifier = identifier
            self.range = range
            self.stepped = stepped
        }
    }

    /// The optional limits narrow each row independently. A one-value range locks that row.
    /// Drawing in identifier order makes a seed independent of the order a caller lists the rows.
    public static func values(for parameters: [Parameter], seed: UInt64,
                              limits: [String: ClosedRange<Float>] = [:]) throws -> [String: Float] {
        let names = Set(parameters.map(\.identifier))
        guard !names.isEmpty, !names.contains(""), names.count == parameters.count,
              limits.keys.allSatisfy(names.contains) else {
            throw CommandError.invalidValue(parameter: "preset", reason: "missing, unknown or duplicate parameter")
        }
        var random = SplitMix64(seed: seed)
        var values: [String: Float] = [:]
        for row in parameters.sorted(by: { $0.identifier < $1.identifier }) {
            let limit = limits[row.identifier] ?? row.range
            let low = Double(max(row.range.lowerBound, limit.lowerBound))
            let high = Double(min(row.range.upperBound, limit.upperBound))
            guard row.range.lowerBound.isFinite, row.range.upperBound.isFinite,
                  limit.lowerBound.isFinite, limit.upperBound.isFinite, low <= high else {
                throw CommandError.invalidValue(parameter: row.identifier, reason: "no finite range in common")
            }
            let unit = Double(random.next() >> 11) / 9_007_199_254_740_992
            if row.stepped {
                let first = low.rounded(.up), last = high.rounded(.down)
                guard first <= last else {
                    throw CommandError.invalidValue(parameter: row.identifier, reason: "no whole step in range")
                }
                values[row.identifier] = Float(min(last, first + (unit * (last - first + 1)).rounded(.down)))
            } else {
                values[row.identifier] = Float(low + unit * (high - low))
            }
        }
        return values
    }

    /// Reads the actual insert and commits its generated state as one undoable edit.
    /// A nil track selects the master. Both providers receive the effect found at that slot.
    @MainActor
    public static func apply(to id: InsertID, track: TrackID?, in store: ProjectStore, seed: UInt64,
                             limits: [String: ClosedRange<Float>] = [:],
                             parameters: (StandardEffect) -> [Parameter],
                             encode: ([String: Float], StandardEffect) -> Data?) throws {
        let insert: Insert
        if let track {
            let (t, i) = try store.project.requireInsert(id, on: track)
            insert = store.project.tracks[t].inserts[i]
        } else {
            let i = try store.project.requireMasterInsert(id)
            insert = store.project.masterInserts[i]
        }
        guard let effect = StandardEffect(component: insert.plugin) else {
            throw CommandError.invalidValue(parameter: "preset", reason: "requires a standard effect")
        }
        let proposal = try values(for: parameters(effect), seed: seed, limits: limits)
        guard let state = encode(proposal, effect) else {
            throw CommandError.invalidValue(parameter: "preset", reason: "cannot encode the effect settings")
        }
        let command = track.map { Command.setInsertState(track: $0, id, state) } ?? .setMasterInsertState(id, state)
        try store.perform([command], title: "Generate Effect Preset")
    }
}
