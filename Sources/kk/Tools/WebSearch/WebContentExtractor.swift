import Foundation

/// Readability-style main-content extraction on top of `HTMLTreeParser`, rendering to compact
/// Markdown-ish text (headings, lists, tables, fenced code) that LLMs read reliably.
enum WebContentExtractor {

    // MARK: - Public API

    static func extract(html: String, baseURL: URL) -> ExtractedWebPage {
        let document = HTMLTreeParser.parse(html)
        let head = document.first(tag: "head")
        let title = pageTitle(document: document, head: head)
        let description = metaContent(in: head ?? document, names: ["description", "og:description", "twitter:description"]) ?? ""
        let jsonLDBody = jsonLDArticleBody(in: document)

        let body = document.first(tag: "body") ?? document
        pruneHardNoise(body)
        body.computeMetrics()
        let baselineLength = body.textLength

        // Heuristic pruning can occasionally over-delete (e.g. a wrapper with class "has-sidebar").
        // Work on a re-parse when we need to fall back, so the cheap path stays single-pass.
        pruneHeuristicNoise(body)
        body.computeMetrics()

        var root: HTMLNode
        if baselineLength > 0, body.textLength < max(200, baselineLength / 4) {
            let fresh = HTMLTreeParser.parse(html)
            let freshBody = fresh.first(tag: "body") ?? fresh
            pruneHardNoise(freshBody)
            freshBody.computeMetrics()
            root = chooseContentRoot(in: freshBody)
        } else {
            root = chooseContentRoot(in: body)
        }

        var text = render(root)
        if text.count < 200, let jsonLDBody, jsonLDBody.count > text.count {
            text = jsonLDBody
        }

        var links = extractLinks(from: root, baseURL: baseURL, maxLinks: 20)
        if links.count < 5 && root !== body {
            for link in extractLinks(from: body, baseURL: baseURL, maxLinks: 20) where !links.contains(link) {
                links.append(link)
                if links.count >= 20 { break }
            }
        }

        return ExtractedWebPage(
            title: title,
            description: collapseWhitespace(description),
            url: baseURL.absoluteString,
            text: text,
            links: links
        )
    }

    /// Converts an HTML fragment (e.g. a Stack Exchange post body) to readable Markdown-ish text.
    static func fragmentToText(_ html: String) -> String {
        let document = HTMLTreeParser.parse(html)
        pruneHardNoise(document)
        return render(document)
    }

    // MARK: - Metadata

    private static func pageTitle(document: HTMLNode, head: HTMLNode?) -> String {
        let og = metaContent(in: head ?? document, names: ["og:title", "twitter:title"]).map(collapseWhitespace)
        if let titleNode = (head ?? document).first(tag: "title") {
            let value = collapseWhitespace(titleNode.textContent)
            // Some sites use just the brand ("Medium") as <title>; og:title is more specific.
            if let og, value.count < 16, og.count > value.count { return og }
            if !value.isEmpty { return value }
        }
        if let og, !og.isEmpty { return og }
        if let h1 = document.first(tag: "h1") {
            return collapseWhitespace(h1.textContent)
        }
        return ""
    }

    private static func metaContent(in node: HTMLNode, names: [String]) -> String? {
        let metas = node.all { $0.tag == "meta" }
        for name in names {
            for meta in metas {
                let key = (meta.attr("name") ?? meta.attr("property") ?? "").lowercased()
                if key == name, let content = meta.attr("content"), !content.trimmingCharacters(in: .whitespaces).isEmpty {
                    return content
                }
            }
        }
        return nil
    }

    private static func jsonLDArticleBody(in document: HTMLNode) -> String? {
        let scripts = document.all { $0.tag == "script" && ($0.attr("type") ?? "").lowercased().contains("ld+json") }
        for script in scripts {
            guard let data = script.textContent.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { continue }
            if let body = findArticleBody(json), body.count > 200 {
                return body.replacingOccurrences(of: "\r\n", with: "\n")
            }
        }
        return nil
    }

