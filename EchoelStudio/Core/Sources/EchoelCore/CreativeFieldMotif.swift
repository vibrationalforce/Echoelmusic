import Foundation

/// Finite, local musical refinement. A simulated coined walk explores pitch variants of an
/// existing phrase. A measured *preference* (mean interval, not artistic quality) scores them.
/// No changes to timing, velocity, rhythm, song key, engine or model. Runs off the audio callback.
public enum CreativeFieldMotif {
    public struct Result: Equatable, Sendable {
        public let notes: [CreativePhrase.Event]
        public let meanInterval: Double
        public let targetInterval: Double
        public let errors: [Double]
        public let evaluations: Int
    }
    public static let maximumNotes = 1_024
    public static let rounds = 4
    public static let trialsPerRound = 4

    public static func refine(_ notes: [CreativePhrase.Event], chords: [[Int]], scale: [Int],
                              meter: TimeSignature, seed: UInt64, targetInterval: Double) -> Result? {
        let allowed = Set(scale)
        guard meter.isValid, (1...16).contains(chords.count), !allowed.isEmpty,
              allowed.allSatisfy({ (0...11).contains($0) }),
              chords.allSatisfy({ !$0.isEmpty && $0.count <= 12 && $0.allSatisfy(allowed.contains) }),
              (1...maximumNotes).contains(notes.count), targetInterval.isFinite,
              (0...12).contains(targetInterval) else { return nil }
        let bar = MusicalTime.ticksPerBar(meter), end = bar * Tick(chords.count)
        var previousEnd: Tick = 0
        for note in notes {
            guard (60...83).contains(note.pitch), (1...127).contains(note.velocity),
                  note.start >= previousEnd, note.start < end, note.length > 0,
                  note.length <= end - note.start, allowed.contains(note.pitch % 12),
                  note.start % bar != 0 || chords[Int(note.start / bar)].contains(note.pitch % 12) else { return nil }
            previousEnd = note.start + note.length
        }
        let pitches = (60...83).filter { allowed.contains($0 % 12) }
        let chordPitches = chords.map { chord in pitches.filter { chord.contains($0 % 12) } }
        func interval(_ input: [CreativePhrase.Event]) -> Double {
            guard input.count > 1 else { return 0 }
            return Double(zip(input, input.dropFirst()).reduce(0) { $0 + abs($1.0.pitch - $1.1.pitch) }) / Double(input.count - 1)
        }
        var best = notes, bestMean = interval(notes), error = abs(bestMean - targetInterval)
        var errors = [error], evaluations = 1
        for round in 0..<rounds {
            // All trials in this round start from the same incumbent. Smaller edits late in search.
            let incumbent = best
            for trial in 0..<trialsPerRound {
                let trialSeed = ArpPattern.mix(seed &+ UInt64(round * trialsPerRound + trial))
                guard var walk = QuantumFieldWalk(sites: 17) else { return nil }
                var candidate: [CreativePhrase.Event] = []
                candidate.reserveCapacity(notes.count)
                let angle = (Double(trialSeed % 101) / 100) * (Double.pi / 2)
                let phase = Double(Int((trialSeed >> 16) % 101) - 50) * Double.pi / 50
                for (i, event) in incumbent.enumerated() {
                    guard walk.step(angle: angle, phase: phase) else { return nil }
                    let draw = walk.draw(seed: trialSeed &+ UInt64(i)) - 8
                    let pool = event.start % bar == 0 ? chordPitches[Int(event.start / bar)] : pitches
                    let wanted = min(83, max(60, event.pitch + draw / (round + 1)))
                    guard let chosen = pool.min(by: { a,b in
                        let da = abs(a - wanted), db = abs(b - wanted)
                        return da == db ? a < b : da < db
                    }) else { return nil }
                    candidate.append(.init(pitch: chosen, velocity: event.velocity, start: event.start, length: event.length))
                }
                evaluations += 1
                let mean = interval(candidate), cost = abs(mean - targetInterval)
                if cost < error { best = candidate; bestMean = mean; error = cost }
            }
            errors.append(error)
        }
        return Result(notes: best, meanInterval: bestMean, targetInterval: targetInterval,
                      errors: errors, evaluations: evaluations)
    }
}
