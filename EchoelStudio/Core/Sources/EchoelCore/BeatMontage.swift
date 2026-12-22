import Foundation

/// A picture-only recut. The selected bars set the clock for the mix and lyrics.
/// Footage can come from anywhere visible in Arrange, including outside those bars.
public enum BeatMontage {
    public enum Pace: String, CaseIterable, Sendable, Hashable {
        case beat, halfBar, bar, twoBars

        fileprivate func next(after tick: Tick, meter: MeterMap) -> Tick {
            switch self {
            case .beat: return tick + meter.ticksPerBeat(at: tick)
            case .halfBar:
                // In an odd meter put the extra beat in the first group.
                let start = meter.barStart(at: tick)
                let beats = Tick(meter.signature(at: tick).numerator)
                let split = start + ((beats + 1) / 2) * meter.ticksPerBeat(at: tick)
                return tick < split ? split : start + meter.ticksPerBar(at: tick)
            case .bar: return tick + meter.ticksPerBar(at: tick)
            case .twoBars: return meter.tick(ofBar: meter.bar(at: tick) + 2)
            }
        }
    }

    public enum Failure: String, LocalizedError {
        case range = "Choose whole bars lasting between a third of a second and two minutes."
        case picture = "Place a visible video in Arrange to cut a montage."
        case shortTake = "No visible take covers a whole shot. Choose a faster cut or a longer take."
        public var errorDescription: String? { rawValue }
    }

    private static let rate = MediaFile.videoTimeBase
    // At most three new shots per second. The export still measures the decoded frames.
    private static let minimum = Int(rate / 3)

    /// Absolute grid boundaries, rounded once on the same clock as the video writer.
    /// Subtracting these integers for each shot avoids accumulated drift across ramps.
    private static func boundaries(in project: Project, range: ClosedRange<Tick>, pace: Pace) throws -> [Int] {
        let start = range.lowerBound, end = range.upperBound
        guard start >= 0, end > start, end <= MusicalTime.maximumTick else { throw Failure.range }
        let meter = project.meterMap
        guard meter.isBarLine(start), meter.isBarLine(end) else { throw Failure.range }
        let map = project.tempoMap
        let origin = map.seconds(at: start), stop = map.seconds(at: end)
        // The offline mix slices its first and last sample independently. A rounded
        // duration can differ by one sample when the export starts inside a song.
        let first = (origin * rate).rounded()
        guard stop - origin <= MusicClipTiming.maximumSeconds,
              let total = Int(exactly: (stop * rate).rounded() - first),
              total >= minimum else { throw Failure.range }

        var points = [0]
        var tick = start, last = 0
        while tick < end {
            try Task.checkCancellation()
            tick = pace.next(after: tick, meter: meter)
            guard tick < end else { break }
            let at = (map.seconds(at: tick) * rate).rounded() - first
            guard let sample = Int(exactly: at), (0...total).contains(sample) else { throw Failure.range }
            // Skip a grid point rather than invent a cut between beats or leave a tiny tail.
            if sample - last >= minimum, total - sample >= minimum {
                points.append(sample)
                last = sample
            }
        }
        points.append(total)
        return points
    }

    private struct Take {
        let source: VideoPlan.Segment
        let first: Int
        let length: Int
        var uses = 0

        init?(_ shot: VideoPlan.Segment) {
            // Round into the visible span. Compensate only for floating point noise
            // when VideoPlan recovers a source offset by subtracting song times.
            let a = shot.fileSeconds * rate
            let b = (shot.fileSeconds + shot.duration) * rate
            guard let start = Int(exactly: (a - 0.00001).rounded(.up)),
                  let end = Int(exactly: (b + 0.00001).rounded(.down)),
                  start >= 0, end > start, end <= MediaFile.maximumFrameCount else { return nil }
            first = start
            length = end - start
            source = shot
        }

        mutating func cut(start: Int, count: Int, rotation: Int) -> VideoPlan.Segment {
            // Visit separate windows from the back of a long take. Playback within
            // each window is forward at source speed, including on a single camera.
            let slots = length / count
            let slack = length - count
            let choices = slots > 1 ? slots : 3
            let step = slots > 1 ? count : slack / 2
            let index = (uses + wrapped(rotation, by: choices)) % choices
            uses += 1
            return VideoPlan.Segment(region: source.region, media: source.media,
                                     fileSeconds: Double(first + slack - index * step) / rate,
                                     songSeconds: Double(start) / rate, duration: Double(count) / rate)
        }
    }

    private static func wrapped(_ value: Int, by count: Int) -> Int {
        let remainder = value % count
        return remainder < 0 ? remainder + count : remainder
    }

    /// The half-open edit runs from zero to the selected duration, with no gaps.
    /// Repeating a take is allowed. Reading past its visible span is never allowed.
    public static func program(in project: Project, range: ClosedRange<Tick>, pace: Pace,
                               rotation: Int) throws -> [VideoPlan.Segment] {
        try Task.checkCancellation()
        let grid = try boundaries(in: project, range: range, pace: pace)
        var takes = try VideoPlan.program(of: project, checkpoint: Task.checkCancellation).compactMap(Take.init)
        guard !takes.isEmpty else { throw Failure.picture }

        var cursor = wrapped(rotation, by: takes.count)
        var edits: [VideoPlan.Segment] = []
        for (start, end) in zip(grid, grid.dropFirst()) {
            let count = end - start
            var candidate: Int?
            for delta in takes.indices {
                try Task.checkCancellation()
                let i = (cursor + delta) % takes.count
                guard takes[i].length >= count else { continue }
                if candidate == nil { candidate = i }
                if takes[i].source.media != edits.last?.media {
                    candidate = i
                    break
                }
            }
            guard let index = candidate else { throw Failure.shortTake }
            edits.append(takes[index].cut(start: start, count: count, rotation: rotation))
            cursor = (index + 1) % takes.count
        }
        return edits
    }
}
