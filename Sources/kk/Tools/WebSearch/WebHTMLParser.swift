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

/// Fast, zero-dependency HTML/RSS parser and readable text extractor tuned for LLM tool use.
enum WebHTMLParser {

    // MARK: - Search engine parsers

    /// Parses DuckDuckGo's HTML endpoint (`https://html.duckduckgo.com/html/`).
    static func parseDuckDuckGoHTML(_ html: String, maxResults: Int) -> [WebSearchResult] {
        guard maxResults > 0 else { return [] }
        // Split on result blocks; skip sponsored ad blocks (`result--ad`).
        let blockPattern = #"<div[^>]*class="[^"]*\bresult\b[^"]*"[^>]*>([\s\S]*?)(?=<div[^>]*class="[^"]*\bresult\b|\Z)"#
        guard let blockRegex = try? NSRegularExpression(pattern: blockPattern, options: [.caseInsensitive]) else {
            return []
        }
        let nsHTML = html as NSString
        let matches = blockRegex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))

        var results: [WebSearchResult] = []
        var seenURLs: Set<String> = []

        for match in matches {
            let fullMatch = nsHTML.substring(with: match.range)
            if fullMatch.localizedCaseInsensitiveContains("result--ad") ||
               fullMatch.localizedCaseInsensitiveContains("badge--ad") {
                continue
            }
            guard let link = firstLinkWithClass(in: fullMatch, className: "result__a") else { continue }
            let resolvedURL = unwrapDuckDuckGoURL(link.href)
            guard !resolvedURL.isEmpty,
                  !resolvedURL.contains("duckduckgo.com/y.js"),
                  isHTTPURL(resolvedURL),
                  seenURLs.insert(resolvedURL).inserted else { continue }

            let title = collapseWhitespace(stripTagsAndDecode(link.innerHTML))
            guard !title.isEmpty else { continue }

            let snippetRaw = firstElementWithClass(in: fullMatch, className: "result__snippet") ?? ""
            let snippet = collapseWhitespace(stripTagsAndDecode(snippetRaw))
            results.append(WebSearchResult(title: title, url: resolvedURL, snippet: snippet))
            if results.count >= maxResults { break }
        }
        return results
    }

    /// Parses DuckDuckGo's Lite endpoint (`https://lite.duckduckgo.com/lite/`).
    static func parseDuckDuckGoLite(_ html: String, maxResults: Int) -> [WebSearchResult] {
        guard maxResults > 0 else { return [] }
        let linkPattern = #"<a[^>]*class=['"][^'"]*\bresult-link\b[^'"]*['"][^>]*href=['"]([^'"]+)['"][^>]*>([\s\S]*?)</a>"#
        let altLinkPattern = #"<a[^>]*href=['"]([^'"]+)['"][^>]*class=['"][^'"]*\bresult-link\b[^'"]*['"][^>]*>([\s\S]*?)</a>"#
        let snippetPattern = #"<td[^>]*class=['"][^'"]*\bresult-snippet\b[^'"]*['"][^>]*>([\s\S]*?)</td>"#

        let nsHTML = html as NSString
        let fullRange = NSRange(location: 0, length: nsHTML.length)
        var linkMatches: [(range: NSRange, href: String, title: String)] = []

        for pattern in [linkPattern, altLinkPattern] {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            for m in regex.matches(in: html, range: fullRange) where m.numberOfRanges >= 3 {
                let href = decodeEntities(nsHTML.substring(with: m.range(at: 1)))
                let inner = nsHTML.substring(with: m.range(at: 2))
                linkMatches.append((m.range, href, inner))
            }
        }
        linkMatches.sort { $0.range.location < $1.range.location }

        var snippetMatches: [(location: Int, text: String)] = []
        if let snippetRegex = try? NSRegularExpression(pattern: snippetPattern, options: [.caseInsensitive]) {
            for m in snippetRegex.matches(in: html, range: fullRange) where m.numberOfRanges >= 2 {
                snippetMatches.append((m.range.location, nsHTML.substring(with: m.range(at: 1))))
            }
        }

        var results: [WebSearchResult] = []
        var seenURLs: Set<String> = []
        for (idx, item) in linkMatches.enumerated() {
            let resolvedURL = unwrapDuckDuckGoURL(item.href)
            guard !resolvedURL.isEmpty,
                  !resolvedURL.contains("duckduckgo.com/y.js"),
                  isHTTPURL(resolvedURL),
                  seenURLs.insert(resolvedURL).inserted else { continue }

            let title = collapseWhitespace(stripTagsAndDecode(item.title))
            guard !title.isEmpty else { continue }

            let nextLinkLoc = idx + 1 < linkMatches.count ? linkMatches[idx + 1].range.location : nsHTML.length
            let snippetHTML = snippetMatches.first { $0.location > item.range.location && $0.location < nextLinkLoc }?.text ?? ""
            let snippet = collapseWhitespace(stripTagsAndDecode(snippetHTML))
            results.append(WebSearchResult(title: title, url: resolvedURL, snippet: snippet))
            if results.count >= maxResults { break }
        }
        return results
    }

    /// Parses Bing RSS (`https://www.bing.com/search?format=rss&q=...`).
    static func parseBingRSS(_ xml: String, maxResults: Int) -> [WebSearchResult] {
        guard maxResults > 0 else { return [] }
        let itemPattern = #"<item>([\s\S]*?)</item>"#
        guard let itemRegex = try? NSRegularExpression(pattern: itemPattern, options: [.caseInsensitive]) else {
            return []
        }
        let nsXML = xml as NSString
        let matches = itemRegex.matches(in: xml, range: NSRange(location: 0, length: nsXML.length))

        var results: [WebSearchResult] = []
        var seenURLs: Set<String> = []
        for match in matches where match.numberOfRanges >= 2 {
            let block = nsXML.substring(with: match.range(at: 1))
            guard let rawTitle = firstXMLTag("title", in: block),
                  let rawLink = firstXMLTag("link", in: block) else { continue }
            let url = decodeEntities(stripCDATA(rawLink)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard isHTTPURL(url), seenURLs.insert(url).inserted else { continue }
            let title = collapseWhitespace(stripTagsAndDecode(stripCDATA(rawTitle)))
            guard !title.isEmpty else { continue }
            let rawDesc = firstXMLTag("description", in: block) ?? ""
            let snippet = collapseWhitespace(stripTagsAndDecode(stripCDATA(rawDesc)))
            results.append(WebSearchResult(title: title, url: url, snippet: snippet))
            if results.count >= maxResults { break }
        }
        return results
    }

    /// Detects obvious bot-challenge / interstitial pages so the search tool can fall back cleanly.
    static func looksLikeChallengePage(_ html: String) -> Bool {
        let lowered = html.lowercased()
        let markers = [
            "anomaly-modal",
            "bots use duckduckgo",
            "please complete the following challenge",
            "cf-browser-verification",
            "g-recaptcha",
            "h-captcha",
            "cf-turnstile"
        ]
        return markers.contains(where: lowered.contains)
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

    // MARK: - Readable page extraction

    static func extractPage(html: String, baseURL: URL) -> ExtractedWebPage {
        let title = collapseWhitespace(stripTagsAndDecode(firstTagContent("title", in: html) ?? ""))
        let description = collapseWhitespace(decodeEntities(metaDescription(in: html) ?? ""))

        // Remove non-content elements first.
        var cleaned = removeBlocks(
            from: html,
            tags: ["script", "style", "noscript", "svg", "template", "iframe", "canvas", "object", "embed"]
        )
        cleaned = replacingRegex(#"<!--[\s\S]*?-->"#, in: cleaned, with: " ")

        // Prefer <main> or <article> when substantial.
        let mainCandidate = firstTagContent("main", in: cleaned) ?? firstTagContent("article", in: cleaned)
        var bodyHTML: String
        if let candidate = mainCandidate,
           collapseWhitespace(stripTagsAndDecode(candidate)).count >= 200 {
            bodyHTML = candidate
        } else {
            bodyHTML = firstTagContent("body", in: cleaned) ?? cleaned
            bodyHTML = removeBlocks(from: bodyHTML, tags: ["nav", "footer", "aside"])
        }

        let links = extractLinks(from: bodyHTML, baseURL: baseURL, maxLinks: 20)
        let readableText = htmlToReadableText(bodyHTML)

        return ExtractedWebPage(
            title: title,
            description: description,
            url: baseURL.absoluteString,
            text: readableText,
            links: links
        )
    }

    static func htmlToReadableText(_ html: String) -> String {
        var text = html

        // Preserve heading hierarchy cleanly.
        for level in 1...4 {
            let prefix = "\n\n" + String(repeating: "#", count: level) + " "
            text = replacingRegex(#"<h\#(level)\b[^>]*>"#, in: text, with: prefix)
            text = replacingRegex(#"</h\#(level)>"#, in: text, with: "\n\n")
        }
        text = replacingRegex(#"<h[56]\b[^>]*>"#, in: text, with: "\n\n#### ")
        text = replacingRegex(#"</h[56]>"#, in: text, with: "\n\n")

        // Code blocks & preformatted text.
        text = replacingRegex(#"<pre\b[^>]*>"#, in: text, with: "\n```\n")
        text = replacingRegex(#"</pre>"#, in: text, with: "\n```\n")

        // Lists, tables, line breaks, and block separators.
        text = replacingRegex(#"<li\b[^>]*>"#, in: text, with: "\n- ")
        text = replacingRegex(#"<br\s*/?>"#, in: text, with: "\n")
        text = replacingRegex(#"<hr\s*/?>"#, in: text, with: "\n---\n")
        text = replacingRegex(#"</(p|div|section|article|blockquote|ul|ol|dl|tr|header|figcaption|dt|dd)>"#, in: text, with: "\n")
        text = replacingRegex(#"<(p|blockquote|tr)\b[^>]*>"#, in: text, with: "\n")
        text = replacingRegex(#"</(td|th)>"#, in: text, with: " | ")

        // Strip remaining tags and decode entities.
        text = replacingRegex(#"<[^>]+>"#, in: text, with: "")
        text = decodeEntities(text)

        // Normalize lines while preserving paragraph breaks.
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var normalized: [String] = []
        var blankRun = 0
        for rawLine in lines {
            let compact = rawLine
                .replacingOccurrences(of: "[ \\t\\u{00A0}]+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if compact.isEmpty {
                blankRun += 1
                if blankRun <= 1 && !normalized.isEmpty {
                    normalized.append("")
                }
            } else {
                blankRun = 0
                normalized.append(compact)
            }
        }
        while normalized.last == "" { normalized.removeLast() }
        return normalized.joined(separator: "\n")
    }

    static func extractLinks(from html: String, baseURL: URL, maxLinks: Int) -> [WebPageLink] {
        let pattern = #"<a\b[^>]*href=['"]([^'"]+)['"][^>]*>([\s\S]*?)</a>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let nsHTML = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
        var links: [WebPageLink] = []
        var seen: Set<String> = [baseURL.absoluteString]

        for match in matches where match.numberOfRanges >= 3 {
            let rawHref = decodeEntities(nsHTML.substring(with: match.range(at: 1))).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawHref.isEmpty,
                  !rawHref.hasPrefix("#"),
                  !rawHref.lowercased().hasPrefix("javascript:"),
                  !rawHref.lowercased().hasPrefix("mailto:"),
                  !rawHref.lowercased().hasPrefix("tel:") else { continue }
            guard let resolved = URL(string: rawHref, relativeTo: baseURL)?.absoluteURL,
                  let scheme = resolved.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { continue }
            let absolute = resolved.absoluteString
            guard seen.insert(absolute).inserted else { continue }
            let label = collapseWhitespace(stripTagsAndDecode(nsHTML.substring(with: match.range(at: 2))))
            guard label.count >= 3 else { continue }
            let trimmedLabel = label.count > 90 ? String(label.prefix(87)) + "…" : label
            links.append(WebPageLink(text: trimmedLabel, url: absolute))
            if links.count >= maxLinks { break }
        }
        return links
    }

    // MARK: - Entity & tag helpers

    static func stripTagsAndDecode(_ html: String) -> String {
        decodeEntities(replacingRegex(#"<[^>]+>"#, in: html, with: " "))
    }

    static func collapseWhitespace(_ string: String) -> String {
        string
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var output = ""
        output.reserveCapacity(input.count)
        var index = input.startIndex

        while index < input.endIndex {
            if input[index] == "&", let semi = input[index...].firstIndex(of: ";") {
                let entity = String(input[input.index(after: index)..<semi])
                if let decoded = decodeSingleEntity(entity) {
                    output.append(decoded)
                    index = input.index(after: semi)
                    continue
                }
            }
            output.append(input[index])
            index = input.index(after: index)
        }
        return output
    }

    private static func decodeSingleEntity(_ entity: String) -> String? {
        if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
            let hex = String(entity.dropFirst(2))
            if let code = UInt32(hex, radix: 16), let scalar = UnicodeScalar(code) {
                return String(scalar)
            }
            return nil
        }
        if entity.hasPrefix("#") {
            let dec = String(entity.dropFirst(1))
            if let code = UInt32(dec, radix: 10), let scalar = UnicodeScalar(code) {
                return String(scalar)
            }
            return nil
        }
        return namedEntities[entity]
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "nbsp": " ", "ndash": "–", "mdash": "—", "lsquo": "‘", "rsquo": "’",
        "ldquo": "“", "rdquo": "”", "hellip": "…", "bull": "•", "middot": "·",
        "copy": "©", "reg": "®", "trade": "™", "times": "×", "divide": "÷",
        "plusmn": "±", "deg": "°", "euro": "€", "pound": "£", "yen": "¥",
        "cent": "¢", "laquo": "«", "raquo": "»", "rarr": "→", "larr": "←"
    ]

    private static func isHTTPURL(_ value: String) -> Bool {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "http" || scheme == "https") && url.host?.isEmpty == false
    }

    private static func firstLinkWithClass(in html: String, className: String) -> (href: String, innerHTML: String)? {
        let patterns = [
            #"<a[^>]*class=['"][^'"]*\b\#(className)\b[^'"]*['"][^>]*href=['"]([^'"]+)['"][^>]*>([\s\S]*?)</a>"#,
            #"<a[^>]*href=['"]([^'"]+)['"][^>]*class=['"][^'"]*\b\#(className)\b[^'"]*['"][^>]*>([\s\S]*?)</a>"#
        ]
        let nsHTML = html as NSString
        let range = NSRange(location: 0, length: nsHTML.length)
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: html, range: range),
               match.numberOfRanges >= 3 {
                return (nsHTML.substring(with: match.range(at: 1)), nsHTML.substring(with: match.range(at: 2)))
            }
        }
        return nil
    }

    private static func firstElementWithClass(in html: String, className: String) -> String? {
        let pattern = #"<([a-z0-9]+)[^>]*class=['"][^'"]*\b\#(className)\b[^'"]*['"][^>]*>([\s\S]*?)</\1>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let nsHTML = html as NSString
        guard let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: nsHTML.length)),
              match.numberOfRanges >= 3 else { return nil }
        return nsHTML.substring(with: match.range(at: 2))
    }

    private static func firstTagContent(_ tag: String, in html: String) -> String? {
        let pattern = #"<\#(tag)\b[^>]*>([\s\S]*?)</\#(tag)>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let nsHTML = html as NSString
        guard let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: nsHTML.length)),
              match.numberOfRanges >= 2 else { return nil }
        return nsHTML.substring(with: match.range(at: 1))
    }

    private static func firstXMLTag(_ tag: String, in xml: String) -> String? {
        firstTagContent(tag, in: xml)
    }

    private static func stripCDATA(_ value: String) -> String {
        var trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<![CDATA[") && trimmed.hasSuffix("]]>") {
            trimmed = String(trimmed.dropFirst(9).dropLast(3))
        }
        return trimmed
    }

    private static func metaDescription(in html: String) -> String? {
        let patterns = [
            #"<meta[^>]*name=['"]description['"][^>]*content=['"]([^'"]+)['"][^>]*>"#,
            #"<meta[^>]*content=['"]([^'"]+)['"][^>]*name=['"]description['"][^>]*>"#,
            #"<meta[^>]*property=['"]og:description['"][^>]*content=['"]([^'"]+)['"][^>]*>"#
        ]
        let nsHTML = html as NSString
        let range = NSRange(location: 0, length: nsHTML.length)
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: html, range: range),
               match.numberOfRanges >= 2 {
                return nsHTML.substring(with: match.range(at: 1))
            }
        }
        return nil
    }

    private static func removeBlocks(from html: String, tags: [String]) -> String {
        var result = html
        for tag in tags {
            result = replacingRegex(#"<\#(tag)\b[^>]*>[\s\S]*?</\#(tag)>"#, in: result, with: " ")
        }
        return result
    }

    private static func replacingRegex(_ pattern: String, in string: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return string
        }
        let range = NSRange(location: 0, length: (string as NSString).length)
        return regex.stringByReplacingMatches(in: string, range: range, withTemplate: template)
    }
}
