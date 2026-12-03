import Foundation

// Echoel Layers: an idea in three roles — Pulse, Motif, Texture — heard in under a minute. Each
// role holds one idea from a small catalog; the musician hears a role alone or all together, mutes
// one, pins one, and Recombine draws new ideas for the roles that are not pinned. Nothing reaches
// the song until Add to Arrangement, which writes the audible layers as ordinary tracks, clips and
// regions in ONE undo step (`LayerSet.commands`): MIDI stays MIDI, an audio file stays an audio
// region the musician edits like any other. A proposal the musician keeps or drops, never written
// by itself (EchoelStudio/CLAUDE.md, 2026-11-27); no model runs here, so the page never says AI.
//
// The catalog's patterns were written for Echoelmusic on 2026-12-02 and play only Echoelmusic's own
// instruments and presets (`InstrumentPreset.all`, `DrumLane.standardKit`): no sample, no pattern
// taken from another product. A song's own audio files join the Texture choices; Layers imports
// nothing by itself.

/// The three places of a layered idea, in the order the page shows them and Recombine draws them.
public enum LayerRole: String, CaseIterable, Sendable, Identifiable {
    /// What moves the time: a beat on the drum kit or a pulsing bass.
    case pulse
    /// What one hums: a short line on a lead or a keys sound.
    case motif
    /// What it stands on: a held chord, a drone, or one of the song's audio files.
    case texture

    public var id: Self { self }

    /// Shown, spoken by VoiceOver, and the name of the track Add to Arrangement makes.
    public var name: String {
        switch self {
        case .pulse: "Pulse"
        case .motif: "Motif"
        case .texture: "Texture"
        }
    }
}

/// A note of an idea, in ticks from the idea's start.
public struct LayerNote: Equatable, Sendable {
    public let pitch: Int
    public let velocity: Int
    public let start: Tick
    public let length: Tick

    public init(_ pitch: Int, _ velocity: Int, at start: Tick, for length: Tick) {
        self.pitch = pitch
        self.velocity = velocity
        self.start = start
        self.length = length
    }
}

/// One idea a role can hold.
public struct LayerIdea: Equatable, Sendable, Identifiable {
    public enum Source: Equatable, Sendable {
        /// Notes on one of Echoelmusic's own instruments: the drum kit, or the synth with `preset`.
        /// `length` is the clip's, whole bars of four quarters.
        case notes(device: InstrumentDevice, preset: String?, length: Tick, notes: [LayerNote])
        /// An audio file the song holds, placed as an audio region at its own length.
        case audio(MediaID)
    }

    /// Stable across builds for the catalog's ideas ("pulse.four-on-the-floor"), "file.<uuid>" for a
    /// song's audio file. The candidates are ordered by it, so a seed points at the same idea again.
    public let id: String
    public let role: LayerRole
    public let name: String
    public let source: Source

    public init(id: String, role: LayerRole, name: String, source: Source) {
        self.id = id
        self.role = role
        self.name = name
        self.source = source
    }

    /// What plays it, for the line under its name: a preset, "Drums", or "Audio file".
    public var sound: String {
        switch source {
        case let .notes(device, preset, _, _):
            if let preset { return preset }
            return device == .drums ? "Drums" : "Synth"
        case .audio:
            return "Audio file"
        }
    }
}

/// The ideas Layers draws from.
public enum LayerCatalog {
    /// Raised whenever an idea is added, removed or changed. A seed draws the same ideas again only
    /// from the same catalog, so the version is part of what a draw depends on.
    public static let version = 1
    /// Every catalog idea is written in bars of four quarters, two bars long.
    public static let barTicks: Tick = MusicalTime.ticksPerBar(.common)
    public static let bars = 2

    /// The catalog's ideas for `role` and then, for Texture, the song's audio files in the order it
    /// imported them: the stable order Recombine draws in.
    public static func candidates(for role: LayerRole, in project: Project) -> [LayerIdea] {
        let own = ideas.filter { $0.role == role }.sorted { $0.id < $1.id }
        guard role == .texture else { return own }
        let files = project.media.filter { $0.kind == .audio }.map { (file: MediaFile) -> LayerIdea in
            LayerIdea(id: "file." + file.id.description, role: .texture, name: file.name, source: .audio(file.id))
        }
        return own + files
    }

