import EchoelCore
import EchoelDSP
import EchoelKernels
import Foundation

/// Everything the render thread needs for one state of the project, compiled on the main
/// thread: the timeline, and per instrument track its synth slot, its note events and its
/// mix gains. Rebuilding one is cheap — the event arrays are shared with the plan, not
/// copied — so a fader move publishes a new snapshot without recompiling any notes.
public struct EngineSnapshot: Sendable {
    public struct Lane: Sendable {
        let object: SpatialObjectPath?
        public let track: TrackID
        public let slot: Int
        public let events: [PlaybackPlan.NoteEvent]
        let heldNotes: PlaybackPlan.HeldNotes
        public let gainLeft: Float
        public let gainRight: Float
        /// Per built-in device (`InstrumentDevice.builtIn` order), the values its kernel plays, by
        /// address: each from the track, a value it does not store at its row's song default, for every
        /// lane whatever it plays, so each device keeps its sound across a detour through another.
        public let values: [[Float]]
        /// Which instrument in the slot plays the events.
        public let device: InstrumentDevice
        /// `device`'s place in `InstrumentDevice.builtIn`, or −1 for a plugin or an instrument from a
        /// later build — found here, so the render thread never reads the list.
        public let builtInIndex: Int
        /// The sample a sampler lane plays. The snapshot holds the reference, so the buffer
        /// lives exactly as long as a snapshot that can still reach the render thread.
        public let sample: SampleBuffer?
        /// The loaded Audio Unit a plugin lane plays, held like the sample.
        public let unit: (any HostedInstrument)?
        /// The wavetable the synth plays, cut from the track's file (`Wavetables`), held like the
        /// sample; nil plays the factory shapes.
        public var wavetable: WavetableBank? = nil
        /// The pads a sampler lane's sample is cut into (`InstrumentSettings.slices`), in frames of
        /// that buffer; `.none` plays it across the keys. A value: nothing to keep alive.
        public var slices = SampleSlices.none
        /// The track's insert effects, in order, held like the unit.
        public let inserts: [any HostedProcessor]
        /// Those of `inserts` that hear another track (`KeyTap`).
        public var keyed: [KeyTap] = []
        public internal(set) var sends: [SendTap]
        /// First interface channel of the pair the lane plays on, or −1 for the master mix.
        public let output: Int
        /// The track's clips as loops, for the session.
        public let clips: [PlaybackPlan.ClipEvents]
        /// Changes exactly when the notes the arrangement plays on the track change, and beside it
        /// one number per clip of `clips`. The render thread releases a lane's sounding notes only
        /// when what sounds changed, so neither a fader ride nor an edit of a clip that waits cuts
        /// a held chord.
        public let eventsRevision: UInt64
        public let clipRevisions: [UInt64]

        /// The number of `clip`'s notes; nil when the lane has no such clip.
        func revision(of clip: ClipID) -> UInt64? {
            for index in clips.indices where clips[index].clip == clip { return clipRevisions[index] }
            return nil
        }
        /// Set when automation moves the lane's level or pan (or the master's): the gains above
        /// are then only the value at the playhead.
        public internal(set) var mix: MovingMix?
        /// Values of the track's built-in instrument that the song automates.
        public let patchLanes: [PatchAutomation]
        /// Values of the track's built-in instrument that routes move (W2).
        public var patchRoutes: [PatchModulation] = []
        /// The track's arpeggiator while it is on: the engine plays the keys played live through
        /// it. The clip notes are already arpeggiated in `events` and `clips` (`PlaybackPlan`).
        public var arpeggio: ArpSettings? = nil
    }

    /// A value of a built-in instrument that routes move, compiled for the render thread: its row,
    /// its lane if the song automates it too, and the routes.
    public struct PatchModulation: Sendable {
        public let index: Int
        public let lane: PatchAutomation?
        public internal(set) var routes: MixModulation
    }

    /// A value of a built-in instrument and its lane, compiled for the render thread.
    public struct PatchAutomation: Sendable {
        public let lane: AutomationLane
        /// A stepped value (the waveform, the sampler's root key and mode) holds each point's value
        /// until the next; any other moves between points.
        public let holds: Bool
        /// The row's address in its device's kernel: its place in the device's table.
        public let index: Int

        /// `parameter` is a row of a built-in device's table. Builds the tables: off the render thread.
        public init(_ parameter: InstrumentParameter, lane: AutomationLane) {
            self.lane = lane
            holds = parameter.taper == .stepped
            index = Self.index(of: parameter)
        }

        /// The row's place in its device's table. Off the render thread.
        static func index(of parameter: InstrumentParameter) -> Int {
            InstrumentDevice.builtIn.lazy.compactMap { (device: InstrumentDevice) -> Int? in
                device.parameters.firstIndex { $0.key == parameter.key }
            }.first ?? 0
        }

        /// The lane's value at `position`, the way the field takes it. Render-safe. A choice is an
        /// index, rounded here in Double: the render thread makes the value a Float, and as a Float
        /// a point just below a half (0.49999999) is already 0.5 and would round up a choice.
        public func value(atPosition position: Double) -> Double? {
            holds ? lane.heldValue(atPosition: position).map { $0.rounded() } : lane.value(atPosition: position)
        }
    }

    /// A hosted unit's parameter and its lane, compiled for the render thread: the lane holds
    /// 0…1 of the parameter's travel, `range` is the unit's own.
    public struct UnitAutomation: Sendable {
        public let unit: any ParameterScheduling
        public let address: UInt64
        public let range: ClosedRange<Float>
        public let lane: AutomationLane

        /// The unit's value for the lane at a fractional tick, or nil for a lane without points.
        public func value(at position: Double) -> Float? {
            guard let travel = lane.value(atPosition: position) else { return nil }
            let n = Float(travel.isFinite ? Swift.min(Swift.max(travel, 0), 1) : 0)
            return range.lowerBound + n * (range.upperBound - range.lowerBound)
        }
    }

    /// The master's strip and the lanes that move it.
    public struct MasterMix: Sendable {
        public let strip: MixerStrip
        public let volume: AutomationLane?
        public let pan: AutomationLane?
        /// Routes on the master's volume and pan (W2), nil without one.
        public var volumeRoutes: MixModulation? = nil
        public var panRoutes: MixModulation? = nil

        var moves: Bool { volume != nil || pan != nil || volumeRoutes != nil || panRoutes != nil }
    }

    /// A track's gains that move with automation. Pure, render-safe.
    public struct MovingMix: RecordedGainCurve {
        var padLayer: VideoPadMixBus.Lane? = nil
        public let strip: MixerStrip
        public let volume: AutomationLane?
        public let pan: AutomationLane?
        /// Nil when the lane skips the master (its own output pair, or a send's pre-master tap).
        public internal(set) var master: MasterMix?
        /// Routes on the track's volume and pan (W2), nil without one.
        public var volumeRoutes: MixModulation? = nil
        public var panRoutes: MixModulation? = nil

