import Foundation

/// A read-only view of the same attributable member gestures as the MPE editor.
/// Only the selected gesture is stretched, from its first point to its last.
/// Neither the source take nor the song tempo is changed.
public struct StepMotionExpression: Sendable {
    public struct Choice: Identifiable, Sendable {
        /// Offset of the first matching expression message, unique even for unison notes.
        public let id: Int
        public let channel: Int
        public let pitch: Int
        public let seconds: Double
        public let dimension: MPEPointEdit.Dimension
        fileprivate let points: [MPEPointEdit.Point]
    }

    private let original: Data
    public let choices: [Choice]

    public init(recording: Data) throws {
        let take = try MPEPointEdit(recording)
        var options: [Choice] = []
        for voice in take.voices {
            for dimension in [MPEPointEdit.Dimension.pressure, .slide] {
                var curve: [MPEPointEdit.Point] = []
                for point in voice.points where point.dimension == dimension {
                    // A zero-delta update supersedes its predecessor in MIDI wire order.
                    if curve.last?.seconds == point.seconds { curve.removeLast() }
                    curve.append(point)
                }
                guard let first = curve.first else { continue }
                options.append(Choice(id: first.id, channel: voice.channel, pitch: voice.pitch,
                                      seconds: voice.seconds, dimension: dimension, points: curve))
            }
        }
        original = recording
        choices = options
    }

    /// Keep absolute controller depth. Preserve the time between points, even when the
    /// controller sends a flurry of messages near one end of the gesture.
    public func contour(id: Int, count: Int, verifying current: Data) throws -> [Double] {
        guard (1...64).contains(count), current == original,
              let choice = choices.first(where: { $0.id == id }),
              let first = choice.points.first, let last = choice.points.last else {
            throw MPEPointEdit.SaveError.changed
        }
        let maximum = Double(choice.dimension.maximum)
        guard count > 1, last.seconds > first.seconds else {
            return Array(repeating: Double(first.value) / maximum, count: count)
        }
        var values = [Double]()
        values.reserveCapacity(count)
        var right = 1
        for index in 0..<count {
            let time = first.seconds + (last.seconds - first.seconds) * Double(index) / Double(count - 1)
            while right + 1 < choice.points.count, choice.points[right].seconds < time { right += 1 }
            let a = choice.points[right - 1], b = choice.points[right]
            let mix = min(1, max(0, (time - a.seconds) / (b.seconds - a.seconds)))
            values.append((Double(a.value) + Double(b.value - a.value) * mix) / maximum)
        }
        values[count - 1] = Double(last.value) / maximum
        return values
    }
}
