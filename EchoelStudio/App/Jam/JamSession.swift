import AVFoundation
import Darwin
import EchoelCore
import EchoelEngine
import Foundation
import Observation
import UIKit

/// The jam (W16, founder 2026-10-31): host one, or join one nearby, and play to one bar. Off until
/// the musician hosts or joins on the Jam page (Song menu, Connect); `leave()` ends it, and nothing
/// of it is stored. The host owns the tempo, the time signature, Play and Stop and its bar lines and
/// speaks when they change (`JamBeacon`). A guest follows on the path of an external MIDI clock —
/// the engine plays the host's tempo and time signature in place of the song's
/// (`AudioEngine.externalTempo`, `externalSignature`), the song itself is never written, and the
/// same `PhaseLock` keeps the bars together (`JamFollower`). One external clock at a time: joining
/// turns Follow MIDI Clock off. Players can also share a musical direction using the cue controls.
///
/// Nothing here moves at the rate it measures where a view can see it: the page and the transport
/// read `role`, `nearby`, `members`, the followed tempo and time signature and `followPhase`, which
/// change only when the jam does; anchors, clock offsets and pings stay unobserved (Law 6).
@MainActor
@Observable
final class JamSession {
    enum Role: Equatable {
        case off
        case hosting
        /// Looking for a jam nearby (Join a Jam).
        case looking
        case joining(JamPeer)
        case joined(JamPeer)
    }

    private(set) var role: Role = .off {
        didSet {
            if (oldValue == .hosting) != (role == .hosting) { JamRegistry.shared.hostingChanged() }
        }
    }
    /// Jams found nearby while looking.
    private(set) var nearby: [JamPeer] = []
    /// Everyone in the jam as the list reads them, the host first.
    private(set) var members: [String] = []
    /// While hosting: phones that asked to join and wait for the host to let them in or not.
    private(set) var waiting: [JamPeer] = []
    /// The latest direction confirmed by this jam's host. Lives only for this session.
    private(set) var groupCue: JamCue?
    private var cuePeers: Set<JamPeer> = []
    private var tuningPeers: Set<JamPeer> = []
    private(set) var tuningProposal: TuningRequest?
    var tuningRecipientCount: Int { role == .hosting ? tuningPeers.count : 0 }

    func dismissTuning() { tuningProposal = nil }

    /// The host presses Offer. Never send a scale file, player notes or body readings.
    func offerTuning(_ value: TuningRequest) {
        guard role == .hosting, value.isValid, value.jam else { return }
        for peer in tuningPeers where guests.contains(peer) {
            link?.send(JamMessage(tuning: value), reliably: true, to: peer)
        }
    }

    /// While a guest follows: the host's tempo and time signature, which this phone plays.
    private(set) var followedTempo: Double?
    private(set) var followedSignature: TimeSignature?
    private(set) var followPhase: JamFollower.Phase = .waiting
    /// Updated only when the guest asks, cleared when its connection changes.
    private(set) var linkQuality: JamProbeWindow.Summary?
    private(set) var canInspectLink = false
    @ObservationIgnored private var probeWindow: JamProbeWindow?
    /// The host pressed Play with phones in the jam and waits for the next bar line
    /// (`playOnTheNextBar`): the transport shows Stop, which calls the start off.
    private(set) var startIsPending = false
    /// What went wrong, in words, until the next Host a Jam or Join a Jam.
    private(set) var problem: String?
    /// The problem when iOS refused the Local Network: only Settings can allow it again.
    static let localNetworkRefused =
        "Echoelmusic cannot reach nearby devices. Allow Local Network for Echoelmusic in Settings, Privacy & Security, then try again."
    /// The problem is one Settings can solve (the page offers Open Settings with it).
    var problemNeedsSettings: Bool { problem == Self.localNetworkRefused }

    /// A guest follows the host's clock: the tempo field is locked, Follow MIDI Clock waits.
    var followsJam: Bool {
        if case .joined = role { return true }
        return false
    }