    // MARK: The ideas — A minor, two bars of 4/4, so any three of them sound together.

    private static let q: Tick = MusicalTime.ticksPerQuarter
    private static let e: Tick = q / 2
    private static let s: Tick = q / 4
    private static let length: Tick = barTicks * Tick(bars)

    // General MIDI drum map, as the kit and the step grid use it (`DrumLane.standardKit`).
    private static let kick = 36, snare = 38, clap = 39, closedHat = 42, openHat = 46

    /// The same bar twice.
    private static func twice(_ bar: [LayerNote]) -> [LayerNote] {
        let again: [LayerNote] = bar.map { (note: LayerNote) -> LayerNote in
            LayerNote(note.pitch, note.velocity, at: note.start + barTicks, for: note.length)
        }
        return bar + again
    }

    /// `quarter` quarters and `sixteenth` sixteenths into bar `bar`, counted from 0. The lists below
    /// write every position through it, so no list asks the type checker to work out what a bare
    /// `2 * q + 3 * s` is: the iOS build gave up on one such list (2026-12-02), where Linux and the
    /// macOS tests did not.
    private static func tick(_ quarter: Tick, _ sixteenth: Tick = 0, bar: Tick = 0) -> Tick {
        bar * barTicks + quarter * q + sixteenth * s
    }

    private static func drums(_ id: String, _ name: String, _ notes: [LayerNote]) -> LayerIdea {
        LayerIdea(id: id, role: .pulse, name: name,
                  source: .notes(device: .drums, preset: nil, length: length, notes: notes))
    }

    private static func synth(_ id: String, _ role: LayerRole, _ name: String, preset: String,
                              _ notes: [LayerNote]) -> LayerIdea {
        LayerIdea(id: id, role: role, name: name, source: .notes(device: .synth, preset: preset, length: length, notes: notes))
    }

    public static let ideas: [LayerIdea] = pulses + motifs + textures

    private static var pulses: [LayerIdea] {
        // A kick on every quarter, a clap on two and four, a closed hat on every offbeat.
        let quarters: [Tick] = [tick(0), tick(1), tick(2), tick(3)]
        let kicks: [LayerNote] = quarters.map { (at: Tick) -> LayerNote in LayerNote(kick, 112, at: at, for: e) }
        let claps: [LayerNote] = [LayerNote(clap, 96, at: tick(1), for: e), LayerNote(clap, 96, at: tick(3), for: e)]
        let offbeats: [LayerNote] = quarters.map { (at: Tick) -> LayerNote in LayerNote(closedHat, 74, at: at + e, for: s) }
        let fourOnTheFloor = twice(kicks + claps + offbeats)

        let halfTimeHits: [LayerNote] = [
            LayerNote(kick, 112, at: tick(0), for: e), LayerNote(kick, 92, at: tick(2, 3), for: s),
            LayerNote(snare, 104, at: tick(2), for: e),
        ]
        let halfTimeHats: [LayerNote] = (0..<8).map { (step: Int) -> LayerNote in
            LayerNote(closedHat, step % 2 == 0 ? 78 : 58, at: Tick(step) * e, for: s)
        }
        let halfTime = twice(halfTimeHits + halfTimeHats)

        let brokenHits: [LayerNote] = [
            LayerNote(kick, 112, at: tick(0), for: e), LayerNote(kick, 96, at: tick(0, 3), for: s),
            LayerNote(kick, 100, at: tick(2, 2), for: s),
            LayerNote(snare, 104, at: tick(1), for: e), LayerNote(snare, 104, at: tick(3), for: e),
            LayerNote(openHat, 70, at: tick(3, 2), for: s),
        ]
        let brokenHatTimes: [Tick] = [tick(0), tick(0, 2), tick(1, 2), tick(2), tick(2, 3)]
        let brokenHats: [LayerNote] = brokenHatTimes.map { (at: Tick) -> LayerNote in LayerNote(closedHat, 66, at: at, for: s) }
        let brokenBeat = twice(brokenHits + brokenHats)

        // Eighths on A1 with the octave answering: a bass that is the beat.
        let dotted: Tick = s + s / 2
        let pocketBar: [LayerNote] = (0..<8).map { (step: Int) -> LayerNote in
            LayerNote(step % 4 == 3 ? 45 : 33, step % 2 == 0 ? 110 : 84, at: Tick(step) * e, for: dotted)
        }
        let pocket = twice(pocketBar)
        return [
            drums("pulse.four-on-the-floor", "Four on the Floor", fourOnTheFloor),
            drums("pulse.half-time", "Half Time", halfTime),
            drums("pulse.broken-beat", "Broken Beat", brokenBeat),
            synth("pulse.pocket-bass", .pulse, "Pocket Bass", preset: "Pocket Pulse", pocket),
        ]
    }

