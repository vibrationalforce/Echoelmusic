import EchoelCore
import Foundation

/// Loop record (2026-11-04): while the song loops, a take keeps recording through every wrap, and
/// each pass of the loop becomes a take of its own in the track's take folder, the newest one
/// sounding (`Command.foldTake`). Pure, so the cutting is tested here, apart from the audio.
///
/// Time comes from two clocks of the render thread. The playhead (`EngineCore.positionSample`)
/// jumps back at each wrap; `EngineCore.playedFrames` never jumps, and the core reports it at each
/// wrap (`takeLoopWraps`). An audio take is one file written without a break: its passes are
/// regions of that one file at different offsets — no new file, no gap in the writing. A MIDI take
/// is cut into one clip per pass.
public enum LoopRecording {
    /// A take can start with no loop. Keep that distinct from no take at all.
    public struct Capture: Sendable {
        public let loop: Range<Tick>?

        public init(loop: Range<Tick>?) {
            self.loop = loop
        }
    }

    public static func playedLoop(region: Range<Tick>?, song: Range<Tick>?, capture: Capture?) -> Range<Tick>? {
        // A nil loop on a free take is a decision, not a fallback to the next snapshot.
        if let capture { return capture.loop }
        return region ?? song
    }

    /// The shortest loop a take is cut into passes over. A song's loop is not set by the musician:
    /// it runs from bar 1 to the end of the song's last bar (`Arranging.songLoop`), and a new, empty
    /// song loops ONE bar. A take on that is a first recording, not a loop record: an audio take
    /// suspends the loop, and so does a MIDI take on a song that plays nothing yet
    /// (`midiTakeRunsFreely`); a MIDI take over a short loop that plays something overdubs into
    /// one clip, as before. From two bars on there is a part to record passes over.
    public static let minimumBars = 2

    /// Whether a take over `loop` is cut into passes: the loop spans `minimumBars` bars at least.
    public static func recordsPasses(over loop: Range<Tick>?, meter: MeterMap) -> Bool {
        guard let loop else { return false }
        var end = loop.lowerBound
        for _ in 0..<minimumBars { end += meter.ticksPerBar(at: Swift.max(0, end)) }
        return loop.upperBound >= end
    }

    /// Whether a MIDI take runs freely, as an audio take does, over a loop too short to record
    /// passes over: when the song plays nothing yet (no note and no audio). Until 2026-11-18 a
    /// first take on a new song looped its one bar, and everything played for sixteen bars landed
    /// in bar 1. Over a short loop that plays something, the take still overdubs into it.
    /// Decided once, when the take begins, and kept to its end (`loopRuns(freeMIDITake:)`): an
    /// edit during the take that lengthens the song must not start the loop under it and fold what
    /// is played after the wrap onto what was played before.
    public static func midiTakeRunsFreely(songSounds: Bool, recordsPasses: Bool) -> Bool {
        !songSounds && !recordsPasses
    }

    /// Whether the song's loop runs: while it is on, except under a free take (an audio take, or
    /// a MIDI take on a song that plays nothing yet) over a loop too short to record passes over
    /// (that take runs freely), and except while the sender of a
    /// timecode chase runs. The sender is the master then: a wrap at the loop's end threw the song
    /// off it, the chase jumped back onto the sender, the loop threw it off again — at every quarter
    /// frame, and the chase never locked (2026-11-05).
    public static func loopRuns(isOn: Bool, freeTake: Bool, freeMIDITake: Bool = false, over loop: Range<Tick>?,
                                meter: MeterMap, timecodeRuns: Bool) -> Bool {
        isOn && !timecodeRuns && !freeMIDITake && (!freeTake || recordsPasses(over: loop, meter: meter))
    }

    /// Whether a take started now is cut into passes of the loop: it runs and spans enough bars.
    public static func takeRecordsPasses(isOn: Bool, over loop: Range<Tick>?, meter: MeterMap,
                                         timecodeRuns: Bool) -> Bool {
        isOn && !timecodeRuns && recordsPasses(over: loop, meter: meter)
    }

    /// A pass shorter than a quarter of a bar — Stop pressed just after the loop came round, or
    /// Record just before it did — is no take, and is dropped.
    public static func isTooShort(_ span: Range<Tick>, meter: MeterMap) -> Bool {
        span.upperBound - span.lowerBound < meter.ticksPerBar(at: Swift.max(0, span.lowerBound)) / 4
    }

