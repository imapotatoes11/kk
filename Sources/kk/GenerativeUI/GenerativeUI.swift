import AppKit
import SwiftUI
import WebKit

/// Interactive widgets that answers can include as ```kk-ui blocks (experimental). Each runs in
/// its own offline web view: a strict content security policy blocks every network request,
/// navigation and new windows are refused, storage is ephemeral, and the only bridge to kk
/// reports the widget's height, scrollable regions, and script errors.
enum GenerativeUI {
    static let language = "kk-ui"
    static let messageHandler = "kk"
    /// A private, non-opaque origin, so script errors keep their messages (an about:blank page
    /// reports every error as "Script error."). Nothing can load from it: the scheme has no
    /// handler and the content security policy allows no requests.
    static let baseURL = URL(string: "kk-widget://widget/")!
    static let minimumHeight: CGFloat = 36
    static let maximumInlineHeight: CGFloat = 560
    /// Widgets kept running at once; older ones pause to bound memory and CPU.
    static let liveLimit = 6

    static let contentSecurityPolicy = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:; connect-src 'none'; frame-src 'none'; child-src 'none'; worker-src 'none'; object-src 'none'; manifest-src 'none'; form-action 'none'; base-uri 'none'"

    struct Theme: Equatable, Sendable {
        var isDark: Bool
        var accent: String
        var textSize: CGFloat

        init(isDark: Bool, accent: NSColor?, textSize: CGFloat) {
            self.isDark = isDark
            self.accent = MermaidTheme(isDark: isDark, accent: accent).accent
            self.textSize = textSize
        }

        var css: String {
            let text = isDark ? "#F5F5F7" : "#1D1D1F"
            let secondary = isDark ? "#AEAEB2" : "#6E6E73"
            let surface = isDark ? "#2C2C2E" : "#F2F2F5"
            let border = isDark ? "#48484A" : "#D1D1D6"
            let background = isDark ? "#1E1E1E" : "#FFFFFF"
            return """
            :root { color-scheme: \(isDark ? "dark" : "light"); --kk-text: \(text); --kk-text-secondary: \(secondary); --kk-surface: \(surface); --kk-border: \(border); --kk-background: \(background); --kk-accent: \(accent); --kk-accent-text: #FFFFFF; --kk-danger: \(isDark ? "#FF6961" : "#D70015"); --kk-success: \(isDark ? "#30D158" : "#248A3D"); --kk-warning: \(isDark ? "#FFB340" : "#B25000"); --kk-radius: 8px; --kk-font: -apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Helvetica Neue', sans-serif; --kk-mono: ui-monospace, 'SF Mono', Menlo, monospace; --kk-font-size: \(Int(textSize.rounded()))px; }
            """
        }
    }

    /// Styles that make plain HTML controls look at home in kk.
    static let baseCSS = """
    html, body { margin: 0; padding: 0; background: transparent; color: var(--kk-text); font: var(--kk-font-size)/1.45 var(--kk-font); -webkit-font-smoothing: antialiased; overflow-x: hidden; }
    #kk-root { position: relative; display: flow-root; padding: 1px 1px 2px; }
    *, *::before, *::after { box-sizing: border-box; }
    h1, h2, h3, h4 { margin: 0.4em 0; line-height: 1.25; } h1 { font-size: 1.3em; } h2 { font-size: 1.15em; } h3, h4 { font-size: 1em; }
    p { margin: 0.4em 0; }
    a { color: var(--kk-accent); }
    button { font: inherit; font-size: 0.93em; color: var(--kk-text); background: var(--kk-surface); border: 1px solid var(--kk-border); border-radius: 6px; padding: 4px 12px; cursor: default; }
    button:hover { filter: brightness(1.04); } button:active { opacity: 0.7; } button:disabled { opacity: 0.45; }
    button.primary, button[data-primary] { background: var(--kk-accent); color: var(--kk-accent-text); border-color: transparent; }
    input, select, textarea { font: inherit; font-size: 0.93em; color: var(--kk-text); }
    input[type=text], input[type=number], input[type=search], input:not([type]), select, textarea { background: var(--kk-surface); border: 1px solid var(--kk-border); border-radius: 6px; padding: 3px 7px; outline: none; }
    input:focus, select:focus, textarea:focus { border-color: var(--kk-accent); box-shadow: 0 0 0 3px color-mix(in srgb, var(--kk-accent) 25%, transparent); }
    input[type=range], input[type=checkbox], input[type=radio], progress, meter { accent-color: var(--kk-accent); }
    label { color: var(--kk-text); }
    table { border-collapse: collapse; width: 100%; font-size: 0.95em; }
    th, td { border-bottom: 1px solid var(--kk-border); padding: 4px 8px; text-align: left; }
    th { color: var(--kk-text-secondary); font-weight: 600; }
    code, pre, kbd { font-family: var(--kk-mono); font-size: 0.9em; }
    pre { background: var(--kk-surface); border-radius: var(--kk-radius); padding: 8px 10px; overflow-x: auto; }
    canvas, svg, img, video { max-width: 100%; }
    hr { border: none; border-top: 1px solid var(--kk-border); }
    """

