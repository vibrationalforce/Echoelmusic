import EchoelCore
import EchoelEngine
import SwiftUI
import UniformTypeIdentifiers

/// The root surface: transport on top, tracks below. Every edit goes through the store as a
/// command, so every edit is undoable — the transport's Undo/Redo show that from day one.
struct StudioView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(DocumentController.self) private var documents
    @Environment(HeartRateStrap.self) private var strap
    @Environment(CameraPulseSource.self) private var camera
    @Environment(MIDIInput.self) private var midi
    @Environment(RecordController.self) private var recording

    /// The Connections module (wave W4), the app's one: this window reports its phase to it, and
    /// the rig is let go only when the last window leaves the foreground (Q2).
    @Environment(ConnectionsController.self) private var connections

    @State private var router = StudioRouter()
    /// This window, as the connections know it.
    @State private var sceneID = UUID()
    /// This window's phase (a view reads its own scene's, not the app's).
    @Environment(\.scenePhase) private var scenePhase
    /// The view this window was left on (`surfaceKey`). iOS keeps it with the window and drops it
    /// when the window is closed or the app is swiped away in the app switcher, so a new window and
    /// a launch after such a quit start without one.
    @SceneStorage(StudioView.surfaceKey) private var windowSurface: Surface?
    /// The view last chosen in any window of this device (`lastSurfaceKey`): where a window without
    /// a view of its own opens. Tracks until one is chosen.
    @AppStorage(StudioView.lastSurfaceKey) private var lastSurface: Surface = .tracks
    @SceneStorage("studio.arrangeOnly") private var arrangeOnly = false
    /// The chosen surface and Arrange Only belong to the window, never to the song. A tap sets
    /// both, so a window reopens on the view it was left on, and the app, after a quit, on the last
    /// one chosen. A window takes the device's last as its own when it appears (`onAppear`), so on
    /// an iPad one window's choice never moves another's.
    private var surface: Surface {
        get { windowSurface ?? lastSurface }
        nonmutating set {
            windowSurface = newValue
            lastSurface = newValue
        }
    }
    /// The keys and pads under the surface; on by default so the phone alone makes sound.
    @AppStorage(PlayKeysView.shownKey) private var showsKeys = true
    // Keep mixer rails clear on entry without changing the other surfaces' preference.
    @State private var mixerFieldVisible = false
    @AppStorage(FieldWindow.shownKey) private var showsFieldWindow = true
    private var fieldWindow: Binding<Bool> { surface == .mixer ? $mixerFieldVisible : $showsFieldWindow }
    @State private var fieldFullscreen = false
    /// The song's video as a small window (wave W7); on by default while the song has video.
    @AppStorage(VideoWindow.shownKey) private var showsVideoWindow = true
    /// Cycle Tones' switches in this window (`CycleTonesSurface.categoryKey`, `.lookKey`): the Field
    /// window rests only while the sky fills the view. They change only when tapped (Law 6).
    @SceneStorage(CycleTonesSurface.categoryKey) private var cycleCategory: CycleTonesSurface.Category = .planets
    @SceneStorage(CycleTonesSurface.lookKey) private var cycleLook: CycleTonesSurface.Look = .list
    /// The live stream (W14); off until Go Live on its page. Owned here so a stream outlives the page.
    @State private var streaming = StreamingController()
    /// The jam (W16); off until the musician hosts or joins one on its page. Owned here so a jam
    /// keeps its clock while the page is closed.
    @State private var jam = JamSession()
    /// The tempo lock, Fixed or Flow (W12); owned here so Flow goes on while another view is open.
    @State private var flow = FlowController()
    /// The hits of the song's video files (CUT): found once per file, shown and snapped to in Arrange.
    @State private var videoHits = VideoHits()

    /// Where a window keeps its chosen view, and where the device keeps the last one chosen
    /// (conveniences, never part of a song).
    nonisolated static let surfaceKey = "studio.surface"
    nonisolated static let lastSurfaceKey = "studio.lastSurface"

    /// A view of the bar at the bottom. Its raw value is what a window and the device remember
    /// (`surfaceKey`, `lastSurfaceKey`): keep each one, or a window left on that view opens on
    /// Tracks once.
    enum Surface: String, Hashable {
        case instrument, tracks, arrange, session, mixer, field, cycles

        /// Its name on the bar of views, and the name of its area for VoiceOver.
        var title: String {
            switch self {
            case .instrument: "Instrument"
            case .tracks: "Tracks"
            case .arrange: "Arrange"
            case .session: "Session"
            case .mixer: "Mixer"
            case .field: "Field"
            case .cycles: "Cycle Tones"
            }
        }

        /// Its symbol on the bar of views, above the word.
        var symbol: String {
            switch self {
            case .instrument: "pianokeys"
            case .tracks: "list.bullet"
            case .arrange: "rectangle.split.3x1"
            case .session: "square.grid.3x3"
            case .mixer: "slider.vertical.3"
            case .field: "circle.hexagongrid"
            case .cycles: "moon.stars"
            }
        }

        /// Whether the keys belong under this view: where notes are played or written. The mixer,
        /// the Field and Cycle Tones keep their whole height — under the keys a phone left the mixer
        /// about 350 points for a strip that wants 520.
        var takesKeys: Bool {
            switch self {
            case .instrument, .tracks, .arrange, .session: true
            case .mixer, .field, .cycles: false
            }
        }

        /// What the Keys switch does under this view. Under Tracks, Arrange and Session it decides;
        /// the Instrument always has its keys, and the mixer, the Field and Cycle Tones never do — there
        /// the switch is dimmed, so it does not look on over a view that shows no keys.
        var keysSwitch: KeysSwitch {
            switch self {
            case .instrument: .alwaysShown
            case .tracks, .arrange, .session: .decides
            case .mixer, .field, .cycles: .neverShown
            }
        }

        /// The view as Learn and the diagnostics log name it (`StudioPlace.shownEvent`).
        var place: StudioPlace {
            switch self {
            case .instrument: .instrument
            case .tracks: .tracks
            case .arrange: .arrange
            case .session: .session
            case .mixer: .mixer
            case .field: .field
            case .cycles: .cycleTones
            }
        }
    }

    /// What the transport's Keys switch does under the chosen view (`Surface.keysSwitch`).
    enum KeysSwitch {
        case decides, alwaysShown, neverShown
    }

    var body: some View {
        @Bindable var router = router
        ZStack {
            studio
                // Keep the studio mounted without drawing through the Field (device video
                // 10021) or letting a touch play a key on the hidden surface.
                .opacity(fieldFullscreen ? 0 : 1)
                .allowsHitTesting(!fieldFullscreen)
                .accessibilityHidden(fieldFullscreen)
            if fieldFullscreen {
                FieldFullscreen(close: { closeFieldFullscreen() })
                    .zIndex(1)
            }
        }
        // VoiceOver's Magic Tap, a two-finger double tap wherever the focus is, does what Play does.
        .accessibilityAction(.magicTap) { PlayStopKey.press(engine: engine, recording: recording, jam: jam) }
        .sheet(item: $router.sheet, onDismiss: { router.sheetClosed() }) { sheet in
            sheetContent(sheet)
        }
        .background { LinkClockLifecycle() }
        .environment(router)
        .environment(streaming)
        .environment(jam)
        .environment(flow)
        .environment(videoHits)
        .background(Theme.Color.background)
        .onAppear {
            // A new window keeps the device's last choice unless opening the example.
            if windowSurface == nil {
                windowSurface = arrangeOnly ? .arrange : documents.sessionStart == nil ? lastSurface : .session
            }
            // A stem export asked for by Siri or Shortcuts comes up in the share sheet (PRO-W1).
            StudioIntentBridge.shared.share = { [weak router = self.router] url in router?.share(url) }
            engine.setSamples(documents.samples)
            engine.update(store.project)
            streaming.picturesPaused = scenePhase == .background
            connections.scene(sceneID, is: ScenePresence.Phase(scenePhase))
            jam.attach(engine: engine, store: store, midi: midi)
            flow.attach(engine: engine, store: store, strap: strap, camera: camera, midi: midi, jam: jam,
                        connections: connections)
        }
        .onChange(of: store.project) { _, project in engine.update(project) }
        // The view shown goes to the diagnostics log once when the window appears and once per
        // change, in fixed words, so the report can say where an edit was refused.
        .onChange(of: surface, initial: true) { _, shown in
            guard let event = shown.place.shownEvent else { return }
            DiagnosticLog.app.note(event)
        }
        // Another song: Play starts and Stop returns at its bar 1, not at the last song's cue.
        .onChange(of: store.documentGeneration) {
            engine.mpe.stopOriginal()
            engine.mpe.stopLiveThru()
            engine.forgetCue()
            if documents.sessionStart != nil && !arrangeOnly { windowSurface = .session }
            engine.setLoopRegion(nil)
            router.songChanged()
        }
        .onChange(of: documents.mediaRevision) { engine.setSamples(documents.samples) }
        .onChange(of: engine.isPlaying) { _, playing in
            if playing { engine.mpe.stopOriginal() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                engine.mpe.stopOriginal()
                engine.mpe.stopLiveThru()
            }
            streaming.picturesPaused = phase == .background
            connections.scene(sceneID, is: ScenePresence.Phase(phase))
        }
        .onDisappear { connections.sceneLeft(sceneID) }
    }

    /// Four named areas, so VoiceOver's Containers rotor reaches each in one swipe and says where
    /// it is (W18, m17): the transport, the chosen view, the keys, the bar of views.
    private var studio: some View {
        VStack(spacing: 0) {
            studioTransport
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Transport")
                // Return, comma and period: the locate keys, which have no button of their own.
                .background { LocateKeys() }
            ListeningNote()
            RenderLoadLine()
            Divider().overlay(Theme.Color.border)
            ZStack(alignment: .bottomTrailing) {
                surfaceView
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(surface.title)
                if !arrangeOnly, showsVideoWindow, hasVideo, !fieldFullscreen {
                    VideoWindow(close: { showsVideoWindow = false })
                        .padding(Theme.Space.m)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .transition(.opacity)
                }
                // One picture at a time: the window rests while the Field, the Instrument (which
                // shows it) or the sky of Cycle Tones is the view, or the Field fills the screen.
                if !arrangeOnly, fieldWindow.wrappedValue, surface != .field, surface != .instrument,
                   !(surface == .cycles && CycleTonesSurface.showsSky(category: cycleCategory, look: cycleLook)),
                   !fieldFullscreen {
                    // The video window holds the bottom leading corner while it shows.
                    FieldWindowDock(expand: { openFieldFullscreen() }, close: { fieldWindow.wrappedValue = false },
                                    taken: showsVideoWindow && hasVideo ? .bottomLeading : nil)
                        .transition(.opacity)
                }
                // `isOn` changes only at Go Live and Stop; the clock ticks in the badge.
                if streaming.isOn {
                    StreamLiveBadge(open: { router.sheet = .streaming })
                        .padding(Theme.Space.m)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            }
            .contentShape(.interaction, Rectangle()) // Keep editor gestures inside its layout.
            if surface == .instrument || (showsKeys && surface.takesKeys) {
                Divider().overlay(Theme.Color.border)
                PlayKeysView()
                    .disabled(scenePhase != .active || fieldFullscreen || router.sheet != nil)
                    .contentShape(.interaction, Rectangle())
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Keys")
            }
        }
        // Reserve the bar outside the editor and pads, above the number pad when open.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SurfaceBar(selection: Binding<Surface>(get: { surface }, set: { surface = $0 }),
                       arrangeOnly: $arrangeOnly, focusArrangement: { self.focusArrangement() })
                .fixedSize(horizontal: false, vertical: true)
        }
        .numberPadHost()
    }

    private var studioTransport: TransportBar {
        let showArrangement: (() -> Void)?
        if arrangeOnly { showArrangement = nil }
        else { showArrangement = { self.focusArrangement() } }
        return TransportBar(keysSwitch: surface.keysSwitch,
                            showsMixerCameraHelp: surface == .mixer,
                            fieldWindowOverride: fieldWindow,
                            chooseClickSound: { router.sheet = .clickSound },
                            focusArrangement: showArrangement)

    }

    // A window-local action shared by the song menu, long press and VoiceOver.
    private func focusArrangement() {
        surface = .arrange
        arrangeOnly = true
    }

    @ViewBuilder private func sheetContent(_ sheet: StudioSheet) -> some View {
        switch sheet {
        case let .mpePoints(track, clip): MPEPointEditor(track: track, clip: clip)
        case .clipEditor(let track): ClipEditorView(trackID: track)
        case let .clip(track, clip): ClipEditorView(trackID: track, clipID: clip)
        case .share(let url): ShareSheet(url: url).ignoresSafeArea()
        case .spatialObject(let track): SpatialObjectView(track: track)
        case .mappingPresets(let track): MappingPresetView(track: track)
        case .effects(let track): EffectsView(owner: .track(track))
        case .masterEffects: EffectsView(owner: .master)
        case .store: StoreView()
        case .agent: AgentView()
        case .about: AboutView()
        case .learn: LearnView()
        case .report: ReportView()
        case .tempoCalculator: TempoCalculatorView()
        case .styles: StyleView()
        case .score: ScoreView()
        case .film: FilmView()
        case .keyFinder: KeyFinderView()
        case .idea: IdeaView()
        case .genesis: GenesisView()
        case .renameSong: RenameSongView()
        case .rename(let target): RenameView(target: target)
        case .streaming: StreamingView()
        case .webReader:
            NavigationStack {
                StudioBrowserView()
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { router.sheet = nil }
                        }
                    }
            }
        case .connections: ConnectionsView()
        case .lightShow: LightShowSheet()
        case .jam: JamView()
        case .liveSet: LiveSetView()
        case .linkClock: LinkClockSheet()
        case let .regionEdit(track, region): RegionEditView(trackID: track, regionID: region)
        case let .regionColor(track, region): RegionColorView(trackID: track, regionID: region)
        case let .convertToMIDI(track, region): ConvertToMIDIView(trackID: track, regionID: region)
        case let .regionBake(track, region): RegionBakeView(trackID: track, regionID: region)
        case let .transcribe(track, region): TranscribeView(trackID: track, regionID: region)
        case .subtitles: SubtitlesView()
        case .browser: MediaBrowserView()
        case .outputOffset: OutputOffsetView()
        case .loopPoints(let clip): LoopPointsView(clipID: clip)
        case let .importAudio(track, start):
            AudioFilePicker(pick: { url in
                guard router.takesPick(sheet) else { return }
                Task { await documents.importAudio(url, placingOn: track, at: start) }
            }, cancel: { router.sheet = nil })
            .ignoresSafeArea()
        case let .importVideoFromPhotos(track, start):
            VideoLibraryPicker(pick: { url in
                guard router.takesPick(sheet) else {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                let song = store.documentGeneration
                Task {
                    await documents.importVideo(url, onto: track, at: start, for: song)
                    try? FileManager.default.removeItem(at: url)
                }
            }, cancel: { router.sheet = nil })
            .ignoresSafeArea()
        case let .importVideoFromFiles(track, start):
            AudioFilePicker(pick: { url in
                guard router.takesPick(sheet) else { return }
                let song = store.documentGeneration
                Task { await documents.importVideo(url, onto: track, at: start, for: song) }
            }, cancel: { router.sheet = nil }, types: [.movie])
            .ignoresSafeArea()
        case .cameraTake(let track): CameraTakeView(track: track)
        case .exportVideo: VideoExportView()
        case .exportIAMF: IAMFExportView()
        case .cameraPulseHelp: CameraPulseHelpView()
        case .clickSound:
            AudioFilePicker(pick: { url in
                router.sheet = nil
                engine.chooseClickSound(url)
            }, cancel: { router.sheet = nil })
            .ignoresSafeArea()
        case .importEarlierTake: EarlierTakeImportView()
        case .importMIDI:
            AudioFilePicker(pick: { url in
                guard router.takesPick(sheet) else { return }
                documents.importMIDI(url)
            }, cancel: { router.sheet = nil }, types: [.midi])
            .ignoresSafeArea()
        case let .importClip(track, scene):
            AudioFilePicker(pick: { url in
                guard router.takesPick(sheet) else { return }
                Task { await documents.importAudioClip(url, onto: track, scene: scene) }
            }, cancel: { router.sheet = nil })
            .ignoresSafeArea()
        }
    }

    /// Whether the song has a picture to show: a video track with a part on it. Changes only with
    /// an edit, never with the clock.
    private var hasVideo: Bool {
        store.project.tracks.contains { $0.kind == .video && !$0.regions.isEmpty }
    }

    /// The chosen view. While the Field fills the screen its own view rests, so the GPU draws one
    /// picture, not two.
    @ViewBuilder private var surfaceView: some View {
        switch surface {
        case .instrument:
            // The heart of Echoel (W12): the Field, the pulse, the Body Voice, the tempo lock.
            InstrumentSurface(showsField: !fieldFullscreen, expand: { openFieldFullscreen() })
        case .tracks: TrackListView { router.sheet = .clipEditor($0) }
        case .arrange:
            ArrangeView(open: { router.sheet = .clip($0, $1) },
                        importAudio: { track, tick in
                            router.sheet = store.project.track(track)?.kind == .video
                                ? .importVideoFromPhotos(track, tick) : .importAudio(track, tick)
                        })
        case .session:
            SessionView(open: { router.sheet = .clip($0, $1) }, importClip: { router.sheet = .importClip($0, $1) })
        case .mixer: MixerView()
        case .field:
            if fieldFullscreen {
                Theme.Color.background
            } else {
                FieldSurface(expand: { openFieldFullscreen() })
            }
        case .cycles:
            // Tones from the planets' cycles (as a list, or as the sky drawn from the star table,
            // place, time and the phone's attitude, Sky S2), from the lines of hydrogen and everyday
            // molecules, and from the musician's own pulse, taken by a gesture (Body, `BodyTones`)
            // (founder 2026-11-15: in place of the Sky).
            CycleTonesSurface()
        }
    }

    private func openFieldFullscreen() {
        // At once, without a cross-fade: the fade was where the studio showed through.
        fieldFullscreen = true
    }

    private func closeFieldFullscreen() {
        fieldFullscreen = false
    }
}

