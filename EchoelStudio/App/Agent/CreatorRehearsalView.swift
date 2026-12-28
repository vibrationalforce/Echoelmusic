import EchoelCore
import Foundation
import SwiftUI
import WebKit
#if ECHOEL_MEDIA_ACCEPTANCE && targetEnvironment(simulator)
import UIKit
#endif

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

/// Each bundled tool gets a fresh configuration. Never share script handlers,
/// navigation delegates or page stores between the monitor and the film editor.
@MainActor private func localToolConfiguration() -> WKWebViewConfiguration {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    return configuration
}

private struct LocalToolPage: UIViewRepresentable {
    let file: URL

    @Environment(\.openURL) private var openURL

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: localToolConfiguration())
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

/// The film editor accepts exactly one bundled page. It cannot inherit the
/// monitor's link handling or forward a media URL to another application.
struct DirectorVisualPage: UIViewRepresentable {
    let brief, srt: String
    let active, hold: Bool
    @Binding var output: DirectorVisualFile?
    @Binding var problem: String
    @AppStorage(FieldPattern.storageKey) var patternName = FieldPattern.rings.rawValue
    @AppStorage(FieldPattern.blendStorageKey) var partnerName = ""
    @AppStorage(FieldPattern.blendMixStorageKey) var mixPercent = FieldPattern.standardMixPercent
    @AppStorage(FieldFold.storageKey) var foldSegments = 1
    @AppStorage(FieldMeter.storageKey) var meterName = FieldMeter.off.rawValue

    // Offer a matching world once at startup. No live readings, media or paths cross here.
    private var suggestedWorld: String {
        FieldLookPreset.directorWorld(storedPattern: patternName, storedPartner: partnerName,
                                      mixPercent: mixPercent, storedFold: foldSegments,
                                      storedMeter: meterName) ?? ""
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = localToolConfiguration()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.userContentController.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "filmFile")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.allowsLinkPreview = false
        view.allowsBackForwardNavigationGestures = false
        if let page = context.coordinator.page {
            view.loadFileURL(page, allowingReadAccessTo: page)
        } else {
            Task { @MainActor in problem = "The local Visuals page is missing." }
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.update(self, in: view)
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "filmFile", contentWorld: .page)
        view.navigationDelegate = nil
        view.stopLoading()
        coordinator.close()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
        let page = Bundle.main.url(forResource: "DirectorVisuals", withExtension: "html")?.standardizedFileURL
        private let receiver = DirectorFileReceiver()
        private var owner: DirectorVisualPage
        private var loading = true
        private var ready = false
        private var closed = false
        private var receiving = false

        init(_ owner: DirectorVisualPage) { self.owner = owner }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard loading, !closed, let page, action.targetFrame?.isMainFrame == true,
                  action.request.url?.standardizedFileURL == page else { return .cancel }
            loading = false
            return .allow
        }

        // This is the app's own Subtitles.srt output, ordered and zero-padded.
        // Do not truncate a phrase or pass captions belonging to the next shot.
        private func excerpt(_ srt: String) -> String {
            let limit = Subtitles.timestamp(12_800, separator: ",")
            var result = ""
            for block in srt.components(separatedBy: "\n\n") where !block.isEmpty {
                let lines = block.split(separator: "\n")
                guard lines.count >= 3, let end = lines[1].split(separator: " ").last,
                      String(end) <= limit else { break }
                result += block + "\n\n"
                if result.utf8.count > 65_536 {
                    owner.problem = "Too many captions for this draft. Use a shorter excerpt."
                    return ""
                }
            }
            return result
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !closed, let page, webView.url?.standardizedFileURL == page else { return }
            let args: [String: Any] = ["brief": String(owner.brief.prefix(1_200)), "srt": excerpt(owner.srt),
                                       "hold": owner.hold, "world": owner.suggestedWorld]
            // Only literal program text. All user data crosses as WebKit arguments.
            ready = true
            webView.callAsyncJavaScript("await window.echoelStart(brief,srt,hold,world); return true", arguments: args, in: nil, in: .page) {
                [weak self, weak webView] result in
                if case .failure = result {
                    webView?.isHidden = true
                    self?.failed()
                }
            }
        }

        func update(_ next: DirectorVisualPage, in webView: WKWebView) {
            let previous = owner
            owner = next
            if previous.active && !next.active { Task { await receiver.abort() } }
            guard ready, !closed, previous.hold != next.hold else { return }
            webView.callAsyncJavaScript("await window.echoelHold(hold); return true", arguments: ["hold": next.hold], in: nil, in: .page) {
                [weak self, weak webView] result in
                if case .failure = result {
                    webView?.isHidden = true
                    self?.failed()
                }
            }
        }

        func userContentController(_ controller: WKUserContentController,
                                   didReceive message: WKScriptMessage) async -> (Any?, String?) {
            guard ready, !closed, owner.active, !receiving, message.name == "filmFile",
                  message.frameInfo.isMainFrame, let page,
                  message.webView?.url?.standardizedFileURL == page else { return (nil, "Export unavailable.") }
            receiving = true
            defer { receiving = false }
            do {
                if let file = try await receiver.receive(message.body), !closed {
                    owner.output = file
                    owner.problem = ""
                }
                return (true, nil)
            } catch {
                await receiver.abort()
                if !closed { owner.problem = "Export interrupted or invalid. Any previous completed export is unchanged." }
                return (nil, "Invalid or interrupted export.")
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed() }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed() }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed() }

        private func failed() {
            guard !closed else { return }
            ready = false
            owner.problem = "Visuals stopped. Close the editor and reopen it to try again."
            Task { await receiver.abort() }
        }

        func close() {
            closed = true
            Task { await receiver.close() }
        }
    }
}

