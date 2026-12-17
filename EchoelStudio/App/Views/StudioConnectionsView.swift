import EchoelCore
import SwiftUI

/// A push inside About. Native actions use the existing Studio sheet slot.
/// The public destinations are fixed and receive no project or sensor parameters.
struct StudioConnectionsView: View {
    @Environment(StudioRouter.self) private var router

    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents

    var body: some View {
        List {
            EchoelSection("In Studio") {
                tool("EchoelAI", "Preview a change in Song Tools. Ask EchoelAI is available on supported devices.", .agent)
                tool("Echoelmusic Plugins", "Find instruments and effects for compatible AUv3 hosts.", .store)
                tool("Export Video", "Add a video clip to the song. Choose stereo for social video or IAMF for a compatible player.", .exportVideo)
                    .disabled(documents.isExporting || VideoPlan.program(of: store.project).isEmpty)
                tool("Learn Studio", "Search the feature guide for controls and examples.", .learn)
                NoteText("To play in Studio, close About and select Instrument in the bottom bar. Use the Song menu to export stems or MIDI for another workstation.")
            }
            SessionCareSection()
            EchoelSection("On echoelmusic.com") {
                NoteText("Links open in your browser or another app. Studio sends no song, recordings or body readings with the link. Each site has its own privacy policy.")
                external("Studio", "https://echoelmusic.com/studio/", detail: "Recording, arranging and export")
                external("Instrument", "https://echoelmusic.com/instrument/", detail: "Standalone performance concept")
                external("Plug-in Suite", "https://echoelmusic.com/plugins/", detail: "Formats and host compatibility")
                external("Body Wave", "https://echoelmusic.com/bodyvibe/", detail: "Forest soundscapes in development")
                external("Device availability", "https://echoelmusic.com/beta.html")
            }
            EchoelSection("Echoel · Artist") {
                external("Music and performances", "https://echoelmusic.com/artist.html")
                external("YouTube", "https://youtube.com/@echoelmusic")
                external("Instagram", "https://instagram.com/echoelmusic")
                external("TikTok", "https://tiktok.com/@echoelmusic")
            }
        }
        .echoelList()
        .navigationTitle("Explore Echoelmusic")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func tool(_ name: String, _ detail: String, _ sheet: StudioSheet) -> some View {
        Button {
            router.sheet = sheet
        } label: {
            row(name, detail, symbol: "chevron.forward")
        }
        .buttonStyle(EchoelRowButtonStyle())
        .accessibilityHint("Opens in Studio and closes About.")
    }

    @ViewBuilder private func external(_ name: String, _ address: String, detail: String? = nil) -> some View {
        if let url = URL(string: address) {
            Link(destination: url) {
                row(name, detail, symbol: "arrow.up.right.square")
            }
            .accessibilityHint("Opens outside Studio.")
        }
    }

    private func row(_ name: String, _ detail: String?, symbol: String) -> some View {
        HStack(spacing: Theme.Space.s) {
            VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                Text(name).font(Theme.Font.title)
                if let detail {
                    Text(detail).font(Theme.Font.label).foregroundStyle(Theme.Color.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Image(systemName: symbol).accessibilityHidden(true)
        }
        .padding(.vertical, Theme.Space.xs)
        .frame(minHeight: Theme.Size.touch)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Personal reminders for a rehearsal or performance. These flags live only in
/// this view. They never record a participant's consent or control the stream.
struct SessionCareSection: View {
    private static let reminders = [
        "Agree on a pause signal. Anyone can stop or take a break.",
        "Check the listening level together and offer a quiet space.",
        "Offer a still picture or no screen. Preview motion and lighting together.",
        "Make sensors optional. Check what movement the saved song reveals.",
        "Confirm permission for each recording and each destination before sharing.",
        "Find clean drinking water and show everyone where to refill.",
        "Agree who can help if someone feels unsafe or excluded."
    ]
    @State private var marked: Set<Int> = []

    var body: some View {
        EchoelSection("Session care") {
            DisclosureGroup {
                NoteText("A personal checklist for this screen. Each item resets when you leave. Checking a box never starts a stream or records anyone’s permission.")
                ForEach(Self.reminders.indices, id: \.self) { i in
                    Toggle(isOn: Binding(get: { marked.contains(i) }, set: { on in
                        if on { marked.insert(i) } else { marked.remove(i) }
                    })) {
                        Text(Self.reminders[i])
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(minHeight: Theme.Size.touch)
                }
                Button("Reset Checklist") { marked.removeAll() }
                    .frame(minHeight: Theme.Size.touch)
                    .disabled(marked.isEmpty)
            } label: {
                Label("Before a session", systemImage: "checklist")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: Theme.Size.touch)
                    .accessibilityValue(Text("\(marked.count) of \(Self.reminders.count) checked"))
            }
        }
    }
}