    private static func findArticleBody(_ value: Any) -> String? {
        if let dict = value as? [String: Any] {
            if let body = dict["articleBody"] as? String { return body }
            for nested in dict.values {
                if let found = findArticleBody(nested) { return found }
            }
        } else if let array = value as? [Any] {
            for nested in array {
                if let found = findArticleBody(nested) { return found }
            }
        }
        return nil
    }

    // MARK: - Pruning

    private static let hardDropTags: Set<String> = [
        "script", "style", "noscript", "template", "svg", "math", "canvas", "iframe", "object", "embed",
        "button", "select", "input", "textarea", "option", "dialog", "link", "meta", "map", "audio",
        "video", "picture", "img", "source", "head", "form-control", "frame", "frameset"
    ]

    private static let dropRoles: Set<String> = [
        "navigation", "banner", "contentinfo", "dialog", "alertdialog", "menu", "menubar",
        "search", "toolbar", "tablist", "tooltip", "complementary"
    ]

    /// Exact class tokens that are always presentation/accessibility noise.
    private static let hardDropClasses: Set<String> = [
        "mw-editsection", "navbox", "catlinks", "noprint", "mw-jump-link", "sr-only",
        "visually-hidden", "visuallyhidden", "screen-reader-text", "screen-reader-only",
        "a11y-hidden", "skip-link", "skip-to-content", "mw-cite-backlink", "reference-accessdate",
        "printfooter", "mw-hidden-catlinks", "is-hidden", "u-hidden", "headerlink", "anchor-link",
        "hash-link", "anchorjs-link", "heading-anchor", "header-anchor", "permalink", "copy-button"
    ]

    /// Words in class/id names that indicate page chrome rather than content.
    private static let noiseWords: Set<String> = [
        "cookie", "cookies", "consent", "gdpr", "newsletter", "subscribe", "subscription", "signup",
        "share", "sharing", "social", "sidebar", "related", "recommended", "recommendations",
        "promo", "promotion", "promoted", "advert", "advertisement", "ad", "ads", "adsbygoogle",
        "sponsor", "sponsored", "popup", "modal", "overlay", "breadcrumb", "breadcrumbs", "footer",
        "navbar", "nav", "navigation", "menu", "toolbar", "banner", "outbrain", "taboola", "disqus",
        "comments", "comment", "paywall", "masthead", "topbar", "toc", "pagination", "pager",
        "widget", "byline-share", "author-bio", "tags", "tag-list"
    ]

    private static func pruneHardNoise(_ node: HTMLNode) {
        node.removeChildren { child in
            guard child.kind == .element else { return false }
            if hardDropTags.contains(child.tag) { return true }
            if child.tag == "sup", child.hasClass("reference") { return true }
            if child.attributes["hidden"] != nil { return true }
            if child.attr("aria-hidden")?.lowercased() == "true" { return true }
            if let role = child.attr("role")?.lowercased(), dropRoles.contains(role) { return true }
            if let style = child.attr("style")?.lowercased().replacingOccurrences(of: " ", with: ""),
               style.contains("display:none") || style.contains("visibility:hidden") {
                return true
            }
            let tokens = child.classTokens
            if tokens.contains(where: { hardDropClasses.contains(String($0)) }) { return true }
            // `hidden`/`d-none` without a responsive override (e.g. Tailwind `hidden md:block`).
            if tokens.contains(where: { $0 == "hidden" || $0 == "d-none" }),
               !tokens.contains(where: { $0.contains(":") || $0.hasPrefix("d-sm-") || $0.hasPrefix("d-md-") || $0.hasPrefix("d-lg-") || $0.hasPrefix("d-xl-") }) {
                return true
            }
            return false
        }
        for child in node.children where child.kind == .element {
            pruneHardNoise(child)
        }
    }

    private static func pruneHeuristicNoise(_ node: HTMLNode) {
        node.removeChildren { child in
            guard child.kind == .element else { return false }
            return isHeuristicNoise(child)
        }
        for child in node.children where child.kind == .element {
            pruneHeuristicNoise(child)
        }
    }

