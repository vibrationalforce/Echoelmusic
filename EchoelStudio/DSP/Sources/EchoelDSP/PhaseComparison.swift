import Foundation

/// A listening test, not a live processor. Raw peaks answer "what happens at
/// this insert?", matched peaks answer "what happens at the same loudness?".
public struct PhaseComparison: Sendable {
    public enum Path: String, Sendable, CaseIterable {
        case bypass, live, aligned
    }
    public struct Take: Sendable {
        public let path: Path
        public let samplePeak: Double
        public let truePeak: Double
        public let loudness: Double
        public let trim: Double
        public let matchedTruePeak: Double
        public let matchedLoudness: Double
        public let buffer: SampleBuffer
    }

    /// Excess energy just before a clean attack, relative to its following
    /// energy. A cue to listen, not an audibility test. Nil for dense passages.
    public struct PreEcho: Sendable {
        public let checked: Int
        public let worstDB: Double
        public let atSeconds: Double
        public var review: Bool { worstDB > -40 }
    }

    public let startFrame: Int
    public let frameCount: Int
    public let sampleRate: Double
    public let hz: Double
    public let slope: Int
    public let dry: Take
    public let live: Take
    public let aligned: Take
    public let preEcho: PreEcho?

    /// Prefer bypass when the measured difference is too small. The offline
    /// reference must have evidence of clean attacks before it can win.
    public func preferred(offline: Bool) -> Path {
        let margin = 0.5
        let liveHelps = live.matchedTruePeak <= dry.matchedTruePeak - margin
        if offline, let preEcho, !preEcho.review,
           aligned.matchedTruePeak <= min(dry.matchedTruePeak, live.matchedTruePeak) - margin {
            return .aligned
        }
        return liveHelps ? .live : .bypass
    }

    private struct Raw {
        let left: [Float], right: [Float]
        let peak: Double, tp: Double, lufs: Double

        init?(_ left: [Float], _ right: [Float], rate: Double) {
            guard !Task.isCancelled else { return nil }
            self.left = left
            self.right = right
            var meter = LoudnessMeter(sampleRate: rate)
            var magnitude: Float = 0
            let completed = left.withUnsafeBufferPointer { a in
                right.withUnsafeBufferPointer { b in
                    guard let l = a.baseAddress, let r = b.baseAddress else { return false }
                    for i in stride(from: 0, to: left.count, by: 4096) {
                        if Task.isCancelled { return false }
                        let n = min(left.count - i, 4096)
                        for j in i..<(i + n) { magnitude = max(magnitude, abs(l[j]), abs(r[j])) }
                        meter.process(left: l + i, right: r + i, count: n)
                    }
                    return true
                }
            }
            guard completed, magnitude > 0 else { return nil }
            peak = 20 * log10(Double(magnitude))
            tp = meter.truePeak
            lufs = meter.integratedLoudness
            guard tp.isFinite, lufs.isFinite else { return nil }
        }

        func matched(_ path: Path, to target: Double, rate: Double, ceiling: Double) -> Take? {
            let trim = min(0, target - lufs)
            let gain = Float(pow(10, trim / 20))
            // A block can cross the absolute gate. Verify the actual rendered
            // signal, never claim a match from the gain calculation alone.
            guard let adjusted = Raw(left.map { $0 * gain }, right.map { $0 * gain }, rate: rate),
                  abs(adjusted.lufs - target) <= 0.05, adjusted.tp <= ceiling,
                  let buffer = SampleBuffer(left: adjusted.left, right: adjusted.right, sampleRate: rate)
            else { return nil }
            return Take(path: path, samplePeak: peak, truePeak: tp, loudness: lufs, trim: trim,
                        matchedTruePeak: adjusted.tp, matchedLoudness: adjusted.lufs, buffer: buffer)
        }
    }

    static func make(left: [Float], right: [Float], sampleRate rate: Double, range: Range<Int>,
                     startFrame: Int, hz: Double, slope: Int, ceiling: Double) -> Self? {
        guard left.count == right.count, range.lowerBound >= 0, range.upperBound <= left.count,
              (10...80).contains(hz), (1...2).contains(slope), (-24...0).contains(ceiling),
              (8_000...192_000).contains(rate), range.count >= Int((rate / 10).rounded()) * 4,
              !Task.isCancelled else { return nil }
        var filter = MasterCut.OfflinePass(count: left.count, sampleRate: rate, hz: hz, slope: slope)
        func pass(_ mode: MasterCut.Mode) -> Raw? {
            guard !Task.isCancelled else { return nil }
            func channel(_ x: [Float]) -> [Float] {
                filter.apply(x, mode: mode, range: range)
            }
            return Raw(channel(left), channel(right), rate: rate)
        }
        guard let a = Raw(Array(left[range]), Array(right[range]), rate: rate),
              let b = pass(.causal), let c = pass(.aligned) else { return nil }
        // Different true-peak interpolators can disagree on sharp attacks.
        // Leave the normalizer's intersample margin in the audition only.
        let limit = ceiling - LoudnessNormalizer.interSampleRoom
        let reference = [a, b, c].map { $0.lufs + min(0, limit - $0.tp) }.min() ?? -.infinity
        guard let dry = a.matched(.bypass, to: reference, rate: rate, ceiling: ceiling),
              let live = b.matched(.live, to: reference, rate: rate, ceiling: ceiling),
              let aligned = c.matched(.aligned, to: reference, rate: rate, ceiling: ceiling),
              !Task.isCancelled else { return nil }
        let cue = preEcho(dry: a, aligned: c, rate: rate, start: startFrame)
        guard !Task.isCancelled else { return nil }
        return Self(startFrame: startFrame, frameCount: range.count, sampleRate: rate, hz: hz,
                    slope: slope, dry: dry, live: live, aligned: aligned, preEcho: cue)
    }

    private static func preEcho(dry: Raw, aligned: Raw, rate: Double, start: Int) -> PreEcho? {
        // Check the union of both channels. A mono fold could hide a side-only hit.
        var events = Set<Int>()
        let ms = max(1, Int((rate / 1000).rounded()))
        for channel in [dry.left, dry.right] {
            var detector = OnsetDetector(sampleRate: rate)
            detector.process(channel)
            for t in detector.onsets { events.insert(Int((t * rate).rounded())) }
        }
        let span = 20 * ms
        var checks = 0, worst = -120.0, frame = 0, last = -span
        func energy(_ x: Raw, _ range: Range<Int>) -> Double {
            var e = 0.0
            for i in range {
                let l = Double(x.left[i]), r = Double(x.right[i])
                e += l * l + r * r
            }
            return e
        }
        for index in events.sorted() where index >= span + 2 * ms && index + span <= dry.left.count {
            guard index - last >= span else { continue }
            let before = (index - span - 2 * ms)..<(index - 2 * ms)
            let attack = energy(dry, index..<(index + span))
            let floor = energy(dry, before)
            guard attack > Double(span) * 1e-6, floor <= attack * 0.001 else { continue }
            let wet = energy(aligned, before)
            // Require at least 3 dB over the existing pre-attack bed.
            let extra = wet > 2 * floor ? wet - floor : 0
            let db = 10 * log10(max(1e-12, extra / attack))
            if checks == 0 || db > worst { worst = db; frame = index }
            last = index
            checks += 1
        }
        return checks == 0 ? nil : PreEcho(checked: checks, worstDB: worst, atSeconds: Double(start + frame) / rate)
    }
}
