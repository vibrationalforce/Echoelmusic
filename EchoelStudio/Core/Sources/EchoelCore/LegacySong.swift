import Foundation

/// Reading a song the earlier Echoelmusic app saved, so a tester who updates keeps their music.
///
/// The earlier app kept the arrangement in `Timeline/timeline.json` (lanes and regions) and the
/// clips the regions point at in `Clips/clips.json` (an array of slots, `null` for an empty
/// one), both in the App Group container; a saved song carries the same two inside its project
/// envelope. Only what this app can play is taken: MIDI lanes become instrument tracks with
/// their notes, mixer level, pan, mute and solo; audio lanes become empty audio tracks; the take
/// a saved row holds beside its song, or without one, becomes a track per role (`LegacyTake`); key,
/// scale, concert pitch and tone system come with them. Bio, video and visual lanes, drum grids,
/// note operators and audio regions are left behind.
///
/// Every element is read leniently — one unreadable lane, region or clip is skipped, not the
/// song — and the project is built through the commands, so it obeys every rule a song made
/// here obeys.
public enum LegacySong {
    /// The earlier app counted 480 ticks to the quarter note.
    static let ticksPerQuarter: Tick = 480

    /// The song built from the earlier app's two files. Throws when neither holds a lane.
    public static func project(timeline: Data, clips: Data, tempo: Double, name: String) throws -> Project {
        let decoder = JSONDecoder()
        let document = try decoder.decode(Timeline.self, from: timeline)
        let slots = (try? decoder.decode([Lenient<Clip?>].self, from: clips)) ?? []
        return try project(document, clips: slots.compactMap { $0.value ?? nil }, tempo: tempo, name: name)
    }

    /// Every song in the earlier app's library (`projects.json`), each with the name it was
    /// saved under. A song whose envelope cannot be read is left out.
    public static func library(_ data: Data) -> [Project] {
        let rows = libraryRows(data)
        return (0..<rows.count).compactMap { rows.project(at: $0) }
    }

    /// The earlier app's library read but not yet converted, so the app can bring the songs over
    /// one at a time and record how far it got (review 2026-10-21).
    public static func libraryRows(_ data: Data) -> Library {
        Library(rows: ((try? JSONDecoder().decode([Lenient<SavedSong>].self, from: data)) ?? []).map(\.value))
    }

    /// The earlier app's songs in one place it wrote to, read but not converted: its open song
    /// first, then its library, so the import can bring them over one at a time, each named by its
    /// key (review 2026-10-21, 2026-10-22).
    public struct Songs: Sendable {
        let timeline: Data?
        let clips: Data
        let tempo: Double
        let tonality: Tonality
        let library: Library

        /// `timeline` and `clips` are the earlier app's open song, nil when it left none; `tempo`
        /// and `tonality` are the ones that song was made in, since the earlier app kept neither
        /// with it.
        public init(timeline: Data?, clips: Data, tempo: Double, tonality: Tonality = Tonality(), library: Library) {
            self.timeline = timeline
            self.clips = clips
            self.tempo = tempo
            self.tonality = tonality
            self.library = library
        }

        /// Every place, the unreadable ones included.
        public var count: Int { (timeline == nil ? 0 : 1) + library.count }

        /// The song in place `index`, or nil when it cannot be read or there is no such place.
        public func project(at index: Int) -> Project? {
            guard let timeline else { return library.project(at: index) }
            guard index == 0 else { return library.project(at: index - 1) }
            guard var song = try? LegacySong.project(timeline: timeline, clips: clips, tempo: tempo, name: "Earlier Song")
            else { return nil }
            tonality.apply(to: &song)
            return song
        }

        /// What names the song in place `index` on every launch, wherever it sits: a digest of
        /// what the earlier app wrote for it, without converting it. The same song read from
        /// another place the earlier app wrote to, or after it saved another song ahead of this
        /// one, has the same key; a song saved again with changes has another. Nil when there is
        /// no such place or its row holds no song at all.
        public func key(at index: Int) -> String? {
            guard let timeline else { return library.key(at: index) }
            guard index == 0 else { return library.key(at: index - 1) }
            return "t" + LegacySong.digest([timeline, clips])
        }

        /// Whether builds up to 10107 knew the song in place `index` by the key it has now. An
        /// import they finished brought it over, or left out what cannot be read here either.
        public func hadThisKeyBefore(at index: Int) -> Bool {
            guard timeline != nil else { return library.hadThisKeyBefore(at: index) }
            return index == 0 || library.hadThisKeyBefore(at: index - 1)
        }
    }

