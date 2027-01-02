import AVFoundation
import Darwin
import EchoelCore
import EchoelDSP
import EchoelEngine
import EchoelKernels
import Observation
import os

/// The one owner of the audio graph and the audio session. Nothing else creates an
/// `AVAudioEngine` or changes the session category. The sound itself comes from
/// `EngineCore`, which this class feeds with snapshots of the project.
///
/// An armed track, a USB check or an explicit voice request opens the shared input. One sink node
/// hears the interface. Every graph change writes its line BEFORE the step — to the diagnostic
/// file the musician exports (`DiagnosticLog.app`), then to os_log — so a crash mid-step leaves
/// the step it died in on record (the legacy app's input-node crash family).
@MainActor
@Observable
final class AudioEngine {
    private(set) var isRunning = false
    private(set) var isPlaying = false {
        willSet { if isPlaying, !newValue { onPlayingSongWillBreak?() } }
        didSet { updateLockScreen() }
    }
    @ObservationIgnored private var interrupted = InterruptionPlayback()
    @ObservationIgnored private var lockScreen: LockScreenTransport?
    /// Where the transport stands while it does not play: set by Stop, a pause and a locate, so
    /// the playhead line and the position readout show it without polling (Law 6). While playing
    /// it says nothing; the leaves poll `heardTick(in:)` then.
    private(set) var restingTick: Tick = 0
    /// Where Play starts and Stop returns: the ruler's cue (`locate(to:)`). Transport state of this
    /// session — no `Command`, not in the song file — observed by the ruler only, and written only
    /// by a locate, the musician's Stop (`transportStop()`) and an opened song.
    private(set) var cue = PlayStartCue()
    /// The session records and the sink node hears the interface.
    private(set) var isInputOpen = false
    private(set) var lastError: String?
    /// Why the last take did not begin, so the next one that begins takes the line away.
    @ObservationIgnored private var takeRefusal: String?
    /// Why the song paused by itself (lost headphones, a new sample rate), or that the sound goes
    /// out over Bluetooth or AirPlay (`hintWirelessOutput`), until the next Play.
    /// Apart from `lastError`, which every successful start clears.
    private(set) var notice: String?
    /// Output channels of the interface the graph plays on; 2 on the built-in speaker.
    private(set) var outputChannels = 2
    /// Inputs the open input delivers; 0 while it is closed.
    private(set) var inputChannels = 0
    let liveSet = LiveSetRecorder()
    var liveSetInput: LiveInputTap? { isInputOpen ? recorder?.liveSetTap : nil }

    private var inputLease = StudioInputLease()
    var liveInputReserved: Bool { inputLease.owner == .liveSet }

    /// Main actor only. Never instantiate an input node to probe a closed session.
    var liveInputFormatMatchesGraph: Bool {
        guard liveInputReserved, isInputOpen, isUp, let recorder else { return false }
        let format = engine.inputNode.inputFormat(forBus: 0)
        return LiveInputChange.matchesGraph(connected: recorder.connectedChannels, started: inputChannels,
                                            graphRate: sampleRate, channels: Int(format.channelCount),
                                            rate: format.sampleRate, float32: format.commonFormat == .pcmFormatFloat32)
    }
    var voiceInputReserved: Bool { inputLease.owner == .voice }

    func reserveLiveInput() -> UInt64? {
        guard take == nil, hasRecordingIntent?() != true else { return nil }
        return inputLease.acquire(.liveSet)
    }

    func openLiveInput(id: UInt64, while needed: () -> Bool) async -> Bool {
        // USB-only checks never request a replacement microphone on a graph rebuild.
        await requestInput(forTrack: false, while: {
            self.inputLease.holds(.liveSet, id: id) && self.take == nil &&
                self.hasRecordingIntent?() != true && needed()
        })
    }

    func releaseLiveInput(id: UInt64, deferClose: Bool) {
        guard inputLease.release(.liveSet, id: id), !deferClose else { return }
        suspendIfIdleInBackground()
        closeTemporaryInput()
    }

    private func closeTemporaryInput() {
        guard inputLease.owner == nil, isInputOpen, !wantsInput, take == nil, isUp else { return }
        closeInput()
    }

    /// Stopped for the background (nothing to play, record or follow); the input it had, to reopen.
    @ObservationIgnored private var suspendedInput: Bool?
    /// An idle background suspension releases the microphone. A remote Play may wake playback first.
    @ObservationIgnored private var idleInput = IdleInputRestoration()
    @ObservationIgnored var documentGeneration: () -> Int = { 0 }
    /// Kept through retries until a graph starts. Commands issued while it is down update this cue.
    @ObservationIgnored private var inputPosition: InputGraphPosition?
    /// The last start failed and no automatic try is left: Play becomes "Restart audio" (R1).
    private(set) var isStalled = false
    /// Audio was started and not given up: a failed start is tried again, not left for good.
    @ObservationIgnored private var wantsAudio = false
    /// The input was asked for (an armed audio track, a track monitoring its input) and not
    /// closed since. Every rebuild opens it again, so a recovery never drops it without a word.
    private var wantsInput = false
    @ObservationIgnored private var isInBackground = false
    @ObservationIgnored private var recovery = AudioRecoveryPolicy()
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    /// Looks at the render count once a second while the song plays (`watchRendering`).
    @ObservationIgnored private var watchdog = RenderWatchdog()
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    /// The last second's render load with the route's buffer and output latency, once a second
    /// while the song plays; nil from Play until a whole second has been measured, and again once
    /// the watch sees the song stopped (within a second). Only the load line under the transport
    /// reads it, and only while the song plays (`RenderLoadLine`, Law 6).
    private(set) var loadShown: LoadShown?

    /// A second of render load as the load line shows it.
    struct LoadShown: Equatable {
        var reading: RenderLoad.Reading
        /// The session's I/O buffer and output latency, in seconds, as it reported them then.
        var bufferSeconds: Double
        var outputSeconds: Double
    }

    /// Replaced, never restarted, after the media services reset (`replaceEngine`).
    @ObservationIgnored private var engine = AVAudioEngine()
    @ObservationIgnored private var sourceNode: AVAudioSourceNode?
    @ObservationIgnored private var sinkNode: AVAudioSinkNode?
    /// The graph's recorder: a new one every time the graph is built, never a take's (`configure`).
    @ObservationIgnored private var recorder: InputRecorder?
    /// Voice and Live Set never set wantsInput. A route rebuild cannot restart it.
    @ObservationIgnored private var voiceRequest: UInt64?
    @ObservationIgnored private var voiceCapture: (buffer: VoiceInputBuffer, document: Int, breaks: UInt64, rate: Double)?
    /// The take owns its recorder, its rate and the tempo map its first frame was stamped against:
    /// a rebuild of the graph under it ends it with what it captured (`endTakeBeforeRebuild`), and
    /// its file drains from its own ring.
    @ObservationIgnored private var take: (url: URL, writer: TakeWriter, recorder: InputRecorder,
                                           sampleRate: Double, latency: Int64, tempoMap: TempoMap,
                                           core: EngineCore, capture: LoopRecording.Capture)?
    @ObservationIgnored private var drainTask: Task<Void, Never>?
    /// Where the take stands between Record, an end from outside, the stop and the closed file.
    /// What a pause, a jump or a rebuild does to it is decided there and tested in the package.
    @ObservationIgnored private var takeLife = TakeLifecycle()
    /// The loop a MIDI take began over (`beginLoopCapture`): its passes are cut on it even when the
    /// loop rests before the take ends — a chased timecode that starts running, say.
    @ObservationIgnored private var midiCapture: LoopRecording.Capture?
    /// The loop's wraps of the running MIDI take that `midiProgress` has read already.
    @ObservationIgnored private var midiWraps: [Int64] = []
    /// Which reading of the engine's meters shows each track, as of the last snapshot.
    @ObservationIgnored private var meterIndices: [TrackID: Int] = [:]
    /// The master meter's recent readings, so a picture or a light can read it as the speaker
    /// plays it (`heardMasterLevel()`). A few seconds at the rates the Field and the Connections poll.
    @ObservationIgnored private var heardMaster = HeardHistory<MeterBank.Level>(capacity: 512, forgetAfter: 0.5)
    @ObservationIgnored private var core: EngineCore?
    @ObservationIgnored private var slots = SlotAssigner(capacity: Track.limit(for: .instrument))
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var revisions = EventRevisions()
    /// The last compiled plan and what it was compiled from. A change that leaves the source
    /// equal (a fader, a mute, a parameter) keeps the plan instead of compiling the song again.
    @ObservationIgnored private var compiled: (source: PlaybackPlan.Source, plan: PlaybackPlan)?
    /// The song the engine was last given, and the wait before a bridge's song follows it: a
    /// track the engine would cut fades out first (`CutFade`).
    @ObservationIgnored private var heard: Project?
    /// Whether the input was open when the last snapshot was sent: its monitoring reads that.
    @ObservationIgnored private var snapshotSawInput = false
    @ObservationIgnored private var bridgeTask: Task<Void, Never>?
    @ObservationIgnored private var project: Project?
    @ObservationIgnored private var samples: [MediaID: SampleBuffer] = [:]
    /// Every warped region's stretch the song needs, made off the main actor and off the render
    /// thread (`RegionWarp`), and the ones being made (AUD-2), each with its task so a stretch the
    /// song no longer needs is cancelled instead of left holding its memory.
    @ObservationIgnored private var warped: [RegionWarp.Key: SampleBuffer] = [:]
    @ObservationIgnored private var warping: [RegionWarp.Key: Task<Void, Never>] = [:]
    /// Every synth's wavetable the song cuts from its files, made off the main actor and off the
    /// render thread (`Wavetables`), and the ones being made.
    @ObservationIgnored private var tables: [WavetableSource: WavetableBank] = [:]
    @ObservationIgnored private var cutting: Set<WavetableSource> = []
    /// Off at every launch (2026-11-19, founder: the click muted by default).
    @ObservationIgnored private var clickEnabled = false
    /// The microphone was refused at the last ask: the status strip offers Settings with its line.
    private(set) var microphoneDenied = false
    /// The click's level in decibels, kept on this device, never in the song; quiet to start.
    private(set) var clickLevelDB: Double = UserDefaults.standard.object(forKey: AudioEngine.clickLevelKey) as? Double
        ?? ClickLevel.standard
    private static let clickLevelKey = "clickLevelDB"
    /// The name of the musician's own click sound on this device, nil for the built-in click
    /// (`ClickSoundFile`); every new core gets its decoded frames.
    private(set) var clickSoundName: String?
    @ObservationIgnored private var clickSample: SampleBuffer?
    /// Counts the musician's click-sound choices, so an older pick still decoding never lands.
    @ObservationIgnored private var clickSoundRequest = 0
    /// Headphone Spatial monitoring (Recovery 5): every track heard at its pan's place around the
    /// listener, for headphones. Off at every launch; it changes what is heard, never the song or
    /// the stereo export (`EngineCore.setHeadphoneSpatial`).
    private(set) var headphoneSpatial = false
    @ObservationIgnored private var configurationObserver: NSObjectProtocol?
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored private var resetObserver: NSObjectProtocol?
    @ObservationIgnored private var lostObserver: NSObjectProtocol?
    /// The song was playing when the media services went away. The reset that follows finds it
    /// paused already, and still says how it goes on (review 2026-10-22).
    @ObservationIgnored private var playingWhenServicesLost = false
    /// The wireless link the status line last named (`hintWirelessOutput`), nil while the sound
    /// goes out on time; and the text it showed, so going back to a cable clears only that text.
    @ObservationIgnored private var hintedLink: OutputRouteHint.Link?
    @ObservationIgnored private var hintText: String?
    @ObservationIgnored private var routeObserver: NSObjectProtocol?
    /// Counts every break in the sound the listening player cannot see: a route change that can
    /// move it to another output (a device came or went, an override, a new configuration; a
    /// category change alone does not count), an interruption, a rebuilt graph. The preview keeps
    /// its place through each and plays on later. The headphone offset page compares the count
    /// before and after a tap-along, so a run that crossed a break is dropped even when the same
    /// output is back at its end.
    @ObservationIgnored private(set) var outputBreaks: UInt64 = 0
    /// The loaded Audio Unit instruments. Owned here because a unit is only valid at the rate
    /// of the graph this class builds.
    let plugins: PluginHost
    /// Where a controller's notes go; the MIDI input reads it.
    let live = LiveRouter()
    /// Sends the transport's MIDI clock to the outputs picked in the song menu.
    let clock = MIDIClockOutput()
    /// Sends the song as MIDI Time Code, switched on in the song menu (W17-TC).
    let timecode = MTCOutput()
    /// Follows an external MIDI Time Code, chosen in the song menu (W17-TC).
    let timecodeChase = MTCChaseInput()
    /// Sends the live track's notes as an MPE zone to the outputs picked in the song menu (W5b).
    let mpe = MIDIMPEOutput()
    /// Body sharing as the Connections page has it (off at every launch): MPE Out's pressure and
    /// slide and the live stream's picture carry the body only while it is on.
    private(set) var bodyConsent = BioEgressPolicy.Consent.off

    func setBodyConsent(_ consent: BioEgressPolicy.Consent) {
        bodyConsent = consent
        mpe.setConsent(consent)
    }
    /// Which session clip each track plays, as the render thread reports it.
    let session = SessionState()
    /// The media browser's listening (Recovery 7): one file over the song, added after the master in
    /// the source node, never in an export.
    let preview = PreviewPlayer()
    /// The live body and controller values a song's modulation routes read (W2); the strap writes
    /// its pulse here. Only the live engine reads them — an export passes none.
    let modulation = ModulationInputs()
    /// Only the open sampler can own a live blend. Compile routing once on start
    /// and teardown, never on a drag, pressure message, or display frame.
    @ObservationIgnored private var padBus: VideoPadMixBus?
    @ObservationIgnored private var padSong = -1

    func usePadMix(_ bus: VideoPadMixBus) -> Bool {
        guard let project, padBus == nil, !streamReserved, bus.matches(project) else { return false }
        padBus = bus
        padSong = documentGeneration()
        publish(project)
        return true
    }

    func ownsPadMix(_ bus: VideoPadMixBus) -> Bool {
        padBus === bus && padSong == documentGeneration()
    }

    func endPadMix(_ bus: VideoPadMixBus) {
        bus.close()
        guard padBus === bus else { return }
        padBus = nil
        if let project { publish(project) }
    }

    /// The phone's tilt on one internal synth's cutoff, for this session only (`HandFilterBinding`).
    /// Never in the song, never in an export: only the live snapshot carries it.
    @ObservationIgnored private var handFilter: HandFilterBinding?

    /// Binds the hand to the snapshot, or unbinds it with nil. The binding it replaces is closed
    /// first, so a reading still on its way from the motion queue can never move the cutoff again.
    func setHandFilter(_ binding: HandFilterBinding?) {
        guard handFilter !== binding else { return }
        handFilter?.close()
        handFilter = binding
        if let project { publish(project) }
    }

    /// The live synth track's membrane (`MembraneStage`), for this session only: off at every
    /// launch, never in the song, never in an export.
    private(set) var membrane = MembraneChoice()
    @ObservationIgnored private var heardMembranes = HeardHistory<MembraneFigure>(capacity: 512, forgetAfter: 0.5)

    @ObservationIgnored private var lastMembraneSample: Int64?
    @ObservationIgnored private var lastMembraneTime = 0.0

    func setMembrane(_ choice: MembraneChoice) {
        if membrane.isOn != choice.isOn || membrane.breathTurnsSound != choice.breathTurnsSound
            || membrane.breathTurnsPicture != choice.breathTurnsPicture {
            heardMembranes = HeardHistory(capacity: 512, forgetAfter: 0.5)
            lastMembraneSample = nil
        }
        membrane = choice
        core?.membrane.set(choice)
    }