    private static func isHeuristicNoise(_ node: HTMLNode) -> Bool {
        switch node.tag {
        case "body", "main", "article", "html":
            return false
        case "nav":
            return true
        case "footer":
            return !(node.hasAncestor { $0.tag == "article" } && node.linkDensity < 0.3)
        case "aside":
            return node.linkDensity > 0.3 || node.textLength < 40
        case "header":
            let inContent = node.hasAncestor { $0.tag == "article" || $0.tag == "main" }
            if inContent { return node.linkDensity > 0.6 }
            return node.first(tag: "h1") == nil || node.linkDensity > 0.5
        default:
            break
        }

        // Cheap metric checks first; subtree scans only run for candidates.
        let noiseNamed = (node.textLength < 1_200 || node.linkDensity > 0.5) && hasNoiseName(node)
        let linkFarm = ["ul", "ol", "div", "section", "table"].contains(node.tag)
            && node.linkCount >= 4 && node.linkDensity > 0.7 && node.textLength < 3_000
        guard noiseNamed || linkFarm else { return false }
        // Never drop wrappers that hold the page's primary heading or content landmarks.
        let holdsContent = node.first { $0.tag == "h1" || $0.tag == "main" || $0.tag == "article" } != nil
        return !holdsContent
    }

    private static func hasNoiseName(_ node: HTMLNode) -> Bool {
        var names: [Substring] = node.classTokens
        if let id = node.attr("id") { names.append(Substring(id)) }
        for name in names {
            let lowered = name.lowercased()
            for word in lowered.split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == ":" }) where noiseWords.contains(String(word)) {
                return true
            }
        }
        return false
    }

    // MARK: - Content root selection

    private static func chooseContentRoot(in body: HTMLNode) -> HTMLNode {
        let bodyLength = max(body.textLength, 1)

        let articles = body.all { $0.tag == "article" }
        if articles.count == 1, let article = articles.first, article.textLength >= 300,
           Double(article.textLength) >= Double(bodyLength) * 0.35 {
            return article
        }

        if let main = body.first(where: { $0.tag == "main" || $0.attr("role")?.lowercased() == "main" }),
           main.textLength >= 300 {
            return main
        }

        // Readability-lite scoring: paragraphs vote for their parent (full) and grandparent (half).
        var scores: [ObjectIdentifier: (node: HTMLNode, score: Double)] = [:]
        let paragraphs = body.all { ["p", "pre", "td", "blockquote", "li", "dd"].contains($0.tag) }
        for paragraph in paragraphs where paragraph.textLength >= 25 {
            let text = paragraph.textContent
            var score = 1.0
            score += Double(text.filter { $0 == "," || $0 == "，" }.count)
            score += min(Double(paragraph.textLength) / 100.0, 3.0)
            if let parent = paragraph.parent, parent.kind == .element {
                let key = ObjectIdentifier(parent)
                scores[key, default: (parent, 0)].score += score
                if let grand = parent.parent, grand.kind == .element {
                    let gkey = ObjectIdentifier(grand)
                    scores[gkey, default: (grand, 0)].score += score / 2
                }
            }
        }
        let best = scores.values
            .map { ($0.node, $0.score * (1 - $0.node.linkDensity)) }
            .max { $0.1 < $1.1 }?.0

        if let best, Double(best.textLength) >= Double(bodyLength) * 0.5 {
            return best
        }
        return body
    }

    // MARK: - Links

    private static func extractLinks(from root: HTMLNode, baseURL: URL, maxLinks: Int) -> [WebPageLink] {
        var links: [WebPageLink] = []
        var seen: Set<String> = [baseURL.absoluteString]
        for anchor in root.all(where: { $0.tag == "a" }) {
            guard let rawHref = anchor.attr("href")?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawHref.isEmpty, !rawHref.hasPrefix("#") else { continue }
            let lowered = rawHref.lowercased()
            if lowered.hasPrefix("javascript:") || lowered.hasPrefix("mailto:") || lowered.hasPrefix("tel:") { continue }
            guard let resolved = URL(string: rawHref, relativeTo: baseURL)?.absoluteURL,
                  let scheme = resolved.scheme?.lowercased(), scheme == "http" || scheme == "https" else { continue }
            var components = URLComponents(url: resolved, resolvingAgainstBaseURL: false)
            components?.fragment = nil
            let absolute = components?.url?.absoluteString ?? resolved.absoluteString
            guard absolute != baseURL.absoluteString, seen.insert(absolute).inserted else { continue }
            let label = collapseWhitespace(anchor.textContent)
            guard label.count >= 3 else { continue }
            let trimmedLabel = label.count > 90 ? String(label.prefix(87)) + "…" : label
            links.append(WebPageLink(text: trimmedLabel, url: absolute))
            if links.count >= maxLinks { break }
        }
        return links
    }

    // MARK: - Rendering

    private static let blockTags: Set<String> = [
        "div", "section", "article", "main", "header", "footer", "form", "address", "details", "summary",
        "center", "fieldset", "hgroup", "nav", "aside", "figure", "figcaption", "caption", "legend",
        "body", "html", "frameset", "noframes", "search"
    ]
    private static let paragraphTags: Set<String> = ["p", "figure"]

    static func render(_ root: HTMLNode) -> String {
        var builder = TextBuilder()
        renderNode(root, into: &builder)
        builder.newline()
        return builder.finish()
    }

    private static func renderChildren(_ node: HTMLNode, into b: inout TextBuilder) {
        for child in node.children {
            renderNode(child, into: &b)
        }
    }

    private static func renderNode(_ node: HTMLNode, into b: inout TextBuilder) {
        switch node.kind {
        case .text:
            b.appendInline(node.text)
            return
        case .document:
            renderChildren(node, into: &b)
            return
        case .element:
            break
        }

        let tag = node.tag
        switch tag {
        case "script", "style", "noscript", "template", "head", "title":
            return
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let level = Int(String(tag.last!)) ?? 2
            var heading = collapseWhitespace(inlineText(node))
            // Strip permalink glyphs that docs generators append ("Title¶", "Title #").
            while let last = heading.last, ["¶", "#", "§", "🔗", "\u{FE0E}"].contains(String(last)) || last == " " {
                heading.removeLast()
            }
            guard !heading.isEmpty else { return }
            b.blankLine()
            b.emitLine(String(repeating: "#", count: level) + " " + heading)
            b.blankLine()
        case "br":
            b.newline()
        case "hr":
            b.blankLine()
            b.emitLine("---")
            b.blankLine()
        case "pre":
            renderPre(node, into: &b)
        case "code", "kbd", "samp", "tt":
            if node.hasAncestor(where: { $0.tag == "pre" }) {
                renderChildren(node, into: &b)
                return
            }
            let raw = node.textContent
            if raw.contains("\n") && raw.count > 80 {
                renderPre(node, into: &b)
                return
            }
            let code = collapseWhitespace(raw)
            guard !code.isEmpty else { return }
            b.appendInline("`" + code.replacingOccurrences(of: "`", with: "'") + "`", raw: true)
        case "ul", "ol", "menu", "dir":
            b.beginList(ordered: tag == "ol", start: max(-1_000_000, min(1_000_000, Int(node.attr("start") ?? "") ?? 1)))
            renderChildren(node, into: &b)
            b.endList()
        case "li":
            b.beginListItem()
            renderChildren(node, into: &b)
            b.endListItem()
        case "dl":
            b.blankLine()
            renderChildren(node, into: &b)
            b.blankLine()
        case "dt":
            b.newline()
            renderChildren(node, into: &b)
            b.newline()
        case "dd":
            b.newline()
            b.pushPrefix("  ")
            renderChildren(node, into: &b)
            b.newline()
            b.popPrefix()
        case "blockquote":
            b.blankLine()
            b.pushPrefix("> ")
            renderChildren(node, into: &b)
            b.newline()
            b.popPrefix()
            b.blankLine()
        case "table":
            renderTable(node, into: &b)
        case "tr":
            // Stray row outside a table: render cells inline.
            b.newline()
            renderChildren(node, into: &b)
            b.newline()
        case "td", "th":
            renderChildren(node, into: &b)
            b.appendInline(" ")
        default:
            if paragraphTags.contains(tag) {
                b.blankLine()
                renderChildren(node, into: &b)
                b.blankLine()
            } else if blockTags.contains(tag) || tag.contains("-") {
                b.newline()
                renderChildren(node, into: &b)
                b.newline()
            } else {
                renderChildren(node, into: &b)
            }
        }
    }

    private static func renderPre(_ node: HTMLNode, into b: inout TextBuilder) {
        var raw = node.textContent.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\t", with: "    ")
        while raw.hasPrefix("\n") { raw.removeFirst() }
        while let last = raw.last, last.isWhitespace { raw.removeLast() }
        guard !raw.isEmpty else { return }
        let language = codeLanguage(node)
        b.blankLine()
        b.emitLine("```" + language)
        for line in raw.split(separator: "\n", omittingEmptySubsequences: false) {
            b.emitLine(String(line).replacingOccurrences(of: "\u{00A0}", with: " "), allowEmpty: true)
        }
        b.emitLine("```")
        b.blankLine()
    }

    private static func codeLanguage(_ node: HTMLNode) -> String {
        let candidates = [node] + node.all { $0.tag == "code" }.prefix(1)
        for candidate in candidates {
            for token in candidate.classTokens {
                for prefix in ["language-", "lang-", "highlight-source-", "highlight-"] where token.hasPrefix(prefix) {
                    let lang = token.dropFirst(prefix.count)
                    if !lang.isEmpty, lang.count <= 20 { return String(lang) }
                }
            }
            if let lang = candidate.attr("data-lang") ?? candidate.attr("data-language"), lang.count <= 20 {
                return lang
            }
        }
        return ""
    }

    private static func renderTable(_ table: HTMLNode, into b: inout TextBuilder) {
        // Collect rows that belong to this table (not nested tables).
        var rows: [HTMLNode] = []
        func collectRows(_ node: HTMLNode) {
            for child in node.children where child.kind == .element {
                if child.tag == "tr" {
                    rows.append(child)
                } else if child.tag != "table" {
                    collectRows(child)
                }
            }
        }
        collectRows(table)

        let cellRows: [[(text: String, header: Bool)]] = rows.map { row in
            row.children
                .filter { $0.tag == "td" || $0.tag == "th" }
                .map { cell in
                    let text = collapseWhitespace(inlineText(cell)).replacingOccurrences(of: "|", with: "\\|")
                    return (text, cell.tag == "th")
                }
        }
        let columnCount = cellRows.map(\.count).max() ?? 0
        let longestCell = cellRows.flatMap { $0.map(\.text.count) }.max() ?? 0
        let isLayoutTable = columnCount <= 1 || longestCell > 400 || table.first(tag: "table") != nil

        if isLayoutTable {
            b.newline()
            for child in table.children {
                if child.tag == "caption" { continue }
                renderLayoutTableContent(child, into: &b)
            }
            b.newline()
            return
        }

        b.blankLine()
        if let caption = table.first(tag: "caption") {
            let text = collapseWhitespace(caption.textContent)
            if !text.isEmpty { b.emitLine(text) }
        }
        var emittedHeader = false
        for (index, cells) in cellRows.enumerated() where !cells.isEmpty {
            var texts = cells.map(\.text)
            if texts.allSatisfy(\.isEmpty) { continue }
            while texts.count < columnCount { texts.append("") }
            b.emitLine("| " + texts.joined(separator: " | ") + " |")
            if !emittedHeader {
                emittedHeader = true
                if index == 0 || cells.allSatisfy(\.header) {
                    b.emitLine("|" + String(repeating: " --- |", count: columnCount))
                }
            }
        }
        b.blankLine()
    }

    private static func renderLayoutTableContent(_ node: HTMLNode, into b: inout TextBuilder) {
        if node.kind == .element, ["tbody", "thead", "tfoot", "tr"].contains(node.tag) {
            for child in node.children { renderLayoutTableContent(child, into: &b) }
            b.newline()
        } else if node.kind == .element, node.tag == "td" || node.tag == "th" {
            b.newline()
            renderChildren(node, into: &b)
            b.newline()
        } else {
            renderNode(node, into: &b)
        }
    }

    /// Renders a node's content as a single inline string (used for headings and table cells).
    private static func inlineText(_ node: HTMLNode) -> String {
        var builder = TextBuilder()
        renderChildren(node, into: &builder)
        builder.newline()
        return builder.finish().replacingOccurrences(of: "\n", with: " ")
    }

    static func collapseWhitespace(_ string: String) -> String {
        var out = ""
        out.reserveCapacity(string.utf8.count)
        var pendingSpace = false
        for ch in string {
            if ch.isWhitespace || ch == "\u{00A0}" {
                pendingSpace = !out.isEmpty
            } else {
                if pendingSpace { out.append(" ") }
                pendingSpace = false
                out.append(ch)
            }
        }
        return out
    }
}

