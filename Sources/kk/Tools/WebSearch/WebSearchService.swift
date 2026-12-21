import Foundation
import PDFKit

struct WebSearchOutput: Equatable, Sendable {
    let query: String
    let engine: String
    let results: [WebSearchResult]
    let fromCache: Bool
    /// Guidance for the model when results come from a degraded/fallback source.
    var notice: String? = nil
}

struct WebBrowseOutput: Equatable, Sendable {
    let url: String
    let title: String
    let description: String
    let excerpt: String
    let totalLength: Int
    let offset: Int
    let returnedLength: Int
    let links: [WebPageLink]
    let fromCache: Bool
    /// How the content was obtained when not a plain fetch (e.g. "Stack Exchange API", "headless browser").
    var via: String? = nil
    /// `nil` when no `find` was requested; otherwise whether the phrase was found.
    var findMatched: Bool? = nil
}

enum WebToolError: LocalizedError, Equatable, Sendable {
    case emptyQuery
    case invalidURL(String)
    case blockedURL(String)
    case unsupportedContentType(String)
    case httpError(Int)
    case searchUnavailable(String)
    case emptyResponse
    case botProtection(String)

    var errorDescription: String? {
        switch self {
        case .emptyQuery:
            "Search query cannot be empty."
        case .invalidURL(let raw):
            "Invalid URL: \(raw)"
        case .blockedURL(let reason):
            "Blocked URL: \(reason)"
        case .unsupportedContentType(let type):
            "Unsupported content type for reading: \(type). Only HTML, text, JSON and PDF are supported."
        case .httpError(let status):
            switch status {
            case 401, 403: "HTTP \(status): the site denied access to automated readers. Try a different source."
            case 404, 410: "HTTP \(status): page not found. Check the URL or search for an updated link."
            case 429: "HTTP 429: the site is rate limiting requests. Try a different source."
            default: "HTTP \(status) while fetching URL."
            }
        case .searchUnavailable(let detail):
            "Web search is temporarily unavailable (\(detail)). Try again shortly, or web_browse a known URL directly."
        case .emptyResponse:
            "The server returned an empty response."
        case .botProtection(let host):
            "\(host) blocked automated access with a bot check. Try a different source."
        }
    }
}

