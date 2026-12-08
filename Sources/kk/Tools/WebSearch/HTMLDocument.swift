import Foundation

/// A minimal, tolerant HTML DOM node. Built by `HTMLTreeParser`; never shared across threads.
final class HTMLNode {
    enum Kind { case document, element, text }

    let kind: Kind
    /// Lowercased tag name for elements; empty for text/document nodes.
    let tag: String
    var attributes: [String: String]
    var text: String
    var children: [HTMLNode] = []
    weak var parent: HTMLNode?

    /// Cached metrics filled by `computeMetrics()` (non-whitespace character counts).
    var textLength = 0
    var linkTextLength = 0
    var linkCount = 0

    init(kind: Kind, tag: String = "", attributes: [String: String] = [:], text: String = "") {
        self.kind = kind
        self.tag = tag
        self.attributes = attributes
        self.text = text
    }

    func append(_ child: HTMLNode) {
        child.parent = self
        children.append(child)
    }

    func attr(_ name: String) -> String? { attributes[name] }

    var classTokens: [Substring] {
        guard let cls = attributes["class"], !cls.isEmpty else { return [] }
        return cls.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" })
    }

    func hasClass(_ name: String) -> Bool {
        classTokens.contains { $0 == name }
    }

    var isElement: Bool { kind == .element }

    /// Raw concatenated text of all descendant text nodes.
    var textContent: String {
        if kind == .text { return text }
        var out = ""
        appendText(into: &out)
        return out
    }

    private func appendText(into out: inout String) {
        for child in children {
            if child.kind == .text {
                out += child.text
            } else {
                child.appendText(into: &out)
            }
        }
    }

    /// Depth-first search for the first descendant element satisfying `predicate`.
    func first(where predicate: (HTMLNode) -> Bool) -> HTMLNode? {
        for child in children where child.kind == .element {
            if predicate(child) { return child }
            if let found = child.first(where: predicate) { return found }
        }
        return nil
    }

    /// All descendant elements satisfying `predicate` (document order).
    func all(where predicate: (HTMLNode) -> Bool) -> [HTMLNode] {
        var out: [HTMLNode] = []
        collect(where: predicate, into: &out)
        return out
    }

    private func collect(where predicate: (HTMLNode) -> Bool, into out: inout [HTMLNode]) {
        for child in children where child.kind == .element {
            if predicate(child) { out.append(child) }
            child.collect(where: predicate, into: &out)
        }
    }

    func first(tag name: String) -> HTMLNode? { first { $0.tag == name } }

    func hasAncestor(where predicate: (HTMLNode) -> Bool) -> Bool {
        var node = parent
        while let current = node {
            if predicate(current) { return true }
            node = current.parent
        }
        return false
    }

    func removeChildren(where predicate: (HTMLNode) -> Bool) {
        children.removeAll(where: predicate)
    }

    /// Recomputes `textLength`, `linkTextLength` and `linkCount` for this subtree.
    @discardableResult
    func computeMetrics() -> (Int, Int, Int) {
        if kind == .text {
            var count = 0
            for byte in text.utf8 where byte > 0x20 { count += 1 }
            textLength = count
            linkTextLength = 0
            linkCount = 0
            return (count, 0, 0)
        }
        var total = 0, linkTotal = 0, links = 0
        for child in children {
            let (t, l, c) = child.computeMetrics()
            total += t
            linkTotal += l
            links += c
        }
        if tag == "a" {
            linkTotal = total
            links += 1
        }
        textLength = total
        linkTextLength = linkTotal
        linkCount = links
        return (total, linkTotal, links)
    }

    var linkDensity: Double {
        textLength == 0 ? 0 : Double(linkTextLength) / Double(textLength)
    }
}

