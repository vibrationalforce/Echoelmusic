import EchoelCore
import EchoelDSP
import EchoelKernels
import Foundation
import Synchronization

/// The render-thread half of the engine: plays the newest `EngineSnapshot` sample-accurately
/// into one instrument per instrument track — a built-in device's kernel (from `BuiltInKernels`,
/// the ones the plugins play) or a hosted unit — mixes them to the master pair (or a track's own
/// interface pair) and adds the metronome.
///
/// Threading — two sides, never mixed:
/// - **Main thread:** `publish`, `play`, `stop`, `seek`, `setClickEnabled`. A snapshot is
///   handed over through one atomic pointer; the main thread keeps every published snapshot
///   alive until the render thread has acknowledged a newer one, so the render thread never
///   frees memory.
/// - **Render thread:** `render` only. No locks, no allocation, no Objective-C, no I/O: every
///   buffer and synth is allocated in `init`, and every delay line of a snapshot's delay
///   compensation in `publish`, with its snapshot (`CompensationLines`). While a change of
///   waits glides (`Crossover`), a published snapshot waits until the glide is over, rounded up
///   to the next render block — so a seek sent in that time can reach the render thread before
///   the snapshot published just ahead of it.
///
/// Editing a track's notes while playing releases that track's sounding notes and re-seeks, so
/// a deleted note can never hang; a mix change keeps every note. A note that already sounded is
/// never fired twice.
public final class EngineCore: @unchecked Sendable {
    public static let maximumFrames = 4_096

    public let sampleRate: Double
    public let slotCapacity: Int
    /// Return tracks the engine has buses for: as many as a song may hold.
    public static let returnCapacity = Track.limit(for: .returnTrack)

    // Main → render.
    private let isPlayingFlag = Atomic<Bool>(false)
    private let clickFlag = Atomic<Bool>(false)
    /// The click's and count-in's gain, as the bits of a Float (`ClickLevel`).
    private let clickLevelBits = Atomic<UInt32>(ClickLevel.gain(decibels: ClickLevel.standard).bitPattern)
    private let seekRequest = Atomic<Int64>(-1)
    /// Samples to move the playhead by without a seek, for phase correction.
    private let nudgeRequest = Atomic<Int64>(0)
    /// Samples to jump by AS a seek (the sequencer's notes released, cues rebuilt), for a far-off phase.
    private let jumpRequest = Atomic<Int64>(0)
    /// The song loop as start << 32 | end, in ticks; 0 while it is off. One word, so the render
    /// thread never reads a start from one range and an end from another.
    private let loopRange = Atomic<UInt64>(0)
    /// The loop is only the song's own length: launched clips go on across its wrap (`setLoop`).
    private let clipsGoOn = Atomic<Bool>(false)
    private let pending = Atomic<UnsafeMutableRawPointer?>(nil)
    /// Whether the render thread writes each loop wrap into `loopWraps` (Loop record): on only while
    /// a take records, so the ring never fills while nothing reads it.
    private let wrapFlag = Atomic<Bool>(false)
    /// A count-in to start (`CountIn.packed`), `countInCancel` to call one off, 0 for nothing. The
    /// main thread stores, the render thread drains it with `exchange`.
    private let countInRequest = Atomic<UInt64>(0)
    private static let countInCancel = UInt64.max
    // Render → main.
    /// A count-in clicks: from before the render thread drains its request until its downbeat or
    /// its cancel. Written by the render thread only.
    private let countingIn = Atomic<Bool>(false)
    /// Samples left before the count-in's downbeat, at the end of the last chunk.
    private let countInLeftShown = Atomic<Int64>(0)
    /// Frames of the last render call that came before a count-in's downbeat inside it; 0 in a
    /// call the transport played whole or not at all. An input block that arrives with that call
    /// records from the downbeat on (`countInLead`).
    private let countInLeadWord = Atomic<Int64>(0)
    private let acknowledged = Atomic<UInt64>(0)
    private let position = Atomic<Int64>(0)
    /// Frames rendered while playing since the core was made: a clock that never jumps — not at a
    /// seek, not at the loop's wrap — so a take's frames and its passes can be counted on it.
    private let played = Atomic<Int64>(0)
    /// Render → main, while `setReportsLoopWraps(true)`: `playedFrames` at each wrap of the loop, the
    /// moment the playhead went back to the loop's start.
    private let loopWraps = SPSCRing<Int64>(capacity: 4_096, filler: 0)
    /// Render → main: every wrap of the loop since the core was made, for a status line.
    private let wraps = Atomic<Int64>(0)
    /// Where the song stood at the end of the last rendered buffer, written under a sequence
    /// counter (odd while writing) so the main thread reads the values consistently.
    private let anchorSequence = Atomic<UInt64>(0)
    private let anchorHostTime = Atomic<UInt64>(0)
    private let anchorFrames = Atomic<Int64>(0)
    private let anchorTick = Atomic<UInt64>(0)
    private let anchorSamplesPerTick = Atomic<UInt64>(0)
    private let anchorFramesOnLine = Atomic<Int64>(0)
    /// The lines the song left, newest first, written with the anchor: how many hold one, and
    /// each one's words.
    private let anchorDepartureCount = Atomic<Int>(0)
    private let anchorDepartures: [DepartureWords] = (0..<EngineCore.departureCapacity).map { _ in DepartureWords() }

    /// One line the song left, as the anchor publishes it: three words written under
    /// `anchorSequence`, like the anchor's own.
    private final class DepartureWords: Sendable {
        let tick = Atomic<UInt64>(0)
        let samplesPerTick = Atomic<UInt64>(0)
        let frames = Atomic<Int64>(0)
    }
    /// Both native and byte events use one fixed-size FIFO so a bend cannot overtake its note.
    public typealias NoteExpression = SynthNoteExpression

    private enum LiveEvent: Sendable {
        case midi(slot: Int, status: UInt8, pitch: UInt8, value: UInt8, owner: UInt64, source: UInt8)
        case resetSource(source: UInt8, disconnected: Bool)
        case expression(slot: Int, pitch: UInt8, owner: UInt64, NoteExpression)
    }
    // Keep the 1,024-event input budget. A full controller burst can be followed by
    // a keyboard's 128 key-ups, then one disconnect for each external monitor slot.
    // All share the same FIFO so a reconnect cannot overtake the old port's reset.
    private static var disconnectReserve: Int { LiveKeys.sourceCapacity - 1 }
    private static var releaseReserve: Int { 128 + disconnectReserve }
    private let live = SPSCRing<LiveEvent>(
        capacity: 1_024 + EngineCore.releaseReserve,
        filler: .midi(slot: 0, status: 0, pitch: 0, value: 0, owner: 0, source: 0))
    /// Controller → render: a live event did not fit into `live` and was lost. It may have been
    /// a key's release, so the render thread then ends everything sounding (`playLiveEvents`).
    private let liveDropped = Atomic<Bool>(false)
    private let clockFlag = Atomic<Bool>(false)
    private let clockGeneration = Atomic<UInt32>(0)
    private var renderedClockGeneration: UInt32 = 0

    /// Render → MIDI sender: clock (24 per quarter), start/continue/stop and song position,
    /// written only while `setClockOutEnabled(true)`.
    public let clockOut = MIDIClockRing()
    /// Render → MPE sender (W5b): the notes, bends and controllers ONE slot plays — sequenced or
    /// live — and its all-notes-off, timed like the clock, written only while `setNoteOut(slot:)`
    /// names a slot. Channel messages on channel 1; the sender spreads them over a zone.
    public let noteOut = MIDIClockRing()
    /// A message `noteOut` had no room for: a key's release may be among them, and its note would
    /// hang on the device. The sender ends every note once it reads this (`takeNoteOutDropped()`).
    private let noteOutDropped = Atomic<Bool>(false)
    /// Render → MTC sender (W17-TC): quarter frames while playing, a full frame at a start, a
    /// locate and a stop, written only while `setTimecodeOut` names a rate.
    public let timecodeOut = TimecodeRing()
    /// −1 off; otherwise the start offset in frames shifted left by two, over the rate's code.
    private let timecodeSetting = Atomic<Int64>(-1)
    /// Render thread: the MTC generator and whether it ran last chunk.
    private var timecode = MTCGenerator(sampleRate: 48_000)
    private var timecodeWasOn = false
    /// Render thread: the receiver still needs the current position after a full output FIFO.
    private var timecodeNeedsLocate = false
    /// The slot whose notes `noteOut` carries; −1 for none.
    private let noteOutSlot = Atomic<Int>(-1)

    /// MIDI clock ticks per quarter note.
    public static let clocksPerQuarter: Tick = 24
    /// Main → render: session launches, stops and returns to the arrangement.
    private let launchRequests = SPSCRing(capacity: 256, filler: LaunchRequest(slot: -1, action: .stop))
    /// Render → main: what each slot's clip did, for the session view.
    public let launchReports = SPSCRing(capacity: 1_024, filler: LaunchReport(slot: -1, clip: nil, state: .stopped))
    /// Ticks a launch waits for: −1 one bar of the song's signature, 0 none.
    private let launchQuantum = Atomic<Int64>(-1)

    // Render thread only.
    private var current: SnapshotBox?
    /// The box `current` replaced in this chunk, nil in every other: a launched clip fades out
    /// what it played from here, its loop read in this box's time from `playedAt`. Unretained,
    /// and the snapshot is acknowledged only at the chunk's end (`settleSnapshot`), so the main
    /// thread keeps this box alive until then and nothing here frees it.
    private var playedBox: Unmanaged<SnapshotBox>?
    /// With `playedBox`: where the playhead stood in that box's time when the chunk took the new
    /// snapshot, before a new tempo moved it. What a launched clip played is there — a stop, a
    /// seek, a jump, the loop's wrap or a nudge later in the chunk does not change it.
    private var playedAt: Int64 = 0
    /// The generation `takePendingSnapshot` took, acknowledged at the chunk's end; nil for none.
    private var unacknowledged: UInt64?
    /// Per slot, one kernel of each built-in device in `InstrumentDevice.builtIn` order, made by
    /// `BuiltInKernels` in `init`: the engine names no kernel type. A reference read from here
    /// costs a retain on the render thread, never an allocation.
    private let kernels: UnsafeMutablePointer<(any EngineInstrumentKernel)?>
    private let builtInCount: Int
    /// Per slot, its kernel that takes a sample, found once in `init`.
    private let sampleTargets: UnsafeMutablePointer<(any SampleAssigningKernel)?>
    /// Per slot, its kernel that takes a wavetable (the synth), found once in `init`.
    private let tableTargets: UnsafeMutablePointer<(any WavetableAssigningKernel)?>
    private let devices: UnsafeMutablePointer<InstrumentDevice>
    /// Per slot, its device's place in `InstrumentDevice.builtIn` (−1: a plugin or an instrument
    /// from a later build), set together with `devices`.
    private let deviceIndices: UnsafeMutablePointer<Int>
    private let owners: UnsafeMutablePointer<TrackID?>
    /// Per smoothed audio-track mix point and per return bus, the track that owns it: a point
    /// is a position in the snapshot, so a deletion hands it to the track that moves up.
    private let audioOwners: UnsafeMutablePointer<TrackID?>
    private let returnOwners: UnsafeMutablePointer<TrackID?>
    private let cursors: UnsafeMutablePointer<Int>
    private let sessions: UnsafeMutablePointer<SessionSlot>
    /// Per slot, while a snapshot is taken: its arrangement's notes changed or its track did, so
    /// its cursor is pointed at the playhead again. Every other slot keeps the cursor it has.
    private let stale: UnsafeMutablePointer<Bool>
    /// The same for the clip a slot plays in the session.
    private let staleClip: UnsafeMutablePointer<Bool>
    /// Per slot, in the chunk that takes a snapshot: its playing clip plays another loop now. A
    /// clip that follows the tempo plays a stretch, and its stretch came in (the clip waited
    /// silent), went (a new tempo waits for its own) or replaced another; or the clip stopped or
    /// started following. What it played fades out from `playedBox` while the new loop fades in
    /// where the playhead stands (`moveFadeFrames`), so the clip neither steps up from silence nor
    /// is cut. An edit of its loop points is such a change too: a clip at the file's speed keeps
    /// its file but reads another part of it, or another pass of it, where it stands. A following
    /// clip's Start, Length or native tempo is part of its stretch's key, so the clip waits for its
    /// stretch as for a new tempo.
    private let swapped: UnsafeMutablePointer<Bool>
    /// Whether any slot is `swapped`: the chunk keeps room for the fade.
    private var anySwapped = false
    /// Whether one of them plays a clip the snapshot no longer has.
    private var anyDeleted = false
    /// Per audio lane playing its regions, after a tempo change moved the playhead this chunk:
    /// where its fade-out reads, so what fades out is exactly what the old tempo was playing — or
    /// `nothingToFade` when the old tempo played nothing there. A launched clip fades out from
    /// `playedBox` instead.
    private let remapFade: UnsafeMutablePointer<Int64>
    /// A lane's outgoing stereo samples and the gain of what replaces them. Keep only values:
    /// the outgoing clip's snapshot can be released at the end of the chunk that took it.
    private struct FadeSample {
        var left: Float = 0
        var right: Float = 0
        var gain: Float = 1
    }
    private let fadeSamples: UnsafeMutablePointer<FadeSample>
    private struct LaneFade {
        var pending = 0..<0
        var launchBeforeWrap: Tick?
    }
    private let audioFades: UnsafeMutablePointer<LaneFade>
    /// Per audio lane, a region whose gain the song changed while it played (AUD-2 report): its
    /// index in the lane, or −1, and the glide from the gain it played at to the new one over
    /// `regionGainGlide` frames from `regionGainStart` — as a fader glides, so the level never
    /// steps mid-waveform. Kept as sample positions, not as a running value, so every pass of
    /// `readAudio` over the same frames (a fade-out of where the lane read before) hears the same.
    private let regionGainRegion: UnsafeMutablePointer<Int>
    private let regionGainFrom: UnsafeMutablePointer<Float>
    private let regionGainTo: UnsafeMutablePointer<Float>
    private let regionGainStart: UnsafeMutablePointer<Int64>
    /// The frames a region's gain change takes to arrive: 10 ms.
    private let regionGainGlide: Int64
    private let rampLeft: UnsafeMutablePointer<Float>
    private let rampRight: UnsafeMutablePointer<Float>
    /// Computed, not stored: a stored static is initialised lazily, once, on first read — here
    /// the render thread.
    private static var nothingToFade: Int64 { .min }
    /// `remapFade` for a lane whose sounding region read on across the tempo change
    /// (`heldRegion`): nothing moved there, so nothing fades.
    private static var readsOn: Int64 { .max }
    /// Per audio lane: the region that was sounding when the tempo changed, by its index in the
    /// lane (−1 for none), and how many samples later than its place under the current tempo it
    /// plays, so it reads on from where it was in its file instead of jumping to where the new
    /// tempo puts the playhead in it — as a region that is not stretched plays in any studio.
    /// Flow writes a new tempo twice a second, a followed clock or jam host more often; each one
    /// moved the read position by the time since the region began times the tempo's change — a
    /// second of audio skipped or repeated, ten seconds in, by a step of 10 % (click hunt,
    /// 2026-11-01). The next region starts on the grid again, and so does every region after a
    /// seek, a start or a stop.
    private let heldRegion: UnsafeMutablePointer<Int>
    private let heldShift: UnsafeMutablePointer<Int64>
    /// A tempo change moved the playhead this chunk; the audio lanes crossfade across it.
    private var remapped = false
    /// The transport started this chunk, or a seek, a jump or the loop's wrap moved the playhead
    /// while it played: where the audio lanes read before (`nothingToFade` for a start — nothing
    /// was heard), so what played fades out while the new place fades in. Without it a start or a
    /// seek inside a region stepped from silence, or from one waveform, straight into another
    /// (click hunt, 2026-11-01: a step of 87 % of the level). Nil in every other chunk.
    private var movedFrom: Int64?
    /// A snapshot put the stored values back into the kernels this chunk, over what the lanes had
    /// set; a live note must not hear them before the next automation step.
    private var patchesReset = false
    /// One stereo bus per slot, `maximumFrames` each: a track renders into its bus, its inserts
    /// process the bus, then the bus is mixed at the track's gains. Plus one bus audio tracks
    /// take in turn.
    private let busLeft: UnsafeMutablePointer<Float>
    private let busRight: UnsafeMutablePointer<Float>
    /// Per slot, what its bus held before the track's own inserts ran, for the inserts that hear
    /// that track (`EngineSnapshot.KeyTap`). Written at the start of `mixLanes` for the slots the
    /// snapshot names, read by the chains of this chunk.
    private let keyLeft: UnsafeMutablePointer<Float>
    private let keyRight: UnsafeMutablePointer<Float>
    private let audioLeft: UnsafeMutablePointer<Float>
    private let audioRight: UnsafeMutablePointer<Float>
    private let returnLeft: UnsafeMutablePointer<Float>
    private let returnRight: UnsafeMutablePointer<Float>
    /// The channels of the chunk being rendered, offset into the caller's buffers; 0/1 is the
    /// master mix, a routed track adds into its own pair.
    private let outputs: UnsafeMutablePointer<UnsafeMutablePointer<Float>>
    private var outputCount = 2
    /// The interface inputs, from the input callback; a monitoring audio lane plays one.
    public let inputs = InputMonitor()
    /// How hard each render callback works and whether the output's samples run on whole,
    /// recorded by whoever drives the render (`RenderLoad`); read on the main thread.
    public let load = RenderLoad()
    /// The inputs of the chunk being rendered, `maximumFrames` each, read once per chunk so
    /// two tracks can monitor the same input, a pair's two sides together (`inputGroups`).
    private let heard: UnsafeMutablePointer<Float>
    /// The right half of the mix when the device has one channel.
    private let monoRight: UnsafeMutablePointer<Float>
    /// One audio lane's signal for part of a chunk, before it is faded into the lane: a stereo
    /// region's left and right side by side, a mono one in both alike.
    private let segmentLeft: UnsafeMutablePointer<Float>
    private let segmentRight: UnsafeMutablePointer<Float>
    /// A change of waits while playing (SIM76-D1): its clock, its ramp (`Crossover.gain`, filled
    /// in `init`) and the one pair a switch plays its old path on — switches never nest and lanes
    /// render one at a time, so one pair is enough.
    private var crossover = Crossover()
    private let crossoverCurve: UnsafeMutablePointer<Float>
    private let switchLeft: UnsafeMutablePointer<Float>
    private let switchRight: UnsafeMutablePointer<Float>
    /// The click of the chunk being rendered. It joins the master pair after the master inserts
    /// and the master meter: it is for the musician, not the mix, so a master compressor does
    /// not duck on every beat and the meter reads what an export would (audit 2026-10-23).
    private let clickLeft: UnsafeMutablePointer<Float>
    private let clickRight: UnsafeMutablePointer<Float>
    private var metronome: Metronome
    /// The count-in's own click: it sounds whether or not the song's click is on.
    private var countClick: Metronome
    /// Render thread: the running count-in, the samples it has clicked and those left before its
    /// downbeat; and, within one render call, the frames before a downbeat reached in it.
    private var countIn: CountIn?
    private var countInDone: Int64 = 0
    private var countInLeft: Int64 = 0
    private var countInLead: Int64 = 0
    /// The live output's guard (AUD, 2026-11-01): a brick-wall limiter on every output pair, the
    /// last thing before the device, so no sample reaches the converter above `outputCeilingDB`.
    /// A dense song on the starter's own presets peaked at +2.6 dBFS — 95 samples in eight seconds
    /// the converter cut flat, heard as crackle. The earlier app always ended in a brick-wall
    /// limiter and a −1 dB trim; this is its limiter (`Limiter`, zero latency) at that ceiling.
    /// Below the ceiling it passes every sample unchanged. Off until the app's live engine asks
    /// (`setOutputGuard`): an export or a bake plays the mix as it is, measured and warned about,
    /// never limited behind the musician's back. The meters read before it, so an over still shows.
    private let guardFlag = Atomic<Bool>(false)
    private let guards: [Limiter]
    /// The guard's ceiling: the earlier app's −1 dB trim after its limiter.
    public static let outputCeilingDB = -1.0
    /// Headphone Spatial monitoring (Recovery 5): every instrument and audio track that plays into
    /// the master pair is heard as a sound object around the listener (`HeadphoneSpatializer`), at
    /// its authored ADM position (including automation), or the pan's position on the horizon
    /// when no object was authored. The app or an explicit headphone export enables the monitor.
    /// Return tracks and tracks on their own output pair stay stereo; the sends carry the dry
    /// signal as always.
    private let spatialFlag = Atomic<Bool>(false)
    /// Render thread: the switch as this chunk reads it.
    private var spatialOn = false
    /// One spatializer per mix point that sends (instrument slots, then smoothed audio tracks),
    /// made in `init`.
    private let spatializers: [HeadphoneSpatializer]
    /// Per such point, how far it is heard spatialized, 0 … 1: switching moves it over
    /// `spatialFadeFrames`, sample by sample, so neither turning it on nor off clicks.
    private let spatialMix: UnsafeMutablePointer<Float>
    private let spatialFadeFrames: Float
    /// One point's two ears, before they join the mix.
    private let spatialLeft: UnsafeMutablePointer<Float>
    private let spatialRight: UnsafeMutablePointer<Float>
    /// Until the first chunk, the switch takes effect at once — a render that starts with it on
    /// does not fade in from the stereo mix, so a live start and an export are the same.
    private var hasRendered = false
    private var playhead: Int64 = 0
    /// Render thread: the transport the last chunk that read the main thread's wish found asked.
    private var askedBefore = false
    /// Render thread: frames rendered while playing (`playedFrames`).
    private var playedCount: Int64 = 0
    /// Render thread: the last chunk ended at the loop boundary. Resolve the start
    /// on the next chunk, after a tempo update or a switch out of loop mode.
    private var wrapPending = false
    /// How far this chunk's nudge moved the playhead; audio crossfades across it.
    private var nudgedBy: Int64 = 0
    private var wasPlaying = false
    private var nextBeat: Tick = 0
    /// Render-owned. A Start or locate did not fit; rejoin at an exact sixteenth when space returns.
    private var clockNeedsResume = false
    private var nextClock: Tick = 0
    /// Ticks at the start and end of the chunk being mixed; automated gains ramp between them.
    private var mixFrom: Double = 0
    private var mixTo: Double = 0
    /// The song sample the chunk being mixed starts at: moving gains are evaluated on the grid of
    /// `gainSegment` frames counted from the song's first sample, not from the chunk's, so a
    /// buffer of any size follows a curve through the same points as an export.
    private var mixSample: Int64 = 0
    /// The song loop the chunk being mixed plays inside, in samples; nil without one. The gain
    /// grid stops at its ends, so no line inside the loop aims at a place it never plays.
    private var mixLoop: (start: Int64, end: Int64)?
    /// Stopped: the song position the mix's curves stay at — where it was heard when it stopped,
    /// although Stop sends the playhead home — so release and effect tails ring out at the gains
    /// they were playing at, not at bar 1's (audit 2026-10-23). A seek while stopped and Play
    /// let the curves follow the playhead again.
    private var stoppedAt: Double? {
        didSet { liveSinceStop.update(repeating: false, count: slotCapacity) }
    }
    /// Per slot: a key was played on it since the song stopped. That lane is new sound, heard at
    /// the playhead's gains; every other lane and every return keeps ringing out where the song
    /// stopped (second night review, 2026-10-23). So the key's sends reach a return at the
    /// playhead's send level, but the return itself stays at the level where the song stopped: it
    /// carries the song's tails too, and one gain cannot serve both, so the tails win until a seek
    /// or Play (third night review — a return automated to silence at the end plays the key dry).
    private let liveSinceStop: UnsafeMutablePointer<Bool>
    /// The gains each mix point ended the last chunk on (NaN: none yet), so every change —
    /// a hand on a fader, a MIDI knob, an automation jump after a seek — ramps over one chunk
    /// instead of stepping. Points: instrument slots, then audio tracks, then return buses.
    private let gainMemory: UnsafeMutablePointer<Float>
    /// The same for each send, per mix point and return bus.
    private let sendMemory: UnsafeMutablePointer<Float>
    /// Audio tracks whose gains are smoothed; more than this play with fixed steps.
    static let smoothedAudioTracks = Track.limit(for: .audio)
    private var mixPoints: Int { slotCapacity + Self.smoothedAudioTracks + Self.returnCapacity }
    private var sendingPoints: Int { slotCapacity + Self.smoothedAudioTracks }

    /// Peak meters: one per mix point (instrument slot, audio track, return), then the master.
    public let meters: MeterBank
    /// The master's reading in `meters`.
    public var masterMeter: Int { mixPoints }
    /// What a reading falls by over the chunk being rendered.
    private var meterFall: Float = 1