/// Validates redirects so a public URL cannot redirect to a private/loopback address.
private final class SafeRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Delegate callbacks run on URLSession's own queue, so the blocking DNS check is fine here.
        if let target = request.url,
           WebSearchService.validatePublicURL(target) == nil,
           WebSearchService.resolvedAddressViolation(target) == nil {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

/// Keyless web search and source browsing.
///
/// Search: DuckDuckGo HTML over plain HTTP (paced, with a circuit breaker on rate limiting) →
/// DuckDuckGo's JS site in an offscreen WebKit view → Wikipedia + Stack Exchange APIs.
/// Browse: site fast paths (Stack Exchange API, GitHub raw) → HTTP fetch with DOM-based readable
/// extraction (HTML/PDF/JSON/text) → offscreen WebKit render for bot walls and JS-only pages.
actor WebSearchService {
    static let browserUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Safari/605.1.15"
    static let apiUserAgent = "kk/1.0 (macOS desktop assistant)"

    static let maxDownloadBytes = 3_000_000
    static let maxPDFBytes = 15_000_000
    static let searchTimeout: TimeInterval = 10
    static let browseTimeout: TimeInterval = 15
    static let renderTimeout: TimeInterval = 15
    static let cacheTTL: TimeInterval = 600
    static let duckDuckGoCooldown: TimeInterval = 120
    static let maxSearchCacheEntries = 64
    static let maxPageCacheEntries = 24

    private struct CachedSearch {
        let output: WebSearchOutput
        let timestamp: Date
    }

    private struct CachedPage {
        let page: ExtractedWebPage
        let via: String?
        let timestamp: Date
    }

    private struct LoadedPage {
        let page: ExtractedWebPage
        let via: String?
    }

    private struct ThrottledError: Error {}

    /// Cap on text kept from one PDF (cached in memory, sliced for the model).
    static let maxExtractedPDFChars = 1_500_000

    private let session: URLSession
    private let redirectDelegate: SafeRedirectDelegate
    private let renderer: (any WebPageRendering)?
    private let searchPacing: TimeInterval
    /// Whether browse targets get a DNS check (real sessions only; tests use fake hosts).
    private let resolvesHostnames: Bool
    private var searchCache: [String: CachedSearch] = [:]
    private var pageCache: [String: CachedPage] = [:]
    private var nextSearchSlot = Date.distantPast
    private var duckDuckGoCooldownUntil = Date.distantPast

    /// - Parameters:
    ///   - session: Inject a session for tests. When provided, browser rendering is disabled
    ///     unless a `renderer` is also given, and search pacing defaults to zero.
    ///   - renderer: Headless browser used for bot-protected / JS-rendered pages.
    ///   - searchPacing: Minimum spacing between search-engine requests (avoids rate limiting).
    init(
        session: URLSession? = nil,
        renderer: (any WebPageRendering)? = nil,
        searchPacing: TimeInterval? = nil,
        resolvesHostnames: Bool? = nil
    ) {
        let delegate = SafeRedirectDelegate()
        self.redirectDelegate = delegate
        self.resolvesHostnames = resolvesHostnames ?? (session == nil)
        if let session {
            self.session = session
            self.renderer = renderer
            self.searchPacing = searchPacing ?? 0
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = Self.browseTimeout
            config.timeoutIntervalForResource = Self.browseTimeout + 10
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            config.urlCache = nil
            config.httpMaximumConnectionsPerHost = 4
            self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            self.renderer = renderer ?? WebKitPageRenderer()
            self.searchPacing = searchPacing ?? 1.5
        }
    }

    // MARK: - Search

    func search(query: String, maxResults: Int = 5) async throws -> WebSearchOutput {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw WebToolError.emptyQuery }
        let limit = min(max(maxResults, 1), 8)
        let cacheKey = "\(trimmed.lowercased())|\(limit)"

        if let cached = searchCache[cacheKey], Date().timeIntervalSince(cached.timestamp) < Self.cacheTTL {
            let output = cached.output
            return WebSearchOutput(query: output.query, engine: output.engine, results: output.results, fromCache: true, notice: output.notice)
        }

        let fetchLimit = min(limit * 2 + 2, 14)
        var errors: [String] = []

        // 1. DuckDuckGo HTML endpoint over plain HTTP (fast; skipped while rate limited).
        if Date() >= duckDuckGoCooldownUntil {
            do {
                try await waitForSearchSlot()
                // Another queued search may have tripped the breaker while this one waited.
                guard Date() >= duckDuckGoCooldownUntil else { throw ThrottledError() }
                let raw = try await searchDuckDuckGoHTML(query: trimmed, maxResults: fetchLimit)
                let refined = WebHTMLParser.refine(raw, query: trimmed, limit: limit)
                if !refined.isEmpty {
                    return storeSearch(key: cacheKey, WebSearchOutput(query: trimmed, engine: "DuckDuckGo", results: refined, fromCache: false))
                }
                errors.append("DuckDuckGo returned no results")
            } catch is CancellationError {
                throw CancellationError()
            } catch is ThrottledError {
                if Date() >= duckDuckGoCooldownUntil {
                    duckDuckGoCooldownUntil = Date().addingTimeInterval(Self.duckDuckGoCooldown)
                }
                errors.append("DuckDuckGo HTML is rate limiting this client")
            } catch {
                errors.append("DuckDuckGo HTML: \(error.localizedDescription)")
            }
        } else {
            errors.append("DuckDuckGo HTML is cooling down after rate limiting")
        }

        try Task.checkCancellation()

        // 2. DuckDuckGo's full site rendered in a real browser engine (different rate limits).
        if let renderer {
            do {
                try await waitForSearchSlot()
                let raw = try await renderer.searchDuckDuckGo(query: trimmed, maxResults: fetchLimit, timeout: Self.searchTimeout)
                let refined = WebHTMLParser.refine(raw, query: trimmed, limit: limit)
                if !refined.isEmpty {
                    return storeSearch(key: cacheKey, WebSearchOutput(query: trimmed, engine: "DuckDuckGo", results: refined, fromCache: false))
                }
                errors.append("DuckDuckGo (browser) returned no results")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                errors.append("DuckDuckGo (browser): \(error.localizedDescription)")
            }
        }

        try Task.checkCancellation()

        // 3. Reference APIs: always keyless and relevant, but narrower than a web index.
        let fallback = await searchReferenceAPIs(query: trimmed, limit: limit)
        if !fallback.isEmpty {
            let output = WebSearchOutput(
                query: trimmed,
                engine: "Wikipedia + Stack Exchange (fallback)",
                results: fallback,
                fromCache: false,
                notice: "General web search is temporarily rate limited, so these results only cover Wikipedia and Stack Exchange. If they don't answer the question, retry web_search in a minute or web_browse a known URL directly."
            )
            // Short-lived: don't pin degraded results for the full TTL.
            searchCache[cacheKey] = CachedSearch(output: output, timestamp: Date().addingTimeInterval(-Self.cacheTTL + 60))
            return output
        }

        throw WebToolError.searchUnavailable(errors.joined(separator: "; "))
    }

    private func storeSearch(key: String, _ output: WebSearchOutput) -> WebSearchOutput {
        if searchCache.count >= Self.maxSearchCacheEntries,
           let oldest = searchCache.min(by: { $0.value.timestamp < $1.value.timestamp })?.key {
            searchCache.removeValue(forKey: oldest)
        }
        searchCache[key] = CachedSearch(output: output, timestamp: Date())
        return output
    }

    /// Serializes search-engine requests with a minimum gap. Reservation happens before the
    /// suspension point, so concurrent tool calls queue up instead of bursting.
    private func waitForSearchSlot() async throws {
        guard searchPacing > 0 else { return }
        let now = Date()
        let slot = max(now, nextSearchSlot)
        nextSearchSlot = slot.addingTimeInterval(searchPacing)
        let delay = slot.timeIntervalSince(now)
        if delay > 0 {
            try await Task.sleep(for: .milliseconds(Int(delay * 1000)))
        }
    }

    private func searchDuckDuckGoHTML(query: String, maxResults: Int) async throws -> [WebSearchResult] {
        let url = URL(string: "https://html.duckduckgo.com/html/")!
        var request = browserRequest(url: url, timeout: Self.searchTimeout)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("https://html.duckduckgo.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://html.duckduckgo.com", forHTTPHeaderField: "Origin")
        request.setValue("same-origin", forHTTPHeaderField: "Sec-Fetch-Site")
        request.httpBody = Data("q=\(formURLEncode(query))&kl=us-en&b=".utf8)

        var (data, http) = try await fetchData(request)
        if http.statusCode == 400 || http.statusCode == 405 {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            components.queryItems = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "kl", value: "us-en")
            ]
            if let getURL = components.url {
                var getRequest = browserRequest(url: getURL, timeout: Self.searchTimeout)
                getRequest.httpMethod = "GET"
                (data, http) = try await fetchData(getRequest)
            }
        }
        let html = decodeText(data, response: http)
        if http.statusCode == 202 || http.statusCode == 429 || http.statusCode == 403 || WebHTMLParser.looksLikeChallengePage(html) {
            throw ThrottledError()
        }
        guard http.statusCode == 200 else { throw WebToolError.httpError(http.statusCode) }
        return WebHTMLParser.parseDuckDuckGoHTML(html, maxResults: maxResults)
    }

    private func searchReferenceAPIs(query: String, limit: Int) async -> [WebSearchResult] {
        async let wikipedia = searchWikipedia(query: query)
        async let stackExchange = searchStackExchange(query: query)
        let tokens = WebHTMLParser.queryTokens(query)

        let wiki = (await wikipedia).filter { WebHTMLParser.relevance(of: $0, tokens: tokens) >= 0.5 }
        let stack = (await stackExchange).filter { result in
            // Stack Exchange matches bodies too; require title/tag overlap to avoid tangents.
            WebHTMLParser.relevance(of: result, tokens: tokens) >= 0.5
        }

        // Interleave so neither source crowds out the other, best-first.
        var merged: [WebSearchResult] = []
        var wi = wiki.makeIterator(), si = stack.makeIterator()
        while merged.count < limit {
            let a = wi.next(), b = si.next()
            if a == nil && b == nil { break }
            if let a { merged.append(a) }
            if let b, merged.count < limit { merged.append(b) }
        }
        return merged
    }

    private func searchWikipedia(query: String) async -> [WebSearchResult] {
        var components = URLComponents(string: "https://en.wikipedia.org/w/api.php")!
        components.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "list", value: "search"),
            URLQueryItem(name: "srsearch", value: query),
            URLQueryItem(name: "srlimit", value: "4"),
            URLQueryItem(name: "srprop", value: "snippet"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "utf8", value: "1")
        ]
        guard let url = components.url,
              let response = try? await fetchData(apiRequest(url: url)),
              response.1.statusCode == 200 else { return [] }
        return WebHTMLParser.parseWikipediaSearch(response.0, host: "en.wikipedia.org")
    }

    private func searchStackExchange(query: String) async -> [WebSearchResult] {
        var components = URLComponents(string: "https://api.stackexchange.com/2.3/search/advanced")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "site", value: "stackoverflow"),
            URLQueryItem(name: "order", value: "desc"),
            URLQueryItem(name: "sort", value: "relevance"),
            URLQueryItem(name: "pagesize", value: "5")
        ]
        guard let url = components.url,
              let response = try? await fetchData(apiRequest(url: url)),
              response.1.statusCode == 200 else { return [] }
        return WebHTMLParser.parseStackExchangeSearch(response.0)
    }

    // MARK: - Source browsing

    func browse(
        urlString: String,
        maxChars: Int = 8_000,
        offset: Int = 0,
        find: String? = nil
    ) async throws -> WebBrowseOutput {
        var trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, !trimmed.contains("://"), trimmed.contains("."), !trimmed.hasPrefix("/") {
            trimmed = "https://" + trimmed
        }
        guard let url = URL(string: trimmed), url.host != nil || url.scheme == "file" else {
            throw WebToolError.invalidURL(trimmed)
        }
        if let reason = Self.validatePublicURL(url) {
            throw WebToolError.blockedURL(reason)
        }
        if resolvesHostnames, let reason = await Self.publicURLViolation(url) {
            throw WebToolError.blockedURL(reason)
        }

        let budget = min(max(maxChars, 500), 16_000)
        let cacheKey = url.absoluteString
        let page: ExtractedWebPage
        let via: String?
        let fromCache: Bool

        if let cached = pageCache[cacheKey], Date().timeIntervalSince(cached.timestamp) < Self.cacheTTL {
            page = cached.page
            via = cached.via
            fromCache = true
        } else {
            let loaded = try await loadPage(url)
            page = loaded.page
            via = loaded.via
            storePageCache(key: cacheKey, page: page, via: via)
            fromCache = false
        }

        let slice = sliceText(page.text, offset: offset, maxChars: budget, find: find)
        return WebBrowseOutput(
            url: page.url,
            title: page.title,
            description: page.description,
            excerpt: slice.text,
            totalLength: page.text.count,
            offset: slice.offset,
            returnedLength: slice.text.count,
            links: page.links,
            fromCache: fromCache,
            via: via,
            findMatched: slice.findMatched
        )
    }

    private func loadPage(_ url: URL) async throws -> LoadedPage {
        // Site-specific fast paths: structured, compact, and immune to bot walls.
        if let target = Self.stackExchangeTarget(url) {
            if let page = try? await loadStackExchangeQuestion(site: target.site, id: target.id, originalURL: url) {
                return LoadedPage(page: page, via: "Stack Exchange API")
            }
            try Task.checkCancellation()
        }
        if let rawURL = Self.githubRawURL(url) {
            if let page = try? await fetchAndParse(rawURL, allowRender: false).page {
                return LoadedPage(page: page, via: "raw.githubusercontent.com")
            }
            try Task.checkCancellation()
        }
        return try await fetchAndParse(url, allowRender: renderer != nil)
    }

    private func fetchAndParse(_ url: URL, allowRender: Bool) async throws -> LoadedPage {
        var request = browserRequest(url: url, timeout: Self.browseTimeout)
        request.setValue(
            "text/html,application/xhtml+xml,application/xml;q=0.9,application/pdf,application/json,text/plain;q=0.8,*/*;q=0.5",
            forHTTPHeaderField: "Accept"
        )
        request.setValue("document", forHTTPHeaderField: "Sec-Fetch-Dest")
        request.setValue("navigate", forHTTPHeaderField: "Sec-Fetch-Mode")
        request.setValue("none", forHTTPHeaderField: "Sec-Fetch-Site")
        request.setValue("?1", forHTTPHeaderField: "Sec-Fetch-User")

        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await fetchData(request)
        } catch let error as URLError where allowRender && Self.renderableNetworkErrors.contains(error.code) {
            return try await renderWithBrowser(url, reason: nil)
        }

        let finalURL = http.url ?? url
        if let reason = Self.validatePublicURL(finalURL) {
            throw WebToolError.blockedURL(reason)
        }

        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let isHTMLish = contentType.isEmpty || contentType.contains("html")

        // 202 from a WAF/CDN usually means "challenge in progress", not a usable page.
        guard (200..<300).contains(http.statusCode), http.statusCode != 202 else {
            if allowRender && [202, 403, 429, 503, 520, 521, 522, 523].contains(http.statusCode) {
                return try await renderWithBrowser(url, reason: .httpError(http.statusCode))
            }
            throw WebToolError.httpError(http.statusCode)
        }
        guard !data.isEmpty else {
            if allowRender { return try await renderWithBrowser(url, reason: .emptyResponse) }
            throw WebToolError.emptyResponse
        }

        if contentType.contains("pdf") || (contentType.contains("octet-stream") && finalURL.pathExtension.lowercased() == "pdf") || data.starts(with: Array("%PDF-".utf8)) {
            return LoadedPage(page: try parsePDF(data, url: finalURL), via: "PDF text")
        }

        let page = try parseResponse(data: data, response: http, contentType: contentType, finalURL: finalURL)

        if isHTMLish && allowRender {
            let raw = decodeText(data, response: http)
            if WebHTMLParser.looksLikeChallengePage(raw) {
                return try await renderWithBrowser(url, reason: .botProtection(finalURL.host ?? "The site"))
            }
            if Self.looksLikeClientRenderedShell(html: raw, page: page) {
                let rendered = try? await renderWithBrowser(url, reason: nil)
                try Task.checkCancellation()
                if let rendered, rendered.page.text.count > page.text.count {
                    return rendered
                }
            }
        }
        return LoadedPage(page: page, via: nil)
    }

    private static let renderableNetworkErrors: Set<URLError.Code> = [
        .networkConnectionLost, .secureConnectionFailed, .badServerResponse, .cannotParseResponse
    ]

    private static func looksLikeClientRenderedShell(html: String, page: ExtractedWebPage) -> Bool {
        let textLength = page.text.count
        if textLength < 250 && html.utf8.count > 4_000 { return true }
        let lowered = page.text.lowercased()
        let jsWarnings = ["enable javascript", "javascript is disabled", "javascript is required", "requires javascript", "turn on javascript"]
        return textLength < 1_200 && jsWarnings.contains(where: lowered.contains)
    }

    private func renderWithBrowser(_ url: URL, reason: WebToolError?) async throws -> LoadedPage {
        guard let renderer else { throw reason ?? WebToolError.emptyResponse }
        let rendered: RenderedWebPage
        do {
            rendered = try await renderer.render(url: url, timeout: Self.renderTimeout)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw reason ?? WebToolError.searchUnavailable(error.localizedDescription)
        }
        if let reason = Self.validatePublicURL(rendered.finalURL) {
            throw WebToolError.blockedURL(reason)
        }
        if resolvesHostnames, rendered.finalURL.host != url.host, let reason = await Self.publicURLViolation(rendered.finalURL) {
            throw WebToolError.blockedURL(reason)
        }
        if WebHTMLParser.looksLikeChallengePage(rendered.html) {
            throw WebToolError.botProtection(url.host ?? "The site")
        }
        if let status = rendered.statusCode, status >= 400 {
            throw WebToolError.httpError(status)
        }
        let page = WebContentExtractor.extract(html: rendered.html, baseURL: rendered.finalURL)
        guard !page.text.isEmpty else { throw reason ?? WebToolError.emptyResponse }
        return LoadedPage(page: page, via: "headless browser")
    }

    private func parseResponse(
        data: Data,
        response: HTTPURLResponse,
        contentType: String,
        finalURL: URL
    ) throws -> ExtractedWebPage {
        let isHTML = contentType.contains("html") || contentType.contains("xhtml") || contentType.isEmpty
        let isJSON = contentType.contains("json")
        let isText = contentType.hasPrefix("text/") || contentType.contains("xml") || contentType.contains("javascript")
            || contentType.contains("yaml") || contentType.contains("toml") || contentType.contains("csv")

        guard isHTML || isJSON || isText else {
            throw WebToolError.unsupportedContentType(contentType)
        }

        let raw = decodeText(data, response: response)
        let fallbackTitle = finalURL.lastPathComponent.isEmpty || finalURL.lastPathComponent == "/"
            ? (finalURL.host ?? finalURL.absoluteString) : finalURL.lastPathComponent

        if isJSON {
            var formatted = raw
            if let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
               let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
               let str = String(data: pretty, encoding: .utf8) {
                formatted = str
            }
            return ExtractedWebPage(title: fallbackTitle, description: "", url: finalURL.absoluteString, text: formatted, links: [])
        }

        let sniff = raw.prefix(2_048).lowercased()
        let looksLikeHTML = sniff.contains("<html") || sniff.contains("<!doctype html") || sniff.contains("<body")
            || sniff.contains("<head") || (isHTML && (raw.localizedCaseInsensitiveContains("<p") || raw.localizedCaseInsensitiveContains("<div")))
        if (isHTML || contentType.contains("xhtml")) && looksLikeHTML {
            return WebContentExtractor.extract(html: raw, baseURL: finalURL)
        }

        return ExtractedWebPage(title: fallbackTitle, description: "", url: finalURL.absoluteString, text: raw, links: [])
    }

    private func parsePDF(_ data: Data, url: URL) throws -> ExtractedWebPage {
        guard let document = PDFDocument(data: data) else {
            throw WebToolError.unsupportedContentType("application/pdf (unreadable)")
        }
        var pages: [String] = []
        var totalChars = 0
        let pageCount = min(document.pageCount, 300)
        for index in 0..<pageCount {
            guard let text = document.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
            pages.append("--- Page \(index + 1) ---\n" + text)
            totalChars += text.count
            if totalChars > Self.maxExtractedPDFChars {
                pages.append("--- Text extraction stopped after page \(index + 1) of \(document.pageCount) (size limit) ---")
                break
            }
        }
        guard !pages.isEmpty else {
            throw WebToolError.unsupportedContentType("application/pdf (no extractable text; it may be scanned images)")
        }
        let attributes = document.documentAttributes ?? [:]
        let title = (attributes[PDFDocumentAttribute.titleAttribute] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = attributes[PDFDocumentAttribute.authorAttribute] as? String
        var description = "PDF, \(document.pageCount) pages"
        if let author, !author.isEmpty { description += ", by \(author)" }
        return ExtractedWebPage(
            title: (title?.isEmpty == false ? title! : url.lastPathComponent),
            description: description,
            url: url.absoluteString,
            text: pages.joined(separator: "\n\n"),
            links: []
        )
    }

    private func sliceText(_ text: String, offset: Int, maxChars: Int, find: String?) -> (text: String, offset: Int, findMatched: Bool?) {
        guard !text.isEmpty else { return ("", 0, find == nil ? nil : false) }
        var startOffset = max(0, offset)
        var matched: Bool?
        if let needle = find?.trimmingCharacters(in: .whitespacesAndNewlines), !needle.isEmpty {
            // Search from the requested offset first so repeated finds can page through matches.
            let searchStart = text.index(text.startIndex, offsetBy: min(startOffset, text.count))
            let range = text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<text.endIndex)
                ?? text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive])
            if let range {
                let matchPos = text.distance(from: text.startIndex, to: range.lowerBound)
                startOffset = max(0, matchPos - min(400, maxChars / 6))
                matched = true
            } else {
                matched = false
            }
        }
        let total = text.count
        if startOffset >= total {
            return ("", total, matched)
        }
        let startIndex = text.index(text.startIndex, offsetBy: startOffset)
        let count = min(maxChars, total - startOffset)
        let endIndex = text.index(startIndex, offsetBy: count)
        return (String(text[startIndex..<endIndex]), startOffset, matched)
    }

    // MARK: - Site fast paths

    /// Maps Stack Exchange question URLs to (API site parameter, question id).
    static func stackExchangeTarget(_ url: URL) -> (site: String, id: String)? {
        guard var host = url.host?.lowercased() else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let site: String
        switch host {
        case "stackoverflow.com": site = "stackoverflow"
        case "superuser.com": site = "superuser"
        case "serverfault.com": site = "serverfault"
        case "askubuntu.com": site = "askubuntu"
        case "mathoverflow.net": site = "mathoverflow.net"
        case "stackapps.com": site = "stackapps"
        case "meta.stackoverflow.com": site = "meta.stackoverflow"
        default:
            guard host.hasSuffix(".stackexchange.com") else { return nil }
            site = String(host.dropLast(".stackexchange.com".count))
            guard !site.isEmpty else { return nil }
        }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 2, parts[0] == "questions" || parts[0] == "q",
              !parts[1].isEmpty, parts[1].allSatisfy(\.isNumber) else { return nil }
        return (site, parts[1])
    }

    /// `github.com/<owner>/<repo>/blob/<ref>/<path>` → raw file URL.
    static func githubRawURL(_ url: URL) -> URL? {
        guard let host = url.host?.lowercased(), host == "github.com" || host == "www.github.com" else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 5, parts[2] == "blob" else { return nil }
        let rest = ([parts[0], parts[1]] + parts[3...]).joined(separator: "/")
        return URL(string: "https://raw.githubusercontent.com/\(rest)")
    }

    private func loadStackExchangeQuestion(site: String, id: String, originalURL: URL) async throws -> ExtractedWebPage {
        let siteParam = site.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? site
        guard let questionURL = URL(string: "https://api.stackexchange.com/2.3/questions/\(id)?site=\(siteParam)&filter=withbody"),
              let answersURL = URL(string: "https://api.stackexchange.com/2.3/questions/\(id)/answers?site=\(siteParam)&filter=withbody&sort=votes&order=desc&pagesize=6") else {
            throw WebToolError.invalidURL(originalURL.absoluteString)
        }
        let (questionData, questionHTTP) = try await fetchData(apiRequest(url: questionURL))
        guard questionHTTP.statusCode == 200,
              let questionRoot = try JSONSerialization.jsonObject(with: questionData) as? [String: Any],
              let question = (questionRoot["items"] as? [[String: Any]])?.first else {
            throw WebToolError.httpError(questionHTTP.statusCode)
        }

        var answers: [[String: Any]] = []
        if let response = try? await fetchData(apiRequest(url: answersURL)), response.1.statusCode == 200,
           let answerRoot = try? JSONSerialization.jsonObject(with: response.0) as? [String: Any] {
            answers = answerRoot["items"] as? [[String: Any]] ?? []
        }
        // Accepted answer first, then by votes.
        answers.sort { lhs, rhs in
            let la = lhs["is_accepted"] as? Bool ?? false, ra = rhs["is_accepted"] as? Bool ?? false
            if la != ra { return la }
            return (lhs["score"] as? Int ?? 0) > (rhs["score"] as? Int ?? 0)
        }

        let title = WebHTMLParser.decodeEntities(question["title"] as? String ?? "Question \(id)")
        var meta: [String] = []
        if let score = question["score"] as? Int { meta.append("score \(score)") }
        if let views = question["view_count"] as? Int { meta.append("\(views) views") }
        if let created = question["creation_date"] as? Double { meta.append("asked \(Self.shortDate(created))") }
        if let tags = question["tags"] as? [String], !tags.isEmpty { meta.append("tags: " + tags.joined(separator: ", ")) }

        var sections = ["# \(title)", meta.joined(separator: " · "), WebContentExtractor.fragmentToText(question["body"] as? String ?? "")]
        if answers.isEmpty {
            sections.append("(No answers yet.)")
        }
        for (index, answer) in answers.enumerated() {
            var label = "## Answer \(index + 1)"
            var details: [String] = []
            if answer["is_accepted"] as? Bool == true { details.append("accepted") }
            if let score = answer["score"] as? Int { details.append("score \(score)") }
            if let date = (answer["last_edit_date"] ?? answer["creation_date"]) as? Double { details.append(Self.shortDate(date)) }
            if !details.isEmpty { label += " (" + details.joined(separator: ", ") + ")" }
            sections.append(label)
            sections.append(WebContentExtractor.fragmentToText(answer["body"] as? String ?? ""))
        }

        let link = (question["link"] as? String) ?? originalURL.absoluteString
        return ExtractedWebPage(
            title: title,
            description: "Q&A from \(site) with \(answers.count) top answer(s)",
            url: link,
            text: sections.filter { !$0.isEmpty }.joined(separator: "\n\n"),
            links: []
        )
    }

    private static func shortDate(_ timestamp: Double) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date(timeIntervalSince1970: timestamp))
    }

    // MARK: - Networking & safety

    private func browserRequest(url: URL, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("1", forHTTPHeaderField: "Upgrade-Insecure-Requests")
        return request
    }

    private func apiRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = Self.searchTimeout
        request.setValue(Self.apiUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func fetchData(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw WebToolError.emptyResponse
        }
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let limit = contentType.contains("pdf") || contentType.contains("octet-stream") ? Self.maxPDFBytes : Self.maxDownloadBytes
        var buffer: [UInt8] = []
        let expected = http.expectedContentLength
        buffer.reserveCapacity(expected > 0 ? min(Int(expected), limit) : 65_536)
        var counter = 0
        for try await byte in bytes {
            buffer.append(byte)
            counter += 1
            if counter & 0xFFFF == 0 { try Task.checkCancellation() }
            if buffer.count >= limit { break }
        }
        return (Data(buffer), http)
    }

    private func decodeText(_ data: Data, response: HTTPURLResponse) -> String {
        if let encoding = Self.encoding(named: response.textEncodingName), let str = String(data: data, encoding: encoding) {
            return str
        }
        // Sniff <meta charset> / http-equiv in the first few KB.
        let head = String(decoding: data.prefix(4_096), as: UTF8.self).lowercased()
        if let range = head.range(of: "charset=") {
            let tail = head[range.upperBound...].drop { $0 == "\"" || $0 == "'" || $0 == " " }
            let name = String(tail.prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
            if let encoding = Self.encoding(named: name), let str = String(data: data, encoding: encoding) {
                return str
            }
        }
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if let latin = String(data: data, encoding: .windowsCP1252) { return latin }
        return String(decoding: data, as: UTF8.self)
    }

    private static func encoding(named name: String?) -> String.Encoding? {
        guard let name, !name.isEmpty else { return nil }
        let cfEncoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard cfEncoding != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
    }

    private func formURLEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed)?
            .replacingOccurrences(of: "%20", with: "+") ?? value
    }

    private func storePageCache(key: String, page: ExtractedWebPage, via: String?) {
        if pageCache.count >= Self.maxPageCacheEntries,
           let oldest = pageCache.min(by: { $0.value.timestamp < $1.value.timestamp })?.key {
            pageCache.removeValue(forKey: oldest)
        }
        pageCache[key] = CachedPage(page: page, via: via, timestamp: Date())
    }

    /// Returns an error reason if `url` is not a public HTTP/HTTPS URL, or `nil` if allowed.
    /// Lexical only (no DNS); `resolvedAddressViolation` checks where a hostname actually points.
    nonisolated static func validatePublicURL(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return "Only http and https URLs are supported."
        }
        guard let rawHost = url.host?.lowercased(), !rawHost.isEmpty else {
            return "URL is missing a host."
        }
        var host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return "URL is missing a host." }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host.hasSuffix(".internal")
            || host.hasSuffix(".home.arpa") || host.hasSuffix(".lan") {
            return "Local network hosts cannot be accessed."
        }
        if host.contains(":") {
            var addr = in6_addr()
            let zoneFree = String(host.split(separator: "%", maxSplits: 1).first ?? "")
            guard inet_pton(AF_INET6, zoneFree, &addr) == 1 else { return "Malformed IPv6 address." }
            return isPublicIPv6(addr) ? nil : "Private, loopback, or reserved IPv6 addresses cannot be accessed."
        }
        // inet_aton accepts every IPv4 spelling the resolver does (decimal `2130706433`,
        // hex `0x7f.1`, octal `0177.0.0.1`, shorthand `127.1`), so parse the same way.
        if host.allSatisfy({ $0.isHexDigit || $0 == "." || $0 == "x" }) {
            var addr = in_addr()
            if inet_aton(host, &addr) != 0 {
                return isPublicIPv4(UInt32(bigEndian: addr.s_addr)) ? nil : "Private, loopback, or reserved IPv4 addresses cannot be accessed."
            }
        }
        return nil
    }

    /// Resolves `url`'s host and returns a reason if any address it maps to is non-public
    /// (catches names like `127.0.0.1.nip.io` or internal DNS). Blocking; call off the actor.
    nonisolated static func resolvedAddressViolation(_ url: URL) -> String? {
        guard let rawHost = url.host, !rawHost.isEmpty else { return nil }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &info) == 0, let first = info else {
            return nil // Unresolvable: the request itself will fail with a clear error.
        }
        defer { freeaddrinfo(first) }
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let entry = cursor {
            if let sa = entry.pointee.ai_addr {
                switch Int32(sa.pointee.sa_family) {
                case AF_INET:
                    let v4 = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                    if !isPublicIPv4(UInt32(bigEndian: v4.s_addr)) {
                        return "\(host) resolves to a private or loopback address, which cannot be accessed."
                    }
                case AF_INET6:
                    let v6 = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                    if !isPublicIPv6(v6) {
                        return "\(host) resolves to a private or loopback address, which cannot be accessed."
                    }
                default:
                    break
                }
            }
            cursor = entry.pointee.ai_next
        }
        return nil
    }

    /// Lexical and DNS checks together, with the DNS lookup kept off the cooperative pool.
    nonisolated static func publicURLViolation(_ url: URL) async -> String? {
        if let reason = validatePublicURL(url) { return reason }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: resolvedAddressViolation(url))
            }
        }
    }

    /// `address` in host byte order.
    nonisolated static func isPublicIPv4(_ address: UInt32) -> Bool {
        let a = address >> 24, b = (address >> 16) & 0xFF, c = (address >> 8) & 0xFF
        if a == 0 || a == 10 || a == 127 { return false }              // this-network, private, loopback
        if a == 100 && (64...127).contains(b) { return false }          // CGNAT
        if a == 169 && b == 254 { return false }                        // link-local / cloud metadata
        if a == 172 && (16...31).contains(b) { return false }           // private
        if a == 192 && b == 168 { return false }                        // private
        if a == 192 && b == 0 && (c == 0 || c == 2) { return false }    // IETF protocol / TEST-NET-1
        if a == 198 && (b == 18 || b == 19) { return false }            // benchmarking
        if a == 198 && b == 51 && c == 100 { return false }             // TEST-NET-2
        if a == 203 && b == 0 && c == 113 { return false }              // TEST-NET-3
        if a >= 224 { return false }                                    // multicast, reserved, broadcast
        return true
    }

    nonisolated static func isPublicIPv6(_ address: in6_addr) -> Bool {
        let bytes = withUnsafeBytes(of: address) { Array($0) }
        func embeddedV4(at offset: Int) -> UInt32 {
            (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16) | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
        }
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && (bytes[15] == 0 || bytes[15] == 1) { return false } // :: and ::1
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            return isPublicIPv4(embeddedV4(at: 12))                                                   // ::ffff:a.b.c.d
        }
        if bytes[0..<12].allSatisfy({ $0 == 0 }) { return isPublicIPv4(embeddedV4(at: 12)) }       // ::a.b.c.d (deprecated)
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF && bytes[3] == 0x9B {
            return isPublicIPv4(embeddedV4(at: 12))                                                   // NAT64 64:ff9b::/96
        }
        if bytes[0] == 0x20 && bytes[1] == 0x02 { return isPublicIPv4(embeddedV4(at: 2)) }          // 6to4 2002::/16
        if bytes[0] == 0xFF { return false }                                                          // multicast
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return false }                             // link-local fe80::/10
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0xC0 { return false }                             // site-local fec0::/10
        if (bytes[0] & 0xFE) == 0xFC { return false }                                                 // unique local fc00::/7
        if bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0D && bytes[3] == 0xB8 { return false } // documentation
        return true
    }
}
