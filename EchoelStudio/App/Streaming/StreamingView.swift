import EchoelCore
import SwiftUI

/// The streaming page (wave W14), one case of the one sheet: the destinations kept on this
/// device, Go Live and Stop, and — while live — each destination's state, upload and the time on
/// air in a leaf of its own (Law 6). Everything is off until Go Live.
struct StreamingView: View {
    @Environment(StreamingController.self) private var streaming
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    @State private var editing: StreamTarget?
    @State private var choosingDestination = false
    @State private var selection: StreamPlatform?

    var body: some View {
        NavigationStack {
            List {
                liveSection
                if !streaming.isOn { SessionCareSection() }
                destinationsSection
                if streaming.plan.targets.isEmpty {
                    Text("Add a destination, enter its stream key and turn it on to enable Go Live.")
                        .font(.subheadline)
                }
                EchoelSection("Browser monitor") {
                    NavigationLink {
                        StudioBrowserView()
                    } label: {
                        Label("Browser & Streams", systemImage: "globe")
                            .frame(minHeight: Theme.Size.touch)
                    }
                    .accessibilityHint("Check up to three public HLS lists. Broadcasting stays unchanged.")
                    .accessibilityIdentifier("studio.live.browser")
                    StreamMonitorShare()
                }
                uploadSection
                aboutSection
            }
            .echoelList()
            .navigationTitle("Go Live")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) } }
            .navigationDestination(item: $editing) { target in
                StreamTargetEditor(target: target)
            }
        }
        .sheet(isPresented: $choosingDestination, onDismiss: addSelectedDestination) {
            NavigationStack {
                StreamDestinationPicker { platform in
                    selection = platform
                    choosingDestination = false
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func addSelectedDestination() {
        defer { selection = nil }
        guard let selection, !streaming.isOn else { return }
        editing = streaming.add(selection)
    }

    // MARK: - Regions

    @ViewBuilder private var liveSection: some View {
        EchoelSection(footer: "Picture: the Field. Sound: the master mix. Sample previews are unavailable while streaming.") {
            if streaming.isOn {
                StreamLiveReadout()
                Button(role: .destructive) {
                    let attempt = streaming.lifecycle.attempt
                    Task { await streaming.stop(attempt: attempt) }
                } label: {
                    Label("Stop Stream", systemImage: "stop.fill")
                }
                .buttonStyle(EchoelRowButtonStyle())
                .disabled(!streaming.lifecycle.canStop)
            } else {
                Button {
                    Task { await streaming.goLive(store: store, engine: engine) }
                } label: {
                    Label("Go Live", systemImage: "dot.radiowaves.left.and.right")
                }
                .buttonStyle(EchoelRowButtonStyle())
                .disabled(streaming.plan.refusal != nil)
            }
            if !streaming.plan.targets.isEmpty && streaming.plan.refusal == .noTarget {
                NoteText("Turn on a destination below to enable Go Live.")
            }
            if let notice = streaming.notice {
                NoteText(notice, tone: .problem)
            }
        }
    }

    private var destinationsSection: some View {
        EchoelSection("Destinations") {
            ForEach(streaming.plan.targets) { target in
                destinationRow(target)
            }
            .onDelete { offsets in
                for index in offsets {
                    let targets = streaming.plan.targets
                    guard targets.indices.contains(index) else { continue }
                    streaming.remove(targets[index].id)
                }
            }
            Button { choosingDestination = true } label: {
                Label("Add Destination", systemImage: "plus")
                    .font(Theme.Font.body)
                    .foregroundStyle(Theme.Color.text)
                    .frame(minHeight: Theme.Size.touch)
            }
            .disabled(streaming.isOn)
        }
    }

    private func destinationRow(_ target: StreamTarget) -> some View {
        HStack(spacing: Theme.Space.m) {
            Toggle(isOn: Binding(get: { target.isEnabled }, set: { on in
                var changed = target
                changed.isEnabled = on
                streaming.update(changed)
            })) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(target.name).font(Theme.Font.label)
                    Text(summary(target))
                        .font(Theme.Font.caption)
                        .foregroundStyle(streaming.addressProblem(of: target) == nil ? Theme.Color.textSecondary : Theme.Color.record)
                        .lineLimit(2)
                }
            }
            .disabled(streaming.isOn)
            Button {
                editing = target
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .frame(minWidth: Theme.Size.touch, minHeight: Theme.Size.touch)
                    .foregroundStyle(Theme.Color.text)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Edit \(target.name)")
            .disabled(streaming.isOn)
        }
    }

    private func summary(_ target: StreamTarget) -> String {
        if let problem = streaming.addressProblem(of: target) { return problem }
        return "\(target.platform.title) · \(target.format.title) · \(target.quality.videoKbps + target.quality.audioKbps) kbit/s"
    }

    private var uploadSection: some View {
        EchoelSection("Upload",
                      footer: "Each destination is its own upload from the phone. To reach many platforms, stream once to a relay (Restream, or your own MediaMTX server, open source) and let it forward the stream.") {
            SettingField(title: "Destinations at Once", value: streaming.plan.simultaneousLimit,
                         range: StreamPlan.limitRange,
                         standard: StreamPlan.limitRange.lowerBound) { streaming.setSimultaneousLimit($0) }
                .disabled(streaming.isOn)
            ValueRow("Upload Needed", value: Self.megabits(streaming.plan.uploadKbps))
            if let refusal = streaming.plan.refusal, refusal != .noTarget {
                NoteText(refusal.explanation, tone: .problem)
            }
        }
    }

    private var aboutSection: some View {
        EchoelSection {
            NoteText("Stream keys stay in this device's keychain: never in a song, a backup of the app's settings or the diagnostic log.")
            NoteText("Streaming stops when Echoelmusic leaves the screen or a call takes the audio; iOS does not encode video in the background.")
        }
    }

    /// One decimal in the reader's number format (a comma where the locale writes one).
    static func megabits(_ kbps: Int) -> String {
        NumberText.string(Double(kbps) / 1_000, decimals: 1, unit: "Mbit/s")
    }
}

/// While live: each destination's state and upload, and the time on air. Its own leaf, so the
/// once-a-second readings and the clock rebuild only these rows (Law 6).
struct StreamLiveReadout: View {
    @Environment(StreamingController.self) private var streaming

    var body: some View {
        if let started = streaming.startedAt {
            ForegroundTimeline(.periodic(from: started, by: 1)) { date in
                ValueRow("On Air", value: Self.duration(date.timeIntervalSince(started)))
            }
        } else {
            ValueRow("On Air", value: streaming.lifecycle.phase == .stopping ? "Stopping" : "Connecting")
        }
        ForEach(streaming.plan.enabledTargets) { target in
            let report = streaming.reports[target.id]
            // The words say "Network too slow"; the red only repeats it.
            ValueRow(target.name, value: Self.reading(report))
                .foregroundStyle(report?.isCongested == true ? Theme.Color.record : Theme.Color.text)
        }
    }

    private static func reading(_ report: StreamPublisher.Report?) -> String {
        guard let report else { return "Waiting" }
        switch report.state {
        case .connecting: return "Connecting"
        case .closed: return "Off"
        case .failed(let reason): return reason
        case .live:
            guard let kbps = report.sentKbps else { return "Live" }
            return (report.isCongested ? "Network too slow · " : "Live · ") + StreamingView.megabits(kbps)
        }
    }

    /// Hours, minutes, seconds on air ("1:02:03"). A clock reading, not a quantity: its digits and
    /// colons read the same in every locale, so it is not a NumberText value.
    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(Swift.max(0, seconds))
        return String(format: "%d:%02d:%02d", total / 3_600, total / 60 % 60, total % 60)
    }
}

