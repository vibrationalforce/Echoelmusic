import EchoelCore
import EchoelEngine
import Darwin
import Foundation
import Observation

/// Arming and recording. A second stereo pair can be armed with the first; arming opens the input,
/// disarming releases its monitoring selection. Record starts a take on the armed track (and the song, if it is not
/// playing); stopping turns the take into a region in one undo step. Arm state belongs to the
/// session, not to the song, so it is not saved.
@MainActor
@Observable
final class RecordController {
    /// Opt-in original MIDI file alongside the editable notes, local to this recording session.
    var keepsMPEPerformance = false
    private(set) var armedTrack: TrackID?
    private(set) var secondAudioTrack: TrackID?

    func isArmed(_ track: TrackID) -> Bool { track == armedTrack || track == secondAudioTrack }

    /// The ordinary arm button still selects one track. Its contextual action adds a second
    /// complete, distinct stereo pair from the open interface to this take.
    func canArmTogether(_ id: TrackID) -> Bool {
        !isRecording && !isCommitting && availableTogether(id)
    }

    private func availableTogether(_ id: TrackID) -> Bool {
        guard let primary = armedTrack, primary != id,
              let a = store.project.track(primary), let b = store.project.track(id),
              a.kind == .audio, b.kind == .audio, a.inputChannels == 2, b.inputChannels == 2 else { return false }
        let first = a.input ?? 0, second = b.input ?? 0
        return abs(first - second) >= 2 && max(first, second) + 1 < engine.inputChannels
    }

    func armTogether(_ id: TrackID) {
        guard canArmTogether(id) else { return }
        _ = inputRequests.chooseArm(id, document: store.documentGeneration)
        secondAudioTrack = id
        engine.setArmedTrack(armedTrack, togetherWith: id)
    }
    /// A take records now, audio or MIDI (a count-in included).
    var isRecording: Bool {
        switch takePhase {
        case .audio, .midi, .bioPan: true
        case .none, .committing: false
        }
    }
    /// A stopped audio take is still being written out by the engine; Record waits for it.
    var isCommitting: Bool {
        if case .committing = takePhase { return true }
        return false
    }
    /// The running take is cut into passes of the loop (Loop record), for the status line.
    private(set) var isLoopRecording = false
    /// The loop's wrap count when that take began.
    @ObservationIgnored private var wrapsAtStart: Int64 = 0

    @ObservationIgnored private let engine: AudioEngine
    @ObservationIgnored private let documents: DocumentController
    @ObservationIgnored private let store: ProjectStore

    /// Keep the capture rules even when the instrument or its media disappear before Stop.
    private struct MIDISource {
        let id: TrackID
        let expressivePads: Bool
        let hostedInstrument: Bool
        let builtInSynth: Bool
    }

    /// The take, from Record until the engine lets go of it — one value, so a running take is
    /// audio or MIDI, never both and never neither. It replaced a flag and three stored values
    /// that could disagree, and it names the moment that had no name: Stop was pressed, the
    /// engine still writes the file out (`TakeLifecycle.finishing`) and refuses a new take.
    /// Record looked ready there, and a press made a take file only to throw it away.
    private enum TakePhase {
        case none
        /// An audio take onto `track`, into `file`.
        case audio([DocumentController.RecordingLane])
        case bioPan
        /// A MIDI take onto the instrument track `track`, begun at `start` on the engine's two
        /// clocks: its passes of the loop are counted from there. `latency` is the output latency
        /// in samples at its start, the output's measured offset included — read then, as an audio
        /// take's is, because headphones that drop out end the take with the next output current.
        case midi(track: MIDISource, start: LoopRecording.Moment, latency: Int64, rest: Tick?, document: Int)
        /// Stopped; the engine writes the audio take's file out.
        case committing
    }
    private var takePhase: TakePhase = .none
    /// The running MIDI or pan take, which has no file: until it is in the song, Undo leaves what
    /// was there before alone (`ProjectStore.takeBegan`). Audio takes say so with their file.
    @ObservationIgnored private var takeWithoutFile: MediaID?

    /// The running MIDI take's copy on the disk (`MIDITakeJournal`): its first clip, which names the
    /// file, and what writes it.
    @ObservationIgnored private var midiSafety: (clip: ClipID, writing: Task<Void, Never>?)?

