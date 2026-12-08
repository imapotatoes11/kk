import Foundation
import WebKit

struct RenderedWebPage: Sendable {
    let html: String
    let finalURL: URL
    let statusCode: Int?
}

/// Renders pages with a real browser engine. Used when plain HTTP fetching is blocked
/// (Cloudflare/JS challenges, 403s) or returns an empty client-rendered shell.
protocol WebPageRendering: Sendable {
    func render(url: URL, timeout: TimeInterval) async throws -> RenderedWebPage
    func searchDuckDuckGo(query: String, maxResults: Int, timeout: TimeInterval) async throws -> [WebSearchResult]
}

enum WebRenderError: LocalizedError {
    case loadFailed(String)
    case timedOut
    case blocked(String)

    var errorDescription: String? {
        switch self {
        case .loadFailed(let detail): "Browser rendering failed (\(detail))."
        case .timedOut: "Browser rendering timed out."
        case .blocked(let reason): "Blocked navigation: \(reason)"
        }
    }
}

/// Offscreen, non-persistent `WKWebView` renderer. One page renders at a time; the ephemeral
/// website data store is reused for the app session so solved challenges (cookies) carry over.
@MainActor
final class WebKitPageRenderer: WebPageRendering {
    private var dataStore: WKWebsiteDataStore?
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    nonisolated init() {}

    func render(url: URL, timeout: TimeInterval) async throws -> RenderedWebPage {
        if let reason = WebSearchService.validatePublicURL(url) {
            throw WebRenderError.blocked(reason)
        }
        await acquire()
        defer { release() }
        let load = WebKitLoad(store: store())
        defer { load.tearDown() }
        load.start(url)
        try await load.waitForReadableContent(timeout: timeout)
        let html = await load.evaluate("document.documentElement ? document.documentElement.outerHTML : ''") ?? ""
        guard !html.isEmpty else { throw WebRenderError.loadFailed("empty document") }
        return RenderedWebPage(html: html, finalURL: load.currentURL ?? url, statusCode: load.mainFrameStatus)
    }