    /// Main thread: which reading in `meters` shows each track of `snapshot`. An audio track
    /// past the ones the mix smooths has none.
    public func meterIndices(for snapshot: EngineSnapshot) -> [TrackID: Int] {
        var indices: [TrackID: Int] = [:]
        for lane in snapshot.lanes { indices[lane.track] = lane.slot }
        for (index, lane) in snapshot.audioLanes.enumerated() where index < Self.smoothedAudioTracks {
            indices[lane.track] = slotCapacity + index
        }
        for lane in snapshot.returns { indices[lane.track] = slotCapacity + Self.smoothedAudioTracks + lane.bus }
        return indices
    }
    /// Main thread: whether the mix sounds now, by the master and by the tracks' own `readings`
    /// (`meterIndices`), because a track on outputs of its own plays past the master. Only while
    /// something renders: the readings stand still otherwise. The click and what the browser
    /// plays come after the meters.
    public func soundsNow(_ readings: some Sequence<Int>) -> Bool {
        meters.sounds(CollectionOfOne(masterMeter)) || meters.sounds(readings)
    }
    /// The next sample at which automated synth parameters are set again.
    private var automationNext: Int64 = 0
    /// The tick unit automation was last sent for; false until the first send after a seek or
    /// a new snapshot.
    private var unitAutomationTick: Double = 0
    private var unitAutomationPrimed = false
    /// Frames between two settings of an automated synth parameter: 0.67 ms at 48 kHz. The
    /// synth glides between them, so the sweep is continuous.
    static let automationStep: Int64 = 32
    /// Host time of the current render call, and where the current chunk starts in it.
    private var callHostTime: UInt64 = 0
    private var chunkStart = 0
    /// The frame of the current call at which the transport started or jumped (a seek, a relock,
    /// the loop's wrap), or −1. `publishAnchor` counts the frames on the new line from it.
    private var lineStartFrame = -1
    /// Frames played on the current line by the end of the last call; `longAgo` and more when
    /// nothing started or jumped since the engine began.
    private var framesOnLine: Int64 = EngineCore.longAgo
    /// The lines the song left since it last started, newest first (render thread only): where it
    /// jumped away from each, the samples per tick there and the frames it played on it. Made
    /// once, `departureCapacity` long; past that the oldest falls off. Empty after a start.
    private let departures: UnsafeMutablePointer<TimelineAnchor.Departure>
    private var departureCount = 0
    /// Lines a reader can trace back through the output latency. A loop shorter than an eighth of
    /// it (30 ms at the 250 ms of Bluetooth headphones) wraps more often than that; the sound
    /// before the oldest line kept then reads as that line's first frame.
    public static let departureCapacity = 8
    /// Frames on a line past which no reader looks back: about 265 days at 48 kHz.
    static let longAgo: Int64 = 1 << 40
    /// The slot the note out played last chunk (render thread), or −1.
    private var noteOutHeard = -1
    // A held voice or pedal may still need a sweep when the last route disappears.
    private var noteOutNeedsRelease = false

    /// Per slot, the keys played live into a track that arpeggiates and its phrase (EDIT-2).
    private let arps: LiveArpeggiators
    /// Per slot, the pitches a live key holds and the ones the sequencer still owes a note-off:
    /// a move while the song plays on ends only the sequencer's notes where a key is held.
    private let soundingNotes: SoundingNotes
    /// While stopped, the arpeggiator's own clock: ticks at the song's tempo where the playhead
    /// stands, at the start of the chunk being rendered.
    private var freeTick: Double = 0

    // Main thread only.
    private var published: [SnapshotBox] = []
    private var midiTimes: LoopRecording.TempoHistory?
    private let midiGeneration = Atomic<UInt64>(0)
    private let incomingGeneration = Atomic<UInt64>(0)
    private let beforeRemap = Atomic<Int64>(0)

    /// The media browser's listening (`PreviewPlayer`), added into its pair after the click and
    /// BEFORE the output's guard, so a loud file over a loud song never passes the ceiling
    /// (2026-11-19: it was added after the guard, in the app's render block). Nil in an export.
    private let preview: PreviewPlayer?

    /// The click's own sound, if the musician chose one (`ClickSound`); the count-in plays it too.
    public let clickSound = ClickSound()

    public init(sampleRate: Double, slotCapacity: Int = Track.limit(for: .instrument), preview: PreviewPlayer? = nil) {
        let rate = sampleRate > 0 && sampleRate.isFinite ? sampleRate : 48_000
        self.sampleRate = rate
        self.preview = preview
        timecode = MTCGenerator(sampleRate: rate)
        self.slotCapacity = Swift.max(1, slotCapacity)
        meters = MeterBank(count: self.slotCapacity + Self.smoothedAudioTracks + Self.returnCapacity + 1)
        let builtIn = InstrumentDevice.builtIn
        builtInCount = builtIn.count
        kernels = .allocate(capacity: self.slotCapacity * builtIn.count)
        sampleTargets = .allocate(capacity: self.slotCapacity)
        tableTargets = .allocate(capacity: self.slotCapacity)
        for slot in 0..<self.slotCapacity {
            var target: (any SampleAssigningKernel)?
            var table: (any WavetableAssigningKernel)?
            for (index, device) in builtIn.enumerated() {
                let made = BuiltInKernels.kernel(for: device, sampleRate: rate, maximumFrames: Self.maximumFrames)
                if target == nil, let taking = made as? any SampleAssigningKernel { target = taking }
                if table == nil, let taking = made as? any WavetableAssigningKernel { table = taking }
                (kernels + slot * builtIn.count + index).initialize(to: made)
            }
            (sampleTargets + slot).initialize(to: target)
            (tableTargets + slot).initialize(to: table)
        }
        devices = .allocate(capacity: self.slotCapacity)
        devices.initialize(repeating: .synth, count: self.slotCapacity)
        deviceIndices = .allocate(capacity: self.slotCapacity)
        deviceIndices.initialize(repeating: builtIn.firstIndex(of: .synth) ?? -1, count: self.slotCapacity)
        owners = .allocate(capacity: self.slotCapacity)
        owners.initialize(repeating: nil, count: self.slotCapacity)
        audioOwners = .allocate(capacity: Self.smoothedAudioTracks)
        audioOwners.initialize(repeating: nil, count: Self.smoothedAudioTracks)
        returnOwners = .allocate(capacity: Self.returnCapacity)
        returnOwners.initialize(repeating: nil, count: Self.returnCapacity)
        cursors = .allocate(capacity: self.slotCapacity)
        cursors.initialize(repeating: 0, count: self.slotCapacity)
        sessions = .allocate(capacity: self.slotCapacity)
        sessions.initialize(repeating: SessionSlot(), count: self.slotCapacity)
        let points = self.slotCapacity + Self.smoothedAudioTracks + Self.returnCapacity
        gainMemory = .allocate(capacity: points * 2)
        gainMemory.initialize(repeating: .nan, count: points * 2)
        let sending = (self.slotCapacity + Self.smoothedAudioTracks) * Self.returnCapacity
        sendMemory = .allocate(capacity: sending * 2)
        sendMemory.initialize(repeating: .nan, count: sending * 2)
        stale = .allocate(capacity: self.slotCapacity)
        stale.initialize(repeating: true, count: self.slotCapacity)
        staleClip = .allocate(capacity: self.slotCapacity)
        staleClip.initialize(repeating: true, count: self.slotCapacity)
        swapped = .allocate(capacity: self.slotCapacity)
        swapped.initialize(repeating: false, count: self.slotCapacity)
        liveSinceStop = .allocate(capacity: self.slotCapacity)
        liveSinceStop.initialize(repeating: false, count: self.slotCapacity)
        remapFade = .allocate(capacity: Self.smoothedAudioTracks)
        remapFade.initialize(repeating: 0, count: Self.smoothedAudioTracks)
        // One spare row for a lane beyond the song limit. It never carries between chunks.
        let fadeRows = Self.smoothedAudioTracks + 1
        let capacity = fadeRows * Int(Self.moveFadeFrames)
        fadeSamples = .allocate(capacity: capacity)
        fadeSamples.initialize(repeating: FadeSample(), count: capacity)
        audioFades = .allocate(capacity: fadeRows)
        audioFades.initialize(repeating: LaneFade(), count: fadeRows)
        heldRegion = .allocate(capacity: Self.smoothedAudioTracks)
        heldRegion.initialize(repeating: -1, count: Self.smoothedAudioTracks)
        heldShift = .allocate(capacity: Self.smoothedAudioTracks)
        heldShift.initialize(repeating: 0, count: Self.smoothedAudioTracks)
        regionGainRegion = .allocate(capacity: Self.smoothedAudioTracks)
        regionGainRegion.initialize(repeating: -1, count: Self.smoothedAudioTracks)
        regionGainFrom = .allocate(capacity: Self.smoothedAudioTracks)
        regionGainFrom.initialize(repeating: 1, count: Self.smoothedAudioTracks)
        regionGainTo = .allocate(capacity: Self.smoothedAudioTracks)
        regionGainTo.initialize(repeating: 1, count: Self.smoothedAudioTracks)
        regionGainStart = .allocate(capacity: Self.smoothedAudioTracks)
        regionGainStart.initialize(repeating: 0, count: Self.smoothedAudioTracks)
        regionGainGlide = Swift.max(1, Int64((self.sampleRate * 0.01).rounded()))
        rampLeft = .allocate(capacity: Self.maximumFrames)
        rampLeft.initialize(repeating: 0, count: Self.maximumFrames)
        rampRight = .allocate(capacity: Self.maximumFrames)
        rampRight.initialize(repeating: 0, count: Self.maximumFrames)
        busLeft = .allocate(capacity: self.slotCapacity * Self.maximumFrames)
        busLeft.initialize(repeating: 0, count: self.slotCapacity * Self.maximumFrames)
        busRight = .allocate(capacity: self.slotCapacity * Self.maximumFrames)
        busRight.initialize(repeating: 0, count: self.slotCapacity * Self.maximumFrames)
        keyLeft = .allocate(capacity: self.slotCapacity * Self.maximumFrames)
        keyLeft.initialize(repeating: 0, count: self.slotCapacity * Self.maximumFrames)
        keyRight = .allocate(capacity: self.slotCapacity * Self.maximumFrames)
        keyRight.initialize(repeating: 0, count: self.slotCapacity * Self.maximumFrames)
        audioLeft = .allocate(capacity: Self.maximumFrames)
        audioLeft.initialize(repeating: 0, count: Self.maximumFrames)
        audioRight = .allocate(capacity: Self.maximumFrames)
        audioRight.initialize(repeating: 0, count: Self.maximumFrames)
        returnLeft = .allocate(capacity: Self.returnCapacity * Self.maximumFrames)
        returnLeft.initialize(repeating: 0, count: Self.returnCapacity * Self.maximumFrames)
        returnRight = .allocate(capacity: Self.returnCapacity * Self.maximumFrames)
        returnRight.initialize(repeating: 0, count: Self.returnCapacity * Self.maximumFrames)
        monoRight = .allocate(capacity: Self.maximumFrames)
        heard = .allocate(capacity: InputMonitor.channelLimit * Self.maximumFrames)
        heard.initialize(repeating: 0, count: InputMonitor.channelLimit * Self.maximumFrames)
        segmentLeft = .allocate(capacity: Self.maximumFrames)
        segmentLeft.initialize(repeating: 0, count: Self.maximumFrames)
        segmentRight = .allocate(capacity: Self.maximumFrames)
        segmentRight.initialize(repeating: 0, count: Self.maximumFrames)
        crossoverCurve = .allocate(capacity: Crossover.rampFrames)
        for step in 0..<Crossover.rampFrames { (crossoverCurve + step).initialize(to: Crossover.gain(step)) }
        switchLeft = .allocate(capacity: Self.maximumFrames)
        switchLeft.initialize(repeating: 0, count: Self.maximumFrames)
        switchRight = .allocate(capacity: Self.maximumFrames)
        switchRight.initialize(repeating: 0, count: Self.maximumFrames)
        clickLeft = .allocate(capacity: Self.maximumFrames)
        clickLeft.initialize(repeating: 0, count: Self.maximumFrames)
        clickRight = .allocate(capacity: Self.maximumFrames)
        clickRight.initialize(repeating: 0, count: Self.maximumFrames)
        monoRight.initialize(repeating: 0, count: Self.maximumFrames)
        outputs = .allocate(capacity: Track.outputChannelLimit)
        outputs.initialize(repeating: monoRight, count: Track.outputChannelLimit)
        metronome = Metronome(sampleRate: Float(rate))
        countClick = Metronome(sampleRate: Float(rate))
        arps = LiveArpeggiators(slots: self.slotCapacity)
        soundingNotes = SoundingNotes(slots: self.slotCapacity)
        let ceiling = Limiter.Settings(gain: 0, ceiling: Self.outputCeilingDB, release: 0.06)
        guards = (0..<Swift.max(1, Track.outputChannelLimit / 2)).map { _ in Limiter(sampleRate: rate, settings: ceiling) }
        let spatialPoints = self.slotCapacity + Self.smoothedAudioTracks
        spatializers = (0..<spatialPoints).map { _ in HeadphoneSpatializer(sampleRate: rate) }
        spatialMix = .allocate(capacity: spatialPoints)
        spatialMix.initialize(repeating: 0, count: spatialPoints)
        spatialFadeFrames = Float(Swift.max(1, (rate * 0.01).rounded()))
        spatialLeft = .allocate(capacity: Self.maximumFrames)
        spatialLeft.initialize(repeating: 0, count: Self.maximumFrames)
        spatialRight = .allocate(capacity: Self.maximumFrames)
        spatialRight.initialize(repeating: 0, count: Self.maximumFrames)
        let left = UnsafeMutablePointer<TimelineAnchor.Departure>.allocate(capacity: Self.departureCapacity)
        left.initialize(repeating: TimelineAnchor.Departure(tick: 0, samplesPerTick: 1, frames: 0),
                        count: Self.departureCapacity)
        departures = left
    }

    deinit {
        departures.deinitialize(count: Self.departureCapacity)
        departures.deallocate()
        kernels.deinitialize(count: slotCapacity * builtInCount)
        kernels.deallocate()
        sampleTargets.deinitialize(count: slotCapacity)
        sampleTargets.deallocate()
        tableTargets.deinitialize(count: slotCapacity)
        tableTargets.deallocate()
        devices.deallocate()
        deviceIndices.deallocate()
        owners.deinitialize(count: slotCapacity)
        owners.deallocate()
        audioOwners.deinitialize(count: Self.smoothedAudioTracks)
        audioOwners.deallocate()
        returnOwners.deinitialize(count: Self.returnCapacity)
        returnOwners.deallocate()
        cursors.deallocate()
        sessions.deinitialize(count: slotCapacity)
        sessions.deallocate()
        stale.deallocate()
        staleClip.deallocate()
        swapped.deallocate()
        liveSinceStop.deallocate()
        remapFade.deallocate()
        fadeSamples.deallocate()
        audioFades.deallocate()
        heldRegion.deallocate()
        heldShift.deallocate()
        regionGainRegion.deallocate()
        regionGainFrom.deallocate()
        regionGainTo.deallocate()
        regionGainStart.deallocate()
        rampLeft.deallocate()
        rampRight.deallocate()
        gainMemory.deallocate()
        sendMemory.deallocate()
        busLeft.deallocate()
        busRight.deallocate()
        keyLeft.deallocate()
        keyRight.deallocate()
        audioLeft.deallocate()
        heard.deallocate()
        audioRight.deallocate()
        returnLeft.deallocate()
        returnRight.deallocate()
        monoRight.deallocate()
        segmentLeft.deallocate()
        segmentRight.deallocate()
        crossoverCurve.deallocate()
        switchLeft.deallocate()
        switchRight.deallocate()
        clickLeft.deallocate()
        clickRight.deallocate()
        outputs.deallocate()
        spatialMix.deallocate()
        spatialLeft.deallocate()
        spatialRight.deallocate()
    }

    // MARK: - Main thread

    public func publish(_ snapshot: EngineSnapshot) {
        inputs.want(snapshot.audioLanes.flatMap { [$0.monitor, $0.monitorRight] }.filter { $0 >= 0 })
        // A lane outside the preallocated slots would index past them on the render thread.
        let limited = snapshot.limited(toSlots: slotCapacity, returnCapacity: Self.returnCapacity)
        // A box the render thread never took is withdrawn first: it never can now, and without
        // this every publish while the output is stopped would keep another snapshot and its
        // buffers. Withdrawn before the new lines are made, so they are made against the box the
        // render thread plays (or is taking up right now), never against one it skips — lines
        // made against a skipped box cannot take over what the playing ones hold, and a track
        // that waits would fall silent for its whole new wait.
        if let unseen = pending.exchange(nil, ordering: .acquiringAndReleasing) {
            let skipped = Unmanaged<SnapshotBox>.fromOpaque(unseen).takeUnretainedValue()
            published.removeAll { $0 === skipped }
        }
        // The delay lines of its compensation plan, made here and freed here with the box: the
        // render thread never sizes, allocates or frees one. A line the box the render thread
        // plays has at the same place and delay is handed on, so it plays on through the swap.
        // With the snapshot before, so a wait that changes while the song plays crosses over.
        let last = published.last
        let lines = CompensationLines(limited, reusing: last?.lines, after: last?.snapshot)
        // An insert that leaves or is replaced goes on hearing its key while it crosses over.
        let leaving = Set(lines.switches.flatMap(\.possibleOld))
        let box = SnapshotBox(last.map { limited.keepingKeys(of: leaving, from: $0.snapshot) } ?? limited, lines: lines)
        published.append(box)
        midiTimes?.record(box.snapshot)
        pending.store(Unmanaged.passUnretained(box).toOpaque(), ordering: .releasing)
        // A box older than the one the render thread acknowledged can no longer be reached:
        // the render thread only ever takes the newest pending one.
        let ack = acknowledged.load(ordering: .acquiring)
        published.removeAll { $0.snapshot.generation < ack }
    }

    /// Main thread. Include snapshots still playing or pending when Record was pressed.
    public func beginMIDITiming() {
        var history = LoopRecording.TempoHistory()
        for box in published { history.record(box.snapshot) }
        midiTimes = history
    }

    public func endMIDITiming() -> LoopRecording.TempoHistory? {
        defer { midiTimes = nil }
        return midiTimes
    }

    /// MIDI and main threads. During a snapshot swap the pre-remap sample still belongs to
    /// the outgoing generation. Never read a snapshot reference or wait for the renderer.
    public var midiMoment: LoopRecording.Moment {
        for _ in 0..<3 {
            let generation = midiGeneration.load(ordering: .acquiring)
            let sample = position.load(ordering: .acquiring)
            let frames = playedFrames
            let changing = incomingGeneration.load(ordering: .acquiring) != generation
            let stamped = changing ? beforeRemap.load(ordering: .acquiring) : sample
            if midiGeneration.load(ordering: .acquiring) == generation {
                return .init(sample: stamped, played: frames, generation: generation)
            }
        }
        return .init(sample: positionSample, played: playedFrames, generation: midiGeneration.load(ordering: .acquiring))
    }

    public func play() { isPlayingFlag.store(true, ordering: .releasing) }

    /// Main thread: clicks `countIn` from the next chunk and starts the transport on the sample
    /// after its last beat — the downbeat, where the playhead stands now. Then `play()`: the
    /// transport is held until the downbeat, whatever the buffer size. Ignored while playing.
    public func startCountIn(_ countIn: CountIn) {
        countInRequest.store(countIn.packed, ordering: .releasing)
        isPlayingFlag.store(true, ordering: .releasing)
    }

    /// Main thread: a count-in still clicking stops, and the transport with it, where it stands:
    /// nothing played, nothing recorded. Harmless without one.
    public func cancelCountIn() {
        isPlayingFlag.store(false, ordering: .releasing)
        countInRequest.store(Self.countInCancel, ordering: .releasing)
    }

    /// Whether a count-in was asked for and neither its downbeat nor a cancel has come yet. Any
    /// thread: the input recorder records nothing while it holds.
    public var countsIn: Bool {
        // The request first: the render thread marks the count-in before it drains the request.
        let word = countInRequest.load(ordering: .acquiring)
        guard word != Self.countInCancel else { return false }
        return word != 0 || countingIn.load(ordering: .acquiring)
    }

    /// Samples left before the running count-in's downbeat; 0 without one. For a leaf view.
    public var countInSamplesLeft: Int64 { countInLeftShown.load(ordering: .relaxed) }

    /// Frames at the start of the last render call that came before a count-in's downbeat: the
    /// input block of that call holds them before the take's first sample. 0 otherwise. Any thread.
    public var countInLeadFrames: Int64 { countInLeadWord.load(ordering: .acquiring) }

    /// Whether the transport has been asked to play (`play`) and not since to stop. Any thread.
    public var transportPlays: Bool { isPlayingFlag.load(ordering: .acquiring) }

    /// Arming precedes Play. Neither single nor paired input may write a block
    /// against a stationary playhead, including before the count-in is requested.
    public var acceptsRecordedInput: Bool { transportPlays && !countsIn }

    /// Stops where it is, as an external clock's Stop asks.
    public func pause() { isPlayingFlag.store(false, ordering: .releasing) }

    /// Stops and returns to the start.
    public func stop() {
        isPlayingFlag.store(false, ordering: .releasing)
        seekRequest.store(0, ordering: .releasing)
    }

    /// Main thread: moves the playhead by a few samples at the next block — no notes released,
    /// nothing re-cued, so it is inaudible. Events the move skips over play at once; events it
    /// moves back over do not play twice. For keeping in phase with an external clock.
    public func nudge(bySamples samples: Int64) {
        nudgeRequest.add(samples, ordering: .relaxed)
    }

    /// Main thread: moves the playhead by `samples` at the next block as a seek does — the
    /// sequencer's notes released (a key held live sounds on while the song plays), cues rebuilt.
    /// Relative, so it cannot land a buffer off.
    public func jump(bySamples samples: Int64) {
        jumpRequest.add(samples, ordering: .relaxed)
    }

    /// The musical position at a known host time, in the render thread's own time base.
    public struct TimelineAnchor: Equatable, Sendable {
        /// When the first frame of the last buffer plays (the render call's host time).
        public let hostTime: UInt64
        /// Frames in that buffer.
        public let frames: Int64
        /// The position in fractional ticks after that buffer.
        public let tick: Double
        public let samplesPerTick: Double
        /// Frames the song has played on its current line by the end of that buffer: since the
        /// transport started, or since it last jumped (a seek, a relock, the loop's wrap).
        public let framesOnLine: Int64
        /// The lines the song left before that one, newest first: where it jumped away from each
        /// (a seek, a relock, the loop's wrap). Empty when the line began at a start, with nothing
        /// played before it. At most `EngineCore.departureCapacity`.
        public let departures: [Departure]
        /// The line the song left last, or nil.
        public var departure: Departure? { departures.first }

        /// A place the song jumped away from, in fractional ticks, the samples per tick there, and
        /// the frames it had played on the line it left (`EngineCore.longAgo` and more: since long
        /// before any reader looks).
        public struct Departure: Equatable, Sendable {
            public let tick: Double
            public let samplesPerTick: Double
            public let frames: Int64
        }

        /// The position `samples` frames after the end of that buffer (negative: before it) on the
        /// line the song plays now, straight on from `tick`, and the samples per tick there. What a
        /// clock is kept in phase with.
        public func onLine(samplesAfterBuffer samples: Double) -> (tick: Double, samplesPerTick: Double) {
            (tick + samples / samplesPerTick, samplesPerTick)
        }

        /// What sounded `samples` frames after the end of that buffer: what a picture or a light
        /// shows. On the line, except before the line began: there it is the line the song left,
        /// back from where it jumped (the end of the pass before a loop's wrap, the place a seek
        /// left), and before that line began the one before it, for every jump kept. Before a start
        /// it is the start itself, since nothing played before it; before the oldest line kept, that
        /// line's first frame.
        public func sounding(samplesAfterBuffer samples: Double) -> (tick: Double, samplesPerTick: Double) {
            var lineBegan = -Double(framesOnLine)
            guard samples < lineBegan else { return onLine(samplesAfterBuffer: samples) }
            guard var oldest = departures.first else { return onLine(samplesAfterBuffer: lineBegan) }
            for departure in departures {
                oldest = departure
                // That line ran for its frames up to where the later one began, at the samples per
                // tick it left with: a tempo change inside it makes this approximate, enough for lights.
                let began = lineBegan - Double(departure.frames)
                if samples >= began {
                    return (departure.tick + (samples - lineBegan) / departure.samplesPerTick, departure.samplesPerTick)
                }
                lineBegan = began
            }
            return (oldest.tick - Double(oldest.frames) / oldest.samplesPerTick, oldest.samplesPerTick)
        }
    }

