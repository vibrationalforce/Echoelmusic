import Foundation

/// Local sound-design vocabulary. Unknown descriptions default to a cut accent.
public enum FilmSoundKind: String, CaseIterable, Sendable, Codable {
    case hit, click, whoosh, rise, chime

    public static func infer(_ prompt: String) -> FilmSoundKind {
        SoundRequest(prompt).kind
    }
}

private struct SoundRequest {
    let words: [Substring]

    init(_ prompt: String) {
        let text = String(decoding: prompt.utf8.prefix(1_024), as: UTF8.self)
        words = text.lowercased().split { !$0.isLetter }
    }

    func has(_ roots: String...) -> Bool {
        words.contains { word in roots.contains { word.hasPrefix($0) } }
    }

    var kind: FilmSoundKind {
        if has("click", "klick", "mausklick", "tap", "tick", "tipp", "snip", "snap", "tast") { return .click }
        if has("chime", "bell", "ding", "ping", "glock", "klirr", "kling", "notify") { return .chime }
        if has("rise", "rising", "build", "swell", "anschwell", "anstieg", "ansteig", "aufbau") { return .rise }
        if has("whoosh", "woosh", "swish", "swipe", "swoosh", "wind", "wisch", "rausch", "zisch", "vorbei") {
            return .whoosh
        }
        return .hit
    }
}

public struct FilmSoundFeatures: Sendable, Equatable {
    /// Source-relative anchors, including any silence at the head of the file.
    public let onsetSeconds: Double
    public let peakSeconds: Double
    public let duration: Double
    public let activeDuration: Double
    /// Absolute sample peak. Can exceed 1 in floating-point files.
    public let peak: Double
    public let rms: Double
    /// Frequency of a sine with the same first-difference to signal energy ratio.
    public let brightnessHz: Double
}

/// Offline, deterministic counterpart to the Earshot measure/rank/make workflow.
/// Scores are heuristic similarities for audition, never a content or rights classification.
public enum FilmSoundAnalysis {
    private static let rates = 8_000.0...192_000.0

    /// A bounded two-pass scan with constant scratch space. Only the strongest 5 ms
    /// block sets the peak anchor, so a stray loud sample need not pull a sweep off its cut.
    public static func measure(_ mono: [Float], rate: Double) -> FilmSoundFeatures? {
        guard rates.contains(rate), mono.count >= 2, mono.count <= 4_000_000,
              Double(mono.count) <= 60 * rate else { return nil }
        var magnitude = 0.0
        var energy = 0.0
        var difference = 0.0
        var previous = Double(mono[0])
        for sample in mono {
            guard sample.isFinite else { return nil }
            let x = Double(sample)
            let delta = x - previous
            magnitude = max(magnitude, abs(x))
            energy += x * x
            difference += delta * delta
            previous = x
        }
        guard magnitude >= 0.00001, difference > 0 else { return nil }
        let threshold = magnitude * 0.02
        let width = Int((0.005 * rate).rounded())
        var first = mono.count
        var last = 0
        var anchor = 0
        var bestEnergy = 0.0
        for start in stride(from: 0, to: mono.count, by: width) {
            var localPeak = 0.0
            var localIndex = start
            var power = 0.0
            for index in start..<min(start + width, mono.count) {
                let x = abs(Double(mono[index]))
                if x >= threshold {
                    first = min(first, index)
                    last = index
                }
                power += x * x
                if x > localPeak {
                    localPeak = x
                    localIndex = index
                }
            }
            if localPeak >= threshold, power > bestEnergy {
                bestEnergy = power
                anchor = localIndex
            }
        }
        let frames = Double(mono.count)
        let ratio = min(1.0, sqrt(difference / energy) * 0.5)
        return FilmSoundFeatures(onsetSeconds: Double(first) / rate, peakSeconds: Double(anchor) / rate,
                                 duration: frames / rate, activeDuration: Double(last - first + 1) / rate,
                                 peak: magnitude, rms: sqrt(energy / frames), brightnessHz: asin(ratio) * rate / .pi)
    }

