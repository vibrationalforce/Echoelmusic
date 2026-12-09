extension IdeaEngine.Request {
    /// A variation changes the seed, never the musical frame or selected kick clip.
    public func withSeed(_ seed: UInt64) -> Self {
        var request = self
        request.seed = seed
        return request
    }
}

extension IdeaEngine {
    public struct Variation: Equatable, Sendable {
        public let seed: UInt64
        public let proposal: Proposal
    }

    /// Compare at most eight distinct editable proposals. The current idea comes first;
    /// invalid requests return immediately, preserving their existing explanatory remark.
    /// Nothing is written and no second generator, random source or persistence is introduced.
    public static func variations(_ request: Request) -> [Variation] {
        let first = propose(request)
        guard !first.isEmpty else { return [] }
        return BoundedVariations.collect(startingAt: request.seed, propose: { seed in
            let candidate = seed == request.seed ? first : propose(request.withSeed(seed))
            return candidate.isEmpty ? nil : candidate
        }, equivalent: { left, right in
            left.length == right.length && left.notes == right.notes
        }).map { Variation(seed: $0.seed, proposal: $0.value) }
    }
}
