import EchoelCore
import SwiftUI

/// The tracks of the song. Adding, renaming, recolouring, muting, soloing and deleting all
/// go through commands.
struct TrackListView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(StudioRouter.self) private var router
    /// Opens a track's editor.
    let open: (TrackID) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(spacing: Theme.Space.hairline) {
                ForEach(store.project.tracks) { track in
                    TrackRow(track: track, open: open)
                }
                // Two tracks of one name read alike in the mixer, the arrangement and the session
                // (recording 10088 shows two called "Drums 2"): said here, numbered in one tap.
                if let notice = TrackNaming.notice(in: store.project) {
                    SharedNamesRow(notice: notice)
                }
                AddTrackMenu()
                    .padding(Theme.Space.m)
                // A song of one or two tracks left most of the page empty (device video 10021):
                // say what a track is for, and the one way to open its editor.
                if store.project.tracks.count < 3 {
                    Text("Each part of the song is a track: instrument and drum tracks play notes, audio and video tracks hold files and takes, return tracks carry shared effects. Tap an instrument track to edit it.")
                        .font(Theme.Font.label)
                        .foregroundStyle(Theme.Color.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Theme.Space.m)
                }
                // Learn from the first screen, not only from the Song menu's App section (simplify
                // audit 2026-11-27, SIMP-10a): the same sheet, through the one slot (Law 7).
                Button {
                    router.sheet = .learn
                } label: {
                    Label(StudioPlace.learn.title, systemImage: "book")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(EchoelRowButtonStyle())
                .padding(.horizontal, Theme.Space.m)
                .accessibilityHint("Short chapters on what the app does and where its controls are.")
            }
        }
        .background(Theme.Color.background)
    }
}

struct TrackRow: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(StudioRouter.self) private var router
    /// The least room the name keeps beside the buttons — about a dozen letters, "Instrument 1" —
    /// growing with the text. Beside four buttons a 375 pt phone left it about 45 pt, a few letters
    /// (W18, M8); readable names come before short rows (founder decision, W18b-2).
    @ScaledMetric(relativeTo: .body) private var nameRoom: CGFloat = 90
    @State private var losing: PluginLossQuestion?
    let track: Track
    let open: (TrackID) -> Void

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            RoundedRectangle(cornerRadius: Theme.Radius.small)
                .fill(Theme.Color.track(track.colorIndex))
                .frame(width: 6)
                .accessibilityHidden(true)
            // One line where the name keeps its room, else the name over the buttons — measured row
            // by row at any text size: a wide phone, or a track with fewer buttons, keeps one line.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.Space.m) {
                    nameColumn(idealWidth: nameRoom, minHeight: Theme.Size.trackRowHeight)
                    buttons
                }
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    nameColumn(idealWidth: nil, minHeight: Theme.Size.touch)
                    // At the trailing edge, where a one-line row has them: mute and solo stay one
                    // column down the list, whichever rows break.
                    buttons
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.vertical, Theme.Space.s)
            }
        }
        .padding(.horizontal, Theme.Space.m)
        .frame(minHeight: Theme.Size.trackRowHeight)
        .background(Theme.Color.surface)
        .contextMenu {
            Button("Rename Track…", systemImage: "pencil") { router.sheet = .rename(.track(track.id)) }
            // Automate, Modulate and the track's effects from the track list too — before, only a
            // hold on the name in Arrange reached the first two, and only the Mixer the effects
            // (hidden-features audit 2026-11-20, #8 and #13).
            AutomateMenu(owner: .track(track.id))
            ModulateMenu(owner: .track(track.id))
            Button("Effects…", systemImage: "slider.horizontal.3") { router.sheet = .effects(track.id) }
            Button("Move Up", systemImage: "arrow.up") { move(by: -1) }
                .disabled(index == 0)
            Button("Move Down", systemImage: "arrow.down") { move(by: 1) }
                .disabled(index.map { $0 >= store.project.tracks.count - 1 } ?? true)
            Menu("Color") {
                ForEach(0..<Palette.trackColorCount, id: \.self) { index in
                    Button(Theme.Color.trackName(index)) {
                        documents.attempt(.setTrackColor(track.id, colorIndex: index))
                    }
                }
            }
            Button("Delete Track", role: .destructive) { deleteTrack() }
        }
        .asking($losing)
    }

    /// Its plugins are asked for their settings while they are there, so Undo brings the sound back.
    private func deleteTrack() {
        let id = track.id, documents = documents
        losing = engine.plugins.takingOut(engine.plugins.slots(of: track), in: store) {
            documents.attempt(.removeTrack(id))
        }
    }

    /// The name and the kind, the door to an instrument track's editor: the row's whole height, not
    /// the two lines alone, which were about 39 pt (W18, m13). Two lines for a long name.
    /// `idealWidth` is the room it asks for beside the buttons; nil over them.
    private func nameColumn(idealWidth: CGFloat?, minHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxs) {
            Text(track.name)
                .font(Theme.Font.body)
                .foregroundStyle(Theme.Color.text)
                .lineLimit(2)
            Text(track.typeName)
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
        }
        .frame(idealWidth: idealWidth, maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { if track.kind == .instrument { open(track.id) } }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(track.kind == .instrument ? .isButton : [])
        .accessibilityHint(track.kind == .instrument ? "Opens the editor." : "")
        .accessibilityLabel("\(track.name), \(track.typeName), \(Theme.Color.trackName(track.colorIndex))")
        .accessibilityAction(named: "Rename Track") { router.sheet = .rename(.track(track.id)) }
        .accessibilityAction(named: "Move Track Up") { move(by: -1) }
        .accessibilityAction(named: "Move Track Down") { move(by: 1) }
        .accessibilityAction(named: "Delete Track") { deleteTrack() }
    }

    /// Arm, the video doors, live play, mute and solo, side by side whatever the layout.
    private var buttons: some View {
        HStack(spacing: Theme.Space.m) {
            if track.kind == .audio || track.kind == .instrument { ArmButton(track: track) }
            if track.kind == .video { VideoTrackButtons(track: track) }
            if track.kind == .instrument { liveButton }
            Button {
                documents.attempt(.setMute(track.id, !track.mixer.isMuted))
            } label: {
                Text("M")
            }
            .buttonStyle(ToolButtonStyle(isActive: track.mixer.isMuted))
            .accessibilityLabel("Mute \(track.name)")
            .accessibilityValue(track.mixer.isMuted ? "On" : "Off")
            .voiceNames(shown: "M", word: "Mute", spoken: "Mute \(track.name)")
            Button {
                documents.attempt(.setSolo(track.id, !track.mixer.isSoloed))
            } label: {
                Text("S")
            }
            .buttonStyle(ToolButtonStyle(isActive: track.mixer.isSoloed))
            .accessibilityLabel("Solo \(track.name)")
            .accessibilityValue(track.mixer.isSoloed ? "On" : "Off")
            .voiceNames(shown: "S", word: "Solo", spoken: "Solo \(track.name)")
        }
    }

    private var liveButton: some View {
        let isLive = engine.liveTrackID(in: store.project) == track.id
        return Button {
            Task { await recording.chooseLiveInstrument(track.id) }
        } label: {
            Image(systemName: "pianokeys")
        }
        .buttonStyle(ToolButtonStyle(isActive: isLive))
        .disabled(recording.isRecording)
        .accessibilityLabel("Play \(track.name) on the keys")
        .accessibilityAddTraits(isLive ? .isSelected : [])
        .accessibilityHint(recording.isRecording ? "Locked while a take records." : "A connected MIDI keyboard also plays this instrument.")
    }

    private var index: Int? { store.project.trackIndex(track.id) }

    /// One place up or down the list (and the arrangement, the mixer and the session with it).
    private func move(by step: Int) {
        guard let position = index else { return }
        let target = position + step
        guard store.project.tracks.indices.contains(target) else { return }
        documents.attempt(.moveTrack(track.id, toIndex: target))
    }
}