    /// Whether a jam in any window of this app is hosted now (`JamRegistry`): the question Flow's
    /// body-sharing gate and the Body page ask, never one window's `role`.
    static var anyHosts: Bool { JamRegistry.shared.anyHosts }

    init() {
        JamRegistry.shared.add(self)
    }

    @ObservationIgnored private var engine: AudioEngine?
    @ObservationIgnored private var store: ProjectStore?
    @ObservationIgnored private var midi: MIDIInput?
    @ObservationIgnored private var link: JamLink?
    @ObservationIgnored private var currentLinkID: UUID?
    @ObservationIgnored private var follower = JamFollower()
    @ObservationIgnored private var beacon = JamBeacon()
    @ObservationIgnored private var guests: [JamPeer] = []
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    /// The host's announced start, from the press until its first check held it to its word.
    @ObservationIgnored private var countIn: JamCountIn?
    @ObservationIgnored private var countInTask: Task<Void, Never>?
    @ObservationIgnored private var joinTimer: Task<Void, Never>?
    @ObservationIgnored private var pings: UInt32 = 0
    @ObservationIgnored private var loopTurn = 0

    func attach(engine: AudioEngine, store: ProjectStore, midi: MIDIInput) {
        self.engine = engine
        self.store = store
        self.midi = midi
    }

    /// The device name shown to other players. `JamPeer.labels` tells identical names apart.
    private var myName: String {
        JamPeer.displayName(UIDevice.current.name)
    }

    // MARK: - Host, look, join, leave

    /// Hosts a jam: phones nearby can find this one and ask to join; the host lets each in (`letIn`).
    func host() {
        guard role == .off else { return }
        problem = nil
        let link = makeLink()
        guests = []
        beacon = JamBeacon()
        members = JamPeer.labels([myName])
        role = .hosting
        link.host()
        startLoop()
        DiagnosticLog.app.note("jam: host")
    }

    /// Looks for a jam nearby (Join a Jam).
    func look() {
        guard role == .off else { return }
        problem = nil
        nearby = []
        let link = makeLink()
        role = .looking
        link.browse()
        DiagnosticLog.app.note("jam: look")
    }