        var usesRecordedTime: Bool {
            volumeRoutes?.usesRecordedTime == true || panRoutes?.usesRecordedTime == true
                || master?.volumeRoutes?.usesRecordedTime == true || master?.panRoutes?.usesRecordedTime == true
        }

        public func gains(at position: Double) -> (Float, Float) {
            var track = strip
            if let value = volume?.value(atPosition: position) { track.volumeDB = value }
            if let value = pan?.value(atPosition: position) { track.pan = value }
            if let volumeRoutes { track.volumeDB = volumeRoutes.value(track.volumeDB, at: position) }
            if let panRoutes { track.pan = panRoutes.value(track.pan, at: position) }
            var bus = MixerStrip()
            if let master {
                bus = master.strip
                if let value = master.volume?.value(atPosition: position) { bus.volumeDB = value }
                if let value = master.pan?.value(atPosition: position) { bus.pan = value }
                if let routes = master.volumeRoutes { bus.volumeDB = routes.value(bus.volumeDB, at: position) }
                if let routes = master.panRoutes { bus.pan = routes.value(bus.pan, at: position) }
            }
            let pair = EngineSnapshot.gains(track: track, master: bus)
            guard let padLayer else { return pair }
            let gain = padLayer.gain
            return (pair.0 * gain, pair.1 * gain)
        }
    }

    /// A send whose level, or whose track's level, moves — by a lane, by routes (W2), or both.
    public struct MovingSend: RecordedGainCurve {
        public internal(set) var mix: MovingMix
        public let levelDB: Double
        public let level: AutomationLane?
        /// Routes on the send's level; the lane's value, or the stored one, is their base.
        public var levelRoutes: MixModulation? = nil

        var usesRecordedTime: Bool { levelRoutes?.usesRecordedTime == true || mix.usesRecordedTime }

        public func gains(at position: Double) -> (Float, Float) {
            let (left, right) = mix.gains(at: position)
            let base = level?.value(atPosition: position) ?? levelDB
            let send = EngineSnapshot.linear(levelRoutes?.value(base, at: position) ?? base)
            return (left * send, right * send)
        }
    }

    /// Where a track's post-fader signal also goes: return bus `bus`, at these gains.
    public struct SendTap: Sendable {
        public let bus: Int
        public let gainLeft: Float
        public let gainRight: Float
        public internal(set) var moving: MovingSend?
    }

    /// An insert that hears another track (`Insert.keyInput`): the effect, and the slot of the
    /// instrument track whose sound it hears. The engine copies that slot's bus before the track's
    /// own inserts and fader touch it, so a muted track still keys, and hands the copy to the
    /// effect for each run of its chain.
    public struct KeyTap: Sendable {
        public let effect: any HostedProcessor
        public let slot: Int
    }

    /// A return track: its own bus, effects and fader. Solo does not silence it — the soloed
    /// track's sends must still be heard through it. A soloed return plays in place: every other
    /// track's own output goes quiet, but what it sends to that return still arrives.
    public struct ReturnLane: Sendable {
        public let track: TrackID
        public let bus: Int
        public let gainLeft: Float
        public let gainRight: Float
        public let inserts: [any HostedProcessor]
        public let output: Int
        public internal(set) var mix: MovingMix?
    }

    /// An audio track: its regions, each resolved to the buffer it plays and to output samples.
    public struct AudioLane: Sendable {
        let object: SpatialObjectPath?
        public let track: TrackID
        /// The session slot the track's clips launch in, or −1 without one.
        public internal(set) var slot: Int
        /// The track's audio clips with their buffers, for the session.
        public let loops: [AudioLoop]
        public let gainLeft: Float
        public let gainRight: Float
        /// Sorted by `startSample`. Overlapping regions both sound.
        public let regions: [Region]
        /// The furthest any region up to and with each index sounds, so the render thread finds the
        /// first that can still sound without going through a song's past (`forEachSounding`).
        let reach: [Int64]
        public let inserts: [any HostedProcessor]
        /// Those of `inserts` that hear another track (`KeyTap`), and those that did and still cross
        /// over (`keepingKeys`).
        public var keyed: [KeyTap] = []
        public internal(set) var sends: [SendTap]
        public let output: Int
        public internal(set) var mix: MovingMix?
        /// The interface input the lane plays through its strip, or −1.
        public let monitor: Int
        /// The right side's input when the lane monitors a stereo pair, −1 when it monitors one
        /// input in both sides (or none). Set only together with `monitor`.
        public let monitorRight: Int
    }

    static func reach(of regions: [Region]) -> [Int64] {
        var furthest = Int64.min
        return regions.map { region in
            furthest = Swift.max(furthest, region.endSample)
            return furthest
        }
    }

    /// An audio clip resolved to its buffer: `length` buffer frames from `offset` each pass of
    /// `loopLength` ticks.
    public struct AudioLoop: Sendable {
        public let clip: ClipID
        public let buffer: SampleBuffer
        public let offset: Double
        public let length: Double
        public let step: Double
        public let loopLength: Tick
    }

    /// An audio region in output samples. The buffer is held by the snapshot, as for samplers.
    public struct Region: Sendable {
        /// The recording on its track. The stretches a comp chooses of one take share it.
        public let id: RegionID
        public internal(set) var startSample: Int64
        /// One past the last output sample the region writes.
        public internal(set) var endSample: Int64
        public let buffer: SampleBuffer
        /// First frame of the buffer that plays, and how many play.
        public internal(set) var offset: Double
        public internal(set) var length: Double
        /// Buffer frames per output sample: the file plays at its own speed at any output rate.
        public let step: Double
        /// The region's own level and fades, in buffer frames (AUD-2).
        public var envelope: RegionEnvelope = .unity
        /// Where it begins in the song, which no tempo changes.
        var start: Tick = 0
        /// The exact song time before quantization to the output sample grid.
        var startSeconds: Double = 0
        /// Its first part in the lane when an edit only cut one recording into several that follow
        /// on without a break (`connectContinuousRegions`), −1 for a region by itself.
        var chain = -1
        /// Where it ends for a lane that reads on in it across a new tempo (`LaneReading`).
        var last = RegionEnd()

        /// Its end is its own: nothing follows on, and nothing of the recording is left past it.
        mutating func endsHere() {
            last = RegionEnd(sample: endSample, frame: offset + length, fadeOut: envelope.fadeOut,
                             fadeOutShape: envelope.fadeOutShape)
        }
    }

