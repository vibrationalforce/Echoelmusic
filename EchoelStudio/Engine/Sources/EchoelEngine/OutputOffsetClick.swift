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
    private let secondFramesPerBeat: Int?
    public static let calibrationClicks = 32
    private static let lagWindow: ClosedRange<Double> = -0.25...2.25
    private static let phaseAgreement = 0.06

    /// Nil for a tempo that is no positive number, a rate that is none or above
    /// `maximumSampleRate`, or a count outside 1…`maximumClicks`.
    /// The tempo is held within `tempoRange`.
    public init?(bpm: Double = standardTempo, sampleRate: Double, clicks: Int = standardClicks,
                 distinguishCycles: Bool = false) {
        guard bpm.isFinite, bpm > 0, sampleRate.isFinite, sampleRate > 0, sampleRate <= Self.maximumSampleRate,
              (1...Self.maximumClicks).contains(clicks) else { return nil }
        // These two periods share no cycle ambiguity within the supported lag window.
        // At noninteger sample rates we use the exact quantized frame durations in the fit.
        guard !distinguishCycles || (8_000...192_000).contains(sampleRate) && clicks == Self.calibrationClicks
        else { return nil }
        let tempo = distinguishCycles ? Self.standardTempo
            : Swift.min(Swift.max(bpm, Self.tempoRange.lowerBound), Self.tempoRange.upperBound)
        let frames = Int((60 / tempo * sampleRate).rounded())
        guard frames > 0 else { return nil }
        self.sampleRate = sampleRate
        framesPerBeat = frames
        self.clicks = clicks
        secondFramesPerBeat = distinguishCycles ? Int(sampleRate.rounded()) : nil
    }

    /// The beat's length in seconds, exactly as the track plays it.
    public var secondsPerBeat: Double { Double(framesPerBeat) / sampleRate }

    /// Where click 0 starts in the track: after one silent beat.
    public var firstClickFrame: Int { framesPerBeat }

    private var firstGroupCount: Int { secondFramesPerBeat == nil ? clicks : clicks / 2 }
    private var secondStartFrame: Int { firstClickFrame + (firstGroupCount + 1) * framesPerBeat }

    /// The two-tempo calibration has two steady tempos separated by a pause and a silent tail.
    public var frameCount: Int {
        guard let secondFramesPerBeat else { return framesPerBeat * (clicks + 1) }
        return secondStartFrame + (clicks - firstGroupCount + 2) * secondFramesPerBeat
    }

    private func startFrame(_ index: Int) -> Int {
        if let secondFramesPerBeat, index >= firstGroupCount {
            return secondStartFrame + (index - firstGroupCount) * secondFramesPerBeat
        }
        return firstClickFrame + index * framesPerBeat
    }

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
                    let start = startFrame(k)
                    let interval = k < firstGroupCount ? framesPerBeat : secondFramesPerBeat ?? framesPerBeat
                    click.trigger(accent: k % 4 == 0)
                    click.render(left: l, right: r, range: start..<(start + interval))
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
        if let secondFramesPerBeat {
            return absoluteLag(taps: taps, origin: startSeconds + outputLatency, secondPeriod: secondFramesPerBeat)
        }
        let early = -OutputOffset.anticipation / secondsPerBeat
        let positions = taps.map { beatPosition(tapSeconds: $0, startSeconds: startSeconds, outputLatency: outputLatency) }
            .filter { $0.isFinite && $0 >= early && $0 < Double(clicks) }
        return OutputOffset.lag(beatPositions: positions, secondsPerBeat: secondsPerBeat)
    }

    /// Measure each tempo only where every supported lag still places the corresponding click
    /// inside that group. A steady tap train alone cannot reveal which click it belongs to.
    private func absoluteLag(taps: [Double], origin: Double, secondPeriod: Int) -> Double? {
        guard origin.isFinite, taps.count <= 128 else { return nil }
        let first = Double(firstClickFrame) / sampleRate
        let second = Double(secondStartFrame) / sampleRate
        let slow = Double(secondPeriod) / sampleRate
        let offsets = taps.filter(\.isFinite).map { $0 - origin }.sorted()
        func phase(_ onset: Double, period: Double, count: Int) -> Double? {
            let start = onset + Self.lagWindow.upperBound
            let end = onset + Double(count - 1) * period + Self.lagWindow.lowerBound
            var selected: [Double] = []
            for tap in offsets where tap >= start && tap <= end {
                // A spurious duplicate touch must not make a short run look long enough.
                if let previous = selected.last, tap - previous < period * 0.4 { return nil }
                selected.append(tap)
            }
            return OutputOffset.lag(beatPositions: selected.map { ($0 - onset) / period }, secondsPerBeat: period)
        }
        guard let quick = phase(first, period: secondsPerBeat, count: firstGroupCount),
              let relaxed = phase(second, period: slow, count: clicks - firstGroupCount) else { return nil }
        var matched: [Double] = []
        for i in -1...4 {
            let a = quick + Double(i) * secondsPerBeat
            for j in -1...3 {
                let b = relaxed + Double(j) * slow
                let estimate = (a + b) / 2
                if Self.lagWindow.contains(estimate), abs(a - b) <= Self.phaseAgreement {
                    matched.append(estimate)
                }
            }
        }
        return matched.count == 1 ? matched.first : nil
    }
}
