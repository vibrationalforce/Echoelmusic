import EchoelCore
import EchoelDSP
import SwiftUI

/// The song on a bar timeline: one lane per track, its clips and audio laid out where they
/// play. Tap empty space to place the track's clip at that bar — or, on an audio track, to
/// import a file there; tap a clip to edit its notes, drag a clip or audio region to move it
/// onto the magnet (Snap, shared with the note editor: Off to the tick, Bar, Beat, 1/8 … 1/128,
/// triplets), hold for Snap, Duplicate, Duplicate as Linked, Make Unique, Split at Playhead, Consolidate and Delete. One drag is one
/// undo step, and so is each of those.
/// Tap or drag along the ruler to say where the song plays from: stopped, that bar (on the magnet)
/// becomes the cue — Play starts there, Stop returns there, a second Stop goes back to bar 1;
/// playing, the song moves there when the finger lifts. Locked while a take records or an export is
/// written. VoiceOver reaches the ruler as one adjustable "Play from, Bar N".
/// A video part shows its hits (CUT): where the picture cuts and where a sound in its own audio
/// begins. With Snap to Hits a dragged clip or audio region lands on a hit within reach instead of
/// the bar, and Place at Next Hit moves one to the next hit.
/// Its body reads no playhead, so nothing here rebuilds while the song plays: the playhead line
/// over the lanes is a leaf of its own (`PlayheadLine`), the one view on this page that polls it.
/// Two fingers zoom time and track heights independently; the ruler offers the same axes to VoiceOver. The ruler, the lanes and the
/// playhead line sit in ONE horizontal scroll view and draw with ONE ticks-per-point, so they
/// never drift apart at any zoom; a drag spans as many ticks as the points it covers at that zoom.
/// The zoom is kept on this device, never in the song, and is not an edit. Arrange opens where it
/// was left in this window, not at bar 1; only when the playhead moved while another view was open
/// does it open on where Play starts — stopped, with Follow Playhead on, and if that would be out
/// of sight from the kept place (`ArrangePaging`).
struct ArrangeView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var liveEngine
    @Environment(RecordController.self) private var liveRecording
    @Environment(StudioRouter.self) private var router
    @Environment(DocumentController.self) private var documents
    /// The video files' hits; they change only when a file's search ends.
    @Environment(VideoHits.self) private var videoHits: VideoHits?
    @AppStorage(ArrangeView.snapsToHitsKey) private var snapsToHits = true
    @AppStorage(SnapGrid.storageKey) private var snap: SnapGrid = .standard
    /// Opens the note editor on this clip of this track.
    let open: (TrackID, ClipID) -> Void
    /// Asks for an audio file to place on a track at a tick — or, on a video track, a video.
    let importAudio: (TrackID, Tick) -> Void

    @ScaledMetric(relativeTo: .body) private var nameWidth: CGFloat = 96
    var canvas = EditorCanvasZoom(.arrange)
    /// Whether the modulation rows show under their tracks, kept on this device. Hidden, the
    /// routes still play; the button in the arrangement toolbar shows them again (Michael on 10084: the rows
    /// stay in view and take the room).
    @AppStorage("arrange.showsModulation") private var showsModulation = true
    /// Whether the lanes page along with the playhead while the song plays, kept on this device
    /// (Michael on 10085: the song ran on past the screen's edge).
    @AppStorage("arrange.followsPlayhead") private var followsPlayhead = true
    /// What the lanes show now, read by the follower; not observed, so a scroll redraws nothing.
    @State private var viewport = ArrangeViewport()
    /// The height Arrange has on screen, so the track rows can share what the lanes leave free.
    @State private var visibleHeight: CGFloat = 0
    @State private var loopEdit: SongLoopEdit?
    private var contacts: ArrangeContacts { canvas.contacts }
    /// Empty bars drawn past the song's end, so there is always room to place the next clip.
    private static let spareBars = 8

    var body: some View {
        let project = store.project
        let bars = Arranging.songBars(of: project) + Self.spareBars
        // The first bar is `pointsPerBar` wide; every later one as wide as its ticks (a 7/8 bar
        // after 4/4 is narrower), so x stays proportional to musical time. One scale for the
        // ruler, every lane and the playhead line.
        let meter = project.meterMap
        let shown = canvas.scale.x
        let pointsPerBar = CGFloat(ArrangeZoom.pointsPerBar(shown))
        let ticksPerPoint = ArrangeZoom.ticksPerPoint(shown, meter: meter)
        let laneWidth = CGFloat(Double(meter.tick(ofBar: Int64(bars))) / ticksPerPoint)
        let files = videoHits?.files ?? [:]
        let hits = Hits.ticks(in: project, files: files)
        ScrollView(.vertical) {
            HStack(alignment: .top, spacing: 0) {
                nameColumn(project, hits: hits)
                laneColumn(project, bars: bars, pointsPerBar: pointsPerBar, ticksPerPoint: ticksPerPoint,
                           laneWidth: laneWidth, files: files, hits: hits)
            }
            if project.tracks.isEmpty {
                Text("Add a track below. Tap an empty bar to create a clip or import a file.")
                    .font(Theme.Font.body)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .padding(Theme.Space.l)
            }
        }
        .background(Theme.Color.background)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
        .canvasRows(canvas)
        .background { canvas.observer(gutter: nameWidth, header: Self.headerHeight) }
        .environment(\.arrangeVerticalZoom, canvas.scale.y)
        .sheet(item: $loopEdit) { edit in
            SongLoopEditor(edit: edit)
        }
        .environment(contacts)
        .environment(\.arrangeRowHeight, rowHeight(project))
        .safeAreaInset(edge: .bottom, spacing: 0) { arrangeBar }
        // A video file added to the song is searched for its hits once, off the main thread.
        .task(id: videoMedia(of: project)) {
            videoHits?.find(in: store.project) { documents.mediaURL($0) }
        }
        .onAppear { noteFollow(followsPlayhead) }
    }

    /// Follow Playhead as it stands goes to the diagnostics log each time Arrange shows and each
    /// time it is switched, so a shared log says whether the lanes followed the playhead.
    private func noteFollow(_ on: Bool) {
        DiagnosticLog.app.note(DiagnosticReport.Event.followPlayhead, [("on", on ? 1 : 0)])
    }

    /// "1 bar", "4 bars": the song's length and a clip's, said and shown.
    static func barsLabel(_ bars: Int) -> String {
        bars == 1 ? "1 bar" : "\(bars) bars"
    }

    private var canEditLoop: Bool {
        TimelineGeometry.mayLocate(recording: liveRecording.isRecording,
                                   exporting: documents.isExporting)
    }

    private var loopLabel: String {
        guard let region = liveEngine.loopRegion else { return "All" }
        let meter = store.project.meterMap
        let first = meter.bar(at: region.lowerBound) + 1
        let last = meter.bar(at: region.upperBound - 1) + 1
        return first == last ? "Bar \(first)" : "\(first)–\(last)"
    }

    private func editLoop() {
        guard canEditLoop else { return }
        let bars = Arranging.songBars(of: store.project)
        loopEdit = SongLoopEdit(generation: store.documentGeneration, meter: store.project.meterMap,
                                selection: ArrangementLoopBars(region: liveEngine.loopRegion,
                                    songBars: bars, visibleBars: bars + Self.spareBars, meter: store.project.meterMap))
    }

    /// The names on the left: the song's length over the ruler, then every track and its lanes.
    /// Apart from `body` so each expression stays small enough to type-check.

    private func nameColumn(_ project: Project, hits: [Tick]) -> some View {
        VStack(spacing: Theme.Space.hairline * canvas.scale.y) {
            Button { editLoop() } label: {
                VStack(spacing: 0) {
                    Text(liveEngine.loopsSong ? "Loop on" : "Loop off").font(Theme.Font.caption)
                    Text(loopLabel).font(Theme.Font.caption).lineLimit(1).minimumScaleFactor(0.7)
                }
                .foregroundStyle(liveEngine.loopsSong ? Theme.Color.accent : Theme.Color.textSecondary)
                .frame(maxWidth: .infinity)
                .frame(height: LoopStrip.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit loop bars")
            .accessibilityValue(loopLabel + (liveEngine.loopsSong ? ", on" : ", off"))
            .accessibilityHint("Set the first and last bar without dragging.")
            .disabled(!canEditLoop)
            Text(Self.barsLabel(Arranging.songBars(of: project)))
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(height: Self.rulerRowHeight)
                .accessibilityLabel("Song length " + Self.barsLabel(Arranging.songBars(of: project)))
                .contextMenu {
                    AutomateMenu(owner: .master)
                    ModulateMenu(owner: .master)
                }
            ForEach(project.tracks) { track in
                trackName(track, showsHits: !hits.isEmpty)
                ForEach(track.takeLanes) { row in TakeLaneName(row: row) }
                ForEach(Self.lanes(of: .track(track.id), in: project), id: \.target) { lane in
                    AutomationName(lane: lane)
                }
                ForEach(shownRoutes(of: .track(track.id), in: project)) { route in
                    ModulationName(route: route)
                }
            }
            ForEach(Self.lanes(of: .master, in: project), id: \.target) { lane in
                AutomationName(lane: lane)
            }
            ForEach(shownRoutes(of: .master, in: project)) { route in
                ModulationName(route: route)
            }
        }
        .frame(width: nameWidth)
    }

    /// The ruler, every lane and the playhead line in ONE horizontal scroll view, at one scale.
    private func laneColumn(_ project: Project, bars: Int, pointsPerBar: CGFloat, ticksPerPoint: Double,
                            laneWidth: CGFloat, files: [MediaID: Hits.FileHits], hits: [Tick]) -> some View {
        let meter = project.meterMap
        return ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: Theme.Space.hairline * canvas.scale.y) {
                LoopStrip(meter: meter, ticksPerPoint: ticksPerPoint, width: laneWidth,
                          endTick: meter.tick(ofBar: Int64(bars)), edit: editLoop)
                RulerLocator(bars: bars, meter: meter, ticksPerPoint: ticksPerPoint, width: laneWidth)
                    .canvasZoomActions(canvas)
                    .overlay(alignment: .bottomLeading) {
                        MarkerStrip(markers: project.markers, meter: meter, ticksPerPoint: ticksPerPoint)
                        if let film = project.film, !film.points.isEmpty {
                            FilmPointStrip(film: film, project: project, ticksPerPoint: ticksPerPoint)
                        }
                    }
                    .contextMenu { MarkerAddButton() }
                ForEach(project.tracks) { track in
                    ArrangeLane(track: track, project: project, pointsPerBar: pointsPerBar,
                                open: open, importAudio: importAudio, files: files, hits: hits)
                        .frame(width: laneWidth, height: rowHeight(project))
                    ForEach(track.takeLanes) { row in
                        TakeLane(track: track, project: project, row: row, pointsPerBar: pointsPerBar)
                            .frame(width: laneWidth, height: TakeLanes.rowHeight * canvas.scale.y)
                    }
                    ForEach(Self.lanes(of: .track(track.id), in: project), id: \.target) { lane in
                        AutomationRow(lane: lane, signature: project.timeSignature, pointsPerBar: pointsPerBar)
                            .frame(width: laneWidth, height: Theme.Size.trackRowHeight * canvas.scale.y)
                    }
                    ForEach(shownRoutes(of: .track(track.id), in: project)) { route in
                        ModulationLane(route: route)
                            .frame(width: laneWidth, height: Theme.Size.trackRowHeight * canvas.scale.y)
                    }
                }
                ForEach(Self.lanes(of: .master, in: project), id: \.target) { lane in
                    AutomationRow(lane: lane, signature: project.timeSignature, pointsPerBar: pointsPerBar)
                        .frame(width: laneWidth, height: Theme.Size.trackRowHeight * canvas.scale.y)
                }
                ForEach(shownRoutes(of: .master, in: project)) { route in
                    ModulationLane(route: route)
                        .frame(width: laneWidth, height: Theme.Size.trackRowHeight * canvas.scale.y)
                }
            }
            .overlay(alignment: .topLeading) {
                PlayheadLine(ticksPerPoint: ticksPerPoint)
            }
        }
        .canvasColumns(canvas) { viewport.visible = $0 }
        .background {
            PlayheadFollower(ticksPerPoint: ticksPerPoint, follows: followsPlayhead && !canvas.isPinching, contentWidth: Double(laneWidth),
                             viewport: viewport, position: canvas.horizontalPosition)
        }
    }

    /// Arrange actions below the lanes. Zoom uses a pinch or the ruler’s VoiceOver actions.
    private var arrangeBar: some View {
        HStack(spacing: Theme.Space.s) {
            MarkerAddButton(compact: true)
            modulationToggle
            followToggle
            Spacer(minLength: 0)
            ArrangeTrackTools()
        }
        .padding(.horizontal, Theme.Space.s)
        .background(Theme.Color.surface)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.Color.border).frame(height: 1)
        }
    }

    /// Turns the lanes' paging with the playhead on or off — while the song plays, and when Arrange
    /// opens stopped after the playhead moved elsewhere; drawn as on while it follows.
    private var followToggle: some View {
        Button {
            let on = !followsPlayhead
            followsPlayhead = on
            noteFollow(on)
        } label: {
            Image(systemName: "arrow.right.to.line")
                .font(Theme.Font.label)
                .foregroundStyle(followsPlayhead ? Theme.Color.accent : Theme.Color.textTertiary)
                .frame(width: Theme.Size.touch, height: Theme.Size.touch)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Follow Playhead")
        .accessibilityValue(followsPlayhead ? "On" : "Off")
        .accessibilityHint("While the song plays, the lanes turn the page when the playhead reaches the edge. Stopped, Arrange opens on the playhead if it moved while another view was open.")
    }

    /// Shows or hides the modulation rows; drawn as on while they show.
    private var modulationToggle: some View {
        Button { showsModulation.toggle() } label: {
            Image(systemName: "waveform.path.ecg")
                .font(Theme.Font.label)
                .foregroundStyle(showsModulation ? Theme.Color.accent : Theme.Color.textTertiary)
                .frame(width: Theme.Size.touch, height: Theme.Size.touch)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Modulation Rows")
        .accessibilityValue(showsModulation ? "Shown" : "Hidden")
        .accessibilityHint("Shows or hides the modulation rows under the tracks. Hidden routes still play.")
    }

    private func videoMedia(of project: Project) -> [MediaID] {
        project.media.filter { $0.kind == .video }.map(\.id)
    }

    /// A track name's hold menu; a video track with hits also switches Snap to Hits.
    /// A track's name in the names column, with its menu on a long press.
    private func trackName(_ track: Track, showsHits: Bool) -> some View {
        let playable = track.kind == .instrument
        let selected = playable && liveEngine.liveTrackID(in: store.project) == track.id
        let label = Text(track.name)
            .font(Theme.Font.label)
            .foregroundStyle(Theme.Color.text)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, Theme.Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: rowHeight(store.project))
            .background(Theme.Color.surface)
            .overlay(alignment: .leading) {
                if selected { Rectangle().fill(Theme.Color.accent).frame(width: 3).accessibilityHidden(true) }
            }
        return Group {
            if playable && !liveRecording.isRecording {
                Button {
                    guard !contacts.blocksEdits else { return }
                    Task { await liveRecording.chooseLiveInstrument(track.id) }
                } label: { label }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityHint("Play this track on the keys. Hold for track actions.")
            } else {
                label.accessibilityHint("Hold for track actions.")
            }
        }
            .contextMenu { trackMenu(track, showsHits: showsHits) }
            .accessibilityLabel(track.name)
            .accessibilityActions {
                if playable {
                    Button("New Clip at End") { append(nil, to: track.id, accessibilityAction: true) }
                    ForEach(track.clips) { clip in
                        Button("Link \(clip.name) at End") { append(clip.id, to: track.id, accessibilityAction: true) }
                    }
                }
                if track.kind != .video {
                    Button("Effects") { router.sheet = .effects(track.id) }
                }
            }
            .accessibilityAction(named: "Rename Track") { router.sheet = .rename(.track(track.id)) }
    }

    @ViewBuilder private func trackMenu(_ track: Track, showsHits: Bool) -> some View {
        if track.kind == .instrument {
            Button("New Clip at End", systemImage: "plus.square") { append(nil, to: track.id) }
                .disabled(!canEditLoop)
            if !track.clips.isEmpty {
                Menu("Link Clip at End", systemImage: "link") {
                    ForEach(track.clips) { clip in
                        Button(clip.name) { append(clip.id, to: track.id) }
                    }
                }
                .disabled(!canEditLoop)
            }
        }
        Button("Rename Track…", systemImage: "pencil") { router.sheet = .rename(.track(track.id)) }
        if track.kind != .video {
            Button("Effects…", systemImage: "slider.horizontal.3") { router.sheet = .effects(track.id) }
        }
        SnapPicker(snap: $snap)
        if track.kind == .video, showsHits {
            Toggle("Snap to Hits", systemImage: "scope", isOn: $snapsToHits)
        }
        AutomateMenu(owner: .track(track.id))
        ModulateMenu(owner: .track(track.id))
    }

    private func append(_ existing: ClipID?, to track: TrackID, accessibilityAction: Bool = false) {
        guard contacts.canAppendClip(editable: canEditLoop, accessibilityAction: accessibilityAction) else {
            return ArrangeSpeech.say("Finish recording, exporting or zooming before adding a clip.")
        }
        guard let edit = Arranging.appendClip(existing, to: track, in: store.project) else {
            return ArrangeSpeech.say("Clip unavailable or too close to the end of the timeline.")
        }
        guard documents.attempt(edit.commands, title: existing == nil ? "New Clip" : "Link Clip") else { return }
        if existing == nil {
            open(track, edit.clip)
        } else {
            ArrangeSpeech.say("Linked at " + ArrangeSpeech.position(edit.start, meter: store.project.meterMap))
        }
    }
}

