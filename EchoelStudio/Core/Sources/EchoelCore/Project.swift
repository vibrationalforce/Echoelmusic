/// The whole song as plain values. Nothing here knows about audio, views or files —
/// the engine compiles it into a playback plan, the UI draws it, the codec stores it.
/// The only way to change it is a `Command` performed through `ProjectStore`.
public struct Project: Codable, Equatable, Sendable {
    /// Bumped whenever the stored shape changes. A file with a NEWER number is refused
    /// (`ProjectCodec`), so an old build never silently drops what it does not understand.
    /// 2 (2026-10-20): a parameter address is stored as its text form (`docs/FORMAT.md`).
    /// 3 (2026-10-28): `modRoutes`, required; an older file opens with none (wave W2).
    /// 4 (2026-10-29): video tracks and video media files; an older file has neither (wave W7).
    /// 5 (2026-11-27): `bodyTakes`, optional; an older file opens with none (body recording BR-2).
    /// 6: a track can carry an authored 3D object. Older writers would discard the object.
    /// 7: an editable note can carry its MIDI 2.0 pitch curve in note-relative ticks.
    /// 8: MIDI events beyond the playback end are retained, never silently dropped by an older build.
    /// 9: a note's pitch curve can state its own range in semitones; an older build would play it 24 times too narrow.
    /// A moving object can turn the short way behind the listener; an older build would take it past the front.
    public static let currentFormatVersion = 9
    /// Songs without spatial objects remain editable on format-5 builds.
    public static let baselineFormatVersion = 5
    private static func version(for tracks: [Track]) -> Int {
        if tracks.contains(where: { $0.spatialObject?.turnsShortWay != nil }) { return 9 }
        if tracks.contains(where: { $0.clips.contains { $0.hasRangedBends || $0.retainedTail?.hasRangedBends == true } }) { return 9 }
        if tracks.contains(where: { $0.clips.contains { $0.retainedTail != nil } }) { return 8 }
        if tracks.contains(where: { $0.clips.contains(where: \.hasPitchBends) }) { return 7 }
        return tracks.contains { $0.spatialObject != nil } ? 6 : baselineFormatVersion
    }