    // A minor pentatonic around A4: A4 69, C5 72, D5 74, E5 76, G5 79, A5 81.
    private static var motifs: [LayerIdea] {
        let climb: [Int] = [69, 72, 76, 81, 79, 76, 74, 72]
        let climbing: [LayerNote] = climb.indices.map { (step: Int) -> LayerNote in
            LayerNote(climb[step], step % 2 == 0 ? 100 : 86, at: Tick(step) * e, for: e)
        }
        let landing: [LayerNote] = [
            LayerNote(69, 100, at: tick(0, bar: 1), for: q), LayerNote(72, 90, at: tick(1, bar: 1), for: e),
            LayerNote(76, 94, at: tick(1, 2, bar: 1), for: e), LayerNote(79, 100, at: tick(2, bar: 1), for: tick(2)),
        ]
        let rising = climbing + landing
        let callAndAnswer: [LayerNote] = [
            LayerNote(76, 96, at: tick(0), for: q), LayerNote(74, 88, at: tick(1), for: e),
            LayerNote(72, 88, at: tick(1, 2), for: e), LayerNote(69, 96, at: tick(2), for: tick(2)),
            LayerNote(72, 90, at: tick(0, bar: 1), for: e), LayerNote(74, 90, at: tick(0, 2, bar: 1), for: e),
            LayerNote(76, 98, at: tick(1, bar: 1), for: q), LayerNote(79, 100, at: tick(2, bar: 1), for: q),
            LayerNote(76, 92, at: tick(3, bar: 1), for: q),
        ]
        let hook: [LayerNote] = [
            LayerNote(69, 104, at: tick(0), for: e), LayerNote(72, 96, at: tick(0, 3), for: e),
            LayerNote(74, 96, at: tick(1, 2), for: e), LayerNote(76, 108, at: tick(2), for: q),
            LayerNote(79, 96, at: tick(3), for: e), LayerNote(76, 92, at: tick(3, 2), for: e),
            LayerNote(81, 108, at: tick(0, bar: 1), for: tick(1, 2)), LayerNote(79, 96, at: tick(1, 2, bar: 1), for: e),
            LayerNote(76, 100, at: tick(2, bar: 1), for: q), LayerNote(74, 90, at: tick(3, bar: 1), for: e),
            LayerNote(72, 90, at: tick(3, 2, bar: 1), for: e),
        ]
        // Sixteenths up the scale and back, then eighths that fall home. A pluck does not hold a
        // long note, so the second bar keeps moving instead of fading out (measured by
        // `LayersPreviewTests`: a held A4 there left the bar silent within half a second).
        let up: [Int] = [69, 72, 74, 76, 79, 81, 79, 76, 74, 72, 69, 72, 74, 76, 74, 72]
        let sixteenths: [LayerNote] = up.indices.map { (step: Int) -> LayerNote in
            LayerNote(up[step], step % 4 == 0 ? 100 : 80, at: Tick(step) * s, for: s)
        }
        let down: [Int] = [81, 79, 76, 74, 72, 74]
        let eighths: [LayerNote] = down.indices.map { (step: Int) -> LayerNote in
            LayerNote(down[step], step % 2 == 0 ? 96 : 84, at: barTicks + Tick(step) * e, for: e)
        }
        let home: [LayerNote] = [LayerNote(69, 96, at: tick(3, bar: 1), for: q)]
        let run: [LayerNote] = sixteenths + eighths + home
        return [
            synth("motif.rising-pluck", .motif, "Rising Pluck", preset: "Pluck", rising),
            synth("motif.call-and-answer", .motif, "Call and Answer", preset: "Soft Keys", callAndAnswer),
            synth("motif.square-hook", .motif, "Square Hook", preset: "Square Lead", hook),
            synth("motif.pentatonic-run", .motif, "Pentatonic Run", preset: "Pluck", run),
        ]
    }