/// Changing tabs never changes the sound. Show the explicit handoff only while a
/// Session launch is pending or a track is detached, including a stopped Session clip.
private struct ArrangeTrackTools: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(DocumentController.self) private var documents
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let overridden = !engine.session.detached.isEmpty || !engine.session.queued.isEmpty
        if overridden {
            Button { engine.backToArrangement() } label: {
                ViewThatFits(in: .horizontal) {
                    Label("Back to Arrangement", systemImage: "arrow.uturn.backward.circle").fixedSize()
                    Label("Arrange", systemImage: "arrow.uturn.backward.circle").fixedSize()
                    Image(systemName: "arrow.uturn.backward.circle")
                }
            }
            .buttonStyle(ToolButtonStyle(isActive: true))
            .accessibilityLabel("Back to Arrangement")
            .accessibilityHint("Cancels queued clips and returns Session tracks to the timeline without stopping playback.")
        }
        if overridden || typeSize.isAccessibilitySize {
            AddTrackMenu().labelStyle(.iconOnly)
                .frame(width: Theme.Size.touch)
                .accessibilityLabel("Add Track")
                .disabled(recording.isRecording || documents.isExporting)
        } else {
            AddTrackMenu()
                .frame(maxWidth: 180)
                .disabled(recording.isRecording || documents.isExporting)
        }
    }
}

/// The same command for a held block and its VoiceOver actions. It changes only
/// the transport's temporary loop, never the material or the Session overrides.
private struct ArrangeBlockLoopButton: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(DocumentController.self) private var documents
    let target: Arranging.LoopBlock
    let track: TrackID

    private var editable: Bool {
        TimelineGeometry.mayLocate(recording: recording.isRecording, exporting: documents.isExporting)
    }

    var body: some View {
        let generation = store.documentGeneration
        Button("Loop These Bars", systemImage: "repeat") {
            guard editable, generation == store.documentGeneration,
                  let range = target.bars(on: track, in: store.project) else { return }
            let meter = store.project.meterMap
            engine.selectArrangementLoop(range, meter: meter, source: "block")
            let first = meter.bar(at: range.lowerBound) + 1
            let last = meter.bar(at: range.upperBound - 1) + 1
            let bars = first == last ? "bar \(first)" : "bars \(first) to \(last)"
            ArrangeSpeech.say(engine.timecodeRuns ? "Loop \(bars) after timecode stops" : "Loop \(bars)")
        }
        .disabled(!editable)
    }
}

extension ArrangeView {
    /// The song's lanes that belong to `owner`, in the order they were made.
    static func lanes(of owner: ParameterAddress.Owner, in project: Project) -> [AutomationLane] {
        project.automation.filter { $0.target.owner == owner }
    }

    /// The modulation routes that move one owner's values, each shown as a row under its lanes.
    static func routes(of owner: ParameterAddress.Owner, in project: Project) -> [ModulationRoute] {
        project.modRoutes.filter { $0.target.owner == owner }
    }

    /// A track row's height: the room the ruler, the controls and the lanes of fixed height leave,
    /// shared by the tracks — never less than a row always was, never more than twice it. The
    /// 10083 recording showed six rows over an empty half screen with names too small to read.
    private func rowHeight(_ project: Project) -> CGFloat {
        Self.rowHeight(project, visible: visibleHeight, showsModulation: showsModulation) * canvas.scale.y
    }

    /// The routes shown as rows: all of the owner's, or none while the rows are hidden.
    private func shownRoutes(of owner: ParameterAddress.Owner, in project: Project) -> [ModulationRoute] {
        showsModulation ? Self.routes(of: owner, in: project) : []
    }

    static func rowHeight(_ project: Project, visible: CGFloat, showsModulation: Bool = true) -> CGFloat {
        let base = Theme.Size.trackRowHeight
        guard !project.tracks.isEmpty, visible.isFinite, visible > 0 else { return base }
        var fixed = headerHeight + Theme.Size.touch
        for track in project.tracks {
            fixed += CGFloat(track.takeLanes.count) * TakeLanes.rowHeight
            fixed += CGFloat(lanes(of: .track(track.id), in: project).count
                             + (showsModulation ? routes(of: .track(track.id), in: project).count : 0)) * base
        }
        fixed += CGFloat(lanes(of: .master, in: project).count
                         + (showsModulation ? routes(of: .master, in: project).count : 0)) * base
        let share = (visible - fixed) / CGFloat(project.tracks.count)
        return Swift.min(Swift.max(share, base), base * 2)
    }

    /// Whether a dragged clip or region lands on a hit within reach (CUT): kept on this device, on at first.
    nonisolated static let snapsToHitsKey = "arrange.snapToHits"
    /// How near a hit, in points, a dragged start must come to land on it.
    static let hitReach: CGFloat = 12
    /// The ruler row is a tap target, so at least a touch target high; the numbers keep their own
    /// height at its foot, and the names column gives the same height to its first cell.
    static let rulerRowHeight = Swift.max(Theme.Size.rulerHeight, Theme.Size.touch)

    private static let headerHeight = LoopStrip.height + Theme.Space.hairline + rulerRowHeight

    /// The hit a start dragged to `tick` lands on; nil with snapping off or no hit within reach.
    static func hit(near tick: Tick, in hits: [Tick], ticksPerPoint: Double, snapping: Bool) -> Tick? {
        guard snapping, !hits.isEmpty, ticksPerPoint.isFinite, ticksPerPoint > 0 else { return nil }
        return Hits.nearest(to: tick, in: hits, tolerance: Tick((Double(hitReach) * ticksPerPoint).rounded()))
    }
}

/// The one magnet as a hold-menu choice: Off (to the tick), Bar, Beat, 1/8 … 1/128 and the
/// triplets — the same setting the note editor's Snap shows (`SnapGrid`).
struct SnapPicker: View {
    @Binding var snap: SnapGrid

    var body: some View {
        Picker(selection: $snap) {
            ForEach(SnapGrid.allCases, id: \.self) { choice in
                Text(choice.title).tag(choice).accessibilityLabel(choice.spokenTitle)
            }
        } label: {
            Label("Snap \(snap.title)", systemImage: "square.grid.3x1.below.line.grid.1x2")
        }
        .pickerStyle(.menu)
        .accessibilityLabel("Snap")
        .accessibilityValue(snap.spokenTitle)
    }
}

extension SnapGrid {
    /// Where a block dragged from `start` by `translation` points shows while the finger is down:
    /// on the magnet's line, so what lifts is what was seen.
    /// The rule is `ArrangeZoom.previewPoints`, the same one the drop commits with.
    func previewOffset(from start: Tick, translation: CGFloat, ticksPerPoint: Double, meter: MeterMap) -> CGFloat {
        CGFloat(ArrangeZoom.previewPoints(from: start, dragged: Double(translation), ticksPerPoint: ticksPerPoint,
                                          snap: self, meter: meter))
    }
}

/// Bar numbers along the top, at the bar lines of the song's meter.
private struct BarRuler: View {
    let bars: Int
    let meter: MeterMap
    let ticksPerPoint: Double
    let width: CGFloat

    var body: some View {
        Canvas { [meter, ticksPerPoint] context, size in
            for bar in 0..<bars {
                let x = CGFloat(Double(meter.tick(ofBar: Int64(bar))) / ticksPerPoint)
                context.fill(Path(CGRect(x: x, y: size.height - 6, width: 1, height: 6)),
                             with: .color(Theme.Color.border))
                context.draw(Text("\(bar + 1)").font(Theme.Font.caption).foregroundStyle(Theme.Color.textSecondary),
                             at: CGPoint(x: x + 4, y: size.height / 2), anchor: .leading)
            }
        }
        .frame(width: width, height: Theme.Size.rulerHeight)
        .background(Theme.Color.surface)
        .accessibilityHidden(true)
    }
}

/// The ruler row: the bar numbers, the line where Play starts (the cue), and the touch that moves
/// it — the earlier app's ruler locator (AE-7), ported onto this engine. `BarRuler` stays a cold
/// picture; this leaf owns the three new jobs: the touch, the cue line, the VoiceOver control.
///
/// A tap or a drag lands on the magnet's line (`SnapGrid`, shared with the editors) when the finger
/// lifts — ONE locate per touch, never one per frame. While the finger is down a line shows where
/// it will land; that position is `@GestureState`, so it lives in this leaf alone and resets itself
/// when the scroll view takes the touch. Stopped, the locate sets the cue and the playhead; playing,
/// the song moves there at once (`AudioEngine.locate`). A drag that starts on the ruler does not
/// scroll the page — the lanes do.
///
/// ⛔ Locked while a take records or an export is written (`TimelineGeometry.mayLocate`): a take
/// counts its time from the transport, and a jump mid-take writes what was played at bar 2 at bar 7.
/// VoiceOver hears why in the hint.
///
/// Reads the cue and whether the song plays — both change with a press, never with the clock — and
/// never the moving playhead (Law 6); VoiceOver's step reads it in its action.
/// The loop strip above the ruler (2026-11-27): drag across it to draw the bars the song loops
/// over, as on a cycle bar; a tap on the drawn bars turns the loop on or off; the menu goes back
/// to the whole song. The bars snap to bar lines (`Arranging.loopRegion`). Locked while a take
/// records or an export is written, as the ruler is: a take's passes are cut at the loop.
///
/// Reads the drawn region and the loop switch — both change with a press, never with the clock
/// (Law 6).
private struct LoopStrip: View {
    @Environment(ArrangeContacts.self) private var contacts
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(DocumentController.self) private var documents
    /// Where the drag started and where the finger is, in points along the strip.
    @GestureState private var drawing: (from: CGFloat, to: CGFloat)? = nil
    let meter: MeterMap
    let ticksPerPoint: Double
    let width: CGFloat
    let endTick: Tick

