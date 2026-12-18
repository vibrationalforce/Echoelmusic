import Foundation

/// A bounded movie excerpt, in presentation time. The sampler's frame zero is the
/// movie's zero, including any silence before the first sound. This is offline
/// storage only. Two 30-second Float channels occupy at most 11,520,000 bytes.
public struct VideoPadPCM: Sendable {
    public enum Channel: String, Sendable { case both, left, right }

    /// The sampler renders point sources. Let a musician recover a split mic or
    /// antiphase take without silently changing the channels of the original.
    public mutating func select(_ channel: Channel) {
        switch channel {
        case .both: return
        case .left: right = left
        case .right: left = right
        }
        hasSound = left.contains { $0 != 0 }
    }

    public var cancelsInMono: Bool {
        guard hasSound else { return false }
        var sidePower = 0.0, sumPower = 0.0
        for i in left.indices {
            let l = Double(left[i]), r = Double(right[i])
            sidePower += l * l + r * r
            sumPower += (l + r) * (l + r)
        }
        return sumPower < sidePower * 0.0001
    }

    public static let rate = MediaFile.videoTimeBase
    public static let maximumFrames = Int(rate * VideoPadPlan.maximumSeconds)
    public private(set) var left: [Float]
    public private(set) var right: [Float]
    public private(set) var hasSound = false
    private var writtenThrough = 0

    public init?(seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return nil }
        let frames = Int((Swift.min(seconds, VideoPadPlan.maximumSeconds) * Self.rate).rounded())
        guard frames > 0, frames <= Self.maximumFrames else { return nil }
        left = [Float](repeating: 0, count: frames)
        right = [Float](repeating: 0, count: frames)
    }

    /// The reader returns interleaved stereo in presentation order. Keep the
    /// first copy of any overlap, clip preroll and tail, leave timestamp gaps
    /// zeroed, and reject malformed input before it can enter the sampler.
    public mutating func append(_ samples: [Float], at start: Int) -> Bool {
        guard !samples.isEmpty, samples.count.isMultiple(of: 2) else { return false }
        let frames = samples.count / 2
        guard start > -frames, start < left.count else { return true }
        let first = Swift.max(writtenThrough, start)
        let end = Swift.min(start + frames, left.count)
        guard first < end else { return true }
        for destination in first..<end {
            let index = 2 * (destination - start)
            let l = samples[index], r = samples[index + 1]
            guard l.isFinite, r.isFinite else { return false }
            left[destination] = l
            right[destination] = r
            if l != 0 || r != 0 { hasSound = true }
        }
        writtenThrough = end
        return true
    }
}