    /// Main thread: where the song stood after the last buffer, or nil while stopped or when the
    /// device gives no host time. Converted by the snapshot that was rendered, never by a newer
    /// project the render thread has not taken yet.
    public func timelineAnchor() -> TimelineAnchor? {
        for _ in 0..<4 {
            let before = anchorSequence.load(ordering: .acquiring)
            guard before & 1 == 0 else { continue }
            let count = Swift.min(Swift.max(anchorDepartureCount.load(ordering: .acquiring), 0), Self.departureCapacity)
            var left: [TimelineAnchor.Departure] = []
            left.reserveCapacity(count)
            for words in anchorDepartures.prefix(count) {
                let tick = Double(bitPattern: words.tick.load(ordering: .acquiring))
                let rate = Double(bitPattern: words.samplesPerTick.load(ordering: .acquiring))
                let frames = words.frames.load(ordering: .acquiring)
                guard tick.isFinite, rate.isFinite, rate > 0, frames >= 0 else { break }
                left.append(TimelineAnchor.Departure(tick: tick, samplesPerTick: rate, frames: frames))
            }
            let anchor = TimelineAnchor(hostTime: anchorHostTime.load(ordering: .acquiring),
                                        frames: anchorFrames.load(ordering: .acquiring),
                                        tick: Double(bitPattern: anchorTick.load(ordering: .acquiring)),
                                        samplesPerTick: Double(bitPattern: anchorSamplesPerTick.load(ordering: .acquiring)),
                                        framesOnLine: anchorFramesOnLine.load(ordering: .acquiring),
                                        departures: left)
            guard anchorSequence.load(ordering: .acquiring) == before else { continue }
            guard anchor.hostTime != 0, anchor.samplesPerTick > 0, anchor.tick.isFinite else { return nil }
            return anchor
        }
        return nil
    }

    /// A tick from a song position that may not be a number. `Tick(_:)` traps on NaN, on infinity
    /// and past Int64's range, and a trap on the render thread ends the app (render audit
    /// 2026-11-25, B30): such a position reads as the song's start, every other one as before.
    static func songTick(_ position: Double) -> Tick {
        guard position.isFinite, position.magnitude < 9.0e18 else { return 0 }
        return Tick(position)
    }

    /// Render thread: the transport starts, or jumps away from `sample`, at this chunk's first
    /// frame. The anchor then tells readers where the new line began and where the old one left.
    private func beginLine(leaving sample: Int64?) {
        // The frames played on the line left, up to this chunk: since an earlier line of this call
        // began, or since the last call's end and all of this call before the chunk.
        let played = lineStartFrame >= 0 ? Int64(chunkStart - lineStartFrame)
                                         : Swift.min(framesOnLine, Self.longAgo) + Int64(chunkStart)
        lineStartFrame = chunkStart
        guard let sample, let time = current?.snapshot.time else {
            departureCount = 0
            return
        }
        let tick = time.position(atSample: sample)
        let kept = Swift.min(departureCount, Self.departureCapacity - 1)
        var index = kept
        while index > 0 {
            departures[index] = departures[index - 1]
            index -= 1
        }
        departures[0] = TimelineAnchor.Departure(tick: tick,
                                                 samplesPerTick: time.samplesPerTick(at: Self.songTick(Swift.max(0, tick))),
                                                 frames: Swift.max(0, played))
        departureCount = kept + 1
    }

    /// Render thread, after a whole buffer.
    private func publishAnchor(frames: Int) {
        if lineStartFrame >= 0 {
            framesOnLine = Int64(Swift.max(0, frames - lineStartFrame))
        } else if framesOnLine < Self.longAgo {
            framesOnLine += Int64(frames)
        }
        anchorSequence.add(1, ordering: .acquiringAndReleasing)
        if callHostTime != 0, wasPlaying, let time = current?.snapshot.time {
            let tick = time.position(atSample: playhead)
            anchorHostTime.store(callHostTime, ordering: .releasing)
            anchorFrames.store(Int64(frames), ordering: .releasing)
            anchorTick.store(tick.bitPattern, ordering: .releasing)
            anchorSamplesPerTick.store(time.samplesPerTick(at: Self.songTick(Swift.max(0, tick))).bitPattern, ordering: .releasing)
            anchorFramesOnLine.store(framesOnLine, ordering: .releasing)
            anchorDepartureCount.store(departureCount, ordering: .releasing)
            var index = 0
            while index < departureCount {
                let words = anchorDepartures[index]
                let departure = departures[index]
                words.tick.store(departure.tick.bitPattern, ordering: .releasing)
                words.samplesPerTick.store(departure.samplesPerTick.bitPattern, ordering: .releasing)
                words.frames.store(departure.frames, ordering: .releasing)
                index += 1
            }
        } else {
            anchorHostTime.store(0, ordering: .releasing)
        }
        anchorSequence.add(1, ordering: .acquiringAndReleasing)
    }

    public func seek(toSample sample: Int64) {
        seekRequest.store(Swift.max(0, sample), ordering: .releasing)
    }

    /// Main thread: while playing, the playhead goes back to `range.lowerBound` on the exact
    /// sample it reaches `range.upperBound`, as a seek does (the sequencer's notes released, a key
    /// held live sounding on, cues rebuilt), whatever the buffer size. Nil, an empty range or one
    /// out of the song's reach: no loop.
    /// `wholeSong`: the loop is only the song's own length, no region anyone chose. Launched clips then go on
    /// across its wrap instead of starting over with it.
    public func setLoop(_ range: Range<Tick>?, wholeSong: Bool = false) {
        clipsGoOn.store(wholeSong, ordering: .relaxed)
        guard let range, range.lowerBound >= 0, range.upperBound > range.lowerBound,
              range.upperBound <= MusicalTime.maximumTick else {
            loopRange.store(0, ordering: .releasing)
            return
        }
        loopRange.store(UInt64(range.lowerBound) << 32 | UInt64(range.upperBound), ordering: .releasing)
    }

    public func setClickEnabled(_ enabled: Bool) { clickFlag.store(enabled, ordering: .relaxed) }
    /// The click's gain (`ClickLevel.gain`); not finite or negative is silence, above 1 is 1.
    public func setClickLevel(_ gain: Float) {
        let held: Float = gain.isFinite ? Swift.min(Swift.max(gain, 0), 1) : 0
        clickLevelBits.store(held.bitPattern, ordering: .relaxed)
    }

    /// Main thread: whether the output's guard limits what leaves the engine (see `guards`). The
    /// app's live engine turns it on; an export's or a bake's leaves it off.
    public func setOutputGuard(_ on: Bool) { guardFlag.store(on, ordering: .relaxed) }

    /// Headphone Spatial monitoring on or off (`spatialFlag`); it crossfades over 10 ms.
    public func setHeadphoneSpatial(_ on: Bool) { spatialFlag.store(on, ordering: .relaxed) }

    /// Whether the output's guard is on.
    public var guardsOutput: Bool { guardFlag.load(ordering: .relaxed) }

    /// Session: launch a clip on the track in `slot`, stop it, or give the track back to the
    /// arrangement. Launches and stops wait for the launch boundary while playing; stopped, they
    /// take effect at once. Main thread only.
    public func launch(slot: Int, _ action: LaunchAction) {
        guard slot >= 0, slot < slotCapacity else { return }
        launchRequests.push(LaunchRequest(slot: slot, action: action))
    }

    /// How long a launch waits: `nil` one bar, 0 not at all, otherwise that many ticks.
    public func setLaunchQuantum(_ ticks: Tick?) {
        launchQuantum.store(ticks.map { Swift.max(0, $0) } ?? -1, ordering: .relaxed)
    }

    /// Whether the render thread times MIDI clock into `clockOut`. Off while nothing reads it,
    /// so the ring never fills up.
    public func setClockOutEnabled(_ enabled: Bool) { clockFlag.store(enabled, ordering: .relaxed) }

    /// The output pump has to send Stop itself when a graph can no longer render.
    /// Invalidate packets already queued or still being written by the old callback.
    public func endClockStream() {
        _ = clockGeneration.wrappingAdd(1, ordering: .releasing)
    }

    /// Called only on that same serial pump, between stream cuts.
    public func belongsToClockStream(_ message: TimedMIDIMessage) -> Bool {
        message.clockGeneration == clockGeneration.load(ordering: .acquiring)
    }

    /// MTC out: the rate and the timecode of the song's first sample, in frames from
    /// 00:00:00:00 (`Timecode.frameCount(rate:)`); nil switches it off, so the ring never fills
    /// while nothing reads it.
    public func setTimecodeOut(rate: MTCRate?, startFrames: Int64) {
        guard let rate else { return timecodeSetting.store(-1, ordering: .relaxed) }
        let start = Swift.min(Swift.max(startFrames, 0), rate.framesPerDay - 1)
        timecodeSetting.store(start << 2 | Int64(rate.rawValue), ordering: .relaxed)
    }

    /// The slot whose notes are timed into `noteOut`, or nil for none (the default), so the ring
    /// never fills while nothing reads it.
    public func setNoteOut(slot: Int?) {
        let chosen = slot.map { $0 >= 0 && $0 < slotCapacity ? $0 : -1 } ?? -1
        noteOutSlot.store(chosen, ordering: .relaxed)
    }

    // MARK: - Controller thread

    /// A MIDI channel message played live into the instrument in `slot`, heard at the start of
    /// the next block. One producer at a time: callers on several threads serialize their pushes
    /// (the app's `LiveRouter` does it under one lock). Notes, pitch bend and controllers:
    /// 120/123 silence or release, the synth reads 1 and 64, a plugin gets every one, and
    /// channel pressure, poly pressure and program changes too.
    public func playLive(slot: Int, status: UInt8, _ data1: UInt8, _ data2: UInt8) {
        playLive(slot: slot, status: status, data1, data2, noteOwner: 0)
    }

    public func playLive(slot: Int, status: UInt8, _ data1: UInt8, _ data2: UInt8, noteOwner: UInt64) {
        playLive(slot: slot, status: status, data1, data2, noteOwner: noteOwner, source: 0)
    }

    /// The latest source cursor of a video pad, before hardware output latency.
    /// The sampler targets were installed once in init. Only their atomic cursors are read.
    public func videoPadPosition(slot: Int) -> (index: Int, frame: Int)? {
        guard slot >= 0, slot < slotCapacity else { return nil }
        return sampleTargets[slot]?.videoPadPosition()
    }

    /// One ordered event for the whole port. A previously focused sampler can remember
    /// expression even if it has no held notes and the new live track is a different device.
    public func resetVideoPadSource(source: UInt8) {
        resetSource(source, disconnected: false)
    }

    /// Enqueue after this port's note releases and before any reconnect. Other
    /// ports can still be playing through the same hosted instrument.
    public func disconnectLiveSource(source: UInt8) {
        resetSource(source, disconnected: true)
    }

    private func resetSource(_ source: UInt8, disconnected: Bool) {
        let event = LiveEvent.resetSource(source: source, disconnected: disconnected)
        if !live.push(event, reserving: disconnected ? 0 : Self.releaseReserve) {
            liveDropped.store(true, ordering: .releasing)
        }
    }

    public func playLive(slot: Int, status: UInt8, _ data1: UInt8, _ data2: UInt8, noteOwner: UInt64 = 0, source: UInt8) {
        guard slot >= 0, slot < slotCapacity, slot <= 0xFF else { return }
        let event = LiveEvent.midi(slot: slot, status: status, pitch: data1 & 0x7F, value: data2 & 0x7F, owner: noteOwner, source: source)
        let kind = status & 0xF0
        let released = kind == 0x80 || (kind == 0x90 && (data2 & 0x7F) == 0)
        if !live.push(event, reserving: released ? Self.disconnectReserve : Self.releaseReserve) {
            liveDropped.store(true, ordering: .releasing)
        }
    }

    /// Same serialized producer as `playLive`. Dropping a bend does not strand a note.
    public func bendLiveNote(slot: Int, pitch: UInt8, owner: UInt64, value: UInt32, detach: Bool = false) {
        applyLiveNoteExpression(detach ? .detach : .pitchBend(value), slot: slot, pitch: pitch, owner: owner)
    }

    public func applyLiveNoteExpression(_ expression: NoteExpression, slot: Int, pitch: UInt8, owner: UInt64) {
        guard slot >= 0, slot < slotCapacity, slot <= 0xFF, pitch < 128, owner != 0 else { return }
        let event = LiveEvent.expression(slot: slot, pitch: pitch, owner: owner, expression)
        let managesVoice = expression == .detach || expression == .reset
        if !live.push(event, reserving: Self.releaseReserve + (managesVoice ? 0 : 1)), managesVoice {
            liveDropped.store(true, ordering: .releasing)
        }
    }

    /// The playhead in samples, for a small leaf view — never for a view body that hosts menus.
    public var positionSample: Int64 { position.load(ordering: .relaxed) }

    /// After the graph stops, a rewind or locate can still be waiting for its
    /// first render. Carry it across a rebuild without consuming the request.
    public var positionForGraphRestore: Int64 {
        let pending = seekRequest.load(ordering: .acquiring)
        return pending >= 0 ? pending : positionSample
    }

    /// Frames rendered while playing since the core was made. Never goes back: a seek and the
    /// loop's wrap move the playhead, not this. Any thread.
    public var playedFrames: Int64 { played.load(ordering: .acquiring) }

    /// How often the loop has wrapped since the core was made. Any thread.
    public var wrapCount: Int64 { wraps.load(ordering: .relaxed) }

    /// Main thread: from now on each wrap of the loop is reported (`takeLoopWraps`), or no longer.
    /// Switched on, the wraps reported earlier are dropped, so a take hears only its own.
    public func setReportsLoopWraps(_ on: Bool) {
        if on { while loopWraps.pop() != nil {} }
        wrapFlag.store(on, ordering: .releasing)
    }

    /// Main thread: `playedFrames` at each wrap of the loop since the last call, oldest first.
    public func takeLoopWraps() -> [Int64] {
        var wraps: [Int64] = []
        while let wrap = loopWraps.pop() { wraps.append(wrap) }
        return wraps
    }

    /// Render calls finished since this core was made, one per call whatever its size, for the
    /// diagnostic log: a count that stands still while the engine is said to run means no buffers
    /// arrive. Each call moves the anchor's sequence twice, so half of it counts the calls; nothing
    /// on the render thread changed for it.
    public var renderCount: UInt64 { anchorSequence.load(ordering: .relaxed) >> 1 }

    // MARK: - Render thread

    /// Writes `frameCount` frames into `left` and `right` (overwriting them).
    /// `hostTime` is when the first frame plays; it stamps the MIDI clock this call produces.
    public func render(frameCount: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
                       hostTime: UInt64 = 0) {
        callHostTime = hostTime
        lineStartFrame = -1
        countInLead = 0
        var done = 0
        while done < frameCount {
            chunkStart = done
            let frames = Swift.min(frameCount - done, Self.maximumFrames)
            outputs[0] = left + done
            outputs[1] = right + done
            outputCount = 2
            let rendered = renderChunk(frames: frames)
            processMaster(frames: rendered)
            if crossover.advance(rendered) { current?.lines.markSettled() }
            meterMaster(frames: rendered)
            addClick(frames: rendered)
            addPreview(frames: rendered)
            guardOutput(frames: rendered)
            done += rendered
        }
        countInLeadWord.store(countInLead, ordering: .releasing)
        publishAnchor(frames: frameCount)
    }

    /// Writes `frameCount` frames into each of `channelCount` channels (overwriting them):
    /// the master mix on 1/2, each routed track added into its own pair. A pair the device lacks
    /// plays in the master mix; one channel gets the mix folded to mono.
    public func render(frameCount: Int, channels: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount: Int,
                       hostTime: UInt64 = 0) {
        guard channelCount > 0 else { return }
        callHostTime = hostTime
        lineStartFrame = -1
        countInLead = 0
        let used = Swift.min(channelCount, Track.outputChannelLimit)
        for c in used..<channelCount { channels[c].update(repeating: 0, count: frameCount) }
        var done = 0
        while done < frameCount {
            let frames = Swift.min(frameCount - done, Self.maximumFrames)
            chunkStart = done
            for c in 0..<used { outputs[c] = channels[c] + done }
            if used == 1 { outputs[1] = monoRight }
            outputCount = Swift.max(used, 2)
            let rendered = renderChunk(frames: frames)
            processMaster(frames: rendered)
            if crossover.advance(rendered) { current?.lines.markSettled() }
            meterMaster(frames: rendered)
            addClick(frames: rendered)
            addPreview(frames: rendered)
            guardOutput(frames: rendered)
            if used == 1 {
                let mono = outputs[0]
                for i in 0..<rendered { mono[i] = (mono[i] + monoRight[i]) * 0.5 }
            }
            done += rendered
        }
        countInLeadWord.store(countInLead, ordering: .releasing)
        publishAnchor(frames: frameCount)
    }

    /// Render thread: every output pair of the chunk through its guard, when the guard is on.
    private func guardOutput(frames: Int) {
        guard guardFlag.load(ordering: .relaxed) else { return }
        let pairs = Swift.min(outputCount / 2, guards.count)
        for pair in 0..<pairs {
            guards[pair].process(left: outputs[2 * pair], right: outputs[2 * pair + 1], frames: frames)
        }
    }

    /// The chunk's click into the master pair, once the master is done.
    private func addClick(frames: Int) {
        let left = outputs[0], right = outputs[1]
        for i in 0..<frames {
            left[i] += clickLeft[i]
            right[i] += clickRight[i]
        }
    }

    /// The chunk of the browser's listening into the main pair or, chosen on an interface with
    /// four outputs or more, the cue pair 3/4.
    private func addPreview(frames: Int) {
        guard let preview else { return }
        let first = preview.firstChannel(channelCount: outputCount)
        preview.render(left: outputs[first], right: outputs[first + 1], frames: frames, outputRate: sampleRate,
                       hostTime: callHostTime, offset: chunkStart)
    }

    /// The master's inserts on the master pair, every chunk, so a limiter or a reverb tail runs
    /// on whether or not the song plays.
    private func processMaster(frames: Int) {
        guard let box = current else { return }
        runChain(box.snapshot.masterEffects, box.lines.masterChain, frames: frames, left: outputs[0], right: outputs[1])
    }

    /// The master pair's peaks, after everything was mixed into it.
    private func meterMaster(frames: Int) {
        meters.record(masterMeter, left: MeterBank.peak(outputs[0], frames: frames),
                      right: MeterBank.peak(outputs[1], frames: frames), fall: meterFall)
    }

    /// The pair a lane adds into: its own, or the master mix.
    private func pair(_ output: Int) -> (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) {
        guard output >= 2, output + 1 < outputCount else { return (outputs[0], outputs[1]) }
        return (outputs[output], outputs[output + 1])
    }