    func searchDuckDuckGo(query: String, maxResults: Int, timeout: TimeInterval) async throws -> [WebSearchResult] {
        var components = URLComponents(string: "https://duckduckgo.com/")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "ia", value: "web"),
            URLQueryItem(name: "kl", value: "us-en")
        ]
        guard let url = components.url else { throw WebToolError.emptyQuery }
        await acquire()
        defer { release() }
        let load = WebKitLoad(store: store())
        defer { load.tearDown() }
        load.start(url)

        let script = """
        (() => {
          const out = [];
          for (const a of document.querySelectorAll('article[data-testid="result"]')) {
            const l = a.querySelector('a[data-testid="result-title-a"]');
            if (!l) continue;
            const s = a.querySelector('[data-result="snippet"]');
            out.push({u: l.href, t: l.innerText, s: s ? s.innerText : ''});
          }
          const empty = !!document.querySelector('[data-testid="no-results-message"], .no-results, .msg--no-results');
          return JSON.stringify({items: out, empty: empty, title: document.title || ''});
        })()
        """

        let deadline = Date().addingTimeInterval(timeout)
        var previousCount = -1
        var lastItems: [[String: String]] = []
        while Date() < deadline {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(250))
            if let failure = load.failure, lastItems.isEmpty { throw WebRenderError.loadFailed(failure) }
            guard let json = await load.evaluate(script),
                  let data = json.data(using: .utf8),
                  let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let items = (payload["items"] as? [[String: Any]] ?? []).map { item in
                ["u": item["u"] as? String ?? "", "t": item["t"] as? String ?? "", "s": item["s"] as? String ?? ""]
            }
            if (payload["empty"] as? Bool) == true && items.isEmpty { return [] }
            if WebHTMLParser.looksLikeChallengePage("<title>\(payload["title"] as? String ?? "")</title>") {
                continue
            }
            if !items.isEmpty && items.count == previousCount {
                lastItems = items
                break
            }
            previousCount = items.count
            lastItems = items
        }

        var results: [WebSearchResult] = []
        var seen: Set<String> = []
        for item in lastItems {
            let url = WebHTMLParser.unwrapDuckDuckGoURL(item["u"] ?? "")
            let title = WebHTMLParser.collapseWhitespace(item["t"] ?? "")
            guard WebHTMLParser.isHTTPURL(url), !title.isEmpty, !url.contains("duckduckgo.com"),
                  seen.insert(url).inserted else { continue }
            results.append(WebSearchResult(title: title, url: url, snippet: WebHTMLParser.collapseWhitespace(item["s"] ?? "")))
            if results.count >= maxResults { break }
        }
        if results.isEmpty, lastItems.isEmpty { throw WebRenderError.timedOut }
        return results
    }

    private func store() -> WKWebsiteDataStore {
        if let dataStore { return dataStore }
        let created = WKWebsiteDataStore.nonPersistent()
        dataStore = created
        return created
    }

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// A single offscreen page load with SSRF-guarded navigation and readiness polling.
@MainActor
private final class WebKitLoad: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private(set) var mainFrameStatus: Int?
    private(set) var failure: String?
    private var finished = false

    init(store: WKWebsiteDataStore) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.suppressesIncrementalRendering = false
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 900), configuration: configuration)
        super.init()
        webView.customUserAgent = WebSearchService.browserUserAgent
        webView.navigationDelegate = self
    }

    var currentURL: URL? { webView.url }

    func start(_ url: URL) {
        var request = URLRequest(url: url)
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        webView.load(request)
    }

    func tearDown() {
        webView.stopLoading()
        webView.navigationDelegate = nil
    }

    func evaluate(_ script: String) async -> String? {
        await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(script) { result, _ in
                continuation.resume(returning: result as? String)
            }
        }
    }

    /// Waits until the page is past any JS challenge and its visible text has stopped changing.
    func waitForReadableContent(timeout: TimeInterval) async throws {
        let start = Date()
        let deadline = start.addingTimeInterval(timeout)
        let probe = """
        JSON.stringify({t: document.title || '', n: document.body ? document.body.innerText.length : 0, r: document.readyState})
        """
        var previousLength = -1
        var stablePolls = 0
        while Date() < deadline {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(300))
            if let failure, !finished, Date().timeIntervalSince(start) > 1 {
                throw WebRenderError.loadFailed(failure)
            }
            guard let json = await evaluate(probe),
                  let data = json.data(using: .utf8),
                  let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let title = (state["t"] as? String ?? "").lowercased()
            let length = state["n"] as? Int ?? 0
            let ready = (state["r"] as? String) == "complete"
            let challengeTitles = ["just a moment", "attention required", "checking your browser", "verify you are human", "one more step", "please wait", "security check"]
            if challengeTitles.contains(where: title.contains) {
                stablePolls = 0
                previousLength = -1
                continue
            }
            let elapsed = Date().timeIntervalSince(start)
            if length > 0, abs(length - previousLength) <= max(20, length / 50) {
                stablePolls += 1
            } else {
                stablePolls = 0
            }
            previousLength = length
            if ready && length >= 400 && stablePolls >= 1 { return }
            if ready && stablePolls >= 3 && elapsed > 2.5 { return }
        }
        if previousLength > 0 { return }
        throw WebRenderError.timedOut
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else {
            decisionHandler(.cancel)
            return
        }
        switch scheme {
        case "http", "https":
            decisionHandler(WebSearchService.validatePublicURL(url) == nil ? .allow : .cancel)
        case "about", "data", "blob":
            decisionHandler(.allow)
        default:
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse {
            mainFrameStatus = http.statusCode
        }
        decisionHandler(navigationResponse.canShowMIMEType ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finished = true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        record(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        record(error)
    }

    private func record(_ error: Error) {
        let nsError = error as NSError
        // -999 = cancelled (redirect/challenge reloads); 102 = frame load interrupted by policy.
        if nsError.code == NSURLErrorCancelled || nsError.code == 102 { return }
        failure = nsError.localizedDescription
    }
}
