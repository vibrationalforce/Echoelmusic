import CoreMIDI
import Darwin
import EchoelCore
import EchoelEngine
import Foundation
import Observation
import Synchronization
import os

/// App-created virtual endpoints have no owning device. Use the actual endpoint and device
/// handles in addition to the persistent ID so hot-plug never rearms a stale route.
struct MPEHardwareEndpoint: Identifiable, Hashable {
    let id: MIDIUniqueID
    let name: String
    let endpoint: MIDIEndpointRef
    let device: MIDIDeviceRef

    init?(_ endpoint: MIDIEndpointRef, id: MIDIUniqueID, name: String) {
        var entity = MIDIEntityRef(), device = MIDIDeviceRef()
        guard MIDIEndpointGetEntity(endpoint, &entity) == noErr, entity != 0,
              MIDIEntityGetDevice(entity, &device) == noErr, device != 0 else { return nil }
        self.id = id
        self.name = name
        self.endpoint = endpoint
        self.device = device
    }
}

/// MPE out (wave W5b): the live track's notes go to the outputs the musician picked as an MPE
/// lower zone — every note on a member channel of its own, so a receiving MPE synth (in AUM, a
/// Seaboard-class synth, an MPE track in a DAW) bends, presses and slides each note apart. The
/// body sets two of the three per-note dimensions: pressure and slide follow the modulation
/// sources chosen here (breath and coherence until changed), absent sources send nothing.
///
/// Off until an output is chosen in the Song menu; then the engine times the live track's notes
/// (`EngineCore.setNoteOut(slot:)`) and a 2 ms pump here turns them into zone messages with
/// `MPEZone` and schedules them at their host time plus the output latency, like the MIDI clock.
/// Each arrangement note starts with centred bend. Its track's bend lane moves the zone master.
/// An original recorded MPE file can independently reserve one destination for audition, sending
/// the controller's actual member notes, bends, pressure and slide at their captured times.
///
/// A second source, off by default (Song menu, Connect, "MIDI 2.0 Out (UMP)"): a virtual
/// source "Echoelmusic MPE (MIDI 2.0)" that sends the same zone over the MIDI 2.0 protocol, values
/// scaled up and each note's bend as its per-note pitch bend (`MIDI2Translator`). The MIDI 1.0
/// output above is untouched by it. No MIDI-CI, no Property Exchange: the receiver must be set
/// to MIDI 2.0 by hand.
@MainActor
@Observable
final class MIDIMPEOutput {
    struct Destination: Identifiable, Hashable {
        let id: MIDIUniqueID
        let name: String
    }

    /// What the body may drive: the modulation sources that measure it.
    static let bodySources: [ModulationSource] = [.breath, .coherence, .hrv, .heartRate]

    private(set) var destinations: [Destination] = []
    private(set) var midi2Destinations: [Destination] = []

