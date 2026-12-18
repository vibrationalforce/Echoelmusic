import EchoelCore
import EchoelDSP
import Foundation

/// A proposal for the original pad audio, before tune, reverse, automation or effects.
/// Reads the same immutable PCM and mono fold as the sampler. Offline only.
public enum VideoPadAnalysisReader {
    public struct Reading: Sendable, Equatable {
        public let tempo: DetectedTempo?
        public let key: KeyFinder.Finding?
    }

    /// Missing evidence gives an empty reading. Cancellation and invalid sources return nil.
    public static func read(_ buffer: SampleBuffer, concertPitch: Double, beatsPerBar: Double,
                            isCancelled: () -> Bool = { false }) -> Reading? {
        guard !isCancelled(), MusicalContext.concertPitchRange.contains(concertPitch),
              (0.5...64.0).contains(beatsPerBar), buffer.sampleRate == VideoPadPCM.rate,
              buffer.frameCount <= VideoPadPCM.maximumFrames else { return nil }
        let tempo = TempoDetector.detect(buffer, beatsPerBar: beatsPerBar, isCancelled: isCancelled)
        guard !isCancelled() else { return nil }
        let analyzer = SpectrumAnalyzer(sampleRate: buffer.sampleRate, size: 8_192)
        var mono = [Float](repeating: 0, count: analyzer.size)
        var weights = [Tick](repeating: 0, count: 12)
        var pitchedWindows = 0
        buffer.withFrames { pcm in
            for offset in stride(from: 0, through: buffer.frameCount - analyzer.size, by: analyzer.size / 2) {
                if isCancelled() { return }
                var energy = 0.0
                for index in mono.indices {
                    let frame = offset + index
                    let value = buffer.channelCount == 1 ? pcm[frame] : (pcm[2 * frame] + pcm[2 * frame + 1]) * 0.5
                    mono[index] = value
                    energy += Double(value) * Double(value)
                }
                let power = energy / Double(mono.count)
                guard power.isFinite, power >= 1e-6 else { continue }
                mono.withUnsafeBufferPointer { block in
                    if let base = block.baseAddress { analyzer.push(base, count: block.count) }
                }
                if add(analyzer.analyze(), power: power, concertPitch: concertPitch, to: &weights) {
                    pitchedWindows += 1
                }
            }
        }
        guard !isCancelled() else { return nil }
        // A held tone or a fifth does not specify a mode. Require half a second of
        // tonal evidence and three pitch classes with more than incidental weight.
        let total = weights.reduce(0, +)
        let distinct = weights.filter { $0 * 20 > total }.count
        let key = pitchedWindows >= 6 && distinct >= 3 ? KeyFinder.find(weights: weights) : nil
        return Reading(tempo: tempo, key: key)
    }

    /// One vote per window, distributed across its strongest pitches. Bounding the
    /// vote lets soft notes count alongside loud ones. Reject broadband windows.
    private static func add(_ peaks: SpectralPeaks, power: Double, concertPitch: Double,
                            to weights: inout [Tick]) -> Bool {
        var votes = [Double](repeating: 0, count: 12)
        var tonePower = 0.0
        for index in 0..<peaks.count {
            let frequency = peaks.frequencies[index], level = peaks.amplitudes[index]
            guard (55...2_000).contains(frequency), level >= peaks.amplitudes[0] * 0.15 else { continue }
            let pitch = 69 + 12 * Foundation.log2(frequency / concertPitch)
            guard abs(pitch - pitch.rounded()) < 0.38 else { continue }
            // Do not turn the overtones of a single bass note into a major chord.
            let overtone = (0..<index).contains { lower in
                let ratio = frequency / peaks.frequencies[lower]
                return ratio >= 1.98 && abs(ratio / ratio.rounded() - 1) < 0.009
            }
            guard !overtone else { continue }
            let note = Int(pitch.rounded()) % 12
            votes[note] = max(votes[note], level)
            tonePower += 0.5 * level * level
        }
        let sum = votes.reduce(0, +)
        guard sum > 0, tonePower >= 0.2 * power else { return false }
        for index in weights.indices {
            weights[index] += Tick((1_000 * votes[index] / sum).rounded())
        }
        return true
    }
}