/// Play/Stop, tempo, click, undo/redo. Reads only cold state (tempo, flags), never the
/// playhead, so an open menu elsewhere is never rebuilt by the clock: the song position beside
/// Play is its own leaf (`PositionReadout`).
struct TransportBar: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(DocumentController.self) private var documents
    @Environment(RecordController.self) private var recording
    @Environment(MIDIInput.self) private var midi
    @Environment(ParameterWriter.self) private var writer
    @Environment(StudioRouter.self) private var router
    @Environment(JamSession.self) private var jam: JamSession?
    /// Off at every launch, as the engine's click (2026-11-19).
    @State private var clickOn = false
    @AppStorage(PlayKeysView.shownKey) private var showsKeys = true
    @AppStorage(FieldWindow.shownKey) private var showsFieldWindow = true
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// What the Keys switch does under the chosen view; dimmed where the view settles it.
    var keysSwitch = StudioView.KeysSwitch.decides
    /// A camera cue cannot move the mixer rails. Pull up its full text from the pulse control instead.
    var showsMixerCameraHelp = false
    var fieldWindowOverride: Binding<Bool>? = nil
    var chooseClickSound: () -> Void = {}
    var focusArrangement: (() -> Void)? = nil
    private var fieldWindow: Binding<Bool> { fieldWindowOverride ?? $showsFieldWindow }
    /// The Keys switch as VoiceOver says it: its state where it decides, the reason where it does not.
    private var keysValue: String {
        switch keysSwitch {
        case .decides: showsKeys ? "Shown" : "Hidden"
        case .alwaysShown: "Always shown on this view"
        case .neverShown: "Not shown on this view"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Every control in sight, nothing clipped, no sideways scroll (device video 10021) —
            // and on a phone in portrait at most two rows (founder round 2). The bar is two units
            // and a quiet header (2026-11-12; the tiled bar of build 10074 read as seven loose
            // boxes): the deck (Play, Record, Loop) and the display (position, tempo, Tap), each
            // inside one outline, both rows on the same two edges. The first shape that fits:
            // one row with every switch (iPad, wide landscape); on a phone in landscape one row
            // with the switches in More; the song row over the deck, the display and the
            // switches; the phone's two rows, where the position takes what the row leaves so
            // the display ends on the right edge under More; three rows at large text.
            // Every width the choice measures is a fixed frame, so neither the playhead, the
            // tempo nor a pulse word can move the bar between shapes.
            Group {
                if verticalSizeClass == .compact {
                    ViewThatFits(in: .horizontal) {
                        oneRow
                        oneRowWithMore
                        twoRowsWithSwitches
                        twoRowsCompactDisplay
                        phoneRows
                        threeRows
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        oneRow
                        twoRowsWithSwitches
                        twoRowsCompactDisplay
                        phoneRows
                        threeRows
                    }
                }
            }
            .padding(.horizontal, Theme.Space.m)
            .frame(minHeight: Theme.Size.transportHeight)
            // Under the controls, not over them: laid over the strip, a message of two or three
            // lines covered Play and Record and took their taps (review 2026-10-21). They start on
            // the bar's left edge, as its rows do.
            status
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Space.m)
        }
        .dynamicTypeSize(...Theme.Accessibility.denseStripLimit)
        .background(Theme.Color.surface)
    }

    /// iPad and wide landscape: the song, the deck, the display with its steps, the switches, the
    /// pulse in words, Undo and Redo. The song owns the slack, so its name truncates last.
    private var oneRow: some View {
        HStack(spacing: 0) {
            songMenu
            deck(stretches: false)
                .padding(.leading, Theme.Space.m)
            display(.large, steps: true, fills: false)
                .padding(.leading, Theme.Space.s)
            switchesGroup
                .padding(.leading, Theme.Space.m)
            PulseReading(showsWords: true, showsCameraHelp: showsMixerCameraHelp)
            editGroup(more: false)
        }
        .padding(.vertical, Theme.Space.xs)
    }

    /// A phone in landscape: one row, the switches in More, the pulse as a number or a dash.
    private var oneRowWithMore: some View {
        HStack(spacing: 0) {
            songMenu
            deck(stretches: false)
                .padding(.leading, Theme.Space.m)
            display(.regular, steps: false, fills: false)
                .padding(.leading, Theme.Space.s)
            PulseReading(showsWords: false, showsCameraHelp: showsMixerCameraHelp)
            editGroup(more: true)
        }
        .padding(.vertical, Theme.Space.xs)
    }

    /// The song row over the deck, the display with its steps and the switches.
    private var twoRowsWithSwitches: some View {
        VStack(spacing: Theme.Space.s) {
            songRow(more: false)
            HStack(spacing: 0) {
                deck(stretches: false)
                display(.large, steps: true, fills: false)
                    .padding(.leading, Theme.Space.s)
                Spacer(minLength: Theme.Space.m)
                switchesGroup
            }
        }
        .padding(.bottom, Theme.Space.s)
    }

    /// Between a phone and a tablet (iPad mini in portrait, a small phone in landscape with the
    /// pulse): the switches stay in sight beside a display of fixed width, instead of the position
    /// stretching across the row.
    private var twoRowsCompactDisplay: some View {
        VStack(spacing: Theme.Space.s) {
            songRow(more: false)
            HStack(spacing: 0) {
                deck(stretches: false)
                display(.regular, steps: false, fills: false)
                    .padding(.leading, Theme.Space.s)
                Spacer(minLength: Theme.Space.m)
                switchesGroup
            }
        }
        .padding(.bottom, Theme.Space.s)
    }

    /// The phone in portrait: the song row with More, then the deck and the display, which ends on
    /// the right edge under More.
    private var phoneRows: some View {
        VStack(spacing: Theme.Space.s) {
            songRow(more: true)
            HStack(spacing: Theme.Space.s) {
                deck(stretches: false)
                display(.regular, steps: false, fills: true)
            }
        }
        .padding(.bottom, Theme.Space.s)
    }

    /// Large text on a narrow phone: the song row, the deck from edge to edge, the display under it.
    private var threeRows: some View {
        VStack(spacing: Theme.Space.s) {
            songRow(more: true)
            deck(stretches: true)
            display(.regular, steps: false, fills: true)
        }
        .padding(.bottom, Theme.Space.s)
    }

    /// The song and its menu, the pulse while a body source is on, Undo and Redo (and More). The
    /// song owns the row's slack, so the pulse and the edit keys end on the right edge.
    private func songRow(more: Bool) -> some View {
        HStack(spacing: 0) {
            songMenu
            PulseReading(showsWords: !more, showsCameraHelp: showsMixerCameraHelp)
            editGroup(more: more)
        }
    }

    /// The song's menu as the row's one flexible part: no Spacer beside it, so its name keeps the
    /// room the row has and truncates only when the row has none. The slack is not a tap target.
    private var songMenu: some View {
        SongMenu(focusArrangement: focusArrangement)
            // Measured at one width whatever the song is called, so a name never picks the shape.
            .frame(idealWidth: Theme.Size.songMenuIdeal, maxWidth: .infinity, alignment: .leading)
    }

    /// Assistant, Undo, Redo and, where the switches have no room, More.
    private func editGroup(more: Bool) -> some View {
        HStack(spacing: 0) {
            // Every transport layout has this entry; it never depends on model availability.
            Button("AI") { router.sheet = .agent }
                .buttonStyle(BarQuietStyle())
                .accessibilityLabel("EchoelAI")
                .accessibilityHint("Choose a task in EchoelAI.")
                .accessibilityIdentifier("studio.echoelAI")

            Button { engine.undo(in: store) } label: { Image(systemName: "arrow.uturn.backward") }
                .buttonStyle(BarQuietStyle())
                .shortcut(.undo)
                .disabled(!store.canUndo)
                .accessibilityLabel(engine.undoLabel(in: store))

            Button { store.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .buttonStyle(BarQuietStyle())
                .shortcut(.redo)
                .disabled(!store.canRedo)
                .accessibilityLabel(store.redoTitle.map { "Redo \($0)" } ?? "Redo")
            if more { moreMenu }
        }
    }

    /// The switches a phone has no room for: click, MIDI Learn, keys, Field window, automation
    /// writing. The button lights while learning or writing is on, red while writing, so a
    /// state that changes what a touch does is never hidden behind the menu.
    private var moreMenu: some View {
        Menu {
            Toggle(isOn: Binding(get: { clickOn }, set: { clickOn = $0; engine.setClickEnabled($0) })) {
                Label("Click", systemImage: "metronome")
            }
            clickLevelPicker
            clickSoundMenu
            countInPicker
            Toggle(isOn: Binding(get: { midi.isLearning }, set: { midi.setLearning($0) })) {
                Label("MIDI Learn", systemImage: "slider.horizontal.2.square")
            }
            Toggle(isOn: $showsKeys) {
                Label("Keys", systemImage: "pianokeys")
            }
            .disabled(keysSwitch != .decides)
            Toggle(isOn: fieldWindow) {
                Label("Field Window", systemImage: "rectangle.inset.bottomright.filled")
            }
            Toggle(isOn: Binding(get: { writer.isWriting }, set: { writer.setWriting($0) })) {
                Label("Write Automation", systemImage: "pencil.line")
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(BarQuietStyle(isActive: writer.isWriting || midi.isLearning,
                                   fill: writer.isWriting ? .recording : .chosen))
        .accessibilityLabel("More")
        .accessibilityValue(writer.isWriting ? "Writing automation" : midi.isLearning ? "MIDI Learn on" : "")
    }

    /// A jam start waits for its bar line, the host's or a guest's: Stop calls it off.
    private var countsIn: Bool { PlayStopKey.waits(engine: engine, jam: jam) }

    /// Play, Record and Loop: the deck, one outline in every layout. With phones in a jam this
    /// phone hosts, Play waits for the jam's next bar line, so everyone starts together.
    /// `stretches` shares a row's width between the three (the three-row bar).
    private func deck(stretches: Bool) -> some View {
        BarGroup {
            Button {
                PlayStopKey.press(engine: engine, recording: recording, jam: jam)
            } label: {
                Image(systemName: engine.isStalled ? "arrow.clockwise" : engine.isPlaying || countsIn ? "stop.fill" : "play.fill")
            }
            // Playing is a signal, not a choice: the glyph turns green on the plain key.
            .buttonStyle(BarCellStyle(signal: playSignal, width: stretches ? .stretch : .key(Theme.Size.playKey)))
            .shortcut(.playStop)
            .accessibilityLabel(engine.isStalled ? "Restart Audio" : engine.isPlaying || countsIn ? "Stop" : "Play")
            .accessibilityValue(countsIn ? "Starts on the next bar" : "")
            // When audio could not start, this is the way to try again (ultra-audit R1).
            .disabled(!engine.isRunning && !engine.isStalled)

            RecordButton(width: stretches ? .stretch : .touch)
                .shortcut(.record)

            Button {
                guard TimelineGeometry.mayLocate(recording: recording.isRecording, exporting: documents.isExporting) else { return }
                engine.setLoopsSong(!engine.loopsSong)
            } label: { Image(systemName: "repeat") }
                .disabled(recording.isRecording || documents.isExporting)
                .buttonStyle(BarCellStyle(isActive: engine.loopsSong, width: stretches ? .stretch : .touch))
                .shortcut(.loop)
                .accessibilityLabel("Loop")
                .accessibilityValue(engine.loopsSong ? (engine.timecodeRuns ? "On, resting while timecode runs" : "On") : "Off")
                .accessibilityHint("Repeats the selected bars or the whole song. Edit the range in Arrange.")
        }
    }

    /// Play's glyph: amber while audio must be restarted, green while the song plays. A jam start
    /// that waits for its bar is not heard yet, so its Stop stays plain.
    private var playSignal: BarCellStyle.Signal {
        if engine.isStalled { return .attention }
        return engine.isPlaying ? .running : .plain
    }

    /// The position and the tempo with Tap (and − + where there is room): the display, one outline
    /// read like one instrument's readout. `fills` lets the position take what the row leaves.
    private func display(_ numerals: BarNumerals, steps: Bool, fills: Bool) -> some View {
        BarGroup {
            PositionReadout(numerals: numerals, fills: fills)
            TempoField(showsSteps: steps, numerals: numerals)
        }
    }

    /// How loud the click and the count-in play, quiet to start; a setting of this device.
    private var clickLevelPicker: some View {
        Picker(selection: Binding(get: { engine.clickLevelDB }, set: { engine.setClickLevel(decibels: $0) })) {
            ForEach(ClickLevel.choices, id: \.self) { level in
                Text(ClickLevel.title(level)).tag(level)
            }
        } label: {
            Label("Click Level", systemImage: "speaker.wave.1")
        }
    }

    /// The click's sound: the built-in one or a file of the musician's, kept on this device.
    private var clickSoundMenu: some View {
        Menu {
            Button {
                engine.useBuiltInClick()
            } label: {
                if engine.clickSoundName == nil { Label("Built-in Click", systemImage: "checkmark") } else { Text("Built-in Click") }
            }
            if let name = engine.clickSoundName {
                Label(name, systemImage: "checkmark")
            }
            Button("Choose Sound…") { chooseClickSound() }
        } label: {
            Label("Click Sound", systemImage: "waveform")
        }
        .accessibilityValue(engine.clickSoundName ?? "Built-in click")
    }

    /// Off, one or two bars of click before Record starts a stopped song; a setting of this device.
    private var countInPicker: some View {
        Picker(selection: Binding(get: { engine.countInLength }, set: { engine.setCountInLength($0) })) {
            ForEach(CountIn.Length.allCases, id: \.self) { length in
                Text(length.title).tag(length)
            }
        } label: {
            Label("Count-in", systemImage: "metronome")
        }
    }

    /// The switches: click, MIDI Learn, keys, Field window, automation writing — one outline, each
    /// lit on its own.
    private var switchesGroup: some View {
        BarGroup {
            Button {
                clickOn.toggle()
                engine.setClickEnabled(clickOn)
            } label: {
                Image(systemName: "metronome")
            }
            .buttonStyle(BarCellStyle(isActive: clickOn))
            // Held: how many bars Record counts in before a stopped song starts. The lifted
            // preview is the key, not the group around it.
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: Theme.Radius.small))
            .contextMenu {
                clickLevelPicker
                clickSoundMenu
                countInPicker
            }
            .accessibilityLabel("Click")
            .accessibilityValue(clickOn ? "On, " + ClickLevel.title(engine.clickLevelDB) : "Off")
            .accessibilityHint("Touch and hold to choose the click's level, its sound and the count-in before Record.")

            MIDILearnButton()

            Button { showsKeys.toggle() } label: { Image(systemName: "pianokeys") }
                .buttonStyle(BarCellStyle(isActive: showsKeys && keysSwitch == .decides))
                .disabled(keysSwitch != .decides)
                .accessibilityLabel("Keys")
                .accessibilityValue(keysValue)
                .accessibilityHint("Shows keys and pads that play the live track.")

            // The Field as a small window over the other views (wave W3).
            Button { fieldWindow.wrappedValue.toggle() } label: { Image(systemName: "rectangle.inset.bottomright.filled") }
                .buttonStyle(BarCellStyle(isActive: fieldWindow.wrappedValue))
                .accessibilityLabel("Field Window")
                .accessibilityValue(fieldWindow.wrappedValue ? "Shown" : "Hidden")
                .accessibilityHint("Shows the Field as a small window over the other views.")

            // Automation writing, said in a word: a lone "A" was not understood (device video 10021).
            Button { writer.setWriting(!writer.isWriting) } label: {
                Label("Write", systemImage: "pencil.line")
                    .labelStyle(.titleAndIcon)
                    .font(Theme.Font.label)
            }
            .buttonStyle(BarCellStyle(isActive: writer.isWriting, fill: .recording, padsLabel: true))
            .accessibilityLabel("Write Automation")
            .accessibilityValue(writer.isWriting ? "On" : "Off")
            .accessibilityHint("While playing, moving a control writes it into the song.")
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Work that is not on the disk: nothing else on this strip hides it, MIDI Learn included.
            if let unsaved = documents.saveError {
                Text(unsaved)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.record)
                    .padding(.bottom, Theme.Space.xxs)
            }
            // The menu closed and the export may first wait for the song's audio to decode: without
            // this line nothing on screen said anything was under way (review 2026-10-22).
            if documents.isExporting {
                Text(documents.exportProgress ?? Self.exporting)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .padding(.bottom, Theme.Space.xxs)
            }
            // The learn banner leads the strip and hides nothing under it: a message raised while
            // learning is as true as one raised before (round 4, C4).
            if midi.isLearning {
                Text(learnLine)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.accent)
                    .padding(.bottom, Theme.Space.xxs)
            }
            // What the fingertip on the camera should do (wave W1); its own leaf, so this strip
            // never observes the camera.
            if !showsMixerCameraHelp { TransportCueLine() }
            // The beats a count-in still clicks before Record's downbeat; its own leaf.
            CountInLine()
            // "Loop Record · take N" while a take is cut into passes; its own leaf.
            LoopRecordLine()
            LiveSetLine()
            MPCClockStatus()
            MIDIInputStatus(detailed: false)
            JamStatusLine()
            messages
        }
        // A line is said as it arrives, wherever VoiceOver is — in a sheet, over the full-screen
        // Field, in another view; `StatusStrip` decides what and how urgently (W18, M7).
        .onChange(of: statusStrip) { old, new in
            if let said = StatusStrip.announcement(from: old, to: new) { Theme.Accessibility.announce(said) }
        }
        // A problem that stood before the strip did: audio that could not start at launch.
        .onAppear {
            if let said = StatusStrip.announcement(from: StatusStrip(), to: statusStrip) {
                Theme.Accessibility.announce(said)
            }
        }
    }

    private static let exporting = "Exporting the song…"

    private var learnLine: String {
        midi.learnTarget == nil
            ? "MIDI Learn: tap a control, or move one in a plugin."
            : "MIDI Learn: move a knob or fader on your device."
    }

    /// The strip's lines as VoiceOver hears of them. Each one changes with an event, never with the
    /// clock — an export's step at most once a stem — so watching them is no hot state (Law 6).
    private var statusStrip: StatusStrip {
        StatusStrip(saveError: documents.saveError,
                    audioError: Self.notices(engine.lastError, midi.inputWarning),
                    documentError: documents.lastError,
                    refusals: documents.refusals,
                    notice: Self.notices(engine.notice, engine.plugins.notice),
                    learning: midi.isLearning ? learnLine : nil,
                    exportStep: documents.isExporting ? (documents.exportProgress ?? Self.exporting) : nil,
                    exportResult: spokenExportResult)
    }

    /// The loudness line of the export just made, as it is said: a comma where the screen has a
    /// middle dot, which VoiceOver would name.
    private var spokenExportResult: String? {
        guard documents.lastExportIsNews, let loudness = documents.lastExportLoudness else { return nil }
        return Self.exportText(loudness, separator: ", ", arrow: " to ")
    }

    /// The audio and the document each say their own message, so one never hides the other
    /// (round 4, C4); a notice only when neither has one. Each line carries its own padding: with
    /// nothing to say, the strip keeps its height.
    private var messages: some View {
        let notice = Self.notices(engine.notice, engine.plugins.notice)
        let quiet = engine.lastError == nil && documents.lastError == nil
        return VStack(alignment: .leading, spacing: 0) {
            if let audio = engine.lastError {
                Text(audio)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.record)
                    .padding(.bottom, Theme.Space.xxs)
                if engine.microphoneDenied { OpenSettingsButton() }
            }
            if let document = documents.lastError {
                Text(document)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.record)
                    .padding(.bottom, Theme.Space.xxs)
            }
            if quiet, let notice {
                Text(notice)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .padding(.bottom, Theme.Space.xxs)
            }
            if let note = documents.launchNote {
                Text(note)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.record)
                    .padding(.bottom, Theme.Space.xxs)
            }
            // A safe start holds plugins of other makers; this is the one door that loads them.
            if engine.plugins.holdsPlugins {
                Button("Load Plugins from Other Makers") { engine.plugins.loadHeldPlugins() }
                    .buttonStyle(ToolButtonStyle())
                    .padding(.bottom, Theme.Space.xxs)
            }
            if let warning = documents.earlierSongsWarning {
                earlierSongsWarning(warning)
            }
            if let note = documents.earlierSongsNote {
                Text(note)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .padding(.bottom, Theme.Space.xxs)
            }
            // The export just made stands under a message; an older one only alone.
            if let loudness = documents.lastExportLoudness,
               documents.lastExportIsNews
                || (quiet && notice == nil && documents.saveError == nil && documents.launchNote == nil
                    && documents.earlierSongsWarning == nil && documents.earlierSongsNote == nil) {
                // Streaming services turn down what is louder than about -14 LUFS and ask for -1 dBTP.
                Text(Self.exportText(loudness))
                    .font(Theme.Font.caption.monospacedDigit())
                    .foregroundStyle(loudness.needsAttention ? Theme.Color.warning : Theme.Color.textSecondary)
                    .padding(.bottom, Theme.Space.xxs)
                if !loudness.sections.isEmpty { sectionsList(loudness.sections) }
            }
        }
    }

    /// What the exported file measures between the song's markers, folded away until asked for.
    private func sectionsList(_ sections: [MixLoudness.SectionReading]) -> some View {
        DisclosureGroup("Sections") {
            VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                    Text(Self.sectionText(section))
                        .font(Theme.Font.caption.monospacedDigit())
                        .foregroundStyle((section.reading.truePeakDBTP ?? -.infinity) > -1
                                         ? Theme.Color.warning : Theme.Color.textSecondary)
                        .accessibilityLabel(Self.sectionText(section, separator: ", "))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(Theme.Font.caption)
        .foregroundStyle(Theme.Color.textSecondary)
        .padding(.bottom, Theme.Space.xxs)
    }

    /// One section's line: "Verse  −14.2 LUFS · −1.3 dBTP"; a stretch that is silent or too short says so.
    static func sectionText(_ section: MixLoudness.SectionReading, separator: String = " · ") -> String {
        let loudness: String
        switch section.reading.integrated {
        case .measured(let value): loudness = NumberText.string(value, decimals: 1, unit: "LUFS")
        case .belowGate: loudness = "silent"
        case .insufficientDuration: loudness = "too short"
        }
        let peak = section.reading.truePeakDBTP.map { NumberText.string($0, decimals: 1, unit: "dBTP") } ?? "silent"
        return section.name + "  " + loudness + separator + peak
    }

    /// Still true after a Play or another song, so it stays until the musician hides it.
    private func earlierSongsWarning(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            Text(text)
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.record)
            Button { documents.hideEarlierSongsWarning() } label: {
                Image(systemName: "xmark")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .frame(minWidth: Theme.Size.touch, minHeight: Theme.Size.touch)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hide This Message")
        }
        .padding(.bottom, Theme.Space.xxs)
    }

    /// Both notices when both stand — a pause and a plugin that came back — so the later one is
    /// not hidden behind the earlier until the next Play clears both (review 2026-10-21).
    static func notices(_ engine: String?, _ plugins: String?) -> String? {
        let standing = [engine, plugins].compactMap { $0 }
        return standing.isEmpty ? nil : standing.joined(separator: " ")
    }

    /// The export's loudness line. At Off the file's reading, as it always was; brought to a
    /// loudness, the mix before and the file after (CUT), how far the limiter took the peaks down,
    /// and — when a mix's peaks held it down, so more gain made it no louder — that it fell short.
    static func exportText(_ report: MixLoudness.Report, separator: String = " · ", arrow: String = " → ") -> String {
        func value(_ number: Double, _ unit: String) -> String {
            number.isFinite ? NumberText.string(number, decimals: 1, unit: unit) : "silent"
        }
        func change(_ before: Double?, _ after: Double, _ unit: String) -> String {
            guard let before, before.isFinite, after.isFinite else { return value(after, unit) }
            return NumberText.string(before, decimals: 1) + arrow + value(after, unit)
        }
        var text = "Last export: " + change(report.before?.integrated, report.integrated, "LUFS")
            + separator + change(report.before?.truePeak, report.truePeak, "dBTP")
        if report.limited >= 0.05 {
            text += separator + "limited by " + NumberText.string(report.limited, decimals: 1, unit: "dB")
        }
        if !report.reachedTarget, report.integrated.isFinite {
            text += " — it could not reach " + report.loudness.title
        }
        text += report.sampleChanges(separator: separator)
        if report.truePeak > -1 { text += " — peaks above −1 dBTP may distort when encoded" }
        return text
    }
}