    nonisolated static func isMIDI2(_ endpoint: MIDIEndpointRef) -> Bool {
        var value: Int32 = 0
        return MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyProtocolID, &value) == noErr
            && value == Int32(MIDIProtocolID._2_0.rawValue)
    }
    private(set) var liveOutputs: [MPEHardwareEndpoint] = []
    private(set) var livePair: (input: MPEHardwareEndpoint, output: MPEHardwareEndpoint)?
    @ObservationIgnored private var liveThru: MPELiveThru?
    @ObservationIgnored private var unpluggedCleanup: [MIDIUniqueID: [MPEZone.Message]] = [:]
    private(set) var isAuditioningOriginal = false
    @ObservationIgnored private var auditionTask: Task<Void, Never>?
    @ObservationIgnored private var auditionID: MIDIUniqueID?
    @ObservationIgnored private var auditionFormat = MPEPerformance.Format.midi1
    @ObservationIgnored private var auditionEndpoint: MIDIEndpointRef = 0
    @ObservationIgnored private var auditionChannels: Set<UInt8> = []
    @ObservationIgnored private var auditionMIDI2Lanes: Set<UInt32> = []
    @ObservationIgnored private var lastAuditionTime: MIDITimeStamp = 0
    @ObservationIgnored private var endpointByID: [MIDIUniqueID: MIDIEndpointRef] = [:]
    /// Chosen outputs, by CoreMIDI unique id; kept on this device.
    private(set) var chosen: Set<MIDIUniqueID>
    /// The source pressure follows, nil for none; kept on this device.
    private(set) var pressureSource: ModulationSource?
    /// The source slide (CC 74) follows, nil for none; kept on this device.
    private(set) var slideSource: ModulationSource?
    private(set) var lastError: String?
    /// The MIDI 2.0 source is on; kept on this device.
    private(set) var midi2Enabled: Bool

    @ObservationIgnored private var client = MIDIClientRef()
    @ObservationIgnored private var midi2Source = MIDIEndpointRef()
    @ObservationIgnored private var port = MIDIPortRef()
    @ObservationIgnored private let pump = MPEPump()
    @ObservationIgnored private var core: EngineCore?
    @ObservationIgnored private var slot: Int?
    @ObservationIgnored private let log = Logger(subsystem: "com.echoelmusic.studio", category: "midi")

    private static let destinationsKey = "midi.mpeOut.destinations"
    private static let pressureKey = "midi.mpeOut.pressure"
    private static let slideKey = "midi.mpeOut.slide"
    private static let midi2Key = "midi.ump.out"

    init() {
        let defaults = UserDefaults.standard
        let stored = defaults.array(forKey: Self.destinationsKey) as? [Int] ?? []
        chosen = Set(stored.map { MIDIUniqueID(truncatingIfNeeded: $0) })
        pressureSource = Self.source(defaults.string(forKey: Self.pressureKey), default: .breath)
        slideSource = Self.source(defaults.string(forKey: Self.slideKey), default: .coherence)
        midi2Enabled = defaults.bool(forKey: Self.midi2Key)
        pump.setSources(pressure: pressureSource, slide: slideSource)
    }

    /// A stored name: "" is none, a name this build does not know falls back to the default.
    private static func source(_ stored: String?, default fallback: ModulationSource) -> ModulationSource? {
        guard let stored else { return fallback }
        if stored.isEmpty { return nil }
        return ModulationSource(rawValue: stored) ?? fallback
    }

    func start() {
        guard client == 0 else { return }
        let status = MIDIClientCreateWithBlock("Echoelmusic MPE" as CFString, &client) { @Sendable notification in
            let change = notification.pointee.messageID
            guard change == .msgSetupChanged || change == .msgPropertyChanged else { return }
            Task { @MainActor [weak self] in self?.refresh() }
        }
        guard status == noErr else { return fail("client", status) }
        let portStatus = MIDIOutputPortCreate(client, "Echoelmusic MPE Out" as CFString, &port)
        guard portStatus == noErr else { return fail("port", portStatus) }
        pump.start(port: port)
        if midi2Enabled { openMIDI2Source() }
        refresh()
    }

    /// Switches the MIDI 2.0 source on or off. Off, every note it started ends first and the
    /// source goes away; the MIDI 1.0 outputs are not touched either way.
    func setMIDI2(_ on: Bool) {
        guard on != midi2Enabled else { return }
        midi2Enabled = on
        UserDefaults.standard.set(on, forKey: Self.midi2Key)
        guard client != 0 else { return }
        if on {
            openMIDI2Source()
        } else if midi2Source != 0 {
            pump.closeMIDI2Source()
            midi2Source = MIDIEndpointRef()
        }
        applySlot()
    }

    private func openMIDI2Source() {
        guard midi2Source == 0 else { return }
        var source = MIDIEndpointRef()
        let status = MIDISourceCreateWithProtocol(client, "Echoelmusic MPE (MIDI 2.0)" as CFString, ._2_0, &source)
        guard status == noErr else { return fail("midi 2.0 source", status) }
        midi2Source = source
        pump.openMIDI2Source(source)
        log.info("mpe out: MIDI 2.0 source on")
    }

    /// The core whose notes are sent, its rate, how long after its render call a frame is heard,
    /// and the live body values.
    func attach(_ core: EngineCore, sampleRate: Double, latency: TimeInterval, modulation: ModulationInputs) {
        self.core = core
        pump.set(core: core, sampleRate: sampleRate, latency: latency, modulation: modulation)
        applySlot()
    }

    /// The audio graph may stop rendering before it can enqueue a release.
    func endStream() { pump.endStream() }

    /// The route changed: what follows is scheduled with the latency of the output that sounds now.
    func setLatency(_ latency: TimeInterval) { pump.setLatency(latency) }

    /// The slot of the track whose notes go out: the live track.
    func setSlot(_ slot: Int?) {
        guard slot != self.slot else { return }
        self.slot = slot
        applySlot()
    }

    func isChosen(_ destination: Destination) -> Bool { chosen.contains(destination.id) }

    /// Our virtual UMP source is an output for other apps, never our own controller input.
    func ownsVirtualSource(_ source: MIDIEndpointRef) -> Bool { source != 0 && source == midi2Source }

    func toggle(_ destination: Destination) {
        if livePair?.output.id == destination.id { stopLiveThru() }
        if chosen.contains(destination.id) { chosen.remove(destination.id) } else { chosen.insert(destination.id) }
        UserDefaults.standard.set(chosen.map { Int($0) }, forKey: Self.destinationsKey)
        refresh()
    }

    func setPressure(_ source: ModulationSource?) {
        pressureSource = source
        UserDefaults.standard.set(source?.rawValue ?? "", forKey: Self.pressureKey)
        pump.setSources(pressure: pressureSource, slide: slideSource)
    }

    func setSlide(_ source: ModulationSource?) {
        slideSource = source
        UserDefaults.standard.set(source?.rawValue ?? "", forKey: Self.slideKey)
        pump.setSources(pressure: pressureSource, slide: slideSource)
    }

    /// Whether body sharing is on (the Connections page's switch): pressure and slide follow a
    /// body source only then. Kept here so the menu can say why a chosen source is silent.
    private(set) var sharesBody = false

    func setConsent(_ consent: BioEgressPolicy.Consent) {
        sharesBody = consent.sharesBody
        pump.setConsent(consent)
    }

    /// A body source is chosen for pressure or slide and body sharing is off: nothing of it is sent.
    var bodyExpressionWaitsForSharing: Bool {
        guard !sharesBody else { return false }
        return [pressureSource, slideSource].compactMap { $0 }.contains { BioEgressPolicy.measuresBody($0) }
    }

    static func title(_ source: ModulationSource?) -> String {
        switch source {
        case .breath: "Breath"
        case .coherence: "Coherence"
        case .hrv: "HRV"
        case .heartRate: "Heart Rate"
        case .some: "Other"
        case nil: "Off"
        }
    }

    /// Lists every destination and hands the chosen ones that exist to the pump.
    private func refresh() {
        var found: [Destination] = []
        var hardware: [MPEHardwareEndpoint] = []
        var byID: [MIDIUniqueID: MIDIEndpointRef] = [:]
        var endpoints: [MIDIEndpointRef] = []
        for index in 0..<MIDIGetNumberOfDestinations() {
            let endpoint = MIDIGetDestination(index)
            guard endpoint != 0 else { continue }
            var id: MIDIUniqueID = 0
            guard MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &id) == noErr else { continue }
            var name: Unmanaged<CFString>?
            let title = MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &name) == noErr
                ? (name?.takeRetainedValue() as String?) ?? "MIDI Out" : "MIDI Out"
            found.append(Destination(id: id, name: title))
            if endpoint != MIDIInput.networkDestinationEndpoint,
               let output = MPEHardwareEndpoint(endpoint, id: id, name: title) { hardware.append(output) }
            byID[id] = endpoint
            if chosen.contains(id) { endpoints.append(endpoint) }
        }
        if let auditionID, byID[auditionID] != auditionEndpoint || (auditionFormat == .midi2 && !Self.isMIDI2(auditionEndpoint)) {
            stopOriginal()
        }
        endpointByID = byID
        destinations = found
        midi2Destinations = found.filter { byID[$0.id].map(Self.isMIDI2) == true }
        liveOutputs = hardware
        if let pair = livePair, !hardware.contains(pair.output) { stopLiveThru() }
        for output in hardware {
            if let messages = unpluggedCleanup.removeValue(forKey: output.id) {
                pump.sendOriginal(messages, to: output.endpoint, at: 0)
            }
        }
        pump.setEndpoints(endpoints)
        applySlot()
    }

    private struct PlaybackEvent: Sendable {
        let frame: Int64
        let first: UInt32
        let second: UInt32?
    }

    /// Audition on one explicitly selected port. Both formats share the clock and
    /// reservation; native words reach only a destination that reports MIDI 2.0.
    func auditionOriginal(_ file: URL, on destination: Destination, format: MPEPerformance.Format = .midi1) {
        stopLiveThru()
        stopOriginal()
        guard let endpoint = endpointByID[destination.id],
              format != .midi2 || Self.isMIDI2(endpoint) else { return }
        auditionID = destination.id
        auditionFormat = format
        auditionEndpoint = endpoint
        pump.reserveOriginal(endpoint, configureMPE: format == .midi1)
        isAuditioningOriginal = true
        auditionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (events, endFrame) = try await Task.detached(priority: .userInitiated) { () -> ([PlaybackEvent], Int64) in
                    let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                    guard values.isRegularFile == true, let size = values.fileSize, size <= MPEPerformance.maximumBytes else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    let data = try Data(contentsOf: file, options: .mappedIfSafe)
                    if format == .midi2 {
                        let sequence = try MIDI2Performance.read(data)
                        return (sequence.events.map { PlaybackEvent(frame: $0.frame, first: $0.first, second: $0.second) }, sequence.endFrame)
                    }
                    let events = try MPEPerformance.messages(in: data).map {
                        let word = UMP.midi1Word(UMP.Channel1($0.status, $0.first, $0.second))
                        return PlaybackEvent(frame: Int64($0.tick) * 25, first: word, second: nil)
                    }
                    return (events, events.last?.frame ?? 0)
                }.value
                try Task.checkCancellation()
                var timebase = mach_timebase_info_data_t()
                mach_timebase_info(&timebase)
                let hostRate = 1e9 * Double(max(1, timebase.denom)) / Double(max(1, timebase.numer))
                let ahead = UInt64(0.010 * hostRate)
                let origin = mach_absolute_time() + 2 * ahead
                var index = 0
                while index < events.count {
                    try Task.checkCancellation()
                    let frame = events[index].frame
                    let when = origin + UInt64(Double(frame) / 48_000 * hostRate)
                    let now = mach_absolute_time()
                    if when > now + ahead {
                        try await Task.sleep(for: .seconds(Double(when - now - ahead) / hostRate))
                        continue
                    }
                    var words: [UInt32] = []
                    while index < events.count, events[index].frame == frame, words.count < 64 {
                        let event = events[index]
                        words.append(event.first)
                        if let second = event.second {
                            words.append(second)
                            auditionMIDI2Lanes.insert(event.first & 0x0f0f_0000)
                        } else {
                            auditionChannels.insert(UInt8((event.first >> 16) & 15))
                        }
                        index += 1
                    }
                    try pump.sendOriginalWords(words, to: endpoint, at: when, format: format)
                    lastAuditionTime = when
                    await Task.yield()
                }
                let finish = origin + UInt64(Double(endFrame) / 48_000 * hostRate)
                let now = mach_absolute_time()
                if finish > now { try await Task.sleep(for: .seconds(Double(finish - now) / hostRate)) }
                try await Task.sleep(for: .milliseconds(12))
                // A validated native clip closes every key and pedal. Nothing follows its
                // End of Clip on the wire apart from restoring a separate arrangement route.
                auditionMIDI2Lanes.removeAll()
                stopOriginal()
            } catch {
                if !Task.isCancelled {
                    lastError = "Could not play the recorded MIDI file on this destination."
                    stopOriginal()
                }
            }
        }
    }

    func stopOriginal() {
        auditionTask?.cancel()
        auditionTask = nil
        if auditionEndpoint != 0, !auditionChannels.isEmpty {
            // End even the last note scheduled ahead of the Stop gesture.
            let when = max(mach_absolute_time(), lastAuditionTime) + 1
            let cleanup = auditionChannels.sorted().flatMap { channel in
                [MPEZone.Message(0xb0 | channel, 64, 0), MPEZone.Message(0xb0 | channel, 123, 0),
                 MPEZone.Message(0xe0 | channel, 0, 64), MPEZone.Message(0xd0 | channel, 0)]
            }
            pump.sendOriginal(cleanup, to: auditionEndpoint, at: when)
        }
        if auditionEndpoint != 0, !auditionMIDI2Lanes.isEmpty, Self.isMIDI2(auditionEndpoint) {
            let when = max(mach_absolute_time(), lastAuditionTime) + 1
            let controllers: [UInt32] = [64, 66, 69, 123, 121]
            var words: [UInt32] = []
            for lane in auditionMIDI2Lanes.sorted() {
                for controller in controllers {
                    words.append(0x40b0_0000 | lane | (controller << 8))
                    words.append(0)
                }
            }
            try? pump.sendOriginalWords(words, to: auditionEndpoint, at: when, format: .midi2)
        }
        auditionMIDI2Lanes.removeAll()
        if auditionEndpoint != 0 {
            pump.releaseOriginal(auditionEndpoint, after: max(mach_absolute_time(), lastAuditionTime) + 2)
        }
        auditionChannels.removeAll()
        auditionID = nil
        auditionEndpoint = 0
        lastAuditionTime = 0
        isAuditioningOriginal = false
    }

    /// A dedicated port is never shared with arrangement-generated notes or the file audition.
    /// Different owning devices also exclude a direct turn-around into the originating device.
    func canMonitor(_ input: MPEHardwareEndpoint, on output: MPEHardwareEndpoint) -> Bool {
        port != 0 && input.device != output.device && !chosen.contains(output.id) && !isAuditioningOriginal
            && liveOutputs.contains(output) && pump.originalCleanupFinished(on: output.endpoint)
    }

    func monitor(_ input: MPEHardwareEndpoint, source: UInt64, on output: MPEHardwareEndpoint, thru: MPELiveThru) {
        guard canMonitor(input, on: output) else { return }
        stopLiveThru()
        let endpoint = output.endpoint, sender = pump
        thru.arm(source: source) { messages in sender.sendOriginal(messages, to: endpoint, at: 0) }
        liveThru = thru
        livePair = (input, output)
    }

    func stopLiveThru() {
        guard let liveThru, let pair = livePair else { return }
        // Source and destination removal notices can arrive in either order. Test the live
        // CoreMIDI port before cleanup; a reconnected receiver stays disarmed.
        let present = (0..<MIDIGetNumberOfDestinations()).contains { index in
            let endpoint = MIDIGetDestination(index)
            var id: MIDIUniqueID = 0
            return endpoint == pair.output.endpoint && MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &id) == noErr
                && id == pair.output.id
        }
        let cleanup = liveThru.disarm(deliver: present)
        if !present && !cleanup.isEmpty { unpluggedCleanup[pair.output.id] = cleanup }
        self.liveThru = nil
        livePair = nil
    }

    /// The engine times the slot's notes only while an output can hear them.
    private func applySlot() {
        core?.setNoteOut(slot: pump.hasNoOutput ? nil : slot)
    }

    private func fail(_ step: String, _ status: OSStatus) {
        log.error("mpe out: \(step, privacy: .public) failed \(status, privacy: .public)")
        lastError = "MPE out is not available (\(status))."
    }
}