    /// Renders up to `requested` frames and says how many it did: fewer when the song loop or a
    /// count-in ends inside them, so the wrap or the downbeat falls on its exact sample and the
    /// next chunk starts there, and while a route reads the Envelope Follower (`chunkFrames`).
    private func renderChunk(frames requested: Int) -> Int {
        // Keep the request timing and the mixer's gain ramps independent of short subchunks.
        // The loop wraps on its own sample in any chunk. An audio fade outlasting that chunk
        // continues in the next one, even across a device buffer boundary.
        let roomy = chunkStart == 0 || requested >= Int(Self.moveFadeFrames)
        // The transport the main thread asks for, read BEFORE the count-in's request: a Play stored
        // after its count-in then never starts without it. A cancel stops the transport too.
        // Sample before Play. An in-flight callback may finish after the pump has
        // closed the old stream. Short subchunks reuse both transport decisions.
        let previousClockGeneration = renderedClockGeneration
        if roomy { renderedClockGeneration = clockGeneration.load(ordering: .acquiring) }
        var asked = roomy ? isPlayingFlag.load(ordering: .acquiring) : askedBefore
        if roomy, takeCountIn() { asked = false }
        askedBefore = asked
        var frames = requested
        // A count-in ends on its downbeat's exact sample: the chunk stops there, the next plays.
        if countIn != nil { frames = Int(Swift.min(Int64(requested), Swift.max(countInLeft, 1))) }
        // Held while a count-in clicks; it starts on the chunk after the last count-in sample.
        let transportAsked = asked && countIn == nil

        remapped = false
        let beforeSnapshot = playhead
        let changed = roomy && takePendingSnapshot()
        // A tempo edit preserves beats but can move the song clock by seconds.
        // MTC follows absolute time. Reset its label and pending quarter frames
        // only if the playhead moved, leaving musical clock followers alone.
        let timecodeMoved = remapped && playhead != beforeSnapshot
        // The box the snapshot replaced stays reachable to this chunk's fade-outs.
        defer { settleSnapshot() }
        spatialOn = spatialFlag.load(ordering: .relaxed)
        if !hasRendered {
            hasRendered = true
            if spatialOn { spatialMix.update(repeating: 1, count: slotCapacity + Self.smoothedAudioTracks) }
        }
        // The note out moved from one slot to another: the releases of what the last slot played
        // there no longer reach it, so the device hears all notes off once.
        let noteOutNow = noteOutSlot.load(ordering: .relaxed)
        if noteOutNow != noteOutHeard {
            if noteOutHeard >= 0, noteOutNow >= 0 || noteOutNeedsRelease { sendNote(0xB0, 123, 0) }
            noteOutHeard = noteOutNow
        }

        // Where the song was heard last block: a stop fades the audio tracks out from here,
        // although Stop has already sent the playhead home.
        let heardAt = playhead
        var seek = roomy ? seekRequest.exchange(-1, ordering: .acquiringAndReleasing) : -1
        let located = seek >= 0
        let jump = roomy ? jumpRequest.exchange(0, ordering: .relaxed) : 0
        if seek < 0, jump != 0 { seek = Swift.max(0, playhead + jump) }
        // A manual seek wins. A sample offset from a previous tempo map is stale.
        var wrapping = false
        if seek < 0, wrapPending, let box = current, let loop = loopSamples(box.snapshot) {
            wrapping = true
            seek = loop.start
            // The end is exclusive. A quantized action due there (or beyond a short
            // loop) would wait forever. Run it at the very first frame of the new pass.
            for slot in 0..<slotCapacity where !sessions[slot].isIdle {
                if sessions[slot].pendingTick >= loop.endTick {
                    sessions[slot].pendingTick = loop.startTick
                }
            }
            if clipsGoOn.load(ordering: .relaxed) { carryClips(over: loop, in: box.snapshot) }
            wraps.add(1, ordering: .relaxed)
            // A full ring drops the wrap: the passes after it stay in the one before (Loop record).
            if wrapFlag.load(ordering: .relaxed) { loopWraps.push(playedCount) }
        }
        wrapPending = false
        if seek >= 0 {
            playhead = seek
            position.store(seek, ordering: .relaxed)
            if located, transportAsked, let snapshot = current?.snapshot { requeueLaunches(snapshot) }
            // While the song plays on, a key held live sounds through the move; at rest (a locate,
            // the second Stop, Stop to a cue) everything ends as before.
            if wasPlaying && transportAsked { releaseNotesAfterMove(wrapping: wrapping) } else { releaseAllNotes() }
            resync()
            remapped = false
        }
        let shift = roomy ? nudgeRequest.exchange(0, ordering: .relaxed) : 0
        nudgedBy = 0
        if shift != 0, seek < 0 {
            let moved = Swift.max(0, playhead + shift)
            nudgedBy = moved - playhead
            playhead = moved
            position.store(playhead, ordering: .relaxed)
        }
        // A live note hears the lanes' values at the playhead: not the stored values a snapshot put
        // back this chunk, nor what the kernels held before a start or a seek. The sampler fixes a
        // note's pitch when it starts. Only then: in any other chunk the lanes already hold their
        // values, and setting them here again would make the sound depend on the block size.
        let patchesMoved = patchesReset || seek >= 0 || !wasPlaying
        patchesReset = false
        if patchesMoved, transportAsked, let snapshot = current?.snapshot, snapshot.automatesPatches {
            applyPatchAutomation(snapshot, at: snapshot.time.position(atSample: playhead))
        }
        // Routes on instrument values follow the body every chunk, playing or not (W2). While a
        // route on the song clock plays, the 32-frame automation grid sets them instead, between
        // a start or a seek: a chunk's first sample is the device's buffer edge, and setting the
        // clock's value there would make the sound depend on the buffer size, as with lanes.
        if let snapshot = current?.snapshot, snapshot.modulatesPatches {
            let playing = transportAsked
            if !(playing && snapshot.clocksPatches && !patchesMoved) {
                applyPatchModulation(snapshot, at: snapshot.time.position(atSample: playhead), playing: playing)
            }
        }
        playLiveEvents()
        // A live event the ring had no room for is lost, and with it perhaps a key's release:
        // everything sounding ends, so no key is left hanging until Stop. An arpeggiating track
        // keeps its keys through all notes off, so its phrase is ended here too.
        if liveDropped.exchange(false, ordering: .acquiringAndReleasing) {
            releaseAllNotes()
            for slot in 0..<slotCapacity where arps.isOn(slot) { stopArpNote(slot, arps.clear(slot), offset: 0) }
        }
        let playing = transportAsked
        let clocking = clockFlag.load(ordering: .relaxed)
        if clocking {
            sendTransport(playing: playing, sought: seek >= 0,
                          continuing: wasPlaying && previousClockGeneration == renderedClockGeneration)
        } else {
            clockNeedsResume = false
        }
        let timecoding = sendTimecodeTransport(playing: playing, sought: seek >= 0 || timecodeMoved)
        let stopping = wasPlaying && !playing
        // What a hosted unit learns as "the transport changed": a start, a stop or a jump.
        let transportMoved = stopping || (playing && !wasPlaying) || seek >= 0
        if playing, !wasPlaying {
            movedFrom = Self.nothingToFade
            beginLine(leaving: nil)
        } else if playing, seek >= 0 {
            movedFrom = heardAt
            beginLine(leaving: heardAt)
        } else {
            movedFrom = nil
        }
        // A region read on across a tempo change goes back to the grid when the playhead jumps or
        // the transport starts. A pause keeps it, so the stopping block fades out what it was
        // playing; a stop or seek releases it first, and its fade-out reads at the grid.
        if seek >= 0 || (playing && !wasPlaying) { releaseHeldRegions() }
        // A start, a stop or a jump: every live arpeggio finds the grid of the clock that runs now.
        if transportMoved { reanchorArps() }
        if stopping { releaseAllNotes() }
        if !wasPlaying, playing {
            // Paused, nothing was heard: the start fades nothing out (A10 review, E).
            resync()
            remapped = false
            stoppedAt = nil
        }
        wasPlaying = playing
        // A stopping block still fades out the clips that were playing; they stop after it. A
        // launch waits for a chunk with room like every other request: its clip fades in or out
        // from the chunk's first frame when nothing quantises it.
        if !stopping, roomy { takeLaunchRequests(playing: playing) }
        metronome.isEnabled = clickFlag.load(ordering: .relaxed)
        let clickGain = Float(bitPattern: clickLevelBits.load(ordering: .relaxed))
        metronome.level = clickGain
        countClick.level = clickGain
        // A new click sound is taken only between clicks, so no tail is cut mid-waveform.
        if !metronome.isSounding, !countClick.isSounding { clickSound.drain() }

        // The frames the fades of this chunk need: the audio tracks' after a start, a jump or the
        // loop's wrap, theirs at a stop, a nudge or a tempo change, and the fixed gains' when the
        // song changed (a mute, a fader, a solo).
        var room = 0
        if changed || remapped || nudgedBy != 0 || stopping { room = Int(Self.regionFadeFrames) }
        if playing, movedFrom != nil || anySwapped { room = Int(Self.moveFadeFrames) }
        frames = chunkFrames(frames, playing: playing, room: room)
        // A chain that changed its order turns over in the glide's middle, between two chunks.
        if let middle = crossover.middle, middle < frames, current?.lines.turns ?? false { frames = middle }
        meterFall = MeterBank.fall(frames: frames, sampleRate: sampleRate)
        for c in 0..<outputCount { outputs[c].update(repeating: 0, count: frames) }
        clickLeft.update(repeating: 0, count: frames)
        clickRight.update(repeating: 0, count: frames)

        guard playing, let box = current else {
            if stopping {
                stoppedAt = current?.snapshot.time.position(atSample: heardAt)
            } else if seek >= 0 {
                stoppedAt = nil
            }
            let held = stoppedAt ?? current?.snapshot.time.position(atSample: playhead) ?? 0
            // The song's click renders only while it plays; a stopped one has no tail to finish.
            metronome.silence()
            mixFrom = held
            mixTo = held
            if let snapshot = current?.snapshot { follow(snapshot, playing: false, changed: transportMoved) }
            renderStopped(frames: frames)
            if countIn != nil {
                advanceCountIn(frames: frames)
            } else {
                countClick.render(left: clickLeft, right: clickRight, range: 0..<frames, sound: clickSound.sound)
            }
            renderUnits(frames: frames)
            mixLanes(frames: frames)
            if let snapshot = current?.snapshot {
                renderAudio(snapshot, frames: frames, playing: false, fadingFrom: stopping ? heardAt : nil)
            }
            if stopping {
                stopSessionClips()
                takeLaunchRequests(playing: false)
            }
            mixReturns(frames: frames)
            return frames
        }
        let snapshot = box.snapshot
        if let loop = loopSamples(snapshot) {
            if playhead >= loop.end {
                // Already past the end (the loop was set behind the playhead): back with the next
                // chunk that has room for the move's fade, the first of the next call if none
                // of this one has.
                let rest = requested - frames
                if rest == 0 || rest >= Int(Self.moveFadeFrames) { wrapPending = true }
            } else if playhead + Int64(frames) >= loop.end {
                frames = Int(loop.end - playhead)
                wrapPending = true
                meterFall = MeterBank.fall(frames: frames, sampleRate: sampleRate)
            }
        }
        let blockEnd = playhead + Int64(frames)
        let meter = snapshot.meter
        var rendered = 0
        anchorArps(snapshot, playing: true)
        follow(snapshot, playing: true, changed: transportMoved)

        restoreControls(in: snapshot, moved: transportMoved)
        if wrapping { resumeChord(at: playhead, in: snapshot) }

        while true {
            // The earliest due event: a launch, a session note, an arrangement note, or the next
            // beat. At one sample a launch comes first, so the old clip's notes there never play.
            var due = Due(sample: snapshot.time.sample(at: nextBeat))
            if snapshot.automatesPatches || snapshot.clocksPatches || !snapshot.unitAutomation.isEmpty {
                due.offer(automationNext, -1, .automation)
            }
            for (index, lane) in snapshot.lanes.enumerated() {
                let session = sessions[lane.slot]
                if case .none = session.pending {} else {
                    due.offer(snapshot.time.sample(at: session.pendingTick), index, .launch)
                }
                if session.index >= 0, session.index < lane.clips.count {
                    let clip = lane.clips[session.index]
                    if session.cursor < clip.events.count {
                        let event = clip.events[session.cursor]
                        due.offer(snapshot.time.sample(at: session.base + event.tick, nudge: event.nudge), index, .session)
                    }
                }
                if lane.arpeggio != nil, let sample = arpDue(lane.slot, snapshot) {
                    due.offer(sample, index, .arp)
                }
                let cursor = cursors[lane.slot]
                if !session.overrides, cursor < lane.events.count {
                    let event = lane.events[cursor]
                    due.offer(snapshot.time.sample(at: event.tick, nudge: event.nudge), index, .arrangement)
                }
            }
            guard due.sample < blockEnd else { break }

            let offset = Swift.min(Swift.max(Int(due.sample - playhead), rendered), frames)
            renderVoices(rendered..<offset)
            rendered = offset

            switch due.kind {
            case .beat:
                // A change falls on a bar line, which is a beat of both signatures: the beats
                // count on across it in the new one's length.
                metronome.trigger(accent: meter.isBarLine(nextBeat), sampled: clickSound.sound != nil)
                nextBeat += meter.ticksPerBeat(at: nextBeat)
            case .arrangement:
                let lane = snapshot.lanes[due.lane]
                play(lane.events[cursors[lane.slot]], on: lane, offset: offset)
                cursors[lane.slot] += 1
            case .session:
                let lane = snapshot.lanes[due.lane]
                var session = sessions[lane.slot]
                let clip = lane.clips[session.index]
                play(clip.events[session.cursor], on: lane, offset: offset)
                session.cursor += 1
                if session.cursor >= clip.events.count {
                    session.cursor = 0
                    session.base += Swift.max(clip.length, 1)
                }
                sessions[lane.slot] = session
            case .launch:
                fire(snapshot.lanes[due.lane], offset: offset)
            case .arp:
                let lane = snapshot.lanes[due.lane]
                stepArp(lane, at: Swift.max(due.sample, playhead), offset: offset) { snapshot.time.sample(at: $0) }
            case .automation:
                let tick = snapshot.time.position(atSample: due.sample)
                applyPatchAutomation(snapshot, at: tick)
                if snapshot.modulatesPatches { applyPatchModulation(snapshot, at: tick, playing: true) }
                applyUnitAutomation(snapshot, at: tick, offset: offset)
                automationNext = Swift.max(due.sample, playhead) + Self.automationStep
            }
        }
        renderVoices(rendered..<frames)
        // The last count-in click's tail, when a beat is shorter than the click.
        countClick.render(left: clickLeft, right: clickRight, range: 0..<frames, sound: clickSound.sound)
        // Counted on with clock out off too, so switching it on mid-song sends no burst.
        sendClocks(snapshot, blockEnd: blockEnd, emitting: clocking)
        if timecoding {
            timecode.sendQuarterFrames(from: playhead, to: blockEnd, into: timecodeOut,
                                       hostTime: callHostTime, chunkStart: chunkStart)
        }
        renderUnits(frames: frames)
        mixFrom = snapshot.time.position(atSample: playhead)
        mixTo = snapshot.time.position(atSample: blockEnd)
        mixSample = playhead
        if let loop = loopSamples(snapshot), playhead >= loop.start, playhead < loop.end {
            mixLoop = (loop.start, loop.end)
        } else {
            mixLoop = nil
        }
        mixLanes(frames: frames)
        renderAudio(snapshot, frames: frames)
        mixReturns(frames: frames)
        playhead = blockEnd
        position.store(playhead, ordering: .relaxed)
        playedCount += Int64(frames)
        played.store(playedCount, ordering: .releasing)
        return frames
    }

    /// Render thread: takes a count-in asked for, or its cancel. True when one was called off.
    private func takeCountIn() -> Bool {
        guard countInRequest.load(ordering: .acquiring) != 0 else { return false }
        // Marked before the request is drained, so `countsIn` never reads false in between.
        countingIn.store(true, ordering: .releasing)
        let word = countInRequest.exchange(0, ordering: .acquiringAndReleasing)
        guard word != Self.countInCancel, !wasPlaying, let asked = CountIn(packed: word) else {
            endCountIn()
            return word == Self.countInCancel
        }
        countIn = asked
        countInDone = 0
        countInLeft = asked.preRollSamples
        countInLeftShown.store(countInLeft, ordering: .relaxed)
        return false
    }

    /// Render thread: no count-in clicks any more.
    private func endCountIn() {
        countIn = nil
        countInDone = 0
        countInLeft = 0
        countInLeftShown.store(0, ordering: .relaxed)
        countingIn.store(false, ordering: .releasing)
    }

    /// Render thread: `frames` of the running count-in, each beat's click on its exact sample. The
    /// chunk never runs past the downbeat (`renderChunk`), so the transport starts with the next.
    private func advanceCountIn(frames: Int) {
        guard let counting = countIn else { return }
        var at = 0
        var beat = Int((countInDone + counting.beatSamples - 1) / counting.beatSamples)
        while beat < counting.beats {
            let onset = Int64(beat) * counting.beatSamples - countInDone
            guard onset < Int64(frames) else { break }
            let offset = Swift.max(Int(onset), at)
            countClick.render(left: clickLeft, right: clickRight, range: at..<offset, sound: clickSound.sound)
            countClick.trigger(accent: counting.isAccented(beat: beat), sampled: clickSound.sound != nil)
            at = offset
            beat += 1
        }
        countClick.render(left: clickLeft, right: clickRight, range: at..<frames, sound: clickSound.sound)
        countInDone += Int64(frames)
        countInLeft -= Int64(frames)
        countInLeftShown.store(Swift.max(0, countInLeft), ordering: .relaxed)
        if countInLeft <= 0 {
            countInLead = Int64(chunkStart + frames)
            endCountIn()
        }
    }

    /// The loop's start and end as samples of this snapshot's time; nil while it is off.
    private func loopSamples(_ snapshot: EngineSnapshot) -> (start: Int64, end: Int64, startTick: Tick, endTick: Tick)? {
        let packed = loopRange.load(ordering: .acquiring)
        guard packed != 0 else { return nil }
        let startTick = Tick(packed >> 32), endTick = Tick(packed & 0xFFFF_FFFF)
        let start = snapshot.time.sample(at: startTick)
        let end = snapshot.time.sample(at: endTick)
        guard end > start, start >= 0 else { return nil }
        return (start, end, startTick, endTick)
    }

    /// A slot's kernel for the built-in device at `index` of `InstrumentDevice.builtIn`; nil for −1
    /// (a plugin, an instrument from a later build).
    private func kernel(_ slot: Int, _ index: Int) -> (any EngineInstrumentKernel)? {
        guard slot >= 0, slot < slotCapacity, index >= 0, index < builtInCount else { return nil }
        return kernels[slot * builtInCount + index]
    }

    /// What a lane plays on from at `sample`: its launched clip or the arrangement. Nil where the
    /// session keeps the track silent, or a launch due there takes over, as in the scheduler.
    private func score(of lane: EngineSnapshot.Lane, at sample: Int64, in snapshot: EngineSnapshot)
        -> (events: [PlaybackPlan.NoteEvent], index: PlaybackPlan.HeldNotes, cursor: Int, base: Tick)? {
        let session = sessions[lane.slot]
        if case .none = session.pending {} else if snapshot.time.sample(at: session.pendingTick) <= sample { return nil }
        if session.index >= 0 && session.index < lane.clips.count {
            let clip = lane.clips[session.index]
            return (clip.events, clip.heldNotes, session.cursor, session.base)
        }
        guard !session.overrides else { return nil }
        return (lane.events, lane.heldNotes, cursors[lane.slot], 0)
    }

    /// Restore the keys crossing a loop entry after the transport has released the old pass.
    private func resumeChord(at sample: Int64, in snapshot: EngineSnapshot) {
        for lane in snapshot.lanes {
            guard let (events, index, cursor, base) = score(of: lane, at: sample, in: snapshot) else { continue }
            index.visit(before: cursor, releasingAfter: { off in
                let event = events[off]
                return snapshot.time.sample(at: base + event.tick, nudge: event.nudge) > sample
            }, attack: { on in play(events[on], on: lane, offset: 0) },
               bend: { point in play(events[point], on: lane, offset: 0) })
        }
    }

    /// After a start, a seek, the loop's wrap or a sweep, the wheel, the pedal and every controller
    /// a track's notes move go where the song has them at the playhead, as if it had played up to
    /// here. Without it the second pass of a loop plays without what was set before the loop. A
    /// wheel or pedal that belongs at rest and is there already stays with the player.
    private func restoreControls(in snapshot: EngineSnapshot, moved: Bool) {
        for lane in snapshot.lanes where soundingNotes.takeOwedControls(lane.slot) || moved {
            guard let (events, index, cursor, _) = score(of: lane, at: playhead, in: snapshot) else { continue }
            let centre = UInt16(ControlChange.bendCentre)
            var bent = false, pedalDown = false
            index.visitControls(before: cursor) { last in
                switch events[last].kind {
                case .pitchBend(let value):
                    bent = value != centre
                    guard bent else { return }
                case .control(let number, let value) where Int(number) == ControlChange.sustainPedal:
                    pedalDown = value >= 64
                    guard pedalDown else { return }
                default: break
                }
                play(events[last], on: lane, offset: 0)
            }
            if !bent, soundingNotes.isSequencerBent(lane.slot) {
                play(PlaybackPlan.NoteEvent(tick: 0, pitch: 0, kind: .pitchBend(centre)), on: lane, offset: 0)
            }
            soundingNotes.controlsRestored(lane.slot, pedalDown: pedalDown)
        }
    }

    private static let sequenceNoteOwner: UInt64 = 2

    private func play(_ event: PlaybackPlan.NoteEvent, on lane: EngineSnapshot.Lane, offset: Int) {
        // Every sequenced or arpeggiated event reaches an instrument here, so what the sequencer
        // owes a slot is complete.
        switch event.kind {
        case .noteOn: soundingNotes.sequencedOn(lane.slot, event.pitch)
        case .noteOff: soundingNotes.sequencedOff(lane.slot, event.pitch)
        case let .notePitchBend(value):
            // Live UMP owners are odd. The sequencer owns one resolved note per slot and pitch.
            kernel(lane.slot, lane.builtInIndex)?.bendLiveNote(pitch: event.pitch, owner: Self.sequenceNoteOwner, value: value, detach: false)
            return
        case .control: soundingNotes.sequencerMovedControllers(lane.slot)
        case .pitchBend(let value):
            soundingNotes.sequencerMovedControllers(lane.slot)
            soundingNotes.setSequencerBent(lane.slot, Int(value) != ControlChange.bendCentre)
        }
        if lane.slot == noteOutHeard {
            switch event.kind {
            case .notePitchBend: break
            case .noteOn(let velocity): sendNote(0x90, event.pitch, velocity, at: offset)
            case .noteOff: sendNote(0x80, event.pitch, 0, at: offset)
            case let .pitchBend(value): sendNote(0xE0, UInt8(value & 0x7F), UInt8(value >> 7 & 0x7F), at: offset)
            case let .control(number, value): sendNote(0xB0, number, value, at: offset)
            }
        }
        // A built-in device gets the bytes its plugin would get, at the sample the event plays on;
        // the kernel decides what it hears (the kit and the sampler take notes, the synth the wheels
        // and the pedal too).
        if let builtIn = kernel(lane.slot, lane.builtInIndex) {
            switch event.kind {
            case .notePitchBend: break
            case .noteOn(let velocity): builtIn.liveNoteOn(pitch: event.pitch, velocity: velocity, owner: Self.sequenceNoteOwner)
            case .noteOff: builtIn.receive(status: 0x80, event.pitch, 0)
            case let .pitchBend(value):
                if lane.device == .synth { soundingNotes.synthBend(lane.slot, source: nil) }
                builtIn.receive(status: 0xE0, UInt8(value & 0x7F), UInt8(value >> 7 & 0x7F))
            case let .control(number, value):
                if lane.device == .synth {
                    soundingNotes.synthControl(lane.slot, number: number, value: value, source: nil)
                }
                builtIn.receive(status: 0xB0, number, value)
            }
            return
        }
        // A plugin gets the note at its frame in this block and renders the block once, below. An
        // instrument from a later build is kept in the song and silent here.
        guard lane.device == .plugin, let unit = lane.unit else { return }
        switch event.kind {
        case .notePitchBend: break
        case .noteOn(let velocity): unit.noteOn(pitch: event.pitch, velocity: velocity, offset: offset)
        case .noteOff: unit.noteOff(pitch: event.pitch, offset: offset)
        case let .pitchBend(value):
            soundingNotes.setHosted(.wheel, lane.slot, nil)
            unit.control(status: 0xE0, UInt8(value & 0x7F), UInt8(value >> 7 & 0x7F), offset: offset)
        case let .control(number, value):
            // A sequenced pedal or modulation wheel now owns this channel, even while held.
            if number == 64 || number == 121 { soundingNotes.setLivePedal(lane.slot, down: false) }
            if number == 1 { soundingNotes.setHosted(.modulation, lane.slot, nil) }
            unit.control(status: 0xB0, number, value, offset: offset)
        }
    }

    // MARK: - Session

    private func report(_ slot: Int, _ clip: ClipID?, _ state: LaunchReport.State, at tick: Tick = 0) {
        launchReports.push(LaunchReport(slot: slot, clip: clip, state: state, tick: tick))
    }

    /// Ends every sounding note of one track's instrument. `offset` is the frame in this block it
    /// happens at: a built-in device hears it at once, since it has rendered up to here; a plugin
    /// renders the block whole afterwards, so it is told the frame.
    private func silence(_ lane: EngineSnapshot.Lane, offset: Int) {
        releaseBuiltIns(lane.slot)
        sweepUnit(of: lane, offset: offset)
    }

    /// All notes off to a lane's hosted unit, which also lifts its pedal and centres its wheel.
    private func sweepUnit(of lane: EngineSnapshot.Lane, offset: Int) {
        guard let unit = lane.unit else { return }
        unit.allNotesOff(offset: offset)
        soundingNotes.setHosted(.wheel, lane.slot, nil)
    }

    /// On a loop, seek or Session switch the clip is replaced, but a performer may
    /// already have moved a member wheel or be holding an overdub. Expressive pads
    /// have a separate bank. Arps and a shared MIDI output still need the full sweep.
    private func releasedPadScore(_ slot: Int) -> Bool {
        guard devices[slot] == .sampler, slot != noteOutHeard, !arps.isOn(slot),
              sampleTargets[slot]?.releaseVideoPadScore() == true else { return false }
        soundingNotes.scoreReleased(slot)
        return true
    }

    /// All notes off (CC 123) on every built-in device of a slot: held notes release, a drum hit
    /// rings out.
    private func releaseBuiltIns(_ slot: Int) {
        if slot == noteOutHeard { sendNote(0xB0, 123, 0) }
        for index in 0..<builtInCount { kernel(slot, index)?.receive(status: 0xB0, 123, 0) }
        soundingNotes.swept(slot)
    }

    /// Starts every built-in device of a slot over: its voices stop at once and its controllers
    /// come to rest (`EngineInstrumentKernel.reset`).
    private func resetBuiltIns(_ slot: Int) {
        if slot == noteOutHeard { sendNote(0xB0, 123, 0) }
        for index in 0..<builtInCount { kernel(slot, index)?.reset() }
        soundingNotes.swept(slot)
    }

    private func clipIndex(_ clip: ClipID, in lane: EngineSnapshot.Lane) -> Int {
        lane.clips.firstIndex { $0.clip == clip } ?? -1
    }

    private func takeLaunchRequests(playing: Bool) {
        guard let snapshot = current?.snapshot else {
            while launchRequests.pop() != nil {}
            return
        }
        while let request = launchRequests.pop() {
            let slot = request.slot
            guard slot >= 0, slot < slotCapacity else { continue }
            // Resolve ownership on the audio thread. Returning a track that plays the arrangement
            // already, or a queued-only one, must leave its sounding notes, cursor and audio
            // regions intact.
            if case .backToArrangement = request.action, !sessions[slot].overrides {
                sessions[slot].pending = .none
                report(slot, nil, .arrangement)
                continue
            }
            guard let lane = snapshot.lanes.first(where: { $0.slot == request.slot }) else {
                if let audio = snapshot.audioLanes.first(where: { $0.slot == request.slot }) {
                    takeAudioLaunch(request.action, on: audio, snapshot, playing: playing)
                }
                continue
            }
            let tick = snapshot.time.tick(atSample: playhead)
            switch request.action {
            case .cancelLaunch(let clip, let at):
                cancelLaunch(clip, at: at, slot: lane.slot)
                continue
            case .backToArrangement:
                if !releasedPadScore(lane.slot) { silence(lane, offset: 0) }
                sessions[lane.slot] = SessionSlot()
                cursors[lane.slot] = PlaybackPlan.firstIndex(in: lane.events, atOrAfter: tick)
                report(lane.slot, nil, .arrangement)
                continue
            case .launch(let clip):
                sessions[lane.slot].pending = .launch(clip)
            case .stop:
                calledOff(lane.slot)
                guard sessions[lane.slot].clip != nil else {
                    sessions[lane.slot].pending = .none
                    continue
                }
                sessions[lane.slot].pending = .stop
            }
            sessions[lane.slot].pendingTick = playing ? boundary(after: tick, snapshot) : tick
            // Queued once its boundary is known: the session counts down to that very tick.
            if case .launch(let clip) = request.action {
                report(lane.slot, clip, .queued, at: sessions[lane.slot].pendingTick)
            }
            if !playing { fire(lane, offset: 0) }
        }
    }

    /// A launch, stop or return on an audio track's slot. It takes effect at its sample inside
    /// `renderAudio`, or now while the transport is stopped.
    private func takeAudioLaunch(_ action: LaunchAction, on lane: EngineSnapshot.AudioLane, _ snapshot: EngineSnapshot,
                                 playing: Bool) {
        let slot = lane.slot
        guard slot >= 0, slot < slotCapacity else { return }
        let tick = snapshot.time.tick(atSample: playhead)
        switch action {
        case .cancelLaunch(let clip, let at):
            cancelLaunch(clip, at: at, slot: slot)
            return
        case .backToArrangement:
            // At once, but through `renderAudio`, so what played fades into the regions.
            sessions[slot].pending = .arrangement
            sessions[slot].pendingTick = tick
            if !playing { fireAudio(lane) }
            return
        case .launch(let clip):
            sessions[slot].pending = .launch(clip)
        case .stop:
            calledOff(slot)
            guard sessions[slot].clip != nil else {
                sessions[slot].pending = .none
                return
            }
            sessions[slot].pending = .stop
        }
        sessions[slot].pendingTick = playing ? boundary(after: tick, snapshot) : tick
        if case .launch(let clip) = action { report(slot, clip, .queued, at: sessions[slot].pendingTick) }
        if !playing { fireAudio(lane) }
    }