/// The song position beside the transport as bar.beat.sixteenth ("2.3.1"), in the bars the
/// engine counts. Its own leaf (Law 6): it polls 15 times a second while the song plays, and its
/// timeline is paused while it is stopped, when it reads where the transport rests.
/// A tap while stopped is the second Stop: back to bar 1, and the ruler's cue is forgotten.
private struct PositionReadout: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(ProjectStore.self) private var store
    @Environment(RecordController.self) private var recording
    @Environment(DocumentController.self) private var documents
    /// The bar's numeral style, shared with the tempo beside it.
    var numerals: BarNumerals = .regular
    /// Takes what the row leaves (the phone's rows), never less than the width it is measured at.
    var fills = false
    @ScaledMetric(relativeTo: .headline) private var cellWidth: CGFloat = Theme.Size.positionCell
    @ScaledMetric(relativeTo: .headline) private var idealWidth: CGFloat = Theme.Size.positionIdeal
    @ScaledMetric(relativeTo: .title2) private var largeWidth: CGFloat = Theme.Size.positionCellLarge

    var body: some View {
        // Both read here, outside the timeline: a Stop or a locate redraws the resting position,
        // and the start or end of a take turns the digits red or back.
        let playing = engine.isPlaying
        let resting = Double(engine.restingTick)
        let project = store.project
        let film = project.film.map { (film: $0, map: project.tempoMap) }
        let writing = recording.isRecording
        let width = numerals == .large ? largeWidth : cellWidth
        ForegroundTimeline(.animation(minimumInterval: 1.0 / 15.0, paused: !playing)) { _ in
            let tick = playing ? engine.heardTick(in: project) : resting
            let position = TimelineGeometry.position(atPosition: tick, meter: engine.playedMeterMap(of: project))
            let timecode = film.flatMap { $0.film.timecode(atSeconds: $0.map.seconds(atPosition: tick)) }
            Button { backToStart() } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Text(position.text)
                        .font(numerals.font)
                        .foregroundStyle(writing ? Theme.Color.record : Theme.Color.text)
                        .lineLimit(1)
                        // Only past the widest common position ("999.16.4"), which the cell holds
                        // at full size on every phone: a reading is not the part that gives way.
                        .minimumScaleFactor(0.75)
                    // The film's timecode; without a film an empty unit line, so the position
                    // stands on the tempo's baseline.
                    Text(timecode ?? TempoField.unit(.song))
                        .font(Theme.Font.caption.monospacedDigit())
                        .foregroundStyle(Theme.Color.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .opacity(timecode == nil ? 0 : 1)
                        .accessibilityHidden(true)
                }
                .padding(.leading, Theme.Space.s)
                .padding(.trailing, Theme.Space.xs)
                .frame(minWidth: fills ? Swift.min(idealWidth, Theme.Size.positionIdeal) : width,
                       idealWidth: fills ? idealWidth : width,
                       maxWidth: fills ? .infinity : width, minHeight: Theme.Size.touch, maxHeight: .infinity,
                       alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // The ground outside the plain style, so a press dims the digits and never lets the
            // group's hairline colour show through the cell.
            .background(Theme.Color.surface)
            .accessibilityLabel("Position")
            .accessibilityValue(timecode.map { "\(position.spoken), timecode \($0)" } ?? position.spoken)
            .accessibilityHint(playing ? "" : "Goes back to bar 1.")
        }
    }

    /// Only while stopped — while playing the transport's Stop is the first Stop — and never while
    /// a take records or an export is written.
    private func backToStart() {
        guard !engine.isPlaying,
              TimelineGeometry.mayLocate(recording: recording.isRecording, exporting: documents.isExporting) else { return }
        engine.transportStop()
    }
}