    /// Where a region ends, or the last part of the recording it belongs to (`Region.chain`).
    struct RegionEnd: Sendable {
        /// On the song's grid: one past the last output sample.
        var sample: Int64 = 0
        /// In the buffer: one past the last frame.
        var frame: Double = 0
        /// Frames of the recording that lie past `frame`: a comp cuts a take on a bar, wherever in
        /// the take a tempo puts that. 0 where the recording ends, or what is kept of it.
        var spare: Double = 0
        /// The output sample a comp cuts it at, however much of it is still to be read there: its
        /// end where the comp takes no more of it or the next stretch follows on, else the start of
        /// the next stretch; `.max` for none.
        var cut = Int64.max
        var fadeOut: Double = 0
        var fadeOutShape = FadeShape.linear
    }

    /// Rises with every published snapshot; the render thread re-seeks when it changes.
    public let generation: UInt64
    public let time: TimeConversion
    let rendersRecordedMotion: Bool
    /// The first bar's time signature.
    public let timeSignature: TimeSignature
    /// Every bar's: where the click accents, a launch waits for, a host's downbeat falls.
    public let meter: MeterMap
    /// The song's key without its names, handed to every insert at each chunk (VOX): a harmonizer
    /// sings its choir styles in it. Compiled here, so the render thread never reads the song.
    public let key: SongKey
    /// The song's tone system and concert pitch as every built-in tuned voice plays them (synth,
    /// sampler): compiled here, handed to each kernel when the snapshot is taken up.
    public let temperament: Temperament
    public private(set) var lanes: [Lane]
    public private(set) var audioLanes: [AudioLane]
    /// The slots whose bus some insert hears (`KeyTap`), each once, ascending.
    public private(set) var keySlots: [Int]
    /// The interface inputs the audio lanes monitor, a bit per input, in sets the render reads
    /// together each chunk (`InputMonitor.read(group:into:stride:frames:)`): the two sides of a
    /// stereo pair, and every input linked to them through another pair, stay lined up sample for
    /// sample. A lone input is a set of one; no input is in two sets.
    public let inputGroups: [UInt32]
    public private(set) var returns: [ReturnLane]
    /// One past the last output sample any audio region writes; 0 without audio.
    public let audioEnd: Int64
    /// Some lane automates a value of its built-in instrument.
    public let automatesPatches: Bool
    /// Some lane's built-in instrument has a value that routes move (W2).
    public let modulatesPatches: Bool
    /// One of those routes reads the song position (`lfo.1`), so the value moves while the song
    /// plays and is set again on the automation grid, live and in an export alike.
    public let clocksPatches: Bool
    /// Whether an enabled route reads the song's Envelope Follower (`envelope.1`) and the song has
    /// one: then the engine renders in pieces that end on the song's grid of
    /// `EngineCore.followerSegment` frames (longer only where a piece carries a fade), so the level
    /// is read at the same points live and in an export.
    public private(set) var readsFollower: Bool
    public private(set) var selectedFollower: (any HostedProcessor)?
    private let followerTracks: [(track: TrackID, unit: any HostedProcessor)]
    /// The song's lanes on parameters of loaded, playing units. A lane on a unit that is not
    /// loaded, bypassed, or does not have that parameter (another version) does nothing.
    public let unitAutomation: [UnitAutomation]
    /// The master's loaded, active insert effects in order, run on the master pair after
    /// everything is mixed into it.
    public let masterEffects: [any HostedProcessor]
    /// How long each track and return waits so that every lane lines up behind the latency of its
    /// instrument and effects (`DelayCompensation`), from the latencies the units report as this
    /// snapshot is compiled. A unit whose latency changes is compensated from the next snapshot.
    public private(set) var compensation: DelayCompensation
    /// The return buses each track's sends lead into, whatever its mute, solo or send level: what
    /// the plan counts as fed, so a mute, a solo or a send pulled to silence never moves the
    /// others in time (`DelayCompensation`).
    private let feeds: [TrackID: [Int]]
    let videoPadBus: VideoPadMixBus?

