import EchoelCore
import SwiftUI

/// What Echoel is, what this build holds, and what happens to the musician's data. Every
/// sentence here describes this build; nothing promises a date. The page reads nothing that
/// changes while it is open.
struct AboutView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(StudioRouter.self) private var router

    private static let sourceURL = URL(string: "https://github.com/vibrationalforce/Echoelmusic")
    private static let siteURL = URL(string: "https://echoelmusic.com")

    var body: some View {
        NavigationStack {
            List {
                EchoelSection("Echoelmusic") {
                    EchoelMark()
                        .frame(width: 72, height: 72)
                    NavigationLink {
                        StudioConnectionsView()
                    } label: {
                        Label("Explore Echoelmusic", systemImage: "square.grid.2x2")
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(minHeight: Theme.Size.touch)
                    }
                    .accessibilityHint("Find Studio tools, product guides and Echoel’s artist profiles.")
                    .accessibilityIdentifier("studio.about.explore")
                    ParagraphText("A music workstation for iPhone and iPad: instruments, effects, arrangement, a session view for live sets, mixing and export.")
                    ParagraphText("Play an instrument on the screen or with a MIDI keyboard. To pan its sound by tilting your phone, turn on Phone Motion in Body Source. Open the track's Modulate menu and route Tilt Left/Right to its pan.")
                    ParagraphText("Body Source can also read your pulse from a Bluetooth heart rate strap or a fingertip on the rear camera. The Field moves with the song. In Connections, send the beat to a visual tool over OSC or control a light over Art-Net or sACN.")
                    ParagraphText("Body readings are for self-observation, not a medical diagnosis. Echoelmusic is a tool for making music. It is not a medical product.")
                }
                EchoelSection("Your Data") {
                    ParagraphText("No account, no ads, no tracking, no server of ours. Songs are files on this device, in an open, documented format.")
                    ParagraphText("Echoelmusic uses the network for the App Store (at launch, to check whether you bought Echoelmusic Plugins, and when you open the store: prices, buying, Restore Purchases), for Network MIDI when you turn it on, for each connection you turn on in Connections, to the address you type, and for a live stream, from Go Live to Stop, to the servers you enter. A Jam uses the local network between the devices in it, while you host or join one.")
                    ParagraphText("Openverse search in Film Sound is off by default. Searching sends your separate query and filters to api.openverse.org. Opening a source visits Freesound. Downloading its MP3 preview contacts cdn.freesound.org. These services receive your IP address. Film Sound sends no song, prompt, media or body data.")
                    ParagraphText("A diagnostics log stays on this device: what the audio and the app did, and how earlier runs ended as iOS reports it — numbers only, never a name you typed. It leaves only when you share it.")
                    // The share comes up once this page has closed: the one sheet slot waits for it.
                    Button("Share Diagnostics") {
                        router.share(DiagnosticLog.app.url)
                        dismiss()
                    }
                    .buttonStyle(EchoelRowButtonStyle())
                }
                EchoelSection("Open Source") {
                    ParagraphText("The source code is public under the MIT license. These links open in your browser.")
                    if let url = Self.sourceURL { Link("Source Code on GitHub", destination: url) }
                    if let url = Self.siteURL { Link("echoelmusic.com", destination: url) }
                }
                EchoelSection("Acknowledgments") {
                    ParagraphText("Echoelmusic contains the work of others. Each license, in full:")
                    ForEach(Acknowledgment.all) { acknowledgment in
                        NavigationLink {
                            AcknowledgmentView(acknowledgment: acknowledgment)
                        } label: {
                            VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                                Text(acknowledgment.name)
                                    .font(Theme.Font.body)
                                    .foregroundStyle(Theme.Color.text)
                                Text(acknowledgment.license)
                                    .font(Theme.Font.caption)
                                    .foregroundStyle(Theme.Color.textSecondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                EchoelSection("This Build") {
                    ValueRow("Version", value: Self.versionText)
                }
            }
            .echoelList()
            .navigationTitle("About Echoelmusic")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) } }
        }
        .preferredColorScheme(.dark)
    }

    /// "11.0.0 (10005)", read from the bundle; a missing key says so instead of guessing.
    private static var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info?["CFBundleVersion"] as? String ?? "unknown"
        return "\(version) (\(build))"
    }
}