    /// Asks a jam found nearby to take this phone in.
    func join(_ host: JamPeer) {
        guard role == .looking, let link else { return }
        guard link.join(host) else {
            nearby.removeAll { $0 == host }
            return
        }
        problem = nil
        role = .joining(host)
        joinTimer?.cancel()
        joinTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(JamLink.joinTimeout + 5))
            guard !Task.isCancelled, let self, self.role == .joining(host) else { return }
            self.joinFailed(host)
        }
    }

    /// Leaves the jam — for the host, ends it; the others play on at the last tempo. This phone's
    /// song plays its own tempo and time signature again.
    func leave() {
        let closing = link
        currentLinkID = nil
        link = nil
        if role == .hosting, let closing {
            closing.send(.leave, reliably: true)
            // A moment for the word to go out before the connections close.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                closing.close()
            }
        } else {
            closing?.close()
        }
        loop?.cancel()
        loop = nil
        startTask?.cancel()
        startTask = nil
        countInTask?.cancel()
        countInTask = nil
        countIn = nil
        if startIsPending { startIsPending = false }
        joinTimer?.cancel()
        joinTimer = nil
        stopFollowing()
        measureHost(nil)
        role = .off
        nearby = []
        members = []
        waiting = []
        guests = []
        groupCue = nil
        tuningProposal = nil
        tuningPeers.removeAll()
        cuePeers.removeAll()
        DiagnosticLog.app.note("jam: leave")
    }

    private func makeLink() -> JamLink {
        let id = UUID()
        currentLinkID = id
        let token = String(id.uuidString.prefix(6))
        let link = JamLink(linkName: JamPeer.linkName(name: myName, token: token), onEvent: { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, self.currentLinkID == id else { return }
                self.handle(event)
            }
        })
        self.link = link
        return link
    }

    /// The host's answer to a phone that asked to join.
    func letIn(_ peer: JamPeer, _ admit: Bool) {
        guard role == .hosting, let link else { return }
        link.answer(peer, admit: admit)
        DiagnosticLog.app.note(admit ? "jam: let in" : "jam: turned away")
    }

    private func joinFailed(_ host: JamPeer) {
        role = .looking
        problem = "Couldn't join the jam hosted by \(host.name). Try again, or ask whether the jam is still open."
    }

    // MARK: - What the link says

    private func handle(_ event: JamLink.Event) {
        switch event {
        case .found(let peer):
            if case .looking = role, !nearby.contains(peer) { nearby.append(peer) }
        case .lost(let peer):
            nearby.removeAll { $0 == peer }
        case .connected(let peer):
            connected(peer)
        case .disconnected(let peer):
            disconnected(peer)
        case .received(let message, from: let peer, at: let time):
            received(message, from: peer, at: time)
        case .newer(let peer):
            switch role {
            case .joining(let host), .joined(let host): guard peer == host else { return }
            default: return
            }
            leave()
            problem = "This jam runs a newer version of Echoelmusic. Update Echoelmusic on this device to join it."
        case .waiting(let peers):
            let shown = role == .hosting ? peers : []
            if waiting != shown { waiting = shown }
        case .refused(let error):
            DiagnosticLog.app.note("jam: refused", error: error)
            leave()
            problem = Self.localNetworkRefused
        }
    }

    private func connected(_ peer: JamPeer) {
        switch role {
        case .hosting:
            if !guests.contains(peer) { guests.append(peer) }
            rosterChanged()
            link?.send(.supportsCues, reliably: true, to: peer)
            link?.send(.supportsTuning, reliably: true, to: peer)
            beacon.reset()
            DiagnosticLog.app.note("jam: a phone joined", [("phones", Double(guests.count + 1))])
        case .joining(let host) where host == peer:
            joinTimer?.cancel()
            joinTimer = nil
            link?.stopBrowsing()
            nearby = []
            role = .joined(host)
            measureHost(host)
            link?.send(.supportsCues, reliably: true, to: host)
            link?.send(.supportsTuning, reliably: true, to: host)
            members = JamPeer.labels([host.name, myName])
            // One external clock at a time: the jam's.
            if midi?.followedSource != nil { midi?.follow(nil) }
            follower = JamFollower()
            follower.joined(at: JamTime.now())
            publishPhase()
            startLoop()
            DiagnosticLog.app.note("jam: joined")
        case .joined(let host) where host == peer && probeWindow == nil && follower.phase != .ended:
            measureHost(host)
            link?.send(.supportsCues, reliably: true, to: host)
            link?.send(.supportsTuning, reliably: true, to: host)
        default:
            break
        }
    }

    private func disconnected(_ peer: JamPeer) {
        tuningPeers.remove(peer)
        if case .joined(let host) = role, host == peer { tuningProposal = nil }
        cuePeers.remove(peer)
        if cuePeers.isEmpty { groupCue = nil }
        switch role {
        case .hosting:
            guests.removeAll { $0 == peer }
            rosterChanged()
        case .joining(let host) where host == peer:
            joinTimer?.cancel()
            joinTimer = nil
            joinFailed(host)
        case .joined(let host) where host == peer:
            measureHost(nil)
            follower.linkDropped()
            publishPhase()
            DiagnosticLog.app.note("jam: host lost", because: "link")
        default:
            break
        }
    }

    private var cueEndpoint: JamCueEndpoint? {
        switch role {
        case .hosting where !cuePeers.isEmpty: .host(guests: cuePeers)
        case .joined(let host) where cuePeers.contains(host) && !hostIsGone: .guest(host: host)
        default: nil
        }
    }

    var canShareCue: Bool { cueEndpoint != nil }

    func share(_ cue: JamCue) { routeCue(cue, from: nil) }

    private func routeCue(_ cue: JamCue, from sender: JamPeer?) {
        guard let link, let delivery = cueEndpoint?.delivery(from: sender) else { return }
        switch delivery {
        case .sendToHost(let host):
            link.send(JamMessage(cue: cue), reliably: true, to: host)
        case .displayAndBroadcast:
            groupCue = cue
            for peer in cuePeers { link.send(JamMessage(cue: cue), reliably: true, to: peer) }
        case .display:
            groupCue = cue
        }
    }

    /// Both ends introduce themselves after connecting. Echo the first introduction once so
    /// either endpoint can finish joining first. Older builds ignore the optional message.
    private func acceptCues(from peer: JamPeer) {
        switch role {
        case .hosting: guard guests.contains(peer) else { return }
        case .joined(let host): guard peer == host else { return }
        default: return
        }
        guard cuePeers.insert(peer).inserted else { return }
        link?.send(.supportsCues, reliably: true, to: peer)
        if role == .hosting, let groupCue { link?.send(JamMessage(cue: groupCue), reliably: true, to: peer) }
    }

    private func received(_ message: JamMessage, from peer: JamPeer, at time: Double) {
        // Deliveries already queued when the host disconnects or ends the jam cannot
        // restart its transport or restore a cue. A fresh connection opens a new window.
        if case .joined(let host) = role, peer != host || probeWindow?.host != host { return }
        if message.kind == .supportsTuning {
            switch role {
            case .hosting: guard guests.contains(peer) else { return }
            case .joined(let host): guard peer == host else { return }
            default: return
            }
            if tuningPeers.insert(peer).inserted {
                link?.send(.supportsTuning, reliably: true, to: peer)
            }
            return
        }
        if message.kind == .supportsCues {
            acceptCues(from: peer)
            return
        }
        if message.kind == .cue, let cue = message.cue {
            routeCue(cue, from: peer)
            return
        }
        guard case .joined(let host) = role, host == peer, let engine else { return }
        switch message.kind {
        case .state:
            guard let state = message.state else { return }
            let action = follower.received(state, at: time, playing: engine.isPlaying)
            followHostClock()
            apply(action)
        case .pong:
            guard let pong = message.pong, probeWindow?.received(pong, from: peer, at: time) == true else { return }
            follower.received(pong, at: time)
        case .roster:
            guard let roster = message.roster else { return }
            let labels = JamPeer.labels(roster)
            if labels != members { members = labels }
        case .leave:
            measureHost(nil)
            follower.hostLeft()
            DiagnosticLog.app.note("jam: host ended the jam")
        case .tuning:
            if tuningPeers.contains(host), !hostIsGone, let value = message.tuning, value.isValid, value.jam {
                tuningProposal = value
            }
            return
        case .ping, .cue, .supportsCues, .supportsTuning:
            break
        }
        publishPhase()
    }

    // MARK: - Hosting

    private func rosterChanged() {
        let names = [myName] + guests.map(\.name)
        members = JamPeer.labels(names)
        link?.send(JamMessage(roster: names), reliably: true)
    }

    /// The host's word, when its beacon says it is due: what it plays, anchored where it is heard.
    /// Not while it counts in: the announced start is its word until the first check held it.
    private func speak() {
        guard countIn == nil, let link, let engine, let store, !guests.isEmpty else { return }
        let project = store.project
        let map = engine.playedTempoMap(of: project)
        let state: JamState
        if engine.isPlaying {
            let now = mach_absolute_time()
            // The first buffer after Play is not heard yet: the anchor waits for it.
            guard let heard = engine.heardPosition(atHostTime: now) else { return }
            let position = Swift.max(0, heard.tick)
            state = JamState(tempo: map.bpm(at: MusicalTime.integer(position.rounded(.down))), signature: project.timeSignature,
                             isPlaying: true, anchorTick: position, anchorTime: JamTime.seconds(now))
        } else {
            let position = engine.playheadTick(in: project)
            state = JamState(tempo: map.bpm(at: position), signature: project.timeSignature, isPlaying: false,
                             anchorTick: Double(position), anchorTime: JamTime.now())
        }
        if let due = beacon.due(state) {
            link.send(JamMessage(state: due), reliably: true)
        }
    }

    /// The host's Play while phones are in the jam (founder 2026-10-31): announced at once for the
    /// next bar line of the jam's grid and started there, so every phone comes in together, the
    /// song from the start of the bar its playhead stands in (`JamCountIn`). False, with nothing
    /// done — Play then starts at once, as it always did — without a phone in the jam, while the
    /// song plays or already counts in, while this phone follows a MIDI clock (whose Start is the
    /// start), or while the audio cannot run.
    func playOnTheNextBar() -> Bool {
        guard role == .hosting, !guests.isEmpty, !startIsPending, midi?.followedSource == nil,
              let link, let engine, let store, !engine.isPlaying, !engine.externalTransportHeld, engine.canPlay() else { return false }
        let project = store.project
        let playhead = engine.playheadTick(in: project)
        guard let announced = JamCountIn(playhead: playhead, now: JamTime.now(),
                                         tempo: engine.playedTempoMap(of: project).bpm(at: playhead),
                                         signature: project.timeSignature) else { return false }
        // A start is always news, whatever the beacon said last.
        beacon.reset()
        guard let due = beacon.due(announced.state) else { return false }
        link.send(JamMessage(state: due), reliably: true)
        countIn = announced
        startIsPending = true
        let delay = Self.secondsUntilHeard(at: announced.state.anchorTime)
        countInTask = Task { @MainActor [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            self?.beginCountIn()
        }
        DiagnosticLog.app.note("jam: count in", [("tick", announced.state.anchorTick),
                                                 ("seconds", announced.state.anchorTime - JamTime.now())])
        return true
    }

    /// Stop while the host counts in: the start is called off, here and on every phone.
    func cancelPendingStart() {
        guard startIsPending else { return }
        countInTask?.cancel()
        countInTask = nil
        countIn = nil
        startIsPending = false
        speak()
        DiagnosticLog.app.note("jam: count-in called off")
    }

    /// The bar line has come: the song from the announced bar, started early by the output's
    /// latency like a guest's start; a buffer later the first check holds it to its word.
    private func beginCountIn() {
        countInTask = nil
        guard startIsPending, let announced = countIn, let engine else { return }
        guard !engine.externalTransportHeld else { cancelPendingStart(); return }
        startIsPending = false
        // Something else started the song meanwhile (Record, a launch): that start stands, and the
        // host's next word says where it is.
        guard !engine.isPlaying else {
            countIn = nil
            return
        }
        engine.seek(toTick: MusicalTime.integer(announced.state.anchorTick))
        engine.play()
        guard engine.isPlaying else {
            // The audio refused: the next word says the host is stopped, and the phones stop too.
            countIn = nil
            return
        }
        DiagnosticLog.app.note("jam: host start", [("tick", announced.state.anchorTick)])
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            self?.holdCountIn()
        }
    }

    /// The host's first check after its counted-in start: what it hears, brought onto the bar
    /// line it announced (`JamCountIn.correction`). Then it speaks as usual again.
    private func holdCountIn() {
        guard !startIsPending, let announced = countIn else { return }
        guard let engine, engine.isPlaying else {
            countIn = nil
            return
        }
        let now = mach_absolute_time()
        // The first buffer after Play is not heard yet: the check waits for it — for a second at
        // most, on a device that gives no host time.
        guard let heard = engine.heardPosition(atHostTime: now) else {
            if JamTime.seconds(now) > announced.state.anchorTime + 1 { countIn = nil }
            return
        }
        switch announced.correction(heard: heard.tick, atHostTime: JamTime.seconds(now)) {
        case .none:
            break
        case .nudge(let seconds):
            engine.nudge(seconds: seconds)
        case .relock(let gap):
            engine.relock(byTicks: gap, samplesPerTick: heard.samplesPerTick)
        }
        countIn = nil
    }

    // MARK: - Following

    /// The engine plays the host's tempo and time signature: set when they change, never written
    /// into the song.
    private func followHostClock() {
        guard let engine, let state = follower.state else { return }
        if followedTempo != state.tempo { followedTempo = state.tempo }
        if followedSignature != state.signature { followedSignature = state.signature }
        if engine.externalTempo != state.tempo { engine.externalTempo = state.tempo }
        if engine.externalSignature != state.signature { engine.externalSignature = state.signature }
        if !engine.followsExternalClock { engine.followsExternalClock = true }
    }

    /// The song's own tempo and time signature again — unless a MIDI clock is followed, which the
    /// jam never set.
    private func stopFollowing() {
        follower = JamFollower()
        if followedTempo != nil { followedTempo = nil }
        if followedSignature != nil { followedSignature = nil }
        publishPhase()
        guard let engine, engine.followsExternalClock, midi?.followedSource == nil else { return }
        engine.followsExternalClock = false
        engine.externalTempo = nil
        engine.externalSignature = nil
    }

    private func apply(_ action: JamFollower.Action) {
        switch action {
        case .none:
            break
        case .pause:
            startTask?.cancel()
            startTask = nil
            guard let engine, engine.isPlaying else { return }
            engine.pauseFromOutside(nil)
            store?.endGesture()
        case .start(let start):
            schedule(start)
        }
    }

    /// Starts the transport so the bar line is heard when the host hears it: early by the output's
    /// latency and one and a half buffers, since the audio begins with the next buffer. The first
    /// phase check takes out what is left (`JamFollower.correct`).
    private func schedule(_ start: JamStart) {
        startTask?.cancel()
        guard engine?.externalTransportHeld != true else {
            startTask = nil
            follower.started(false)
            publishPhase()
            return
        }
        let delay = Self.secondsUntilHeard(at: start.localTime)
        startTask = Task { @MainActor [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            self?.begin(start)
        }
    }

    /// How long to wait before Play so the start is heard at `time` on this phone's clock.
    private static func secondsUntilHeard(at time: Double) -> Double {
        let session = AVAudioSession.sharedInstance()
        let latency = bounded(session.outputLatency, 0.25)
        let buffer = bounded(session.ioBufferDuration, 0.1)
        return time - latency - 1.5 * buffer - JamTime.now()
    }

    private func begin(_ start: JamStart) {
        startTask = nil
        guard let engine, follower.phase == .starting else { return }
        // The output may have disappeared while waiting for the announced bar.
        guard !engine.externalTransportHeld else {
            follower.started(false)
            publishPhase()
            return
        }
        engine.seek(toTick: start.songTick(loop: engine.activeLoop))
        engine.play()
        follower.started(engine.isPlaying)
        publishPhase()
        DiagnosticLog.app.note("jam: start", [("tick", start.hostTick)])
        // The first phase check as soon as a buffer is heard, not a quarter second later.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            self?.correctPhase()
        }
    }

    /// What this phone hears against the host's bar, and the follower's answer.
    private func correctPhase() {
        guard let engine, engine.isPlaying else { return }
        let now = mach_absolute_time()
        guard let heard = engine.heardPosition(atHostTime: now) else { return }
        switch follower.correct(heard: heard.tick, atLocal: JamTime.seconds(now)) {
        case .none:
            break
        case .nudge(let seconds):
            engine.nudge(seconds: seconds)
        case .relock(let gap):
            engine.relock(byTicks: gap, samplesPerTick: heard.samplesPerTick)
        }
    }

    private func ping() {
        guard let host = probeWindow?.host else { return }
        pings &+= 1
        let ping = JamPing(id: pings, sentAt: JamTime.now())
        if link?.send(JamMessage(ping: ping), reliably: false, to: host) == true {
            probeWindow?.sent(ping)
        }
    }

    private func measureHost(_ host: JamPeer?) {
        probeWindow = host.map(JamProbeWindow.init(host:))
        canInspectLink = host != nil
        linkQuality = nil
    }

    func inspectLinkQuality() {
        linkQuality = probeWindow?.summary(at: JamTime.now())
    }

    private func publishPhase() {
        if followPhase != follower.phase { followPhase = follower.phase }
        if hostIsGone { groupCue = nil; tuningProposal = nil }
    }

    private static func bounded(_ seconds: Double, _ most: Double) -> Double {
        seconds.isFinite ? Swift.min(Swift.max(seconds, 0), most) : 0
    }

    // MARK: - The loop

    /// Eight times a second while hosting or joined.
    private func startLoop() {
        loop?.cancel()
        loopTurn = 0
        loop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(125))
            }
        }
    }

    private func tick() {
        loopTurn &+= 1
        switch role {
        case .hosting:
            // Once a second: a request the asking phone has given up on is answered no.
            if loopTurn % 8 == 0 { link?.expireRequests() }
            if countIn != nil {
                holdCountIn()
            } else if loopTurn % 2 == 0 {
                speak()
            }
        case .joined:
            guard let engine else { return }
            // Eight pings a second for the first second, so the clocks are measured before the
            // host's next bar; then two.
            if loopTurn <= 8 || loopTurn % 4 == 0 { ping() }
            apply(follower.check(at: JamTime.now(), playing: engine.isPlaying))
            if loopTurn % 2 == 0 { correctPhase() }
            publishPhase()
        case .off, .looking, .joining:
            break
        }
    }

    // MARK: - In words

    /// What the follow does, in a sentence, for the page.
    var followText: String {
        switch followPhase {
        case .waiting: "Waiting for the host's timing."
        case .stopped: "The host is stopped. You come in on its next bar when it plays."
        case .starting: "Coming in on the host's next bar."
        case .following: "Following the Jam."
        case .sittingOut: "Stopped here while the host plays. Tap Play to come back in, or wait for the host's next start."
        case .hostLost: "Jam host lost. Playing on at \(tempoText)."
        case .ended: "The host ended the jam. Playing on at \(tempoText)."
        }
    }

    /// The host went quiet or ended the jam: what the page and the transport mark as a warning.
    var hostIsGone: Bool { followPhase == .hostLost || followPhase == .ended }

    /// The jam in one line under the transport; nil without one.
    var transportLine: (text: String, warning: Bool)? {
        switch role {
        case .hosting:
            return (text: startIsPending ? "Starting on the next bar." : "Hosting a Jam.", warning: false)
        case .joined:
            return (text: followText, warning: hostIsGone)
        case .off, .looking, .joining:
            return nil
        }
    }

    private var tempoText: String {
        followedTempo.map { NumberText.string($0, decimalsUpTo: 2, unit: "BPM") } ?? "the last tempo"
    }
}

/// Every window's jam, held weakly. Each window has its own (`StudioView`), but they play one engine
/// and one song, so a jam hosted in any window carries the tempo of all of them off the device.
/// Observed through `changes`, which moves whenever any jam starts or ends hosting, so a view that
/// asks `anyHosts` is drawn again even for a jam in a window opened after it drew; Flow's look asks
/// four times a second. A window closed while it hosts takes its jam with it without moving
/// `changes`: Flow's next look sees that at once, a view at its next redraw — until then it stays
/// closed, the safe side.
@MainActor
@Observable
final class JamRegistry {
    static let shared = JamRegistry()

    @ObservationIgnored private let jams = NSHashTable<JamSession>.weakObjects()
    /// Moves when a jam starts or ends hosting; read by `anyHosts` so its readers are observed.
    private var changes = 0

    func add(_ jam: JamSession) {
        jams.add(jam)
    }

    func hostingChanged() {
        changes &+= 1
    }

    var anyHosts: Bool {
        _ = changes
        return jams.allObjects.contains { $0.role == .hosting }
    }
}
