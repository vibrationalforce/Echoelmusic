import SwiftUI
import WebKit

/// The two-player Internet instrument is the same local resource as the
/// standalone browser page. Opening it does not start discovery or capture.
struct WorldJamView: View {
    private let page = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "WorldJamClient")

    var body: some View {
        Group {
            if let page {
                WorldJamBrowser(page: page)
            } else {
                ContentUnavailableView("World Jam unavailable", systemImage: "network.slash",
                                       description: Text("The World Jam page is missing from this build."))
            }
        }
        .navigationTitle("World Jam")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct WorldJamBrowser: UIViewRepresentable {
    let page: URL

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        let browser = WKWebView(frame: .zero, configuration: config)
        browser.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        return browser
    }

    func updateUIView(_ browser: WKWebView, context: Context) {}

    static func dismantleUIView(_ browser: WKWebView, coordinator: ()) {
        browser.stopLoading()
        browser.loadHTMLString("", baseURL: nil)
    }
}