    /// The song's loop wraps, a launched clip goes on: a clip the loop is no whole number of passes of keeps its
    /// place. Launched into a song with a shorter arrangement, or none, it would never get past the loop's end.
    private func carryClips(over loop: (start: Int64, end: Int64, startTick: Tick, endTick: Tick), in snapshot: EngineSnapshot) {
        let left = playhead == loop.end ? loop.endTick : snapshot.time.tick(atSample: playhead)
        func carry(_ slot: Int, _ length: Tick) {
            let since = left - sessions[slot].launchTick
            guard length > 0, since > 0, (left - loop.startTick) % length != 0 else { return }
            sessions[slot].launchTick = loop.startTick - since % length
            if let clip = sessions[slot].clip { report(slot, clip, .playing, at: sessions[slot].launchTick) }
            // The clip waiting behind it still waits.
            if case .launch(let next) = sessions[slot].pending { report(slot, next, .queued, at: sessions[slot].pendingTick) }
        }
        for lane in snapshot.lanes {
            let index = sessions[lane.slot].index
            if index >= 0, index < lane.clips.count { carry(lane.slot, lane.clips[index].length) }
        }
        for (index, lane) in snapshot.audioLanes.enumerated() where lane.slot >= 0 && lane.slot < slotCapacity {
            guard let clip = sessions[lane.slot].clip else { continue }
            // Only the incoming side plays from the new launch tick.
            if index < Self.smoothedAudioTracks { audioFades[index].launchBeforeWrap = sessions[lane.slot].launchTick }
            for each in lane.loops where each.clip == clip { carry(lane.slot, each.loopLength) }
        }
    }

    private func cancelLaunch(_ clip: ClipID, at boundary: Tick, slot: Int) {
        guard case .launch(let pending) = sessions[slot].pending, pending == clip,
              sessions[slot].pendingTick == boundary else { return }
        sessions[slot].pending = .none
        report(slot, clip, .cancelled)
    }

    /// An audio slot's pending launch or stop takes effect. A clip the lane does not have
    /// (its file is missing) reports stopped.
    private func fireAudio(_ lane: EngineSnapshot.AudioLane) {
        let slot = lane.slot
        guard slot >= 0, slot < slotCapacity else { return }
        var session = sessions[slot]
        switch session.pending {
        case .none:
            return
        case .launch(let clip):
            guard lane.loops.contains(where: { $0.clip == clip }) else {
                sessions[slot].pending = .none
                report(slot, clip, .stopped)
                return
            }
            session.overrides = true
            session.launchTick = session.pendingTick
            session.clip = clip
            report(slot, clip, .playing, at: session.launchTick)
        case .stop:
            report(slot, session.clip, .stopped)
            session.clip = nil
        case .arrangement:
            sessions[slot] = SessionSlot()
            report(slot, nil, .arrangement)
            return
        }
        session.pending = .none
        sessions[slot] = session
    }

    /// The musician went somewhere else in the song: what waits for a bar takes the next one from
    /// there. One already passed would come at once with every pass of the clip that was skipped,
    /// one left far ahead would wait for it. A jump onto a clock is a few milliseconds and keeps it.
    private func requeueLaunches(_ snapshot: EngineSnapshot) {
        let tick = boundary(after: snapshot.time.tick(atSample: playhead), snapshot)
        for slot in 0..<slotCapacity where !sessions[slot].isIdle && sessions[slot].pendingTick != tick {
            sessions[slot].pendingTick = tick
            if case .launch(let clip) = sessions[slot].pending { report(slot, clip, .queued, at: tick) }
        }
    }

    /// The first launch boundary at or after `tick` that has not yet been played.
    private func boundary(after tick: Tick, _ snapshot: EngineSnapshot) -> Tick {
        let stored = launchQuantum.load(ordering: .relaxed)
        guard stored < 0 else { return quantizedBoundary(after: tick, quantum: stored, snapshot) }
        // One bar: the next bar line of the meter playing there.
        var at = snapshot.meter.nextBarLine(atOrAfter: tick)
        if snapshot.time.sample(at: at) < playhead { at = snapshot.meter.nextBarLine(atOrAfter: at + 1) }
        return at
    }

    private func quantizedBoundary(after tick: Tick, quantum: Tick, _ snapshot: EngineSnapshot) -> Tick {
        guard quantum > 0 else { return tick }
        var at = ((tick + quantum - 1) / quantum) * quantum
        if snapshot.time.sample(at: at) < playhead { at += quantum }
        return at
    }

    /// The slot's pending launch or stop takes effect, `offset` frames into this block.
    private func fire(_ lane: EngineSnapshot.Lane, offset: Int) {
        var session = sessions[lane.slot]
        switch session.pending {
        case .none:
            return
        case .launch(let clip):
            let index = clipIndex(clip, in: lane)
            guard index >= 0 else {
                sessions[lane.slot].pending = .none
                report(lane.slot, clip, .stopped)
                return
            }
            if !releasedPadScore(lane.slot) { silence(lane, offset: offset) }
            // The clip starts at its own first event: nothing before it is owed.
            _ = soundingNotes.takeOwedControls(lane.slot)
            session.overrides = true
            session.clip = clip
            session.index = index
            session.launchTick = session.pendingTick
            session.base = session.pendingTick
            session.cursor = 0
            report(lane.slot, clip, .playing, at: session.launchTick)
        case .stop:
            if !releasedPadScore(lane.slot) { silence(lane, offset: offset) }
            report(lane.slot, session.clip, .stopped)
            session.clip = nil
            session.index = -1
        case .arrangement:
            // Only audio slots return through a pending state.
            session = SessionSlot()
        }
        session.pending = .none
        sessions[lane.slot] = session
    }

    /// A clip only waiting for its boundary is called off by a stop: said, so the session view and
    /// a Launchpad stop showing it queued — the core used to drop it without a word (audit
    /// 2026-10-23). The clip already playing is reported when it stops.
    private func calledOff(_ slot: Int) {
        guard case .launch(let queued) = sessions[slot].pending, queued != sessions[slot].clip else { return }
        report(slot, queued, .stopped)
    }

    /// The transport stopped: every clip stops with it; the tracks stay off the arrangement.
    private func stopSessionClips() {
        for slot in 0..<slotCapacity where sessions[slot].clip != nil || !sessions[slot].isIdle {
            calledOff(slot)
            if let clip = sessions[slot].clip { report(slot, clip, .stopped) }
            sessions[slot].clip = nil
            sessions[slot].index = -1
            sessions[slot].pending = .none
        }
    }

    /// Render thread: takes the snapshot that waits, if one does. True when it took one.
    private func takePendingSnapshot() -> Bool {
        // A glide takes no snapshot until it is over (what is left of `Crossover.rampFrames`,
        // rounded up to the next render block): what it crosses between stays as it is. The box
        // stays pending; a newer publish withdraws it.
        if crossover.isRamping { return false }
        guard let pointer = pending.exchange(nil, ordering: .acquiringAndReleasing) else { return false }
        // Unretained, both: the main thread's `published` list owns the old box and the new one
        // until `settleSnapshot` acknowledges the new one at the chunk's end, so nothing here frees one.
        let previous = current.map { Unmanaged.passUnretained($0) }
        current = Unmanaged<SnapshotBox>.fromOpaque(pointer).takeUnretainedValue()
        guard let snapshot = current?.snapshot else { return false }
        // Where the lanes played, in the previous box's time: before `followTempo` moves it.
        playedAt = playhead
        // Before the acknowledgement, while the main thread still keeps the previous box alive.
        if let previous, let box = current { takeOverLines(into: box, from: previous.takeUnretainedValue()) }
        var recountBeats = true
        beforeRemap.store(playhead, ordering: .relaxed)
        incomingGeneration.store(snapshot.generation, ordering: .releasing)
        if let previous { recountBeats = followTempo(from: previous.takeUnretainedValue(), to: snapshot) }
        midiGeneration.store(snapshot.generation, ordering: .releasing)
        if let previous { followRegionGains(from: previous.takeUnretainedValue().snapshot, to: snapshot) }
        unitAutomationPrimed = false
        stale.update(repeating: previous == nil, count: slotCapacity)
        staleClip.update(repeating: previous == nil, count: slotCapacity)

        // A slot handed to a different track, or no track at all, starts silent.
        for slot in 0..<slotCapacity {
            var owner: TrackID?
            for lane in snapshot.lanes where lane.slot == slot {
                owner = lane.track
                break
            }
            if owner == nil {
                for lane in snapshot.audioLanes where lane.slot == slot {
                    owner = lane.track
                    break
                }
            }
            if owners[slot] != owner {
                resetBuiltIns(slot)
                owners[slot] = owner
                stale[slot] = true
                if sessions[slot].overrides { report(slot, nil, .arrangement) }
                sessions[slot] = SessionSlot()
                // Another track's level is no place to ramp from.
                forget(point: slot)
            }
        }
        // The same for an audio track's mix point and a return bus: a track that moves up when
        // the one above it is deleted neither ramps from its level nor fades into a return it
        // never sent to (review 2026-10-23).
        for index in 0..<Self.smoothedAudioTracks {
            let owner: TrackID? = index < snapshot.audioLanes.count ? snapshot.audioLanes[index].track : nil
            if audioOwners[index] != owner {
                audioOwners[index] = owner
                audioFades[index] = LaneFade()
                forget(point: slotCapacity + index)
                heldRegion[index] = -1
                regionGainRegion[index] = -1
            }
        }
        for bus in 0..<Self.returnCapacity {
            var owner: TrackID?
            for lane in snapshot.returns where lane.bus == bus {
                owner = lane.track
                break
            }
            if returnOwners[bus] != owner {
                returnOwners[bus] = owner
                forget(bus: bus)
            }
        }
        // A playing clip follows its edits; a deleted one fades out like a swapped one, whose new
        // loop is silence, and is gone at the chunk's end (`settleSnapshot`).
        for lane in snapshot.audioLanes where lane.slot >= 0 && lane.slot < slotCapacity {
            guard let clip = sessions[lane.slot].clip, !lane.loops.contains(where: { $0.clip == clip }) else { continue }
            swapped[lane.slot] = true
            anySwapped = true
            anyDeleted = true
        }
        // A playing clip that plays another loop now (`swapped`): another buffer — a stretch that
        // came in, went or replaced one — or frames where it had none, or none where it had some,
        // or other loop points (Start, part, speed or loop length) in the same buffer.
        if let was = previous?.takeUnretainedValue().snapshot {
            for lane in snapshot.audioLanes where lane.slot >= 0 && lane.slot < slotCapacity {
                guard let clip = sessions[lane.slot].clip,
                      let now = lane.loops.first(where: { $0.clip == clip }) else { continue }
                for old in was.audioLanes where old.slot == lane.slot && old.track == lane.track {
                    guard let then = old.loops.first(where: { $0.clip == clip }) else { continue }
                    if then.buffer !== now.buffer || then.offset != now.offset || then.length != now.length
                        || then.step != now.step || then.loopLength != now.loopLength {
                        swapped[lane.slot] = true
                        anySwapped = true
                    }
                }
            }
        }
        for lane in snapshot.lanes {
            guard let clip = sessions[lane.slot].clip else { continue }
            sessions[lane.slot].index = clipIndex(clip, in: lane)
        }
        // Every sampler now points at this snapshot's buffer or none. This happens BEFORE the
        // acknowledgement at the chunk's end (`settleSnapshot`): until then the main thread keeps
        // the previous snapshot — and with it every buffer a sampler let go of here — alive, so no
        // buffer is ever freed on this thread.
        for slot in 0..<slotCapacity {
            var sample: SampleBuffer?
            var slices = SampleSlices.none
            for lane in snapshot.lanes where lane.slot == slot {
                sample = lane.sample
                slices = lane.slices
                break
            }
            sampleTargets[slot]?.assign(sample)
            sampleTargets[slot]?.assign(slices: slices)
        }
        // And every synth at this snapshot's wavetable or the factory shapes, before the
        // acknowledgement for the same reason: the previous snapshot holds the bank let go of.
        for slot in 0..<slotCapacity {
            var table: WavetableBank?
            for lane in snapshot.lanes where lane.slot == slot {
                table = lane.wavetable
                break
            }
            tableTargets[slot]?.assignWavetable(table)
        }
        // Every built-in kernel plays the song's tuning from its next note on: a value compare when
        // nothing changed, sixteen floats when it did. The drum kit takes it and ignores it.
        let temperament = snapshot.temperament
        for slot in 0..<slotCapacity {
            for index in 0..<builtInCount { kernel(slot, index)?.retune(temperament) }
        }
        // A track that changes instrument starts the new one silent and cuts the old one.
        for lane in snapshot.lanes where devices[lane.slot] != lane.device {
            resetBuiltIns(lane.slot)
            devices[lane.slot] = lane.device
            deviceIndices[lane.slot] = lane.builtInIndex
        }
        // Every device of every lane, whatever the lane plays: the synth keeps the track's sound
        // across a detour through another instrument. A value already set is not set again.
        for lane in snapshot.lanes {
            for (index, values) in lane.values.enumerated() {
                guard let builtIn = kernel(lane.slot, index) else { continue }
                for (address, value) in values.enumerated() where builtIn.parameter(address) != value {
                    builtIn.setParameter(address, value)
                }
                builtIn.commitParameters()
            }
        }
        patchesReset = true
        // Each slot's arpeggiator follows its track's: switched off, it lets go of its keys.
        for slot in 0..<slotCapacity {
            var settings: ArpSettings?
            var owner: EngineSnapshot.Lane?
            for lane in snapshot.lanes where lane.slot == slot {
                settings = lane.arpeggio
                owner = lane
                break
            }
            let stop = arps.configure(slot, settings)
            if stop >= 0, let owner { play(PlaybackPlan.NoteEvent(tick: 0, pitch: UInt8(stop), kind: .noteOff), on: owner, offset: 0) }
        }
        // Only a track whose sounding notes changed lets go of what it holds: a deleted note must
        // not hang, but a fader, a pan or a send must not cut a held chord, and neither must an
        // edit of a clip that waits, or of the arrangement under a clip that plays.
        let was = previous?.takeUnretainedValue().snapshot
        for lane in snapshot.lanes {
            let slot = lane.slot, before = was?.lanes.first { $0.slot == slot && $0.track == lane.track }
            let moved = before?.eventsRevision != lane.eventsRevision
            if moved { stale[slot] = true }
            guard sessions[slot].overrides else {
                if moved { silence(lane, offset: 0) }
                continue
            }
            guard let clip = sessions[slot].clip else { continue }
            let number = lane.revision(of: clip)
            if number == nil {
                sessions[slot].clip = nil
                report(slot, clip, .stopped)
            }
            if number == nil || before?.revision(of: clip) != number {
                silence(lane, offset: 0)
                staleClip[slot] = true
            }
        }
        resync(keeping: true, recountingBeats: recountBeats)
        // Acknowledged at the chunk's end, not here: until then the main thread keeps the
        // previous box, from which a launched clip fades out what it played — on a stop, seek,
        // jump, wrap, nudge, tempo change or swap (`playedBox`).
        playedBox = previous
        unacknowledged = snapshot.generation
        return true
    }

    /// The end of every chunk: the box the snapshot replaced is let go of first, then the snapshot
    /// is acknowledged, so the main thread may free that box. A `swapped` flag the chunk did not
    /// read lapses with it: the box it fades out from is gone.
    private func settleSnapshot() {
        playedBox = nil
        if anyDeleted {
            anyDeleted = false
            for lane in current?.snapshot.audioLanes ?? [] where lane.slot >= 0 && lane.slot < slotCapacity {
                guard let clip = sessions[lane.slot].clip, !lane.loops.contains(where: { $0.clip == clip }) else { continue }
                sessions[lane.slot].clip = nil
                report(lane.slot, clip, .stopped)
            }
        }
        if anySwapped {
            swapped.update(repeating: false, count: slotCapacity)
            anySwapped = false
        }
        if let generation = unacknowledged {
            acknowledged.store(generation, ordering: .releasing)
            unacknowledged = nil
        }
    }

    /// The loop `clip` played on `lane`'s slot before this chunk's snapshot, from the box it played
    /// from; nil when that box had none (nothing played) or no box was replaced this chunk.
    private func playedLoop(of lane: EngineSnapshot.AudioLane, clip: ClipID) -> EngineSnapshot.AudioLoop? {
        guard let was = playedBox?.takeUnretainedValue().snapshot else { return nil }
        for old in was.audioLanes where old.slot == lane.slot && old.track == lane.track {
            return old.loops.first { $0.clip == clip }
        }
        return nil
    }

    /// Each delay line the new box brings takes over what the previous box's line at its place
    /// holds (`CompensationLines.takeOver`). Its own function, so every reference it reads of the
    /// previous box is let go of when it returns, before `settleSnapshot` acknowledges the new one.
    @inline(never)
    private func takeOverLines(into box: SnapshotBox, from previous: SnapshotBox) {
        guard box !== previous else { return }
        box.lines.takeOver(from: previous.lines)
        // A wait that changes while playing: the switches the new box brings, on the one clock.
        let need = box.lines.arm(after: previous.lines, holding: !crossover.isIdle)
        if need >= 0 { crossover.hold(atLeast: need) }
        // Every change still holding was undone before anyone heard it.
        if !crossover.isIdle, !box.lines.hasLiveSwitch { crossover.end() }
        if crossover.isIdle { box.lines.markSettled() }
    }

    /// A lane's wait at one place: its line as it is, or — while a change of waits crosses over —
    /// its switch there (`PathSwitch.render`).
    private func waitIn(_ line: DelayLine?, _ change: PathSwitch?, frames: Int,
                        left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        if let change, !crossover.isIdle {
            change.render(left: left, right: right, frames: frames, window: crossover.window(frames: frames),
                          curve: crossoverCurve, scratchLeft: switchLeft, scratchRight: switchRight)
        } else {
            line?.process(left: left, right: right, frames: frames)
        }
    }

    /// A chain of inserts on a pair: as it is, or — while an insert arrives, leaves, is replaced or
    /// changes its place and the crossover runs — its program, whose slots cross over (`ChainStep`).
    private func runChain(_ inserts: [any HostedProcessor], _ program: [ChainStep]?, frames: Int,
                          left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        guard let program, !crossover.isIdle else {
            for effect in inserts { effect.process(frames: frames, left: left, right: right) }
            return
        }
        let window = crossover.window(frames: frames)
        for step in program {
            switch step {
            case .unit(let effect):
                effect.process(frames: frames, left: left, right: right)
            case .slot(let slot):
                slot.render(left: left, right: right, frames: frames, window: window, curve: crossoverCurve,
                            scratchLeft: switchLeft, scratchRight: switchRight)
            }
        }
    }

    /// A new tempo keeps the song where it is: bar 33 stays bar 33, only the time to the next
    /// beat changes, so the playhead moves to the new tempo's sample for that position. Rounded
    /// DOWN: an event the old tempo had not reached then still lies ahead of the playhead —
    /// rounded to the nearest sample, a note-off due on this very sample could be passed and the
    /// note hung (ultra-audit A10). Each audio lane's fade-out then reads where the old tempo had
    /// it, so the moved audio crossfades instead of ticking. Returns whether the beat and clock
    /// counters need counting again, which only a new time signature asks for.
    private func followTempo(from old: SnapshotBox, to snapshot: EngineSnapshot) -> Bool {
        let was = old.snapshot
        let signatureChanged = was.meter != snapshot.meter
        guard was.time != snapshot.time, playhead > 0 else {
            keepHeldRegions(from: was, to: snapshot)
            return signatureChanged
        }
        let before = playhead
        let seconds = snapshot.time.tempoMap.seconds(atPosition: was.time.position(atSample: before))
        guard seconds.isFinite else { return signatureChanged }
        playhead = Swift.max(0, Int64((seconds * snapshot.time.sampleRate).rounded(.down)))
        position.store(playhead, ordering: .releasing)
        for (index, lane) in snapshot.audioLanes.enumerated() where index < Self.smoothedAudioTracks {
            // Nothing found below means nothing played: reading `before` against the new
            // regions would sound audio the old tempo never reached (A10 review, A).
            remapFade[index] = Self.nothingToFade
            let held = heldRegion[index]
            heldRegion[index] = -1
            guard let same = was.audioLanes.first(where: { $0.track == lane.track }) else { continue }
            // The slot's session is this track's only while the slot was this track's; a slot
            // handed over is reset after this, and plays its regions (A10 review, D).
            if lane.slot >= 0, lane.slot < slotCapacity, owners[lane.slot] == lane.track, sessions[lane.slot].overrides {
                // A launched clip fades out from the box it played from, in that box's time
                // (`playedAt`): its pass, its length and its stretch are the old tempo's.
                continue
            }
            // A region starts on a tick too; the same region is the same index, since a tempo
            // change moves regions but never reorders or adds them.
            guard same.regions.count == lane.regions.count else { continue }
            var sounding = 0, first = -1
            for (i, region) in same.regions.enumerated() {
                let shift = i == held ? heldShift[index] : 0
                guard region.startSample + shift <= before, region.endSample + shift > before else { continue }
                sounding += 1
                if first < 0 {
                    first = i
                    remapFade[index] = before + lane.regions[i].startSample - (region.startSample + shift)
                }
            }
            // One region sounding: it reads on from where it was in its file, under the new tempo
            // as under the old, and nothing on the lane fades. Two at once crossfade as before.
            if sounding == 1 {
                let shift = first == held ? heldShift[index] : 0
                heldRegion[index] = first
                heldShift[index] = playhead - before + same.regions[first].startSample + shift - lane.regions[first].startSample
                remapFade[index] = Self.readsOn
            }
        }
        remapped = true
        return signatureChanged
    }

    /// Render thread: a region the new snapshot plays at another gain than the last one — the same
    /// file, the same frames, at the same place in its lane — glides there from the level it is
    /// playing at now, if it sounds at the playhead. Every other gain change takes effect at once:
    /// nothing hears it step.
    private func followRegionGains(from was: EngineSnapshot, to snapshot: EngineSnapshot) {
        for index in 0..<Self.smoothedAudioTracks {
            guard index < snapshot.audioLanes.count, index < was.audioLanes.count,
                  snapshot.audioLanes[index].track == was.audioLanes[index].track,
                  snapshot.audioLanes[index].regions.count == was.audioLanes[index].regions.count else {
                regionGainRegion[index] = -1
                continue
            }
            let old = was.audioLanes[index].regions, new = snapshot.audioLanes[index].regions
            let gliding = regionGainRegion[index]
            var found = -1
            for i in new.indices {
                let a = old[i], b = new[i]
                guard a.buffer === b.buffer, a.offset == b.offset, a.length == b.length, a.step == b.step else { continue }
                if i == gliding, b.envelope.gain == regionGainTo[index] { found = i; continue }
                guard a.envelope.gain != b.envelope.gain else { continue }
                let shift = i == heldRegion[index] ? heldShift[index] : 0
                guard b.startSample + shift <= playhead, b.endSample + shift > playhead else { continue }
                regionGainFrom[index] = i == gliding ? regionGain(index, at: playhead) : a.envelope.gain
                regionGainTo[index] = b.envelope.gain
                regionGainStart[index] = playhead
                found = i
                break
            }
            regionGainRegion[index] = found
        }
    }

    /// The gain the gliding region of lane `index` plays at on output sample `sample`. Before the
    /// glide began (a jump back) it is the new gain.
    @inline(__always)
    private func regionGain(_ index: Int, at sample: Int64) -> Float {
        let since = sample - regionGainStart[index]
        guard since >= 0, since < regionGainGlide else { return regionGainTo[index] }
        let t = Float(since) / Float(regionGainGlide)
        return regionGainFrom[index] + (regionGainTo[index] - regionGainFrom[index]) * t
    }

    /// Render thread: every region read on across a tempo change goes back to its place.
    private func releaseHeldRegions() {
        heldRegion.update(repeating: -1, count: Self.smoothedAudioTracks)
    }

    /// A snapshot that keeps the tempo keeps a lane's held region only while it is the same region
    /// at the same place: an edit that moves, trims or replaces it, or one before it, puts the lane
    /// back on the grid.
    private func keepHeldRegions(from was: EngineSnapshot, to snapshot: EngineSnapshot) {
        for index in 0..<Self.smoothedAudioTracks where heldRegion[index] >= 0 {
            let held = heldRegion[index]
            guard index < snapshot.audioLanes.count, index < was.audioLanes.count,
                  snapshot.audioLanes[index].track == was.audioLanes[index].track,
                  held < snapshot.audioLanes[index].regions.count, held < was.audioLanes[index].regions.count else {
                heldRegion[index] = -1
                continue
            }
            let a = was.audioLanes[index].regions[held], b = snapshot.audioLanes[index].regions[held]
            if a.buffer !== b.buffer || a.startSample != b.startSample || a.endSample != b.endSample
                || a.offset != b.offset || a.length != b.length || a.step != b.step {
                heldRegion[index] = -1
            }
        }
    }