/// The background half: drains the core's note ring every 2 ms, spreads it over the zone with
/// `MPEZone`, follows the body's pressure and slide, and schedules each message with a CoreMIDI
/// timestamp. Never touches the main actor.
final class MPEPump: Sendable {
    private struct State: @unchecked Sendable {
        var core: EngineCore?
        var modulation: ModulationInputs?
        var sampleRate: Double = 48_000
        var latency: TimeInterval = 0
        var endpoints: [MIDIEndpointRef] = []
        var port = MIDIPortRef()
        var zone = MPEZone()
        var schedule = MPEOutputSchedule()
        var pressure: ModulationSource?
        var slide: ModulationSource?
        /// What the musician switched on in Connections; off until told otherwise.
        var consent = BioEgressPolicy.Consent.off
        /// The MIDI 2.0 source and its translator, both only while it is on.
        var midi2Source = MIDIEndpointRef()
        var midi2: MIDI2Translator?

        var hasOutput: Bool { !endpoints.isEmpty || midi2Source != 0 }
    }

    /// Messages for some endpoints, at one host time (0: now), and the same messages as MIDI 2.0
    /// words for the MIDI 2.0 source (nil: not for it).
    private struct Batch {
        var endpoints: [MIDIEndpointRef]
        var time: MIDITimeStamp
        var messages: [MPEZone.Message]
        var midi2Source = MIDIEndpointRef()
        var midi2Words: [UInt32]?
    }

