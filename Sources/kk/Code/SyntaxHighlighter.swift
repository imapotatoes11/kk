import AppKit
import SwiftUI

/// Token colors for light and dark appearance, tuned for contrast on kk's code background.
struct SyntaxTheme: Sendable {
    let isDark: Bool

    /// sRGB hex for each kind, or the theme's plain text color.
    func hex(_ kind: SyntaxTokenKind?) -> UInt32 {
        guard let kind else { return isDark ? 0xE6EDF3 : 0x1F2328 }
        switch kind {
        case .keyword: return isDark ? 0xFF7B72 : 0xCF222E
        case .type: return isDark ? 0xFFA657 : 0x953800
        case .function: return isDark ? 0xD2A8FF : 0x8250DF
        case .string: return isDark ? 0xA5D6FF : 0x0A3069
        case .number, .literal: return isDark ? 0x79C0FF : 0x0550AE
        case .comment: return isDark ? 0x8B949E : 0x6E7781
        case .attribute: return isDark ? 0xF2CC60 : 0x7D4E00
        case .property: return isDark ? 0x79C0FF : 0x0550AE
        case .tag: return isDark ? 0x7EE787 : 0x116329
        case .attributeName: return isDark ? 0x79C0FF : 0x0550AE
        case .variable: return isDark ? 0xFFA657 : 0x953800
        case .math: return isDark ? 0x56D4BC : 0x0A7A6B
        case .operatorSymbol: return isDark ? 0xFF7B72 : 0xCF222E
        case .inserted: return isDark ? 0x3FB950 : 0x1A7F37
        case .deleted: return isDark ? 0xF85149 : 0xCF222E
        case .meta: return isDark ? 0xD2A8FF : 0x8250DF
        case .interpolation: return isDark ? 0xFF7B72 : 0xCF222E
        }
    }

    func color(_ kind: SyntaxTokenKind?) -> Color {
        let value = hex(kind)
        return Color(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}

/// Highlights code for display, caching recent results so re-renders and scrolling are free.
@MainActor
enum SyntaxHighlighter {
    /// Larger blocks are shown plain while they stream, then highlighted once complete.
    nonisolated static let streamingLimit = 24_000
    /// Beyond this, highlighting is skipped entirely; the text stays selectable and copyable.
    nonisolated static let maximumLength = 200_000

    private struct Key: Hashable {
        let code: String
        let language: SyntaxLanguage?
        let isDark: Bool
    }

    private static var cache: [Key: AttributedString] = [:]
    private static var order: [Key] = []
    private static let cacheLimit = 96

    static func highlight(_ code: String, language: SyntaxLanguage?, isDark: Bool) -> AttributedString {
        let key = Key(code: code, language: language, isDark: isDark)
        if let cached = cache[key] { return cached }
        let result = attributed(code, language: language, theme: SyntaxTheme(isDark: isDark))
        cache[key] = result
        order.append(key)
        if order.count > cacheLimit { cache.removeValue(forKey: order.removeFirst()) }
        return result
    }

    nonisolated static func attributed(_ code: String, language: SyntaxLanguage?, theme: SyntaxTheme) -> AttributedString {
        let scalars = Array(code.unicodeScalars)
        let tokens = language.flatMap { scalars.count <= maximumLength ? SyntaxTokenizer.tokenize(code, language: $0) : nil } ?? []
        var result = AttributedString()
        var position = 0
        func append(_ range: Range<Int>, _ kind: SyntaxTokenKind?) {
            guard !range.isEmpty else { return }
            var view = String.UnicodeScalarView()
            view.append(contentsOf: scalars[range])
            var part = AttributedString(String(view))
            part.foregroundColor = theme.color(kind)
            if kind == .comment { part.inlinePresentationIntent = .emphasized }
            result.append(part)
        }
        for token in tokens where token.range.lowerBound >= position && token.range.upperBound <= scalars.count {
            append(position..<token.range.lowerBound, nil)
            append(token.range, token.kind)
            position = token.range.upperBound
        }
        append(position..<scalars.count, nil)
        return result
    }
}