    /// The bridge, injected before any widget script runs.
    static let bridgeScript = """
    (() => {
      const post = (message) => { try { window.webkit.messageHandlers.\(messageHandler).postMessage(message); } catch (e) {} };
      for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel', 'RTCSessionDescription', 'RTCIceCandidate']) {
        try { Object.defineProperty(window, name, { value: undefined, writable: false, configurable: false }); } catch (e) {}
      }
      try { navigator.sendBeacon = () => false; } catch (e) {}
      window.alert = () => {}; window.confirm = () => false; window.prompt = () => null; window.open = () => null;
      window.addEventListener('error', (event) => {
        // Line numbers count from the widget's own first line.
        const line = event.lineno - (window.__kkLineOffset || 0);
        const where = line > 0 ? ` (line ${line})` : '';
        post({ type: 'error', message: String(event.message || (event.error && event.error.message) || 'Script error') + where });
      });
      window.addEventListener('unhandledrejection', (event) => {
        const reason = event.reason;
        post({ type: 'error', message: 'Unhandled promise rejection: ' + String((reason && reason.message) || reason) });
      });
      let lastHeight = -1, scheduled = false;
      const measure = () => {
        scheduled = false;
        const root = document.getElementById('kk-root');
        if (!root) return;
        const height = Math.ceil(Math.max(root.getBoundingClientRect().height, root.scrollHeight) + root.offsetTop);
        if (height !== lastHeight) { lastHeight = height; post({ type: 'height', value: height }); }
      };
      // Animation frames pause while a view is hidden (as it is until its first height
      // arrives), so a timer backs them up.
      const schedule = () => {
        if (scheduled) return;
        scheduled = true;
        requestAnimationFrame(() => { if (scheduled) measure(); });
        setTimeout(() => { if (scheduled) measure(); }, 32);
      };
      document.addEventListener('DOMContentLoaded', () => {
        const root = document.getElementById('kk-root');
        if (!root) return;
        new ResizeObserver(schedule).observe(root);
        new MutationObserver(schedule).observe(root, { subtree: true, childList: true, attributes: true, characterData: true });
        schedule();
        post({ type: 'ready' });
      });
      window.addEventListener('load', schedule);
      let lastScrollable = null;
      const scrollable = (element) => {
        for (let node = element; node && node.nodeType === 1 && node !== document.documentElement; node = node.parentElement) {
          const style = getComputedStyle(node);
          if (/(auto|scroll)/.test(style.overflowY) && node.scrollHeight > node.clientHeight + 1) return true;
        }
        const page = document.scrollingElement;
        return !!page && page.scrollHeight > window.innerHeight + 1;
      };
      document.addEventListener('mousemove', (event) => {
        const value = scrollable(event.target);
        if (value !== lastScrollable) { lastScrollable = value; post({ type: 'scrollable', value }); }
      }, { passive: true, capture: true });
      document.addEventListener('mouseleave', () => { lastScrollable = null; post({ type: 'scrollable', value: false }); });
      window.__kkSetTheme = (css) => { const style = document.getElementById('kk-theme'); if (style) style.textContent = css; schedule(); };
    })();
    """

    /// The full page for a widget's HTML.
    static func document(_ html: String, theme: Theme) -> String {
        let head = """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(contentSecurityPolicy)">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style id="kk-theme">\(theme.css)</style>
        <style>\(baseCSS)</style>
        """
        let offset = head.components(separatedBy: "\n").count + 2 // the script and body lines
        return head + "\n<script>window.__kkLineOffset = \(offset);</script>\n</head><body><div id=\"kk-root\">\n" + widgetMarkup(html) + "\n</div></body></html>"
    }