    /// The reader version required by the current contents, including after undo or track removal.
    public private(set) var formatVersion: Int
    public var name: String
    /// The tempo from tick 0 until the first change.
    public var tempo: Double
    /// Later tempo changes, sorted by tick, each after tick 0 and at a distinct tick.
    public var tempoChanges: [TempoChange]
    /// The first bar's time signature, and every bar's until the first change.
    public var timeSignature: TimeSignature
    /// Later time signatures, sorted by tick, each on a bar line of the one before it.
    public var timeSignatureChanges: [TimeSignatureChange] {
        get { storedSignatureChanges ?? [] }
        set { storedSignatureChanges = newValue.isEmpty ? nil : newValue }
    }
    /// Absent — nil — while there are none, so a song without changes is stored exactly as before.
    private var storedSignatureChanges: [TimeSignatureChange]?
    /// Named positions on the timeline, ticks rising, one per tick (PRO-W1, optional inside
    /// format 4). Shown on the ruler; exported as MIDI markers, WAV cue points and EDL locators.
    public var markers: [Marker] {
        get { storedMarkers ?? [] }
        set { storedMarkers = newValue.isEmpty ? nil : newValue }
    }
    /// Absent — nil — while there are none, so a song without markers is stored exactly as before.
    private var storedMarkers: [Marker]?
    /// The picture the song is written to, with its locked points (optional inside format 5). Absent — nil — without one.
    public var film: Film?
    /// The light show: fixtures, cues and where cues start (CUES, optional inside format 4).
    public var lighting: Lighting {
        get { storedLighting ?? Lighting() }
        set { storedLighting = newValue.isEmpty ? nil : newValue }
    }
    /// Absent — nil — while the song has no rig and no cue, so it is stored exactly as before.
    private var storedLighting: Lighting?
    /// Subtitles on the timeline, starts rising, never overlapping (SUBS, optional inside format 4).
    /// Exported as SRT, WebVTT and OTIO markers.
    public var subtitles: [SubtitleCue] {
        get { storedSubtitles ?? [] }
        set { storedSubtitles = newValue.isEmpty ? nil : newValue }
    }
    /// Absent — nil — while there are none, so a song without subtitles is stored exactly as before.
    private var storedSubtitles: [SubtitleCue]?
    /// Key, scale, tone system, concert pitch and swing — the frame the musician sets.
    public var context: MusicalContext
    public var tracks: [Track] {
        didSet { formatVersion = Self.version(for: tracks) }
    }
    public var scenes: [Scene]
    public var master: MixerStrip
    /// Effects on the master mix, in order, after the master fader — where a final limiter goes.
    /// Tracks on their own outputs skip the master, and its inserts with it.
    public var masterInserts: [Insert] {
        get { storedMasterInserts.known }
        set { storedMasterInserts.known = newValue }
    }
    /// The master inserts as stored, with any kept from a newer build (`NewerSongParts.swift`).
    var storedMasterInserts: KeptList<Insert>
    /// Audio and video files imported into the song, in import order.
    public var media: [MediaFile]
    /// Controllers learned for this song, one target per control.
    public var midiMappings: [MIDIMapping]
    /// Parameters that move over time, one lane per parameter.
    public var automation: [AutomationLane]
    /// Sources (body, LFO, macro, controller) that move parameters, each by its own depth. Nothing
    /// plays them yet; the arithmetic is `Modulation`. Routes kept from a newer build are not here.
    public var modRoutes: [ModulationRoute] {
        get { storedRoutes.known }
        set { storedRoutes.known = newValue }
    }
    /// The routes as stored, with any kept from a newer build (`NewerSongParts.swift`).
    var storedRoutes: KeptList<ModulationRoute>
    /// How body sources moved while Record ran (body recording BR-2, format 5): at most one take per
    /// source, in the order of `ModulationSource.allCases` as the commands keep them. Takes kept
    /// from a newer build are not here (`keptBodyTakeCount`).
    public var bodyTakes: [BodyTake] {
        get { storedBodyTakes?.known ?? [] }
        set {
            var list = storedBodyTakes ?? BodyTakeList()
            list.known = newValue
            storedBodyTakes = list.count == 0 ? nil : list
        }
    }
    /// The takes as stored, with any kept from a newer build (`NewerSongParts.swift`). Absent — nil —
    /// while there are none, so a song without a take is stored exactly as before.
    var storedBodyTakes: BodyTakeList?

    public init(
        name: String = "Untitled",
        tempo: Double = Tempo.defaultBPM,
        tempoChanges: [TempoChange] = [],
        timeSignature: TimeSignature = .common,
        tracks: [Track] = [],
        scenes: [Scene] = [],
        master: MixerStrip = MixerStrip(),
        media: [MediaFile] = [],
        midiMappings: [MIDIMapping] = [],
        automation: [AutomationLane] = [],
        masterInserts: [Insert] = [],
        context: MusicalContext = MusicalContext(),
        modRoutes: [ModulationRoute] = [],
        timeSignatureChanges: [TimeSignatureChange] = [],
        markers: [Marker] = []
    ) {
        self.formatVersion = Self.version(for: tracks)
        self.name = name
        self.tempo = tempo
        self.tempoChanges = tempoChanges
        self.timeSignature = timeSignature
        self.context = context
        self.tracks = tracks
        self.scenes = scenes
        self.master = master
        self.media = media
        self.midiMappings = midiMappings
        self.automation = automation
        self.storedMasterInserts = KeptList(known: masterInserts)
        self.storedRoutes = KeptList(known: modRoutes)
        self.storedSignatureChanges = timeSignatureChanges.isEmpty ? nil : timeSignatureChanges
        self.storedMarkers = markers.isEmpty ? nil : markers
    }

    private enum CodingKeys: String, CodingKey {
        case formatVersion, name, tempo, tempoChanges, timeSignature, tracks, scenes, master, media, midiMappings, automation
        case context
        case storedMasterInserts = "masterInserts"
        case storedRoutes = "modRoutes"
        case storedSignatureChanges = "timeSignatureChanges"
        case storedMarkers = "markers"
        case film
        case storedLighting = "lighting"
        case storedSubtitles = "subtitles"
        case storedBodyTakes = "bodyTakes"
    }

