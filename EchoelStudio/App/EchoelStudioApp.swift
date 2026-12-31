import EchoelCore
import EchoelEngine
import EchoelHost
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

@main
struct EchoelStudioApp: App {
    @State private var store: ProjectStore
    @State private var engine: AudioEngine
    @State private var documents: DocumentController
    @State private var watchTransport: WatchTransportController
    @State private var recording: RecordController
    @State private var plugins: StoreController
    @State private var midi: MIDIInput
    @State private var writer: ParameterWriter
    @State private var launchpad: LaunchpadController
    /// The A/B comparisons of the open song's devices, for the session only (PRO-W1).
    @State private var comparisons = DeviceABStore()
    /// The chest strap and the rear camera, off until the musician chooses one in the Song menu
    /// (wave W1); the chooser keeps one on at a time.
    @State private var strap: HeartRateStrap
    @State private var camera: CameraPulseSource
    /// Apple Health's heart rate (REC-1), off until chosen there too; read only, never sent.
    @State private var health: HealthHeartRate
    /// The phone's own tilt, turning and movement (Recovery 9), off until turned on there; it runs
    /// beside the pulse source.
    @State private var phoneMotion: PhoneMotionSource
    /// The Connections module (wave W4), one for the app: the rig belongs to the app, not to a
    /// window, so a second iPad window shows the same connections and closing one leaves them on
    /// (Q2). Every connection is off until switched on in the panel.
    @State private var connections: ConnectionsController
    @Environment(\.scenePhase) private var scenePhase
    #if canImport(UIKit)
    /// Only for the external display's scene (REC-1, `ExternalFieldSceneDelegate`); the studio's
    /// own window stays SwiftUI's.
    @UIApplicationDelegateAdaptor(StudioAppDelegate.self) private var appDelegate
    #endif

    init() {
        // First, so a launch that dies anywhere below still names its build (NEUPLANUNG §6).
        DiagnosticLog.beginApp()
        #if canImport(MetalKit) && canImport(UIKit)
        // A warning can precede both the first Field and the first on-device request.
        FieldMemory.observe()
        #endif
        // The system's reports on how earlier runs ended go into that log, never off the device.
        CrashReports.shared.start()
        // The standard effects load like any Audio Unit once they are registered in this process.
        StandardEffectUnit.register()
        StudioVocoderUnit.register()
        let store = ProjectStore(project: .starter())
        let engine = AudioEngine()
        let documents = DocumentController(store: store)
        _store = State(initialValue: store)
        _engine = State(initialValue: engine)
        let strap = HeartRateStrap()
        strap.output = engine.modulation
        _strap = State(initialValue: strap)
        let camera = CameraPulseSource()
        camera.output = engine.modulation
        _camera = State(initialValue: camera)
        let health = HealthHeartRate()
        health.output = engine.modulation
        _health = State(initialValue: health)
        let phoneMotion = PhoneMotionSource()
        phoneMotion.output = engine.modulation
        phoneMotion.bindHandFilter = { [weak engine] binding in engine?.setHandFilter(binding) }
        _phoneMotion = State(initialValue: phoneMotion)
        let connections = ConnectionsController()
        connections.attach(engine: engine, store: store, strap: strap)
        _connections = State(initialValue: connections)
        _documents = State(initialValue: documents)
        // Siri, Shortcuts and Spotlight reach the open song and the transport through these (PRO-W1).
        StudioIntentBridge.shared.store = store
        StudioIntentBridge.shared.engine = engine
        StudioIntentBridge.shared.documents = documents
        // The external display's Field draws from the same store, engine and strap (REC-1).
        ExternalFieldStage.shared.attach(store: store, engine: engine, strap: strap)
        let recording = RecordController(engine: engine, documents: documents, store: store)
        StudioIntentBridge.shared.recording = recording
        _recording = State(initialValue: recording)
        _watchTransport = State(initialValue: WatchTransportController(engine: engine, recording: recording))
        let writer = ParameterWriter(store: store, engine: engine)
        _writer = State(initialValue: writer)
        let midi = MIDIInput(router: engine.live, store: store, engine: engine, writer: writer)
        _midi = State(initialValue: midi)
        _launchpad = State(initialValue: LaunchpadController(store: store, engine: engine, midi: midi))
        // Not a property default: that would run before `beginApp()` (review 008).
        _plugins = State(initialValue: StoreController())
        // Both the MIDI take and the plug-in settings belong to the old core. Commit them
        // before the replacement reads the song, even when opening input keeps playback running.
        engine.beforeRateChange = { [weak store, weak engine, weak recording, weak phoneMotion] in
            guard let store, let engine else { return nil }
            phoneMotion?.finishMotionTake()
            recording?.finishBioPan()
            recording?.endMIDITake()
            engine.plugins.store(into: store)
            return store.project
        }
        // Play starts a fresh status line: the last export's loudness is no longer news.
        engine.onPlay = { [weak documents] in documents?.playStarted() }
        // An interruption can end before a window observes the new document.
        documents.didOpenProject = { [weak engine] in engine?.forgetCue() }
        // Opening another song saves this one first, with the plugins' settings in it.
        documents.beforeLeavingSong = { [weak store, weak engine, weak phoneMotion, weak recording] in
            guard let store, let engine else { return [] }
            phoneMotion?.finishMotionTake()
            recording?.finishBioPan()
            return engine.plugins.keepAllSettings(in: store)
        }
        // Whoever takes a plugin out — the pages, a song tool, a sample dropped on the track — what it
        // plays goes into the song first.
        store.beforePluginsLeave = { [weak store, weak engine, weak documents] leaving in
            guard let store, let engine else { return }
            let slots = leaving.instruments.map { PluginHost.Slot.instrument($0) } + leaving.inserts.map { .insert($0) }
            documents?.pluginsLeft(losing: engine.plugins.keepSettings(of: slots, in: store))
        }
        // A control moved in a plugin's own interface: the learn target while learning, else written.
        engine.plugins.onParameterMoved = { [weak writer, weak midi] address, position, phase in
            if let midi, midi.isLearning {
                midi.choose(address)
            } else {
                writer?.pluginMoved(address, to: position, phase: phase)
            }
        }
    }

