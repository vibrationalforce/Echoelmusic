import Foundation

/// A local shooting script. Durations stay in elapsed film time, including when
/// a shot spans a tempo change or ramp in the song.
public struct FilmStoryboard: Codable, Equatable, Sendable {
    public struct Shot: Codable, Equatable, Sendable {
        public var title: String
        public var visual: String
        public var narration: String
        public var durationSeconds: Int
        /// A local copy of the chosen material. Older scripts and ordinary shots omit it.
        public var voxelMaterial: FieldVoxelMaterial?

        public init(title: String, visual: String, narration: String, durationSeconds: Int,
                    voxelMaterial: FieldVoxelMaterial? = nil) {
            self.title = title
            self.visual = visual
            self.narration = narration
            self.durationSeconds = durationSeconds
            self.voxelMaterial = voxelMaterial
        }

        /// Same camera seed as the original illustrations, independent of process and narration.
        public var visualSeed: UInt64 {
            (visual + "\n" + title).utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        }

        public static let framesPerSecond = 24

        /// Shot-local time means that lengthening a preceding shot leaves this one intact.
        public func voxelFrame(at frame: Int) -> FieldLookMotion.Shown? {
            guard let voxelMaterial, (1...30).contains(durationSeconds),
                  frame >= 0, frame < durationSeconds * Self.framesPerSecond else { return nil }
            return FieldVoxel.studioFrame(seed: visualSeed, frame: frame, fps: Self.framesPerSecond, material: voxelMaterial)
        }
    }
    public var title: String
    public var continuity: String
    public var shots: [Shot]

    public init(title: String, continuity: String, shots: [Shot]) {
        self.title = title
        self.continuity = continuity
        self.shots = shots
    }

    public enum Failure: String, LocalizedError {
        case script = "Give the film a title and use one to eight shots."
        case shot = "Each shot needs a title, a visual direction and one to thirty seconds. Shorten long text."
        case length = "A storyboard can run for up to two minutes."
        case material = "A selected take is missing, too short, or starts outside its media file."
        case limit = "The film would pass the supported end of the song."
        case overlap = "Existing subtitles overlap this film. Choose a later start or turn off film subtitles."
        public var errorDescription: String? { rawValue }
    }

    public func validate() throws {
        func present(_ value: String) -> Bool { !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard present(title), title.utf8.count <= 120, continuity.utf8.count <= 1200,
              (1...8).contains(shots.count) else { throw Failure.script }
        for shot in shots {
            guard present(shot.title), shot.title.utf8.count <= 120, present(shot.visual),
                  shot.visual.utf8.count <= 800, shot.narration.utf8.count <= 480,
                  (1...30).contains(shot.durationSeconds) else { throw Failure.shot }
        }
        guard shots.reduce(0, { $0 + $1.durationSeconds }) <= 120 else { throw Failure.length }
    }

    public static func read(_ data: Data) throws -> Self {
        guard data.count <= 32_768 else { throw Failure.script }
        let film = try JSONDecoder().decode(Self.self, from: data)
        try film.validate()
        return film
    }

    public func boundaries(in project: Project, startingAt start: Tick) throws -> [Tick] {
        try validate()
        guard start >= 0, start < MusicalTime.maximumTick else { throw Failure.limit }
        let map = project.tempoMap
        var ticks = [start]
        for shot in shots {
            // From the tick the shot was laid on: counted from the film's start, a start rounded
            // down left up to a tick without picture after a shot of whole seconds.
            let seconds = map.seconds(at: ticks[ticks.count - 1]) + Double(shot.durationSeconds)
            guard seconds <= map.seconds(at: MusicalTime.maximumTick) else { throw Failure.limit }
            let end = map.tick(atSeconds: seconds)
            guard end > ticks[ticks.count - 1] else { throw Failure.limit }
            ticks.append(end)
        }
        return ticks
    }
}

extension FilmStoryboard {
    public struct Media: Sendable {
        public let picture: MediaFile
        public let voice: MediaFile?
        public let sourceSecond: Int
        public let sourceAudio: MediaFile?

        public init(picture: MediaFile, voice: MediaFile?, sourceSecond: Int = 0, sourceAudio: MediaFile? = nil) {
            self.picture = picture
            self.voice = voice
            self.sourceSecond = sourceSecond
            self.sourceAudio = sourceAudio
        }
    }

