import EchoelCore
import EchoelEngine
import SwiftUI

/// What a mixer strip stands for, and whose details are open beside or over the strips.
enum MixerChannel: Hashable {
    case track(TrackID)
    case master

    /// The last part of its controls' accessibility identifiers.
    var key: String {
        switch self {
        case .track(let id): id.description
        case .master: "master"
        }
    }
}

/// Where VoiceOver goes when a channel's details open, and where it returns when they close.
enum MixerFocus: Hashable {
    case details
    case strip(MixerChannel)
}

/// One compact channel strip per track with the master always beside them: name, level, pan, mute
/// and solo. Everything a channel needs less often is in its details (`MixerChannelDetail`): beside
/// the strips where there is room, over them on a phone. The strips stay mounted under the details,
/// so closing them returns to the same scroll position.
struct MixerView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(StudioRouter.self) private var router
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    /// A strip's and the details' width at the standard text size. Both grow with the text, up to
    /// the share of the view that keeps one track and the master on screen together.
    @ScaledMetric(relativeTo: .subheadline) private var stripWidth: CGFloat = 128
    @ScaledMetric(relativeTo: .subheadline) private var detailWidth: CGFloat = 320
    @AccessibilityFocusState private var spoken: MixerFocus?

    /// From this width on, the details stand beside the strips: an iPad, or a phone in landscape.
    private static let sideBySide: CGFloat = 700
    /// A strip in landscape holds its controls beside the fader instead of under it.
    private static let shortStripWidth: CGFloat = 214

    var body: some View {
        GeometryReader { geometry in
            let beside = geometry.size.width >= Self.sideBySide
            let open = openChannel
            let covered = open != nil && !beside
            let detail = Swift.min(detailWidth, geometry.size.width / 2)
            let width = geometry.size.width - (open != nil && beside ? detail + 1 : 0)
            HStack(spacing: 0) {
                strips(in: CGSize(width: width, height: geometry.size.height))
                    .frame(width: width)
                    .accessibilityHidden(covered)
                    .allowsHitTesting(!covered)
                if let open, beside {
                    Rectangle().fill(Theme.Color.border).frame(width: 1).accessibilityHidden(true)
                    details(open).frame(width: detail)
                }
            }
            .overlay {
                if let open, covered { details(open) }
            }
        }
        .background(Theme.Color.background)
        // No pad host of its own: the mixer is only ever a surface of the studio, whose host
        // serves it, so a level and the tempo never open two pads at once.
    }

    /// The channel whose details are open, while its track is in the song.
    private var openChannel: MixerChannel? {
        guard case .track(let id) = router.mixerDetail else { return router.mixerDetail }
        return store.project.track(id) == nil ? nil : router.mixerDetail
    }

    private func details(_ channel: MixerChannel) -> some View {
        MixerChannelDetail(channel: channel, spoken: $spoken) {
            router.mixerDetail = nil
            // The strip's button is reachable again once the details are gone.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(200))
                if router.mixerDetail == nil { spoken = .strip(channel) }
            }
        }
    }

    /// The tracks scroll sideways, the master stays. Both scroll up and down together when a strip
    /// is taller than the view.
    private func strips(in size: CGSize) -> some View {
        let short = verticalSizeClass == .compact && !typeSize.isAccessibilitySize
        let inset = short ? Theme.Space.s : Theme.Space.m
        let half = Swift.max((size.width - 2 * inset - Theme.Space.s) / 2, 0)
        let width = Swift.min(short ? Self.shortStripWidth : stripWidth, half)
        let height = Swift.max(size.height - 2 * inset, 0)
        // A video track is never heard, so it has no strip.
        let tracks = store.project.tracks.filter { $0.kind != .video }
        return ScrollView(.vertical) {
            HStack(alignment: .top, spacing: Theme.Space.s) {
                if tracks.isEmpty {
                    // Only the master yet says where the tracks come from (audit 2026-11-19, UX #15).
                    Text("Add a track on the Tracks page to mix it here.")
                        .font(Theme.Font.body)
                        .foregroundStyle(Theme.Color.textSecondary)
                        .padding(Theme.Space.s)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ScrollViewReader { reader in
                        ScrollView(.horizontal) {
                            HStack(alignment: .top, spacing: Theme.Space.xs) {
                                ForEach(tracks) { track in
                                    ChannelStrip(channel: .track(track.id), title: track.name,
                                                 color: Theme.Color.track(track.colorIndex),
                                                 volume: .volume(track.id), pan: .pan(track.id), track: track,
                                                 width: width, height: height, short: short, spoken: $spoken)
                                        .id(MixerChannel.track(track.id))
                                }
                            }
                        }
                        // Opening the details beside the strips, or turning the device, narrows
                        // them: keep the strip whose details are open on screen.
                        .onChange(of: size.width) {
                            guard let open = openChannel, open != .master else { return }
                            Task { @MainActor in reader.scrollTo(open) }
                        }
                    }
                }
                ChannelStrip(channel: .master, title: "Master", color: Theme.Color.text,
                             volume: .masterVolume, pan: .masterPan, track: nil,
                             width: width, height: height, short: short, spoken: $spoken)
            }
            .padding(inset)
            // The master cannot be scrolled sideways from under the Field window, so it comes up.
            .clearsFieldWindow()
        }
        .scrollBounceBehavior(.basedOnSize, axes: .vertical)
    }
}

