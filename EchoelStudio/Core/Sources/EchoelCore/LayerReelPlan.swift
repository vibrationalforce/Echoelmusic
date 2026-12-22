import Foundation

/// A deliberate, local eight-bar export. The playhead selects the first bar.
/// Picture is an explicit choice, independent of any camera files in the song.
public enum LayerReelPlan {
    public enum Picture: Hashable, Sendable {
        case field, arranged
    }

    public enum Failure: String, LocalizedError {
        case range = "Choose eight complete bars within two minutes."
        case mix = "Place music in Arrange and move the playhead to the first of eight bars."
        case picture = "No picture plays in these bars. Choose Field only or place the Layer Film in Arrange."
        case caption = "A subtitle crosses the cut. Move the playhead or adjust the subtitle."
        public var errorDescription: String? { rawValue }
    }

    public static func clip(in project: Project, playhead: Tick, picture: Picture) throws -> MusicClipPlan.Clip {
        try Task.checkCancellation()
        guard (0..<MusicalTime.maximumTick).contains(playhead) else { throw Failure.range }
        let meter = project.meterMap
        let first = meter.bar(at: playhead)
        let start = meter.tick(ofBar: first)
        let stop = meter.tick(ofBar: first + 8)
        guard stop > start, stop <= MusicalTime.maximumTick, meter.bar(at: stop) == first + 8,
              meter.isBarLine(stop) else { throw Failure.range }
        let map = project.tempoMap
        let from = map.seconds(at: start), to = map.seconds(at: stop)
        let duration = to - from
        guard duration > 0, duration <= MusicClipTiming.maximumSeconds else { throw Failure.range }

        let end = try musicEnd(in: project, before: stop)
        guard end + 1 / 48_000.0 >= to else { throw Failure.mix }
        var cues = 0
        for cue in project.subtitles where cue.start < stop && cue.end > start {
            guard cue.start >= start, cue.end <= stop else { throw Failure.caption }
            cues += 1
        }
        var shots = 0
        if picture == .arranged {
            shots = try VideoExportPlan.program(of: project, from: from, to: to, checkpoint: Task.checkCancellation).count
            guard shots > 0 else { throw Failure.picture }
        }
        return MusicClipPlan.Clip(range: start...stop, firstBar: first + 1, lastBar: first + 8,
                                  seconds: duration, anchor: .playhead, shots: shots, cues: cues)
    }

    /// Last arranged musical material available for a whole-bar export.
    static func musicEnd(in project: Project, before stop: Tick) throws -> Double {
        let map = project.tempoMap
        // A clip may contain intentional rests. Its placement, never a renderer's
        // tail or the duration of a video, establishes the length of the music.
        let solo = project.tracks.contains { $0.mixer.isSoloed }
        var end = 0.0
        for track in project.tracks where !track.mixer.isMuted && (!solo || track.mixer.isSoloed) {
            try Task.checkCancellation()
            if track.kind == .instrument {
                let lengths = Dictionary(track.clips.filter { !$0.notes.isEmpty }.map { ($0.id, $0.length) },
                                         uniquingKeysWith: { first, _ in first })
                for placement in track.placements where placement.start < stop {
                    guard let length = lengths[placement.clip] else { continue }
                    end = max(end, map.seconds(at: placement.start + length))
                }
            } else if track.kind == .audio {
                for region in track.playedRegions(in: project) where region.start < stop {
                    guard let file = project.mediaFile(region.media), file.kind == .audio, file.hasUsableFormat else { continue }
                    if region.warpBPM == nil {
                        end = max(end, map.seconds(at: region.start) + Double(region.length) / file.sampleRate)
                    } else if let tick = Arranging.end(of: region, in: project) {
                        end = max(end, map.seconds(at: tick))
                    }
                }
            }
        }
        return end
    }

    /// Copy the approved movie and its decoded PCM into a new video sampler.
    /// Each pad starts on the original project clock, even across a tempo ramp.
    /// The caller commits both media files and this batch in one transaction.
    public static func resample(_ clip: MusicClipPlan.Clip, in project: Project, generation: Int,
                                movie: MediaFile, audio: MediaFile) throws -> (TrackID, [Command]) {
        let start = clip.range.lowerBound
        let meter = project.meterMap
        let first = meter.bar(at: start)
        let map = project.tempoMap
        guard start >= 0, clip.range.upperBound <= MusicalTime.maximumTick, meter.isBarLine(start),
              meter.tick(ofBar: first + 8) == clip.range.upperBound,
              clip.seconds <= VideoPadPlan.maximumSeconds, movie.duration <= VideoPadPlan.maximumSeconds,
              audio.sampleRate == VideoPadPCM.rate, abs(movie.duration - clip.seconds) <= 1 / 30.0 + 1 / 600.0,
              abs(map.seconds(at: clip.range.upperBound) - map.seconds(at: start) - clip.seconds) <= 1 / VideoPadPCM.rate
        else { throw Failure.range }
        let base = (map.seconds(at: start) * audio.sampleRate).rounded()
        let pads = (0..<8).map { bar in
            let tick = meter.tick(ofBar: first + Int64(bar))
            let absolute = (map.seconds(at: tick) * audio.sampleRate).rounded()
            return SampleSlice(start: Int(absolute - base))
        }
        let insert = Command.addMedia(movie)
        var scratch = project
        try insert.apply(to: &scratch)
        guard let pending = VideoPadPlan.Pending(source: movie, track: nil, in: scratch,
                                                 documentGeneration: generation),
              let batch = pending.commands(in: scratch, documentGeneration: generation, audio: audio, slices: pads)
        else { throw Failure.picture }
        return (pending.trackID, [insert] + batch)
    }
}