/// Tolerant single-pass HTML tokenizer + tree builder (subset of the WHATWG algorithm).
/// Handles void/raw-text elements, implicit closes for p/li/td/tr/option/dt/dd, comments,
/// unquoted attributes and stray end tags. Never throws; always returns a document node.
enum HTMLTreeParser {
    static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta",
        "param", "source", "track", "wbr", "keygen", "command"
    ]
    /// Elements whose content is not parsed as markup.
    static let rawTextElements: Set<String> = [
        "script", "style", "xmp", "iframe", "noembed", "noframes", "noscript", "textarea", "title", "plaintext"
    ]
    /// Raw text elements whose content still has entities decoded.
    static let escapableRawText: Set<String> = ["textarea", "title"]

    private static let closesParagraph: Set<String> = [
        "address", "article", "aside", "blockquote", "details", "dialog", "div", "dl", "fieldset",
        "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header",
        "hgroup", "hr", "main", "menu", "nav", "ol", "p", "pre", "section", "table", "ul", "li"
    ]
    private static let maxDepth = 220

    static func parse(_ html: String) -> HTMLNode {
        let bytes = Array(html.utf8)
        let document = HTMLNode(kind: .document)
        var stack: [HTMLNode] = [document]
        let n = bytes.count
        var i = 0
        var textStart = 0

        func flushText(upTo end: Int) {
            guard end > textStart else { return }
            let raw = String(decoding: bytes[textStart..<end], as: UTF8.self)
            appendText(raw, decode: true, to: stack.last!)
        }

        while i < n {
            guard bytes[i] == 0x3C /* < */, i + 1 < n else {
                i += 1
                continue
            }
            let next = bytes[i + 1]

            // Comment / doctype / processing instruction.
            if next == 0x21 /* ! */ || next == 0x3F /* ? */ {
                flushText(upTo: i)
                if next == 0x21, i + 3 < n, bytes[i + 2] == 0x2D, bytes[i + 3] == 0x2D {
                    i = indexAfter(sequence: [0x2D, 0x2D, 0x3E], in: bytes, from: i + 4) ?? n
                } else {
                    i = indexAfter(byte: 0x3E, in: bytes, from: i + 2) ?? n
                }
                textStart = i
                continue
            }

            // End tag.
            if next == 0x2F /* / */ {
                flushText(upTo: i)
                var j = i + 2
                let nameStart = j
                while j < n, isTagNameByte(bytes[j]) { j += 1 }
                let name = lowercasedString(bytes[nameStart..<j])
                i = indexAfter(byte: 0x3E, in: bytes, from: j) ?? n
                textStart = i
                if !name.isEmpty {
                    handleEndTag(name, stack: &stack)
                }
                continue
            }

            // Start tag.
            guard isASCIIAlpha(next) else {
                i += 1
                continue
            }
            flushText(upTo: i)
            var j = i + 1
            let nameStart = j
            while j < n, isTagNameByte(bytes[j]) { j += 1 }
            let name = lowercasedString(bytes[nameStart..<j])
            var attributes: [String: String] = [:]
            var selfClosing = false

            // Attributes.
            attrLoop: while j < n {
                while j < n, isSpace(bytes[j]) { j += 1 }
                guard j < n else { break }
                switch bytes[j] {
                case 0x3E: // >
                    j += 1
                    break attrLoop
                case 0x2F: // /
                    if j + 1 < n, bytes[j + 1] == 0x3E { selfClosing = true }
                    j += 1
                    continue attrLoop
                default:
                    break
                }
                let attrStart = j
                while j < n, !isSpace(bytes[j]), bytes[j] != 0x3D, bytes[j] != 0x3E, !(bytes[j] == 0x2F && j + 1 < n && bytes[j + 1] == 0x3E) {
                    j += 1
                }
                let attrName = lowercasedString(bytes[attrStart..<j])
                while j < n, isSpace(bytes[j]) { j += 1 }
                var value = ""
                if j < n, bytes[j] == 0x3D /* = */ {
                    j += 1
                    while j < n, isSpace(bytes[j]) { j += 1 }
                    if j < n, bytes[j] == 0x22 || bytes[j] == 0x27 {
                        let quote = bytes[j]
                        let valueStart = j + 1
                        var k = valueStart
                        while k < n, bytes[k] != quote { k += 1 }
                        value = String(decoding: bytes[valueStart..<min(k, n)], as: UTF8.self)
                        j = min(k + 1, n)
                    } else {
                        let valueStart = j
                        while j < n, !isSpace(bytes[j]), bytes[j] != 0x3E { j += 1 }
                        value = String(decoding: bytes[valueStart..<j], as: UTF8.self)
                    }
                }
                if !attrName.isEmpty, attributes[attrName] == nil {
                    attributes[attrName] = HTMLEntities.decode(value)
                }
                if attrStart == j { j += 1 } // safety: always make progress
            }
            i = j
            textStart = i

            let element = HTMLNode(kind: .element, tag: name, attributes: attributes)
            applyImplicitCloses(for: name, stack: &stack)
            stack.last!.append(element)

            if rawTextElements.contains(name) && !selfClosing {
                let end = findRawTextEnd(tag: name, in: bytes, from: i)
                if end.contentEnd > i {
                    let raw = String(decoding: bytes[i..<end.contentEnd], as: UTF8.self)
                    element.append(HTMLNode(kind: .text, text: escapableRawText.contains(name) ? HTMLEntities.decode(raw) : raw))
                }
                i = end.resume
                textStart = i
                continue
            }

            if !voidElements.contains(name) && !selfClosing && stack.count < maxDepth {
                stack.append(element)
            }
        }
        flushText(upTo: n)
        return document
    }

    private static func appendText(_ raw: String, decode: Bool, to parent: HTMLNode) {
        let isWhitespace = raw.utf8.allSatisfy { $0 <= 0x20 }
        if isWhitespace && isInsidePreformatted(parent) {
            // Whitespace between highlighted spans is significant inside <pre>.
            parent.append(HTMLNode(kind: .text, text: raw))
            return
        }
        if isWhitespace {
            // Collapse runs of whitespace-only nodes; they only matter as inline separators.
            if let last = parent.children.last, last.kind == .text, last.text.utf8.allSatisfy({ $0 <= 0x20 }) {
                return
            }
            if ["table", "tbody", "thead", "tfoot", "tr", "ul", "ol", "dl", "select"].contains(parent.tag) {
                return
            }
            parent.append(HTMLNode(kind: .text, text: " "))
            return
        }
        parent.append(HTMLNode(kind: .text, text: decode ? HTMLEntities.decode(raw) : raw))
    }

    private static func isInsidePreformatted(_ node: HTMLNode) -> Bool {
        var current: HTMLNode? = node
        while let element = current {
            if element.tag == "pre" || element.tag == "listing" || element.tag == "textarea" { return true }
            current = element.parent
        }
        return false
    }

    private static func handleEndTag(_ name: String, stack: inout [HTMLNode]) {
        if name == "br" {
            stack.last!.append(HTMLNode(kind: .element, tag: "br"))
            return
        }
        guard stack.count > 1 else { return }
        var idx = stack.count - 1
        while idx > 0 {
            if stack[idx].tag == name {
                stack.removeSubrange(idx...)
                return
            }
            idx -= 1
        }
    }

    private static func applyImplicitCloses(for name: String, stack: inout [HTMLNode]) {
        switch name {
        case "li":
            closeNearest(["li"], boundaries: ["ul", "ol", "menu", "table"], stack: &stack)
        case "dt", "dd":
            closeNearest(["dt", "dd"], boundaries: ["dl", "table"], stack: &stack)
        case "tr":
            closeNearest(["tr"], boundaries: ["table", "tbody", "thead", "tfoot"], stack: &stack)
        case "td", "th":
            closeNearest(["td", "th"], boundaries: ["tr", "table"], stack: &stack)
        case "tbody", "thead", "tfoot":
            closeNearest(["tbody", "thead", "tfoot"], boundaries: ["table"], stack: &stack)
        case "option":
            closeNearest(["option"], boundaries: ["select", "datalist"], stack: &stack)
        default:
            break
        }
        if closesParagraph.contains(name) {
            closeNearest(["p"], boundaries: ["table", "td", "th", "button", "div", "section", "article", "li"], stack: &stack)
        }
    }

    private static func closeNearest(_ targets: Set<String>, boundaries: Set<String>, stack: inout [HTMLNode]) {
        var idx = stack.count - 1
        while idx > 0 {
            let tag = stack[idx].tag
            if targets.contains(tag) {
                stack.removeSubrange(idx...)
                return
            }
            if boundaries.contains(tag) { return }
            idx -= 1
        }
    }

    private static func findRawTextEnd(tag: String, in bytes: [UInt8], from start: Int) -> (contentEnd: Int, resume: Int) {
        let tagBytes = Array(tag.utf8)
        let n = bytes.count
        var i = start
        while i + 1 < n {
            if bytes[i] == 0x3C, bytes[i + 1] == 0x2F, i + 2 + tagBytes.count <= n {
                var matches = true
                for (offset, b) in tagBytes.enumerated() where toLower(bytes[i + 2 + offset]) != b {
                    matches = false
                    break
                }
                if matches {
                    let after = i + 2 + tagBytes.count
                    if after >= n || !isTagNameByte(bytes[after]) {
                        let resume = indexAfter(byte: 0x3E, in: bytes, from: after) ?? n
                        return (i, resume)
                    }
                }
            }
            i += 1
        }
        return (n, n)
    }

    // MARK: Byte helpers

    @inline(__always) private static func isASCIIAlpha(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }

    @inline(__always) private static func isTagNameByte(_ b: UInt8) -> Bool {
        !isSpace(b) && b != 0x3E && b != 0x2F && b != 0x3C && b != 0x3D
    }

    @inline(__always) private static func isSpace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x0A || b == 0x09 || b == 0x0D || b == 0x0C
    }

    @inline(__always) private static func toLower(_ b: UInt8) -> UInt8 {
        (b >= 0x41 && b <= 0x5A) ? b + 32 : b
    }

    private static func lowercasedString(_ slice: ArraySlice<UInt8>) -> String {
        String(decoding: slice.map(toLower), as: UTF8.self)
    }

    private static func indexAfter(byte: UInt8, in bytes: [UInt8], from start: Int) -> Int? {
        var i = start
        while i < bytes.count {
            if bytes[i] == byte { return i + 1 }
            i += 1
        }
        return nil
    }

    private static func indexAfter(sequence: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
        guard !sequence.isEmpty, bytes.count >= sequence.count else { return nil }
        var i = start
        let last = bytes.count - sequence.count
        while i <= last {
            if bytes[i] == sequence[0] {
                var ok = true
                for k in 1..<sequence.count where bytes[i + k] != sequence[k] {
                    ok = false
                    break
                }
                if ok { return i + sequence.count }
            }
            i += 1
        }
        return nil
    }
}

