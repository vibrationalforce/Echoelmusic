import Foundation

/// Source and record frame positions of an audio region which traverses a changing song tempo.
/// OTIO keeps fractional source positions; CMX can use only integer-frame source and record edits.
struct FilmTempoRetime: Equatable, Sendable {
    struct Span {
        let recordIn: Int
        let recordOut: Int
        let sourceIn: Double
        let sourceOut: Double
        var speed: Double { (sourceOut - sourceIn) / Double(recordOut - recordIn) }
    }

    let endSeconds: Double
    private let startTick: Tick
    private let sourceStart, sourceLength, framesPerTick, regionStart, regionEnd, fps: Double
    private let map: TempoMap
    private let changes: [TempoMap.Segment]

    init?(_ region: AudioRegion, file: MediaFile, map: TempoMap, fps: Double) {
        guard let native = region.warpBPM else { return nil }
        let end = Double(region.start) + Double(region.length) / file.sampleRate * native / 60 * Double(MusicalTime.ticksPerQuarter)
        changes = zip(map.segments, map.segments.dropFirst()).compactMap { previous, next in
            guard next.startTick > region.start, Double(next.startTick) < end else { return nil }
            return previous.isRamp || next.isRamp || previous.bpm != next.bpm ? next : nil
        }
        guard map.isRamp(at: region.start) || !changes.isEmpty else { return nil }
        self.map = map
        self.fps = fps
        startTick = region.start
        sourceStart = Double(region.offset) / file.sampleRate * fps
        sourceLength = Double(region.length) / file.sampleRate * fps
        framesPerTick = 60 * fps / (native * Double(MusicalTime.ticksPerQuarter))
        regionStart = map.seconds(at: region.start) * fps
        endSeconds = map.seconds(atPosition: end)
        regionEnd = endSeconds * fps
    }

    private func frameBoundary(_ value: Double) -> Double {
        abs(value - value.rounded()) <= max(1e-8, value.ulp * 8) ? value.rounded() : value
    }

    // CMX cannot encode an intermediate tick or source offset inside a frame, or a continuous ramp.
    // Closeness to an integer allows only floating-point roundoff, never a timing approximation.
    func cmxSpans(from first: Int, to end: Int) -> [Span]? {
        func whole(_ value: Double) -> Bool { frameBoundary(value) == value.rounded() }
        guard whole(regionStart), whole(regionEnd), !map.isRamp(at: startTick) else { return nil }
        guard changes.allSatisfy({ !$0.isRamp && whole($0.startSeconds * fps) }) else { return nil }
        let parts = spans(from: first, to: end)
        guard parts.allSatisfy({ whole($0.sourceIn) && whole($0.sourceOut) && $0.sourceOut.rounded() > $0.sourceIn.rounded() }) else { return nil }
        return parts
    }

    func spans(from recordIn: Int, to recordOut: Int) -> [Span] {
        func source(at frame: Double) -> Double {
            if frame == regionStart.rounded() { return sourceStart }
            if frame == regionEnd.rounded() { return sourceStart + sourceLength }
            let ticks = map.position(atSeconds: frame / fps) - Double(startTick)
            return sourceStart + min(sourceLength, max(0, ticks * framesPerTick))
        }

        var boundaries: Set<Int> = [recordIn, recordOut]
        func addBoundary(at value: Double) {
            let frame = frameBoundary(value)
            // The containing cut already passed the export's finite Int32 frame bounds.
            guard frame > Double(recordIn), frame < Double(recordOut) else { return }
            boundaries.insert(Int(frame.rounded(.down)))
            boundaries.insert(Int(frame.rounded(.up)))
        }
        for segment in changes { addBoundary(at: segment.startSeconds * fps) }
        // A source begins/ends at its exact trim even when that rounds to a picture frame.
        if frameBoundary(regionStart) != regionStart.rounded() { boundaries.insert(min(recordOut, recordIn + 1)) }
        if frameBoundary(regionEnd) != regionEnd.rounded() { boundaries.insert(max(recordIn, recordOut - 1)) }

        var result: [Span] = []
        func append(_ first: Int, _ end: Int) {
            let count = end - first
            let start = source(at: Double(first)), stop = source(at: Double(end))
            let middle = Double(first) + Double(count) * 0.5
            // Inside a linear BPM ramp the source position is convex or concave. Maximum
            // deviation from its chord is at most twice its midpoint deviation. Subdivide to
            // a quarter source frame, or to the one output frame an editor can represent.
            if count > 1, abs(source(at: middle) - (start + stop) * 0.5) > 0.125 {
                let split = first + count / 2
                append(first, split)
                append(split, end)
                return
            }
            result.append(Span(recordIn: first, recordOut: end, sourceIn: start, sourceOut: stop))
        }
        let sorted = boundaries.sorted()
        for (first, end) in zip(sorted, sorted.dropFirst()) { append(first, end) }
        return result
    }
}
