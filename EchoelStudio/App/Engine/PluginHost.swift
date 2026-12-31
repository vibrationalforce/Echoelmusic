import AVFoundation
import CoreAudioKit
import UIKit
import EchoelCore
import EchoelDSP
import EchoelEngine
import EchoelHost
import EchoelKernels
import Observation
import os

/// The installed Audio Units, and the loaded unit of every track instrument and insert that
/// names one. Loading is asynchronous; a unit still loading, or that cannot load on this device,
/// stays silent and the page that shows it says why. A unit reaches the engine only once its
/// render resources are allocated at the engine's sample rate.
///
/// Lifetime: a unit that is replaced or no longer wanted is dropped here, and the engine drops
/// it with the next snapshot. The last reference goes when the main thread frees the snapshot
/// the render thread has moved past — never while a render call can still reach it.
@MainActor
@Observable
final class PluginHost {
    /// 'Echo' — this app's own components are never hosted inside it.
    nonisolated static let ownManufacturer: UInt32 = 0x4563_686F

    /// What a loaded unit plays: a track's instrument, or one insert on a track's chain.
    enum Slot: Hashable, Sendable {
        case instrument(TrackID)
        case insert(InsertID)
    }

    private(set) var instruments: [PluginComponent] = []
    private(set) var effects: [PluginComponent] = []
    /// Why a unit does not play; absent while it plays or loads.
    private(set) var problems: [Slot: String] = [:]
    private(set) var loading: Set<Slot> = []
    /// A unit that stopped and was loaded again plays its last saved settings, which may not be
    /// the ones just heard: said in the status line until the next Play (review 2026-10-20) —
    /// once the reload has happened, and the reason when it does not, each sentence naming its
    /// units (`PluginReloadNotice`, review 2026-10-21).
    private(set) var notice: String?
    @ObservationIgnored private var reloads = PluginReloadNotice<Slot, PluginComponent>()

    func clearNotice() {
        reloads.clear()
        notice = nil
    }
    /// A safe start (two launch deaths in a row, `LaunchRecord.startsSafe`): plugins of other
    /// makers are not loaded until the musician says so (`loadHeldPlugins`); Echoel's own effects
    /// load as always. A held slot stays silent and its page says why, and its saved settings stay
    /// in the song, since a capture of a slot with no unit changes nothing.
    private(set) var holdsPlugins = false

    func holdPlugins() {
        holdsPlugins = true
    }

    /// The musician chose to load the held plugins: the next sync loads them.
    func loadHeldPlugins() {
        guard holdsPlugins else { return }
        holdsPlugins = false
        problems = problems.filter { failed[$0.key] != nil }
        onUnitsChanged?()
    }

    /// Changes whenever the loaded units do; observe this, not the units.
    private(set) var revision = 0
    /// Moves when a preset is chosen or saved on a loaded unit, so its page reads the menu again.
    private(set) var presetRevision = 0

    @ObservationIgnored private(set) var units: [TrackID: HostedUnit] = [:]
    /// Each track's loaded, active inserts in chain order, for the engine.
    @ObservationIgnored private(set) var chains: [TrackID: [HostedEffect]] = [:]
    /// The master's loaded, active inserts in chain order.
    @ObservationIgnored private(set) var masterChain: [HostedEffect] = []
    /// Called when a unit finished loading, so the engine republishes with it. `sync` does not
    /// call it: its caller publishes anyway.
    @ObservationIgnored var onUnitsChanged: (() -> Void)?
    /// Called on the main thread when a control in a plugin's own interface moves one of its
    /// parameters: which, to where along its travel (0…1), and whether it was touched, moved or let go.
    @ObservationIgnored var onParameterMoved: ((ParameterAddress, Double, ParameterPhase) -> Void)?
    /// Whose chain each insert sits on — a track's or the master's — as of the last `sync`.
    @ObservationIgnored private var insertOwners: [InsertID: ParameterAddress.Owner] = [:]
    @ObservationIgnored private var loaded: [Slot: Loaded] = [:]
    /// An effect whose settings an undo or a redo changed plays on here until the one with the new
    /// settings is loaded, and the engine then crosses from the one to the other
    /// (`PathSwitch`). Dropped at once, the track played without it for as long as the load took:
    /// behind a limiter, a burst. Main thread, like `loaded`; gone with the load it waits for.
    @ObservationIgnored private var outgoing: [Slot: HostedEffect] = [:]
    /// The engine's rate at the last `sync`: the rate the live units play at. Nil before the first.
    @ObservationIgnored private(set) var liveSampleRate: Double?
    /// Whether `offlineUnits` made units since the last `restoreLiveUnits`.
    @ObservationIgnored private(set) var madeOfflineUnits = false
    @ObservationIgnored private var requests: [Slot: Request] = [:]
    @ObservationIgnored private var failed: [Slot: PluginLoadFailure<PluginComponent>] = [:]
    /// The failures the restart limit made: a unit that kept stopping is not tried again by a
    /// change in what is installed.
    @ObservationIgnored private var refused: Set<Slot> = []
    /// The saved state each loaded unit was last brought in line with — applied on load or after
    /// an undo, or captured from the unit. A song whose state differs gets it applied.
    @ObservationIgnored private var syncedState: [Slot: Data] = [:]
    /// Settings read by the last capture and not yet taken by the song. They become `syncedState`
    /// only when the store accepts them (`store(into:)`): marked at once, a refused capture left
    /// the host believing the song held settings it did not, and the next sync reloaded the unit
    /// with the song's older ones (Codex handover S1).
    @ObservationIgnored private var capturedState: [Slot: Data] = [:]
    /// Results of the most recent capture pass, including failures that produce no command.
    /// These describe capture only, not acceptance by the store or a successful file save.
    @ObservationIgnored private(set) var captureResults: [Slot: PluginStateCapture] = [:]
    /// Why a loaded unit's settings did not reach the song at its last capture, by slot, for its
    /// page (`PluginSaveProblem`); absent once a capture reads them again. Written only when the
    /// sentence changes, so a capture on every save moves nothing a view observes.
    private(set) var saveProblems: [Slot: String] = [:]
    /// The units a hand moved since the song last took their settings in: a knob in the unit's own
    /// interface, a value field or a mapped controller. The song does not know of it yet, so Undo
    /// asks here first. Changed only by the first move and by a capture, never at a frame rate.
    private(set) var handMoved: Set<Slot> = []
    /// Whether a hand moved a unit whose settings can be read, as far as the last capture knows.
    var hasOpenMove: Bool { handMoved.contains { captureResults[$0]?.wasRead != false } }
    /// A unit reports parameters by itself while it takes in the settings it was loaded with. No
    /// hand moved those: Undo would take back a step nobody made.
    private static let settlingTime: Duration = .milliseconds(500)
    @ObservationIgnored private var requestCount = 0
    /// The catalog scan in flight: a newer one replaces it, so an older scan that ends later never
    /// writes over a newer list (the registrations can change several times in a row).
    @ObservationIgnored private var catalogScan: Task<Void, Never>?
    @ObservationIgnored private var registrationObserver: NSObjectProtocol?
    @ObservationIgnored private var invalidationObserver: NSObjectProtocol?
    @ObservationIgnored private var resetObserver: NSObjectProtocol?
    /// When each slot's unit stopped by itself. More than `restartLimit` stops within
    /// `restartWindow` and it is not reloaded; one crash an hour is reloaded every time.
    @ObservationIgnored private var restarts: [Slot: [ContinuousClock.Instant]] = [:]
    private static let restartLimit = 3
    private static let restartWindow: Duration = .seconds(600)
    @ObservationIgnored private let log = Logger(subsystem: "com.echoelmusic.studio", category: "plugins")

