import Foundation

/// One note heard in an audio region (A2M), as the app hands it over from EchoelDSP's
/// `NoteTranscriber`: seconds from the region's first frame, its fundamental in hertz and a
/// velocity. Core does not know the transcriber; this is the plain result it reads.
public struct HeardNote: Equatable, Sendable {
    public var start: Double
    public var length: Double
    public var hertz: Double
    public var velocity: Int
    /// Its pitch may not be one that was played: shown in the preview, never dropped on its own.
    public var isUncertain: Bool
    /// The pitch as it moved: seconds from the note's start, hertz, rising in time.
    public var contour: [Point]
    /// What the musician decided in the preview: a correction in semitones, and whether it is taken.
    public var semitones = 0
    public var isTaken = true

    public struct Point: Equatable, Sendable {
        public var time: Double
        public var hertz: Double

        public init(time: Double, hertz: Double) {
            self.time = time
            self.hertz = hertz
        }
    }

    public init(start: Double, length: Double, hertz: Double, velocity: Int, isUncertain: Bool = false, contour: [Point] = []) {
        self.start = start
        self.length = length
        self.hertz = hertz
        self.velocity = velocity
        self.isUncertain = isUncertain
        self.contour = contour
    }
}

/// Convert to MIDI (A2M, 2026-11-04): the notes heard in an audio region become a MIDI clip at the
/// region's place on the timeline, on a new instrument track or a chosen one — through the one door,
/// as ONE undo step (`ProjectStore.perform(_:title:)`). Pure: the hearing happens in the app, off
/// the main thread; this turns seconds into ticks over the song's tempo map (or the region's warp),
/// optionally onto the magnet's grid and into the song's key, and builds the commands. The clip
/// sounds with the region: its transposition, a re-pitching warp and its gain count, and a note is
/// written where the song's swing puts it on what was heard. Monophonic: one voice in, one voice
/// out — a later note cuts the one before it.
public enum AudioToMIDI {
    /// What the musician chose: the grid the notes land on (`.off` keeps them where they were
    /// heard) and whether their pitches move into the song's key and scale.
    public struct Options: Equatable, Sendable {
        public var snap: SnapGrid
        public var snapsToKey: Bool
        /// Whether each note keeps the way its pitch moved — vibrato, a slide, singing sharp — as
        /// its own bend.
        public var keepsPitchCurve: Bool

        public init(snap: SnapGrid = .off, snapsToKey: Bool = false, keepsPitchCurve: Bool = false) {
            self.snap = snap
            self.snapsToKey = snapsToKey
            self.keepsPitchCurve = keepsPitchCurve
        }
    }

    /// What a hearing was made of. While the preview is open the song may change: the notes still
    /// belong to it as long as the region plays the same stretch of the same file.
    public struct Basis: Equatable, Sendable {
        let track: TrackID
        let region: RegionID
        let file: MediaFile
        let offset: Int
        let length: Int

        public init?(track: TrackID, region: RegionID, in project: Project) {
            guard let found = project.track(track)?.regions.first(where: { $0.id == region }),
                  let file = project.mediaFile(found.media) else { return nil }
            self.track = track
            self.region = region
            self.file = file
            offset = found.offset
            length = found.length
        }

        public func holds(in project: Project) -> Bool { Self(track: track, region: region, in: project) == self }
    }

    /// What a heard note became in the clip: which one it was, for the preview's list.
    public struct Made: Equatable, Sendable {
        /// The index in the notes handed in.
        public var heard: Int
        public var note: Note
    }

    /// The range a kept curve is written over, in semitones.
    static let bendRange = 24
    /// A curve point is kept when it moved this far from the last one, in semitones.
    static let bendStep = 0.03

    /// Where the clip goes: a new instrument track (inserted right after the region's track) or an
    /// instrument track already in the song.
    public enum Destination: Equatable, Sendable {
        case newTrack(TrackID)
        case track(TrackID)
    }

    /// The title of the undo step.
    public static let title = "Convert to MIDI"

    /// The MIDI pitch of `hertz` at the song's concert pitch, in 0 … 127; nil for no pitch.
    public static func pitch(ofHertz hertz: Double, concertPitch: Double = 440) -> Int? {
        guard hertz.isFinite, hertz > 0 else { return nil }
        let reference = concertPitch.isFinite && concertPitch > 0 ? concertPitch : 440
        let value = 69 + 12 * Foundation.log2(hertz / reference)
        guard value.isFinite else { return nil }
        return Swift.min(Swift.max(Int(value.rounded()), Note.pitchRange.lowerBound), Note.pitchRange.upperBound)
    }

    /// The tick the clip stands on. Swing moves a clip's notes, not the audio: a region that starts
    /// off an eighth line starts on an earlier written one, and the clip with it — with a grid on
    /// that grid's line, so its notes stand on the lines the note editor counts from the clip.
    static func origin(of region: AudioRegion, in project: Project, snap: SnapGrid = .off) -> Tick {
        let start = written(Double(region.start), in: project)
        return start == region.start ? start : NoteGrid(snap, meter: project.meterMap).line(atOrBefore: start)
    }