/// The controls a mix is made with, the same rows in every strip, so all faders are one height and
/// stand on one line whatever a channel is or is routed to. The fader takes the height they leave.
struct ChannelStrip: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(StudioRouter.self) private var router
    @Environment(ParameterWriter.self) private var writer
    @Environment(NumberPadController.self) private var pad: NumberPadController?
    let channel: MixerChannel
    let title: String
    let color: Color
    let volume: ParameterAddress
    let pan: ParameterAddress
    /// Nil for the master, which has no mute or solo.
    let track: Track?
    let width: CGFloat
    /// The height the view offers a strip; a strip that needs more scrolls.
    let height: CGFloat
    /// The controls stand beside the fader (landscape phone) instead of under it.
    let short: Bool
    let spoken: AccessibilityFocusState<MixerFocus?>.Binding

    /// The fader's height stays between a usable minimum and a reach a thumb still covers.
    static let minimumFader: CGFloat = 160
    static let maximumFader: CGFloat = 420
    /// The level an automation pass is writing under the fader, for the readout below it.
    @State private var passedVolume: Double?

    private var isOpen: Bool { router.mixerDetail == channel }

    var body: some View {
        let layout = short ? AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Space.xs))
                           : AnyLayout(VStackLayout(spacing: Theme.Space.s))
        VStack(spacing: Theme.Space.s) {
            Rectangle().fill(color).frame(height: 3).accessibilityHidden(true)
            // The strip's heading: VoiceOver's Headings rotor goes strip by strip (W18, m7).
            Text(title)
                .font(Theme.Font.label)
                .foregroundStyle(Theme.Color.text)
                .lineLimit(short ? 1 : 2, reservesSpace: true)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Theme.Space.xs)
                .accessibilityAddTraits(.isHeader)
            layout {
                rail
                VStack(spacing: short ? Theme.Space.xs : Theme.Space.s) {
                    levelReadout
                    PanControl(address: pan).accessibilityIdentifier("studio.mixer.pan." + channel.key)
                    muteAndSolo
                    detailsButton
                }
            }
        }
        .padding(.bottom, Theme.Space.s)
        .frame(width: width)
        .background(Theme.Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.medium))
        .overlay {
            if isOpen {
                RoundedRectangle(cornerRadius: Theme.Radius.medium).strokeBorder(Theme.Color.text, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .frame(minHeight: height, alignment: .top)
    }

    private var rail: some View {
        GeometryReader { space in
            HStack(alignment: .bottom, spacing: Theme.Space.xs) {
                Fader(address: volume, passed: $passedVolume, height: space.size.height)
                    .accessibilityIdentifier("studio.mixer.fader." + channel.key)
                PeakMeter(title: title, track: track?.id, height: space.size.height)
            }
        }
        .frame(width: Fader.width + Theme.Space.xs + PeakMeter.width)
        .frame(minHeight: Self.minimumFader, maxHeight: Self.maximumFader)
    }

    /// The master keeps the row empty, so its fader is as tall as every other.
    @ViewBuilder private var muteAndSolo: some View {
        if let track {
            HStack(spacing: Theme.Space.xs) {
                Button("M") { documents.attempt(.setMute(track.id, !track.mixer.isMuted)) }
                    .buttonStyle(ToolButtonStyle(isActive: track.mixer.isMuted))
                    .accessibilityLabel("Mute \(track.name)")
                    .accessibilityValue(track.mixer.isMuted ? "On" : "Off")
                    .voiceNames(shown: "M", word: "Mute", spoken: "Mute \(track.name)")
                    .accessibilityIdentifier("studio.mixer.mute." + channel.key)
                Button("S") { documents.attempt(.setSolo(track.id, !track.mixer.isSoloed)) }
                    .buttonStyle(ToolButtonStyle(isActive: track.mixer.isSoloed))
                    .accessibilityLabel("Solo \(track.name)")
                    .accessibilityValue(track.mixer.isSoloed ? "On" : "Off")
                    .voiceNames(shown: "S", word: "Solo", spoken: "Solo \(track.name)")
                    .accessibilityIdentifier("studio.mixer.solo." + channel.key)
            }
        } else {
            Button("M") {}.buttonStyle(ToolButtonStyle()).hidden()
        }
    }

    private var detailsButton: some View {
        Button { router.mixerDetail = isOpen ? nil : channel } label: {
            Text("Details")
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: short ? nil : .infinity)
        }
        .buttonStyle(ToolButtonStyle(isActive: isOpen))
        .padding(.horizontal, Theme.Space.xs)
        .accessibilityLabel("Details of \(title)")
        .accessibilityValue(isOpen ? "Open" : "Closed")
        .accessibilityHint("Effects, routing and body mapping of this channel.")
        .voiceNames(shown: "Details", spoken: "Details of \(title)")
        .accessibilityFocused(spoken, equals: .strip(channel))
        .accessibilityIdentifier("studio.mixer.details." + channel.key)
    }

    /// The level in dB under the fader; tap it to type an exact level on the number pad.
    private var levelReadout: some View {
        let level = passedVolume ?? store.project.value(of: volume) ?? 0
        let typed = pad?.request?.owner == "\(volume)"
        return Button {
            guard let descriptor = store.project.descriptor(for: volume) else { return }
            pad?.type(volume, descriptor: descriptor, value: store.project.value(of: volume) ?? level,
                      title: "\(title) Level", owner: "\(volume)", writer: writer)
        } label: {
            Text(ParameterFormat.text(level, unit: .decibel))
                .font(Theme.Font.value)
                .foregroundStyle(typed ? Theme.Color.accent : Theme.Color.text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(minWidth: Theme.Size.touch, minHeight: Theme.Size.touch)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(pad == nil)
        .accessibilityLabel("\(title) level")
        .accessibilityValue(ParameterFormat.spoken(level, unit: .decibel))
        .accessibilityHint("Type an exact level.")
        .accessibilityIdentifier("studio.mixer.level." + channel.key)
    }
}

/// A strip's level after its fader, left and right, from −60 dB to +6 dB with 0 dB marked. Red
/// at the top once the signal passed full scale. Polled in its own leaf, never in a strip body.
struct PeakMeter: View {
    @Environment(AudioEngine.self) private var engine
    /// The strip's name, so VoiceOver says whose meter it is ("Bass Meter"), not only "Level".
    let title: String
    /// Nil for the master.
    let track: TrackID?
    let height: CGFloat

    /// Two bars and the gap between them.
    static let width: CGFloat = 2 * barWidth + Theme.Space.xxs
    private static let barWidth: CGFloat = 4
    static let floor: Float = -60
    static let ceiling: Float = 6

    var body: some View {
        ForegroundTimeline(.periodic(from: .now, by: 1.0 / 30)) { _ in
            let level = engine.meterLevel(track)
            HStack(spacing: Theme.Space.xxs) {
                bar(level.left)
                bar(level.right)
            }
            .frame(height: height)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Theme.Color.textSecondary)
                    .frame(height: 1)
                    .offset(y: -height * CGFloat(Self.position(1)))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title) Meter")
            .accessibilityValue(Self.spoken(Swift.max(level.left, level.right)))
        }
    }

    private func bar(_ peak: Float) -> some View {
        ZStack(alignment: .bottom) {
            Rectangle().fill(Theme.Color.surfaceRaised)
            Rectangle().fill(peak > 1 ? Theme.Color.record : Theme.Color.play)
                .frame(height: height * CGFloat(Self.position(peak)))
        }
        // Over full scale says so by shape too, not by red against green alone (audit 2026-11-19,
        // UX #9): a light cap at the top of the bar while the peak is over 0 dBFS.
        .overlay(alignment: .top) {
            if peak > 1 { Rectangle().fill(Theme.Color.text).frame(height: 3) }
        }
        .frame(width: Self.barWidth)
    }

    /// 0 at the floor, 1 at the ceiling, linear in decibels.
    static func position(_ peak: Float) -> Float {
        guard peak > 0, peak.isFinite else { return 0 }
        let db = 20 * Foundation.log10(peak)
        return Swift.min(Swift.max((db - floor) / (ceiling - floor), 0), 1)
    }

    static func spoken(_ peak: Float) -> String {
        guard peak > 0, peak.isFinite, 20 * Foundation.log10(peak) > floor else { return "Silent" }
        let level = NumberText.string(Double(20 * Foundation.log10(peak)), decimals: 0, unit: "decibels")
        return peak > 1 ? level + ", clipped" : level
    }
}

