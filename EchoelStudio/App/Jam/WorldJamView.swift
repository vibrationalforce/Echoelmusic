import SwiftUI
import WebKit

/// The bundled instrument stays local until a player exchanges a connection code.
/// Keep its web view alive behind the shield to preserve the player's unsaved loop.
struct WorldJamView: View {
    @Environment(\.isSceneCaptured) private var captured
    @Environment(\.scenePhase) private var phase
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming
    @Environment(AudioEngine.self) private var engine
    private let page = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "WorldJamClient")

    var body: some View {
        // streamReserved observes the shared engine, including a stream in another window.
        let shield = captured || recording.isRecording || recording.isCommitting
            || streaming.isOn || engine.streamReserved || engine.isInputOpen
        let hidden = shield || phase != .active
        ZStack {
            if let page {
                WorldJamBrowser(page: page, shield: shield, phase: phase)
                    .opacity(hidden ? 0 : 1)
                    .accessibilityHidden(hidden)
                    .allowsHitTesting(!hidden)
            } else {
                ContentUnavailableView("World Jam unavailable", systemImage: "network.slash",
                                       description: Text("The World Jam page is missing from this build."))
            }
            if shield {
                ContentUnavailableView("World Jam hidden", systemImage: "lock",
                                       description: Text("Finish recording and stop screen sharing, input monitoring and streaming to return."))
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
    let phase: ScenePhase

    final class Coordinator {
        var previousEvent: String?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        let browser = WKWebView(frame: .zero, configuration: config)
        browser.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        return browser
    }

    func updateUIView(_ browser: WKWebView, context: Context) {
        let active = !shield && phase == .active
        browser.isUserInteractionEnabled = active
        // A system permission prompt can briefly make a scene inactive before capture starts.
        // Stop any existing capture at WebKit too, even if page JavaScript is suspended.
        if shield || phase == .background || (!active && browser.microphoneCaptureState != .none) {
            browser.setMicrophoneCaptureState(.none, completionHandler: nil)
        }
        let event = shield ? "echoelShield" : (active ? "echoelActive" : "echoelInactive")
        guard context.coordinator.previousEvent != event else { return }
        context.coordinator.previousEvent = event
        browser.evaluateJavaScript("window.dispatchEvent(new Event('\(event)'))", completionHandler: nil)
    }

    static func dismantleUIView(_ browser: WKWebView, coordinator: Coordinator) {
        browser.isUserInteractionEnabled = false
        browser.setMicrophoneCaptureState(.none, completionHandler: nil)
        browser.stopLoading()
        browser.loadHTMLString("", baseURL: nil)
    }
}