    /// `samples` holds the loaded buffer of every media file a sampler track may play; a
    /// file that is missing or not yet loaded leaves its track silent.
    /// `units` holds the loaded Audio Unit of every plugin track, at this sample rate; a plugin
    /// track without one (still loading, missing on this device) stays silent.
    /// `effects` holds each track's loaded insert effects in order; one prepared for another
    /// rate is left out.
    /// `revisions` numbers each track's events and clips (`EventRevisions`); without one, every
    /// snapshot counts as an edit of the track.
    /// `isolating` is one stem of the mix: only that track or return reaches the output, every
    /// other one's own output is quiet, and every send still arrives, so the return a track feeds
    /// carries its reverb. Isolating a track quiets every return; the stems of one song add up
    /// to its mix.
    /// `warped` holds the stretch of every warped region and of every session clip that follows the
    /// tempo (`RegionWarp`); one whose stretch is not there yet is silent.
    public init(plan: PlaybackPlan, project: Project, slots: [TrackID: Int], sampleRate: Double, generation: UInt64,
                samples: [MediaID: SampleBuffer] = [:], units: [TrackID: any HostedInstrument] = [:],
                effects: [TrackID: [any HostedProcessor]] = [:], outputChannels: Int = 2,
                revisions: [TrackID: EventRevision] = [:], monitoring: [TrackID: Int] = [:],
                monitoringRight: [TrackID: Int] = [:],
                masterEffects: [any HostedProcessor] = [], isolating: TrackID? = nil,
                modulation: ModulationInputs? = nil, renderRecordedMotion: Bool = false, warped: [RegionWarp.Key: SampleBuffer] = [:],
                wavetables: [WavetableSource: WavetableBank] = [:], handFilter: HandFilterBinding? = nil,
                videoMix: VideoPadMixBus? = nil) {
        /// Whether a track's own output reaches the mix in this render.
        let heard = { (track: TrackID) in isolating == nil || isolating == track }
        let inserts = { (track: TrackID) in (effects[track] ?? []).filter { $0.sampleRate == sampleRate } }
        let masterChain = masterEffects.filter { $0.sampleRate == sampleRate }
        self.masterEffects = masterChain
        self.generation = generation
        time = TimeConversion(tempoMap: plan.tempoMap, sampleRate: sampleRate)
        timeSignature = project.timeSignature
        meter = project.meterMap
        key = SongKey(project.context)
        temperament = Temperament(project.context)
        let anySolo = project.tracks.contains { $0.mixer.isSoloed }
        let master = project.master
        let conversion = TimeConversion(tempoMap: plan.tempoMap, sampleRate: sampleRate)
        /// A track on its own pair skips the master; a pair this device lacks falls back to it.
        let route = { (track: Track) -> (output: Int, master: MixerStrip) in
            guard let output = track.output, output >= 2, output + 1 < outputChannels else { return (-1, master) }
            return (output, MixerStrip())
        }
        let automation = Dictionary(project.automation.map { ($0.target, $0) }, uniquingKeysWith: { first, _ in first })
        /// The song's Envelope Follower, which `envelope.1` reads: the first one playing, tracks in
        /// their order, then the master.
        followerTracks = project.tracks.compactMap { track in
            guard track.kind == .audio || track.kind == .returnTrack || (track.kind == .instrument && slots[track.id] != nil),
                  let unit = inserts(track.id).first(where: { !$0.isBypassed && $0.modulationLevel != nil }) else { return nil }
            return (track.id, unit)
        }
        let follower = followerTracks.first?.unit ?? masterChain.first { !$0.isBypassed && $0.modulationLevel != nil }
        selectedFollower = follower
        readsFollower = follower != nil && project.modRoutes.contains { $0.enabled && $0.source == .envelope1 }
        var masterMix = MasterMix(strip: master, volume: automation[.masterVolume], pan: automation[.masterPan])
        let recordings = MixModulation.Recordings(renderRecordedMotion ? project : nil)
        rendersRecordedMotion = !recordings.takes.isEmpty
        masterMix.volumeRoutes = MixModulation(.masterVolume, in: project, inputs: modulation, follower: follower, recordings: recordings)
        masterMix.panRoutes = MixModulation(.masterPan, in: project, inputs: modulation, follower: follower, recordings: recordings)
        let masterMoves = masterMix.moves
        /// Nil when nothing moves the track's gains, so the render thread keeps the fixed ones.
        /// A route moves them as a lane does; an offline render passes no inputs, so only a route on
        /// the song clock (`lfo.1`) does there.
        let layers = videoMix?.matches(project) == true ? videoMix : nil
        videoPadBus = layers
        let moving = { (track: Track, throughMaster: Bool) -> MovingMix? in
            let layer = layers?.lane(for: track.id)
            let volume = automation[.volume(track.id)], pan = automation[.pan(track.id)]
            let volumeRoutes = MixModulation(.volume(track.id), in: project, inputs: modulation, follower: follower, recordings: recordings)
            let panRoutes = MixModulation(.pan(track.id), in: project, inputs: modulation, follower: follower, recordings: recordings)
            guard layer != nil || volume != nil || pan != nil || volumeRoutes != nil || panRoutes != nil || (throughMaster && masterMoves)
            else { return nil }
            var mix = MovingMix(strip: track.mixer, volume: volume, pan: pan, master: throughMaster ? masterMix : nil)
            mix.padLayer = layer
            mix.volumeRoutes = volumeRoutes
            mix.panRoutes = panRoutes
            return mix
        }
        let returnTracks = project.tracks.filter { $0.kind == .returnTrack }
        var busOf: [TrackID: Int] = [:]
        for (index, track) in returnTracks.enumerated() { busOf[track.id] = index }
        returns = returnTracks.enumerated().map { index, track in
            let (output, into) = route(track)
            let quiet = track.mixer.isMuted || !heard(track.id)
            let (left, right) = quiet ? (0, 0) : Self.gains(track: track.mixer, master: into)
            return ReturnLane(track: track.id, bus: index, gainLeft: left, gainRight: right, inserts: inserts(track.id),
                              output: output, mix: quiet ? nil : moving(track, output < 0))
        }
        let soloedReturns = Set(returnTracks.filter(\.mixer.isSoloed).map(\.id))
        let topology = Dictionary(project.tracks.map { (track: Track) -> (TrackID, [Int]) in
            (track.id, track.sends.compactMap { busOf[$0.target] })
        }, uniquingKeysWith: { first, _ in first })
        feeds = topology
        /// Post-fader, post-pan: the track's own gains (without the master) times the send level.
        /// A track silenced by someone else's solo still feeds a soloed return; a muted one feeds none.
        let sends = { (track: Track, audible: Bool) -> [SendTap] in
            guard !track.mixer.isMuted, audible || !soloedReturns.isEmpty else { return [] }
            let (left, right) = Self.gains(track: track.mixer, master: MixerStrip())
            return track.sends.compactMap { send in
                guard let bus = busOf[send.target], audible || soloedReturns.contains(send.target) else { return nil }
                let level = Self.linear(send.levelDB)
                let lane = automation[.send(track.id, to: send.target)]
                let routes = MixModulation(.send(track.id, to: send.target), in: project, inputs: modulation, follower: follower, recordings: recordings)
                let pre = moving(track, false)
                guard level > 0 || lane != nil || routes != nil else { return nil }
                var movingSend: MovingSend?
                if lane != nil || pre != nil || routes != nil {
                    movingSend = MovingSend(mix: pre ?? MovingMix(strip: track.mixer, volume: nil, pan: nil, master: nil),
                                            levelDB: send.levelDB, level: lane)
                    movingSend?.levelRoutes = routes
                }
                return SendTap(bus: bus, gainLeft: left * level, gainRight: right * level, moving: movingSend)
            }
        }
        func loadedSample(_ track: Track) -> SampleBuffer? {
            track.instrument.device == .sampler ? track.instrument.sample.flatMap { samples[$0] } : nil
        }
        func loadedUnit(_ track: Track) -> (any HostedInstrument)? {
            guard track.instrument.device == .plugin, let unit = units[track.id], unit.sampleRate == sampleRate else { return nil }
            return unit
        }
        var keySources: [TrackID: (slot: Int, carrierAvailable: Bool)] = [:]
        for events in plan.tracks {
            guard let source = project.track(events.track), let slot = slots[events.track] else { continue }
            // An available carrier may be intentionally silent between notes. A missing carrier
            // leaves the vocoder dry until its instrument or media becomes available again.
            let available = switch source.instrument.device {
            case .synth, .drums: true
            case .sampler: loadedSample(source) != nil
            case .plugin: loadedUnit(source) != nil
            case .unrecognized: false
            }
            keySources[events.track] = (slot, available)
        }
        let keyed = { (track: Track, chain: [any HostedProcessor]) -> [KeyTap] in
            track.inserts.compactMap { insert -> KeyTap? in
                guard let key = insert.keyInput, let source = keySources[key.track],
                      insert.plugin != StudioVocoder.component || source.carrierAvailable,
                      let effect = chain.first(where: { $0.insert == insert.id }) else { return nil }
                return KeyTap(effect: effect, slot: source.slot)
            }
        }
        let clipSong = RegionWarp.song(forClipsOf: project)
        audioLanes = project.tracks.filter { $0.kind == .audio }.map { track in
            let audible = !track.mixer.isMuted && (!anySolo || track.mixer.isSoloed)
            let outward = audible && heard(track.id)
            let (output, into) = route(track)
            let (left, right) = outward ? Self.gains(track: track.mixer, master: into) : (0, 0)
            // What the comp of the track's take folders chooses, crossfaded at its cuts (Recovery 4).
            let ends = Dictionary(track.takeGroups.isEmpty ? [] : track.regions.map { ($0.id, $0.offset + $0.length) },
                                  uniquingKeysWith: { first, _ in first })
            var regions = track.playedRegions(in: project).compactMap { region -> Region? in
                var played = Self.resolve(region, samples: samples, time: conversion, sampleRate: sampleRate,
                                          project: project, warped: warped)
                if let end = ends[region.id], !RegionWarp.isStretched(region), let frame = played?.last.frame,
                   let frames = played?.buffer.frameCount {
                    played?.last.spare = Swift.max(0, Double(Swift.min(end, frames)) - frame)
                }
                return played
            }
            if !track.takeGroups.isEmpty { Self.cutStretches(&regions, of: Set(track.takeGroups.flatMap(\.takes))) }
            Self.connectContinuousRegions(&regions)
            let inputs = Self.monitored(monitoring[track.id], right: monitoringRight[track.id])
            let loops = track.clips.compactMap { clip -> AudioLoop? in
                guard let audio = clip.audio, let buffer = samples[audio.media], sampleRate > 0, sampleRate.isFinite else { return nil }
                if let region = RegionWarp.region(of: clip) {
                    // A clip that follows the tempo plays its stretch, which already runs at the
                    // song's tempo; never at the wrong speed. Until the stretch for this key is in
                    // (a new clip, a new tempo) it is a loop of no frames: silent, but the session
                    // keeps it, so a launched clip stays launched on its beat and sounds from the
                    // snapshot that brings the stretch. A missing loop would read as a deleted clip
                    // and stop it. A clip with nothing to stretch (its part past the end of the
                    // file as loaded) has no key, and no loop. One whose stretch cannot be made at
                    // all, longer than `RegionWarp.maximumFrames`, waits silent like one not in yet.
                    guard let key = RegionWarp.key(of: region, in: clipSong, buffer: buffer) else { return nil }
                    guard let stretched = warped[key], stretched.frameCount > 0 else {
                        return AudioLoop(clip: clip.id, buffer: buffer, offset: 0, length: 0, step: 1, loopLength: clip.length)
                    }
                    return AudioLoop(clip: clip.id, buffer: stretched, offset: 0, length: Double(stretched.frameCount),
                                     step: stretched.sampleRate / sampleRate, loopLength: clip.length)
                }
                let length = Swift.min(audio.length, buffer.frameCount - audio.offset)
                guard audio.offset >= 0, length > 0 else { return nil }
                return AudioLoop(clip: clip.id, buffer: buffer, offset: Double(audio.offset), length: Double(length),
                                 step: buffer.sampleRate / sampleRate, loopLength: clip.length)
            }
            let chain = inserts(track.id)
            return AudioLane(object: SpatialObjectPath(track: track) { automation[$0] },
                             track: track.id, slot: slots[track.id] ?? -1, loops: loops,
                             gainLeft: left, gainRight: right, regions: regions, reach: Self.reach(of: regions),
                             inserts: chain, keyed: keyed(track, chain), sends: sends(track, audible), output: output,
                             mix: outward ? moving(track, output < 0) : nil,
                             monitor: inputs.left, monitorRight: inputs.right)
        }
        inputGroups = Self.groups(audioLanes)
        audioEnd = audioLanes.flatMap(\.regions).map(\.endSample).max() ?? 0
        let compiled = plan.tracks.compactMap { events -> Lane? in
            guard let slot = slots[events.track], let track = project.track(events.track) else { return nil }
            let audible = !track.mixer.isMuted && (!anySolo || track.mixer.isSoloed)
            let outward = audible && heard(track.id)
            let (output, into) = route(track)
            let (left, right) = outward ? Self.gains(track: track.mixer, master: into) : (0, 0)
            // The lanes of the device that plays; another device's stay in the song for switching back.
            var patchLanes: [PatchAutomation] = []
            var patchRoutes: [PatchModulation] = []
            for parameter in track.instrument.device.parameters {
                let address = ParameterAddress(.track(track.id), parameter.key)
                let lane = automation[address].map { PatchAutomation(parameter, lane: $0) }
                if let lane { patchLanes.append(lane) }
                if let routes = MixModulation(address, in: project, inputs: modulation, follower: follower,
                                              recordings: recordings, handFilter: handFilter) {
                    patchRoutes.append(PatchModulation(index: PatchAutomation.index(of: parameter), lane: lane, routes: routes))
                }
            }
            // Every built-in device's values, the stored one or the row's song default: the sampler's
            // root key and envelope sound as the song holds them.
            let values: [[Float]] = InstrumentDevice.builtIn.map { (device: InstrumentDevice) -> [Float] in
                device.parameters.map { (parameter: InstrumentParameter) -> Float in Float(track.instrument.value(parameter)) }
            }
            let device = track.instrument.device
            let revision = revisions[events.track] ?? EventRevision(integerLiteral: generation)
            var lane = Lane(object: SpatialObjectPath(track: track) { automation[$0] },
                        track: events.track, slot: slot, events: events.events, heldNotes: events.heldNotes,
                        gainLeft: left, gainRight: right,
                        values: values, device: device,
                        builtInIndex: InstrumentDevice.builtIn.firstIndex(of: device) ?? -1,
                        sample: loadedSample(track), unit: loadedUnit(track),
                        inserts: inserts(events.track), sends: sends(track, audible), output: output,
                        clips: events.clips, eventsRevision: revision.arrangement,
                        clipRevisions: events.clips.map { revision.clips[$0.clip] ?? revision.arrangement },
                        mix: outward ? moving(track, output < 0) : nil, patchLanes: patchLanes, patchRoutes: patchRoutes)
            lane.arpeggio = track.playingArpeggio.map(ArpSettings.init)
            lane.keyed = keyed(track, lane.inserts)
            if let buffer = lane.sample, let cut = track.instrument.slices, !cut.isEmpty {
                lane.slices = SampleSlices(starts: cut.map(\.start), frameCount: buffer.frameCount,
                                           tunes: cut.map { Float($0.tune) }, reversed: cut.map(\.reverse))
                lane.slices.videoPads = VideoPadPlan.source(for: track, in: project) != nil
                lane.slices.rhythmPads = WorldKit.isExpressive(track: track, in: project)
            }
            // Whatever engine plays: switching to the wavetable mid-song finds its table there.
            if device == .synth { lane.wavetable = track.instrument.wavetable.flatMap { wavetables[$0] } }
            return lane
        }
        lanes = compiled
        keySlots = Set((compiled.flatMap(\.keyed) + audioLanes.flatMap(\.keyed)).map(\.slot)).sorted()
        automatesPatches = compiled.contains { !$0.patchLanes.isEmpty }
        modulatesPatches = compiled.contains { !$0.patchRoutes.isEmpty }
        clocksPatches = compiled.contains { $0.patchRoutes.contains { $0.routes.followsSongClock } }
        unitAutomation = project.automation.compactMap { lane -> UnitAutomation? in
            if lane.target.owner == .master, let parameter = lane.target.key.pluginParameter,
               case .insert(let insert) = parameter.unit {
                guard let unit = masterChain.first(where: { $0.insert == insert && !$0.isBypassed }),
                      let range = unit.parameterRanges[parameter.address], range.upperBound > range.lowerBound,
                      range.lowerBound.isFinite, range.upperBound.isFinite else { return nil }
                return UnitAutomation(unit: unit, address: parameter.address, range: range, lane: lane)
            }
            guard case .track(let id) = lane.target.owner, let parameter = lane.target.key.pluginParameter,
                  let track = project.track(id) else { return nil }
            let unit: (any ParameterScheduling)?
            switch parameter.unit {
            case .instrument:
                unit = track.kind == .instrument && track.instrument.device == .plugin
                    ? units[id].flatMap { $0.sampleRate == sampleRate ? $0 : nil } : nil
            case .insert(let insert):
                unit = inserts(id).first { $0.insert == insert && !$0.isBypassed }
            }
            guard let unit, let range = unit.parameterRanges[parameter.address], range.upperBound > range.lowerBound,
                  range.lowerBound.isFinite, range.upperBound.isFinite else { return nil }
            return UnitAutomation(unit: unit, address: parameter.address, range: range, lane: lane)
        }
        compensation = Self.compensate(lanes: compiled, audioLanes: audioLanes, returns: returns, master: masterChain,
                                       feeds: topology)
    }