/// Where a track plays: the master, or a stereo pair of the interface (3/4, 5/6 …). A pair the
/// interface lacks is kept and shown, and the track plays in the master until it is back.
struct OutputMenu: View {
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine
    let track: Track

    var body: some View {
        let pairs = Array(stride(from: 2, to: engine.outputChannels - 1, by: 2))
        Menu {
            Button { set(nil) } label: { choice("Master", selected: track.output == nil) }
            ForEach(pairs, id: \.self) { channel in
                Button { set(channel) } label: { choice(Self.name(channel), selected: track.output == channel) }
            }
        } label: {
            Text(label)
                .font(Theme.Font.label)
                .foregroundStyle(isMissing ? Theme.Color.record : Theme.Color.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: Theme.Size.touch)
        }
        .disabled(pairs.isEmpty && track.output == nil)
        .accessibilityLabel("Output of \(track.name)")
        .accessibilityValue(label)
        .accessibilityHint(pairs.isEmpty ? "The interface has only outputs 1/2." : "")
    }

    private var isMissing: Bool {
        guard let output = track.output else { return false }
        return output + 1 >= engine.outputChannels
    }

    private var label: String {
        guard let output = track.output else { return "Out Master" }
        return isMissing ? "\(Self.name(output)) missing" : "Out \(Self.name(output))"
    }