    let edit: () -> Void
    static let height: CGFloat = 48

    private var locked: Bool {
        !TimelineGeometry.mayLocate(recording: recording.isRecording, exporting: documents.isExporting)
    }

    var body: some View {
        let region = engine.loopRegion
        ZStack(alignment: .leading) {
            Rectangle().fill(Theme.Color.surface)
            if let drawing, !locked, !contacts.blocksEdits, let shown = self.region(from: drawing.from, to: drawing.to) {
                band(shown, active: true, drawing: true)
            } else if let region {
                band(region, active: engine.loopsSong, drawing: false)
            }
        }
        .frame(width: width, height: Self.height)
        .contentShape(Rectangle())
        // From the first touch, as the ruler's, so the strip draws instead of scrolling the lanes.
        // A touch that hardly moves is a tap: on the drawn bars it turns the loop on or off.
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($drawing) { value, state, _ in
                    guard ArrangeGesture(dx: Double(value.translation.width), dy: Double(value.translation.height)) == .horizontal
                    else { state = nil; return }
                    state = (value.startLocation.x, value.location.x)
                }
                .onEnded { value in
                    guard !locked, !contacts.blocksEdits else { return }
                    let gesture = ArrangeGesture(dx: Double(value.translation.width), dy: Double(value.translation.height))
                    guard gesture != .scroll else { return }
                    if gesture == .tap {
                        guard let tick = stripTick(at: value.startLocation.x) else { return }
                        switch ArrangementLoopBars.tap(at: tick, region: engine.loopRegion, meter: meter) {
                        case .toggle: toggle()
                        case .select(let range): select(range)
                        case .ignore: break
                        }
                        return
                    }
                    guard let drawn = self.region(from: value.startLocation.x, to: value.location.x) else { return }
                    select(drawn)
                }
        )
        .contextMenu {
            Button("Edit Loop Bars…", systemImage: "repeat", action: edit)
            if engine.loopRegion != nil {
                Button("Loop the Whole Song", systemImage: "arrow.left.and.right", action: wholeSong)
            }
            Button(engine.loopsSong ? "Loop Off" : "Loop On", systemImage: "repeat", action: toggle)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loop Region")
        .accessibilityValue((region.map(spoken) ?? "Whole song") + (engine.loopsSong ? ", on" : ", off"))
        .accessibilityHint(locked ? "Locked while recording or exporting." : "Double-tap to edit the first and last bars.")
        .accessibilityAction { edit() }
        .accessibilityAction(named: "Loop the Whole Song") { wholeSong() }
        .accessibilityAction(named: engine.loopsSong ? "Loop Off" : "Loop On") { toggle() }
        .disabled(locked)
    }

    private func toggle() {
        guard !locked else { return }
        engine.setLoopsSong(!engine.loopsSong)
    }

    private func wholeSong() {
        guard !locked else { return }
        engine.selectArrangementLoop(nil, meter: meter, source: "strip")
    }

    private func select(_ range: Range<Tick>) {
        guard !locked, !contacts.blocksEdits else { return }
        engine.selectArrangementLoop(range, meter: meter, source: "strip")
        Theme.Accessibility.announce(Announcement("Loop \(spoken(range))", priority: .normal))
    }

    /// The drawn bars as a band: the accent while the loop is on, an outline while it is off.
    private func band(_ region: Range<Tick>, active: Bool, drawing: Bool) -> some View {
        let start = CGFloat(TimelineGeometry.x(ofTick: region.lowerBound, ticksPerPoint: ticksPerPoint))
        let end = CGFloat(TimelineGeometry.x(ofTick: region.upperBound, ticksPerPoint: ticksPerPoint))
        return RoundedRectangle(cornerRadius: Theme.Radius.small)
            .fill(active ? Theme.Color.accent.opacity(drawing ? 0.35 : 0.5) : Color.clear)
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.small).strokeBorder(Theme.Color.accent, lineWidth: 1))
            .frame(width: Swift.max(end - start, 2), height: Self.height - 6)
            .offset(x: start)
    }

    /// The bars a drag between two points along the strip draws.
    private func region(from: CGFloat, to: CGFloat) -> Range<Tick>? {
        guard let start = stripTick(at: from), let end = stripTick(at: to) else { return nil }
        return Arranging.loopRegion(from: start, to: end, meter: meter)
    }

    private func stripTick(at x: CGFloat) -> Tick? {
        ArrangementLoopBars.stripTick(at: Double(x), ticksPerPoint: ticksPerPoint, endTick: endTick)
    }

    /// "bars 3 to 4", "bar 3".
    private func spoken(_ region: Range<Tick>) -> String {
        let first = meter.bar(at: region.lowerBound) + 1
        let last = meter.bar(at: region.upperBound - 1) + 1
        return first == last ? "bar \(first)" : "bars \(first) to \(last)"
    }
}

private struct RulerLocator: View {
    @Environment(ArrangeContacts.self) private var contacts
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(DocumentController.self) private var documents
    @AppStorage(SnapGrid.storageKey) private var snap: SnapGrid = .standard
    /// Where the finger is while it is down, in points along the ruler.
    @GestureState private var finger: CGFloat? = nil
    let bars: Int
    let meter: MeterMap
    let ticksPerPoint: Double
    let width: CGFloat

    private var locked: Bool {
        !TimelineGeometry.mayLocate(recording: recording.isRecording, exporting: documents.isExporting)
    }

    var body: some View {
        let cue = engine.cue.tick
        ZStack(alignment: .bottomLeading) {
            BarRuler(bars: bars, meter: meter, ticksPerPoint: ticksPerPoint, width: width)
            if let cue {
                line(at: cue, color: Theme.Color.text)
            }
            if let finger, !locked, !contacts.blocksEdits {
                line(at: landing(finger), color: Theme.Color.accent)
            }
        }
        .frame(width: width, height: ArrangeView.rulerRowHeight, alignment: .bottomLeading)
        .background(Theme.Color.surface)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($finger) { value, state, _ in
                    let gesture = ArrangeGesture(dx: Double(value.translation.width), dy: Double(value.translation.height))
                    state = gesture == .scroll ? nil : value.location.x
                }
                .onEnded { value in
                    guard !contacts.blocksEdits,
                          ArrangeGesture(dx: Double(value.translation.width), dy: Double(value.translation.height)) != .scroll
                    else { return }
                    locate(atX: value.location.x)
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Play from")
        .accessibilityValue(spokenBar)
        .accessibilityHint(locked ? "Locked while a take records or an export is written."
                                  : "Double-tap to hear the current bar. Swipe up or down to move one bar.")
        .accessibilityAction { Theme.Accessibility.announce(Announcement(spokenBar, priority: .normal)) }
        .accessibilityAdjustableAction { direction in step(direction) }
    }

    /// A 1-pt line across the row at `tick`.
    private func line(at tick: Tick, color: Color) -> some View {
        Rectangle()
            .fill(color)
            .frame(width: 1, height: ArrangeView.rulerRowHeight)
            .offset(x: CGFloat(TimelineGeometry.x(ofTick: tick, ticksPerPoint: ticksPerPoint)))
    }

    /// The tick a touch at `x` lands on.
    private func landing(_ x: CGFloat) -> Tick {
        TimelineGeometry.tick(atX: Double(x), ticksPerPoint: ticksPerPoint, snap: snap, meter: meter)
    }

    private func locate(atX x: CGFloat) {
        guard !locked else { return }
        engine.locate(to: landing(x))
    }

    /// Stopped: the bar Play starts from. Playing: the bar Stop returns to.
    private var spokenBar: String {
        let at = engine.isPlaying ? (engine.cue.tick ?? 0) : engine.restingTick
        return "Bar \(meter.bar(at: at) + 1)"
    }

    /// One bar later or earlier, from where the song stands — read here, in the action.
    private func step(_ direction: AccessibilityAdjustmentDirection) {
        guard !locked else { return }
        let bars: Int64
        switch direction {
        case .increment: bars = 1
        case .decrement: bars = -1
        @unknown default: return
        }
        let from = engine.isPlaying ? engine.playheadTick(in: store.project) : engine.restingTick
        engine.locate(to: TimelineGeometry.tick(steppingBars: bars, from: from, meter: meter))
    }
}

/// The song position over the ruler and the lanes: a 1-pt accent line, no glow. The ONLY reader
/// of the moving playhead on this page (Law 6): it polls 30 times a second while the song plays,
/// so only this line redraws; its timeline is paused while the song is stopped, when it stands
/// where the transport rests (`AudioEngine.restingTick`, which changes only with Stop, a pause or
/// a locate). Takes no touch and says nothing to VoiceOver — the position readout says where.
private struct PlayheadLine: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(ProjectStore.self) private var store
    let ticksPerPoint: Double

