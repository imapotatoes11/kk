import Foundation
import SwiftMath

/// Writes simple inline math as Unicode text, so it wraps with the sentence around it.
///
/// MarkdownView lays out a paragraph that contains an equation view as separate boxes in a flow
/// layout, so text after an equation can't continue on the equation's line and starts a new
/// block instead. Most inline math is a symbol or a short expression (`p`, `b ∈ (a − δ, a + δ)`,
/// `f′(a) ∈ ℝ`) that Unicode's math letters show faithfully. Anything stacked or decorated
/// (fractions, limits, sums with bounds, accents, matrices, roots over more than one symbol) and
/// scripts Unicode can't raise stay as rendered math.
@MainActor
enum InlineMathText {
    private static var cache: [String: String?] = [:]

    /// Markdown text for `latex` (already rewritten by `LaTeXCompatibility`), or nil to keep it as math.
    static func markdown(_ latex: String) -> String? {
        if let cached = cache[latex] { return cached }
        let result = convert(latex)
        if cache.count > 2_000 { cache.removeAll() }
        cache[latex] = result
        return result
    }

    private static func convert(_ latex: String) -> String? {
        guard latex.count <= 200, !latex.contains("\n") else { return nil }
        LaTeXCompatibility.registerSymbols()
        var error: NSError?
        guard let list = MTMathListBuilder.build(fromString: latex, error: &error), error == nil,
              let text = Self.text(list.finalized)?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        return escaped(text)
    }

    // MARK: - Atoms

    private enum Kind { case ordinary, largeOperator, binary, relation, open, close, punctuation, space }

    private struct Piece {
        let text: String
        let kind: Kind
    }

    private static func text(_ list: MTMathList) -> String? {
        var output = ""
        var previous: Kind?
        for atom in list.atoms {
            if atom.type == .style { continue }
            guard let piece = piece(atom) else { return nil }
            if piece.kind == .space {
                if !output.hasSuffix(" ") && !output.isEmpty { output += " " }
                previous = .space
                continue
            }
            if let previous, previous != .space, spaced(previous, piece.kind), !output.hasSuffix(" ") { output += " " }
            output += piece.text
            previous = piece.kind
        }
        return output
    }

    /// A simplified version of TeX's spacing between atom kinds, using ordinary spaces.
    private static func spaced(_ left: Kind, _ right: Kind) -> Bool {
        switch (left, right) {
        case (.binary, _), (_, .binary): true
        case (.relation, .close), (.relation, .punctuation), (.relation, .relation), (.open, .relation): false
        case (.relation, _), (_, .relation): true
        case (.punctuation, _): true
        case (.largeOperator, .ordinary), (.largeOperator, .largeOperator), (.ordinary, .largeOperator), (.close, .largeOperator): true
        default: false
        }
    }

    private static func piece(_ atom: MTMathAtom) -> Piece? {
        if let space = atom as? MTMathSpace {
            return space.space > 0 ? Piece(text: " ", kind: .space) : Piece(text: "", kind: .ordinary)
        }
        // `\ ` and spaces inside \text{} parse as ordinary space atoms.
        if type(of: atom) == MTMathAtom.self, atom.nucleus == " ", atom.subScript == nil, atom.superScript == nil {
            return Piece(text: " ", kind: .space)
        }
        if let inner = atom as? MTInner {
            guard atom.subScript == nil, atom.superScript == nil, let list = inner.innerList,
                  let body = text(list) else { return nil }
            return Piece(text: (inner.leftBoundary?.nucleus ?? "") + body + (inner.rightBoundary?.nucleus ?? ""), kind: .ordinary)
        }
        if let radical = atom as? MTRadical {
            // √x and √2 read clearly; a longer radicand needs the bar over it.
            guard radical.degree == nil, atom.subScript == nil, atom.superScript == nil,
                  let radicand = radical.radicand?.atoms, radicand.count == 1,
                  [.variable, .number].contains(radicand[0].type), radicand[0].subScript == nil,
                  radicand[0].superScript == nil, let body = styled(radicand[0]) else { return nil }
            return Piece(text: "√" + body, kind: .ordinary)
        }
        if let largeOperator = atom as? MTLargeOperator {
            // Named functions (sin, log) can carry scripts beside them; bounds under lim, sum and
            // integral signs need stacking.
            // LaTeXCompatibility marks \operatorname names with an invisible word joiner.
            let name = largeOperator.nucleus.replacingOccurrences(of: "\u{2060}", with: "")
            let named = !name.isEmpty && name.allSatisfy(\.isLetter)
            let hasScripts = atom.subScript != nil || atom.superScript != nil
            guard !hasScripts || (named && !largeOperator.limits) else { return nil }
            guard let scripts = scripts(of: atom) else { return nil }
            return Piece(text: name + scripts, kind: .largeOperator)
        }
        let kind: Kind
        switch atom.type {
        case .variable, .number, .ordinary, .unaryOperator: kind = .ordinary
        case .binaryOperator: kind = .binary
        case .relation: kind = .relation
        case .open: kind = .open
        case .close: kind = .close
        case .punctuation: kind = .punctuation
        default: return nil
        }
        guard type(of: atom) == MTMathAtom.self, let nucleus = styled(atom), let scripts = scripts(of: atom) else { return nil }
        return Piece(text: nucleus + scripts, kind: kind)
    }

    // MARK: - Characters

    private static let fontStyles = ["mathrm", "mathbf", "mathcal", "mathtt", "mathit", "mathsf", "mathfrak", "mathbb", "bm"]

