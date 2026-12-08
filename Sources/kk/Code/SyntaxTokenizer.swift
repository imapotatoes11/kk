import Foundation

enum SyntaxTokenKind: Sendable, Hashable {
    case keyword, type, function, string, number, comment, attribute, property
    case tag, attributeName, variable, literal, math, operatorSymbol
    case inserted, deleted, meta, interpolation
}

struct SyntaxToken: Equatable, Sendable {
    let kind: SyntaxTokenKind
    /// Offsets in the code's Unicode scalars.
    let range: Range<Int>
}

/// A single forward pass over the code that emits colored ranges; everything else is plain.
/// Incomplete code (while an answer streams) never fails: unterminated strings and comments
/// simply run to the end of their line or the code.
struct SyntaxTokenizer {
    private let s: [Unicode.Scalar]
    private var end: Int
    private(set) var tokens: [SyntaxToken] = []

    static func tokenize(_ code: String, language: SyntaxLanguage) -> [SyntaxToken] {
        var tokenizer = SyntaxTokenizer(Array(code.unicodeScalars))
        tokenizer.run(language)
        return tokenizer.tokens
    }

    private init(_ scalars: [Unicode.Scalar]) {
        s = scalars
        end = scalars.count
    }

    private mutating func run(_ language: SyntaxLanguage) {
        switch language {
        case .mermaid: lexMermaid()
        case .html: lexMarkup(xml: false)
        case .xml: lexMarkup(xml: true)
        case .css: _ = lexCSS(from: 0, scss: false)
        case .scss: _ = lexCSS(from: 0, scss: true)
        case .yaml: lexYAML()
        case .latex: lexLaTeX()
        case .diff: lexDiff()
        default:
            if let grammar = SyntaxGrammar.grammar(for: language) { _ = lexCode(grammar, from: 0) }
        }
    }

    // MARK: - Helpers

    private mutating func add(_ kind: SyntaxTokenKind, _ range: Range<Int>) {
        let range = max(0, range.lowerBound)..<min(end, range.upperBound)
        guard !range.isEmpty else { return }
        if let last = tokens.last, last.kind == kind, last.range.upperBound == range.lowerBound {
            tokens[tokens.count - 1] = SyntaxToken(kind: kind, range: last.range.lowerBound..<range.upperBound)
        } else {
            tokens.append(SyntaxToken(kind: kind, range: range))
        }
    }

    private func at(_ i: Int) -> Unicode.Scalar? { i >= 0 && i < end ? s[i] : nil }

    private func matches(_ text: String, at i: Int, caseInsensitive: Bool = false) -> Bool {
        var j = i
        for scalar in text.unicodeScalars {
            guard j < end else { return false }
            if caseInsensitive {
                guard Self.lower(s[j]) == Self.lower(scalar) else { return false }
            } else if s[j] != scalar { return false }
            j += 1
        }
        return true
    }

    private static func lower(_ c: Unicode.Scalar) -> Unicode.Scalar {
        c.value >= 65 && c.value <= 90 ? Unicode.Scalar(c.value + 32)! : c
    }

    private static func isSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\t" || c == "\n" || c == "\r" || c == "\u{0C}" }
    private static func isInlineSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\t" || c == "\r" }
    private static func isDigit(_ c: Unicode.Scalar) -> Bool { c.value >= 48 && c.value <= 57 }
    private static func isHexDigit(_ c: Unicode.Scalar) -> Bool {
        isDigit(c) || (c.value >= 65 && c.value <= 70) || (c.value >= 97 && c.value <= 102)
    }
    private static func isLetter(_ c: Unicode.Scalar) -> Bool {
        if c.value < 128 { return (c.value >= 65 && c.value <= 90) || (c.value >= 97 && c.value <= 122) }
        return c.properties.isAlphabetic
    }
    private static func isUpper(_ c: Unicode.Scalar) -> Bool {
        c.value < 128 ? c.value >= 65 && c.value <= 90 : c.properties.isUppercase
    }

    private func isIdentStart(_ c: Unicode.Scalar, _ g: SyntaxGrammar) -> Bool {
        Self.isLetter(c) || c == "_" || (c == "$" && g.identifierExtras.contains("$"))
    }

    private func isIdentChar(_ c: Unicode.Scalar, _ g: SyntaxGrammar) -> Bool {
        Self.isLetter(c) || Self.isDigit(c) || g.identifierExtras.contains(c)
    }

    private func identEnd(from i: Int, _ g: SyntaxGrammar) -> Int {
        var j = i
        while j < end, isIdentChar(s[j], g) {
            // A trailing ? or ! belongs to a Ruby method name only at its end.
            if (s[j] == "?" || s[j] == "!"), let next = at(j + 1), isIdentChar(next, g) && next != "?" && next != "!" { break }
            j += 1
        }
        return j
    }

    private func lineEnd(from i: Int) -> Int {
        var j = i
        while j < end, s[j] != "\n" { j += 1 }
        return j
    }

    private func isLineStart(_ i: Int) -> Bool {
        var j = i - 1
        while j >= 0, Self.isInlineSpace(s[j]) { j -= 1 }
        return j < 0 || s[j] == "\n"
    }

    private func previousNonSpace(before i: Int) -> Int? {
        var j = i - 1
        while j >= 0, Self.isSpace(s[j]) { j -= 1 }
        return j >= 0 ? j : nil
    }

    private func nextNonSpace(from i: Int, crossingLines: Bool = false) -> Unicode.Scalar? {
        var j = i
        while j < end, crossingLines ? Self.isSpace(s[j]) : Self.isInlineSpace(s[j]) { j += 1 }
        return at(j)
    }