#if ECHOEL_MEDIA_ACCEPTANCE && targetEnvironment(simulator)
/// The media probe hosts the actual view and observes three transfers.
/// This entry point is absent from both shipping and ordinary debug builds.
extension DirectorVisualPage {
    @MainActor private final class ResultBox {
        var file: DirectorVisualFile?
        var problem = ""
    }

    @MainActor static func runFilmProbe() async throws {
        let box = ResultBox()
        let editor = DirectorVisualPage(brief: "Flight Home", srt: "", active: true, hold: true,
            output: Binding(get: { box.file }, set: { box.file = $0 }),
            problem: Binding(get: { box.problem }, set: { box.problem = $0 }))
        let host = UIHostingController(rootView: editor)
        // WindowGroup can start its task before the first window becomes key.
        var foreground: UIViewController?
        for _ in 0..<150 {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            if let scene = scenes.first(where: { $0.activationState == .foregroundActive }),
               let window = scene.windows.first(where: { $0.isKeyWindow && !$0.isHidden }),
               let candidate = window.rootViewController, candidate.view.window === window,
               !candidate.view.bounds.isEmpty {
                foreground = candidate
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let root = foreground else { throw CocoaError(.fileReadUnknown) }
        root.addChild(host)
        host.view.frame = root.view.bounds
        root.view.addSubview(host.view)
        host.didMove(toParent: root)
        defer {
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
        }
        @MainActor func surface(_ node: UIView) -> WKWebView? {
            if let web = node as? WKWebView { return web }
            for child in node.subviews {
                if let web = surface(child) { return web }
            }
            return nil
        }
        @MainActor func run(_ script: String, on web: WKWebView) async throws -> String {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                web.evaluateJavaScript(script) { result, error in
                    if let error { continuation.resume(throwing: error) }
                    else if let result = result as? String { continuation.resume(returning: result) }
                    else { continuation.resume(throwing: CocoaError(.fileReadCorruptFile)) }
                }
            }
        }
        @MainActor func receive(_ filename: String, on web: WKWebView) async throws -> DirectorVisualFile {
            for _ in 0..<150 {
                if !box.problem.isEmpty { throw CocoaError(.fileWriteUnknown) }
                if let file = box.file, file.url.lastPathComponent == filename,
                   try await run("document.getElementById('ecStatus').textContent", on: web).hasPrefix("Bereit.") {
                    return file
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw CocoaError(.fileReadUnknown)
        }
        // The panel ignores clicks in hidden documents. Wait for the same
        // visibility gate and native file handler that a user needs.
        let readiness = """
        !document.hidden && window.webkit?.messageHandlers?.filmFile
          ? (document.getElementById('ecBriefD')?.value || '') : ''
        """
        var ready: WKWebView?
        for _ in 0..<150 {
            if !box.problem.isEmpty { throw CocoaError(.fileReadUnknown) }
            if let web = surface(host.view), web.window != nil, !web.isLoading, web.url?.isFileURL == true,
               try await run(readiness, on: web) == "Flight Home" {
                ready = web
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let web = ready else { throw CocoaError(.fileReadUnknown) }
        guard try await run(FilmDirectorAcceptance.exercise, on: web) == "scroll-requested" else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let page = try await receive("Echoel-Scrollfilm.html", on: web)
        let html = try String(contentsOf: page.url, encoding: .utf8)
        guard html.contains("connect-src 'none'"), html.contains(#""look":"stack""#),
              html.contains(#""object":"buoy""#), html.contains("echoel.director.v4") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        // A pending disclosure refresh must not cancel the still being encoded.
        _ = try await run("""
        document.getElementById('ecCoverD').click();
        document.getElementById('ecAvatarD').dispatchEvent(new Event('toggle'));
        'png-requested'
        """, on: web)
        let png = try await receive("Echoel-Standbild.png", on: web)
        guard png.motion == nil, let cover = UIImage(contentsOfFile: png.url.path)?.cgImage,
              cover.width == 1080, cover.height == 1920 else { throw CocoaError(.fileReadCorruptFile) }
        _ = try await run("document.getElementById('ecMotionD').click(); 'motion-requested'", on: web)
        let motion = try await receive("Echoel-Motion.json", on: web)
        guard let plan = motion.motion, plan.stage.performer == .stack,
              plan.frameCount == 384, plan.stage.shots.count == 4 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        print("Film Director WKWebView verified three proposals, orbit, stack, cuts, scroll HTML, PNG and Motion Guide.")
    }
}
#endif
