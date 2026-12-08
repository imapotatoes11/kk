import AppKit
import SwiftUI

/// A syntax-highlighted code block: a language label and Copy button above code that scrolls
/// sideways instead of widening the chat.
struct CodeBlockView: View {
    let code: String
    let language: String?
    var showsHeader = true
    /// Overrides the label, for blocks shown as a fallback for another kind of content.
    var title: String? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.kkDiagramTextSize) private var textSize
    @Environment(\.kkMarkdownStreaming) private var isStreaming
    @State private var copied = false
    @State private var copyReset: Task<Void, Never>?

    /// Code without the fence's final newline, which would otherwise add an empty last line.
    private var displayCode: String {
        code.hasSuffix("\n") ? String(code.dropLast()) : code
    }

    private var resolvedLanguage: SyntaxLanguage? { SyntaxLanguage.resolve(language) }

    private var highlighted: AttributedString {
        let source = displayCode
        let isDark = colorScheme == .dark
        if isStreaming && source.unicodeScalars.count > SyntaxHighlighter.streamingLimit {
            return SyntaxHighlighter.attributed(source, language: nil, theme: SyntaxTheme(isDark: isDark))
        }
        return SyntaxHighlighter.highlight(source, language: resolvedLanguage, isDark: isDark)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeader { header }
            ScrollView(.horizontal) {
                Text(highlighted)
                    .font(.system(size: max(10, textSize - 1), design: .monospaced))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize()
                    .padding(.horizontal, 12)
                    .padding(.top, showsHeader ? 4 : 10)
                    .padding(.bottom, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label.map { "\($0) code" } ?? "Code")
        .onDisappear { copyReset?.cancel() }
    }

    private var label: String? { title ?? SyntaxLanguage.label(for: language) }

    private var header: some View {
        HStack(spacing: 8) {
            Text(label ?? "Code")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button(action: copy) {
                HStack(spacing: 4) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .contentTransition(.symbolEffect(.replace))
                    Text(copied ? "Copied" : "Copy")
                }
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 6)
                .frame(height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Copy code")
            .accessibilityLabel(copied ? "Copied" : "Copy code")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.top, 4)
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(displayCode, forType: .string)
        withAnimation(.easeOut(duration: 0.15)) { copied = true }
        copyReset?.cancel()
        copyReset = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { copied = false }
        }
    }
}