    private func playLiveEvents() {
        while let event = live.pop() {
            if case let .expression(slot, pitch, owner, expression) = event {
                kernel(slot, deviceIndices[slot])?.applyLiveNoteExpression(expression, pitch: pitch, owner: owner)
                continue
            }
            if case let .resetSource(source, disconnected) = event {
                if disconnected, let snapshot = current?.snapshot {
                    for lane in snapshot.lanes {
                        if lane.device == .synth {
                            let reset = soundingNotes.disconnectSynth(lane.slot, source: source)
                            guard reset.pedal || reset.otherPedal || reset.wheel || reset.modulation,
                                  let instrument = kernel(lane.slot, lane.builtInIndex) else { continue }
                            // The router already released this port's keys. A channel reset
                            // here would disturb held notes and controllers of surviving ports.
                            if reset.pedal { instrument.receive(status: 0xB0, 64, 0) }
                            if reset.otherPedal { instrument.releasePedalledSource(source) }
                            if reset.wheel { instrument.receive(status: 0xE0, 0, 64) }
                            if reset.modulation { instrument.receive(status: 0xB0, 1, 0) }
                            // MIDI out has a single pedal per channel. Only mirror actual
                            // controller changes, never a selective voice release.
                            if lane.slot == noteOutHeard {
                                if reset.pedal { sendNote(0xB0, 64, 0) }
                                if reset.wheel { sendNote(0xE0, 0, 64) }
                                if reset.modulation { sendNote(0xB0, 1, 0) }
                            }
                            continue
                        }
                        guard lane.device == .plugin, let unit = lane.unit else { continue }
                        let identity = ObjectIdentifier(unit)
                        if soundingNotes.releaseHostedPedal(lane.slot, source: source, unit: identity) {
                            unit.control(status: 0xB0, 64, 0, offset: 0)
                        }
                        if soundingNotes.releaseHosted(.wheel, lane.slot, source: source, unit: identity) {
                            unit.control(status: 0xE0, 0, 64, offset: 0)
                        }
                        if soundingNotes.releaseHosted(.modulation, lane.slot, source: source, unit: identity) {
                            unit.control(status: 0xB0, 1, 0, offset: 0)
                        }
                        if soundingNotes.releaseHosted(.pressure, lane.slot, source: source, unit: identity) {
                            unit.control(status: 0xD0, 0, 0, offset: 0)
                        }
                    }
                }
                for slot in 0..<slotCapacity where devices[slot] == .sampler {
                    sampleTargets[slot]?.resetVideoPadSource(source)
                }
                continue
            }
            guard case let .midi(slot, status, pitch, value, owner, source) = event else { continue }
            let kind = status & 0xF0
            let released = kind == 0x80 || (kind == 0x90 && value == 0)
            // A key that reached the instrument itself before its track began to arpeggiate: its
            // release goes to the instrument and the note out too, or that note sounds on.
            let reachedDirectly = released && soundingNotes.isLive(slot, pitch)
            let arpeggiated = arps.isOn(slot) && (kind == 0x80 || kind == 0x90) && !reachedDirectly
            // A note played after Stop is new sound, not a tail: its lane's mix follows the playhead
            // again instead of the gains where the song stopped (review 2026-10-23) — that lane
            // only, so the other lanes' and the returns' tails keep theirs.
            if kind == 0x90 && value > 0, stoppedAt != nil { liveSinceStop[slot] = true }
            // What a key holds live, for a move while the song plays on. A release counts always,
            // also on a track that arpeggiates, so a key let go there leaves no stale pitch.
            if released { soundingNotes.liveUp(slot, pitch) }
            if kind == 0xB0, pitch == 123 || pitch == 120 { soundingNotes.liveCleared(slot) }
            if kind == 0xE0 { soundingNotes.setSequencerBent(slot, false) }
            if devices[slot] == .synth {
                if kind == 0xE0 {
                    let centred = pitch == 0 && value == 64
                    soundingNotes.synthBend(slot, source: centred ? nil : source)
                } else if kind == 0xB0, !soundingNotes.synthControl(slot, number: pitch, value: value, source: source) {
                    kernel(slot, deviceIndices[slot])?.releasePedalledSource(source)
                    continue
                }
            } else if kind == 0xB0, pitch == 64 {
                soundingNotes.setLivePedal(slot, down: value >= 64)
            }
            if slot == noteOutHeard, !arpeggiated, kind == 0x80 || kind == 0x90 || kind == 0xB0 || kind == 0xE0 {
                sendNote(kind, pitch, value)
            }
            // A track that arpeggiates takes its keys into the phrase; the steps play the instrument
            // (and the note out) at their samples. All notes off ends the phrase and passes on.
            if arps.isOn(slot) {
                if kind == 0x90 && value > 0 {
                    arps.press(slot, pitch: pitch, velocity: value)
                    continue
                }
                if released {
                    arps.release(slot, pitch: pitch)
                    if !reachedDirectly { continue }
                }
                if kind == 0xB0, pitch == 123 || pitch == 120 { stopArpNote(slot, arps.clear(slot), offset: 0) }
            }
            // Only a key that really reaches the instrument: an arpeggiated one went into the phrase.
            if kind == 0x90 && value > 0 { soundingNotes.liveDown(slot, pitch) }
            guard devices[slot] == .plugin else {
                if devices[slot] == .sampler,
                   sampleTargets[slot]?.receiveVideoPad(source: source, status: status, pitch, value, owner: owner) == true {
                    continue
                }
                playLive(slot, kind: kind, pitch, value, owner: owner, source: source)
                continue
            }
            guard let unit = current?.snapshot.lanes.first(where: { $0.slot == slot })?.unit else { continue }
            let on = kind == 0x90 && value > 0
            let off = kind == 0x80 || (kind == 0x90 && value == 0)
            // 123 all notes off releases; 120 all sound off (panic) silences at once.
            let allOff = kind == 0xB0 && (pitch == 123 || pitch == 120)
            if on { unit.noteOn(pitch: pitch, velocity: value, offset: 0) }
            if off { unit.noteOff(pitch: pitch, offset: 0) }
            // Every controller reaches the plugin as played — the mod wheel, expression, the pedal —
            // as a host passes them (S-16b), and so do channel pressure, poly pressure and a
            // program change (AUH-5d): `control` sends the two-byte ones with one data byte.
            let passed = kind == 0xE0 || kind == 0xB0 || kind == 0xD0 || kind == 0xC0 || kind == 0xA0
            let writer = SoundingNotes.Writer(source: source, unit: ObjectIdentifier(unit))
            if kind == 0xE0 {
                soundingNotes.setHosted(.wheel, slot, pitch == 0 && value == 64 ? nil : writer)
            } else if kind == 0xD0 {
                soundingNotes.setHosted(.pressure, slot, pitch == 0 ? nil : writer)
            } else if kind == 0xB0, pitch == 1 {
                soundingNotes.setHosted(.modulation, slot, value == 0 ? nil : writer)
            } else if kind == 0xB0, pitch == 64, value >= 64 {
                soundingNotes.setHostedPedal(slot, source: source, unit: writer.unit)
            } else if allOff || (kind == 0xB0 && pitch == 121) {
                soundingNotes.setLivePedal(slot, down: false)
                soundingNotes.setHosted(.wheel, slot, nil)
                if !allOff {
                    soundingNotes.setHosted(.modulation, slot, nil)
                    soundingNotes.setHosted(.pressure, slot, nil)
                }
            }
            if allOff { unit.allNotesOff(offset: 0) } else if passed { unit.control(status: status, pitch, value, offset: 0) }
        }
    }

    /// A note or controller played live, to a slot's built-in device, as bytes; a note-on at
    /// velocity 0 is a note-off. The kernel decides what it hears: the synth every controller and
    /// the wheel, the sampler all notes off (123) and all sound off (120), the kit only 120.
    private func playLive(_ slot: Int, kind: UInt8, _ pitch: UInt8, _ value: UInt8, owner: UInt64, source: UInt8) {
        guard let builtIn = kernel(slot, deviceIndices[slot]) else { return }
        if kind == 0x90 && value > 0 { builtIn.liveNoteOn(pitch: pitch, velocity: value, owner: owner) }
        if kind == 0x80 || (kind == 0x90 && value == 0) { builtIn.liveNoteOff(pitch: pitch, source: source) }
        if kind == 0xE0 || kind == 0xB0 { builtIn.receive(status: kind, pitch, value) }
    }

    /// Points every cursor and the beat counter at the playhead. `keeping` leaves alone what a
    /// new snapshot did not change: a slot not marked `stale` keeps its cursors, which still
    /// point at its next event — recounted from a rounded sample after a tempo change, they could
    /// pass a note-off that has not played or play an event twice (A10) — and the beat and clock
    /// counters keep their ticks unless `recountingBeats`.
    private func resync(keeping: Bool = false, recountingBeats: Bool = true) {
        guard let snapshot = current?.snapshot else { return }
        let tick = snapshot.time.tick(atSample: playhead)
        for lane in snapshot.lanes where !keeping || stale[lane.slot] {
            // The playhead's tick is rounded down: skip events of that tick that already played.
            var cursor = PlaybackPlan.firstIndex(in: lane.events, atOrAfter: tick)
            while cursor < lane.events.count,
                  snapshot.time.sample(at: lane.events[cursor].tick, nudge: lane.events[cursor].nudge) < playhead { cursor += 1 }
            cursors[lane.slot] = cursor
        }
        if !keeping || recountingBeats {
            var beat = snapshot.meter.beatStart(at: tick)
            if snapshot.time.sample(at: beat) < playhead { beat += snapshot.meter.ticksPerBeat(at: beat) }
            nextBeat = beat
        }
        automationNext = playhead
        unitAutomationPrimed = false
        // A playing clip keeps its loop phase from where it was launched.
        for lane in snapshot.lanes where !keeping || staleClip[lane.slot] {
            var session = sessions[lane.slot]
            guard session.index >= 0, session.index < lane.clips.count else { continue }
            let clip = lane.clips[session.index]
            let length = Swift.max(clip.length, 1)
            let since = tick - session.launchTick
            let passes = since >= 0 ? since / length : -((-since + length - 1) / length)
            session.base = session.launchTick + passes * length
            var cursor = PlaybackPlan.firstIndex(in: clip.events, atOrAfter: tick - session.base)
            while cursor < clip.events.count,
                  snapshot.time.sample(at: session.base + clip.events[cursor].tick, nudge: clip.events[cursor].nudge) < playhead { cursor += 1 }
            // Seeking past the final event leaves silence until the next pass.
            if cursor == clip.events.count && !clip.events.isEmpty {
                session.base += length
                cursor = 0
            }
            session.cursor = cursor
            sessions[lane.slot] = session
        }
        guard !keeping || recountingBeats else { return }
        let clockTicks = MusicalTime.ticksPerQuarter / Self.clocksPerQuarter
        var clock = ((tick + clockTicks - 1) / clockTicks) * clockTicks
        if snapshot.time.sample(at: clock) < playhead { clock += clockTicks }
        nextClock = clock
    }

    /// One slot stays free for Stop. A locate also needs room for Continue and its first tick.
    @discardableResult
    private func emit(_ status: UInt8, _ data1: UInt8 = 0, _ data2: UInt8 = 0,
                      at offset: Int = 0, reserving slots: Int = 1) -> Bool {
        clockOut.push(TimedMIDIMessage(hostTime: callHostTime, frame: chunkStart + offset,
                                       status: status, data1: data1, data2: data2,
                                       clockGeneration: renderedClockGeneration), reserving: slots)
    }

    /// One channel message of the `noteOut` slot, at its frame in this chunk. One the ring has no
    /// room for is dropped and told to the sender (render audit 2026-11-25, B4).
    private func sendNote(_ status: UInt8, _ data1: UInt8, _ data2: UInt8, at offset: Int = 0) {
        let message = TimedMIDIMessage(hostTime: callHostTime, frame: chunkStart + offset,
                                       status: status, data1: data1 & 0x7F, data2: data2 & 0x7F)
        if status == 0x90 && data2 > 0 || status == 0xB0 && data1 == 64 && data2 >= 64 {
            noteOutNeedsRelease = true
        } else if status == 0xB0 && (data1 == 123 || data1 == 120) {
            noteOutNeedsRelease = false
        }
        if !noteOut.push(message) { noteOutDropped.store(true, ordering: .releasing) }
    }

    /// Whether a note-out message was dropped since the last call. Any thread; the sender that
    /// drains `noteOut` asks after each drain and then ends every note it sent.
    public func takeNoteOutDropped() -> Bool {
        noteOutDropped.exchange(false, ordering: .acquiringAndReleasing)
    }

    /// Start from the top, or stop · song position · continue from anywhere else, so a device
    /// following the clock lands on the same sixteenth.
    private func sendTransport(playing: Bool, sought: Bool, continuing: Bool) {
        if !playing {
            clockNeedsResume = false
            if continuing { emit(0xFC, reserving: 0) }
            return
        }
        guard playing, !continuing || sought else { return }
        if !continuing, playhead == 0 {
            clockNeedsResume = !emit(0xFA, reserving: 2)
            return
        }
        if continuing { emit(0xFC, reserving: 0) }
        // SPP can address only a sixteenth. Firing Continue at an intervening clock
        // would put the receiver up to five clocks behind. sendClocks queues SPP,
        // Continue and the first clock at the same sample, including an exact seek.
        clockNeedsResume = true
    }

    private func sendClockLocation(tick: Tick, offset: Int) -> Bool {
        let sixteenth = tick / (MusicalTime.ticksPerQuarter / 4)
        // SPP is 14-bit. Wait until a loop or seek lands in range, never start a
        // follower at bar 1024 while this song is somewhere else.
        guard tick >= 0, sixteenth <= 0x3FFF else { return false }
        guard emit(0xF2, UInt8(sixteenth & 0x7F), UInt8(sixteenth >> 7), at: offset, reserving: 3)
        else { return false }
        // This is the ring's only producer; a reader can only increase the space just reserved.
        return emit(0xFB, at: offset)
    }

    /// MTC's transport, before `wasPlaying` moves on: a full frame of where the song stands at a
    /// start, a locate (a seek, a jump, the loop's wrap), a stop, and when MTC out is switched on
    /// or its rate or start changes. True when quarter frames may follow the accepted position.
    private func sendTimecodeTransport(playing: Bool, sought: Bool) -> Bool {
        let setting = timecodeSetting.load(ordering: .relaxed)
        guard setting >= 0, let rate = MTCRate(rawValue: Int(setting & 3)) else {
            timecodeWasOn = false
            timecodeNeedsLocate = false
            return false
        }
        let changed = timecode.configure(rate: rate, startFrames: setting >> 2) || !timecodeWasOn
        timecodeWasOn = true
        let starting = playing && !wasPlaying, stopping = wasPlaying && !playing
        guard changed || sought || starting || stopping || timecodeNeedsLocate else { return true }
        timecode.locate()
        // Recompute the label on each attempt: playback, a newer seek or a new rate can
        // supersede the failed locate. Resume quarter frames only after this position is queued.
        timecodeNeedsLocate = !timecode.sendFullFrame(atSample: playhead, into: timecodeOut,
                                                      hostTime: callHostTime, frame: chunkStart)
        return !timecodeNeedsLocate
    }

    /// Times every clock due before `blockEnd`, or only counts past them while clock out is off.
    private func sendClocks(_ snapshot: EngineSnapshot, blockEnd: Int64, emitting: Bool) {
        let clockTicks = MusicalTime.ticksPerQuarter / Self.clocksPerQuarter
        while true {
            let sample = snapshot.time.sample(at: nextClock)
            guard sample < blockEnd else { break }
            if emitting {
                let offset = Int(Swift.max(sample - playhead, 0))
                if clockNeedsResume, nextClock.isMultiple(of: MusicalTime.ticksPerQuarter / 4) {
                    clockNeedsResume = !sendClockLocation(tick: nextClock, offset: offset)
                }
                if !clockNeedsResume { emit(0xF8, at: offset) }
            }
            nextClock += clockTicks
        }
    }

    private func releaseAllNotes() {
        for slot in 0..<slotCapacity { releaseBuiltIns(slot) }
        if let snapshot = current?.snapshot {
            for lane in snapshot.lanes { sweepUnit(of: lane, offset: 0) }
        }
    }

    /// A seek, a jump or the loop's wrap while the song plays on. In a slot where a key is held
    /// live, the sequencer ends only the notes it started, each with its own note-off on this
    /// sample, as a note's own end does; the key sounds on. Every other slot is swept as by
    /// `releaseAllNotes()`, and so is a slot where that would not be enough: the sequencer moved
    /// a controller there, the live pedal holds a sequenced note, or the track arpeggiates.
    private func releaseNotesAfterMove(wrapping: Bool) {
        guard let snapshot = current?.snapshot else {
            releaseAllNotes()
            return
        }
        for lane in snapshot.lanes {
            // A channel-wide reset beside the next chord's attacks can silence that whole
            // chord in a plug-in. With tracked keys, release the previous notes at this exact
            // frame, before the next attacks. Keep the panic for Stop, lost events and
            // controller states where those releases cannot account for every sounding voice.
            let releaseHostedKeys = wrapping && lane.unit != nil && !arps.isOn(lane.slot)
                && soundingNotes.canReleaseKeysAtWrap(lane.slot)
            if releaseHostedKeys || keepsLiveNotes(lane.slot) {
                let owed = soundingNotes.owed(lane.slot)
                payOwed(owed.low, from: 0, on: lane)
                payOwed(owed.high, from: 64, on: lane)
            } else {
                sweepUnit(of: lane, offset: 0)
            }
        }
        for slot in 0..<slotCapacity where !keepsLiveNotes(slot) {
            if !releasedPadScore(slot) { releaseBuiltIns(slot) }
        }
    }

    private func keepsLiveNotes(_ slot: Int) -> Bool {
        soundingNotes.keepsLiveNotes(slot) && !arps.isOn(slot)
    }

    /// A note-off for every pitch set in `word`, pitch `base` + bit, through `play` as the
    /// sequencer's own note-off.
    private func payOwed(_ word: UInt64, from base: UInt8, on lane: EngineSnapshot.Lane) {
        var rest = word
        while rest != 0 {
            let bit = rest.trailingZeroBitCount
            rest &= rest - 1
            play(PlaybackPlan.NoteEvent(tick: 0, pitch: base &+ UInt8(truncatingIfNeeded: bit), kind: .noteOff),
                 on: lane, offset: 0)
        }
    }

    /// Every hosted unit renders every block, playing or not, so its notes ring out and its own
    /// clock never skips.
    /// Tells every hosted unit of the snapshot where the song is at this chunk's first sample,
    /// before any of them renders it: a tempo-synced effect or an arpeggiator in an Audio Unit
    /// otherwise runs at a tempo of its own and ignores Play and Stop (audit 2026-10-23). While
    /// stopped it is where Play starts.
    private func follow(_ snapshot: EngineSnapshot, playing: Bool, changed: Bool) {
        let quarter = Double(MusicalTime.ticksPerQuarter)
        let raw = snapshot.time.position(atSample: playhead)
        let position = raw.isFinite ? Swift.min(Swift.max(raw, 0), Double(MusicalTime.maximumTick)) : 0
        let signature = snapshot.meter.signature(at: Tick(position))
        var toNextBeat = 0
        if playing {
            // The next whole beat in the unit the host's beat and tempo count — the quarter note
            // — not the signature's beat: in 6/8 that is an eighth (review 2026-10-23).
            let next = Tick((position / quarter).rounded(.up) * quarter)
            toNextBeat = Int(Swift.max(0, snapshot.time.sample(at: next) - playhead))
        }
        // The song loop, while it runs, as the cycle a looper or an arpeggiator in a unit follows:
        // the word `setLoop` stored, in beats — no snapshot time involved.
        let packed = loopRange.load(ordering: .relaxed)
        let cycle = packed == 0 ? (start: 0.0, end: 0.0)
            : (start: Double(packed >> 32) / quarter, end: Double(packed & 0xFFFF_FFFF) / quarter)
        let transport = HostTransport(isPlaying: playing, changed: changed, tempo: snapshot.time.tempoMap.bpm(at: Tick(position)),
                                      numerator: signature.numerator, denominator: signature.denominator,
                                      beat: position / quarter,
                                      downbeat: Double(snapshot.meter.barStart(at: Tick(position))) / quarter,
                                      samplesToNextBeat: toNextBeat, sample: Double(playhead),
                                      cycleStart: cycle.start, cycleEnd: cycle.end)
        // And in which key: a harmonizer's choir styles sing in it (VOX). The effect takes only a change.
        let key = snapshot.key
        for lane in snapshot.lanes {
            lane.unit?.follow(transport)
            for effect in lane.inserts {
                effect.follow(transport)
                effect.follow(key: key)
            }
        }
        for lane in snapshot.audioLanes {
            for effect in lane.inserts {
                effect.follow(transport)
                effect.follow(key: key)
            }
        }
        for lane in snapshot.returns {
            for effect in lane.inserts {
                effect.follow(transport)
                effect.follow(key: key)
            }
        }
        for effect in snapshot.masterEffects {
            effect.follow(transport)
            effect.follow(key: key)
        }
        // An insert that leaves or is replaced plays on under the crossover: it keeps time too.
        if !crossover.isIdle, let lines = current?.lines {
            for change in lines.switches { change.followOld(transport, key: key) }
        }
    }

    private func renderUnits(frames: Int) {
        guard let snapshot = current?.snapshot else { return }
        for lane in snapshot.lanes {
            lane.unit?.render(frames: frames, left: bus(lane.slot, busLeft), right: bus(lane.slot, busRight),
                              gainLeft: 1, gainRight: 1)
        }
    }

    private func bus(_ slot: Int, _ base: UnsafeMutablePointer<Float>) -> UnsafeMutablePointer<Float> {
        base + slot * Self.maximumFrames
    }

    /// Hands each keyed insert of a chain the sound it hears, for the chain's run that follows.
    private func hand(_ keyed: [EngineSnapshot.KeyTap]) {
        for tap in keyed where tap.slot >= 0 && tap.slot < slotCapacity {
            tap.effect.hear(keyLeft: bus(tap.slot, keyLeft), keyRight: bus(tap.slot, keyRight))
        }
    }

    /// After the chain's run: no insert keeps a pointer into this engine's memory.
    private func takeBack(_ keyed: [EngineSnapshot.KeyTap]) {
        for tap in keyed { tap.effect.hear(keyLeft: nil, keyRight: nil) }
    }

    /// Every lane's bus through its inserts, then into the mix at its gains, then cleared. Runs
    /// for silent lanes too, so an effect's tail rings out after the last note.
    ///
    /// Before the first chain, the bus of every track that keys an insert is copied aside: an
    /// insert hears that track as it played, before its inserts and its fader, whichever of the
    /// two tracks comes first.
    ///
    /// Delay compensation (WS-PDC): the bus waits its `pre` line after the inserts, before the send
    /// taps and the fader, and its `direct` line after the send taps, before the fader — the sends
    /// read the bus before the direct line, so they are mixed first. Without a line the lane plays
    /// as it always did.
    private func mixLanes(frames: Int) {
        guard let box = current else { return }
        let snapshot = box.snapshot
        snapshot.videoPadBus?.latch()
        let lines = box.lines
        // What every keying track plays, before any chain changes or clears a bus.
        for slot in snapshot.keySlots where slot >= 0 && slot < slotCapacity {
            bus(slot, keyLeft).update(from: bus(slot, busLeft), count: frames)
            bus(slot, keyRight).update(from: bus(slot, busRight), count: frames)
        }
        for (index, lane) in snapshot.lanes.enumerated() {
            let (left, right) = pair(lane.output)
            let l = bus(lane.slot, busLeft), r = bus(lane.slot, busRight)
            hand(lane.keyed)
            runChain(lane.inserts, CompensationLines.at(lines.instrumentChains, index), frames: frames, left: l, right: r)
            takeBack(lane.keyed)
            waitIn(CompensationLines.at(lines.instrumentPre, index), CompensationLines.at(lines.instrumentPreSwitches, index),
                   frames: frames, left: l, right: r)
            let held = (mixFrom, mixTo)
            if stoppedAt != nil, lane.slot >= 0, lane.slot < slotCapacity, liveSinceStop[lane.slot] {
                mixFrom = snapshot.time.position(atSample: playhead)
                mixTo = mixFrom
            }
            send(lane.sends, from: lane.slot, frames: frames, left: l, right: r)
            waitIn(CompensationLines.at(lines.instrumentDirect, index),
                   CompensationLines.at(lines.instrumentDirectSwitches, index), frames: frames, left: l, right: r)
            mix(l, r, into: left, right, frames: frames, curve: lane.mix, fixed: (lane.gainLeft, lane.gainRight),
                memory: memory(point: lane.slot), meter: lane.slot, spatial: left == outputs[0] ? lane.slot : -1, object: lane.object)
            (mixFrom, mixTo) = held
            l.update(repeating: 0, count: frames)
            r.update(repeating: 0, count: frames)
        }
    }