    /// A moment of a take on both clocks: the playhead and the played frames, read together.
    public struct Moment: Equatable, Sendable {
        public var sample: Int64
        public var played: Int64

        /// The snapshot actually rendering this sample, which can lag the latest project edit.
        public var generation: UInt64

        public init(sample: Int64, played: Int64, generation: UInt64 = 0) {
            self.sample = sample
            self.played = played
            self.generation = generation
        }
    }

    /// Main thread only. Keep the tempo changes of this take, never its audio buffers or units.
    /// A snapshot superseded before rendering has no stamped events.
    public struct TempoHistory: Sendable {
        private var changes: [(generation: UInt64, time: TimeConversion)] = []

        mutating func record(_ snapshot: EngineSnapshot) {
            guard changes.last?.time != snapshot.time else { return }
            changes.append((snapshot.generation, snapshot.time))
        }

        func time(at generation: UInt64) -> TimeConversion? {
            var low = 0, high = changes.count
            while low < high {
                let mid = low + (high - low) / 2
                if changes[mid].generation <= generation { low = mid + 1 } else { high = mid }
            }
            return low > 0 ? changes[low - 1].time : changes.first?.time
        }

        var hasChanges: Bool { changes.count > 1 }

        /// What a safety copy of the take writes down and reads back (`MIDITakeJournal`).
        var entries: [(generation: UInt64, time: TimeConversion)] { changes }
        init(entries: [(generation: UInt64, time: TimeConversion)]) { changes = entries }
        init() {}
    }

    /// The loop a take ran over, in samples of the take's time, and where it wrapped.
    public struct Passes: Equatable, Sendable {
        public let loopStart: Int64
        public let loopEnd: Int64
        /// `playedFrames` at each wrap, rising.
        public let wraps: [Int64]

        public init(loop: Range<Tick>, wraps: [Int64], time: TimeConversion) {
            loopStart = time.sample(at: loop.lowerBound)
            loopEnd = Swift.max(time.sample(at: loop.upperBound), loopStart + 1)
            self.wraps = wraps.sorted()
        }

        /// How many wraps came at or before `played`: the pass that moment is in.
        func pass(at played: Int64) -> Int {
            // The array is sorted. Long overdubs can span thousands of short wraps.
            var lower = 0, upper = wraps.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if wraps[middle] <= played { lower = middle + 1 } else { upper = middle }
            }
            return lower
        }