/// Arms a track for recording, with a contextual action for two available stereo pairs. An
/// instrument track records MIDI and plays it live.
struct ArmButton: View {
    @Environment(RecordController.self) private var recording
    let track: Track

    var body: some View {
        let armed = recording.isArmed(track.id)
        Button {
            Task { await recording.toggleArm(track.id) }
        } label: {
            Image(systemName: "record.circle")
        }
        .buttonStyle(ToolButtonStyle(isActive: armed, fill: .recording))
        .contextMenu {
            if !armed, recording.canArmTogether(track.id) {
                Button("Record Both Stereo Pairs") { recording.armTogether(track.id) }
            }
        }
        .accessibilityActions {
            if !armed, recording.canArmTogether(track.id) {
                Button("Record Both Stereo Pairs") { recording.armTogether(track.id) }
            }
        }
        .accessibilityLabel("Arm \(track.name) for Recording")
        .accessibilityValue(armed ? "On" : "Off")
    }
}

struct AddTrackMenu: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(StudioRouter.self) private var router

    var body: some View {
        Menu {
            // A full kind stays in the list, off, with the limit as the item's second line —
            // the name stays the name. Drums comes right after Instrument.
            ForEach(TrackKind.addTrackOrder, id: \.self) { kind in
                Button { add(kind) } label: {
                    Text(kind.displayName)
                    if !store.project.canAddTrack(kind) { Text("The song holds \(Track.limit(for: kind)), the most it can.") }
                }
                .disabled(!store.project.canAddTrack(kind))
                if kind == .instrument { drumsButton }
            }
        } label: {
            Label("Add Track", systemImage: "plus")
                .font(Theme.Font.label)
                .foregroundStyle(Theme.Color.text)
                .frame(maxWidth: .infinity, minHeight: Theme.Size.touch)
                .background(
                    // A control's boundary (3.6:1), not a divider.
                    RoundedRectangle(cornerRadius: Theme.Radius.medium)
                        .stroke(Theme.Color.borderStrong, lineWidth: 1)
                )
        }
    }

    private var drumsButton: some View {
        Button { addDrums() } label: {
            Text("Drums")
            if !store.project.canAddTrack(.instrument) {
                Text("The song holds \(Track.limit(for: .instrument)) instrument tracks, the most it can.")
            }
        }
        .disabled(!store.project.canAddTrack(.instrument))
    }

    /// An instrument track playing the drum kit, with an empty one-bar pattern ready to fill.
    private func addDrums() {
        let track = TrackID(), clip = ClipID()
        let name = Names.firstFree("Drums", taken: store.project.tracks.map(\.name))
        let added = documents.attempt([
            .addTrack(id: track, name: name, kind: .instrument, index: nil),
            .setInstrumentDevice(track, .drums),
            .createClip(track: track, id: clip, name: "Beat", length: MusicalTime.ticksPerBar(store.project.timeSignature)),
            .placeClip(track: track, id: PlacementID(), clip: clip, start: 0),
        ], title: "Add Drums")
        // Straight to the steps of the new beat, so the first hit is one tap away (plan point 5
        // from the 10083 recording: five minutes passed without a note of one's own). The steps
        // are the musician's; nothing is filled in for them.
        if added { router.sheet = .clip(track, clip) }
    }

    private func add(_ kind: TrackKind) {
        let name = Names.firstFree(kind.displayName, taken: store.project.tracks.map(\.name))
        documents.attempt(.addTrack(id: TrackID(), name: name, kind: kind, index: nil))
    }
}

