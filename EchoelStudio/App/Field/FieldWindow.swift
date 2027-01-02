import EchoelCore
import SwiftUI

/// The Field as a small window over the other views (wave W3): the picture stays in sight while
/// the song is arranged and mixed, and fullscreen is one tap away. The transport's Field Window
/// switch shows and hides it — under More on a phone held upright, where the transport has no room
/// for it; it hides itself while the Field is the chosen view, so one picture is
/// drawn at a time. Not a modal — it is layered over the view, and the fullscreen is too (Law 7:
/// the one `.sheet(item:)` keeps its enum). It rests in a corner and can be dragged by the handle
/// in its bar to another (`FieldWindowDock`), so it gets out of the way of what it covers.
struct FieldWindow: View {
    /// Whether the window shows over the views; kept on this device, never in the song.
    nonisolated static let shownKey = "field.window.shown"
    /// The corner it rests in (`CardCorner`), kept on this device.
    nonisolated static let cornerKey = "field.window.corner"

    let expand: () -> Void
    let close: () -> Void
    /// The corner it rests in, in words, for VoiceOver.
    var place = ""
    /// The handle is dragged this far from where the drag began; and let go there.
    var dragged: (CGSize) -> Void = { _ in }
    var dropped: (CGSize) -> Void = { _ in }
    /// The handle's own action, for a musician who does not drag: on to the next corner.
    var moveOn: () -> Void = {}
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        VStack(spacing: 0) {
            Button(action: expand) {
                FieldView()
                    .frame(width: width, height: width * 10 / 16)
                    // The picture takes no touches of its own: the whole card is the door.
                    .allowsHitTesting(false)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Field")
            .accessibilityHint("Opens the Field in full screen.")
            Divider().overlay(Theme.Color.border)
            HStack(spacing: 0) {
                Button(action: expand) { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(.plain)
                    .frame(width: Theme.Size.touch, height: Theme.Size.touch)
                    .accessibilityLabel("Full Screen")
                handle
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .frame(width: Theme.Size.touch, height: Theme.Size.touch)
                    .accessibilityLabel("Hide Field Window")
                    // On a phone held upright the switch sits under More, not in the transport (W18).
                    .accessibilityHint("Field Window in the transport, or under More on a phone held upright, shows it again.")
            }
            .font(Theme.Font.label)
            .foregroundStyle(Theme.Color.text)
            .background(Theme.Color.surface)
        }
        .frame(width: width)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.large))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.large).stroke(Theme.Color.border, lineWidth: 1))
    }

    /// The middle of the bar: drag it and the card follows, let go and it rests in the nearest
    /// corner. Measured in the screen's own space, so the card moving under the finger does not
    /// feed back into the distance.
    private var handle: some View {
        Image(systemName: "line.3.horizontal")
            .foregroundStyle(Theme.Color.textSecondary)
            .frame(maxWidth: .infinity, minHeight: Theme.Size.touch)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 8, coordinateSpace: .global)
                    .onChanged { value in dragged(value.translation) }
                    .onEnded { value in dropped(value.translation) }
            )
            .accessibilityElement()
            .accessibilityLabel("Move Field Window")
            .accessibilityValue(place)
            .accessibilityHint("Moves the window to the next corner. Or drag it to a corner.")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { moveOn() }
    }

    /// A card, not a panel: wide enough to read the picture, narrow enough to leave the view under
    /// it usable. A regular width (an iPad, a phone on its side) gets a larger one.
    private var width: CGFloat { Self.width(regular: horizontalSizeClass == .regular) }

    fileprivate static func width(regular: Bool) -> CGFloat { regular ? 240 : 160 }
}