    /// The written tick that sounds at the played `position`, rounded down: one region ends where
    /// the next one begins.
    private static func written(_ position: Double, in project: Project) -> Tick {
        Swift.max(0, MusicalTime.integer(Swing(project.context.swing).written(at: position).rounded(.down)))
    }

    /// The clip for `heard` in `region` of `project`: its notes, in ticks from `origin(of:in:)`,
    /// and its length — the region's span on the timeline. Notes outside the region, without a
    /// pitch or with a non-finite number are dropped; each note ends where the next begins at the
    /// latest, so the clip stays one voice. Nil when the song no longer has the region's file.
    public static func clip(heard: [HeardNote], region: AudioRegion, in project: Project,
                            options: Options = Options()) -> (notes: [Note], length: Tick)? {
        made(from: heard, region: region, in: project, options: options).map { ($0.notes.map(\.note), $0.length) }
    }

    /// `clip(heard:region:in:options:)` with the heard note each written one came from.
    public static func made(from heard: [HeardNote], region: AudioRegion, in project: Project,
                            options: Options = Options()) -> (notes: [Made], length: Tick)? {
        guard let file = project.mediaFile(region.media), file.sampleRate > 0, file.sampleRate.isFinite,
              let endPosition = project.position(of: region, atFileFrames: Double(region.length)),
              endPosition.isFinite else { return nil }
        let meter = project.meterMap, tempo = project.tempoMap
        let swing = Swing(project.context.swing)
        let origin = origin(of: region, in: project, snap: options.snap)
        let end = project.context.swing == 0 ? MusicalTime.integer(endPosition.rounded()) : written(endPosition, in: project)
        let length = Swift.max(1, end - origin)
        func tick(_ seconds: Double) -> Tick? {
            guard let position = project.position(of: region, atFileFrames: seconds * file.sampleRate),
                  position.isFinite else { return nil }
            return MusicalTime.integer(swing.written(at: position).rounded()) - origin
        }
        /// How much higher the region sounds than its file, `seconds` into it, as a factor.
        let transposed = Foundation.pow(2, region.playedTransposeCents / 1_200)
        func pitchFactor(_ seconds: Double) -> Double {
            guard region.warpMode == .rePitch, let native = region.warpBPM,
                  let position = project.position(of: region, atFileFrames: seconds * file.sampleRate) else { return transposed }
            return transposed * tempo.bpm(at: MusicalTime.integer(position.rounded(.down))) / native
        }
        // The transcriber's velocity: 126 steps over 48 dB. The region's gain moves it as it moves the level.
        let louder = region.gainDB.map { $0.isFinite ? Int(($0 * 126 / 48).rounded()) : -127 } ?? 0
        let cents = project.context.centsTable()
        func snapped(_ offset: Tick) -> Tick {
            guard options.snap != .off else { return offset }
            return options.snap.nearest(origin + offset, meter: meter) - origin
        }
        let regionSeconds = Double(region.length) / file.sampleRate
        var notes: [Made] = []
        for (index, note) in heard.enumerated().sorted(by: { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }) where note.isTaken {
            guard note.start.isFinite, note.length.isFinite, note.length > 0, note.start < regionSeconds,
                  note.start + note.length > 0,
                  let sung = pitch(ofHertz: note.hertz * pitchFactor(note.start + note.length / 2), concertPitch: project.context.concertPitch),
                  let from = tick(Swift.max(0, note.start)),
                  let to = tick(Swift.min(regionSeconds, note.start + note.length)) else { continue }
            let pitch = Swift.min(Swift.max((options.snapsToKey ? project.context.nearest(sung) : sung) + note.semitones,
                                            Note.pitchRange.lowerBound), Note.pitchRange.upperBound)
            var start = snapped(from)
            var stop = snapped(to)
            if stop <= start {
                // A note shorter than the grid keeps one step of it.
                let step = options.snap.step(at: origin + start, meter: meter) ?? 0
                stop = start + Swift.max(1, step, to - from)
            }
            start = Swift.min(Swift.max(0, start), length - 1)
            stop = Swift.min(stop, length)
            guard stop > start else { continue }
            let velocity = Swift.min(Swift.max(note.velocity + louder, Note.velocityRange.lowerBound), Note.velocityRange.upperBound)
            var bends: [Note.PitchBend] = []
            if options.keepsPitchCurve {
                // The curve counts from where the key it was sung on sounds, so a note moved to
                // another key takes its curve along.
                let key = Double(sung) + cents[sung % 12] / 100
                var last = 0.0
                for point in note.contour where point.time.isFinite && point.hertz.isFinite && point.hertz > 0 {
                    let seconds = note.start + Swift.min(Swift.max(point.time, 0), note.length)
                    guard seconds >= 0, seconds <= regionSeconds, let at = tick(seconds) else { continue }
                    let offset = bends.isEmpty && last == 0 && point == note.contour.first ? 0 : Swift.max(0, at - from)
                    let away = 69 + 12 * Foundation.log2(point.hertz * pitchFactor(seconds) / 440) - key
                    let bent = Swift.min(Swift.max(away, -Double(bendRange)), Double(bendRange))
                    guard offset < stop - start, offset > (bends.last?.offset ?? -1), Swift.abs(bent - last) >= bendStep else { continue }
                    bends.append(Note.PitchBend(offset: offset, semitones: bent, range: bendRange))
                    last = bent
                }
            }
            notes.append(Made(heard: index, note: Note(id: NoteID(), pitch: pitch, velocity: velocity, start: start,
                                                       length: stop - start, pitchBends: bends.isEmpty ? nil : bends)))
        }
        // One voice: of two notes on the same tick the first heard stays, and a note ends where
        // the next begins.
        var voice: [Made] = []
        for next in notes {
            if let last = voice.last?.note, last.start == next.note.start { continue }
            if let last = voice.last?.note, last.start + last.length > next.note.start {
                voice[voice.count - 1].note.length = next.note.start - last.start
            }
            voice.append(next)
        }
        return (voice, length)
    }