    /// Fields added after format 1 shipped decode with their default when absent.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let stored = try c.decode(Int.self, forKey: .formatVersion)
        guard (1...Self.currentFormatVersion).contains(stored) else {
            throw DecodingError.dataCorruptedError(forKey: .formatVersion, in: c,
                                                   debugDescription: "format \(stored) is not 1…\(Self.currentFormatVersion)")
        }
        formatVersion = Self.baselineFormatVersion
        name = try c.decode(String.self, forKey: .name)
        tempo = try c.decode(Double.self, forKey: .tempo)
        tempoChanges = try c.decodeIfPresent([TempoChange].self, forKey: .tempoChanges) ?? []
        timeSignature = try c.decode(TimeSignature.self, forKey: .timeSignature)
        let signatureChanges = try c.decodeIfPresent([TimeSignatureChange].self, forKey: .storedSignatureChanges) ?? []
        storedSignatureChanges = signatureChanges.isEmpty ? nil : signatureChanges
        let markers = try c.decodeIfPresent([Marker].self, forKey: .storedMarkers) ?? []
        storedMarkers = markers.isEmpty ? nil : markers
        film = try c.decodeIfPresent(Film.self, forKey: .film)
        let lighting = try c.decodeIfPresent(Lighting.self, forKey: .storedLighting) ?? Lighting()
        storedLighting = lighting.isEmpty ? nil : lighting
        let subtitles = try c.decodeIfPresent([SubtitleCue].self, forKey: .storedSubtitles) ?? []
        storedSubtitles = subtitles.isEmpty ? nil : subtitles
        tracks = try c.decode([Track].self, forKey: .tracks)
        formatVersion = Self.version(for: tracks)
        if formatVersion > Self.baselineFormatVersion && stored < formatVersion {
            throw DecodingError.dataCorruptedError(forKey: .tracks, in: c, debugDescription: "the stored tracks require format \(formatVersion)")
        }
        scenes = try c.decode([Scene].self, forKey: .scenes)
        master = try c.decode(MixerStrip.self, forKey: .master)
        media = try c.decodeIfPresent([MediaFile].self, forKey: .media) ?? []
        midiMappings = try c.decodeIfPresent([MIDIMapping].self, forKey: .midiMappings) ?? []
        automation = try c.decodeIfPresent([AutomationLane].self, forKey: .automation) ?? []
        storedMasterInserts = KeptList.reading(try c.decodeIfPresent([Insert].self, forKey: .storedMasterInserts) ?? [],
                                               raw: try c.decodeIfPresent([StoredJSON].self, forKey: .storedMasterInserts) ?? [])
        context = try c.decodeIfPresent(MusicalContext.self, forKey: .context) ?? MusicalContext()
        // Format 3 requires the routes; an older file opens with none and never carries the key —
        // a format-2 file with routes in it came from somewhere this reader cannot vouch for.
        if stored < 3 {
            guard !c.contains(.storedRoutes) else {
                throw DecodingError.dataCorruptedError(forKey: .storedRoutes, in: c,
                                                       debugDescription: "format \(stored) has no modulation routes")
            }
            storedRoutes = KeptList()
        } else {
            // Read twice: with its names unread, to tell a route from a newer build from a damaged
            // one, and as JSON, so a route this build keeps is written back as it was.
            let loose = try c.decode([LooseRoute].self, forKey: .storedRoutes)
            let raw = try c.decode([StoredJSON].self, forKey: .storedRoutes)
            storedRoutes = KeptList()
            storedRoutes = try splitRoutes(loose, raw: raw)
        }
        // Video arrived with format 4; an older build never wrote a video track or a video file,
        // so one in an older file came from somewhere this reader cannot vouch for.
        if stored < 4 {
            guard !tracks.contains(where: { $0.kind == .video }) else {
                throw DecodingError.dataCorruptedError(forKey: .tracks, in: c,
                                                       debugDescription: "format \(stored) has no video tracks")
            }
            guard !media.contains(where: { $0.kind == .video }) else {
                throw DecodingError.dataCorruptedError(forKey: .media, in: c,
                                                       debugDescription: "format \(stored) has no video files")
            }
        }
        // Body takes arrived with format 5 (BR-2), optional there; an older build never wrote one, so
        // the key in an older file came from somewhere this reader cannot vouch for. Each take is
        // read with its source unread, to tell a take from a newer build from a damaged one.
        if stored < 5 {
            guard !c.contains(.storedBodyTakes) else {
                throw DecodingError.dataCorruptedError(forKey: .storedBodyTakes, in: c,
                                                       debugDescription: "format \(stored) has no body takes")
            }
        } else {
            let list = BodyTakeList(reading: try c.decodeIfPresent([LooseBodyTake].self, forKey: .storedBodyTakes) ?? [])
            storedBodyTakes = list.count == 0 ? nil : list
        }
    }

    /// Whether one more track of `kind` fits (`Track.limit(for:)`).
    public func canAddTrack(_ kind: TrackKind) -> Bool {
        tracks.lazy.filter { $0.kind == kind }.count < Track.limit(for: kind)
    }

    public func trackIndex(_ id: TrackID) -> Int? {
        tracks.firstIndex { $0.id == id }
    }

    public func track(_ id: TrackID) -> Track? {
        trackIndex(id).map { tracks[$0] }
    }

    /// Where a clip lives. Clip ids are unique across the whole project.
    public func clipLocation(_ id: ClipID) -> (track: Int, clip: Int)? {
        for (t, track) in tracks.enumerated() {
            if let c = track.clips.firstIndex(where: { $0.id == id }) {
                return (t, c)
            }
        }
        return nil
    }

    public func clip(_ id: ClipID) -> Clip? {
        clipLocation(id).map { tracks[$0.track].clips[$0.clip] }
    }

    public func sceneIndex(_ id: SceneID) -> Int? {
        scenes.firstIndex { $0.id == id }
    }
}