    /// How the sounding membranes swing where the speaker plays them: each state is stamped with
    /// the time its last frame plays and read back behind the output latency. Still while the
    /// membrane is off or nothing renders. For a leaf that polls it, never a view body above one.
    func heardMembrane() -> MembraneFigure {
        guard let frame = core?.membrane.read(), frame.sampleRate > 0 else { return .still }
        let now = nowHostSeconds
        if frame.sample != lastMembraneSample {
            lastMembraneSample = frame.sample
            lastMembraneTime = now
        }
        let played = frame.hostTime == 0 ? lastMembraneTime
            : hostSeconds(frame.hostTime) + Double(frame.frames) / frame.sampleRate
        guard now - played < 0.5 else { return .still }
        heardMembranes.record(frame.figure, at: played)
        return heardMembranes.reading(at: now - Self.outputLatency) ?? frame.figure
    }

    @ObservationIgnored private var reportTask: Task<Void, Never>?
    /// The instrument track a controller plays. Nil: the first instrument track.
    private(set) var liveTrack: TrackID?

    /// The live stream's ear on the master (W14), while a stream runs; nil otherwise. Installed on
    /// the source node — the whole mix, before the interface — and again after every rebuild.
    // Observable on the main actor so a preview in another window also stops
    // when the shared engine is reserved for a programme.
    private(set) var streamReserved = false
    @ObservationIgnored private var streamTap: MasterAudioTap?
    @ObservationIgnored private var tappedNode: AVAudioNode?
    /// The Field's ear on the master for the Chladni plate, while a plate is drawn. It shares the
    /// stream's tap: a node carries one tap per bus, so ONE tap feeds both ears.
    let fieldSpectrum = FieldSpectrum()
    @ObservationIgnored private var spectrumListeners = Set<ObjectIdentifier>()

    func setStreamTap(_ tap: MasterAudioTap?) {
        if tap != nil { stopVoiceInput() }
        if tap != nil, let padBus { endPadMix(padBus) }
        removeStreamTap()
        streamTap = tap
        preview.reserveForProgram(tap != nil)
        streamReserved = tap != nil
        installStreamTap()
    }

    /// A Field renderer that draws the Chladni plate asks for the spectrum while it does, and lets
    /// go when it stops or goes away; the tap stays on while anyone listens.
    func listenForSpectrum(_ listening: Bool, by listener: ObjectIdentifier) {
        let before = !spectrumListeners.isEmpty
        if listening {
            spectrumListeners.insert(listener)
        } else {
            spectrumListeners.remove(listener)
        }
        guard before != !spectrumListeners.isEmpty else { return }
        if !listening { fieldSpectrum.reset() }
        removeStreamTap()
        installStreamTap()
    }

    private func installStreamTap() {
        let listening = !spectrumListeners.isEmpty
        guard streamTap != nil || listening, let node = sourceNode, tappedNode == nil else { return }
        step("graph: install stream tap")
        let format = node.outputFormat(forBus: 0)
        let stream = streamTap?.receiver(for: format)
        if streamTap != nil, stream == nil {
            DiagnosticLog.app.note("graph: stream tap refused the format")
        }
        let spectrum = listening ? fieldSpectrum : nil
        let preview = self.preview
        let token = streamTap != nil ? preview.reserveForProgram(true) : 0
        guard stream != nil || spectrum != nil else { return }
        node.installTap(onBus: 0, bufferSize: 4_096, format: format) { @Sendable buffer, when in
            if let stream, when.isHostTimeValid, preview.permitsProgramBuffer(token: token, hostTime: when.hostTime) {
                stream(buffer, when)
            }
            spectrum?.receive(buffer)
        }
        tappedNode = node
    }

    private func removeStreamTap() {
        guard let node = tappedNode else { return }
        step("graph: remove stream tap")
        node.removeTap(onBus: 0)
        tappedNode = nil
    }

    @ObservationIgnored private var previewRelease: Task<Void, Never>?

