import Foundation

/// A video sampler is an ordinary sliced instrument. The choice of source survives a save,
/// duplicate song and display-name edits in the path of its private PCM file. A build without
/// video pads can still play, cut and export that file as normal audio.
public enum VideoPadPlan {
    public enum Mode: String, CaseIterable, Sendable {
        case hits, cuts, grid, beat
    }

    /// The app decodes from movie time zero. Every pad start is an absolute audio frame.
    public static let maximumSeconds = 30.0

    private static let prefix = "\(MediaFile.directory)/vp1-"

    public static func path(source: MediaID, audio: MediaID) -> String {
        "\(prefix)\(source)-\(audio).wav"
    }

    /// Never treat anything taken from the path as a URL. Require the exact spelling written
    /// above, then resolve only an existing video in the current project by ID.
    public static func sourceID(for audio: MediaFile) -> MediaID? {
        guard audio.kind == .audio, audio.hasUsableFormat, audio.duration <= maximumSeconds,
              audio.path.hasPrefix(prefix),
              let uuid = UUID(uuidString: String(audio.path.dropFirst(prefix.count).prefix(36))) else { return nil }
        let source = MediaID(uuid)
        guard source != audio.id, path(source: source, audio: audio.id) == audio.path else { return nil }
        return source
    }

    private static func matches(_ audio: MediaFile, video: MediaFile, sourceID: MediaID?) -> Bool {
        guard video.kind == .video, video.hasUsableFormat, MediaFile.isSafePath(video.path),
              video.path != audio.path, sourceID == video.id else { return false }
        // Both measurements are in integer frames. Allow the rounding of one output sample.
        return audio.duration <= video.duration + 1 / audio.sampleRate
    }

    /// The sampler needs two frames to interpolate. Reject an unplayable one-frame tail too.
    private static func playable(_ pads: [SampleSlice], frames: Int) -> Bool {
        guard !pads.isEmpty, (try? SampleSlice.validate(pads, frameCount: frames)) != nil else { return false }
        var end = frames
        for pad in pads.reversed() {
            guard end - pad.start >= 2 else { return false }
            end = pad.start
        }
        return true
    }

    public static func source(for track: Track, in project: Project) -> MediaFile? {
        guard track.kind == .instrument, track.instrument.device == .sampler,
              let id = track.instrument.sample, let audio = project.mediaFile(id),
              let videoID = sourceID(for: audio), let video = project.mediaFile(videoID),
              matches(audio, video: video, sourceID: videoID),
              let pads = track.instrument.slices, playable(pads, frames: audio.frameCount) else { return nil }
        return video
    }

    /// Suggested starts, in frames of the PCM file. Analysis times are in seconds. Hits and
    /// picture cuts retain their exact positions, dropping near-duplicates and selecting across
    /// the whole take when it is busy. With no usable boundary the pads divide the take equally.
    public static func slices(mode: Mode, count: Int, frameCount: Int, sampleRate: Double,
                              bpm: Double, onsets: [Double], cuts: [Double]) -> [SampleSlice] {
        guard count > 0, frameCount > 1, frameCount <= MediaFile.maximumFrameCount,
              sampleRate.isFinite, MediaFile.sampleRateRange.contains(sampleRate),
              Double(frameCount) <= sampleRate * maximumSeconds else { return [] }
        let limit = min(count, SampleSlice.maximumCount, frameCount / 2)
        func grid() -> [SampleSlice] {
            (0..<limit).map { SampleSlice(start: frameCount * $0 / limit) }
        }
        switch mode {
        case .grid:
            return grid()
        case .beat:
            guard let tempo = BreakSlicing.usable(bpm) else { return [] }
            // Round each absolute beat independently. A rounded stride drifts on long loops.
            var result: [SampleSlice] = []
            for index in 0..<limit {
                let frame = Int((Double(index) * 60 * sampleRate / tempo).rounded())
                guard frameCount - frame >= 2 else { break }
                result.append(SampleSlice(start: frame))
            }
            return result
        case .hits, .cuts:
            let times = mode == .hits ? onsets : cuts
            let gap = Int((sampleRate * 0.03).rounded(.up))
            let duration = Double(frameCount) / sampleRate
            var starts = [0]
            // Bound before any conversion to Int, including for finite but very large values.
            for time in times.filter({ $0.isFinite && $0 > 0 && $0 < duration }).sorted() {
                let frame = Int((time * sampleRate).rounded())
                guard frame - (starts.last ?? 0) >= gap, frameCount - frame >= gap else { continue }
                starts.append(frame)
            }
            if starts.count == 1 { return grid() }
            let size = min(starts.count, limit)
            return (0..<size).map { SampleSlice(start: starts[$0 * starts.count / size]) }
        }
    }

    /// A snapshot of exactly what the import would replace. Mixing or editing another track
    /// while a file is being decoded is fine. A replacement sampler or another song is not.
    public struct Pending: Sendable {
        public let trackID: TrackID
        private let generation: Int
        private let source: MediaFile
        private let previous: InstrumentSettings?

        public init?(source: MediaFile, track: TrackID?, in project: Project, documentGeneration: Int) {
            guard source.kind == .video, source.hasUsableFormat, MediaFile.isSafePath(source.path),
                  project.mediaFile(source.id) == source else { return nil }
            if let track {
                guard let target = project.track(track), target.kind == .instrument,
                      target.instrument.device == .sampler else { return nil }
                self.trackID = track
                previous = target.instrument
            } else {
                guard project.canAddTrack(.instrument) else { return nil }
                trackID = TrackID()
                previous = nil
            }
            self.source = source
            generation = documentGeneration
        }

        /// Apply the whole batch with ProjectStore.perform(_:title:) only once the PCM file
        /// and buffer are ready. The original film stays in the library, unmodified.
        public func commands(in project: Project, documentGeneration: Int, audio: MediaFile,
                             slices: [SampleSlice]) -> [Command]? {
            guard generation == documentGeneration, project.mediaFile(source.id) == source,
                  VideoPadPlan.matches(audio, video: source, sourceID: VideoPadPlan.sourceID(for: audio)),
                  project.mediaFile(audio.id) == nil, (try? Names.validated(audio.name, parameter: "name")) != nil,
                  !project.media.contains(where: { $0.path == audio.path }),
                  VideoPadPlan.playable(slices, frames: audio.frameCount)
            else { return nil }
            var batch: [Command] = [.addMedia(audio)]
            if let previous {
                guard let target = project.track(trackID), target.kind == .instrument,
                      target.instrument == previous else { return nil }
            } else {
                guard project.track(trackID) == nil, project.canAddTrack(.instrument) else { return nil }
                let requested = Names.derived(source.name, suffix: "Video Pads")
                let name = Names.unique(requested, taken: project.tracks.map(\.name))
                batch.append(.addTrack(id: trackID, name: name, kind: .instrument, index: nil))
                batch.append(.setInstrumentDevice(trackID, .sampler))
            }
            batch.append(.setInstrumentSample(trackID, audio.id))
            batch.append(.setSamplerSlices(trackID, slices))
            return batch
        }
    }
}
