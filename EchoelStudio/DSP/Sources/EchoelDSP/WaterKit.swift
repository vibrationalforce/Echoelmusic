import Foundation

/// Turns four or more audible slices of the musician's own recording into a playable one-shot
/// proposal. Off the audio thread only. It accepts PCM; it cannot start a mic, read/write a file,
/// change a song, or publish anything. The source is never edited. These roles suggest where
/// the sounds might fit, not a claim that arbitrary audio resembles a real drum.
public enum WaterKit {
    public enum Role: String, CaseIterable, Sendable {
        case kick, snare, hat, texture

        public var midiNote: Int {
            switch self {
            case .kick: 36
            case .snare: 38
            case .hat: 42
            case .texture: 49
            }
        }

        fileprivate var maximumSeconds: Double {
            switch self {
            case .kick: 0.40
            case .snare: 0.36
            case .hat: 0.20
            case .texture: 1.50
            }
        }
    }

    public enum Failure: Error, Equatable, Sendable {
        case unsupportedFormat, invalidSlices, invalidSamples, fewerThanFourAudibleSlices
    }

    public struct Pad: Equatable, Sendable {
        public let role: Role
        public let sourceFrames: Range<Int>
        public let left: [Float]
        public let right: [Float]
    }

    /// The caller still binds this to the original document generation/media identity and commits
    /// via its existing one-Undo path. Both preview and commit must use these exact arrays at
    /// `sampleRate`; do not rerun detection, filtering, randomization or normalization at commit.
    public struct Draft: Equatable, Sendable {
        public let sampleRate: Double
        public let pads: [Pad]

        public func pad(for role: Role) -> Pad? { pads.first { $0.role == role } }
    }

    /// `starts` are ordered frame positions of existing native BreakSlicing pads, relative to
    /// this PCM window, with 0 as the first entry. The final slice ends at the window's end.
    /// Input must be mono or stereo normalized float PCM (finite, with float headroom up to 16).
    /// Provide at most 8 seconds of an explicitly chosen window; an over-budget file is not
    /// silently truncated here. This keeps cost and audition memory bounded.
    public static func prepare(left: [Float], right: [Float]? = nil, sampleRate: Double,
                               starts: [Int]) throws -> Draft {
        guard (8_000...96_000).contains(sampleRate),
              left.count > 0, left.count <= Int(8 * sampleRate),
              right == nil || right?.count == left.count else { throw Failure.unsupportedFormat }
        guard (4...16).contains(starts.count), starts.first == 0 else { throw Failure.invalidSlices }
        var previous = -1
        for start in starts {
            guard start > previous, start < left.count else { throw Failure.invalidSlices }
            previous = start
        }
        let right = right ?? left
        guard left.allSatisfy(valid), right.allSatisfy(valid) else { throw Failure.invalidSamples }

        let minimum = Int((sampleRate * 0.02).rounded(.up))
        let analysis = Int(sampleRate * 0.75)
        let lowCoefficient = pole(240, rate: sampleRate)
        var candidates: [Candidate] = []
        for index in starts.indices {
            try Task.checkCancellation()
            let end = index + 1 < starts.count ? starts[index + 1] : left.count
            let range = starts[index]..<end
            guard range.count >= minimum else { continue }
            let prefix = range.lowerBound..<Swift.min(range.lowerBound + analysis, end)
            var slowL = 0.0, slowR = 0.0, previousL = 0.0, previousR = 0.0
            var power = 0.0, low = 0.0, edges = 0.0, first = 0.0, last = 0.0
            var peak = 0.0
            let firstEnd = prefix.lowerBound + Swift.max(1, prefix.count / 4)
            let lastStart = prefix.upperBound - Swift.max(1, prefix.count / 4)
            for i in prefix {
                let l = Double(left[i]), r = Double(right[i])
                slowL += lowCoefficient * (l - slowL)
                slowR += lowCoefficient * (r - slowR)
                let energy = l * l + r * r
                power += energy
                low += slowL * slowL + slowR * slowR
                let dl = l - previousL, dr = r - previousR
                edges += dl * dl + dr * dr
                previousL = l
                previousR = r
                if i < firstEnd { first += energy }
                if i >= lastStart { last += energy }
                peak = Swift.max(peak, abs(l), abs(r))
            }
            // Avoid manufacturing a "kit" out of digital silence or whisper-level noise.
            guard peak >= 0.003, power / Double(2 * prefix.count) >= 1e-6 else { continue }
            candidates.append(Candidate(range: range, low: Swift.min(low / power, 1),
                                        edge: Swift.min(edges / (4 * power), 1),
                                        tail: Swift.min(last / Swift.max(first, 1e-12), 1),
                                        presence: Swift.min(peak, 1)))
        }
        guard candidates.count >= Role.allCases.count else { throw Failure.fewerThanFourAudibleSlices }

        // At most 16*15*14*13 possibilities. The best total gives each role a distinct source
        // rather than taking the strongest slice four times. Iteration order breaks ties.
        var chosen: [Int] = []
        var score = -Double.infinity
        let roles = Role.allCases
        let scores = roles.map { role in candidates.map { $0.score(role) } }
        // Classification can see sound outside the role's shorter output window. Test the
        // exact filtered/faded window before assigning roles; do not allocate rejected pads.
        let audible = try roles.map { role in
            try candidates.map { candidate in
                try Task.checkCancellation()
                let used = renderRange(candidate.range, rate: sampleRate, role: role)
                return shapedSamples(left, range: used, rate: sampleRate, role: role) { abs($0) >= audiblePeak }
                    || shapedSamples(right, range: used, rate: sampleRate, role: role) { abs($0) >= audiblePeak }
            }
        }
        for a in candidates.indices where audible[0][a] {
            try Task.checkCancellation()
            for b in candidates.indices where b != a && audible[1][b] {
                for c in candidates.indices where c != a && c != b && audible[2][c] {
                    for d in candidates.indices where d != a && d != b && d != c && audible[3][d] {
                        let total = scores[0][a] + scores[1][b] + scores[2][c] + scores[3][d]
                        if total > score {
                            score = total
                            chosen = [a, b, c, d]
                        }
                    }
                }
            }
        }
        guard chosen.count == roles.count else { throw Failure.fewerThanFourAudibleSlices }
        var pads: [Pad] = []
        for (role, index) in zip(roles, chosen) {
            try Task.checkCancellation()
            let frames = candidates[index].range
            // Keep at most the role's budget and apply the same envelope and cap to both sides.
            let used = renderRange(frames, rate: sampleRate, role: role)
            var l = render(left, range: used, rate: sampleRate, role: role)
            var r = render(right, range: used, rate: sampleRate, role: role)
            let peak = Swift.max(l.reduce(0) { Swift.max($0, abs($1)) }, r.reduce(0) { Swift.max($0, abs($1)) })
            guard peak >= audiblePeak else { throw Failure.fewerThanFourAudibleSlices }
            let gain = Swift.min(2, 0.707_9 / peak)
            for i in l.indices {
                l[i] *= gain
                r[i] *= gain
            }
            pads.append(Pad(role: role, sourceFrames: used, left: l, right: r))
        }
        return Draft(sampleRate: sampleRate, pads: pads)
    }