    /// This snapshot with the keys that inserts of `earlier` heard, for `units`: the ones no chain
    /// here holds any more and the crossover still plays (`PathSwitch.possibleOld`). Each goes on
    /// hearing its track, as long as that track keeps its slot; once the crossover is over nothing
    /// plays them, and a key handed to them is heard by no one. Main thread.
    func keepingKeys(of units: Set<ObjectIdentifier>, from earlier: EngineSnapshot) -> EngineSnapshot {
        guard !units.isEmpty, !earlier.keySlots.isEmpty else { return self }
        let kept = { (heard: [KeyTap]?, chain: [any HostedProcessor]) -> [KeyTap] in
            (heard ?? []).filter { (tap: KeyTap) -> Bool in
                guard units.contains(ObjectIdentifier(tap.effect)), !chain.contains(where: { $0 === tap.effect }),
                      let source = earlier.lanes.first(where: { $0.slot == tap.slot })?.track else { return false }
                return lanes.contains { $0.slot == tap.slot && $0.track == source }
            }
        }
        var copy = self
        for (index, lane) in lanes.enumerated() {
            copy.lanes[index].keyed += kept(earlier.lanes.first { $0.track == lane.track }?.keyed, lane.inserts)
        }
        for (index, lane) in audioLanes.enumerated() {
            copy.audioLanes[index].keyed += kept(earlier.audioLanes.first { $0.track == lane.track }?.keyed, lane.inserts)
        }
        copy.keySlots = Set((copy.lanes.flatMap(\.keyed) + copy.audioLanes.flatMap(\.keyed)).map(\.slot)).sorted()
        return copy
    }

