import MarkdownView
import SwiftUI

struct ResponseView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.kkWrapLaTeX) private var wrapLaTeX
    @State private var availableWidth: CGFloat = 0
    let markdown: String
    let isStreaming: Bool
    var textSize: CGFloat = 14
    var messageID: UUID? = nil

    private var renderedMarkdown: String {
        // Rewrite LaTeX SwiftMath can't parse, and show math that still fails as its source.
        let compatible = MathMarkdown.renderable(markdown)
        return wrapLaTeX ? LaTeXWrapping.markdown(compatible, width: availableWidth, fontSize: textSize + 2) : compatible
    }

    var body: some View {
        Group {
            if isStreaming {
                StreamingResponse(markdown: renderedMarkdown, textSize: textSize, messageID: messageID)
            } else {
                // A completed answer must not depend on an already-finished update stream.
                // This also gives reference links, tables and math a final full parse.
                MarkdownReader(renderedMarkdown) { result in
                    KKMarkdownDocumentView(parseResult: result, textSize: textSize, messageID: messageID)
                }
            }
        }
        .markdownFontGroup(AnswerFonts(size: textSize))
        .foregroundStyle(colorScheme == .dark ? Color.white : Color.primary)
        .foregroundColor(colorScheme == .dark ? .white : .primary)
        .markdownMathRenderingEnabled()
        .markdownCodeBlockStyle(KKCodeBlockStyle())
        .environment(\.kkMarkdownStreaming, isStreaming)
        .environment(\.kkDiagramTextSize, textSize)
        .markdownElementRenderer(.image(ExternalImagePlaceholderRenderer(), urlScheme: "http"))
        .markdownElementRenderer(.image(ExternalImagePlaceholderRenderer(), urlScheme: "https"))
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if abs(width - availableWidth) > 1 { availableWidth = width }
        }
        .accessibilityLabel(isStreaming ? "Answer streaming" : "Assistant answer")
    }
}

private struct AnswerFonts: MarkdownFontGroup {
    let size: CGFloat
    var h1: any CustomCTFontConvertible { heading(.largeTitle) }
    var h2: any CustomCTFontConvertible { heading(.title1) }
    var h3: any CustomCTFontConvertible { heading(.title2) }
    var h4: any CustomCTFontConvertible { heading(.title3) }
    var h5: any CustomCTFontConvertible { heading(.headline) }
    var h6: any CustomCTFontConvertible {
        NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: .headline).pointSize * size / 14)
    }
    var body: any CustomCTFontConvertible { NSFont.systemFont(ofSize: size) }
    var blockQuote: any CustomCTFontConvertible { NSFont.systemFont(ofSize: size) }
    var tableBody: any CustomCTFontConvertible { NSFont.systemFont(ofSize: size) }
    var tableHeader: any CustomCTFontConvertible { NSFont.systemFont(ofSize: size, weight: .semibold) }
    var codeBlock: any CustomCTFontConvertible { NSFont.monospacedSystemFont(ofSize: size - 1, weight: .regular) }
    var inlineMath: any CustomCTFontConvertible { NSFont.systemFont(ofSize: size) }
    var displayMath: any CustomCTFontConvertible { NSFont.systemFont(ofSize: size + 2) }

    private func heading(_ style: NSFont.TextStyle) -> NSFont {
        let font = NSFont.preferredFont(forTextStyle: style)
        return NSFont(descriptor: font.fontDescriptor, size: font.pointSize * size / 14) ?? font
    }
}

private struct StreamingResponse: View {
    let markdown: String
    let textSize: CGFloat
    let messageID: UUID?
    @State private var source: StreamingMarkdownSource

    init(markdown: String, textSize: CGFloat, messageID: UUID?) {
        self.markdown = markdown
        self.textSize = textSize
        self.messageID = messageID
        _source = State(initialValue: StreamingMarkdownSource(markdown))
    }

    var body: some View {
        StreamingMarkdownReader(source) { parseResult in
            KKMarkdownDocumentView(parseResult: parseResult, textSize: textSize, messageID: messageID)
        }
        .onChange(of: markdown) { _, value in
            source.text = value
        }
    }
}

private struct ExternalImagePlaceholderRenderer: MarkdownImageRenderer {
    func makeBody(configuration: Configuration) -> some View {
        Label("External image not loaded", systemImage: "photo.on.rectangle")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .accessibilityLabel("External image omitted")
    }
}