    /// Drops a doctype a model may include; nested html, head, and body tags are folded in by
    /// the HTML parser.
    static func widgetMarkup(_ html: String) -> String {
        html.replacingOccurrences(of: "<!doctype[^>]*>", with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// A message from the widget page, validated.
    enum Event: Equatable {
        case height(CGFloat)
        case error(String)
        case scrollable(Bool)
        case ready

        init?(_ body: Any) {
            guard let body = body as? [String: Any], let type = body["type"] as? String else { return nil }
            switch type {
            case "height":
                guard let value = (body["value"] as? NSNumber)?.doubleValue, value.isFinite, value >= 0 else { return nil }
                self = .height(CGFloat(min(value, 100_000)))
            case "error":
                let message = (body["message"] as? String) ?? "Script error"
                self = .error(String(message.prefix(500)))
            case "scrollable":
                self = .scrollable((body["value"] as? Bool) ?? false)
            case "ready":
                self = .ready
            default:
                return nil
            }
        }
    }

    /// Converts a widget's reported content height to the inline frame height.
    static func frameHeight(for content: CGFloat) -> CGFloat {
        min(maximumInlineHeight, max(minimumHeight, ceil(content)))
    }
}

/// Keeps the most recently shown widgets running; older ones pause until clicked.
@MainActor
final class GenerativeUIRegistry: ObservableObject {
    static let shared = GenerativeUIRegistry()
    @Published private(set) var live: [UUID] = []

    func activate(_ id: UUID) {
        live.removeAll { $0 == id }
        live.append(id)
        if live.count > GenerativeUI.liveLimit { live.removeFirst(live.count - GenerativeUI.liveLimit) }
    }

    func remove(_ id: UUID) { live.removeAll { $0 == id } }
    func isLive(_ id: UUID) -> Bool { live.contains(id) }
}

/// A widget web view that keeps the conversation scrollable: vertical scrolling passes through
/// unless the pointer is over a part of the widget that scrolls itself.
final class WidgetWebView: WKWebView {
    var scrollableUnderPointer = false
    private var forwardingGesture: Bool?

    override func scrollWheel(with event: NSEvent) {
        let decide = { [self] in abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) && !scrollableUnderPointer }
        let forward: Bool
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
            forwardingGesture = decide()
            forward = forwardingGesture ?? false
        } else if !event.phase.isEmpty || !event.momentumPhase.isEmpty {
            // Keep one decision for a whole gesture, including its momentum.
            forward = forwardingGesture ?? decide()
            if event.momentumPhase.contains(.ended) || event.phase.contains(.cancelled) { forwardingGesture = nil }
        } else {
            forward = decide()
        }
        if forward { nextResponder?.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        // Escape leaves the widget and returns to the question rather than closing kk.
        if event.keyCode == 53, let panel = window as? KKPanel {
            panel.focusPrompt()
            return
        }
        super.keyDown(with: event)
    }
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

/// Hosts one widget. Reloads only when its HTML changes or a reload is requested; appearance and
/// accent changes restyle the page in place so the widget keeps its state.
struct InteractiveWidgetView: NSViewRepresentable {
    let html: String
    let theme: GenerativeUI.Theme
    let reloadToken: Int
    let onEvent: (GenerativeUI.Event) -> Void
    let onTerminate: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WidgetWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isFraudulentWebsiteWarningEnabled = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        // Defense in depth beyond the page's policy: no peer-to-peer connections.
        let preferences = configuration.preferences
        if preferences.responds(to: NSSelectorFromString("_setPeerConnectionEnabled:")) {
            preferences.setValue(false, forKey: "peerConnectionEnabled")
        }
        let controller = configuration.userContentController
        controller.addUserScript(WKUserScript(source: GenerativeUI.bridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        controller.add(WeakScriptMessageHandler(context.coordinator), name: GenerativeUI.messageHandler)
        let view = WidgetWebView(frame: .zero, configuration: configuration)
        view.setValue(false, forKey: "drawsBackground")
        view.allowsBackForwardNavigationGestures = false
        view.allowsMagnification = false
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        context.coordinator.webView = view
        context.coordinator.onEvent = onEvent
        context.coordinator.onTerminate = onTerminate
        load(view, context: context)
        return view
    }

    func updateNSView(_ view: WidgetWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onEvent = onEvent
        coordinator.onTerminate = onTerminate
        if coordinator.loadedHTML != html || coordinator.loadedToken != reloadToken {
            load(view, context: context)
        } else if coordinator.theme != theme {
            coordinator.theme = theme
            let css = (try? String(data: JSONEncoder().encode(theme.css), encoding: .utf8)) ?? "\"\""
            view.evaluateJavaScript("window.__kkSetTheme && window.__kkSetTheme(\(css))", completionHandler: nil)
        }
    }

    static func dismantleNSView(_ view: WidgetWebView, coordinator: Coordinator) {
        view.stopLoading()
        view.configuration.userContentController.removeScriptMessageHandler(forName: GenerativeUI.messageHandler)
        view.configuration.userContentController.removeAllUserScripts()
        view.navigationDelegate = nil
        view.uiDelegate = nil
    }

    private func load(_ view: WidgetWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.loadedHTML = html
        coordinator.loadedToken = reloadToken
        coordinator.theme = theme
        coordinator.loading = true
        view.scrollableUnderPointer = false
        view.loadHTMLString(GenerativeUI.document(html, theme: theme), baseURL: GenerativeUI.baseURL)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        weak var webView: WidgetWebView?
        var loadedHTML: String?
        var loadedToken = 0
        var theme: GenerativeUI.Theme?
        var loading = false
        var onEvent: ((GenerativeUI.Event) -> Void)?
        var onTerminate: (() -> Void)?

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let event = GenerativeUI.Event(message.body) else { return }
            if case .scrollable(let value) = event { webView?.scrollableUnderPointer = value; return }
            onEvent?(event)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url, navigationAction.targetFrame?.isMainFrame == true else { return .cancel }
            let page = GenerativeUI.baseURL.absoluteString
            // The initial page load, and in-page anchors (#section) after it.
            if loading && (url.absoluteString == page || url.scheme == "about") { return .allow }
            return url.absoluteString.hasPrefix(page + "#") ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loading = false }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loading = false }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            loading = false
            onTerminate?()
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {}

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool { false }

        func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? { nil }

        func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? { nil }

        func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }
    }
}

extension EnvironmentValues {
    @Entry var kkGenerativeUI = false
    @Entry var kkWidgetRepairs: MermaidRepairStore? = nil
    @Entry var kkRepairWidget: (@MainActor (String, String) -> Void)? = nil
}
