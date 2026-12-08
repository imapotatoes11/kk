import AppKit
import MarkdownView
import SwiftUI

/// A ```kk-ui widget in an answer: a progress card while it streams (partial HTML never runs),
/// then the live widget with controls to reload it, view its source, or copy it.
struct GenerativeUIBlockView: View {
    let configuration: MarkdownCodeBlockStyleConfiguration
    @ObservedObject var store: MermaidRepairStore
    @ObservedObject private var registry = GenerativeUIRegistry.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.kkMarkdownStreaming) private var isStreaming
    @Environment(\.kkDiagramAccent) private var accent
    @Environment(\.kkDiagramTextSize) private var textSize
    @Environment(\.kkRepairWidget) private var repair
    @State private var id = UUID()
    @State private var showSource = false
    @State private var reloadToken = 0
    @State private var contentHeight: CGFloat?
    @State private var errorMessage: String?
    @State private var terminated = false
    @State private var copied = false

    private var html: String { MermaidExtractor.key(configuration.code) }
    private var status: MermaidRepairStore.Status? { store.status(for: configuration.code) }
    private var theme: GenerativeUI.Theme { GenerativeUI.Theme(isDark: colorScheme == .dark, accent: accent, textSize: textSize) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().opacity(0.6)
            content
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            if let notice = failureNotice, !isStreaming, status != .repairing {
                Divider().opacity(0.6)
                errorBanner(notice)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5).allowsHitTesting(false) }
        .onAppear { registry.activate(id) }
        .onDisappear { registry.remove(id) }
        .onChange(of: html) { _, _ in
            errorMessage = nil
            terminated = false
            contentHeight = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Interactive widget")
    }

    private var failureNotice: String? {
        if case .failed(let message) = status { return "Couldn't fix this widget: \(message)" }
        return errorMessage
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles").font(.system(size: 10, weight: .semibold))
            Text("Interactive").font(.system(size: 11, weight: .medium))
            Spacer(minLength: 8)
            if !isStreaming {
                headerButton(copied ? "checkmark" : "doc.on.doc", copied ? "Copied" : "Copy widget source", action: copySource)
                if !showSource { headerButton("arrow.clockwise", "Restart widget", action: reload) }
                modeToggle
            }
        }
        .foregroundStyle(.secondary)
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: 30)
    }

    @ViewBuilder private var content: some View {
        if isStreaming {
            progress("Building interactive view…")
        } else if status == .repairing {
            progress("Fixing interactive view…")
        } else if showSource {
            ScrollView(.horizontal) {
                Text(SyntaxHighlighter.highlight(html, language: .html, isDark: colorScheme == .dark))
                    .font(.system(size: max(10, textSize - 1), design: .monospaced))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
        } else if terminated {
            placeholder("The interactive view stopped.", action: "Restart", run: reload)
        } else if !registry.isLive(id) {
            placeholder("Paused to save resources.", action: "Run", run: { registry.activate(id) })
        } else {
            InteractiveWidgetView(html: html, theme: theme, reloadToken: reloadToken, onEvent: handle, onTerminate: { terminated = true })
                .frame(height: GenerativeUI.frameHeight(for: contentHeight ?? 120))
                .frame(maxWidth: .infinity)
                .opacity(contentHeight == nil ? 0 : 1)
                .overlay { if contentHeight == nil { ProgressView().controlSize(.small) } }
                .accessibilityLabel("Interactive widget content")
        }
    }

    private func handle(_ event: GenerativeUI.Event) {
        switch event {
        case .height(let height):
            if abs((contentHeight ?? -1) - height) >= 1 { contentHeight = height }
        case .error(let message):
            if errorMessage == nil { errorMessage = message }
        case .ready, .scrollable:
            break
        }
    }

    private func reload() {
        errorMessage = nil
        terminated = false
        contentHeight = nil
        registry.activate(id)
        reloadToken += 1
    }

    private func copySource() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(html, forType: .string)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) {
            ThinkingGlyph().frame(width: 20, height: 16)
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 56)
        .accessibilityElement(children: .combine)
    }

    private func placeholder(_ text: String, action: String, run: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
            Button(action, action: run).controlSize(.small)
        }
        .frame(maxWidth: .infinity, minHeight: 56)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label {
                Text(message).lineLimit(2).truncationMode(.tail)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .help(message)
            Spacer(minLength: 4)
            if let repair, errorMessage != nil {
                Button("Fix") {
                    let error = errorMessage ?? ""
                    errorMessage = nil
                    repair(configuration.code, error)
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
                .help("Ask your model to fix this widget")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func headerButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .medium)).frame(width: 24, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private var modeToggle: some View {
        HStack(spacing: 0) {
            segment("eye", "Show widget", selected: !showSource) { showSource = false }
            segment("chevron.left.forwardslash.chevron.right", "Show widget source", selected: showSource) { showSource = true }
        }
        .padding(1)
        .background(Color.primary.opacity(0.07), in: Capsule())
        .padding(.leading, 2)
    }

    private func segment(_ symbol: String, _ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .medium))
                .frame(width: 22, height: 18)
                .background { if selected { Capsule().fill(Color(nsColor: .controlBackgroundColor)) } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? Color.primary : Color.secondary)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
