import EchoelCore
import EchoelEngine
import SwiftUI

/// The Jam page (W16; Song menu, Connect, Jam…): host a jam or join one nearby, see who is in it,
/// leave it. Echoel's list look; it reads only the jam's cold state, which changes when the jam
/// does, never with the clock (Law 6).
struct JamView: View {
    @Environment(JamSession.self) private var jam
    @Environment(\.dismiss) private var dismiss
    @Environment(AudioEngine.self) private var engine
    @State private var lastOffer: TuningRequest?

    var body: some View {
        NavigationStack {
            List {
                content
                if jam.role == .hosting || jam.followsJam {
                    tuningSection
                    EchoelSection("Local body input", footer: "Your song’s existing body mappings stay on this device.") {
                        VoiceSceneBody()
                    }
                }
                if jam.canShareCue {
                    EchoelSection("Musical direction") { JamCueControls() }
                }
                EchoelSection {
                    NoteText("Nearby devices share their names and the host's tempo, time signature, Play and Stop, and bar starts. Players can send a musical direction. Hosts can offer a tuning for each player to review. Nearby Jam messages contain no audio, songs or body readings. The encrypted Wi-Fi or Bluetooth connection works without a router or internet access.")
                }
            }
            .echoelList()
            .navigationTitle("Jam")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) } }
        }
        .preferredColorScheme(.dark)
        // The page's sections change under VoiceOver's focus when the jam does: say what happened
        // (W18, m22). Hosting, following and a lost host are said by the line under the transport,
        // which hears them with this page closed too; here only what the page alone shows.
        .onChange(of: jam.role) { old, new in
            if let said = Self.spoken(from: old, to: new, problem: jam.problem) { Theme.Accessibility.announce(said) }
        }
        .onChange(of: jam.waiting.count) { old, new in
            if new > old { Theme.Accessibility.announce(Announcement("Someone is asking to join the jam.", priority: .normal)) }
        }
        .onChange(of: jam.problem) { _, problem in
            if let problem { Theme.Accessibility.announce(Announcement(problem, priority: .urgent)) }
        }
    }

    private var tuningSection: some View {
        EchoelSection("Session tuning", footer: "A choice stays until you switch songs or restore the song tuning. Body input is optional.") {
            if let active = engine.performanceTuning {
                Text(PerformanceTuningView.summary(active))
                Button("Restore Song Tuning") { engine.usePerformanceTuning(nil) }
            }
            if jam.role == .hosting {
                if let request = engine.performanceTuning?.request, request.jam {
                    Button("Offer Tuning to \(jam.tuningRecipientCount) Players") {
                        jam.offerTuning(request)
                        lastOffer = request
                    }
                    .disabled(jam.tuningRecipientCount == 0)
                    if lastOffer == request { NoteText("Offered. Each player decides whether to use it.") }
                } else {
                    NoteText("Choose a preset under Play & Exchange Tuning and enable a Jam proposal first.")
                }
            } else if let value = jam.tuningProposal, let proposal = try? PerformanceTuning(value) {
                Text("Host offers " + PerformanceTuningView.summary(proposal))
                Button("Use Host Tuning") {
                    guard value == jam.tuningProposal, !jam.hostIsGone else { return }
                    engine.usePerformanceTuning(proposal)
                    jam.dismissTuning()
                }
                Button("Decline") { jam.dismissTuning() }
            } else {
                NoteText("A tuning offered by the host will appear here for review.")
            }
        }
    }

    /// A change of role in a sentence, or nil where the transport's line or a problem says it.
    static func spoken(from old: JamSession.Role, to new: JamSession.Role, problem: String?) -> Announcement? {
        guard problem == nil else { return nil }
        switch (old, new) {
        case (.off, .looking): return Announcement("Looking for a jam nearby.", priority: .normal)
        case (_, .joining(let host)): return Announcement("Joining \(host.name).", priority: .normal)
        case (.hosting, .off): return Announcement("Jam ended.", priority: .normal)
        case (.joined, .off): return Announcement("You left the jam.", priority: .normal)
        default: return nil
        }
    }

    @ViewBuilder private var content: some View {
        switch jam.role {
        case .off: offSections
        case .hosting: hostingSections
        case .looking: lookingSections(joining: nil)
        case .joining(let host): lookingSections(joining: host)
        case .joined(let host): joinedSections(host)
        }
    }

    // MARK: - Off

    @ViewBuilder private var offSections: some View {
        EchoelSection {
            ParagraphText("Play together on iPhones and iPads in the same room. The host sets the tempo and time signature and controls Play and Stop. Everyone else comes in on the host's next bar.")
            Button("Host a Jam") { jam.host() }
                .buttonStyle(EchoelRowButtonStyle())
                .accessibilityHint("Lets nearby players ask to join your jam.")
            Button("Join a Jam") { jam.look() }
                .buttonStyle(EchoelRowButtonStyle())
                .accessibilityHint("Looks for a jam hosted nearby.")
        }
        EchoelSection("Two players") {
            NavigationLink("World Jam") { WorldJamView() }
                .frame(minHeight: Theme.Size.touch)
                .accessibilityHint("Opens pads, a four-bar editor and optional live microphone sharing.")
                .accessibilityIdentifier("studio.worldJam")
            NoteText("Play locally or exchange codes with one partner over a network. Keep the codes private. Share your microphone only when you choose.")
        }
        problemSection
    }

    // MARK: - Hosting

    @ViewBuilder private var hostingSections: some View {
        EchoelSection("Hosting") {
            ParagraphText("Nearby players can ask to join from Song menu, Jam, Join a Jam. You choose who joins. When you press Play, everyone starts together on the next bar. Anyone who joins while you play comes in on your next bar.")
        }
        askingSection
        playersSection
        EchoelSection(footer: "Everyone else plays on at the last tempo until they leave.") {
            Button("End Jam", role: .destructive) { jam.leave() }
                .buttonStyle(EchoelRowButtonStyle())
        }
    }

    /// The phones that asked to join, each with Let In and Turn Away. Inline in the page — no
    /// modal (Law 7). A phone nobody answers is turned away after `JamLink.joinTimeout` seconds.
    @ViewBuilder private var askingSection: some View {
        if !jam.waiting.isEmpty {
            let labels = JamPeer.labels(jam.waiting.map(\.name))
            EchoelSection("Asking to Join", footer: "Only let in devices you recognize in the room.") {
                ForEach(Array(jam.waiting.enumerated()), id: \.element.id) { index, peer in
                    askingRow(peer, label: index < labels.count ? labels[index] : peer.name)
                }
            }
        }
    }

    private func askingRow(_ peer: JamPeer, label: String) -> some View {
        HStack(spacing: Theme.Space.s) {
            Text(label)
                .font(Theme.Font.body)
                .foregroundStyle(Theme.Color.text)
            Spacer(minLength: Theme.Space.s)
            Button("Turn Away") { jam.letIn(peer, false) }
                .buttonStyle(.borderless)
                .accessibilityLabel("Turn Away \(label)")
            Button("Let In") { jam.letIn(peer, true) }
                .buttonStyle(.borderless)
                .accessibilityLabel("Let In \(label)")
        }
        .frame(minHeight: Theme.Size.touch)
    }

    // MARK: - Looking and joining

    @ViewBuilder private func lookingSections(joining: JamPeer?) -> some View {
        let labels = JamPeer.labels(jam.nearby.map(\.name))
        EchoelSection("Jams Nearby") {
            if jam.nearby.isEmpty {
                NoteText("Looking for a jam nearby. Ask someone in the room to choose Host a Jam.")
            }
            ForEach(Array(jam.nearby.enumerated()), id: \.element.id) { index, host in
                Button { jam.join(host) } label: {
                    HStack(spacing: Theme.Space.s) {
                        Text(index < labels.count ? labels[index] : host.name)
                        Spacer(minLength: Theme.Space.s)
                        if host == joining {
                            Text("Joining…")
                                .font(Theme.Font.caption)
                                .foregroundStyle(Theme.Color.textSecondary)
                        }
                    }
                }
                .buttonStyle(EchoelRowButtonStyle())
                .disabled(joining != nil)
                .accessibilityHint("Joins this jam.")
            }
        }
        problemSection
        EchoelSection {
            Button("Stop Looking") { jam.leave() }
                .buttonStyle(EchoelRowButtonStyle())
        }
    }

    // MARK: - Joined

    @ViewBuilder private func joinedSections(_ host: JamPeer) -> some View {
        EchoelSection("Following \(host.name)") {
            ValueRow("Tempo", value: jam.followedTempo.map { NumberText.string($0, decimalsUpTo: 2, unit: "BPM") } ?? "–")
            ValueRow("Time Signature", value: jam.followedSignature.map { "\($0.numerator)/\($0.denominator)" } ?? "–")
            NoteText(jam.followText, tone: jam.hostIsGone ? .warning : .note)
        }
        EchoelSection("Host connection") {
            Button("Check Link Timing") { jam.inspectLinkQuality() }
                .buttonStyle(EchoelRowButtonStyle())
                .disabled(!jam.canInspectLink)
            if let quality = jam.linkQuality {
                let completed = quality.answered + quality.unanswered
                if completed == 0 {
                    NoteText("Waiting for a reply or the two-second deadline.")
                } else {
                    ValueRow("Unanswered after 2 s", value: "\(quality.unanswered) of \(completed) completed")
                }
                if let time = quality.roundTrip {
                    ValueRow("Median round trip", value: NumberText.string(time * 1_000, decimalsUpTo: 1, unit: "ms"))
                }
                if let variation = quality.variation {
                    ValueRow("Round-trip variation", value: NumberText.string(variation * 1_000, decimalsUpTo: 1, unit: "ms"))
                }
                switch quality.clockWindow {
                case .collecting:
                    NoteText("Four replies are needed to compare the clocks.")
                case .incompatible:
                    NoteText("The clock readings disagree. Check again before a shared start.", tone: .warning)
                case .bounded(let range):
                    let width = ((range.upperBound - range.lowerBound) * 1_000).rounded(.up)
                    ValueRow("Clock uncertainty", value: NumberText.string(width, decimalsUpTo: 0, unit: "ms"))
                    NoteText("This is the full range of possible clock offsets. It assumes the clocks drift apart by at most 0.1 ms per second.")
                }
            }
        }
        playersSection
        EchoelSection(footer: "Your song's own tempo and time signature come back when you leave.") {
            Button("Leave", role: .destructive) { jam.leave() }
                .buttonStyle(EchoelRowButtonStyle())
        }
    }

    // MARK: - Shared

    private var playersSection: some View {
        EchoelSection("Players") {
            ForEach(Array(jam.members.enumerated()), id: \.offset) { index, name in
                Text(index == 0 ? "\(name) (Host)" : name)
                    .font(Theme.Font.body)
                    .foregroundStyle(Theme.Color.text)
                    .frame(minHeight: Theme.Size.touch)
            }
        }
    }

    @ViewBuilder private var problemSection: some View {
        if let problem = jam.problem {
            EchoelSection {
                NoteText(problem, tone: .problem)
                if jam.problemNeedsSettings { OpenSettingsButton() }
            }
        }
    }
}

/// A player can propose a direction from the Jam page or while watching the Field.
struct JamCueControls: View {
    @Environment(JamSession.self) private var jam: JamSession?

    var body: some View {
        if let jam, jam.canShareCue {
            if let cue = jam.groupCue {
                Text("Group cue: \(title(for: cue))")
            }
            Menu("Send a cue") {
                ForEach(JamCue.allCases, id: \.self) { cue in
                    Button(title(for: cue)) { jam.share(cue) }
                }
            }
            .accessibilityHint("Shares a musical direction with Jam members on a version that supports cues.")
        }
    }

    private func title(for cue: JamCue) -> String {
        switch cue {
        case .makeSpace: "Make space"
        case .hold: "Hold this groove"
        case .build: "Build up"
        }
    }
}