    /// Stop the previous audition before replacing it. The release belongs to the preview
    /// holder, even if a different live track is chosen while the short note is sounding.
    func audition(track: TrackID, pitch: Int, velocity: Int) {
        guard Note.pitchRange.contains(pitch), Note.velocityRange.contains(velocity),
              project?.track(track)?.kind == .instrument, canPlay(),
              let slot = slots.slots[track] else { return }
        previewRelease?.cancel()
        live.preview(slot: slot, pitch: UInt8(pitch), velocity: UInt8(velocity))
        previewRelease = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(210)) } catch { return }
            self?.stopAudition()
        }
    }

    /// The pitch detector can play a held note through the same safe routes as input monitoring.
    var canMonitorHum: Bool { voiceIsCurrent && monitoringCannotHowl }

    func monitorHum(track: TrackID, pitch: Int) {
        guard canMonitorHum, Note.pitchRange.contains(pitch),
              project?.track(track)?.kind == .instrument, let slot = slots.slots[track] else {
            stopAudition()
            return
        }
        previewRelease?.cancel()
        previewRelease = nil
        live.preview(slot: slot, pitch: UInt8(pitch), velocity: 72)
    }

    func stopAudition() {
        previewRelease?.cancel()
        previewRelease = nil
        live.preview(slot: nil)
    }

    func setLiveTrack(_ track: TrackID?) {
        liveTrack = track
        if let project { publish(project) }
    }

    /// A controller's keys play the song's key and scale: a key outside it sounds the nearest
    /// pitch in it. Kept on this device, never in the song — a take stores the notes as they
    /// sounded, so no song depends on the switch, and the format stays as it is.
    private(set) var keysFollowScale = UserDefaults.standard.bool(forKey: AudioEngine.keysFollowScaleKey)

    /// The song loops: while playing, the playhead goes back to bar 1 at the end of the last bar
    /// that holds a clip, so a beat repeats and a part can be layered over it. A take keeps
    /// recording through every wrap, and each pass becomes a take of its own in the track's take
    /// folder, the newest sounding (Loop record, `LoopRecording`): an audio take is still one file
    /// written without a break, and its passes are regions of it at different offsets. Kept on this
    /// device, never in the song, like the key lock: the file format stays as it is.
    private(set) var loopsSong = UserDefaults.standard.object(forKey: AudioEngine.loopsSongKey) as? Bool ?? true
    private static let loopsSongKey = "loopsSong"
    /// The range the last published song loops over: from bar 1 to the end of its last bar.
    @ObservationIgnored private var songLoop: Range<Tick>?
    /// The meter that loop was measured in.
    @ObservationIgnored private var songMeter = Project().meterMap
    /// The last published song plays something: a note or audio (`LoopRecording.midiTakeRunsFreely`).
    @ObservationIgnored private var songSounds = false

    func setLoopsSong(_ on: Bool) {
        loopsSong = on
        UserDefaults.standard.set(on, forKey: Self.loopsSongKey)
        applyLoop()
    }

    /// The bars the musician drew on the loop strip; nil loops the whole song. Kept for this song
    /// while the app runs, never in the song file (Law 3); a song opened clears it.
    private(set) var loopRegion: Range<Tick>?
    @ObservationIgnored private var drawnMeter: MeterMap?

    /// Loops `region` instead of the whole song, and turns the loop on; nil goes back to the whole
    /// song.
    func setLoopRegion(_ region: Range<Tick>?) {
        loopRegion = region.flatMap { $0.isEmpty ? nil : $0 }
        drawnMeter = loopRegion == nil ? nil : (project?.meterMap ?? songMeter)
        if loopRegion != nil, !loopsSong { setLoopsSong(true) } else { applyLoop() }
    }

    /// Only explicit selections get a receipt. Opening a document also clears the region.
    func selectArrangementLoop(_ region: Range<Tick>?, meter: MeterMap, source: StaticString) {
        setLoopRegion(region)
        if !loopsSong { setLoopsSong(true) }
        DiagnosticLog.app.noteArrangementLoop(loopRegion, meter: meter, source: source)
    }

    /// Publishing an edit updates the next loop. This take still plays the span used to cut it.
    private var playedLoop: Range<Tick>? {
        LoopRecording.playedLoop(region: loopRegion, song: songLoop, capture: midiCapture ?? take?.capture)
    }

    /// Decide once at Record, including a free take over a short or silent song.
    private func captureAtStart(audio: Bool) -> LoopRecording.Capture {
        let freeMIDI = !audio && LoopRecording.midiTakeRunsFreely(songSounds: songSounds, recordsPasses: recordsLoopPasses)
        let runs = LoopRecording.loopRuns(isOn: loopsSong, freeTake: audio, freeMIDITake: freeMIDI,
                                         over: playedLoop, meter: songMeter, timecodeRuns: timecodeRuns)
        return .init(loop: runs ? playedLoop : nil)
    }

    /// Whether a take started now is cut into passes of the loop.
    var recordsLoopPasses: Bool {
        LoopRecording.takeRecordsPasses(isOn: loopsSong, over: playedLoop, meter: songMeter, timecodeRuns: timecodeRuns)
    }

    /// The sender of the timecode chase runs (`MTCChaseInput`): its clock is the master, and the
    /// song's loop rests until it stops, so a wrap cannot throw the song off it.
    var timecodeRuns = false {
        didSet {
            guard timecodeRuns != oldValue else { return }
            applyLoop()
        }
    }

    /// How often the loop has wrapped (`EngineCore.wrapCount`), for the record status line.
    var loopWrapCount: Int64 { core?.wrapCount ?? 0 }

    private func applyLoop() {
        // Follow changes to the document meter, never a guest clock's temporary
        // meter. Keep the span on which an active take was started until it ends.
        if take == nil, midiCapture == nil, let region = loopRegion,
           let old = drawnMeter, let current = project?.meterMap, current != old {
            loopRegion = ArrangementLoopBars.rebase(region, from: old, to: current)
            drawnMeter = loopRegion == nil ? nil : current
        }
        core?.setLoop(activeLoop, wholeSong: loopRegion == nil)
    }

    /// Bar 1 to the end of the last bar a clip, a note or an audio region reaches, in the bars of
    /// the meter the song plays; at least one bar.
    nonisolated static func loopRange(songEnd: Tick, meter: MeterMap) -> Range<Tick>? {
        Arranging.songLoop(songEnd: songEnd, meter: meter)
    }
    private static let keysFollowScaleKey = "keysFollowScale"

    /// Bars of click before Record starts a stopped song: off, one or two. Kept on this device,
    /// never in the song (Law 3), like the loop switch.
    private(set) var countInLength = CountIn.Length(rawValue: UserDefaults.standard.integer(forKey: AudioEngine.countInKey)) ?? .off
    private static let countInKey = "countInBars"
    /// The count-in Record started and no stop has ended yet: its leaf polls the beats left
    /// (`countInBeatsLeft`) while it is set. Observed by that leaf only.
    private(set) var runningCountIn: CountIn?

    func setCountInLength(_ length: CountIn.Length) {
        countInLength = length
        UserDefaults.standard.set(length.rawValue, forKey: Self.countInKey)
    }

    /// Whether a count-in clicks now, before its downbeat.
    var countsIn: Bool { core?.countsIn ?? false }

    /// Beats the running count-in still clicks — 4, 3, 2, 1 — and 0 once the song plays. For its
    /// leaf view, never a view body.
    var countInBeatsLeft: Int {
        guard let runningCountIn, let core else { return 0 }
        return runningCountIn.beatsLeft(remaining: core.countInSamplesLeft)
    }

    func setKeysFollowScale(_ on: Bool) {
        keysFollowScale = on
        UserDefaults.standard.set(on, forKey: Self.keysFollowScaleKey)
        if let project { publish(project) }
    }

    /// The armed audio track; with `auto` monitoring it hears its input.
    @ObservationIgnored private var armedTrack: TrackID?

    @ObservationIgnored private var otherArmedTrack: TrackID?

    func setArmedTrack(_ track: TrackID?, togetherWith other: TrackID? = nil) {
        otherArmedTrack = other
        armedTrack = track
        if let project { publish(project) }
    }

    /// A monitored input can be heard here without feeding back into itself, and soon enough to
    /// play to: only through wired headphones, an interface or a line output — never the device's
    /// own speaker or earpiece, nor a Bluetooth, AirPlay, HDMI or car speaker, which may stand in
    /// the same room and plays 150 ms to 2 s late — and the device's own microphone only through
    /// wired headphones or an interface (sixth night review, 2026-10-23: a room speaker counted as
    /// safe for it). Seventh night review: a headset's or an interface's microphone went into an
    /// AirPlay speaker once the record session kept that route (`.allowAirPlay`), an echo loop
    /// two seconds long. The port types iOS reports decide, so a headphone adapter into a PA
    /// counts as headphones, and a USB speaker or a USB DAC into monitors as an interface — a
    /// device question, not one this code can answer (eighth night review; FOUNDER_INBOX SM4).
    private var monitoringCannotHowl: Bool {
        let route = AVAudioSession.sharedInstance().currentRoute
        let ownMicrophone = route.inputs.isEmpty || route.inputs.contains { $0.portType == .builtInMic }
        let close: Set<AVAudioSession.Port> = ownMicrophone
            ? [.headphones, .usbAudio]
            : [.headphones, .usbAudio, .lineOut]
        return !route.outputs.isEmpty && route.outputs.allSatisfy { close.contains($0.portType) }
    }

    /// A word for the status line. One that replaces the wireless hint leaves the hint unsaid, so
    /// it comes back once that word goes (a Play that plays, a finished export, a route change).
    private func say(_ message: String) {
        if let hintText, notice == hintText { hintedLink = nil }
        notice = message
    }

    /// The status line says once that the sound goes out over Bluetooth or AirPlay and so plays
    /// late (the founder's answer for week 50). Never over a word or an error already standing
    /// there — a pause says why it paused — and only when the link is new, not on every route
    /// change iOS reports while it stays. Back on a cable, the hint goes, if it is still the one
    /// shown. Main actor only.
    private func hintWirelessOutput() {
        let session = AVAudioSession.sharedInstance()
        let outputs: [OutputRouteHint.Link] = session.currentRoute.outputs.map {
            (port: AVAudioSessionPortDescription) -> OutputRouteHint.Link in
            switch port.portType {
            case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP: .bluetooth
            case .airPlay: .airPlay
            default: .wired
            }
        }
        guard let link = OutputRouteHint.wireless(outputs) else {
            if let hintText, notice == hintText { notice = nil }
            hintText = nil
            hintedLink = nil
            return
        }
        // A link not yet named while another word stands stays unnamed until that word goes: a Play
        // that plays, `clearNotices` and the next route change or start ask again.
        guard OutputRouteHint.isNews(outputs, after: hintedLink), lastError == nil, notice == nil || notice == hintText,
              let text = OutputRouteHint.text(for: outputs, reportedLatency: session.outputLatency)
        else { return }
        step("route: wireless output", [("out_ms", session.outputLatency * 1_000)])
        notice = text
        hintText = text
        hintedLink = link
    }

    /// Which input each audio track plays through its strip right now — only where it cannot howl
    /// (`monitoringCannotHowl`), in either mode: headphones pulled with a track set to Always sent
    /// the microphone straight to the speaker, and the song howled (fourth night review,
    /// 2026-10-23). The route change publishes the song again, so monitoring comes back with the
    /// headphones.
    private func monitoring(in project: Project) -> [TrackID: Int] {
        // A temporary voice gesture cannot silently re-enable a closed track monitor.
        guard isTrackInputOpen, monitoringCannotHowl else { return [:] }
        var result: [TrackID: Int] = [:]
        for track in project.tracks where track.kind == .audio {
            switch track.monitor {
            case .input: result[track.id] = track.input ?? 0
            case .auto: if track.id == armedTrack || track.id == otherArmedTrack { result[track.id] = track.input ?? 0 }
            case .off: break
            }
        }
        return result
    }

    /// The right input of every monitored track that records a pair (`Track.inputChannels`) — only
    /// where the interface has it: a pair whose right side never arrives would keep its whole
    /// group of inputs silent (`InputMonitor.read(group:into:stride:frames:)`), so on a one-input
    /// microphone a stereo track monitors its one input in both sides, as it records it.
    private func monitoringRight(in project: Project) -> [TrackID: Int] {
        var result: [TrackID: Int] = [:]
        for (id, left) in monitoring(in: project) {
            guard project.track(id)?.inputChannels == Track.maximumInputChannels, left + 1 < inputChannels else { continue }
            result[id] = left + 1
        }
        return result
    }
    @ObservationIgnored private let log = Logger(subsystem: "com.echoelmusic.studio", category: "audio")

    /// Render calls of the current core, for the ladder's rungs (0 without a core).
    private var renderedBuffers: Double { Double(core?.renderCount ?? 0) }
    /// Render calls of the current core so far: a count that stands still means nothing renders,
    /// whatever `isRunning` says. The Launchpad's clock memory reads it (`Launchpad.KeptClock`).
    var renderCount: UInt64 { core?.renderCount ?? 0 }

    /// One rung of the lifecycle ladder: the diagnostic file first, with an unbuffered write, then
    /// os_log. Only source text and numbers reach the file, never a name a musician typed.
    private func step(_ event: StaticString, because reason: StaticString? = nil,
                      _ fields: [(StaticString, Double)] = [], level: OSLogType = .info) {
        let line = DiagnosticLog.app.note(event, because: reason, fields)
        log.log(level: level, "\(line, privacy: .public)")
    }

    /// A step that failed: the file gets the error's domain and code, os_log its description too.
    private func failed(_ event: StaticString, _ error: any Error) {
        DiagnosticLog.app.note(event, error: error)
        // The description can name a song or a file, so it stays private even in os_log.
        log.error("\(event.description, privacy: .public) — \(error.localizedDescription, privacy: .private)")
    }

    init() {
        plugins = PluginHost()
        plugins.onUnitsChanged = { [weak self] in
            guard let self, let project = self.project else { return }
            self.publish(project)
        }
        timecodeChase.engine = self
        let timecode = self.timecode
        timecodeChase.start = { timecode.start }
        observeConfiguration()
        loadKeptClickSound()
        // Pause where the interruption began. Only ordinary playback can resume, and only when
        // the session allows it; a recording stays ended.
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let type = raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated {
                guard let self else { return }
                switch type {
                case .began:
                    let wasPlaying = self.isPlaying
                    let document = self.documentGeneration()
                    let wasRecording = self.liveSet.busy || self.take != nil || self.hasRecordingIntent?() == true
                    self.liveSet.handle(.interruption, on: self, reason: "Audio interrupted.")
                    self.mpe.stopLiveThru()
                    self.outputBreaks &+= 1
                    self.invalidateVoiceReader()
                    self.step("engine: interruption began", [("buffers", self.renderedBuffers)])
                    self.pauseForAudioChange(self.isPlaying ? "Paused: a call, Siri or another app took the audio." : nil)
                    self.interrupted.began(playing: wasPlaying, recording: wasRecording, document: document)
                case .ended:
                    let document = self.documentGeneration()
                    let restart = self.interrupted.ended(shouldResume: options.contains(.shouldResume),
                                                        document: document)
                    self.step("engine: interruption ended", [("buffers", self.renderedBuffers)])
                    if restart { self.play() }
                    else if options.contains(.shouldResume) { self.resume(after: "interruption ended") }
                    self.closeTemporaryInput()
                default: break
                }
            }
        }
        // Headphones in or out: `auto` monitoring follows, so the speaker never howls. Headphones
        // or an interface gone while playing pause the song instead of moving it to the speaker.
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            let lost = reason == .oldDeviceUnavailable
            MainActor.assumeIsolated {
                guard let self else { return }
                // Losing the interface must silence the song before releasing an idle
                // USB/voice input can restart the graph on the phone speaker.
                if lost, self.liveSet.busy { self.liveSet.stop(interruption: "Audio route changed.") }
                self.step("route: change", [("reason", Double(raw ?? 0)), ("buffers", self.renderedBuffers)])
                if lost { self.interrupted = InterruptionPlayback() }
                if lost, self.isPlaying {
                    self.step("route: output device gone while playing, pausing")
                    self.pauseForAudioChange("Paused: the headphones or the audio interface were disconnected.")
                }
                self.liveSet.routeChanged(on: self, categoryOnly: reason == .categoryChange)
                if reason != .categoryChange {
                    self.outputBreaks &+= 1
                    self.stopVoiceInput()
                }
                self.hintWirelessOutput()
                self.reattachOutputLatency()
                if let project = self.project { self.publish(project) }
            }
        }
        resetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Only paused, never played on: the musician starts it again (round 4, C6).
                let wasPlaying = self.isPlaying || self.playingWhenServicesLost
                self.playingWhenServicesLost = false
                self.pauseForAudioChange(wasPlaying ? "Paused: the audio system restarted. Press Play to go on." : nil)
                self.replaceEngine()
                self.resume(after: "media services reset")
            }
        }
        // The audio system went away; `mediaServicesWereResetNotification` follows when it is back.
        lostObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereLostNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.liveSet.handle(.servicesUnavailable, on: self, reason: "Audio services stopped.")
                self.invalidateVoiceReader()
                self.step("engine: media services lost")
                if self.isPlaying { self.playingWhenServicesLost = true }
                self.pauseForAudioChange(self.isPlaying ? "Paused: the audio system stopped. Press Play to go on once it is back." : nil)
            }
        }
    }

    /// A route change can move the output latency without reconfiguring the engine (the speaker to
    /// Bluetooth at the same rate): the MIDI clock, the timecode and MPE Out are scheduled with the
    /// latency of the output that sounds now, so they land with the sound, not a quarter second early.
    /// Only the latency moves: the timecode's start and MPE's slot stay as they are, mid-song too.
    private func reattachOutputLatency() {
        guard core != nil else { return }
        let latency = AVAudioSession.sharedInstance().outputLatency
        clock.setLatency(latency)
        timecode.setLatency(latency)
        mpe.setLatency(latency)
        step("route: latency reattached", [("out_ms", latency * 1_000)])
    }

    /// Plugging an interface in or out stops the engine and may change its channels and rate.
    /// The notification names one engine, so a new engine is observed anew.
    private func observeConfiguration() {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hardwareChanged() }
        }
    }

    /// After the media services reset, the engine and every node attached to it are dead: Apple's
    /// guidance is to drop them and build new ones, not to start them again. The nodes are
    /// forgotten without a detach (they belong to the dead engine, and detaching them from the new
    /// one would raise). The core and the song stay: they hold no audio object. The recorder goes:
    /// a running take ends at the reset (`endTakeBeforeRebuild`; its file is written out after this
    /// from its own recorder's ring), and a reused recorder would join the input after the reset
    /// onto it, early by the gap. The next `configure` builds the graph on the new engine, now or
    /// on the foreground return.
    private func replaceEngine() {
        liveSet.handle(.servicesUnavailable, on: self, reason: "Audio services restarted.")
        invalidateVoiceReader()
        outputBreaks &+= 1
        endTakeBeforeRebuild()
        step("engine: replace after media services reset")
        // In the background the new graph is not started (`resume` waits for the foreground):
        // the app may be suspended next, so the lights hear it first.
        if isInBackground { tellSuspending() }
        engine.stop()
        mpe.endStream()
        clock.endStream()
        sourceNode = nil
        tappedNode = nil            // the stream tap went with the old engine; the rebuild adds it again
        sinkNode = nil
        recorder = nil
        isRunning = false
        isInputOpen = false
        inputChannels = 0
        engine = AVAudioEngine()
        observeConfiguration()
    }

    /// Called just before a new output rate replaces the engine core: the plugins are about to
    /// be loaded again at that rate, so the app absorbs their current settings into the song and
    /// returns it (R6).
    @ObservationIgnored var beforeRateChange: (() -> Project?)?

    /// Called when something other than the transport's own Stop pauses the song, or a followed
    /// clock moves its playhead; the record controller ends a running take there, so it never
    /// runs on over a paused song (R10) or across a jump.
    @ObservationIgnored var onPausedFromOutside: (() -> Void)?
    /// Called when the playing song is about to stop, by any door, or a followed clock is about to
    /// move its playhead: the open camera ends its film there. At the moment itself, for a DAW that
    /// locates sends Stop, Song Position and Continue at once, and a view sees none of it. Not while
    /// the song waits for that clock's Start.
    @ObservationIgnored var onPlayingSongWillBreak: (() -> Void)?
    /// Told, synchronously, just before the idle engine stops in the background and the app may
    /// be suspended at once — so a light output leaves its rig dark while frames can still leave.
    /// One entry per listener (each iPad window's connections), keyed by its identity.
    @ObservationIgnored private var suspendingListeners: [ObjectIdentifier: @MainActor () -> Void] = [:]

    func onSuspending(_ listener: AnyObject, _ action: (@MainActor () -> Void)?) {
        suspendingListeners[ObjectIdentifier(listener)] = action
    }

    /// Every listener hears that the engine stops in the background now.
    private func tellSuspending() {
        for listener in suspendingListeners.values { listener() }
    }
    /// The graph came back up after it was down — the launch, a call's end, a reset, a new
    /// interface, the foreground return, a retry or Restart audio: what waited for the audio can
    /// go on now (a song that monitors always opens its input).
    @ObservationIgnored var onAudioBack: (() -> Void)?
    /// Called when Play starts a fresh status line; the document controller drops the last
    /// export's loudness from beside the messages there.
    @ObservationIgnored var onPlay: (() -> Void)?
    /// All automatic transport sources share the same audio-loss interlock.
    var externalTransportHeld: Bool { timecodeChase.pausedForAudio }

    /// External clock Stop and Locate still allow the next timecode run.
    /// A route loss, interruption or audio fault instead needs a successful Play.
    private func pauseForAudioChange(_ message: String?) {
        pauseFromOutside(message)
        timecodeChase.setAudioHold(true)
    }

    /// Counts `pauseFromOutside`, so `canPlay` can tell that its own repair stopped the song.
    @ObservationIgnored private var pausesFromOutside = 0

    /// The song paused by a call, Siri, a media reset, lost headphones, a rebuilt graph or a
    /// followed clock's Stop. `message` goes to the status line until the next Play. A running
    /// take stops capturing before the song pauses (`endTakeFromOutside`).
    func pauseFromOutside(_ message: String?) {
        pausesFromOutside &+= 1
        endTakeFromOutside()
        pause()
        mpe.endStream()
        clock.endStream()
        if let message { say(message) }
        onPausedFromOutside?()
        suspendOnceIdle()
    }

    /// Playing kept the engine up in the background; stopped there, it must not stay up silent.
    /// After the caller is done: inside configure (a rate change) the graph is still being rebuilt.
    private func suspendOnceIdle() {
        guard isInBackground else { return }
        Task { [weak self] in self?.suspendIfIdleInBackground() }
    }

    /// The running take stops capturing input NOW — before the song pauses, the playhead jumps or
    /// the graph is rebuilt — and counts as ended; the record controller writes it out (`endTake`)
    /// when `onPausedFromOutside` reaches it. Input after this moment would join the take at a
    /// playhead that stands still or has jumped, bars from where it was played.
    private func endTakeFromOutside() {
        guard let take else { return }
        take.recorder.disarm()
        takeLife.endedFromOutside()
    }

    /// A graph rebuilt under a running take — a route change, a new sample rate, a media services
    /// reset, Restart audio — ends it first, with what it captured, and pauses the song once: the
    /// take's recorder is never fed again, the new graph gets a recorder of its own, and the file
    /// drains from the take's own ring (review 2026-10-28, 2.1). A take already ending from
    /// outside is disarmed again and announced no second time.
    private func endTakeBeforeRebuild() {
        liveSet.handle(.rebuild, on: self, reason: "The audio engine restarted.")
        guard let take else { return }
        take.recorder.disarm()
        guard takeLife.phase == .recording else { return }
        step("record: take ends before rebuild")
        pauseForAudioChange("Paused: the audio setup changed, so the take ended. It keeps what it recorded.")
    }

    /// Rebuilds the graph after an interruption or a reset. Also when the last start failed: such
    /// an event can be what lets it succeed. Not in the background — the foreground return heals —
    /// unless the engine stays up there to hear a followed clock's Start.
    private func resume(after reason: StaticString) {
        guard wantsAudio, suspendedInput == nil, mayRebuildNow else { return }
        // An interruption's end can come late, after the foreground return or a Play already
        // brought the graph back: rebuilding a running engine would cut the song for nothing.
        // A reset stopped the engine first, so it always rebuilds.
        guard !(isRunning && engine.isRunning) else {
            step("engine: already running", because: reason)
            return
        }
        step("engine: rebuilding", because: reason)
        recovery.reset()
        configure(input: wantsInput)
        cameBack()
    }

    /// Tells `onAudioBack` when the graph that was down runs again.
    private func cameBack() {
        if isUp { onAudioBack?() }
    }

    /// Playing, recording, monitoring or following a clock can keep the audio graph active
    /// while the app is in the background.
    private var mayRebuildNow: Bool {
        !isInBackground || needsBackgroundAudio
    }

    private var needsBackgroundAudio: Bool {
        AudioRecoveryPolicy.needsAudio(playing: isPlaying, recording: take != nil || liveSet.busy,
                                      monitoring: project.map { !monitoring(in: $0).isEmpty } ?? false,
                                      following: followsExternalClock && (clockSourceConnected || clockSourceGone != nil))
    }

    /// Rebuilds the graph for the interface now attached, unless it already matches and runs.
    private func hardwareChanged() {
        // Not while stopped: configuring can itself post this notification, and a failed start
        // answered here would retry without end. The retry and Restart audio cover that case.
        guard isRunning else { return }
        // Before the output is asked for its format: a crash in that query reads as its own step.
        step("engine: configuration change", [("buffers", renderedBuffers)])
        let output = engine.outputNode.outputFormat(forBus: 0)
        let channels = Self.usableChannels(output.channelCount)
        step("graph: output format", [("ch", Double(output.channelCount)), ("Hz", output.sampleRate)])
        if engine.isRunning, channels == outputChannels, output.sampleRate == core?.sampleRate {
            // The output may be unchanged even after an input-only reconfiguration.
            // routeChanged leaves pending permission alone and drains a running take.
            if liveInputReserved { liveSet.routeChanged(on: self, categoryOnly: true) }
            return
        }
        configure(input: wantsInput)
        cameBack()
    }

    /// Channels the graph renders: at least the stereo pair, at most what a track can name.
    nonisolated private static func usableChannels(_ count: AVAudioChannelCount) -> Int {
        Swift.min(Swift.max(Int(count), 2), Track.outputChannelLimit)
    }

    func start() {
        guard !isRunning else { return }
        wantsAudio = true
        configure(input: false)
        cameBack()
    }

    /// The user asks for audio again after the automatic tries ran out.
    func restartAudio() {
        guard !isInBackground || !recovery.waitingForForeground else { return }
        step("engine: restart asked")
        wantsAudio = true
        suspendedInput = nil
        recovery.reset()
        configure(input: wantsInput)
        cameBack()
    }

    /// The graph as it was before the background, or rebuilt when iOS stopped it underneath.
    private func wake(_ reason: StaticString) {
        guard !isInBackground || !recovery.waitingForForeground else { return }
        guard let input = suspendedInput else {
            healIfStopped(reason)
            return
        }
        suspendedInput = nil
        step("engine: resume from background")
        recovery.reset()
        configure(input: input)
        if let project { publish(project) }
        cameBack()
    }

    /// Rebuilds the graph when iOS stopped it without telling (an interruption without `.ended`),
    /// so Play never runs a transport over a stopped engine (R2).
    private func healIfStopped(_ reason: StaticString) {
        guard wantsAudio, suspendedInput == nil, !engine.isRunning else { return }
        step("engine: stopped underneath, rebuilding", because: reason)
        recovery.reset()
        configure(input: wantsInput)
        cameBack()
    }

    /// While the song plays, once a second: a render count that stood still for two seconds means
    /// the source node is no longer called although the engine may say it runs — the transport
    /// would go on over silence. The step is written first, then the graph is rebuilt at the same
    /// rate, which keeps the core, the playhead and the voices (`configure`). On the main actor,
    /// never on the render thread; it reads the count the render thread already publishes. It ends
    /// by itself when the song stops, and the next Play starts it again.
    private func watchRendering() {
        guard watchTask == nil else { return }
        let origin = ContinuousClock.now
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                guard self.isPlaying else {
                    _ = self.watchdog.look(count: 0, at: ContinuousClock.now - origin, playing: false)
                    self.watchTask = nil
                    self.loadShown = nil
                    return
                }
                self.lookAtRendering(at: ContinuousClock.now - origin)
                self.updateLockScreen()
            }
        }
    }

    /// Seconds of play since the render load was last written to the diagnostics log, and the
    /// seconds read since then, merged.
    @ObservationIgnored private var loadSeconds = 0
    @ObservationIgnored private var loadWindow = RenderLoad.Reading()
    /// When the window started: a watch already running when Play came keeps its own tick, so
    /// its first tick can come a moment after Play.
    @ObservationIgnored private var loadWindowStart = ContinuousClock.now

    /// Play starts a fresh window of render load.
    private func startLoadWindow() {
        loadSeconds = 0
        loadWindow = RenderLoad.Reading()
        loadShown = nil
        loadWindowStart = ContinuousClock.now
        _ = core?.load.take()
    }

    /// Each second of play, the load of that second goes to the load line (`loadShown`). Every
    /// ten, the ten seconds merged go to the diagnostics log — as an error when the engine's
    /// render alone overran its frames' time or its sample time jumped, so a shared log shows
    /// trouble where it happened instead of a guess. A window starts at Play
    /// (`startLoadWindow`): a pause's idle callbacks are not counted.
    private func reportLoad(of core: EngineCore) {
        let second = core.load.take()
        // A tick soon after Play (a Stop and Play within one second keeps the watch's tick) has
        // measured only a moment, maybe no callback at all: the log keeps it, the line waits for
        // the next whole second instead of calling it one.
        guard ContinuousClock.now - loadWindowStart >= .milliseconds(900) || loadShown != nil else {
            loadWindow = loadWindow.merging(second)
            return
        }
        let session = AVAudioSession.sharedInstance()
        loadShown = LoadShown(reading: second, bufferSeconds: session.ioBufferDuration,
                              outputSeconds: session.outputLatency)
        loadWindow = loadWindow.merging(second)
        loadSeconds += 1
        guard loadSeconds >= 10 else { return }
        loadSeconds = 0
        let load = loadWindow
        loadWindow = RenderLoad.Reading()
        guard load.callbacks > 0 || load.isTroubled else { return }
        step("engine: render load", [("callbacks", Double(load.callbacks)), ("peak", load.peak),
                                      ("over50", Double(load.overHalf)), ("over75", Double(load.overThreeQuarters)),
                                      ("over100", Double(load.overBudget)), ("gaps", Double(load.discontinuities)),
                                      ("silent", Double(load.silent))],
             level: load.isTroubled ? .error : .info)
    }

    private func lookAtRendering(at now: Duration) {
        guard let core else { return }
        reportLoad(of: core)
        let playing = isPlaying && suspendedInput == nil && wantsAudio
        switch watchdog.look(count: core.renderCount, at: now, playing: playing) {
        case .fine:
            return
        case .heal(let stalled):
            let seconds = Double(stalled.components.seconds) + Double(stalled.components.attoseconds) / 1e18
            step("engine: render stalled, rebuilding", [("s", seconds), ("buffers", renderedBuffers),
                                                         ("running", engine.isRunning ? 1 : 0)], level: .error)
            guard engine.isRunning else {
                healIfStopped("render stalled")
                return
            }
            recovery.reset()
            configure(input: wantsInput)
            cameBack()
        case .gaveUp:
            // Rebuilt and still silent: the song pauses (a take ends with what it has) and Play
            // becomes Restart audio, the one door that rebuilds a graph the engine calls running.
            step("engine: render still stalled after rebuilds", [("buffers", renderedBuffers)], level: .error)
            pauseForAudioChange("The audio stopped responding, so the song paused. Tap Restart Audio.")
            isStalled = true
        }
    }

    /// The controller also knows about MIDI takes, which do not own an audio input recorder.
    @ObservationIgnored var hasRecordingIntent: (() -> Bool)?

    func installLockScreen() {
        guard lockScreen == nil else { return }
        lockScreen = LockScreenTransport(play: { [weak self] in
            guard let self, !self.isPlaying else { return }
            self.play()
        }, pause: { [weak self] in
            guard let self else { return }
            // Someone's press, unlike a call: a jam does not start this phone again by itself.
            JamRegistry.shared.stoppedByHand(self)
            self.pauseForAudioChange(nil)
        })
        updateLockScreen()
    }

    private func updateLockScreen(at requested: Tick? = nil) {
        guard let lockScreen, let project else { return }
        let tick = requested ?? (isPlaying ? playheadTick(in: project) : restingTick)
        lockScreen.update(title: project.name, seconds: playedTempoMap(of: project).seconds(at: tick), playing: isPlaying)
    }

    /// Suspend an idle graph and preserve its transport for the foreground return.
    func enterBackground() {
        if needsBackgroundAudio { stopVoiceInput() }
        else { invalidateVoiceReader() }
        isInBackground = true
        liveSet.handle(.background, on: self, reason: "App moved to the background.")
        suspendIfIdleInBackground()
    }

    /// Stops the audio while in the background with nothing to play, record or follow. Also when
    /// a pause from outside or the end of a take leaves the app that idle after it went there.
    private func suspendIfIdleInBackground() {
        guard isInBackground, isRunning, !needsBackgroundAudio else { return }
        step("engine: suspend in background", [("buffers", renderedBuffers)])
        tellSuspending()
        suspendedInput = wantsInput
        if wantsInput { idleInput.suspended(document: documentGeneration()) }
        engine.stop()
        mpe.endStream()
        clock.endStream()
        isRunning = false
        // A stopped graph hears no input: said here like every other stop (`configure`,
        // `replaceEngine`). It stood open while suspended, so `closeInput` rebuilt — and started —
        // the graph in the background, and `wake` then reopened the input it had just closed.
        isInputOpen = false
        step("session: deactivate")
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Back in the foreground, or asked to play while suspended: the graph as it was. A graph that
    /// stayed up through the background — a followed clock keeps it — did not come back, but what
    /// waited for the app to be in front can go on now: the input opens only there (fifth night
    /// review, 2026-10-23: a song that monitors always stayed deaf for the clock's next run).
    func enterForeground() {
        let stayedUp = isUp
        isInBackground = false
        if recovery.waitingForForeground { recovery.reset() }
        if let restore = idleInput.foreground(document: documentGeneration(),
                                              microphoneGranted: AVAudioApplication.shared.recordPermission == .granted) {
            wantsInput = restore
            if suspendedInput != nil {
                suspendedInput = restore
            } else if restore && !isInputOpen {
                // Remote Play already woke the output. Restore the input without interrupting the song.
                configure(input: true, preservingTransport: true)
                cameBack()
                return
            }
        }
        wake("foreground")
        if stayedUp { cameBack() }
    }

    /// The graph is built and the audio session runs it: opening the input now can succeed. Not
    /// during a call, Siri or a lost audio system, which stop the engine under the app.
    var isUp: Bool { isRunning && engine.isRunning }
    /// The input can be opened now: the audio runs, and the app is in front — iOS does not let an
    /// app start recording from the background, so the foreground return opens it (`onAudioBack`).
    var canOpenInputNow: Bool { isUp && !isInBackground }

    /// A temporary USB or voice input never silently enables song monitoring.
    var isTrackInputOpen: Bool { isInputOpen && wantsInput }

    /// Opens the input for recording, asking for microphone permission first. False when it is
    /// denied or the interface cannot be used; playback keeps running either way.
    func openInput(while stillNeeded: () -> Bool) async -> Bool {
        await requestInput(forTrack: true, while: stillNeeded)
    }

    private func requestInput(forTrack: Bool, while stillNeeded: () -> Bool) async -> Bool {
        guard !isInBackground, stillNeeded() else { return false }
        // Suspended in the background: the graph stays down, and iOS does not let an app start
        // recording from there. An input that was open comes back at the return (`wake`); a closed
        // one stays closed until it is asked for in front.
        if let suspended = suspendedInput {
            if suspended && forTrack { wantsInput = true }
            return suspended && forTrack
        }
        if isInputOpen {
            if forTrack { claimTrackInput() }
            return true
        }
        let permitted = await AVAudioApplication.requestRecordPermission()
        guard !Task.isCancelled, !isInBackground, stillNeeded() else { return false }
        guard permitted else {
            lastError = "Echoelmusic may not use the microphone. Allow it in Settings."
            microphoneDenied = true
            return false
        }
        microphoneDenied = false
        // A permission sheet may have outlived a route, a call or another request that opened the input.
        if isInputOpen {
            if forTrack { claimTrackInput() }
            return true
        }
        guard canOpenInputNow else { return false }
        if forTrack { wantsInput = true }
        configure(input: true, preservingTransport: true)
        if let project { publish(project) }
        // Refused now: nothing is armed, so nothing asks for it again.
        if forTrack { wantsInput = isInputOpen }
        return isInputOpen
    }

    /// An explicitly armed or monitored track can retain an already open input.
    private func claimTrackInput() {
        guard !wantsInput else { return }
        wantsInput = true
        if let project { publish(project) }
    }

    /// Reserve before the speech permission sheet, including when another window is open.
    func reserveVoiceInput() -> UInt64? {
        guard canOpenInputNow, !streamReserved, take == nil, hasRecordingIntent?() != true,
              let id = inputLease.acquire(.voice) else { return nil }
        voiceRequest = id
        return id
    }

    /// Channel one of the existing sink. Re-check the same owner after every suspension.
    func startVoiceInput(id: UInt64, while stillNeeded: () -> Bool) async -> Bool {
        let document = documentGeneration()
        let breaks = outputBreaks
        @MainActor func valid() -> Bool {
            inputLease.holds(.voice, id: id) && !Task.isCancelled && voiceCapture == nil &&
                documentGeneration() == document && !streamReserved && take == nil &&
                hasRecordingIntent?() != true && stillNeeded()
        }
        guard valid(), canOpenInputNow else { return false }
        let opened = await requestInput(forTrack: false, while: { valid() && self.outputBreaks == breaks })
        guard opened, valid(), canOpenInputNow, let recorder, let rate = sampleRate,
              rate.isFinite, rate > 0, recorder.voice.start() else { return false }
        voiceCapture = (recorder.voice, document, outputBreaks, rate)
        return true
    }

    var voiceSampleRate: Double { voiceCapture?.rate ?? 0 }
    var voiceInputID: UInt64? { voiceRequest }

    var voiceIsCurrent: Bool {
        guard let voiceCapture, voiceInputReserved, !streamReserved else { return false }
        return voiceCapture.buffer === recorder?.voice && voiceCapture.document == documentGeneration()
            && voiceCapture.breaks == outputBreaks && canOpenInputNow && isInputOpen
    }

    func readVoiceInput() -> [Float]? {
        guard voiceIsCurrent else { return nil }
        return voiceCapture?.buffer.drain()
    }

    private func invalidateVoiceReader() {
        guard let id = voiceRequest, inputLease.release(.voice, id: id) else { return }
        voiceRequest = nil
        guard let voiceCapture else { return }
        voiceCapture.buffer.stop()
        self.voiceCapture = nil
        stopAudition()
    }

    func stopVoiceInput() {
        guard voiceInputReserved else { return }
        invalidateVoiceReader()
        closeTemporaryInput()
    }

    func closeInput() {
        // The archive owns the sink through the final disk flush. A real route loss
        // ends it through the route/interruption handlers, never a competing UI request.
        guard !liveInputReserved else { return }
        invalidateVoiceReader()
        idleInput = IdleInputRestoration()
        wantsInput = false
        // Suspended in the background: the return builds the graph without the input, instead of
        // a rebuild — and a start — in the background now.
        if suspendedInput != nil {
            suspendedInput = false
            return
        }
        guard isInputOpen else { return }
        configure(input: false, preservingTransport: true)
        if let project { publish(project) }
    }

    /// Builds the graph from scratch for playback, or playback plus input. A take recording until
    /// here ends first, with what it captured (`endTakeBeforeRebuild`).
    private func configure(input requestedInput: Bool, preservingTransport: Bool = false) {
        guard !isInBackground || !recovery.waitingForForeground else { return }
        if voiceCapture != nil { invalidateVoiceReader() }
        discardInputPositionFromAnotherSong()
        let input = requestedInput && !(isInBackground && idleInput.waiting)
        outputBreaks &+= 1
        retryTask?.cancel()
        retryTask = nil
        endTakeBeforeRebuild()
        step("engine: stop for configure", [("input", input ? 1 : 0)])
        engine.stop()
        mpe.endStream()
        // A running song can keep the same core through a microphone change.
        if !isPlaying { clock.endStream() }
        if preservingTransport, inputPosition == nil, let core {
            inputPosition = InputGraphPosition(core: core, playing: isPlaying, document: documentGeneration())
        }
        isRunning = false
        isInputOpen = false
        if let sinkNode {
            step("graph: detach sink node")
            engine.detach(sinkNode)
            self.sinkNode = nil
        }
        // Never a recorder from before this build, and never a take's: the graph records through
        // a new recorder every time it is built. A take that ran until here ended above and keeps
        // its own — its file drains from that ring. A recorder that outlived a rebuild would join
        // the input after the gap straight onto the input before it, early by the gap and at the
        // latency of a route the take was not stamped for (review 2026-10-28, 2.1).
        recorder = nil
        if let sourceNode {
            removeStreamTap()
            step("graph: detach source node")
            engine.detach(sourceNode)
            self.sourceNode = nil
        }
        do {
            let session = AVAudioSession.sharedInstance()
            if input {
                step("session: configure playAndRecord")
                // AirPlay allowed too: without it, opening the input moved a song playing on an
                // AirPlay speaker back to the device's own speaker (sixth night review, 2026-10-23).
                try session.setCategory(.playAndRecord, mode: .default,
                                        options: [.defaultToSpeaker, .allowBluetoothA2DP, .allowAirPlay])
            } else {
                step("session: configure playback")
                try session.setCategory(.playback, mode: .default, options: [])
            }
            // 48 kHz and a 512-frame buffer, as the earlier app asked on devices (`SessionPreference`,
            // AUD 2026-11-01): Studio asked for nothing and played at whatever buffer another app or
            // the route left. Wishes iOS may refuse — the session then plays on with its own values,
            // and the refusal is on record.
            step("session: prefer rate", [("Hz", SessionPreference.sampleRate)])
            do {
                try session.setPreferredSampleRate(SessionPreference.sampleRate)
            } catch {
                failed("session: preferred rate refused", error)
            }
            step("session: prefer buffer", [("frames", Double(SessionPreference.bufferFrames))])
            do {
                try session.setPreferredIOBufferDuration(SessionPreference.bufferDuration(atRate: SessionPreference.sampleRate))
            } catch {
                failed("session: preferred buffer refused", error)
            }
            step("session: activate")
            try session.setActive(true)
            // iOS turns the buffer's duration back into frames at the rate it granted: at another
            // rate the buffer is asked again, so it stays 512 frames (the earlier app's #961).
            if SessionPreference.asksAgain(asked: SessionPreference.sampleRate, granted: session.sampleRate) {
                step("session: prefer buffer at the granted rate", [("Hz", session.sampleRate)])
                do {
                    try session.setPreferredIOBufferDuration(SessionPreference.bufferDuration(atRate: session.sampleRate))
                } catch {
                    failed("session: preferred buffer refused", error)
                }
            }
            // Every output the interface has, so a track can play on 3/4, 5/6 …
            let available = session.maximumOutputNumberOfChannels
            if available > 2, session.outputNumberOfChannels != available {
                step("session: prefer output channels", [("ch", Double(available))])
                try? session.setPreferredOutputNumberOfChannels(available)
            }
            // Every input too, so a track can record from input 3 of a mixer or interface.
            if input, session.maximumInputNumberOfChannels > 1,
               session.inputNumberOfChannels != session.maximumInputNumberOfChannels {
                step("session: prefer input channels", [("ch", Double(session.maximumInputNumberOfChannels))])
                try? session.setPreferredInputNumberOfChannels(session.maximumInputNumberOfChannels)
            }

            // The first touch of the output node on a new engine makes it.
            step("graph: read output format")
            let output = engine.outputNode.outputFormat(forBus: 0)
            let sampleRate = output.sampleRate > 0 ? output.sampleRate : 48_000
            let channels = Self.usableChannels(output.channelCount)
            let format: AVAudioFormat?
            if channels > 2 {
                let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels))
                format = layout.map { AVAudioFormat(standardFormatWithSampleRate: sampleRate, channelLayout: $0) }
            } else {
                format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)
            }
            guard let format else { throw EngineError.noFormat }

            // A new output rate needs a new core; the same rate keeps the playhead and the voices.
            let current: EngineCore
            if let existing = core, existing.sampleRate == sampleRate {
                current = existing
            } else {
                // A rate change mid-session (an interface plugged in, another app): the song
                // stops, the playhead stays where it was, and the plugins' settings since the last
                // save reach the song before they are loaded again at the new rate (ultra-audit
                // R6). A take ended at the top of this rebuild, and the song paused with it.
                let resumes = core != nil
                if resumes {
                    if isPlaying, inputPosition == nil {
                        pauseForAudioChange("The song stopped: the audio interface changed its sample rate. Press Play to go on.")
                    }
                    if let fresh = beforeRateChange?() { project = fresh }
                }
                defer { if inputPosition == nil, resumes { seek(toTick: restingTick) } }
                current = EngineCore(sampleRate: sampleRate, preview: preview, body: modulation)
                current.setClickEnabled(clickEnabled)
                current.setClickLevel(ClickLevel.gain(decibels: clickLevelDB))
                current.clickSound.set(clickSample)
                current.setHeadphoneSpatial(headphoneSpatial)
                // Nothing over −1 dBFS reaches the device (`EngineCore.guards`); exports stay as mixed.
                current.setOutputGuard(true)
                current.setLaunchQuantum(self.session.quantum)
                self.session.reset()
                core = current
                slots = SlotAssigner(capacity: current.slotCapacity)
                heard = nil                  // a new core plays nothing yet, so nothing to fade
                isPlaying = inputPosition?.playing ?? false
                runningCountIn = nil
                if let project { publish(project) }
                inputPosition?.restore(on: current)
            }
            // The input may have stopped while this graph was suspended. Even when
            // reusing the core at the same rate, wait for a fresh breath.
            heardMembranes = HeardHistory(capacity: 512, forgetAfter: 0.5)
            lastMembraneSample = nil
            current.membrane.set(membrane, restarting: true)
            // A song at rest starts on the line the ruler shows. The core may stand elsewhere: at bar 1
            // when a call kept it from being made, or where the tempo before a change during a call put
            // that line. Only when it does, for a seek ends the notes held live.
            if !isPlaying, restingTick == cue.returnTick, let project,
               current.positionForGraphRestore != TimeConversion(tempoMap: playing(project).tempoMap, sampleRate: sampleRate)
                   .sample(at: restingTick) {
                seek(toTick: restingTick)
            }

            current.load.restart()
            let node = Self.makeSourceNode(format: format, core: current)
            step("graph: attach source node", [("Hz", sampleRate), ("ch", Double(channels))])
            engine.attach(node)
            sourceNode = node
            if channels > 2 {
                // Straight to the interface: the main mixer would fold the discrete channels to its own layout.
                step("graph: connect source → output")
                engine.connect(node, to: engine.outputNode, format: format)
            } else {
                step("graph: connect source → main mixer")
                engine.connect(node, to: engine.mainMixerNode, format: format)
                // A multichannel graph before this one took the mixer off the output.
                step("graph: connect main mixer → output")
                engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
            }
            if outputChannels != channels {
                outputChannels = channels
                if let project { publish(project) }
            }

            if input {
                // Connect only in the input's own format, and only when it runs at the output rate:
                // a mismatch is refused here instead of raising inside AVAudioEngine. The first
                // touch of the input node makes it — where the earlier app's input crashes raised
                // (fifth night review, 2026-10-23: this step had no line of its own).
                step("graph: open input node")
                let inputFormat = engine.inputNode.inputFormat(forBus: 0)
                guard inputFormat.commonFormat == .pcmFormatFloat32 else { throw EngineError.inputEncoding }
                guard inputFormat.channelCount > 0, inputFormat.sampleRate == sampleRate else {
                    throw EngineError.inputUnusable(inputFormat.sampleRate, sampleRate)
                }
                let recorder = InputRecorder(core: current, sampleRate: sampleRate,
                                             inputChannels: Int(inputFormat.channelCount))
                let sink = InputRecorder.makeSinkNode(recorder)
                step("graph: attach sink node", [("ch", Double(inputFormat.channelCount))])
                engine.attach(sink)
                sinkNode = sink
                self.recorder = recorder
                step("graph: connect input → sink")
                engine.connect(engine.inputNode, to: sink, format: inputFormat)
            }

            installStreamTap()
            clock.attach(current, sampleRate: sampleRate, latency: session.outputLatency)
            timecode.attach(current, sampleRate: sampleRate, latency: session.outputLatency)
            mpe.start()
            mpe.attach(current, sampleRate: sampleRate, latency: session.outputLatency, modulation: modulation)
            if reportTask == nil { pollLaunchReports() }
            step("engine: start")
            try engine.start()
            // The session's own values after the start: what it granted of the rate and the buffer
            // asked for above (Apple QA1631: any such wish is a hint). out_Hz=0 shows an output that
            // reported no rate before the 48 kHz fallback above. `buffers` counts render calls: a
            // later rung that repeats it while the engine is said to run means nothing renders.
            step("engine: started", [("Hz", session.sampleRate), ("out_Hz", output.sampleRate),
                                     ("io_ms", session.ioBufferDuration * 1_000),
                                     ("in_ms", session.inputLatency * 1_000),
                                     ("out_ms", session.outputLatency * 1_000),
                                     ("buffers", Double(current.renderCount))])
            inputPosition = nil
            isRunning = true
            isInputOpen = input
            if input { step("graph: read input channels") }
            inputChannels = input ? Int(engine.inputNode.inputFormat(forBus: 0).channelCount) : 0
            lastError = nil
            isStalled = false
            recovery.reset()
            // The last snapshot's monitoring saw another input state: it was sent while the graph
            // was down (a new core above, a reset in the background, a failed try). Nothing else
            // would send the song again until an unrelated change, so a monitored track would
            // stay without its input.
            if isInputOpen != snapshotSawInput, let project { publish(project) }
            hintWirelessOutput()
        } catch {
            failed("engine: configure failed", error)
            lastError = error.localizedDescription
            let systemError = error as NSError
            let startDenied = systemError.domain == NSOSStatusErrorDomain
                && systemError.code == AVAudioSession.ErrorCode.cannotStartPlaying.rawValue
            if recovery.deferIfStartDenied(inBackground: isInBackground, startDenied: startDenied) {
                step("engine: playback start denied in background, waiting for foreground", level: .error)
                tellSuspending()
                suspendedInput = wantsInput
                if isPlaying {
                    pauseForAudioChange("Audio paused in the background. Return to the app, then press Play.")
                }
                isStalled = false
                lastError = "Audio could not start in the background. Return to the app to restart it."
                return
            }
            // A rebuild that failed in the background with nothing playing leaves an idle app the
            // system may suspend: the lights hear it as they would a suspend.
            if isInBackground && !isPlaying { tellSuspending() }
            // An input that cannot open must not take playback down with it, and says so: the
            // successful playback start would otherwise clear the only word about it.
            if input {
                // Our own reasons say what to change (a rate mismatch, no input); the system's do not.
                let reason = (error as? EngineError)?.errorDescription.map { " " + $0 } ?? ""
                // A take that ran into this rebuild ended at its top, and the song paused with it:
                // the line says so, since an error hides the pause notice.
                let wasRecording = take != nil
                configure(input: false)
                guard isRunning else { return }
                lastError = "The audio input could not be opened." + reason
                    + (wasRecording ? " The take ended and keeps what it recorded." : " Playback goes on without it.")
                return
            }
            // Never a log-only catch: a short settle, then again, a few times (R1).
            guard let wait = recovery.failed() else {
                step("engine: automatic tries used up", level: .error)
                isStalled = true
                lastError = "Audio could not start. Tap Restart Audio once the call or the other app using audio has ended."
                return
            }
            let seconds = Double(wait.components.seconds) + Double(wait.components.attoseconds) / 1e18
            step("engine: trying again", [("s", seconds)])
            retryTask = Task { [weak self] in
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled, let self, self.wantsAudio, !self.isRunning,
                      self.suspendedInput == nil, self.mayRebuildNow else { return }
                self.configure(input: self.wantsInput)
                self.cameBack()
            }
        }
    }

    /// Starts writing the input to `url` from the next input block.
    /// `channel` is the input to record, 0-based; one the input lacks is refused and said. With
    /// `stereo` the take records `channel` and the input after it into a two-channel file, left and
    /// right — when the interface has both; otherwise one channel, as a mono track would.
    func beginTake(url: URL, channel: Int, stereo: Bool, other: (url: URL, channel: Int)? = nil,
                   onSingleLimit: @escaping @MainActor @Sendable (URL) -> Void) throws {
        // Not while the last take is still being written out: a second writer would drain the same
        // ring, arming would reset the start that take still reads, and its drain task would be lost.
        // Each refusal is said: Record that does nothing looks like Record that records.
        if let takeRefusal, lastError == takeRefusal { lastError = nil }
        takeRefusal = nil
        guard takeLife.canBegin else {
            refuseTake("The last take is still being saved. Press Record again in a moment.")
            throw EngineError.inputClosed
        }
        guard isTrackInputOpen, let recorder, let core else {
            refuseTake("Recording did not start: the audio input is closed. Arm the track again.")
            throw EngineError.inputClosed
        }
        if let refusal = InputLanes.refusal(channel: channel, available: inputChannels) {
            refuseTake(refusal)
            throw EngineError.inputClosed
        }
        let pair = stereo && channel + 1 < inputChannels
        var second: (URL, PairedInputTake)?
        if let other {
            guard pair, other.channel >= 0, other.channel + 1 < inputChannels,
                  abs(other.channel - channel) >= 2, let group = recorder.simultaneous else {
                refuseTake("Choose two different stereo input pairs available on this interface.")
                throw EngineError.inputClosed
            }
            second = (other.url, group)
        }
        let writer: TakeWriter
        do {
            writer = try TakeWriter(url: url, sampleRate: core.sampleRate, channels: pair ? 2 : 1,
                                    ring: recorder.single.ring, other: second)
        } catch {
            failed("record: file not opened", error)
            refuseTake("Recording did not start: its file could not be made. Check free space and try again.")
            throw error
        }
        let session = AVAudioSession.sharedInstance()
        // The musician plays to what the headphones play, so a pair that plays later than it reports
        // (its measured offset, `outputOffsetSeconds`) moves the take earlier by as much.
        let latency = MusicalTime.integer(((session.inputLatency + session.outputLatency + outputOffsetSeconds)
                                           * core.sampleRate).rounded())
        // The map the take's first frame is stamped against: the one the engine plays now — a
        // followed clock's, not the song's. The take is placed with it, never with the map at the
        // stop, which a drifting clock has moved on by then (`RecordedTake.tempoMap`).
        let tempoMap = project.map { playing($0).tempoMap } ?? TempoMap(bpm: Tempo.defaultBPM)
        // The loop the take runs over, and its wraps from here on: each pass is cut from the one
        // file after the stop (Loop record).
        core.setReportsLoopWraps(true)
        take = (url, writer, recorder, core.sampleRate, Swift.max(0, latency), tempoMap, core,
                captureAtStart(audio: true))
        takeLife.begin()
        recorder.arm(channel: channel, pair: pair, second: other?.channel)
        applyLoop()
        let recordsTwoTracks = other != nil
        drainTask = Task.detached(priority: .userInitiated) { [weak self] in
            while !Task.isCancelled {
                do {
                    try await writer.drain()
                    if await writer.reachedLimit {
                        if recordsTwoTracks {
                            await self?.recordingStopped(writer, message: "Both tracks reached the recording length limit.")
                        } else {
                            await self?.singleTakeReachedLimit(writer, notify: onSingleLimit)
                        }
                        return
                    }
                    if recorder.truncatedSingle {
                        await self?.recordingStopped(writer, message: recorder.single.lostItsInput
                            ? "Recording stopped because its input is no longer connected."
                            : "Recording stopped because the input buffer filled.")
                        return
                    }
                    if recorder.truncatedGroup {
                        await self?.recordingStopped(writer, message: "The two-track recording ended at the last complete frame.")
                        return
                    }
                } catch {
                    await self?.recordingStopped(writer, message: "The recording stopped because its file could not be written.")
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        step("record: take started")
    }

    private func refuseTake(_ reason: String) {
        takeRefusal = reason
        lastError = reason
    }

    /// A file limit is local to this take. Keep transport, monitoring, Clock and MPE running.
    private func singleTakeReachedLimit(_ writer: TakeWriter, notify: @MainActor @Sendable (URL) -> Void) {
        guard let take, take.writer === writer, takeLife.phase == .recording else { return }
        endTakeFromOutside()
        say("Recording stopped at the file limit.")
        notify(take.url)
    }

    /// Ignore stale writers and follow-up reports for a take that has already ended.
    private func recordingStopped(_ writer: TakeWriter, message: String) {
        guard let take, take.writer === writer, takeLife.phase == .recording else { return }
        pauseForAudioChange(message)
    }

    /// Stops the take and closes its file. Nil when nothing was captured; the empty file is gone.
    func endTake() async throws -> RecordedTake? {
        // Never the engine's recorder: after a rebuild that is a different one, or none.
        guard let current = take, takeLife.stop() else { return nil }
        take = nil
        applyLoop()
        defer { takeLife.finished() }
        let recorder = current.recorder
        recorder.disarm()
        // Read where the take ran: after a rebuild the engine has another core.
        let wraps = current.core.takeLoopWraps()
        current.core.setReportsLoopWraps(false)
        // The ring holds what was captured, so the drain below needs no running engine.
        suspendIfIdleInBackground()
        drainTask?.cancel()
        await drainTask?.value
        drainTask = nil
        step("record: take stopped")
        // Both paths publish any block accepted before stop ahead of the final drain.
        while !recorder.single.isStopped { await Task.yield() }
        if let group = recorder.simultaneous {
            while !group.isStopped { await Task.yield() }
        }
        let frames: Int
        var cutShort = false
        do {
            frames = try await current.writer.finish()
        } catch {
            failed("record: writing failed", error)
            frames = await current.writer.frames
            guard frames > 0, recorder.startSample >= 0 else {
                lastError = "Recording failed. Check free space and the song’s Media folder for partial CAF files."
                throw error
            }
            // The minutes before the failure are on disk: they land in the song.
            cutShort = true
            lastError = "The recording ended early because its file could not be written. Check free space. What was saved until then is kept."
        }
        if await current.writer.reachedLimit {
            let longest = AudioFileImport.spoken(AudioFileImport.longestSeconds(atRate: current.sampleRate))
            lastError = "The take stopped at \(longest), the longest the song can hold at this sample rate."
        }
        if recorder.truncatedSingle, !cutShort {
            lastError = recorder.single.lostItsInput
                ? "Recording ended because its input is no longer connected. What was recorded until then is kept."
                : "Recording ended at the last complete frame because the input buffer filled."
        }
        if recorder.truncatedGroup, !cutShort {
            lastError = "The two-track recording ended at the last complete frame because the input or disk could not keep up."
        }
        let firstSample = recorder.startSample
        guard frames > 0 else { return nil }
        guard firstSample >= 0 else {
            lastError = "No start position for this take. Check the song’s Media folder for the recorded audio."
            enum CaptureFailure: Error { case noStartPosition }
            throw CaptureFailure.noStartPosition
        }
        return RecordedTake(url: current.url, sampleRate: current.sampleRate, startSample: firstSample,
                            channels: current.writer.channels, startPlayed: recorder.startPlayed,
                            latency: current.latency, tempoMap: current.tempoMap,
                            loop: current.capture.loop, wraps: wraps, isCutShort: cutShort)
    }

    /// A MIDI take starts: from now on the core reports each wrap of the loop, and the moment the
    /// take began on both of its clocks (Loop record).
    func beginLoopCapture() -> LoopRecording.Moment {
        midiCapture = captureAtStart(audio: false)
        midiWraps = []
        applyLoop()
        core?.setReportsLoopWraps(true)
        core?.beginMIDITiming()
        return currentMoment
    }

    /// The loop the running MIDI take began over.
    var midiCaptureLoop: Range<Tick>? { midiCapture?.loop }

    /// Where the running MIDI take is, for its safety copy: the wraps since the last call, the tempo
    /// maps so far, and now.
    func midiProgress() -> (wraps: [Int64], history: LoopRecording.TempoHistory?, now: LoopRecording.Moment) {
        let wraps = core?.takeLoopWraps() ?? []
        midiWraps += wraps
        return (wraps, core?.midiTiming, currentMoment)
    }

    /// What a MIDI take ended with, the tempo maps it ran through included.
    typealias MIDICaptureEnd = (wraps: [Int64], loop: Range<Tick>?, end: LoopRecording.Moment,
                                history: LoopRecording.TempoHistory?)

    /// A MIDI take ends: the wraps since `beginLoopCapture`, the loop it began over (as an audio
    /// take keeps `take.capture`) and the moment it ended. Synchronous, against the core the take was
    /// played on.
    func endLoopCapture() -> MIDICaptureEnd {
        let end = currentMoment
        let history = core?.endMIDITiming()
        let wraps = midiWraps + (core?.takeLoopWraps() ?? [])
        midiWraps = []
        core?.setReportsLoopWraps(false)
        let loop = midiCapture?.loop
        midiCapture = nil
        applyLoop()
        return (wraps, loop, end, history)
    }

    /// The playhead and the played frames, now.
    var currentMoment: LoopRecording.Moment {
        core?.midiMoment ?? .init(sample: 0, played: 0)
    }

    /// Hands the current project to the render thread. Call on every project change; it is
    /// cheap (the note events are shared, not copied).
    func update(_ project: Project) {
        self.project = project
        updateLockScreen()
        publish(project)
    }

    /// The Undo button of the transport and of the clip editor. A knob turned in a plug-in is the
    /// newest change, but the song does not hold it yet: Undo took back the step before it, a take
    /// for one. It goes in first, as the step that Undo then takes back; while Redo holds something
    /// without a step (`PluginHost.store`), and Undo goes on to the step before. The song can end
    /// equal to the one SwiftUI delivered last, so it is handed over here.
    func undo(in store: ProjectStore) {
        guard store.canUndo else { return }
        let moved = plugins.handMoved
        // A knob turned and turned back leaves nothing to take back: the button then names the step
        // before, and only the next tap undoes it.
        store.undo(promisingNewStep: plugins.hasOpenMove && !store.canRedo) {
            for slot in moved { plugins.store(into: store, only: slot) }
        }
        if !moved.isEmpty { update(store.project) }
    }

    /// What that button takes back.
    func undoLabel(in store: ProjectStore) -> String {
        if plugins.hasOpenMove, !store.canRedo { return "Undo Plugin Settings" }
        return store.undoTitle.map { "Undo \($0)" } ?? "Undo"
    }

    /// While an external MIDI clock is followed, the clock is the tempo: the song's own tempo
    /// changes would run it off the clock, so they are left out of what the engine plays.
    var followsExternalClock = false {
        didSet {
            guard followsExternalClock != oldValue, let project else { return }
            publish(project)
        }
    }

    /// The source of the followed clock is connected. Only then does the engine stay up in the
    /// background to hear its Start: the choice is kept across launches, and a device chosen once
    /// and unplugged since must not keep a silent app awake (round 4, C7).
    /// A source that went away stops the engine only after `clockSourceGrace`: a Bluetooth link
    /// that drops for a moment, or a cable moved, must not end the background wait for its Start
    /// (review 2026-10-22). A suspended app does not hear the source come back.
    var clockSourceConnected = false {
        didSet {
            guard clockSourceConnected != oldValue else { return }
            clockSourceGone?.cancel()
            clockSourceGone = nil
            guard !clockSourceConnected else { return }
            clockSourceGone = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.clockSourceGrace))
                guard !Task.isCancelled else { return }
                self?.clockSourceGone = nil
                self?.suspendIfIdleInBackground()
            }
        }
    }
    @ObservationIgnored private var clockSourceGone: Task<Void, Never>?
    private static let clockSourceGrace = 15.0

    /// The followed clock's tempo, once known. It is played, never written into the song: the
    /// song keeps its own tempo and its undo history while another device sets the pace.
    var externalTempo: Double? {
        didSet {
            guard externalTempo != oldValue, followsExternalClock, let project else { return }
            publish(project)
        }
    }

    /// A jam host's time signature while a jam is followed (W16); nil for a MIDI clock, which has
    /// none. Played, never written into the song, like `externalTempo`.
    var externalSignature: TimeSignature? {
        didSet {
            guard externalSignature != oldValue, followsExternalClock, let project else { return }
            publish(project)
        }
    }

    /// Flow (W12): the tempo the pulse sets while the tempo lock is open (`FlowController`), nil
    /// while it is Fixed. Played, never written into the song, like `externalTempo`; a followed
    /// clock or jam host wins over it (`TempoSource`).
    var flowTempo: Double? {
        didSet {
            guard flowTempo != oldValue, !followsExternalClock, let project else { return }
            publish(project)
        }
    }

    /// The song as the engine plays it: itself; or the clock's tempo — and a jam host's time
    /// signature — in place of its own while a clock is followed (`ClockFollower.played`); or, in
    /// Flow, the tempo the pulse set, the song's own time signature kept. Every snapshot, seek,
    /// placement and automation point goes through this one function (review 2026-10-28, 2.2), and
    /// so does the Launchpad's flash limit (`LaunchpadController`).
    func playing(_ project: Project) -> Project {
        if followsExternalClock {
            return ClockFollower.played(project, tempo: externalTempo, signature: externalSignature)
        }
        guard let flowTempo else { return project }
        return ClockFollower.played(project, tempo: flowTempo)
    }

    /// The bars the song loops over while it does (bar 1 to the end of its last bar, in the played
    /// time signature); nil while the loop is off. A jam's guest comes in on
    /// the bar of its own loop that matches the host's (`JamStart.songTick`).
    var activeLoop: Range<Tick>? {
        loopsSong && !timecodeRuns ? playedLoop : nil
    }

    /// The decoded audio files sampler tracks play. Republishes the current project with them.
    func setSamples(_ samples: [MediaID: SampleBuffer]) {
        self.samples = samples
        if let project { publish(project) }
    }

    /// The pause and plugin notices go: a finished export starts a fresh status line (a Play that
    /// plays does the same, in `play`).
    func clearNotices() {
        notice = nil
        plugins.clearNotice()
        hintWirelessOutput()
    }

    func play() {
        start(countingIn: nil)
    }

    /// Record's start of a stopped song: after the count-in this device is set to, counted in the
    /// render clock, so the song starts on the downbeat's sample (`EngineCore.startCountIn`). A plain
    /// Play without one, while a clock is followed (its Start starts the song), or while playing.
    func playForRecording() {
        guard !isPlaying, !followsExternalClock, let core, let project else {
            if !isPlaying { play() }
            return
        }
        let song = playing(project)
        start(countingIn: CountIn(bars: countInLength.rawValue, at: restingTick, tempoMap: song.tempoMap,
                                  meterMap: song.meterMap, sampleRate: core.sampleRate))
    }

    /// A count-in still clicking stops, and the song stays where it stands: nothing played.
    func cancelCountIn() {
        guard runningCountIn != nil else { return }
        runningCountIn = nil
        core?.cancelCountIn()
        // The playhead waited where it rests for the downbeat — unless that came just now. A tempo
        // set meanwhile may have left it a sample before that line, which is not a place of its own.
        isPlaying = false
        if let project { rest(at: Swift.max(restingTick, renderedTick(in: project))) }
    }

    /// Any stop ends the count-in's display; a count-in still clicking is called off in the core.
    private func endCountIn() {
        guard runningCountIn != nil else { return }
        runningCountIn = nil
        if core?.countsIn == true { core?.cancelCountIn() }
    }

    private func start(countingIn countIn: CountIn?) {
        let standing = (notice, plugins.notice)
        // A heal that failed leaves nothing rendering. The transport must not run over it: a
        // retry that succeeds later (the call ended) would start the song by itself.
        guard canPlay(), let core else { return }
        // Only a Play that plays starts a fresh status line; one refused leaves every line that
        // still says why (round 4). What the heal itself raised is newer than the Play, and stays.
        if notice == standing.0 { notice = nil }
        if plugins.notice == standing.1 { plugins.clearNotice() }
        // A wireless link a standing word kept unnamed is named now, before the take: Play does not
        // reconfigure a running engine, so no route change would say it.
        hintWirelessOutput()
        onPlay?()
        playingWhenServicesLost = false
        if let countIn {
            runningCountIn = countIn
            core.startCountIn(countIn)
        } else {
            core.play()
        }
        isPlaying = true
        timecodeChase.setAudioHold(false)
        startLoadWindow()
        watchRendering()
    }

    /// Brings the graph back if it was suspended or stopped underneath, and says whether the
    /// transport can run now. Record and a launch ask before they start anything, so neither a
    /// take nor a queued launch waits over audio that is down — also while `isPlaying`, which a
    /// rebuild that failed at the same rate leaves set over a stopped engine.
    /// Not when that repair itself stopped the song (a new sample rate at the rebuild): the stop
    /// also ends a running take a moment later, so a take started now would end at once. The
    /// status line says why; the next press goes ahead (review 2026-10-21).
    func canPlay() -> Bool {
        let pauses = pausesFromOutside
        wake("play")
        return pauses == pausesFromOutside && core != nil && engine.isRunning
    }

    /// A Stop given while nothing plays: the song no longer plays on after the call. The cue stays.
    func forgetPlayingOn() { interrupted = InterruptionPlayback() }

    /// Stops where it is (an external clock's Stop; Continue goes on from here).
    func pause() {
        inputPosition?.pause()
        interrupted = InterruptionPlayback()
        let counting = countsIn
        endCountIn()
        core?.pause()
        let played = isPlaying
        isPlaying = false
        // One that stood already stays where the musician put it, and so does one that was still
        // counting in (`cancelCountIn`).
        if played, let project {
            let tick = renderedTick(in: project)
            rest(at: counting ? Swift.max(restingTick, tick) : tick)
        }
    }

    /// Finish time-indexed control capture before a hard locate changes its clock.
    @ObservationIgnored var beforeSeek: (() -> Void)?

    func seek(toTick tick: Tick) {
        beforeSeek?()
        guard let core, let project else { return }
        let sample = TimeConversion(tempoMap: playing(project).tempoMap, sampleRate: core.sampleRate).sample(at: tick)
        inputPosition?.seek(to: sample, rate: core.sampleRate)
        core.seek(toSample: sample)
        if isPlaying { updateLockScreen(at: tick) }
        if !isPlaying { rest(at: tick) }
    }

    /// Records where a transport that does not play stands; written only on a change, so the
    /// leaves that observe it redraw only when it moved.
    private func rest(at tick: Tick) {
        let at = Swift.min(Swift.max(0, tick), MusicalTime.maximumTick)
        if restingTick != at { restingTick = at; updateLockScreen() }
    }

    /// Moves the playhead to `seconds` of the song's clock time (MTC chase). Any tempo map: the
    /// engine's sample counter is clock time.
    func seek(toSeconds seconds: Double) {
        guard seconds.isFinite else { return }
        beforeSeek?()
        guard let core else { return }
        let sample = Int64(Swift.min(Swift.max(seconds, 0), 86_400) * core.sampleRate)
        inputPosition?.seek(to: sample, rate: core.sampleRate)
        core.seek(toSample: sample)
        if !isPlaying, let project {
            rest(at: TimeConversion(tempoMap: playing(project).tempoMap, sampleRate: core.sampleRate).tick(atSample: sample))
        }
    }

    /// Where the song is heard at host time `now`, in seconds of clock time; nil while stopped.
    func heardSeconds(atHostTime now: UInt64) -> Double? {
        guard let project, let heard = heardPosition(atHostTime: now) else { return nil }
        let seconds = playing(project).tempoMap.seconds(atPosition: heard.tick)
        return seconds.isFinite ? seconds : nil
    }

    /// Seconds from the device playing a frame to the speaker.
    var outputLatencySeconds: Double { Self.outputLatency }

    // MARK: Output offset (the founder's answer for week 50)

    /// The offsets measured per output on this device (`OutputOffsetBook`), kept in the device's
    /// settings, never in a song.
    private(set) var outputOffsets: OutputOffsetBook = AudioEngine.loadOutputOffsets()
    private static let outputOffsetsKey = "outputOffsets"

    private static func loadOutputOffsets() -> OutputOffsetBook {
        guard let data = UserDefaults.standard.data(forKey: outputOffsetsKey),
              let book = try? JSONDecoder().decode(OutputOffsetBook.self, from: data) else { return OutputOffsetBook() }
        return book
    }

    private func storeOutputOffsets() {
        guard let data = try? JSONEncoder().encode(outputOffsets) else { return }
        UserDefaults.standard.set(data, forKey: Self.outputOffsetsKey)
    }

    /// The output the sound goes to now: its key in the offset book (kind and identifier, as iOS
    /// names the port), its name to show, and whether it is the device's own speaker. Nil without
    /// a route.
    var currentOutput: (key: String, name: String, isSpeaker: Bool)? {
        guard let port = AVAudioSession.sharedInstance().currentRoute.outputs.first else { return nil }
        return ("\(port.portType.rawValue):\(port.uid)", port.portName, port.portType == .builtInSpeaker)
    }

    /// The offset measured for the output in use (Headphone Offset page), zero for one never
    /// measured. Takes add it to the latency they are moved back by.
    var outputOffsetSeconds: Double {
        guard let key = currentOutput?.key else { return 0 }
        let offset = outputOffsets.offset(for: key)
        return offset.isFinite ? offset : 0
    }

    /// Keeps a measured offset for an output; false when the book would not keep it.
    @discardableResult
    func setOutputOffset(_ seconds: Double, for key: String) -> Bool {
        guard outputOffsets.set(seconds, for: key) else { return false }
        storeOutputOffsets()
        return true
    }

    func forgetOutputOffset(for key: String) {
        outputOffsets.remove(key)
        storeOutputOffsets()
    }

    /// The output latency the device reports, unclamped: what the tap-along corrects for, so the
    /// taps measure only what it leaves out. Zero when it is no number.
    var reportedOutputLatency: Double {
        let latency = AVAudioSession.sharedInstance().outputLatency
        return latency.isFinite ? Swift.max(latency, 0) : 0
    }

    /// A host time in seconds, on the clock of `nowHostSeconds`.
    func hostSeconds(_ hostTime: UInt64) -> Double {
        Double(hostTime) * Double(Self.timebase.numer) / Double(Self.timebase.denom) / 1e9
    }

    var nowHostSeconds: Double { hostSeconds(mach_absolute_time()) }

    /// The listening level and pair the calibration replaced, put back when it ends.
    @ObservationIgnored private var listeningBeforeCalibration: (decibels: Double, cue: Bool)?

    /// Plays the calibration's click track through the listening player, on the main pair at
    /// −6 dB, over whatever plays. Nil while no graph runs: nothing would be heard.
    func playOutputCalibration(_ click: OutputOffsetClick) -> UInt64? {
        guard !preview.isReservedForProgram, core != nil, engine.isRunning,
              let buffer = click.buffer(level: 1) else { return nil }
        if listeningBeforeCalibration == nil {
            let gain = Double(preview.gain)
            listeningBeforeCalibration = (gain > 0 ? 20 * Foundation.log10(gain) : PreviewPlayer.levelRange.lowerBound,
                                          preview.sendsToCue)
        }
        preview.setCueOutput(false)
        preview.setLevel(decibels: -6)
        return preview.play(buffer)
    }

    /// Stops the calibration's click when `stop`, and puts back the listening level and pair it
    /// replaced.
    func endOutputCalibration(stop: Bool) {
        if stop { preview.stop() }
        guard let before = listeningBeforeCalibration else { return }
        listeningBeforeCalibration = nil
        preview.setLevel(decibels: before.decibels)
        preview.setCueOutput(before.cue)
    }

    /// When take `take` played its first frame, in seconds on the clock of `nowHostSeconds`; nil
    /// until it started (`PreviewPlayer.start(of:)`).
    func previewStartSeconds(_ take: UInt64) -> Double? {
        guard let core, let start = preview.start(of: take), core.sampleRate > 0 else { return nil }
        return hostSeconds(start.hostTime) + Double(start.frame) / core.sampleRate
    }

    /// Where the song is heard at host time `now`, in fractional ticks, and how many samples a
    /// tick lasts there. Taken from the position the render thread published with the host time
    /// of its last buffer, so it does not depend on when in that buffer it is asked, and it is
    /// in the time base that buffer was actually rendered with. It is the line the song plays on
    /// now, also in the output latency after a jump: what a clock is kept in phase with and what a
    /// MIDI, audio or video take is stamped with. The Field, the lights, the playhead line, the video
    /// monitor and a recorded motion take read `soundingPosition` instead. Nil while stopped.
    func heardPosition(atHostTime now: UInt64) -> (tick: Double, samplesPerTick: Double)? {
        reading(atHostTime: now) { anchor, samples in anchor.onLine(samplesAfterBuffer: samples) }
    }

    /// What sounds at host time `now`, for a picture or a light: `heardPosition`, except in the
    /// output latency after a start or a jump (`TimelineAnchor.sounding`). Nil while stopped.
    func soundingPosition(atHostTime now: UInt64) -> (tick: Double, samplesPerTick: Double)? {
        reading(atHostTime: now) { anchor, samples in anchor.sounding(samplesAfterBuffer: samples) }
    }

    /// The render thread's last anchor, read at the frame the speaker plays at host time `now`:
    /// frames after the end of that buffer, output latency taken off.
    private func reading(atHostTime now: UInt64,
                         _ read: (EngineCore.TimelineAnchor, Double) -> (tick: Double, samplesPerTick: Double))
        -> (tick: Double, samplesPerTick: Double)? {
        guard let core, isPlaying, let anchor = core.timelineAnchor() else { return nil }
        let rate = core.sampleRate
        let elapsed = (Double(now) - Double(anchor.hostTime)) * Double(Self.timebase.numer) / Double(Self.timebase.denom) / 1e9
        let samples = elapsed * rate - Double(anchor.frames) - Self.outputLatency * rate
        let position = read(anchor, samples)
        return position.tick.isFinite ? position : nil
    }

    private static let timebase: (numer: UInt32, denom: UInt32) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (Swift.max(info.numer, 1), Swift.max(info.denom, 1))
    }()

    /// Seconds from the device playing a frame to the speaker.
    private static var outputLatency: Double {
        let latency = AVAudioSession.sharedInstance().outputLatency
        return latency.isFinite ? Swift.min(Swift.max(latency, 0), 0.25) : 0
    }

    /// A followed clock is about to move the playhead (Start, Song Position). An audio take is
    /// placed from the sample it began at, so one running over the jump put everything played
    /// after it bars late or early: it ends here, before the jump, with what it captured (audit
    /// 2026-10-23). A MIDI take ends with it, as at a pause from outside.
    func clockWillMovePlayhead() {
        if isPlaying { onPlayingSongWillBreak?() }
        endTakeFromOutside()
        onPausedFromOutside?()
    }

    /// The song stops with something that is not the transport: the camera's take ended. An audio
    /// or MIDI take recorded along with it ends first, with what it captured. Left running it
    /// showed as recording and wrote nothing, and the next Play joined what followed to it at a
    /// playhead that had jumped. The playhead goes where `stop()` puts it.
    func stopFromOutside() {
        clockWillMovePlayhead()
        stop()
        suspendOnceIdle()
    }

    /// Moves the playhead by a few milliseconds without a seek (phase correction).
    func nudge(seconds: Double) {
        guard let core, seconds.isFinite else { return }
        core.nudge(bySamples: Int64((seconds * core.sampleRate).rounded()))
    }

    /// Jumps by `ticks` (the measured gap), as a seek: for a phase too far off to nudge.
    func relock(byTicks ticks: Double, samplesPerTick: Double) {
        guard let core, ticks.isFinite, samplesPerTick.isFinite, samplesPerTick > 0 else { return }
        let samples = (ticks * samplesPerTick).rounded()
        guard !externalTransportHeld, samples != 0, abs(samples) < 1e12 else { return }
        // A phase jump is a seek. Close an armed take before crossing its timebase. A film alone ends
        // only on a jump that shows. A tempo change moves the song by a few milliseconds, that films on.
        if take != nil || hasRecordingIntent?() == true { clockWillMovePlayhead() } else if isPlaying,
            abs(samples) / core.sampleRate > PhaseLock.relockThreshold { onPlayingSongWillBreak?() }
        core.jump(bySamples: Int64(samples))
    }

    /// Stops and goes back to where Play starts: the ruler's cue, or bar 1 without one. The cue
    /// stays, stopped or not: this is the stop the engine and a take's end make — opening or closing
    /// the input calls it — never the musician's second Stop (`transportStop()`), so arming or
    /// disarming a track after a locate leaves the cue and the playhead where the musician put them.
    func stop() {
        endCountIn()
        isPlaying = false
        halt(at: cue.returnTick)
    }

    /// The musician's Stop (the transport's button, the position readout, Siri): playing, back to
    /// the cue, or bar 1 without one; already stopped — the second Stop — back to bar 1, and the cue
    /// is forgotten (`PlayStartCue`).
    func transportStop() {
        endCountIn()
        let target = cue.stop(whilePlaying: isPlaying)
        isPlaying = false
        halt(at: target)
    }

    /// Stops the core and rests at `target`; at bar 1 the core's own stop rewinds it.
    private func halt(at target: Tick) {
        mpe.stopLiveThru()
        inputPosition?.pause()
        interrupted = InterruptionPlayback()
        if target > 0, let core, project != nil {
            core.pause()
            seek(toTick: target)
        } else {
            if let core { inputPosition?.seek(to: 0, rate: core.sampleRate) }
            core?.stop()
            rest(at: 0)
        }
    }

    /// The ruler's locate. Stopped: `tick` becomes the cue — where Play starts and Stop returns —
    /// and the playhead goes there. Playing: the song moves there at once and the cue stays where
    /// it was. Never under an audio take, which is placed from the sample it began at; the ruler
    /// also refuses it while any take records or an export is written (`TimelineGeometry.mayLocate`).
    func locate(to tick: Tick) {
        guard take == nil else { return }
        let at = Swift.min(Swift.max(0, tick), MusicalTime.maximumTick)
        if !isPlaying {
            cue.set(at)
            rest(at: at)
        }
        seek(toTick: at)
    }

    /// Another song opened: Play starts and Stop returns at its bar 1 again.
    func forgetCue() {
        let document = documentGeneration()
        guard cue.opened(document: document) else { return }
        inputPosition = nil
        stop()
    }

    private func discardInputPositionFromAnotherSong() {
        guard let position = inputPosition, position.document != documentGeneration() else { return }
        inputPosition = nil
        core?.stop()
        isPlaying = false
        rest(at: 0)
    }

    // MARK: - Session

    /// Plays the clip on its track from the next bar, starting the transport if it is stopped.
    func launch(_ clip: ClipID, on track: TrackID) {
        guard canPlay(), let core, let slot = slots.slots[track] else { return }
        core.launch(slot: slot, .launch(clip))
        if !isPlaying { play() }
    }

    func returnPadTrackToArrangement(_ track: TrackID) {
        guard let core, let slot = slots.slots[track] else { return }
        core.launch(slot: slot, .backToArrangement)
    }

    func cancelLaunch(_ clip: ClipID, on track: TrackID, at boundary: Tick) {
        guard let core, let slot = slots.slots[track] else { return }
        core.launch(slot: slot, .cancelLaunch(clip, at: boundary))
    }

    func stopClip(on track: TrackID) {
        guard let core, let slot = slots.slots[track] else { return }
        core.launch(slot: slot, .stop)
    }

    /// Every track with a clip in the scene plays it; the others stop.
    func launch(_ scene: SceneID, in project: Project) {
        guard canPlay(), let core else { return }
        for track in project.tracks where track.kind != .returnTrack {
            guard let slot = slots.slots[track.id] else { continue }
            if let clip = track.clipInSlot(scene) {
                core.launch(slot: slot, .launch(clip))
            } else if session.playing[track.id] != nil || session.queued[track.id] != nil {
                // A clip only queued would otherwise still start at its bar.
                core.launch(slot: slot, .stop)
            }
        }
        if !isPlaying { play() }
    }

    func stopAllClips() {
        guard let core else { return }
        // Queued clips too: one waiting for its bar would otherwise still start (audit 2026-10-23).
        for track in Set(session.playing.keys).union(session.queued.keys) {
            if let slot = slots.slots[track] { core.launch(slot: slot, .stop) }
        }
    }

    /// Every track the session took over plays its arrangement again.
    func backToArrangement() {
        guard let core else { return }
        drainLaunchReports()
        for track in session.detached.union(session.queued.keys) {
            if let slot = slots.slots[track] { core.launch(slot: slot, .backToArrangement) }
        }
    }

    /// Bar, beat, or none: how long a launch waits.
    func setLaunchQuantum(_ ticks: Tick?) {
        session.quantum = ticks
        core?.setLaunchQuantum(ticks)
    }

    /// Reads the render thread's launch reports a few times a second; writes only on change. The
    /// same look notes the run's first sound (`noteFirstSound`) and whether any sounds (`noteSound`).
    private func pollLaunchReports() {
        reportTask?.cancel()
        reportTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.drainLaunchReports()
                self?.noteFirstSound()
                self?.noteSound()
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
    }

    /// The run's first sound is in the diagnostics log (`noteFirstSound`).
    @ObservationIgnored private var soundedOnce = false

    /// The first time in the run that the song's mix reaches the master — a track, a return, an
    /// instrument played live; the click and the browser's listening come after the master's meter
    /// and do not count — the diagnostics log gets the seconds since the launch, once
    /// (`DiagnosticLog.milestone`). Read on the main actor from the master's meter, which the render
    /// thread fills anyway: nothing on the render thread changed for it.
    private func noteFirstSound() {
        guard !soundedOnce, let core, core.soundsNow([]) else { return }
        soundedOnce = true
        DiagnosticLog.app.milestone(DiagnosticReport.Event.firstSound)
    }

    /// What the last look found, so whoever waits for silence hears of a sound at once.
    private var soundNoted = false

    /// The player of a finished clip under review. It plays its own sound, past the mix and its meters.
    @ObservationIgnored weak var review: AVPlayer?

    /// Whether anything sounds now, however it came to be: the song, a key, a latched arpeggio,
    /// the pedal, a sample ringing out, a file or a clip listened to. The keys do not say that — some sound
    /// on without one, and after Stop a key still down is silent — so the peak meters do, which the
    /// render thread fills anyway.
    var isSounding: Bool { soundNoted || soundsNow }

    /// A stopped engine leaves its last readings standing, so they count only while it runs.
    private var soundsNow: Bool {
        if let review, review.timeControlStatus != .paused { return true }
        guard isUp, let core else { return false }
        return preview.isPlaying || core.soundsNow(meterIndices.values)
    }

    private func noteSound() {
        let sounds = soundsNow
        if soundNoted != sounds { soundNoted = sounds }
    }

    private func drainLaunchReports() {
        guard let core else { return }
        var owner: [Int: TrackID] = [:]
        var reports: [LaunchReport] = []
        while let report = core.launchReports.pop() { reports.append(report) }
        guard !reports.isEmpty else { return }
        for (track, slot) in slots.slots { owner[slot] = track }
        for report in reports {
            guard let track = owner[report.slot] else { continue }
            session.apply(report, to: track)
        }
    }

    func setClickEnabled(_ enabled: Bool) {
        clickEnabled = enabled
        core?.setClickEnabled(enabled)
    }

    func setClickLevel(decibels: Double) {
        guard decibels.isFinite else { return }
        clickLevelDB = decibels
        UserDefaults.standard.set(decibels, forKey: Self.clickLevelKey)
        core?.setClickLevel(ClickLevel.gain(decibels: decibels))
    }

    /// The click plays `picked` from now on — kept on this device, decoded off the main actor.
    /// Says why when the file cannot be a click, and keeps the sound before it.
    func chooseClickSound(_ picked: URL) {
        clickSoundRequest += 1
        let request = clickSoundRequest
        Task { @MainActor [weak self] in
            // Decode the pick before it replaces the kept file, so a bad file changes nothing.
            let sample = await Task.detached { ClickSoundFile.decode(picked) }.value
            guard let self, request == self.clickSoundRequest else { return }
            guard let sample else {
                self.say("That file cannot be the click: it is no audio file, or it runs past \(Int(ClickSoundFile.maximumSeconds)) seconds.")
                return
            }
            // The file ops stay on the main actor, in the order the musician chose, so a later
            // "Built-in Click" always wins. A click file is a few megabytes at most.
            do {
                _ = try ClickSoundFile.keep(picked)
            } catch {
                self.say("The click sound could not be kept on this device; it plays until the app closes.")
            }
            self.useClickSound(sample, named: ClickSoundFile.name(of: picked))
        }
    }

    /// The built-in click again; the kept file is removed.
    func useBuiltInClick() {
        clickSoundRequest += 1
        ClickSoundFile.forget()
        useClickSound(nil, named: nil)
    }

    private func useClickSound(_ sample: SampleBuffer?, named name: String?) {
        clickSample = sample
        clickSoundName = name
        core?.clickSound.set(sample)
    }

    /// The kept click sound, read once at launch.
    private func loadKeptClickSound() {
        Task { @MainActor [weak self] in
            let outcome = await Task.detached { () -> (name: String, sample: SampleBuffer)? in
                guard let url = ClickSoundFile.kept, let sample = ClickSoundFile.decode(url) else { return nil }
                return (ClickSoundFile.name(of: url), sample)
            }.value
            guard let self, let outcome, self.clickSoundRequest == 0 else { return }
            self.useClickSound(outcome.sample, named: outcome.name)
        }
    }

    func setHeadphoneSpatial(_ on: Bool) {
        headphoneSpatial = on
        core?.setHeadphoneSpatial(on)
    }

    /// The output rate the engine runs at, once it does.
    var sampleRate: Double? { core?.sampleRate }

    /// Output latency in samples: how long after the engine renders a sample it is heard — what the
    /// device reports plus the offset measured for the output in use (`outputOffsetSeconds`). Never
    /// below zero.
    var outputLatencySamples: Int64 {
        guard let core else { return 0 }
        let seconds = AVAudioSession.sharedInstance().outputLatency + outputOffsetSeconds
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int64((seconds * core.sampleRate).rounded())
    }

    /// The playhead in samples. For a small leaf view that polls it, never a view body.
    var positionSample: Int64 { core?.positionSample ?? 0 }

    /// The tempo map the engine plays `project` with: an external clock's tempo while following one.
    func playedTempoMap(of project: Project) -> TempoMap {
        playing(project).tempoMap
    }

    /// The bars as the engine counts them: the song's, or a jam host's while following one.
    func playedMeterMap(of project: Project) -> MeterMap {
        playing(project).meterMap
    }

    /// Where the song is heard now, in fractional ticks — for a leaf or a loop that polls it (the
    /// playhead line, the position readout, the Field, the lights), never a view body. While
    /// playing it runs on between buffers from the render thread's last anchor, so a line polled
    /// at 30 Hz moves smoothly and sits on what the speaker plays, output latency taken off. In
    /// that latency after a start or a jump it stays on what the speaker still plays: the start,
    /// or the line the song left, such as the end of the pass before a loop's wrap
    /// (`TimelineAnchor.sounding`). Without an anchor it is the render thread's playhead. Stopped,
    /// it is where the transport rests. Not clamped: `TimelineGeometry` sanitises what it draws.
    func heardTick(in project: Project) -> Double {
        guard isPlaying else { return Double(restingTick) }
        if let heard = soundingPosition(atHostTime: mach_absolute_time()) { return heard.tick }
        return Double(playheadTick(in: project))
    }

    /// The playhead as a song position. For actions, never a view body. Stopped, it is where the
    /// ruler shows it: a cut on a line is made on that line.
    func playheadTick(in project: Project) -> Tick {
        isPlaying ? renderedTick(in: project) : restingTick
    }

    /// Where the render thread's playhead stands.
    private func renderedTick(in project: Project) -> Tick {
        guard let core else { return 0 }
        // The tempo the engine plays: an external clock's, not the song's, while following one.
        // A second pause during a call must not restore the previous song's
        // rendered frame while the rewind is waiting for audio to return.
        let frame = inputPosition?.frame(at: core.sampleRate)
            ?? (isPlaying || engine.isRunning ? core.positionSample : core.positionForGraphRestore)
        return TimeConversion(tempoMap: playing(project).tempoMap, sampleRate: core.sampleRate)
            .tick(atSample: frame, restingAt: restingTick)
    }

    /// Every song goes through here. A deleted track, or one switched to another instrument,
    /// fades out first: the bridge plays it muted, the song follows `CutFade.duration` later. A
    /// newer song in between replaces both, bridged again if it still cuts.
    private func publish(_ song: Project) {
        bridgeTask?.cancel()
        bridgeTask = nil
        guard core != nil else { return }
        guard let heard, let bridge = CutFade.bridge(from: heard, to: song) else {
            send(song)
            return
        }
        send(bridge)
        bridgeTask = Task { [weak self] in
            try? await Task.sleep(for: CutFade.duration)
            guard !Task.isCancelled, let self else { return }
            self.bridgeTask = nil
            self.send(song)
        }
    }

    /// Every snapshot goes through here, so none can carry the song's tempo changes while an
    /// external clock sets the tempo (they would jump the playhead until the clock relocks).
    private func send(_ song: Project) {
        guard let core else { return }
        heard = song
        if let padBus, padSong != documentGeneration() || !padBus.matches(song) {
            padBus.close()
            self.padBus = nil
        }
        let project = playing(song).keepingTakeEnds(of: song)
        slots.update(for: project)
        session.retain(Set(slots.slots.keys))
        let directSynthSlots = project.tracks.compactMap { track -> Int? in
            guard track.kind == .instrument, track.playingArpeggio == nil,
                  track.instrument.device == .synth || VideoPadPlan.source(for: track, in: project) != nil
                    || WorldKit.isExpressive(track: track, in: project) else { return nil }
            return slots.slots[track.id]
        }
        live.set(core: core, slot: liveSlot(in: project), lock: liveLock(in: project), directSynthSlots: Set(directSynthSlots),
                 videoPads: LiveRouter.VideoPads(track: liveTrackID(in: project).flatMap(project.track),
                                                 in: project, generation: documentGeneration()))
        mpe.setSlot(liveSlot(in: project))
        core.membrane.setSlot(liveSlot(in: project))
        plugins.sync(project, sampleRate: core.sampleRate)
        generation += 1
        let source = PlaybackPlan.Source(project)
        snapshotSawInput = isInputOpen
        let plan: PlaybackPlan
        if let previous = compiled, previous.source == source {
            plan = previous.plan
        } else {
            plan = PlaybackPlan(compiling: project)
            compiled = (source, plan)
        }
        let snapshot = EngineSnapshot(plan: plan, project: project,
                                      slots: slots.slots, sampleRate: core.sampleRate, generation: generation,
                                      samples: samples, units: plugins.units,
                                      effects: plugins.chains.mapValues { $0 as [any HostedProcessor] },
                                      outputChannels: outputChannels, revisions: revisions.update(for: plan),
                                      monitoring: monitoring(in: project), monitoringRight: monitoringRight(in: project),
                                      masterEffects: plugins.masterChain,
                                      modulation: modulation, warped: stretches(for: project),
                                      wavetables: wavetables(for: project), handFilter: handFilter, videoMix: padBus)
        meterIndices = core.meterIndices(for: snapshot)
        core.publish(snapshot)
        let soundEnd = Swift.max(plan.songEnd, snapshot.time.tick(atSample: snapshot.audioEnd))
        // From the song, not from what is decoded yet: a region still loading is sound all the same.
        songSounds = project.arrangementHasSound
        // The loop runs at least to the end of the last clip, as Arrange counts the song's bars
        // (`Arranging.placedEnd`), not only to the last note.
        let songEnd = Swift.max(soundEnd, Arranging.placedEnd(of: project))
        songLoop = Self.loopRange(songEnd: songEnd, meter: snapshot.meter)
        songMeter = snapshot.meter
        applyLoop()
    }

    /// The stretches the song's warped regions and tempo-following clips need that are ready,
    /// starting the ones that are not: each is made in a detached task, and the song is sent again
    /// when it is in. Until then the region or clip is silent — never heard at the wrong speed. Stretches no region needs any more go,
    /// and the ones still being made for them are cancelled: each typed Transpose value is a new
    /// key, and without this every earlier one would keep rendering beside the newest.
    private func stretches(for project: Project) -> [RegionWarp.Key: SampleBuffer] {
        let pending = RegionWarp.pending(in: project, samples: samples)
        let needed = Set(pending.map(\.0))
        warped = warped.filter { needed.contains($0.key) }
        for (key, task) in warping where !needed.contains(key) { task.cancel() }
        warping = warping.filter { needed.contains($0.key) }
        for (key, region, buffer, song) in pending where warped[key] == nil && warping[key] == nil {
            warping[key] = Task.detached(priority: .userInitiated) { [weak self] in
                let stretched = RegionWarp.render(region, in: song, buffer: buffer, isCancelled: { Task.isCancelled })
                await self?.storeStretch(stretched, for: key)
            }
        }
        return warped
    }

    /// The wavetables the song's synths need that are ready, starting the ones that are not: each
    /// is cut in a detached task, and the song is sent again when it is in. Until then the synth
    /// plays the factory shapes. Tables no synth needs any more go.
    private func wavetables(for project: Project) -> [WavetableSource: WavetableBank] {
        let pending = Wavetables.pending(in: project, samples: samples)
        let needed = Set(pending.map(\.0))
        tables = tables.filter { needed.contains($0.key) }
        for (source, buffer) in pending where tables[source] == nil && !cutting.contains(source) {
            cutting.insert(source)
            Task.detached(priority: .userInitiated) { [weak self] in
                let bank = Wavetables.build(source, from: buffer)
                await self?.storeTable(bank, for: source)
            }
        }
        return tables
    }

    private func storeTable(_ bank: WavetableBank?, for source: WavetableSource) {
        cutting.remove(source)
        guard let bank else { return }
        tables[source] = bank
        if bridgeTask == nil, let heard { send(heard) }
    }

    private func storeStretch(_ stretched: SampleBuffer?, for key: RegionWarp.Key) {
        // A cancelled task's key was already let go, and may belong to a newer task by now.
        guard !Task.isCancelled else { return }
        warping[key] = nil
        guard let stretched else { return }
        warped[key] = stretched
        if bridgeTask == nil, let heard { send(heard) }
    }

    /// A track's peak meter, or the master's for nil. For a small leaf view that polls it.
    func meterLevel(_ track: TrackID?) -> MeterBank.Level {
        guard let core else { return .silent }
        guard let track else { return core.meters.level(core.masterMeter) }
        guard let index = meterIndices[track] else { return .silent }
        return core.meters.level(index)
    }

    /// The master's peak meter as the speaker plays it: the reading taken the output latency ago,
    /// so a picture or a light moves with what is heard — on Bluetooth headphones about a quarter
    /// of a second after the render. Each call notes the live reading; until the history reaches
    /// back that far (just after a pause in asking) it is the live one. For a leaf or a loop that
    /// polls it, never a view body.
    func heardMasterLevel() -> MeterBank.Level {
        let live = meterLevel(nil)
        let now = ProcessInfo.processInfo.systemUptime
        heardMaster.record(live, at: now)
        return heardMaster.reading(at: now - Self.outputLatency) ?? live
    }

    /// The track that plays live: the chosen one while it exists, else the first instrument track.
    func liveTrackID(in project: Project) -> TrackID? {
        if let liveTrack, project.track(liveTrack)?.kind == .instrument { return liveTrack }
        return project.tracks.first { $0.kind == .instrument }?.id
    }

    /// Only read the current slot's published value. No video work enters the render callback.
    func videoPadPosition(for track: TrackID) -> (index: Int, frame: Int)? {
        guard let slot = slots.slots[track] else { return nil }
        return core?.videoPadPosition(slot: slot)
    }

    private func liveSlot(in project: Project) -> Int? {
        liveTrackID(in: project).flatMap { slots.slots[$0] }
    }

    private func liveLock(in project: Project) -> [UInt8]? {
        guard keysFollowScale, let track = liveTrackID(in: project).flatMap(project.track) else { return nil }
        return LiveKeys.lock(for: project.context, instrument: track.instrument)
    }

    /// Built outside the main actor and with an explicitly `@Sendable` block: a closure formed
    /// inside a `@MainActor` method inherits that isolation, and the render thread would trap
    /// on the isolation check before the first sample (the legacy app's builds 2613/2618).
    nonisolated private static func makeSourceNode(format: AVAudioFormat, core: EngineCore) -> AVAudioSourceNode {
        let pointers = ChannelPointers()
        // Host ticks to seconds, read once: the callback measures itself with two clock reads.
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let secondsPerTick = timebase.denom > 0 ? Double(timebase.numer) / Double(timebase.denom) / 1e9 : 0
        return AVAudioSourceNode(format: format) { @Sendable _, timestamp, frameCount, bufferList in
            let started = mach_absolute_time()
            let hostTime = timestamp.pointee.mFlags.contains(.hostTimeValid) ? timestamp.pointee.mHostTime : 0
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            let frames = Int(frameCount)
            let count = Swift.min(buffers.count, ChannelPointers.capacity)
            var complete = count >= 2
            for c in 0..<count {
                guard let data = buffers[c].mData?.assumingMemoryBound(to: Float.self) else {
                    complete = false
                    break
                }
                pointers.base[c] = data
            }
            guard complete else {
                for buffer in buffers {
                    if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
                }
                return noErr
            }
            for c in count..<buffers.count {
                if let data = buffers[c].mData { memset(data, 0, Int(buffers[c].mDataByteSize)) }
            }
            if count == 2 {
                core.render(frameCount: frames, left: pointers.base[0], right: pointers.base[1], hostTime: hostTime)
            } else {
                core.render(frameCount: frames, channels: pointers.base, channelCount: count, hostTime: hostTime)
            }
            // Charge the output scan to this buffer, including the worst case of all channels
            // silent. The final atomic accounting and downstream mixer remain outside the interval.
            core.load.recordOutput(pointers.base, count: count, frames: frames, playing: core.transportPlays)
            let sampleTime = timestamp.pointee.mFlags.contains(.sampleTimeValid) ? timestamp.pointee.mSampleTime : nil
            core.load.record(seconds: Double(mach_absolute_time() &- started) * secondsPerTick, frames: frames,
                             sampleRate: core.sampleRate, sampleTime: sampleTime)
            return noErr
        }
    }

    enum EngineError: LocalizedError {
        case noFormat
        case inputUnusable(Double, Double)
        case inputEncoding
        case inputClosed

        var errorDescription: String? {
            switch self {
            case .noFormat: "The output offers no audio format Echoelmusic can use. Choose another output, then tap Restart Audio."
            case let .inputUnusable(input, output):
                input > 0
                    ? "The input runs at \(NumberText.string(input, decimals: 0, unit: "Hz")) and the output at \(NumberText.string(output, decimals: 0, unit: "Hz")); set both to the same rate, then arm the track or choose Always again (if the track still shows armed, turn it off and on)."
                    : "No audio input is available."
            case .inputEncoding: "The audio input must provide 32-bit floating-point samples."
            case .inputClosed: "Arm a track before recording."
            }
        }
    }
}

/// Channel pointers for one render callback, allocated once with the source node so the render
/// thread allocates nothing. Only that node's render block touches it.
private final class ChannelPointers: @unchecked Sendable {
    static let capacity = Track.outputChannelLimit
    let base = UnsafeMutablePointer<UnsafeMutablePointer<Float>>.allocate(capacity: capacity)

    deinit { base.deallocate() }
}