/// One destination: its name, server, key, shape and bit rates. The key goes straight to the
/// keychain and is never shown again — only whether one is stored.
struct StreamTargetEditor: View {
    @Environment(StreamingController.self) private var streaming
    @State private var target: StreamTarget
    @State private var key = ""
    @State private var hasKey: Bool
    @State private var keyRefused = false

    private static let audioRates = [96, 128, 160, 192, 256, 320]

    init(target: StreamTarget) {
        _target = State(initialValue: target)
        _hasKey = State(initialValue: StreamKeyStore.hasKey(for: target.id))
    }

    var body: some View {
        List {
            EchoelSection(target.platform.title, footer: target.platform.whereToFind) {
                TextField("Name", text: $target.name)
                    .echoelInput()
                    .accessibilityLabel("Destination Name")
                TextField(target.platform.defaultServer ?? "rtmp://server/app", text: $target.server)
                    .echoelInput()
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .accessibilityLabel("Server Address")
                if let note = target.plaintextNote {
                    NoteText(note, tone: .warning)
                }
            }
            keySection
            shapeSection
            rateSection
            if let problem = streaming.addressProblem(of: target) {
                EchoelSection { NoteText(problem, tone: .problem) }
            }
        }
        .echoelList()
        // The video rate is typed on Echoel's number pad, docked at the page's bottom edge.
        .numberPadHost()
        .navigationTitle(target.name)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: target) { _, changed in streaming.update(changed) }
    }

    private var keySection: some View {
        EchoelSection("Stream Key",
                      footer: target.platform.needsKey ? "Kept in this device's keychain only." : "Optional: the server address may carry everything.") {
            SecureField(hasKey ? "Stored, type to replace" : "Stream key", text: $key)
                .echoelInput()
                .accessibilityLabel("Stream Key")
                .accessibilityValue(hasKey ? "Stored" : "None")
                .accessibilityHint(hasKey ? "Type a new key to replace the stored one." : "Type the key the platform gave you.")
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit(storeKey)
            Button("Keep Key", action: storeKey)
                .buttonStyle(EchoelRowButtonStyle())
                .disabled(key.isEmpty)
            if hasKey {
                Button("Remove Key", role: .destructive) {
                    StreamKeyStore.removeKey(for: target.id)
                    hasKey = false
                }
                .buttonStyle(EchoelRowButtonStyle())
            }
            if keyRefused {
                NoteText("The keychain did not keep the key. Tap Keep Key to try again.", tone: .problem)
            }
        }
    }

    /// The stream's shapes by name, for their row of cells.
    private var formatOptions: [SegmentOption<StreamFormat>] {
        StreamFormat.allCases.map { (format: StreamFormat) -> SegmentOption<StreamFormat> in
            SegmentOption(format, format.title)
        }
    }

    private var shapeSection: some View {
        EchoelSection("Picture",
                      footer: "\(target.format.pixelWidth) × \(target.format.pixelHeight), 30 frames a second. Recommended for \(target.platform.title): \(target.platform.recommendedFormats.map(\.title).joined(separator: ", ")).") {
            EchoelSegments("Shape", selection: $target.format, options: formatOptions)
        }
    }

    private var rateSection: some View {
        EchoelSection("Bit Rate",
                      footer: "Recommended video for \(target.platform.title): \(target.platform.recommendedVideoKbps) kbit/s. If the network cannot carry it, the stream steps down by itself.") {
            SettingField(title: "Video", value: target.quality.videoKbps, range: StreamQuality.videoRange,
                         unit: "kbit/s", step: 100, standard: target.platform.recommendedVideoKbps,
                         spokenUnit: "kilobits a second") { target.quality.videoKbps = $0 }
            Picker("Audio", selection: $target.quality.audioKbps) {
                ForEach(Self.audioRates, id: \.self) { Text("\($0) kbit/s").tag($0) }
            }
            .pickerStyle(.menu)
        }
    }

    private func storeKey() {
        guard !key.isEmpty else { return }
        keyRefused = !StreamKeyStore.setKey(key, for: target.id)
        hasKey = StreamKeyStore.hasKey(for: target.id)
        key = ""
    }
}

/// A small mark over the studio while a stream is on air, so the musician sees it with the page
/// closed; a tap opens the page. The clock ticks in this leaf only.
struct StreamLiveBadge: View {
    @Environment(StreamingController.self) private var streaming
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: Theme.Space.xs) {
                // A status dot, not a control: 8 pt, like the Connections status line (no size
                // token yet; the badge's touch target is the whole button).
                Circle().fill(Theme.Color.record).frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                if let started = streaming.startedAt {
                    ForegroundTimeline(.periodic(from: started, by: 1)) { date in
                        Text("Live " + StreamLiveReadout.duration(date.timeIntervalSince(started)))
                    }
                } else {
                    Text(streaming.lifecycle.phase == .stopping ? "Stopping" : "Connecting")
                }
            }
            .font(Theme.Font.caption.monospacedDigit())
            .foregroundStyle(Theme.Color.text)
            .padding(.horizontal, Theme.Space.s)
            .padding(.vertical, Theme.Space.xs)
            .frame(minHeight: Theme.Size.touch)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.medium).fill(Theme.Color.surfaceRaised))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.medium).stroke(Theme.Color.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Live Stream On Air")
        .accessibilityHint("Opens the Go Live page.")
    }
}
