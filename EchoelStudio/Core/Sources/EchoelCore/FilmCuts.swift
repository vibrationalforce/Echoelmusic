import Foundation

/// Where the parts of one track land in whole picture frames, for every editor the song is handed
/// to (`EDLExport`, `OTIOExport`). A part runs from its tick for exactly as long as its file does, so
/// a take split in two stays one picture: the first half ends on the frame the second begins, and
/// the source runs on across the cut.
enum FilmCuts {
    /// A stretch of one file in song seconds. `fileStart` is where the file stands at `start`.
    struct Span {
        let start: Double
        let end: Double
        let media: MediaID
        let fileStart: Double
        /// The file plays at a speed of its own, so its frames are not the song's.
        var isRetimed = false
        /// The song's length of one tick where the span ends: parts nearer than that touch.
        let tick: Double
    }

    struct Frames: Equatable {
        let recordIn: Int
        let recordOut: Int
        let sourceIn: Int
    }

    /// The seconds `region` starts and ends at, to the file's last sample rather than to the tick
    /// before it (`Arranging.end`). Nil without its file.
    static func seconds(of region: AudioRegion, file: MediaFile, map: TempoMap) -> (start: Double, end: Double)? {
        guard file.sampleRate > 0, file.sampleRate.isFinite else { return nil }
        let start = map.seconds(at: region.start), fileSeconds = Double(region.length) / file.sampleRate
        let end = region.warpBPM.map { native in
            map.seconds(atPosition: Double(region.start) + fileSeconds * native / 60 * Double(MusicalTime.ticksPerQuarter))
        } ?? start + fileSeconds
        return start.isFinite && end.isFinite ? (start, end) : nil
    }

    /// How long one tick is at `seconds`.
    static func tick(at seconds: Double, map: TempoMap) -> Double {
        let tick = map.tick(atSeconds: seconds)
        return map.seconds(at: tick + 1) - map.seconds(at: tick)
    }

    /// The parts `track` plays, those whose file the song still has and that last a frame.
    static func parts(of track: Track, in project: Project, map: TempoMap, fps: Double)
        -> [(region: AudioRegion, file: MediaFile, start: Double, end: Double, frames: Frames)] {
        let found = track.playedRegions(in: project).compactMap { region in
            project.mediaFile(region.media).flatMap { file in seconds(of: region, file: file, map: map).map { (region, file, $0.start, $0.end) } }
        }
        let placed = frames(found.map { region, file, start, end in
            Span(start: start, end: end, media: file.id, fileStart: Double(region.offset) / file.sampleRate,
                 isRetimed: region.warpBPM != nil, tick: tick(at: end, map: map))
        }, fps: fps)
        return zip(found, placed).compactMap { part, frames in frames.map { (part.0, part.1, part.2, part.3, $0) } }
    }

    /// Each span in frames at `fps`; nil for one that lasts no frame or lies past what an editor counts.
    static func frames(_ spans: [Span], fps: Double) -> [Frames?] {
        func frame(_ seconds: Double) -> Int? {
            let value = (seconds * fps).rounded()
            return value.isFinite && value >= 0 && value < Double(Int32.max) ? Int(value) : nil
        }
        var result = [Frames?](repeating: nil, count: spans.count)
        let order = spans.indices.sorted { spans[$0].start != spans[$1].start ? spans[$0].start < spans[$1].start : $0 < $1 }
        /// Frames from the record to the source, handed from a part to the one that goes on with it.
        var handed: [Int: Int] = [:]
        for index in order {
            let span = spans[index]
            guard let recordIn = frame(span.start), var recordOut = frame(span.end) else { continue }
            let shift = handed[index]
                ?? (span.isRetimed ? frame(span.fileStart).map { $0 - recordIn } : Int(exactly: ((span.fileStart - span.start) * fps).rounded()))
            guard let shift else { continue }
            var low = 0, high = order.count
            while low < high {
                let middle = (low + high) / 2
                if spans[order[middle]].start < span.end - span.tick { low = middle + 1 } else { high = middle }
            }
            for next in order[low...] {
                let other = spans[next]
                if other.start > span.end + span.tick { break }
                guard next != index, other.start > span.start, let cut = frame(other.start) else { continue }
                if !span.isRetimed { recordOut = cut }
                // The same file going on where this part leaves it: half a sample of rounding apart.
                if !span.isRetimed, !other.isRetimed, other.media == span.media,
                   abs(span.fileStart + (span.end - span.start) - other.fileStart) <= 0.5 / MediaFile.videoTimeBase {
                    handed[next] = shift
                }
            }
            guard recordOut > recordIn else { continue }
            result[index] = Frames(recordIn: recordIn, recordOut: recordOut, sourceIn: Swift.max(0, recordIn + shift))
        }
        return result
    }
}