    private func forget(point: Int) {
        guard point >= 0, point < mixPoints else { return }
        gainMemory[point * 2] = .nan
        gainMemory[point * 2 + 1] = .nan
        guard point < sendingPoints else { return }
        // A new owner's object starts at its own place, not gliding from the last one's.
        spatializers[point].reset()
        for bus in 0..<Self.returnCapacity {
            let index = (point * Self.returnCapacity + bus) * 2
            sendMemory[index] = .nan
            sendMemory[index + 1] = .nan
        }
    }

    /// A return bus handed to another track, or to none: its level and every send into it start
    /// over, and nothing left in it is heard.
    private func forget(bus: Int) {
        guard bus >= 0, bus < Self.returnCapacity else { return }
        forget(point: sendingPoints + bus)
        for sender in 0..<sendingPoints {
            let index = (sender * Self.returnCapacity + bus) * 2
            sendMemory[index] = .nan
            sendMemory[index + 1] = .nan
        }
        (returnLeft + bus * Self.maximumFrames).update(repeating: 0, count: Self.maximumFrames)
        (returnRight + bus * Self.maximumFrames).update(repeating: 0, count: Self.maximumFrames)
    }

    private func memory(point: Int) -> UnsafeMutablePointer<Float>? {
        point >= 0 && point < mixPoints ? gainMemory + point * 2 : nil
    }

    /// Frames between two evaluations of a moving gain: a bent lane is followed within 1.3 ms.
    static let gainSegment = 64

    /// The most frames between two readings of the Envelope Follower while a route reads it and
    /// the song plays on. Its level changes only when its insert has processed a piece, and a route
    /// reads it once per piece, so the engine then renders in pieces that end on the song's gain
    /// grid (`gainSegment`, counted from the playhead): an export, rendered in long chunks, reads
    /// it at the same points of the song as playback does, at most 1.3 ms behind the sound. A
    /// device buffer that ends between two points adds a reading there. Only a chunk that carries
    /// a fade is longer (`chunkFrames`).
    public static var followerSegment: Int { gainSegment }

    /// Render thread: how many of `most` frames this chunk renders, decided once its transport and
    /// its song are known. All of them, unless a route reads the Envelope Follower: then the chunk
    /// ends on the next point of the song's grid, with two exceptions.
    ///
    /// - The song stands (stopped, paused, counting in). There is no grid to move along, so a chunk
    ///   is a whole segment; cut to the next point it would be the same few frames again and
    ///   again, the whole graph once for each.
    /// - The chunk carries a fade. Leave room for audio fades when possible, and for the fixed
    ///   gain ramps over the chunk that takes a changed song. A chunk runs on to the first point
    ///   of the grid at least `room` frames ahead. An audio fade split by a loop or buffer edge
    ///   continues in the next chunk. The follower is read later there, by two or three segments,
    ///   and by more where clips start one after another inside the chunk. An export and playback still
    ///   end that chunk on the same point, in a device buffer long enough to hold it.
    private func chunkFrames(_ most: Int, playing: Bool, room: Int) -> Int {
        guard let snapshot = current?.snapshot, snapshot.readsFollower else { return most }
        let step = Self.followerSegment
        guard playing else { return Swift.min(most, Swift.max(step, room)) }
        let into = Int(((playhead % Int64(step)) + Int64(step)) % Int64(step))
        var length = step - into
        if length < room { length += (room - length + step - 1) / step * step }
        // A clip that starts or stops inside the chunk fades from its sample on. A longer chunk
        // may reach the next clip's sample, so the lanes are read again until none moves the end.
        var grown = true
        while grown, length < most {
            grown = false
            for lane in snapshot.audioLanes where lane.slot >= 0 && lane.slot < slotCapacity && !sessions[lane.slot].isIdle {
                let due = snapshot.time.sample(at: sessions[lane.slot].pendingTick) - playhead
                guard due < Int64(length) else { continue }
                let end = Int(Swift.max(due, 0)) + Int(Self.regionFadeFrames)
                guard end > length else { continue }
                length += (end - length + step - 1) / step * step
                grown = true
            }
        }
        return Swift.min(most, length)
    }

    /// The song's gain grid at `offset` frames into the chunk: the curve itself at a point of the
    /// grid (`mixSample`), and between two points the straight line between their values — so
    /// every buffer size plays the same line through the same points, and a curve with a corner
    /// between two of them (the master's balance) does not depend on where the device's buffers
    /// fall. Inside the song loop its two ends are points too, and the grid goes no further: no
    /// line aims at a place before the loop's start or after its end, which the loop never plays.
    private func gridGains<Curve: RecordedGainCurve>(at offset: Int, frames: Int, curve: Curve) -> (Float, Float) {
        let step = Int64(Self.gainSegment)
        let sample = mixSample + Int64(offset)
        var below = (sample >= 0 ? sample : sample - step + 1) / step * step
        var above = below + step
        if let loop = mixLoop, sample >= loop.start, sample <= loop.end {
            below = Swift.max(below, loop.start)
            above = Swift.min(above, loop.end)
        }
        // A buffer can straddle a tempo change and the grid can extend past its end.
        // Query absolute sample positions for every nonconstant map. The linear
        // shortcut is exact only at a steady tempo. Recorded edges keep their clock.
        let mapped = (current?.snapshot.time.tempoMap.segments.count ?? 1) > 1
        let recorded = current?.snapshot.rendersRecordedMotion == true && curve.usesRecordedTime
        let gridClock = mapped || recorded ? current?.snapshot.time : nil
        let atBelow = curve.gains(at: gridClock?.position(atSample: below) ?? tick(at: Int(below - mixSample), of: frames))
        guard sample != below, above > below else { return atBelow }
        let atAbove = curve.gains(at: gridClock?.position(atSample: above) ?? tick(at: Int(above - mixSample), of: frames))
        guard sample != above else { return atAbove }
        let t = Float(sample - below) / Float(above - below)
        return (atBelow.0 + (atAbove.0 - atBelow.0) * t, atBelow.1 + (atAbove.1 - atBelow.1) * t)
    }

    /// Where the moving-gain segment that starts `start` frames into the chunk ends: at the next
    /// point of the song's grid or the chunk's end, and — while a jump is being ramped out
    /// (`ramping`) — at the end of the chunk's first `gainSegment` frames.
    private func segmentEnd(from start: Int, frames: Int, ramping: Bool) -> Int {
        let step = Int64(Self.gainSegment)
        let sample = mixSample + Int64(start)
        let below = (sample >= 0 ? sample : sample - step + 1) / step * step
        var end = Swift.min(Int(below + step - mixSample), frames)
        if ramping, start < Self.gainSegment { end = Swift.min(end, Self.gainSegment) }
        return end
    }

    /// The gains a chunk starts from (`memory`) when they lie off the grid line — after a seek, a
    /// loop's wrap, a new snapshot or a body source's jump since the last chunk; nil when they are
    /// on it (under −120 dB off is rounding). They are crossfaded into the line over the chunk's
    /// first `gainSegment` frames (`ramped`), so a jump never steps faster than that; a chunk
    /// shorter than that leaves the rest for the next one.
    private static func offGrid(from previous: (Float, Float)?, to line: (Float, Float)) -> (Float, Float)? {
        guard let previous else { return nil }
        return Swift.abs(previous.0 - line.0) > 1e-6 || Swift.abs(previous.1 - line.1) > 1e-6 ? previous : nil
    }

    /// The gains at the end of a segment: the grid line, crossfaded from the gains the chunk
    /// started from (`held`) while those are still being ramped out — a blend of the two, so never
    /// beyond either: no swell over them, no turn of polarity, whatever the line does meanwhile.
    private static func ramped(_ line: (Float, Float), from held: (Float, Float)?, at end: Int) -> (Float, Float) {
        guard let held else { return line }
        let share = Swift.max(0, 1 - Float(end) / Float(gainSegment))
        return (line.0 + (held.0 - line.0) * share, line.1 + (held.1 - line.1) * share)
    }

    /// Adds a stereo source into a destination at gains that may move. Fixed gains ramp from
    /// where `memory` ended the last chunk; a lane's gains follow the song's 64-frame grid
    /// (`gridGains`), and gains held off it are crossfaded in over 64 frames (`offGrid`), so a curve is
    /// followed and nothing steps. `memory` then holds the end.
    private func mix<Curve: RecordedGainCurve>(_ sourceLeft: UnsafeMutablePointer<Float>, _ sourceRight: UnsafeMutablePointer<Float>,
                                       into left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>,
                                       frames: Int, curve: Curve?, fixed: (Float, Float),
                                       memory: UnsafeMutablePointer<Float>?, meter: Int = -1, spatial: Int = -1,
                                       object: SpatialObjectPath? = nil) {
        if spatial >= 0, spatial < sendingPoints, spatialOn || spatialMix[spatial] > 0 {
            mixSpatial(sourceLeft, sourceRight, into: left, right, frames: frames, curve: curve, fixed: fixed,
                       memory: memory, meter: meter, point: spatial, object: object)
            return
        }
        var previous: (Float, Float)?
        if let memory, memory[0].isFinite, memory[1].isFinite { previous = (memory[0], memory[1]) }
        let startGains = previous
        var last = fixed
        if let curve, mixFrom != mixTo {
            let line = gridGains(at: 0, frames: frames, curve: curve)
            let held = Self.offGrid(from: previous, to: line)
            var from = previous ?? line
            var start = 0
            while start < frames {
                let end = segmentEnd(from: start, frames: frames, ramping: held != nil)
                let to = Self.ramped(gridGains(at: end, frames: frames, curve: curve), from: held, at: end)
                add(sourceLeft + start, sourceRight + start, into: left + start, right + start, frames: end - start,
                    Ramp(left0: from.0, right0: from.1, left1: to.0, right1: to.1))
                from = to
                start = end
            }
            last = from
        } else {
            let target = curve?.gains(at: mixFrom) ?? fixed
            let from = previous ?? target
            add(sourceLeft, sourceRight, into: left, right, frames: frames,
                Ramp(left0: from.0, right0: from.1, left1: target.0, right1: target.1))
            last = target
        }
        if let memory {
            memory[0] = last.0
            memory[1] = last.1
        }
        if meter >= 0 {
            // After the fader: the source's peak at the louder of the gains the chunk ran between.
            let gainLeft = Swift.max(Swift.abs(last.0), Swift.abs(startGains?.0 ?? last.0))
            let gainRight = Swift.max(Swift.abs(last.1), Swift.abs(startGains?.1 ?? last.1))
            meters.record(meter, left: MeterBank.peak(sourceLeft, frames: frames) * gainLeft,
                          right: MeterBank.peak(sourceRight, frames: frames) * gainRight, fall: meterFall)
        }
    }

    /// `mix` for a point heard through its spatializer (Headphone Spatial): the same gains, the
    /// same 64-frame segments and the same memory. The spatializer places the source at its authored
    /// pose or its pan on the horizon. While the switch moves the ordinary and spatial mixes crossfade.
    private func mixSpatial<Curve: RecordedGainCurve>(_ sourceLeft: UnsafeMutablePointer<Float>, _ sourceRight: UnsafeMutablePointer<Float>,
                                              into left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>,
                                              frames: Int, curve: Curve?, fixed: (Float, Float),
                                              memory: UnsafeMutablePointer<Float>?, meter: Int, point: Int, object: SpatialObjectPath?) {
        // Heard from nothing: what the line held from the last time on is not heard again.
        if spatialMix[point] == 0 { spatializers[point].reset() }
        var previous: (Float, Float)?
        if let memory, memory[0].isFinite, memory[1].isFinite { previous = (memory[0], memory[1]) }
        let startGains = previous
        var last = fixed
        // The song-time grid advances even when only the object moves and all gains are fixed.
        if mixFrom != mixTo, curve != nil || object?.isAutomated == true {
            let line = curve.map { gridGains(at: 0, frames: frames, curve: $0) } ?? fixed
            let held = Self.offGrid(from: previous, to: line)
            var from = previous ?? line
            var start = 0
            while start < frames {
                let end = segmentEnd(from: start, frames: frames, ramping: held != nil)
                let gains = curve.map { gridGains(at: end, frames: frames, curve: $0) } ?? fixed
                let to = Self.ramped(gains, from: held, at: end)
                addSpatial(sourceLeft + start, sourceRight + start, into: left + start, right + start,
                           frames: end - start, from: from, to: to, point: point,
                           pose: object.map { headphonePose($0, frame: start) })
                from = to
                start = end
            }
            last = from
        } else {
            let target = curve?.gains(at: mixFrom) ?? fixed
            addSpatial(sourceLeft, sourceRight, into: left, right, frames: frames, from: previous ?? target, to: target,
                       point: point, pose: object?.value(at: mixFrom))
            last = target
        }
        if let memory {
            memory[0] = last.0
            memory[1] = last.1
        }
        if meter >= 0 {
            let gainLeft = Swift.max(Swift.abs(last.0), Swift.abs(startGains?.0 ?? last.0))
            let gainRight = Swift.max(Swift.abs(last.1), Swift.abs(startGains?.1 ?? last.1))
            meters.record(meter, left: MeterBank.peak(sourceLeft, frames: frames) * gainLeft,
                          right: MeterBank.peak(sourceRight, frames: frames) * gainRight, fall: meterFall)
        }
    }

    /// Hold the authored position from the most recent song-grid sample across device callbacks.
    /// A loop starts its own interval. The transport's tempo map includes ramps and tempo changes.
    private func headphonePose(_ path: SpatialObjectPath, frame: Int) -> SpatialPosition {
        guard path.isAutomated, let time = current?.snapshot.time else { return path.value(at: mixFrom) }
        let sample = mixSample + Int64(frame)
        var grid = sample - sample % Int64(Self.gainSegment)
        if let loop = mixLoop, sample >= loop.start, sample <= loop.end { grid = Swift.max(grid, loop.start) }
        return path.value(at: time.position(atSample: grid))
    }

    /// One segment of `mixSpatial`: the object placed at its authored pose or the gains' pan, added at
    /// their level, crossfaded with the stereo mix while `spatialMix` moves.
    private func addSpatial(_ sourceLeft: UnsafeMutablePointer<Float>, _ sourceRight: UnsafeMutablePointer<Float>,
                            into left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>,
                            frames: Int, from: (Float, Float), to: (Float, Float), point: Int, pose: SpatialPosition?) {
        guard frames > 0 else { return }
        let unit = spatializers[point]
        if let pose {
            // The document's radius is normalized to the speaker ring. Within radius 1 this
            // headphone model uses unity distance gain and clear air, like its reference position.
            unit.setPosition(.init(azimuth: pose.azimuth, elevation: pose.elevation, distance: pose.distance))
        } else if to.0 != 0 || to.1 != 0 {
            // With no object, only non-silent gains supply a pan position.
            unit.setPosition(.pan(Self.pan(of: to)))
        } else if from.0 != 0 || from.1 != 0 {
            unit.setPosition(.pan(Self.pan(of: from)))
        }
        unit.process(left: sourceLeft, right: sourceRight, outLeft: spatialLeft, outRight: spatialRight, frames: frames)
        let level0 = Self.centre(from), level1 = Self.centre(to)
        let goal: Float = spatialOn ? 1 : 0
        var wet = spatialMix[point]
        let move = 1 / spatialFadeFrames
        let step = 1 / Float(frames)
        for i in 0..<frames {
            let t = Float(i) * step
            let level = level0 + (level1 - level0) * t
            if wet == 1, goal == 1 {
                left[i] += spatialLeft[i] * level
                right[i] += spatialRight[i] * level
                continue
            }
            wet = goal > wet ? Swift.min(goal, wet + move) : Swift.max(goal, wet - move)
            let dryLeft = from.0 + (to.0 - from.0) * t, dryRight = from.1 + (to.1 - from.1) * t
            left[i] += sourceLeft[i] * dryLeft * (1 - wet) + spatialLeft[i] * level * wet
            right[i] += sourceRight[i] * dryRight * (1 - wet) + spatialRight[i] * level * wet
        }
        spatialMix[point] = wet
    }

    /// The pan (−1 … 1) a pair of constant-power gains plays at; the master's balance moves it too.
    static func pan(of gains: (Float, Float)) -> Double {
        let left = Double(Swift.max(0, gains.0.isFinite ? gains.0 : 0))
        let right = Double(Swift.max(0, gains.1.isFinite ? gains.1 : 0))
        guard left > 0 || right > 0 else { return 0 }
        // To a millionth: a centred pair whose sine and cosine differ in their last bit is centred.
        let pan = (Foundation.atan2(right, left) / (Double.pi / 4) - 1) * 1_000_000
        return Swift.min(1, Swift.max(-1, pan.rounded() / 1_000_000))
    }

    /// The level a centred source plays at in each side for the same constant-power gains.
    static func centre(_ gains: (Float, Float)) -> Float {
        let level = ((gains.0 * gains.0 + gains.1 * gains.1) * 0.5).squareRoot()
        return level.isFinite ? level : 0
    }

    /// The song position `offset` frames into the chunk being mixed — on either side of it too,
    /// for the grid points around a chunk's ends (exact at a steady tempo, as across the chunk).
    private func tick(at offset: Int, of frames: Int) -> Double {
        guard frames > 0 else { return mixFrom }
        return mixFrom + (mixTo - mixFrom) * Double(offset) / Double(frames)
    }

    /// Adds a stereo source into a stereo destination, gains moving straight from start to end
    /// over the chunk — no step, so a fader ride never clicks.
    private func add(_ sourceLeft: UnsafeMutablePointer<Float>, _ sourceRight: UnsafeMutablePointer<Float>,
                     into left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>,
                     frames: Int, _ ramp: Ramp) {
        if ramp.isFlat {
            for i in 0..<frames {
                left[i] += sourceLeft[i] * ramp.left0
                right[i] += sourceRight[i] * ramp.right0
            }
            return
        }
        let step = 1 / Float(Swift.max(frames, 1))
        for i in 0..<frames {
            let t = Float(i) * step
            left[i] += sourceLeft[i] * (ramp.left0 + (ramp.left1 - ramp.left0) * t)
            right[i] += sourceRight[i] * (ramp.right0 + (ramp.right1 - ramp.right0) * t)
        }
    }

    /// Moves each automated unit parameter towards its lane's value at `tick`, gliding over one
    /// automation step. A value the lane held since the last step is not sent again, except
    /// after a seek or a new snapshot, when every lane is sent once.
    private func applyUnitAutomation(_ snapshot: EngineSnapshot, at tick: Double, offset: Int) {
        guard !snapshot.unitAutomation.isEmpty else { return }
        let ramp = Int(Self.automationStep)
        for automation in snapshot.unitAutomation {
            guard let value = automation.value(at: tick) else { continue }
            if unitAutomationPrimed, automation.value(at: unitAutomationTick) == value { continue }
            automation.unit.schedule(address: automation.address, value: value, offset: offset, ramp: ramp)
            // The one it replaces is what is heard while the crossover holds.
            if !crossover.isIdle, let lines = current?.lines {
                for change in lines.switches {
                    change.moveOld(beside: automation.unit, address: automation.address, value: value, offset: offset, ramp: ramp)
                }
            }
        }
        unitAutomationTick = tick
        unitAutomationPrimed = true
    }

    /// Sets each automated parameter of a lane's device to its lane's value at `tick`. The lanes
    /// address the lane's own device: the snapshot builds them from that device's table.
    private func applyPatchAutomation(_ snapshot: EngineSnapshot, at tick: Double) {
        for lane in snapshot.lanes where !lane.patchLanes.isEmpty {
            guard let builtIn = kernel(lane.slot, lane.builtInIndex), lane.builtInIndex < lane.values.count else { continue }
            // A lane without a value at `tick` plays the track's own setting.
            let values = lane.values[lane.builtInIndex]
            // A value that routes also move is set by `applyPatchModulation`, lane included —
            // setting the bare lane value here would undo the route until the next chunk.
            for automation in lane.patchLanes where automation.index < values.count
                && !lane.patchRoutes.contains(where: { $0.index == automation.index }) {
                builtIn.setParameter(automation.index, automation.value(atPosition: tick).map { Float($0) } ?? values[automation.index])
            }
            builtIn.commitParameters()
        }
    }

    /// Sets each routed value of a lane's built-in instrument to its base — the lane's value at
    /// `tick` while playing, else the track's own — moved by its routes. Only a changed value is
    /// set, so a quiet source costs nothing and a held patch is never rebuilt for nothing.
    private func applyPatchModulation(_ snapshot: EngineSnapshot, at tick: Double, playing: Bool) {
        for lane in snapshot.lanes where !lane.patchRoutes.isEmpty {
            guard let builtIn = kernel(lane.slot, lane.builtInIndex), lane.builtInIndex < lane.values.count else { continue }
            let values = lane.values[lane.builtInIndex]
            var changed = false
            for modulation in lane.patchRoutes where modulation.index < values.count {
                let stored = Double(values[modulation.index])
                let base = playing ? (modulation.lane?.value(atPosition: tick) ?? stored) : stored
                let value = Float(modulation.routes.value(base, at: playing ? tick : nil))
                guard value.isFinite, builtIn.parameter(modulation.index) != value else { continue }
                builtIn.setParameter(modulation.index, value)
                changed = true
            }
            if changed { builtIn.commitParameters() }
        }
    }

    /// Adds a track's processed bus into the return buses it sends to.
    private func send(_ sends: [EngineSnapshot.SendTap], from point: Int, frames: Int, left: UnsafeMutablePointer<Float>,
                      right: UnsafeMutablePointer<Float>) {
        var fed: UInt64 = 0
        for tap in sends where tap.bus >= 0 && tap.bus < Self.returnCapacity {
            let l = returnLeft + tap.bus * Self.maximumFrames, r = returnRight + tap.bus * Self.maximumFrames
            let tapMemory = point >= 0 && point < sendingPoints ? sendMemory + (point * Self.returnCapacity + tap.bus) * 2 : nil
            mix(left, right, into: l, r, frames: frames, curve: tap.moving, fixed: (tap.gainLeft, tap.gainRight),
                memory: tapMemory)
            fed |= 1 << UInt64(tap.bus)
        }
        // A send that fed a return last chunk and has no tap now — the track was muted, another
        // track soloed, the send removed — fades out over this chunk like the dry path, instead of
        // stepping to silence in one sample for a delay on the return to repeat; its memory ends
        // at 0, so a send that comes back fades in (audit 2026-10-23).
        guard point >= 0, point < sendingPoints else { return }
        for bus in 0..<Self.returnCapacity where fed & (1 << UInt64(bus)) == 0 {
            let tapMemory = sendMemory + (point * Self.returnCapacity + bus) * 2
            guard Self.isSounding(tapMemory) else { continue }
            let l = returnLeft + bus * Self.maximumFrames, r = returnRight + bus * Self.maximumFrames
            mix(left, right, into: l, r, frames: frames, curve: EngineSnapshot.MovingSend?.none, fixed: (0, 0),
                memory: tapMemory)
        }
    }

    /// Whether a remembered gain pair still lets something through.
    private static func isSounding(_ gains: UnsafeMutablePointer<Float>) -> Bool {
        gains[0].isFinite && gains[1].isFinite && (gains[0] != 0 || gains[1] != 0)
    }

    /// Whether any send of a mix point still has to fade out.
    private func sendsLinger(point: Int) -> Bool {
        guard point >= 0, point < sendingPoints else { return false }
        for bus in 0..<Self.returnCapacity where Self.isSounding(sendMemory + (point * Self.returnCapacity + bus) * 2) {
            return true
        }
        return false
    }

    /// Every return bus through its effects, into the mix at its fader, then cleared — every
    /// block, so a reverb's tail rings out after the transport stops.
    private func mixReturns(frames: Int) {
        guard let box = current else { return }
        let snapshot = box.snapshot
        let lines = box.lines
        for (index, lane) in snapshot.returns.enumerated() {
            let (left, right) = pair(lane.output)
            let l = returnLeft + lane.bus * Self.maximumFrames, r = returnRight + lane.bus * Self.maximumFrames
            runChain(lane.inserts, CompensationLines.at(lines.returnChains, index), frames: frames, left: l, right: r)
            // Delay compensation: the return waits after its chain, before its fader.
            waitIn(CompensationLines.at(lines.returns, index), CompensationLines.at(lines.returnSwitches, index),
                   frames: frames, left: l, right: r)
            let point = slotCapacity + Self.smoothedAudioTracks + lane.bus
            mix(l, r, into: left, right, frames: frames, curve: lane.mix, fixed: (lane.gainLeft, lane.gainRight),
                memory: memory(point: point), meter: point)
            l.update(repeating: 0, count: frames)
            r.update(repeating: 0, count: frames)
        }
    }

    /// Output frames of fade at each edge of an audio region.
    static let regionFadeFrames: Double = 64
    /// Output frames the audio lanes fade in over after a start, a seek, a jump or the loop's wrap
    /// (`movedFrom`): twice a region's edge, because a start a few frames into a region multiplies
    /// the two fades, and two ramps of one length end twice as steep as one — a kink of 3 % of the
    /// level where one ramp leaves 1.6 % (click hunt, 2026-11-01). 2.7 ms at 48 kHz.
    static let moveFadeFrames: Double = 128

