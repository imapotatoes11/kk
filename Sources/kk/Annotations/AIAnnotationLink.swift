import Foundation

/// Parses and strips inline Markdown links that point to screen annotations, such as
/// `[Export button](kk-mark:1)` or `[both frames](kk-mark:1,2)`.
enum AIAnnotationLink {
    static let scheme = "kk-mark"
    private static let acceptedSchemes: Set<String> = ["kk-mark", "kk-annotate"]

    /// Extracts ordered, deduplicated mark IDs from a Markdown link destination, or `nil` when the
    /// destination isn't a screen-annotation link.
    static func markIDs(from destination: String) -> [String]? {
        let trimmed = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.firstIndex(of: ":") else { return nil }
        let rawScheme = trimmed[..<colon].lowercased()
        guard acceptedSchemes.contains(rawScheme) else { return nil }
        var body = String(trimmed[trimmed.index(after: colon)...])
        while body.hasPrefix("/") { body.removeFirst() }
        if let decoded = body.removingPercentEncoding { body = decoded }
        var seen: Set<String> = []
        var ids: [String] = []
        let separators = CharacterSet(charactersIn: ",;+").union(.whitespacesAndNewlines)
        for piece in body.components(separatedBy: separators) {
            var token = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            if token.hasPrefix("#") { token.removeFirst() }
            guard !token.isEmpty, seen.insert(token).inserted else { continue }
            ids.append(token)
        }
        return ids.isEmpty ? nil : ids
    }

    static func markIDs(from url: URL) -> [String]? {
        markIDs(from: url.absoluteString)
    }

    static func url(for ids: [String]) -> URL? {
        guard !ids.isEmpty else { return nil }
        let encoded = ids.compactMap { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) }.joined(separator: ",")
        return URL(string: "\(scheme):\(encoded)")
    }

    /// Replaces `[label](kk-mark:...)` links with `label` for copying and width measurement,
    /// leaving fenced code blocks and inline code spans untouched.
    static func strippingLinks(in markdown: String) -> String {
        guard markdown.range(of: "kk-mark:", options: .caseInsensitive) != nil
                || markdown.range(of: "kk-annotate:", options: .caseInsensitive) != nil else {
            return markdown
        }
        var output = ""
        var index = markdown.startIndex
        var fence: (character: Character, count: Int)?

        while index < markdown.endIndex {
            let atLineStart = index == markdown.startIndex || markdown[markdown.index(before: index)] == "\n"
            if atLineStart {
                let lineEnd = markdown[index...].firstIndex(of: "\n").map { markdown.index(after: $0) } ?? markdown.endIndex
                let line = markdown[index..<lineEnd]
                let trimmed = line.drop(while: { $0 == " " })
                let indent = line.count - trimmed.count
                if let character = trimmed.first, character == "`" || character == "~", indent <= 3 {
                    let count = trimmed.prefix(while: { $0 == character }).count
                    if count >= 3 {
                        if let active = fence {
                            if active.character == character, count >= active.count,
                               trimmed.dropFirst(count).allSatisfy(\.isWhitespace) {
                                fence = nil
                            }
                            output += line
                            index = lineEnd
                            continue
                        } else if character == "~" || !trimmed.dropFirst(count).contains("`") {
                            fence = (character, count)
                            output += line
                            index = lineEnd
                            continue
                        }
                    }
                }
                if fence != nil {
                    output += line
                    index = lineEnd
                    continue
                }
            }

            let ch = markdown[index]
            if ch == "`", !isEscaped(markdown, at: index) {
                let run = markdown[index...].prefix(while: { $0 == "`" }).count
                let after = markdown.index(index, offsetBy: run)
                if let close = codeSpanEnd(in: markdown, backticks: run, from: after) {
                    output += markdown[index..<close]
                    index = close
                    continue
                }
            }

            if ch == "[", !isEscaped(markdown, at: index) {
                let isImage = index > markdown.startIndex && markdown[markdown.index(before: index)] == "!" && !isEscaped(markdown, at: markdown.index(before: index))
                if !isImage, let parsed = parseMarkLink(in: markdown, from: index) {
                    output += parsed.label
                    index = parsed.end
                    continue
                }
            }

            output.append(ch)
            index = markdown.index(after: index)
        }
        return output
    }

    private static func parseMarkLink(in text: String, from openBracket: String.Index) -> (label: String, end: String.Index)? {
        var cursor = text.index(after: openBracket)
        var depth = 1
        while cursor < text.endIndex && depth > 0 {
            let ch = text[cursor]
            if ch == "\n" {
                let next = text.index(after: cursor)
                if next < text.endIndex && text[next] == "\n" { return nil }
            }
            if ch == "`", !isEscaped(text, at: cursor) {
                let run = text[cursor...].prefix(while: { $0 == "`" }).count
                let after = text.index(cursor, offsetBy: run)
                if let close = codeSpanEnd(in: text, backticks: run, from: after) {
                    cursor = close
                    continue
                }
            } else if ch == "[", !isEscaped(text, at: cursor) {
                depth += 1
            } else if ch == "]", !isEscaped(text, at: cursor) {
                depth -= 1
                if depth == 0 { break }
            }
            cursor = text.index(after: cursor)
        }
        guard depth == 0 else { return nil }
        let label = String(text[text.index(after: openBracket)..<cursor])
        let afterBracket = text.index(after: cursor)
        guard afterBracket < text.endIndex, text[afterBracket] == "(" else { return nil }

        var destCursor = text.index(after: afterBracket)
        var parenDepth = 1
        while destCursor < text.endIndex && parenDepth > 0 {
            let ch = text[destCursor]
            if ch == "\n" { return nil }
            if ch == "(", !isEscaped(text, at: destCursor) { parenDepth += 1 }
            else if ch == ")", !isEscaped(text, at: destCursor) {
                parenDepth -= 1
                if parenDepth == 0 { break }
            }
            destCursor = text.index(after: destCursor)
        }
        guard parenDepth == 0 else { return nil }
        let destination = String(text[text.index(after: afterBracket)..<destCursor])
        guard markIDs(from: destination) != nil else { return nil }
        return (label, text.index(after: destCursor))
    }

    private static func codeSpanEnd(in text: String, backticks: Int, from start: String.Index) -> String.Index? {
        var cursor = start
        while cursor < text.endIndex {
            if text[cursor...].hasPrefix("\n\n") { return nil }
            if text[cursor] == "`" {
                let run = text[cursor...].prefix(while: { $0 == "`" }).count
                let end = text.index(cursor, offsetBy: run)
                if run == backticks { return end }
                cursor = end
                continue
            }
            cursor = text.index(after: cursor)
        }
        return nil
    }

    private static func isEscaped(_ text: String, at index: String.Index) -> Bool {
        var count = 0
        var cursor = index
        while cursor > text.startIndex {
            cursor = text.index(before: cursor)
            guard text[cursor] == "\\" else { break }
            count += 1
        }
        return !count.isMultiple(of: 2)
    }
}