    // Held A minor chords and open fifths under the motifs: A2 45, E3 52, A3 57, C4 60, E4 64, G4 67.
    private static var textures: [LayerIdea] {
        let held = { (pitches: [Int], velocity: Int) -> [LayerNote] in
            pitches.map { (pitch: Int) -> LayerNote in LayerNote(pitch, velocity, at: 0, for: length) }
        }
        return [
            synth("texture.warm-bed", .texture, "Warm Bed", preset: "Warm Pad", held([57, 60, 64, 67], 88)),
            synth("texture.choir-air", .texture, "Choir Air", preset: "Choir Ah", held([57, 64, 69, 72], 84)),
            synth("texture.cell-drift", .texture, "Cell Drift", preset: "Cell Texture", held([45, 52], 92)),
            synth("texture.low-chant", .texture, "Low Chant", preset: "Low Chant", held([45, 57], 90)),
        ]
    }
}

/// Why Add to Arrangement or a preview refused, before anything changed.
public enum LayerRefusal: Error, Equatable, Sendable {
    /// Every role is muted.
    case nothingAudible
    /// A layer plays an audio file the song no longer holds, or one the app could not read.
    case missingMedia(String)
    /// The patterns are bars of four quarters; the bar is of another length.
    case meter(TimeSignature)
    /// Bars count from 1.
    case barOutOfRange

    /// Why, as the page says it under Listen.
    public var reason: String {
        switch self {
        case .nothingAudible:
            "Every layer is muted."
        case let .missingMedia(name):
            "“\(name)” is missing or could not be read."
        case let .meter(signature):
            "The layers are written in 4/4 and this bar is in \(signature.numerator)/\(signature.denominator)."
        case .barOutOfRange:
            "Choose a bar of the song."
        }
    }

    /// Why, as the page says it under Add to Arrangement.
    public var sentence: String {
        switch self {
        case .nothingAudible: "Every layer is muted, so there is nothing to add."
        default: "\(reason) Nothing was added."
        }
    }
}

/// What the Layers page holds: one idea per role, which roles are pinned and muted, and the seed the
/// next Recombine draws with. A value — nothing here touches the song.
public struct LayerSet: Equatable, Sendable {
    public struct Slot: Equatable, Sendable, Identifiable {
        public let role: LayerRole
        public var idea: LayerIdea
        /// Recombine leaves a pinned role as it is.
        public var isPinned = false
        /// Not heard in Play, not written by Add to Arrangement.
        public var isMuted = false

        public var id: LayerRole { role }
    }

    /// One per role, in `LayerRole.allCases` order.
    public private(set) var slots: [Slot]
    /// What the next Recombine draws with; each Recombine moves it on.
    public private(set) var seed: UInt64

    /// The first idea of every role, nothing pinned or muted.
    public init(in project: Project, seed: UInt64) {
        slots = LayerRole.allCases.compactMap { (role: LayerRole) -> Slot? in
            LayerCatalog.candidates(for: role, in: project).first.map { Slot(role: role, idea: $0) }
        }
        self.seed = seed
    }