/// Starts a take on the armed track, or ends the one running.
struct RecordButton: View {
    @Environment(RecordController.self) private var recording
    /// The key's width in the deck.
    var width: BarCellStyle.Width = .touch

    var body: some View {
        Button {
            if recording.isRecording {
                Task { await recording.stopRecording() }
            } else {
                recording.record()
            }
        } label: {
            Image(systemName: "record.circle")
        }
        // Red before it records, as in the earlier instrument; the red tile while it does.
        .buttonStyle(BarCellStyle(isActive: recording.isRecording, fill: .recording, signal: .record, width: width))
        .accessibilityLabel(recording.isRecording ? "Stop Recording" : "Record")
        .accessibilityHint(recording.armedTrack == nil ? "Records the track the keys play." : "")
        .disabled(!recording.canRecord)
    }
}

/// The camera's cue under the transport, readable: the label size in the secondary text colour,
/// shown only while the camera measures without a lock — the time a fingertip needs telling.
/// Its own leaf, the one view here that observes the camera (Law 6).
private struct TransportCueLine: View {
    @Environment(CameraPulseSource.self) private var camera

    var body: some View {
        if let line = CameraPulseCueLine.line(for: camera.status, cue: camera.cue) {
            Text(line)
                .font(Theme.Font.label)
                .foregroundStyle(Theme.Color.textSecondary)
                .padding(.bottom, Theme.Space.xs)
        }
    }
}

/// "Count-in 3" under the transport while Record counts in, the beats still to click. Its own leaf
/// (Law 6): the beats are polled ten times a second here and observed nowhere else. The number
/// changes once a beat and nothing blinks, far under the 3 Hz flash ceiling.
private struct CountInLine: View {
    @Environment(AudioEngine.self) private var engine

    var body: some View {
        if engine.runningCountIn != nil {
            ForegroundTimeline(.periodic(from: .now, by: 0.1)) { _ in
                let left = engine.countInBeatsLeft
                if left > 0 {
                    Text("Count-in \(left)")
                        .font(Theme.Font.label.monospacedDigit())
                        .foregroundStyle(Theme.Color.record)
                        .padding(.bottom, Theme.Space.xs)
                        .accessibilityLabel("Count-in, \(left) beats")
                }
            }
        }
    }
}

/// "Loop Record · take N" under the transport while a take records passes of the loop, so the
/// musician sees takes come into being. Its own leaf (Law 6): the pass number is polled four times
/// a second here and observed nowhere else.
private struct LoopRecordLine: View {
    @Environment(RecordController.self) private var recording

    var body: some View {
        if recording.isLoopRecording {
            ForegroundTimeline(.periodic(from: .now, by: 0.25)) { _ in
                Text("Loop Record · take \(recording.loopTakeNumber)")
                    .font(Theme.Font.label)
                    .foregroundStyle(Theme.Color.record)
                    .padding(.bottom, Theme.Space.xs)
                    .accessibilityLabel("Loop Record, take \(recording.loopTakeNumber)")
            }
        }
    }
}

/// A one-time note under the transport about listening level (team SAFE 2026-11-04): inline, not a
/// modal (Law 7), shown until the musician taps OK, then never again on this device. New songs start
/// with the master six decibels down (`StarterProject.masterVolumeDB`); the note says where to raise it.
private struct ListeningNote: View {
    static let seenKey = "safety.listeningNoteSeen"
    @AppStorage(ListeningNote.seenKey) private var seen = false

    var body: some View {
        if !seen {
            HStack(alignment: .top, spacing: Theme.Space.s) {
                Image(systemName: "headphones").accessibilityHidden(true)
                    .foregroundStyle(Theme.Color.textSecondary)
                Text("Listen at a moderate level, especially on headphones: long, loud listening can damage your hearing. A new song starts with the master 6 dB down; raise it on the Mixer.")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("OK") { seen = true }
                    .buttonStyle(ToolButtonStyle())
                    .accessibilityLabel("OK, Hide the Listening Note")
            }
            .padding(.horizontal, Theme.Space.l)
            .padding(.vertical, Theme.Space.xs)
            .background(Theme.Color.surface)
        }
    }
}

/// The render load under the transport while Show Render Load is on (Song menu › Play and Sync):
/// each second of play, the largest share of its time one buffer used, how many buffers ran late
/// and how often the sample time jumped (`RenderLoad`), and the route's buffer and output latency.
/// A lower bound on the work: the engine's own render, not the mixer and the system after it. In
/// the warning colour when a buffer ran late or the samples jumped. Its own leaf, the one view
/// that reads the load, which changes once a second (Law 6).
struct RenderLoadLine: View {
    nonisolated static let shownKey = "transport.renderLoad.shown"
    @AppStorage(RenderLoadLine.shownKey) private var shown = false
    @Environment(AudioEngine.self) private var engine

    var body: some View {
        if shown {
            let words = Self.words(for: engine.isPlaying ? engine.loadShown : nil, playing: engine.isPlaying)
            // Two lines kept whatever a second holds, so a late buffer or a gap never moves what
            // lies below the line.
            Text(words.text)
                .lineLimit(2, reservesSpace: true)
                .font(Theme.Font.caption.monospacedDigit())
                .foregroundStyle(words.trouble ? Theme.Color.warning : Theme.Color.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Space.l)
                .padding(.vertical, Theme.Space.xxs)
                .accessibilityElement()
                .accessibilityLabel("Render Load")
                .accessibilityValue(words.spoken)
        }
    }

    /// The line written and spoken, and whether it warns. Stopped, it shows no reading, even the
    /// one the engine keeps until its watch sees the stop.
    static func words(for second: AudioEngine.LoadShown?, playing: Bool) -> (text: String, spoken: String,
                                                                            trouble: Bool) {
        guard let second else {
            return playing
                ? ("Render load: measuring the first second", "Measuring the first second", false)
                : ("Render load: play the song to measure it", "Play the song to measure it", false)
        }
        let reading = second.reading
        guard reading.callbacks > 0 else {
            return ("Render load: nothing rendered in the last second", "Nothing rendered in the last second", true)
        }
        let peak = NumberText.percent(reading.peak * 100)
        var text = ["Peak \(peak)"]
        var spoken = ["Peak \(peak)"]
        if reading.overBudget > 0 {
            text.append("\(reading.overBudget) late")
            spoken.append(reading.overBudget == 1 ? "1 buffer late" : "\(reading.overBudget) buffers late")
        }
        if reading.discontinuities > 0 {
            text.append(reading.discontinuities == 1 ? "1 gap" : "\(reading.discontinuities) gaps")
            spoken.append(reading.discontinuities == 1 ? "1 gap in the samples" : "\(reading.discontinuities) gaps in the samples")
        }
        let buffer = NumberText.string(second.bufferSeconds * 1_000, decimals: 1)
        let output = NumberText.string(second.outputSeconds * 1_000, decimals: 1)
        text.append("Buffer \(buffer) ms")
        text.append("Output \(output) ms")
        spoken.append("buffer \(buffer) milliseconds")
        spoken.append("output latency \(output) milliseconds")
        return (text.joined(separator: " · "), spoken.joined(separator: ", "), reading.isTroubled)
    }
}

/// The jam under the transport while there is one: hosting, following, or the host lost — in the
/// warning colour, with the tempo this phone plays on at. Its own leaf, the one view here that
/// reads the jam's phase, which changes only when the jam does (Law 6).
private struct JamStatusLine: View {
    @Environment(JamSession.self) private var jam: JamSession?