    private func text(_ range: Range<Int>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: s[max(0, range.lowerBound)..<min(end, range.upperBound)])
        return String(view)
    }

    private mutating func lexNumber(from i: Int) -> Int {
        var j = i
        if s[j] == "0", let x = at(j + 1), "xXbBoO".unicodeScalars.contains(x) {
            j += 2
            while j < end, Self.isHexDigit(s[j]) || s[j] == "_" { j += 1 }
        } else {
            while j < end, Self.isDigit(s[j]) || s[j] == "_" || s[j] == "'" && at(j + 1).map(Self.isDigit) == true { j += 1 }
            if j < end, s[j] == ".", let next = at(j + 1), Self.isDigit(next) {
                j += 1
                while j < end, Self.isDigit(s[j]) || s[j] == "_" { j += 1 }
            }
            if j < end, s[j] == "e" || s[j] == "E" {
                if let next = at(j + 1), Self.isDigit(next) { j += 1 }
                else if let sign = at(j + 1), sign == "+" || sign == "-", let digit = at(j + 2), Self.isDigit(digit) { j += 2 }
                while j < end, Self.isDigit(s[j]) { j += 1 }
            }
        }
        // Suffixes such as 10u, 1.5f, 100L, 2n, 12px.
        while j < end, Self.isLetter(s[j]) || Self.isDigit(s[j]) || s[j] == "_" { j += 1 }
        add(.number, i..<j)
        return j
    }

    private mutating func lexMath(in range: Range<Int>, as kind: SyntaxTokenKind) {
        // Mermaid labels can hold $$…$$ math; the rest of the label keeps `kind`.
        var i = range.lowerBound
        var segment = i
        while i < range.upperBound {
            if matches("$$", at: i), i + 2 <= range.upperBound {
                var j = i + 2
                while j + 1 < range.upperBound, !matches("$$", at: j) { j += 1 }
                if j + 1 < range.upperBound {
                    add(kind, segment..<i)
                    add(.math, i..<(j + 2))
                    i = j + 2
                    segment = i
                    continue
                }
            }
            i += 1
        }
        add(kind, segment..<range.upperBound)
    }

    // MARK: - C-family code

    /// Scans code until the end, or until an unbalanced `closer` (for interpolations and JSX
    /// expressions), returning the index of that closer.
    @discardableResult
    private mutating func lexCode(_ g: SyntaxGrammar, from start: Int, closer: Unicode.Scalar? = nil) -> Int {
        var i = start
        var depth = 0
        let opener: Unicode.Scalar? = closer == ")" ? "(" : (closer == "}" ? "{" : nil)
        var declaring: SyntaxTokenKind?
        var lastWasValue = false
        var lastKeyword: String?
        var commandStart = true
        while i < end {
            let c = s[i]
            if let closer, c == closer {
                if depth == 0 { return i }
                depth -= 1
            } else if let opener, c == opener {
                depth += 1
            }
            if Self.isSpace(c) {
                if c == "\n" { commandStart = true }
                i += 1
                continue
            }
            // Block comments first: Lua's --[[ starts like its line comment.
            if let block = g.blockComment, matches(block.open, at: i) {
                i = lexBlockComment(from: i, open: block.open, close: block.close, nested: g.nestedBlockComments)
                continue
            }
            if let comment = g.lineComments.first(where: { matches($0, at: i) }),
               !(comment == "#" && g.hashCommentNeedsBoundary && i > 0 && !Self.isSpace(s[i - 1]) && s[i - 1] != ";") {
                let stop = lineEnd(from: i)
                add(.comment, i..<stop)
                i = stop
                continue
            }
            if c == "#" {
                if g.rawStrings && g.hashDirectives, let raw = lexSwiftRawString(at: i, g) { i = raw; lastWasValue = true; continue }
                if g.preprocessor && isLineStart(i) { i = lexPreprocessor(at: i, g); continue }
                if g.hashDirectives, let next = at(i + 1), isIdentStart(next, g) {
                    let stop = identEnd(from: i + 1, g)
                    add(.attribute, i..<stop)
                    i = stop
                    continue
                }
            }
            if c == "@", let next = at(i + 1) {
                if g.atVariables, next == "@" || isIdentStart(next, g) {
                    let stop = identEnd(from: next == "@" ? i + 2 : i + 1, g)
                    add(.variable, i..<stop)
                    i = stop
                    lastWasValue = true
                    continue
                }
                if g.decorators, isIdentStart(next, g) {
                    var stop = identEnd(from: i + 1, g)
                    while stop + 1 < end, s[stop] == ".", isIdentStart(s[stop + 1], g) { stop = identEnd(from: stop + 1, g) }
                    add(.attribute, i..<stop)
                    i = stop
                    continue
                }
                if g.stringPrefixes.contains("@"), next == "\"" {
                    i = lexString(g, quoteAt: i + 1, tokenStart: i, prefix: "@")
                    lastWasValue = true
                    continue
                }
            }
            if c == "$" && g.dollarVariables {
                if let stop = lexDollar(at: i, g) { i = stop; lastWasValue = true; commandStart = false; continue }
            }
            if c == "$", g.stringPrefixes.contains("$"), at(i + 1) == "\"" || (at(i + 1) == "@" && at(i + 2) == "\"") {
                let quote = at(i + 1) == "\"" ? i + 1 : i + 2
                i = lexString(g, quoteAt: quote, tokenStart: i, prefix: text(i..<quote))
                lastWasValue = true
                continue
            }
            if g.quotes.contains(c) || (g.templateLiterals && c == "`") {
                if c == "'" && g.lifetimes, let stop = lexLifetime(at: i, g) { i = stop; continue }
                let tokenCount = tokens.count
                let stringStart = i
                i = lexString(g, quoteAt: i, tokenStart: i, prefix: "")
                if g.keyedStrings, nextNonSpace(from: i, crossingLines: true) == ":" {
                    // Object keys read as properties, not values.
                    tokens.removeSubrange(tokenCount...)
                    add(.property, stringStart..<i)
                }
                lastWasValue = true
                commandStart = false
                continue
            }
            if Self.isDigit(c) || (c == "." && at(i + 1).map(Self.isDigit) == true && !(at(i - 1).map { isIdentChar($0, g) } ?? false)) {
                if !(at(i - 1).map { isIdentChar($0, g) } ?? false) {
                    i = lexNumber(from: i)
                    lastWasValue = true
                    commandStart = false
                    continue
                }
            }
            if g.flags, c == "-", !(at(i - 1).map { isIdentChar($0, g) } ?? false), let next = at(i + 1), next == "-" || Self.isLetter(next) {
                var stop = i + 1
                while stop < end, isIdentChar(s[stop], g) || s[stop] == "-" { stop += 1 }
                add(.attributeName, i..<stop)
                i = stop
                continue
            }
            if isIdentStart(c, g) {
                let stop = identEnd(from: i, g)
                let word = text(i..<stop)
                if let quote = at(stop), g.quotes.contains(quote) || quote == "#" && g.rawStrings, g.stringPrefixes.contains(word) || (g.rawStrings && (word == "r" || word == "br") && quote == "#") {
                    if quote == "#", let raw = lexHashRawString(at: stop, tokenStart: i) { i = raw; lastWasValue = true; continue }
                    if quote != "#" {
                        i = lexString(g, quoteAt: stop, tokenStart: i, prefix: word)
                        lastWasValue = true
                        continue
                    }
                }
                let key = g.caseInsensitive ? word.lowercased() : word
                let kind = classify(word: word, key: key, start: i, stop: stop, g, declaring: &declaring, commandStart: commandStart)
                if let kind { add(kind, i..<stop) }
                if kind == .keyword {
                    lastKeyword = key
                    lastWasValue = false
                    commandStart = ["then", "do", "else", "elif", "if", "while", "until", "time", "exec"].contains(key) && g.commandWords
                } else {
                    lastKeyword = nil
                    lastWasValue = true
                    commandStart = false
                }
                i = stop
                continue
            }
            if g.jsx, c == "<", !lastWasValue || ["return", "yield", "default", "case", "await", "else"].contains(lastKeyword ?? ""),
               let next = at(i + 1), next == ">" || isIdentStart(next, g) {
                if let stop = lexJSXElement(g, at: i) {
                    i = stop
                    lastWasValue = true
                    continue
                }
            }
            if "|;&(`".unicodeScalars.contains(c) { commandStart = true }
            if c != "<" && c != ">" && c != "," && c != "*" && c != "&" { declaring = nil }
            lastWasValue = c == ")" || c == "]"
            lastKeyword = nil
            i += 1
        }
        return end
    }

    private func classify(word: String, key: String, start: Int, stop: Int, _ g: SyntaxGrammar, declaring: inout SyntaxTokenKind?, commandStart: Bool) -> SyntaxTokenKind? {
        let previous = previousNonSpace(before: start)
        let afterDot = previous.map { s[$0] == "." && ($0 == 0 || s[$0 - 1] != ".") } ?? false
        let next = nextNonSpace(from: stop)
        if g.keywords.contains(key) && !afterDot {
            if g.declarations.contains(key) {
                declaring = ["def", "func", "function", "fun", "fn", "macro"].contains(key) ? .function : .type
            }
            return .keyword
        }
        if let kind = declaring {
            declaring = nil
            return kind
        }
        if g.literals.contains(key) { return .literal }
        if afterDot { return next == "(" ? .function : .property }
        if g.types.contains(key) { return .type }
        if next == "(" && !g.commandWords { return .function }
        if g.commandWords && (commandStart || g.builtins.contains(key)) { return .function }
        if g.builtins.contains(key) { return .function }
        if g.capitalizedTypes, let first = word.unicodeScalars.first, Self.isUpper(first) {
            // ALL_CAPS names are constants, not types.
            let letters = word.unicodeScalars.filter(Self.isLetter)
            if letters.count > 1 && letters.allSatisfy(Self.isUpper) { return .literal }
            return .type
        }
        return nil
    }

    private mutating func lexBlockComment(from i: Int, open: String, close: String, nested: Bool) -> Int {
        var j = i + open.unicodeScalars.count
        var depth = 1
        while j < end {
            if nested, matches(open, at: j) { depth += 1; j += open.unicodeScalars.count; continue }
            if matches(close, at: j) {
                depth -= 1
                j += close.unicodeScalars.count
                if depth == 0 { break }
                continue
            }
            j += 1
        }
        add(.comment, i..<min(j, end))
        return min(j, end)
    }

    private mutating func lexPreprocessor(at i: Int, _ g: SyntaxGrammar) -> Int {
        var j = i + 1
        while j < end, Self.isInlineSpace(s[j]) { j += 1 }
        let nameStart = j
        while j < end, Self.isLetter(s[j]) { j += 1 }
        let directive = text(nameStart..<j)
        add(.attribute, i..<j)
        if directive == "include" || directive == "import" {
            while j < end, Self.isInlineSpace(s[j]) { j += 1 }
            if j < end, s[j] == "<" {
                var k = j + 1
                while k < end, s[k] != ">" && s[k] != "\n" { k += 1 }
                if k < end, s[k] == ">" { k += 1 }
                add(.string, j..<k)
                return k
            }
        } else if directive == "define", j < end {
            while j < end, Self.isInlineSpace(s[j]) { j += 1 }
            if j < end, isIdentStart(s[j], g) {
                let stop = identEnd(from: j, g)
                add(.function, j..<stop)
                return stop
            }
        }
        return j
    }

    private mutating func lexLifetime(at i: Int, _ g: SyntaxGrammar) -> Int? {
        // 'a and 'static are lifetimes; 'a' and '\n' are characters.
        guard let next = at(i + 1), isIdentStart(next, g) else { return nil }
        let stop = identEnd(from: i + 1, g)
        if at(stop) == "'" { return nil }
        add(.attribute, i..<stop)
        return stop
    }

    private mutating func lexSwiftRawString(at i: Int, _ g: SyntaxGrammar) -> Int? {
        var j = i
        while j < end, s[j] == "#" { j += 1 }
        guard j < end, s[j] == "\"" else { return nil }
        let hashes = j - i
        let triple = matches("\"\"\"", at: j)
        let terminator = (triple ? "\"\"\"" : "\"") + String(repeating: "#", count: hashes)
        var k = j + (triple ? 3 : 1)
        while k < end {
            if matches(terminator, at: k) { k += terminator.unicodeScalars.count; break }
            if !triple && s[k] == "\n" { break }
            k += 1
        }
        add(.string, i..<min(k, end))
        return min(k, end)
    }

    private mutating func lexHashRawString(at i: Int, tokenStart: Int) -> Int? {
        // Rust r#"…"#.
        var j = i
        while j < end, s[j] == "#" { j += 1 }
        guard j < end, s[j] == "\"" else { return nil }
        let terminator = "\"" + String(repeating: "#", count: j - i)
        var k = j + 1
        while k < end, !matches(terminator, at: k) { k += 1 }
        k = min(end, k + terminator.unicodeScalars.count)
        add(.string, tokenStart..<k)
        return k
    }

    private mutating func lexDollar(at i: Int, _ g: SyntaxGrammar) -> Int? {
        guard let next = at(i + 1) else { return nil }
        if next == "{" {
            var j = i + 2
            var depth = 1
            while j < end, depth > 0 {
                if s[j] == "{" { depth += 1 } else if s[j] == "}" { depth -= 1 }
                if s[j] == "\n" { break }
                j += 1
            }
            add(.variable, i..<j)
            return j
        }
        if next == "(" {
            // Command substitution: highlight the inner command as code.
            add(.variable, i..<(i + 2))
            var j = lexCode(g, from: i + 2, closer: ")")
            if j < end { add(.variable, j..<(j + 1)); j += 1 }
            return j
        }
        if isIdentStart(next, g) && next != "-" {
            var j = i + 1
            while j < end, Self.isLetter(s[j]) || Self.isDigit(s[j]) || s[j] == "_" { j += 1 }
            add(.variable, i..<j)
            return j
        }
        if Self.isDigit(next) || "@#?*!$-".unicodeScalars.contains(next) {
            add(.variable, i..<(i + 2))
            return i + 2
        }
        return nil
    }

    private mutating func lexString(_ g: SyntaxGrammar, quoteAt q: Int, tokenStart: Int, prefix: String) -> Int {
        let quote = s[q]
        let lowered = prefix.lowercased()
        // C++ raw strings: R"delimiter( … )delimiter".
        if g.rawStrings, prefix.hasSuffix("R"), quote == "\"" {
            var j = q + 1
            while j < end, s[j] != "(" && s[j] != "\n" && j - q < 18 { j += 1 }
            if j < end, s[j] == "(" {
                let terminator = ")" + text((q + 1)..<j) + "\""
                var k = j + 1
                while k < end, !matches(terminator, at: k) { k += 1 }
                k = min(end, k + terminator.unicodeScalars.count)
                add(.string, tokenStart..<k)
                return k
            }
        }
        let raw = (lowered.contains("r") && !g.rawStrings) || (g.rawStrings && lowered.hasPrefix("r")) || prefix.hasPrefix("@") && !prefix.contains("$")
        let triple = g.tripleQuotes && matches(String(repeating: String(Character(quote)), count: 3), at: q)
        let template = g.templateLiterals && quote == "`"
        let multiline = triple || template || g.multilineQuotes.contains(quote) || prefix.contains("@")
        let interpolation: SyntaxGrammar.Interpolation = {
            if template { return .dollar }
            if lowered.contains("f") && g.stringPrefixes.contains("f") { return .none } // handled as Python below
            guard quote == "\"" || (triple && g.interpolation == .swift) else { return .none }
            return g.interpolation
        }()
        let pythonFormat = lowered.contains("f") && g.stringPrefixes.contains("f")
        let csharpFormat = prefix.contains("$")
        var i = q + (triple ? 3 : 1)
        var segment = tokenStart
        while i < end {
            let c = s[i]
            if c == "\\" && !(raw && quote != "`") {
                if interpolation == .swift, at(i + 1) == "(" {
                    add(.string, segment..<i)
                    add(.interpolation, i..<(i + 2))
                    var j = lexCode(g, from: i + 2, closer: ")")
                    if j < end { add(.interpolation, j..<(j + 1)); j += 1 }
                    i = j
                    segment = i
                    continue
                }
                i += 2
                continue
            }
            if c == "\n" && !multiline { break }
            if triple ? matches(String(repeating: String(Character(quote)), count: 3), at: i) : c == quote {
                // Verbatim C# strings escape quotes by doubling them.
                if prefix.contains("@"), at(i + 1) == quote { i += 2; continue }
                i += triple ? 3 : 1
                add(.string, segment..<i)
                return i
            }
            if (pythonFormat || csharpFormat) && c == "{" {
                if at(i + 1) == "{" { i += 2; continue }
                add(.string, segment..<i)
                add(.interpolation, i..<(i + 1))
                var j = lexCode(g, from: i + 1, closer: "}")
                if j < end { add(.interpolation, j..<(j + 1)); j += 1 }
                i = j
                segment = i
                continue
            }
            if (interpolation == .dollar && c == "$") || (interpolation == .hash && c == "#"), at(i + 1) == "{" {
                add(.string, segment..<i)
                add(.interpolation, i..<(i + 2))
                var j = lexCode(g, from: i + 2, closer: "}")
                if j < end { add(.interpolation, j..<(j + 1)); j += 1 }
                i = j
                segment = i
                continue
            }
            if interpolation == .dollar, c == "$", !template, let next = at(i + 1), Self.isLetter(next) || next == "_" {
                add(.string, segment..<i)
                var j = i + 1
                while j < end, Self.isLetter(s[j]) || Self.isDigit(s[j]) || s[j] == "_" { j += 1 }
                add(.variable, i..<j)
                i = j
                segment = i
                continue
            }
            i += 1
        }
        add(.string, segment..<i)
        return i
    }

    // MARK: - JSX

    private func jsxNameEnd(from i: Int, _ g: SyntaxGrammar) -> Int {
        var j = i
        while j < end, isIdentChar(s[j], g) || s[j] == "." || s[j] == "-" || s[j] == ":" { j += 1 }
        return j
    }

    /// An element starting at `<`, with its attributes and children. Returns nil (and leaves no
    /// tokens) when this `<` is a comparison or a type parameter instead.
    private mutating func lexJSXElement(_ g: SyntaxGrammar, at start: Int) -> Int? {
        let saved = tokens.count
        var i = start + 1
        if at(i) == ">" { return lexJSXChildren(g, from: i + 1) }
        guard let first = at(i), isIdentStart(first, g) else { return nil }
        let nameEnd = jsxNameEnd(from: i, g)
        // `<T,>`, `<T extends U>` and `<T>(…) =>` are TypeScript generics.
        let after = nextNonSpace(from: nameEnd, crossingLines: true)
        if after == "," || text(nameEnd..<min(end, nameEnd + 9)).trimmingCharacters(in: .whitespaces).hasPrefix("extends") { return nil }
        if after == ">", nextNonSpace(from: nextIndex(after: nameEnd, of: ">") + 1) == "(" { return nil }
        add(.tag, i..<nameEnd)
        i = nameEnd
        while i < end {
            while i < end, Self.isSpace(s[i]) { i += 1 }
            guard i < end else { return end }
            let c = s[i]
            if c == "/", at(i + 1) == ">" { return i + 2 }
            if c == ">" { return lexJSXChildren(g, from: i + 1) }
            if c == "{" {
                i = lexCode(g, from: i + 1, closer: "}")
                if i < end { i += 1 }
                continue
            }
            if isIdentStart(c, g) {
                let attributeEnd = jsxNameEnd(from: i, g)
                add(.attributeName, i..<attributeEnd)
                i = attributeEnd
                while i < end, Self.isInlineSpace(s[i]) { i += 1 }
                if at(i) == "=" {
                    i += 1
                    while i < end, Self.isInlineSpace(s[i]) { i += 1 }
                    if let quote = at(i), quote == "\"" || quote == "'" {
                        var j = i + 1
                        while j < end, s[j] != quote { j += 1 }
                        j = min(end, j + 1)
                        add(.string, i..<j)
                        i = j
                    } else if at(i) == "{" {
                        i = lexCode(g, from: i + 1, closer: "}")
                        if i < end { i += 1 }
                    }
                }
                continue
            }
            tokens = Array(tokens.prefix(saved))
            return nil
        }
        return end
    }

    private func nextIndex(after i: Int, of scalar: Unicode.Scalar) -> Int {
        var j = i
        while j < end, s[j] != scalar { j += 1 }
        return j
    }

    private mutating func lexJSXChildren(_ g: SyntaxGrammar, from start: Int) -> Int {
        var i = start
        while i < end {
            let c = s[i]
            if c == "{" {
                i = lexCode(g, from: i + 1, closer: "}")
                if i < end { i += 1 }
                continue
            }
            if c == "<" {
                if at(i + 1) == "/" {
                    var j = i + 2
                    while j < end, Self.isInlineSpace(s[j]) { j += 1 }
                    let nameEnd = jsxNameEnd(from: j, g)
                    add(.tag, j..<nameEnd)
                    j = nameEnd
                    while j < end, s[j] != ">" { j += 1 }
                    return min(end, j + 1)
                }
                if let stop = lexJSXElement(g, at: i) { i = stop; continue }
            }
            i += 1
        }
        return end
    }

    // MARK: - Mermaid

    private static let mermaidDiagrams: Set<String> = ["graph", "flowchart", "sequencediagram", "classdiagram", "statediagram", "statediagram-v2", "erdiagram", "gantt", "pie", "gitgraph", "mindmap", "timeline", "journey", "quadrantchart", "requirementdiagram", "c4context", "c4container", "c4component", "sankey-beta", "xychart-beta", "block-beta", "packet-beta", "architecture-beta", "kanban", "radar-beta", "treemap-beta", "zenuml"]
    private static let mermaidKeywords: Set<String> = ["subgraph", "end", "direction", "participant", "actor", "loop", "alt", "else", "opt", "par", "and", "rect", "critical", "break", "note", "over", "left", "right", "of", "classdef", "class", "style", "linkstyle", "click", "call", "href", "title", "section", "dateformat", "axisformat", "tickinterval", "excludes", "includes", "todaymarker", "state", "as", "autonumber", "activate", "deactivate", "acctitle", "accdescr", "tb", "td", "bt", "rl", "lr", "showdata", "commit", "branch", "checkout", "merge", "cherry-pick", "box", "create", "destroy", "namespace", "x-axis", "y-axis", "quadrant-1", "quadrant-2", "quadrant-3", "quadrant-4", "default", "fork", "join", "choice", "link", "links", "properties", "callback", "interpolate", "id", "type", "tag"]
    private static let arrowCore: Set<Unicode.Scalar> = ["-", "=", ".", "~"]

    private mutating func lexMermaid() {
        var i = 0
        var diagram: String?
        var frontMatter = false
        while i < end {
            let stop = lineEnd(from: i)
            var j = i
            while j < stop, Self.isInlineSpace(s[j]) { j += 1 }
            let trimmed = text(j..<stop).trimmingCharacters(in: .whitespaces)
            if trimmed == "---" && (diagram == nil || frontMatter) {
                add(.meta, j..<stop)
                frontMatter.toggle()
                i = stop + 1
                continue
            }
            if frontMatter {
                lexYAMLLine(from: j, to: stop)
                i = stop + 1
                continue
            }
            if matches("%%", at: j) {
                add(matches("%%{", at: j) ? .attribute : .comment, j..<stop)
                i = stop + 1
                continue
            }
            if diagram == nil, j < stop {
                var k = j
                while k < stop, !Self.isSpace(s[k]) { k += 1 }
                let word = text(j..<k).lowercased()
                if Self.mermaidDiagrams.contains(word) {
                    diagram = word
                    add(.keyword, j..<k)
                    j = k
                }
            }
            lexMermaidLine(from: j, to: stop, diagram: diagram ?? "")
            i = stop + 1
        }
    }

    private mutating func lexMermaidLine(from start: Int, to stop: Int, diagram: String) {
        var i = start
        let lineText = text(start..<stop).trimmingCharacters(in: .whitespaces).lowercased()
        let styleLine = ["classdef", "style", "linkstyle"].contains { lineText.hasPrefix($0) }
        let messageLabels = diagram.hasPrefix("sequence") || diagram.hasPrefix("state") || diagram.hasPrefix("class") || diagram == "erdiagram" || lineText.hasPrefix("note")
        let isIdent: (Unicode.Scalar) -> Bool = { Self.isLetter($0) || Self.isDigit($0) || $0 == "_" }
        while i < stop {
            let c = s[i]
            if Self.isInlineSpace(c) { i += 1; continue }
            if matches("%%", at: i) { add(.comment, i..<stop); return }
            if c == "\"" {
                var j = i + 1
                while j < stop, s[j] != "\"" { j += 1 }
                j = min(stop, j + 1)
                lexMath(in: i..<j, as: .string)
                i = j
                continue
            }
            if matches(":::", at: i) {
                var j = i + 3
                while j < stop, isIdent(s[j]) || s[j] == "-" { j += 1 }
                add(.attribute, i..<j)
                i = j
                continue
            }
            if c == "|" {
                // An edge label between pipes.
                var j = i + 1
                while j < stop, s[j] != "|" { j += 1 }
                if j < stop {
                    add(.operatorSymbol, i..<(i + 1))
                    lexMath(in: (i + 1)..<j, as: .string)
                    add(.operatorSymbol, j..<(j + 1))
                    i = j + 1
                    continue
                }
            }
            if let arrow = mermaidArrow(at: i, stop: stop) {
                add(.operatorSymbol, i..<arrow)
                i = arrow
                continue
            }
            if "[({>".unicodeScalars.contains(c), i > start, isIdent(s[i - 1]) || s[i - 1] == "]" || s[i - 1] == ")" {
                if let close = mermaidShapeEnd(from: i, stop: stop) {
                    var open = i
                    while open < close, "[({>/\\".unicodeScalars.contains(s[open]) { open += 1 }
                    var inner = close
                    while inner > open, "])}/\\".unicodeScalars.contains(s[inner - 1]) { inner -= 1 }
                    lexMath(in: open..<inner, as: .string)
                    i = close
                    continue
                }
            }
            if c == ":" && messageLabels && !styleLine {
                // Message, transition, and note text runs to the end of the line.
                add(.operatorSymbol, i..<(i + 1))
                lexMath(in: (i + 1)..<stop, as: .string)
                return
            }
            if c == "#" && styleLine {
                var j = i + 1
                while j < stop, Self.isHexDigit(s[j]) { j += 1 }
                add(.number, i..<j)
                i = j
                continue
            }
            if Self.isDigit(c), !(i > start && isIdent(s[i - 1])) {
                var j = i
                while j < stop, Self.isDigit(s[j]) || s[j] == "." || Self.isLetter(s[j]) || s[j] == "%" { j += 1 }
                add(.number, i..<j)
                i = j
                continue
            }
            if Self.isLetter(c) || c == "_" {
                var j = i
                while j < stop, isIdent(s[j]) || (s[j] == "-" && at(j + 1).map(Self.isLetter) == true) { j += 1 }
                let word = text(i..<j).lowercased()
                if styleLine && at(j) == ":" {
                    add(.property, i..<j)
                } else if Self.mermaidKeywords.contains(word) && !(at(j).map { "[({>".unicodeScalars.contains($0) } ?? false) {
                    add(.keyword, i..<j)
                }
                i = j
                continue
            }
            i += 1
        }
    }

    private func mermaidArrow(at i: Int, stop: Int) -> Int? {
        // Links like -->, ==>, -.->, ->>, --x, <-->, o--o, ||--o{ and the class relations.
        var j = i
        let extensions: Set<Unicode.Scalar> = ["<", ">", "o", "x", "*", "|", "{", "}", "(", ")"]
        while j < stop, ["<", "|", "*", "}", "o", "x"].contains(s[j]), j - i < 2 {
            if s[j] == "o" || s[j] == "x" {
                guard j == i, !(i > 0 && Self.isLetter(s[i - 1])) else { break }
                guard at(j + 1).map({ Self.arrowCore.contains($0) }) == true else { return nil }
            }
            j += 1
        }
        let coreStart = j
        while j < stop, Self.arrowCore.contains(s[j]) { j += 1 }
        let core = j - coreStart
        guard core >= 2 || (core == 1 && at(j).map({ $0 == ">" || $0 == ")" || $0 == "x" }) == true && s[coreStart] == "-") else { return nil }
        guard text(coreStart..<j).contains(where: { $0 == "-" || $0 == "=" || $0 == "~" }) else { return nil }
        var tail = 0
        while j < stop, extensions.contains(s[j]), tail < 2 {
            if s[j] == "o" || s[j] == "x" {
                guard !(at(j + 1).map(Self.isLetter) ?? false) else { break }
            }
            if s[j] == "|", at(j + 1) != "|" && at(j + 1) != "{" && at(j + 1) != "o" { break }
            if s[j] == "(" || s[j] == ")", s[j - 1] != "-" { break }
            if s[j] == "(" { break }
            j += 1
            tail += 1
        }
        return j
    }

    private func mermaidShapeEnd(from i: Int, stop: Int) -> Int? {
        let pairs: [Unicode.Scalar: Unicode.Scalar] = ["[": "]", "(": ")", "{": "}", ">": "]"]
        guard let close = pairs[s[i]] else { return nil }
        var depth = 0
        var j = i
        var quoted = false
        while j < stop {
            let c = s[j]
            if c == "\"" { quoted.toggle() }
            if !quoted {
                if c == s[i] && c != ">" { depth += 1 }
                else if c == close {
                    depth -= 1
                    if depth <= 0 {
                        var k = j + 1
                        while k < stop, s[k] == close { k += 1 }
                        return k
                    }
                }
            }
            j += 1
        }
        return nil
    }

    // MARK: - Markup

    private mutating func lexMarkup(xml: Bool) {
        var i = 0
        while i < end {
            let c = s[i]
            if c == "<" {
                if matches("<!--", at: i) {
                    var j = i + 4
                    while j < end, !matches("-->", at: j) { j += 1 }
                    j = min(end, j + 3)
                    add(.comment, i..<j)
                    i = j
                    continue
                }
                if matches("<![CDATA[", at: i) {
                    var j = i + 9
                    while j < end, !matches("]]>", at: j) { j += 1 }
                    j = min(end, j + 3)
                    add(.string, i..<j)
                    i = j
                    continue
                }
                if let next = at(i + 1), next == "!" || next == "?" {
                    var j = i + 2
                    while j < end, s[j] != ">" { j += 1 }
                    j = min(end, j + 1)
                    add(.meta, i..<j)
                    i = j
                    continue
                }
                if let next = at(i + 1), next == "/" || Self.isLetter(next) {
                    let closing = next == "/"
                    var j = i + (closing ? 2 : 1)
                    let nameStart = j
                    while j < end, Self.isLetter(s[j]) || Self.isDigit(s[j]) || s[j] == "-" || s[j] == ":" || s[j] == "_" || s[j] == "." { j += 1 }
                    let name = text(nameStart..<j).lowercased()
                    add(.tag, nameStart..<j)
                    var selfClosing = false
                    while j < end, s[j] != ">" {
                        if s[j] == "/" && at(j + 1) == ">" { selfClosing = true; j += 1; break }
                        if Self.isLetter(s[j]) || s[j] == "@" || s[j] == ":" || s[j] == "_" {
                            let attributeStart = j
                            while j < end, !Self.isSpace(s[j]) && s[j] != "=" && s[j] != ">" && s[j] != "/" { j += 1 }
                            add(.attributeName, attributeStart..<j)
                            continue
                        }
                        if s[j] == "\"" || s[j] == "'" {
                            let quote = s[j]
                            var k = j + 1
                            while k < end, s[k] != quote { k += 1 }
                            k = min(end, k + 1)
                            add(.string, j..<k)
                            j = k
                            continue
                        }
                        j += 1
                    }
                    j = min(end, j + 1)
                    i = j
                    if !xml, !closing, !selfClosing, name == "script" || name == "style" {
                        var close = i
                        while close < end, !matches("</\(name)", at: close, caseInsensitive: true) { close += 1 }
                        let saved = end
                        end = close
                        if name == "script" { lexCode(SyntaxGrammar.javascript, from: i) } else { _ = lexCSS(from: i, scss: false) }
                        end = saved
                        i = close
                    }
                    continue
                }
            }
            if c == "&" {
                var j = i + 1
                while j < end, j - i < 12, Self.isLetter(s[j]) || Self.isDigit(s[j]) || s[j] == "#" { j += 1 }
                if at(j) == ";" {
                    add(.literal, i..<(j + 1))
                    i = j + 1
                    continue
                }
            }
            i += 1
        }
    }

    // MARK: - CSS

    private mutating func lexCSS(from start: Int, scss: Bool) -> Int {
        var i = start
        var depth = 0
        var inValue = false
        while i < end {
            let c = s[i]
            if Self.isSpace(c) { i += 1; continue }
            if matches("/*", at: i) { i = lexBlockComment(from: i, open: "/*", close: "*/", nested: false); continue }
            if scss, matches("//", at: i), !inValue || (i > 0 && Self.isSpace(s[i - 1])) {
                let stop = lineEnd(from: i)
                add(.comment, i..<stop)
                i = stop
                continue
            }
            if c == "\"" || c == "'" {
                var j = i + 1
                while j < end, s[j] != c && s[j] != "\n" { if s[j] == "\\" { j += 1 }; j += 1 }
                j = min(end, j + 1)
                add(.string, i..<j)
                i = j
                continue
            }
            if c == "{" { depth += 1; inValue = false; i += 1; continue }
            if c == "}" { depth = max(0, depth - 1); inValue = false; i += 1; continue }
            if c == ";" { inValue = false; i += 1; continue }
            if c == "@", let next = at(i + 1), Self.isLetter(next) {
                var j = i + 1
                while j < end, Self.isLetter(s[j]) || s[j] == "-" { j += 1 }
                add(.keyword, i..<j)
                i = j
                continue
            }
            if c == "$" && scss, let next = at(i + 1), Self.isLetter(next) || next == "_" {
                var j = i + 1
                while j < end, Self.isLetter(s[j]) || Self.isDigit(s[j]) || s[j] == "-" || s[j] == "_" { j += 1 }
                add(.variable, i..<j)
                i = j
                continue
            }
            if c == "!" , matches("!important", at: i) || matches("!default", at: i) {
                let j = i + (matches("!important", at: i) ? 10 : 8)
                add(.keyword, i..<j)
                i = j
                continue
            }
            if c == "#" {
                var j = i + 1
                while j < end, Self.isLetter(s[j]) || Self.isDigit(s[j]) || s[j] == "-" || s[j] == "_" { j += 1 }
                add(inValue ? .number : .type, i..<j)
                i = j
                continue
            }
            let numberStart = Self.isDigit(c) || ((c == "." || c == "-" || c == "+") && at(i + 1).map(Self.isDigit) == true)
            if inValue && numberStart {
                var j = i + 1
                while j < end, Self.isDigit(s[j]) || s[j] == "." { j += 1 }
                while j < end, Self.isLetter(s[j]) || s[j] == "%" { j += 1 }
                add(.number, i..<j)
                i = j
                continue
            }
            if (c == "." || c == ":" ) && !inValue, let next = at(i + 1), Self.isLetter(next) || next == "-" || next == ":" {
                // Class selectors and pseudo-classes.
                var j = i + 1
                if s[j] == ":" { j += 1 }
                while j < end, Self.isLetter(s[j]) || Self.isDigit(s[j]) || s[j] == "-" || s[j] == "_" { j += 1 }
                if c == ":" && depth > 0 && isPropertyColon(i) { inValue = true; i += 1; continue }
                add(c == "." ? .type : .keyword, i..<j)
                i = j
                continue
            }
            if c == ":" { inValue = true; i += 1; continue }
            if Self.isLetter(c) || c == "-" || c == "_" || c == "*" {
                var j = i
                while j < end, Self.isLetter(s[j]) || Self.isDigit(s[j]) || s[j] == "-" || s[j] == "_" || (s[j] == "*" && j == i) { j += 1 }
                if j == i { i += 1; continue }
                if inValue {
                    if at(j) == "(" { add(.function, i..<j) }
                    else if ["inherit", "initial", "unset", "none", "auto", "transparent", "currentcolor"].contains(text(i..<j).lowercased()) { add(.literal, i..<j) }
                } else if depth > 0 && isPropertyColon(j) {
                    add(.property, i..<j)
                } else {
                    add(.tag, i..<j)
                }
                i = j
                continue
            }
            i += 1
        }
        return end
    }

    /// Whether the colon at or after `i` separates a property from its value rather than
    /// starting a pseudo-class in a nested selector.
    private func isPropertyColon(_ i: Int) -> Bool {
        var j = i
        while j < end, Self.isInlineSpace(s[j]) { j += 1 }
        guard j < end, s[j] == ":" else { return false }
        var k = j + 1
        while k < end {
            if s[k] == ";" || s[k] == "}" { return true }
            if s[k] == "{" { return false }
            k += 1
        }
        return true
    }

    // MARK: - YAML

    private mutating func lexYAML() {
        var i = 0
        var blockIndent: Int?
        while i < end {
            let stop = lineEnd(from: i)
            var j = i
            while j < stop, s[j] == " " || s[j] == "\t" { j += 1 }
            let indent = j - i
            if let parent = blockIndent {
                if j < stop && indent > parent { add(.string, j..<stop); i = stop + 1; continue }
                if j < stop { blockIndent = nil }
            }
            if matches("---", at: i) || matches("...", at: i) { add(.meta, i..<stop); i = stop + 1; continue }
            if lexYAMLLine(from: j, to: stop) { blockIndent = indent }
            i = stop + 1
        }
    }

    /// Returns true when the line opens a block scalar (`|` or `>`).
    @discardableResult
    private mutating func lexYAMLLine(from start: Int, to stop: Int) -> Bool {
        var i = start
        if at(i) == "#" { add(.comment, i..<stop); return false }
        while i < stop, s[i] == "-", at(i + 1) == " " || i + 1 == stop {
            add(.operatorSymbol, i..<(i + 1))
            i += 1
            while i < stop, s[i] == " " { i += 1 }
        }
        // key: value
        var j = i
        var quote: Unicode.Scalar?
        var colon: Int?
        while j < stop {
            let c = s[j]
            if let open = quote { if c == open { quote = nil } }
            else if c == "\"" || c == "'" { if j == i { quote = c } }
            else if c == "#" && j > i && Self.isSpace(s[j - 1]) { break }
            else if c == ":" && (j + 1 == stop || Self.isSpace(s[j + 1])) { colon = j; break }
            else if c == "{" || c == "[" { break }
            j += 1
        }
        if let colon {
            add(.property, i..<colon)
            i = colon + 1
        }
        while i < stop, s[i] == " " { i += 1 }
        guard i < stop else { return false }
        let rest = text(i..<stop)
        if rest.hasPrefix("|") || rest.hasPrefix(">") {
            add(.operatorSymbol, i..<(i + 1))
            return true
        }
        lexYAMLValue(from: i, to: stop)
        return false
    }

    private mutating func lexYAMLValue(from start: Int, to stop: Int) {
        var i = start
        while i < stop {
            let c = s[i]
            if Self.isInlineSpace(c) || c == "," || c == "[" || c == "]" || c == "{" || c == "}" { i += 1; continue }
            if c == "#" && (i == start || Self.isSpace(s[i - 1])) { add(.comment, i..<stop); return }
            if c == "\"" || c == "'" {
                var j = i + 1
                while j < stop, s[j] != c { if s[j] == "\\" && c == "\"" { j += 1 }; j += 1 }
                j = min(stop, j + 1)
                add(.string, i..<j)
                i = j
                continue
            }
            if c == "&" || c == "*" || c == "!" {
                var j = i + 1
                while j < stop, !Self.isSpace(s[j]) && s[j] != "," { j += 1 }
                add(c == "!" ? .attribute : .variable, i..<j)
                i = j
                continue
            }
            var j = i
            while j < stop, s[j] != "," && s[j] != "]" && s[j] != "}" && !(s[j] == "#" && j > i && Self.isSpace(s[j - 1])) { j += 1 }
            var trimmedEnd = j
            while trimmedEnd > i, Self.isInlineSpace(s[trimmedEnd - 1]) { trimmedEnd -= 1 }
            let word = text(i..<trimmedEnd)
            if ["true", "false", "null", "yes", "no", "on", "off", "~"].contains(word.lowercased()) { add(.literal, i..<trimmedEnd) }
            else if Double(word.replacingOccurrences(of: "_", with: "")) != nil || word.hasPrefix("0x") { add(.number, i..<trimmedEnd) }
            else { add(.string, i..<trimmedEnd) }
            i = j
        }
    }

    // MARK: - LaTeX

    private mutating func lexLaTeX() {
        var i = 0
        while i < end {
            let c = s[i]
            if c == "%" {
                let stop = lineEnd(from: i)
                add(.comment, i..<stop)
                i = stop
                continue
            }
            if c == "\\" {
                var j = i + 1
                if j < end, Self.isLetter(s[j]) {
                    while j < end, Self.isLetter(s[j]) { j += 1 }
                    if j < end, s[j] == "*" { j += 1 }
                } else { j = min(end, j + 1) }
                let command = text(i..<j)
                add(.keyword, i..<j)
                i = j
                if command == "\\begin" || command == "\\end", at(i) == "{" {
                    var k = i + 1
                    while k < end, s[k] != "}" && s[k] != "\n" { k += 1 }
                    add(.type, (i + 1)..<k)
                    i = k
                }
                continue
            }
            if Self.isDigit(c) {
                var j = i
                while j < end, Self.isDigit(s[j]) || s[j] == "." { j += 1 }
                add(.number, i..<j)
                i = j
                continue
            }
            if "$&^_".unicodeScalars.contains(c) { add(.operatorSymbol, i..<(i + 1)) }
            i += 1
        }
    }

    // MARK: - Diff

    private mutating func lexDiff() {
        var i = 0
        while i < end {
            let stop = lineEnd(from: i)
            let line = text(i..<min(stop, i + 4))
            if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff") || line.hasPrefix("index") || line.hasPrefix("@@") {
                add(.meta, i..<stop)
            } else if line.hasPrefix("+") || line.hasPrefix(">") {
                add(.inserted, i..<stop)
            } else if line.hasPrefix("-") || line.hasPrefix("<") {
                add(.deleted, i..<stop)
            }
            i = stop + 1
        }
    }
}