    public func slot(_ role: LayerRole) -> Slot? { slots.first { $0.role == role } }

    public var allPinned: Bool { slots.allSatisfy(\.isPinned) }

    public mutating func setPinned(_ role: LayerRole, _ pinned: Bool) {
        guard let index = slots.firstIndex(where: { $0.role == role }) else { return }
        slots[index].isPinned = pinned
    }

    public mutating func setMuted(_ role: LayerRole, _ muted: Bool) {
        guard let index = slots.firstIndex(where: { $0.role == role }) else { return }
        slots[index].isMuted = muted
    }

    /// Puts `idea` into its role, pinned or not: the musician's own choice.
    public mutating func choose(_ idea: LayerIdea) {
        guard let index = slots.firstIndex(where: { $0.role == idea.role }) else { return }
        slots[index].idea = idea
    }

    /// New ideas for every role that is not pinned, each different from the one it held when its
    /// role offers another. The draw depends on the seed, on what the roles hold and which are
    /// pinned, on the candidates the song offers and on the catalog's version — the same of all of
    /// them draws the same ideas — and moves the seed on for the next draw. With every role pinned
    /// nothing changes, not even the seed; false then.
    @discardableResult
    public mutating func recombine(in project: Project) -> Bool {
        guard !allPinned else { return false }
        var generator = SplitMix64(seed: seed ^ fingerprint(in: project))
        for index in slots.indices where !slots[index].isPinned {
            let held = slots[index].idea.id
            let others = LayerCatalog.candidates(for: slots[index].role, in: project).filter { $0.id != held }
            guard !others.isEmpty else { continue }
            slots[index].idea = others[Int(generator.next() % UInt64(others.count))]
        }
        seed = generator.next()
        return true
    }

    /// The draw's input besides the seed, folded into one number (FNV-1a over a fixed spelling, so
    /// it is the same on every device and every launch — Swift's own hashing is seeded per run).
    /// Mute is not in it: muting a role to listen never changes what Recombine draws.
    private func fingerprint(in project: Project) -> UInt64 {
        var text = "layers/\(LayerCatalog.version)"
        for slot in slots {
            text += "|\(slot.role.rawValue)=\(slot.idea.id)\(slot.isPinned ? "!" : "")"
        }
        for role in LayerRole.allCases {
            text += "|\(role.rawValue):" + LayerCatalog.candidates(for: role, in: project).map(\.id).joined(separator: ",")
        }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return hash
    }

    /// The bar, counted from 1, after everything the song places: where the layers go unless the
    /// musician picks another. 1 for an empty song.
    public static func firstFreeBar(in project: Project) -> Int {
        let end = Arranging.placedEnd(of: project)
        guard end > 0 else { return 1 }
        let meter = project.meterMap
        return Int(clamping: meter.bar(at: meter.nextBarLine(atOrAfter: end))) + 1
    }

    /// The last bar a layer can start on.
    public static let lastBar = 9_998