/// Line-oriented text accumulator with whitespace collapsing, list markers and quote prefixes.
private struct TextBuilder {
    private var lines: [String] = []
    private var current = ""
    private var pendingSpace = false
    private var prefixes: [String] = []
    private var pendingMarker: String?
    private var lists: [(ordered: Bool, counter: Int)] = []

    mutating func appendInline(_ text: String, raw: Bool = false) {
        if raw {
            if pendingSpace && !current.isEmpty { current.append(" ") }
            pendingSpace = false
            current += text
            return
        }
        for ch in text {
            if ch.isWhitespace || ch == "\u{00A0}" {
                if !current.isEmpty { pendingSpace = true }
            } else {
                if pendingSpace { current.append(" ") }
                pendingSpace = false
                current.append(ch)
            }
        }
    }

    mutating func newline() {
        pendingSpace = false
        guard !current.isEmpty else { return }
        lines.append(linePrefix() + current)
        current = ""
    }

    mutating func blankLine() {
        newline()
        // Inside lists, paragraphs only break lines so items stay contiguous.
        guard lists.isEmpty else { return }
        if let last = lines.last, !last.isEmpty {
            lines.append("")
        }
    }

    mutating func emitLine(_ line: String, allowEmpty: Bool = false) {
        newline()
        if line.isEmpty && !allowEmpty { return }
        lines.append(linePrefix() + line)
    }