/// When an audio track plays its input through its own channel strip.
public enum MonitorMode: String, Codable, Sendable, CaseIterable {
    /// While the track is armed — and only where it cannot howl: through wired headphones, an
    /// interface or a line output, never the device's own speaker, Bluetooth, AirPlay or HDMI, and
    /// the device's own microphone only through wired headphones or an interface.
    case auto
    /// Always, armed or not — under the same rule as `auto`.
    case input = "in"
    /// Never; the interface or the mixer monitors directly.
    case off
}

public enum TrackKind: String, Codable, Sendable, CaseIterable {
    /// Plays MIDI clips into an instrument (own or AUv3).
    case instrument
    /// Plays audio regions (and, later, records from an input).
    case audio
    /// Receives sends from other tracks; holds effects only, no clips.
    case returnTrack
    /// Shows video files on the timeline (format 4): regions of video media, nothing that sounds —
    /// no clips, effects, sends or output. The song's mix is the sound of a video export.
    case video
}

public struct Track: Codable, Equatable, Sendable, Identifiable {
    public var id: TrackID
    public var name: String
    public var kind: TrackKind
    /// Index into the UI palette; the document stores the choice, not a colour value.
    public var colorIndex: Int
    public internal(set) var spatialObject: SpatialObject?
    public var mixer: MixerStrip
    /// The clips this track owns. Arrangement placements and session slots refer to them.
    public var clips: [Clip]
    /// Clips on the arrangement timeline.
    public var placements: [Placement]
    /// Session view: which clip sits in which scene's slot.
    public var slots: [SlotAssignment]
    /// Audio on the timeline, sorted by start — or, on a video track, pictures. Only audio and
    /// video tracks have any, each of its own kind of file.
    public var regions: [AudioRegion]
    /// The synth sound. Instrument tracks play it; other kinds keep the default and ignore it.
    public var instrument: InstrumentSettings
    /// Effects on the track's signal, in order, before its fader and pan. Inserts kept from a newer
    /// build are not here (`keptInsertCount`).
    public var inserts: [Insert] {
        get { storedInserts.known }
        set { storedInserts.known = newValue }
    }
    /// The inserts as stored, with any kept from a newer build (`NewerSongParts.swift`).
    var storedInserts: KeptList<Insert>
    /// Post-fader sends into return tracks, one per return at most. A return track has none.
    public var sends: [Send]
    /// Where the track plays: nil into the master, or the first channel (0-based, even) of a
    /// stereo pair on the audio interface — channel 2 is outputs 3/4. Such a track skips the
    /// master fader; its sends still reach the returns.
    public var output: Int?
    /// Source channel of an imported MIDI-file track (0…15). Native tracks use the exporter’s default allocation.
    public internal(set) var midiFileChannel: UInt8?
    /// The interface input an audio track records from, 0-based; nil is the first. A channel the
    /// interface lacks is kept, and the track records the first until it is back.
    public var input: Int?
    /// How many inputs an audio track records from, `input` first (optional inside format 4,
    /// 2026-11-06): nil is one — mono, the default, stored as before; 2 records `input` and the
    /// next one as left and right. An interface without the pair records as `input` does.
    public var inputChannels: Int?
    /// When an audio track hears its input; other kinds keep `auto` and ignore it. A mode this
    /// build does not know reads as `auto` and is kept under its own name until one is chosen.
    public var monitor: MonitorMode {
        get { MonitorMode(rawValue: monitorName) ?? .auto }
        set { monitorName = newValue.rawValue }
    }
    /// The stored name of a monitoring mode this build does not know, if that is what the track holds.
    public var unrecognizedMonitor: String? { MonitorMode(rawValue: monitorName) == nil ? monitorName : nil }
    private var monitorName = MonitorMode.auto.rawValue
    /// The track's arpeggiator (EDIT-2, optional inside format 4): absent, the track plays its
    /// notes as written. Only an instrument track has one.
    public var arpeggio: Arpeggio?
    /// How an instrument track is written in the score (2026-12-30), nil at concert pitch with the clefs
    /// its range needs. It changes the page and never the sound.
    public var notation: PartNotation?
    /// Take folders (Recovery 4, optional inside format 4): absent — nil — while the track has
    /// none, so a track without takes is stored exactly as before. Read through `takeGroups`.
    var storedTakeGroups: [TakeGroup]?
    /// The arpeggiator while it is switched on, nil otherwise.
    public var playingArpeggio: Arpeggio? {
        guard kind == .instrument, let arpeggio, arpeggio.isOn else { return nil }
        return arpeggio
    }