    var body: some View {
        // Both read here, outside the timeline: a Stop or a locate redraws the resting line.
        let playing = engine.isPlaying
        let resting = Double(engine.restingTick)
        let project = store.project
        ForegroundTimeline(.animation(minimumInterval: 1.0 / 30.0, paused: !playing)) { _ in
            let at = playing ? engine.heardTick(in: project) : resting
            let x = TimelineGeometry.x(ofPosition: at, ticksPerPoint: ticksPerPoint)
            Rectangle()
                .fill(Theme.Color.accent)
                .frame(width: 1)
                .frame(maxHeight: .infinity)
                .offset(x: CGFloat(x))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// What the lanes' scroll view shows, in its content's points. A plain class held in `@State`, not
/// observed: the scroll writes it on every frame and no view redraws for it.
@MainActor
private final class ArrangeViewport {
    var visible: CGRect = .zero
    /// Whether this appearance of Arrange has opened on its place yet (`PlayheadFollower.open`); a
    /// new appearance starts with a new viewport, so it opens once each time.
    var opened = false
}

/// Turns the lanes' page by itself (`ArrangePaging`). While the song plays and Follow Playhead is
/// on, five times a second it reads where the playhead is heard and, when it nears the right edge
/// or has jumped out of view (a loop's wrap, a locate), scrolls so it stands a tenth of the width
/// in from the left. When Arrange is left it keeps, for this window (scene storage, never in the
/// song), the tick at the lanes' left edge and the tick the playhead stands on; when Arrange opens
/// again it opens on that place, at the first width it is laid out with — unless the playhead moved
/// meanwhile and, stopped with Follow on, where Play starts would be out of sight there. Reads the
/// playhead in a task and the transport in its actions, never in a body (Law 6); draws nothing and
/// takes no touch.
private struct PlayheadFollower: View {
    @Environment(\.scenePhase) private var phase
    @Environment(AudioEngine.self) private var engine
    @Environment(ProjectStore.self) private var store
    /// The tick at the lanes' left edge when Arrange was last left in this window.
    @SceneStorage(ArrangePaging.storageKey) private var leftEdgeTick = 0
    /// The tick the playhead stood on then; `ArrangePaging.nothingKept` until Arrange is first left.
    @SceneStorage(ArrangePaging.playheadStorageKey) private var playheadWhenLeft = ArrangePaging.nothingKept
    let ticksPerPoint: Double
    let follows: Bool
    /// The lanes' whole width, so a kept place past the song's end opens on their last page.
    let contentWidth: Double
    let viewport: ArrangeViewport
    @Binding var position: ScrollPosition

    var body: some View {
        let playing = engine.isPlaying
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            // A background has the scroll view's frame: its width is the lanes' visible width.
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in open(width: width) }
            .onDisappear { keep() }
            .task(id: "\(playing) \(follows) \(ticksPerPoint) \(phase == .background)") {
                guard playing, follows, phase != .background else { return }
                while !Task.isCancelled {
                    page()
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
    }

    /// Once per appearance, at the first width: where Arrange was left, or where Play starts when the
    /// playhead moved while Arrange was away.
    private func open(width: CGFloat) {
        guard !viewport.opened, width > 0 else { return }
        viewport.opened = true
        let x = ArrangePaging.opening(leftEdge: Tick(leftEdgeTick),
                                      playheadWhenLeft: ArrangePaging.keptTick(playheadWhenLeft),
                                      restingAt: engine.restingTick, playing: engine.isPlaying, follows: follows,
                                      ticksPerPoint: ticksPerPoint, width: Double(width), contentWidth: contentWidth)
        if x > 0 { position.scrollTo(x: CGFloat(x)) }
    }

    /// The tick at the left edge and the one the playhead stands on, for the next time Arrange opens
    /// in this window.
    private func keep() {
        leftEdgeTick = Int(clamping: ArrangePaging.leftEdgeTick(atX: Double(viewport.visible.minX),
                                                                ticksPerPoint: ticksPerPoint))
        playheadWhenLeft = Int(clamping: ArrangePaging.playheadTick(heard: engine.heardTick(in: store.project)))
    }

    private func page() {
        let shown = viewport.visible
        guard let x = ArrangePaging.target(showing: engine.heardTick(in: store.project), ticksPerPoint: ticksPerPoint,
                                           left: Double(shown.minX), width: Double(shown.width)) else { return }
        position.scrollTo(x: CGFloat(x))
    }
}

/// "Add Marker" on the ruler's hold menu and, `compact`, as a flag in the arrangement toolbar: a marker on the
/// magnet's line nearest the playhead, named "Marker N", one undo step. The playhead is read when
/// the button is pressed, never in a body.
private struct MarkerAddButton: View {
    var compact = false
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine
    @AppStorage(SnapGrid.storageKey) private var snap: SnapGrid = .standard

    var body: some View {
        if compact {
            Button(action: add) {
                Image(systemName: "flag")
                    .font(Theme.Font.label)
                    .foregroundStyle(Theme.Color.text)
                    .frame(width: Theme.Size.touch, height: Theme.Size.touch)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add Marker at Playhead")
        } else {
            Button("Add Marker at Playhead", systemImage: "flag", action: add)
        }
    }

    private func add() {
        let project = store.project
        let tick = snap.nearest(engine.playheadTick(in: project), meter: project.meterMap)
        documents.attempt(.addMarker(at: tick, name: project.nextMarkerName()))
    }
}

/// The song's markers on the ruler: a flag with its name at each one. Hold one to rename, move or
/// delete it; VoiceOver reaches each as its own element with the same actions.
private struct MarkerStrip: View {
    let markers: [Marker]
    let meter: MeterMap
    let ticksPerPoint: Double

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(markers, id: \.tick) { marker in
                MarkerFlag(marker: marker, meter: meter)
                    .offset(x: CGFloat(Double(marker.tick) / ticksPerPoint))
            }
        }
        .frame(height: Theme.Size.rulerHeight, alignment: .topLeading)
    }
}

/// The points locked to the picture, over the same ruler as the markers: a film sign before the
/// name tells them apart. A tap plays from the point; the menu moves it by frames and lands a bar on it.
private struct FilmPointStrip: View {
    @Environment(ArrangeContacts.self) private var contacts
    @Environment(DocumentController.self) private var documents
    @Environment(RecordController.self) private var recording
    @Environment(AudioEngine.self) private var engine
    let film: Film
    let project: Project
    let ticksPerPoint: Double

    var body: some View {
        let map = project.tempoMap
        ZStack(alignment: .topLeading) {
            ForEach(film.points, id: \.frame) { point in
                if let tick = project.tick(of: point, map: map) {
                    HStack(spacing: Theme.Space.xs) {
                        Rectangle().fill(Theme.Color.textSecondary).frame(width: 2, height: Theme.Size.rulerHeight)
                        Label(point.name, systemImage: "film")
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.Color.text)
                            .lineLimit(1)
                            .padding(.horizontal, Theme.Space.xs)
                            .background(Theme.Color.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.small))
                    }
                    .frame(height: Theme.Size.rulerHeight)
                    .contentShape(Rectangle())
                    .onTapGesture { if !contacts.blocksEdits { play(from: tick) } }
                    .contextMenu { FilmPointActions(point: point, film: film) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(point.isHit ? "Hit" : "Cue") \(point.name), timecode \(film.timecode(ofFrame: point.frame))")
                    .accessibilityHint("Plays from the point.")
                    .accessibilityAction { play(from: tick) }
                    .offset(x: CGFloat(Double(tick) / ticksPerPoint))
                }
            }
        }
        .frame(height: Theme.Size.rulerHeight, alignment: .topLeading)
    }

    private func play(from tick: Tick) {
        guard TimelineGeometry.mayLocate(recording: recording.isRecording, exporting: documents.isExporting) else { return }
        engine.locate(to: tick)
    }
}

private struct MarkerFlag: View {
    @Environment(ArrangeContacts.self) private var contacts
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(RecordController.self) private var recording
    @Environment(StudioRouter.self) private var router
    @Environment(AudioEngine.self) private var engine
    @AppStorage(SnapGrid.storageKey) private var snap: SnapGrid = .standard
    let marker: Marker
    let meter: MeterMap

    private var bar: Int { Int(clamping: meter.bar(at: marker.tick)) + 1 }

    var body: some View {
        HStack(spacing: Theme.Space.xs) {
            Rectangle()
                .fill(Theme.Color.accent)
                .frame(width: 2, height: Theme.Size.rulerHeight)
            Text(marker.name)
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.text)
                .lineLimit(1)
                .padding(.horizontal, Theme.Space.xs)
                .background(Theme.Color.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.small))
        }
        .frame(height: Theme.Size.rulerHeight)
        .contentShape(Rectangle())
        // A tap plays from the marker, as on a desktop DAW's marker list; the menu edits it.
        .onTapGesture { if !contacts.blocksEdits { playFromHere() } }
        .contextMenu { menu }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Marker \(marker.name), bar \(bar)")
        .accessibilityAction { playFromHere() }
        .accessibilityHint("Plays from the marker. Its other actions rename, move or delete it.")
        .accessibilityAction(named: "Rename") { rename() }
        .accessibilityAction(named: "Move to Playhead") { moveToPlayhead() }
        .accessibilityAction(named: "Move One Bar Later") { move(byBars: 1) }
        .accessibilityAction(named: "Move One Bar Earlier") { move(byBars: -1) }
        .accessibilityAction(named: "Delete") { remove() }
    }

    @ViewBuilder private var menu: some View {
        Button("Rename Marker…", systemImage: "pencil") { rename() }
        Button("Move to Playhead", systemImage: "arrow.right.to.line") { moveToPlayhead() }
        Button("Move One Bar Later", systemImage: "arrow.right") { move(byBars: 1) }
        Button("Move One Bar Earlier", systemImage: "arrow.left") { move(byBars: -1) }
        if store.project.film != nil {
            Button(StudioPlace.lockToPicture.title, systemImage: "film") { lockToPicture() }
        }
        Button("Delete Marker", systemImage: "trash", role: .destructive) { remove() }
    }

    private func rename() { router.sheet = .rename(.marker(marker.tick)) }

    /// The song plays on from the marker, or will start there; refused while a take records or an
    /// export is written, as the ruler's tap is.
    private func playFromHere() {
        guard TimelineGeometry.mayLocate(recording: recording.isRecording, exporting: documents.isExporting) else { return }
        engine.locate(to: marker.tick)
    }

    private func moveToPlayhead() {
        let project = store.project
        let to = snap.nearest(engine.playheadTick(in: project), meter: project.meterMap)
        guard to != marker.tick else { return }
        documents.attempt(.moveMarker(from: marker.tick, to: to))
    }

    private func move(byBars bars: Int64) {
        let to = Swift.max(0, marker.tick + Arranging.ticks(movingBars: bars, from: marker.tick, meter: meter))
        guard to != marker.tick else { return }
        documents.attempt(.moveMarker(from: marker.tick, to: to))
    }

    private func remove() { documents.attempt(.removeMarker(at: marker.tick)) }

    /// The marker becomes a point of the picture on its frame: from now on it keeps the frame, not the bar.
    private func lockToPicture() {
        guard let commands = store.project.lockingToPicture(marker) else {
            return documents.refuse(because: "a point of the picture already stands on this frame")
        }
        documents.attempt(commands, title: StudioPlace.lockToPicture.title)
    }
}

/// One track's lane: bar lines, its placements, and taps on empty space.
private struct ArrangeLane: View {
    @Environment(ArrangeContacts.self) private var contacts
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    let track: Track
    let project: Project
    let pointsPerBar: CGFloat
    /// Opens the note editor on this clip of this track.
    let open: (TrackID, ClipID) -> Void
    let importAudio: (TrackID, Tick) -> Void
    /// The video files' hits, and every hit the song's video tracks show (CUT).
    let files: [MediaID: Hits.FileHits]
    let hits: [Tick]
    @AppStorage(ArrangeView.snapsToHitsKey) private var snapsToHits = true

    private var meter: MeterMap { project.meterMap }

    /// The first bar is `pointsPerBar` wide; x is proportional to ticks from there on.
    private var ticksPerPoint: Double {
        TimelineGeometry.ticksPerPoint(meter: meter, pointsPerBar: Double(pointsPerBar))
    }

    /// While snapping is on, a faint line at each hit in every lane but the video's own: where a
    /// clip dragged here can land.
    private var guides: [Tick] {
        snapsToHits && track.kind != .video ? hits : []
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { [guides, ticksPerPoint, meter] context, size in
                var bar: Int64 = 0
                while true {
                    let x = CGFloat(Double(meter.tick(ofBar: bar)) / ticksPerPoint)
                    guard x < size.width, x.isFinite else { break }
                    context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)),
                                 with: .color(Theme.Color.border.opacity(0.6)))
                    bar += 1
                }
                for tick in guides {
                    let at = CGFloat(Double(tick) / ticksPerPoint)
                    context.fill(Path(CGRect(x: at, y: 0, width: 1, height: size.height)),
                                 with: .color(Theme.Color.accent.opacity(0.35)))
                }
            }
            .background(Theme.Color.surface)
            .contentShape(Rectangle())
            .onTapGesture { location in if !contacts.blocksEdits { tapEmpty(at: location.x) } }
            .accessibilityElement()
            .accessibilityLabel("\(track.name) lane")
            .accessibilityHint(laneHint)
            .accessibilityAction { placeAtEnd() }
            .accessibilityAction(named: endActionName) { placeAtEnd() }

            placementBlocks
            regionBlocks
        }
        .coordinateSpace(.named(ArrangeLane.space))
    }

    @ViewBuilder private var placementBlocks: some View {
        let loopEnds = Arranging.loopEnds(in: track), joinable = Arranging.joinable(in: track)
        ForEach(track.placements) { placement in
            if let clip = track.clips.first(where: { $0.id == placement.clip }) {
                PlacementBlock(track: track, placement: placement, clip: clip, meter: meter,
                               pointsPerBar: pointsPerBar, open: open, hits: hits,
                               endsLoop: loopEnds.contains(placement.id), joins: joinable.contains(placement.id))
            }
        }
    }

    @ViewBuilder private var regionBlocks: some View {
        let joinable = Arranging.joinable(in: track, project: project)
        ForEach(track.regions) { region in
            if let file = project.mediaFile(region.media), let stop = Arranging.end(of: region, in: project) {
                RegionBlock(track: track, region: region, file: file, length: stop - region.start,
                            meter: meter, pointsPerBar: pointsPerBar, hits: hits,
                            ownHits: file.kind == .video
                                ? Hits.hits(of: region, in: project, file: files[region.media] ?? .none) : [],
                            joins: joinable.contains(region.id))
            }
        }
    }

    /// Drags are measured here, not in the moving block, so the offset never feeds back.
    static let space = "arrange.lane"

    private var laneHint: String {
        switch track.kind {
        case .audio: "Double-tap to import audio at the end of the lane."
        case .instrument: track.clips.isEmpty ? "Double-tap to create a clip." : "Double-tap to place a clip at the end."
        case .returnTrack: ""
        case .video: "Double-tap to import video at the end of the lane."
        }
    }

    private var endActionName: String {
        switch track.kind {
        case .audio: "Import Audio at End"
        case .video: "Import Video at End"
        default: "Place Clip at End"
        }
    }

    private func tapEmpty(at x: CGFloat) {
        let tick = Tick((Double(x) * ticksPerPoint).rounded(.down))
        if track.kind == .audio || track.kind == .video {
            if Arranging.region(in: track, at: tick, project: project) == nil {
                importAudio(track.id, Arranging.barStart(tick, meter: meter))
            }
            return
        }
        guard track.kind == .instrument else { return }
        if track.clips.isEmpty {
            createClip(at: Arranging.barStart(tick, meter: meter))
        } else if let command = Arranging.tap(on: track, at: tick, meter: meter) {
            documents.attempt(command)
        }
    }

    private func placeAtEnd() {
        let clipsEnd = track.placements.compactMap { Arranging.end(of: $0, in: track) }.max() ?? 0
        let audioEnd = track.regions.compactMap { Arranging.end(of: $0, in: project) }.max() ?? 0
        let start = meter.nextBarLine(atOrAfter: Swift.max(clipsEnd, audioEnd))
        if track.kind == .audio || track.kind == .video {
            importAudio(track.id, start)
        } else if track.clips.isEmpty {
            createClip(at: start)
        } else if let command = Arranging.tap(on: track, at: start, meter: meter) {
            documents.attempt(command)
        }
    }

    /// A track's first clip: four empty bars, ready to edit where the tap fell.
    private func createClip(at start: Tick) {
        guard track.kind == .instrument else { return }
        let clip = ClipID()
        let added = documents.attempt([
            .createClip(track: track.id, id: clip, name: track.nextClipName(),
                        length: Swift.max(Arranging.ticks(movingBars: 4, from: start, meter: meter), 1)),
            .placeClip(track: track.id, id: PlacementID(), clip: clip, start: start),
        ], title: "New Clip")
        if added { open(track.id, clip) }
    }
}