    private struct Loaded {
        let component: PluginComponent
        let sampleRate: Double
        let unit: AUAudioUnit
        let instrument: HostedUnit?
        let effect: HostedEffect?
        /// Our observer on the unit's parameters; also the originator of values we set, so the
        /// unit does not report them back.
        var observer: AUParameterObserverToken?
        /// Tells the host when the unit replaced its tree (`treeChanged`), and the tree it had.
        var watch: ParameterTreeWatch?
        var tree: AUParameterTree?
        /// Each observer has its own identity, even after a range change on the same unit.
        var observation: UUID
        /// The request that loaded it: unique, so a unit loaded again in the same slot (a new
        /// rate, settings an undo took back) is told apart from the one before.
        let number: Int
        let loadedAt = ContinuousClock.now
    }

    enum ParameterPhase: Sendable { case touch, value, release }

    private struct Request {
        let component: PluginComponent
        var state: Data?
        let sampleRate: Double
        let number: Int
    }

    /// What the song wants loaded in one slot.
    private struct Wanted {
        let component: PluginComponent
        let state: Data?
    }

    /// Carries a loaded unit across the completion handler's thread hop; it is touched only on
    /// the main actor after the hop.
    private final class UnitBox: @unchecked Sendable {
        let unit: AUAudioUnit?
        let failure: String?
        /// No answer came within the deadline.
        let timedOut: Bool
        init(_ unit: AUAudioUnit?, failure: String? = nil, timedOut: Bool = false) {
            self.unit = unit
            self.failure = failure
            self.timedOut = timedOut
        }
    }