    /// How many tracks of a kind one song may hold: the engine has exactly this many instrument
    /// voices, smoothed audio channels and return buses, and a track past them would play
    /// silently. The command that would add one is refused instead.
    public static func limit(for kind: TrackKind) -> Int {
        switch kind {
        case .instrument: 32
        case .audio: 64
        case .returnTrack: 8
        case .video: 8
        }
    }

    /// Interface channels a track may name; the device decides how many exist.
    public static let outputChannelLimit = 64
    public static let inputChannelLimit = 64
    /// The most inputs one track records from: a stereo pair.
    public static let maximumInputChannels = 2

    public init(
        id: TrackID = TrackID(),
        name: String,
        kind: TrackKind,
        colorIndex: Int = 0,
        mixer: MixerStrip = MixerStrip(),
        clips: [Clip] = [],
        placements: [Placement] = [],
        slots: [SlotAssignment] = [],
        instrument: InstrumentSettings = InstrumentSettings(),
        regions: [AudioRegion] = [],
        inserts: [Insert] = [],
        sends: [Send] = []
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.colorIndex = colorIndex
        self.mixer = mixer
        self.clips = clips
        self.placements = placements
        self.slots = slots
        self.instrument = instrument
        self.regions = regions
        self.storedInserts = KeptList(known: inserts)
        self.sends = sends
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, colorIndex, mixer, clips, placements, slots, instrument, regions, sends, output, input
        case storedInserts = "inserts"
        case arpeggio, notation
        case monitorName = "monitor"
        case storedTakeGroups = "takeGroups"
        case inputChannels, midiFileChannel, spatialObject
    }