    var body: some View {
        // A stack even when it is empty, so the line is said as it changes (`onChange` needs a view).
        VStack(spacing: 0) {
            if let line = jam?.transportLine {
                Text(line.text)
                    .font(Theme.Font.caption)
                    .foregroundStyle(line.warning ? Theme.Color.warning : Theme.Color.textSecondary)
                    .padding(.bottom, Theme.Space.xxs)
            }
        }
        .onChange(of: jam?.transportLine?.text) { old, new in
            if let said = spoken(new, after: old) { Theme.Accessibility.announce(said) }
        }
    }

    /// The line as it changes, wherever VoiceOver is — the Jam page may be closed: a host lost or
    /// gone urgently (W18, M7/m22). The host's own line going back from "Starting on the next
    /// bar." to "Hosting a Jam." is not said: the music starting says it.
    private func spoken(_ text: String?, after previous: String?) -> Announcement? {
        guard let text, let jam else { return nil }
        if previous != nil, jam.role == .hosting, !jam.startIsPending { return nil }
        return Announcement(text, priority: jam.hostIsGone ? .urgent : .normal)
    }
}

/// Tempo as a number you drag vertically (up = faster) or step with the buttons. One drag is
/// one undo step. While an external MIDI clock, a jam's host or Flow (W12) sets the pace, it shows
/// theirs, names it under the number and is locked.
struct TempoField: View {
    @Environment(ProjectStore.self) private var store
    @Environment(MIDIInput.self) private var midi
    @Environment(JamSession.self) private var jam: JamSession?
    @Environment(NumberPadController.self) private var pad: NumberPadController?
    @Environment(FlowController.self) private var flow: FlowController?
    @State private var dragStart: Double?
    @State private var taps = TapTempo()
    @ScaledMetric(relativeTo: .headline) private var cellWidth: CGFloat = Theme.Size.tempoCell
    @ScaledMetric(relativeTo: .title2) private var largeWidth: CGFloat = Theme.Size.tempoCellLarge
    /// The − and + buttons. A phone in portrait leaves them out: the number itself is dragged,
    /// typed on the pad, or adjusted by VoiceOver, and Tap stays.
    var showsSteps = true
    /// The bar's numeral style, shared with the position beside it.
    var numerals: BarNumerals = .regular

    private static let gestureKey = "project.tempo"
    /// Taps get their own key, so a drag or step after a run of taps is its own undo step.
    private static let tapKey = "project.tempo.tap"

    /// Cells of the bar's display: the tempo, its steps where there is room, and Tap.
    var body: some View {
        HStack(spacing: Theme.Space.hairline) {
            valueCell
            if showsSteps {
                stepKey(-1)
                stepKey(1)
            }
            tapCell
        }
    }

    /// The number over its source ("BPM", or a lock and EXT, JAM or FLOW while a clock sets the
    /// pace), at a fixed width that holds "888,88": dragged, typed on the pad, or adjusted by
    /// VoiceOver.
    private var valueCell: some View {
        VStack(alignment: .leading, spacing: 0) {
            // To the hundredth, as typed (100,25), with only the places it needs (120, 100,5).
            Text(NumberText.string(shownTempo, decimalsUpTo: 2))
                .font(numerals.font)
                .foregroundStyle(isTyped ? Theme.Color.accent : Theme.Color.text)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            // "EXT" stands where the unit stands, in the same few letters' room: while an
            // external MIDI clock sets the tempo, the number is the clock's — "JAM" while a jam's
            // host sets it, "FLOW" while the pulse does (T1: the source is always named), with a
            // lock in full text colour, so the locked tempo is drawn and not only written.
            // VoiceOver says it in full below, and the line under the transport says
            // "Following the Jam."
            HStack(spacing: Theme.Space.xxs) {
                if followsClock {
                    Image(systemName: "lock.fill")
                }
                Text(Self.unit(source))
                // While the pulse moves the tempo, one tap on the number holds the tempo it has
                // reached (Michael on 10083: the tempo wandered 102–121 BPM with nothing in reach
                // to stop it). Said here, where the finger is.
                if flows { Text("· Tap to Hold") }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .font(Theme.Font.caption)
            .foregroundStyle(followsClock ? Theme.Color.text : Theme.Color.textSecondary)
        }
        .padding(.leading, Theme.Space.s)
        .padding(.trailing, Theme.Space.xs)
        // A full touch target to tap or drag, not the number's own ~42 pt (W18, m14).
        .frame(width: numerals == .large ? largeWidth : cellWidth, alignment: .leading)
        .frame(minHeight: Theme.Size.touch, maxHeight: .infinity)
        .background(Theme.Color.surface)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    let start = dragStart ?? store.project.tempo
                    dragStart = start
                    // 4 pt per BPM. Do not quantize the stored tempo to the displayed precision.
                    set(Tempo.adjusted(start, by: -Double(value.translation.height) / 4))
                }
                .onEnded { _ in
                    dragStart = nil
                    store.endGesture()
                }
        )
        .onTapGesture { if flows { holdFlowTempo() } else { typeTempo() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tempo")
        .accessibilityValue(NumberText.string(shownTempo, decimalsUpTo: 2, unit: "BPM") + Self.spoken(source))
        .accessibilityAdjustableAction { direction in
            nudge(direction == .increment ? 1 : -1)
        }
        .accessibilityAction(named: "Type a Tempo", typeTempo)
        .accessibilityAction(named: "Hold This Tempo") { holdFlowTempo() }
    }

    /// Flow lets go: the song keeps the tempo the pulse reached, as closing the lock on the
    /// instrument page does (`FlowController.setLock(.fixed)`). Nothing while Flow is not on.
    private func holdFlowTempo() {
        guard flows else { return }
        let reached = shownTempo
        flow?.setLock(.fixed)
        Theme.Accessibility.announce(Announcement("Tempo held at " + NumberText.string(reached, decimalsUpTo: 2, unit: "BPM") + ".",
                                                  priority: .normal))
    }

    /// − (slower) or + (faster) by one BPM.
    private func stepKey(_ delta: Double) -> some View {
        Button { nudge(delta) } label: { Image(systemName: delta < 0 ? "minus" : "plus") }
            .buttonStyle(BarCellStyle())
            .accessibilityLabel(delta < 0 ? "Slower" : "Faster")
            .disabled(followsClock)
    }

    private var tapCell: some View {
        Button(action: tap) {
            Text("Tap")
                .font(Theme.Font.label)
        }
        .buttonStyle(BarCellStyle(padsLabel: true))
        .accessibilityHint("Tap in time to set the tempo.")
        .disabled(followsClock)
    }

    /// A MIDI clock, a jam's host or Flow sets the pace: the field shows theirs and takes no edit.
    private var followsClock: Bool { midi.followedSource != nil || followsJam || flows }

    private var followsJam: Bool { jam?.followsJam == true }

    private var flows: Bool { flow?.lock == .flow }

    /// What sets the pace now (T1).
    private var source: TempoSource {
        TempoSource.current(followsJam: followsJam, followsMIDIClock: midi.followedSource != nil, flows: flows)
    }

    /// The source's name under the number.
    static func unit(_ source: TempoSource) -> String {
        switch source {
        case .song: "BPM"
        case .flow: "FLOW"
        case .midiClock: "EXT"
        case .jam: "JAM"
        }
    }

    /// The source in full, for VoiceOver.
    static func spoken(_ source: TempoSource) -> String {
        switch source {
        case .song: ""
        case .flow: ", Following the Pulse"
        case .midiClock: ", External Clock"
        case .jam: ", Following the Jam"
        }
    }

    private static let padOwner = "project.tempo"

    private var isTyped: Bool { pad?.request?.owner == Self.padOwner }

    /// The tempo on Echoel's number pad, in BPM to a hundredth (100,25, as Ableton types it); one
    /// undo step. Not while an external clock sets the pace.
    private func typeTempo() {
        guard !followsClock, let pad else { return }
        let standard = store.project.descriptor(for: .tempo)?.defaultValue
        pad.open(NumberPadRequest(owner: Self.padOwner, title: "Tempo",
                                  format: NumberEntryFormat(scale: 1, decimals: 2, unit: "BPM"),
                                  range: Tempo.range, value: store.project.tempo, standard: standard) { bpm in
            set(bpm)
            store.endGesture()
        })
    }

    /// While a clock, a jam or Flow sets the pace, the field shows it; the song's own tempo waits
    /// underneath, unchanged.
    private var shownTempo: Double {
        switch source {
        case .jam: jam?.followedTempo ?? store.project.tempo
        case .midiClock: midi.clockTempo ?? store.project.tempo
        case .flow: flow?.shownTempo ?? store.project.tempo
        case .song: store.project.tempo
        }
    }

    /// A run of taps is one undo step: a new measurement closes the one before.
    private func tap() {
        let now = ProcessInfo.processInfo.systemUptime
        if taps.startsOver(at: now) { store.endGesture() }
        if let bpm = taps.tap(at: now) { set(bpm, key: Self.tapKey) }
    }

    private func nudge(_ delta: Double) {
        set(Tempo.adjusted(store.project.tempo, by: delta))
        store.endGesture()
    }

    private func set(_ bpm: Double, key: String = TempoField.gestureKey) {
        guard !followsClock else { return }
        let clamped = min(max(bpm, Tempo.range.lowerBound), Tempo.range.upperBound)
        try? store.perform(.setTempo(bpm: clamped), coalescingKey: key)
    }
}

/// The song's name, and the menu to start or open another. Songs save themselves.
struct SongMenu: View {
    var focusArrangement: (() -> Void)? = nil
    @Environment(NumberPadController.self) private var pad: NumberPadController?
    @Environment(FlowController.self) private var flow: FlowController?
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(MIDIInput.self) private var midi
    @Environment(DocumentController.self) private var documents
    @Environment(RecordController.self) private var recording
    @Environment(StudioRouter.self) private var router
    @Environment(ParameterWriter.self) private var writer
    @Environment(JamSession.self) private var jam: JamSession?
    /// What Export WAV brings the mix to (CUT): kept on this device, never in the song; Off at first.
    @AppStorage(SongMenu.wavLoudnessKey) private var wavLoudness = ExportLoudness.exportDefault
    /// Whether the place of a touch on a screen key sets its loudness (`PlayKeysView`); kept on
    /// this device. The default is the keys' own.
    @AppStorage(PlayKeysView.touchLoudnessKey) private var touchLoudness = true
    /// Whether the render load shows under the transport (`RenderLoadLine`); kept on this device,
    /// off at first.
    @AppStorage(RenderLoadLine.shownKey) private var showsRenderLoad = false

    nonisolated static let wavLoudnessKey = "export.wav.loudness"
    private struct SilentExport {
        let url: URL
        let song: Int
        let message: String
    }
    @State private var silentExport: SilentExport?