extension TrackKind {
    var displayName: String {
        switch self {
        case .instrument: "Instrument"
        case .audio: "Audio"
        case .returnTrack: "Return"
        case .video: "Video"
        }
    }

    /// The kinds in Add Track's order — Instrument, then (Drums), Audio, Video, Return: the
    /// everyday ones first (audit 2026-11-27, F12). The menu's order only; the cases keep theirs.
    static var addTrackOrder: [TrackKind] { allCases.sorted { $0.addTrackRank < $1.addTrackRank } }

    /// A new kind does not build until it has its place in Add Track.
    private var addTrackRank: Int {
        switch self {
        case .instrument: 0
        case .audio: 1
        case .video: 2
        case .returnTrack: 3
        }
    }
}

/// The line over Add Track while two or more tracks carry one name, and the one tap that numbers
/// all but one track of each such name — one undo step (`TrackNaming.numbering`).
struct SharedNamesRow: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    let notice: String

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            Text(notice)
                .font(Theme.Font.label)
                .foregroundStyle(Theme.Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Number Them") {
                documents.attempt(TrackNaming.numbering(in: store.project), title: TrackNaming.title)
            }
            .buttonStyle(ToolButtonStyle())
            .accessibilityHint("Numbers all but one track of each shared name, so no two tracks share a name.")
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.top, Theme.Space.m)
    }
}

extension Track {
    /// What the track list calls it: an instrument track says which instrument it plays.
    var typeName: String {
        kind == .instrument ? instrument.device.title : kind.displayName
    }
}

/// A video track's doors (wave W7): film a take with the rear camera, import a video from the
/// photo library or the Files app at the end of the track, and show the video window again.
struct VideoTrackButtons: View {
    @Environment(ProjectStore.self) private var store
    @Environment(StudioRouter.self) private var router
    @AppStorage(VideoWindow.shownKey) private var showsVideoWindow = true
    let track: Track

    var body: some View {
        Button { router.sheet = .cameraTake(track.id) } label: { Image(systemName: "video") }
            .buttonStyle(ToolButtonStyle())
            .accessibilityLabel("Film a Take on \(track.name)")
            .accessibilityHint("Plays the song and films with the rear camera.")
        Menu {
            Button("From Photos", systemImage: "photo.on.rectangle") { router.sheet = .importVideoFromPhotos(track.id, end) }
            Button("From Files", systemImage: "folder") { router.sheet = .importVideoFromFiles(track.id, end) }
            Button(showsVideoWindow ? "Hide Video Window" : "Show Video Window", systemImage: "film") {
                showsVideoWindow.toggle()
            }
        } label: {
            Image(systemName: "plus.rectangle.on.rectangle")
        }
        .buttonStyle(ToolButtonStyle())
        .accessibilityLabel("Add Video to \(track.name)")
    }

    /// The first bar after the track's last part.
    private var end: Tick {
        let project = store.project
        let last = track.regions.compactMap { Arranging.end(of: $0, in: project) }.max() ?? 0
        return project.meterMap.nextBarLine(atOrAfter: last)
    }
}
