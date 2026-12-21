/// A suggestion for a single source segment. Seconds are relative to the selected in-point,
/// not the first decoded frame. Strength ranks suggestions, it is never a mix gain.
public struct FilmPictureCue: Sendable, Equatable {
    public let seconds: Double
    public let kind: FilmSoundKind
    public let strength: Double

    public init(seconds: Double, kind: FilmSoundKind, strength: Double) {
        self.seconds = seconds
        self.kind = kind
        self.strength = strength
    }
}

/// Combine the existing DSP hard-cut detector's marks with short bursts of movement.
/// Keep only the previous luma grid and scalar measurements. No image or song data persists.
public struct FilmCueDetection: Sendable {
    public static let frameLimit = 7_200 // 30 seconds at 240 fps
    public static let cueLimit = 12

    private struct Frame: Sendable {
        let seconds: Double
        let contrast: Double
        let movement: Double
    }

    private var previous: [Float] = []
    private var frames: [Frame] = []

    public init() {}

    /// Supply the same normalized brightness cells and timestamps given to CutDetector.
    /// Reject bad input before advancing either detector.
    public mutating func add(_ cells: [Float], at seconds: Double) -> Bool {
        guard frames.count < Self.frameLimit, (0..<30).contains(seconds),
              seconds > (frames.last?.seconds ?? -1),
              (1...1_024).contains(cells.count), previous.isEmpty || previous.count == cells.count,
              cells.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }) else { return false }
        var absolute = 0.0, signed = 0.0
        for index in previous.indices {
            let delta = Double(cells[index]) - Double(previous[index])
            absolute += abs(delta)
            signed += delta
        }
        let count = Double(cells.count)
        // Uniform exposure changes move every cell in one direction. Discount that common
        // change, leaving light-to-dark and dark-to-light exchanges from moving objects.
        let movement = max(0, absolute - abs(signed)) / count
        frames.append(Frame(seconds: seconds, contrast: absolute / count, movement: movement))
        previous = cells
        return true
    }

    public func suggestions(cuts: [Double]) -> [FilmPictureCue] {
        let cutTimes = Set(cuts.prefix(Self.frameLimit))
        var candidates: [FilmPictureCue] = []
        for index in frames.indices.dropFirst() {
            let current = frames[index]
            // The strongest frame of a fast swipe may also pass the hard-cut threshold.
            // Treat it as continuous motion only when both sides support the same burst.
            if isBurst(index) {
                candidates.append(FilmPictureCue(seconds: current.seconds, kind: .whoosh,
                                                 strength: min(0.59, 2 * current.movement)))
            } else if cutTimes.contains(current.seconds) {
                candidates.append(FilmPictureCue(seconds: current.seconds, kind: .hit,
                                                 strength: min(1, 0.6 + 0.4 * current.contrast)))
            }
        }
        // Select the most distinct events before sorting by time. A hard edit wins over a
        // nearby burst. Ties resolve to the earlier frame, even on variable-rate footage.
        candidates.sort { lhs, rhs in
            lhs.strength == rhs.strength ? lhs.seconds < rhs.seconds : lhs.strength > rhs.strength
        }
        var kept: [FilmPictureCue] = []
        for cue in candidates {
            guard kept.allSatisfy({ abs($0.seconds - cue.seconds) >= 0.25 }) else { continue }
            kept.append(cue)
            if kept.count == Self.cueLimit { break }
        }
        return kept.sorted { $0.seconds < $1.seconds }
    }

    private func isBurst(_ index: Int) -> Bool {
        guard index >= 2, index + 1 < frames.count else { return false }
        let peak = frames[index].movement
        let before = frames[index - 1], after = frames[index + 1]
        // Three moving intervals exclude a single-frame flash. Avoid bridging gaps in footage.
        guard peak >= 0.035, peak > before.movement, peak >= after.movement,
              min(before.movement, after.movement) >= max(0.012, 0.15 * peak),
              after.seconds - frames[index - 2].seconds <= 0.25 else { return false }
        // A steady pan should not produce an effect on every small local maximum.
        let lo = max(1, index - 12), hi = min(frames.count - 1, index + 12)
        let floor = frames[lo...hi].map(\.movement).sorted()
        return peak >= 1.8 * floor[floor.count / 2]
    }
}