    @ViewBuilder private func choice(_ title: String, selected: Bool) -> some View {
        if selected { Label(title, systemImage: "checkmark") } else { Text(title) }
    }

    private func set(_ channel: Int?) {
        documents.attempt(.setOutput(track.id, channel: channel))
    }

    /// Channel 2 is "3/4": outputs are counted from 1 on the interface.
    static func name(_ channel: Int) -> String { "\(channel + 1)/\(channel + 2)" }
}

/// Which interface input — or input pair, left and right — an audio track records from. The inputs are known while one is open
/// (a track is armed); a chosen input the interface lacks is kept and shown, and the first records;
/// a pair without its right input records its left alone, and says so.
struct InputMenu: View {
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    let track: Track

    var body: some View {
        let chosen = track.input ?? 0
        let count = Swift.max(engine.inputChannels, chosen + width)
        let starts = Self.pairs(count: count, chosen: isPair ? chosen : nil)
        Menu {
            if recording.canArmTogether(track.id), !recording.isArmed(track.id) {
                Button("Record Both Stereo Pairs") { recording.armTogether(track.id) }
            }
            ForEach(0..<count, id: \.self) { channel in
                Button { set(channel, pair: false) } label: {
                    if !isPair, channel == chosen { Label("Input \(channel + 1)", systemImage: "checkmark") } else { Text("Input \(channel + 1)") }
                }
            }
            if !starts.isEmpty {
                Section("Stereo") {
                    ForEach(starts, id: \.self) { start in
                        Button { set(start, pair: true) } label: {
                            let name = "Input \(OutputMenu.name(start))"
                            if isPair, start == chosen { Label(name, systemImage: "checkmark") } else { Text(name) }
                        }
                    }
                }
            }
            if engine.isInputOpen {
                Button("Close Audio Input") { recording.closeInput() }
                    .disabled(!recording.canCloseInput)
            }
            Section("Monitor") {
                ForEach(MonitorMode.allCases, id: \.self) { mode in
                    Button { Task { await recording.setMonitor(mode, on: track.id) } } label: {
                        if mode == track.monitor { Label(Self.title(mode), systemImage: "checkmark") } else { Text(Self.title(mode)) }
                    }
                }
            }
        } label: {
            Text(label)
                .font(Theme.Font.label)
                .foregroundStyle(isMissing ? Theme.Color.record : Theme.Color.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: Theme.Size.touch)
        }
        .accessibilityLabel("Input of \(track.name)")
        .accessibilityValue(label)
        .accessibilityHint(engine.inputChannels == 0 ? "Arm the track to see every input of the interface." : "")
    }

