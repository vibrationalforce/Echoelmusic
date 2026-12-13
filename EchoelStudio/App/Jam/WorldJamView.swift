import SwiftUI
import WebKit

/// The two-player Internet instrument is the same local resource as the
/// standalone browser page. Opening it does not start discovery or capture.
struct WorldJamView: View {
    @Environment(\.isSceneCaptured) private var captured
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming
    @Environment(AudioEngine.self) private var engine
    private let page = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "WorldJamClient")

    var body: some View {
        let shield = captured || recording.isRecording || streaming.isOn || engine.isInputOpen || engine.hasStreamOutput
        ZStack {
            if let page {
                WorldJamBrowser(page: page, shield: shield)
                    .opacity(shield ? 0 : 1)
                    .accessibilityHidden(shield)
                    .allowsHitTesting(!shield)
            } else {
                ContentUnavailableView("World Jam unavailable", systemImage: "network.slash",
                                       description: Text("The World Jam page is missing from this build."))
            }
            if shield {
                ContentUnavailableView("World Jam hidden", systemImage: "lock",
                                       description: Text("Stop recording, screen sharing, input monitoring and streaming to return."))
            }
        }
        .privacySensitive()
        .navigationTitle("World Jam")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct WorldJamBrowser: UIViewRepresentable {
    let page: URL
    let shield: Bool

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        let browser = WKWebView(frame: .zero, configuration: config)
        browser.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        return browser
    }

    func updateUIView(_ browser: WKWebView, context: Context) {
        // Preserve the unsaved four-bar score while closing the link and discarding the private guide.
        browser.isUserInteractionEnabled = !shield
        if shield {
            browser.evaluateJavaScript("window.dispatchEvent(new Event('echoelShield'))", completionHandler: nil)
        }
    }

    static func dismantleUIView(_ browser: WKWebView, coordinator: ()) {
        browser.stopLoading()
        browser.loadHTMLString("", baseURL: nil)
    }
}