    var body: some View {
        Menu {
            Button("EchoelAI…", systemImage: "music.note.list") { router.sheet = .agent }
            if let focusArrangement {
                Button("Arrange Only", systemImage: "rectangle.expand.vertical", action: focusArrangement)
                    .accessibilityIdentifier("studio.menuArrangeOnly")
            }
            Section(StudioPlace.songSection.title) {
                Menu(StudioPlace.newSong.title, systemImage: "plus") {
                    Button(BossaNovaSession.title, action: openBossaNova)
                    ForEach(StarterProject.allCases, id: \.self) { starter in
                        Button(starter.title) {
                            Task {
                                await recording.finishTakes()
                                documents.newSong(starter)
                            }
                        }
                    }
                }
                Menu("Open", systemImage: "folder") {
                    ForEach(documents.songs) { song in
                        Button {
                            Task {
                                await recording.finishTakes()
                                documents.open(song.url)
                            }
                        } label: {
                            // By path: the list spells a package with a trailing slash, and a renamed or
                            // new song's URL is built without one.
                            if song.url.standardizedFileURL.path == documents.currentURL?.standardizedFileURL.path {
                                Label(song.name, systemImage: "checkmark")
                            } else {
                                Text(song.name)
                            }
                        }
                    }
                }
                .disabled(documents.songs.isEmpty)
                // The Song page: name, swing, tempo changes. Not while an import, an export, a take or
                // the media load uses the package: a rename then moves it at once, and a finished
                // export cannot take the slot from a typed name.
                Button("Song Settings…", systemImage: "slider.horizontal.3") { router.sheet = .renameSong }
                    .disabled(documents.packageIsBusy)
                // The song itself, with its audio, for another device running Echoel Studio.
                Button(store.project.hasRecordedBodyData ? "Share Song without Recorded Body Data…" : "Share Song…",
                       systemImage: "square.and.arrow.up.on.square") {
                    Task {
                        if let url = await documents.shareSong(plugins: engine.plugins) { router.share(url) }
                    }
                }
                .disabled(documents.isExporting)
                if store.project.hasRecordedPhoneMotion {
                    Button("Share Song Including Recorded Phone Motion…", systemImage: "square.and.arrow.up.on.square") {
                        // Consent applies to the song the user selected, never a later document.
                        let generation = store.documentGeneration
                        Task { @MainActor in
                            guard generation == store.documentGeneration else { return }
                            if let url = await documents.shareSong(plugins: engine.plugins,
                                                                   recordedBodyData: .includePhoneMotion) {
                                router.share(url)
                            }
                        }
                    }
                    .accessibilityHint("Includes saved movement control curves in the shared project. Other recorded body sources stay out.")
                    .disabled(documents.isExporting)
                }
                // Every sound, video and picture the device holds for Echoel, to hear and place (Recovery 7).
                Button("Browser…", systemImage: "square.grid.2x2") { router.sheet = .browser }
                // A Standard MIDI File as new instrument tracks; an empty song takes its tempo and meter.
                Button("Import 10.79 Take…", systemImage: "music.note.list") { router.sheet = .importEarlierTake }
                Button("Import MIDI…", systemImage: "square.and.arrow.down") { router.sheet = .importMIDI }
                // The song's subtitles, from Transcribe on a part's hold menu, to edit (SUBS).
                Button("Subtitles…", systemImage: "captions.bubble") { router.sheet = .subtitles }
            }
            Section(StudioPlace.connectSection.title) {
                Button(StudioPlace.jam.title, systemImage: "person.2.wave.2") { router.sheet = .jam }
                BodySourceMenu()
                Button(StudioPlace.lightShowMenu.title, systemImage: "light.max") { router.sheet = .lightShow }
                Button(StudioPlace.connections.title, systemImage: "antenna.radiowaves.left.and.right") { router.sheet = .connections }
                WatchRemoteMenu()
                Button("Live Set…", systemImage: "waveform.badge.plus") { router.sheet = .liveSet }
                midiMenu
                Button("Browser & Streams…", systemImage: "globe") { router.sheet = .webReader }
                    .accessibilityIdentifier("studio.connect.browser")
                Button("Go Live…", systemImage: "dot.radiowaves.left.and.right") { router.sheet = .streaming }
            }
            Section(StudioPlace.composeSection.title) {
                keyAndScale
                timeSignatureMenu
                // Bar and note lengths at the song's tempo, exactly, in s, ms, Hz, samples and frames.
                Button(StudioPlace.tempoCalculator.title, systemImage: "metronome") { router.sheet = .tempoCalculator }
                // The notes as a page of music, the full score or one part, with PDF and MusicXML.
                Button(StudioPlace.score.title, systemImage: "music.quarternote.3") { router.sheet = .score }
                // The frame rate, the start timecode and the points locked to the picture.
                Button(StudioPlace.filmTiming.title, systemImage: "film") { router.sheet = .film }
                // Which key the notes on keys fit best: a proposal, set only by Use for Song.
                Button(StudioPlace.findKey.title, systemImage: "key") { router.sheet = .keyFinder }
                Button(StudioPlace.styles.title, systemImage: "music.note.list") { router.sheet = .styles }
                // A chord sketch in the song's key: a proposal, written only by Add to Track.
                Button(StudioPlace.idea.title, systemImage: "lightbulb") { router.sheet = .idea }
                // Five parts from seeds, with locks, variations and a blend: added only by Add Tracks.
                Button(StudioPlace.genesis.title, systemImage: "wand.and.stars") { router.sheet = .genesis }
            }
            Section(StudioPlace.playAndSyncSection.title) {
                // Every track at its pan's place around you, for headphones (Recovery 5). Only what
                // you hear: the song and the stereo export stay as they are.
                Toggle(isOn: Binding(get: { engine.headphoneSpatial }, set: { engine.setHeadphoneSpatial($0) })) {
                    Label("Headphone Spatial Monitor", systemImage: "headphones")
                }
                // Wireless headphones play later than they report: tap along once on the speaker
                // and once on them (week 50).
                Button("Headphone Offset…", systemImage: "ear") { router.sheet = .outputOffset }
                // How hard the engine works and how late the route plays, under the transport.
                Toggle(isOn: $showsRenderLoad) {
                    Label("Show Render Load", systemImage: "speedometer")
                }
                // Flow from the song itself, next to the other things a tempo can follow — before,
                // only the Instrument page could turn it on (hidden-features audit 2026-11-20, #3).
                if let flow {
                    Toggle(isOn: Binding(get: { flow.lock == .flow }, set: { flow.setLock($0 ? .flow : .fixed) })) {
                        Label("Follow Pulse (Flow)", systemImage: "heart")
                    }
                    .disabled(!flow.canFlow && flow.lock != .flow)
                }
            }
            Section(StudioPlace.exportSection.title) {
                // Why the entries below are dimmed, as a line of the menu that cannot be tapped
                // (W18, m15): a song like Four Tracks opens with every one of them off.
                if let reason = exportWaitReason { Text(reason) }
                Button("Export WAV…", systemImage: "square.and.arrow.up") {
                    Task {
                        // A finished export is the newest news: its loudness line must not wait for a
                        // Play behind an older notice. A notice raised while it ran (a plugin that
                        // stopped mid-render, headphones pulled) is newer still, and stays.
                        let standing = TransportBar.notices(engine.notice, engine.plugins.notice)
                        if let url = await documents.exportWAV(plugins: engine.plugins, loudness: wavLoudness) {
                            if TransportBar.notices(engine.notice, engine.plugins.notice) == standing { engine.clearNotices() }
                            offerWAV(url)
                        }
                    }
                }
                // Only the arrangement is rendered: without a note or an audio region in it the file
                // would have no length.
                .disabled(documents.isExporting || !store.project.arrangementHasSound)
                wavLoudnessMenu
                // One file per track and return the mix hears, for another DAW.
                Button("Export Stems…", systemImage: "square.stack.3d.up") {
                    shareStems(forREAPER: false)
                }
                .disabled(documents.isExporting || !store.project.arrangementHasSound)
                Button("Export MIDI…", systemImage: "pianokeys") {
                    if let url = documents.exportMIDI() { router.share(url) }
                }
                .disabled(!store.project.arrangementHasEvents)
                // The song as an MP4 for social platforms or a screen: the mix under the video tracks.
                Button("Export Video…", systemImage: "film") { router.sheet = .exportVideo }
                    .disabled(documents.isExporting || VideoPlan.program(of: store.project).isEmpty)
                moreFormatsMenu
            }
            Section(StudioPlace.appSection.title) {
                Button("Echoelmusic Plugins…", systemImage: "puzzlepiece.extension") { router.sheet = .store }
                // Short chapters on what this build does and where its controls are (Recovery 8).
                Button(StudioPlace.learn.title, systemImage: "book") { router.sheet = .learn }
                StudioDisplayMenu()
                Button("Report…", systemImage: "doc.text.magnifyingglass") { router.sheet = .report }
                Button("About Echoelmusic", systemImage: "info.circle") { router.sheet = .about }
            }
        } label: {
            HStack(spacing: 0) {
                // The Echoelmusic mark opens the menu, as it did in the earlier app's top bar. Its
                // waves start at x 24 of its 100-point box: at 32 pt, 7 pt in, so the frame gives
                // back 7 pt at each side and the ink starts on the bar's left edge, over Play.
                EchoelMark()
                    .frame(width: 32, height: 32)
                    .padding(.horizontal, -7)
                Text(documents.songTitle)
                    .font(Theme.Font.title)
                    .foregroundStyle(Theme.Color.text)
                    .lineLimit(1)
                    // The transport bar picks its layout by ideal widths: measured in full, a long
                    // name pushed a phone to three rows instead of truncating. Measured at this
                    // width, the name still takes whatever room the chosen layout leaves it.
                    .frame(idealWidth: 88, alignment: .leading)
                    .padding(.leading, Theme.Space.s)
                Image(systemName: "chevron.down")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .accessibilityHidden(true)
                    .padding(.leading, Theme.Space.xs)
            }
            .frame(minHeight: Theme.Size.touch)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("studio.songMenu")
        .alert("Share a silent WAV?", isPresented: Binding(
            get: { silentExport != nil },
            set: { if !$0 { silentExport = nil } }
        ), presenting: silentExport) { file in
            Button("Cancel", role: .cancel) {}
            Button("Share Anyway") {
                guard documents.songsOpened == file.song else { return }
                router.share(file.url)
            }
        } message: { file in Text(file.message) }
        .accessibilityLabel("Song \(documents.songTitle)")
        .accessibilityHint("Open EchoelAI, start or open a song, join a jam, choose body sources or lights, compose and export. Songs save automatically.")
        .onAppear { documents.refresh() }
    }

    /// The loudness Export WAV brings the mix to: Off, the mix as it plays; a target with the true
    /// peak at or under −1 dBTP; or Peak, the default, the mix lowered only where it peaks above. The status line then says the mix before and the file after.
    private var wavLoudnessMenu: some View {
        Menu("WAV Loudness: \(wavLoudness.title)", systemImage: "speaker.wave.2") {
            ForEach(ExportLoudness.allCases, id: \.self) { choice in
                Button { wavLoudness = choice } label: {
                    if choice == wavLoudness {
                        Label(choice.title, systemImage: "checkmark")
                    } else {
                        Text(choice.title)
                    }
                }
            }
        }
    }

    private func offerWAV(_ url: URL) {
        guard documents.lastWAVIsSilent else { router.share(url); return }
        silentExport = SilentExport(url: url, song: documents.songsOpened,
                                    message: documents.lastError ?? "Check mute, solo, routing and media.")
    }

    private func shareStems(forREAPER: Bool) {
        Task {
            let standing = TransportBar.notices(engine.notice, engine.plugins.notice)
            if let folder = await documents.exportStems(plugins: engine.plugins, forREAPER: forREAPER) {
                if TransportBar.notices(engine.notice, engine.plugins.notice) == standing { engine.clearNotices() }
                router.share(folder)
            }
        }
    }

    /// The formats besides WAV, stems, MIDI and video, in one submenu under Export, so the section
    /// shows six entries rather than thirteen (simplify audit 2026-11-27, SIMP-4). Its name is the
    /// one Learn quotes (`StudioPlace.moreFormats`); every entry keeps the condition it had.
    private var moreFormatsMenu: some View {
        Menu {
            // The mix as Headphone Spatial monitoring plays it, sample for sample (Recovery 5).
            Button("Export Spatial Headphone Mix (WAV)…", systemImage: "headphones") {
                Task {
                    let standing = TransportBar.notices(engine.notice, engine.plugins.notice)
                    if let url = await documents.exportWAV(plugins: engine.plugins, loudness: .off,
                                                           headphoneSpatial: true) {
                        if TransportBar.notices(engine.notice, engine.plugins.notice) == standing { engine.clearNotices() }
                        offerWAV(url)
                    }
                }
            }
            .disabled(documents.isExporting || !store.project.arrangementHasSound)
            ForEach(DocumentController.ImmersiveFormat.allCases, id: \.self) { format in
                Button(format.menuTitle, systemImage: "dot.radiowaves.left.and.right") {
                    if format == .iamf {
                        router.sheet = .exportIAMF
                        return
                    }
                    Task {
                        let standing = TransportBar.notices(engine.notice, engine.plugins.notice)
                        if let url = await documents.exportImmersive(format, plugins: engine.plugins) {
                            if TransportBar.notices(engine.notice, engine.plugins.notice) == standing { engine.clearNotices() }
                            router.share(url)
                        }
                    }
                }
                .disabled(documents.isExporting || !store.project.arrangementHasSound)
            }
            // The arrangement's video and audio regions as an edit decision list with the
            // files beside it, for DaVinci Resolve and any editor (PRO-W1).
            Menu("Export EDL for Resolve", systemImage: "list.and.film") {
                ForEach(EDLExport.FrameRate.allCases, id: \.self) { rate in
                    Button(rate.title) {
                        Task { if let folder = await documents.exportEDL(rate: rate) { router.share(folder) } }
                    }
                }
            }
            .disabled(documents.isExporting || !store.project.tracks.contains { !$0.regions.isEmpty })
            // The same regions as an OpenTimelineIO bundle (.otioz) with the files inside, the
            // timeline Resolve reads with its tracks, clips and markers (PRO-W2).
            Menu("Export for Resolve (OTIO)", systemImage: "film.stack") {
                ForEach(OTIOExport.FrameRate.allCases, id: \.self) { rate in
                    Button(rate.title) {
                        Task { if let url = await documents.exportOTIO(rate: rate) { router.share(url) } }
                    }
                }
            }
            .disabled(documents.isExporting || !store.project.tracks.contains { !$0.regions.isEmpty })
            Button("Export REAPER Project…", systemImage: "square.stack.3d.up") {
                shareStems(forREAPER: true)
            }
            .disabled(documents.isExporting || !store.project.arrangementHasSound)
            // The song as a DAWproject — tracks, clips, notes, tempo, markers and the audio — for
            // Bitwig, Studio One, Cubase and other DAWs (PRO-W2).
            Button("Export DAWproject", systemImage: "square.and.arrow.up.on.square") {
                Task { if let url = await documents.exportDAWproject() { router.share(url) } }
            }
            .disabled(documents.isExporting || store.project.tracks.isEmpty)
            // The subtitles as SubRip and WebVTT text files, for an editor or a video platform (SUBS).
            Button("Export Subtitles (SRT)…", systemImage: "captions.bubble") {
                if let url = documents.exportSubtitles(.srt) { router.share(url) }
            }
            .disabled(store.project.subtitles.isEmpty)
            Button("Export Subtitles (WebVTT)…", systemImage: "captions.bubble") {
                if let url = documents.exportSubtitles(.webVTT) { router.share(url) }
            }
            .disabled(store.project.subtitles.isEmpty)
            // The Field alone with transparency (ProRes 4444 or HEVC with alpha), a layer to lay
            // over the picture in Resolve or Final Cut (PRO-W2).
            Menu("Export Field Layer (Alpha)", systemImage: "square.2.layers.3d") {
                ForEach([VideoExportPlan.Shape.landscape, .vertical, .square, .portrait], id: \.self) { shape in
                    Button(shape.title) {
                        Task {
                            if let url = await documents.exportFieldAlpha(plugins: engine.plugins, shape: shape) {
                                router.share(url)
                            }
                        }
                    }
                }
            }
            .disabled(documents.isExporting)
        } label: {
            Label(StudioPlace.moreFormats.title, systemImage: "ellipsis.circle")
        }
    }

    /// What the dimmed export entries wait for, or nil while the main ones can run. A song without
    /// video keeps Export Video dimmed for good, which its own name explains; it is not said here.
    private var exportWaitReason: String? {
        if documents.isExporting { return "An export is under way." }
        if !store.project.arrangementHasSound {
            return "Exports render the arrangement. Place a clip with notes or an audio region in Arrange first."
        }
        return nil
    }

    /// The song's key and scale, and whether a keyboard is held in them. Through the writer like
    /// every other control; song-wide values are never automated (`Command.setAutomation`), so the
    /// writer sets them directly. Cycle Tones sets the key and concert pitch too.
    private var keyAndScale: some View {
        let context = store.project.context
        // Each root as a key in the song's scale writes its tonic, as the label below names the
        // key: D♭ under Major, C♯ under Minor (`MusicalContext.tonicNames`).
        let roots = MusicalContext.tonicNames(for: context.scale)
        return Menu {
            Picker("Key", selection: Binding(get: { context.root }, set: { pick(.keyRoot, Double($0)) })) {
                ForEach(MusicalContext.rootRange, id: \.self) { Text(roots[$0]).tag($0) }
            }
            .pickerStyle(.menu)
            scalePicker(context)
            // The tone system and concert pitch every built-in tuned voice plays in (synth with all
            // its engines, the Body voice and the choir among them; the sampler's keymapped pitch)
            // and the pitch corrector corrects to. The drum kit is not retuned (a drum note names a
            // drum); a plugin of another maker and MIDI out receive notes, not the tuning. A song
            // stores the system's index and the pitch in hertz.
            Picker("Tone System", selection: Binding(get: { context.tuning }, set: { id in
                pick(.tuning, Double(TuningSystem.library.firstIndex { $0.id == id } ?? 0))
            })) {
                ForEach(TuningSystem.library) { Text($0.name).tag($0.id) }
            }
            .pickerStyle(.menu)
            Menu("Concert Pitch \u{00B7} A = \(NumberText.string(context.concertPitch, decimals: 2, unit: "Hz"))") {
                Button("Enter A4 Frequency…", action: enterConcertPitch)
                    .disabled(pad == nil)
                Divider()
                ForEach(MusicalContext.concertPitchPresets, id: \.title) { preset in
                    Button {
                        pick(.concertPitch, preset.hertz)
                    } label: {
                        if abs(preset.hertz - context.concertPitch) < 0.005 {
                            Label(preset.title, systemImage: "checkmark")
                        } else {
                            Text(preset.title)
                        }
                    }
                }
            }
            // On this device: a controller's keys sound the nearest pitch in the scale. Not for a
            // drum kit or a sliced sample, whose keys pick a drum or a slice; a chromatic scale
            // holds nothing.
            Toggle(isOn: Binding(get: { engine.keysFollowScale }, set: { engine.setKeysFollowScale($0) })) {
                Label("Keys Follow Scale", systemImage: "pianokeys")
            }
            // On this device: a screen key plays softer near its top and harder near its foot.
            Toggle(isOn: $touchLoudness) {
                Label("Touch Loudness", systemImage: "hand.tap")
            }
        } label: {
            Label("Key \u{00B7} \(context.title)", systemImage: "music.note")
        }
    }

    private func enterConcertPitch() {
        guard let pad, let descriptor = store.project.descriptor(for: .concertPitch),
              let format = NumberEntryFormat(descriptor) else { return }
        let generation = store.documentGeneration
        pad.open(NumberPadRequest(owner: "project.concertPitch", title: "Concert Pitch · A4",
                                  format: format, range: descriptor.range,
                                  value: store.project.context.concertPitch, standard: descriptor.defaultValue,
                                  acceptsEntry: { MusicalContext.typedConcertPitch($0) != nil }) { typed in
            guard store.documentGeneration == generation else { return }
            pick(.concertPitch, typed)
        })
    }

    /// The song's scale, its choices on the shelves of `Scale.Shelf` rather than in one long list. A
    /// pick sets the scale parameter to the scale's place in `Scale.allCases`, whichever shelf shows it.
    private func scalePicker(_ context: MusicalContext) -> some View {
        Picker("Scale", selection: Binding(get: { context.scale }, set: { scale in
            pick(.scale, Double(Scale.allCases.firstIndex(of: scale) ?? 0))
        })) {
            ForEach(Scale.Shelf.allCases, id: \.self) { shelf in
                Section(shelf.title) {
                    ForEach(shelf.scales, id: \.self) { Text($0.title).tag($0) }
                }
            }
        }
        .pickerStyle(.menu)
    }

    /// The song's time signature: the common ones by name, any other by its two numbers. A
    /// change keeps every note on its tick; the bar lines move around them (one undo step).
    private var timeSignatureMenu: some View {
        let current = store.project.timeSignature
        return Menu {
            ForEach(Self.commonSignatures, id: \.self) { signature in
                Button { setSignature(signature) } label: {
                    if signature == current {
                        Label(Self.title(signature), systemImage: "checkmark")
                    } else {
                        Text(Self.title(signature))
                    }
                }
            }
            Divider()
            Picker("Beats per Bar", selection: Binding(get: { current.numerator }, set: {
                setSignature(TimeSignature($0, current.denominator))
            })) {
                ForEach(1...32, id: \.self) { Text("\($0)").tag($0) }
            }
            .pickerStyle(.menu)
            Picker("Beat Unit", selection: Binding(get: { current.denominator }, set: {
                setSignature(TimeSignature(current.numerator, $0))
            })) {
                ForEach(TimeSignature.allowedDenominators.sorted(), id: \.self) { Text("1/\($0)").tag($0) }
            }
            .pickerStyle(.menu)
        } label: {
            Label("Time Signature \u{00B7} \(Self.title(current))", systemImage: "music.quarternote.3")
        }
    }

    static let commonSignatures: [TimeSignature] = [
        TimeSignature(4, 4), TimeSignature(3, 4), TimeSignature(2, 4), TimeSignature(5, 4),
        TimeSignature(6, 8), TimeSignature(7, 8), TimeSignature(9, 8), TimeSignature(12, 8),
    ]

    static func title(_ signature: TimeSignature) -> String {
        "\(signature.numerator)/\(signature.denominator)"
    }

    private func setSignature(_ signature: TimeSignature) {
        guard signature != store.project.timeSignature else { return }
        try? store.perform(.setTimeSignature(signature))
    }

    private func pick(_ address: ParameterAddress, _ value: Double) {
        writer.set(address, to: value, coalescingKey: nil)
        writer.endGesture()
    }

    /// Connect keeps the MIDI controls together, including clock, expression, network and
    /// timecode. Show individual waiting inputs here. The transport carries the summary
    /// even when this menu is closed.
    private var midiMenu: some View {
        Menu("MIDI", systemImage: "pianokeys") {
            MIDIInputStatus(detailed: true)
            MPCSyncMenu()
            Button("Ableton Link via MIDI…", systemImage: "link") { router.sheet = .linkClock }
            Menu("Send MIDI Clock", systemImage: "metronome") {
                ForEach(engine.clock.destinations) { destination in
                    Button { engine.clock.toggle(destination) } label: {
                        if engine.clock.isChosen(destination) {
                            Label(destination.name, systemImage: "checkmark")
                        } else {
                            Text(destination.name)
                        }
                    }
                }
            }
            .disabled(engine.clock.destinations.isEmpty || midi.isExternalTransportFollower)
            Menu("Clock Offset", systemImage: "timer") {
                ForEach(MIDIClockOutput.offsetChoices, id: \.self) { choice in
                    Button { engine.clock.setOffset(milliseconds: choice) } label: {
                        if engine.clock.offsetMilliseconds == choice {
                            Label(Self.offsetTitle(choice), systemImage: "checkmark")
                        } else {
                            Text(Self.offsetTitle(choice))
                        }
                    }
                }
            }
            .disabled(engine.clock.chosen.isEmpty)
            Menu("Follow MIDI Clock", systemImage: "clock.arrow.2.circlepath") {
                Button { midi.follow(nil) } label: {
                    if midi.followedSource == nil { Label("Off", systemImage: "checkmark") } else { Text("Off") }
                }
                ForEach(midi.transportSources) { source in
                    Button { midi.follow(source.id) } label: {
                        if midi.followedSource == source.id {
                            Label(source.name, systemImage: "checkmark")
                        } else {
                            Text(source.name)
                        }
                    }
                }
            }
            // One external clock at a time: while a jam's host sets the pace, this waits.
            .disabled(jam?.followsJam == true || midi.isExternalTransportFollower)
            mpeMenu
            mpeRecordingMenu
            midi2Menu
            Toggle(isOn: Binding(get: { midi.networkEnabled }, set: { midi.setNetwork($0) })) {
                Label("Network MIDI", systemImage: "network")
            }
            if midi.networkEnabled { networkHostsMenu }
            // MIDI Time Code out and chase (W17-TC): off until chosen there.
            TimecodeMenu()
        }
    }

    /// The hosts Network MIDI lets in, and only they (`NetworkMIDIAccess`): each can be removed, and
    /// a host connected outside the list can be allowed. Nothing is searched for on the network: a
    /// new host joins the list by connecting during the one-minute window opened here, or by being
    /// connected when Network MIDI is switched on.
    private var networkHostsMenu: some View {
        Menu("Network Hosts", systemImage: "desktopcomputer") {
            if midi.networkPairing {
                Button("Stop Waiting for a Host", systemImage: "xmark.circle") { midi.endNetworkPairing() }
            } else {
                Button("Let a New Host Connect", systemImage: "plus.circle") { midi.pairNetworkHost() }
            }
            Divider()
            if midi.networkContacts.isEmpty && midi.networkStrangers.isEmpty {
                Text("No hosts allowed")
            }
            ForEach(midi.networkContacts.indices, id: \.self) { index in
                let host = midi.networkContacts[index]
                Button(role: .destructive) { midi.removeNetworkHost(host) } label: {
                    Label("Remove \(host.title)", systemImage: "minus.circle")
                }
            }
            if !midi.networkStrangers.isEmpty {
                Divider()
                ForEach(midi.networkStrangers.indices, id: \.self) { index in
                    let host = midi.networkStrangers[index]
                    Button { midi.allowNetworkHost(host) } label: {
                        Label("Allow \(host.title)", systemImage: "checkmark.circle")
                    }
                }
            }
            Divider()
            Text(midi.networkPairing ? "For one minute, any host may connect and joins this list."
                                     : "Only hosts in this list can connect.")
        }
    }

    /// MIDI 2.0 (UMP), in and out, each off until switched on. The other side has to speak MIDI 2.0:
    /// nothing here negotiates it (no MIDI-CI, no Property Exchange).
    private var midi2Menu: some View {
        Menu("MIDI 2.0 (UMP)", systemImage: "pianokeys.inverse") {
            Toggle(isOn: Binding(get: { midi.midi2Enabled }, set: { midi.setMIDI2($0) })) {
                Text("MIDI 2.0 In")
                Text("High-resolution notes and controllers")
            }
            Toggle(isOn: Binding(get: { engine.mpe.midi2Enabled }, set: { engine.mpe.setMIDI2($0) })) {
                Text("MPE Out over MIDI 2.0")
                Text("Source \u{201C}Echoelmusic MPE (MIDI 2.0)\u{201D}, per-note bend")
            }
            Divider()
            Text("The other device or app must support MIDI 2.0.")
            MIDI2UnheardLine()
        }
    }

    private var mpeRecordingMenu: some View {
        Menu("MPE and MIDI 2.0 Recording", systemImage: "pianokeys") {
            Menu("Live MIDI Thru", systemImage: "cable.connector") {
                if let pair = engine.mpe.livePair {
                    Text("\(pair.input.name) to \(pair.output.name)")
                    Button("Stop Live Thru") { engine.mpe.stopLiveThru() }
                }
                Text("Choose a MIDI 1.0 controller and a separate hardware output. Turn off MPE Out for that output first.")
                ForEach(midi.mpeInputs.filter { midi.canMonitor($0) }) { input in
                    Menu(input.name) {
                        ForEach(engine.mpe.liveOutputs.filter { engine.mpe.canMonitor(input, on: $0) }) { output in
                            Button(output.name) { midi.monitor(input, on: output) }
                        }
                    }
                }
            }
            Toggle(isOn: Binding(get: { recording.keepsMPEPerformance }, set: { recording.keepsMPEPerformance = $0 })) {
                Text("Keep Original MIDI Performance")
                Text("MPE uses the monitored input or first member-channel strike. With MIDI 2.0 In, the first native input played keeps its groups, note attributes and full-resolution gestures.")
            }
            .disabled(recording.isRecording)
            if engine.mpe.isAuditioningOriginal {
                Button("Stop Original Audition") { engine.mpe.stopOriginal() }
            }
            ForEach(store.project.tracks) { track in
                let clips = track.clips.filter { documents.mpeClips.contains($0.id) || documents.midi2Clips.contains($0.id) }
                if !clips.isEmpty {
                    Menu(track.name) {
                        ForEach(clips) { clip in
                            Menu(clip.name) {
                                originalActions(for: clip, on: track.id)
                            }
                        }
                    }
                }
            }
            if let error = engine.mpe.lastError { Text(error) }
        }
    }

    @ViewBuilder private func originalActions(for clip: Clip, on track: TrackID) -> some View {
        if documents.mpeClips.contains(clip.id) {
            Button("Edit Recorded Expression…") { router.sheet = .mpePoints(track, clip.id) }
            Button("Share Recorded MIDI…") {
                if let url = documents.exportOriginalMPE(clip) { router.share(url) }
            }
            ForEach(engine.mpe.destinations) { destination in
                Button("Audition on \(destination.name)") {
                    if let url = documents.originalMPEFile(clip.id) {
                        engine.mpe.auditionOriginal(url, on: destination)
                    }
                }
                .disabled(engine.isPlaying || recording.isRecording)
            }
        }
        if documents.midi2Clips.contains(clip.id) {
            Button("Share Original MIDI 2.0 Clip…") {
                if let url = documents.exportOriginalMPE(clip, format: .midi2) { router.share(url) }
            }
            if engine.mpe.midi2Destinations.isEmpty { Text("Connect a MIDI 2.0 destination to audition.") }
            ForEach(engine.mpe.midi2Destinations) { destination in
                Button("Play Original MIDI 2.0 on \(destination.name)") {
                    if let file = documents.originalMPEFile(clip.id, format: .midi2) {
                        engine.mpe.auditionOriginal(file, on: destination, format: .midi2)
                    }
                }
                .disabled(engine.isPlaying || recording.isRecording)
            }
        }
    }

    /// MPE out (W5b): off until an output is chosen; the live track's notes then go out as a
    /// lower zone, pressure and slide following the body.
    private var mpeMenu: some View {
        Menu("MPE Out", systemImage: "pianokeys") {
            ForEach(engine.mpe.destinations) { destination in
                Button { engine.mpe.toggle(destination) } label: {
                    if engine.mpe.isChosen(destination) {
                        Label(destination.name, systemImage: "checkmark")
                    } else {
                        Text(destination.name)
                    }
                }
            }
            Divider()
            sourceMenu("Pressure", current: engine.mpe.pressureSource) { engine.mpe.setPressure($0) }
            sourceMenu("Slide", current: engine.mpe.slideSource) { engine.mpe.setSlide($0) }
            if engine.mpe.bodyExpressionWaitsForSharing {
                // A sentence, not a control: it says where the switch is.
                Section("Pressure and Slide follow the body only while Share Body Data is on (Connections).") {}
            }
        }
        .disabled(engine.mpe.destinations.isEmpty)
    }

    private func sourceMenu(_ title: String, current: ModulationSource?,
                            choose: @escaping (ModulationSource?) -> Void) -> some View {
        Menu("\(title): \(MIDIMPEOutput.title(current))") {
            Button { choose(nil) } label: {
                if current == nil { Label("Off", systemImage: "checkmark") } else { Text("Off") }
            }
            ForEach(MIDIMPEOutput.bodySources, id: \.self) { source in
                Button { choose(source) } label: {
                    if current == source {
                        Label(MIDIMPEOutput.title(source), systemImage: "checkmark")
                    } else {
                        Text(MIDIMPEOutput.title(source))
                    }
                }
            }
        }
    }

    static func offsetTitle(_ milliseconds: Double) -> String {
        milliseconds == 0 ? "None" : NumberText.signed(milliseconds, decimals: 0, unit: "ms")
    }
}

/// Keep the same buttons, keyboard shortcuts and accessibility order when a narrow
/// window needs a second row. Only the layout changes.
private struct SurfaceLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let grid = SurfaceBarRows(count: subviews.count, available: proposal.width)
        var height = SurfaceBarRows.target
        for index in subviews.indices {
            let item = ProposedViewSize(width: grid.cell(at: index).width, height: nil)
            height = max(height, subviews[index].sizeThatFits(item).height)
        }
        return CGSize(width: grid.width, height: height * CGFloat(grid.rows))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let grid = SurfaceBarRows(count: subviews.count, available: bounds.width)
        let height = bounds.height / CGFloat(grid.rows)
        for index in subviews.indices {
            let cell = grid.cell(at: index)
            let point = CGPoint(x: bounds.minX + cell.leading, y: bounds.minY + CGFloat(cell.row) * height)
            subviews[index].place(at: point, anchor: .topLeading,
                                  proposal: ProposedViewSize(width: cell.width, height: height))
        }
    }
}

