import Foundation

/// What the agent can do, in the shape a small language model handles well: few tools, plain
/// arguments, tracks named the way a musician names them ("Bass", "2"), positions in bars and
/// beats. Each action turns into ordinary commands, so it goes through the one door, validates
/// like every edit and undoes like every edit. Nothing here knows about the model.
public enum AgentAction: Equatable, Sendable {
    case setTempo(bpm: Double)
    /// `kind` is "instrument", "drums" or "audio"; `sound` a preset name for an instrument.
    case addTrack(name: String, kind: String, sound: String?)
    case removeTrack(track: String)
    case renameTrack(track: String, name: String)
    case setSound(track: String, sound: String)
    /// One drum of the kit as a step pattern, 16th notes: `x` hit, `X` accent, `.` rest. The
    /// pattern repeats over `bars` bars from `bar` (1-based) and replaces that drum there.
    case drumPattern(track: String, drum: String, steps: String, bar: Int, bars: Int)
    /// Notes as "pitch beat length [velocity]" separated by commas: `C4 1 1, E4+G4 2 0.5`.
    /// Beat is 1-based inside the region and may be fractional; length is in beats.
    case writeNotes(track: String, notes: String, bar: Int, bars: Int, replace: Bool)
    /// `track` may be "master"; nil leaves a value as it is.
    case mix(track: String, volumeDB: Double?, pan: Double?, mute: Bool?, solo: Bool?)
    /// One of the standard effects at the end of the track's insert chain.
    case addEffect(track: String, effect: String)
    /// The last insert of that effect on the track.
    case removeEffect(track: String, effect: String)
    /// Places the clip that starts at `bar` again `times` times, back to back after it.
    case repeatClip(track: String, bar: Int, times: Int)
    /// A movement of one parameter from the start of `fromBar` to the start of `toBar`, in the
    /// parameter's own unit (dB, −1…1, Hz, seconds). What the lane held in between is replaced;
    /// the rest of it stays. `curve` −1…1 bends the line, 0 is straight.
    case automate(track: String, parameter: String, fromBar: Int, toBar: Int, from: Double, to: Double, curve: Double)
    /// The song's key and scale: a root like "D", "F#" or "Bb" and a scale by name ("minor",
    /// "dorian"); "chromatic" leaves the song without a key.
    case setKey(root: String, scale: String)
    /// One parameter of a track or the master set to a value in its own unit, named as `automate`
    /// names it (volume, pan, cutoff, attack …).
    case setParameter(track: String, parameter: String, value: Double)
    /// One drum as a Euclidean rhythm: `hits` spread evenly over `steps` 16th steps, turned
    /// `rotation` steps later, repeated over `bars` bars from `bar` (ECHOELTOOLS A12).
    case euclideanRhythm(track: String, drum: String, hits: Int, steps: Int, rotation: Int, bar: Int, bars: Int)
    /// Visible video text, placed through the existing SubtitleCue/Command path.
    /// No video file or executable code is generated as part of this action.
    case placeVideoCaption(text: String, bar: Int, bars: Int)
}

/// What one action does to the song, and what its answer has to say besides "Done": a note
/// written outside the song's scale is written as asked and named here, never moved (D2).
public struct AgentPlan: Equatable, Sendable {
    public let commands: [Command]
    public let remark: String?
}

public enum AgentError: Error, Equatable, Sendable, CustomStringConvertible {
    case unknownTrack(String, known: [String])
    case ambiguousTrack(String, matches: [String])
    case wrongTrack(String, reason: String)
    case invalid(String)

    /// Written for the model to read and correct itself, and for the musician to read.
    public var description: String {
        switch self {
        case let .unknownTrack(name, known):
            let names = known.map(AgentTools.songString)
            return "There is no track \(AgentTools.songString(name)). Tracks: \(names.isEmpty ? "none" : names.joined(separator: ", "))."
        case let .ambiguousTrack(name, matches):
            let names = matches.map(AgentTools.songString).joined(separator: ", ")
            return "\(AgentTools.songString(name)) matches several tracks: \(names). Use the full name or the number."
        case let .wrongTrack(name, reason): return "Track \(AgentTools.songString(name)) \(reason)."
        case let .invalid(reason): return reason
        }
    }
}

public enum AgentTools {
    /// The longest region an action writes, in bars.
    public static let maximumBars = 64
    public static let maximumSteps = 64

    /// The commands for one action against the project as it is now. Throws without effect.
    public static func commands(for action: AgentAction, in project: Project) throws -> [Command] {
        try plan(for: action, in: project).commands
    }

    /// The commands for one action and the remark its answer carries. Throws without effect.
    public static func plan(for action: AgentAction, in project: Project) throws -> AgentPlan {
        let commands = try actionCommands(for: action, in: project)
        return AgentPlan(commands: commands, remark: remark(for: action, commands: commands, in: project))
    }