    /// The rows of the earlier app's library. A row keeps its place whether or not it can be read,
    /// so an index names the same song on every launch.
    public struct Library: Sendable {
        let rows: [SavedSong?]

        /// Every row, the unreadable ones included.
        public var count: Int { rows.count }

        /// See `Songs.key(at:)`. A row whose song holds no note is its take, so the take's notes are
        /// part of its key: rows without a song share a few names and tempos, and builds up to
        /// 10107 left them out or brought an empty song over, under the key without the notes.
        public func key(at index: Int) -> String? {
            guard rows.indices.contains(index), let row = rows[index] else { return nil }
            var parts = [Data((row.name ?? "").utf8), Data((row.bpm.map { "\($0)" } ?? "").utf8), row.session ?? Data()]
            if let take = row.takeAlone { parts.append(take.identity) }
            return "r" + LegacySong.digest(parts)
        }

        /// See `Songs.hadThisKeyBefore(at:)`.
        func hadThisKeyBefore(at index: Int) -> Bool {
            guard rows.indices.contains(index), let row = rows[index] else { return false }
            return row.takeAlone == nil
        }

        /// The song in row `index` with the name it was saved under, and the row's own take when the
        /// song does not hold it; nil when neither can be read, or there is no such row.
        public func project(at index: Int) -> Project? {
            guard rows.indices.contains(index), let row = rows[index] else { return nil }
            let envelope = row.envelope, take = row.take
            let tempo = envelope?.timebase?.tempoMap?.entries.first?.bpm ?? row.bpm ?? Tempo.defaultBPM
            let name = row.name ?? envelope?.meta?.name ?? "Imported Song"
            var song: Project
            if let envelope, let read = try? LegacySong.project(envelope.content.timeline, clips: envelope.clips, tempo: tempo, name: name) {
                song = read
            } else if take != nil, let empty = try? LegacySong.emptyProject(tempo: tempo, name: name) {
                song = empty
            } else {
                return nil
            }
            // The earlier app wrote its take into a clip of the song where there was room. Where the
            // song has notes and the take is not among them, it comes along muted: nothing is lost,
            // and nothing sounds that the song did not play.
            let played = envelope?.playedClips ?? []
            if let take, !played.contains(where: take.isIn) {
                try? take.place(in: &song, muted: !played.isEmpty)
            }
            row.tonality(envelope?.musical?.value).apply(to: &song)
            return song
        }
    }