private extension ArrangeContacts {
    /// Keep a single recognizer at the existing priority. Only the release may write a command.
    /// A nil preview clears an earlier horizontal movement when the finger turns vertically.
    func blockDrag(_ zone: ArrangeDragZone, preview: @escaping @MainActor (CGFloat?) -> Void,
                   commit: @escaping @MainActor (CGFloat) -> Void) -> some Gesture {
        DragGesture(minimumDistance: CGFloat(zone.rawValue), coordinateSpace: .named(ArrangeLane.space))
            .onChanged { value in
                let delta = value.translation
                let allowed = self.allowsBlockDrag(zone, dx: Double(delta.width), dy: Double(delta.height))
                preview(allowed ? delta.width : nil)
            }
            .onEnded { value in
                preview(nil)
                let delta = value.translation
                guard self.allowsBlockDrag(zone, dx: Double(delta.width), dy: Double(delta.height)) else { return }
                commit(delta.width)
            }
    }
}

/// A placed clip. The drag offset lives in view state while the finger is down and becomes
/// one move command when it lifts.
private struct PlacementBlock: View {
    @Environment(ArrangeContacts.self) private var contacts
    /// The track row's height (`ArrangeView.rowHeight`): the block fills it.
    @Environment(\.arrangeRowHeight) private var rowHeight
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(StudioRouter.self) private var router
    /// Only for the playhead at the moment Split is chosen — never read in `body`.
    @Environment(AudioEngine.self) private var engine
    let track: Track
    let placement: Placement
    let clip: Clip
    let meter: MeterMap
    let pointsPerBar: CGFloat
    /// Opens the note editor on this clip of this track.
    let open: (TrackID, ClipID) -> Void
    /// Every hit the song's video shows (CUT).
    let hits: [Tick]
    /// Whether this placement is the last of its loop, where the loop grip sits (`Arranging.loopEnds`).
    let endsLoop: Bool
    /// Whether Consolidate joins it with others (`Arranging.joinable`).
    let joins: Bool

    @State private var dragX: CGFloat = 0
    /// An edge drag in progress, as the edge shows on the magnet's line (2026-11-19).
    @State private var trimLeft: CGFloat = 0
    @State private var trimRight: CGFloat = 0
    /// Where the loop will end while its grip moves (`Arranging.loopEnd`).
    @State private var loopTo: Tick?
    @AppStorage(ArrangeView.snapsToHitsKey) private var snapsToHits = true
    @AppStorage(SnapGrid.storageKey) private var snap: SnapGrid = .standard

    private var ticksPerPoint: Double { TimelineGeometry.ticksPerPoint(meter: meter, pointsPerBar: Double(pointsPerBar)) }
    private var startBar: Int { Int(clamping: meter.bar(at: placement.start)) + 1 }
    private var lengthBars: Int {
        Int(clamping: meter.bar(at: meter.nextBarLine(atOrAfter: placement.start + clip.length)) - meter.bar(at: placement.start))
    }
    private var nextHit: Tick? { Hits.next(after: placement.start, in: hits) }
    /// How many places play this clip (placements and session slots); two or more is a linked copy.
    private var uses: Int { track.uses(of: clip.id) }

    var body: some View {
        loopActions(accessible(block.contextMenu { menu }))
            .onChange(of: contacts.blocksEdits) { _, blocked in
                if blocked { dragX = 0; trimLeft = 0; trimRight = 0; loopTo = nil }
            }
    }

    /// The block itself: shape, name, size, position, the edge grips and the move drag.
    private var block: some View {
        let color = Theme.Color.track(track.colorIndex)
        let width = Swift.max(8, CGFloat(Double(clip.length) / ticksPerPoint) - trimLeft + trimRight)
        let dragging = dragX != 0 || trimLeft != 0 || trimRight != 0
        // Two 44-pt grips need a block of two touch targets, or no room is left to move it; a
        // narrower block trims in the editor's length menu, or after zooming in.
        let grips = CGFloat(Double(clip.length) / ticksPerPoint) >= Self.gripsNeed
        let face = RoundedRectangle(cornerRadius: Theme.Radius.small)
            .fill(color.opacity(0.35))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.small).stroke(color, lineWidth: 1)
            )
            .overlay(alignment: .bottom) {
                if !clip.notes.isEmpty {
                    ClipNoteMarks(notes: clip.notes, length: clip.length, tint: color)
                        .equatable()
                        .frame(height: max(4, (rowHeight - Theme.Space.s) * 0.48))
                        .padding(.bottom, Theme.Space.xs)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .topLeading) {
                Text(clip.name)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(Theme.Space.xs)
                    .padding(.trailing, grips && endsLoop ? 2 * Self.loopGripInset : 0)
            }
            .overlay(alignment: .bottomTrailing) { linkBadge }
            .overlay(alignment: .leading) { if grips, clip.retainedSourceLength == nil { edgeHandle(.start, color: color) } }
            .overlay(alignment: .trailing) { if grips { edgeHandle(.end, color: color) } }
            .frame(width: width, height: rowHeight - Theme.Space.s)
        return loopParts(face, color: color, width: width, grips: grips)
            .offset(x: CGFloat(Double(placement.start) / ticksPerPoint) + dragX + trimLeft, y: Theme.Space.xs)
            .opacity(dragging ? 0.8 : 1)
            .onTapGesture { if !contacts.blocksEdits { open(track.id, clip.id) } }
            .gesture(contacts.blockDrag(.block, preview: { dx in
                dragX = dx.map { dragOffset($0) } ?? 0
            }, commit: drop(movedBy:)))
    }

    /// The narrowest block that shows its grips, in points.
    private static let gripsNeed: CGFloat = 88

    /// A grip along one edge, as an audio region has (2026-11-19): drag the start or the end to
    /// shorten or lengthen the clip. It looks narrow (a 4-pt stripe with 8 pt either side) and
    /// takes a full touch target, 44 pt, half of it beyond the edge; it wins over the move drag.
    private func edgeHandle(_ edge: Arranging.Edge, color: Color) -> some View {
        Rectangle()
            .fill(color.opacity(0.6))
            .frame(width: Theme.Space.xs)
            .padding(.horizontal, Theme.Space.s)
            .contentShape(Rectangle().inset(by: -Theme.Space.m))
            .highPriorityGesture(trimGesture(edge))
            .accessibilityHidden(true)
    }

    /// The edge follows the finger on the magnet's line and trims once when it lifts: one undo step.
    private func trimGesture(_ edge: Arranging.Edge) -> some Gesture {
        contacts.blockDrag(.grip, preview: { dx in
            guard let dx else { trimLeft = 0; trimRight = 0; return }
            let from: Tick = edge == .start ? placement.start : placement.start + clip.length
            let shown = snap.previewOffset(from: from, translation: dx, ticksPerPoint: ticksPerPoint, meter: meter)
            if edge == .start { trimLeft = shown } else { trimRight = shown }
        }, commit: { dx in
            let delta = ArrangeZoom.ticks(dragged: Double(dx), ticksPerPoint: ticksPerPoint)
            trim(edge, byTicks: delta, snap: snap)
        })
    }

    private func trim(_ edge: Arranging.Edge, byTicks delta: Tick, snap: SnapGrid) {
        if edge == .start, clip.retainedSourceLength != nil {
            return ArrangeSpeech.say("Extend the clip end to restore hidden MIDI before trimming the start.")
        }
        guard let commands = Arranging.trimmed(placement, edge: edge, byTicks: delta, in: track,
                                               project: store.project, snap: snap) else { return }
        documents.attempt(commands, title: "Trim Clip")
    }

    /// VoiceOver's trims by one bar, on the bar whatever the magnet says — and what came of it is
    /// said, or why nothing did (audit A3 #6: these actions were silent).
    private func trim(_ edge: Arranging.Edge, bars: Int64) {
        if edge == .start, clip.retainedSourceLength != nil {
            return ArrangeSpeech.say("Extend the clip end to restore hidden MIDI before trimming the start.")
        }
        let from: Tick = edge == .start ? placement.start : placement.start + clip.length
        guard let commands = Arranging.trimmed(placement, edge: edge,
                                               byTicks: Arranging.ticks(movingBars: bars, from: from, meter: meter),
                                               in: track, project: store.project, snap: .bar) else {
            return ArrangeSpeech.say("Not trimmed: the clip stops at bar 1 and at the next clip.")
        }
        guard documents.attempt(commands, title: "Trim Clip") else { return }
        let placed = store.project.track(track.id)?.placements.first { $0.id == placement.id } ?? placement
        let length = store.project.track(track.id)?.clips.first { $0.id == placed.clip }?.length ?? clip.length
        ArrangeSpeech.say(edge == .start ? "Starts at " + ArrangeSpeech.position(placed.start, meter: meter)
                                         : "Ends at " + ArrangeSpeech.position(placed.start + length, meter: meter))
    }

    /// The loop grip on the top right corner of a loop's last placement, and while it moves, the
    /// passes the loop will hold or the part it will drop (Michael, 2026-12-02: clips drawn
    /// longer as loops).
    private func loopParts(_ view: some View, color: Color, width: CGFloat, grips: Bool) -> some View {
        view
            .overlay(alignment: .topLeading) { loopPreview(color: color, width: width) }
            .overlay(alignment: .topTrailing) { if grips && endsLoop { loopGrip } }
    }

    /// Drag it later to repeat the clip up to the finger, earlier to repeat it less
    /// (`Arranging.looped`). It looks small (the repeat symbol) and takes a 44-pt touch target
    /// centred just inside the corner, so the lower part of the right edge stays the trim handle,
    /// as an audio region's fade grip leaves it. It wins over the move drag; the loop is laid out
    /// once, when the finger lifts: one undo step.
    private var loopGrip: some View {
        Image(systemName: "repeat")
            .font(Theme.Font.caption)
            .foregroundStyle(Theme.Color.text)
            .frame(width: Self.loopGripTarget, height: Self.loopGripTarget)
            .contentShape(Rectangle())
            .offset(x: Self.loopGripTarget / 2 - Self.loopGripInset, y: Self.loopGripInset - Self.loopGripTarget / 2)
            .highPriorityGesture(loopGesture)
            .accessibilityHidden(true)
    }

    private static let loopGripTarget: CGFloat = 44
    /// How far the loop grip's centre sits inside the block's right edge and top.
    private static let loopGripInset: CGFloat = 9

    /// The loop's end follows the finger where `Arranging.loopEnd` puts it: on the magnet's line,
    /// not before the end of the loop's first clip, not past the next clip.
    private var loopGesture: some Gesture {
        contacts.blockDrag(.grip, preview: { dx in
            guard let dx else { loopTo = nil; return }
            loopTo = Arranging.loopEnd(of: placement, at: loopTick(dx), in: track, meter: meter, snap: snap)
        }, commit: { dx in
            drawLoop(to: loopTick(dx), snap: snap)
        })
    }

    /// The tick under the finger: the loop's end, which is this placement's, moved by the drag.
    private func loopTick(_ translation: CGFloat) -> Tick {
        placement.start + clip.length + ArrangeZoom.ticks(dragged: Double(translation), ticksPerPoint: ticksPerPoint)
    }

    private func drawLoop(to tick: Tick, snap: SnapGrid) {
        guard let commands = Arranging.looped(placement, at: tick, in: track, project: store.project,
                                              snap: snap) else { return }
        documents.attempt(commands, title: "Loop Clip")
    }

    @ViewBuilder private func loopPreview(color: Color, width: CGFloat) -> some View {
        if let target = loopTo {
            let end = placement.start + clip.length
            LoopPreview(offset: CGFloat(Double(target - end) / ticksPerPoint), passes: passLines(to: target), color: color)
                .frame(height: rowHeight - Theme.Space.s)
                .offset(x: width)
        }
    }

    /// Where the passes laid out past this placement's end will begin, in points from that end.
    private func passLines(to target: Tick) -> [CGFloat] {
        let end = placement.start + clip.length
        guard target > end, let loop = Arranging.loop(containing: placement, in: track) else { return [] }
        var lines: [CGFloat] = []
        var tick = loop.head.start + ((end - loop.head.start) / loop.length + 1) * loop.length
        while tick < target, lines.count < Arranging.loopCopyLimit {
            lines.append(CGFloat(Double(tick - end) / ticksPerPoint))
            tick += loop.length
        }
        return lines
    }

    /// VoiceOver's loop: its end one bar later or earlier, on the bar whatever the magnet says,
    /// and what came of it is said.
    private func loopBy(bars: Int64) {
        guard let found = Arranging.loop(containing: placement, in: track) else { return }
        let tick = found.end + Arranging.ticks(movingBars: bars, from: found.end, meter: meter)
        guard let end = Arranging.loopEnd(of: placement, at: tick, in: track, meter: meter, snap: .bar),
              let commands = Arranging.looped(placement, at: tick, in: track, project: store.project, snap: .bar) else {
            return ArrangeSpeech.say("Not looped: a loop stops at the next clip and never ends before its first clip.")
        }
        guard documents.attempt(commands, title: "Loop Clip") else { return }
        ArrangeSpeech.say("Loop ends at " + ArrangeSpeech.position(end, meter: meter))
    }

    /// The loop ends at the playhead, on the magnet's line (read when chosen, never in `body`), and
    /// where it now ends is said, or why nothing changed: the playhead is before the end of the
    /// loop's first clip, or the loop already ends where it may (at the playhead's line, at the
    /// next clip or at its most passes).
    private func loopToPlayhead() {
        let tick = engine.playheadTick(in: store.project)
        guard let found = Arranging.loop(containing: placement, in: track), tick >= found.head.start + found.length else {
            return documents.refuse(because: "the playhead is before the end of the loop's first clip")
        }
        guard let end = Arranging.loopEnd(of: placement, at: tick, in: track, meter: meter, snap: snap),
              let commands = Arranging.looped(placement, at: tick, in: track, project: store.project, snap: snap) else {
            return documents.refuse(because: "the loop already ends at " + ArrangeSpeech.position(found.end, meter: meter))
        }
        guard documents.attempt(commands, title: "Loop Clip") else { return }
        ArrangeSpeech.say("Loop ends at " + ArrangeSpeech.position(end, meter: meter))
    }

    private func loopActions(_ view: some View) -> some View {
        view
            .accessibilityActions { ArrangeBlockLoopButton(target: .placement(placement.id), track: track.id) }
            .accessibilityAction(named: "Loop One Bar Longer") { loopBy(bars: 1) }
            .accessibilityAction(named: "Loop One Bar Shorter") { loopBy(bars: -1) }
            .accessibilityAction(named: "Loop to Playhead") { loopToPlayhead() }
    }

    /// A linked copy shows a chain and how many places play its clip (×3). VoiceOver reads it in the
    /// block's label.
    @ViewBuilder private var linkBadge: some View {
        if uses >= 2 {
            HStack(spacing: 2) {
                Image(systemName: "link")
                Text("×\(uses)")
            }
            .font(Theme.Font.caption)
            .foregroundStyle(Theme.Color.text)
            .lineLimit(1)
            .padding(Theme.Space.xs)
        }
    }

    /// Where the block shows while the finger moves: on a hit as soon as one is within reach.
    private func dragOffset(_ translation: CGFloat) -> CGFloat {
        let tick = placement.start + ArrangeZoom.ticks(dragged: Double(translation), ticksPerPoint: ticksPerPoint)
        guard let hit = ArrangeView.hit(near: tick, in: hits, ticksPerPoint: ticksPerPoint, snapping: snapsToHits) else {
            return snap.previewOffset(from: placement.start, translation: translation, ticksPerPoint: ticksPerPoint, meter: meter)
        }
        return CGFloat(Double(hit - placement.start) / ticksPerPoint)
    }

    /// One undo step: onto the hit within reach, else onto the magnet's nearest line (to the tick
    /// with it off).
    private func drop(movedBy translation: CGFloat) {
        let delta = ArrangeZoom.ticks(dragged: Double(translation), ticksPerPoint: ticksPerPoint)
        if let hit = ArrangeView.hit(near: placement.start + delta, in: hits, ticksPerPoint: ticksPerPoint,
                                     snapping: snapsToHits) {
            if let command = Hits.placed(placement, in: track, at: hit) { documents.attempt(command) }
        } else if let command = Arranging.moved(placement, in: track, byTicks: delta, meter: meter, snap: snap) {
            documents.attempt(command)
        }
    }

    /// The hold menu, apart from the block so each expression stays small enough to type-check.
    @ViewBuilder private var menu: some View {
        Button("Edit Notes", systemImage: "pianokeys") { open(track.id, clip.id) }
        ArrangeBlockLoopButton(target: .placement(placement.id), track: track.id)
        if nextHit != nil {
            Button("Place at Next Hit", systemImage: "arrow.right.to.line") { placeAtNextHit() }
        }
        SnapPicker(snap: $snap)
        if !hits.isEmpty {
            Toggle("Snap to Hits", systemImage: "scope", isOn: $snapsToHits)
        }
        Button("Duplicate", systemImage: "plus.square.on.square") { duplicate() }
        Button("Duplicate as Linked", systemImage: "link") { duplicateLinked() }
        Button("Loop to Playhead", systemImage: "repeat") { loopToPlayhead() }
        if uses >= 2 {
            Button("Make Unique", systemImage: "link.badge.plus") { makeUnique() }
        }
        Button("Split at Playhead", systemImage: "scissors") { splitAtPlayhead() }
        if joins {
            Button("Consolidate", systemImage: "rectangle.compress.vertical") { consolidate() }
        }
        Button("Rename Clip…", systemImage: "pencil") { router.sheet = .rename(.clip(clip.id)) }
        Button("Remove from Song", systemImage: "trash", role: .destructive) { remove() }
        // The clip itself: every place it is in the arrangement and every session slot (undoable).
        Button("Delete Clip Everywhere", systemImage: "trash.slash", role: .destructive) {
            documents.attempt(.deleteClip(clip.id))
        }
    }

    /// Split in two chains: one chain of all the actions timed out the type checker (2026-11-19).
    private func accessible(_ view: some View) -> some View {
        trimActions(
            view
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spokenLabel)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Opens the note editor.")
                .accessibilityAction { open(track.id, clip.id) }
                .accessibilityAction(named: "Move One Bar Later") { move(byBars: 1) }
                .accessibilityAction(named: "Move One Bar Earlier") { move(byBars: -1) }
                .accessibilityAction(named: "Duplicate") { duplicate() }
                .accessibilityAction(named: "Duplicate as Linked") { duplicateLinked() }
                .accessibilityAction(named: "Split at Playhead") { splitAtPlayhead() }
                .accessibilityActions { offeredActions }
        )
    }

    /// Offered only where they do something, as in the hold menu.
    @ViewBuilder private var offeredActions: some View {
        if nextHit != nil { Button("Place at Next Hit") { placeAtNextHit() } }
        if uses >= 2 { Button("Make Unique") { makeUnique() } }
        if joins { Button("Consolidate") { consolidate() } }
    }

    private func trimActions(_ view: some View) -> some View {
        view
            .accessibilityAction(named: "Lengthen End One Bar") { trim(.end, bars: 1) }
            .accessibilityAction(named: "Shorten End One Bar") { trim(.end, bars: -1) }
            .accessibilityAction(named: "Start One Bar Earlier") { trim(.start, bars: -1) }
            .accessibilityAction(named: "Start One Bar Later") { trim(.start, bars: 1) }
            .accessibilityAction(named: "Rename Clip") { router.sheet = .rename(.clip(clip.id)) }
            .accessibilityAction(named: "Remove from Song") { remove() }
            .accessibilityAction(named: "Delete Clip Everywhere") { documents.attempt(.deleteClip(clip.id)) }
    }

    /// VoiceOver's move, on the bar; where the clip now starts is said, or why it stayed.
    private func move(byBars bars: Tick) {
        guard let command = Arranging.moved(placement, in: track,
                                            byTicks: Arranging.ticks(movingBars: bars, from: placement.start, meter: meter), meter: meter) else {
            return ArrangeSpeech.say("Not moved: the clip starts at bar 1.")
        }
        guard documents.attempt(command) else { return }
        let placed = store.project.track(track.id)?.placements.first { $0.id == placement.id } ?? placement
        ArrangeSpeech.say("Moved to " + ArrangeSpeech.position(placed.start, meter: meter))
    }

    /// The block's VoiceOver label: name, where, how long, and whether it is a linked copy.
    private var spokenLabel: String {
        let count = clip.notes.count
        let summary = clip.audio == nil ? (count == 1 ? ", 1 note" : ", \(count) notes") : ""
        let base = "\(clip.name), bar \(startBar), " + ArrangeView.barsLabel(lengthBars) + summary
        return uses >= 2 ? "\(base), linked, plays in \(uses) places" : base
    }

    /// An independent copy right after it: a clip of its own, one undo step.
    private func duplicate() {
        guard let commands = Arranging.copied(placement, in: track) else { return documents.refuse(because: ArrangeSpeech.noRoom) }
        documents.attempt(commands, title: "Duplicate")
    }

    /// A linked copy right after it: the same clip again, so a note edit is heard in both.
    private func duplicateLinked() {
        guard let command = Arranging.duplicated(placement, in: track) else { return documents.refuse(because: ArrangeSpeech.noRoom) }
        documents.attempt([command], title: "Duplicate as Linked")
    }

    /// Gives this placement a clip of its own; nothing happens when nothing else plays its clip.
    private func makeUnique() {
        if let command = Arranging.madeUnique(placement, in: track) { documents.attempt(command) }
    }

    /// Starts the clip exactly on the first hit after its start, one undo step; nothing after the last hit.
    private func placeAtNextHit() {
        guard let hit = nextHit, let command = Hits.placed(placement, in: track, at: hit) else { return }
        documents.attempt([command], title: "Place at Next Hit")
    }

    /// Cuts on the magnet's line nearest the playhead (at the playhead with it off), or says that
    /// it lies outside the clip.
    private func splitAtPlayhead() {
        let tick = engine.playheadTick(in: store.project)
        guard let command = Arranging.split(placement, in: track, at: tick, meter: meter, snap: snap) else {
            return documents.refuse(because: "the cut does not fall inside this clip")
        }
        documents.attempt(command)
    }

    /// Joins the clip with the placements touching or overlapping it into one clip.
    private func consolidate() {
        guard let command = Arranging.consolidated(placement, in: track) else { return documents.refuse(because: ArrangeSpeech.nothingToJoin) }
        documents.attempt(command)
    }

    private func remove() {
        documents.attempt(.removePlacement(track: track.id, placement.id))
    }
}

