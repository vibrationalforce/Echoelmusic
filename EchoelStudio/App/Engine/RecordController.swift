import EchoelCore
import EchoelEngine
import Foundation
import Observation

/// Arming and recording. One audio track is armed at a time; arming opens the input,
/// disarming closes it. Record starts a take on the armed track (and the song, if it is not
/// playing); stopping turns the take into a region in one undo step. Arm state belongs to the
/// session, not to the song, so it is not saved.
@MainActor
@Observable
final class RecordController {
    private(set) var armedTrack: TrackID?
    /// A take records now, audio or MIDI (a count-in included).
    var isRecording: Bool {
        switch takePhase {
        case .audio, .midi: true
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

    /// The take, from Record until the engine lets go of it — one value, so a running take is
    /// audio or MIDI, never both and never neither. It replaced a flag and three stored values
    /// that could disagree, and it names the moment that had no name: Stop was pressed, the
    /// engine still writes the file out (`TakeLifecycle.finishing`) and refuses a new take.
    /// Record looked ready there, and a press made a take file only to throw it away.
    private enum TakePhase {
        case none
        /// An audio take onto `track`, into `file`.
        case audio(track: TrackID, file: DocumentController.TakeTarget)
        /// A MIDI take onto the instrument track `track`, begun at `start` on the engine's two
        /// clocks: its passes of the loop are counted from there. `latency` is the output latency
        /// in samples at its start, the output's measured offset included — read then, as an audio
        /// take's is, because headphones that drop out end the take with the next output current.
        case midi(track: TrackID, start: LoopRecording.Moment, latency: Int64)
        /// Stopped; the engine writes the audio take's file out.
        case committing
    }
    private var takePhase: TakePhase = .none
    /// The song `inputFollowsSong` last saw, so it can tell an opened song from an edit.
    @ObservationIgnored private var seenGeneration: Int?
    /// `inputOpensForUnseenSong` waits for the microphone answer: the launch, the audio's return,
    /// a pause and an edit can all ask at once, and each would rebuild the graph again.
    @ObservationIgnored private var openingForSong = false

    init(engine: AudioEngine, documents: DocumentController, store: ProjectStore) {
        self.engine = engine
        self.documents = documents
        self.store = store
        // A call, lost headphones, a rebuilt graph (a route change, a new rate, a reset) or a
        // followed clock's Stop pause the song: a take ends with it and keeps what it captured,
        // instead of resuming out of time after the pause (R10). The engine stopped the take's
        // input capture before the pause; the file is written out here. A MIDI take ends right
        // here, against the engine core it was played on: on a rate change a new core replaces
        // that one as soon as this returns.
        engine.onPausedFromOutside = { [weak self] in
            self?.endMIDITake()
            Task {
                await self?.stopRecording()
                await self?.inputOpensForUnseenSong()
            }
        }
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
        if isRecording {
            let asked = armedTrack
            await stopRecording()
            // Another toggle ran while the take was ending (a second deletion, say): this one
            // was asked of an arm state that is gone, and acting on it would re-arm a deleted
            // track and reopen the input.
            guard armedTrack == asked else { return }
        }
        // An armed track that is gone (deleted, or another song opened) counts as audio: its kind
        // cannot be read any more, and closing an input nothing else wants is always right. Read
        // from the project alone, it left the microphone open, and every recovery reopened it.
        let wasAudio = armedTrack.map { store.project.track($0)?.kind ?? .audio } == .audio
        if armedTrack == track {
            armedTrack = nil
            engine.setArmedTrack(nil)
            if wasAudio, !monitorsAlways { engine.closeInput() }
            return
        }
        if store.project.track(track)?.kind == .instrument {
            if wasAudio {
                engine.setArmedTrack(nil)
                if !monitorsAlways { engine.closeInput() }
            }
            armedTrack = track
            engine.setLiveTrack(track)
            return
        }
        let generation = store.documentGeneration
        guard await engine.openInput() else { return }
        guard store.documentGeneration == generation, store.project.track(track) != nil else {
            // Another song opened during the microphone question: the track asked for is not in
            // it, and the input opened for it is asked again for the song that is (fifth night
            // review, 2026-10-23).
            await inputFollowsSong()
            return
        }
        armedTrack = track
        engine.setArmedTrack(track)
    }

    /// Whether Record can start: an armed instrument track, or an armed audio track with the input open.
    /// With nothing armed, Record takes the track the keys play (`record()`), so it is ready
    /// whenever the song has an instrument track.
    var canRecord: Bool {
        guard !isCommitting else { return false }
        guard let armedTrack else { return engine.liveTrackID(in: store.project) != nil }
        guard let track = store.project.track(armedTrack) else { return false }
        return track.kind == .instrument || engine.isInputOpen
    }

    /// Some audio track hears its input whether armed or not, so the input stays open.
    private var monitorsAlways: Bool {
        store.project.tracks.contains { $0.kind == .audio && $0.monitor == .input }
    }

    /// When an audio track hears its input. `in` opens the input now; leaving the last `in`
    /// closes it again unless a track is armed. Only on this choice — never on any edit, because
    /// opening the input reconfigures the session and stops the song.
    func setMonitor(_ mode: MonitorMode, on track: TrackID) async {
        do { try store.perform(.setMonitor(track, mode)) } catch { return }
        if monitorsAlways {
            let generation = store.documentGeneration
            _ = await engine.openInput()
            // Another song opened during the microphone question: the input follows that one.
            if store.documentGeneration != generation { await inputFollowsSong() }
        } else if armedTrack == nil, !isRecording {
            engine.closeInput()
        }
    }

    func record() {
        guard case .none = takePhase else { return }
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
        if store.project.track(track)?.kind == .instrument {
            let start = engine.beginLoopCapture()
            engine.live.startCapture()
            takePhase = .midi(track: track, start: start, latency: engine.outputLatencySamples)
            beginLoopStatus()
            // Notes played during a count-in land on its downbeat: the playhead waits there.
            if !engine.isPlaying { engine.playForRecording() }
            return
        }
        guard let file = documents.newTakeTarget() else { return }
        do {
            let held = store.project.track(track)
            try engine.beginTake(url: file.url, channel: held?.input ?? 0,
                                 stereo: held?.inputChannels == Track.maximumInputChannels)
        } catch {
            documents.takeAbandoned(file)
            return
        }
        takePhase = .audio(track: track, file: file)
        beginLoopStatus()
        // The recorder records nothing until the count-in's downbeat (`EngineCore.countsIn`).
        if !engine.isPlaying { engine.playForRecording() }
    }

    func stopRecording() async {
        if let ended = await takeEnds() { await land(ended) }
    }

    /// An audio take the engine has let go of, on its way into the song.
    private struct EndedTake {
        let take: RecordedTake
        let file: DocumentController.TakeTarget
        let track: TrackID
    }

    /// Ends the running take as far as the engine: a count-in is called off, a MIDI take is
    /// committed at once, an audio take's file is closed. What comes back is the audio take that
    /// is still to be placed (`land`): reading it takes longer the longer the take is, and the
    /// transport's Stop does not wait for that.
    private func takeEnds() async -> EndedTake? {
        guard isRecording else { return nil }
        // Record or Stop pressed while the count-in still clicks: nothing was recorded, and the
        // song does not start.
        if engine.countsIn {
            await callOffCountIn()
            return nil
        }
        guard case .audio(let track, let file) = takePhase else {
            endMIDITake()
            return nil
        }
        takePhase = .committing
        isLoopRecording = false
        let closed = await engine.endTake()
        // The engine let go of the take (`TakeLifecycle.finished`): Record may begin the next one.
        // Nothing else leaves `committing`, so the phase is still it here.
        takePhase = .none
        guard let take = closed else {
            // Nothing to commit, so this take no longer holds the package (a rename waits while
            // a take runs).
            documents.takeAbandoned(file)
            return nil
        }
        return EndedTake(take: take, file: file, track: track)
    }

    /// Places an ended take in the song.
    private func land(_ ended: EndedTake) async {
        // Placed with the map the take began under, which the engine kept with it — never the
        // map at the stop: a followed clock drifts, the engine keeps the song's musical position
        // across each change, and so the take's start sample names a later tick under the later
        // map, bars off on a long set (review 2026-10-28, 2.2).
        await documents.commitTake(ended.take, target: ended.file, onto: ended.track, tempoMap: ended.take.tempoMap)
    }

    /// The take Record began before its count-in's downbeat is dropped whole — an audio take's
    /// recorder never started, so its empty file goes — and the song stays where it stood.
    private func callOffCountIn() async {
        engine.cancelCountIn()
        isLoopRecording = false
        switch takePhase {
        case .midi:
            takePhase = .none
            _ = engine.live.stopCapture()
            _ = engine.endLoopCapture()
        case .audio(_, let file):
            takePhase = .committing
            _ = await engine.endTake()
            takePhase = .none
            documents.takeAbandoned(file)
        case .none, .committing:
            break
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
    private func endMIDITake() {
        guard case .midi(let track, let start, let latency) = takePhase else { return }
        takePhase = .none
        isLoopRecording = false
        let events = engine.live.stopCapture()
        commitMIDI(events, from: start, loop: engine.endLoopCapture(), latency: latency, onto: track)
    }

    /// The notes of a MIDI take as one new clip on `track`, placed on the bar it began in —
    /// one undo step. Each note sits where it was heard: the output latency is taken off. When the
    /// song looped while the take recorded, each pass of the loop is a clip of its own, folded
    /// with the ones before it so the newest sounds — the whole loop record still one undo step,
    /// as one take always was (Loop record, `LoopRecording`).
    private func commitMIDI(_ captured: [LiveRouter.Captured], from start: LoopRecording.Moment,
                            loop: (wraps: [Int64], loop: Range<Tick>?, end: LoopRecording.Moment),
                            latency: Int64, onto track: TrackID) {
        guard let rate = engine.sampleRate, let held = store.project.track(track) else { return }
        let time = TimeConversion(tempoMap: engine.playedTempoMap(of: store.project), sampleRate: rate)
        let events = captured.map {
            LoopRecording.Event(moment: LoopRecording.Moment(sample: $0.sample, played: $0.played),
                                status: $0.status, data1: $0.data1, data2: $0.data2)
        }
        // The bars of the meter the take was played in (a jam host's while following one).
        let meter = engine.playedMeterMap(of: store.project)
        var passes = LoopRecording.midiPasses(events, from: start, to: loop.end, wraps: loop.wraps, loop: loop.loop,
                                              latency: latency, time: time, meter: meter)
        guard !passes.isEmpty else { return }
        if passes.count > 1, let span = loop.loop {
            passes = LoopRecording.newest(passes, room: LoopRecording.room(on: held, in: store.project, over: span))
        }
        // One above the track's highest take, never by count: after Take 1 and Take 3 comes Take 4.
        let number = Names.number(after: "Take", taken: held.clips.map(\.name))
        // A take over earlier ones joins them as a lane of their take folder and sounds over its
        // span (Recovery 4); the earlier takes stay, to be comped. Over nothing it stays a clip.
        try? store.perform(LoopRecording.midiCommands(passes, track: track, firstNumber: number),
                           title: passes.count > 1 ? "Loop Record MIDI" : "Record MIDI")
    }

    /// The transport's Stop: ends a take first, so the take never outlives the song playing.
    func stopTransport() async {
        // During a count-in this Stop calls it off and leaves the cue: it is no second Stop.
        let countedIn = engine.countsIn
        let ended = await takeEnds()
        // The song stops as soon as the engine has let go of the take — until then the phase was
        // `committing` and Record refused — and the take is placed after that. Stopped only after
        // the placing, the song played on for as long as reading the take took, with Record ready:
        // a take begun there had the transport halted under it by this, the older, Stop.
        if countedIn {
            engine.cancelCountIn()
        } else {
            engine.transportStop()
        }
        if let ended { await land(ended) }
        await inputFollowsSong()
    }

    /// A pause from outside — a followed clock's Stop, a call, lost headphones, a rate change — is a
    /// stop too: a song that monitors always and was opened while playing opens its input here, as
    /// it does at the transport's Stop (second night review, 2026-10-23: only the on-screen Stop
    /// did). It only ever opens, never closes: the same callback runs while an arm opens the input,
    /// before the arm is recorded. The song stays where the pause left it — Play or a clock's
    /// Continue goes on from there — and opening waits while a call or a lost audio system holds
    /// the session: the song stays unseen, so the next Stop or edit opens it once the audio is back.
    /// It counts as seen only when the input really opened (third night review, 2026-10-23: it
    /// rewound to bar 1, and a call marked the song seen and then failed, leaving it deaf) — or
    /// when it was tried with the audio running and refused: no permission, an input at another
    /// rate. Tried again at every pause, each locate of a followed clock would stop and restart
    /// the audio (fourth night review, 2026-10-23). A song that waits for the audio — a call, the
    /// background — is opened by its return (`AudioEngine.onAudioBack`), and by every Stop and
    /// edit (`inputFollowsSong`), here too.
    /// One at a time: a second ask while the first waits for the microphone answer is the same ask
    /// (fifth night review, 2026-10-23: the launch alone asked twice, and a refusal rebuilt the
    /// graph twice over).
    private func inputOpensForUnseenSong() async {
        guard !openingForSong, !engine.isPlaying, !isRecording, monitorsAlways,
              store.documentGeneration != seenGeneration, engine.canOpenInputNow else { return }
        let generation = store.documentGeneration
        var opened = engine.isInputOpen
        if !opened {
            openingForSong = true
            opened = await engine.openInputKeepingPosition()
            openingForSong = false
        }
        guard store.documentGeneration == generation else {
            // Another song opened during the microphone question, and its own check already ran
            // while the input was still closed: it is asked again now, or the input stays open
            // for a song that uses none (fourth night review, critic).
            await inputFollowsSong()
            return
        }
        guard opened || (engine.canOpenInputNow && !engine.isPlaying) else { return }
        seenGeneration = generation
    }

    /// The input is open while something wants it: an armed audio track, a take, a track that
    /// monitors always. A song opened, an undo or a deleted track can change that without going
    /// through `setMonitor`: the microphone stayed live for a song that uses none, and a song
    /// that monitors always opened deaf (audit 2026-10-23). Run on every song change. Never while
    /// playing: opening or closing reconfigures the session and stops the song, so it waits for
    /// Stop. It opens only for an opened song, never on an ordinary edit (`setMonitor`).
    func inputFollowsSong() async {
        guard !engine.isPlaying, !isRecording else { return }
        // Read only past the wait: a song opened while playing is still news at Stop, or a song
        // that monitors always stays deaf after it (review 2026-10-23).
        let opened = store.documentGeneration != seenGeneration
        if monitorsAlways {
            // Where the song stands — after a call it is paused, and an edit must not send it to
            // bar 1 — and only while the audio runs; a song that waits stays unseen until it is
            // back (fourth night review, 2026-10-23).
            if opened { await inputOpensForUnseenSong() }
            return
        }
        seenGeneration = store.documentGeneration
        // Also while suspended in the background: an input that would reopen at the return is
        // closed for a song that no longer wants it.
        guard engine.holdsInput else { return }
        if let armed = armedTrack, store.project.track(armed)?.kind == .audio { return }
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
        guard let armed = armedTrack, project.track(armed) == nil else { return }
        await toggleArm(armed)
    }
}