/// Room under the content of a scrolling view for the card in a lower corner, so the last controls
/// can be scrolled clear of it. Nothing is added while the window is put away or rests at the top.
private struct FieldWindowClearance: ViewModifier {
    @AppStorage(FieldWindow.shownKey) private var shown = true
    @AppStorage(FieldWindow.cornerKey) private var cornerName = CardCorner.bottomTrailing.rawValue
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var room: CGFloat {
        guard shown, !(CardCorner(rawValue: cornerName) ?? .bottomTrailing).isTop else { return 0 }
        let picture = FieldWindow.width(regular: horizontalSizeClass == .regular) * 10 / 16
        return picture + Theme.Size.touch + Theme.Space.m
    }

    func body(content: Content) -> some View {
        content.padding(.bottom, room)
    }
}

extension View {
    /// For the content inside a scroll view: its last controls come clear of the Field window.
    func clearsFieldWindow() -> some View { modifier(FieldWindowClearance()) }
}

/// The Field window in its corner. It owns where the card rests and the drag that moves it, so
/// the view above it is not drawn again while a finger moves (Law 6). The card follows the finger
/// and, let go, rests in the corner the drag reached — placed there at once, nothing glides.
struct FieldWindowDock: View {
    let expand: () -> Void
    let close: () -> Void
    /// A corner another card holds now (the video window, bottom leading): this one steps aside.
    var taken: CardCorner?
    @AppStorage(FieldWindow.cornerKey) private var cornerName = CardCorner.bottomTrailing.rawValue
    @State private var drag = CGSize.zero
    @Environment(\.layoutDirection) private var layoutDirection

    private var corner: CardCorner {
        (CardCorner(rawValue: cornerName) ?? .bottomTrailing).avoiding(taken)
    }

    var body: some View {
        FieldWindow(expand: expand, close: close, place: Self.words(for: corner, in: layoutDirection),
                    dragged: { translation in drag = translation },
                    dropped: { translation in rest(after: translation) },
                    moveOn: { cornerName = corner.next.avoiding(taken).rawValue })
            .offset(drag)
            .padding(Theme.Space.m)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: Self.alignment(of: corner))
    }

    /// The drag is over: the card rests where it was taken, or stays for a slip of the thumb.
    private func rest(after translation: CGSize) {
        // Leading and trailing are the reading direction's sides; the screen's x runs to the right.
        let towardTrailing = layoutDirection == .rightToLeft ? -translation.width : translation.width
        let reached = corner.moved(towardTrailing: Double(towardTrailing), down: Double(translation.height))
        cornerName = reached.avoiding(taken).rawValue
        drag = .zero
    }

    static func alignment(of corner: CardCorner) -> Alignment {
        switch corner {
        case .topLeading: .topLeading
        case .topTrailing: .topTrailing
        case .bottomLeading: .bottomLeading
        case .bottomTrailing: .bottomTrailing
        }
    }

    /// The corner as VoiceOver says it: by the screen's sides, whatever the reading direction.
    static func words(for corner: CardCorner, in direction: LayoutDirection) -> String {
        let onTheLeft = corner.isLeading == (direction == .leftToRight)
        let edge = corner.isTop ? "Top" : "Bottom"
        return edge + (onTheLeft ? " left" : " right")
    }
}

/// The Field as the chosen view, with its door to fullscreen in the corner.
struct FieldSurface: View {
    let expand: () -> Void

    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @AppStorage(FieldGridSetting.shownKey) private var gridShown = false
    @AppStorage(FieldMeter.storageKey) private var meterName = FieldMeter.off.rawValue
    @State private var showHaptics = false

    var body: some View {
        if showHaptics {
            FieldHapticExperience(close: { showHaptics = false })
        } else {
            field
        }
    }