    /// Fields added after format 1 shipped decode with their default when absent.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(TrackID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        // What a track holds follows its kind; a kind from a newer build has no stand-in.
        let kindName = try c.decode(String.self, forKey: .kind)
        guard let known = TrackKind(rawValue: kindName) else { throw UnknownStoredName(field: "track kind", name: kindName) }
        kind = known
        colorIndex = try c.decode(Int.self, forKey: .colorIndex)
        mixer = try c.decode(MixerStrip.self, forKey: .mixer)
        clips = try c.decode([Clip].self, forKey: .clips)
        placements = try c.decode([Placement].self, forKey: .placements)
        slots = try c.decode([SlotAssignment].self, forKey: .slots)
        instrument = try c.decodeIfPresent(InstrumentSettings.self, forKey: .instrument) ?? InstrumentSettings()
        regions = try c.decodeIfPresent([AudioRegion].self, forKey: .regions) ?? []
        storedInserts = KeptList.reading(try c.decodeIfPresent([Insert].self, forKey: .storedInserts) ?? [],
                                         raw: try c.decodeIfPresent([StoredJSON].self, forKey: .storedInserts) ?? [])
        sends = try c.decodeIfPresent([Send].self, forKey: .sends) ?? []
        output = try c.decodeIfPresent(Int.self, forKey: .output)
        input = try c.decodeIfPresent(Int.self, forKey: .input)
        spatialObject = try c.decodeIfPresent(SpatialObject.self, forKey: .spatialObject)
        midiFileChannel = try c.decodeIfPresent(UInt8.self, forKey: .midiFileChannel)
        inputChannels = try c.decodeIfPresent(Int.self, forKey: .inputChannels)
        monitorName = try c.decodeIfPresent(String.self, forKey: .monitorName) ?? MonitorMode.auto.rawValue
        arpeggio = try c.decodeIfPresent(Arpeggio.self, forKey: .arpeggio)
        notation = try c.decodeIfPresent(PartNotation.self, forKey: .notation)
        let groups = try c.decodeIfPresent([TakeGroup].self, forKey: .storedTakeGroups) ?? []
        storedTakeGroups = groups.isEmpty ? nil : groups
    }

    public func clipIndex(_ id: ClipID) -> Int? {
        clips.firstIndex { $0.id == id }
    }

    public func placementIndex(_ id: PlacementID) -> Int? {
        placements.firstIndex { $0.id == id }
    }

    public func clipInSlot(_ scene: SceneID) -> ClipID? {
        slots.first { $0.scene == scene }?.clip
    }
}

public struct MixerStrip: Codable, Equatable, Sendable {
    /// Fader level in dB. The floor stands for silence (−∞ on screen).
    public var volumeDB: Double
    /// −1 is hard left, +1 hard right.
    public var pan: Double
    public var isMuted: Bool
    public var isSoloed: Bool

    public static let volumeRange: ClosedRange<Double> = -144...6
    public static let panRange: ClosedRange<Double> = -1...1

    public init(volumeDB: Double = 0, pan: Double = 0, isMuted: Bool = false, isSoloed: Bool = false) {
        self.volumeDB = volumeDB
        self.pan = pan
        self.isMuted = isMuted
        self.isSoloed = isSoloed
    }
}

public struct Clip: Codable, Equatable, Sendable, Identifiable {
    public var id: ClipID
    public var name: String
    /// Loop length. Notes are positioned relative to the clip start.
    public var length: Tick
    public var notes: [Note] {
        didSet {
            hasPitchBends = notes.contains { $0.pitchBends != nil }
            hasRangedBends = Self.rangedBends(notes)
        }
    }
    /// Keep document-version checks independent of note count when moving a fader.
    private(set) var hasPitchBends: Bool
    /// Whether a curve states its own range (format 9).
    private(set) var hasRangedBends: Bool

