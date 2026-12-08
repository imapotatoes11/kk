import Foundation

struct WebSearchResult: Equatable, Sendable {
    let title: String
    let url: String
    let snippet: String

    var domain: String {
        URL(string: url)?.host?.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression) ?? url
    }
}

struct WebPageLink: Equatable, Sendable {
    let text: String
    let url: String
}

struct ExtractedWebPage: Equatable, Sendable {
    let title: String
    let description: String
    let url: String
    let text: String
    let links: [WebPageLink]
}

/// Search-engine result parsing, result quality filtering, and page extraction entry points.
enum WebHTMLParser {

    // MARK: - DuckDuckGo

    /// Parses DuckDuckGo's HTML endpoint (`https://html.duckduckgo.com/html/`) using the DOM parser.
    static func parseDuckDuckGoHTML(_ html: String, maxResults: Int) -> [WebSearchResult] {
        guard maxResults > 0 else { return [] }
        let document = HTMLTreeParser.parse(html)
        let blocks = document.all { node in
            node.classTokens.contains("result") || node.classTokens.contains("web-result")
        }

        var results: [WebSearchResult] = []
        var seenURLs: Set<String> = []
        for block in blocks {
            let tokens = block.classTokens
            if tokens.contains("result--ad") || tokens.contains(where: { $0.hasPrefix("result--ad") }) { continue }
            if block.first(where: { $0.hasClass("badge--ad") }) != nil { continue }
            guard let link = block.first(where: { $0.tag == "a" && $0.hasClass("result__a") }),
                  let href = link.attr("href") else { continue }
            let resolvedURL = unwrapDuckDuckGoURL(href)
            guard isHTTPURL(resolvedURL),
                  !resolvedURL.contains("duckduckgo.com/y.js"),
                  seenURLs.insert(resolvedURL).inserted else { continue }
            let title = collapseWhitespace(link.textContent)
            guard !title.isEmpty else { continue }
            let snippetNode = block.first { $0.hasClass("result__snippet") }
            let snippet = collapseWhitespace(snippetNode?.textContent ?? "")
            results.append(WebSearchResult(title: title, url: resolvedURL, snippet: snippet))
            if results.count >= maxResults { break }
        }
        return results
    }

    static func unwrapDuckDuckGoURL(_ raw: String) -> String {
        var trimmed = decodeEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("//") { trimmed = "https:" + trimmed }
        if let components = URLComponents(string: trimmed),
           let host = components.host?.lowercased(),
           host.contains("duckduckgo.com"),
           let uddg = components.queryItems?.first(where: { $0.name == "uddg" })?.value,
           !uddg.isEmpty {
            return uddg
        }
        return trimmed
    }

    /// Detects bot-challenge / interstitial pages (search engines, Cloudflare, Akamai, PerimeterX…).
    static func looksLikeChallengePage(_ html: String) -> Bool {
        let sample = html.count > 60_000 ? String(html.prefix(60_000)) : html
        let lowered = sample.lowercased()
        // Only markers that appear on interstitials themselves. Generic ones like Cloudflare's
        // "challenge-platform" script or reCAPTCHA widgets also appear on normal pages.
        let markers = [
            "anomaly-modal",
            "bots use duckduckgo",
            "please complete the following challenge",
            "cf-browser-verification",
            "cf_chl_opt",
            "<title>just a moment...</title>",
            "<title>attention required! | cloudflare</title>",
            "checking your browser before accessing",
            "enable javascript and cookies to continue",
            "px-captcha",
            "_incapsula_resource",
            "anubis_challenge",
            "<title>captcha</title>",
            "<title>access denied</title>"
        ]
        return markers.contains(where: lowered.contains)
    }

    // MARK: - Fallback search APIs

