import Foundation

/// A proposal only. The song keeps ordinary tracks and regions, so Undo, stem export,
/// spatial editing and reopening do not depend on the analyzer or on a network service.
public enum FilmSoundPlan {
    public enum Failure: String, LocalizedError {
        case material = "Choose a sound for each enabled cue. Use up to 24 short effects."
        case bounds = "A cue or its sound is outside the song timeline."
        case peak = "The source peak cannot be brought into range. Use a quieter file."
        case changed = "The song or its media changed. Refresh the sounds and cues before applying."
        case picture = "No visible video in this range. Arrange a movie or add a cue at the playhead."
        case capacity = "Remove a sound or use a shorter one. The local sound tray is full."
        case preview = "The preview could not start. Check the audio output and try again."
        public var errorDescription: String? { rawValue }
    }

    public struct Event: Sendable {
        public let cue: FilmPictureCue
        public let file: MediaFile
        public let anchor: Double
        public let peak: Double
        public init(cue: FilmPictureCue, file: MediaFile, anchor: Double, peak: Double) {
            self.cue = cue
            self.file = file
            self.anchor = anchor
            self.peak = peak
        }
    }

    public struct Region: Sendable {
        public let cue: FilmPictureCue
        public let file: MediaFile
        public let start: Tick
        public let offset: Int
        public let gainDB: Double
        public let fadeIn: Int
        public let fadeOut: Int
        public let underCaption: Bool
        public var length: Int { file.frameCount - offset }
    }

    /// Align the measured attack (or sweep crest), including at project zero. At an
    /// in-between time, trim the fractional tick off the file where preroll permits.
    /// No accumulated frame rounding across tempo changes or variable frame rates.
    public static func arrange(_ events: [Event], in project: Project, targetDB: Double,
                               protectCaptions: Bool, beatGrid: Bool) throws -> [Region] {
        guard (1...24).contains(events.count), (-36 ... -9).contains(targetDB) else { throw Failure.material }
        let map = project.tempoMap
        let end = map.seconds(at: MusicalTime.maximumTick)
        let captions = protectCaptions ? project.subtitles.map { (map.seconds(at: $0.start), map.seconds(at: $0.end)) } : []
        var result: [Region] = []
        for event in events {
            let file = event.file, cue = event.cue
            guard file.kind == .audio, file.hasUsableFormat, file.duration <= 8,
                  file.frameCount <= 768_000, (8_000...192_000).contains(file.sampleRate),
                  (0..<file.duration).contains(event.anchor), event.peak > 0, event.peak.isFinite,
                  (0...1).contains(cue.strength) else { throw Failure.material }
            guard (0..<end).contains(cue.seconds) else { throw Failure.bounds }
            let target: Double
            if beatGrid {
                let grid = Double(MusicalTime.ticksPerQuarter) / 4
                let snapped = (map.position(atSeconds: cue.seconds) / grid).rounded() * grid
                target = map.seconds(atPosition: snapped)
            } else {
                target = cue.seconds
            }
            guard (0..<end).contains(target) else { throw Failure.bounds }
            let ideal = max(0, target - event.anchor)
            let floorTick = map.tick(atSeconds: ideal)
            let next = floorTick + 1
            let upper = map.seconds(at: next)
            let lower = map.seconds(at: floorTick)
            let roundUp = upper <= target || upper - ideal < ideal - lower
            let start = ideal - lower < 0.5 / file.sampleRate ? floorTick : (roundUp ? next : floorTick)
            let begin = map.seconds(at: start)
            let anchorFrame = Int((event.anchor * file.sampleRate).rounded())
            guard start >= 0, start < MusicalTime.maximumTick, anchorFrame < file.frameCount else { throw Failure.bounds }
            let trim = Int(((begin + event.anchor - target) * file.sampleRate).rounded())
            let offset = min(anchorFrame, max(0, trim))
            let length = file.frameCount - offset
            let stop = begin + Double(length) / file.sampleRate
            guard length > 0, stop <= end else { throw Failure.bounds }
            let overlaps = captions.contains { $0.0 < stop && begin < $0.1 }
            let level = targetDB - 20 * log10(event.peak) - (overlaps ? 6 : 0)
            guard level >= AudioRegion.gainRange.lowerBound else { throw Failure.peak }
            let fadeIn = min(anchorFrame - offset, Int(file.sampleRate * 0.001), length / 4)
            let fadeOut = min(Int(file.sampleRate * 0.005), length / 4, file.frameCount - anchorFrame - 1)
            let resolved = FilmPictureCue(seconds: target, kind: cue.kind, strength: cue.strength)
            result.append(Region(cue: resolved, file: file, start: start, offset: offset,
                                 gainDB: min(12, level), fadeIn: fadeIn, fadeOut: fadeOut, underCaption: overlaps))
        }
        // Conservative bound on the sum of simultaneous effects. Existing music and
        // all of its master processing stay untouched.
        return try result.map { region in
            let from = map.seconds(at: region.start)
            let to = from + Double(region.length) / region.file.sampleRate
            let count = result.filter { other in
                let time = map.seconds(at: other.start)
                return time < to && time + Double(other.length) / other.file.sampleRate > from
            }.count
            let attenuation = max(0, targetDB + 20 * log10(Double(max(1, count))) + 3)
            guard AudioRegion.gainRange.contains(region.gainDB - attenuation) else { throw Failure.peak }
            return Region(cue: region.cue, file: region.file, start: region.start, offset: region.offset,
                          gainDB: region.gainDB - attenuation, fadeIn: region.fadeIn, fadeOut: region.fadeOut,
                          underCaption: region.underCaption)
        }
    }