    private var field: some View {
        ZStack(alignment: .topTrailing) {
            FieldView()
            VStack(alignment: .trailing, spacing: Theme.Space.xs) {
                HStack(spacing: Theme.Space.xs) {
                    FieldPatternMenu()
                    Button(action: expand) { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                        .buttonStyle(ToolButtonStyle())
                        .accessibilityLabel("Full Screen")
                }
                HStack(spacing: Theme.Space.xs) {
                    Button("Play Grid") {
                        meterName = FieldMeter.off.rawValue
                        gridShown = true
                        expand()
                    }
                    .buttonStyle(ToolButtonStyle())
                    .disabled(FieldGridView.keysTrack(in: store.project, engine: engine) == nil)
                    .accessibilityHint("Opens the playable picture using the live instrument track.")
                    .accessibilityIdentifier("field.playGrid")
                    Button { showHaptics = true } label: { Label("Haptics", systemImage: "waveform.path") }
                        .buttonStyle(ToolButtonStyle())
                        .accessibilityLabel("Beat Haptics")
                }
            }
            .dynamicTypeSize(...Theme.Accessibility.denseStripLimit)
            .padding(Theme.Space.m)
            FieldBlendMix()
        }
    }
}

/// The Field filling the screen, under the sensor housing and the home indicator; one button leads
/// back. Layered over the studio by `StudioView`, never presented: no modal chain grows for it.
/// The note grid plays the picture while it is switched on (`FieldGridView`, the same grid the
/// Instrument page's Field card carries, here with its cells inside the safe area); its switch,
/// Hold and its octave sit in the bar, the two settings in a second row while the grid shows, so
/// the bar still fits a phone held upright. Leaving the full screen ends every note the grid holds.
struct FieldFullscreen: View {
    let close: () -> Void
    @State private var showFractalLab = false

    var body: some View {
        if showFractalLab {
            FieldFractalLab(close: { showFractalLab = false })
        } else {
            liveField
        }
    }

    private var liveField: some View {
        ZStack(alignment: .topTrailing) {
            Theme.Color.background.ignoresSafeArea()
            FieldView().ignoresSafeArea()
            FieldGridView(place: .fullScreen)
            VStack(alignment: .trailing, spacing: Theme.Space.s) {
                HStack(spacing: Theme.Space.s) {
                    FieldGridSwitch()
                    FieldPatternMenu()
                    Button(action: close) { Image(systemName: "arrow.down.right.and.arrow.up.left") }
                        .buttonStyle(ToolButtonStyle())
                        .accessibilityLabel("Leave Full Screen")
                }
                FieldGridControls()
                Button { showFractalLab = true } label: {
                    Label("Fractal Lab", systemImage: "cube")
                        .frame(minHeight: 44)
                }.buttonStyle(ToolButtonStyle())
                .accessibilityHint("Open experimental static 3D preview")
            }
            .padding(Theme.Space.m)
            FieldBlendMix()
        }
    }
}

/// Playable look deck: one tap advances, a named menu selects a starting look or opens the
/// existing precise controls. A/B restores the exact former device choice, including the meter.
/// No new sheet, no change to the canonical song, no changes to audio transport.
struct FieldPatternMenu: View {
    @AppStorage(FieldPattern.storageKey) private var patternName = FieldPattern.rings.rawValue
    @AppStorage(FieldPattern.blendStorageKey) private var partnerName = ""
    @AppStorage(FieldPattern.blendMixStorageKey) private var mixPercent = FieldPattern.standardMixPercent
    @AppStorage(FieldMeter.storageKey) private var meterName = FieldMeter.off.rawValue
    @AppStorage(FieldFold.storageKey) private var foldSegments = 1
    @State private var previous: Selection?
    private var voxelSettings = FieldMaterialSettings()

    private struct Selection {
        let choice: FieldLookChoice
        let meter: FieldMeter
    }

    private var choice: FieldLookChoice {
        FieldLookChoice(storedPattern: patternName, storedPartner: partnerName,
                        mixPercent: mixPercent, storedFold: foldSegments, material: voxelSettings.material)
    }

    private var meter: FieldMeter { FieldMeter(stored: meterName) }
    private var preset: FieldLookPreset? { FieldLookPreset.matching(choice) }
    private var display = DisplayFlickerPreference()