private struct SurfaceBar: View {
    @Binding var selection: StudioView.Surface
    @Binding var arrangeOnly: Bool
    let focusArrangement: () -> Void

    private static var items: [StudioView.Surface] { [.instrument, .tracks, .arrange, .session, .mixer, .field, .cycles] }

    var body: some View {
        if arrangeOnly {
            Button {
                arrangeOnly = false
            } label: {
                Label("Show All Views", systemImage: "square.grid.2x2")
                    .frame(maxWidth: .infinity, minHeight: SurfaceBarRows.target)
                    .contentShape(.interaction, Rectangle())
            }
                .buttonStyle(ToolButtonStyle())
                .accessibilityIdentifier("studio.showAllViews")
                .accessibilityHint("Shows the view bar and restores preview windows. Playback continues.")
                .frame(maxWidth: .infinity)
                .background(Theme.Color.surface)
        } else {
            tabs
        }
    }

    private var tabs: some View {
        SurfaceLayout {
            ForEach(Array(Self.items.enumerated()), id: \.element) { index, surface in
                if surface == .arrange {
                    cell(surface)
                        .shortcut(.view(index))
                        .contextMenu {
                            Button("Arrange Only", systemImage: "rectangle.expand.vertical") { focusArrangement() }
                                .accessibilityIdentifier("studio.arrangeOnly")
                        }
                        .accessibilityHint("Hold or choose Arrange Only from the song menu to hide other views and previews.")
                        .accessibilityAction(named: "Arrange Only") { focusArrangement() }
                } else {
                    // Arrange already has a long-press action. Give all other buttons the
                    // large viewer directly, without installing it on their labels.
                    cell(surface)
                        .accessibilityShowsLargeContentViewer()
                        .shortcut(.view(index))
                }
            }
        }
        .padding(.horizontal, Theme.Space.xs)
        .padding(.vertical, Theme.Space.xs)
        .background(Theme.Color.surface)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.Color.border).frame(height: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .dynamicTypeSize(...Theme.Accessibility.denseStripLimit)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Views")
        // VoiceOver says "tab, 2 of 7" as on a system tab bar (audit 2026-11-19, UX #13).
        .accessibilityAddTraits(.isTabBar)
    }

