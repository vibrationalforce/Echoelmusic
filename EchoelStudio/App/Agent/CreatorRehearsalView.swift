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
                LocalToolPage(file: url)
            } else {
                ContentUnavailableView("Rehearsal unavailable", systemImage: "exclamationmark.triangle")
            }
        }
        .navigationTitle("Rehearse a stream")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct AssistantMonitorView: View {
    var body: some View {
        Group {
            if let file = Bundle.main.url(forResource: "StreamMonitor", withExtension: "html") {
                LocalToolPage(file: file)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            ShareLink(item: file) { Label("Share browser monitor", systemImage: "square.and.arrow.up") }
                        }
                    }
            } else {
                List { StreamMonitorShare() }
            }
        }
        .navigationTitle("Watch streams")
    }
}

private struct LocalToolPage: UIViewRepresentable {
    let file: URL

    @Environment(\.openURL) private var openURL

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.loadFileURL(file, allowingReadAccessTo: file)
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) { context.coordinator.owner = self }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var owner: LocalToolPage
        init(owner: LocalToolPage) { self.owner = owner }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.targetFrame == nil, action.navigationType == .linkActivated,
               action.sourceFrame.isMainFrame, let url = action.request.url, url.scheme == "https" {
                decisionHandler(.cancel)
                owner.openURL(url)
                return
            }
            decisionHandler(.allow)
        }
    }
}