    private static func rangedBends(_ notes: [Note]) -> Bool {
        notes.contains { $0.pitchBends?.contains { $0.range != nil } == true }
    }
    /// Set for an audio clip, a session loop on an audio track: the stretch of a file it plays,
    /// from the start of each pass. An audio clip has no notes.
    public var audio: ClipAudio?
    /// Pitch bends and controllers, sorted by start. Only a MIDI clip has them.
    public var controls: [ControlChange]
    /// The inactive suffix: still source data, but never played, exported or selected by note editors.
    /// Keeping it separate leaves all the existing live playback boundaries intact.
    struct RetainedTail: Codable, Equatable, Sendable {
        let sourceLength: Tick
        let notes: [Note]
        let controls: [ControlChange]
        var hasRangedBends: Bool { Clip.rangedBends(notes) }
    }
    var retainedTail: RetainedTail?
    /// Length before an event-bearing tail was hidden, if there is material to recover.
    public var retainedSourceLength: Tick? { retainedTail?.sourceLength }

    mutating func setPlaybackLength(_ newLength: Tick) {
        guard newLength != length else { return }
        if audio != nil { length = newLength; return }
        let sourceLength = max(length, retainedTail?.sourceLength ?? 0)
        // The partitions never share a start tick; appending preserves the order of control
        // changes at the same tick, including the last value that wins.
        let allNotes = notes + (retainedTail?.notes ?? [])
        let allControls = controls + (retainedTail?.controls ?? [])
        length = newLength
        notes = allNotes.filter { $0.start < newLength }
        controls = allControls.filter { $0.start < newLength }
        let hiddenNotes = allNotes.filter { $0.start >= newLength }
        let hiddenControls = allControls.filter { $0.start >= newLength }
        retainedTail = hiddenNotes.isEmpty && hiddenControls.isEmpty ? nil
            : RetainedTail(sourceLength: sourceLength, notes: hiddenNotes, controls: hiddenControls)
    }

    public init(id: ClipID = ClipID(), name: String, length: Tick, notes: [Note] = [], audio: ClipAudio? = nil,
                controls: [ControlChange] = []) {
        self.id = id
        self.name = name
        self.length = length
        self.notes = notes
        self.hasPitchBends = notes.contains { $0.pitchBends != nil }
        self.hasRangedBends = Self.rangedBends(notes)
        self.audio = audio
        self.controls = controls
        self.retainedTail = nil
    }

    private enum CodingKeys: String, CodingKey { case id, name, length, notes, audio, controls, retainedTail }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(ClipID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        length = try c.decode(Tick.self, forKey: .length)
        notes = try c.decode([Note].self, forKey: .notes)
        hasPitchBends = notes.contains { $0.pitchBends != nil }
        hasRangedBends = Self.rangedBends(notes)
        audio = try c.decodeIfPresent(ClipAudio.self, forKey: .audio)
        controls = try c.decodeIfPresent([ControlChange].self, forKey: .controls) ?? []
        retainedTail = try c.decodeIfPresent(RetainedTail.self, forKey: .retainedTail)
    }
}

/// The audio an audio clip plays: `length` frames of a song file from `offset`, at the file's
/// own speed, or stretched to the song's tempo where the clip follows it (`warpBPM`). A pass
/// shorter than the clip's loop leaves silence until the next; a longer one is cut at the loop.
public struct ClipAudio: Codable, Equatable, Sendable {
    public var media: MediaID
    public var offset: Int
    public var length: Int
    /// The tempo the file was played at (`AudioRegion.nativeBPMRange`), heard at import or set by
    /// a command. Kept while the clip does not follow the song's tempo, so switching it back on
    /// finds it. Added inside format 5; an older song has none.
    public var nativeBPM: Double?
    /// Whether the clip follows the song's tempo, its pitch unchanged; absent is false.
    public var followsTempo: Bool?

    public init(media: MediaID, offset: Int = 0, length: Int, nativeBPM: Double? = nil, followsTempo: Bool? = nil) {
        self.media = media
        self.offset = offset
        self.length = length
        self.nativeBPM = nativeBPM
        self.followsTempo = followsTempo
    }

