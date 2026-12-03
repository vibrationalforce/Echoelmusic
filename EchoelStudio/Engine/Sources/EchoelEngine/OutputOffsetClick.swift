import EchoelCore
import EchoelDSP
import Foundation

/// The click track the headphone calibration plays (the founder's answer for week 50): a run of
/// clicks at a steady, slow tempo, played through `PreviewPlayer` so the song is never touched.
/// The musician taps along once on the device's speaker and once on the headphones; each tap's
/// position in beats goes to `OutputOffset.lag`.
///
/// The track opens with one silent beat, so the preview's fade-in never softens the first click,
/// and every beat is a whole number of frames at the engine's rate, so click `k` starts exactly
/// at `firstClickFrame + k * framesPerBeat`. A value type with the arithmetic only; the buffer is
/// made on the main thread.
public struct OutputOffsetClick: Equatable, Sendable {
    /// The tempi offered. Slow enough that an unreported lag of almost half a second still falls
    /// before the next click (`OutputOffset.anticipation`), fast enough to tap steadily.
    public static let tempoRange: ClosedRange<Double> = 60...100
    public static let standardTempo: Double = 80
    /// Clicks in one run: room for `OutputOffset.minimumTaps` and for the first few, which most
    /// musicians spend finding the beat.
    public static let standardClicks = 24
    /// The most clicks one run may hold (about a minute at the slowest tempo).
    public static let maximumClicks = 64
    /// The highest engine rate a track is made for; anything above is no audio rate.
    public static let maximumSampleRate: Double = 768_000

    public let sampleRate: Double
    public let framesPerBeat: Int
    public let clicks: Int

    /// Nil for a tempo that is no positive number, a rate that is none or above
    /// `maximumSampleRate`, or a count outside 1…`maximumClicks`.
    /// The tempo is held within `tempoRange`.
    public init?(bpm: Double = standardTempo, sampleRate: Double, clicks: Int = standardClicks) {
        guard bpm.isFinite, bpm > 0, sampleRate.isFinite, sampleRate > 0, sampleRate <= Self.maximumSampleRate,
              (1...Self.maximumClicks).contains(clicks) else { return nil }
        let tempo = Swift.min(Swift.max(bpm, Self.tempoRange.lowerBound), Self.tempoRange.upperBound)
        let frames = Int((60 / tempo * sampleRate).rounded())
        guard frames > 0 else { return nil }
        self.sampleRate = sampleRate
        framesPerBeat = frames
        self.clicks = clicks
    }

    /// The beat's length in seconds, exactly as the track plays it.
    public var secondsPerBeat: Double { Double(framesPerBeat) / sampleRate }

    /// Where click 0 starts in the track: after one silent beat.
    public var firstClickFrame: Int { framesPerBeat }

    /// The track's length in frames: the silent beat, then one beat per click.
    public var frameCount: Int { framesPerBeat * (clicks + 1) }

    /// The track as samples, mono, at `level` (a gain; not a number or below zero is silence,
    /// above one is one). Every fourth click is accented, so the musician can count.
    public func samples(level: Float) -> [Float] {
        var out = [Float](repeating: 0, count: frameCount)
        var click = Metronome(sampleRate: Float(sampleRate))
        click.level = level.isNaN ? 0 : Swift.min(Swift.max(level, 0), 1)
        var right = [Float](repeating: 0, count: frameCount)
        out.withUnsafeMutableBufferPointer { left in
            right.withUnsafeMutableBufferPointer { other in
                guard let l = left.baseAddress, let r = other.baseAddress else { return }
                for k in 0..<clicks {
                    let start = firstClickFrame + k * framesPerBeat
                    click.trigger(accent: k % 4 == 0)
                    click.render(left: l, right: r, range: start..<(start + framesPerBeat))
                }
            }
        }
        return out
    }

    /// The track as a buffer for `PreviewPlayer`, at the rate it was made for.
    public func buffer(level: Float) -> SampleBuffer? {
        SampleBuffer(samples: samples(level: level), sampleRate: sampleRate)
    }

    /// A tap's position in beats of the clicks as heard: zero is click 0, one click 1. All times
    /// in seconds on one clock. `startSeconds` is when the track's first frame was rendered
    /// (`PreviewPlayer.start(of:)`: the host time plus the frame at the output rate), and
    /// `outputLatency` what the device reports for the output; what it does not report is what
    /// the taps measure. Not a number when an input is none.
    public func beatPosition(tapSeconds: Double, startSeconds: Double, outputLatency: Double) -> Double {
        let heardFirst = startSeconds + Double(firstClickFrame) / sampleRate + outputLatency
        return (tapSeconds - heardFirst) / secondsPerBeat
    }

    /// The lag of one tap-along (`OutputOffset.lag`): `taps` in seconds on the clock of
    /// `startSeconds`. A tap in the silent beat, more than `OutputOffset.anticipation` before the
    /// first click, or after the last click's beat is left out: it belongs to no click.
    public func lag(taps: [Double], startSeconds: Double, outputLatency: Double) -> Double? {
        let early = -OutputOffset.anticipation / secondsPerBeat
        let positions = taps.map { beatPosition(tapSeconds: $0, startSeconds: startSeconds, outputLatency: outputLatency) }
            .filter { $0.isFinite && $0 >= early && $0 < Double(clicks) }
        return OutputOffset.lag(beatPositions: positions, secondsPerBeat: secondsPerBeat)
    }
}