    /// From here to Stop, everything played reaches the disk within `MIDITakeJournal.interval`. The
    /// MIDI thread only appends to its list as before; copying and writing are done away from it.
    private func beginMIDISafety(for input: MIDISource, from start: LoopRecording.Moment, latency: Int64, rest: Tick?) {
        midiSafety?.writing?.cancel()
        midiSafety = nil
        guard let rate = engine.sampleRate else { return }
        let head = MIDITakeJournal.Head(track: input.id, start: start, latency: latency, rest: rest, sampleRate: rate,
                                        loop: engine.midiCaptureLoop, videoPads: input.expressivePads,
                                        hostedInstrument: input.hostedInstrument, builtInSynth: input.builtInSynth,
                                        tempo: engine.playedTempoMap(of: store.project), meter: engine.playedMeterMap(of: store.project))
        let clip = ClipID()
        guard let writer = documents.beginMIDITake(clip, head: head) else {
            midiSafety = (clip, nil)
            return
        }
        midiSafety = (clip, Task { [weak self] in
            var sent = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(MIDITakeJournal.interval))
                guard !Task.isCancelled, let self else { break }
                let events = self.engine.live.captured(from: sent).map(\.event)
                sent += events.count
                let progress = self.engine.midiProgress()
                do {
                    try await writer.append(events, wraps: progress.wraps, history: progress.history, upTo: progress.now)
                } catch {
                    if !Task.isCancelled { self.documents.midiTakeHasNoCopy() }
                    break
                }
            }
            await writer.close()
        })
    }

    private func beginTakeWithoutFile() {
        let id = MediaID()
        takeWithoutFile = id
        store.takeBegan(id)
    }

    private func endTakeWithoutFile() {
        if let id = takeWithoutFile { store.takeEnded(id) }
        takeWithoutFile = nil
    }

    /// The song `inputFollowsSong` last saw, so it can tell an opened song from an edit.
    @ObservationIgnored private var seenGeneration: Int?
    /// `inputOpensForUnseenSong` waits for the microphone answer: the launch, the audio's return,
    /// a pause and an edit can all ask at once, and each would rebuild the graph again.
    @ObservationIgnored private var openingForSong = false

    @ObservationIgnored private var inputRequests = AudioInputRequests()

    init(engine: AudioEngine, documents: DocumentController, store: ProjectStore) {
        self.engine = engine
        self.documents = documents
        self.store = store
        engine.documentGeneration = { [weak store] in store?.documentGeneration ?? 0 }
        // A call, lost headphones, a rebuilt graph (a route change, a new rate, a reset) or a
        // followed clock's Stop pause the song: a take ends with it and keeps what it captured,
        // instead of resuming out of time after the pause (R10). The engine stopped the take's
        // input capture before the pause; the file is written out here. A MIDI take ends right
        // here, against the engine core it was played on: on a rate change a new core replaces
        // that one as soon as this returns.
        engine.onPausedFromOutside = { [weak self] in
            self?.finishBioPan()
            self?.endMIDITake()
            let pausedURL = self?.activeAudioURL
            Task {
                if let pausedURL, self?.activeAudioURL == pausedURL { await self?.stopRecording() }
                await self?.inputOpensForUnseenSong()
            }
        }
        engine.beforeSeek = { [weak self] in self?.finishBioPan() }
        // The audio is back — after a call, the background, a reset or a failed start: a song
        // that monitors always and waited for it opens its input now, where it stands.
        engine.onAudioBack = { [weak self] in
            Task { await self?.inputOpensForUnseenSong() }
        }
    }

    /// The keys picker and Arrange select the same live instrument. Keep an existing
    /// instrument arm with the keys, and leave an armed audio input alone.
    func chooseLiveInstrument(_ track: TrackID) async {
        guard !isRecording, store.project.track(track)?.kind == .instrument else { return }
        if LiveTrackChoice.movesArm(to: track, armed: armedTrack, in: store.project) {
            await toggleArm(track)
        } else if engine.liveTrackID(in: store.project) != track {
            engine.setLiveTrack(track)
        }
    }

    /// Arms `track`, or disarms it when it is the armed one. An instrument track records what is
    /// played on MIDI and plays it live; it needs no audio input.
    func toggleArm(_ track: TrackID) async {
        let request = inputRequests.chooseArm(track, document: store.documentGeneration)
        if isRecording {
            let asked = armedTrack
            await stopRecording()
            // Another toggle ran while the take was ending (a second deletion, say): this one
            // was asked of an arm state that is gone, and acting on it would re-arm a deleted
            // track and reopen the input.
            guard armedTrack == asked, inputRequests.isCurrent(request, document: store.documentGeneration) else { return }
        }
        // A deleted audio arm also releases its monitoring selection.
        let wasAudio = armedTrack.map { store.project.track($0)?.kind ?? .audio } == .audio
        if secondAudioTrack == track {
            secondAudioTrack = nil
            engine.setArmedTrack(armedTrack)
            return
        }
        if armedTrack == track {
            armedTrack = secondAudioTrack
            secondAudioTrack = nil
            engine.setArmedTrack(armedTrack)
            return
        }
        if store.project.track(track)?.kind == .instrument {
            if wasAudio {
                engine.setArmedTrack(nil)
            }
            secondAudioTrack = nil
            armedTrack = track
            engine.setLiveTrack(track)
            return
        }
        guard await engine.openInput(while: { !self.isRecording && self.stillNeeds(request) }),
              !isRecording, stillNeeds(request) else { return }
        secondAudioTrack = nil
        armedTrack = track
        engine.setArmedTrack(track)
    }

    private func stillNeeds(_ request: AudioInputRequests.Request) -> Bool {
        inputRequests.stillNeeds(request, in: store.project, document: store.documentGeneration)
    }

    /// Whether Record can start: an armed instrument track, or an armed audio track with the input open.
    /// With nothing armed, Record takes the track the keys play (`record()`), so it is ready
    /// whenever the song has an instrument track.
    var canRecord: Bool {
        guard !isCommitting else { return false }
        guard let armedTrack else { return engine.liveTrackID(in: store.project) != nil }
        guard let track = store.project.track(armedTrack) else { return false }
        if let secondAudioTrack { return engine.isTrackInputOpen && availableTogether(secondAudioTrack) }
        return track.kind == .instrument || engine.isTrackInputOpen
    }

    /// Some audio track hears its input whether armed or not, so the input stays open.
    private var monitorsAlways: Bool {
        store.project.tracks.contains { $0.kind == .audio && $0.monitor == .input }
    }

    /// Always-on monitoring requests the input immediately. Once the input is open, monitor and
    /// arm changes reuse it until the musician explicitly closes it or the app suspends the graph.
    func setMonitor(_ mode: MonitorMode, on track: TrackID) async {
        do { try store.perform(.setMonitor(track, mode)) } catch { return }
        if monitorsAlways {
            let generation = store.documentGeneration
            let request = inputRequests.monitoring(document: generation)
            _ = await engine.openInput(while: { self.stillNeeds(request) })
            // Another song opened during the microphone question: the input follows that one.
            if store.documentGeneration != generation { await inputFollowsSong() }
        }
    }

    func record() {
        guard case .none = takePhase else { return }
        // End a foreground voice gesture before taking a clock stamp, never during the take.
        engine.stopVoiceInput()
        if armedTrack == nil, let live = engine.liveTrackID(in: store.project) {
            // Nothing armed: Record arms the track the keys play, as arming it would, so the take
            // goes to the track that is heard (review of the first five minutes, 2026-10-25).
            armedTrack = live
            engine.setLiveTrack(live)
        }
        guard let track = armedTrack else { return }
        // Record starts the song. When it cannot run (audio that failed to come back), nothing
        // starts: a take over a stopped transport would be stamped at a frozen playhead, and a
        // MIDI take would outlive the core it was played on. Asked even while playing: a rebuild
        // that failed at the same rate leaves the transport playing over a stopped engine.
        guard engine.canPlay() else { return }
        if let source = store.project.track(track), source.kind == .instrument {
            let start = engine.beginLoopCapture()
            engine.live.startCapture(keepingMPE: keepsMPEPerformance)
            let pads = VideoPadPlan.source(for: source, in: store.project) != nil
                || WorldKit.isExpressive(track: source, in: store.project)
            let input = MIDISource(id: track, expressivePads: pads, hostedInstrument: source.instrument.device == .plugin,
                                   builtInSynth: source.instrument.device == .synth)
            let latency = engine.outputLatencySamples, rest = engine.isPlaying ? nil : engine.restingTick
            takePhase = .midi(track: input, start: start, latency: latency, rest: rest, document: store.documentGeneration)
            beginTakeWithoutFile()
            beginLoopStatus()
            // Notes played during a count-in land on its downbeat: the playhead waits there.
            if !engine.isPlaying { engine.playForRecording() }
            beginMIDISafety(for: input, from: start, latency: latency, rest: rest)
            return
        }
        if let secondAudioTrack, !canArmTogether(secondAudioTrack) { return }
        guard let file = documents.newTakeTarget() else { return }
        var lanes = [DocumentController.RecordingLane(track: track, file: file)]
        var other: (url: URL, channel: Int)?
        if let secondAudioTrack {
            guard let second = documents.newTakeTarget() else {
                documents.takeAbandoned(file)
                return
            }
            lanes.append(.init(track: secondAudioTrack, file: second))
            other = (second.url, store.project.track(secondAudioTrack)?.input ?? 0)
        }
        do {
            let held = store.project.track(track)
            try engine.beginTake(url: file.url, channel: held?.input ?? 0,
                                 stereo: held?.inputChannels == Track.maximumInputChannels, other: other) { [weak self] url in
                self?.closeAtLimit(url)
            }
        } catch {
            for lane in lanes { documents.discardEmptyTake(lane.file) }
            return
        }
        takePhase = .audio(lanes)
        beginLoopStatus()
        // The recorder records nothing until the count-in's downbeat (`EngineCore.countsIn`).
        if !engine.isPlaying { engine.playForRecording() }
    }

    private(set) var bioPanMessage: String?
    var isRecordingBioPan: Bool {
        if case .bioPan = takePhase { return true }
        return false
    }
    @ObservationIgnored private var bioPanTask: Task<Void, Never>?
    @ObservationIgnored private var bioPanTake: BioPanTake?

    private struct BioPanTake {
        let track: TrackID
        let generation: Int
        var capture: BioPanCapture
        var last: (tick: Double, time: Double, wraps: Int64)?
    }

    func beginBioPan(_ track: TrackID) {
        guard case .none = takePhase else { return }
        guard engine.isPlaying, !engine.countsIn, engine.activeLoop == nil,
              let capture = BioPanCapture(track: track, in: store.project, outputGeneration: engine.outputBreaks),
              engine.modulation.shareableValue(capture.source) != nil else {
            bioPanMessage = "Play without a loop and use a measuring camera or strap source routed to stereo pan. Existing automation is protected."
            return
        }
        bioPanTake = .init(track: track, generation: store.documentGeneration, capture: capture)
        takePhase = .bioPan
        beginTakeWithoutFile()
        bioPanMessage = "Recording pan only. Stop to save the editable lane."
        bioPanTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.isRecordingBioPan else { return }
                self.sampleBioPan()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    private func sampleBioPan() {
        guard var take = bioPanTake else { return }
        let output = engine.outputBreaks
        guard take.capture.acceptsOutput(output) else { finishBioPan(); return }
        guard engine.isPlaying, !engine.countsIn, engine.activeLoop == nil,
              take.generation == store.documentGeneration,
              take.capture.matches(track: take.track, in: store.project),
              let level = engine.modulation.shareableValue(take.capture.source) else {
            finishBioPan()
            return
        }
        let host = mach_absolute_time()
        guard let timing = engine.soundingPosition(atHostTime: host), timing.tick.isFinite,
              timing.tick >= 0, timing.tick < Double(MusicalTime.maximumTick),
              let rate = engine.sampleRate, timing.samplesPerTick > 0 else {
            if take.last != nil { finishBioPan() }
            return
        }
        let now = engine.hostSeconds(host), wraps = engine.loopWrapCount
        if let last = take.last {
            let elapsed = now - last.time
            let travelled = timing.tick - last.tick
            guard elapsed <= 0.25, wraps == last.wraps, travelled >= 0,
                  travelled <= (elapsed + 0.05) * rate / timing.samplesPerTick else {
                finishBioPan()
                return
            }
        }
        let tick = Tick(timing.tick.rounded(.down))
        guard tick > 0 else { return }
        guard take.capture.sample(level, at: tick, outputGeneration: output) else { finishBioPan(); return }
        take.last = (timing.tick, now, wraps)
        bioPanTake = take
    }

    func finishBioPan() {
        guard let take = bioPanTake else { return }
        bioPanTask?.cancel()
        bioPanTask = nil
        bioPanTake = nil
        takePhase = .none
        defer { endTakeWithoutFile() }
        guard take.generation == store.documentGeneration,
              take.capture.matches(track: take.track, in: store.project) else {
            bioPanMessage = "Recording not saved because the song or mapping changed."
            return
        }
        let outputChanged = !take.capture.acceptsOutput(engine.outputBreaks)
        let commands = take.capture.commands()
        guard !commands.isEmpty else {
            bioPanMessage = outputChanged ? "Audio setup changed before enough pan was recorded." : "No moving pan was captured."
            return
        }
        if documents.attempt(commands, title: "Record Bio Pan") {
            documents.writeTakeIfAway()
            bioPanMessage = outputChanged
                ? "Audio setup changed. Pan before the change was saved; the live route is off."
                : "Pan automation saved. The live route is off to avoid doubling."
        } else {
            bioPanMessage = "Pan automation could not be saved."
        }
    }

    /// Bind a delayed pause to the file which was active at the time of the interruption.
    private var activeAudioURL: URL? {
        guard case .audio(let lanes) = takePhase else { return nil }
        return lanes.first?.file.url
    }

    func stopRecording() async {
        if let ended = await takeEnds() { await land(ended) }
    }

    /// An audio take the engine has let go of, on its way into the song.
    private struct EndedTake {
        let take: RecordedTake
        let lanes: [DocumentController.RecordingLane]
    }

    /// Ends the running take as far as the engine: a count-in is called off, a MIDI take is
    /// committed at once, an audio take's file is closed. What comes back is the audio take that
    /// is still to be placed (`land`): reading it takes longer the longer the take is, and the
    /// transport's Stop does not wait for that.
    private func takeEnds() async -> EndedTake? {
        guard isRecording else { return nil }
        if isRecordingBioPan { finishBioPan(); return nil }
        engine.mpe.stopLiveThru()
        // Record or Stop pressed while the count-in still clicks: nothing was recorded, and the
        // song does not start.
        if engine.countsIn {
            await callOffCountIn()
            return nil
        }
        guard case .audio(let lanes) = takePhase else {
            endMIDITake()
            return nil
        }
        takePhase = .committing
        isLoopRecording = false
        return await closeAudio(lanes)
    }

    /// Claim the matching take before scheduling any work. A concurrent Stop can still pause
    /// playback, but cannot close the same file again or interrupt a subsequent take.
    private func closeAtLimit(_ url: URL) {
        guard case .audio(let lanes) = takePhase, lanes.count == 1, lanes.first?.file.url == url else { return }
        takePhase = .committing
        isLoopRecording = false
        Task { @MainActor in
            if let ended = await closeAudio(lanes) { await land(ended) }
            await inputOpensForUnseenSong()
        }
    }

    private func closeAudio(_ lanes: [DocumentController.RecordingLane]) async -> EndedTake? {
        defer { takePhase = .none }
        documents.capturesEnded(lanes.map(\.file))
        let closed: RecordedTake?
        do {
            closed = try await engine.endTake()
        } catch {
            // A damaged or unfinalized header is no proof that a file is empty.
            for lane in lanes { documents.takeAbandoned(lane.file) }
            return nil
        }
        guard let take = closed else {
            // Nothing to commit, so this take no longer holds the package (a rename waits while
            // a take runs).
            for lane in lanes { documents.discardEmptyTake(lane.file) }
            return nil
        }
        return EndedTake(take: take, lanes: lanes)
    }

    /// Places an ended take in the song.
    private func land(_ ended: EndedTake) async {
        // Placed with the map the take began under, which the engine kept with it — never the
        // map at the stop: a followed clock drifts, the engine keeps the song's musical position
        // across each change, and so the take's start sample names a later tick under the later
        // map, bars off on a long set (review 2026-10-28, 2.2).
        await documents.commitRecording(ended.take, lanes: ended.lanes)
    }

    /// The take Record began before its count-in's downbeat is dropped whole — an audio take's
    /// recorder never started, so its empty file goes — and the song stays where it stood.
    private func callOffCountIn() async {
        engine.cancelCountIn()
        isLoopRecording = false
        switch takePhase {
        case .midi:
            takePhase = .none
            endTakeWithoutFile()
            _ = engine.live.stopCapture()
            _ = engine.endLoopCapture()
            // Its copy too: left running it wrote the next take into this one's file.
            if let safety = midiSafety {
                midiSafety = nil
                safety.writing?.cancel()
                documents.midiTakeEnded(safety.clip, .nothingPlayed)
            }
        case .audio(let lanes):
            takePhase = .committing
            if let ended = await closeAudio(lanes) {
                // Capture crossed the downbeat before cancellation took effect.
                await land(ended)
            }
        case .none, .committing:
            break
        case .bioPan:
            finishBioPan()
        }
    }

    /// The take that just began shows "Loop Record · take N" while it is cut into passes.
    private func beginLoopStatus() {
        isLoopRecording = engine.recordsLoopPasses
        wrapsAtStart = engine.loopWrapCount
    }

    /// The pass the running loop record is in, from 1 — read by its leaf view, never by a body
    /// that hosts menus (Law 6): it is not observed.
    var loopTakeNumber: Int {
        Int(Swift.max(0, engine.loopWrapCount - wrapsAtStart)) + 1
    }

    /// Ends a running MIDI take at once and commits it. Synchronous, so it reads the rate and the
    /// position of the core the take was played on.
    func endMIDITake() {
        guard case .midi(let track, let start, let latency, let rest, let document) = takePhase else { return }
        takePhase = .none
        defer { endTakeWithoutFile() }
        isLoopRecording = false
        let safety = midiSafety
        midiSafety = nil
        safety?.writing?.cancel()
        let events = engine.live.stopCapture()
        let loop = engine.endLoopCapture()
        var outcome = DocumentController.MIDITakeOutcome.notOnTheSong
        defer { if let safety { documents.midiTakeEnded(safety.clip, outcome) } }
        // The graph is stopped during a rate change. Its count-in may still be waiting for
        // the first downbeat, in which case even keys touched during the clicks are discarded.
        guard !engine.countsIn else {
            outcome = .nothingPlayed
            return
        }
        guard document == store.documentGeneration else { return }
        outcome = commitMIDI(events.events, original: events.performance, from: start, loop: loop, latency: latency, rest: rest,
                             onto: track, firstClip: safety?.clip ?? ClipID())
    }

    /// The notes of a MIDI take as one new clip on `track`, placed on the bar it began in —
    /// one undo step. Each note sits where it was heard: the output latency is taken off. When the
    /// song looped while the take recorded, each pass of the loop is a clip of its own, folded
    /// with the ones before it so the newest sounds — the whole loop record still one undo step,
    /// as one take always was (Loop record, `LoopRecording`).
    private func commitMIDI(_ captured: [LiveRouter.Captured], original: LiveRouter.OriginalRecordings?, from start: LoopRecording.Moment,
                            loop: AudioEngine.MIDICaptureEnd, latency: Int64, rest: Tick?, onto held: MIDISource,
                            firstClip: ClipID) -> DocumentController.MIDITakeOutcome {
        guard let rate = engine.sampleRate else { return .notOnTheSong }
        let time = TimeConversion(tempoMap: engine.playedTempoMap(of: store.project), sampleRate: rate)
        let events = captured.map(\.event)
        // The bars of the meter the take was played in (a jam host's while following one).
        let meter = engine.playedMeterMap(of: store.project)
        var leftOut = 0
        let passes = LoopRecording.midiPasses(events, from: start, to: loop.end, wraps: loop.wraps, loop: loop.loop,
                                              latency: latency, time: time, meter: meter, videoPads: held.expressivePads,
                                              hostedInstrument: held.hostedInstrument,
                                              builtInSynth: held.builtInSynth, history: loop.history, rest: rest,
                                              leavingOut: { leftOut += $0.notes.count })
        guard !passes.isEmpty else { return .nothingPlayed }
        let commands = LoopRecording.midiCommands(passes, track: held.id, in: store.project, firstClip: firstClip)
        let title = passes.count > 1 ? "Loop Record MIDI" : "Record MIDI"
        guard documents.attempt(commands, title: title) else { return .notOnTheSong }
        documents.writeTakeIfAway()
        // One continuous original spans every pass. Associate it with the first retained clip.
        if let original {
            for case let .createClip(_, id, _, _) in commands {
                documents.keepMPEPerformance(original, clip: id)
                break
            }
        }
        if leftOut > 0 { documents.midiNotesLeftOut(leftOut) }
        return .onTheSong
    }

    @ObservationIgnored private let stopGate = TransportStopGate()

    /// A touch, Magic Tap, Shortcut or Watch Stop can arrive while the writer is
    /// closing. Join that Stop without consuming the cue or halting a later Play.
    func stopTransport() async {
        // Also a jam start that waits for its bar line, or the song begins after "Stopped".
        JamRegistry.shared.stoppedByHand(engine)
        var ended: EndedTake?
        let ownsStop = await stopGate.perform {
            let countedIn = engine.countsIn
            ended = await takeEnds()
            if countedIn {
                engine.cancelCountIn()
            } else {
                engine.transportStop()
            }
            // Said again now that it stands: the jam looked while the take was being closed, and a
            // phone that still played counted as one that had come back in.
            JamRegistry.shared.stoppedByHand(engine)
        }
        guard ownsStop else { return }
        // Reading the file is outside the gate. A later Stop remains a new press.
        if let ended { await land(ended) }
        await inputFollowsSong()
    }

    /// One permission request per document. A refused input waits for the next document or
    /// an explicit request. An interrupted or background session waits for the audio to return.
    private func inputOpensForUnseenSong() async {
        guard !openingForSong, !isRecording, monitorsAlways,
              store.documentGeneration != seenGeneration, engine.canOpenInputNow else { return }
        let generation = store.documentGeneration
        var opened = engine.isTrackInputOpen
        if !opened {
            openingForSong = true
            let request = inputRequests.monitoring(document: generation)
            opened = await engine.openInput(while: { self.stillNeeds(request) })
            openingForSong = false
        }
        guard store.documentGeneration == generation else {
            // Another song opened during the microphone question, and its own check already ran
            // while the input was still closed: it is asked again now, or the input stays open
            // for a song that uses none (fourth night review, critic).
            await inputFollowsSong()
            return
        }
        guard opened || engine.canOpenInputNow else { return }
        seenGeneration = generation
    }

    /// A newly opened song can request monitoring during playback. Ordinary edits and disarming
    /// leave the shared input alone.
    func inputFollowsSong() async {
        guard !isRecording else { return }
        let opened = store.documentGeneration != seenGeneration
        if monitorsAlways {
            // Where the song stands — after a call it is paused, and an edit must not send it to
            // bar 1 — and only while the audio runs; a song that waits stays unseen until it is
            // back (fourth night review, 2026-10-23).
            if opened { await inputOpensForUnseenSong() }
            return
        }
        seenGeneration = store.documentGeneration
    }

    /// A song take and any independent USB set must finish before the shared input can close.
    var canCloseInput: Bool { !isRecording && !isCommitting && !engine.liveInputReserved && !engine.voiceInputReserved }

    func closeInput() {
        guard canCloseInput else { return }
        inputRequests.closeInput()
        if let track = armedTrack, store.project.track(track)?.kind == .audio {
            armedTrack = nil
            secondAudioTrack = nil
            engine.setArmedTrack(nil)
        }
        seenGeneration = store.documentGeneration
        engine.closeInput()
    }

    /// Before another song replaces this one: a running take ends and lands in the song it was
    /// recorded for, and one still being committed lands too. Without this the take ended against
    /// the next song and was lost (audit 2026-10-23).
    func finishTakes() async {
        await stopRecording()
        await documents.takesSettled()
    }

    /// A deleted track cannot stay armed.
    func trackRemoved(from project: Project) async {
        if let secondAudioTrack, project.track(secondAudioTrack) == nil { await toggleArm(secondAudioTrack) }
        if let armedTrack, project.track(armedTrack) == nil { await toggleArm(armedTrack) }
    }
}