        /// Where the sound played at `moment` was heard — `latency` samples earlier — as its pass
        /// and its playhead sample. The first pass reads the playhead, as a take without a loop
        /// does; once a wrap lies between, the played frames say where, since the playhead has
        /// jumped. A later pass starts on the loop's start at its wrap and never leaves the loop.
        public func locate(_ moment: Moment, latency: Int64) -> (pass: Int, sample: Int64) {
            let lag = Swift.max(0, latency)
            let heard = moment.played - lag
            let index = pass(at: heard)
            if index == 0 {
                guard pass(at: moment.played) > 0, let first = wraps.first else {
                    return (0, Swift.max(0, moment.sample - lag))
                }
                return (0, Swift.max(0, loopEnd - (first - heard)))
            }
            let into = heard - wraps[index - 1]
            return (index, loopStart + Swift.min(Swift.max(0, into), loopEnd - loopStart - 1))
        }
    }

    // MARK: - Audio

    /// One pass of an audio take: a region of the take's file.
    public struct AudioPass: Equatable, Sendable {
        public var start: Tick
        public var offset: Int
        public var length: Int
    }

    /// The regions an audio take of `frameCount` frames becomes. Its first frame came in while the
    /// playhead stood at `startSample` and the played frames at `startPlayed`; `latency` is output
    /// plus input. Without a wrap it is one region, placed as every take is (`RecordingPlacement`).
    /// With wraps, file frame `wrap − startPlayed + latency` was heard on the loop's start, so each
    /// pass is the stretch of the file between two of them: the first from where the take began,
    /// each later one on the loop's start. A pass shorter than a quarter bar is dropped, but never
    /// the whole take: where every pass is that short, all of them stay, each where it was played.
    public static func audioPasses(frameCount: Int, startSample: Int64, startPlayed: Int64, latency: Int64,
                                   wraps: [Int64], loop: Range<Tick>?, time: TimeConversion,
                                   meter: MeterMap) -> [AudioPass] {
        let placement = RecordingPlacement.place(startSample: startSample, latency: latency, time: time)
        let later = wraps.filter { $0 > startPlayed }.sorted()
        guard let loop, recordsPasses(over: loop, meter: meter), !later.isEmpty else {
            guard frameCount > placement.offset else {
                // Over within the latency: all of it was heard before the song's first sample.
                return frameCount > 0 ? [AudioPass(start: placement.start, offset: 0, length: frameCount)] : []
            }
            return [AudioPass(start: placement.start, offset: placement.offset, length: frameCount - placement.offset)]
        }
        let passes = Passes(loop: loop, wraps: later, time: time)
        let loopLength = passes.loopEnd - passes.loopStart
        let lag = Swift.max(0, latency)
        let cuts = later.map { (wrap: Int64) -> Int in
            Int(Swift.min(Swift.max(0, wrap - startPlayed + lag), Int64(frameCount)))
        }
        var result: [AudioPass] = [], short: [AudioPass] = []
        func keep(start: Tick, from first: Int, to last: Int, longest: Int64) {
            let length = Int(Swift.min(Int64(last - first), Swift.max(0, longest)))
            guard length > 0 else { return }
            let end = time.tick(atSample: time.sample(at: start) + Int64(length))
            // Less than one tick is no region a take folder can hold.
            guard end > start else { return }
            let pass = AudioPass(start: start, offset: first, length: length)
            if isTooShort(start..<end, meter: meter) { short.append(pass) } else { result.append(pass) }
        }
        if let cut = cuts.first, cut > placement.offset {
            keep(start: placement.start, from: placement.offset, to: cut,
                 longest: passes.loopEnd - time.sample(at: placement.start))
        }
        for (i, cut) in cuts.enumerated() {
            let next = i + 1 < cuts.count ? cuts[i + 1] : frameCount
            keep(start: loop.lowerBound, from: cut, to: next, longest: loopLength)
        }
        if result.isEmpty { result = short }
        guard result.isEmpty, frameCount > 0 else { return result }
        return [AudioPass(start: placement.start, offset: 0, length: frameCount)]
    }

    /// One Store transaction for files recorded on the same input clock. Every pass is kept, at its
    /// original sample offset: where the take folder over the loop is full, the next pass opens a
    /// further one with the pass before it (`foldTake`).
    public static func audioCommands(_ passes: [AudioPass], tracks: [(track: TrackID, media: MediaFile)],
                                     in project: Project) -> [Command] {
        guard !passes.isEmpty else { return [] }
        var commands: [Command] = []
        var names = project.tracks.map(\.name)
        for source in tracks {
            // The take is read asynchronously. The same song can have lost a track by
            // the time it lands. Don't resurrect that ID or mix two inputs onto one lane.
            let destination: TrackID
            if let track = project.track(source.track), track.kind == .audio {
                destination = source.track
            } else {
                destination = TrackID()
                let name = Names.unique(TakeRecovery.trackName, taken: names)
                names.append(name)
                commands.append(.addTrack(id: destination, name: name, kind: .audio, index: nil))
            }
            commands.append(.addMedia(source.media))
            commands += audioCommands(passes, media: source.media, track: destination)
        }
        return commands
    }

    /// The commands that put `passes` of the take file `media` on `track`, oldest first, each folded
    /// with the takes before it, so the newest sounds over its span. With `addMedia` first and in
    /// one `perform`, one undo step.
    public static func audioCommands(_ passes: [AudioPass], media: MediaFile, track: TrackID) -> [Command] {
        var commands: [Command] = []
        for pass in passes {
            let region = RegionID()
            commands.append(.placeAudio(track: track, id: region, media: media.id, start: pass.start))
            if pass.offset > 0 || pass.length != media.frameCount {
                commands.append(.trimRegion(track: track, region, offset: pass.offset, length: pass.length))
            }
            commands.append(.foldTake(track: track, take: region.rawValue, group: TakeGroupID()))
        }
        return commands
    }

    // MARK: - MIDI

    public enum NoteControl: Equatable, Sendable {
        /// Over `range` semitones; nil over the instrument's own.
        case bend(UInt32, range: Int? = nil)
        case detach
        /// Internal port loss marker for pads, hosted instruments and the built-in synth.
        /// No wire message is stored.
        case videoPadDisconnect
    }

    /// A message played while a MIDI take recorded, at the moment it was played.
    public struct Event: Equatable, Sendable {
        public var moment: Moment
        public var status: UInt8
        public var data1: UInt8
        public var data2: UInt8

        public var owner: UInt64
        public var noteControl: NoteControl?
        /// Transient port identity only. It never becomes a project field.
        public var source: UInt8

        public init(moment: Moment, status: UInt8, data1: UInt8, data2: UInt8, owner: UInt64 = 0,
                    noteControl: NoteControl? = nil, source: UInt8 = 0) {
            self.source = source
            self.owner = owner
            self.noteControl = noteControl
            self.moment = moment
            self.status = status
            self.data1 = data1
            self.data2 = data2
        }
    }

    /// The editable clip has per-pitch bends and channel-less controllers. Keep a member's
    /// bend with its own note, even when the bend precedes the strike. Never collapse a
    /// member's CC74 onto every other note. The optional original MPE file retains that axis
    /// and pressure. The port and temporary owner are discarded after the take.
    private struct VideoPadTake {
        struct Key {
            let member: Int
            let owner: UInt64
        }
        var held: [Int: Key] = [:]
        var wheels: [Int: UInt32] = [:]
        var masterWheelSource: UInt8?
        var masterSlideSource: UInt8?

        mutating func disconnect(_ source: UInt8, in take: inout MIDITake, at tick: Tick) {
            let first = Int(source) * 16
            for member in first..<(first + 16) { wheels[member] = nil }
            // A merged pitch can remain held by a second physical key. Clear the departing
            // owner's expression without cutting that note or bending it on a later reconnect.
            for (pitch, key) in held where key.member / 16 == Int(source) {
                take.noteBend(pitch: pitch, owner: key.owner, value: 0x8000_0000, at: tick)
                take.detachNote(pitch: pitch, owner: key.owner)
            }
            held = held.filter { $0.value.member / 16 != Int(source) }
            resetMaster(source, in: &take, at: tick)
        }

        /// Channel-mode bytes cannot be clip controls. Encode the audible reset on the two
        /// affected lanes, restricted to the departing port unless all voices were swept.
        mutating func resetMaster(_ source: UInt8?, in take: inout MIDITake, at tick: Tick) {
            if let wheel = masterWheelSource, source == nil || wheel == source {
                take.control(.pitchBend, value: 8_192, at: tick)
                masterWheelSource = nil
            }
            if let slide = masterSlideSource, source == nil || slide == source {
                take.control(.controller(number: 74), value: 64, at: tick)
                masterSlideSource = nil
            }
        }

        mutating func record(_ event: Event, in take: inout MIDITake, at tick: Tick) -> Bool {
            let channel = Int(event.status & 15)
            let member = Int(event.source) * 16 + channel
            let pitch = Int(event.data1)
            switch event.status & 0xF0 {
            case 0x90 where event.data2 > 0:
                let owner = event.owner != 0 ? event.owner : UInt64(member + 1)
                held[pitch] = Key(member: member, owner: owner)
                take.noteOn(pitch: pitch, velocity: Int(event.data2), at: tick, owner: owner)
                if let value = wheels[member] {
                    take.noteBend(pitch: pitch, owner: owner, value: value, at: tick)
                }
                return true
            case 0x80, 0x90:
                held[pitch] = nil
            case 0xE0 where channel > 0:
                let raw = UInt32(event.data1 & 127) | (UInt32(event.data2 & 127) << 7)
                move(member, to: raw << 18, in: &take, at: tick)
                return true
            case 0xE0:
                masterWheelSource = event.data1 == 0 && event.data2 == 64 ? nil : event.source
            case 0xB0 where event.data1 == 74:
                if channel > 0 { return true }
                masterSlideSource = event.data2 == 64 ? nil : event.source
            case 0xB0 where event.data1 == 121:
                if channel == 0 { resetMaster(event.source, in: &take, at: tick) }
                else { move(member, to: 0x8000_0000, in: &take, at: tick) }
                return true
            case 0xB0 where event.data1 == 120 || event.data1 == 123:
                for key in held.keys { take.noteOff(pitch: key, at: tick) }
                held.removeAll(keepingCapacity: true)
                wheels.removeAll(keepingCapacity: true)
                resetMaster(nil, in: &take, at: tick)
                return true
            default: break
            }
            return false
        }

        mutating func move(_ member: Int, to value: UInt32, in take: inout MIDITake, at tick: Tick) {
            wheels[member] = value
            for (pitch, key) in held where key.member == member {
                take.noteBend(pitch: pitch, owner: key.owner, value: value, at: tick)
            }
        }
    }

    /// A hosted instrument hears one channel. Its wheels and pedal may belong to
    /// different ports. Only write the releases for controls this pass moved.
    private struct HostedControls {
        var wheel: UInt8?
        var pedal: UInt8?
        var modulation: UInt8?

        /// All notes off (`sweeping`) leaves the modulation wheel where it is.
        mutating func reset(source: UInt8?, in take: inout MIDITake, at tick: Tick, sweeping: Bool = false) {
            if let pedal, source == nil || pedal == source {
                take.control(.controller(number: ControlChange.sustainPedal), value: 0, at: tick)
                self.pedal = nil
            }
            if let wheel, source == nil || wheel == source {
                take.control(.pitchBend, value: ControlChange.bendCentre, at: tick)
                self.wheel = nil
            }
            if !sweeping, let modulation, source == nil || modulation == source {
                take.control(.controller(number: 1), value: 0, at: tick)
                self.modulation = nil
            }
        }
    }

    /// Mirror the built-in synth's live controls for this pass only. A clip has one
    /// sustain lane. While another pedal is down it cannot release just the departing
    /// port's pedalled voices. Keep the shared pedal down and the recorded keys intact.
    private struct SynthControls {
        var wheel: UInt8?
        var modulation: UInt8?
        private var pedals: UInt8 = 0

        private func bit(_ source: UInt8) -> UInt8 {
            1 << (Int(source) % LiveKeys.sourceCapacity)
        }

        /// False suppresses a pedal-up masked by another source, or a channel mode
        /// whose effect was written as playable controls. Never synthesize note-offs.
        mutating func forward(_ event: Event, in take: inout MIDITake, at tick: Tick) -> Bool {
            switch event.data1 {
            case 1:
                modulation = event.data2 == 0 ? nil : event.source
            case 64:
                let mask = bit(event.source)
                if event.data2 >= 64 {
                    pedals |= mask
                } else {
                    pedals &= ~mask
                    return pedals == 0
                }
            case 121, 123:
                reset(source: nil, in: &take, at: tick)
                return false
            default: break // CC120 silences voices but leaves PolySynth's controls alone.
            }
            return true
        }

        mutating func reset(source: UInt8?, in take: inout MIDITake, at tick: Tick) {
            let previous = pedals
            if let source {
                let mask = bit(source)
                pedals &= ~mask
            } else {
                pedals = 0
            }
            if previous != 0 && pedals == 0 {
                take.control(.controller(number: ControlChange.sustainPedal), value: 0, at: tick)
            }
            if let wheel, source == nil || wheel == source {
                take.control(.pitchBend, value: ControlChange.bendCentre, at: tick)
                self.wheel = nil
            }
            if let modulation, source == nil || modulation == source {
                take.control(.controller(number: 1), value: 0, at: tick)
                self.modulation = nil
            }
        }
    }

    /// One pass of a MIDI take: a clip, in song time.
    public struct MIDIPass: Equatable, Sendable {
        public var start: Tick
        public var length: Tick
        public var notes: [Note]
        public var controls: [ControlChange]
    }

    /// The clips a MIDI take becomes, one per pass that holds a note, oldest first. Each note sits
    /// where it was heard (`latency`, the output latency, taken off) in the pass it was heard in; a
    /// key held across a wrap ends at the loop's end. Without a wrap it is the one clip a take has
    /// always been. A pass shorter than a quarter bar is dropped, and so is a take whose count-in was
    /// called off: no frame of the song played. `rest` is the tick a take began on out of a standing
    /// song; a first key in the clicks, or early by the latency, stands there and not a bar before.
    /// `leavingOut` is told each pass that is dropped, for no file holds its notes.
    public static func midiPasses(_ events: [Event], from start: Moment, to end: Moment, wraps: [Int64],
                                  loop: Range<Tick>?, latency: Int64, time: TimeConversion,
                                  meter: MeterMap, videoPads: Bool = false, hostedInstrument: Bool = false,
                                  builtInSynth: Bool = false, history: TempoHistory? = nil, rest: Tick? = nil,
                                  leavingOut: (MIDIPass) -> Void = { _ in }) -> [MIDIPass] {
        guard end.played > start.played else { return [] }
        let later = wraps.filter { $0 > start.played }.sorted()
        let span = loop ?? 0..<1
        let looped = recordsPasses(over: loop, meter: meter) && !later.isEmpty
        // A short overdub is one clip. Its playhead still wraps, so a held note
        // belongs to the end of its old bar even if its key-up arrives in the next one.
        let overdub = loop != nil && !span.isEmpty && !looped && !later.isEmpty
        let passes = Passes(loop: span, wraps: (looped || overdub) ? later : [],
                            time: history?.time(at: start.generation) ?? time)
        var heardPass = 0
        func locate(_ moment: Moment) -> (pass: Int, tick: Tick) {
            let heard = passes.locate(moment, latency: latency)
            let clock = history?.time(at: moment.generation) ?? time
            var sample = heard.sample
            if history?.hasChanges == true {
                // A remap moves the playhead, but not playedFrames. Since the last wrap these
                // clocks can now have advanced by different amounts. Use the actual playhead.
                let at = moment.played - Swift.max(0, latency)
                if heard.pass < passes.pass(at: moment.played) {
                    sample = clock.sample(at: span.upperBound) - (passes.wraps[heard.pass] - at)
                } else {
                    sample = moment.sample - Swift.max(0, latency)
                }
            }
            // A tick's sample rounds down, and so does the way back: the playhead on a bar line read as
            // the tick before it, a bar too early for the clip.
            var tick = clock.tick(atSample: Swift.max(0, sample))
            if clock.sample(at: tick + 1) <= sample { tick += 1 }
            // Only what was heard before the first frame. A jam can move the playhead back later.
            let early = moment.played - Swift.max(0, latency) <= start.played
            return (heard.pass, early ? Swift.max(tick, rest ?? 0) : tick)
        }
        var takes: [Int: MIDITake] = [:]
        var pads = VideoPadTake()
        let hosted = hostedInstrument && !videoPads
        var controls: [Int: HostedControls] = [:]
        let synth = builtInSynth && !hosted && !videoPads
        var synthControls: [Int: SynthControls] = [:]
        for event in events {
            let heard = locate(event.moment)
            if overdub && heard.pass > heardPass {
                takes[0]?.allNotesOff(at: span.upperBound)
                heardPass = heard.pass
            }
            let pass = overdub ? 0 : heard.pass
            let at = heard.tick
            if videoPads && event.noteControl == nil,
               pads.record(event, in: &takes[pass, default: MIDITake()], at: at) { continue }
            if let control = event.noteControl {
                switch control {
                case .bend(let value, let range):
                    takes[pass, default: MIDITake()].noteBend(pitch: Int(event.data1), owner: event.owner, value: value, range: range, at: at)
                case .detach:
                    takes[pass, default: MIDITake()].detachNote(pitch: Int(event.data1), owner: event.owner)
                case .videoPadDisconnect:
                    if videoPads { pads.disconnect(event.source, in: &takes[pass, default: MIDITake()], at: at) }
                    if hosted {
                        controls[pass, default: HostedControls()].reset(source: event.source,
                            in: &takes[pass, default: MIDITake()], at: at)
                    } else if synth {
                        synthControls[pass, default: SynthControls()].reset(source: event.source,
                            in: &takes[pass, default: MIDITake()], at: at)
                    }
                }
                continue
            }
            switch event.status & 0xF0 {
            case 0x90 where event.data2 > 0:
                takes[pass, default: MIDITake()].noteOn(pitch: Int(event.data1), velocity: Int(event.data2), at: at, owner: event.owner)
            case 0x80, 0x90:
                takes[pass, default: MIDITake()].noteOff(pitch: Int(event.data1), at: at)
            case 0xE0:
                let value = Int(event.data1 & 0x7F) | Int(event.data2 & 0x7F) << 7
                if hosted {
                    controls[pass, default: HostedControls()].wheel = value == ControlChange.bendCentre ? nil : event.source
                } else if synth {
                    synthControls[pass, default: SynthControls()].wheel = value == ControlChange.bendCentre ? nil : event.source
                }
                takes[pass, default: MIDITake()].control(.pitchBend, value: value, at: at)
            case 0xB0:
                // The synth ends its keys on both, and their releases never come: the held keys
                // are forgotten with them.
                if synth, event.data1 == 120 || event.data1 == 123 { takes[pass]?.allNotesOff(at: at) }
                if synth, !synthControls[pass, default: SynthControls()].forward(event,
                    in: &takes[pass, default: MIDITake()], at: at) { continue }
                if hosted {
                    switch event.data1 {
                    case 1:
                        controls[pass, default: HostedControls()].modulation = event.data2 == 0 ? nil : event.source
                    case 64:
                        controls[pass, default: HostedControls()].pedal = event.data2 >= 64 ? event.source : nil
                    case 120, 121, 123:
                        // Channel modes are not clip controls. Capture their effect on the unit.
                        if event.data1 != 121 { takes[pass, default: MIDITake()].allNotesOff(at: at) }
                        controls[pass, default: HostedControls()].reset(source: nil,
                            in: &takes[pass, default: MIDITake()], at: at, sweeping: event.data1 != 121)
                        continue
                    default: break
                    }
                }
                takes[pass, default: MIDITake()].control(.controller(number: Int(event.data1)), value: Int(event.data2), at: at)
            default: break
            }
        }
        let last = locate(end)
        if overdub && last.pass > heardPass {
            takes[0]?.allNotesOff(at: span.upperBound)
        }
        let first = locate(start)
        // A pass too short to be one is dropped, but never every note of the take, which no file holds.
        var result: [MIDIPass] = [], short: [MIDIPass] = []
        for pass in takes.keys.sorted() {
            guard let take = takes[pass] else { continue }
            let stop: Tick
            var isShort = false
            if !looped {
                stop = last.tick
            } else {
                let from = pass == 0 ? first.tick : span.lowerBound
                stop = pass >= last.pass ? last.tick : span.upperBound
                isShort = isTooShort(from..<Swift.max(from, stop), meter: meter)
            }
            guard let clip = take.clip(endingAt: stop, meter: meter) else { continue }
            let kept = MIDIPass(start: clip.start, length: clip.length, notes: clip.notes, controls: clip.controls)
            if isShort { short.append(kept) } else { result.append(kept) }
        }
        guard !result.isEmpty else { return short }
        short.forEach(leavingOut)
        return result
    }

    /// The commands that put `passes` on `track` as clips named "Take n", n from `firstNumber`,
    /// oldest first, each folded with the takes before it. In one `perform`, one undo step.
    public static func midiCommands(_ passes: [MIDIPass], track: TrackID, firstNumber: Int, firstClip: ClipID = ClipID()) -> [Command] {
        var commands: [Command] = []
        for (i, pass) in passes.enumerated() {
            let clip = i == 0 ? firstClip : ClipID(), placement = PlacementID()
            commands += [.createClip(track: track, id: clip, name: "Take \(firstNumber + i)", length: pass.length),
                         .addNotes(clip, pass.notes),
                         .setControls(clip, pass.controls),
                         .placeClip(track: track, id: placement, clip: clip, start: pass.start),
                         .foldTake(track: track, take: placement.rawValue, group: TakeGroupID())]
        }
        return commands
    }

    /// One transaction even when Undo or deletion removed the armed instrument during the take.
    /// Never reuse a deleted ID or attach a take to an unrelated track at its old index. Every
    /// pass is kept, as for audio.
    public static func midiCommands(_ passes: [MIDIPass], track: TrackID, in project: Project, firstClip: ClipID = ClipID()) -> [Command] {
        guard !passes.isEmpty else { return [] }
        if let held = project.track(track), held.kind == .instrument {
            let number = Names.number(after: "Take", taken: held.clips.map(\.name))
            return midiCommands(passes, track: track, firstNumber: number, firstClip: firstClip)
        }
        let destination = TrackID()
        let name = Names.unique(TakeRecovery.trackName, taken: project.tracks.map(\.name))
        return [.addTrack(id: destination, name: name, kind: .instrument, index: nil)]
            + midiCommands(passes, track: destination, firstNumber: 1, firstClip: firstClip)
    }
}