    init() {
        refreshCatalog()
        registrationObserver = NotificationCenter.default.addObserver(
            forName: AVAudioUnitComponentManager.registrationsChangedNotification, object: nil, queue: .main
        ) { @Sendable [weak self] _ in
            Task { @MainActor in
                self?.refreshCatalog()
                self?.retryFailedLoads()
            }
        }
        // A plugin's extension that crashes, or the media services resetting, leaves its unit
        // dead: the lane went silent until the song was reopened (ultra-audit R5). The dead unit
        // is forgotten and the next sync loads it again with the song's saved settings.
        invalidationObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name(kAudioComponentInstanceInvalidationNotification as String), object: nil,
            queue: .main
        ) { @Sendable [weak self] note in
            let dead = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { self?.unitStopped(dead) }
        }
        resetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
        ) { @Sendable [weak self] _ in
            MainActor.assumeIsolated { self?.mediaServicesReset() }
        }
    }

    /// The media services reset: every unit is dead, also one still being made. A load under way
    /// is withdrawn, so its answer (a dead unit, or a failure never tried again) is ignored and
    /// the next sync loads it anew. A second reset finds nothing loaded and still withdraws what
    /// the first started. Failures stay: one from before the reset is the plugin's, and a unit the
    /// restart limit refused must not come back by a reset.
    private func mediaServicesReset() {
        let withdrawn = !requests.isEmpty
        log.info("plugin: media services reset, \(self.loaded.count, privacy: .public) loaded, \(self.requests.count, privacy: .public) loading")
        requests = [:]
        loading = []
        outgoing = [:]
        guard loaded.isEmpty else {
            unitStopped(nil)
            return
        }
        guard withdrawn else { return }
        revision += 1
        onUnitsChanged?()
    }

    /// Forgets the loaded unit `dead` names, or every loaded unit when it is nil, and has the
    /// engine republish so `sync` loads them again.
    private func unitStopped(_ dead: ObjectIdentifier?) {
        let gone = loaded.filter { dead == nil || ObjectIdentifier($0.value.unit) == dead }
        guard !gone.isEmpty else { return }
        for (slot, entry) in gone {
            log.error("plugin: \(entry.component.name, privacy: .public) stopped, reloading")
            if let observer = entry.observer { entry.tree?.removeParameterObserver(observer) }
            loaded[slot] = nil
            syncedState[slot] = nil
            // A media reset is the system's doing; only a unit that stops by itself counts.
            guard dead != nil else { continue }
            let now = ContinuousClock.now
            let recent = restarts[slot, default: []].filter { $0.duration(to: now) < Self.restartWindow } + [now]
            restarts[slot] = recent
            let count = recent.count
            if count > Self.restartLimit {
                let reason = "\(entry.component.name) stopped working and was not loaded again. Tap Reload Plugin to try again, or use another plugin."
                fail(slot, entry.component, reason: reason, detail: "stopped \(count) times")
                refused.insert(slot)
                reloads.refused(slot, name: entry.component.name, reason: reason)
            } else {
                reloads.stopped(slot, name: entry.component.name, component: entry.component, cause: .crash)
            }
        }
        if dead == nil {
            for (slot, entry) in gone {
                reloads.stopped(slot, name: entry.component.name, component: entry.component, cause: .reset)
            }
        }
        notice = reloads.text
        revision += 1
        onUnitsChanged?()
    }

    /// What is installed changed — a plugin was installed, updated or came back: every slot that
    /// failed to load is tried again. A failure was kept until the song changed plugins, so a
    /// plugin installed for a song received by AirDrop stayed silent until a relaunch (audit
    /// 2026-10-23). The restart limit's refusals stay.
    private func retryFailedLoads() {
        let retried = failed.filter { !refused.contains($0.key) }
        guard !retried.isEmpty else { return }
        failed = failed.filter { refused.contains($0.key) }
        problems = problems.filter { failed[$0.key] != nil }
        revision += 1
        onUnitsChanged?()
    }

    /// Re-reads the installed units, off the main thread: the system may scan for them. An effect
    /// is an `aufx` or an `aumf` (a music effect: it processes sound and may also take MIDI) — the
    /// song takes both as an insert (`PluginComponent.role`), so both are offered. Only `aufx` was
    /// asked for, and an installed music effect could not be chosen at all.
    func refreshCatalog() {
        catalogScan?.cancel()
        catalogScan = Task {
            let found = await Task.detached(priority: .utility) {
                let processors = Self.installed(kAudioUnitType_Effect) + Self.installed(kAudioUnitType_MusicEffect)
                return (Self.installed(kAudioUnitType_MusicDevice),
                        processors.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
            }.value
            guard !Task.isCancelled else { return }
            instruments = found.0
            effects = found.1
        }
    }

    /// Every installed component of `type`, read twice: through the component manager and by a
    /// direct scan of the registered components. Some devices answer the manager with Apple's
    /// units alone while the scan finds every other maker's (`PluginCatalogFilter.catalogue`).
    nonisolated private static func installed(_ type: OSType) -> [PluginComponent] {
        PluginCatalogFilter.catalogue(managed: managed(type), scanned: scanned(type))
    }

    nonisolated private static func managed(_ type: OSType) -> [PluginComponent] {
        let query = AudioComponentDescription(componentType: type, componentSubType: 0, componentManufacturer: 0,
                                              componentFlags: 0, componentFlagsMask: 0)
        return AVAudioUnitComponentManager.shared().components(matching: query).map { component in
            let description = component.audioComponentDescription
            return PluginComponent(type: description.componentType, subtype: description.componentSubType,
                                   manufacturer: description.componentManufacturer, name: component.name,
                                   manufacturerName: component.manufacturerName)
        }
    }

    nonisolated private static func scanned(_ type: OSType) -> [PluginComponent] {
        var query = AudioComponentDescription(componentType: type, componentSubType: 0, componentManufacturer: 0,
                                              componentFlags: 0, componentFlagsMask: 0)
        var found: [PluginComponent] = []
        var next = AudioComponentFindNext(nil, &query)
        while let component = next {
            var description = AudioComponentDescription()
            if AudioComponentGetDescription(component, &description) == noErr {
                var copied: Unmanaged<CFString>?
                let fullName = AudioComponentCopyName(component, &copied) == noErr
                    ? (copied?.takeRetainedValue() as String?) ?? "" : ""
                let parts = PluginCatalogFilter.split(fullName: fullName)
                found.append(PluginComponent(type: description.componentType, subtype: description.componentSubType,
                                             manufacturer: description.componentManufacturer, name: parts.name,
                                             manufacturerName: parts.maker))
            }
            next = AudioComponentFindNext(component, &query)
        }
        return found
    }

    /// Brings the loaded units in line with the song at the engine's sample rate: loads what is
    /// wanted, drops what is not, reloads a unit whose plugin or rate changed, and rebuilds the
    /// chains the engine plays.
    func sync(_ project: Project, sampleRate: Double) {
        guard sampleRate > 0, sampleRate.isFinite else { return }
        liveSampleRate = sampleRate
        var wanted: [Slot: Wanted] = [:]
        for track in project.tracks {
            if track.kind == .instrument, track.instrument.device == .plugin, let plugin = track.instrument.plugin {
                wanted[.instrument(track.id)] = Wanted(component: plugin, state: track.instrument.pluginState)
            }
            for insert in track.inserts where insert.plugin != ConvolutionInsert.component {
                wanted[.insert(insert.id)] = Wanted(component: insert.plugin, state: insert.state)
            }
        }
        for insert in project.masterInserts {
            wanted[.insert(insert.id)] = Wanted(component: insert.plugin, state: insert.state)
        }
        insertOwners = [:]
        for track in project.tracks {
            for insert in track.inserts { insertOwners[insert.id] = .track(track.id) }
        }
        for insert in project.masterInserts { insertOwners[insert.id] = .master }
        var changed = false
        // An undo or a reopened song can carry other settings than the loaded unit has. They are
        // never written into a unit the engine is rendering (B8: a plugin from another maker need
        // not survive that): the unit is dropped and loaded again below, and `prepare` applies the
        // settings before its render resources exist — the path a changed plugin already takes.
        func settingsChanged(_ slot: Slot) -> Bool {
            // Undo of the first edit restores factory defaults (nil) too.
            wanted[slot]?.state != syncedState[slot]
        }
        for (slot, entry) in loaded where wanted[slot]?.component != entry.component || entry.sampleRate != sampleRate
            || settingsChanged(slot) {
            if let observer = entry.observer { entry.tree?.removeParameterObserver(observer) }
            // Loaded again at a new rate: said only if it then cannot play there.
            if wanted[slot]?.component == entry.component, entry.sampleRate != sampleRate {
                reloads.stopped(slot, name: entry.component.name, component: entry.component, cause: .rate)
            }
            if wanted[slot]?.component == entry.component, entry.sampleRate == sampleRate { outgoing[slot] = entry.effect }
            loaded[slot] = nil
            syncedState[slot] = nil
            changed = true
        }
        for (slot, request) in requests {
            guard let target = wanted[slot], target.component == request.component,
                  request.sampleRate == sampleRate else {
                requests[slot] = nil
                loading.remove(slot)
                outgoing[slot] = nil
                continue
            }
            // Instantiation is asynchronous. Apply the latest edit (including
            // an undo to nil) before allocating render resources, without
            // creating a second instance of the same unit.
            if request.state != target.state { requests[slot]?.state = target.state }
        }
        // A format rejection blocks another attempt at that rate, not every future route.
        // Leave instantiation failures and crash limits sticky across route changes.
        for (slot, failure) in failed {
            guard let target = wanted[slot], target.component == failure.component,
                  !failure.blocks(target.component, at: sampleRate) else { continue }
            reloads.forget(slot)
            reloads.stopped(slot, name: target.component.name, component: target.component, cause: .rate)
            notice = reloads.text
        }
        failed = failed.filter { slot, failure in
            guard let target = wanted[slot] else { return false }
            return failure.blocks(target.component, at: sampleRate)
        }
        refused = refused.filter { failed[$0] != nil }
        // A slot no longer wanted, or wanting another plugin, is not loaded again: nothing is said.
        reloads.keep { slot, component in wanted[slot]?.component == component }
        problems = problems.filter { failed[$0.key] != nil }
        // A slot that is gone, or names another plugin now, has nothing left to say about saving.
        let stale = saveProblems.keys.filter { slot in
            guard let want = wanted[slot] else { return true }
            if let entry = loaded[slot] { return entry.component != want.component }
            return false
        }
        for slot in stale { saveProblems[slot] = nil }
        for (slot, want) in wanted where loaded[slot] == nil && requests[slot] == nil && failed[slot] == nil {
            if holdsPlugins, want.component.manufacturer != Self.ownManufacturer {
                problems[slot] = "Not loaded: Echoelmusic did not finish starting twice, so plugins from other makers wait. Load them from the status line."
                continue
            }
            load(want.component, for: slot, state: want.state, sampleRate: sampleRate)
        }
        outgoing = outgoing.filter { requests[$0.key] != nil }
        rebuild(project)
        if changed { revision += 1 }
    }

    /// What the engine reads: each plugin track's instrument, each track's active inserts in order.
    private func rebuild(_ project: Project) {
        var instruments: [TrackID: HostedUnit] = [:]
        var chains: [TrackID: [HostedEffect]] = [:]
        for track in project.tracks {
            if let unit = loaded[.instrument(track.id)]?.instrument { instruments[track.id] = unit }
            let chain = track.inserts.filter { !$0.isBypassed }.compactMap { effect(in: .insert($0.id)) }
            if !chain.isEmpty { chains[track.id] = chain }
        }
        units = instruments
        self.chains = chains
        masterChain = project.masterInserts.filter { !$0.isBypassed }.compactMap { effect(in: .insert($0.id)) }
    }

    /// What plays in the slot: its loaded effect, or the one before it while that still loads.
    private func effect(in slot: Slot) -> HostedEffect? {
        loaded[slot]?.effect ?? outgoing[slot]
    }

    private func load(_ component: PluginComponent, for slot: Slot, state: Data?, sampleRate: Double) {
        requestCount += 1
        let number = requestCount
        requests[slot] = Request(component: component, state: state, sampleRate: sampleRate, number: number)
        loading.insert(slot)
        log.info("plugin: load \(component.name, privacy: .public)")
        let description = AudioComponentDescription(componentType: component.type, componentSubType: component.subtype,
                                                    componentManufacturer: component.manufacturer, componentFlags: 0,
                                                    componentFlagsMask: 0)
        Task { [weak self] in
            let answer = await Self.instantiate(description)
            self?.finish(answer.unit, failure: answer.failure, timedOut: answer.timedOut, slot: slot, number: number)
        }
    }

    /// The unit, or why there is none — within `UnitInstantiation.deadline`: an extension that
    /// never starts would otherwise leave its slot "Loading…" for ever. A unit that arrives later
    /// is dropped; Reload Plugin asks again.
    nonisolated private static func instantiate(_ description: AudioComponentDescription) async -> UnitBox {
        let seconds = UnitInstantiation.deadline.components.seconds
        let late = UnitBox(nil, failure: "did not start within \(seconds) seconds", timedOut: true)
        return await UnitInstantiation.answer(within: UnitInstantiation.deadline, timedOut: late) { reply in
            AUAudioUnit.instantiate(with: description, options: []) { @Sendable unit, error in
                reply(UnitBox(unit, failure: error.map { $0.localizedDescription }))
            }
        }
    }

    private func whyNotStarted(_ component: PluginComponent, timedOut: Bool, again: String) -> String {
        let name = component.name
        if timedOut {
            let seconds = UnitInstantiation.deadline.components.seconds
            return "\(name) did not start within \(seconds) seconds. To try again, \(again), or use another plugin."
        }
        return (instruments + effects).contains(component)
            ? "\(name) is installed but did not start. Open the app it came with once, then \(again), or use another plugin."
            : "\(name) is not installed on this device. Install it from the App Store, or choose another plugin."
    }

    /// Why `component` would not play here, or nil when it does: made and prepared once, beside what
    /// plays, before it takes the place of an instrument that works. A plugin held back by the safe
    /// start is not touched and counts as fine; its page says that it waits.
    func refusal(of component: PluginComponent, isEffect: Bool) async -> String? {
        if holdsPlugins, component.manufacturer != Self.ownManufacturer { return nil }
        let description = AudioComponentDescription(componentType: component.type, componentSubType: component.subtype,
                                                    componentManufacturer: component.manufacturer, componentFlags: 0,
                                                    componentFlagsMask: 0)
        let answer = await Self.instantiate(description)
        guard let unit = answer.unit else {
            return whyNotStarted(component, timedOut: answer.timedOut, again: "choose it again")
        }
        guard let rate = liveSampleRate else { return nil }
        do {
            try Self.prepare(unit, isEffect: isEffect, sampleRate: rate, state: nil, clock: HostClock())
            unit.deallocateRenderResources()
            return nil
        } catch {
            log.error("plugin: \(component.name, privacy: .public) refused on trial — \(error.localizedDescription, privacy: .public)")
            return "\(component.name) cannot play in stereo or mono at this sample rate. Choose another plugin, or another audio output."
        }
    }

    private func finish(_ unit: AUAudioUnit?, failure: String?, timedOut: Bool = false, slot: Slot, number: Int) {
        // An answer to a request that was replaced or withdrawn changes nothing.
        guard let request = requests[slot], request.number == number else { return }
        let state = request.state
        requests[slot] = nil
        loading.remove(slot)
        let replaced = outgoing.removeValue(forKey: slot)
        guard let unit else {
            // Listed by the system and still not made: its extension did not start (or took too
            // long, or was stopped). "Not installed" sent the musician to the App Store for a
            // plugin that is on the device.
            let reason = whyNotStarted(request.component, timedOut: timedOut, again: "tap Reload Plugin")
            fail(slot, request.component, reason: reason, detail: failure)
            if replaced != nil { onUnitsChanged?() }
            return
        }
        let isEffect = slot.isInsert
        let clock = HostClock()
        do {
            log.info("plugin: allocate \(request.component.name, privacy: .public)")
            try Self.prepare(unit, isEffect: isEffect, sampleRate: request.sampleRate, state: state, clock: clock)
        } catch {
            let formatRate: Double?
            if let refusal = error as? UnitPreparation.Failure, case .formatRefused = refusal {
                formatRate = request.sampleRate
            } else {
                formatRate = nil
            }
            fail(slot, request.component, reason: "\(request.component.name) cannot play in stereo or mono at this sample rate. Choose another plugin, or another audio output.",
                 detail: error.localizedDescription, formatRate: formatRate)
            if replaced != nil { onUnitsChanged?() }
            return
        }
        let rate = request.sampleRate
        let tree = unit.parameterTree
        let observation = UUID()
        loaded[slot] = Loaded(component: request.component, sampleRate: rate, unit: unit,
                              instrument: isEffect ? nil : Self.instrument(unit, sampleRate: rate, clock: clock),
                              effect: slot.insertID.map { Self.effect(unit, insert: $0, sampleRate: rate, clock: clock) },
                              observer: observe(tree, slot: slot, observation: observation),
                              watch: watch(unit, slot: slot, number: number),
                              tree: tree, observation: observation, number: number)
        syncedState[slot] = state
        if handMoved.contains(slot) { handMoved.remove(slot) }
        problems[slot] = nil
        if reloads.isPending(slot) {
            reloads.loaded(slot)
            notice = reloads.text
        }
        revision += 1
        // The chains are rebuilt from the song when the engine republishes.
        onUnitsChanged?()
    }

    /// Sticky until the slot changes, a retry is requested, or an explicit format refusal
    /// is no longer at the active rate. In particular, audio route changes don't retry crashes.
    private func fail(_ slot: Slot, _ component: PluginComponent, reason: String, detail: String?,
                      formatRate: Double? = nil) {
        log.error("plugin: \(component.name, privacy: .public) failed — \(detail ?? "", privacy: .public)")
        failed[slot] = PluginLoadFailure(component: component, formatRate: formatRate)
        problems[slot] = reason
        // A unit that stopped and does not come back: the status line says so, not the page alone.
        if reloads.isPending(slot) {
            reloads.failed(slot, reason: reason)
            notice = reloads.text
        }
    }

    typealias Reload = PluginReload<Slot>

    /// Retry a failed load immediately. Before replacing a live unit, ask for its current
    /// settings on both taps, so even a temporary read failure need not lose an edit.
    func reload(_ target: Reload, in songStore: ProjectStore, confirming: Reload?,
                publish: (Project) -> Void) -> Reload.Decision {
        let slot = target.slot
        guard !holdsPlugins, requests[slot] == nil, songStore.documentGeneration == target.document,
              loaded[slot]?.number == target.loadNumber, confirming == nil || confirming == target else { return .keep }

        let stored = target.loadNumber == nil || store(into: songStore, only: slot, title: "Plugin Settings")
        let decision = target.decision(stored: stored, capture: captureResults[slot], confirming: confirming)
        guard decision == .reload else { return decision }
        if let entry = loaded[slot] {
            log.info("plugin: reload \(entry.component.name, privacy: .public) on request")
            if let observer = entry.observer { entry.tree?.removeParameterObserver(observer) }
            loaded[slot] = nil
            syncedState[slot] = nil
        }
        // The failure is forgotten either way. When the status line still names the unit — it
        // stopped and was not loaded again (the restart limit, or a reload after a stop that
        // failed) — that sentence would outlive this reload: what the line said about this slot is
        // taken back and the slot waits like a reload after a stop, so what happens now is said
        // (loaded again, or why not). Other units' sentences stay. A first load that failed is
        // said on the page only, and nothing in the line changes for it.
        if let component = failed.removeValue(forKey: slot)?.component, notice?.contains(component.name) == true {
            reloads.forget(slot)
            reloads.stopped(slot, name: component.name, component: component, cause: .crash)
            notice = reloads.text
        }
        refused.remove(slot)
        restarts[slot] = nil
        problems[slot] = nil
        revision += 1
        // SwiftUI has yet to deliver the edit. onUnitsChanged would republish the engine's
        // earlier copy and start loading the wrong settings.
        publish(songStore.project)
        return .reload
    }

    /// Audio blocks the slot's loaded unit refused since it was loaded (it played nothing for
    /// them, or an effect passed its input through); 0 while none is loaded. Counted on the render
    /// thread, read here without a lock.
    func renderFailures(in slot: Slot) -> Int {
        guard let entry = loaded[slot] else { return 0 }
        return entry.instrument?.renderFailures ?? entry.effect?.renderFailures ?? 0
    }

    /// Whether the slot's unit is loaded. Observed through `revision`, which every load and unload
    /// moves: `loaded` itself is not observed, so without it a page that asked once — "Loading…"
    /// under an effect, Compare greyed out — went on showing that after the unit had loaded.
    func isLoaded(_ slot: Slot) -> Bool {
        _ = revision
        return loaded[slot] != nil
    }

    /// Which load of the slot's unit is current, nil while none is. A view showing the unit's own
    /// interface keys on it: a unit loaded again answers with an interface of its own, and the
    /// old one would drive a unit that no longer plays. Observed through `revision`, which every
    /// load and unload moves.
    func loadNumber(of slot: Slot) -> Int? {
        _ = revision
        return loaded[slot]?.number
    }

    /// Watches the unit's own controls. The unit calls this on any thread, in batches.
    private func watch(_ unit: AUAudioUnit, slot: Slot, number: Int) -> ParameterTreeWatch {
        ParameterTreeWatch(unit) { [weak self] in
            Task { @MainActor in self?.treeChanged(slot, number: number) }
        }
    }

    /// The unit in `slot` has a new tree, or new values for all of it: the observer goes on the
    /// tree it has now, automation compiles against its ranges, and its page reads it again.
    /// A unit loaded again since (`number`) is not this one.
    private func treeChanged(_ slot: Slot, number: Int) {
        guard var entry = loaded[slot], entry.number == number else { return }
        let ranges = Self.automatable(entry.unit)
        // Many units say "all values changed" for every preset; with the same ranges nothing that
        // automation or the page reads has moved, and the song is not compiled again for it.
        let before = entry.instrument?.parameterRanges ?? entry.effect?.parameterRanges ?? [:]
        let tree = entry.unit.parameterTree
        guard ranges != before || tree !== entry.tree else { return }
        log.info("plugin: \(entry.component.name, privacy: .public) changed its parameters")
        if let observer = entry.observer { entry.tree?.removeParameterObserver(observer) }
        entry.tree = tree
        entry.observation = UUID()
        entry.observer = observe(tree, slot: slot, observation: entry.observation)
        entry.instrument?.updateParameterRanges(ranges)
        entry.effect?.updateParameterRanges(ranges)
        loaded[slot] = entry
        revision += 1
        onUnitsChanged?()
    }

    private func observe(_ tree: AUParameterTree?, slot: Slot, observation: UUID) -> AUParameterObserverToken? {
        tree?.token(byAddingParameterAutomationObserver: { @Sendable [weak self] count, events in
            var moves: [(address: UInt64, value: Float, phase: ParameterPhase)] = []
            for index in 0..<count {
                let event = events[index]
                let phase: ParameterPhase = event.eventType == .touch ? .touch
                    : event.eventType == .release ? .release : .value
                moves.append((event.address, event.value, phase))
            }
            let batch = moves
            Task { @MainActor in self?.moved(batch, in: slot, observation: observation) }
        })
    }

    private func moved(_ moves: [(address: UInt64, value: Float, phase: ParameterPhase)], in slot: Slot,
                       observation: UUID) {
        // Removing the observer cannot cancel a batch already queued on MainActor.
        // Recheck each event: a callback can itself reload the slot or replace its tree.
        for move in moves {
            guard let entry = loaded[slot], entry.observation == observation,
                  let tree = entry.tree, tree === entry.unit.parameterTree,
                  let onParameterMoved, let owner = owner(of: slot) else { return }
            guard let parameter = tree.parameter(withAddress: move.address),
                  parameter.maxValue > parameter.minValue, move.value.isFinite else { continue }
            let position = Double(Swift.min(Swift.max((move.value - parameter.minValue) / (parameter.maxValue - parameter.minValue), 0), 1))
            onParameterMoved(ParameterAddress(owner, .plugin(PluginParameter(slot.unit, address: move.address))),
                             position, move.phase)
        }
    }

    private func owner(of slot: Slot) -> ParameterAddress.Owner? {
        switch slot {
        case .instrument(let track): .track(track)
        case .insert(let insert): insertOwners[insert]
        }
    }

    private func slot(of address: ParameterAddress) -> Slot? {
        switch (address.owner, address.key.pluginParameter?.unit) {
        case (.track(let track), .instrument): .instrument(track)
        case (.track, .insert(let insert)), (.master, .insert(let insert)): .insert(insert)
        default: nil
        }
    }

    /// The loaded parameter a plugin address names, and the observer to set it as.
    private func loadedParameter(_ address: ParameterAddress) -> (AUParameter, AUParameterObserverToken?)? {
        guard let plugin = address.key.pluginParameter, let slot = slot(of: address),
              let entry = loaded[slot], let parameter = entry.unit.parameterTree?.parameter(withAddress: plugin.address),
              parameter.maxValue > parameter.minValue else { return nil }
        return (parameter, entry.observer)
    }

    /// Where a loaded plugin parameter is now, 0…1 of its travel.
    func position(of address: ParameterAddress) -> Double? {
        guard let found = loadedParameter(address)?.0 else { return nil }
        return Double(Swift.min(Swift.max((found.value - found.minValue) / (found.maxValue - found.minValue), 0), 1))
    }

    /// Moves a loaded plugin parameter to `position` (0…1) of its travel — a mapped controller.
    /// The plugin page's fields set through here too, so every path clamps alike and a NaN never
    /// reaches the unit (`HostedParameters`).
    func setPosition(_ address: ParameterAddress, to position: Double) {
        guard let target = loadedParameter(address) else { return }
        let (found, observer) = target
        HostedParameters.set(found, toPosition: position, originator: observer)
    }

    /// The parameters of the unit in `slot` the musician can move, as the plugin page lists them
    /// for a unit without an interface of its own; none while it is not loaded. Observed through
    /// `revision`, which a load moves — the values themselves are read where they are shown.
    func parameterRows(_ slot: Slot) -> [HostedParameters.Row] {
        _ = revision
        guard let unit = loaded[slot]?.unit else { return [] }
        return HostedParameters.rows(of: unit)
    }

    /// Where the parameter `address` of the unit in `slot` is automated and learned; nil for a slot
    /// whose owner is gone.
    func parameterAddress(_ address: UInt64, in slot: Slot) -> ParameterAddress? {
        owner(of: slot).map { ParameterAddress($0, .plugin(PluginParameter(slot.unit, address: address))) }
    }

    /// Of the sizes the plugin page offers (`PluginViewSize.offered`), those the unit in `slot`
    /// says its interface can take, in the offered order; none while it is not loaded.
    func interfaceSizes(for slot: Slot, candidates: [CGSize]) -> [CGSize] {
        guard let unit = loaded[slot]?.unit else { return [] }
        let offered = candidates.map {
            AUAudioUnitViewConfiguration(width: $0.width, height: $0.height, hostHasController: false)
        }
        let supported = unit.supportedViewConfigurations(offered)
        return offered.indices.filter { supported.contains($0) }.map { candidates[$0] }
    }

    /// Tells the unit in `slot` which of its reported sizes the page draws its interface at.
    func selectInterfaceSize(_ size: CGSize, for slot: Slot) {
        guard let unit = loaded[slot]?.unit else { return }
        unit.select(AUAudioUnitViewConfiguration(width: size.width, height: size.height, hostHasController: false))
    }

    /// The saved settings first, then the main busses on and in stereo at `sampleRate` (input
    /// too, for an effect), the engine's largest block, the song's tempo and transport through
    /// `clock`, then render resources — `UnitPreparation`, where the order is tested.
    /// `offline` for an export's units: they render faster than real time, and a unit that
    /// reads from disk or works on a thread of its own is told it may wait for its data instead
    /// of playing a gap (`AUAudioUnit.isRenderingOffline`).
    private static func prepare(_ unit: AUAudioUnit, isEffect: Bool, sampleRate: Double, state: Data?,
                                clock: HostClock, offline: Bool = false) throws {
        try UnitPreparation.prepare(unit, isEffect: isEffect, sampleRate: sampleRate,
                                    maximumFrames: EngineCore.maximumFrames, state: state, clock: clock,
                                    offline: offline)
    }

    private static func instrument(_ unit: AUAudioUnit, sampleRate: Double, clock: HostClock) -> HostedUnit {
        HostedUnit(render: unit.renderBlock, scheduleMIDI: unit.scheduleMIDIEventBlock, sampleRate: sampleRate,
                   maximumFrames: EngineCore.maximumFrames, owner: unit,
                   scheduleParameter: unit.scheduleParameterBlock, parameterRanges: automatable(unit), clock: clock,
                   outputChannels: outputChannels(of: unit))
    }

    private static func effect(_ unit: AUAudioUnit, insert: InsertID, sampleRate: Double, clock: HostClock) -> HostedEffect {
        HostedEffect(render: unit.renderBlock, sampleRate: sampleRate, maximumFrames: EngineCore.maximumFrames, owner: unit,
                     insert: insert, scheduleParameter: unit.scheduleParameterBlock, parameterRanges: automatable(unit),
                     clock: clock, outputChannels: outputChannels(of: unit))
    }

    /// 1 for a unit whose output bus took mono only (`UnitPreparation`), else 2. Read once the
    /// unit is prepared, never on the render thread.
    private static func outputChannels(of unit: AUAudioUnit) -> Int {
        unit.outputBusses.count > 0 && unit.outputBusses[0].format.channelCount == 1 ? 1 : 2
    }

    /// The parameters automation may move: writable, with a real range. Read after the saved
    /// settings are applied — some units build their tree from them.
    private static func automatable(_ unit: AUAudioUnit) -> [UInt64: ClosedRange<Float>] {
        HostedParameters.automatableRanges(unit.parameterTree)
    }

    /// The parameters of the unit in `slot` that the song can automate, in the unit's order, or
    /// none while it is not loaded.
    /// The loaded unit in `slot` when it is one of Echoel's standard effects, for its meter.
    func standardEffect(_ slot: Slot) -> StandardEffectUnit? {
        loaded[slot]?.unit as? StandardEffectUnit
    }

    /// The level of the song's Envelope Follower now, as the engine reads it for `envelope.1`: the
    /// first one that plays, tracks in their order, then the master; nil while none is loaded.
    func followerLevel(in project: Project) -> Double? {
        let inserts = project.tracks.flatMap(\.inserts) + project.masterInserts
        for insert in inserts where !insert.isBypassed {
            if let loaded = loaded[.insert(insert.id)], loaded.sampleRate == liveSampleRate,
               let level = loaded.effect?.modulationLevel { return level }
        }
        return nil
    }

    func automatableParameters(_ slot: Slot) -> [PluginParameterInfo] {
        guard let unit = loaded[slot]?.unit else { return [] }
        return (unit.parameterTree?.allParameters ?? []).compactMap { parameter in
            guard parameter.flags.contains(.flag_IsWritable), parameter.minValue.isFinite, parameter.maxValue.isFinite,
                  parameter.maxValue > parameter.minValue else { return nil }
            return PluginParameterInfo(address: parameter.address, name: parameter.displayName,
                                       low: parameter.minValue, high: parameter.maxValue, unitName: parameter.unitName,
                                       current: parameter.value)
        }
    }

    /// Fresh units for an export: the live ones belong to the render thread. Each is loaded with
    /// the song's saved settings at `sampleRate`; one that cannot load is left out, and its track
    /// or insert is silent (or passes its sound through) in the file. The names of those are returned.
    func stemUnits(for project: Project, sampleRate: Double, samples: [MediaID: SampleBuffer]) async -> OfflineUnits {
        let reference = await offlineUnits(for: project, sampleRate: sampleRate)
        let follower = await Task.detached {
            OfflineMasterFollower(project: project, sampleRate: sampleRate, samples: samples, units: reference.units,
                                  effects: reference.chains.mapValues { $0 as [any HostedProcessor] },
                                  master: reference.masterChain)
        }.value
        guard let follower else { return reference }
        var separate = await offlineUnits(for: project, sampleRate: sampleRate)
        separate.preMaster = [follower]
        for name in reference.missing where !separate.missing.contains(name) { separate.missing.append(name) }
        return separate
    }

    func offlineUnits(for project: Project, sampleRate: Double) async -> OfflineUnits {
        madeOfflineUnits = true
        var units: [TrackID: HostedUnit] = [:]
        var chains: [TrackID: [HostedEffect]] = [:]
        var missing: [String] = []
        for track in project.tracks {
            if track.kind == .instrument, track.instrument.device == .plugin, let plugin = track.instrument.plugin {
                if let made = await Self.instantiate(plugin, isEffect: false, sampleRate: sampleRate,
                                                     state: track.instrument.pluginState) {
                    units[track.id] = Self.instrument(made.unit, sampleRate: sampleRate, clock: made.clock)
                } else {
                    missing.append(plugin.name)
                }
            }
            var chain: [HostedEffect] = []
            for insert in track.inserts where !insert.isBypassed && insert.plugin != ConvolutionInsert.component {
                if let made = await Self.instantiate(insert.plugin, isEffect: true, sampleRate: sampleRate, state: insert.state) {
                    chain.append(Self.effect(made.unit, insert: insert.id, sampleRate: sampleRate, clock: made.clock))
                } else {
                    missing.append(insert.plugin.name)
                }
            }
            if !chain.isEmpty { chains[track.id] = chain }
        }
        var masterChain: [HostedEffect] = []
        for insert in project.masterInserts where !insert.isBypassed {
            if let made = await Self.instantiate(insert.plugin, isEffect: true, sampleRate: sampleRate, state: insert.state) {
                masterChain.append(Self.effect(made.unit, insert: insert.id, sampleRate: sampleRate, clock: made.clock))
            } else {
                missing.append(insert.plugin.name)
            }
        }
        return OfflineUnits(units: units, chains: chains, masterChain: masterChain, missing: missing)
    }

    /// After an export made fresh units at `offlineRate`: the live units of other makers load again
    /// when they play at another rate. Every instance of one extension runs in that extension's one
    /// process, and a plugin that keeps one sample rate there for all its instances took the
    /// export's rate for the live unit too, so its notes played higher or lower until it loaded
    /// again (founder 03.12.2026: chords slid down when the Mix Analysis ran). Loaded again, the
    /// live unit prepares last, at the live rate. Our own effects keep their rate per instance and
    /// stay. The caller stores the live units' settings in `project` first: each unit loads with
    /// them, at once, rather than with the settings the engine last published and then again.
    /// A unit whose settings that capture could not read (`captureResults`) stays as it is: loaded
    /// again it would come back with the song's older settings or none, and a plugin that may play
    /// at the wrong rate is the smaller loss than what the musician set.
    func restoreLiveUnits(afterOfflineAt offlineRate: Double, project: Project) {
        defer { madeOfflineUnits = false }
        guard madeOfflineUnits, let live = liveSampleRate, live != offlineRate else { return }
        let others = loaded.filter {
            $0.value.component.manufacturer != Self.ownManufacturer && captureResults[$0.key]?.wasRead == true
        }
        guard !others.isEmpty else { return }
        for (slot, entry) in others {
            if let observer = entry.observer { entry.tree?.removeParameterObserver(observer) }
            // Said only if it then cannot play at the live rate, as for a change of the device's rate.
            reloads.stopped(slot, name: entry.component.name, component: entry.component, cause: .rate)
            loaded[slot] = nil
            syncedState[slot] = nil
        }
        log.info("plugin: \(others.count) unit(s) loaded again at \(live) Hz after an export at \(offlineRate) Hz")
        revision += 1
        sync(project, sampleRate: live)
        onUnitsChanged?()
    }

    /// The export that made fresh units is over, whether or not live units loaded again.
    func offlineUnitsDone() {
        madeOfflineUnits = false
    }

    private static func instantiate(_ component: PluginComponent, isEffect: Bool, sampleRate: Double,
                                    state: Data?) async -> (unit: AUAudioUnit, clock: HostClock)? {
        let description = AudioComponentDescription(componentType: component.type, componentSubType: component.subtype,
                                                    componentManufacturer: component.manufacturer, componentFlags: 0,
                                                    componentFlagsMask: 0)
        // The same deadline as a live load: an export waits for no extension for ever.
        let box = await instantiate(description)
        guard let unit = box.unit else { return nil }
        let clock = HostClock()
        do {
            // Only an export comes through here (`offlineUnits`).
            try prepare(unit, isEffect: isEffect, sampleRate: sampleRate, state: state, clock: clock, offline: true)
        } catch {
            return nil
        }
        return (unit: unit, clock: clock)
    }

    /// The commands that store every loaded unit's current settings in the song, for the units
    /// whose settings changed since they were last stored — all of them, or the one `only` names.
    /// An empty list can also mean capture failed; `captureResults` keeps those reasons.
    func captureCommands(for project: Project, only: Slot? = nil) -> [Command] {
        captureResults = [:]
        capturedState = [:]
        var commands: [Command] = []
        for track in project.tracks {
            if track.kind == .instrument, track.instrument.device == .plugin,
               let component = track.instrument.plugin,
               let command = capture(.instrument(track.id), expected: component,
                                     stored: track.instrument.pluginState, only: only,
                                     make: { .setPluginState(track.id, $0) }) {
                commands.append(command)
            }
            for insert in track.inserts where insert.plugin != ConvolutionInsert.component {
                if let command = capture(.insert(insert.id), expected: insert.plugin, stored: insert.state, only: only,
                                         make: { .setInsertState(track: track.id, insert.id, $0) }) {
                    commands.append(command)
                }
            }
        }
        for insert in project.masterInserts {
            if let command = capture(.insert(insert.id), expected: insert.plugin, stored: insert.state, only: only,
                                     make: { .setMasterInsertState(insert.id, $0) }) {
                commands.append(command)
            }
        }
        return commands
    }

    private func capture(_ slot: Slot, expected: PluginComponent, stored: Data?, only: Slot?,
                         make: (Data) -> Command) -> Command? {
        guard only == nil || only == slot else { return nil }
        let entry = loaded[slot]
        let result = PluginStateCapture.evaluate(component: entry?.component, expected: expected, stored: stored) {
            entry?.unit.fullStateForDocument
        }
        captureResults[slot] = result
        switch PluginSaveProblem.verdict(for: result, name: expected.name, isLoaded: entry?.component == expected) {
        case .clear: setSaveProblem(nil, for: slot)
        case .keep: break
        case .problem(let text):
            log.error("plugin: \(expected.name, privacy: .public) settings not captured — \(String(describing: result), privacy: .public)")
            setSaveProblem(text, for: slot)
        }
        guard case .changed(let data) = result else { return nil }
        capturedState[slot] = data
        return make(data)
    }

    /// Captures every loaded unit's changed settings (or `only` one's) and hands them to `store`:
    /// with `title` as one undo step, without one absorbed into the current step — except what a
    /// hand moved: that stays a step of its own ("Plugin Settings"), so Undo finds it after a save,
    /// an export or a call too. Not while Redo holds something, for a new step would empty it. The
    /// host counts them as the song's only once the store took them. False when the store refused them; the
    /// song and the units then keep what they had, and the next capture tries again.
    @discardableResult
    func store(into store: ProjectStore, only: Slot? = nil, title: String? = nil) -> Bool {
        if title == nil, !store.canRedo {
            for slot in handMoved where only == nil || only == slot {
                self.store(into: store, only: slot, title: "Plugin Settings")
            }
        }
        let commands = captureCommands(for: store.project, only: only)
        defer { capturedState = [:] }
        guard !commands.isEmpty else {
            settled(only)
            return true
        }
        do {
            if let title { try store.perform(commands, title: title) } else { try store.absorb(commands) }
        } catch {
            log.error("plugin settings not taken by the song — \(error.localizedDescription, privacy: .public)")
            for slot in capturedState.keys {
                let name = loaded[slot]?.component.name ?? "The plugin"
                setSaveProblem(PluginSaveProblem.refused(name: name, reason: error.localizedDescription), for: slot)
            }
            return false
        }
        for (slot, data) in capturedState { syncedState[slot] = data }
        settled(only)
        return true
    }

    /// The song holds what the units just read play: nothing of a hand is open there any more.
    private func settled(_ only: Slot?) {
        let open = handMoved.filter { slot in
            (only != nil && only != slot) || captureResults[slot]?.wasRead != true
        }
        if open != handMoved { handMoved = open }
    }

    /// A hand moved the unit parameter `address`, and the move went to the unit, not into a lane.
    /// `reported`: the unit says so itself, which right after loading is no hand (`settlingTime`).
    func noteHandMove(_ address: ParameterAddress, reported: Bool = false) {
        guard let slot = slot(of: address), let entry = loaded[slot], !handMoved.contains(slot),
              !reported || ContinuousClock.now - entry.loadedAt > Self.settlingTime else { return }
        handMoved.insert(slot)
    }

    /// What the units in `slots` play goes into the song before a step drops or replaces them:
    /// taken afterwards, the unit is gone.
    /// A step of its own where a hand moved something or the song knew other settings; what a unit
    /// started with, untouched, goes in without one. False when the song refused some.
    /// The names of the units whose settings the song does not hold now, because they could not be
    /// read or the song refused them: what is lost when the unit goes.
    @discardableResult
    func keepSettings(of slots: [Slot], in songStore: ProjectStore) -> [String] {
        var lost: [String] = []
        for slot in slots where loaded[slot] != nil {
            let edited = handMoved.contains(slot) || syncedState[slot] != nil
            let stored = store(into: songStore, only: slot, title: edited ? "Plugin Settings" : nil)
            if let name = loss(in: slot, stored: stored, of: songStore.project) { lost.append(name) }
        }
        return lost
    }

    /// As `keepSettings`, for every unit of the song and without a step of their own.
    func keepAllSettings(in songStore: ProjectStore) -> [String] {
        let stored = store(into: songStore)
        return slots(of: songStore.project).compactMap { loss(in: $0, stored: stored, of: songStore.project) }
    }

    /// The units in `slots` whose settings the song does not hold, after a hand's moves went in as
    /// their own step. A unit whose settings drift by themselves changes nothing in the song here.
    func unsaved(_ slots: [Slot], in songStore: ProjectStore) -> [String] {
        var lost: [String] = []
        for slot in slots where loaded[slot] != nil {
            var stored = true
            if handMoved.contains(slot) {
                stored = store(into: songStore, only: slot, title: songStore.canRedo ? nil : "Plugin Settings")
            } else {
                _ = captureCommands(for: songStore.project, only: slot)
                capturedState = [:]
            }
            if let name = loss(in: slot, stored: stored, of: songStore.project) { lost.append(name) }
        }
        return lost
    }

    private func loss(in slot: Slot, stored: Bool, of project: Project) -> String? {
        guard let entry = loaded[slot] else { return nil }
        return PluginSaveProblem.loss(after: captureResults[slot], stored: stored, name: entry.component.name,
                                      isLoaded: component(in: slot, of: project) == entry.component)
    }

    /// Every slot of the song that holds a plugin.
    func slots(of project: Project) -> [Slot] {
        project.tracks.flatMap { slots(of: $0) } + project.masterInserts.map { .insert($0.id) }
    }

    func slots(of track: Track) -> [Slot] {
        let plays = track.kind == .instrument && track.instrument.device == .plugin && track.instrument.plugin != nil
        return (plays ? [.instrument(track.id)] : []) + track.inserts.map { .insert($0.id) }
    }

    private func component(in slot: Slot, of project: Project) -> PluginComponent? {
        switch slot {
        case .instrument(let id): project.track(id)?.instrument.plugin
        case .insert(let id):
            (project.tracks.flatMap(\.inserts) + project.masterInserts).first { $0.id == id }?.plugin
        }
    }

    /// Takes units out by `edit` once the song holds what they play. When some of it could not be
    /// saved, nothing happens yet: the question to ask is returned, and its answer does it.
    func takingOut(_ slots: [Slot], in songStore: ProjectStore, _ edit: @escaping @MainActor () -> Void) -> PluginLossQuestion? {
        let lost = keepSettings(of: slots, in: songStore)
        guard lost.isEmpty else {
            return PluginLossQuestion(text: PluginSaveProblem.question(losing: lost), goOn: edit)
        }
        edit()
        return nil
    }

    private func setSaveProblem(_ text: String?, for slot: Slot) {
        guard saveProblems[slot] != text else { return }
        saveProblems[slot] = text
    }

    /// The presets the unit in `slot` offers — its factory presets, then the musician's own — and
    /// the one it says it plays; nothing while it is not loaded. Observed through `revision` and
    /// `presetRevision`, which move on a load and on a choice or a save, never at a frame rate.
    func presets(for slot: Slot) -> (menu: [HostedPresets.Entry], current: HostedPresets.Entry?) {
        _ = revision
        _ = presetRevision
        guard let unit = loaded[slot]?.unit else { return ([], nil) }
        let menu = HostedPresets.menu(of: unit)
        return (menu, HostedPresets.resolve(unit.currentPreset?.number, in: menu))
    }

    /// Whether the unit in `slot` keeps presets of the musician's own.
    func savesUserPresets(_ slot: Slot) -> Bool {
        _ = revision
        return loaded[slot]?.unit.supportsUserPresets ?? false
    }

    /// Chooses a preset on the unit in `slot` (main thread; a unit that applies it elsewhere does
    /// its own hop), then stores the unit's settings in the song as one undo step through the same
    /// capture as leaving the page, so the song reopens with the preset's sound. False when the unit
    /// is not loaded or does not list the number. A unit that applies the preset later than this
    /// call is caught by the capture when the page closes.
    @discardableResult
    func choose(preset number: Int, for slot: Slot, into songStore: ProjectStore) -> Bool {
        guard let unit = loaded[slot]?.unit, HostedPresets.choose(number, on: unit) else { return false }
        presetRevision += 1
        store(into: songStore, only: slot, title: "Choose Preset")
        return true
    }

    /// Moves the sound of one of Echoel's own effects in `slot` a random step
    /// (`EffectPresets.vary`) and stores it in the song as one undo step, as a chosen preset is.
    /// The values are set as our own, so the automation observer does not record them as moves;
    /// the preset row stops naming a preset. False when no unit is loaded there.
    @discardableResult
    func vary(_ effect: StandardEffect, in slot: Slot, into songStore: ProjectStore) -> Bool {
        guard let entry = loaded[slot] else { return false }
        let named = entry.unit.currentPreset != nil
        guard EffectPresets.vary(effect, on: entry.unit, seed: UInt64.random(in: .min ... .max),
                                 originator: entry.observer) else { return true }
        if named { presetRevision += 1 }
        store(into: songStore, only: slot, title: "Vary")
        return true
    }

    /// The sound of one of Echoel's own effects in `slot`, a value per parameter by address; nil
    /// when no unit is loaded there. What the XY pad sets its corners up from.
    func effectValues(_ effect: StandardEffect, in slot: Slot) -> [Float]? {
        guard let tree = loaded[slot]?.unit.parameterTree else { return nil }
        return EffectPresets.values(of: effect, in: tree)
    }

    /// Sets the effect in `slot` to `values` (by address), as the XY pad moves it, as our own
    /// values: the automation observer does not record them and MIDI learn does not take them.
    /// The song takes the sound when the finger lets go (`store(into:only:title:)`).
    func setEffectValues(_ values: [Float], in slot: Slot) {
        guard let entry = loaded[slot] else { return }
        let named = entry.unit.currentPreset != nil
        if EffectPresets.set(values, on: entry.unit, originator: entry.observer) > 0, named { presetRevision += 1 }
    }

    /// Saves the sound of the unit in `slot` as a preset of the musician's own. The system keeps it
    /// for that plugin, in every host; the song keeps the sound itself, as always. Nil when nothing
    /// was saved.
    func saveUserPreset(named name: String, for slot: Slot) -> HostedPresets.Entry? {
        guard let unit = loaded[slot]?.unit else { return nil }
        do {
            let saved = try HostedPresets.saveUserPreset(named: name, on: unit)
            presetRevision += 1
            return saved
        } catch {
            log.error("plugin: preset not saved — \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// The plugin's own interface, or nil when it has none or its unit is not loaded.
    func interface(for slot: Slot) async -> UIViewController? {
        guard let unit = loaded[slot]?.unit else { return nil }
        return await withCheckedContinuation { continuation in
            unit.requestViewController { @Sendable controller in
                let box = ControllerBox(controller)
                Task { @MainActor in continuation.resume(returning: box.controller) }
            }
        }
    }

    /// Carries the plugin's view controller across the completion handler's thread hop.
    private final class ControllerBox: @unchecked Sendable {
        let controller: UIViewController?
        init(_ controller: UIViewController?) { self.controller = controller }
    }
}

extension PluginHost.Slot {
    var isInsert: Bool {
        if case .insert = self { true } else { false }
    }

    var insertID: InsertID? {
        if case .insert(let id) = self { id } else { nil }
    }

    /// The unit a plugin parameter of this slot names.
    var unit: PluginParameter.Unit {
        switch self {
        case .instrument: .instrument
        case .insert(let id): .insert(id)
        }
    }
}

/// One automatable parameter of a loaded unit, as the unit describes it.
struct PluginParameterInfo: Identifiable, Equatable {
    let address: UInt64
    let name: String
    let low: Float
    let high: Float
    let unitName: String?
    /// The unit's value when this was read.
    let current: Float

    var id: UInt64 { address }

    /// Where `current` sits along the parameter's travel, 0…1.
    var position: Double {
        Double(Swift.min(Swift.max((current - low) / (high - low), 0), 1))
    }
}

/// Units loaded for one export, handed to the offline render.
struct OfflineUnits: @unchecked Sendable {
    let units: [TrackID: HostedUnit]
    let chains: [TrackID: [HostedEffect]]
    let masterChain: [HostedEffect]
    /// Plugins that could not load; the export is made without them.
    var missing: [String]
    var preMaster: [any HostedProcessor] = []

    /// Blocks these units refused during the render so far: more than 0 means the file has
    /// silence where a plugin's sound belonged (Codex handover S6).
    var renderFailures: Int {
        units.values.reduce(0) { $0 + $1.renderFailures }
            + chains.values.joined().reduce(0) { $0 + $1.renderFailures }
            + masterChain.reduce(0) { $0 + $1.renderFailures } + preMaster.reduce(0) { $0 + $1.renderFailures }
    }
}

/// A plugin refused to render part of an export: the file would have had a gap, so none is kept.
struct PluginRenderFailed: Error {}