    private struct Candidate {
        let range: Range<Int>
        let low: Double
        let edge: Double
        let tail: Double
        let presence: Double

        func score(_ role: Role) -> Double {
            switch role {
            case .kick: 3 * low - edge + 0.25 * presence
            case .snare: (1 - low) * (1 - edge) + (1 - tail) + 0.5 * presence
            case .hat: 3 * edge + (1 - low) + 0.25 * presence
            case .texture: 3 * tail + 0.25 * presence
            }
        }
    }

    private static func valid(_ value: Float) -> Bool { value.isFinite && abs(value) <= 16 }

    private static func pole(_ hertz: Double, rate: Double) -> Double {
        1 - exp(-2 * Double.pi * hertz / rate)
    }

    private static let audiblePeak: Float = 0.000_1

    private static func renderRange(_ frames: Range<Int>, rate: Double, role: Role) -> Range<Int> {
        frames.lowerBound..<Swift.min(frames.upperBound, frames.lowerBound + Int(role.maximumSeconds * rate))
    }

    private static func render(_ input: [Float], range: Range<Int>, rate: Double, role: Role) -> [Float] {
        var samples: [Float] = []
        samples.reserveCapacity(range.count)
        _ = shapedSamples(input, range: range, rate: rate, role: role) { value in
            samples.append(value)
            return false
        }
        return samples
    }

    // One shaping path for feasibility and the final PCM. Returning true stops the scan.
    private static func shapedSamples(_ input: [Float], range: Range<Int>, rate: Double, role: Role,
                                      stopWhen: (Float) -> Bool) -> Bool {
        let attack = Swift.max(1, Int(rate * 0.000_75))
        let release = Swift.max(1, Int(rate * 0.008))
        // Role color comes from this recording only. No added oscillators/noise, source
        // replacement, proprietary preset material, or nondeterministic processing.
        let lo = pole(role == .kick ? 280 : role == .hat ? 3_000 : 180, rate: rate)
        let hi = pole(Swift.min(5_000, rate * 0.4), rate: rate)
        var a = 0.0, b = 0.0
        for (index, frame) in range.enumerated() {
            let raw = Double(input[frame])
            a += lo * (raw - a)
            b += hi * (raw - b)
            let filtered: Double = switch role {
            case .kick: a
            case .snare: b - a
            case .hat: raw - a
            case .texture: raw
            }
            let edge = Swift.min(1, Double(index) / Double(attack),
                                 Double(range.count - 1 - index) / Double(release))
            if stopWhen(Float(filtered * edge)) { return true }
        }
        return false
    }
}
