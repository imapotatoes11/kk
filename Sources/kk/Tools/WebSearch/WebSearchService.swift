import Foundation

struct WebSearchOutput: Equatable, Sendable {
    let query: String
    let engine: String
    let results: [WebSearchResult]
    let fromCache: Bool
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
}

enum WebToolError: LocalizedError, Equatable, Sendable {
    case emptyQuery
    case invalidURL(String)
    case blockedURL(String)
    case unsupportedContentType(String)
    case httpError(Int)
    case searchUnavailable(String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .emptyQuery:
            "Search query cannot be empty."
        case .invalidURL(let raw):
            "Invalid URL: \(raw)"
        case .blockedURL(let reason):
            "Blocked URL: \(reason)"
        case .unsupportedContentType(let type):
            "Unsupported content type for reading: \(type)"
        case .httpError(let status):
            "HTTP \(status) while fetching URL."
        case .searchUnavailable(let detail):
            "Web search is temporarily unavailable (\(detail))."
        case .emptyResponse:
            "The server returned an empty response."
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
        if let target = request.url, WebSearchService.validatePublicURL(target) == nil {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

/// Lightweight, keyless web search and source browsing service using direct HTTP requests
/// with browser headers, multi-engine fallback, SSRF guards, and bounded in-memory caching.
actor WebSearchService {
    static let browserUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Safari/605.1.15"

    static let maxDownloadBytes = 2_000_000
    static let searchTimeout: TimeInterval = 10
    static let browseTimeout: TimeInterval = 12
    static let cacheTTL: TimeInterval = 300
    static let maxSearchCacheEntries = 64
    static let maxPageCacheEntries = 24

    private struct CachedSearch {
        let output: WebSearchOutput
        let timestamp: Date
    }

    private struct CachedPage {
        let page: ExtractedWebPage
        let timestamp: Date
    }

    private let session: URLSession
    private let redirectDelegate: SafeRedirectDelegate
    private var searchCache: [String: CachedSearch] = [:]
    private var pageCache: [String: CachedPage] = [:]

    init(session: URLSession? = nil) {
        let delegate = SafeRedirectDelegate()
        self.redirectDelegate = delegate
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = Self.browseTimeout
            config.timeoutIntervalForResource = Self.browseTimeout + 4
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            config.urlCache = nil
            self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        }
    }

    // MARK: - Search

    func search(query: String, maxResults: Int = 5) async throws -> WebSearchOutput {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw WebToolError.emptyQuery }
        let limit = min(max(maxResults, 1), 8)
        let cacheKey = "\(trimmed.lowercased())|\(limit)"

        if let cached = searchCache[cacheKey], Date().timeIntervalSince(cached.timestamp) < Self.cacheTTL {
            return WebSearchOutput(
                query: cached.output.query,
                engine: cached.output.engine,
                results: cached.output.results,
                fromCache: true
            )
        }

        var errors: [String] = []

        // 1. DuckDuckGo HTML
        do {
            let results = try await searchDuckDuckGoHTML(query: trimmed, maxResults: limit)
            if !results.isEmpty {
                let output = WebSearchOutput(query: trimmed, engine: "DuckDuckGo", results: results, fromCache: false)
                storeSearchCache(key: cacheKey, output: output)
                return output
            }
            errors.append("DuckDuckGo HTML returned no results")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            errors.append("DuckDuckGo HTML: \(error.localizedDescription)")
        }

        try Task.checkCancellation()

        // 2. DuckDuckGo Lite
        do {
            let results = try await searchDuckDuckGoLite(query: trimmed, maxResults: limit)
            if !results.isEmpty {
                let output = WebSearchOutput(query: trimmed, engine: "DuckDuckGo Lite", results: results, fromCache: false)
                storeSearchCache(key: cacheKey, output: output)
                return output
            }
            errors.append("DuckDuckGo Lite returned no results")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            errors.append("DuckDuckGo Lite: \(error.localizedDescription)")
        }

        try Task.checkCancellation()

        // 3. Bing RSS (clean XML fallback, no API key)
        do {
            let results = try await searchBingRSS(query: trimmed, maxResults: limit)
            if !results.isEmpty {
                let output = WebSearchOutput(query: trimmed, engine: "Bing", results: results, fromCache: false)
                storeSearchCache(key: cacheKey, output: output)
                return output
            }
            errors.append("Bing RSS returned no results")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            errors.append("Bing RSS: \(error.localizedDescription)")
        }

        throw WebToolError.searchUnavailable(errors.joined(separator: "; "))
    }

    private func searchDuckDuckGoHTML(query: String, maxResults: Int) async throws -> [WebSearchResult] {
        guard let url = URL(string: "https://html.duckduckgo.com/html/") else {
            throw WebToolError.invalidURL("https://html.duckduckgo.com/html/")
        }
        var request = browserRequest(url: url, timeout: Self.searchTimeout)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("https://html.duckduckgo.com/", forHTTPHeaderField: "Referer")
        request.setValue("https://html.duckduckgo.com", forHTTPHeaderField: "Origin")
        request.httpBody = Data("q=\(formURLEncode(query))&kl=us-en".utf8)

        let (data, http) = try await fetchData(request)
        guard http.statusCode == 200 else { throw WebToolError.httpError(http.statusCode) }
        let html = decodeText(data, response: http)
        if WebHTMLParser.looksLikeChallengePage(html) {
            throw WebToolError.searchUnavailable("challenge page")
        }
        return WebHTMLParser.parseDuckDuckGoHTML(html, maxResults: maxResults)
    }

    private func searchDuckDuckGoLite(query: String, maxResults: Int) async throws -> [WebSearchResult] {
        guard let url = URL(string: "https://lite.duckduckgo.com/lite/") else {
            throw WebToolError.invalidURL("https://lite.duckduckgo.com/lite/")
        }
        var request = browserRequest(url: url, timeout: Self.searchTimeout)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("https://lite.duckduckgo.com/", forHTTPHeaderField: "Referer")
        request.httpBody = Data("q=\(formURLEncode(query))".utf8)

        let (data, http) = try await fetchData(request)
        guard http.statusCode == 200 else { throw WebToolError.httpError(http.statusCode) }
        let html = decodeText(data, response: http)
        if WebHTMLParser.looksLikeChallengePage(html) {
            throw WebToolError.searchUnavailable("challenge page")
        }
        return WebHTMLParser.parseDuckDuckGoLite(html, maxResults: maxResults)
    }

    private func searchBingRSS(query: String, maxResults: Int) async throws -> [WebSearchResult] {
        var components = URLComponents(string: "https://www.bing.com/search")!
        components.queryItems = [
            URLQueryItem(name: "format", value: "rss"),
            URLQueryItem(name: "q", value: query)
        ]
        guard let url = components.url else { throw WebToolError.emptyQuery }
        var request = browserRequest(url: url, timeout: Self.searchTimeout)
        request.setValue("application/rss+xml, application/xml, text/xml;q=0.9, */*;q=0.8", forHTTPHeaderField: "Accept")

        let (data, http) = try await fetchData(request)
        guard http.statusCode == 200 else { throw WebToolError.httpError(http.statusCode) }
        let xml = decodeText(data, response: http)
        return WebHTMLParser.parseBingRSS(xml, maxResults: maxResults)
    }

    // MARK: - Source browsing

    func browse(
        urlString: String,
        maxChars: Int = 8_000,
        offset: Int = 0,
        find: String? = nil
    ) async throws -> WebBrowseOutput {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else {
            throw WebToolError.invalidURL(trimmed)
        }
        if let reason = Self.validatePublicURL(url) {
            throw WebToolError.blockedURL(reason)
        }

        let budget = min(max(maxChars, 500), 16_000)
        let cacheKey = url.absoluteString
        let page: ExtractedWebPage
        let fromCache: Bool

        if let cached = pageCache[cacheKey], Date().timeIntervalSince(cached.timestamp) < Self.cacheTTL {
            page = cached.page
            fromCache = true
        } else {
            var request = browserRequest(url: url, timeout: Self.browseTimeout)
            request.setValue(
                "text/html,application/xhtml+xml,application/json,text/plain,text/markdown;q=0.9,*/*;q=0.5",
                forHTTPHeaderField: "Accept"
            )
            let (data, http) = try await fetchData(request)
            guard (200..<300).contains(http.statusCode) else {
                throw WebToolError.httpError(http.statusCode)
            }
            let finalURL = http.url ?? url
            if let reason = Self.validatePublicURL(finalURL) {
                throw WebToolError.blockedURL(reason)
            }
            guard !data.isEmpty else { throw WebToolError.emptyResponse }

            let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            page = try parseResponse(data: data, response: http, contentType: contentType, finalURL: finalURL)
            storePageCache(key: cacheKey, page: page)
            fromCache = false
        }

        let (excerpt, effectiveOffset) = sliceText(page.text, offset: offset, maxChars: budget, find: find)
        return WebBrowseOutput(
            url: page.url,
            title: page.title,
            description: page.description,
            excerpt: excerpt,
            totalLength: page.text.count,
            offset: effectiveOffset,
            returnedLength: excerpt.count,
            links: page.links,
            fromCache: fromCache
        )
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

        guard isHTML || isJSON || isText else {
            throw WebToolError.unsupportedContentType(contentType)
        }

        let raw = decodeText(data, response: response)
        if isJSON {
            let formatted: String
            if let obj = try? JSONSerialization.jsonObject(with: data),
               let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
               let str = String(data: pretty, encoding: .utf8) {
                formatted = str
            } else {
                formatted = raw
            }
            return ExtractedWebPage(
                title: finalURL.lastPathComponent.isEmpty ? (finalURL.host ?? finalURL.absoluteString) : finalURL.lastPathComponent,
                description: "",
                url: finalURL.absoluteString,
                text: formatted,
                links: []
            )
        }

        if isHTML && (raw.localizedCaseInsensitiveContains("<html") || raw.localizedCaseInsensitiveContains("<body") || raw.localizedCaseInsensitiveContains("<p")) {
            return WebHTMLParser.extractPage(html: raw, baseURL: finalURL)
        }

        return ExtractedWebPage(
            title: finalURL.lastPathComponent.isEmpty ? (finalURL.host ?? finalURL.absoluteString) : finalURL.lastPathComponent,
            description: "",
            url: finalURL.absoluteString,
            text: raw,
            links: []
        )
    }

    private func sliceText(_ text: String, offset: Int, maxChars: Int, find: String?) -> (String, Int) {
        guard !text.isEmpty else { return ("", 0) }
        var startOffset = max(0, offset)
        if let needle = find?.trimmingCharacters(in: .whitespacesAndNewlines), !needle.isEmpty,
           let range = text.range(of: needle, options: [.caseInsensitive]) {
            let matchPos = text.distance(from: text.startIndex, to: range.lowerBound)
            startOffset = max(0, matchPos - min(400, maxChars / 6))
        }
        let total = text.count
        if startOffset >= total {
            return ("", total)
        }
        let startIndex = text.index(text.startIndex, offsetBy: startOffset)
        let remaining = total - startOffset
        let count = min(maxChars, remaining)
        let endIndex = text.index(startIndex, offsetBy: count)
        return (String(text[startIndex..<endIndex]), startOffset)
    }

    // MARK: - Networking & safety

    private func browserRequest(url: URL, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("1", forHTTPHeaderField: "DNT")
        request.setValue("1", forHTTPHeaderField: "Upgrade-Insecure-Requests")
        return request
    }

    private func fetchData(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw WebToolError.emptyResponse
        }
        var data = Data()
        data.reserveCapacity(min(65_536, Self.maxDownloadBytes))
        for try await byte in bytes {
            try Task.checkCancellation()
            data.append(byte)
            if data.count >= Self.maxDownloadBytes { break }
        }
        return (data, http)
    }