    /// The tempo the clip is stretched from: its `nativeBPM` where it follows the song's tempo and
    /// that tempo is one a region could have. Any other clip plays its file at the file's speed.
    /// A song never holds a tempo out of range, since the reader refuses one as it refuses a
    /// region's; the check here keeps a value made in code from reaching a stretch, as
    /// `AudioRegion.warpBPM` does.
    public var warpBPM: Double? {
        guard followsTempo == true, let nativeBPM, nativeBPM.isFinite, AudioRegion.nativeBPMRange.contains(nativeBPM) else {
            return nil
        }
        return nativeBPM
    }
}

public struct Note: Codable, Equatable, Sendable, Identifiable {
    public var id: NoteID
    public var pitch: Int
    public var velocity: Int
    public var start: Tick
    public var length: Tick {
        didSet {
            if let last = pitchBends?.last, last.offset >= length {
                let kept = pitchBends?.prefix { $0.offset < length } ?? []
                pitchBends = kept.isEmpty ? nil : Array(kept)
            }
        }
    }
    /// Nil in older songs. Each point holds its 32-bit MIDI value until the next point or release.
    public var pitchBends: [PitchBend]?

    public struct PitchBend: Codable, Equatable, Sendable {
        public var offset: Tick
        public var value: UInt32
        /// The semitones full scale stands for, 1 … 96. Nil in a curve recorded for the instrument
        /// that plays it, which then reads it over its own range (the synth 2, video pads 48).
        public var range: Int?

        public static let rangeLimits: ClosedRange<Int> = 1...96

        public init(offset: Tick, value: UInt32, range: Int? = nil) {
            self.offset = offset
            self.value = value
            self.range = range
        }

        /// The point that sounds `semitones` away from the key, held to `range`.
        public init(offset: Tick, semitones: Double, range: Int) {
            let share = Swift.min(Swift.max(semitones.isFinite ? semitones / Double(range) : 0, -1), 1)
            self.init(offset: offset, value: UInt32(clamping: Int64(2_147_483_648) + Int64((share * 2_147_483_648).rounded())), range: range)
        }

        /// How far from the key it sounds on an instrument whose own range is `own`.
        public func semitones(own: Int) -> Double {
            (Double(value) - 2_147_483_648) / 2_147_483_648 * Double(range ?? own)
        }

        /// Clip a note-relative step curve, carrying the sounding value into a cut note.
        static func slice(_ points: [Self]?, from start: Tick, length: Tick) -> [Self]? {
            guard let points else { return nil }
            var kept = points.filter { $0.offset >= start && $0.offset - start < length }
                .map { Self(offset: $0.offset - start, value: $0.value, range: $0.range) }
            if kept.first?.offset != 0, let previous = points.last(where: { $0.offset < start }),
               previous.value != 0x8000_0000 {
                kept.insert(Self(offset: 0, value: previous.value, range: previous.range), at: 0)
            }
            return kept.isEmpty ? nil : kept
        }
    }

    public init(id: NoteID = NoteID(), pitch: Int, velocity: Int = 100, start: Tick, length: Tick, pitchBends: [PitchBend]? = nil) {
        self.id = id
        self.pitch = pitch
        self.velocity = velocity
        self.start = start
        self.length = length
        self.pitchBends = pitchBends
    }

    public static let pitchRange: ClosedRange<Int> = 0...127
    public static let velocityRange: ClosedRange<Int> = 1...127
}

/// A clip on the arrangement timeline. It plays the clip from `start` for one clip length.
public struct Placement: Codable, Equatable, Sendable, Identifiable {
    public var id: PlacementID
    public var clip: ClipID
    public var start: Tick

    public init(id: PlacementID = PlacementID(), clip: ClipID, start: Tick) {
        self.id = id
        self.clip = clip
        self.start = start
    }
}

public struct Scene: Codable, Equatable, Sendable, Identifiable {
    public var id: SceneID
    public var name: String

    public init(id: SceneID = SceneID(), name: String) {
        self.id = id
        self.name = name
    }
}

public struct SlotAssignment: Codable, Equatable, Sendable {
    public var scene: SceneID
    public var clip: ClipID

    public init(scene: SceneID, clip: ClipID) {
        self.scene = scene
        self.clip = clip
    }
}