    var body: some View {
        #if canImport(MetalKit) && canImport(UIKit)
        if MetalField.isAvailable {
            HStack(spacing: Theme.Space.xs) {
                Menu {
                    Section("Quick Looks") {
                        ForEach(FieldLookPreset.allCases, id: \.self) { look in
                            Button {
                                select(look)
                            } label: {
                                Label(look.title, systemImage: meter == .off && preset == look ? "checkmark" : "paintpalette")
                            }
                            .accessibilityHint(look.detail)
                        }
                    }
                    if choice.primary == .voxel || choice.partner == .voxel {
                        FieldMaterialMenu()
                    }
                    Section("Compare") {
                        Button("Previous Look", systemImage: "chevron.left") {
                            select(FieldLookPreset.adjacent(to: choice, forward: false))
                        }
                        Button("A/B Compare", systemImage: "arrow.left.arrow.right") { compare() }
                            .disabled(previous == nil)
                            .accessibilityHint("Swaps with the look before your last quick selection.")
                    }
                    Menu("Fine Tune", systemImage: "slider.horizontal.3") {
                        Picker("Pattern", selection: $patternName) {
                            ForEach(FieldPattern.allCases, id: \.rawValue) { pattern in
                                Text(pattern.title).tag(pattern.rawValue)
                            }
                        }
                        if choice.primary == .colourClouds {
                            Text("Colour Clouds uses fixed octave positions. Other-look blends and video overlays need separate safety acceptance.")
                        } else {
                            Picker("Blend With", selection: $partnerName) {
                                Text("None").tag("")
                                ForEach(FieldPattern.allCases.filter { $0 != .colourClouds }, id: \.rawValue) { pattern in
                                    Text(pattern.title).tag(pattern.rawValue)
                                }
                            }
                            Picker("Kaleidoscope", selection: Binding(get: { FieldFold.segments(stored: foldSegments) },
                                                                     set: { foldSegments = $0 })) {
                                ForEach(FieldFold.choices, id: \.self) { segments in
                                    Text(FieldFold.title(segments)).tag(segments)
                                }
                            }
                        }
                    }
                    Picker("Show", selection: $meterName) {
                        ForEach(FieldMeter.allCases, id: \.rawValue) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }
                    displayOptions
                } label: {
                    VStack(spacing: 2) {
                        Text("Looks")
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.Color.textSecondary)
                        Text(title)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: 100)
                }
                .menuStyle(.button)
                .buttonStyle(ToolButtonStyle())
                .accessibilityLabel("Visual Looks")
                .accessibilityValue(title)
                .accessibilityHint("Choose a quick look, compare, fine tune, reduce flicker, show a meter, or set up an external display.")
                .accessibilityIdentifier("field.lookDeck")
                Button {
                    select(FieldLookPreset.adjacent(to: choice))
                } label: {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(ToolButtonStyle())
                .accessibilityLabel("Next Visual Look")
                .disabled(display.holdsPicture())
                .accessibilityIdentifier("field.nextLook")
            }
        } else {
            // The ring fallback and the external display remain reachable without a GPU.
            Menu {
                Picker("Show", selection: $meterName) {
                    ForEach(FieldMeter.allCases, id: \.rawValue) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                Text("Advanced looks need Metal graphics.")
                displayOptions
            } label: {
                Label("Looks", systemImage: "paintpalette")
            }
            .menuStyle(.button)
            .buttonStyle(ToolButtonStyle())
            .accessibilityLabel("Visual Looks")
            .accessibilityValue(display.holdsPicture() ? "Previews off" : (meter == .off ? "Rings fallback" : meter.title))
        }
        #endif
    }

    private func select(_ preset: FieldLookPreset) {
        previous = Selection(choice: choice, meter: meter)
        apply(Selection(choice: preset.choice, meter: .off), restoreMaterial: false)
    }

    private func compare() {
        guard let saved = previous else { return }
        previous = Selection(choice: choice, meter: meter)
        apply(saved)
    }

    private func apply(_ selection: Selection, restoreMaterial: Bool = true) {
        if restoreMaterial { voxelSettings.material = selection.choice.material }
        patternName = selection.choice.primary.rawValue
        partnerName = selection.choice.partner?.rawValue ?? ""
        mixPercent = Int((selection.choice.mix * 100).rounded())
        foldSegments = selection.choice.fold
        meterName = selection.meter.rawValue
    }

    /// The Field on a projector or second screen (REC-1): on while one is connected unless
    /// switched off here; the corner pin is set on the phone while the picture is out there.
    @ViewBuilder private var displayOptions: some View {
        let stage = ExternalFieldStage.shared
        Section("External Display") {
            Toggle(isOn: Binding(get: { stage.isEnabled }, set: { stage.isEnabled = $0 })) {
                Label("Field on External Display", systemImage: "rectangle.on.rectangle")
            }
            Text(stage.isConnected ? "A display is connected." : "No external display connected.")
            if !stage.cornerPin.isIdentity {
                Button("Reset Corner Pin", systemImage: "arrow.counterclockwise") { stage.cornerPin = .none }
            }
        }
        StudioDisplayMenu()
    }

    private var title: String {
        if display.holdsPicture() { return "Previews off" }
        return meter == .off ? (preset?.title ?? "Custom Look") : meter.title
    }
}

struct FieldFlickerControl: View {
    private var display = DisplayFlickerPreference()