    /// Builds independent editable video regions, narration and an optional MIDI cue.
    /// Callers apply the complete command list as a single undo step.
    public func placement(in project: Project, at start: Tick, media: [Media],
                          subtitles: Bool, score: Bool) throws -> [Command] {
        let ticks = try boundaries(in: project, startingAt: start)
        guard media.count == shots.count else { throw Failure.material }
        let pictureTrack = TrackID(), voiceTrack = TrackID(), soundTrack = TrackID(), scoreTrack = TrackID()
        var commands: [Command] = [.addTrack(id: pictureTrack, name: title, kind: .video, index: 0)]
        if media.contains(where: { $0.voice != nil }) {
            commands.append(.addTrack(id: voiceTrack, name: "Narration", kind: .audio, index: nil))
        }
        if media.contains(where: { $0.sourceAudio != nil }) {
            commands.append(.addTrack(id: soundTrack, name: "Location sound", kind: .audio, index: nil))
        }
        if score {
            commands += [.addTrack(id: scoreTrack, name: "Film score", kind: .instrument, index: nil),
                         .setVolume(.track(scoreTrack), db: -18)]
        }
        var cues: [SubtitleCue] = []
        var known = Dictionary(project.media.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func register(_ file: MediaFile) throws {
            if let existing = known[file.id] {
                guard existing == file else { throw Failure.material }
            } else {
                known[file.id] = file
                commands.append(.addMedia(file))
            }
        }
        for (index, shot) in shots.enumerated() {
            let file = media[index].picture, voice = media[index].voice
            let offsetSeconds = media[index].sourceSecond
            guard file.kind == .video, file.sampleRate.isFinite, file.sampleRate >= 1, file.sampleRate <= 768_000,
                  offsetSeconds >= 0, offsetSeconds <= 604_800,
                  Double(offsetSeconds + shot.durationSeconds) * file.sampleRate <= Double(file.frameCount) + 0.5 else {
                throw Failure.material
            }
            let from = ticks[index], to = ticks[index + 1]
            try register(file)
            let id = RegionID(), offset = Int((Double(offsetSeconds) * file.sampleRate).rounded())
            let count = min(file.frameCount - offset, Int((Double(shot.durationSeconds) * file.sampleRate).rounded()))
            commands += [.placeVideo(track: pictureTrack, id: id, media: file.id, start: from),
                         .trimRegion(track: pictureTrack, id, offset: offset, length: count)]
            if let voice {
                guard voice.kind == .audio, voice.sampleRate > 0, voice.frameCount > 0,
                      Double(voice.frameCount) / voice.sampleRate <= Double(shot.durationSeconds) + 0.02 else {
                    throw Failure.material
                }
                try register(voice)
                commands.append(.placeAudio(track: voiceTrack, id: RegionID(), media: voice.id, start: from))
            }
            if let audio = media[index].sourceAudio {
                guard audio.kind == .audio, audio.sampleRate.isFinite, (1...768_000).contains(audio.sampleRate), audio.frameCount > 0 else {
                    throw Failure.material
                }
                try register(audio)
                let region = RegionID()
                let duration = min(audio.frameCount, Int((Double(shot.durationSeconds) * audio.sampleRate).rounded()))
                commands += [.placeAudio(track: soundTrack, id: region, media: audio.id, start: from),
                             .trimRegion(track: soundTrack, region, offset: 0, length: duration)]
            }
            if subtitles, !shot.narration.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard !project.subtitles.contains(where: { $0.start < to && from < $0.end }) else { throw Failure.overlap }
                cues.append(SubtitleCue(start: from, end: to, text: shot.narration))
            }
            if score {
                let length = to - from, clip = ClipID()
                let pitch = 48 + project.context.root + [0, 5, 7, 0][index % 4]
                let first = Note(pitch: pitch, velocity: 68, start: 0, length: max(1, length * 3 / 8))
                let second = Note(pitch: pitch + 7, velocity: 55, start: length / 2, length: max(1, length / 3))
                commands += [.createClip(track: scoreTrack, id: clip, name: shot.title, length: length),
                             .addNotes(clip, [first, second]),
                             .placeClip(track: scoreTrack, id: PlacementID(), clip: clip, start: from)]
            }
        }
        if !cues.isEmpty { commands.append(.placeSubtitles(cues)) }
        return commands
    }
}