    var body: some SwiftUI.Scene {
        WindowGroup {
            StudioScreen()
                .environment(store)
                .environment(engine)
                .environment(documents)
                .environment(recording)
                .environment(watchTransport)
                .environment(plugins)
                .environment(midi)
                .environment(writer)
                .environment(comparisons)
                .environment(strap)
                .environment(camera)
                .environment(health)
                .environment(phoneMotion)
                .environment(connections)
                .preferredColorScheme(.dark)
                // The system's own controls — a sheet's Done, a menu's checkmark, a segmented
                // picker, an alert — take the bio-green accent instead of the system blue, so
                // nothing on screen speaks in a second colour.
                .tint(Theme.Color.accent)
                .task {
                    documents.restore()
                    // Before the engine starts, so no sync loads a plugin of another maker first.
                    if documents.startsSafe { engine.plugins.holdPlugins() }
                    engine.hasRecordingIntent = { [weak recording] in recording?.isRecording == true }
                    engine.installLockScreen()
                    engine.start()
                    watchTransport.startIfEnabled()
                    midi.start()
                    launchpad.start()
                    engine.clock.start()
                    engine.timecode.begin()
                    engine.timecodeChase.begin()
                }
                // A song opened that equals the one before changes no value above, only this.
                .onChange(of: store.documentGeneration) { phoneMotion.songChanged(store) }
                .onChange(of: store.project) { _, project in
                    phoneMotion.songChanged(store)
                    documents.projectChanged()
                    midi.projectChanged(project)
                    Task {
                        await recording.trackRemoved(from: project)
                        await recording.inputFollowsSong()
                    }
                }
                // A song tapped in Files or received by AirDrop (E4); a take running in the open
                // song lands in it first.
                .onOpenURL { url in
                    Task {
                        await recording.finishTakes()
                        documents.openIncoming(url)
                    }
                }
        }
        .onChange(of: scenePhase) { old, phase in
            switch phase {
            case .active:
                DiagnosticLog.app.note("app: active")
                StudioIdleTimer.becameActive()
                engine.enterForeground()
                documents.sceneEntered()
            case .background:
                DiagnosticLog.app.note("app: background")
                phoneMotion.finishMotionTake()
                phoneMotion.releaseHand()
                engine.enterBackground()
                documents.sceneLeft()
            case .inactive:
                DiagnosticLog.app.note("app: inactive")
                documents.sceneInactive(fromActive: old == .active)
            default: break
            }
            guard phase != .active else { return }
            // Plugins keep their settings to themselves until asked; ask before writing the song.
            engine.plugins.store(into: store)
            documents.saveNow()
        }
    }
}

extension Project {
    /// A new project opens as a starter (`StarterProject` in Core, pinned by its golden), so the
    /// first thing a musician sees is a place to play, not an empty screen. Its commands cannot
    /// fail on a new song; if one ever did, the song would open empty instead of stopping.
    static func starter(_ kind: StarterProject = .empty) -> Project {
        (try? kind.project()) ?? Project(name: "New Song")
    }
}
