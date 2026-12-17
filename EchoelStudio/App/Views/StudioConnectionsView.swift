import SwiftUI

/// A push inside About. Native actions use the existing Studio sheet slot.
/// The public destinations are fixed and receive no project or sensor parameters.
struct StudioConnectionsView: View {
    @Environment(StudioRouter.self) private var router

    var body: some View {
        List {
            EchoelSection("In Studio") {
                tool("EchoelAI", "Preview a change in Song Tools. Ask EchoelAI is available on supported devices.", .agent)
                tool("Echoelmusic Plugins", "Find instruments and effects for compatible AUv3 hosts.", .store)
                tool("Learn Studio", "Search the feature guide for controls and examples.", .learn)
                NoteText("To play in Studio, close About and select Instrument in the bottom bar. Use the Song menu to export stems or MIDI for another workstation.")
            }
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