    /// Compare active duration and brightness in octaves, and where the energy
    /// crests within the event. Doubling a file's gain does not improve its rank.
    public static func score(_ features: FilmSoundFeatures, prompt: String) -> Double {
        let request = SoundRequest(prompt)
        var seconds: Double
        var brightness: Double
        let position: Double
        switch request.kind {
        case .hit: (seconds, brightness, position) = (0.32, 300, 0.05)
        case .click: (seconds, brightness, position) = (0.045, 3_000, 0.08)
        case .whoosh: (seconds, brightness, position) = (0.58, 4_000, 0.53)
        case .rise: (seconds, brightness, position) = (1.2, 3_000, 0.92)
        case .chime: (seconds, brightness, position) = (1.15, 1_000, 0.04)
        }
        if request.has("short", "quick", "kurz", "knapp") { seconds *= 0.6 }
        if request.has("long", "slow", "lang") { seconds *= 1.8 }
        if request.has("dark", "bass", "deep", "soft", "dunk", "tief", "weich", "sanft") { brightness *= 0.45 }
        if request.has("bright", "sharp", "airy", "hell", "luftig", "scharf") { brightness *= 1.6 }
        let spanError = abs(log2(features.activeDuration / seconds))
        let toneError = abs(log2(max(20, features.brightnessHz) / brightness))
        let crest = (features.peakSeconds - features.onsetSeconds) / features.activeDuration
        let distance = 0.55 * spanError + 0.26 * toneError + 2.4 * abs(position - crest)
        return exp(-distance)
    }

    /// Five original mono designs for preview and offline placement. Reusing the
    /// same seed recalls the take. Every voice starts and ends at zero with headroom.
    public static func synthesize(_ kind: FilmSoundKind, seed: UInt64, rate: Double) -> [Float] {
        guard rates.contains(rate) else { return [] }
        var random = SplitMix64(seed: seed)
        let tuning = 0.93 + 0.14 * random.unit()
        let seconds: Double
        switch kind {
        case .hit: seconds = 0.6
        case .click: seconds = 0.085
        case .whoosh: seconds = 0.68
        case .rise: seconds = 1.45
        case .chime: seconds = 1.75
        }
        let count = Int((rate * seconds).rounded())
        var result = [Float](repeating: 0, count: count)
        var maximum: Float = 0
        var low = 0.0
        var high = 0.0
        let tau = 2 * Double.pi
        let bass = 1 - exp(-tau * 170 / rate)
        let attack = kind == .click ? 0.00045 : 0.002
        for frame in result.indices {
            let time = Double(frame) / rate
            let progress = Double(frame) / Double(count - 1)
            let angle = tau * time * tuning
            let noise = 2 * random.unit() - 1
            let sample: Double
            switch kind {
            case .hit:
                let phase = 69 * angle + 31 * (1 - exp(-time * 48))
                let body = sin(phase) + 0.22 * sin(phase * 2.035)
                sample = body * exp(-time * 12) + 0.32 * noise * exp(-time * 128)
            case .click:
                let shell = sin(1_630 * angle) + 0.42 * sin(2_710 * angle)
                sample = shell * exp(-time * 85) + 0.74 * noise * exp(-time * 270)
            case .chime:
                let tine = sin(784 * angle) + 0.24 * sin(786.1 * angle)
                let overtones = 0.38 * sin(1_642 * angle) + 0.19 * sin(2_884 * angle)
                sample = tine * exp(-time * 3.2) + overtones * exp(-time * 7.3)
            case .whoosh, .rise:
                let isSweep = kind == .whoosh
                let envelope = isSweep ? pow(sin(.pi * progress), 2) : progress * progress
                let cutoff = (420 + 3_300 * envelope) * tuning
                high += (1 - exp(-tau * cutoff / rate)) * (noise - high)
                low += bass * (high - low)
                let glide = isSweep ? 210 - 60 * progress : 95 + 230 * progress * progress
                let tone = (isSweep ? 0.04 : 0.14) * sin(glide * angle)
                sample = (high - low + tone) * envelope
            }
            let start = min(1, time / attack)
            let end = min(1, Double(count - 1 - frame) / (rate * 0.012))
            result[frame] = Float(sample * start * end)
            maximum = max(maximum, abs(result[frame]))
        }
        guard maximum > 0 else { return [] }
        let gain: Float = 0.4 / maximum
        for index in result.indices { result[index] *= gain }
        return result
    }
}
