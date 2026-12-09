/// Selects distinct proposals in deterministic seed order. Called from the control/UI path,
/// never the audio render thread. A finite search may return fewer than eight choices.
enum BoundedVariations {
    struct Choice<Value> {
        let seed: UInt64
        let value: Value
    }

    static let maximumChoices = 8
    static let maximumAttempts = 32

    static func collect<Value>(startingAt seed: UInt64, count: Int = maximumChoices,
                               attempts: Int = maximumAttempts,
                               propose: (UInt64) -> Value?,
                               equivalent: (Value, Value) -> Bool) -> [Choice<Value>] {
        let capacity = min(max(count, 0), maximumChoices)
        let limit = min(max(attempts, 0), maximumAttempts)
        guard capacity > 0, limit > 0 else { return [] }
        var choices: [Choice<Value>] = []
        choices.reserveCapacity(capacity)
        for offset in 0..<limit {
            let candidateSeed = seed &+ UInt64(offset)
            guard let value = propose(candidateSeed),
                  !choices.contains(where: { equivalent($0.value, value) }) else { continue }
            choices.append(Choice(seed: candidateSeed, value: value))
            if choices.count == capacity { break }
        }
        return choices
    }
}