    /// Names the notes an action writes outside the song's key and scale, with where they start.
    /// A drum pattern is left out: a kit's notes name drums, not pitches.
    static func remark(for action: AgentAction, commands: [Command], in project: Project) -> String? {
        guard case let .writeNotes(_, _, bar, _, _) = action else { return nil }
        let context = project.context
        guard context.scale != .chromatic else { return nil }
        let written = commands.flatMap { command -> [Note] in
            if case let .addNotes(_, notes) = command { return notes }
            return []
        }
        let outside = written.filter { !context.contains($0.pitch) }.sorted { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
        guard !outside.isEmpty else { return nil }
        let beat = Swift.max(project.meterMap.ticksPerBeat(at: project.meterMap.tick(ofBar: Int64(bar - 1))), 1)
        let listed = outside.prefix(describedOutside).map {
            "\(NoteEditing.name(of: $0.pitch)) at beat \(format(Double($0.start) / Double(beat) + 1))"
        }
        let more = outside.count - describedOutside
        return "Outside \(context.title), written as asked: " + listed.joined(separator: ", ")
            + (more > 0 ? " and \(more) more" : "") + "."
    }

    /// How many notes outside the scale a remark names before it only counts the rest.
    static let describedOutside = 8

    private static func actionCommands(for action: AgentAction, in project: Project) throws -> [Command] {
        switch action {
        case let .setTempo(bpm):
            guard bpm.isFinite, Tempo.range.contains(bpm) else {
                throw AgentError.invalid("A tempo must be between \(Int(Tempo.range.lowerBound)) and \(Int(Tempo.range.upperBound)) BPM.")
            }
            return [.setTempo(bpm: bpm)]

        case let .addTrack(name, kind, sound):
            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw AgentError.invalid("A new track needs a name.") }
            let id = TrackID()
            switch kind.lowercased() {
            case "drums", "drum", "beat":
                let clip = ClipID()
                return [.addTrack(id: id, name: title, kind: .instrument, index: nil),
                        .setInstrumentDevice(id, .drums),
                        .createClip(track: id, id: clip, name: "Beat", length: MusicalTime.ticksPerBar(project.timeSignature)),
                        .placeClip(track: id, id: PlacementID(), clip: clip, start: 0)]
            case "instrument", "synth", "midi":
                var commands: [Command] = [.addTrack(id: id, name: title, kind: .instrument, index: nil)]
                if let sound { commands.append(.loadInstrumentPreset(id, name: try preset(sound))) }
                return commands
            case "audio":
                return [.addTrack(id: id, name: title, kind: .audio, index: nil)]
            default:
                throw AgentError.invalid("A track kind is instrument, drums or audio, not \"\(kind)\".")
            }

        case let .removeTrack(reference):
            return [.removeTrack(try track(reference, in: project).id)]

        case let .renameTrack(reference, name):
            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw AgentError.invalid("A track name cannot be empty.") }
            return [.renameTrack(try track(reference, in: project).id, name: title)]

        case let .setSound(reference, sound):
            let target = try track(reference, in: project)
            guard target.kind == .instrument else { throw AgentError.wrongTrack(target.name, reason: "plays no instrument") }
            var commands: [Command] = []
            if target.instrument.device != .synth { commands.append(.setInstrumentDevice(target.id, .synth)) }
            commands.append(.loadInstrumentPreset(target.id, name: try preset(sound)))
            return commands

        case let .drumPattern(reference, drum, steps, bar, bars):
            let target = try track(reference, in: project)
            guard target.kind == .instrument, target.instrument.device == .drums else {
                throw AgentError.wrongTrack(target.name, reason: "is not a drum track")
            }
            guard let drumKey = drumPitch(drum) else {
                throw AgentError.invalid("There is no drum \"\(drum)\". Drums: \(DrumLane.standardKit.map(\.name).joined(separator: ", ")).")
            }
            let hits = try pattern(steps)
            let place = try region(on: target, bar: bar, bars: bars, in: project)
            var commands = place.commands
            let clip = place.clip, length = place.length
            // Only inside the bars asked for: a longer clip keeps the drum in its other bars.
            let old = clip.notes.filter { $0.pitch == drumKey && $0.start < length }.map(\.id)
            if !old.isEmpty { commands.append(.removeNotes(clip.id, old)) }
            let step = MusicalTime.ticksPerQuarter / 4
            var notes: [Note] = []
            var start: Tick = 0, index = 0
            while start < length {
                if let velocity = hits[index % hits.count] {
                    notes.append(Note(pitch: drumKey, velocity: velocity, start: start, length: Swift.min(step, length - start)))
                }
                start += step
                index += 1
            }
            if !notes.isEmpty { commands.append(.addNotes(clip.id, notes)) }
            return commands

        case let .writeNotes(reference, text, bar, bars, replace):
            let target = try track(reference, in: project)
            guard target.kind == .instrument else { throw AgentError.wrongTrack(target.name, reason: "plays no notes") }
            let place = try region(on: target, bar: bar, bars: bars, in: project)
            let beat = project.meterMap.ticksPerBeat(at: project.meterMap.tick(ofBar: Int64(bar - 1)))
            var commands = place.commands
            let clip = place.clip
            let notes = try parseNotes(text, beat: beat, regionLength: place.length)
            if replace {
                let previous = clip.notes.filter { $0.start < place.length }.map(\.id)
                if !previous.isEmpty { commands.append(.removeNotes(clip.id, previous)) }
            }
            commands.append(.addNotes(clip.id, notes))
            return commands

        case let .mix(reference, volumeDB, pan, mute, solo):
            let mixer: MixerTarget
            let id: TrackID?
            if reference.lowercased() == "master" {
                guard mute == nil, solo == nil else { throw AgentError.invalid("The master cannot be muted or soloed.") }
                mixer = .master
                id = nil
            } else {
                let target = try track(reference, in: project)
                mixer = .track(target.id)
                id = target.id
            }
            var commands: [Command] = []
            if let volumeDB {
                guard volumeDB.isFinite, volumeDB <= MixerStrip.volumeRange.upperBound else {
                    throw AgentError.invalid("A fader goes up to +\(Int(MixerStrip.volumeRange.upperBound)) dB.")
                }
                commands.append(.setVolume(mixer, db: Swift.max(volumeDB, MixerStrip.volumeRange.lowerBound)))
            }
            if let pan {
                guard pan.isFinite, MixerStrip.panRange.contains(pan) else {
                    throw AgentError.invalid("Pan goes from -1 (left) to 1 (right).")
                }
                commands.append(.setPan(mixer, pan: pan))
            }
            if let id, let mute { commands.append(.setMute(id, mute)) }
            if let id, let solo { commands.append(.setSolo(id, solo)) }
            guard !commands.isEmpty else { throw AgentError.invalid("Nothing to change: give a volume, pan, mute or solo.") }
            return commands

        case let .addEffect(reference, name):
            let target = try track(reference, in: project)
            let effect = try standardEffect(name)
            guard target.inserts.count + target.keptInsertCount < Insert.maximumPerTrack else {
                throw AgentError.wrongTrack(target.name, reason: "already has \(Insert.maximumPerTrack) effects")
            }
            return [.addInsert(track: target.id, id: InsertID(), plugin: effect.component, index: nil)]

        case let .removeEffect(reference, name):
            let target = try track(reference, in: project)
            let effect = try standardEffect(name)
            guard let insert = target.inserts.last(where: { StandardEffect(component: $0.plugin) == effect }) else {
                throw AgentError.wrongTrack(target.name, reason: "has no \(effect.title)")
            }
            return [.removeInsert(track: target.id, insert.id)]

        case let .repeatClip(reference, bar, times):
            let target = try track(reference, in: project)
            guard (1...maximumBars).contains(times) else { throw AgentError.invalid("Repeat a clip 1 to \(maximumBars) times.") }
            let meter = project.meterMap
            guard bar >= 1, meter.tick(ofBar: Int64(bar - 1)) < MusicalTime.maximumTick else {
                throw AgentError.invalid("Bar \(bar) is not in the song.")
            }
            let start = meter.tick(ofBar: Int64(bar - 1))
            guard let placement = target.placements.first(where: { $0.start == start }),
                  let clip = target.clips.first(where: { $0.id == placement.clip }) else {
                throw AgentError.wrongTrack(target.name, reason: "has no clip starting at bar \(bar)")
            }
            let length = Swift.max(clip.length, 1)
            guard start + Tick(times + 1) * length <= MusicalTime.maximumTick else {
                throw AgentError.invalid("That is past the end of the song.")
            }
            return (1...times).map { copy in
                .placeClip(track: target.id, id: PlacementID(), clip: clip.id, start: start + Tick(copy) * length)
            }

        case let .automate(reference, name, fromBar, toBar, from, to, curve):
            let address = try parameter(name, on: reference, in: project)
            guard let descriptor = project.descriptor(for: address) else {
                throw AgentError.invalid("\(songString(name)) cannot be automated on \(songString(reference)).")
            }
            let meter = project.meterMap
            let lastBar = Int(meter.bar(at: MusicalTime.maximumTick))
            guard fromBar >= 1, toBar > fromBar, toBar <= lastBar else {
                throw AgentError.invalid("A movement runs from one bar to a later one, both between 1 and \(lastBar).")
            }
            let range = descriptor.range
            for value in [from, to] where !(value.isFinite && range.contains(value)) {
                throw AgentError.invalid("\(descriptor.title) goes from \(format(range.lowerBound)) to \(format(range.upperBound)), not \(format(value)).")
            }
            guard curve.isFinite, AutomationPoint.curveRange.contains(curve) else {
                throw AgentError.invalid("A curve is between -1 and 1; 0 is straight.")
            }
            let start = meter.tick(ofBar: Int64(fromBar - 1)), end = meter.tick(ofBar: Int64(toBar - 1))
            let kept = (project.automation(for: address)?.points ?? []).filter { $0.tick < start || $0.tick > end }
            let points = (kept + [AutomationPoint(tick: start, value: from, curve: curve),
                                  AutomationPoint(tick: end, value: to)]).sorted { $0.tick < $1.tick }
            return [.setAutomation(address, points: points)]

        case let .setKey(rootName, scaleName):
            let scale = try self.scale(scaleName)
            guard scale != .chromatic else { return [.setScale(.chromatic)] }
            let root = try keyRoot(rootName)
            var commands: [Command] = []
            if project.context.root != root { commands.append(.setKeyRoot(root)) }
            if project.context.scale != scale || project.context.unrecognizedScale != nil { commands.append(.setScale(scale)) }
            guard !commands.isEmpty else { throw AgentError.invalid("The song is already in \(project.context.title).") }
            return commands

        case let .setParameter(reference, name, value):
            let address = try parameter(name, on: reference, in: project)
            guard let descriptor = project.descriptor(for: address) else {
                throw AgentError.invalid("\(songString(name)) cannot be set on \(songString(reference)).")
            }
            let range = descriptor.range
            // A fader's floor is silence: "as quiet as it goes" may come as any large negative number.
            let wanted = descriptor.unit == .decibel && value.isFinite ? Swift.max(value, range.lowerBound) : value
            guard wanted.isFinite, range.contains(wanted) else {
                throw AgentError.invalid("\(descriptor.title) goes from \(format(range.lowerBound)) to \(format(range.upperBound)), not \(format(value)).")
            }
            guard let command = Command.setParameter(address, to: wanted) else {
                throw AgentError.invalid("\(songString(name)) cannot be set on \(songString(reference)).")
            }
            return [command]

        case let .placeVideoCaption(text, bar, bars):
            let normalized = Subtitles.normalized(text)
            guard Subtitles.isValidText(normalized) else {
                throw AgentError.invalid("Video captions need one or two readable lines, up to 42 characters each.")
            }
            guard bar >= 1, (1...maximumBars).contains(bars), bar <= Int.max - bars else {
                throw AgentError.invalid("A video caption starts at bar 1 or later and lasts 1 to 64 bars.")
            }
            let meter = project.meterMap
            let start = meter.tick(ofBar: Int64(bar - 1))
            let end = meter.tick(ofBar: Int64(bar - 1 + bars))
            guard start >= 0, end > start, end <= MusicalTime.maximumTick else {
                throw AgentError.invalid("The video caption is outside the song's timeline.")
            }
            // placeSubtitles normally replaces overlaps. A caption proposal may only add text.
            guard !project.subtitles.contains(where: { $0.start < end && start < $0.end }) else {
                throw AgentError.invalid("A subtitle already occupies those bars. Choose another range.")
            }
            return [.placeSubtitles([SubtitleCue(start: start, end: end, text: normalized)])]

        case let .euclideanRhythm(reference, drum, hits, steps, rotation, bar, bars):
            guard StepEditing.euclideanSteps.contains(steps) else {
                throw AgentError.invalid("A Euclidean rhythm has 1 to \(StepEditing.euclideanSteps.upperBound) steps.")
            }
            guard (1...steps).contains(hits), let pattern = StepEditing.euclidean(hits: hits, steps: steps, rotation: rotation) else {
                throw AgentError.invalid("A Euclidean rhythm over \(steps) steps has 1 to \(steps) hits.")
            }
            let text = String(pattern.map { $0 ? "x" : "." })
            return try actionCommands(for: .drumPattern(track: reference, drum: drum, steps: text, bar: bar, bars: bars),
                                      in: project)
        }
    }

    /// A key's root as a pitch class: a note name without octave ("D", "F#", "Bb", "C♯").
    public static func keyRoot(_ name: String) throws -> Int {
        let text = name.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !text.contains(where: \.isNumber), let pitch = pitch(text + "4") else {
            throw AgentError.invalid("A key's root is a note name like C, F# or Bb, not \"\(name)\".")
        }
        return ((pitch % 12) + 12) % 12
    }

    /// A scale by its name or a common word for it, ignoring case, spaces and punctuation but not
    /// digits: "Messiaen 5" is the fifth of Messiaen's modes, whose titles differ only in the digit.
    public static func scale(_ name: String) throws -> Scale {
        let key = scaleKey(name)
        if let scale = Scale.allCases.first(where: { $0.rawValue.lowercased() == key || scaleKey($0.title) == key }) {
            return scale
        }
        let aliases: [String: Scale] = ["ionian": .major, "aeolian": .minor, "naturalminor": .minor,
                                        "pentatonic": .majorPentatonic, "majorpenta": .majorPentatonic,
                                        "minorpenta": .minorPentatonic, "none": .chromatic, "nokey": .chromatic,
                                        "wholetonescale": .wholeTone, "bluesscale": .blues]
        guard let scale = aliases[key] else {
            throw AgentError.invalid("There is no scale \"\(name)\". Scales: \(Scale.allCases.map(\.title).joined(separator: ", ")).")
        }
        return scale
    }

    /// A scale's name as `scale(_:)` compares it: lower case, letters and digits only.
    private static func scaleKey(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// The chords that could follow in an instrument track's clip at `bar`, best first, for the
    /// model to read before it writes one (D5). Reads the song, changes nothing.
    public static func chordSuggestions(track reference: String, bar: Int, in project: Project, count: Int = 6) throws -> String {
        let context = project.context
        guard context.scale != .chromatic else {
            throw AgentError.invalid("The song has no key yet; set one with set_key first.")
        }
        let target = try track(reference, in: project)
        guard target.kind == .instrument else { throw AgentError.wrongTrack(target.name, reason: "plays no notes") }
        guard bar >= 1, project.meterMap.tick(ofBar: Int64(bar - 1)) < MusicalTime.maximumTick else {
            throw AgentError.invalid("Bar \(bar) is not in the song.")
        }
        let start = project.meterMap.tick(ofBar: Int64(bar - 1))
        let clip = target.placements.first { $0.start == start }.flatMap { placement in
            target.clips.first { $0.id == placement.clip }
        }
        let place = clip.map { ChordSuggest.position(in: $0, context: context) }
        let chords = ChordSuggest.ranked(after: place?.previous, sounding: place?.sounding ?? [], in: context)
        guard !chords.isEmpty else { throw AgentError.invalid("\(context.title) has too few notes for chords.") }
        // The chord, its notes and what it borrows as the chord is written in the key (TH-3,
        // `KeySpelling.chordSpelling`), the notes in the ASCII `pitch(_:)` reads back: Db4, G#4.
        let key = context.spelling
        let listed = chords.prefix(Swift.max(1, count)).map { chord -> String in
            let notes = ChordSuggest.voicing(of: chord, after: place?.sounding ?? []).map { (pitch: Int) -> String in
                NoteNaming.english.name(ofPitch: pitch, writtenAs: chord.spelledTone(pitch) ?? key.note(pitch))
                    .replacingOccurrences(of: "♯", with: "#").replacingOccurrences(of: "♭", with: "b")
            }
            let outside = ChordSuggest.outsideNames(of: chord, in: context)
            let tail = outside.isEmpty ? "" : ", borrowed: \(outside.joined(separator: " ")) outside the scale"
            return "\(chord.name) (\(chord.function.rawValue), \(notes.joined(separator: "+"))\(tail))"
        }
        let after = place?.previous.map { "after \($0.name)" } ?? "to open"
        return "In \(context.title), \(after): " + listed.joined(separator: "; ") + "."
    }

    /// A parameter by its plain name on a track or the master: volume, pan, or a row of the device
    /// the track plays (the synth's cutoff, resonance …; the sampler's root key …; the kit's level).
    public static func parameter(_ name: String, on reference: String, in project: Project) throws -> ParameterAddress {
        let key = name.lowercased().filter(\.isLetter)
        if reference.lowercased() == "master" {
            switch key {
            case "volume", "level", "fader", "gain": return ParameterAddress(.master, .volume)
            case "pan": return ParameterAddress(.master, .pan)
            default: throw AgentError.invalid("The master has volume and pan.")
            }
        }
        let target = try track(reference, in: project)
        switch key {
        case "volume", "fader", "gain": return .volume(target.id)
        case "pan", "panning": return .pan(target.id)
        default: break
        }
        let aliases = ["filter": "cutoff", "filtercutoff": "cutoff", "res": "resonance", "envelope": "filterenvelope"]
        let wanted = aliases[key] ?? key
        // The rows of the device the track plays: what its lanes play and the Automate menu lists.
        let rows = target.kind == .instrument ? target.instrument.device.parameters : []
        if let row = rows.first(where: { $0.title.lowercased().filter(\.isLetter) == wanted }) {
            return ParameterAddress(.track(target.id), row.key)
        }
        let names = ["volume", "pan"] + rows.map { $0.title.lowercased() }
        throw AgentError.invalid("Track \(songString(target.name)) has no parameter \(songString(name)). It has: \(names.joined(separator: ", ")).")
    }

    /// A standard effect by its title or a common word for it.
    public static func standardEffect(_ name: String) throws -> StandardEffect {
        let key = name.lowercased().filter(\.isLetter)
        let aliases: [String: StandardEffect] = ["eq": .equalizer, "equalizer": .equalizer, "equaliser": .equalizer,
                                                 "compressor": .compressor, "comp": .compressor,
                                                 "delay": .delay, "echo": .delay,
                                                 "reverb": .reverb, "verb": .reverb, "hall": .reverb, "room": .reverb,
                                                 "chorus": .chorus, "ensemble": .chorus,
                                                 "phaser": .phaser, "phase": .phaser,
                                                 "flanger": .flanger, "flange": .flanger, "jet": .flanger,
                                                 "limiter": .limiter, "limit": .limiter, "brickwall": .limiter,
                                                 "saturation": .saturation, "saturator": .saturation, "drive": .saturation,
                                                 "warmth": .saturation,
                                                 "tremolo": .tremolo, "autopan": .tremolo,
                                                 "bitcrusher": .bitcrusher, "bitcrush": .bitcrusher, "crusher": .bitcrusher,
                                                 "lofi": .bitcrusher,
                                                 "tape": .tape, "wowandflutter": .tape,
                                                 "stereowidth": .stereoWidth, "width": .stereoWidth, "widener": .stereoWidth,
                                                 "ringmodulator": .ringModulator, "ringmod": .ringModulator, "ring": .ringModulator,
                                                 "frequencyshifter": .frequencyShifter, "frequencyshift": .frequencyShifter,
                                                 "freqshift": .frequencyShifter, "shifter": .frequencyShifter,
                                                 "pitchcorrection": .pitchCorrection, "autotune": .pitchCorrection,
                                                 "tuning": .pitchCorrection, "tune": .pitchCorrection,
                                                 "pitchcorrect": .pitchCorrection,
                                                 "harmonizer": .harmonizer, "harmoniser": .harmonizer,
                                                 "harmony": .harmonizer, "harmonies": .harmonizer,
                                                 "granular": .granular, "grain": .granular, "grains": .granular,
                                                 "echoelgrain": .granular,
                                                 "formantfilter": .formantFilter, "formant": .formantFilter,
                                                 "vowel": .formantFilter, "vowelfilter": .formantFilter,
                                                 "transientdesigner": .transientDesigner, "transient": .transientDesigner,
                                                 "transientshaper": .transientDesigner,
                                                 "midside": .midSide, "ms": .midSide, "mseq": .midSide,
                                                 "multibandcompressor": .multibandCompressor, "multiband": .multibandCompressor,
                                                 "multibandcomp": .multibandCompressor,
                                                 "dynamiceq": .dynamicEQ, "dynamicequalizer": .dynamicEQ,
                                                 "dyneq": .dynamicEQ,
                                                 "multibandclipper": .multibandClipper, "clipper": .multibandClipper,
                                                 "softclipper": .multibandClipper, "mbclipper": .multibandClipper,
                                                 "deesser": .deEsser, "sibilance": .deEsser,
                                                 "squish": .squish, "drumprocessor": .squish, "drumbus": .squish,
                                                 "deepmaster": .deepmaster, "mastering": .deepmaster, "masteringchain": .deepmaster,
                                                 "duck": .duck, "ducker": .duck, "pump": .duck, "volumeshaper": .duck,
                                                 "kickduck": .duck,
                                                 "envelopefollower": .envelopeFollower, "envelope": .envelopeFollower,
                                                 "follower": .envelopeFollower, "envfollower": .envelopeFollower,
                                                 "harmonics": .harmonics, "exciter": .harmonics, "harmonicgenerator": .harmonics,
                                                 "overtones": .harmonics, "character": .harmonics,
                                                 "whirltool": .whirltool, "whirl": .whirltool, "motionfilter": .whirltool, "movingfilter": .whirltool,
                                                 "granularfreeze": .granularFreeze,
                                                 "tubestage": .tubeStage, "tube": .tubeStage, "valve": .tubeStage, "triode": .tubeStage, "pentode": .tubeStage,
                                                 "buscompressor": .busCompressor, "bus": .busCompressor, "buscomp": .busCompressor, "glue": .busCompressor,
                                                 "tubeeq": .tubeEQ, "passiveeq": .tubeEQ, "valveeq": .tubeEQ,
                                                 "valvecompressor": .valveCompressor, "variablegain": .valveCompressor, "tubecompressor": .valveCompressor,
                                                 "consolechannel": .consoleChannel, "console": .consoleChannel, "channelstrip": .consoleChannel, "preamp": .consoleChannel,
                                                 "multibandlimiter": .multibandLimiter,
                                                 "liveeq": .liveEQ, "zerolatencyeq": .liveEQ, "stageeq": .liveEQ, "bandeq": .liveEQ,
                                                 "deepmasterlive": .deepmasterLive, "livemaster": .deepmasterLive, "livemastering": .deepmasterLive]
        guard let effect = aliases[key] else {
            throw AgentError.invalid("There is no effect \"\(name)\". Effects: \(StandardEffect.allCases.map(\.title).joined(separator: ", ")).")
        }
        return effect
    }

    /// How many clip ranges one track lists before the rest is only counted.
    static let describedRanges = 12

    /// One line per fact, for the model's context and for the chat: tempo, metre, every track
    /// with its number, kind, sound and the bars where it has clips. A clip played back to back
    /// is one range, and a track lists at most `describedRanges` of them, so the text stays
    /// small enough for the on-device model's window however long the song grows.
    public static func describe(_ project: Project) -> String {
        let meter = project.meterMap
        let key = project.context.scale == .chromatic ? "no key (chromatic)" : "key \(project.context.title)"
        var lines = ["Song \(songString(project.name)): \(tempoText(project.tempo)) BPM, \(project.timeSignature.numerator)/\(project.timeSignature.denominator), \(key)."]
        if !meter.isConstant {
            let changes = meter.segments.dropFirst().map { "bar \($0.startBar + 1) \($0.signature.numerator)/\($0.signature.denominator)" }
            lines.append("Time signature changes: " + changes.joined(separator: ", ") + ".")
        }
        if project.tracks.isEmpty { lines.append("No tracks yet.") }
        for (index, track) in project.tracks.enumerated() {
            var parts = ["\(index + 1). \(songString(track.name))"]
            switch track.kind {
            case .instrument:
                switch track.instrument.device {
                case .synth: parts.append("synth, sound \(songString(track.instrument.preset))")
                case .drums: parts.append("drums")
                case .sampler: parts.append("sampler")
                case .plugin: parts.append("plugin instrument")
                case .unrecognized: parts.append("an instrument from a later version, silent here")
                }
            case .audio: parts.append("audio")
            case .returnTrack: parts.append("return")
            case .video: parts.append("video")
            }
            let bars = clipRanges(of: track, meter: meter)
            if !bars.listed.isEmpty {
                let listed = bars.listed.joined(separator: ", ")
                parts.append("clips at " + listed + (bars.omitted > 0 ? " and \(bars.omitted) more" : ""))
            }
            if !track.regions.isEmpty { parts.append("\(track.regions.count) \(track.kind == .video ? "video" : "audio") regions") }
            let effects = track.inserts.map { songString(StandardEffect(component: $0.plugin)?.title ?? $0.plugin.name) }
            if !effects.isEmpty { parts.append("effects " + effects.joined(separator: " → ")) }
            if track.mixer.isMuted { parts.append("muted") }
            if track.mixer.isSoloed { parts.append("soloed") }
            if track.mixer.volumeDB != 0 { parts.append("\(format(track.mixer.volumeDB)) dB") }
            lines.append(parts.joined(separator: ", ") + ".")
        }
        return lines.joined(separator: "\n")
    }

    /// Only this wrapper writes literal song-data tags into the model's prompt.
    public static func songDataBlock(_ project: Project) -> String {
        "<song_data>\n\(describe(project))\n</song_data>"
    }

    fileprivate static func songString(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let data = try? encoder.encode(text) else { return "\"\"" }
        // JSON permits literal angle brackets and these Unicode line breaks inside a string.
        // Escaping them too keeps names on one line and the block markers unique.
        return String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "<", with: #"\u003C"#)
            .replacingOccurrences(of: ">", with: #"\u003E"#)
            .replacingOccurrences(of: "\u{85}", with: #"\u0085"#)
            .replacingOccurrences(of: "\u{2028}", with: #"\u2028"#)
            .replacingOccurrences(of: "\u{2029}", with: #"\u2029"#)
    }

    /// The bars where a track's clips play, one entry per run of the same clip back to back:
    /// "bar 3", "bars 1–4", "bars 1–65 (one 1-bar clip, 65 times)".
    /// A repeated clip is named by its length: in bars when it is whole bars, else in beats — a
    /// 4/4 bar in a 3/4 song is four beats, not "1 bar" (review 2026-10-23).
    private static func clipRanges(of track: Track, meter: MeterMap) -> (listed: [String], omitted: Int) {
        var ranges: [String] = []
        var omitted = 0
        var run: (clip: ClipID, name: String, length: Tick, start: Tick, end: Tick, count: Int)?
        func close() {
            guard let open = run else { return }
            guard ranges.count < describedRanges else { omitted += 1; return }
            let first = meter.bar(at: open.start) + 1, last = meter.bar(at: open.end - 1) + 1
            let bar = meter.ticksPerBar(at: open.start), beat = meter.ticksPerBeat(at: open.start)
            var text = first == last ? "bar \(first)" : "bars \(first)–\(last)"
            if open.count > 1 {
                let size = open.length % bar == 0
                    ? "\(open.length / bar)-bar"
                    : "\(format(Double(open.length) / Double(Swift.max(beat, 1))))-beat"
                text += " (one \(size) clip, \(open.count) times)"
            }
            ranges.append("\(text) \(songString(open.name))")
        }
        for placement in track.placements.sorted(by: { $0.start < $1.start }) {
            guard let clip = track.clips.first(where: { $0.id == placement.clip }) else { continue }
            let length = Swift.max(clip.length, 1)
            if let open = run, open.clip == clip.id, open.end == placement.start {
                run?.end = placement.start + length
                run?.count += 1
            } else {
                close()
                run = (clip: clip.id, name: clip.name, length: length, start: placement.start,
                       end: placement.start + length, count: 1)
            }
        }
        close()
        return (ranges, omitted)
    }

    // MARK: - Names

    /// A track by number (1-based), exact name, or a name it starts with, ignoring case.
    public static func track(_ reference: String, in project: Project) throws -> Track {
        let wanted = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = project.tracks.map(\.name)
        // `number >= 1` first: a model's "-9223372036854775808" would overflow `number - 1`.
        if let number = Int(wanted), number >= 1, project.tracks.indices.contains(number - 1) {
            return project.tracks[number - 1]
        }
        let exact = project.tracks.filter { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
        if exact.count == 1, let only = exact.first { return only }
        if exact.count > 1 { throw AgentError.ambiguousTrack(wanted, matches: exact.map(\.name)) }
        let prefix = project.tracks.filter { !wanted.isEmpty && $0.name.lowercased().hasPrefix(wanted.lowercased()) }
        if prefix.count == 1, let only = prefix.first { return only }
        if prefix.count > 1 { throw AgentError.ambiguousTrack(wanted, matches: prefix.map(\.name)) }
        throw AgentError.unknownTrack(wanted, known: names)
    }

    /// A preset's exact name, matched ignoring case.
    public static func preset(_ name: String) throws -> String {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let preset = InstrumentPreset.all.first(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) else {
            throw AgentError.invalid("There is no sound \"\(name)\". Sounds: \(InstrumentPreset.all.map(\.name).joined(separator: ", ")).")
        }
        return preset.name
    }

    /// A drum of the kit by name ("kick", "hi-hat", "closed hat"), or a General MIDI number.
    public static func drumPitch(_ name: String) -> Int? {
        let key = name.lowercased().filter(\.isLetter)
        if let number = Int(name.trimmingCharacters(in: .whitespaces)), Note.pitchRange.contains(number) { return number }
        if let lane = DrumLane.standardKit.first(where: { $0.name.lowercased().filter(\.isLetter) == key }) { return lane.pitch }
        let aliases: [String: Int] = ["bassdrum": 36, "bd": 36, "sd": 38, "hat": 42, "hihat": 42, "hh": 42,
                                      "closedhihat": 42, "ch": 42, "openhihat": 46, "oh": 46, "tom": 45,
                                      "cymbal": 49, "cp": 39, "handclap": 39, "rim": 37, "rimshot": 37]
        return aliases[key]
    }

    /// A pitch as a note name — `C4` is middle C, 60; sharps `#`, flats `b` — or a MIDI number.
    public static func pitch(_ name: String) -> Int? {
        let text = name.trimmingCharacters(in: .whitespaces)
        if let number = Int(text) { return Note.pitchRange.contains(number) ? number : nil }
        var characters = Substring(text)
        guard let letter = characters.first?.uppercased(),
              let base = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][letter] else { return nil }
        characters = characters.dropFirst()
        var semitone = base
        while let accidental = characters.first, "#♯b♭".contains(accidental) {
            semitone += "#♯".contains(accidental) ? 1 : -1
            characters = characters.dropFirst()
        }
        // Every enharmonic spelling of a MIDI note sits in octaves -2…10; a wider number from the
        // model would overflow `(octave + 1) * 12` before the range check below could refuse it.
        guard let octave = Int(characters), (-2...10).contains(octave) else { return nil }
        let value = (octave + 1) * 12 + semitone
        return Note.pitchRange.contains(value) ? value : nil
    }

    // MARK: - Parsing

    /// Velocity per 16th step, nil for a rest.
    static func pattern(_ steps: String) throws -> [Int?] {
        var hits: [Int?] = []
        for character in steps where !character.isWhitespace && character != "|" {
            switch character {
            case "x", "o", "1": hits.append(StepEditing.normalVelocity)
            case "X", "O": hits.append(StepEditing.accentVelocity)
            case ".", "-", "_", "0": hits.append(nil)
            default: throw AgentError.invalid("A step pattern uses x (hit), X (accent) and . (rest), not \"\(character)\".")
            }
        }
        guard !hits.isEmpty, hits.count <= maximumSteps else {
            throw AgentError.invalid("A step pattern has 1 to \(maximumSteps) steps of a 16th note.")
        }
        return hits
    }

    static func parseNotes(_ text: String, beat: Tick, regionLength: Tick) throws -> [Note] {
        var notes: [Note] = []
        let entries = text.split(whereSeparator: { ",;\n".contains($0) })
        for entry in entries {
            let fields = entry.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 3, fields.count <= 4 else {
                throw AgentError.invalid("A note is \"pitch beat length [velocity]\", like \"C4 1 1\"; got \"\(entry.trimmingCharacters(in: .whitespaces))\".")
            }
            guard let position = Double(fields[1]), position.isFinite, position >= 1,
                  let duration = Double(fields[2]), duration.isFinite, duration > 0 else {
                throw AgentError.invalid("In \"\(entry.trimmingCharacters(in: .whitespaces))\" the beat starts at 1 and the length is more than 0.")
            }
            let velocity = fields.count == 4 ? Int(fields[3]) : 100
            guard let velocity, Note.velocityRange.contains(velocity) else {
                throw AgentError.invalid("A velocity is 1 to 127.")
            }
            // Bounded while still a Double, so no model-written number can overflow a Tick.
            guard position - 1 < Double(regionLength) / Double(beat) else {
                throw AgentError.invalid("Beat \(fields[1]) lies after the end of the region.")
            }
            let start = Tick(((position - 1) * Double(beat)).rounded())
            guard start < regionLength else {
                throw AgentError.invalid("Beat \(fields[1]) lies after the end of the region.")
            }
            let beats = Swift.min(duration, Double(regionLength) / Double(beat))
            let length = Swift.max(1, Swift.min(Tick((beats * Double(beat)).rounded()), regionLength - start))
            for name in fields[0].split(separator: "+") {
                guard let key = pitch(String(name)) else {
                    throw AgentError.invalid("\"\(name)\" is not a note; write C4, F#3, Bb2 or a MIDI number.")
                }
                notes.append(Note(pitch: key, velocity: velocity, start: start, length: length))
            }
        }
        guard !notes.isEmpty else { throw AgentError.invalid("No notes given.") }
        return notes
    }

    /// The clip placed at `bar` on the track, lengthened to `bars` if shorter, or a new one.
    /// Returns the commands that make it so, the clip as it will be, and the region's length.
    private static func region(on track: Track, bar: Int, bars: Int,
                               in project: Project) throws -> (commands: [Command], clip: Clip, length: Tick) {
        guard bar >= 1, bars >= 1, bars <= maximumBars else {
            throw AgentError.invalid("A region starts at bar 1 or later and is 1 to \(maximumBars) bars long.")
        }
        let meter = project.meterMap
        // `tick(ofBar:)` saturates, so a wild number from the model cannot overflow.
        guard meter.tick(ofBar: Int64(bar - 1)) < MusicalTime.maximumTick else { throw AgentError.invalid("Bar \(bar) is not in the song.") }
        let start = meter.tick(ofBar: Int64(bar - 1)), length = meter.tick(ofBar: Int64(bar - 1 + bars)) - start
        guard start + length <= MusicalTime.maximumTick else { throw AgentError.invalid("That is past the end of the song.") }
        if let placement = track.placements.first(where: { $0.start == start }),
           var clip = track.clips.first(where: { $0.id == placement.clip }) {
            guard clip.audio == nil else { throw AgentError.wrongTrack(track.name, reason: "has an audio clip there") }
            var commands: [Command] = []
            if clip.length < length {
                // Lengthening a clip that also plays elsewhere, or that would run into the next
                // clip, changes more than was asked; say so instead.
                let shared = track.placements.contains { $0.clip == clip.id && $0.id != placement.id }
                let blocked = track.placements.contains { $0.start > start && $0.start < start + length }
                if shared || blocked {
                    let have = Swift.max(1, meter.bar(at: start + clip.length) - meter.bar(at: start))
                    throw AgentError.wrongTrack(track.name, reason: "has a \(have)-bar clip at bar \(bar) that \(shared ? "plays elsewhere too" : "runs into the next clip") if lengthened; write \(have) bars there, or start at a free bar")
                }
                commands.append(.setClipLength(clip.id, length: length))
                clip.length = length
            }
            return (commands, clip, length)
        }
        let clip = Clip(name: track.instrument.device == .drums ? "Beat" : "\(track.name) Clip", length: length)
        return ([.createClip(track: track.id, id: clip.id, name: clip.name, length: length),
                 .placeClip(track: track.id, id: PlacementID(), clip: clip.id, start: start)], clip, length)
    }

    private static func format(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }

    /// A tempo to the hundredth the transport types, with only the places it needs ("120",
    /// "100.5", "100.25"): one place would tell the model 100.2 for a song at 100.25, and a "keep
    /// the tempo" from it would move the song.
    private static func tempoText(_ bpm: Double) -> String {
        guard bpm.isFinite else { return String(bpm) }
        let hundredths = (bpm * 100).rounded()
        if hundredths.truncatingRemainder(dividingBy: 100) == 0 { return String(format: "%.0f", hundredths / 100) }
        if hundredths.truncatingRemainder(dividingBy: 10) == 0 { return String(format: "%.1f", hundredths / 100) }
        return String(format: "%.2f", hundredths / 100)
    }
}