/// While a loop grip moves (Michael, 2026-12-02): the passes the loop will hold past the
/// placement's end, outlined and divided where each begins, or the part it will drop, shaded; and
/// a line where it will end. Drawn from the placement's end; it takes no touch.
private struct LoopPreview: View {
    /// Points from the placement's end to the loop's new end; later is positive.
    let offset: CGFloat
    /// Where passes begin, in points from the placement's end.
    let passes: [CGFloat]
    let color: Color

    var body: some View {
        let span = Swift.abs(offset)
        Canvas { [offset, passes, color] context, size in
            let area = CGRect(x: 0, y: 0, width: span, height: size.height)
            if offset > 0 {
                context.fill(Path(area), with: .color(color.opacity(0.15)))
                context.stroke(Path(area), with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                for x in passes {
                    context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(color))
                }
            } else {
                context.fill(Path(area), with: .color(Theme.Color.surface.opacity(0.7)))
            }
            let line: CGFloat = offset > 0 ? span - 2 : 0
            context.fill(Path(CGRect(x: line, y: 0, width: 2, height: size.height)), with: .color(Theme.Color.text))
        }
        .frame(width: span)
        .offset(x: offset > 0 ? 0 : offset)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A placed audio region: the file's name over its length. Drag moves it onto the magnet, one
/// undo step on release; drag an edge to trim it onto the magnet, a top corner's grip to set its
/// fade (one undo step each); tap for its settings, a video part's Color; hold for Duplicate, Split
/// at Playhead and Trim Start or End to Playhead (on the magnet), Consolidate (pieces of one file
/// only), Bake Effects and Delete. A video part
/// shows its hits (CUT); an audio region lands on one within reach and moves to the next on Place
/// at Next Hit.
private struct RegionBlock: View {
    @Environment(ArrangeContacts.self) private var contacts
    /// The track row's height (`ArrangeView.rowHeight`): the block fills it.
    @Environment(\.arrangeRowHeight) private var rowHeight
    @Environment(ProjectStore.self) private var store
    @Environment(StudioRouter.self) private var router
    @Environment(AudioEngine.self) private var engine
    @Environment(DocumentController.self) private var documents
    let track: Track
    let region: AudioRegion
    let file: MediaFile
    /// The region's length in ticks at the song's tempo.
    let length: Tick
    let meter: MeterMap
    let pointsPerBar: CGFloat
    /// Every hit the song's video shows, and — for a video part — the hits it shows itself (CUT).
    let hits: [Tick]
    let ownHits: [Hits.Hit]
    /// Whether Consolidate joins it with others (`Arranging.joinable`).
    let joins: Bool

    @State private var dragX: CGFloat = 0
    /// Live drag of the left and right edge, in points, until the finger lifts.
    @State private var trimLeft: CGFloat = 0
    @State private var trimRight: CGFloat = 0
    /// The fade a grip is dragging, in frames, until the finger lifts.
    @State private var fadeDrag: (edge: Arranging.Edge, frames: Int)?
    @AppStorage(ArrangeView.snapsToHitsKey) private var snapsToHits = true
    @AppStorage(SnapGrid.storageKey) private var snap: SnapGrid = .standard

    private var ticksPerPoint: Double { TimelineGeometry.ticksPerPoint(meter: meter, pointsPerBar: Double(pointsPerBar)) }
    private var startBar: Int { Int(clamping: meter.bar(at: region.start)) + 1 }
    private var seconds: Double { file.sampleRate > 0 ? Double(region.length) / file.sampleRate : 0 }
    private var spokenLabel: String {
        let kind = file.kind == .video ? "video" : "audio"
        let time = NumberText.string(seconds, decimals: 1)
        return "\(file.name), \(kind), bar \(startBar), \(time) seconds" + spokenHits + spokenEdits
    }

    /// A region's fades and level, as they are said: ", fade in, fade out, minus 6 decibels".
    private var spokenEdits: String {
        var parts: [String] = []
        let fades = region.effectiveFades
        if fades.fadeIn > 0 { parts.append("fade in") }
        if fades.fadeOut > 0 { parts.append("fade out") }
        if region.warpBPM != nil { parts.append("follows the song tempo") }
        if let gain = region.gainDB, gain != 0 {
            parts.append("\(gain < 0 ? "minus" : "plus") \(NumberText.string(Swift.abs(gain), decimals: 0)) decibels")
        }
        return parts.isEmpty ? "" : ", " + parts.joined(separator: ", ")
    }

    /// How many hits a video part shows, as it is said: ", 2 cuts, 1 sound".
    private var spokenHits: String {
        guard !ownHits.isEmpty else { return "" }
        let cuts = ownHits.filter { $0.kind == .cut }.count, sounds = ownHits.count - cuts
        return ", \(cuts) \(cuts == 1 ? "cut" : "cuts"), \(sounds) \(sounds == 1 ? "sound" : "sounds")"
    }

    /// An audio region lands on hits; a video part brings its own and moves by bars.
    private var snapsHere: Bool { file.kind == .audio && snapsToHits }
    private var nextHit: Tick? { file.kind == .audio ? Hits.next(after: region.start, in: hits) : nil }

    var body: some View {
        // A tap opens the region's settings, which were only behind a hold (hidden-features audit
        // 2026-11-20, #1). The hold menu stays.
        accessible(block.onTapGesture { if !contacts.blocksEdits { openSettings() } }.contextMenu { menu })
            .onChange(of: contacts.blocksEdits) { _, blocked in
                if blocked { dragX = 0; trimLeft = 0; trimRight = 0; fadeDrag = nil }
            }
    }

    /// The block itself: shape, name, size, position and the move drag.
    /// Built in three steps — the face, the marks and grips over it, its place in the lane — so
    /// each chain stays small enough to type-check.
    private var block: some View {
        let color = Theme.Color.track(track.colorIndex)
        let width: CGFloat = blockWidth
        let marked = grips(marks(face(color: color)), width: width)
        return placed(marked, width: width)
    }

    /// Drawn width: the region's length at this zoom, with an edge drag in progress, never under 8 pt.
    private var blockWidth: CGFloat {
        let drawn = CGFloat(Double(length) / ticksPerPoint)
        return Swift.max(8, drawn - trimLeft + trimRight)
    }

    /// The fill, the outline, the waveform and the file's name.
    private func face(color: Color) -> some View {
        let outline = RoundedRectangle(cornerRadius: Theme.Radius.small).stroke(color, lineWidth: 1)
        return RoundedRectangle(cornerRadius: Theme.Radius.small)
            .fill(color.opacity(0.25))
            .overlay(outline)
            .overlay { waveform(tint: color) }
            .overlay(alignment: .topLeading) { nameLabel }
    }

    private var nameLabel: some View {
        let symbol = file.kind == .video ? "film" : "waveform"
        return Label(file.name, systemImage: symbol)
            .font(Theme.Font.caption)
            .foregroundStyle(Theme.Color.text)
            .lineLimit(1)
            .padding(Theme.Space.xs)
    }

    /// The fades' curve and a video part's hits, drawn over the face.
    private func marks(_ view: some View) -> some View {
        view
            .overlay { fadeMarks }
            .overlay { hitMarks }
    }

    /// The trim handles on the edges and the fade grips on the top corners.
    private func grips(_ view: some View, width: CGFloat) -> some View {
        view
            .overlay(alignment: .leading) { edgeHandle(.start) }
            .overlay(alignment: .trailing) { edgeHandle(.end) }
            .overlay(alignment: .topLeading) { fadeGrip(.start, width: width) }
            .overlay(alignment: .topLeading) { fadeGrip(.end, width: width) }
    }

    /// Size, place in the lane (following a move or a left-edge drag), and the move drag.
    private func placed(_ view: some View, width: CGFloat) -> some View {
        let height: CGFloat = rowHeight - Theme.Space.s
        let x: CGFloat = CGFloat(Double(region.start) / ticksPerPoint) + dragX + trimLeft
        let isDragging = dragX != 0 || trimLeft != 0 || trimRight != 0
        let opacity: Double = isDragging ? 0.8 : 1
        return view
            .frame(width: width, height: height)
            .offset(x: x, y: Theme.Space.xs)
            .opacity(opacity)
            .gesture(moveGesture)
    }

    /// The move drag: the block follows the finger onto the magnet or a hit, one undo step on release.
    private var moveGesture: some Gesture {
        contacts.blockDrag(.block, preview: { dx in
            dragX = dx.map { dragOffset($0) } ?? 0
        }, commit: drop(movedBy:))
    }

    /// An audio region's file as it sounds over the stretch the region plays: drawn from the
    /// source range, read off the main thread (`WaveformCache`), at the region's own level. A video part has none.
    @ViewBuilder private func waveform(tint: Color) -> some View {
        if file.kind == .audio {
            RegionWaveform(url: documents.mediaURL(file), offset: region.offset, length: region.length,
                           level: Float(region.linearGain), tint: tint)
        }
    }

    /// The fades as they play, or as a grip drags one until the finger lifts.
    private var shownFades: (fadeIn: Int, fadeOut: Int) {
        guard let fadeDrag else { return region.effectiveFades }
        return Arranging.fadeLengths(region, edge: fadeDrag.edge, toFrames: fadeDrag.frames)
    }

    /// The region's fades over it, drawn as the curve they play: a line from the bottom corner
    /// rising to the top over the fade-in, falling to the bottom over the fade-out. The grips on
    /// the top corners drag them; the hold menu's Fades & Gain sets them by number.
    private var fadeMarks: some View {
        let fades = shownFades
        let total = Double(Swift.max(region.length, 1))
        let inShare = Double(fades.fadeIn) / total, outShare = Double(fades.fadeOut) / total
        let inCurve = region.fadeInCurve, outCurve = region.fadeOutCurve
        return Canvas { context, size in
            func curve(_ share: Double, _ shape: FadeCurve, rising: Bool) {
                guard share > 0 else { return }
                let width = size.width * CGFloat(share)
                var path = Path()
                for step in 0...24 {
                    let progress = Double(step) / 24
                    let level = CGFloat(shape.level(rising ? progress : 1 - progress))
                    let x = (rising ? 0 : size.width - width) + width * CGFloat(progress)
                    let point = CGPoint(x: x, y: size.height * (1 - level))
                    if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                context.stroke(path, with: .color(Theme.Color.text.opacity(0.7)), lineWidth: 1)
            }
            curve(inShare, inCurve, rising: true)
            curve(outShare, outCurve, rising: false)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// A video part's hits over it: a line the full height where the picture cuts, a short one
    /// from the bottom where a sound in its own audio begins. Drawn, never touched.
    private var hitMarks: some View {
        Canvas { [ownHits, ticksPerPoint] context, size in
            for hit in ownHits {
                let x = CGFloat(Double(hit.tick - region.start) / ticksPerPoint)
                guard x >= 0, x <= size.width else { continue }
                let top = hit.kind == .cut ? 0 : size.height * 0.55
                context.fill(Path(CGRect(x: x, y: top, width: 1.5, height: size.height - top)),
                             with: .color(Theme.Color.accent))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Where the block shows while the finger moves: an audio region on a hit as soon as one is
    /// within reach.
    private func dragOffset(_ translation: CGFloat) -> CGFloat {
        let tick = region.start + ArrangeZoom.ticks(dragged: Double(translation), ticksPerPoint: ticksPerPoint)
        guard let hit = ArrangeView.hit(near: tick, in: hits, ticksPerPoint: ticksPerPoint, snapping: snapsHere) else {
            return snap.previewOffset(from: region.start, translation: translation, ticksPerPoint: ticksPerPoint, meter: meter)
        }
        return CGFloat(Double(hit - region.start) / ticksPerPoint)
    }

    /// One undo step: onto the hit within reach, else to the nearest bar.
    private func drop(movedBy translation: CGFloat) {
        let delta = ArrangeZoom.ticks(dragged: Double(translation), ticksPerPoint: ticksPerPoint)
        if let hit = ArrangeView.hit(near: region.start + delta, in: hits, ticksPerPoint: ticksPerPoint,
                                     snapping: snapsHere) {
            if let command = Hits.placed(region, in: track, at: hit) { documents.attempt(command) }
        } else if let command = Arranging.moved(region, in: track, byTicks: delta, meter: meter, snap: snap) {
            documents.attempt(command)
        }
    }

    /// Starts the region exactly on the first hit after its start, one undo step.
    private func placeAtNextHit() {
        guard let hit = nextHit, let command = Hits.placed(region, in: track, at: hit) else { return }
        documents.attempt([command], title: "Place at Next Hit")
    }

    /// The hold menu, apart from the block so each expression stays small enough to type-check.
    @ViewBuilder private var menu: some View {
        placeActions
        SnapPicker(snap: $snap)
        if !hits.isEmpty {
            Toggle("Snap to Hits", systemImage: "scope", isOn: $snapsToHits)
        }
        partActions
    }

    /// Its bars as the loop, and its start on the next hit of the song's video.
    @ViewBuilder private var placeActions: some View {
        ArrangeBlockLoopButton(target: .region(region.id), track: track.id)
        if nextHit != nil {
            Button("Place at Next Hit", systemImage: "arrow.right.to.line") { placeAtNextHit() }
        }
    }

    /// What this part can do: a video part has no fades, an audio region no color. One list, for
    /// the hold menu and for VoiceOver.
    @ViewBuilder private var partActions: some View {
        switch file.kind {
        case .audio:
            Button("Fades, Gain & Warp…", systemImage: "slider.horizontal.below.rectangle") { openSettings() }
            Button("Convert to MIDI…", systemImage: "pianokeys") { router.sheet = .convertToMIDI(track.id, region.id) }
            Button("Pitch & Texture…", systemImage: "tuningfork") { router.sheet = .regionBake(track.id, region.id) }
        case .video:
            Button("Color…", systemImage: "camera.filters") { openSettings() }
        }
        // The speech in the part as subtitles, heard on the device (SUBS).
        Button("Transcribe…", systemImage: "captions.bubble") { router.sheet = .transcribe(track.id, region.id) }
        Button("Duplicate", systemImage: "plus.square.on.square") { duplicate() }
        Button("Split at Playhead", systemImage: "scissors") { split() }
        Button("Trim Start to Playhead", systemImage: "arrow.right.to.line") { trimToPlayhead(.start) }
        Button("Trim End to Playhead", systemImage: "arrow.left.to.line") { trimToPlayhead(.end) }
        if joins {
            Button("Consolidate", systemImage: "rectangle.compress.vertical") { consolidate() }
        }
        if canBake {
            Button("Bake Effects", systemImage: "square.and.arrow.down.on.square") { bake() }
        }
        Button("Remove from Song", systemImage: "trash", role: .destructive) { remove() }
        // The file itself: every region and clip that plays it, and a sampler holding it (undoable).
        Button("Remove File from Song", systemImage: "trash.slash", role: .destructive) { removeFile() }
    }

    private func removeFile() {
        documents.attempt(.removeMedia(file.id))
    }

    /// What a tap opens: an audio region's fades, gain and warp, a video part's color.
    private func openSettings() {
        switch file.kind {
        case .audio: router.sheet = .regionEdit(track.id, region.id)
        case .video: router.sheet = .regionColor(track.id, region.id)
        }
    }

    /// An audio region on a track with an effect switched on, and no export or bake under way.
    private var canBake: Bool {
        file.kind == .audio && track.inserts.contains(where: { !$0.isBypassed }) && !documents.isExporting
    }

    /// Renders the track's effects into a new file and swaps the region for it, one undo step
    /// (`DocumentController.bakeEffects`).
    private func bake() {
        let documents = documents, plugins = engine.plugins
        let region = region.id, track = track.id
        Task { await documents.bakeEffects(region: region, on: track, plugins: plugins) }
    }

    /// VoiceOver's region: one element, its label, the tap, and every action the hold menu and the
    /// grips offer. Split in groups so each chain stays small enough to type-check.
    private func accessible(_ view: some View) -> some View {
        let element = view
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spokenLabel)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(file.kind == .audio ? "Opens fades, gain and warp." : "Opens color.")
            .accessibilityAction { openSettings() }
            .accessibilityActions {
                placeActions
                partActions
            }
        return fadeActions(trimActions(moveActions(element)))
    }

    private func moveActions(_ view: some View) -> some View {
        view
            .accessibilityAction(named: "Move One Bar Later") { move(byBars: 1) }
            .accessibilityAction(named: "Move One Bar Earlier") { move(byBars: -1) }
    }

    private func trimActions(_ view: some View) -> some View {
        view
            .accessibilityAction(named: "Trim Start One Beat Later") { trim(.start, beats: 1) }
            .accessibilityAction(named: "Trim End One Beat Earlier") { trim(.end, beats: -1) }
            .accessibilityAction(named: "Extend End One Beat") { trim(.end, beats: 1) }
    }

    private func fadeActions(_ view: some View) -> some View {
        view.accessibilityActions {
            if file.kind == .audio {
                Button("Fade In One Beat Longer") { fade(.start, beats: 1) }
                Button("Fade In One Beat Shorter") { fade(.start, beats: -1) }
                Button("Fade Out One Beat Longer") { fade(.end, beats: 1) }
                Button("Fade Out One Beat Shorter") { fade(.end, beats: -1) }
            }
        }
    }

    /// A grip along one edge; it wins over the move drag. It looks narrow (a 4-pt stripe with
    /// 8 pt either side), and it TAKES a full touch target: the hit area reaches 12 pt further on
    /// each side, 44 pt in all, half of it beyond the region's edge.
    private func edgeHandle(_ edge: Arranging.Edge) -> some View {
        Rectangle()
            .fill(Theme.Color.track(track.colorIndex).opacity(0.6))
            .frame(width: Theme.Space.xs)
            .padding(.horizontal, Theme.Space.s)
            .contentShape(Rectangle().inset(by: -Theme.Space.m))
            .highPriorityGesture(trimGesture(edge))
            .accessibilityHidden(true)
    }

    /// An edge drag: the edge shows on the magnet's line the release trims to, at this zoom, and
    /// trims once when the finger lifts.
    private func trimGesture(_ edge: Arranging.Edge) -> some Gesture {
        contacts.blockDrag(.grip, preview: { dx in
            guard let dx else { trimLeft = 0; trimRight = 0; return }
            let from: Tick = edge == .start ? region.start : region.start + length
            let shown = snap.previewOffset(from: from, translation: dx, ticksPerPoint: ticksPerPoint, meter: meter)
            if edge == .start { trimLeft = shown } else { trimRight = shown }
        }, commit: { dx in
            let delta = ArrangeZoom.ticks(dragged: Double(dx), ticksPerPoint: ticksPerPoint)
            apply(edge, byTicks: delta, snap: snap)
        })
    }

    /// A grip on one top corner — the fade-in's on the left, the fade-out's on the right — that
    /// sits where its fade ends and drags it longer or shorter; it wins over the move drag. It
    /// looks small (an 8-pt square just inside the top) and takes a 44-pt touch target centred on
    /// it, so the lower part of each edge stays the trim handle. The fade follows the finger and
    /// is set ONCE when it lifts: one command, one undo step. Audio regions only.
    @ViewBuilder private func fadeGrip(_ edge: Arranging.Edge, width: CGFloat) -> some View {
        if file.kind == .audio {
            let centre: CGFloat = gripCentre(edge, width: width)
            let inset: CGFloat = Self.gripInset
            let half: CGFloat = Self.gripTarget / 2
            RoundedRectangle(cornerRadius: 2)
                .fill(Theme.Color.text)
                .frame(width: Self.gripSize, height: Self.gripSize)
                .frame(width: Self.gripTarget, height: Self.gripTarget)
                .contentShape(Rectangle())
                .offset(x: centre - half, y: inset - half)
                .highPriorityGesture(fadeGesture(edge))
                .accessibilityHidden(true)
        }
    }

    /// Where a fade grip's centre sits: at the end of its fade, held just inside the block.
    private func gripCentre(_ edge: Arranging.Edge, width: CGFloat) -> CGFloat {
        let fades = shownFades
        let total = CGFloat(Swift.max(region.length, 1))
        let frames: Int = edge == .start ? fades.fadeIn : fades.fadeOut
        let share = CGFloat(frames) / total
        let fadeEndX: CGFloat = edge == .start ? share * width : width - share * width
        let inset = Self.gripInset
        return Swift.max(inset, Swift.min(fadeEndX, width - inset))
    }

    /// A fade grip's drag: the fade follows the finger and is set once, when it lifts.
    private func fadeGesture(_ edge: Arranging.Edge) -> some Gesture {
        let drawnWidth = Double(length) / ticksPerPoint
        return contacts.blockDrag(.grip, preview: { dx in
            guard let dx else { fadeDrag = nil; return }
            let frames = Arranging.fadeFrames(region, edge: edge, dragged: Double(dx), widthPoints: drawnWidth)
            fadeDrag = (edge: edge, frames: frames)
        }, commit: { dx in
            let frames = Arranging.fadeFrames(region, edge: edge, dragged: Double(dx), widthPoints: drawnWidth)
            setFade(edge, toFrames: frames)
        })
    }

    /// One command, one undo step.
    private func setFade(_ edge: Arranging.Edge, toFrames frames: Int) {
        guard let command = Arranging.faded(region, edge: edge, toFrames: frames, in: track) else { return }
        documents.attempt([command], title: edge == .start ? "Fade In" : "Fade Out")
    }

    /// VoiceOver's fades by one beat: the same command a grip sets; said after (audit A3 #6).
    private func fade(_ edge: Arranging.Edge, beats: Int) {
        guard file.kind == .audio,
              let command = Arranging.faded(region, edge: edge, byBeats: beats, in: track, project: store.project) else {
            return ArrangeSpeech.say(edge == .start ? "The fade in cannot change further." : "The fade out cannot change further.")
        }
        guard documents.attempt([command], title: edge == .start ? "Fade In" : "Fade Out") else { return }
        ArrangeSpeech.say(edge == .start ? "Fade in changed by \(beats) beat" : "Fade out changed by \(beats) beat")
    }

    /// The fade grip as it shows, and the touch it takes.
    private static let gripSize: CGFloat = 8
    private static let gripTarget: CGFloat = 44
    /// How far a grip's centre stays inside the block's edges and top.
    private static let gripInset: CGFloat = gripSize / 2 + 2

    /// VoiceOver's trims by one beat, on the beat whatever the magnet says; said after (audit A3 #6).
    private func trim(_ edge: Arranging.Edge, beats: Tick) {
        let delta = beats * meter.ticksPerBeat(at: region.start)
        let found = edge == .end && beats > 0
            ? Arranging.extended(region, byTicks: delta, in: track, project: store.project, snap: .beat)
            : Arranging.trimmed(region, edge: edge, byTicks: delta, in: track, project: store.project, snap: .beat)
        guard let commands = found else {
            return ArrangeSpeech.say("Not trimmed: the region stops at its file's edge, bar 1 and the next region.")
        }
        guard documents.attempt(commands, title: "Trim Region") else { return }
        let placed = store.project.track(track.id)?.regions.first { $0.id == region.id } ?? region
        ArrangeSpeech.say(edge == .start ? "Starts at " + ArrangeSpeech.position(placed.start, meter: meter) : "End trimmed")
    }

    /// The end drawn past the file repeats the region up to where the finger lifted (`Arranging.extended`).
    private func apply(_ edge: Arranging.Edge, byTicks delta: Tick, snap: SnapGrid) {
        let commands = edge == .end
            ? Arranging.extended(region, byTicks: delta, in: track, project: store.project, snap: snap)
            : Arranging.trimmed(region, edge: edge, byTicks: delta, in: track, project: store.project, snap: snap)
        guard let commands else { return }
        documents.attempt(commands, title: Self.loops(commands) ? "Loop Region" : "Trim Region")
    }

    /// Whether the commands place copies of the region, rather than only trim it.
    private static func loops(_ commands: [Command]) -> Bool {
        commands.contains { if case .placeAudio = $0 { return true } else { return false } }
    }

    private func move(byBars bars: Tick) {
        guard let command = Arranging.moved(region, in: track,
                                            byTicks: Arranging.ticks(movingBars: bars, from: region.start, meter: meter),
                                            meter: meter) else {
            return ArrangeSpeech.say("Not moved: the region stops at bar 1 and at the next region.")
        }
        guard documents.attempt(command) else { return }
        let placed = store.project.track(track.id)?.regions.first { $0.id == region.id } ?? region
        ArrangeSpeech.say("Moved to " + ArrangeSpeech.position(placed.start, meter: meter))
    }

    private func remove() {
        documents.attempt(.removeRegion(track: track.id, region.id))
    }

    /// A cut on the magnet's line nearest the playhead (C5; at the playhead with it off): nothing
    /// of the file is lost, both parts stay movable and trimmable, and one Undo joins them again.
    private func split() {
        let project = store.project
        let at = snap.nearest(engine.playheadTick(in: project), meter: project.meterMap)
        documents.attempt(.splitRegion(track: track.id, region.id, at: at, newID: RegionID()))
    }

    /// Drops what lies before the playhead (`.start`) or after it (`.end`): the edge goes to the
    /// magnet's line nearest the playhead, where Split at Playhead cuts. The file keeps all of it
    /// — dragging the edge back shows it again — and it is one undo step. What stays is said, or
    /// why nothing was trimmed.
    private func trimToPlayhead(_ edge: Arranging.Edge) {
        let project = store.project
        guard let commands = Arranging.trimmed(region, edge: edge, to: engine.playheadTick(in: project), in: track,
                                               project: project, snap: snap) else {
            return documents.refuse(because: "the cut does not fall inside this part")
        }
        let title = edge == .start ? "Trim Start to Playhead" : "Trim End to Playhead"
        guard documents.attempt(commands, title: title) else { return }
        let placed = store.project.track(track.id)?.regions.first { $0.id == region.id } ?? region
        ArrangeSpeech.say(edge == .start ? "Starts at " + ArrangeSpeech.position(placed.start, meter: meter) : "End trimmed")
    }

    private func duplicate() {
        guard let commands = Arranging.duplicated(region, in: track, project: store.project) else {
            return documents.refuse(because: ArrangeSpeech.noRoom)
        }
        documents.attempt(commands, title: "Duplicate Region")
    }

    /// Joins the region with the pieces of the same file it continues — only when no bounce is needed.
    private func consolidate() {
        guard let command = Arranging.consolidated(region, in: track, project: store.project) else {
            return documents.refuse(because: ArrangeSpeech.nothingToJoin)
        }
        documents.attempt(command)
    }
}

/// A preview of the saved notes. Zoom only rescales the canvas; the marks change with the clip.
private struct ClipNoteMarks: View, Equatable {
    let notes: [Note]
    let length: Tick
    let tint: Color

    var body: some View {
        let picture = ClipNoteOverview(notes: notes, length: length)
        Canvas { context, size in
            var path = Path()
            for mark in picture.marks {
                let x = mark.x * size.width
                path.addRect(CGRect(x: x, y: mark.y * size.height,
                                    width: min(size.width - x, max(1, mark.width * size.width)),
                                    height: max(1, mark.height * size.height)))
            }
            context.fill(path, with: .color(tint))
        }
        .clipped()
    }
}

/// The waveform inside an audio region: each column's lowest-to-highest sample in the track's hue,
/// with its RMS inside those bounds. The picture follows the source range and display resolution.
/// The cache reads off the main thread. The region owns all gestures and accessibility actions.
private struct RegionWaveform: View {
    let url: URL?
    /// The first frame of the file the region plays, and how many.
    let offset: Int
    let length: Int
    /// The region's own level as a factor.
    let level: Float
    let tint: Color

    @Environment(\.displayScale) private var displayScale
    @State private var loaded: (request: WaveformCache.Request, overview: WaveformOverview)?

    var body: some View {
        GeometryReader { geometry in
            let request = WaveformCache.Request(url: url, offset: offset, length: length,
                                                pixels: geometry.size.width * displayScale)
            Canvas { context, size in
                guard let request, let loaded, loaded.request.sameRange(as: request),
                      size.width > 0, size.height > 0 else { return }
                let picture = loaded.overview
                let mid = size.height / 2
                let pointsPerFrame = size.width / CGFloat(length)
                var peaks = Path(), bodies = Path()
                for (index, column) in picture.columns.enumerated() {
                    let frame = index * picture.framesPerColumn
                    let x = CGFloat(frame) * pointsPerFrame
                    let width = CGFloat(min(picture.framesPerColumn, picture.frameCount - frame)) * pointsPerFrame
                    let top = mid - Self.drawn(column.max, level) * mid
                    let bottom = mid - Self.drawn(column.min, level) * mid
                    peaks.addRect(CGRect(x: x, y: top, width: width, height: max(Self.hairline, bottom - top)))
                    let rms = max(0, Self.drawn(column.rms, level)) * mid
                    let bodyTop = max(top, mid - rms)
                    let bodyBottom = min(bottom, mid + rms)
                    if bodyBottom > bodyTop {
                        bodies.addRect(CGRect(x: x, y: bodyTop, width: width, height: bodyBottom - bodyTop))
                    }
                }
                context.fill(peaks, with: .color(tint.opacity(Self.peakOpacity)))
                context.fill(bodies, with: .color(tint.opacity(Self.bodyOpacity)))
            }
            .task(id: request) {
                guard let request else { loaded = nil; return }
                if let loaded, loaded.request.sameRange(as: request),
                   loaded.overview.framesPerColumn <= request.framesPerColumn { return }
                // During a continuous pinch draw the existing picture until the new detail settles.
                do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
                guard let read = await WaveformCache.shared.overview(request), !Task.isCancelled else { return }
                loaded = (request, read)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// A sample at the region's level, held to the block (±1); a value that is not a number is silence.
    private nonisolated static func drawn(_ value: Float, _ level: Float) -> CGFloat {
        let scaled = value * level
        guard scaled.isFinite else { return 0 }
        return CGFloat(Swift.min(Swift.max(scaled, -1), 1))
    }

    /// The thinnest a column is drawn — silence is a line, not nothing.
    private nonisolated static let hairline: CGFloat = 0.5
    /// Muted: the wave sits behind the name and the fades, in the track's hue, never brighter than them.
    private nonisolated static let peakOpacity: Double = 0.35
    private nonisolated static let bodyOpacity: Double = 0.6
}

/// What a VoiceOver action in the arrangement says after it (audit A3 #6): the new place, or why
/// nothing moved. Said the app's one way (`Theme.Accessibility`).
@MainActor
enum ArrangeSpeech {
    /// What follows "Not done:" (`DocumentController.refuse`).
    static let noRoom = "there is no room for a copy after it"
    static let nothingToJoin = "there is nothing it can join with"

    static func say(_ text: String) {
        Theme.Accessibility.announce(Announcement(text, priority: .normal))
    }

    /// "bar 5, beat 1" — the place as the note editor says it, on the beat.
    static func position(_ tick: Tick, meter: MeterMap) -> String {
        NoteEditing.spokenPosition(tick, meter: meter, grid: meter.ticksPerBeat(at: tick))
    }
}

extension EnvironmentValues {
    /// The height of a track's row in Arrange, which grows into free room (`ArrangeView.rowHeight`).
    @Entry var arrangeRowHeight: CGFloat = 56
}

extension EnvironmentValues {
    @Entry var arrangeVerticalZoom: CGFloat = 1
}
