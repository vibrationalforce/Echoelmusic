import EchoelCore
import SwiftUI

/// The Connections panel: one row of switches per protocol, each with the address it sends to,
/// the one switch that lets the body out, and a status line per live connection. Every switch
/// starts off at launch and says what it sends before it is turned on. The panel body reads only
/// cold settings; the moving counters are read by `ConnectionActivityLine`, a leaf (Law 6).
struct ConnectionsView: View {
    @Environment(ConnectionsController.self) private var connections
    @Environment(HeartRateStrap.self) private var strap
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                bodySection
                ForEach(ConnectionsController.Kind.allCases) { kind in
                    ConnectionSection(kind: kind)
                }
                EchoelSection("Stage monitor") {
                    NavigationLink("Apple TV…") { StageMonitorSenderView() }
                }
                EchoelSection("Light Show") {
                    NavigationLink("Fixtures and Cues…") { LightShowView() }
                        .accessibilityHint("Patch fixtures, build cues, GO and Blackout.")
                }
                EchoelSection {
                    NoteText("Every connection is off when Echoelmusic starts, and its socket exists only while it is on. All four protocols are plain UDP, unencrypted by their standards: use them on a network you trust. Each packet goes to the one address you type.")
                }
            }
            .echoelList()
            // Port, universe and first channel are typed on Echoel's number pad, docked here.
            .numberPadHost()
            .navigationTitle("Connections")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) } }
        }
        .preferredColorScheme(.dark)
    }

    private var bodySection: some View {
        let revision = connections.receiverRevision
        return EchoelSection("Body") {
            Toggle(isOn: Binding(get: { connections.consent.sharesBody },
                                 set: { connections.setSharesBody($0, for: revision) })) {
                Label("Share Body Data", systemImage: "heart.text.square")
                    .foregroundStyle(Theme.Color.text)
            }
            NoteText(bodyExplanation)
            NoteText(activeReceivers)
            NoteText("This switch also allows body signals from the strap, camera or phone motion to control MPE, stream visuals and an approved external Field where routed. Flow can follow your pulse while sending tempo. A shared mix still includes the sound of modulation when sharing is off.")
            NoteText("Set up receivers first. Switching OSC, Art-Net or sACN on or off, editing an address or port, or changing the light universe, first channel or resolution stops body sharing on all outputs. Held lighting may dim. Check the stage before sharing again.")
        }
    }

    /// Read committed endpoints from the controller shared by all windows.
    private var activeReceivers: String {
        var lines: [String] = []
        for kind in ConnectionsController.Kind.allCases where kind.carriesBody && connections.isOn(kind) {
            let target = connections.target(kind)
            let light = kind.isLight ? " · universe \(connections.universe(kind)), channel \(connections.startChannel)" : ""
            lines.append("\(kind.title) · \(target.host):\(target.port)\(light)")
        }
        return lines.isEmpty ? "No active OSC or lighting receivers." : "Active receivers · " + lines.joined(separator: " · ")
    }

    private var bodyExplanation: String {
        var lines = [
            "Off at every start. When enabled, OSC can send strap pulse, HRV and coherence over unencrypted UDP. Coherence can affect Art-Net and sACN lighting.",
        ]
        lines.append(strap.isOn ? "The heart rate strap is on." : "The strap is off. Other body sources can still affect outputs.")
        return lines.joined(separator: " ")
    }
}

/// One protocol: its switch, its receiver, what it sends and, while on, how it is doing.
private struct ConnectionSection: View {
    let kind: ConnectionsController.Kind
    @Environment(ConnectionsController.self) private var connections

    var body: some View {
        EchoelSection {
            Toggle(isOn: Binding(get: { connections.isOn(kind) }, set: { connections.setOn($0, kind) })) {
                Label(kind.title, systemImage: kind.isLight ? "lightbulb" : "antenna.radiowaves.left.and.right")
                    .foregroundStyle(Theme.Color.text)
            }
            ReceiverFields(kind: kind)
            if kind.isLight { lightFields }
            NoteText(kind.sends)
            if let refusal = connections.refusals[kind] {
                NoteText(refusal, tone: .problem)
            }
            if connections.isOn(kind) {
                ConnectionActivityLine(kind: kind)
            }
        }
    }