    /// This snapshot without lanes whose slot is outside `0..<capacity` and without return
    /// buses beyond `returnCapacity` (and the sends into them).
    func limited(toSlots capacity: Int, returnCapacity: Int = .max) -> EngineSnapshot {
        var copy = self
        copy.lanes.removeAll { $0.slot < 0 || $0.slot >= capacity }
        for index in copy.audioLanes.indices where copy.audioLanes[index].slot >= capacity {
            copy.audioLanes[index].slot = -1
        }
        // A key from a lane that is gone is no key: the insert hears itself.
        copy.keySlots.removeAll { $0 < 0 || $0 >= capacity }
        for index in copy.lanes.indices { copy.lanes[index].keyed.removeAll { $0.slot < 0 || $0.slot >= capacity } }
        for index in copy.audioLanes.indices { copy.audioLanes[index].keyed.removeAll { $0.slot < 0 || $0.slot >= capacity } }
        copy.returns.removeAll { $0.bus < 0 || $0.bus >= returnCapacity }
        if let previous = selectedFollower, !followerTracks.isEmpty {
            let present = Set(copy.lanes.map(\.track) + copy.audioLanes.map(\.track) + copy.returns.map(\.track))
            let next = followerTracks.first { present.contains($0.track) }?.unit
                ?? masterEffects.first { !$0.isBypassed && $0.modulationLevel != nil }
            if previous !== next {
                copy.selectedFollower = next
                copy.readsFollower = readsFollower && next != nil
                for index in copy.lanes.indices {
                    copy.lanes[index].mix?.useFollower(next)
                    for route in copy.lanes[index].patchRoutes.indices {
                        copy.lanes[index].patchRoutes[route].routes.follower = next
                    }
                    copy.lanes[index].sends.useFollower(next)
                }
                for index in copy.audioLanes.indices {
                    copy.audioLanes[index].mix?.useFollower(next)
                    copy.audioLanes[index].sends.useFollower(next)
                }
                for index in copy.returns.indices { copy.returns[index].mix?.useFollower(next) }
            }
        }
        copy.compensation = Self.compensate(lanes: copy.lanes, audioLanes: copy.audioLanes, returns: copy.returns,
                                            master: copy.masterEffects, feeds: copy.feeds)
        return copy
    }

    /// The delay compensation of these lanes: each chain's latency from its plugin instrument and
    /// its active inserts, as they report it now. Main thread, like the rest of the snapshot.
    /// `feeds` is the send topology, not the taps that sound now: the taps leave out the sends of a
    /// muted or soloed-away track and a send at silence, and counting only those would move every
    /// other track in time whenever one of them changes.
    static func compensate(lanes: [Lane], audioLanes: [AudioLane], returns: [ReturnLane],
                           master: [any HostedProcessor], feeds: [TrackID: [Int]]) -> DelayCompensation {
        let latency = { (chain: [any HostedProcessor]) -> [Int] in
            chain.filter { !$0.isBypassed }.map { (unit: any HostedProcessor) -> Int in unit.latencyFrames }
        }
        let present = Set(returns.map(\.bus))
        let fed = { (track: TrackID) -> [Int] in (feeds[track] ?? []).filter { present.contains($0) } }
        var tracks = lanes.map { (lane: Lane) -> DelayCompensation.TrackChain in
            let instrument: Int = lane.unit?.latencyFrames ?? 0
            let units: [Int] = [instrument] + latency(lane.inserts)
            return DelayCompensation.TrackChain(track: lane.track, latency: DelayCompensation.chain(units),
                                                buses: fed(lane.track), ownOutput: lane.output >= 0)
        }
        tracks += audioLanes.map { (lane: AudioLane) -> DelayCompensation.TrackChain in
            DelayCompensation.TrackChain(track: lane.track, latency: DelayCompensation.chain(latency(lane.inserts)),
                                         buses: fed(lane.track), ownOutput: lane.output >= 0)
        }
        let chains = returns.map { (lane: ReturnLane) -> DelayCompensation.ReturnChain in
            DelayCompensation.ReturnChain(track: lane.track, bus: lane.bus, latency: DelayCompensation.chain(latency(lane.inserts)),
                                          ownOutput: lane.output >= 0)
        }
        return DelayCompensation(tracks: tracks, returns: chains, master: DelayCompensation.chain(latency(master)))
    }