    /// The written notes alone, from the one made of heard note `first` on, on a plain synth at tick
    /// 0 with the tempo, meter and tuning they have in the song — for listening before anything is
    /// added. `swingOrigin` is where they stand in the song. Nil when there is nothing to hear.
    public static func audition(_ made: [Made], from first: Int? = nil, region: AudioRegion,
                                in project: Project, snap: SnapGrid = .off) -> (song: Project, swingOrigin: Tick)? {
        let from = first.flatMap { wanted in made.firstIndex { $0.heard == wanted } } ?? 0
        guard made.indices.contains(from), let last = made.last?.note else { return nil }
        let lead = made[from].note.start, clipID = ClipID()
        let notes = made[from...].map { entry in
            var note = entry.note
            note.start -= lead
            return note
        }
        var track = Track(name: "Preview", kind: .instrument)
        track.clips = [Clip(id: clipID, name: "Preview", length: Swift.max(1, last.start + last.length - lead), notes: notes)]
        track.placements = [Placement(clip: clipID, start: 0)]
        let start = origin(of: region, in: project, snap: snap) + lead
        guard let song = VoiceCue.isolated([track], from: project, start: start) else { return nil }
        return (song, start)
    }

    /// Whether a clip already plays on `track` where the region's clip would go: both would sound.
    public static func overlaps(_ track: TrackID, region: AudioRegion, in project: Project) -> Bool {
        guard let target = project.track(track),
              let end = project.position(of: region, atFileFrames: Double(region.length)) else { return false }
        let start = written(Double(region.start), in: project), stop = written(end.rounded(), in: project)
        return target.placements.contains { placement in
            guard let clip = target.clips.first(where: { $0.id == placement.clip }) else { return false }
            return placement.start < stop && placement.start + clip.length > start
        }
    }

    /// The commands of Convert to MIDI: the new track if one is asked for, the clip named after
    /// the file, its notes and its placement where the region starts. Nil when nothing was heard, the
    /// region or its file is gone, or the destination is not an instrument track. Perform them as
    /// one step with `title`.
    public static func commands(heard: [HeardNote], region regionID: RegionID, on trackID: TrackID,
                                in project: Project, destination: Destination, options: Options = Options(),
                                clip clipID: ClipID = ClipID(), placement: PlacementID = PlacementID()) -> [Command]? {
        guard let source = project.track(trackID), let region = source.regions.first(where: { $0.id == regionID }),
              let file = project.mediaFile(region.media),
              let made = clip(heard: heard, region: region, in: project, options: options),
              !made.notes.isEmpty else { return nil }
        let trimmed = file.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = String((trimmed.isEmpty ? "Audio" : trimmed).prefix(Names.maximumLength))
        var commands: [Command] = []
        let target: TrackID
        switch destination {
        case .newTrack(let id):
            guard project.canAddTrack(.instrument) else { return nil }
            // Numbered while another track carries it: one region converted twice gives
            // "Melody MIDI" and "Melody MIDI 2".
            let trackName = project.uniqueTrackName(Names.derived(name, suffix: "MIDI"))
            let index = project.trackIndex(trackID).map { $0 + 1 }
            commands.append(.addTrack(id: id, name: trackName, kind: .instrument, index: index))
            target = id
        case .track(let id):
            guard project.track(id)?.kind == .instrument else { return nil }
            target = id
        }
        commands.append(.createClip(track: target, id: clipID, name: name, length: made.length))
        commands.append(.addNotes(clipID, made.notes))
        commands.append(.placeClip(track: target, id: placement, clip: clipID, start: origin(of: region, in: project, snap: options.snap)))
        return commands
    }
}