    /// The commands that put every audible layer into `project` at `bar` (counted from 1): per
    /// layer a new track named after its role — an instrument track with a clip of the idea's notes
    /// placed on the bar, or an audio track with the file as a region on the bar. `perform` runs
    /// them as ONE undo step, all or nothing. `readable` names the audio files the app holds
    /// decoded; a layer on any other file is refused here, before anything changes.
    public func commands(in project: Project, atBar bar: Int, readable: Set<MediaID>) throws -> [Command] {
        let layers = slots.filter { !$0.isMuted }
        guard !layers.isEmpty else { throw LayerRefusal.nothingAudible }
        guard (1...Self.lastBar).contains(bar) else { throw LayerRefusal.barOutOfRange }
        let meter = project.meterMap
        let start = meter.tick(ofBar: Int64(bar - 1))
        var taken = project.tracks.map(\.name)
        var commands: [Command] = []
        for layer in layers {
            let track = TrackID()
            // "Pulse", and "Pulse 2" beside an earlier one: the role reads best plain.
            let name = Names.unique(layer.role.name, taken: taken)
            taken.append(name)
            switch layer.idea.source {
            case let .notes(device, preset, length, notes):
                // Every bar the clip covers is four quarters long, or its notes would cross bar lines.
                var bar = start
                while bar < start + length {
                    let barLength = meter.ticksPerBar(at: bar)
                    guard barLength == LayerCatalog.barTicks else { throw LayerRefusal.meter(meter.signature(at: bar)) }
                    bar += barLength
                }
                let clip = ClipID()
                commands.append(.addTrack(id: track, name: name, kind: .instrument, index: nil))
                if device != .synth { commands.append(.setInstrumentDevice(track, device)) }
                if let preset { commands.append(.loadInstrumentPreset(track, name: preset)) }
                commands.append(.createClip(track: track, id: clip, name: layer.idea.name, length: length))
                commands.append(.addNotes(clip, notes.map { (note: LayerNote) -> Note in
                    Note(pitch: note.pitch, velocity: note.velocity, start: note.start, length: note.length)
                }))
                commands.append(.placeClip(track: track, id: PlacementID(), clip: clip, start: start))
            case let .audio(media):
                guard project.mediaFile(media) != nil, readable.contains(media) else {
                    throw LayerRefusal.missingMedia(layer.idea.name)
                }
                commands.append(.addTrack(id: track, name: name, kind: .audio, index: nil))
                commands.append(.placeAudio(track: track, id: RegionID(), media: media, start: start))
            }
        }
        return commands
    }

    /// A song of its own for listening to `roles`: the very commands Add to Arrangement would
    /// write, on an empty song at the tempo and meter `project` has at `bar`, from that song's first
    /// bar, the notes `passes` times in a row, and an audio file for as long as those passes last
    /// (a texture may be a recording of many minutes, and the app holds every frame it renders).
    /// Muting does not apply — the page lists the roles to hear. The song itself never changes; the
    /// app renders this offline and plays it through the preview player.
    public func previewProject(_ roles: [LayerRole], from project: Project, atBar bar: Int, readable: Set<MediaID>,
                               passes: Int = 2) throws -> Project {
        guard (1...Self.lastBar).contains(bar) else { throw LayerRefusal.barOutOfRange }
        let meter = project.meterMap
        let start = meter.tick(ofBar: Int64(bar - 1))
        var listen = self
        for slot in slots { listen.setMuted(slot.role, !roles.contains(slot.role)) }
        let files = listen.slots.filter { !$0.isMuted }.compactMap { (slot: Slot) -> MediaFile? in
            guard case let .audio(media) = slot.idea.source else { return nil }
            return project.mediaFile(media)
        }
        var song = Project(name: "Layers", tempo: project.tempoMap.bpm(at: start),
                           timeSignature: meter.signature(at: start), media: files, context: project.context)
        for command in try listen.commands(in: song, atBar: 1, readable: readable) {
            try command.apply(to: &song)
        }
        for track in song.tracks {
            guard let placed = track.placements.first,
                  let clip = track.clips.first(where: { $0.id == placed.clip }) else { continue }
            for pass in 1..<Swift.max(1, passes) {
                try Command.placeClip(track: track.id, id: PlacementID(), clip: clip.id, start: clip.length * Tick(pass))
                    .apply(to: &song)
            }
        }
        // Each audio region ends where the passes end, counted in its own file's frames; Add to
        // Arrangement writes the whole file all the same.
        let heard = LayerCatalog.barTicks * Tick(LayerCatalog.bars) * Tick(Swift.max(1, passes))
        for track in song.tracks {
            for region in track.regions {
                guard let file = song.mediaFile(region.media) else { continue }
                let time = TimeConversion(tempoMap: song.tempoMap, sampleRate: file.sampleRate)
                let frames = Int(clamping: time.sample(at: heard))
                guard frames >= 1, region.length > frames else { continue }
                try Command.trimRegion(track: track.id, region.id, offset: region.offset, length: frames).apply(to: &song)
            }
        }
        return song
    }
}