    /// Nil when the file is not loaded or nothing of the region falls inside the loaded file
    /// (the file on disk may be shorter than when it was measured).
    static func resolve(_ region: AudioRegion, samples: [MediaID: SampleBuffer], time: TimeConversion,
                        sampleRate: Double, project: Project? = nil,
                        warped: [RegionWarp.Key: SampleBuffer] = [:]) -> Region? {
        guard let buffer = samples[region.media], sampleRate > 0, sampleRate.isFinite else { return nil }
        if RegionWarp.isStretched(region) {
            // A warped or transposed region plays its stretch, which already runs in song time from
            // its start.
            guard let project, let key = RegionWarp.key(of: region, in: project, buffer: buffer),
                  let stretched = warped[key], stretched.frameCount > 0 else { return nil }
            let step = stretched.sampleRate / sampleRate
            let start = time.sample(at: region.start)
            let end = start + Int64((Double(stretched.frameCount) / step).rounded(.up))
            var resolved = Region(id: region.id, startSample: start, endSample: end, buffer: stretched, offset: 0,
                                  length: Double(stretched.frameCount), step: step)
            // The fades as the file has them, laid over the stretch in proportion.
            var envelope = envelope(of: region, playing: Swift.min(region.length, buffer.frameCount - region.offset))
            let scale = Double(stretched.frameCount) / Double(Swift.max(1, Swift.min(region.length, buffer.frameCount - region.offset)))
            envelope.fadeIn *= scale
            envelope.fadeOut *= scale
            resolved.envelope = envelope
            resolved.start = region.start
            resolved.startSeconds = time.seconds(at: region.start)
            resolved.endsHere()
            return resolved
        }
        let length = Swift.min(region.length, buffer.frameCount - region.offset)
        guard region.offset >= 0, length > 0 else { return nil }
        let step = buffer.sampleRate / sampleRate
        let start = time.sample(at: region.start)
        let end = start + Int64((Double(length) / step).rounded(.up))
        var resolved = Region(id: region.id, startSample: start, endSample: end, buffer: buffer,
                              offset: Double(region.offset), length: Double(length), step: step)
        resolved.envelope = envelope(of: region, playing: length)
        resolved.start = region.start
        resolved.startSeconds = time.seconds(at: region.start)
        resolved.endsHere()
        return resolved
    }

    /// Where a comp cuts each of the stretches it chose of `takes` (`RegionEnd.cut`).
    private static func cutStretches(_ regions: inout [Region], of takes: Set<UUID>) {
        var next: Int64?
        for index in regions.indices.reversed() where takes.contains(regions[index].id.rawValue) {
            let end = regions[index].last
            if end.spare > 0 || next.map({ $0 <= end.sample }) == true {
                regions[index].last.cut = end.sample
            } else if let next {
                regions[index].last.cut = next
            }
            next = regions[index].startSample
        }
    }

    /// Extend only the automatic click guards across edits which keep the same source phase
    /// and level. This runs while compiling the snapshot; each region retains its own identity
    /// for gain edits, take selection and the playback cursor.
    private static func connectContinuousRegions(_ regions: inout [Region]) {
        guard regions.count > 1 else { return }
        struct Edge: Hashable {
            let source: ObjectIdentifier
            let frame: Double
            let gain: Float
            let clock: Double
        }
        var heads: [Edge: Int] = [:]
        for (i, r) in regions.enumerated() where r.envelope.fadeIn == 0 {
            let key = Edge(source: ObjectIdentifier(r.buffer), frame: r.offset, gain: r.envelope.gain,
                           clock: (r.startSeconds * r.buffer.sampleRate).rounded())
            heads[key] = heads[key] == nil ? i : -1
        }
        var candidates: [Int: Int] = [:], predecessors: [Int: Int] = [:]
        for (i, a) in regions.enumerated() where a.envelope.fadeOut == 0 {
            let rate = a.buffer.sampleRate
            let endClock = (a.startSeconds * rate + a.length).rounded()
            var match: Int?
            // The editor rounds the *relative* file time at the cut. Independent rounding
            // of the two absolute clock times can place the matching head one bucket away.
            for shift in -1...1 {
                let key = Edge(source: ObjectIdentifier(a.buffer), frame: a.offset + a.length,
                               gain: a.envelope.gain, clock: endClock + Double(shift))
                guard let j = heads[key] else { continue }
                guard j >= 0 else { match = nil; break }
                let b = regions[j]
                // Where a comp cuts `a`, its first frame is rounded and so is the one of the split:
                // together up to a frame from the distance on the timeline.
                guard b.step == a.step, b.startSample > a.startSample,
                      Swift.abs((b.startSeconds - a.startSeconds) * rate - a.length) <= 1 + 1e-6 else { continue }
                guard match == nil else { match = nil; break }
                match = j
            }
            if let j = match {
                candidates[i] = j
                predecessors[j] = predecessors[j] == nil ? i : -1
            }
        }
        let next = candidates.filter { predecessors[$0.value] == $0.key }
        let joined = Set(next.values)
        for first in next.keys where !joined.contains(first) {
            let startFrame = regions[first].offset
            var last = first
            while let index = next[last] { last = index }
            let endFrame = regions[last].offset + regions[last].length
            let startSample = regions[first].startSample
            let endSample = startSample + Int64(((endFrame - startFrame) / regions[first].step).rounded(.up))
            var index: Int? = first
            while let i = index {
                regions[i].envelope.continuousBefore = regions[i].offset - startFrame
                regions[i].envelope.continuousAfter = endFrame - (regions[i].offset + regions[i].length)
                regions[i].envelope.continuousElapsed = regions[i].startSample - startSample
                regions[i].endSample = next[i].map { regions[$0].startSample } ?? endSample
                regions[i].chain = first
                regions[i].last = regions[last].last
                regions[i].last.sample = endSample
                index = next[i]
            }
        }
    }

    /// A region's level and fades as the buffer plays them: the fades held inside the frames that
    /// play — a file shorter on disk than when it was measured shortens them too ("in wins").
    static func envelope(of region: AudioRegion, playing length: Int) -> RegionEnvelope {
        var held = region
        held.length = length
        let (rise, fall) = held.effectiveFades
        return RegionEnvelope(gain: Float(region.linearGain), fadeIn: Double(rise), fadeOut: Double(fall),
                              fadeInShape: shape(region.fadeInCurve), fadeOutShape: shape(region.fadeOutCurve))
    }

    static func shape(_ curve: FadeCurve) -> FadeShape {
        switch curve {
        case .linear: .linear
        case .equalPower: .equalPower
        case .exponential: .exponential
        case .sCurve: .sCurve
        }
    }