    private func decodeText(_ data: Data, response: HTTPURLResponse) -> String {
        if let encodingName = response.textEncodingName {
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(encodingName as CFString)
            if cfEncoding != kCFStringEncodingInvalidId {
                let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
                if let str = String(data: data, encoding: String.Encoding(rawValue: nsEncoding)) {
                    return str
                }
            }
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func formURLEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed)?
            .replacingOccurrences(of: "%20", with: "+") ?? value
    }

    private func storeSearchCache(key: String, output: WebSearchOutput) {
        if searchCache.count >= Self.maxSearchCacheEntries {
            let oldest = searchCache.min { $0.value.timestamp < $1.value.timestamp }?.key
            if let oldest { searchCache.removeValue(forKey: oldest) }
        }
        searchCache[key] = CachedSearch(output: output, timestamp: Date())
    }

    private func storePageCache(key: String, page: ExtractedWebPage) {
        if pageCache.count >= Self.maxPageCacheEntries {
            let oldest = pageCache.min { $0.value.timestamp < $1.value.timestamp }?.key
            if let oldest { pageCache.removeValue(forKey: oldest) }
        }
        pageCache[key] = CachedPage(page: page, timestamp: Date())
    }

    /// Returns an error reason if `url` is not a public HTTP/HTTPS URL, or `nil` if allowed.
    nonisolated static func validatePublicURL(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return "Only http and https URLs are supported."
        }
        guard let rawHost = url.host?.lowercased(), !rawHost.isEmpty else {
            return "URL is missing a host."
        }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host.hasSuffix(".internal") {
            return "Local network hosts cannot be accessed."
        }
        if host == "::1" || host == "::" || host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd") {
            return "Private or loopback IPv6 addresses cannot be accessed."
        }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) {
            let (a, b) = (octets[0], octets[1])
            if a == 0 || a == 10 || a == 127 ||
               (a == 169 && b == 254) ||
               (a == 172 && (16...31).contains(b)) ||
               (a == 192 && b == 168) ||
               (a == 100 && (64...127).contains(b)) {
                return "Private or loopback IPv4 addresses cannot be accessed."
            }
        }
        return nil
    }
}
