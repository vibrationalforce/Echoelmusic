/// The shared handoff from writing or vocal tools to an existing audio-region editor.
/// Selecting it is read-only: it neither analyses the file nor creates a voice profile.
public enum VocalNoteSource {
    public struct Take: Equatable, Sendable, Identifiable {
        public struct ID: Hashable, Sendable {
            public let track: TrackID
            public let region: RegionID
        }

        public let id: ID
        public let trackName: String
        public let fileName: String
        public let ordinal: Int
        private let original: MediaID
        private let offset: Int
        private let length: Int

        fileprivate init(id: ID, trackName: String, fileName: String, ordinal: Int,
                         original: MediaID, offset: Int, length: Int) {
            self.id = id
            self.trackName = trackName
            self.fileName = fileName
            self.ordinal = ordinal
            self.original = original
            self.offset = offset
            self.length = length
        }

        /// Recheck before opening or modifying a selected clip; a trim or file replacement is a
        /// different source stretch, but adding a bake of this same original stretch is not.
        public func resolve(in project: Project) -> AudioRegion? {
            guard let track = project.track(id.track), track.kind == .audio,
                  let region = track.regions.first(where: { $0.id == id.region }),
                  let slice = VocalNoteSource.originalSlice(region, in: project),
                  slice.file.id == original, slice.offset == offset, region.length == length
            else { return nil }
            return region
        }
    }

    /// Song track order and then timeline order, with an explicit one-track filter for vocal tools.
    public static func takes(in project: Project, only trackID: TrackID? = nil) -> [Take] {
        let media = project.media.reduce(into: [MediaID: MediaFile]()) { $0[$1.id] = $1 }
        return project.tracks.flatMap { track -> [Take] in
            guard track.kind == .audio, trackID == nil || track.id == trackID else { return [] }
            let candidates = track.regions.enumerated().sorted {
                $0.element.start == $1.element.start ? $0.offset < $1.offset : $0.element.start < $1.element.start
            }
            var results: [Take] = []
            for entry in candidates {
                let region = entry.element
                guard let slice = originalSlice(region, file: { media[$0] }) else { continue }
                results.append(Take(id: .init(track: track.id, region: region.id), trackName: track.name,
                                    fileName: slice.file.name, ordinal: results.count + 1,
                                    original: slice.file.id, offset: slice.offset, length: region.length))
            }
            return results
        }
    }

    private static func originalSlice(_ region: AudioRegion, in project: Project) -> (file: MediaFile, offset: Int)? {
        originalSlice(region, file: { project.mediaFile($0) })
    }

    private static func originalSlice(_ region: AudioRegion, file: (MediaID) -> MediaFile?) -> (file: MediaFile, offset: Int)? {
        guard let current = file(region.media), current.kind == .audio,
              let original = file(region.bake?.source ?? region.media), original.kind == .audio,
              original.sampleRate.isFinite, MediaFile.sampleRateRange.contains(original.sampleRate),
              region.offset >= 0, region.length > 0 else { return nil }
        let (offset, overflow) = region.offset.addingReportingOverflow(region.bake?.sourceOffset ?? 0)
        guard !overflow, offset >= 0, offset <= original.frameCount,
              region.length <= original.frameCount - offset
        else { return nil }
        return (original, offset)
    }
}
