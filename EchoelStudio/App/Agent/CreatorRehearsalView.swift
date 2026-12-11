import SwiftUI
import WebKit

struct StreamMonitorShare: View {
    var body: some View {
        if let online = URL(string: "https://echoelmusic.com/live/") {
            Link("Open online stream monitor", destination: online)
        }
        if let file = Bundle.main.url(forResource: "StreamMonitor", withExtension: "html") {
            ShareLink(item: file) { Label("Share browser monitor", systemImage: "display") }
                .accessibilityHint("Send the monitor HTML file to a computer or save it to Files.")
        }
    }
}

struct CreatorRehearsalView: View {
    var body: some View {
        Group {
            if let url = Bundle.main.url(forResource: "CreatorRehearsal", withExtension: "html") {
                LocalRehearsalPage(file: url)
            } else {
                ContentUnavailableView("Rehearsal unavailable", systemImage: "exclamationmark.triangle")
            }
        }
        .navigationTitle("Rehearse a stream")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LocalRehearsalPage: UIViewRepresentable {
    let file: URL

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.loadFileURL(file, allowingReadAccessTo: file)
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