    mutating func pushPrefix(_ prefix: String) {
        newline()
        prefixes.append(prefix)
    }

    mutating func popPrefix() {
        newline()
        if !prefixes.isEmpty { prefixes.removeLast() }
    }

    mutating func beginList(ordered: Bool, start: Int) {
        if lists.isEmpty { blankLine() } else { newline() }
        lists.append((ordered, start))
    }

    mutating func endList() {
        newline()
        if !lists.isEmpty { lists.removeLast() }
        if lists.isEmpty { blankLine() }
    }

    mutating func beginListItem() {
        newline()
        var marker = "- "
        if var list = lists.last {
            if list.ordered {
                marker = "\(list.counter). "
                list.counter &+= 1
                lists[lists.count - 1] = list
            }
        }
        prefixes.append(String(repeating: " ", count: marker.count))
        pendingMarker = marker
    }

    mutating func endListItem() {
        newline()
        pendingMarker = nil
        if !prefixes.isEmpty { prefixes.removeLast() }
    }

    private mutating func linePrefix() -> String {
        if let marker = pendingMarker {
            pendingMarker = nil
            return prefixes.dropLast().joined() + marker
        }
        return prefixes.joined()
    }

    mutating func finish() -> String {
        newline()
        var output: [String] = []
        output.reserveCapacity(lines.count)
        var inFence = false
        for rawLine in lines {
            var line = rawLine
            while let last = line.last, last == " " { line.removeLast() }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { inFence.toggle() }
            if !inFence {
                // Drop decorative/empty lines and immediate duplicates (responsive layouts repeat text).
                if trimmed == "-" || trimmed == "|" || trimmed == "•" || trimmed == "·" || trimmed == ">" { continue }
                if trimmed.isEmpty {
                    if output.last?.isEmpty ?? true { continue }
                    output.append("")
                    continue
                }
                if let previous = output.last, previous == line, line.count > 2 { continue }
            }
            output.append(line)
        }
        while output.last?.isEmpty == true { output.removeLast() }
        return output.joined(separator: "\n")
    }
}