    /// Audio regions are read straight from the snapshot at the playhead. Only the short
    /// transition from the old position carries over when a buffer ends during a fade.
    /// Stopped, a lane renders its input if it monitors one and its inserts with silence, so a
    /// reverb or delay rings out; in the block the transport stops, what was playing at
    /// `fadingFrom` fades out over a few milliseconds instead of being cut.
    private func renderAudio(_ snapshot: EngineSnapshot, frames: Int, playing: Bool = true, fadingFrom: Int64? = nil) {
        let blockEnd = playhead + Int64(frames)
        for group in snapshot.inputGroups {
            inputs.read(group: group, into: heard, stride: Self.maximumFrames, frames: frames)
        }
        // Delay compensation: the lines of the box whose snapshot this is (see `mixLanes`).
        let lines = current?.lines
        for (index, lane) in snapshot.audioLanes.enumerated() {
            let point = index < Self.smoothedAudioTracks ? slotCapacity + index : -1
            let pre = lines.flatMap { CompensationLines.at($0.audioPre, index) }
            let direct = lines.flatMap { CompensationLines.at($0.audioDirect, index) }
            // A switch still crossing renders even where the lane would be skipped: a line that
            // leaves has no line here any more, but its old path still plays out its glide.
            let preSwitch = lines.flatMap { CompensationLines.at($0.audioPreSwitches, index) }
            let directSwitch = lines.flatMap { CompensationLines.at($0.audioDirectSwitches, index) }
            let program = lines.flatMap { CompensationLines.at($0.audioChains, index) }
            let crossing = !crossover.isIdle && ((preSwitch?.isLive ?? false) || (directSwitch?.isLive ?? false)
                || CompensationLines.isCrossing(program))
            // A track that renders nothing this chunk still lets its reading fall — unless its
            // delay lines still hold sound: then it renders silence through them until they are out.
            let row = Swift.min(index, Self.smoothedAudioTracks)
            if row == Self.smoothedAudioTracks { audioFades[row].pending = 0..<0 }
            let launchBeforeWrap = audioFades[row].launchBeforeWrap
            if launchBeforeWrap != nil { audioFades[row].launchBeforeWrap = nil }
            if !playing, lane.monitor < 0, fadingFrom == nil, audioFades[row].pending.isEmpty, lane.inserts.isEmpty,
               pre?.isDrained ?? true, direct?.isDrained ?? true, !crossing {
                meters.record(point, left: 0, right: 0, fall: meterFall)
                continue
            }
            // A track just muted still renders this chunk, to ramp its output and its sends down
            // instead of clicking off.
            let fading = point >= 0 && (Self.isSounding(gainMemory + point * 2) || sendsLinger(point: point))
            let session = lane.slot >= 0 && lane.slot < slotCapacity
            // Read once: a lane skipped below does not fade in a later chunk.
            let swapped = session && self.swapped[lane.slot]
            if session { self.swapped[lane.slot] = false }
            // A track silenced by someone else's solo still feeds a soloed return: the snapshot gives
            // it sends only then, so a lane with sends renders even when its own output is quiet.
            // A lane that waits in delay lines renders too, at its silent gains, as an instrument
            // lane does: when it is unmuted its fader then rises over the sound its lines hold.
            // Skipped, its lines would come back empty, and the fade-in would pass over their
            // silence while the audio arrives `delay` frames later at full level - a click.
            guard lane.gainLeft != 0 || lane.gainRight != 0 || !lane.inserts.isEmpty || lane.mix != nil
                || !lane.sends.isEmpty || fading || pre != nil || direct != nil || crossing else {
                meters.record(point, left: 0, right: 0, fall: meterFall)
                audioFades[row].pending = 0..<0
                // Silent, but a launch still happens on its bar.
                if playing, session, !sessions[lane.slot].isIdle,
                   snapshot.time.sample(at: sessions[lane.slot].pendingTick) < blockEnd { fireAudio(lane) }
                continue
            }
            let (left, right) = pair(lane.output)
            audioLeft.update(repeating: 0, count: frames)
            audioRight.update(repeating: 0, count: frames)
            // Up to the sample a pending launch or stop takes effect, then on from there. What
            // played before the switch fades out over a few milliseconds while what follows
            // fades in, so a launch, stop or return never clicks.
            var from = playing ? 0 : frames
            // What fades out below is what played: a launched clip's from the box it played from,
            // where it played there, when the chunk took a snapshot.
            if !playing, let fadingFrom {
                var state = session ? sessions[lane.slot] : SessionSlot()
                if let launchBeforeWrap { state.launchTick = launchBeforeWrap }
                let fromPlayed = state.overrides && playedBox != nil
                beginAudioFade(lane, index: index, state: state, snapshot, at: fromPlayed ? playedAt : fadingFrom,
                               length: Int(Self.regionFadeFrames), rise: false, played: fromPlayed)
            }
            if !playing { mixAudioFade(row, from: 0, to: frames, playing: false) }
            if playing, remapped || nudgedBy != 0 || movedFrom != nil || swapped {
                // A start, a seek, a nudge or a tempo change moves the read position: what would
                // have played fades out while the moved audio fades in, so a sustained sound does
                // not tick — and a start inside a region rises from silence instead of stepping. A
                // swapped clip crossfades from its old loop to its new one where it stands.
                let long = movedFrom != nil || swapped
                let length = Int(long ? Self.moveFadeFrames : Self.regionFadeFrames)
                var state = session ? sessions[lane.slot] : SessionSlot()
                if let launchBeforeWrap { state.launchTick = launchBeforeWrap }
                // Where the lane read before this chunk; `readsOn` where nothing moved — its
                // sounding region read on across the tempo change and no nudge moved it since. A
                // launched clip read in the box it played from, where it played there, whatever
                // this chunk's tempo, seek, jump or nudge did since; a start heard nothing.
                let fromPlayed = state.overrides && playedBox != nil && movedFrom != Self.nothingToFade
                let heard: Int64
                if fromPlayed {
                    heard = playedAt
                } else if let movedFrom {
                    heard = movedFrom
                } else if remapped, index < Self.smoothedAudioTracks, remapFade[index] != Self.readsOn {
                    heard = remapFade[index]
                } else if nudgedBy != 0 || (remapped && index >= Self.smoothedAudioTracks) {
                    heard = playhead - nudgedBy
                } else if swapped {
                    heard = playhead
                } else {
                    heard = Self.readsOn
                }
                // What played fades out; what follows fades in where it is under way — a region
                // that begins here rises by its own edge, so an export from the song's start stays
                // the region as it is.
                if heard != Self.readsOn {
                    beginAudioFade(lane, index: index, state: state, snapshot, at: heard, length: length,
                                   rise: isUnderWay(lane, index: index, state: state), played: fromPlayed)
                }
            }
            while from < frames {
                var until = frames
                var due = false
                if session, !sessions[lane.slot].isIdle {
                    let at = snapshot.time.sample(at: sessions[lane.slot].pendingTick)
                    if at < blockEnd {
                        until = Swift.min(Swift.max(Int(at - playhead), from), frames)
                        due = true
                    }
                }
                let state = session ? sessions[lane.slot] : SessionSlot()
                if from < until {
                    readAudio(lane, index: index, state: state, from: from, to: until, snapshot)
                    mixAudioFade(row, from: from, to: until)
                }
                if due {
                    fireAudio(lane)
                    let next = sessions[lane.slot]
                    if next.overrides != state.overrides || next.clip != state.clip {
                        // A clip stop during a rise falls from the level already reached.
                        beginAudioFade(lane, index: index, state: state, snapshot, at: playhead + Int64(until),
                                       length: Int(Self.regionFadeFrames), rise: true,
                                       holdLevel: next.overrides && next.clip == nil)
                    }
                }
                from = until
            }
            if playing, index < Self.smoothedAudioTracks, regionGainRegion[index] >= 0,
               playhead + Int64(frames) >= regionGainStart[index] + regionGainGlide {
                regionGainRegion[index] = -1
            }
            // The input, through the same inserts, fader and pan as what the track plays: one input
            // in both sides, or a pair's left on the left and its right on the right, so the pan
            // is a balance on it as on a stereo region.
            if lane.monitor >= 0, lane.monitor < InputMonitor.channelLimit {
                let input = heard + lane.monitor * Self.maximumFrames
                let paired = lane.monitorRight >= 0 && lane.monitorRight < InputMonitor.channelLimit
                let inputRight = paired ? heard + lane.monitorRight * Self.maximumFrames : input
                for i in 0..<frames {
                    audioLeft[i] += input[i]
                    audioRight[i] += inputRight[i]
                }
            }
            hand(lane.keyed)
            runChain(lane.inserts, program, frames: frames, left: audioLeft, right: audioRight)
            takeBack(lane.keyed)
            waitIn(pre, preSwitch, frames: frames, left: audioLeft, right: audioRight)
            // A monitored input is new sound too: after the block that stops, it is heard at the
            // playhead's gains, not at the ones the song's tails ring out at.
            let held = (mixFrom, mixTo)
            if !playing, fadingFrom == nil, lane.monitor >= 0, stoppedAt != nil {
                mixFrom = snapshot.time.position(atSample: playhead)
                mixTo = mixFrom
            }
            send(lane.sends, from: point, frames: frames, left: audioLeft, right: audioRight)
            waitIn(direct, directSwitch, frames: frames, left: audioLeft, right: audioRight)
            mix(audioLeft, audioRight, into: left, right, frames: frames, curve: lane.mix,
                fixed: (lane.gainLeft, lane.gainRight), memory: memory(point: point), meter: point,
                spatial: left == outputs[0] ? point : -1, object: lane.object)
            (mixFrom, mixTo) = held
        }
    }

    /// Read the outgoing side once at its original position, before the snapshot is settled.
    /// A new move (including Stop) interrupts the mixture actually playing. Fold the remainder
    /// into the new fade in place, always reading at or ahead of the frame being written.
    private func beginAudioFade(_ lane: EngineSnapshot.AudioLane, index: Int, state: SessionSlot,
                                _ snapshot: EngineSnapshot, at sample: Int64, length: Int, rise: Bool,
                                played: Bool = false, holdLevel: Bool = false) {
        let row = Swift.min(index, Self.smoothedAudioTracks)
        let tail = fadeSamples + row * Int(Self.moveFadeFrames)
        let previous = audioFades[row].pending
        if sample != Self.nothingToFade {
            let home = playhead
            playhead = sample
            readAudio(lane, index: index, state: state, from: 0, to: length, snapshot, played: played)
            playhead = home
        }
        let held = holdLevel && !previous.isEmpty ? tail[previous.lowerBound].gain : nil
        for i in 0..<length {
            let old = i < previous.count ? tail[previous.lowerBound + i] : FadeSample()
            let level = sample == Self.nothingToFade ? 0 : (held ?? old.gain)
            let gain = Float(i + 1) / Float(length + 1)
            tail[i] = FadeSample(left: (old.left + segmentLeft[i] * level) * (1 - gain),
                                 right: (old.right + segmentRight[i] * level) * (1 - gain),
                                 gain: rise ? gain : 1)
        }
        audioFades[row].pending = 0..<length
    }

    /// The incoming side follows the live playhead. Only the first frames may still be fading.
    private func mixAudioFade(_ row: Int, from: Int, to: Int, playing: Bool = true) {
        let pending = audioFades[row].pending
        let count = Swift.min(pending.count, to - from)
        if count > 0 {
            let tail = fadeSamples + row * Int(Self.moveFadeFrames) + pending.lowerBound
            for i in 0..<count {
                let frame = from + i
                audioLeft[frame] = tail[i].left + (playing ? segmentLeft[frame] * tail[i].gain : 0)
                audioRight[frame] = tail[i].right + (playing ? segmentRight[frame] * tail[i].gain : 0)
            }
            audioFades[row].pending = (pending.lowerBound + count)..<pending.upperBound
        }
        let first = from + count
        if playing, first < to {
            (audioLeft + first).update(from: segmentLeft + first, count: to - first)
            (audioRight + first).update(from: segmentRight + first, count: to - first)
        }
    }

    /// Whether the lane's audio is under way at the playhead: a launched clip, or a region that
    /// began before the playhead and runs past it — read where `readAudio` reads it.
    private func isUnderWay(_ lane: EngineSnapshot.AudioLane, index: Int, state: SessionSlot) -> Bool {
        if state.overrides { return true }
        let held = index >= 0 && index < Self.smoothedAudioTracks ? heldRegion[index] : -1
        for (i, region) in lane.regions.enumerated() {
            let shift = i == held ? heldShift[index] : 0
            guard region.startSample + shift < playhead else {
                if held >= 0 { continue } else { break }
            }
            if region.endSample + shift > playhead { return true }
        }
        return false
    }

    /// Read a lane into the stereo segment. With `played`, a launched clip uses the loop it
    /// played before this chunk's snapshot, in that snapshot's time.
    private func readAudio(_ lane: EngineSnapshot.AudioLane, index: Int, state: SessionSlot, from: Int, to: Int,
                           _ snapshot: EngineSnapshot, played: Bool = false) {
        guard to > from else { return }
        segmentLeft.update(repeating: 0, count: Self.maximumFrames)
        segmentRight.update(repeating: 0, count: Self.maximumFrames)
        let start = playhead + Int64(from), end = playhead + Int64(to)
        if state.overrides {
            if let clip = state.clip {
                if !played, let loop = lane.loops.first(where: { $0.clip == clip }) {
                    renderLoop(loop, launchTick: state.launchTick, from: start, to: end, snapshot)
                } else if played, let was = playedBox?.takeUnretainedValue().snapshot,
                          let loop = playedLoop(of: lane, clip: clip) {
                    renderLoop(loop, launchTick: state.launchTick, from: start, to: end, was)
                }
            }
        } else {
            let held = index >= 0 && index < Self.smoothedAudioTracks ? heldRegion[index] : -1
            let gliding = index >= 0 && index < Self.smoothedAudioTracks ? regionGainRegion[index] : -1
            for (i, region) in lane.regions.enumerated() {
                // The held region plays where it read on to; every other one at its place.
                let shift = i == held ? heldShift[index] : 0
                let regionStart = region.startSample + shift, regionEnd = region.endSample + shift
                guard regionStart < end else {
                    if held >= 0 { continue } else { break }
                }
                guard regionEnd > start else { continue }
                let first = Int(Swift.max(regionStart, start) - playhead)
                let count = Int(Swift.min(regionEnd, end) - playhead) - first
                guard count > 0 else { continue }
                if i == gliding {
                    // Its gain changed while it played: at unity, then gliding to the new gain.
                    var envelope = region.envelope
                    envelope.gain = 1
                    rampLeft.update(repeating: 0, count: count)
                    rampRight.update(repeating: 0, count: count)
                    region.buffer.add(intoLeft: rampLeft, right: rampRight, count: count,
                                      elapsed: playhead + Int64(first) - regionStart, step: region.step,
                                      offset: region.offset, length: region.length,
                                      fade: Self.regionFadeFrames * region.step, envelope: envelope)
                    for k in 0..<count {
                        let gain = regionGain(index, at: playhead + Int64(first + k))
                        segmentLeft[first + k] += rampLeft[k] * gain
                        segmentRight[first + k] += rampRight[k] * gain
                    }
                    continue
                }
                region.buffer.add(intoLeft: segmentLeft + first, right: segmentRight + first, count: count,
                                  elapsed: playhead + Int64(first) - regionStart, step: region.step,
                                  offset: region.offset, length: region.length,
                                  fade: Self.regionFadeFrames * region.step, envelope: region.envelope)
            }
        }
    }

    /// A clip from its launch into the segment, restarting every `loopLength` ticks; each pass is
    /// cut at the loop and faded at both ends, so the seam never clicks.
    private func renderLoop(_ loop: EngineSnapshot.AudioLoop, launchTick: Tick, from start: Int64, to end: Int64,
                            _ snapshot: EngineSnapshot) {
        let length = Swift.max(loop.loopLength, 1)
        var position = start
        while position < end {
            let since = snapshot.time.tick(atSample: position) - launchTick
            let pass = since >= 0 ? since / length : -((-since + length - 1) / length)
            let passStart = snapshot.time.sample(at: launchTick + pass * length)
            var passEnd = snapshot.time.sample(at: launchTick + (pass + 1) * length)
            if passEnd <= position { passEnd = position + 1 }
            let stop = Swift.min(end, passEnd)
            let first = Int(position - playhead), count = Int(stop - position)
            let played = Swift.min(loop.length, Double(passEnd - passStart) * loop.step)
            loop.buffer.add(intoLeft: segmentLeft + first, right: segmentRight + first, count: count,
                            elapsed: position - passStart, step: loop.step, offset: loop.offset, length: played,
                            fade: Self.regionFadeFrames * loop.step)
            position = stop
        }
    }

    // MARK: - Live arpeggio (EDIT-2)

    /// The samples per tick of the stopped clock: the song's tempo where the playhead stands.
    private func freeSamplesPerTick(_ snapshot: EngineSnapshot) -> Double {
        let spt = snapshot.time.samplesPerTick(at: snapshot.time.tick(atSample: playhead))
        return spt.isFinite && spt > 0 ? spt : 25
    }

    /// Every phrase that waits for the grid finds it: the song's next step while playing, at once
    /// on the stopped clock.
    private func anchorArps(_ snapshot: EngineSnapshot, playing: Bool) {
        // The stopped clock starts over with the first phrase, so its steps fall a whole step apart from the key.
        if !playing, !(0..<arps.count).contains(where: { arps[$0].next != nil }) { freeTick = 0 }
        for slot in 0..<arps.count where arps[slot].needsAnchor {
            guard let settings = arps[slot].settings else { continue }
            var state = arps[slot]
            if playing {
                let tick = Self.songTick(snapshot.time.position(atSample: playhead).rounded(.up))
                state.next = ArpGrid.start(atOrAfter: Swift.max(tick, 0), step: settings.step, meter: snapshot.meter)
            } else {
                state.next = Tick(freeTick.rounded(.up))
            }
            state.needsAnchor = false
            arps[slot] = state
        }
    }

    /// The song sample of a slot's next arpeggio event — its sounding step's end or its next step —
    /// while playing; nil for none.
    private func arpDue(_ slot: Int, _ snapshot: EngineSnapshot) -> Int64? {
        let state = arps[slot]
        var due: Int64?
        if state.sounding >= 0 { due = snapshot.time.sample(at: state.off) }
        if let next = state.next, state.count > 0 {
            let sample = snapshot.time.sample(at: next)
            due = due.map { Swift.min($0, sample) } ?? sample
        }
        return due
    }

    /// The slot's due arpeggio event at `sample`: the sounding step ends, or the next step plays
    /// one held key. `sampleOf` turns a tick of the running clock into a sample of that clock.
    private func stepArp(_ lane: EngineSnapshot.Lane, at sample: Int64, offset: Int, sampleOf: (Tick) -> Int64) {
        let slot = lane.slot
        var state = arps[slot]
        guard let settings = state.settings else { return }
        let offDue = state.sounding >= 0 && sampleOf(state.off) <= sample
        let stepDue = (state.next.map { sampleOf($0) <= sample } ?? false) && state.count > 0
        if offDue || (stepDue && state.sounding >= 0) {
            play(PlaybackPlan.NoteEvent(tick: 0, pitch: UInt8(clamping: state.sounding), kind: .noteOff), on: lane, offset: offset)
            state.sounding = -1
            arps[slot] = state
        }
        guard stepDue, let start = state.next, let note = arps.pick(slot) else { return }
        let end = arpStepEnd(start, settings)
        play(PlaybackPlan.NoteEvent(tick: 0, pitch: note.pitch, kind: .noteOn(velocity: note.velocity)), on: lane, offset: offset)
        state = arps[slot]
        state.sounding = Int(note.pitch)
        state.off = start + ArpGrid.noteLength(from: start, to: end, gate: settings.gate)
        state.step += 1
        state.next = end
        arps[slot] = state
    }

    /// Where a step ends: on the song's grid while playing, one step later on the stopped clock.
    private func arpStepEnd(_ start: Tick, _ settings: ArpSettings) -> Tick {
        guard wasPlaying, let snapshot = current?.snapshot else { return start + settings.step }
        return ArpGrid.end(ofStepAt: start, step: settings.step, meter: snapshot.meter)
    }

    private func stopArpNote(_ slot: Int, _ pitch: Int, offset: Int) {
        guard pitch >= 0, let lane = current?.snapshot.lanes.first(where: { $0.slot == slot }) else { return }
        play(PlaybackPlan.NoteEvent(tick: 0, pitch: UInt8(clamping: pitch), kind: .noteOff), on: lane, offset: offset)
    }

    /// A start, a stop or a jump: what sounds stops and every phrase finds the new clock's grid.
    private func reanchorArps() {
        for slot in 0..<arps.count where arps[slot].sounding >= 0 {
            stopArpNote(slot, arps[slot].sounding, offset: 0)
            arps[slot].sounding = -1
        }
        arps.reanchorAll()
        freeTick = 0
    }

    /// A stopped chunk: the voices render, split at every live arpeggio step on the stopped clock.
    private func renderStopped(frames: Int) {
        guard let snapshot = current?.snapshot, snapshot.lanes.contains(where: { $0.arpeggio != nil }) else {
            renderVoices(0..<frames)
            return
        }
        anchorArps(snapshot, playing: false)
        let spt = freeSamplesPerTick(snapshot)
        let clock = StoppedClock(origin: freeTick, samplesPerTick: spt)
        var rendered = 0
        while true {
            var best: Int64 = .max
            var at = -1
            for (index, lane) in snapshot.lanes.enumerated() where lane.arpeggio != nil {
                let state = arps[lane.slot]
                var due: Int64 = .max
                if state.sounding >= 0 { due = clock.sample(of: state.off) }
                if let next = state.next, state.count > 0 { due = Swift.min(due, clock.sample(of: next)) }
                if due < best {
                    best = due
                    at = index
                }
            }
            guard at >= 0, best < Int64(frames) else { break }
            let offset = Swift.min(Swift.max(Int(best), rendered), frames)
            renderVoices(rendered..<offset)
            rendered = offset
            stepArp(snapshot.lanes[at], at: best, offset: offset) { clock.sample(of: $0) }
        }
        renderVoices(rendered..<frames)
        freeTick += Double(frames) / spt
    }

    private func renderVoices(_ range: Range<Int>) {
        guard !range.isEmpty else { return }
        if let snapshot = current?.snapshot {
            for lane in snapshot.lanes {
                // A silent kernel is not rendered: a synth rendering in silence would glide its wheel
                // and vibrato on, and the next note would start elsewhere. A rendered one writes its
                // range of the bus, which nothing else wrote this chunk.
                guard let builtIn = kernel(lane.slot, lane.builtInIndex), builtIn.isSounding else { continue }
                builtIn.render(frames: range.count, left: bus(lane.slot, busLeft) + range.lowerBound,
                               right: bus(lane.slot, busRight) + range.lowerBound, gain: 1)
            }
        }
        metronome.render(left: clickLeft, right: clickRight, range: range, sound: clickSound.sound)
    }
}

/// Where a tick of the stopped clock falls in a chunk's samples. A value with a method, not a
/// closure value: a closure stored in a local is an escaping value, and its captures may be boxed
/// on the heap, on the render thread, every stopped chunk (render audit 2026-11-25, B17).
private struct StoppedClock {
    let origin: Double
    let samplesPerTick: Double

    func sample(of tick: Tick) -> Int64 {
        Int64(((Double(tick) - origin) * samplesPerTick).rounded(.up))
    }
}

/// The earliest event of a render step. At one sample the higher kind wins; within a kind the
/// first lane does.
private struct Due {
    /// Automation comes first at a sample, so a note there already hears the new value.
    enum Kind: Int { case beat, arrangement, session, arp, launch, automation }

    var sample: Int64
    var lane = -1
    var kind = Kind.beat

    mutating func offer(_ sample: Int64, _ lane: Int, _ kind: Kind) {
        guard sample < self.sample || (sample == self.sample && kind.rawValue > self.kind.rawValue) else { return }
        self.sample = sample
        self.lane = lane
        self.kind = kind
    }
}

/// A chunk's gains at its start and end.
private struct Ramp {
    var left0, right0, left1, right1: Float
    var isFlat: Bool { left0 == left1 && right0 == right1 }
}

/// A snapshot with an identity, so it can cross threads behind one pointer.
final class SnapshotBox: Sendable {
    let snapshot: EngineSnapshot
    /// The delay lines of its compensation plan; freed with the box, on the main thread.
    let lines: CompensationLines

    init(_ snapshot: EngineSnapshot, lines: CompensationLines) {
        self.snapshot = snapshot
        self.lines = lines
    }
}
