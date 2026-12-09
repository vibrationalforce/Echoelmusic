import Foundation

/// The four phone gestures captured by one explicit recording, all on the same song clock.
/// A missing reading stays a gap in that channel. The four edits land in one undo step.
public struct PhoneMotionRecording {
    private var channels = PhoneMotion.sources.compactMap { BodyTakeRecorder(source: $0) }

    public init() {}

    public mutating func record(at position: Double, reading: (ModulationSource) -> Double?) {
        for index in channels.indices {
            let value = reading(channels[index].source)
            channels[index].record(value, atPosition: position)
        }
    }

    public mutating func jump(from end: Double, to start: Double) {
        for index in channels.indices { channels[index].wrap(from: end, to: start) }
    }

    /// Replaces just the recorded parts of each earlier take. Reports when a channel hit its
    /// point limit so that a partial performance does not look like a complete one.
    @MainActor
    public func commit(to store: ProjectStore) throws -> (channels: Int, reachedLimit: Bool) {
        var edits: [Command] = []
        var reachedLimit = false
        for channel in channels {
            let landing = channel.landing(over: store.project.bodyTake(of: channel.source))
            if case .nothingMeasured = landing.outcome { continue }
            if case .stopped = landing.outcome { reachedLimit = true }
            if let take = landing.take { edits.append(.setBodyTake(take)) }
        }
        try store.perform(edits, title: "Record Phone Motion")
        return (edits.count, reachedLimit)
    }
}