/// HTML character reference decoding (numeric + common named entities).
enum HTMLEntities {
    static func decode(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var output = ""
        output.reserveCapacity(input.utf8.count)
        var index = input.startIndex

        while index < input.endIndex {
            let ch = input[index]
            if ch == "&" {
                // Look ahead up to 32 chars for a terminating ';'.
                var end = input.index(after: index)
                var steps = 0
                while end < input.endIndex, steps < 32, input[end] != ";", input[end] != "&", !input[end].isWhitespace {
                    end = input.index(after: end)
                    steps += 1
                }
                if end < input.endIndex, input[end] == ";" {
                    let entity = String(input[input.index(after: index)..<end])
                    if let decoded = decodeSingle(entity) {
                        output += decoded
                        index = input.index(after: end)
                        continue
                    }
                }
            }
            output.append(ch)
            index = input.index(after: index)
        }
        return output
    }

    private static func decodeSingle(_ entity: String) -> String? {
        if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
            guard let code = UInt32(entity.dropFirst(2), radix: 16) else { return nil }
            return scalarString(code)
        }
        if entity.hasPrefix("#") {
            guard let code = UInt32(entity.dropFirst(1), radix: 10) else { return nil }
            return scalarString(code)
        }
        return named[entity] ?? named[entity.lowercased()]
    }

    private static func scalarString(_ code: UInt32) -> String? {
        if code == 0 { return nil }
        // Windows-1252 C1 remaps commonly found in the wild.
        let remapped: UInt32
        switch code {
        case 0x80: remapped = 0x20AC
        case 0x91: remapped = 0x2018
        case 0x92: remapped = 0x2019
        case 0x93: remapped = 0x201C
        case 0x94: remapped = 0x201D
        case 0x96: remapped = 0x2013
        case 0x97: remapped = 0x2014
        case 0x85: remapped = 0x2026
        default: remapped = code
        }
        guard let scalar = UnicodeScalar(remapped) else { return nil }
        return String(Character(scalar))
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "ensp": " ", "emsp": " ", "thinsp": " ", "zwnj": "", "zwj": "", "shy": "",
        "ndash": "–", "mdash": "—", "lsquo": "‘", "rsquo": "’", "sbquo": "‚",
        "ldquo": "“", "rdquo": "”", "bdquo": "„", "hellip": "…", "bull": "•",
        "middot": "·", "prime": "′", "Prime": "″", "copy": "©", "reg": "®",
        "trade": "™", "times": "×", "divide": "÷", "plusmn": "±", "minus": "−",
        "deg": "°", "micro": "µ", "para": "¶", "sect": "§", "euro": "€",
        "pound": "£", "yen": "¥", "cent": "¢", "curren": "¤", "laquo": "«",
        "raquo": "»", "lsaquo": "‹", "rsaquo": "›", "rarr": "→", "larr": "←",
        "uarr": "↑", "darr": "↓", "harr": "↔", "rArr": "⇒", "lArr": "⇐", "hArr": "⇔",
        "le": "≤", "ge": "≥", "ne": "≠", "asymp": "≈", "equiv": "≡", "infin": "∞",
        "sum": "∑", "prod": "∏", "radic": "√", "part": "∂", "int": "∫", "nabla": "∇",
        "isin": "∈", "notin": "∉", "sub": "⊂", "sup": "⊃", "cap": "∩", "cup": "∪",
        "forall": "∀", "exist": "∃", "empty": "∅", "and": "∧", "or": "∨", "not": "¬",
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε",
        "zeta": "ζ", "eta": "η", "theta": "θ", "iota": "ι", "kappa": "κ",
        "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "omicron": "ο", "pi": "π",
        "rho": "ρ", "sigma": "σ", "sigmaf": "ς", "tau": "τ", "upsilon": "υ", "phi": "φ",
        "chi": "χ", "psi": "ψ", "omega": "ω", "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ",
        "Lambda": "Λ", "Pi": "Π", "Sigma": "Σ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "frac12": "½", "frac14": "¼", "frac34": "¾", "sup1": "¹", "sup2": "²", "sup3": "³",
        "iexcl": "¡", "iquest": "¿", "ordf": "ª", "ordm": "º", "dagger": "†", "Dagger": "‡",
        "permil": "‰", "loz": "◊", "spades": "♠", "clubs": "♣", "hearts": "♥", "diams": "♦",
        "check": "✓", "star": "☆", "starf": "★",
        "agrave": "à", "aacute": "á", "acirc": "â", "atilde": "ã", "auml": "ä", "aring": "å",
        "aelig": "æ", "ccedil": "ç", "egrave": "è", "eacute": "é", "ecirc": "ê", "euml": "ë",
        "igrave": "ì", "iacute": "í", "icirc": "î", "iuml": "ï", "ntilde": "ñ", "ograve": "ò",
        "oacute": "ó", "ocirc": "ô", "otilde": "õ", "ouml": "ö", "oslash": "ø", "ugrave": "ù",
        "uacute": "ú", "ucirc": "û", "uuml": "ü", "yacute": "ý", "yuml": "ÿ", "szlig": "ß",
        "Agrave": "À", "Aacute": "Á", "Acirc": "Â", "Atilde": "Ã", "Auml": "Ä", "Aring": "Å",
        "AElig": "Æ", "Ccedil": "Ç", "Egrave": "È", "Eacute": "É", "Ecirc": "Ê", "Euml": "Ë",
        "Iacute": "Í", "Ntilde": "Ñ", "Oacute": "Ó", "Ouml": "Ö", "Oslash": "Ø", "Uacute": "Ú",
        "Uuml": "Ü", "eth": "ð", "thorn": "þ"
    ]
}