    var body: some View {
        Section("Field and video previews") {
            if display.system {
                Label("Previews off · System", systemImage: "checkmark")
                    .accessibilityLabel("Dim Flashing Lights keeps previews off, including the external Field.")
            } else {
                Toggle("Previews Off", isOn: display.$still)
                    .accessibilityHint("Stops local video and Field pictures, including the external Field. Audio, lamps and exports continue.")
                    .accessibilityIdentifier("field.still")
                Toggle("Low Flicker", isOn: display.$requested)
                    .disabled(display.still)
                    .accessibilityHint("Reduces motion and dims highlights in the Field and video preview. Off keeps automatic smoothing.")
                    .accessibilityIdentifier("field.lowFlicker")
            }
        }
    }
}

/// How much of the blended look shows, in Echoel's value field, at the picture's lower left —
/// present only while a second look is chosen. A device setting, so no command and no song change;
/// the renderer eases the share through the flash guard (`FieldLookMotion`), so a fast drag can
/// never strobe the picture.
struct FieldBlendMix: View {
    @AppStorage(FieldPattern.storageKey) private var patternName = FieldPattern.rings.rawValue
    @AppStorage(FieldPattern.blendStorageKey) private var partnerName = ""
    @AppStorage(FieldPattern.blendMixStorageKey) private var mixPercent = FieldPattern.standardMixPercent
    @AppStorage(FieldMeter.storageKey) private var meterName = FieldMeter.off.rawValue

    var body: some View {
        #if canImport(MetalKit) && canImport(UIKit)
        if MetalField.isAvailable, FieldMeter(stored: meterName) == .off,
           FieldPattern(stored: patternName) != .colourClouds,
           let partner = FieldPattern.blend(stored: partnerName), partner != .colourClouds,
           partner != FieldPattern(stored: patternName) {
            VStack {
                Spacer(minLength: 0)
                HStack {
                    SettingField(title: "Blend · \(partner.title)", value: Swift.min(Swift.max(mixPercent, 0), 100),
                                 range: 0...100, unit: "%", standard: FieldPattern.standardMixPercent,
                                 spokenUnit: "percent") { mixPercent = $0 }
                        .frame(width: 140)
                    Spacer(minLength: 0)
                }
            }
            .padding(Theme.Space.m)
        }
        #endif
    }
}
