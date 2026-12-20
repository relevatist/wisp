import AppKit
import SwiftUI
import WebKit
import WispCore

struct HTMLMessageView: NSViewRepresentable {
    let html: String
    let allowRemoteContent: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let preferences = WKWebpagePreferences()
        preferences.allowsContentJavaScript = false

        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences = preferences
        configuration.websiteDataStore = .nonPersistent()

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.loadIfNeeded(
            html: html,
            allowRemoteContent: allowRemoteContent,
            in: webView
        )
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private static let ruleListIdentifier = "wisp.block-remote-resources"
        private static let blockRemoteRuleJSON = """
        [
          {
            "trigger": {
              "url-filter": "^https?://.*"
            },
            "action": {
              "type": "block"
            }
          }
        ]
        """

        private static var cachedBlockRuleList: WKContentRuleList?

        private var lastHTML: String?
        private var lastAllowRemoteContent: Bool?
        private var loadGeneration: Int = 0

        func loadIfNeeded(html: String, allowRemoteContent: Bool, in webView: WKWebView) {
            if lastHTML == html && lastAllowRemoteContent == allowRemoteContent {
                return
            }
            lastHTML = html
            lastAllowRemoteContent = allowRemoteContent
            loadGeneration += 1
            let generation = loadGeneration

            let sanitized = HTMLSanitizer.sanitize(html, allowRemoteContent: allowRemoteContent)
            let userContentController = webView.configuration.userContentController

            if allowRemoteContent {
                userContentController.removeAllContentRuleLists()
                webView.loadHTMLString(sanitized, baseURL: nil)
                return
            }

            if let ruleList = Self.cachedBlockRuleList {
                userContentController.removeAllContentRuleLists()
                userContentController.add(ruleList)
                webView.loadHTMLString(sanitized, baseURL: nil)
                return
            }

            guard let store = WKContentRuleListStore.default() else {
                // HTMLSanitizer's strict CSP still blocks remote subresources if rule store is unavailable.
                webView.loadHTMLString(sanitized, baseURL: nil)
                return
            }

            store.compileContentRuleList(
                forIdentifier: Self.ruleListIdentifier,
                encodedContentRuleList: Self.blockRemoteRuleJSON
            ) { [weak self, weak webView] ruleList, _ in
                Task { @MainActor in
                    guard let self, let webView, self.loadGeneration == generation else { return }
                    let controller = webView.configuration.userContentController
                    controller.removeAllContentRuleLists()
                    if let ruleList {
                        Self.cachedBlockRuleList = ruleList
                        controller.add(ruleList)
                    }
                    webView.loadHTMLString(sanitized, baseURL: nil)
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            preferences: WKWebpagePreferences,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
        ) {
            preferences.allowsContentJavaScript = false

            let url = navigationAction.request.url
            switch navigationAction.navigationType {
            case .other:
                if url == nil || url?.absoluteString == "about:blank" {
                    decisionHandler(.allow, preferences)
                } else {
                    decisionHandler(.cancel, preferences)
                }

            case .linkActivated:
                if let url,
                   let scheme = url.scheme?.lowercased(),
                   scheme == "http" || scheme == "https" || scheme == "mailto" {
                    NSWorkspace.shared.open(url)
                }
                decisionHandler(.cancel, preferences)

            default:
                decisionHandler(.cancel, preferences)
            }
        }
    }
}
