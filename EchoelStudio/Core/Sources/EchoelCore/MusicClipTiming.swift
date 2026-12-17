/// Read-back on the approved clip's clock. A correct container duration alone
/// cannot prove the exported samples cover the edit. Keep no decoded frames.
public struct MusicClipTiming: Sendable {
    public static let maximumSeconds = 120.0
    private let seconds: Double
    private let fps: Double
    private var pictures = 0

    public init?(seconds: Double, framesPerSecond: Int) {
        guard seconds.isFinite, seconds > 0, seconds <= Self.maximumSeconds,
              (1...120).contains(framesPerSecond) else { return nil }
        self.seconds = seconds
        self.fps = Double(framesPerSecond)
    }

    /// The edit can end within the last video frame. Allow rounding on a
    /// movie timebase of 600 ticks per second.
    public func matchesDuration(_ actual: Double) -> Bool {
        actual.isFinite && actual > 0 && abs(actual - seconds) <= 1 / fps + 1 / 600.0
    }

    public mutating func acceptPicture(at time: Double) -> Bool {
        guard time.isFinite, time >= 0, time < seconds + 1 / 600.0,
              abs(time - Double(pictures) / fps) <= 1 / 600.0 else { return false }
        pictures += 1
        return true
    }

    public var pictureComplete: Bool {
        pictures > 0 && Double(pictures) >= (seconds * fps).rounded(.down)
    }

    public struct Sound: Sendable {
        private let rate: Double
        private let expected: Double
        private var nextSample: Double?

        /// The AAC track's presentation interval must start at zero and end
        /// within one packet. Priming is allowed only on the decoder side.
        public init?(clip: MusicClipTiming, sampleRate: Double, start: Double, end: Double) {
            guard (8_000...96_000).contains(sampleRate),
                  abs(start) <= 1 / 600.0, end > start,
                  abs(end - clip.seconds) * sampleRate <= 1_025 else { return nil }
            rate = sampleRate
            expected = clip.seconds * rate
        }

        public mutating func acceptPCM(at time: Double, frames: Int) -> Bool {
            let start = time * rate
            guard frames > 0, start.isFinite else { return false }
            if let nextSample {
                guard abs(start - nextSample) < 1 else { return false }
            } else {
                // A decoder may expose the AAC encoder's 2112 leading samples.
                guard start >= -2_113, start <= 1 else { return false }
            }
            // Advance by the actual count. Resetting to each buffer’s timestamp
            // would accumulate rounding drift and conceal gaps.
            let end = (nextSample ?? start) + Double(frames)
            guard end <= expected + 1_025 else { return false }
            nextSample = end
            return true
        }

        public var complete: Bool {
            guard let nextSample else { return false }
            return nextSample > 0 && abs(nextSample - expected) <= 1_025
        }
    }
}