    @ViewBuilder
    private var lightFields: some View {
        SettingField(title: kind == .sacn ? "Universe" : "Port Address (Net·SubUni)",
                     value: connections.universe(kind),
                     range: kind == .sacn ? E131Packet.universeRange : ArtDMXPacket.universeRange,
                     standard: kind == .sacn ? 1 : 0) { connections.setUniverse($0, for: kind) }
        SettingField(title: "First Channel", value: connections.startChannel, range: connections.startChannelRange,
                     standard: 1) { connections.setStartChannel($0) }
        Picker("Resolution", selection: Binding(get: { connections.resolution }, set: { connections.setResolution($0) })) {
            Text("8-bit (4 channels)").tag(LightFixture.Resolution.eightBit)
            Text("16-bit (8 channels)").tag(LightFixture.Resolution.sixteenBit)
        }
        .pickerStyle(.menu)
    }
}

/// The receiver's address, committed when the field is submitted or left, so a live connection
/// does not reopen on every keystroke; and its port, typed on Echoel's number pad.
private struct ReceiverFields: View {
    let kind: ConnectionsController.Kind
    @Environment(ConnectionsController.self) private var connections
    @State private var host = ""
    @State private var originalHost = ""
    @FocusState private var editingHost: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text("Receiver")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
            TextField("Address", text: $host)
                .echoelInput()
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .focused($editingHost)
                .submitLabel(.done)
                .onSubmit { commitHost() }
                .accessibilityLabel("\(kind.title) Receiver Address")
        }
        .onAppear { syncHost() }
        .onChange(of: connections.target(kind).host) { _, _ in
            if !editingHost { syncHost() }
        }
        .onChange(of: editingHost) { was, now in if was, !now { commitHost() } }
        // A port change reopens a live connection, so it is typed or stepped, never dragged.
        SettingField(title: "Port", value: Int(connections.target(kind).port), range: 1...Int(UInt16.max),
                     standard: Int(kind.defaultPort), drags: false) { typed in
            connections.setPort(UInt16(clamping: typed), for: kind)
        }
    }

    private func syncHost() {
        originalHost = connections.target(kind).host
        host = originalHost
    }

    private func commitHost() {
        defer { syncHost() }
        // Do not overwrite another window's newer destination with this draft.
        guard originalHost == connections.target(kind).host else { return }
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != originalHost { connections.setHost(trimmed, for: kind) }
    }
}

/// The status of one live connection, as its own leaf: it moves about once a second and nothing
/// else in the panel moves with it.
struct ConnectionActivityLine: View {
    let kind: ConnectionsController.Kind
    @Environment(ConnectionsController.self) private var connections

    var body: some View {
        let activity = connections.activity[kind]
        HStack(spacing: Theme.Space.xs) {
            Circle()
                .fill(Self.colour(for: activity?.state))
                // A status dot beside its words (the words carry the state, the colour repeats it);
                // 8 pt like the live badge's, no size token yet.
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(Self.text(for: activity))
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
                .monospacedDigit()
                .lineLimit(2)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(kind.title) Status")
        .accessibilityValue(Self.text(for: activity))
    }

    static func text(for activity: ConnectionsController.Activity?) -> String {
        guard let activity else { return "Off" }
        let counters = activity.counters
        var parts: [String]
        switch activity.state {
        case .preparing: parts = ["Connecting"]
        case .ready: parts = ["Sending"]
        case .waiting(let reason): parts = ["Waiting: \(reason)"]
        case .failed(let reason): parts = ["Failed: \(reason)"]
        case .cancelled: parts = ["Closed"]
        }
        parts.append("\(counters.handedOver) sent")
        if counters.dropped > 0 { parts.append("\(counters.dropped) dropped") }
        if counters.failed > 0 { parts.append("\(counters.failed) refused") }
        return parts.joined(separator: " · ")
    }

    static func colour(for state: UDPSender.State?) -> Color {
        switch state {
        case .ready: Theme.Color.play
        case .failed: Theme.Color.record
        case .waiting, .preparing, .cancelled, nil: Theme.Color.textTertiary
        }
    }
}
