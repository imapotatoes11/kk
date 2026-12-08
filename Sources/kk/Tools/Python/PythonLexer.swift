import Foundation

enum PyTokenKind: Equatable, Sendable {
    case int(PyBigInt)
    case float(Double)
    case imag(Double)
    case string(String)
    case bytes([UInt8])
    case fstring(String)
    case ident(String)
    case keyword(String)
    case op(String)
    case newline
    case indent
    case dedent
    case eof
}

struct PyToken: Equatable, Sendable {
    let kind: PyTokenKind
    let line: Int
}

struct PySyntaxError: Error, LocalizedError, Sendable {
    let message: String
    let line: Int

    var errorDescription: String? {
        "SyntaxError (line \(line)): \(message)"
    }
}

/// Python 3 indentation-aware lexer.
struct PythonLexer {
    private static let keywords: Set<String> = [
        "False", "None", "True", "and", "as", "assert", "async", "await",
        "break", "class", "continue", "def", "del", "elif", "else", "except",
        "finally", "for", "from", "global", "if", "import", "in", "is",
        "lambda", "nonlocal", "not", "or", "pass", "raise", "return",
        "try", "while", "with", "yield"
    ]

    private static let multiCharOps: [String] = [
        "**=", "//=", "<<=", ">>=", "...",
        "**", "//", "<<", ">>", "<=", ">=", "==", "!=", ":=", "->",
        "+=", "-=", "*=", "/=", "%=", "@=", "&=", "|=", "^="
    ]

    private let chars: [Character]
    private var pos = 0
    private var line = 1
    private var parenDepth = 0
    private var indentStack: [Int] = [0]
    private var atLineStart = true