    public static func commands(_ regions: [Region], in project: Project, spatial: Bool) throws -> [Command] {
        guard (1...24).contains(regions.count) else { throw Failure.material }
        var media = Dictionary(project.media.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var commands: [Command] = []
        var tracks: [FilmSoundKind: TrackID] = [:]
        for item in regions {
            let file = item.file, kind = item.cue.kind
            guard AudioRegion.gainRange.contains(item.gainDB) else { throw Failure.peak }
            if let existing = media[file.id] {
                guard existing == file else { throw Failure.changed }
            } else {
                media[file.id] = file
                commands.append(.addMedia(file))
            }
            let track: TrackID
            if let id = tracks[kind] {
                track = id
            } else {
                track = TrackID()
                tracks[kind] = track
                let title = Names.unique("SFX · " + kind.rawValue.capitalized, taken: project.tracks.map(\.name))
                commands.append(.addTrack(id: track, name: title, kind: .audio, index: nil))
                if spatial {
                    let pose = position(kind)
                    commands.append(.setSpatialPosition(track: track, position: pose))
                    commands.append(.setPan(.track(track), pan: -pose.azimuth / 90))
                }
            }
            let id = RegionID()
            commands += [.placeAudio(track: track, id: id, media: file.id, start: item.start),
                         .trimRegion(track: track, id, offset: item.offset, length: item.length),
                         .setRegionFades(track: track, id, fadeIn: item.fadeIn, fadeOut: item.fadeOut,
                                         fadeInCurve: .linear, fadeOutCurve: .linear),
                         .setRegionGain(track: track, id, gainDB: item.gainDB)]
        }
        return commands
    }

    /// A restrained initial layout, still editable on each track.
    public static func position(_ kind: FilmSoundKind) -> SpatialPosition {
        switch kind {
        case .hit: .init(azimuth: 0, elevation: 0, distance: 1)
        case .click: .init(azimuth: 12, elevation: 0, distance: 1)
        case .whoosh: .init(azimuth: -36, elevation: 10, distance: 1)
        case .rise: .init(azimuth: 24, elevation: 30, distance: 1)
        case .chime: .init(azimuth: -18, elevation: 20, distance: 1)
        }
    }
}