    /// FNV-1a over the parts, each led by its length so two parts never read as one: the same
    /// bytes give the same key on every launch and every platform, which `Hasher` does not.
    static func digest(_ parts: [Data]) -> String {
        let prime: UInt64 = 0x0000_0100_0000_01b3
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for part in parts {
            var length = UInt64(part.count)
            for _ in 0..<8 {
                hash = (hash ^ (length & 0xff)) &* prime
                length >>= 8
            }
            for byte in part { hash = (hash ^ UInt64(byte)) &* prime }
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }

    // MARK: - Conversion

    static func project(_ document: Timeline, clips: [Clip], tempo: Double, name: String) throws -> Project {
        let lanes = document.lanes.compactMap(\.value)
        guard !lanes.isEmpty else {
            throw CommandError.invalidValue(parameter: "timeline", reason: "the song has no lanes")
        }
        var project = try emptyProject(tempo: tempo, name: name)
        let clipsByID = Dictionary(clips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let regions = document.regions.compactMap(\.value)
        for (number, lane) in lanes.enumerated() {
            let kind: TrackKind
            switch lane.kind {
            case "midi": kind = .instrument
            case "audio": kind = .audio
            default: continue
            }
            // A song with more lanes than this app has voices keeps the first ones that fit.
            guard project.canAddTrack(kind) else { continue }
            let track = TrackID()
            try Command.addTrack(id: track, name: safeName(lane.name ?? "", fallback: "Track \(number + 1)"),
                                 kind: kind, index: nil).apply(to: &project)
            try mix(lane, onto: track, in: &project)
            guard kind == .instrument else { continue }
            if lane.builtinInstrument == "drums" {
                try Command.setInstrumentDevice(track, .drums).apply(to: &project)
            }
            let own = regions.filter { $0.laneID == lane.id }.sorted { $0.startTick < $1.startTick }
            try place(own, of: lane, clips: clipsByID, tempo: tempo, on: track, in: &project)
        }
        return project
    }

    static func emptyProject(tempo: Double, name: String) throws -> Project {
        var project = Project()
        try Command.renameProject(name: safeName(name, fallback: "Imported Song")).apply(to: &project)
        try Command.setTempo(bpm: tempo.isFinite ? Swift.min(Swift.max(tempo, Tempo.range.lowerBound), Tempo.range.upperBound)
                                                 : Tempo.defaultBPM).apply(to: &project)
        return project
    }

    /// A scale by the name the earlier app wrote. Three of them are called otherwise here.
    static func scale(named name: String) -> Scale? {
        switch name {
        case "pentatonicMajor": .majorPentatonic
        case "pentatonicMinor": .minorPentatonic
        case "bluesMinor": .blues
        default: Scale(rawValue: name)
        }
    }

    /// Level 0…2 (1 is unity) as a fader in dB, pan −1…+1, mute and solo.
    static func mix(_ lane: Lane, onto track: TrackID, in project: inout Project) throws {
        let level = Double(lane.level ?? 1)
        if level.isFinite, level != 1 {
            let db = level > 0 ? 20 * Foundation.log10(level) : MixerStrip.volumeRange.lowerBound
            try Command.setVolume(.track(track), db: Swift.min(Swift.max(db, MixerStrip.volumeRange.lowerBound),
                                                               MixerStrip.volumeRange.upperBound)).apply(to: &project)
        }
        if let pan = lane.pan.map(Double.init), pan.isFinite, pan != 0 {
            try Command.setPan(.track(track), pan: Swift.min(Swift.max(pan, -1), 1)).apply(to: &project)
        }
        if lane.isMuted == true { try Command.setMute(track, true).apply(to: &project) }
        if lane.isSoloed == true { try Command.setSolo(track, true).apply(to: &project) }
    }

    /// Each region plays its clip from its offset for its length, so each distinct stretch of a
    /// clip becomes one clip here, placed wherever a region played it.
    static func place(_ regions: [Region], of lane: Lane, clips: [UUID: Clip], tempo: Double, on track: TrackID,
                      in project: inout Project) throws {
        struct Stretch: Hashable { var clip: UUID; var offset: Tick; var length: Tick; var transpose: Int }
        var made: [Stretch: ClipID] = [:]
        for region in regions {
            guard let source = clips[region.clipID], source.kind == "midi" || source.kind == nil else { continue }
            guard let length = converted(region.lengthTicks), length > 0, let start = converted(region.startTick),
                  let offset = trimIn(of: region, tempo: tempo) else { continue }
            let stretch = Stretch(clip: region.clipID, offset: offset, length: length,
                                  transpose: semitones(lane.transposeSemitones) + semitones(region.transposeSemitones))
            let id: ClipID
            if let existing = made[stretch] {
                id = existing
            } else {
                id = ClipID()
                try Command.createClip(track: track, id: id, name: safeName(source.name ?? "", fallback: "Part"),
                                       length: length).apply(to: &project)
                let notes = (source.melody?.notes ?? []).compactMap { $0.value }.compactMap {
                    note($0, from: stretch.offset, length: length, transpose: stretch.transpose)
                }
                if !notes.isEmpty { try Command.addNotes(id, notes).apply(to: &project) }
                made[stretch] = id
            }
            try Command.placeClip(track: track, id: PlacementID(), clip: id, start: start).apply(to: &project)
        }
    }

    /// Where a region starts playing its clip, as the earlier app played it
    /// (`RegionNoteWindow.effectiveOffsetTicks`): the tick field when it is above 0, else the
    /// seconds field at the song's tempo — a region saved before the tick field existed carries
    /// only seconds — held to its sixteenth grid, in this format's ticks. Nil when the numbers do
    /// not fit a song (review 2026-10-23: split and front-trimmed parts played from the start).
    static func trimIn(of region: Region, tempo: Double) -> Tick? {
        var raw: Tick = 0
        if let ticks = region.contentOffsetTicks, ticks > 0 {
            raw = ticks
        } else if let seconds = region.contentOffsetSeconds?.value, seconds.isFinite, seconds > 0,
                  tempo.isFinite, tempo > 0 {
            let old: Double = (seconds * tempo / 60 * Double(ticksPerQuarter)).rounded()
            guard old < Double(MusicalTime.maximumTick) else { return nil }
            raw = Tick(old)
        }
        let step = ticksPerQuarter / 4
        let (nearest, overflow) = raw.addingReportingOverflow(step / 2)
        guard !overflow else { return nil }
        return converted(nearest / step * step)
    }

    /// A note of the earlier app in this clip's time, or nil when it lies outside the stretch or
    /// leaves the keyboard.
    static func note(_ old: Note, from offset: Tick, length: Tick, transpose: Int) -> EchoelCore.Note? {
        guard let oldStart = old.startTick ?? steps(old.startStep ?? 0),
              let oldLength = old.lengthTicks ?? steps(old.lengthSteps ?? 1),
              let scaledStart = converted(oldStart) else { return nil }
        // Both lie within a song, so the difference cannot overflow.
        let start = scaledStart - offset
        guard start >= 0, start < length else { return nil }
        let (pitch, overflow) = old.pitch.addingReportingOverflow(transpose)
        guard !overflow, EchoelCore.Note.pitchRange.contains(pitch) else { return nil }
        let noteLength = oldLength > 0 ? converted(oldLength) ?? MusicalTime.maximumTick : 1
        // Held to 0…1 before it becomes an Int: a damaged file's 1e30 would trap the conversion.
        let velocity = Double(old.velocity ?? 0.8)
        let midi = velocity.isFinite ? Int((Swift.min(Swift.max(velocity, 0), 1) * 127).rounded()) : 100
        return EchoelCore.Note(pitch: pitch,
                               velocity: Swift.min(Swift.max(midi, EchoelCore.Note.velocityRange.lowerBound),
                                                   EchoelCore.Note.velocityRange.upperBound),
                               start: start, length: Swift.min(Swift.max(noteLength, 1), MusicalTime.maximumTick))
    }

    static var scale: Tick { MusicalTime.ticksPerQuarter / ticksPerQuarter }

    /// Ticks of the earlier app in this format's ticks, or nil when they overflow or lie outside a
    /// song. Every number in its files is read through here: a damaged file holds anything.
    static func converted(_ ticks: Tick) -> Tick? {
        let (value, overflow) = ticks.multipliedReportingOverflow(by: scale)
        return overflow || value < 0 || value > MusicalTime.maximumTick ? nil : value
    }

    /// Sixteenth steps in the earlier app's ticks, or nil on overflow.
    static func steps(_ steps: Tick) -> Tick? {
        let (value, overflow) = steps.multipliedReportingOverflow(by: ticksPerQuarter / 4)
        return overflow ? nil : value
    }

    /// A transpose of the earlier app, held to more than the keyboard spans so a sum cannot overflow.
    static func semitones(_ value: Int?) -> Int {
        Swift.min(Swift.max(value ?? 0, -256), 256)
    }

    static func safeName(_ name: String, fallback: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        return String(trimmed.prefix(Names.maximumLength))
    }

    // MARK: - The earlier app's shapes, only the fields used

    struct Timeline: Decodable {
        var lanes: [Lenient<Lane>]
        var regions: [Lenient<Region>]
    }

    struct Lane: Decodable {
        var id: UUID?
        var name: String?
        var kind: String
        var level: Float?
        var pan: Float?
        var isMuted: Bool?
        var isSoloed: Bool?
        var transposeSemitones: Int?
        var builtinInstrument: String?
    }

    struct Region: Decodable {
        var laneID: UUID
        var clipID: UUID
        var startTick: Tick
        var lengthTicks: Tick
        var contentOffsetTicks: Tick?
        /// The trim-in before the tick field existed; read leniently, so a damaged value drops
        /// only itself, never the region.
        var contentOffsetSeconds: Lenient<Double>?
        var transposeSemitones: Int?
    }

    struct Clip: Decodable {
        var id: UUID
        var name: String?
        var kind: String?
        var melody: Melody?
    }

    struct Melody: Decodable {
        var notes: [Lenient<Note>]
    }

    struct Note: Decodable {
        var pitch: Int
        var startTick: Tick?
        var lengthTicks: Tick?
        var startStep: Tick?
        var lengthSteps: Tick?
        var velocity: Float?
    }

    struct SavedSong: Decodable, Sendable {
        var name: String?
        var bpm: Double?
        /// The project envelope, written as base64 by the earlier app's encoder.
        var session: Data?
        /// The row's own take, and what it was made in. Read leniently: a damaged value drops only
        /// itself, never the song.
        var notes: Lenient<[Lenient<LegacyTake.Event>]>?
        var rawTake: Lenient<LegacyTake.Composed>?
        var keyRoot: Lenient<Int>?
        var scaleRaw: Lenient<String>?
        var a4Hz: Lenient<Double>?
        var toneSystemID: Lenient<String>?

        var envelope: Envelope? { session.flatMap { try? JSONDecoder().decode(Envelope.self, from: $0) } }

        /// Nil when the row holds no note that sounds.
        var take: LegacyTake? {
            let sounding = (notes?.value ?? []).compactMap(\.value)
            var take = LegacyTake(length: LegacyTake.ticksPerBar * LegacySong.scale)
            for event in LegacyTake.arrangement(of: rawTake?.value?.events ?? [], sounding: sounding) ?? sounding {
                _ = take.add(event)
            }
            take.fillLastBar()
            return take.parts.isEmpty ? nil : take
        }

        /// The take of a row that is nothing else: its song holds no note that is played, or it has none.
        var takeAlone: LegacyTake? { envelope?.playedClips.isEmpty == false ? nil : take }

        /// What the envelope says, and where it says nothing, the row's copy.
        func tonality(_ inner: Tonality?) -> Tonality {
            Tonality(keyRoot: inner?.keyRoot ?? keyRoot?.value, scale: inner?.scale ?? scaleRaw?.value,
                     concertPitch: inner?.concertPitch ?? a4Hz?.value, toneSystem: inner?.toneSystem ?? toneSystemID?.value)
        }
    }

    /// Key, scale, concert pitch and tone system as the earlier app wrote them; nil where it wrote none.
    public struct Tonality: Decodable, Equatable, Sendable {
        var keyRoot: Int?
        var scale: String?
        var concertPitch: Double?
        var toneSystem: String?

        public init(keyRoot: Int? = nil, scale: String? = nil, concertPitch: Double? = nil, toneSystem: String? = nil) {
            self.keyRoot = keyRoot
            self.scale = scale
            self.concertPitch = concertPitch
            self.toneSystem = toneSystem
        }

        private enum CodingKeys: String, CodingKey {
            case keyRoot, scale = "scaleRaw", concertPitch = "a4Hz", toneSystem = "toneSystemID"
        }

        public init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            self.init(keyRoot: try? fields.decode(Int.self, forKey: .keyRoot),
                      scale: try? fields.decode(String.self, forKey: .scale),
                      concertPitch: try? fields.decode(Double.self, forKey: .concertPitch),
                      toneSystem: try? fields.decode(String.self, forKey: .toneSystem))
        }

        /// A value this app does not know leaves its own default in the song.
        func apply(to song: inout Project) {
            // The earlier app folded a root outside the octave into it.
            if let keyRoot { try? Command.setKeyRoot((keyRoot % 12 + 12) % 12).apply(to: &song) }
            if let scale = scale.flatMap(LegacySong.scale(named:)) { try? Command.setScale(scale).apply(to: &song) }
            if let concertPitch { try? Command.setConcertPitch(hertz: concertPitch).apply(to: &song) }
            if let toneSystem { try? Command.setTuning(id: toneSystem).apply(to: &song) }
        }
    }

    struct Envelope: Decodable {
        struct Meta: Decodable { var name: String? }
        struct Timebase: Decodable { var tempoMap: TempoEntries? }
        struct TempoEntries: Decodable { var entries: [Entry]; struct Entry: Decodable { var bpm: Double } }
        struct Content: Decodable {
            var timeline: Timeline
            var clipSlots: [Lenient<Clip?>]
        }
        var meta: Meta?
        var timebase: Timebase?
        var musical: Lenient<Tonality>?
        var content: Content

        var clips: [Clip] { content.clipSlots.compactMap { $0.value ?? nil } }

        /// The clips with notes that a region of a MIDI lane plays: what the song sounds like.
        var playedClips: [Clip] {
            let lanes = Set(content.timeline.lanes.compactMap(\.value).filter { $0.kind == "midi" }.compactMap(\.id))
            let placed = Set(content.timeline.regions.compactMap(\.value).filter { lanes.contains($0.laneID) }.map(\.clipID))
            return clips.filter { clip in
                placed.contains(clip.id) && (clip.melody?.notes.contains { $0.value != nil } ?? false)
            }
        }
    }

    /// One element that may fail to read without failing its array.
    struct Lenient<Value: Decodable>: Decodable {
        var value: Value?
        init(from decoder: Decoder) throws {
            value = try? Value(from: decoder)
        }
    }
}

extension LegacySong.Lenient: Sendable where Value: Sendable {}