    init(_ source: String) {
        self.chars = Array(source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
    }

    mutating func tokenize() throws -> [PyToken] {
        var tokens: [PyToken] = []

        while pos < chars.count {
            if atLineStart && parenDepth == 0 {
                let indentResult = try scanIndentation()
                if indentResult.skipLine { continue }
                let current = indentStack.last ?? 0
                if indentResult.columns > current {
                    indentStack.append(indentResult.columns)
                    tokens.append(PyToken(kind: .indent, line: line))
                } else if indentResult.columns < current {
                    while let top = indentStack.last, top > indentResult.columns {
                        indentStack.removeLast()
                        tokens.append(PyToken(kind: .dedent, line: line))
                    }
                    if indentStack.last != indentResult.columns {
                        throw PySyntaxError(message: "unindent does not match any outer indentation level", line: line)
                    }
                }
                atLineStart = false
            }

            if pos >= chars.count { break }
            let ch = chars[pos]

            // Whitespace within a line
            if ch == " " || ch == "\t" || ch == "\u{000C}" {
                pos += 1
                continue
            }

            // Explicit line continuation
            if ch == "\\" {
                pos += 1
                if pos < chars.count && chars[pos] == "\n" {
                    pos += 1
                    line += 1
                    continue
                }
                throw PySyntaxError(message: "unexpected character after line continuation character", line: line)
            }

            // Comment
            if ch == "#" {
                while pos < chars.count && chars[pos] != "\n" { pos += 1 }
                continue
            }

            // Newline
            if ch == "\n" {
                let tokenLine = line
                pos += 1
                line += 1
                if parenDepth == 0 {
                    if let last = tokens.last, last.kind != .newline && last.kind != .indent {
                        tokens.append(PyToken(kind: .newline, line: tokenLine))
                    }
                    atLineStart = true
                }
                continue
            }

            // String / bytes / raw / f-string prefixes
            if let strToken = try tryScanString() {
                tokens.append(strToken)
                continue
            }

            // Numbers
            if ch.isASCII && ch.isNumber || (ch == "." && pos + 1 < chars.count && chars[pos + 1].isASCII && chars[pos + 1].isNumber) {
                tokens.append(try scanNumber())
                continue
            }

            // Identifiers & keywords
            if ch == "_" || ch.isLetter {
                tokens.append(scanIdentifier())
                continue
            }

            // Operators & delimiters
            if let opToken = scanOperator() {
                if case .op(let s) = opToken.kind {
                    if s == "(" || s == "[" || s == "{" { parenDepth += 1 }
                    else if s == ")" || s == "]" || s == "}" { parenDepth = max(0, parenDepth - 1) }
                }
                tokens.append(opToken)
                continue
            }

            throw PySyntaxError(message: "unexpected character '\(ch)'", line: line)
        }

        if let last = tokens.last, last.kind != .newline && last.kind != .dedent && last.kind != .indent {
            tokens.append(PyToken(kind: .newline, line: line))
        }
        while indentStack.count > 1 {
            indentStack.removeLast()
            tokens.append(PyToken(kind: .dedent, line: line))
        }
        tokens.append(PyToken(kind: .eof, line: line))
        return tokens
    }

    private mutating func scanIndentation() throws -> (columns: Int, skipLine: Bool) {
        var columns = 0
        while pos < chars.count {
            let ch = chars[pos]
            if ch == " " {
                columns += 1
                pos += 1
            } else if ch == "\t" {
                columns = (columns / 8 + 1) * 8
                pos += 1
            } else if ch == "#" {
                while pos < chars.count && chars[pos] != "\n" { pos += 1 }
                if pos < chars.count { pos += 1; line += 1 }
                return (0, true)
            } else if ch == "\n" {
                pos += 1
                line += 1
                return (0, true)
            } else {
                return (columns, false)
            }
        }
        return (0, true)
    }

    private mutating func scanIdentifier() -> PyToken {
        let start = pos
        let startLine = line
        while pos < chars.count && (chars[pos] == "_" || chars[pos].isLetter || chars[pos].isNumber) {
            pos += 1
        }
        let word = String(chars[start..<pos])
        if Self.keywords.contains(word) {
            return PyToken(kind: .keyword(word), line: startLine)
        }
        return PyToken(kind: .ident(word), line: startLine)
    }

    private mutating func scanNumber() throws -> PyToken {
        let startLine = line
        let start = pos

        // Base-prefixed integer literals: 0x, 0o, 0b
        if chars[pos] == "0", pos + 1 < chars.count {
            let next = chars[pos + 1]
            if next == "x" || next == "X" || next == "o" || next == "O" || next == "b" || next == "B" {
                let radix: Int = (next == "x" || next == "X") ? 16 : ((next == "o" || next == "O") ? 8 : 2)
                pos += 2
                let digitsStart = pos
                while pos < chars.count && (chars[pos] == "_" || chars[pos].isHexDigit) {
                    pos += 1
                }
                let raw = String(chars[digitsStart..<pos])
                guard let value = PyBigInt(raw, radix: radix) else {
                    throw PySyntaxError(message: "invalid integer literal '0\(next)\(raw)'", line: startLine)
                }
                return PyToken(kind: .int(value), line: startLine)
            }
        }

        var isFloat = false
        while pos < chars.count && ((chars[pos].isASCII && chars[pos].isNumber) || chars[pos] == "_") {
            pos += 1
        }
        if pos < chars.count && chars[pos] == "." && !(pos + 1 < chars.count && chars[pos + 1] == ".") {
            isFloat = true
            pos += 1
            while pos < chars.count && ((chars[pos].isASCII && chars[pos].isNumber) || chars[pos] == "_") {
                pos += 1
            }
        }
        if pos < chars.count && (chars[pos] == "e" || chars[pos] == "E") {
            isFloat = true
            pos += 1
            if pos < chars.count && (chars[pos] == "+" || chars[pos] == "-") { pos += 1 }
            let expStart = pos
            while pos < chars.count && ((chars[pos].isASCII && chars[pos].isNumber) || chars[pos] == "_") {
                pos += 1
            }
            if pos == expStart {
                throw PySyntaxError(message: "invalid float exponent", line: startLine)
            }
        }

        let isImag = pos < chars.count && (chars[pos] == "j" || chars[pos] == "J")
        let raw = String(chars[start..<pos]).replacingOccurrences(of: "_", with: "")
        if isImag {
            pos += 1
            guard let val = Double(raw) else {
                throw PySyntaxError(message: "invalid imaginary literal", line: startLine)
            }
            return PyToken(kind: .imag(val), line: startLine)
        }
        if isFloat {
            guard let val = Double(raw) else {
                throw PySyntaxError(message: "invalid float literal '\(raw)'", line: startLine)
            }
            return PyToken(kind: .float(val), line: startLine)
        }
        guard let big = PyBigInt(raw, radix: 10) else {
            throw PySyntaxError(message: "invalid integer literal '\(raw)'", line: startLine)
        }
        return PyToken(kind: .int(big), line: startLine)
    }

    private mutating func tryScanString() throws -> PyToken? {
        let startLine = line
        var probe = pos
        var isRaw = false
        var isBytes = false
        var isFString = false

        while probe < chars.count && probe - pos < 2 {
            let c = chars[probe]
            if c == "r" || c == "R" { isRaw = true; probe += 1 }
            else if c == "b" || c == "B" { isBytes = true; probe += 1 }
            else if c == "f" || c == "F" { isFString = true; probe += 1 }
            else if c == "u" || c == "U" { probe += 1 }
            else { break }
        }
        guard probe < chars.count && (chars[probe] == "\"" || chars[probe] == "'") else {
            return nil
        }

        pos = probe
        let quote = chars[pos]
        let isTriple = pos + 2 < chars.count && chars[pos + 1] == quote && chars[pos + 2] == quote
        pos += isTriple ? 3 : 1

        var content = ""
        while pos < chars.count {
            let c = chars[pos]
            if isTriple {
                if c == quote && pos + 2 < chars.count && chars[pos + 1] == quote && chars[pos + 2] == quote {
                    pos += 3
                    return makeStringToken(content, isBytes: isBytes, isFString: isFString, line: startLine)
                }
            } else {
                if c == quote {
                    pos += 1
                    return makeStringToken(content, isBytes: isBytes, isFString: isFString, line: startLine)
                }
                if c == "\n" {
                    throw PySyntaxError(message: "unterminated string literal", line: startLine)
                }
            }

            if c == "\\" {
                if isRaw {
                    content.append(c)
                    pos += 1
                    if pos < chars.count {
                        if chars[pos] == "\n" { line += 1 }
                        content.append(chars[pos])
                        pos += 1
                    }
                    continue
                }
                pos += 1
                guard pos < chars.count else {
                    throw PySyntaxError(message: "unterminated escape sequence", line: startLine)
                }
                let esc = chars[pos]
                pos += 1
                switch esc {
                case "\n": line += 1
                case "\\": content.append("\\")
                case "'": content.append("'")
                case "\"": content.append("\"")
                case "n": content.append("\n")
                case "r": content.append("\r")
                case "t": content.append("\t")
                case "b": content.append("\u{0008}")
                case "f": content.append("\u{000C}")
                case "a": content.append("\u{0007}")
                case "v": content.append("\u{000B}")
                case "0": content.append("\0")
                case "x":
                    content.append(try readUnicodeEscape(digits: 2, line: startLine))
                case "u":
                    content.append(try readUnicodeEscape(digits: 4, line: startLine))
                case "U":
                    content.append(try readUnicodeEscape(digits: 8, line: startLine))
                default:
                    content.append("\\")
                    content.append(esc)
                }
                continue
            }

            if c == "\n" { line += 1 }
            content.append(c)
            pos += 1
        }
        throw PySyntaxError(message: "unterminated string literal", line: startLine)
    }

    private mutating func readUnicodeEscape(digits: Int, line: Int) throws -> Character {
        guard pos + digits <= chars.count else {
            throw PySyntaxError(message: "truncated unicode escape", line: line)
        }
        let hex = String(chars[pos..<(pos + digits)])
        pos += digits
        guard let code = UInt32(hex, radix: 16), let scalar = UnicodeScalar(code) else {
            throw PySyntaxError(message: "invalid unicode escape '\\\(hex)'", line: line)
        }
        return Character(scalar)
    }

    private func makeStringToken(_ content: String, isBytes: Bool, isFString: Bool, line: Int) -> PyToken {
        if isFString {
            return PyToken(kind: .fstring(content), line: line)
        }
        if isBytes {
            return PyToken(kind: .bytes(Array(content.utf8)), line: line)
        }
        return PyToken(kind: .string(content), line: line)
    }

    private mutating func scanOperator() -> PyToken? {
        let startLine = line
        for op in Self.multiCharOps {
            let opChars = Array(op)
            if pos + opChars.count <= chars.count && Array(chars[pos..<(pos + opChars.count)]) == opChars {
                pos += opChars.count
                return PyToken(kind: .op(op), line: startLine)
            }
        }
        let single = String(chars[pos])
        let validSingles: Set<String> = [
            "+", "-", "*", "/", "%", "@", "&", "|", "^", "~",
            "<", ">", "=", "(", ")", "[", "]", "{", "}", ",", ":", ".", ";"
        ]
        if validSingles.contains(single) {
            pos += 1
            return PyToken(kind: .op(single), line: startLine)
        }
        return nil
    }
}