    /// Parses `https://<lang>.wikipedia.org/w/api.php?action=query&list=search&format=json`.
    static func parseWikipediaSearch(_ data: Data, host: String) -> [WebSearchResult] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = root["query"] as? [String: Any],
              let items = query["search"] as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let title = item["title"] as? String, !title.isEmpty else { return nil }
            let slug = title.replacingOccurrences(of: " ", with: "_")
            let encoded = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
            let snippet = collapseWhitespace(WebContentExtractor.fragmentToText(item["snippet"] as? String ?? ""))
            return WebSearchResult(title: "\(title) — Wikipedia", url: "https://\(host)/wiki/\(encoded)", snippet: snippet)
        }
    }

    /// Parses Stack Exchange `/2.3/search/advanced` results.
    static func parseStackExchangeSearch(_ data: Data) -> [WebSearchResult] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["items"] as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let rawTitle = item["title"] as? String, let link = item["link"] as? String else { return nil }
            let title = decodeEntities(rawTitle)
            var parts: [String] = []
            if let score = item["score"] as? Int { parts.append("score \(score)") }
            if let answers = item["answer_count"] as? Int { parts.append("\(answers) answers") }
            if item["accepted_answer_id"] != nil { parts.append("accepted answer") }
            if let tags = item["tags"] as? [String], !tags.isEmpty { parts.append("tags: " + tags.prefix(5).joined(separator: ", ")) }
            return WebSearchResult(title: title, url: link, snippet: parts.joined(separator: " · "))
        }
    }

    // MARK: - Result quality

    private static let stopwords: Set<String> = [
        "the", "a", "an", "and", "or", "of", "to", "in", "on", "for", "with", "is", "are", "was", "be",
        "how", "what", "why", "when", "where", "which", "who", "does", "do", "did", "can", "i", "you",
        "it", "its", "this", "that", "by", "from", "at", "as", "vs", "about", "into", "my", "your", "me"
    ]

    static func queryTokens(_ query: String) -> [String] {
        let lowered = query.lowercased()
        let words = lowered.split { !($0.isLetter || $0.isNumber || $0 == "+" || $0 == "#") }
        var seen: Set<String> = []
        return words.map(String.init).filter { token in
            !(token.count < 2 && !(token.first?.isNumber ?? false)) && !stopwords.contains(token) && seen.insert(token).inserted
        }
    }

    /// Fraction of query tokens present in a result's title, snippet or URL (0...1).
    static func relevance(of result: WebSearchResult, tokens: [String]) -> Double {
        guard !tokens.isEmpty else { return 1 }
        let haystack = (result.title + " " + result.snippet + " " + result.url).lowercased()
        let hits = tokens.filter { haystack.contains($0) }.count
        return Double(hits) / Double(tokens.count)
    }

    /// Dead-end or low-signal URLs: auth walls, sign-up flows, tracking redirects.
    static func isLowValueURL(_ raw: String) -> Bool {
        guard let url = URL(string: raw), let host = url.host?.lowercased() else { return true }
        let hostPrefixes = ["login.", "signin.", "accounts.", "auth.", "sso.", "account.", "idp.", "secure.login"]
        if hostPrefixes.contains(where: host.hasPrefix) { return true }
        let blockedHosts = ["login.microsoftonline.com", "accounts.google.com", "appleid.apple.com"]
        if blockedHosts.contains(host) { return true }
        let path = url.path.lowercased()
        let segments = path.split(separator: "/").map(String.init)
        let authSegments: Set<String> = [
            "login", "log-in", "signin", "sign-in", "sign_in", "logon", "sso", "oauth", "oauth2", "authorize",
            "signup", "sign-up", "forgot-password", "reset-password", "saml"
        ]
        if segments.contains(where: { authSegments.contains($0) || $0.hasPrefix("login.") || $0.hasPrefix("signin.") }) {
            return true
        }
        if host.contains("duckduckgo.com") || host.hasSuffix("bing.com") && path.hasPrefix("/ck/") { return true }
        return false
    }

    /// Filters dead-end URLs, irrelevant results and per-domain floods while preserving engine order.
    static func refine(_ results: [WebSearchResult], query: String, limit: Int, minimumRelevance: Double = 0) -> [WebSearchResult] {
        let tokens = queryTokens(query)
        var perDomain: [String: Int] = [:]
        var seen: Set<String> = []
        var kept: [WebSearchResult] = []
        var irrelevant: [WebSearchResult] = []

        for result in results {
            guard !isLowValueURL(result.url) else { continue }
            let normalized = normalizedURLKey(result.url)
            guard seen.insert(normalized).inserted else { continue }
            let domain = result.domain
            guard perDomain[domain, default: 0] < 2 else { continue }
            let score = relevance(of: result, tokens: tokens)
            if score <= minimumRelevance && tokens.count >= 2 && score < 1 {
                irrelevant.append(result)
                continue
            }
            perDomain[domain, default: 0] += 1
            kept.append(result)
        }
        // Never return nothing just because our relevance heuristic was strict.
        if kept.isEmpty && minimumRelevance == 0 { kept = irrelevant }
        return Array(kept.prefix(limit))
    }

    private static func normalizedURLKey(_ raw: String) -> String {
        guard var components = URLComponents(string: raw) else { return raw }
        components.fragment = nil
        components.scheme = "https"
        if let host = components.host?.lowercased() {
            components.host = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        var key = components.string ?? raw
        if key.hasSuffix("/") { key.removeLast() }
        return key
    }

    // MARK: - Page extraction

    static func extractPage(html: String, baseURL: URL) -> ExtractedWebPage {
        WebContentExtractor.extract(html: html, baseURL: baseURL)
    }

    // MARK: - Text helpers

    static func stripTagsAndDecode(_ html: String) -> String {
        collapseWhitespace(HTMLTreeParser.parse(html).textContent)
    }

    static func collapseWhitespace(_ string: String) -> String {
        WebContentExtractor.collapseWhitespace(string)
    }

    static func decodeEntities(_ input: String) -> String {
        HTMLEntities.decode(input)
    }

    static func isHTTPURL(_ value: String) -> Bool {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "http" || scheme == "https") && url.host?.isEmpty == false
    }
}