    /// SwiftMath keeps an atom's font style private, but writes it back out as a command.
    private static func fontStyle(of atom: MTMathAtom) -> String? {
        let source = MTMathListBuilder.mathListToString(MTMathList(atom: atom))
        guard source.hasPrefix("\\") else { return nil }
        return fontStyles.first { source.hasPrefix("\\" + $0 + "{") }
    }

    private static func styled(_ atom: MTMathAtom) -> String? {
        let style = (atom.type == .variable || atom.type == .number) ? fontStyle(of: atom) : nil
        var output = ""
        for scalar in atom.nucleus.unicodeScalars {
            let value = scalar.value
            let mapped: UInt32?
            switch style {
            case nil, "mathit":
                mapped = atom.type == .variable ? italic(value) : value
            case "mathrm":
                mapped = value
            case "mathbf":
                mapped = bold(value)
            case "mathbb":
                mapped = blackboard(value)
            default:
                mapped = nil
            }
            guard let mapped, let character = Unicode.Scalar(mapped) else { return nil }
            output.unicodeScalars.append(character)
        }
        return output
    }

    private static func italic(_ value: UInt32) -> UInt32 {
        switch value {
        case 0x68: 0x210E // h is Planck's constant in the italic block.
        case 0x41...0x5A: 0x1D434 + value - 0x41
        case 0x61...0x7A: 0x1D44E + value - 0x61
        case 0x3B1...0x3C9: 0x1D6FC + value - 0x3B1
        case 0x3F5: 0x1D716 // ϵ
        case 0x3D1: 0x1D717 // ϑ
        case 0x3F0: 0x1D718 // ϰ
        case 0x3D5: 0x1D719 // ϕ
        case 0x3F1: 0x1D71A // ϱ
        case 0x3D6: 0x1D71B // ϖ
        default: value
        }
    }

    private static func bold(_ value: UInt32) -> UInt32? {
        switch value {
        case 0x41...0x5A: 0x1D400 + value - 0x41
        case 0x61...0x7A: 0x1D41A + value - 0x61
        case 0x30...0x39: 0x1D7CE + value - 0x30
        default: nil
        }
    }

    private static func blackboard(_ value: UInt32) -> UInt32? {
        let letterlike: [UInt32: UInt32] = [0x43: 0x2102, 0x48: 0x210D, 0x4E: 0x2115, 0x50: 0x2119, 0x51: 0x211A, 0x52: 0x211D, 0x5A: 0x2124]
        if let special = letterlike[value] { return special }
        switch value {
        case 0x41...0x5A: return 0x1D538 + value - 0x41
        case 0x31: return 0x1D7D9 // 𝟙, the indicator function.
        default: return nil
        }
    }

    // MARK: - Scripts

    private static let superscripts: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "−": "⁻", "-": "⁻", "=": "⁼", "(": "⁽", ")": "⁾", "n": "ⁿ", "i": "ⁱ", "T": "ᵀ", "⊤": "ᵀ", "∗": "*",
    ]

    private static let subscripts: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "−": "₋", "-": "₋", "=": "₌", "(": "₍", ")": "₎",
        // Only letters from the subscript block the system font draws; ᵢ and ⱼ fall back badly.
        "k": "ₖ", "m": "ₘ", "n": "ₙ", "t": "ₜ", "x": "ₓ",
    ]

    /// Subscript then superscript, or nil when a script can't be written in Unicode.
    private static func scripts(of atom: MTMathAtom) -> String? {
        var output = ""
        if let sub = atom.subScript {
            guard let text = script(sub, map: subscripts) else { return nil }
            output += text
        }
        if let sup = atom.superScript {
            let nuclei = sup.atoms.map(\.nucleus)
            if !nuclei.isEmpty, nuclei.allSatisfy({ ["′", "″", "‴"].contains($0) }), sup.atoms.allSatisfy({ $0.subScript == nil && $0.superScript == nil }) {
                output += nuclei.joined() // Primes are already raised.
            } else if nuclei == ["∘"], type(of: sup.atoms[0]) == MTMathAtom.self,
                      sup.atoms[0].subScript == nil, sup.atoms[0].superScript == nil {
                output += "°"
            } else {
                guard let text = script(sup, map: superscripts) else { return nil }
                output += text
            }
        }
        return output
    }

    private static func script(_ list: MTMathList, map: [Character: Character]) -> String? {
        var output = ""
        for atom in list.atoms {
            guard type(of: atom) == MTMathAtom.self, atom.subScript == nil, atom.superScript == nil,
                  atom.type != .space, atom.type != .style, !atom.nucleus.isEmpty,
                  atom.type == .number || fontStyle(of: atom) == nil else { return nil }
            for character in atom.nucleus {
                guard let mapped = map[character] else { return nil }
                output.append(mapped)
            }
        }
        return output.isEmpty ? nil : output
    }

    // MARK: - Markdown

    /// Escapes characters Markdown would read as markup. Text that could form a link, code span,
    /// or math delimiter stays as math instead. Brackets can't be escaped safely (`\[` at the
    /// start of a line is display math to MarkdownView) and would break an enclosing link.
    private static func escaped(_ text: String) -> String? {
        guard !text.contains("$"), !text.contains("\\"), !text.contains("`"),
              !text.contains("["), !text.contains("]") else { return nil }
        var output = ""
        for character in text {
            if "*_<>|+#~!".contains(character) { output.append("\\") }
            output.append(character)
        }
        return output
    }
}