    private let state = Mutex(State())
    private struct OriginalRoute: Sendable {
        var playing: MIDIEndpointRef = 0
        var previous: MIDIEndpointRef = 0
        var resumesAt: MIDITimeStamp = 0
    }
    private let originalRoute = Mutex(OriginalRoute())

    private let queue = DispatchQueue(label: "com.echoelmusic.studio.mpe", qos: .userInteractive)
    /// Runs only while an output is chosen. Set from the main actor only (`start`, `setEndpoints`).
    nonisolated(unsafe) private var timer: DispatchSourceTimer?
    private let timebase: (numer: UInt32, denom: UInt32) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (Swift.max(info.numer, 1), Swift.max(info.denom, 1))
    }()

    /// Neither a chosen output nor the MIDI 2.0 source.
    var hasNoOutput: Bool { state.withLock { !$0.hasOutput } }

    func start(port: MIDIPortRef) {
        state.withLock { $0.port = port }
        runWhileChosen()
    }

    func set(core: EngineCore, sampleRate: Double, latency: TimeInterval, modulation: ModulationInputs) {
        queue.sync {
            let replaced = state.withLock { current in current.core.map { $0 !== core } ?? false }
            if replaced { releaseOnQueue() }
            state.withLock {
                $0.core = core
                $0.modulation = modulation
                $0.sampleRate = sampleRate > 0 ? sampleRate : 48_000
                $0.latency = Swift.max(0, latency.isFinite ? latency : 0)
            }
        }
    }

    /// Called off the audio thread, even if an interruption has already stopped rendering.
    func endStream() { queue.sync { releaseOnQueue() } }

    private func releaseOnQueue() {
        let (batch, port) = state.withLock { (current: inout State) -> (Batch?, MIDIPortRef) in
            if let core = current.core {
                // A stopped graph's unsent note-ons must not play after this cleanup.
                for _ in 0..<core.noteOut.capacity { if core.noteOut.pop() == nil { break } }
                _ = core.takeNoteOutDropped()
            }
            guard current.hasOutput else { return (nil, current.port) }
            let offs = Self.release(&current.zone)
            let words = MPEOutputWords.midi2(offs, translator: &current.midi2)
            return (Batch(endpoints: current.endpoints, time: 0, messages: offs,
                          midi2Source: current.midi2Source, midi2Words: words), current.port)
        }
        if let batch { send(batch, port: port) }
    }

    // Sustain travels on the master. A member's note-off alone cannot lift a held pedal.
    private static func release(_ zone: inout MPEZone) -> [MPEZone.Message] {
        [MPEZone.Message(0xB0 | MPEZone.masterChannel, 64, 0)] + zone.allNotesOff()
    }

    /// Only the output latency: a route change moved it, nothing else about the output changed.
    func setLatency(_ latency: TimeInterval) {
        state.withLock { $0.latency = Swift.max(0, latency.isFinite ? latency : 0) }
    }

    func setSources(pressure: ModulationSource?, slide: ModulationSource?) {
        updateExpression {
            $0.pressure = pressure
            $0.slide = slide
        }
    }

    /// An opted-out reading must not be replayed as the next note's initial
    /// expression. Serialize the reset with sends, even if rendering has stopped.
    func setConsent(_ consent: BioEgressPolicy.Consent) {
        updateExpression { $0.consent = consent }
    }

    private func updateExpression(_ edit: (inout State) -> Void) {
        queue.sync {
            let (batch, port) = state.withLock { (current: inout State) -> (Batch?, MIDIPortRef) in
                edit(&current)
                let expression = Self.expressionBatch(&current)
                return (expression, current.port)
            }
            if let batch { send(batch, port: port) }
        }
    }

    /// Return an absent, unshared or private input to its MPE default. The zone
    /// remembers both levels even without voices and emits only changed controls.
    private static func expressionBatch(_ current: inout State) -> Batch? {
        func reading(_ source: ModulationSource?) -> Double? {
            guard let source, BioEgressPolicy.allowsLeaving(of: source, consent: current.consent) else { return nil }
            return current.modulation?.shareableValue(source)
        }
        let pressure = reading(current.pressure) ?? 0
        let slide = reading(current.slide) ?? 0.5
        var messages = current.zone.setPressure(pressure)
        messages += current.zone.setSlide(slide)
        guard current.hasOutput, !messages.isEmpty else { return nil }
        let words = MPEOutputWords.midi2(messages, translator: &current.midi2)
        return Batch(endpoints: current.endpoints, time: 0, messages: messages,
                     midi2Source: current.midi2Source, midi2Words: words)
    }

    /// A newly chosen output hears the zone announced first; one let go hears every note end.
    func setEndpoints(_ endpoints: [MIDIEndpointRef]) {
        queue.sync {
            let batches = state.withLock { (current: inout State) -> [Batch] in
                let added = endpoints.filter { !current.endpoints.contains($0) }
                let removed = current.endpoints.filter { !endpoints.contains($0) }
                var out: [Batch] = []
                if !removed.isEmpty {
                    var copy = current.zone
                    out.append(Batch(endpoints: removed, time: 0, messages: Self.release(&copy)))
                }
                if !added.isEmpty {
                    out.append(Batch(endpoints: added, time: 0, messages: current.zone.configuration()))
                }
                if endpoints.isEmpty, current.midi2Source == 0 { _ = current.zone.allNotesOff() }
                current.endpoints = endpoints
                return out
            }
            let port = state.withLock { $0.port }
            for batch in batches { send(batch, port: port) }
        }
        runWhileChosen()
    }

    /// The MIDI 2.0 source opens: it hears the zone announced (as MIDI 2.0 RPNs) first.
    func openMIDI2Source(_ source: MIDIEndpointRef) {
        queue.sync {
            let batch = state.withLock { (current: inout State) -> Batch in
                current.midi2Source = source
                var translator: MIDI2Translator? = MIDI2Translator()
                let words = MPEOutputWords.midi2(current.zone.configuration(), translator: &translator)
                current.midi2 = translator
                return Batch(endpoints: [], time: 0, messages: [], midi2Source: source, midi2Words: words)
            }
            send(batch, port: 0)
        }
        runWhileChosen()
    }

    /// The MIDI 2.0 source closes: every note it sounds ends on it, then it is disposed on the
    /// pump's queue, after any drain that still holds it.
    func closeMIDI2Source() {
        queue.sync {
            let (batch, source) = state.withLock { (current: inout State) -> (Batch, MIDIEndpointRef) in
                let source = current.midi2Source
                var copy = current.zone
                let offs = Self.release(&copy)
                let words = MPEOutputWords.midi2(offs, translator: &current.midi2)
                if current.endpoints.isEmpty { _ = current.zone.allNotesOff() }
                current.midi2Source = MIDIEndpointRef()
                current.midi2 = nil
                return (Batch(endpoints: [], time: 0, messages: [], midi2Source: source, midi2Words: words), source)
            }
            send(batch, port: 0)
            if source != 0 { queue.async { MIDIEndpointDispose(source) } }
        }
        runWhileChosen()
    }

    private func runWhileChosen() {
        let (chosen, hasPort) = state.withLock { ($0.hasOutput, $0.port != 0) }
        if chosen, hasPort, timer == nil {
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(deadline: .now(), repeating: .milliseconds(2), leeway: .microseconds(500))
            source.setEventHandler { @Sendable [weak self] in self?.drain() }
            source.resume()
            timer = source
        } else if !chosen, let running = timer {
            running.cancel()
            timer = nil
            // What the ring still holds has nobody to hear it.
            queue.async { [weak self] in self?.drain() }
        }
    }

    private func drain() {
        let (batches, port) = state.withLock { (current: inout State) -> ([Batch], MIDIPortRef) in
            guard let core = current.core else { return ([], current.port) }
            var out: [Batch] = []
            var latest: MIDITimeStamp = 0
            // Resolve expression before note-on. A source may have become private
            // since the previous drain, including a change to an Apple Health reading.
            if current.hasOutput, let expression = Self.expressionBatch(&current) { out.append(expression) }
            for _ in 0..<core.noteOut.capacity {
                guard let message = core.noteOut.pop() else { break }
                guard current.hasOutput else { continue }
                let time = timestamp(message, sampleRate: current.sampleRate, latency: current.latency)
                latest = Swift.max(latest, time)
                let messages = Self.translate(message, zone: &current.zone)
                guard !messages.isEmpty else { continue }
                let words = MPEOutputWords.midi2(messages, translator: &current.midi2)
                out.append(Batch(endpoints: current.endpoints, time: time, messages: messages,
                                 midi2Source: current.midi2Source, midi2Words: words))
            }
            // A message the ring had no room for may have been a key's release: every note the zone
            // holds ends, after what was just sent, rather than one hanging on the device.
            if core.takeNoteOutDropped(), current.hasOutput {
                let offs = Self.release(&current.zone)
                if !offs.isEmpty {
                    let words = MPEOutputWords.midi2(offs, translator: &current.midi2)
                    out.append(Batch(endpoints: current.endpoints, time: latest, messages: offs,
                                     midi2Source: current.midi2Source, midi2Words: words))
                }
            }
            return (out, current.port)
        }
        for batch in batches { send(batch, port: port) }
    }

    /// One channel message of the live track, as the zone plays it.
    private static func translate(_ message: TimedMIDIMessage, zone: inout MPEZone) -> [MPEZone.Message] {
        switch message.status & 0xF0 {
        case 0x90 where message.data2 > 0: return zone.noteOn(pitch: message.data1, velocity: message.data2)
        case 0x80, 0x90: return zone.noteOff(pitch: message.data1)
        case 0xE0: return zone.masterBend(Int(message.data1) | Int(message.data2) << 7)
        case 0xB0 where message.data1 == 123 || message.data1 == 120: return release(&zone)
        // The wheel, the pedal and every other controller reach the whole zone on its master.
        case 0xB0: return [MPEZone.Message(0xB0 | MPEZone.masterChannel, message.data1, message.data2)]
        default: return []
        }
    }

    func reserveOriginal(_ endpoint: MIDIEndpointRef, configureMPE: Bool) {
        // Drain already-decided regular packets before reserving this endpoint. Other outputs,
        // including the UMP source, keep receiving the arrangement and live controls.
        queue.sync {
            originalRoute.withLock { $0.playing = endpoint }
            let initial = state.withLock { current -> [MPEZone.Message] in
                var zone = current.zone
                let cleanup = current.endpoints.contains(endpoint) ? zone.allNotesOff() : []
                return configureMPE ? cleanup + zone.configuration() : cleanup
            }
            if !initial.isEmpty { sendOriginal(initial, to: endpoint, at: 0) }
        }
    }

    func releaseOriginal(_ endpoint: MIDIEndpointRef, after time: MIDITimeStamp) {
        queue.sync {
            let configuration = state.withLock { current in
                current.endpoints.contains(endpoint) ? current.zone.configuration() : []
            }
            if !configuration.isEmpty { sendOriginal(configuration, to: endpoint, at: time) }
            originalRoute.withLock {
                $0.playing = 0
                $0.previous = endpoint
                $0.resumesAt = time + 1
            }
        }
    }

    func sendOriginal(_ messages: [MPEZone.Message], to endpoint: MIDIEndpointRef, at time: MIDITimeStamp) {
        let port = state.withLock { $0.port }
        sendMIDI1(MPEOutputWords.midi1(messages), endpoints: [endpoint], port: port, time: time)
    }

    /// CoreMIDI translates protocols when asked. A native original instead requires
    /// the destination to still advertise protocol 2 when the packet is submitted.
    func sendOriginalWords(_ words: [UInt32], to endpoint: MIDIEndpointRef, at time: MIDITimeStamp,
                           format: MPEPerformance.Format) throws {
        let port = state.withLock { $0.port }
        if format == .midi1 {
            sendMIDI1(words, endpoints: [endpoint], port: port, time: time)
            return
        }
        guard port != 0, MIDIMPEOutput.isMIDI2(endpoint) else { throw CocoaError(.featureUnsupported) }
        var sent: OSStatus = noErr
        sendMIDI2Words(words, time: time) { list in
            if sent == noErr { sent = MIDISendEventList(port, endpoint, list) }
        }
        guard sent == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(sent)) }
    }

    func originalCleanupFinished(on endpoint: MIDIEndpointRef) -> Bool {
        originalRoute.withLock { $0.previous != endpoint || mach_absolute_time() >= $0.resumesAt }
    }

    /// Universal MIDI Packets, message type 2 (MIDI 1.0 channel voice), in order, 32 words to a
    /// list. The raw file owns only its chosen endpoint during an audition.
    private func send(_ proposed: Batch, port: MIDIPortRef) {
        // Queue serialization covers both deciding the time and submitting the whole batch.
        var batch = proposed
        batch.time = state.withLock { $0.schedule.time(for: proposed.time, now: mach_absolute_time()) }
        if let words = batch.midi2Words, batch.midi2Source != 0, !words.isEmpty {
            sendMIDI2Words(words, time: batch.time) { _ = MIDIReceivedEventList(batch.midi2Source, $0) }
        }
        guard !batch.endpoints.isEmpty else { return }
        let route = originalRoute.withLock { $0 }
        let words = MPEOutputWords.midi1(batch.messages)
        if route.playing == 0, route.resumesAt <= mach_absolute_time() {
            sendMIDI1(words, endpoints: batch.endpoints, port: port, time: batch.time)
            return
        }
        let active = batch.endpoints.filter { $0 != route.playing }
        if route.previous != 0, route.resumesAt > mach_absolute_time(), batch.time < route.resumesAt,
           active.contains(route.previous) {
            // A just-stopped audition queued up to 10 ms ahead. New regular notes follow
            // its final cleanup on this endpoint, even when Play immediately follows Stop.
            sendMIDI1(words, endpoints: [route.previous], port: port, time: route.resumesAt)
            sendMIDI1(words, endpoints: active.filter { $0 != route.previous }, port: port, time: batch.time)
        } else {
            sendMIDI1(words, endpoints: active, port: port, time: batch.time)
        }
    }

    private func sendMIDI1(_ words: [UInt32], endpoints: [MIDIEndpointRef], port: MIDIPortRef, time: MIDITimeStamp) {
        guard port != 0, !endpoints.isEmpty else { return }
        var start = 0
        while start < words.count {
            var chunk = Array(words[start..<Swift.min(start + 32, words.count)])
            var list = MIDIEventList()
            withUnsafeMutablePointer(to: &list) { pointer in
                let packet = MIDIEventListInit(pointer, ._1_0)
                _ = MIDIEventListAdd(pointer, MemoryLayout<MIDIEventList>.size, packet, time, chunk.count, &chunk)
                for endpoint in endpoints { MIDISendEventList(port, endpoint, pointer) }
            }
            start += chunk.count
        }
    }

    /// Message type 4 (MIDI 2.0 channel voice, two words each), 32 words to a list, received
    /// from the virtual source by whoever listens to it.
    private func sendMIDI2Words(_ words: [UInt32], time: MIDITimeStamp, deliver: (UnsafePointer<MIDIEventList>) -> Void) {
        var start = 0
        while start + 1 < words.count {
            var chunk = Array(words[start..<Swift.min(start + 32, words.count)])
            var list = MIDIEventList()
            withUnsafeMutablePointer(to: &list) { pointer in
                let packet = MIDIEventListInit(pointer, ._2_0)
                _ = MIDIEventListAdd(pointer, MemoryLayout<MIDIEventList>.size, packet, time, chunk.count, &chunk)
                deliver(UnsafePointer(pointer))
            }
            start += chunk.count
        }
    }

    /// When the frame is heard, in host ticks; 0 (now) for a message without a host time.
    private func timestamp(_ message: TimedMIDIMessage, sampleRate: Double, latency: TimeInterval) -> MIDITimeStamp {
        guard message.hostTime > 0 else { return 0 }
        let nanos = (Double(message.frame) / sampleRate + latency) * 1e9
        let ticks = nanos * Double(timebase.denom) / Double(timebase.numer)
        return MPEOutputSchedule.adding(ticks: ticks, to: message.hostTime)
    }
}