    /// The inputs a lane monitors: one in both sides, or a pair. Either side past the inputs that
    /// can be monitored and the lane is not heard at all — the track still records — so a pair
    /// never sounds as half of itself; a right side equal to the left is the one input.
    static func monitored(_ left: Int?, right: Int?) -> (left: Int, right: Int) {
        let monitorable = 0..<InputMonitor.channelLimit
        guard let left, monitorable.contains(left) else { return (-1, -1) }
        guard let right, right != left else { return (left, -1) }
        return monitorable.contains(right) ? (left, right) : (-1, -1)
    }

    /// The inputs of `lanes` in the sets they are read in: the inputs of a pair join, and sets
    /// that share an input join too, so no input is read twice in a chunk.
    static func groups(_ lanes: [AudioLane]) -> [UInt32] {
        var groups: [UInt32] = []
        for lane in lanes where lane.monitor >= 0 {
            var joined: UInt32 = 1 << UInt32(lane.monitor)
            if lane.monitorRight >= 0 { joined |= 1 << UInt32(lane.monitorRight) }
            for group in groups where group & joined != 0 { joined |= group }
            groups.removeAll { $0 & joined != 0 }
            groups.append(joined)
        }
        return groups.sorted()
    }

    /// Track fader × master fader; constant-power track pan, master pan as a balance. Every source
    /// reaches its strip as a stereo pair — an instrument's bus, a stereo region's two sides, a mono
    /// region in both alike — and the pair is scaled side by side, so on a stereo source the track's
    /// pan is a balance too: it never moves the left into the right (W17).
    static func gains(track: MixerStrip, master: MixerStrip) -> (Float, Float) {
        let level = linear(track.volumeDB) * linear(master.volumeDB)
        let pan = Float(track.pan.isFinite ? Swift.min(Swift.max(track.pan, -1), 1) : 0)
        let angle = (pan + 1) * Float.pi / 4
        let balance = Float(master.pan.isFinite ? Swift.min(Swift.max(master.pan, -1), 1) : 0)
        let left = level * cosf(angle) * Swift.min(1, 1 - balance)
        let right = level * sinf(angle) * Swift.min(1, 1 + balance)
        return (left, right)
    }

    /// The fader floor is silence, not −144 dB of leakage.
    static func linear(_ db: Double) -> Float {
        guard db.isFinite, db > MixerStrip.volumeRange.lowerBound else { return 0 }
        return Float(Foundation.pow(10, Swift.min(db, MixerStrip.volumeRange.upperBound) / 20))
    }
}

/// Gives each instrument track a synth slot that stays the same while the track exists, so
/// ringing voices survive edits. Main thread only.
public struct SlotAssigner: Sendable {
    public let capacity: Int
    public private(set) var slots: [TrackID: Int] = [:]

    public init(capacity: Int) {
        self.capacity = Swift.max(0, capacity)
    }

    /// Frees the slots of tracks that are gone and assigns free slots to new tracks in track
    /// order — instrument tracks first, then audio tracks, whose slot holds only their session
    /// clip. An instrument needs its slot to sound at all, an audio track only to launch clips,
    /// so an instrument without a slot takes one from the last audio track holding one; the
    /// capacity matches the instrument limit, so every instrument a song may have plays,
    /// whatever order the tracks were made in. An audio track left without a slot still plays
    /// its regions.
    public mutating func update(for project: Project) {
        let instruments = project.tracks.filter { $0.kind == .instrument }.map(\.id)
        let audio = project.tracks.filter { $0.kind == .audio }.map(\.id)
        let alive = Set(instruments + audio)
        slots = slots.filter { alive.contains($0.key) }
        var used = Set(slots.values)
        for id in instruments where slots[id] == nil {
            if let free = (0..<capacity).first(where: { !used.contains($0) }) {
                slots[id] = free
                used.insert(free)
            } else if let donor = audio.last(where: { slots[$0] != nil }), let slot = slots[donor] {
                slots[donor] = nil
                slots[id] = slot
            } else {
                break
            }
        }
        for id in audio where slots[id] == nil {
            guard let free = (0..<capacity).first(where: { !used.contains($0) }) else { break }
            slots[id] = free
            used.insert(free)
        }
    }
}

/// The numbers of one track's compiled events: one for what the arrangement plays, one per clip.
/// A single number speaks for all of them.
public struct EventRevision: Equatable, Sendable, ExpressibleByIntegerLiteral {
    let arrangement: UInt64
    let clips: [ClipID: UInt64]

    init(arrangement: UInt64, clips: [ClipID: UInt64]) {
        self.arrangement = arrangement
        self.clips = clips
    }

    public init(integerLiteral value: UInt64) {
        self.init(arrangement: value, clips: [:])
    }
}

/// Numbers each instrument track's compiled events, raising the arrangement's or a clip's number
/// only when those notes differ from the last plan. Main thread only.
public struct EventRevisions: Sendable {
    private var last: [TrackID: PlaybackPlan.TrackEvents] = [:]
    private var numbers: [TrackID: EventRevision] = [:]
    private var counter: UInt64 = 0

    public init() {}

    public mutating func update(for plan: PlaybackPlan) -> [TrackID: EventRevision] {
        var next: [TrackID: PlaybackPlan.TrackEvents] = [:]
        for track in plan.tracks {
            next[track.track] = track
            if let was = last[track.track], was == track, numbers[track.track] != nil { continue }
            counter += 1
            let known = numbers[track.track], was = last[track.track]
            var clips: [ClipID: UInt64] = [:]
            for clip in track.clips {
                let same = was?.clips.contains { $0.clip == clip.clip && $0 == clip } ?? false
                clips[clip.clip] = same ? known?.clips[clip.clip] ?? counter : counter
            }
            let same = was?.events == track.events
            numbers[track.track] = EventRevision(arrangement: same ? known?.arrangement ?? counter : counter, clips: clips)
        }
        last = next
        numbers = numbers.filter { next[$0.key] != nil }
        return numbers
    }
}

/// Gains that move over song time. Pure and render-safe.
public protocol GainCurve: Sendable {
    /// The gains at a fractional tick.
    func gains(at position: Double) -> (Float, Float)
}

/// A recorded take must consult the absolute grid sample so its run boundaries agree at every buffer size.
protocol RecordedGainCurve: GainCurve {
    var usesRecordedTime: Bool { get }
}

private extension EngineSnapshot.MovingMix {
    mutating func useFollower(_ source: (any HostedProcessor)?) {
        volumeRoutes?.follower = source
        panRoutes?.follower = source
        master?.volumeRoutes?.follower = source
        master?.panRoutes?.follower = source
    }
}

private extension Array where Element == EngineSnapshot.SendTap {
    mutating func useFollower(_ source: (any HostedProcessor)?) {
        for index in indices {
            self[index].moving?.mix.useFollower(source)
            self[index].moving?.levelRoutes?.follower = source
        }
    }
}