    private func cell(_ surface: StudioView.Surface) -> some View {
        let chosen = selection == surface
        return Button { selection = surface } label: {
            VStack(spacing: Theme.Space.xxs) {
                Image(systemName: surface.symbol)
                    .font(Theme.Font.label)
                    .accessibilityHidden(true)
                // One line, shrunk before it is cut: "Cycle Tones" is the widest word of the seven.
                Text(surface.title)
                    .font(Theme.Font.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: SurfaceBarRows.target, maxHeight: .infinity)
            .contentShape(.interaction, Rectangle())
        }
        .buttonStyle(SurfaceCellStyle(isChosen: chosen))
        .accessibilityIdentifier("studio.surface.\(surface.rawValue)")
        .animation(Theme.Motion.quick, value: chosen)
        .accessibilityLabel(surface.title)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// A cell of the bar of views: the chosen one is the off-white tile with a black label, as every
/// chosen control; the others are plain symbol and word, so seven share a phone's width without
/// seven frames. Draw gutters inside the buttons to preserve the entire touch area.
private struct SurfaceCellStyle: ButtonStyle {
    let isChosen: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isChosen ? Theme.Color.onAccent : Theme.Color.text)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.medium)
                    .fill(isChosen ? Theme.Color.text : Theme.Color.surface)
                    .padding(Theme.Space.xxs / 2)
                    .allowsHitTesting(false)
            )
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? Theme.Motion.pressedOpacity : 1)
            .animation(Theme.Motion.quick, value: configuration.isPressed)
    }
}

/// The locate keys of the hardware keyboard (`ShortcutMap`): Return to bar 1, comma a bar back,
/// period a bar forward — through the transport's locate, as the ruler's tap goes, and refused
/// while a take records or an export is written. Buttons nobody sees, so the keys reach them;
/// they read the playhead only when a key is pressed, never in a body (Law 6).
private struct LocateKeys: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(ProjectStore.self) private var store
    @Environment(RecordController.self) private var recording
    @Environment(DocumentController.self) private var documents

    private static let actions: [ShortcutMap.Action] = [.toStart, .barBack, .barForward, .markerBack, .markerForward]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.actions, id: \.self) { action in
                Button { go(action) } label: { EmptyView() }
                    .shortcut(action)
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func go(_ action: ShortcutMap.Action) {
        guard TimelineGeometry.mayLocate(recording: recording.isRecording, exporting: documents.isExporting) else { return }
        let project = store.project
        let heard = engine.heardTick(in: project)
        let from = engine.isPlaying && heard.isFinite ? MusicalTime.integer(heard.rounded(.down)) : engine.restingTick
        switch action {
        case .markerBack, .markerForward:
            guard let marker = ShortcutMap.marker(action, from: from, markers: project.markers.map(\.tick)) else { return }
            engine.locate(to: marker)
        default:
            engine.locate(to: ShortcutMap.locate(action, from: from, meter: engine.playedMeterMap(of: project)))
        }
    }
}

/// What the transport's Play key does, in one place for the key and for VoiceOver's Magic Tap:
/// restart audio that stalled, call off a jam start that waits for its bar line (a guest then sits
/// out until Play or the host's next start), stop (a running
/// take ends with the song), or play, on the jam's next bar line where this phone hosts one.
/// Nothing while audio could not start, when the key is dimmed.
@MainActor
enum PlayStopKey {
    /// This device will start by itself on a bar line and nothing sounds yet.
    static func waits(engine: AudioEngine, jam: JamSession?) -> Bool {
        guard let jam, !engine.isPlaying else { return false }
        return jam.startIsPlanned
    }

    static func press(engine: AudioEngine, recording: RecordController, jam: JamSession?) {
        switch ShortcutMap.TransportPress.action(stalled: engine.isStalled, running: engine.isRunning,
                                                 pending: waits(engine: engine, jam: jam), playing: engine.isPlaying) {
        case .restart: engine.restartAudio()
        case .unavailable: return
        case .cancelPending: JamRegistry.shared.stoppedByHand(engine)
        case .stop: Task { await recording.stopTransport() }
        case .start:
            if jam?.playOnTheNextBar() != true { engine.play() }
        }
    }
}

extension View {
    /// The hardware key `ShortcutMap` gives `action`, on the control that does it (also the note
    /// editor's Undo and Redo, audit A3 #1).
    @ViewBuilder func shortcut(_ action: ShortcutMap.Action) -> some View {
        if let key = ShortcutMap.key(for: action) {
            keyboardShortcut(KeyEquivalent(key.character), modifiers: key.modifiers)
        } else {
            self
        }
    }
}

extension ShortcutMap.Key {
    var modifiers: EventModifiers {
        var held: EventModifiers = []
        if command { held.insert(.command) }
        if shift { held.insert(.shift) }
        return held
    }
}

/// The transport's existing StatusStrip joins this warning to any concurrent alerts.
private struct MIDIInputStatus: View {
    @Environment(MIDIInput.self) private var midi
    let detailed: Bool

    var body: some View {
        if let warning = midi.inputWarning {
            if detailed {
                Text(warning)
                ForEach(Array(midi.waitingInputs.enumerated()), id: \.offset) { _, name in
                    Text("Waiting · \(name)")
                }
                ForEach(Array(midi.failedInputs.enumerated()), id: \.offset) { _, name in
                    Text("Connection failed · \(name)")
                }
            } else {
                Text(warning)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.warning)
                    .padding(.bottom, Theme.Space.xxs)
                    .accessibilityIdentifier("studio.midiInputWarning")
            }
        }
    }
}

/// How many MIDI 2.0 messages the engine could not hear — its own leaf, because the count moves
/// while a controller plays and the Song menu must not rebuild with it (Law 6).
private struct MIDI2UnheardLine: View {
    @Environment(MIDIInput.self) private var midi

    var body: some View {
        if midi.midi2Enabled, midi.unheardCount > 0 {
            Text("\(midi.unheardCount) messages without a MIDI 1.0 equivalent were not heard")
        }
    }
}

private extension ScenePresence.Phase {
    /// A phase the system adds later counts as the background: a lamp left lit by an app that may
    /// be suspended is the harm, a rig let go too early only waits for the next Play.
    init(_ phase: ScenePhase) {
        switch phase {
        case .active: self = .active
        case .inactive: self = .inactive
        case .background: self = .background
        @unknown default: self = .background
        }
    }
}

private extension SongMenu {
    func openBossaNova() {
        Task {
            await recording.finishTakes()
            guard documents.startBossaNova(writing: true) else { return }
            engine.forgetCue()
            engine.stop()
        }
    }
}

private extension MixLoudness.Report {
    var needsAttention: Bool {
        truePeak > -1 || !reachedTarget || clippedSamples > 0 || silencedSamples > 0
    }

    /// The export line and VoiceOver use the same counts with different separators.
    func sampleChanges(separator: String) -> String {
        var text = ""
        if clippedSamples > 0 {
            text += separator + "Clipped samples: " + NumberText.string(Double(clippedSamples), decimals: 0)
        }
        if silencedSamples > 0 {
            text += separator + "Invalid samples replaced with silence: "
                + NumberText.string(Double(silencedSamples), decimals: 0)
        }
        return text
    }
}
