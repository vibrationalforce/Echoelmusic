import SwiftUI
import WebKit

/// The bundled assistant may open these screens. A route never buys, sends, or changes a song.
enum AssistantRoute: String, Hashable {
    case music, watch, stage, rehearsal, collab, purchase, film, filmSound
}

struct AssistantHome: UIViewRepresentable {
    let file: URL
    let route: (AssistantRoute) -> Void
    @Environment(\.openURL) private var openURL

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "echoelAction")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.loadFileURL(file, allowingReadAccessTo: file)
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) { context.coordinator.owner = self }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "echoelAction")
        uiView.navigationDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var owner: AssistantHome
        init(owner: AssistantHome) { self.owner = owner }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, message.frameInfo.request.url == owner.file,
                  let id = message.body as? String, let task = AssistantRoute(rawValue: id) else { return }
            owner.route(task)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.request.url == owner.file && action.targetFrame?.isMainFrame == true {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated, action.sourceFrame.isMainFrame,
               action.sourceFrame.request.url == owner.file,
               let url = action.request.url, url.scheme == "https" {
                owner.openURL(url)
            }
        }
    }
}