    /// Whether the track records an input pair rather than one input.
    private var isPair: Bool { track.inputChannels == Track.maximumInputChannels }
    private var width: Int { isPair ? Track.maximumInputChannels : 1 }

    private var isMissing: Bool {
        engine.inputChannels > 0 && (track.input ?? 0) >= engine.inputChannels
    }

    /// A pair whose right input the interface lacks: its left records alone, as a mono take.
    private var isMono: Bool {
        isPair && engine.inputChannels > 0 && !isMissing && (track.input ?? 0) + 1 >= engine.inputChannels
    }

    private var label: String {
        let first = track.input ?? 0
        let name = isPair ? "In \(OutputMenu.name(first))" : "In \(first + 1)"
        if isMissing { return "\(name) missing" }
        if isMono { return "\(name) · Mono" }
        switch track.monitor {
        case .auto: return name
        case .input: return "\(name) · Mon"
        case .off: return "\(name) · No Mon"
        }
    }

    static func title(_ mode: MonitorMode) -> String {
        switch mode {
        case .auto: "Auto (while armed, in wired headphones or an interface)"
        case .input: "Always (in wired headphones or an interface)"
        case .off: "Off (the interface monitors)"
        }
    }

    /// The pairs the menu offers: every one that starts on an odd input (1/2, 3/4, …) and fits in
    /// `count`, and a stored pair that starts elsewhere (2/3) as its own entry.
    static func pairs(count: Int, chosen: Int?) -> [Int] {
        var starts = Array(stride(from: 0, to: Swift.max(0, count - 1), by: 2))
        if let chosen, chosen >= 0, !starts.contains(chosen) {
            starts.append(chosen)
            starts.sort()
        }
        return starts
    }

    private func set(_ channel: Int, pair: Bool) {
        documents.attempt(.setInput(track.id, channel: channel == 0 ? nil : channel, stereo: pair))
    }
}
